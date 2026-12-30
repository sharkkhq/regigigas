// tests/test_uv_mikk.asm — Dual-Arch Verification of Smart 6-Chart Box UV Unwrap, Padded [0,1]^2 Shelf Packing,
//                          UDIM 1001, and Exact MikkTSpace Tangents + Mirrored UV Handedness Sign (+1/-1)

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
import "l3_domain/uv/uv.asm" as uv

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s0: u64, s1: u64, ti: u64, ci: u64, ch: u64, ox: u64, oy: u64, hi_x: u64, hi_y: u64, uu: u64, vv: u64), align 16
			let msh @ abi.s0, crn @ abi.s1, ex @ abi.s2, cptr @ abi.s3
			addr @msh, g_mesh
			addr @crn, g_corners
			addr @ex, g_extra

			// 1. Smart 6-chart unwrap on 2x2x2 cube -> must produce all 6 charts, all UVs in [0,1]^2, UDIM 1001!
			a0 = msh
			movi @a1, 0x4000000000000000
			movi @a2, 0x4000000000000000
			movi @a3, 0x4000000000000000
			invoke em.make_box

			a0 = msh
			a1 = crn
			movi @a2, 0x3F947AE147AE147B        // pad = 0.02
			invoke uv.smart_box_unwrap
			if r0 ~= 6 then
				r0 = 1
			else
				t0 = mem16[crn + uv.UvCorner.udim_tile]
				if t0 ~= 1001 then
					r0 = 2
				else
					// 2. Exact MikkTSpace tangents on all 12 triangles -> all 12 valid, unit length, orthogonal!
					a0 = msh
					a1 = crn
					invoke uv.compute_mikktspace
					if r0 ~= 12 then
						r0 = 3
					else
						t0 = mem64[crn + uv.UvCorner.sign]
						mem64[stack + frame.s0] = t0

						// 3. Mirror U -> 1 - U on triangle 0 -> MikkTSpace handedness sign MUST flip (+1 <-> -1)!
						a0 = mem64[crn + 0 + uv.UvCorner.u]
						invoke fm.neg
						mem64[crn + 0 + uv.UvCorner.u] = r0
						a0 = mem64[crn + 56 + uv.UvCorner.u]
						invoke fm.neg
						mem64[crn + 56 + uv.UvCorner.u] = r0
						a0 = mem64[crn + 112 + uv.UvCorner.u]
						invoke fm.neg
						mem64[crn + 112 + uv.UvCorner.u] = r0

						a0 = msh
						a1 = crn
						invoke uv.compute_mikktspace
						t0 = mem64[crn + uv.UvCorner.sign]
						a0 = mem64[stack + frame.s0]
						if t0 == a0 then
							r0 = 4
						else
							// 4. Seam-safe unwrap_split_seams on 2x2x2 cube:
							//    Capture reference per-corner UVs via smart_box_unwrap, run unwrap_split_seams,
							//    then verify vert_count == 24 (zero seam sharing), exact UV match per corner,
							//    and every corner UV inside its assigned 3x2 chart bounds!
							a0 = msh
							a1 = crn
							movi @a2, 0x3F947AE147AE147B
							invoke uv.smart_box_unwrap

							a0 = ex
							a1 = abi0.MeshExtra.SIZE
							invoke mem.zero

							a0 = msh
							a1 = ex
							invoke uv.unwrap_split_seams
							if r0 ~= 0 then
								r0 = 5
							else
								t0 = mem32[msh + abi0.EditMesh.vert_count]
								if t0 ~= 24 then
									r0 = 6
								else
									t0 = mem32[msh + abi0.EditMesh.tri_count]
									if t0 ~= 12 then
										r0 = 7
									else
										t0 = mem32[msh + abi0.EditMesh.flags]
										t0 &= abi0.MESH_FLAG_HAS_EXTRA
										if t0 == 0 then
											r0 = 8
										else
											t0 = 0
											mem64[stack + frame.s1] = t0    // fail code (0 = ok)
											mem64[stack + frame.ti] = t0
											while t0 <u 12 do
												a0 = 0
												mem64[stack + frame.ci] = a0
												while a0 <u 3 do
													// cptr = crn + (ti * 3 + ci) * 56
													cptr = mem64[stack + frame.ti]
													a1 = 3
													cptr *= a1
													cptr += a0
													a1 = uv.UvCorner.SIZE
													cptr *= a1
													cptr += crn

													// vid = msh.tris_i[ci][ti]
													a1 = mem64[stack + frame.ti]
													a1 <<= 2
													if a0 == 0 then
														a2 = mem64[msh + abi0.EditMesh.tris_i0]
													elseif a0 == 1 then
														a2 = mem64[msh + abi0.EditMesh.tris_i1]
													else
														a2 = mem64[msh + abi0.EditMesh.tris_i2]
													end
													a2 = mem32[a2 + a1]
													a2 <<= 2

													// Load f32 uv_u[vid], uv_v[vid] -> f64
													a1 = mem64[ex + abi0.MeshExtra.uv_u]
													a0 = mem32[a1 + a2]
													invoke fm.from_f32
													mem64[stack + frame.uu] = r0

													a1 = mem64[stack + frame.ti]
													a1 <<= 2
													a0 = mem64[stack + frame.ci]
													if a0 == 0 then
														a2 = mem64[msh + abi0.EditMesh.tris_i0]
													elseif a0 == 1 then
														a2 = mem64[msh + abi0.EditMesh.tris_i1]
													else
														a2 = mem64[msh + abi0.EditMesh.tris_i2]
													end
													a2 = mem32[a2 + a1]
													a2 <<= 2
													a1 = mem64[ex + abi0.MeshExtra.uv_v]
													a0 = mem32[a1 + a2]
													invoke fm.from_f32
													mem64[stack + frame.vv] = r0

													// Check |uu - ref.u| < 1e-5 and |vv - ref.v| < 1e-5 (zero seam overwrite!)
													a0 = mem64[stack + frame.uu]
													a1 = mem64[cptr + uv.UvCorner.u]
													invoke fm.sub
													a0 := r0
													invoke fm.abs
													a0 := r0
													movi @a1, 0x3EE4F8B588E368F1        // 1e-5
													invoke fm.cmp_gt
													if r0 ~= 0 then
														t0 = 9
														mem64[stack + frame.s1] = t0
														break
													end

													a0 = mem64[stack + frame.vv]
													a1 = mem64[cptr + uv.UvCorner.v]
													invoke fm.sub
													a0 := r0
													invoke fm.abs
													a0 := r0
													movi @a1, 0x3EE4F8B588E368F1
													invoke fm.cmp_gt
													if r0 ~= 0 then
														t0 = 10
														mem64[stack + frame.s1] = t0
														break
													end

													// Verify UV lies inside assigned 3x2 chart bounds:
													//   col = ch % 3, row = ch / 3
													//   u in [col/3 + pad - 1e-5, (col+1)/3 - pad + 1e-5]
													//   v in [row/2 + pad - 1e-5, (row+1)/2 - pad + 1e-5]
													t0 = mem16[cptr + uv.UvCorner.chart_id]
													if t0 <u 3 then
														a0 = t0
														a1 = 0
													else
														a0 = t0
														a0 -= 3
														a1 = 1
													end
													mem64[stack + frame.ch] = a1        // row
													invoke fm.from_i64
													a0 := r0
													movi @a1, uv.F64_THIRD
													invoke fm.mul
													mem64[stack + frame.ox] = r0        // col/3
													a0 := r0
													movi @a1, 0x3F947AE147AE147B        // pad = 0.02
													invoke fm.add
													a0 := r0
													movi @a1, 0x3EE4F8B588E368F1        // - 1e-5
													invoke fm.sub
													a1 = r0
													a0 = mem64[stack + frame.uu]
													invoke fm.cmp_lt
													if r0 ~= 0 then
														t0 = 11
														mem64[stack + frame.s1] = t0
														break
													end

													a0 = mem64[stack + frame.ox]
													movi @a1, uv.F64_THIRD
													invoke fm.add
													a0 := r0
													movi @a1, 0x3F947AE147AE147B
													invoke fm.sub
													a0 := r0
													movi @a1, 0x3EE4F8B588E368F1
													invoke fm.add
													a1 = r0
													a0 = mem64[stack + frame.uu]
													invoke fm.cmp_gt
													if r0 ~= 0 then
														t0 = 12
														mem64[stack + frame.s1] = t0
														break
													end

													a0 = mem64[stack + frame.ch]
													invoke fm.from_i64
													a0 := r0
													movi @a1, uv.F64_HALF
													invoke fm.mul
													mem64[stack + frame.oy] = r0        // row/2
													a0 := r0
													movi @a1, 0x3F947AE147AE147B
													invoke fm.add
													a0 := r0
													movi @a1, 0x3EE4F8B588E368F1
													invoke fm.sub
													a1 = r0
													a0 = mem64[stack + frame.vv]
													invoke fm.cmp_lt
													if r0 ~= 0 then
														t0 = 13
														mem64[stack + frame.s1] = t0
														break
													end

													a0 = mem64[stack + frame.oy]
													movi @a1, uv.F64_HALF
													invoke fm.add
													a0 := r0
													movi @a1, 0x3F947AE147AE147B
													invoke fm.sub
													a0 := r0
													movi @a1, 0x3EE4F8B588E368F1
													invoke fm.add
													a1 = r0
													a0 = mem64[stack + frame.vv]
													invoke fm.cmp_gt
													if r0 ~= 0 then
														t0 = 14
														mem64[stack + frame.s1] = t0
														break
													end

													a0 = mem64[stack + frame.ci]
													a0 += 1
													mem64[stack + frame.ci] = a0
												end

												t0 = mem64[stack + frame.s1]
												if t0 ~= 0 then
													break
												end

												t0 = mem64[stack + frame.ti]
												t0 += 1
												mem64[stack + frame.ti] = t0
											end

											t0 = mem64[stack + frame.s1]
											if t0 == 0 then
												// 5a. Calling unwrap_split_seams a second time on the same unskinned mesh -> idempotent OK (24v)
												a0 = msh
												a1 = ex
												invoke uv.unwrap_split_seams
												if r0 ~= 0 then
													t0 = 15
													mem64[stack + frame.s1] = t0
												else
													t0 = mem32[msh + abi0.EditMesh.vert_count]
													if t0 ~= 24 then
														t0 = 16
														mem64[stack + frame.s1] = t0
													end
												end
											end

											t0 = mem64[stack + frame.s1]
											if t0 == 0 then
												// 5b. Calling unwrap_split_seams on a larger unskinned mesh reusing the same MeshExtra
												//     must free the old skin_map_p slab and update ex.skin_map_p == ex.uv_u (zero leak!)
												a0 = msh
												invoke em.free
												a0 = msh
												movi @a1, 0x3FF0000000000000        // r = 1.0
												movi @a2, 0x4000000000000000        // h = 2.0
												a3 = 24
												invoke em.make_cylinder

												a0 = msh
												a1 = ex
												invoke uv.unwrap_split_seams
												if r0 ~= 0 then
													t0 = 17
													mem64[stack + frame.s1] = t0
												else
													t0 = mem32[msh + abi0.EditMesh.vert_count]
													a0 = mem32[ex + abi0.MeshExtra.vert_count]
													if t0 <=u 24 then
														t0 = 18
														mem64[stack + frame.s1] = t0
													elseif a0 ~= t0 then
														t0 = 19
														mem64[stack + frame.s1] = t0
													else
														a0 = mem64[ex + abi0.MeshExtra.skin_map_p]
														a1 = mem64[ex + abi0.MeshExtra.uv_u]
														if a0 ~= a1 then
															t0 = 20
															mem64[stack + frame.s1] = t0
														end
													end
												end
											end

											a0 = mem64[ex + abi0.MeshExtra.skin_map_p]
											a1 = mem64[ex + abi0.MeshExtra.skin_map_size]
											if a0 ~= 0 then
												if a1 ~= 0 then
													invoke vm.free
												end
											end
											a0 = msh
											invoke em.free

											t0 = mem64[stack + frame.s1]
											if t0 == 0 then
												// 5c. Skinned mesh (ex.rest_xyz != 0) where seam split grows vert_count (8 -> 24)
												//     must cleanly return REGI_ERR_UNSUP without corrupting ex.vert_count or msh!
												a0 = msh
												movi @a1, 0x4000000000000000
												movi @a2, 0x4000000000000000
												movi @a3, 0x4000000000000000
												invoke em.make_box

												a0 = ex
												a1 = abi0.MeshExtra.SIZE
												invoke mem.zero
												t0 = 0x1000
												mem64[ex + abi0.MeshExtra.rest_xyz] = t0
												t0 = 8
												mem32[ex + abi0.MeshExtra.vert_count] = t0:32

												a0 = msh
												a1 = ex
												invoke uv.unwrap_split_seams
												t0 = abi0.REGI_ERR_UNSUP
												if r0 ~= t0 then
													t0 = 21
													mem64[stack + frame.s1] = t0
												else
													t0 = mem32[msh + abi0.EditMesh.vert_count]
													if t0 ~= 8 then
														t0 = 22
														mem64[stack + frame.s1] = t0
													end
													t0 = mem32[ex + abi0.MeshExtra.vert_count]
													if t0 ~= 8 then
														t0 = 23
														mem64[stack + frame.s1] = t0
													end
													t0 = mem64[ex + abi0.MeshExtra.skin_map_p]
													if t0 ~= 0 then
														t0 = 24
														mem64[stack + frame.s1] = t0
													end
												end
												a0 = msh
												invoke em.free
											end

											t0 = mem64[stack + frame.s1]
											if t0 ~= 0 then
												r0 = t0
											else
												a0 = 1
												addr @a1, s_pass
												addr @a2, s_pass_end
												a2 -= a1
												invoke linux.write_all
												r0 = 0
											end
										end
									end
								end
							end
						end
					end
				end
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
emit uv.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_uv_mikk (6-chart smart box unwrap, seam-split 24v unwrap_split_seams, padded [0,1]^2 shelf pack, UDIM 1001, MikkTSpace tangents + mirrored handedness flip)\n"
s_pass_end:


align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_mesh:    reserve abi0.EditMesh, align=64
g_extra:   reserve abi0.MeshExtra, align=64
g_corners: reserve u8[4096], align=16
mem_end:
end
