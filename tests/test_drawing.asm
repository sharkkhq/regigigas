// tests/test_drawing.asm — Dual-Arch Verification of M7d Grease Pencil v3 / Drawing Engine:
//   9 Drawing FX, Variable-Radius 3D Bishop RMF Tube Sweep (Open Capped & Closed Genus-1 Torus),
//   Wave & Swirl Deformations, and Watertight Closed Fill Extrusion

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/crypto/blake3.hydro" as blake3
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l3_domain/drawing/drawing.asm" as drw

// Exact IEEE-754 f64 test constants
F64_NEG_1P5  = 0xBFF8000000000000   // -1.5
F64_NEG_1P0  = 0xBFF0000000000000   // -1.0
F64_NEG_0P6  = 0xBFE3333333333333   // -0.6
F64_NEG_0P5  = 0xBFE0000000000000   // -0.5
F64_0P08     = 0x3FB47AE147AE147B   //  0.08
F64_0P14     = 0x3FC1EB851EB851EC   //  0.14
F64_0P15     = 0x3FC3333333333333   //  0.15
F64_0P20     = 0x3FC999999999999A   //  0.20
F64_0P22     = 0x3FCC28F5C28F5C29   //  0.22
F64_0P25     = 0x3FD0000000000000   //  0.25
F64_0P50     = 0x3FE0000000000000   //  0.50
F64_0P60     = 0x3FE3333333333333   //  0.60
F64_0P90     = 0x3FECCCCCCCCCCCCD   //  0.90
F64_1P50     = 0x3FF8000000000000   //  1.50
F64_2P50     = 0x4004000000000000   //  2.50

TEST_RGBA    = 0xFF3388EE

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract _set_draw_pt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.t0, flags
	stack_max 0
	stack_net 0
end

contract _check_wt_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// _set_draw_pt(arg0=*DrawPoint pt, arg1=x, arg2=y, arg3=z, arg4=rad)
align 4
_set_draw_pt:
	do
		let pt @ abi.arg0, px @ abi.arg1, py @ abi.arg2, pz @ abi.arg3, prad @ abi.arg4
		let t0 @ abi.t0
		mem64[pt + drw.DrawPoint.x] = px
		mem64[pt + drw.DrawPoint.y] = py
		mem64[pt + drw.DrawPoint.z] = pz
		mem64[pt + drw.DrawPoint.radius] = prad
		movi @t0, fm.F64_ONE
		mem64[pt + drw.DrawPoint.opacity] = t0
		mem64[pt + drw.DrawPoint.strength] = t0
		ret
	end

// _check_wt_mesh(arg0=*EditMesh m, arg1=*MeshInvariants inv, arg2=expected_genus) -> ret0=0 if OK else nonzero
align 4
_check_wt_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, align 16
			let inv @ abi.s0, exp_g @ abi.s1
			inv = a1
			exp_g = a2

			invoke em.compute_invariants
			if r0 ~= 0 then
				r0 = 10
			else
				t0 = mem32[inv + abi0.MeshInvariants.watertight]
				if t0 ~= 1 then
					r0 = 11
				else
					t0 = mem32[inv + abi0.MeshInvariants.nm_edges]
					if t0 ~= 0 then
						r0 = 12
					else
						t0 = mem32[inv + abi0.MeshInvariants.b_edges]
						if t0 ~= 0 then
							r0 = 13
						else
							a0 = mem64[inv + abi0.MeshInvariants.volume]
							a1 = fm.F64_ZERO
							invoke fm.cmp_gt
							if r0 == 0 then
								r0 = 14
							else
								t0 = mem32[inv + abi0.MeshInvariants.genus]
								if t0 ~= exp_g then
									r0 = 15
								else
									r0 = 0
								end
							end
						end
					end
				end
			end
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(dtheta: u64, ang: u64, vx: u64, vy: u64, err: u64, xyzr: u64[20], old_v: u64), align 16
			let st @ abi.s0, pts @ abi.s1, msh @ abi.s2, inv @ abi.s3, idx @ abi.s4
			addr @st, g_stroke
			addr @pts, g_pts
			addr @msh, g_mesh
			addr @inv, g_inv
			t0 = 0
			mem64[stack + frame.err] = t0

			// ---- Test 1: drawing_fx_count() == 9 ----
			invoke drw.fx_count
			if r0 ~= 9 then
				t0 = 1
				mem64[stack + frame.err] = t0
			end

			// ---- Test 2: 7-point 3D S-curve variable-radius stroke + Wave FX + Bishop RMF Tube ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = st
				a1 = drw.DrawStroke.SIZE
				invoke mem.zero
				mem64[st + drw.DrawStroke.pts_ptr] = pts
				t0 = 7
				mem32[st + drw.DrawStroke.pt_count] = t0:32
				movi @t0, TEST_RGBA
				mem32[st + drw.DrawStroke.mat_rgba] = t0:32
				t0 = 0                  // default sides == 0 -> must default to 8
				mem32[st + drw.DrawStroke.sides] = t0:32
				t0 = 0
				mem32[st + drw.DrawStroke.closed] = t0:32

				// Point 0: (-1.5, 0.0, 0.0), r = 0.08
				a0 = pts
				movi @a1, F64_NEG_1P5
				a2 = fm.F64_ZERO
				a3 = fm.F64_ZERO
				movi @a4, F64_0P08
				invoke _set_draw_pt

				// Point 1: (-1.0, 0.5, 0.0), r = 0.14
				a0 = pts
				a0 += 48
				movi @a1, F64_NEG_1P0
				movi @a2, F64_0P50
				a3 = fm.F64_ZERO
				movi @a4, F64_0P14
				invoke _set_draw_pt

				// Point 2: (-0.5, 0.6, 0.0), r = 0.20
				a0 = pts
				a0 += 96
				movi @a1, F64_NEG_0P5
				movi @a2, F64_0P60
				a3 = fm.F64_ZERO
				movi @a4, F64_0P20
				invoke _set_draw_pt

				// Point 3 (inflection): (0.0, 0.0, 0.0), r = 0.22
				a0 = pts
				a0 += 144
				a1 = fm.F64_ZERO
				a2 = fm.F64_ZERO
				a3 = fm.F64_ZERO
				movi @a4, F64_0P22
				invoke _set_draw_pt

				// Point 4: (0.5, -0.6, 0.0), r = 0.20
				a0 = pts
				a0 += 192
				movi @a1, F64_0P50
				movi @a2, F64_NEG_0P6
				a3 = fm.F64_ZERO
				movi @a4, F64_0P20
				invoke _set_draw_pt

				// Point 5: (1.0, -0.5, 0.0), r = 0.14
				a0 = pts
				a0 += 240
				movi @a1, fm.F64_ONE
				movi @a2, F64_NEG_0P5
				a3 = fm.F64_ZERO
				movi @a4, F64_0P14
				invoke _set_draw_pt

				// Point 6: (1.5, 0.0, 0.0), r = 0.08
				a0 = pts
				a0 += 288
				movi @a1, F64_1P50
				a2 = fm.F64_ZERO
				a3 = fm.F64_ZERO
				movi @a4, F64_0P08
				invoke _set_draw_pt

				// Apply Wave FX: dz = 0.25 * sin(0.9 * idx)
				a0 = st
				movi @a1, F64_0P25
				movi @a2, F64_0P90
				invoke drw.fx_wave

				// Confirm Wave FX actually displaced point 1 along Z
				t0 = pts
				t0 += 48
				a0 = mem64[t0 + drw.DrawPoint.z]
				a1 = fm.F64_ZERO
				invoke fm.cmp_eq
				if r0 ~= 0 then
					t0 = 2
					mem64[stack + frame.err] = t0
				else
					// Sweep open variable-radius tube via Bishop RMF
					a0 = st
					a1 = msh
					invoke drw.stroke_to_mesh
					if r0 ~= 0 then
						t0 = 3
						mem64[stack + frame.err] = t0
					else
						// Verify mat_rgba copied to out_mesh
						t0 = mem32[msh + abi0.EditMesh.mat_rgba]
						movi @t1, TEST_RGBA
						if t0 ~= t1 then
							t0 = 4
							mem64[stack + frame.err] = t0
						else
							a0 = msh
							a1 = inv
							a2 = 0              // open capped tube -> genus == 0
							invoke _check_wt_mesh
							if r0 ~= 0 then
								r0 += 20
								mem64[stack + frame.err] = r0
							else
								// 7 rings * 8 sides + 2 caps = 58 verts, 2*7*8 = 112 tris
								t0 = mem32[inv + abi0.MeshInvariants.v_count]
								t1 = mem32[inv + abi0.MeshInvariants.f_count]
								if t0 ~= 58 then
									t0 = 26
									mem64[stack + frame.err] = t0
								elseif t1 ~= 112 then
									t0 = 27
									mem64[stack + frame.err] = t0
								end
							end
						end
						a0 = msh
						invoke em.free
					end
				end
			end

			// ---- Test 3: 12-point closed circular stroke -> genus == 1 torus loop ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = st
				a1 = drw.DrawStroke.SIZE
				invoke mem.zero
				mem64[st + drw.DrawStroke.pts_ptr] = pts
				t0 = 12
				mem32[st + drw.DrawStroke.pt_count] = t0:32
				movi @t0, TEST_RGBA
				mem32[st + drw.DrawStroke.mat_rgba] = t0:32
				t0 = 8
				mem32[st + drw.DrawStroke.sides] = t0:32
				t0 = 1
				mem32[st + drw.DrawStroke.closed] = t0:32

				// dtheta = TAU / 12
				a0 = 12
				invoke fm.from_i64
				a1 = r0
				movi @a0, fm.F64_TAU
				invoke fm.div
				mem64[stack + frame.dtheta] = r0

				idx = 0
				while idx <u 12 do
					a0 = idx
					invoke fm.from_i64
					a0 := r0
					a1 = mem64[stack + frame.dtheta]
					invoke fm.mul
					mem64[stack + frame.ang] = r0

					a0 := r0
					invoke fm.cos
					a0 := r0
					movi @a1, fm.F64_TWO
					invoke fm.mul
					mem64[stack + frame.vx] = r0

					a0 = mem64[stack + frame.ang]
					invoke fm.sin
					a0 := r0
					movi @a1, fm.F64_TWO
					invoke fm.mul
					mem64[stack + frame.vy] = r0

					t0 = idx
					t1 = drw.DrawPoint.SIZE
					t0 *= t1
					t0 += pts
					a0 = t0
					a1 = mem64[stack + frame.vx]
					a2 = mem64[stack + frame.vy]
					a3 = fm.F64_ZERO
					movi @a4, F64_0P15
					invoke _set_draw_pt

					idx += 1
				end

				a0 = st
				a1 = msh
				invoke drw.stroke_to_mesh
				if r0 ~= 0 then
					t0 = 5
					mem64[stack + frame.err] = t0
				else
					a0 = msh
					a1 = inv
					a2 = 1                  // closed loop tube -> genus == 1!
					invoke _check_wt_mesh
					if r0 ~= 0 then
						r0 += 40
						mem64[stack + frame.err] = r0
					else
						// 12 rings * 8 sides = 96 verts, 2*12*8 = 192 tris
						t0 = mem32[inv + abi0.MeshInvariants.v_count]
						t1 = mem32[inv + abi0.MeshInvariants.f_count]
						if t0 ~= 96 then
							t0 = 46
							mem64[stack + frame.err] = t0
						elseif t1 ~= 192 then
							t0 = 47
							mem64[stack + frame.err] = t0
						end
					end
					a0 = msh
					invoke em.free
				end
			end

			// ---- Test 4: 6-point closed hexagon + Swirl FX + Solid Fill Extrusion (thickness=0.2) ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = st
				a1 = drw.DrawStroke.SIZE
				invoke mem.zero
				mem64[st + drw.DrawStroke.pts_ptr] = pts
				t0 = 6
				mem32[st + drw.DrawStroke.pt_count] = t0:32
				movi @t0, TEST_RGBA
				mem32[st + drw.DrawStroke.mat_rgba] = t0:32
				t0 = 1
				mem32[st + drw.DrawStroke.closed] = t0:32

				// dtheta = TAU / 6
				a0 = 6
				invoke fm.from_i64
				a1 = r0
				movi @a0, fm.F64_TAU
				invoke fm.div
				mem64[stack + frame.dtheta] = r0

				idx = 0
				while idx <u 6 do
					a0 = idx
					invoke fm.from_i64
					a0 := r0
					a1 = mem64[stack + frame.dtheta]
					invoke fm.mul
					mem64[stack + frame.ang] = r0

					a0 := r0
					invoke fm.cos
					mem64[stack + frame.vx] = r0

					a0 = mem64[stack + frame.ang]
					invoke fm.sin
					mem64[stack + frame.vy] = r0

					t0 = idx
					t1 = drw.DrawPoint.SIZE
					t0 *= t1
					t0 += pts
					a0 = t0
					a1 = mem64[stack + frame.vx]
					a2 = mem64[stack + frame.vy]
					a3 = fm.F64_ZERO
					movi @a4, F64_0P15
					invoke _set_draw_pt

					idx += 1
				end

				// Apply Swirl FX: angle = 0.6 rad, radius = 2.5
				a0 = st
				movi @a1, F64_0P60
				movi @a2, F64_2P50
				invoke drw.fx_swirl

				// Confirm Swirl FX actually rotated point 0 (initial y == 0.0 -> nonzero)
				a0 = mem64[pts + drw.DrawPoint.y]
				a1 = fm.F64_ZERO
				invoke fm.cmp_eq
				if r0 ~= 0 then
					t0 = 6
					mem64[stack + frame.err] = t0
				else
					// Extrude closed fill slab with thickness = 0.2
					a0 = st
					a1 = msh
					movi @a2, F64_0P20
					invoke drw.fill_to_mesh
					if r0 ~= 0 then
						t0 = 7
						mem64[stack + frame.err] = t0
					else
						a0 = msh
						a1 = inv
						a2 = 0              // solid fill slab -> genus == 0
						invoke _check_wt_mesh
						if r0 ~= 0 then
							r0 += 60
							mem64[stack + frame.err] = r0
						else
							// 2*6 + 2 = 14 verts, 4*6 = 24 tris
							t0 = mem32[inv + abi0.MeshInvariants.v_count]
							t1 = mem32[inv + abi0.MeshInvariants.f_count]
							if t0 ~= 14 then
								t0 = 66
								mem64[stack + frame.err] = t0
							elseif t1 ~= 24 then
								t0 = 67
								mem64[stack + frame.err] = t0
							end
						end
						a0 = msh
						invoke em.free
					end
				end
			end

			// ---- Test 5: Invalid-input error boundary checks ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				t0 = 1
				mem32[st + drw.DrawStroke.pt_count] = t0:32
				a0 = st
				a1 = msh
				invoke drw.stroke_to_mesh
				t1 = abi0.REGI_ERR_INVAL
				if r0 ~= t1 then
					t0 = 70
					mem64[stack + frame.err] = t0
				else
					t0 = 2
					mem32[st + drw.DrawStroke.pt_count] = t0:32
					a0 = st
					a1 = msh
					movi @a2, F64_0P20
					invoke drw.fill_to_mesh
					t1 = abi0.REGI_ERR_INVAL
					if r0 ~= t1 then
						t0 = 71
						mem64[stack + frame.err] = t0
					end
				end
			end

			// ---- Test 6: points_to_stroke_mesh on custom 5-pt 3D curve (x,y,z,r) -> WT=1, NM=0, B=0 ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				addr_stack @t0, frame.xyzr
				// pt0: (-1.5, 0.0, 0.0, 0.14)
				movi @t1, F64_NEG_1P5
				mem64[t0 + 0] = t1
				t1 = fm.F64_ZERO
				mem64[t0 + 8] = t1
				mem64[t0 + 16] = t1
				movi @t1, F64_0P14
				mem64[t0 + 24] = t1
				// pt1: (-0.5, 0.5, 0.25, 0.20)
				movi @t1, F64_NEG_0P5
				mem64[t0 + 32] = t1
				movi @t1, F64_0P50
				mem64[t0 + 40] = t1
				movi @t1, F64_0P25
				mem64[t0 + 48] = t1
				movi @t1, F64_0P20
				mem64[t0 + 56] = t1
				// pt2: (0.0, 0.6, 0.50, 0.22)
				t1 = fm.F64_ZERO
				mem64[t0 + 64] = t1
				movi @t1, F64_0P60
				mem64[t0 + 72] = t1
				movi @t1, F64_0P50
				mem64[t0 + 80] = t1
				movi @t1, F64_0P22
				mem64[t0 + 88] = t1
				// pt3: (0.5, -0.5, 0.25, 0.20)
				movi @t1, F64_0P50
				mem64[t0 + 96] = t1
				movi @t1, F64_NEG_0P5
				mem64[t0 + 104] = t1
				movi @t1, F64_0P25
				mem64[t0 + 112] = t1
				movi @t1, F64_0P20
				mem64[t0 + 120] = t1
				// pt4: (1.5, 0.0, 0.0, 0.14)
				movi @t1, F64_1P50
				mem64[t0 + 128] = t1
				t1 = fm.F64_ZERO
				mem64[t0 + 136] = t1
				mem64[t0 + 144] = t1
				movi @t1, F64_0P14
				mem64[t0 + 152] = t1

				addr_stack @a0, frame.xyzr
				a1 = 5
				a2 = 0
				a3 = 8
				a4 = msh
				invoke drw.points_to_stroke_mesh
				if r0 ~= 0 then
					t0 = 72
					mem64[stack + frame.err] = t0
				else
					a0 = msh
					a1 = inv
					a2 = 0
					invoke _check_wt_mesh
					if r0 ~= 0 then
						r0 += 80
						mem64[stack + frame.err] = r0
					end
					a0 = msh
					invoke em.free
				end
			end

			// ---- Test 7: All 9 apply_fx Ops on EditMesh ----
			// 7a. WAVE + SWIRL + RIM + BLUR (topology-preserving WT=1 checks!)
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = msh
				movi @a1, fm.F64_TWO
				movi @a2, fm.F64_TWO
				movi @a3, fm.F64_TWO
				invoke em.make_box

				// WAVE
				a0 = msh
				a1 = drw.FxKind.WAVE
				movi @a2, F64_0P25
				movi @a3, fm.F64_ONE
				invoke drw.apply_fx
				if r0 ~= 0 then
					t0 = 100
					mem64[stack + frame.err] = t0
				else
					a0 = msh
					a1 = inv
					a2 = 0
					invoke _check_wt_mesh
					if r0 ~= 0 then
						t0 = 101
						mem64[stack + frame.err] = t0
					else
						// SWIRL
						a0 = msh
						a1 = drw.FxKind.SWIRL
						movi @a2, F64_0P50
						movi @a3, F64_2P50
						invoke drw.apply_fx
						a0 = msh
						a1 = inv
						a2 = 0
						invoke _check_wt_mesh
						if r0 ~= 0 then
							t0 = 102
							mem64[stack + frame.err] = t0
						end
					end
				end
				a0 = msh
				invoke em.free
			end

			// 7b. RIM (strictly inflates box vol > 8.0, WT=1) & BLUR (Laplacian smooth shrinks box vol < 8.0, WT=1)
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = msh
				movi @a1, fm.F64_TWO
				movi @a2, fm.F64_TWO
				movi @a3, fm.F64_TWO
				invoke em.make_box

				a0 = msh
				a1 = drw.FxKind.RIM
				movi @a2, F64_0P25
				a3 = 0
				invoke drw.apply_fx
				a0 = msh
				a1 = inv
				a2 = 0
				invoke _check_wt_mesh
				if r0 ~= 0 then
					t0 = 103
					mem64[stack + frame.err] = t0
				else
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, 0x4020000000000000 // 8.0
					invoke fm.cmp_gt
					if r0 == 0 then
						t0 = 104
						mem64[stack + frame.err] = t0
					end
				end
				a0 = msh
				invoke em.free
			end

			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = msh
				movi @a1, fm.F64_TWO
				movi @a2, fm.F64_TWO
				movi @a3, fm.F64_TWO
				invoke em.make_box

				a0 = msh
				a1 = drw.FxKind.BLUR
				movi @a2, F64_0P50
				a3 = 0
				invoke drw.apply_fx
				a0 = msh
				a1 = inv
				a2 = 0
				invoke _check_wt_mesh
				if r0 ~= 0 then
					t0 = 105
					mem64[stack + frame.err] = t0
				else
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, 0x4020000000000000 // 8.0
					invoke fm.cmp_lt
					if r0 == 0 then
						t0 = 106
						mem64[stack + frame.err] = t0
					end
				end
				a0 = msh
				invoke em.free
			end

			// 7c. FLIP (mirror X + flip winding -> bbox_max_x < 0 & WT=1, positive volume!)
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = msh
				movi @a1, fm.F64_TWO
				movi @a2, fm.F64_TWO
				movi @a3, fm.F64_TWO
				invoke em.make_box
				a0 = msh
				movi @a1, F64_2P50          // move to +2.5 -> x in [1.5, 3.5]
				a2 = 0
				a3 = 0
				invoke em.move

				a0 = msh
				a1 = drw.FxKind.FLIP
				a2 = 0
				a3 = 0
				invoke drw.apply_fx
				a0 = msh
				a1 = inv
				a2 = 0
				invoke _check_wt_mesh
				if r0 ~= 0 then
					t0 = 107
					mem64[stack + frame.err] = t0
				else
					a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
					a1 = fm.F64_ZERO
					invoke fm.cmp_lt
					if r0 == 0 then
						t0 = 108
						mem64[stack + frame.err] = t0
					end
				end
				a0 = msh
				invoke em.free
			end

			// 7d. PIXELATE, SHADOW, COLORIZE, GLOW & invalid fx_kind
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = msh
				movi @a1, fm.F64_TWO
				movi @a2, fm.F64_TWO
				movi @a3, fm.F64_TWO
				invoke em.make_box
				a0 = msh
				movi @a1, F64_0P08          // shift x by +0.08 -> verts at -0.92, +1.08
				a2 = 0
				a3 = 0
				invoke em.move

				// PIXELATE step=0.5 snaps -0.92 -> -1.0, +1.08 -> +1.0
				a0 = msh
				a1 = drw.FxKind.PIXELATE
				movi @a2, F64_0P50
				a3 = 0
				invoke drw.apply_fx
				a0 = msh
				a1 = inv
				invoke em.compute_aabb
				a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
				movi @t1, fm.F64_ONE
				if a0 ~= t1 then
					t0 = 109
					mem64[stack + frame.err] = t0
				else
					// COLORIZE changes mat_rgba while keeping alpha == 0xFF
					t1 = mem32[msh + abi0.EditMesh.mat_rgba]
					mem64[stack + frame.old_v] = t1
					a0 = msh
					a1 = drw.FxKind.COLORIZE
					movi @a2, F64_0P50
					a3 = 0
					invoke drw.apply_fx
					t0 = mem32[msh + abi0.EditMesh.mat_rgba]
					t1 = mem64[stack + frame.old_v]
					if t0 == t1 then
						t0 = 110
						mem64[stack + frame.err] = t0
					else
						// GLOW brightens dark 0xFF404040 -> R > 0x40
						movi @t1, 0xFF404040
						mem32[msh + abi0.EditMesh.mat_rgba] = t1:32
						a0 = msh
						a1 = drw.FxKind.GLOW
						movi @a2, F64_0P50
						a3 = 0
						invoke drw.apply_fx
						t0 = mem32[msh + abi0.EditMesh.mat_rgba]
						t1 = t0
						t1 &= 0xFF
						if t1 <=u 0x40 then
							t0 = 111
							mem64[stack + frame.err] = t0
						else
							// SHADOW projects onto ground_z = -1.5 with offset_x = 0.5
							a0 = msh
							a1 = drw.FxKind.SHADOW
							movi @a2, F64_0P50
							movi @a3, F64_NEG_1P5
							invoke drw.apply_fx
							a0 = msh
							a1 = inv
							invoke em.compute_aabb
							a0 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
							movi @t1, F64_NEG_1P5
							if a0 ~= t1 then
								t0 = 112
								mem64[stack + frame.err] = t0
							else
								a0 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
								if a0 ~= t1 then
									t0 = 113
									mem64[stack + frame.err] = t0
								else
									// Invalid fx_kind == 10 -> REGI_ERR_INVAL
									a0 = msh
									a1 = 10
									a2 = 0
									a3 = 0
									invoke drw.apply_fx
									t1 = abi0.REGI_ERR_INVAL
									if r0 ~= t1 then
										t0 = 114
										mem64[stack + frame.err] = t0
									end
								end
							end
						end
					end
				end
				a0 = msh
				invoke em.free
			end

			// ---- Test 8: Track 10C Regressions (RIM/BLUR empty mesh REGI_OK, points_to_stroke_mesh bounds, COLORIZE NaN clamp) ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = msh
				a1 = abi0.EditMesh.SIZE
				invoke mem.zero
				// 8a. RIM on empty mesh (vcnt == 0, p0 == 0.0) -> exact REGI_OK (0)
				a0 = msh
				a1 = drw.FxKind.RIM
				a2 = 0
				a3 = 0
				invoke drw.apply_fx
				if r0 ~= abi0.REGI_OK then
					t0 = 120
					mem64[stack + frame.err] = t0
				else
					// 8b. BLUR on empty mesh (vcnt == 0, p0 == 0.5) -> exact REGI_OK (0)
					a0 = msh
					a1 = drw.FxKind.BLUR
					movi @a2, F64_0P50
					a3 = 0
					invoke drw.apply_fx
					if r0 ~= abi0.REGI_OK then
						t0 = 121
						mem64[stack + frame.err] = t0
					else
						// 8c. points_to_stroke_mesh rejects npts > 65536 and npts < 2 with REGI_ERR_INVAL
						addr_stack @a0, frame.xyzr
						movi @a1, 65537
						a2 = 0
						a3 = 8
						a4 = msh
						invoke drw.points_to_stroke_mesh
						t1 = abi0.REGI_ERR_INVAL
						if r0 ~= t1 then
							t0 = 122
							mem64[stack + frame.err] = t0
						else
							addr_stack @a0, frame.xyzr
							a1 = 1
							a2 = 0
							a3 = 8
							a4 = msh
							invoke drw.points_to_stroke_mesh
							t1 = abi0.REGI_ERR_INVAL
							if r0 ~= t1 then
								t0 = 123
								mem64[stack + frame.err] = t0
							else
								// 8d. COLORIZE with NaN hue (p1 = QNAN) clamps RGB cleanly to 0 while preserving alpha 0xAA!
								movi @t1, 0xAA112233
								mem32[msh + abi0.EditMesh.mat_rgba] = t1:32
								a0 = msh
								a1 = drw.FxKind.COLORIZE
								movi @a2, F64_0P50
								movi @a3, 0x7FF8000000000000 // QNAN
								invoke drw.apply_fx
								if r0 ~= abi0.REGI_OK then
									t0 = 124
									mem64[stack + frame.err] = t0
								else
									t0 = mem32[msh + abi0.EditMesh.mat_rgba]
									movi @t1, 0xAA000000
									if t0 ~= t1 then
										t0 = 125
										mem64[stack + frame.err] = t0
									end
								end
							end
						end
					end
				end
			end

			// ---- Report PASS / Return Error Code ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = 1
				addr @a1, s_pass
				addr @a2, s_pass_end
				a2 -= a1
				invoke linux.write_all
				r0 = 0
			else
				r0 = t0
			end
		end
		ret
	end

emit mem.text
emit fb.text
emit m3d.text
emit blake3.text
emit linux.text
emit vm.text
emit fm.text
emit em.text
emit drw.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_drawing (9 Drawing FX, 7-pt 3D wave S-curve Bishop RMF WT=1, 12-pt closed torus genus=1 WT=1, 6-pt swirl hexagon solid fill WT=1)\n"
s_pass_end:


align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_mesh:   reserve abi0.EditMesh, align=64
g_inv:    reserve abi0.MeshInvariants, align=64
g_stroke: reserve drw.DrawStroke, align=64
g_pts:    reserve u8[1024], align=16
mem_end:
end
