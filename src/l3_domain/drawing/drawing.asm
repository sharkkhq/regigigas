// src/l3_domain/drawing/drawing.asm — Layer 3: Grease Pencil v3 / Drawing Engine
//   Layers, Variable-Radius 3D Strokes via Bishop Rotation-Minimizing Frame (RMF) Tube Sweep,
//   Closed Fill Tessellation & 9 Drawing FX
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/edit_mesh.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/mem.hydro" as mem
import "std/os/vm.asm" as vm

// ---- Canonical 9 Drawing FX IDs ----
enum FxKind
	BLUR = 1
	COLORIZE
	FLIP
	GLOW
	PIXELATE
	RIM
	SHADOW
	SWIRL
	WAVE
end
DFX_COUNT           = 9
MAX_STROKE_PTS      = 65536

// ---- Internal f64 Constants ----
F64_PT_NINE         = 0x3FECCCCCCCCCCCCD    // 0.9
F64_MIN_RAD         = 0x3F847AE147AE147B    // 0.01
F64_0P05            = 0x3FA999999999999A    // 0.05
F64_0P10            = 0x3FB999999999999A    // 0.10
F64_0P25            = 0x3FD0000000000000    // 0.25
F64_127P5           = 0x405FE00000000000    // 127.5
F64_255             = 0x406FE00000000000    // 255.0
F64_2PI_3           = 0x4000C152382D7365    // 2*pi/3
F64_4PI_3           = 0x4010C152382D7365    // 4*pi/3
F64_1E_9            = 0x3E112E0BE826D695    // 1e-9

// ---- Structs (Exact ABI Layouts) ----

struct DrawPoint, layout=c
	x:        u64                   // +0   f64
	y:        u64                   // +8   f64
	z:        u64                   // +16  f64
	radius:   u64                   // +24  f64
	opacity:  u64                   // +32  f64
	strength: u64                   // +40  f64
end
assert DrawPoint.SIZE == 48
assert DrawPoint.x == fm.Vec3f64.x
assert DrawPoint.y == fm.Vec3f64.y
assert DrawPoint.z == fm.Vec3f64.z

struct DrawStroke, layout=c
	pts_ptr:  u64                   // +0   *DrawPoint
	pt_count: u32                   // +8
	layer_id: u32                   // +12
	mat_rgba: u32                   // +16
	sides:    u32                   // +20  tube radial segments (default 8, clamped 4..16)
	closed:   u32                   // +24  0 = open capped tube, !=0 = closed loop
	flags:    u32                   // +28
	_res:     u64[2]                // +32..47
end
assert DrawStroke.SIZE == 48

struct DrawLayer, layout=c
	opacity:      u64               // +0   f64
	offset_z:     u64               // +8   f64
	blend_mode:   u32               // +16
	flags:        u32               // +20
	stroke_start: u32               // +24
	stroke_count: u32               // +28
	_res:         u64[2]            // +32..47
end
assert DrawLayer.SIZE == 48

// ---- Contracts ----

contract fx_count
	inputs    none
	outputs   abi.ret0
	clobbers  none
	stack_max 0
	stack_net 0
end

contract fx_wave
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract fx_swirl
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract _draw_bishop_step
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract stroke_to_mesh
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

contract fill_to_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

// points_to_stroke_mesh(arg0=*f64 pts_xyzr_4tuple, arg1=npts, arg2=closed_flag, arg3=sides, arg4=*EditMesh out_mesh) -> ret0=REGI_OK|err
contract points_to_stroke_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// apply_fx(arg0=*EditMesh mesh, arg1=fx_kind, arg2=p0_f64, arg3=p1_f64) -> ret0=REGI_OK|err
contract apply_fx
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

region text

// ---- 1. Drawing FX Count ----

// drawing_fx_count() -> ret0=9
align 4
fx_count:
	do
		let r0 @ abi.ret0
		r0 = DFX_COUNT
		ret
	end

// ---- 2. Drawing FX: Wave ----

// drawing_fx_wave(arg0=*DrawStroke stroke, arg1=amp_f64, arg2=freq_f64)
// Deforms stroke points smoothly along Z by amp * sin(freq * idx).
align 4
fx_wave:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(npts: u64, pt_addr: u64), align 16
			let pts @ abi.s0, amp @ abi.s1, freq @ abi.s2, idx @ abi.s3, n_rem @ abi.s4
			if a0 ~= 0 then
				pts = mem64[a0 + DrawStroke.pts_ptr]
				n_rem = mem32[a0 + DrawStroke.pt_count]
				amp = a1
				freq = a2
				mem64[stack + frame.npts] = n_rem

				if pts ~= 0 then
					idx = 0
					while idx <u n_rem do
						t0 = idx
						t1 = DrawPoint.SIZE
						t0 *= t1
						t0 += pts
						mem64[stack + frame.pt_addr] = t0

						// dz = amp * sin(freq * idx)
						a0 = idx
						invoke fm.from_i64
						a1 = r0
						a0 = freq
						invoke fm.mul
						a0 := r0
						invoke fm.sin
						a1 = r0
						a0 = amp
						invoke fm.mul

						// z += dz
						t0 = mem64[stack + frame.pt_addr]
						a1 = r0
						a0 = mem64[t0 + DrawPoint.z]
						invoke fm.add
						t0 = mem64[stack + frame.pt_addr]
						mem64[t0 + DrawPoint.z] = r0

						idx += 1
						n_rem = mem64[stack + frame.npts]
					end
				end
			end
		end
		ret
	end

// ---- 3. Drawing FX: Swirl ----

// drawing_fx_swirl(arg0=*DrawStroke stroke, arg1=angle_f64, arg2=radius_f64)
// Swirls stroke points in XY around origin by angle attenuated by max(0, 1 - r/radius).
align 4
fx_swirl:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(npts: u64, pt_addr: u64, px: u64, py: u64, cos_a: u64, sin_a: u64, tmp_v: u64), align 16
			let pts @ abi.s0, ang @ abi.s1, srad @ abi.s2, idx @ abi.s3, theta @ abi.s4
			if a0 ~= 0 then
				pts = mem64[a0 + DrawStroke.pts_ptr]
				t0 = mem32[a0 + DrawStroke.pt_count]
				mem64[stack + frame.npts] = t0
				ang = a1
				srad = a2

				if pts ~= 0 then
					// Require radius > 0
					a0 = srad
					a1 = fm.F64_ZERO
					invoke fm.cmp_gt
					if r0 ~= 0 then
						idx = 0
						t0 = mem64[stack + frame.npts]
						while idx <u t0 do
							t0 = idx
							t1 = DrawPoint.SIZE
							t0 *= t1
							t0 += pts
							mem64[stack + frame.pt_addr] = t0

							a0 = mem64[t0 + DrawPoint.x]
							mem64[stack + frame.px] = a0
							a1 = mem64[t0 + DrawPoint.y]
							mem64[stack + frame.py] = a1

							// r = hypot(px, py)
							invoke fm.hypot
							// ratio = r / radius
							a0 := r0
							a1 = srad
							invoke fm.div
							// att = max(0, 1 - ratio)
							a1 = r0
							movi @a0, fm.F64_ONE
							invoke fm.sub
							a0 := r0
							a1 = fm.F64_ZERO
							invoke fm.max
							// theta = angle * att
							a1 = r0
							a0 = ang
							invoke fm.mul
							theta = r0

							a0 = theta
							invoke fm.cos
							mem64[stack + frame.cos_a] = r0
							a0 = theta
							invoke fm.sin
							mem64[stack + frame.sin_a] = r0

							// nx = px * cos_a - py * sin_a
							a0 = mem64[stack + frame.px]
							a1 = mem64[stack + frame.cos_a]
							invoke fm.mul
							mem64[stack + frame.tmp_v] = r0
							a0 = mem64[stack + frame.py]
							a1 = mem64[stack + frame.sin_a]
							invoke fm.mul
							a1 = r0
							a0 = mem64[stack + frame.tmp_v]
							invoke fm.sub
							theta = r0              // hold nx

							// ny = px * sin_a + py * cos_a
							a0 = mem64[stack + frame.px]
							a1 = mem64[stack + frame.sin_a]
							invoke fm.mul
							mem64[stack + frame.tmp_v] = r0
							a0 = mem64[stack + frame.py]
							a1 = mem64[stack + frame.cos_a]
							invoke fm.mul
							a1 = r0
							a0 = mem64[stack + frame.tmp_v]
							invoke fm.add

							t0 = mem64[stack + frame.pt_addr]
							mem64[t0 + DrawPoint.x] = theta
							mem64[t0 + DrawPoint.y] = r0

							idx += 1
							t0 = mem64[stack + frame.npts]
						end
					end
				end
			end
		end
		ret
	end

// ---- Internal Vec3 / Bishop RMF Helpers ----

// _draw_bishop_step(arg0=*Vec3f64 t_prev, arg1=*Vec3f64 t_curr, arg2=*Vec3f64 n_inout, arg3=*Vec3f64 b_out)
// Parallel-transports orthogonal normal n_inout from unit tangent t_prev to t_curr via exact
// Rodrigues rotation (axis = t_prev x t_curr, cos = t_prev . t_curr), re-orthogonalizes against
// t_curr, and computes right-handed binormal b_out = normalize(t_curr x n_inout).
align 4
_draw_bishop_step:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(axis_v: u8[24], av_v: u8[24], tmp_v: u8[24], cos_v: u64, denom_v: u64, k_v: u64, acc_v: u64), align 16
			let tp @ abi.s0, tc @ abi.s1, np @ abi.s2, b_ptr @ abi.s3, proj @ abi.s4
			tp = a0
			tc = a1
			np = a2
			b_ptr = a3

			// axis = t_prev x t_curr
			a0 = tp
			a1 = tc
			addr_stack @a2, frame.axis_v
			invoke fm.vec3_cross

			// cos_v = dot(t_prev, t_curr)
			a0 = tp
			a1 = tc
			invoke fm.vec3_dot
			mem64[stack + frame.cos_v] = r0

			// denom = 1.0 + cos_v
			a1 = r0
			movi @a0, fm.F64_ONE
			invoke fm.add
			mem64[stack + frame.denom_v] = r0

			a0 := r0
			movi @a1, fm.F64_EPS
			invoke fm.cmp_gt
			if r0 ~= 0 then
				// av = axis x n
				addr_stack @a0, frame.axis_v
				a1 = np
				addr_stack @a2, frame.av_v
				invoke fm.vec3_cross

				// k = dot(axis, n) / (1 + cos)
				addr_stack @a0, frame.axis_v
				a1 = np
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[stack + frame.denom_v]
				invoke fm.div
				mem64[stack + frame.k_v] = r0

				// tmp_v.x = n.x * cos_v + av.x + axis.x * k
				a0 = mem64[np + fm.Vec3f64.x]
				a1 = mem64[stack + frame.cos_v]
				invoke fm.mul
				addr_stack @t0, frame.av_v
				a1 = mem64[t0 + fm.Vec3f64.x]
				a0 := r0
				invoke fm.add
				mem64[stack + frame.acc_v] = r0
				addr_stack @t0, frame.axis_v
				a0 = mem64[t0 + fm.Vec3f64.x]
				a1 = mem64[stack + frame.k_v]
				invoke fm.mul
				a1 = r0
				a0 = mem64[stack + frame.acc_v]
				invoke fm.add
				addr_stack @t0, frame.tmp_v
				mem64[t0 + fm.Vec3f64.x] = r0

				// tmp_v.y = n.y * cos_v + av.y + axis.y * k
				a0 = mem64[np + fm.Vec3f64.y]
				a1 = mem64[stack + frame.cos_v]
				invoke fm.mul
				addr_stack @t0, frame.av_v
				a1 = mem64[t0 + fm.Vec3f64.y]
				a0 := r0
				invoke fm.add
				mem64[stack + frame.acc_v] = r0
				addr_stack @t0, frame.axis_v
				a0 = mem64[t0 + fm.Vec3f64.y]
				a1 = mem64[stack + frame.k_v]
				invoke fm.mul
				a1 = r0
				a0 = mem64[stack + frame.acc_v]
				invoke fm.add
				addr_stack @t0, frame.tmp_v
				mem64[t0 + fm.Vec3f64.y] = r0

				// tmp_v.z = n.z * cos_v + av.z + axis.z * k
				a0 = mem64[np + fm.Vec3f64.z]
				a1 = mem64[stack + frame.cos_v]
				invoke fm.mul
				addr_stack @t0, frame.av_v
				a1 = mem64[t0 + fm.Vec3f64.z]
				a0 := r0
				invoke fm.add
				mem64[stack + frame.acc_v] = r0
				addr_stack @t0, frame.axis_v
				a0 = mem64[t0 + fm.Vec3f64.z]
				a1 = mem64[stack + frame.k_v]
				invoke fm.mul
				a1 = r0
				a0 = mem64[stack + frame.acc_v]
				invoke fm.add
				addr_stack @t0, frame.tmp_v
				mem64[t0 + fm.Vec3f64.z] = r0

				// Copy tmp_v -> np
				t0 = mem64[t0 + fm.Vec3f64.x]
				mem64[np + fm.Vec3f64.x] = t0
				addr_stack @t0, frame.tmp_v
				t0 = mem64[t0 + fm.Vec3f64.y]
				mem64[np + fm.Vec3f64.y] = t0
				addr_stack @t0, frame.tmp_v
				t0 = mem64[t0 + fm.Vec3f64.z]
				mem64[np + fm.Vec3f64.z] = t0
			else
				// 180-degree reversal fallback: negate N
				a0 = mem64[np + fm.Vec3f64.x]
				invoke fm.neg
				mem64[np + fm.Vec3f64.x] = r0
				a0 = mem64[np + fm.Vec3f64.y]
				invoke fm.neg
				mem64[np + fm.Vec3f64.y] = r0
				a0 = mem64[np + fm.Vec3f64.z]
				invoke fm.neg
				mem64[np + fm.Vec3f64.z] = r0
			end

			// Gram-Schmidt cleanup: n = normalize(n - tc * dot(n, tc))
			a0 = np
			a1 = tc
			invoke fm.vec3_dot
			proj = r0

			a0 = mem64[tc + fm.Vec3f64.x]
			a1 = proj
			invoke fm.mul
			a1 = r0
			a0 = mem64[np + fm.Vec3f64.x]
			invoke fm.sub
			mem64[np + fm.Vec3f64.x] = r0

			a0 = mem64[tc + fm.Vec3f64.y]
			a1 = proj
			invoke fm.mul
			a1 = r0
			a0 = mem64[np + fm.Vec3f64.y]
			invoke fm.sub
			mem64[np + fm.Vec3f64.y] = r0

			a0 = mem64[tc + fm.Vec3f64.z]
			a1 = proj
			invoke fm.mul
			a1 = r0
			a0 = mem64[np + fm.Vec3f64.z]
			invoke fm.sub
			mem64[np + fm.Vec3f64.z] = r0

			a0 = np
			a1 = np
			invoke fm.vec3_norm
			a0 := r0
			movi @a1, fm.F64_EPS
			invoke fm.cmp_le
			if r0 ~= 0 then
				// Degenerate N fallback: pick non-collinear axis
				a0 = mem64[tc + fm.Vec3f64.z]
				invoke fm.abs
				a0 := r0
				movi @a1, F64_PT_NINE
				invoke fm.cmp_lt
				addr_stack @t0, frame.tmp_v
				if r0 ~= 0 then
					a0 = fm.F64_ZERO
					movi @a1, fm.F64_ONE
					mem64[t0 + fm.Vec3f64.x] = a0
					mem64[t0 + fm.Vec3f64.y] = a0
					mem64[t0 + fm.Vec3f64.z] = a1
				else
					a0 = fm.F64_ZERO
					movi @a1, fm.F64_ONE
					mem64[t0 + fm.Vec3f64.x] = a1
					mem64[t0 + fm.Vec3f64.y] = a0
					mem64[t0 + fm.Vec3f64.z] = a0
				end
				addr_stack @a0, frame.tmp_v
				a1 = tc
				a2 = np
				invoke fm.vec3_cross
				a0 = np
				a1 = np
				invoke fm.vec3_norm
			end

			// Right-handed binormal: B = normalize(T x N)
			a0 = tc
			a1 = np
			a2 = b_ptr
			invoke fm.vec3_cross
			a0 = b_ptr
			a1 = b_ptr
			invoke fm.vec3_norm
		end
		ret
	end

// ---- 4. Bishop RMF Variable-Radius 3D Tube Sweep ----

// drawing_stroke_to_mesh(arg0=*DrawStroke stroke, arg1=*EditMesh out_mesh) -> ret0=REGI_OK|err
align 4
stroke_to_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cos_tbl: u8[128], sin_tbl: u8[128], t_prev: u8[24], t_cur: u8[24], n_cur: u8[24], b_cur: u8[24], ref_v: u8[24], pts_p: u64, npts: u64, sides_v: u64, closed_v: u64, mat_v: u64, dtheta: u64, rad_v: u64, rc_v: u64, rs_v: u64, vx_v: u64, vy_v: u64, vz_v: u64, seg_cnt: u64, r0_base: u64, r1_base: u64, start_c: u64, end_c: u64, pt_cur: u64), align 16
			let st @ abi.s0, mp @ abi.s1, i_idx @ abi.s2, j_idx @ abi.s3, tmp @ abi.s4
			st = a0
			mp = a1

			if st == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif mp == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				t0 = mem64[st + DrawStroke.pts_ptr]
				mem64[stack + frame.pts_p] = t0
				t1 = mem32[st + DrawStroke.pt_count]
				mem64[stack + frame.npts] = t1
				tmp = mem32[st + DrawStroke.closed]
				mem64[stack + frame.closed_v] = tmp
				a0 = mem32[st + DrawStroke.mat_rgba]
				mem64[stack + frame.mat_v] = a0

				// Validate point count: >= 2 for open, >= 3 for closed loop
				a1 = 0
				if t0 == 0 then
					a1 = 1
				elseif t1 <u 2 then
					a1 = 1
				elseif tmp ~= 0 then
					if t1 <u 3 then
						a1 = 1
					end
				end

				if a1 ~= 0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					// Clamp sides to 4..16 (default 8 if 0)
					t0 = mem32[st + DrawStroke.sides]
					if t0 == 0 then
						t0 = 8
					elseif t0 <u 4 then
						t0 = 4
					elseif t0 >u 16 then
						t0 = 16
					end
					mem64[stack + frame.sides_v] = t0

					// Initialize EditMesh: vcap = npts*sides + 4, tcap = 2*npts*sides + 4
					t1 = mem64[stack + frame.npts]
					t1 *= t0
					a1 = t1
					a1 += 4
					a2 = t1
					a2 <<= 1
					a2 += 4
					a0 = mp
					invoke em.init
					if r0 == 0 then
						// Copy stroke material RGBA onto out_mesh
						t0 = mem64[stack + frame.mat_v]
						mem32[mp + abi0.EditMesh.mat_rgba] = t0:32

						// Precompute cos/sin lookup table for ring angles 0..sides-1
						a0 = mem64[stack + frame.sides_v]
						invoke fm.from_i64
						a1 = r0
						movi @a0, fm.F64_TAU
						invoke fm.div
						mem64[stack + frame.dtheta] = r0

						j_idx = 0
						t0 = mem64[stack + frame.sides_v]
						while j_idx <u t0 do
							a0 = j_idx
							invoke fm.from_i64
							a0 := r0
							a1 = mem64[stack + frame.dtheta]
							invoke fm.mul
							tmp = r0

							a0 = tmp
							invoke fm.cos
							t1 = j_idx
							t1 <<= 3
							addr_stack @t0, frame.cos_tbl
							mem64[t0 + t1] = r0

							a0 = tmp
							invoke fm.sin
							t1 = j_idx
							t1 <<= 3
							addr_stack @t0, frame.sin_tbl
							mem64[t0 + t1] = r0

							j_idx += 1
							t0 = mem64[stack + frame.sides_v]
						end

						// Stream rings i = 0 .. npts-1 with Bishop RMF parallel transport
						i_idx = 0
						t0 = mem64[stack + frame.npts]
						while i_idx <u t0 do
							// Compute prev_idx (a0) and next_idx (a1) for tangent T_i
							t1 = mem64[stack + frame.closed_v]
							if t1 == 0 then
								if i_idx == 0 then
									a0 = 0
									a1 = 1
								else
									tmp = t0
									tmp -= 1
									if i_idx == tmp then
										a0 = tmp
										a0 -= 1
										a1 = tmp
									else
										a0 = i_idx
										a0 -= 1
										a1 = i_idx
										a1 += 1
									end
								end
							else
								if i_idx == 0 then
									a0 = t0
									a0 -= 1
								else
									a0 = i_idx
									a0 -= 1
								end
								a1 = i_idx
								a1 += 1
								if a1 == t0 then
									a1 = 0
								end
							end

							// t_cur = normalize(P[next] - P[prev])
							t0 = mem64[stack + frame.pts_p]
							t1 = DrawPoint.SIZE
							a1 *= t1
							a1 += t0
							a0 *= t1
							a0 += t0
							tmp = a1                // save P[next]
							a2 = a0                 // b = P[prev]
							a1 = tmp                // a = P[next]
							addr_stack @a0, frame.t_cur
							invoke fm.vec3_sub

							addr_stack @a0, frame.t_cur
							addr_stack @a1, frame.t_cur
							invoke fm.vec3_norm
							a0 := r0
							movi @a1, fm.F64_EPS
							invoke fm.cmp_le
							if r0 ~= 0 then
								// Fallback: P[next] - P[i], or previous tangent, or +X
								t0 = i_idx
								t1 = DrawPoint.SIZE
								t0 *= t1
								t1 = mem64[stack + frame.pts_p]
								t0 += t1
								a2 = t0
								a1 = tmp
								addr_stack @a0, frame.t_cur
								invoke fm.vec3_sub
								addr_stack @a0, frame.t_cur
								addr_stack @a1, frame.t_cur
								invoke fm.vec3_norm
								a0 := r0
								movi @a1, fm.F64_EPS
								invoke fm.cmp_le
								if r0 ~= 0 then
									addr_stack @a0, frame.t_cur
									if i_idx >u 0 then
										addr_stack @a1, frame.t_prev
										t0 = mem64[a1 + fm.Vec3f64.x]
										mem64[a0 + fm.Vec3f64.x] = t0
										t0 = mem64[a1 + fm.Vec3f64.y]
										mem64[a0 + fm.Vec3f64.y] = t0
										t0 = mem64[a1 + fm.Vec3f64.z]
										mem64[a0 + fm.Vec3f64.z] = t0
									else
										movi @t0, fm.F64_ONE
										t1 = fm.F64_ZERO
										mem64[a0 + fm.Vec3f64.x] = t0
										mem64[a0 + fm.Vec3f64.y] = t1
										mem64[a0 + fm.Vec3f64.z] = t1
									end
								end
							end

							// Initialize frame at i == 0, or Bishop parallel-transport for i > 0
							if i_idx == 0 then
								addr_stack @t0, frame.t_cur
								a0 = mem64[t0 + fm.Vec3f64.z]
								invoke fm.abs
								a0 := r0
								movi @a1, F64_PT_NINE
								invoke fm.cmp_lt
								addr_stack @t0, frame.ref_v
								if r0 ~= 0 then
									a0 = fm.F64_ZERO
									movi @a1, fm.F64_ONE
									mem64[t0 + fm.Vec3f64.x] = a0
									mem64[t0 + fm.Vec3f64.y] = a0
									mem64[t0 + fm.Vec3f64.z] = a1
								else
									a0 = fm.F64_ZERO
									movi @a1, fm.F64_ONE
									mem64[t0 + fm.Vec3f64.x] = a1
									mem64[t0 + fm.Vec3f64.y] = a0
									mem64[t0 + fm.Vec3f64.z] = a0
								end

								addr_stack @a0, frame.ref_v
								addr_stack @a1, frame.t_cur
								addr_stack @a2, frame.n_cur
								invoke fm.vec3_cross
								addr_stack @a0, frame.n_cur
								addr_stack @a1, frame.n_cur
								invoke fm.vec3_norm

								addr_stack @a0, frame.t_cur
								addr_stack @a1, frame.n_cur
								addr_stack @a2, frame.b_cur
								invoke fm.vec3_cross
								addr_stack @a0, frame.b_cur
								addr_stack @a1, frame.b_cur
								invoke fm.vec3_norm
							else
								addr_stack @a0, frame.t_prev
								addr_stack @a1, frame.t_cur
								addr_stack @a2, frame.n_cur
								addr_stack @a3, frame.b_cur
								invoke _draw_bishop_step
							end

							// Load P[i] pointer & clamp radius > 0
							t0 = i_idx
							t1 = DrawPoint.SIZE
							t0 *= t1
							t1 = mem64[stack + frame.pts_p]
							t0 += t1
							mem64[stack + frame.pt_cur] = t0
							a0 = mem64[t0 + DrawPoint.radius]
							mem64[stack + frame.rad_v] = a0
							movi @a1, fm.F64_EPS
							invoke fm.cmp_le
							if r0 ~= 0 then
								movi @t0, F64_MIN_RAD
								mem64[stack + frame.rad_v] = t0
							end

							// Emit `sides` ring vertices around P[i]
							j_idx = 0
							t0 = mem64[stack + frame.sides_v]
							while j_idx <u t0 do
								t1 = j_idx
								t1 <<= 3
								addr_stack @a0, frame.cos_tbl
								a0 = mem64[a0 + t1]
								a1 = mem64[stack + frame.rad_v]
								invoke fm.mul
								mem64[stack + frame.rc_v] = r0

								t1 = j_idx
								t1 <<= 3
								addr_stack @a0, frame.sin_tbl
								a0 = mem64[a0 + t1]
								a1 = mem64[stack + frame.rad_v]
								invoke fm.mul
								mem64[stack + frame.rs_v] = r0

								// vx = P.x + rc * N.x + rs * B.x
								addr_stack @t0, frame.n_cur
								a0 = mem64[t0 + fm.Vec3f64.x]
								a1 = mem64[stack + frame.rc_v]
								invoke fm.mul
								tmp = r0
								addr_stack @t0, frame.b_cur
								a0 = mem64[t0 + fm.Vec3f64.x]
								a1 = mem64[stack + frame.rs_v]
								invoke fm.mul
								a1 = r0
								a0 = tmp
								invoke fm.add
								a1 = r0
								t0 = mem64[stack + frame.pt_cur]
								a0 = mem64[t0 + DrawPoint.x]
								invoke fm.add
								mem64[stack + frame.vx_v] = r0

								// vy = P.y + rc * N.y + rs * B.y
								addr_stack @t0, frame.n_cur
								a0 = mem64[t0 + fm.Vec3f64.y]
								a1 = mem64[stack + frame.rc_v]
								invoke fm.mul
								tmp = r0
								addr_stack @t0, frame.b_cur
								a0 = mem64[t0 + fm.Vec3f64.y]
								a1 = mem64[stack + frame.rs_v]
								invoke fm.mul
								a1 = r0
								a0 = tmp
								invoke fm.add
								a1 = r0
								t0 = mem64[stack + frame.pt_cur]
								a0 = mem64[t0 + DrawPoint.y]
								invoke fm.add
								mem64[stack + frame.vy_v] = r0

								// vz = P.z + rc * N.z + rs * B.z
								addr_stack @t0, frame.n_cur
								a0 = mem64[t0 + fm.Vec3f64.z]
								a1 = mem64[stack + frame.rc_v]
								invoke fm.mul
								tmp = r0
								addr_stack @t0, frame.b_cur
								a0 = mem64[t0 + fm.Vec3f64.z]
								a1 = mem64[stack + frame.rs_v]
								invoke fm.mul
								a1 = r0
								a0 = tmp
								invoke fm.add
								a1 = r0
								t0 = mem64[stack + frame.pt_cur]
								a0 = mem64[t0 + DrawPoint.z]
								invoke fm.add
								mem64[stack + frame.vz_v] = r0

								a0 = mp
								a1 = mem64[stack + frame.vx_v]
								a2 = mem64[stack + frame.vy_v]
								a3 = mem64[stack + frame.vz_v]
								invoke em.add_vertex

								j_idx += 1
								t0 = mem64[stack + frame.sides_v]
							end

							// Save t_cur -> t_prev for next Bishop step
							addr_stack @a0, frame.t_cur
							addr_stack @a1, frame.t_prev
							t0 = mem64[a0 + fm.Vec3f64.x]
							mem64[a1 + fm.Vec3f64.x] = t0
							t0 = mem64[a0 + fm.Vec3f64.y]
							mem64[a1 + fm.Vec3f64.y] = t0
							t0 = mem64[a0 + fm.Vec3f64.z]
							mem64[a1 + fm.Vec3f64.z] = t0

							i_idx += 1
							t0 = mem64[stack + frame.npts]
						end

						// Stitch outward quad strips between consecutive rings using em.mesh_add_tri
						t0 = mem64[stack + frame.npts]
						t1 = mem64[stack + frame.closed_v]
						if t1 == 0 then
							t0 -= 1
						end
						mem64[stack + frame.seg_cnt] = t0

						i_idx = 0
						while i_idx <u t0 do
							t1 = mem64[stack + frame.sides_v]
							a0 = i_idx
							a0 *= t1
							mem64[stack + frame.r0_base] = a0

							a1 = i_idx
							a1 += 1
							tmp = mem64[stack + frame.npts]
							if a1 == tmp then
								a1 = 0
							end
							a1 *= t1
							mem64[stack + frame.r1_base] = a1

							j_idx = 0
							while j_idx <u t1 do
								tmp = j_idx
								tmp += 1
								if tmp == t1 then
									tmp = 0
								end

								// Tri 1: (r0+j, r0+jn, r1+jn)
								a0 = mp
								a1 = mem64[stack + frame.r0_base]
								a2 = a1
								a1 += j_idx
								a2 += tmp
								a3 = mem64[stack + frame.r1_base]
								a3 += tmp
								a4 = abi0.FaceTag.SIDE
								invoke em.add_triangle

								// Tri 2: (r0+j, r1+jn, r1+j)
								a0 = mp
								a1 = mem64[stack + frame.r0_base]
								a1 += j_idx
								a2 = mem64[stack + frame.r1_base]
								a3 = a2
								a2 += tmp
								a3 += j_idx
								a4 = abi0.FaceTag.SIDE
								invoke em.add_triangle

								j_idx += 1
								t1 = mem64[stack + frame.sides_v]
							end

							i_idx += 1
							t0 = mem64[stack + frame.seg_cnt]
						end

						// For open strokes, emit start and end center vertices + watertight cap fans
						t0 = mem64[stack + frame.closed_v]
						if t0 == 0 then
							t1 = mem64[stack + frame.pts_p]
							a0 = mp
							a1 = mem64[t1 + DrawPoint.x]
							a2 = mem64[t1 + DrawPoint.y]
							a3 = mem64[t1 + DrawPoint.z]
							invoke em.add_vertex
							mem64[stack + frame.start_c] = r0

							t0 = mem64[stack + frame.npts]
							t0 -= 1
							t1 = DrawPoint.SIZE
							t0 *= t1
							t1 = mem64[stack + frame.pts_p]
							t1 += t0
							a0 = mp
							a1 = mem64[t1 + DrawPoint.x]
							a2 = mem64[t1 + DrawPoint.y]
							a3 = mem64[t1 + DrawPoint.z]
							invoke em.add_vertex
							mem64[stack + frame.end_c] = r0

							t0 = mem64[stack + frame.npts]
							t0 -= 1
							t1 = mem64[stack + frame.sides_v]
							t0 *= t1
							mem64[stack + frame.r1_base] = t0

							j_idx = 0
							while j_idx <u t1 do
								tmp = j_idx
								tmp += 1
								if tmp == t1 then
									tmp = 0
								end

								// Start cap (-T_0): (start_c, jn, j)
								a0 = mp
								a1 = mem64[stack + frame.start_c]
								a2 = tmp
								a3 = j_idx
								a4 = abi0.FaceTag.CAP
								invoke em.add_triangle

								// End cap (+T_{n-1}): (end_c, last_base+j, last_base+jn)
								a0 = mp
								a1 = mem64[stack + frame.end_c]
								a2 = mem64[stack + frame.r1_base]
								a3 = a2
								a2 += j_idx
								a3 += tmp
								a4 = abi0.FaceTag.CAP
								invoke em.add_triangle

								j_idx += 1
								t1 = mem64[stack + frame.sides_v]
							end
						end

						r0 = abi0.REGI_OK
					end
				end
			end
		end
		ret
	end

// ---- 5. Closed Fill Solid Slab Tessellation ----

// drawing_fill_to_mesh(arg0=*DrawStroke stroke, arg1=*EditMesh out_mesh, arg2=thickness_f64) -> ret0=REGI_OK|err
// Extrudes a closed convex/star-shaped stroke loop by thickness_f64 along Z into a watertight solid slab.
align 4
fill_to_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pts_p: u64, npts: u64, mat_v: u64, hz_v: u64, cen_x: u64, cen_y: u64, cen_z: u64, area2: u64, is_cw: u64, bot_c: u64, top_c: u64, tmp_a: u64, tmp_b: u64, pt_a: u64, pt_b: u64), align 16
			let st @ abi.s0, mp @ abi.s1, idx @ abi.s2, nxt @ abi.s3, thick @ abi.s4
			st = a0
			mp = a1
			thick = a2

			if st == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif mp == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				t0 = mem64[st + DrawStroke.pts_ptr]
				mem64[stack + frame.pts_p] = t0
				t1 = mem32[st + DrawStroke.pt_count]
				mem64[stack + frame.npts] = t1
				a0 = mem32[st + DrawStroke.mat_rgba]
				mem64[stack + frame.mat_v] = a0

				a1 = 0
				if t0 == 0 then
					a1 = 1
				elseif t1 <u 3 then
					a1 = 1
				end

				if a1 ~= 0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					// Validate thickness > eps
					a0 = thick
					movi @a1, fm.F64_EPS
					invoke fm.cmp_le
					if r0 ~= 0 then
						r0 = abi0.REGI_ERR_INVAL
					else
						// hz = thickness * 0.5
						a0 = thick
						movi @a1, fm.F64_HALF
						invoke fm.mul
						mem64[stack + frame.hz_v] = r0

						// Init mesh: vcap = 2*n + 4, tcap = 4*n + 4
						t0 = mem64[stack + frame.npts]
						a1 = t0
						a1 <<= 1
						a1 += 4
						a2 = t0
						a2 <<= 2
						a2 += 4
						a0 = mp
						invoke em.init
						if r0 == 0 then
							t0 = mem64[stack + frame.mat_v]
							mem32[mp + abi0.EditMesh.mat_rgba] = t0:32

							// 1. Compute centroid (cen_x, cen_y, cen_z)
							t0 = fm.F64_ZERO
							mem64[stack + frame.cen_x] = t0
							mem64[stack + frame.cen_y] = t0
							mem64[stack + frame.cen_z] = t0

							idx = 0
							t0 = mem64[stack + frame.npts]
							while idx <u t0 do
								t1 = idx
								a0 = DrawPoint.SIZE
								t1 *= a0
								a0 = mem64[stack + frame.pts_p]
								t1 += a0
								mem64[stack + frame.pt_a] = t1

								a0 = mem64[stack + frame.cen_x]
								a1 = mem64[t1 + DrawPoint.x]
								invoke fm.add
								mem64[stack + frame.cen_x] = r0

								t1 = mem64[stack + frame.pt_a]
								a0 = mem64[stack + frame.cen_y]
								a1 = mem64[t1 + DrawPoint.y]
								invoke fm.add
								mem64[stack + frame.cen_y] = r0

								t1 = mem64[stack + frame.pt_a]
								a0 = mem64[stack + frame.cen_z]
								a1 = mem64[t1 + DrawPoint.z]
								invoke fm.add
								mem64[stack + frame.cen_z] = r0

								idx += 1
								t0 = mem64[stack + frame.npts]
							end

							a0 = mem64[stack + frame.npts]
							invoke fm.from_i64
							thick = r0                  // reuse thick reg to hold f64(npts)

							a0 = mem64[stack + frame.cen_x]
							a1 = thick
							invoke fm.div
							mem64[stack + frame.cen_x] = r0

							a0 = mem64[stack + frame.cen_y]
							a1 = thick
							invoke fm.div
							mem64[stack + frame.cen_y] = r0

							a0 = mem64[stack + frame.cen_z]
							a1 = thick
							invoke fm.div
							mem64[stack + frame.cen_z] = r0

							// 2. Compute signed 2D XY shoelace area to detect CCW vs CW input loop
							t0 = fm.F64_ZERO
							mem64[stack + frame.area2] = t0
							idx = 0
							t0 = mem64[stack + frame.npts]
							while idx <u t0 do
								nxt = idx
								nxt += 1
								if nxt == t0 then
									nxt = 0
								end

								t1 = idx
								a0 = DrawPoint.SIZE
								t1 *= a0
								a0 = mem64[stack + frame.pts_p]
								t1 += a0
								mem64[stack + frame.pt_a] = t1

								t1 = nxt
								a0 = DrawPoint.SIZE
								t1 *= a0
								a0 = mem64[stack + frame.pts_p]
								t1 += a0
								mem64[stack + frame.pt_b] = t1

								// (x_i - cen_x) * (y_nxt - cen_y) - (y_i - cen_y) * (x_nxt - cen_x)
								t1 = mem64[stack + frame.pt_a]
								a0 = mem64[t1 + DrawPoint.x]
								a1 = mem64[stack + frame.cen_x]
								invoke fm.sub
								mem64[stack + frame.tmp_a] = r0

								t1 = mem64[stack + frame.pt_b]
								a0 = mem64[t1 + DrawPoint.y]
								a1 = mem64[stack + frame.cen_y]
								invoke fm.sub
								a1 = r0
								a0 = mem64[stack + frame.tmp_a]
								invoke fm.mul
								mem64[stack + frame.tmp_a] = r0

								t1 = mem64[stack + frame.pt_a]
								a0 = mem64[t1 + DrawPoint.y]
								a1 = mem64[stack + frame.cen_y]
								invoke fm.sub
								mem64[stack + frame.tmp_b] = r0

								t1 = mem64[stack + frame.pt_b]
								a0 = mem64[t1 + DrawPoint.x]
								a1 = mem64[stack + frame.cen_x]
								invoke fm.sub
								a1 = r0
								a0 = mem64[stack + frame.tmp_b]
								invoke fm.mul
								a1 = r0
								a0 = mem64[stack + frame.tmp_a]
								invoke fm.sub
								a1 = r0
								a0 = mem64[stack + frame.area2]
								invoke fm.add
								mem64[stack + frame.area2] = r0

								idx += 1
								t0 = mem64[stack + frame.npts]
							end

							a0 = mem64[stack + frame.area2]
							a1 = fm.F64_ZERO
							invoke fm.cmp_lt
							mem64[stack + frame.is_cw] = r0

							// 3. Emit bottom perimeter verts 0..n-1 (z - hz)
							idx = 0
							t0 = mem64[stack + frame.npts]
							while idx <u t0 do
								t1 = idx
								a0 = DrawPoint.SIZE
								t1 *= a0
								a0 = mem64[stack + frame.pts_p]
								t1 += a0
								mem64[stack + frame.pt_a] = t1

								a0 = mem64[t1 + DrawPoint.z]
								a1 = mem64[stack + frame.hz_v]
								invoke fm.sub
								a3 = r0
								t1 = mem64[stack + frame.pt_a]
								a0 = mp
								a1 = mem64[t1 + DrawPoint.x]
								a2 = mem64[t1 + DrawPoint.y]
								invoke em.add_vertex

								idx += 1
								t0 = mem64[stack + frame.npts]
							end

							// 4. Emit top perimeter verts n..2*n-1 (z + hz)
							idx = 0
							t0 = mem64[stack + frame.npts]
							while idx <u t0 do
								t1 = idx
								a0 = DrawPoint.SIZE
								t1 *= a0
								a0 = mem64[stack + frame.pts_p]
								t1 += a0
								mem64[stack + frame.pt_a] = t1

								a0 = mem64[t1 + DrawPoint.z]
								a1 = mem64[stack + frame.hz_v]
								invoke fm.add
								a3 = r0
								t1 = mem64[stack + frame.pt_a]
								a0 = mp
								a1 = mem64[t1 + DrawPoint.x]
								a2 = mem64[t1 + DrawPoint.y]
								invoke em.add_vertex

								idx += 1
								t0 = mem64[stack + frame.npts]
							end

							// 5. Emit bottom & top centroid vertices
							a0 = mem64[stack + frame.cen_z]
							a1 = mem64[stack + frame.hz_v]
							invoke fm.sub
							a3 = r0
							a0 = mp
							a1 = mem64[stack + frame.cen_x]
							a2 = mem64[stack + frame.cen_y]
							invoke em.add_vertex
							mem64[stack + frame.bot_c] = r0

							a0 = mem64[stack + frame.cen_z]
							a1 = mem64[stack + frame.hz_v]
							invoke fm.add
							a3 = r0
							a0 = mp
							a1 = mem64[stack + frame.cen_x]
							a2 = mem64[stack + frame.cen_y]
							invoke em.add_vertex
							mem64[stack + frame.top_c] = r0

							// 6. Emit perimeter side quads + bottom & top centroid cap fans
							idx = 0
							t0 = mem64[stack + frame.npts]
							while idx <u t0 do
								nxt = idx
								nxt += 1
								if nxt == t0 then
									nxt = 0
								end

								t1 = mem64[stack + frame.is_cw]
								if t1 == 0 then
									// CCW loop: outward normals
									// Side Tri 1: (idx, nxt, n + nxt)
									a0 = mp
									a1 = idx
									a2 = nxt
									a3 = nxt
									a3 += t0
									a4 = abi0.FaceTag.SIDE
									invoke em.add_triangle

									// Side Tri 2: (idx, n + nxt, n + idx)
									t0 = mem64[stack + frame.npts]
									a0 = mp
									a1 = idx
									a2 = nxt
									a2 += t0
									a3 = idx
									a3 += t0
									a4 = abi0.FaceTag.SIDE
									invoke em.add_triangle

									// Bottom cap (-Z): (bot_c, nxt, idx)
									a0 = mp
									a1 = mem64[stack + frame.bot_c]
									a2 = nxt
									a3 = idx
									a4 = abi0.FaceTag.BOTTOM
									invoke em.add_triangle

									// Top cap (+Z): (top_c, n + idx, n + nxt)
									t0 = mem64[stack + frame.npts]
									a0 = mp
									a1 = mem64[stack + frame.top_c]
									a2 = idx
									a2 += t0
									a3 = nxt
									a3 += t0
									a4 = abi0.FaceTag.TOP
									invoke em.add_triangle
								else
									// CW loop: reversed winding for outward normals
									// Side Tri 1: (idx, n + nxt, nxt)
									a0 = mp
									a1 = idx
									a2 = nxt
									a2 += t0
									a3 = nxt
									a4 = abi0.FaceTag.SIDE
									invoke em.add_triangle

									// Side Tri 2: (idx, n + idx, n + nxt)
									t0 = mem64[stack + frame.npts]
									a0 = mp
									a1 = idx
									a2 = idx
									a2 += t0
									a3 = nxt
									a3 += t0
									a4 = abi0.FaceTag.SIDE
									invoke em.add_triangle

									// Bottom cap (-Z): (bot_c, idx, nxt)
									a0 = mp
									a1 = mem64[stack + frame.bot_c]
									a2 = idx
									a3 = nxt
									a4 = abi0.FaceTag.BOTTOM
									invoke em.add_triangle

									// Top cap (+Z): (top_c, n + nxt, n + idx)
									t0 = mem64[stack + frame.npts]
									a0 = mp
									a1 = mem64[stack + frame.top_c]
									a2 = nxt
									a2 += t0
									a3 = idx
									a3 += t0
									a4 = abi0.FaceTag.TOP
									invoke em.add_triangle
								end

								idx += 1
								t0 = mem64[stack + frame.npts]
							end

							r0 = abi0.REGI_OK
						end
					end
				end
			end
		end
		ret
	end

// ---- 6. Arbitrary User Point-List (x, y, z, r) Tube Stroke Sweeper ----

// points_to_stroke_mesh(arg0=*f64 pts_xyzr_4tuple, arg1=npts, arg2=closed_flag, arg3=sides, arg4=*EditMesh out_mesh) -> ret0=REGI_OK|err
align 4
points_to_stroke_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(st: u8[48], cl_v: u64, sd_v: u64, mp_v: u64, buf_sz: u64, rc_v: u64), align 16
			let pts_in @ abi.s0, npts @ abi.s1, dp_buf @ abi.s2, idx @ abi.s3, one_v @ abi.s4
			pts_in = a0
			npts = a1
			mem64[stack + frame.cl_v] = a2
			mem64[stack + frame.sd_v] = a3
			mem64[stack + frame.mp_v] = a4

			t0 = 0
			if pts_in == 0 then
				t0 = 1
			elseif a4 == 0 then
				t0 = 1
			elseif npts <u 2 then
				t0 = 1
			else
				movi @t1, MAX_STROKE_PTS
				if npts >u t1 then
					t0 = 1
				elseif a2 ~= 0 then
					if npts <u 3 then
						t0 = 1
					end
				end
			end

			if t0 ~= 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				// Allocate page-aligned DrawPoint[npts] buffer
				t0 = npts
				t1 = DrawPoint.SIZE
				t0 *= t1
				t0 += 4095
				movi @t1, 0xFFFFFFFFFFFFF000
				t0 &= t1
				mem64[stack + frame.buf_sz] = t0

				a0 = t0
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					dp_buf = r0
					movi @one_v, fm.F64_ONE

					// Unpack 4-tuple f64 (x, y, z, r) [32 B] -> DrawPoint [48 B]
					idx = 0
					while idx <u npts do
						t0 = idx
						t0 <<= 5                        // * 32 B
						t0 += pts_in
						t1 = idx
						a0 = DrawPoint.SIZE
						t1 *= a0
						t1 += dp_buf

						a0 = mem64[t0 + 0]
						mem64[t1 + DrawPoint.x] = a0
						a0 = mem64[t0 + 8]
						mem64[t1 + DrawPoint.y] = a0
						a0 = mem64[t0 + 16]
						mem64[t1 + DrawPoint.z] = a0
						a0 = mem64[t0 + 24]
						mem64[t1 + DrawPoint.radius] = a0
						mem64[t1 + DrawPoint.opacity] = one_v
						mem64[t1 + DrawPoint.strength] = one_v

						idx += 1
					end

					addr_stack @a0, frame.st
					a1 = DrawStroke.SIZE
					invoke mem.zero

					addr_stack @t0, frame.st
					mem64[t0 + DrawStroke.pts_ptr] = dp_buf
					mem32[t0 + DrawStroke.pt_count] = npts:32
					movi @t1, em.DEFAULT_MAT_RGBA
					mem32[t0 + DrawStroke.mat_rgba] = t1:32
					t1 = mem64[stack + frame.sd_v]
					mem32[t0 + DrawStroke.sides] = t1:32
					t1 = mem64[stack + frame.cl_v]
					mem32[t0 + DrawStroke.closed] = t1:32

					addr_stack @a0, frame.st
					a1 = mem64[stack + frame.mp_v]
					invoke stroke_to_mesh
					mem64[stack + frame.rc_v] = r0

					a0 = dp_buf
					a1 = mem64[stack + frame.buf_sz]
					invoke vm.free
					r0 = mem64[stack + frame.rc_v]
				end
			end
		end
		ret
	end

// ---- 7. Full 9 Drawing FX Dispatcher on EditMesh ----

// apply_fx(arg0=*EditMesh mesh, arg1=fx_kind, arg2=p0_f64, arg3=p1_f64) -> ret0=REGI_OK|err
align 4
apply_fx:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(p0: u64, p1: u64, vcnt: u64, tcnt: u64, vx_p: u64, vy_p: u64, vz_p: u64, buf_p: u64, buf_sz: u64, deg_p: u64, e1: u8[24], e2: u8[24], fn: u8[24], t_a: u64, t_b: u64, t_c: u64, ftmp0: u64, ftmp1: u64, ftmp2: u64, cos_a: u64, sin_a: u64, rgba_out: u64), align 16
			let mp @ abi.s0, kind @ abi.s1, idx @ abi.s2, off_v @ abi.s3, tmp @ abi.s4
			mp = a0
			kind = a1
			mem64[stack + frame.p0] = a2
			mem64[stack + frame.p1] = a3

			if mp == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif kind == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif kind >u DFX_COUNT then
				r0 = abi0.REGI_ERR_INVAL
			else
				t0 = mem32[mp + abi0.EditMesh.vert_count]
				mem64[stack + frame.vcnt] = t0
				t0 = mem32[mp + abi0.EditMesh.tri_count]
				mem64[stack + frame.tcnt] = t0
				t0 = mem64[mp + abi0.EditMesh.verts_x]
				mem64[stack + frame.vx_p] = t0
				t0 = mem64[mp + abi0.EditMesh.verts_y]
				mem64[stack + frame.vy_p] = t0
				t0 = mem64[mp + abi0.EditMesh.verts_z]
				mem64[stack + frame.vz_p] = t0
				r0 = abi0.REGI_OK

				match kind
					when FxKind.WAVE then
						// vz += amp * sin(freq * vx) (defaults: amp=0.25, freq=1.0)
						a0 = mem64[stack + frame.p0]
						a1 = fm.F64_ZERO
						invoke fm.cmp_eq
						if r0 ~= 0 then
							movi @t0, F64_0P25
							mem64[stack + frame.p0] = t0
						end
						a0 = mem64[stack + frame.p1]
						a1 = fm.F64_ZERO
						invoke fm.cmp_eq
						if r0 ~= 0 then
							movi @t0, fm.F64_ONE
							mem64[stack + frame.p1] = t0
						end
						idx = 0
						t0 = mem64[stack + frame.vcnt]
						while idx <u t0 do
							off_v = idx
							off_v <<= 3
							t1 = mem64[stack + frame.vx_p]
							a0 = mem64[t1 + off_v]
							a1 = mem64[stack + frame.p1]
							invoke fm.mul
							a0 := r0
							invoke fm.sin
							a0 := r0
							a1 = mem64[stack + frame.p0]
							invoke fm.mul
							t1 = mem64[stack + frame.vz_p]
							a1 = mem64[t1 + off_v]
							a0 := r0
							invoke fm.add
							t1 = mem64[stack + frame.vz_p]
							mem64[t1 + off_v] = r0
							idx += 1
							t0 = mem64[stack + frame.vcnt]
						end
						r0 = abi0.REGI_OK

					when FxKind.SWIRL then
						// XY rotation around origin by angle * max(0, 1 - r/radius) (defaults: angle=0.5, radius=2.0)
						a0 = mem64[stack + frame.p0]
						a1 = fm.F64_ZERO
						invoke fm.cmp_eq
						if r0 ~= 0 then
							movi @t0, fm.F64_HALF
							mem64[stack + frame.p0] = t0
						end
						a0 = mem64[stack + frame.p1]
						a1 = fm.F64_ZERO
						invoke fm.cmp_le
						if r0 ~= 0 then
							movi @t0, fm.F64_TWO
							mem64[stack + frame.p1] = t0
						end
						idx = 0
						t0 = mem64[stack + frame.vcnt]
						while idx <u t0 do
							off_v = idx
							off_v <<= 3
							t1 = mem64[stack + frame.vx_p]
							a0 = mem64[t1 + off_v]
							mem64[stack + frame.ftmp0] = a0
							t1 = mem64[stack + frame.vy_p]
							a1 = mem64[t1 + off_v]
							mem64[stack + frame.ftmp1] = a1

							invoke fm.hypot
							a0 := r0
							a1 = mem64[stack + frame.p1]
							invoke fm.div
							a1 = r0
							movi @a0, fm.F64_ONE
							invoke fm.sub
							a0 := r0
							a1 = fm.F64_ZERO
							invoke fm.max
							a0 := r0
							a1 = mem64[stack + frame.p0]
							invoke fm.mul
							tmp = r0

							a0 = tmp
							invoke fm.cos
							mem64[stack + frame.cos_a] = r0
							a0 = tmp
							invoke fm.sin
							mem64[stack + frame.sin_a] = r0

							// nx = px*cos - py*sin
							a0 = mem64[stack + frame.ftmp0]
							a1 = mem64[stack + frame.cos_a]
							invoke fm.mul
							mem64[stack + frame.ftmp2] = r0
							a0 = mem64[stack + frame.ftmp1]
							a1 = mem64[stack + frame.sin_a]
							invoke fm.mul
							a1 = r0
							a0 = mem64[stack + frame.ftmp2]
							invoke fm.sub
							tmp = r0

							// ny = px*sin + py*cos
							a0 = mem64[stack + frame.ftmp0]
							a1 = mem64[stack + frame.sin_a]
							invoke fm.mul
							mem64[stack + frame.ftmp2] = r0
							a0 = mem64[stack + frame.ftmp1]
							a1 = mem64[stack + frame.cos_a]
							invoke fm.mul
							a1 = r0
							a0 = mem64[stack + frame.ftmp2]
							invoke fm.add

							t1 = mem64[stack + frame.vx_p]
							mem64[t1 + off_v] = tmp
							t1 = mem64[stack + frame.vy_p]
							mem64[t1 + off_v] = r0

							idx += 1
							t0 = mem64[stack + frame.vcnt]
						end
						r0 = abi0.REGI_OK

					when FxKind.FLIP then
						// Mirror X (vx = -vx) + flip triangle winding (swap i1 <-> i2) to preserve outward normals & WT=ok
						idx = 0
						t0 = mem64[stack + frame.vcnt]
						while idx <u t0 do
							off_v = idx
							off_v <<= 3
							t1 = mem64[stack + frame.vx_p]
							a0 = mem64[t1 + off_v]
							invoke fm.neg
							t1 = mem64[stack + frame.vx_p]
							mem64[t1 + off_v] = r0
							idx += 1
							t0 = mem64[stack + frame.vcnt]
						end
						idx = 0
						t0 = mem64[stack + frame.tcnt]
						while idx <u t0 do
							off_v = idx
							off_v <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a1 = mem64[mp + abi0.EditMesh.tris_i2]
							t1 = mem32[a0 + off_v]
							tmp = mem32[a1 + off_v]
							mem32[a0 + off_v] = tmp:32
							mem32[a1 + off_v] = t1:32
							idx += 1
							t0 = mem64[stack + frame.tcnt]
						end
						r0 = abi0.REGI_OK

					when FxKind.PIXELATE then
						// Snap (x, y, z) to grid multiples of step = |p0| (default 0.1)
						a0 = mem64[stack + frame.p0]
						invoke fm.abs
						mem64[stack + frame.p0] = r0
						a0 := r0
						movi @a1, F64_1E_9
						invoke fm.cmp_le
						if r0 ~= 0 then
							movi @t0, F64_0P10
							mem64[stack + frame.p0] = t0
						end
						idx = 0
						t0 = mem64[stack + frame.vcnt]
						while idx <u t0 do
							off_v = idx
							off_v <<= 3
							// X
							t1 = mem64[stack + frame.vx_p]
							a0 = mem64[t1 + off_v]
							a1 = mem64[stack + frame.p0]
							invoke fm.div
							a0 := r0
							movi @a1, fm.F64_HALF
							invoke fm.add
							a0 := r0
							invoke fm.floor
							a0 := r0
							a1 = mem64[stack + frame.p0]
							invoke fm.mul
							t1 = mem64[stack + frame.vx_p]
							mem64[t1 + off_v] = r0
							// Y
							t1 = mem64[stack + frame.vy_p]
							a0 = mem64[t1 + off_v]
							a1 = mem64[stack + frame.p0]
							invoke fm.div
							a0 := r0
							movi @a1, fm.F64_HALF
							invoke fm.add
							a0 := r0
							invoke fm.floor
							a0 := r0
							a1 = mem64[stack + frame.p0]
							invoke fm.mul
							t1 = mem64[stack + frame.vy_p]
							mem64[t1 + off_v] = r0
							// Z
							t1 = mem64[stack + frame.vz_p]
							a0 = mem64[t1 + off_v]
							a1 = mem64[stack + frame.p0]
							invoke fm.div
							a0 := r0
							movi @a1, fm.F64_HALF
							invoke fm.add
							a0 := r0
							invoke fm.floor
							a0 := r0
							a1 = mem64[stack + frame.p0]
							invoke fm.mul
							t1 = mem64[stack + frame.vz_p]
							mem64[t1 + off_v] = r0

							idx += 1
							t0 = mem64[stack + frame.vcnt]
						end
						r0 = abi0.REGI_OK

					when FxKind.SHADOW then
						// Ground-plane / offset projection: vx += p0, vz = p1
						idx = 0
						t0 = mem64[stack + frame.vcnt]
						while idx <u t0 do
							off_v = idx
							off_v <<= 3
							t1 = mem64[stack + frame.vx_p]
							a0 = mem64[t1 + off_v]
							a1 = mem64[stack + frame.p0]
							invoke fm.add
							t1 = mem64[stack + frame.vx_p]
							mem64[t1 + off_v] = r0

							t1 = mem64[stack + frame.vz_p]
							a0 = mem64[stack + frame.p1]
							mem64[t1 + off_v] = a0
							idx += 1
							t0 = mem64[stack + frame.vcnt]
						end
						r0 = abi0.REGI_OK

					when FxKind.COLORIZE then
						// Tint mat_rgba RGB channels toward hue p1 by factor p0 (default 0.5), preserving alpha
						a0 = mem64[stack + frame.p0]
						a1 = fm.F64_ZERO
						invoke fm.cmp_gt
						if r0 == 0 then
							movi @t0, fm.F64_HALF
							mem64[stack + frame.p0] = t0
						else
							a0 = mem64[stack + frame.p0]
							movi @a1, fm.F64_ONE
							invoke fm.min
							mem64[stack + frame.p0] = r0
						end
						// Preserve alpha in bits [31:24]
						t0 = mem32[mp + abi0.EditMesh.mat_rgba]
						movi @t1, 0xFF000000
						t0 &= t1
						mem64[stack + frame.rgba_out] = t0

						// Channel 0 (R): target = 127.5 + 127.5*cos(p1)
						a0 = mem64[stack + frame.p1]
						invoke fm.cos
						a0 := r0
						movi @a1, F64_127P5
						invoke fm.mul
						a0 := r0
						movi @a1, F64_127P5
						invoke fm.add
						mem64[stack + frame.ftmp0] = r0
						t0 = mem32[mp + abi0.EditMesh.mat_rgba]
						t0 &= 0xFF
						a0 = t0
						invoke fm.from_i64
						a0 := r0
						a1 = mem64[stack + frame.ftmp0]
						a2 = mem64[stack + frame.p0]
						invoke fm.lerp
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.add
						mem64[stack + frame.ftmp0] = r0
						// NaN-safe clamp to [0.0, 255.0]: if !(v >= 0.0) v = 0.0; elseif v > 255.0 v = 255.0
						a1 = r0
						a0 = fm.F64_ZERO
						invoke fm.cmp_le
						if r0 == 0 then
							t0 = fm.F64_ZERO
							mem64[stack + frame.ftmp0] = t0
						else
							a0 = mem64[stack + frame.ftmp0]
							movi @a1, F64_255
							invoke fm.cmp_gt
							if r0 ~= 0 then
								movi @t0, F64_255
								mem64[stack + frame.ftmp0] = t0
							end
						end
						a0 = mem64[stack + frame.ftmp0]
						invoke fm.to_i64_trunc
						r0 &= 0xFF
						t0 = mem64[stack + frame.rgba_out]
						t0 |= r0
						mem64[stack + frame.rgba_out] = t0

						// Channel 1 (G): target = 127.5 + 127.5*cos(p1 - 2*pi/3)
						a0 = mem64[stack + frame.p1]
						movi @a1, F64_2PI_3
						invoke fm.sub
						a0 := r0
						invoke fm.cos
						a0 := r0
						movi @a1, F64_127P5
						invoke fm.mul
						a0 := r0
						movi @a1, F64_127P5
						invoke fm.add
						mem64[stack + frame.ftmp0] = r0
						t0 = mem32[mp + abi0.EditMesh.mat_rgba]
						t0 >>= 8
						t0 &= 0xFF
						a0 = t0
						invoke fm.from_i64
						a0 := r0
						a1 = mem64[stack + frame.ftmp0]
						a2 = mem64[stack + frame.p0]
						invoke fm.lerp
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.add
						mem64[stack + frame.ftmp0] = r0
						a1 = r0
						a0 = fm.F64_ZERO
						invoke fm.cmp_le
						if r0 == 0 then
							t0 = fm.F64_ZERO
							mem64[stack + frame.ftmp0] = t0
						else
							a0 = mem64[stack + frame.ftmp0]
							movi @a1, F64_255
							invoke fm.cmp_gt
							if r0 ~= 0 then
								movi @t0, F64_255
								mem64[stack + frame.ftmp0] = t0
							end
						end
						a0 = mem64[stack + frame.ftmp0]
						invoke fm.to_i64_trunc
						r0 &= 0xFF
						r0 <<= 8
						t0 = mem64[stack + frame.rgba_out]
						t0 |= r0
						mem64[stack + frame.rgba_out] = t0

						// Channel 2 (B): target = 127.5 + 127.5*cos(p1 - 4*pi/3)
						a0 = mem64[stack + frame.p1]
						movi @a1, F64_4PI_3
						invoke fm.sub
						a0 := r0
						invoke fm.cos
						a0 := r0
						movi @a1, F64_127P5
						invoke fm.mul
						a0 := r0
						movi @a1, F64_127P5
						invoke fm.add
						mem64[stack + frame.ftmp0] = r0
						t0 = mem32[mp + abi0.EditMesh.mat_rgba]
						t0 >>= 16
						t0 &= 0xFF
						a0 = t0
						invoke fm.from_i64
						a0 := r0
						a1 = mem64[stack + frame.ftmp0]
						a2 = mem64[stack + frame.p0]
						invoke fm.lerp
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.add
						mem64[stack + frame.ftmp0] = r0
						a1 = r0
						a0 = fm.F64_ZERO
						invoke fm.cmp_le
						if r0 == 0 then
							t0 = fm.F64_ZERO
							mem64[stack + frame.ftmp0] = t0
						else
							a0 = mem64[stack + frame.ftmp0]
							movi @a1, F64_255
							invoke fm.cmp_gt
							if r0 ~= 0 then
								movi @t0, F64_255
								mem64[stack + frame.ftmp0] = t0
							end
						end
						a0 = mem64[stack + frame.ftmp0]
						invoke fm.to_i64_trunc
						r0 &= 0xFF
						r0 <<= 16
						t0 = mem64[stack + frame.rgba_out]
						t0 |= r0
						mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
						r0 = abi0.REGI_OK

					when FxKind.GLOW then
						// Brighten mat_rgba RGB channels toward 255 by intensity p0 (default 0.5), preserving alpha
						a0 = mem64[stack + frame.p0]
						a1 = fm.F64_ZERO
						invoke fm.cmp_le
						if r0 ~= 0 then
							movi @t0, fm.F64_HALF
							mem64[stack + frame.p0] = t0
						else
							a0 = mem64[stack + frame.p0]
							movi @a1, fm.F64_ONE
							invoke fm.min
							mem64[stack + frame.p0] = r0
						end
						t0 = mem32[mp + abi0.EditMesh.mat_rgba]
						movi @t1, 0xFF000000
						t0 &= t1
						mem64[stack + frame.rgba_out] = t0

						// R, G, B channels via lerp(c, 255.0, intensity)
						// R [7:0]
						t0 = mem32[mp + abi0.EditMesh.mat_rgba]
						t0 &= 0xFF
						a0 = t0
						invoke fm.from_i64
						a0 := r0
						movi @a1, F64_255
						a2 = mem64[stack + frame.p0]
						invoke fm.lerp
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.add
						a0 := r0
						movi @a1, F64_255
						invoke fm.min
						a0 := r0
						invoke fm.to_i64_trunc
						t0 = mem64[stack + frame.rgba_out]
						t0 |= r0
						mem64[stack + frame.rgba_out] = t0

						// G [15:8]
						t0 = mem32[mp + abi0.EditMesh.mat_rgba]
						t0 >>= 8
						t0 &= 0xFF
						a0 = t0
						invoke fm.from_i64
						a0 := r0
						movi @a1, F64_255
						a2 = mem64[stack + frame.p0]
						invoke fm.lerp
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.add
						a0 := r0
						movi @a1, F64_255
						invoke fm.min
						a0 := r0
						invoke fm.to_i64_trunc
						r0 <<= 8
						t0 = mem64[stack + frame.rgba_out]
						t0 |= r0
						mem64[stack + frame.rgba_out] = t0

						// B [23:16]
						t0 = mem32[mp + abi0.EditMesh.mat_rgba]
						t0 >>= 16
						t0 &= 0xFF
						a0 = t0
						invoke fm.from_i64
						a0 := r0
						movi @a1, F64_255
						a2 = mem64[stack + frame.p0]
						invoke fm.lerp
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.add
						a0 := r0
						movi @a1, F64_255
						invoke fm.min
						a0 := r0
						invoke fm.to_i64_trunc
						r0 <<= 16
						t0 = mem64[stack + frame.rgba_out]
						t0 |= r0
						mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
						r0 = abi0.REGI_OK

					when FxKind.RIM then
						// Outward area-weighted vertex normal offset (default offset = 0.05)
						a0 = mem64[stack + frame.p0]
						a1 = fm.F64_ZERO
						invoke fm.cmp_eq
						if r0 ~= 0 then
							movi @t0, F64_0P05
							mem64[stack + frame.p0] = t0
						end
						t0 = mem64[stack + frame.vcnt]
						if t0 >u 0 then
							t1 = 24
							t0 *= t1
							t0 += 4095
							movi @t1, 0xFFFFFFFFFFFFF000
							t0 &= t1
							mem64[stack + frame.buf_sz] = t0
							a0 = t0
							invoke vm.alloc_rw
							if r0 == 0 then
								r0 = abi0.REGI_ERR_OOM
							else
								mem64[stack + frame.buf_p] = r0
								a0 := r0
								a1 = mem64[stack + frame.buf_sz]
								invoke mem.zero

								// Accumulate area-weighted face normals fn = cross(p1 - p0, p2 - p0)
								idx = 0
								t0 = mem64[stack + frame.tcnt]
								while idx <u t0 do
									off_v = idx
									off_v <<= 2
									t1 = mem64[mp + abi0.EditMesh.tris_i0]
									a0 = mem32[t1 + off_v]
									mem64[stack + frame.t_a] = a0
									t1 = mem64[mp + abi0.EditMesh.tris_i1]
									a0 = mem32[t1 + off_v]
									mem64[stack + frame.t_b] = a0
									t1 = mem64[mp + abi0.EditMesh.tris_i2]
									a0 = mem32[t1 + off_v]
									mem64[stack + frame.t_c] = a0

									// e1 = p_b - p_a
									t0 = mem64[stack + frame.t_b]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vx_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e1
									mem64[a2 + 0] = r0

									t0 = mem64[stack + frame.t_b]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vy_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e1
									mem64[a2 + 8] = r0

									t0 = mem64[stack + frame.t_b]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vz_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e1
									mem64[a2 + 16] = r0

									// e2 = p_c - p_a
									t0 = mem64[stack + frame.t_c]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vx_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e2
									mem64[a2 + 0] = r0

									t0 = mem64[stack + frame.t_c]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vy_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e2
									mem64[a2 + 8] = r0

									t0 = mem64[stack + frame.t_c]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vz_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e2
									mem64[a2 + 16] = r0

									addr_stack @a0, frame.e1
									addr_stack @a1, frame.e2
									addr_stack @a2, frame.fn
									invoke fm.vec3_cross

									// Accumulate fn into vn[t_a], vn[t_b], vn[t_c]
									tmp = 0
									while tmp <u 3 do
										if tmp == 0 then
											t0 = mem64[stack + frame.t_a]
										elseif tmp == 1 then
											t0 = mem64[stack + frame.t_b]
										else
											t0 = mem64[stack + frame.t_c]
										end
										t1 = 24
										t0 *= t1
										t1 = mem64[stack + frame.buf_p]
										t0 += t1
										a0 = t0
										a1 = t0
										addr_stack @a2, frame.fn
										invoke fm.vec3_add
										tmp += 1
									end

									idx += 1
									t0 = mem64[stack + frame.tcnt]
								end

								// Normalize vertex normals & displace vertices along outward normal
								idx = 0
								t0 = mem64[stack + frame.vcnt]
								while idx <u t0 do
									t1 = 24
									a0 = idx
									a0 *= t1
									t1 = mem64[stack + frame.buf_p]
									a0 += t1
									tmp = a0
									a1 = a0
									invoke fm.vec3_norm

									off_v = idx
									off_v <<= 3
									a0 = mem64[tmp + 0]
									a1 = mem64[stack + frame.p0]
									invoke fm.mul
									t1 = mem64[stack + frame.vx_p]
									a1 = mem64[t1 + off_v]
									a0 := r0
									invoke fm.add
									t1 = mem64[stack + frame.vx_p]
									mem64[t1 + off_v] = r0

									a0 = mem64[tmp + 8]
									a1 = mem64[stack + frame.p0]
									invoke fm.mul
									t1 = mem64[stack + frame.vy_p]
									a1 = mem64[t1 + off_v]
									a0 := r0
									invoke fm.add
									t1 = mem64[stack + frame.vy_p]
									mem64[t1 + off_v] = r0

									a0 = mem64[tmp + 16]
									a1 = mem64[stack + frame.p0]
									invoke fm.mul
									t1 = mem64[stack + frame.vz_p]
									a1 = mem64[t1 + off_v]
									a0 := r0
									invoke fm.add
									t1 = mem64[stack + frame.vz_p]
									mem64[t1 + off_v] = r0

									idx += 1
									t0 = mem64[stack + frame.vcnt]
								end

								a0 = mem64[stack + frame.buf_p]
								a1 = mem64[stack + frame.buf_sz]
								invoke vm.free
								r0 = abi0.REGI_OK
							end
						else
							r0 = abi0.REGI_OK
						end

					else
						// FxKind.BLUR: 1-step Laplacian vertex smooth (factor = p0 > 0 ? min(p0,1) : 0.5)
						a0 = mem64[stack + frame.p0]
						a1 = fm.F64_ZERO
						invoke fm.cmp_le
						if r0 ~= 0 then
							movi @t0, fm.F64_HALF
							mem64[stack + frame.p0] = t0
						else
							a0 = mem64[stack + frame.p0]
							movi @a1, fm.F64_ONE
							invoke fm.min
							mem64[stack + frame.p0] = r0
						end
						t0 = mem64[stack + frame.vcnt]
						if t0 >u 0 then
							// Single buffer: sum_xyz[vcnt * 24 B] followed by deg[vcnt * 4 B]
							t1 = 28
							t0 *= t1
							t0 += 4095
							movi @t1, 0xFFFFFFFFFFFFF000
							t0 &= t1
							mem64[stack + frame.buf_sz] = t0
							a0 = t0
							invoke vm.alloc_rw
							if r0 == 0 then
								r0 = abi0.REGI_ERR_OOM
							else
								mem64[stack + frame.buf_p] = r0
								t0 = mem64[stack + frame.vcnt]
								t1 = 24
								t0 *= t1
								t0 += r0
								mem64[stack + frame.deg_p] = t0

								a0 := r0
								a1 = mem64[stack + frame.buf_sz]
								invoke mem.zero

								// Accumulate neighbor positions over every triangle (a,b,c)
								idx = 0
								t0 = mem64[stack + frame.tcnt]
								while idx <u t0 do
									off_v = idx
									off_v <<= 2
									t1 = mem64[mp + abi0.EditMesh.tris_i0]
									a0 = mem32[t1 + off_v]
									mem64[stack + frame.t_a] = a0
									t1 = mem64[mp + abi0.EditMesh.tris_i1]
									a0 = mem32[t1 + off_v]
									mem64[stack + frame.t_b] = a0
									t1 = mem64[mp + abi0.EditMesh.tris_i2]
									a0 = mem32[t1 + off_v]
									mem64[stack + frame.t_c] = a0

									// Load pa -> e1, pb -> e2, pc -> fn
									t0 = mem64[stack + frame.t_a]
									t0 <<= 3
									t1 = mem64[stack + frame.vx_p]
									a0 = mem64[t1 + t0]
									addr_stack @a2, frame.e1
									mem64[a2 + 0] = a0
									t1 = mem64[stack + frame.vy_p]
									a0 = mem64[t1 + t0]
									mem64[a2 + 8] = a0
									t1 = mem64[stack + frame.vz_p]
									a0 = mem64[t1 + t0]
									mem64[a2 + 16] = a0

									t0 = mem64[stack + frame.t_b]
									t0 <<= 3
									t1 = mem64[stack + frame.vx_p]
									a0 = mem64[t1 + t0]
									addr_stack @a2, frame.e2
									mem64[a2 + 0] = a0
									t1 = mem64[stack + frame.vy_p]
									a0 = mem64[t1 + t0]
									mem64[a2 + 8] = a0
									t1 = mem64[stack + frame.vz_p]
									a0 = mem64[t1 + t0]
									mem64[a2 + 16] = a0

									t0 = mem64[stack + frame.t_c]
									t0 <<= 3
									t1 = mem64[stack + frame.vx_p]
									a0 = mem64[t1 + t0]
									addr_stack @a2, frame.fn
									mem64[a2 + 0] = a0
									t1 = mem64[stack + frame.vy_p]
									a0 = mem64[t1 + t0]
									mem64[a2 + 8] = a0
									t1 = mem64[stack + frame.vz_p]
									a0 = mem64[t1 + t0]
									mem64[a2 + 16] = a0

									// sum[a] += pb + pc; deg[a] += 2
									t0 = mem64[stack + frame.t_a]
									t1 = 24
									t0 *= t1
									t1 = mem64[stack + frame.buf_p]
									t0 += t1
									tmp = t0
									a0 = tmp
									a1 = tmp
									addr_stack @a2, frame.e2
									invoke fm.vec3_add
									a0 = tmp
									a1 = tmp
									addr_stack @a2, frame.fn
									invoke fm.vec3_add
									t0 = mem64[stack + frame.t_a]
									t0 <<= 2
									t1 = mem64[stack + frame.deg_p]
									a0 = mem32[t1 + t0]
									a0 += 2
									mem32[t1 + t0] = a0:32

									// sum[b] += pa + pc; deg[b] += 2
									t0 = mem64[stack + frame.t_b]
									t1 = 24
									t0 *= t1
									t1 = mem64[stack + frame.buf_p]
									t0 += t1
									tmp = t0
									a0 = tmp
									a1 = tmp
									addr_stack @a2, frame.e1
									invoke fm.vec3_add
									a0 = tmp
									a1 = tmp
									addr_stack @a2, frame.fn
									invoke fm.vec3_add
									t0 = mem64[stack + frame.t_b]
									t0 <<= 2
									t1 = mem64[stack + frame.deg_p]
									a0 = mem32[t1 + t0]
									a0 += 2
									mem32[t1 + t0] = a0:32

									// sum[c] += pa + pb; deg[c] += 2
									t0 = mem64[stack + frame.t_c]
									t1 = 24
									t0 *= t1
									t1 = mem64[stack + frame.buf_p]
									t0 += t1
									tmp = t0
									a0 = tmp
									a1 = tmp
									addr_stack @a2, frame.e1
									invoke fm.vec3_add
									a0 = tmp
									a1 = tmp
									addr_stack @a2, frame.e2
									invoke fm.vec3_add
									t0 = mem64[stack + frame.t_c]
									t0 <<= 2
									t1 = mem64[stack + frame.deg_p]
									a0 = mem32[t1 + t0]
									a0 += 2
									mem32[t1 + t0] = a0:32

									idx += 1
									t0 = mem64[stack + frame.tcnt]
								end

								// Blend each vertex toward neighbor average: pos = lerp(pos, sum/deg, factor)
								idx = 0
								t0 = mem64[stack + frame.vcnt]
								while idx <u t0 do
									t1 = idx
									t1 <<= 2
									a0 = mem64[stack + frame.deg_p]
									a0 = mem32[a0 + t1]
									if a0 >u 0 then
										invoke fm.from_i64
										mem64[stack + frame.ftmp0] = r0 // deg_f64

										t1 = 24
										tmp = idx
										tmp *= t1
										t1 = mem64[stack + frame.buf_p]
										tmp += t1
										off_v = idx
										off_v <<= 3

										// X
										a0 = mem64[tmp + 0]
										a1 = mem64[stack + frame.ftmp0]
										invoke fm.div
										a1 = r0
										t1 = mem64[stack + frame.vx_p]
										a0 = mem64[t1 + off_v]
										a2 = mem64[stack + frame.p0]
										invoke fm.lerp
										t1 = mem64[stack + frame.vx_p]
										mem64[t1 + off_v] = r0

										// Y
										a0 = mem64[tmp + 8]
										a1 = mem64[stack + frame.ftmp0]
										invoke fm.div
										a1 = r0
										t1 = mem64[stack + frame.vy_p]
										a0 = mem64[t1 + off_v]
										a2 = mem64[stack + frame.p0]
										invoke fm.lerp
										t1 = mem64[stack + frame.vy_p]
										mem64[t1 + off_v] = r0

										// Z
										a0 = mem64[tmp + 16]
										a1 = mem64[stack + frame.ftmp0]
										invoke fm.div
										a1 = r0
										t1 = mem64[stack + frame.vz_p]
										a0 = mem64[t1 + off_v]
										a2 = mem64[stack + frame.p0]
										invoke fm.lerp
										t1 = mem64[stack + frame.vz_p]
										mem64[t1 + off_v] = r0
									end
									idx += 1
									t0 = mem64[stack + frame.vcnt]
								end

								a0 = mem64[stack + frame.buf_p]
								a1 = mem64[stack + frame.buf_sz]
								invoke vm.free
								r0 = abi0.REGI_OK
							end
						else
							r0 = abi0.REGI_OK
						end
				end
			end
		end
		ret
	end

end
