// src/l6_io/import_mesh.asm — Layer 6: Native Dual-Arch Wavefront OBJ & Binary/ASCII STL Importers
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm,
//               std/math_f64_bits.asm, std/parse.asm, std/os/vm.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64, pin-safe)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/math/f64_bits.hydro" as fb
import "std/parse.hydro" as prs
import "std/os/vm.asm" as vm

F64_IM_1E_5         = 0x3EE4F8B588E368F1 // 1e-5
F64_IM_1E_12        = 0x3D719799812DEA11 // 1e-12
F64_IM_1E5          = 0x40F86A0000000000 // 1e5
IM_HASH_K0          = 73856093
IM_HASH_K1          = 19349663
IM_HASH_K2          = 83492791
IM_HASH_MIX         = 0xFF51AFD7ED558CCD

// Spatial-hash welding slot (32 bytes)
struct StlWeldSlot, layout=c
	qx:        i64                  // +0
	qy:        i64                  // +8
	qz:        i64                  // +16
	vid_plus1: u32                  // +24  0 = empty, else vid + 1
	_pad0:     u32                  // +28
end
assert StlWeldSlot.SIZE == 32

// Welding context passed to STL triangle emitter (64 bytes)
struct StlWeldCtx, layout=c
	ht_p:     u64                   // +0
	ht_mask:  u64                   // +8
	min_x:    u64                   // +16
	min_y:    u64                   // +24
	min_z:    u64                   // +32
	quant:    u64                   // +40
	out_mesh: u64                   // +48
	eps4:     u64                   // +56
end
assert StlWeldCtx.SIZE == 64

// ---- Contracts ----

contract import_obj
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract import_stl
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract _im_line_bounds
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.arg3, abi.arg4, abi.arg5, abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _im_next_pow2
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, flags
	stack_max 0
	stack_net 0
end

contract _im_match_vertex_kw
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _im_weld_vertex
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract _im_add_stl_tri
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

region text

// _im_line_bounds(arg0=cur, arg1=end, arg2=strip_hash) -> ret0=content_end, ret1=next_line
align 4
_im_line_bounds:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		a3 = a0                         // content_end
		a4 = a0                         // scan_p / next_line
		a5 = 0                          // saw_hash flag
		while a4 <u a1 do
			t0 = mem8[a4]
			if t0 == 10 then            // '\n'
				a4 += 1
				break
			end
			if a5 == 0 then
				if a2 ~= 0 then
					if t0 == '#' then
						a5 = 1
					end
				end
				if a5 == 0 then
					if t0 ~= 13 then    // ignore '\r'
						a3 = a4
						a3 += 1
					end
				end
			end
			a4 += 1
		end

		// Trim trailing spaces and tabs from content_end
		while a3 >u a0 do
			t1 = a3
			t1 -= 1
			t0 = mem8[t1]
			if t0 == 32 then
				a3 = t1
			elseif t0 == 9 then
				a3 = t1
			else
				break
			end
		end

		r0 := a3
		r1 := a4
		ret
	end

// _im_next_pow2(arg0=n) -> ret0=power-of-two >= max(n, 64)
align 4
_im_next_pow2:
	do
		let a0 @ abi.arg0, r0 @ abi.ret0, t0 @ abi.t0
		t0 = 64
		while t0 <u a0 do
			t0 <<= 1
		end
		r0 := t0
		ret
	end

// _im_match_vertex_kw(arg0=cur, arg1=line_end) -> ret0=ptr_after_"vertex"+ws (0 if no match)
// Matches ASCII STL "vertex" (case-insensitive) followed by space or tab.
align 4
_im_match_vertex_kw:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		t0 = a0
		t0 += 7
		if t0 <=u a1 then
			t0 = 0
			t1 = mem8[a0 + 0]
			t1 |= 0x20
			if t1 == 'v' then
				t1 = mem8[a0 + 1]
				t1 |= 0x20
				if t1 == 'e' then
					t1 = mem8[a0 + 2]
					t1 |= 0x20
					if t1 == 'r' then
						t1 = mem8[a0 + 3]
						t1 |= 0x20
						if t1 == 't' then
							t1 = mem8[a0 + 4]
							t1 |= 0x20
							if t1 == 'e' then
								t1 = mem8[a0 + 5]
								t1 |= 0x20
								if t1 == 'x' then
									t1 = mem8[a0 + 6]
									if t1 == 32 then
										t0 = a0
										t0 += 7
									elseif t1 == 9 then
										t0 = a0
										t0 += 7
									end
								end
							end
						end
					end
				end
			end
		else
			t0 = 0
		end
		r0 := t0
		ret
	end

// ---- 1. Wavefront OBJ Importer (2-Pass Zero-Cap) ----

// import_obj(arg0=*u8 buf, arg1=len, arg2=*EditMesh out_mesh) -> ret0=REGI_OK|err
// Supports `v x y z`, `f ...` (1-based positive, negative relative, v/vt, v//vn, v/vt/vn,
// quad/N-gon fan triangulation), `#` comments, and skips unknown directives.
align 4
import_obj:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v_cnt: u64, t_cnt: u64, cur_v: u64, next_l: u64, l_end: u64, vx: u64, vy: u64, vz: u64, v_first: u64, v_prev: u64, f_idx: u64, rc: i64), align 16
			let buf @ abi.s0, bend @ abi.s1, outm @ abi.s2, p @ abi.s3, q @ abi.s4
			buf = a0
			bend = a0
			bend += a1
			outm = a2

			t0 = abi0.REGI_ERR_INVAL
			mem64[stack + frame.rc] = t0

			if buf ~= 0 then
				if a1 >u 0 then
					if outm ~= 0 then
						// ---- Pass 1: Count exact vertices & fan-triangulated triangles ----
						t0 = 0
						mem64[stack + frame.v_cnt] = t0
						mem64[stack + frame.t_cnt] = t0
						p = buf
						while p <u bend do
							a0 = p
							a1 = bend
							a2 = 1
							invoke _im_line_bounds
							mem64[stack + frame.l_end] = r0
							mem64[stack + frame.next_l] = r1

							a1 := r0
							a0 = p
							invoke prs.skip_hws
							p = r0
							q = mem64[stack + frame.l_end]
							if p <u q then
								t0 = mem8[p]
								a0 = p
								a0 += 1
								if a0 <u q then
									t1 = mem8[a0]
									if t1 == 32 then
										if t0 == 'v' then
											a1 = mem64[stack + frame.v_cnt]
											a1 += 1
											mem64[stack + frame.v_cnt] = a1
										elseif t0 == 'f' then
											// Count space-separated face tokens
											p = a0
											t0 = 0
											mem64[stack + frame.f_idx] = t0
											while p <u q do
												a0 = p
												a1 = q
												invoke prs.skip_hws
												p = r0
												if p >=u q then
													break
												end
												t0 = mem64[stack + frame.f_idx]
												t0 += 1
												mem64[stack + frame.f_idx] = t0
												while p <u q do
													t1 = mem8[p]
													if t1 == 32 then
														break
													elseif t1 == 9 then
														break
													end
													p += 1
												end
											end
											t0 = mem64[stack + frame.f_idx]
											if t0 >=u 3 then
												t0 -= 2
												a1 = mem64[stack + frame.t_cnt]
												a1 += t0
												mem64[stack + frame.t_cnt] = a1
											end
										end
									elseif t1 == 9 then
										if t0 == 'v' then
											a1 = mem64[stack + frame.v_cnt]
											a1 += 1
											mem64[stack + frame.v_cnt] = a1
										elseif t0 == 'f' then
											p = a0
											t0 = 0
											mem64[stack + frame.f_idx] = t0
											while p <u q do
												a0 = p
												a1 = q
												invoke prs.skip_hws
												p = r0
												if p >=u q then
													break
												end
												t0 = mem64[stack + frame.f_idx]
												t0 += 1
												mem64[stack + frame.f_idx] = t0
												while p <u q do
													t1 = mem8[p]
													if t1 == 32 then
														break
													elseif t1 == 9 then
														break
													end
													p += 1
												end
											end
											t0 = mem64[stack + frame.f_idx]
											if t0 >=u 3 then
												t0 -= 2
												a1 = mem64[stack + frame.t_cnt]
												a1 += t0
												mem64[stack + frame.t_cnt] = a1
											end
										end
									end
								end
							end

							p = mem64[stack + frame.next_l]
						end

						t0 = mem64[stack + frame.v_cnt]
						t1 = mem64[stack + frame.t_cnt]
						if t0 == 0 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.rc] = t0
						elseif t1 == 0 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.rc] = t0
						else
							a0 = outm
							a1 = t0
							a2 = t1
							invoke em.init
							if r0 ~= 0 then
								mem64[stack + frame.rc] = r0
							else
								// ---- Pass 2: Parse vertices & fan-triangulate faces ----
								t0 = abi0.REGI_OK
								mem64[stack + frame.rc] = t0
								t0 = 0
								mem64[stack + frame.cur_v] = t0

								p = buf
								while p <u bend do
									a0 = p
									a1 = bend
									a2 = 1
									invoke _im_line_bounds
									mem64[stack + frame.l_end] = r0
									mem64[stack + frame.next_l] = r1

									a1 := r0
									a0 = p
									invoke prs.skip_hws
									p = r0
									q = mem64[stack + frame.l_end]
									if p <u q then
										t0 = mem8[p]
										a0 = p
										a0 += 1
										if a0 <u q then
											t1 = mem8[a0]
											if t1 == 32 then
												a1 = 1
											elseif t1 == 9 then
												a1 = 1
											else
												a1 = 0
											end
											if a1 ~= 0 then
												if t0 == 'v' then
													// Parse x, y, z
													a0 = p
													a0 += 1
													a1 = q
													invoke prs.skip_hws
													a0 := r0
													a1 = q
													invoke prs.scan_f64_bits
													if r0 == 0 then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.rc] = t0
														break
													end
													mem64[stack + frame.vx] = r1

													a0 := r0
													a1 = q
													invoke prs.skip_hws
													a0 := r0
													a1 = q
													invoke prs.scan_f64_bits
													if r0 == 0 then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.rc] = t0
														break
													end
													mem64[stack + frame.vy] = r1

													a0 := r0
													a1 = q
													invoke prs.skip_hws
													a0 := r0
													a1 = q
													invoke prs.scan_f64_bits
													if r0 == 0 then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.rc] = t0
														break
													end
													mem64[stack + frame.vz] = r1

													a0 = outm
													a1 = mem64[stack + frame.vx]
													a2 = mem64[stack + frame.vy]
													a3 = mem64[stack + frame.vz]
													invoke em.add_vertex
													t0 = mem64[stack + frame.cur_v]
													t0 += 1
													mem64[stack + frame.cur_v] = t0
												elseif t0 == 'f' then
													p += 1
													t0 = 0
													mem64[stack + frame.f_idx] = t0
													while p <u q do
														a0 = p
														a1 = q
														invoke prs.skip_hws
														p = r0
														if p >=u q then
															break
														end
														a0 = p
														a1 = q
														invoke prs.scan_i64
														if r0 == 0 then
															t0 = abi0.REGI_ERR_PARSE
															mem64[stack + frame.rc] = t0
															break
														end
														p = r0

														// Resolve positive 1-based or negative relative index
														t0 = mem64[stack + frame.cur_v]
														if r1 >s 0 then
															r1 -= 1
														elseif r1 <s 0 then
															r1 += t0
															if r1 <s 0 then
																t0 = abi0.REGI_ERR_PARSE
																mem64[stack + frame.rc] = t0
																break
															end
														else
															t0 = abi0.REGI_ERR_PARSE
															mem64[stack + frame.rc] = t0
															break
														end
														if r1 >=u t0 then
															t0 = abi0.REGI_ERR_PARSE
															mem64[stack + frame.rc] = t0
															break
														end

														// Skip optional /vt/vn suffix until whitespace
														while p <u q do
															t1 = mem8[p]
															if t1 == 32 then
																break
															elseif t1 == 9 then
																break
															end
															p += 1
														end

														// Fan-triangulate (v_first, v_prev, vi)
														t0 = mem64[stack + frame.f_idx]
														if t0 == 0 then
															mem64[stack + frame.v_first] = r1
														elseif t0 == 1 then
															mem64[stack + frame.v_prev] = r1
														else
															a3 := r1
															a1 = mem64[stack + frame.v_first]
															a2 = mem64[stack + frame.v_prev]
															mem64[stack + frame.v_prev] = a3
															if a1 ~= a2 then
																if a2 ~= a3 then
																	if a3 ~= a1 then
																		a0 = outm
																		a4 = 0
																		invoke em.add_triangle
																	end
																end
															end
														end
														t0 = mem64[stack + frame.f_idx]
														t0 += 1
														mem64[stack + frame.f_idx] = t0
													end

													t0 = mem64[stack + frame.rc]
													if t0 ~= 0 then
														break
													end
												end
											end
										end
									end

									p = mem64[stack + frame.next_l]
								end

								t0 = mem64[stack + frame.rc]
								if t0 == 0 then
									t1 = mem32[outm + abi0.EditMesh.tri_count]
									if t1 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.rc] = t0
									end
								end

								t0 = mem64[stack + frame.rc]
								if t0 ~= 0 then
									a0 = outm
									invoke em.free
								end
							end
						end
					end
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- 2. Scale-Adaptive Spatial-Hash Welding Helpers for STL ----

// _im_weld_vertex(arg0=*StlWeldCtx ctx, arg1=x_f64, arg2=y_f64, arg3=z_f64) -> ret0=vid
align 4
_im_weld_vertex:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(qx: i64, qy: i64, qz: i64), align 16
			let ctx @ abi.s0, vx @ abi.s1, vy @ abi.s2, vz @ abi.s3, slot_i @ abi.s4
			ctx = a0
			vx = a1
			vy = a2
			vz = a3

			// qx = to_i64(round((x - min_x) * quant))
			a0 = vx
			a1 = mem64[ctx + StlWeldCtx.min_x]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = mem64[ctx + StlWeldCtx.quant]
			r0 = f64_mul(a0, a1)
			a0 := r0
			invoke fb.round
			a0 := r0
			t0 = f64_to_i64(a0)
			mem64[stack + frame.qx] = t0

			a0 = vy
			a1 = mem64[ctx + StlWeldCtx.min_y]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = mem64[ctx + StlWeldCtx.quant]
			r0 = f64_mul(a0, a1)
			a0 := r0
			invoke fb.round
			a0 := r0
			t0 = f64_to_i64(a0)
			mem64[stack + frame.qy] = t0

			a0 = vz
			a1 = mem64[ctx + StlWeldCtx.min_z]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = mem64[ctx + StlWeldCtx.quant]
			r0 = f64_mul(a0, a1)
			a0 := r0
			invoke fb.round
			a0 := r0
			t0 = f64_to_i64(a0)
			mem64[stack + frame.qz] = t0

			// Spatial hash with SplitMix64 avalanche
			slot_i = mem64[stack + frame.qx]
			movi @t0, IM_HASH_K0
			slot_i *= t0
			t0 = mem64[stack + frame.qy]
			movi @t1, IM_HASH_K1
			t0 *= t1
			slot_i ^= t0
			t0 = mem64[stack + frame.qz]
			movi @t1, IM_HASH_K2
			t0 *= t1
			slot_i ^= t0
			t0 = slot_i
			t0 >>= 33
			slot_i ^= t0
			movi @t1, IM_HASH_MIX
			slot_i *= t1
			t0 = slot_i
			t0 >>= 33
			slot_i ^= t0
			t0 = mem64[ctx + StlWeldCtx.ht_mask]
			slot_i &= t0

			repeat
				t0 = slot_i
				t0 <<= 5                // * 32 bytes
				t1 = mem64[ctx + StlWeldCtx.ht_p]
				t0 += t1
				t1 = mem32[t0 + StlWeldSlot.vid_plus1]
				if t1 == 0 then
					a0 = mem64[ctx + StlWeldCtx.out_mesh]
					a1 = vx
					a2 = vy
					a3 = vz
					invoke em.add_vertex
					t0 = slot_i
					t0 <<= 5
					t1 = mem64[ctx + StlWeldCtx.ht_p]
					t0 += t1
					t1 = mem64[stack + frame.qx]
					mem64[t0 + StlWeldSlot.qx] = t1
					t1 = mem64[stack + frame.qy]
					mem64[t0 + StlWeldSlot.qy] = t1
					t1 = mem64[stack + frame.qz]
					mem64[t0 + StlWeldSlot.qz] = t1
					t1 = r0
					t1 += 1
					mem32[t0 + StlWeldSlot.vid_plus1] = t1:32
					break
				end

				a2 = mem64[t0 + StlWeldSlot.qx]
				a3 = mem64[stack + frame.qx]
				if a2 == a3 then
					a2 = mem64[t0 + StlWeldSlot.qy]
					a3 = mem64[stack + frame.qy]
					if a2 == a3 then
						a2 = mem64[t0 + StlWeldSlot.qz]
						a3 = mem64[stack + frame.qz]
						if a2 == a3 then
							r0 = t1
							r0 -= 1
							break
						end
					end
				end

				slot_i += 1
				t0 = mem64[ctx + StlWeldCtx.ht_mask]
				slot_i &= t0
			until slot_i ~= slot_i
		end
		ret
	end

// _im_add_stl_tri(arg0=*StlWeldCtx ctx, arg1=*Vec3f64 p0, arg2=*Vec3f64 p1, arg3=*Vec3f64 p2)
align 4
_im_add_stl_tri:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u64, v1: u64, v2: u64, e1: u8[24], e2: u8[24], cr: u8[24]), align 16
			let ctx @ abi.s0, p0 @ abi.s1, p1 @ abi.s2, p2 @ abi.s3, ok @ abi.s4
			ctx = a0
			p0 = a1
			p1 = a2
			p2 = a3

			a0 = ctx
			a1 = mem64[p0 + 0]
			a2 = mem64[p0 + 8]
			a3 = mem64[p0 + 16]
			invoke _im_weld_vertex
			mem64[stack + frame.v0] = r0

			a0 = ctx
			a1 = mem64[p1 + 0]
			a2 = mem64[p1 + 8]
			a3 = mem64[p1 + 16]
			invoke _im_weld_vertex
			mem64[stack + frame.v1] = r0

			a0 = ctx
			a1 = mem64[p2 + 0]
			a2 = mem64[p2 + 8]
			a3 = mem64[p2 + 16]
			invoke _im_weld_vertex
			mem64[stack + frame.v2] = r0

			ok = 0
			a1 = mem64[stack + frame.v0]
			a2 = mem64[stack + frame.v1]
			a3 = mem64[stack + frame.v2]
			if a1 ~= a2 then
				if a2 ~= a3 then
					if a3 ~= a1 then
						// Reject zero-area / collinear degenerate triangles: |e1 x e2|^2 > eps^4
						addr_stack @a0, frame.e1
						a1 = p1
						a2 = p0
						invoke fm.vec3_sub

						addr_stack @a0, frame.e2
						a1 = p2
						a2 = p0
						invoke fm.vec3_sub

						addr_stack @a0, frame.e1
						addr_stack @a1, frame.e2
						addr_stack @a2, frame.cr
						invoke fm.vec3_cross

						addr_stack @a0, frame.cr
						addr_stack @a1, frame.cr
						invoke fm.vec3_dot

						a0 := r0
						a1 = mem64[ctx + StlWeldCtx.eps4]
						invoke fm.cmp_gt
						ok = r0
					end
				end
			end

			if ok ~= 0 then
				a0 = mem64[ctx + StlWeldCtx.out_mesh]
				a1 = mem64[stack + frame.v0]
				a2 = mem64[stack + frame.v1]
				a3 = mem64[stack + frame.v2]
				a4 = 0
				invoke em.add_triangle
			end
		end
		ret
	end

// ---- 3. Binary + ASCII STL Importer with Scale-Adaptive Welding ----

// import_stl(arg0=*u8 buf, arg1=len, arg2=*EditMesh out_mesh) -> ret0=REGI_OK|err
align 4
import_stl:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(is_bin: u64, raw_tc: u64, min_x: u64, min_y: u64, min_z: u64, max_x: u64, max_y: u64, max_z: u64, ht_sz: u64, ctx: u8[64], p0: u8[24], p1: u8[24], p2: u8[24], next_l: u64, l_end: u64, v_in_f: u64, ti: u64, k: u64, rc: i64), align 16
			let buf @ abi.s0, blen @ abi.s1, outm @ abi.s2, ptr @ abi.s3, bend @ abi.s4
			buf = a0
			blen = a1
			outm = a2
			bend = buf
			bend += blen

			t0 = abi0.REGI_ERR_INVAL
			mem64[stack + frame.rc] = t0

			if buf ~= 0 then
				if blen >u 0 then
					if outm ~= 0 then
						// Initialize AABB to empty
						movi @t0, fm.F64_POS_INF
						mem64[stack + frame.min_x] = t0
						mem64[stack + frame.min_y] = t0
						mem64[stack + frame.min_z] = t0
						movi @t0, fm.F64_NEG_INF
						mem64[stack + frame.max_x] = t0
						mem64[stack + frame.max_y] = t0
						mem64[stack + frame.max_z] = t0

						// 1. Detect binary STL FIRST (84 + 50 * u32_le(buf+80) == len), even if header starts with "solid "!
						t0 = 0
						mem64[stack + frame.is_bin] = t0
						mem64[stack + frame.raw_tc] = t0
						if blen >=u 84 then
							t0 = mem32[buf + 80]
							if t0 >u 0 then
								t1 = t0
								a0 = 50
								t1 *= a0
								t1 += 84
								if t1 == blen then
									a0 = 1
									mem64[stack + frame.is_bin] = a0
									mem64[stack + frame.raw_tc] = t0
								end
							end
						end

						t0 = abi0.REGI_OK
						mem64[stack + frame.rc] = t0

						// 2. Pass 1: Validate coordinates & compute AABB (and count raw_tc for ASCII)
						t0 = mem64[stack + frame.is_bin]
						if t0 ~= 0 then
							t0 = 0
							mem64[stack + frame.ti] = t0
							t1 = mem64[stack + frame.raw_tc]
							while t0 <u t1 do
								ptr = t0
								a0 = 50
								ptr *= a0
								ptr += 96               // 84 + 12 (skip facet normal)
								ptr += buf

								t0 = 0
								mem64[stack + frame.k] = t0
								while t0 <u 3 do
									// Read 3 f32 LE -> f64, verify finite, update AABB
									a0 = mem32[ptr + 0]
									r0 = f32_to_f64(a0)
									mem64[stack + frame.p0 + 0] = r0
									a0 := r0
									invoke fb.is_finite
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.rc] = t0
										break
									end

									a0 = mem32[ptr + 4]
									r0 = f32_to_f64(a0)
									mem64[stack + frame.p0 + 8] = r0
									a0 := r0
									invoke fb.is_finite
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.rc] = t0
										break
									end

									a0 = mem32[ptr + 8]
									r0 = f32_to_f64(a0)
									mem64[stack + frame.p0 + 16] = r0
									a0 := r0
									invoke fb.is_finite
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.rc] = t0
										break
									end

									a0 = mem64[stack + frame.min_x]
									a1 = mem64[stack + frame.p0 + 0]
									r0 = f64_min(a0, a1)
									mem64[stack + frame.min_x] = r0
									a0 = mem64[stack + frame.max_x]
									a1 = mem64[stack + frame.p0 + 0]
									r0 = f64_max(a0, a1)
									mem64[stack + frame.max_x] = r0

									a0 = mem64[stack + frame.min_y]
									a1 = mem64[stack + frame.p0 + 8]
									r0 = f64_min(a0, a1)
									mem64[stack + frame.min_y] = r0
									a0 = mem64[stack + frame.max_y]
									a1 = mem64[stack + frame.p0 + 8]
									r0 = f64_max(a0, a1)
									mem64[stack + frame.max_y] = r0

									a0 = mem64[stack + frame.min_z]
									a1 = mem64[stack + frame.p0 + 16]
									r0 = f64_min(a0, a1)
									mem64[stack + frame.min_z] = r0
									a0 = mem64[stack + frame.max_z]
									a1 = mem64[stack + frame.p0 + 16]
									r0 = f64_max(a0, a1)
									mem64[stack + frame.max_z] = r0

									ptr += 12
									t0 = mem64[stack + frame.k]
									t0 += 1
									mem64[stack + frame.k] = t0
								end

								t0 = mem64[stack + frame.rc]
								if t0 ~= 0 then
									break
								end

								t0 = mem64[stack + frame.ti]
								t0 += 1
								mem64[stack + frame.ti] = t0
								t1 = mem64[stack + frame.raw_tc]
							end
						else
							// ASCII STL Pass 1
							t0 = 0
							mem64[stack + frame.v_in_f] = t0
							ptr = buf
							while ptr <u bend do
								a0 = ptr
								a1 = bend
								a2 = 0
								invoke _im_line_bounds
								mem64[stack + frame.l_end] = r0
								mem64[stack + frame.next_l] = r1

								a1 := r0
								a0 = ptr
								invoke prs.skip_hws
								a0 := r0
								a1 = mem64[stack + frame.l_end]
								invoke _im_match_vertex_kw
								if r0 ~= 0 then
									a0 := r0
									a1 = mem64[stack + frame.l_end]
									invoke prs.skip_hws
									a0 := r0
									a1 = mem64[stack + frame.l_end]
									invoke prs.scan_f64_bits
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.rc] = t0
										break
									end
									mem64[stack + frame.p0 + 0] = r1

									a0 := r0
									a1 = mem64[stack + frame.l_end]
									invoke prs.skip_hws
									a0 := r0
									a1 = mem64[stack + frame.l_end]
									invoke prs.scan_f64_bits
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.rc] = t0
										break
									end
									mem64[stack + frame.p0 + 8] = r1

									a0 := r0
									a1 = mem64[stack + frame.l_end]
									invoke prs.skip_hws
									a0 := r0
									a1 = mem64[stack + frame.l_end]
									invoke prs.scan_f64_bits
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.rc] = t0
										break
									end
									mem64[stack + frame.p0 + 16] = r1

									a0 = mem64[stack + frame.min_x]
									a1 = mem64[stack + frame.p0 + 0]
									r0 = f64_min(a0, a1)
									mem64[stack + frame.min_x] = r0
									a0 = mem64[stack + frame.max_x]
									a1 = mem64[stack + frame.p0 + 0]
									r0 = f64_max(a0, a1)
									mem64[stack + frame.max_x] = r0

									a0 = mem64[stack + frame.min_y]
									a1 = mem64[stack + frame.p0 + 8]
									r0 = f64_min(a0, a1)
									mem64[stack + frame.min_y] = r0
									a0 = mem64[stack + frame.max_y]
									a1 = mem64[stack + frame.p0 + 8]
									r0 = f64_max(a0, a1)
									mem64[stack + frame.max_y] = r0

									a0 = mem64[stack + frame.min_z]
									a1 = mem64[stack + frame.p0 + 16]
									r0 = f64_min(a0, a1)
									mem64[stack + frame.min_z] = r0
									a0 = mem64[stack + frame.max_z]
									a1 = mem64[stack + frame.p0 + 16]
									r0 = f64_max(a0, a1)
									mem64[stack + frame.max_z] = r0

									t0 = mem64[stack + frame.v_in_f]
									t0 += 1
									if t0 == 3 then
										t0 = 0
										t1 = mem64[stack + frame.raw_tc]
										t1 += 1
										mem64[stack + frame.raw_tc] = t1
									end
									mem64[stack + frame.v_in_f] = t0
								end

								ptr = mem64[stack + frame.next_l]
							end
						end

						// 3. Compute scale-adaptive welding quant = 1.0 / max(diag * 1e-5, 1e-12)
						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							t1 = mem64[stack + frame.raw_tc]
							if t1 == 0 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.rc] = t0
							else
								a0 = mem64[stack + frame.max_x]
								a1 = mem64[stack + frame.min_x]
								r0 = f64_sub(a0, a1)
								a0 := r0
								a1 := r0
								r0 = f64_mul(a0, a1)
								mem64[stack + frame.p0 + 0] = r0

								a0 = mem64[stack + frame.max_y]
								a1 = mem64[stack + frame.min_y]
								r0 = f64_sub(a0, a1)
								a0 := r0
								a1 := r0
								r0 = f64_mul(a0, a1)
								a1 = r0
								a0 = mem64[stack + frame.p0 + 0]
								r0 = f64_add(a0, a1)
								mem64[stack + frame.p0 + 0] = r0

								a0 = mem64[stack + frame.max_z]
								a1 = mem64[stack + frame.min_z]
								r0 = f64_sub(a0, a1)
								a0 := r0
								a1 := r0
								r0 = f64_mul(a0, a1)
								a1 = r0
								a0 = mem64[stack + frame.p0 + 0]
								r0 = f64_add(a0, a1)
								a0 := r0
								r0 = f64_sqrt(a0)
								mem64[stack + frame.p0 + 8] = r0        // diag

								a0 := r0
								movi @a1, F64_IM_1E_5
								r0 = f64_mul(a0, a1)
								a0 := r0
								movi @a1, F64_IM_1E_12
								r0 = f64_max(a0, a1)
								mem64[stack + frame.p0 + 16] = r0       // eps = max(diag * 1e-5, 1e-12)

								// quant = 1.0 / eps (or 1e5 if diag == 0)
								a0 = mem64[stack + frame.p0 + 8]
								movi @a1, fm.F64_ZERO
								invoke fm.cmp_gt
								if r0 ~= 0 then
									movi @a0, fm.F64_ONE
									a1 = mem64[stack + frame.p0 + 16]
									r0 = f64_div(a0, a1)
								else
									movi @r0, F64_IM_1E5
								end
								addr_stack @t0, frame.ctx
								mem64[t0 + StlWeldCtx.quant] = r0

								// eps4 = (eps * eps)^2
								a0 = mem64[stack + frame.p0 + 16]
								a1 = a0
								r0 = f64_mul(a0, a1)
								a0 := r0
								a1 := r0
								r0 = f64_mul(a0, a1)
								addr_stack @t0, frame.ctx
								mem64[t0 + StlWeldCtx.eps4] = r0

								t1 = mem64[stack + frame.min_x]
								mem64[t0 + StlWeldCtx.min_x] = t1
								t1 = mem64[stack + frame.min_y]
								mem64[t0 + StlWeldCtx.min_y] = t1
								t1 = mem64[stack + frame.min_z]
								mem64[t0 + StlWeldCtx.min_z] = t1
								mem64[t0 + StlWeldCtx.out_mesh] = outm

								// Allocate EditMesh (vcap = raw_tc * 3, tcap = raw_tc) & dynamic spatial hash table
								a1 = mem64[stack + frame.raw_tc]
								a2 = a1
								t0 = 3
								a1 *= t0
								a0 = outm
								invoke em.init
								if r0 ~= 0 then
									mem64[stack + frame.rc] = r0
								else
									a0 = mem64[stack + frame.raw_tc]
									t0 = 6
									a0 *= t0
									invoke _im_next_pow2
									t1 = r0
									t1 -= 1
									addr_stack @t0, frame.ctx
									mem64[t0 + StlWeldCtx.ht_mask] = t1

									r0 <<= 5                            // * 32 bytes
									r0 += 4095
									movi @t1, 0xFFFFFFFFFFFFF000
									r0 &= t1
									mem64[stack + frame.ht_sz] = r0
									a0 := r0
									invoke vm.alloc_rw
									if r0 == 0 then
										a0 = outm
										invoke em.free
										t0 = abi0.REGI_ERR_OOM
										mem64[stack + frame.rc] = t0
									else
										addr_stack @t0, frame.ctx
										mem64[t0 + StlWeldCtx.ht_p] = r0

										// 4. Pass 2: Weld vertices & emit non-degenerate triangles
										t0 = mem64[stack + frame.is_bin]
										if t0 ~= 0 then
											t0 = 0
											mem64[stack + frame.ti] = t0
											t1 = mem64[stack + frame.raw_tc]
											while t0 <u t1 do
												ptr = t0
												a0 = 50
												ptr *= a0
												ptr += 96
												ptr += buf

												a0 = mem32[ptr + 0]
												r0 = f32_to_f64(a0)
												mem64[stack + frame.p0 + 0] = r0
												a0 = mem32[ptr + 4]
												r0 = f32_to_f64(a0)
												mem64[stack + frame.p0 + 8] = r0
												a0 = mem32[ptr + 8]
												r0 = f32_to_f64(a0)
												mem64[stack + frame.p0 + 16] = r0

												a0 = mem32[ptr + 12]
												r0 = f32_to_f64(a0)
												mem64[stack + frame.p1 + 0] = r0
												a0 = mem32[ptr + 16]
												r0 = f32_to_f64(a0)
												mem64[stack + frame.p1 + 8] = r0
												a0 = mem32[ptr + 20]
												r0 = f32_to_f64(a0)
												mem64[stack + frame.p1 + 16] = r0

												a0 = mem32[ptr + 24]
												r0 = f32_to_f64(a0)
												mem64[stack + frame.p2 + 0] = r0
												a0 = mem32[ptr + 28]
												r0 = f32_to_f64(a0)
												mem64[stack + frame.p2 + 8] = r0
												a0 = mem32[ptr + 32]
												r0 = f32_to_f64(a0)
												mem64[stack + frame.p2 + 16] = r0

												addr_stack @a0, frame.ctx
												addr_stack @a1, frame.p0
												addr_stack @a2, frame.p1
												addr_stack @a3, frame.p2
												invoke _im_add_stl_tri

												t0 = mem64[stack + frame.ti]
												t0 += 1
												mem64[stack + frame.ti] = t0
												t1 = mem64[stack + frame.raw_tc]
											end
										else
											// ASCII STL Pass 2
											t0 = 0
											mem64[stack + frame.v_in_f] = t0
											ptr = buf
											while ptr <u bend do
												a0 = ptr
												a1 = bend
												a2 = 0
												invoke _im_line_bounds
												mem64[stack + frame.l_end] = r0
												mem64[stack + frame.next_l] = r1

												a1 := r0
												a0 = ptr
												invoke prs.skip_hws
												a0 := r0
												a1 = mem64[stack + frame.l_end]
												invoke _im_match_vertex_kw
												if r0 ~= 0 then
													a0 := r0
													a1 = mem64[stack + frame.l_end]
													invoke prs.skip_hws
													a0 := r0
													a1 = mem64[stack + frame.l_end]
													invoke prs.scan_f64_bits
													t0 = mem64[stack + frame.v_in_f]
													if t0 == 0 then
														mem64[stack + frame.p0 + 0] = r1
													elseif t0 == 1 then
														mem64[stack + frame.p1 + 0] = r1
													else
														mem64[stack + frame.p2 + 0] = r1
													end

													a0 := r0
													a1 = mem64[stack + frame.l_end]
													invoke prs.skip_hws
													a0 := r0
													a1 = mem64[stack + frame.l_end]
													invoke prs.scan_f64_bits
													t0 = mem64[stack + frame.v_in_f]
													if t0 == 0 then
														mem64[stack + frame.p0 + 8] = r1
													elseif t0 == 1 then
														mem64[stack + frame.p1 + 8] = r1
													else
														mem64[stack + frame.p2 + 8] = r1
													end

													a0 := r0
													a1 = mem64[stack + frame.l_end]
													invoke prs.skip_hws
													a0 := r0
													a1 = mem64[stack + frame.l_end]
													invoke prs.scan_f64_bits
													t0 = mem64[stack + frame.v_in_f]
													if t0 == 0 then
														mem64[stack + frame.p0 + 16] = r1
													elseif t0 == 1 then
														mem64[stack + frame.p1 + 16] = r1
													else
														mem64[stack + frame.p2 + 16] = r1
													end

													t0 = mem64[stack + frame.v_in_f]
													t0 += 1
													if t0 == 3 then
														addr_stack @a0, frame.ctx
														addr_stack @a1, frame.p0
														addr_stack @a2, frame.p1
														addr_stack @a3, frame.p2
														invoke _im_add_stl_tri
														t0 = 0
													end
													mem64[stack + frame.v_in_f] = t0
												end

												ptr = mem64[stack + frame.next_l]
											end
										end

										// Free spatial hash table
										addr_stack @t0, frame.ctx
										a0 = mem64[t0 + StlWeldCtx.ht_p]
										a1 = mem64[stack + frame.ht_sz]
										invoke vm.free

										t0 = mem32[outm + abi0.EditMesh.tri_count]
										if t0 == 0 then
											a0 = outm
											invoke em.free
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.rc] = t0
										end
									end
								end
							end
						end
					end
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

end
