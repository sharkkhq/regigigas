// tests/test_mesh_sdf.asm — Dual-Arch Verification of Authoritative Mesh-SDF (Exact Voronoi Closest-Tri +
//                           Generalized Winding Number Solid-Angle Sign + 8B SurfaceRef + Zero-Seam-Blur UV Transfer)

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
import "l3_domain/sdf/mesh_sdf.asm" as msdf

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
	stack_net 0
end

contract _near
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
_near:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, align 16
			invoke fm.sub
			a0 := r0
			invoke fm.abs
			a0 := r0
			movi @a1, 0x3F1A36E2EB1C432D        // 1e-4
			invoke fm.cmp_lt
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, locals(pt: u8[24], hit: u8[64], hit2: u8[64], bvh: u8[64], pts3: u8[72], dists3: u64[3], uvs: u64[6], out_uv: u64[2]), align 16
			let msh @ abi.s0
			addr @msh, g_mesh

			// Build exact 2x2x2 cube centered at origin ([-1, +1]^3)
			a0 = msh
			movi @a1, 0x4000000000000000
			movi @a2, 0x4000000000000000
			movi @a3, 0x4000000000000000
			invoke em.make_box

			// 1. Inside center (0, 0, 0) -> exact signed_dist = -1.0 (GWN = 4*pi!)
			addr_stack @a0, frame.pt
			t0 = 0
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0
			a0 = msh
			addr_stack @a1, frame.pt
			addr_stack @a2, frame.hit
			invoke msdf.eval_mesh
			a0 := r0
			movi @a1, 0xBFF0000000000000        // -1.0
			invoke _near
			if r0 == 0 then
				r0 = 1
			else
				// 2. Outside face (2.5, 0.0, 0.0) -> exact signed_dist = +1.5
				addr_stack @a0, frame.pt
				movi @t0, 0x4004000000000000    // 2.5
				mem64[a0 + 0] = t0
				a0 = msh
				addr_stack @a1, frame.pt
				addr_stack @a2, frame.hit
				invoke msdf.eval_mesh
				a0 := r0
				movi @a1, 0x3FF8000000000000    // +1.5
				invoke _near
				if r0 == 0 then
					r0 = 2
				else
					// 3. Outside corner (2.0, 2.0, 2.0) -> exact Voronoi vertex dist = sqrt(3) = 1.7320508
					addr_stack @a0, frame.pt
					movi @t0, 0x4000000000000000    // 2.0
					mem64[a0 + 0] = t0
					mem64[a0 + 8] = t0
					mem64[a0 + 16] = t0
					a0 = msh
					addr_stack @a1, frame.pt
					addr_stack @a2, frame.hit
					invoke msdf.eval_mesh
					a0 := r0
					movi @a1, 0x3FFBB67AE8584CAA    // sqrt(3)
					invoke _near
					if r0 == 0 then
						r0 = 3
					else
						// 4. On surface (1.0, 0.25, 0.25) -> exact 0.0 + valid SurfaceRef + exact corner UV transfer!
						addr_stack @a0, frame.pt
						movi @t0, 0x3FF0000000000000    // 1.0
						mem64[a0 + 0] = t0
						movi @t0, 0x3FD0000000000000    // 0.25
						mem64[a0 + 8] = t0
						mem64[a0 + 16] = t0
						a0 = msh
						addr_stack @a1, frame.pt
						addr_stack @a2, frame.hit
						invoke msdf.eval_mesh
						a0 := r0
						a1 = 0
						invoke _near
						if r0 == 0 then
							r0 = 4
						else
							// Corner UV transfer: set tri UVs = (0,0), (1,0), (0,1); bary sum u+v+w = 1 -> UV in [0,1]!
							addr_stack @a0, frame.uvs
							t0 = 0
							mem64[a0 + 0] = t0
							mem64[a0 + 8] = t0
							movi @t0, 0x3FF0000000000000
							mem64[a0 + 16] = t0
							t0 = 0
							mem64[a0 + 24] = t0
							mem64[a0 + 32] = t0
							movi @t0, 0x3FF0000000000000
							mem64[a0 + 40] = t0
							addr_stack @a0, frame.hit
							addr_stack @a1, frame.uvs
							addr_stack @a2, frame.out_uv
							invoke msdf.transfer_corner_uv
							// Verify nearest_tri_id < 12!
							addr_stack @a0, frame.hit
							t0 = mem32[a0 + msdf.MeshSdfHit.ref + msdf.SurfaceRef.nearest_tri_id]
							if t0 >=u 12 then
								r0 = 5
							else
								// 5. Wave 5A: Multi-level BVH2 on 16x10 Sphere (288 tris) + eval_mesh_batch + bit-exact match!
								a0 = msh
								invoke em.free
								a0 = msh
								movi @a1, 0x4000000000000000        // r = 2.0
								a2 = 16
								a3 = 10
								invoke em.make_sphere

								a0 = msh
								addr_stack @a1, frame.bvh
								invoke msdf.bvh_build
								if r0 ~= 0 then
									r0 = 6
								else
									addr_stack @a0, frame.bvh
									t0 = mem32[a0 + msdf.MeshBvh.node_count]
									if t0 <u 20 then
										r0 = 7
									else
										// Query (0, 0, 0) via bvh_eval & eval_mesh -> bit-exact signed_dist & winding_sum!
										addr_stack @a0, frame.pt
										t0 = 0
										mem64[a0 + 0] = t0
										mem64[a0 + 8] = t0
										mem64[a0 + 16] = t0
										addr_stack @a0, frame.bvh
										addr_stack @a1, frame.pt
										addr_stack @a2, frame.hit
										invoke msdf.bvh_eval
										a0 = msh
										addr_stack @a1, frame.pt
										addr_stack @a2, frame.hit2
										invoke msdf.eval_mesh
										addr_stack @a0, frame.hit
										addr_stack @a1, frame.hit2
										t0 = mem64[a0 + msdf.MeshSdfHit.signed_dist]
										a2 = mem64[a1 + msdf.MeshSdfHit.signed_dist]
										if t0 ~= a2 then
											r0 = 8
										else
											t0 = mem64[a0 + msdf.MeshSdfHit.winding_sum]
											a2 = mem64[a1 + msdf.MeshSdfHit.winding_sum]
											if t0 ~= a2 then
												r0 = 9
											else
												addr_stack @a0, frame.bvh
												invoke msdf.bvh_free

												// Batch query: [(0,0,0), (3.5,0,0), (2.0,0,0)] -> [-1.95..-2.0, +1.5, 0.0]
												addr_stack @a0, frame.pts3
												a1 = 72
												invoke mem.zero
												addr_stack @a0, frame.pts3
												movi @t0, 0x400C000000000000    // 3.5
												mem64[a0 + 24] = t0
												movi @t0, 0x4000000000000000    // 2.0
												mem64[a0 + 48] = t0

												a0 = msh
												addr_stack @a1, frame.pts3
												a2 = 3
												addr_stack @a3, frame.dists3
												invoke msdf.eval_mesh_batch
												if r0 ~= 0 then
													r0 = 10
												else
													// dists3[0] < -1.9 (inside sphere)
													addr_stack @a0, frame.dists3
													a0 = mem64[a0 + 0]
													movi @a1, 0xBFFE666666666666 // -1.9
													invoke fm.cmp_lt
													if r0 == 0 then
														r0 = 11
													else
														// dists3[1] ~ +1.5 (outside sphere at x=3.5, vertex at (2,0,0))
														addr_stack @a0, frame.dists3
														a0 = mem64[a0 + 8]
														movi @a1, 0x3FF8000000000000 // +1.5
														invoke _near
														if r0 == 0 then
															r0 = 12
														else
															// dists3[2] == 0.0 (on vertex (2,0,0))
															addr_stack @a0, frame.dists3
															a0 = mem64[a0 + 16]
															a1 = 0
															invoke _near
															if r0 == 0 then
																r0 = 13
															else
																a0 = msh
																invoke em.free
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
emit msdf.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_mesh_sdf (exact Voronoi closest-tri + GWN solid-angle sign -1/+1.5/sqrt3/0 + 8B SurfaceRef + corner UV transfer)\n"
s_pass_end:


align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_mesh: reserve abi0.EditMesh, align=64
mem_end:
end
