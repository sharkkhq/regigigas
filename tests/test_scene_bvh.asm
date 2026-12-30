// tests/test_scene_bvh.asm — Dual-Arch Verification of Unified Mixed-Scene TLAS (Tri-Mesh + Analytic SDF +
//                            Sparse Voxel BrickTree DDA + Exact SDF Interior Exit Trace)

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/atomic.asm" as atom
import "std/alloc/slab.asm" as slab
import "std/math/f16.hydro" as f16
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/crypto/blake3.hydro" as blake3
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "l4_render/path_trace/scene_bvh.asm" as bvh
import "l4_render/path_trace/pt_fast.hydro" as pt_fast

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 7680
	stack_net 0
end

contract _near
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract test_wave5b_bvh
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 6400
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
			movi @a1, 0x3F50624DD2F1A9FC        // 1e-3
			invoke fm.cmp_lt
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(df: u8[96], op: u8[64], off: u8[24], ray: u8[48], hit: u8[96]), align 16
			let sc @ abi.s0, msh @ abi.s1, tree @ abi.s2
			addr @sc, g_scene
			addr @msh, g_mesh
			addr @tree, g_tree

			a0 = sc
			invoke bvh.init

			// ---- Instance 0: Tri-Mesh Box(2,2,2) at (-4, 0, 0) ----
			a0 = msh
			movi @a1, 0x4000000000000000        // 2.0
			movi @a2, 0x4000000000000000
			movi @a3, 0x4000000000000000
			invoke em.make_box
			a0 = msh
			movi @a1, 0xC010000000000000        // -4.0
			a2 = 0
			a3 = 0
			invoke em.move
			a0 = sc
			a1 = msh
			a2 = 1
			invoke bvh.add_mesh

			// ---- Instance 1: Analytic SDF Sphere(r=1.0) at (0, 0, 0) ----
			addr_stack @a0, frame.df
			a1 = 96
			invoke mem.zero
			addr_stack @a0, frame.op
			a1 = 64
			invoke mem.zero
			addr_stack @a0, frame.op
			t0 = tv.FieldOpKind.PRIM_SPHERE
			mem16[a0 + tv.FieldOp.opcode] = t0
			movi @t0, 0x3F800000                // r=1.0f
			mem32[a0 + tv.FieldOp.p + 0] = t0:32
			addr_stack @a1, frame.df
			mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
			t0 = 1
			mem32[a1 + tv.DistanceField.op_count] = t0:32
			movi @t0, 0xBF800000                // -1.0f
			mem32[a1 + tv.DistanceField.bbox_min + 0] = t0:32
			mem32[a1 + tv.DistanceField.bbox_min + 4] = t0:32
			mem32[a1 + tv.DistanceField.bbox_min + 8] = t0:32
			movi @t0, 0x3F800000                // +1.0f
			mem32[a1 + tv.DistanceField.bbox_max + 0] = t0:32
			mem32[a1 + tv.DistanceField.bbox_max + 4] = t0:32
			mem32[a1 + tv.DistanceField.bbox_max + 8] = t0:32
			mem32[a1 + tv.DistanceField.lipschitz_global] = t0:32

			a0 = sc
			addr_stack @a1, frame.df
			a2 = 2
			a3 = 0
			movi @a4, 0x3F000000                // sigma_t = 0.5f
			invoke bvh.add_sdf

			// ---- Instance 2: Sparse Voxel BrickTree (1x1x1 voxel at (0,0,0), world origin (4, -0.5, -0.5), pitch=1.0) ----
			a0 = tree
			movi @a1, bvh.PT_F64_ONE            // voxel_size = 1.0 (f64)
			movi @a2, 4096                      // page_size
			invoke bt.init
			a0 = tree
			a1 = 0
			a2 = 0
			a3 = 0
			a4 = 7                              // palette color 7
			invoke bt.set_voxel

			addr_stack @a0, frame.off
			movi @t0, 0x4010000000000000        // +4.0
			mem64[a0 + 0] = t0
			movi @t0, 0xBFE0000000000000        // -0.5
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0
			a0 = sc
			a1 = tree
			a2 = 3
			addr_stack @a3, frame.off
			a4 = 4
			invoke bvh.add_voxel

			// Build 2-level BVH2 (TLAS over 3 instances + BLAS over 12-tri box mesh)!
			a0 = sc
			invoke bvh.build_bvh
			t0 = mem32[sc + bvh.PtScene.tlas_count]
			if r0 ~= 0 then
				r0 = 20
			elseif t0 <u 3 then
				r0 = 21
			else
				// Verify BLAS for instance 0 (12-tri box) was built with >= 3 nodes!
				a0 = mem64[sc + bvh.PtScene.blas_table]
				t0 = mem32[a0 + bvh.BlasEntry.node_count]
				if t0 <u 3 then
					r0 = 22
				else

					// ---- Test 1: Ray along +Z from (-4, 0, -5) -> hits Tri-Mesh Box at t = 4.0 (z = -1) ----
					addr_stack @a0, frame.ray
					movi @t0, 0xC010000000000000        // -4.0
					mem64[a0 + bvh.PtRay.ox] = t0
					t0 = 0
					mem64[a0 + bvh.PtRay.oy] = t0
					movi @t0, 0xC014000000000000        // -5.0
					mem64[a0 + bvh.PtRay.oz] = t0
					t0 = 0
					mem64[a0 + bvh.PtRay.dx] = t0
					mem64[a0 + bvh.PtRay.dy] = t0
					movi @t0, bvh.PT_F64_ONE
					mem64[a0 + bvh.PtRay.dz] = t0

					a0 = sc
					addr_stack @a1, frame.ray
					movi @a2, bvh.PT_F64_SDF_TOL
					movi @a3, 0x4059000000000000        // 100.0
					addr_stack @a4, frame.hit
					invoke bvh.trace_closest
					if r0 ~= 1 then
						r0 = 1
					else
						addr_stack @a0, frame.hit
						t0 = mem32[a0 + bvh.PtHit.kind]
						if t0 ~= bvh.RAY_INST_TRI_MESH then
							r0 = 2
						else
							a0 = mem64[a0 + bvh.PtHit.t]
							movi @a1, 0x4010000000000000    // 4.0
							invoke _near
							if r0 == 0 then
								r0 = 3
							else
								// ---- Test 2: Ray from (0, 0, -5) -> hits Analytic SDF Sphere at t = 4.0 ----
								addr_stack @a0, frame.ray
								t0 = 0
								mem64[a0 + bvh.PtRay.ox] = t0
								a0 = sc
								addr_stack @a1, frame.ray
								movi @a2, bvh.PT_F64_SDF_TOL
								movi @a3, 0x4059000000000000
								addr_stack @a4, frame.hit
								invoke bvh.trace_closest
								if r0 ~= 1 then
									r0 = 4
								else
									addr_stack @a0, frame.hit
									t0 = mem32[a0 + bvh.PtHit.kind]
									if t0 ~= bvh.RAY_INST_SDF then
										r0 = 5
									else
										a0 = mem64[a0 + bvh.PtHit.t]
										movi @a1, 0x4010000000000000    // 4.0
										invoke _near
										if r0 == 0 then
											r0 = 6
										else
											// ---- Test 3: Ray from (4.5, 0, -5) -> hits Voxel DDA at t = 4.5 (z=-0.5), color=7 ----
											addr_stack @a0, frame.ray
											movi @t0, 0x4012000000000000    // 4.5
											mem64[a0 + bvh.PtRay.ox] = t0
											a0 = sc
											addr_stack @a1, frame.ray
											movi @a2, bvh.PT_F64_SDF_TOL
											movi @a3, 0x4059000000000000
											addr_stack @a4, frame.hit
											invoke bvh.trace_closest
											if r0 ~= 1 then
												r0 = 7
											else
												addr_stack @a0, frame.hit
												t0 = mem32[a0 + bvh.PtHit.kind]
												if t0 ~= bvh.RAY_INST_VOXEL then
													r0 = 8
												else
													t0 = mem32[a0 + bvh.PtHit.prim_id]
													if t0 ~= 7 then
														r0 = 9
													else
														a0 = mem64[a0 + bvh.PtHit.t]
														movi @a1, 0x4012000000000000    // 4.5
														invoke _near
														if r0 == 0 then
															r0 = 10
														else
															// ---- Test 4: Certified SDF Interior Exit Trace: from (0,0,-0.5) along +Z -> exact exit at t = 1.5! ----
															addr_stack @a0, frame.ray
															t0 = 0
															mem64[a0 + bvh.PtRay.ox] = t0
															movi @t0, 0xBFE0000000000000    // -0.5
															mem64[a0 + bvh.PtRay.oz] = t0
															addr_stack @a0, frame.ray
															a1 = sc
															a1 += bvh.PtScene.insts + 64    // Instance 1 = SDF Sphere
															movi @a2, 0x4024000000000000    // 10.0
															invoke bvh.sdf_trace_exit
															a0 := r0
															movi @a1, 0x3FF8000000000000    // exact 1.5
															invoke _near
															if r0 == 0 then
																r0 = 11
															else
																// ---- Test 5: Step-0 Voxel X-Face Normal: ray from (2.0, 0, 0) along +X hits [4..5]x[-0.5..0.5]^2 at t=2.0 with nx=-1.0! ----
																addr_stack @a0, frame.ray
																movi @t0, 0x4000000000000000        // ox = 2.0
																mem64[a0 + bvh.PtRay.ox] = t0
																t0 = 0
																mem64[a0 + bvh.PtRay.oy] = t0
																mem64[a0 + bvh.PtRay.oz] = t0
																movi @t0, bvh.PT_F64_ONE            // dx = +1.0
																mem64[a0 + bvh.PtRay.dx] = t0
																t0 = 0
																mem64[a0 + bvh.PtRay.dy] = t0
																mem64[a0 + bvh.PtRay.dz] = t0

																a0 = sc
																addr_stack @a1, frame.ray
																movi @a2, bvh.PT_F64_SDF_TOL
																movi @a3, 0x4059000000000000
																addr_stack @a4, frame.hit
																invoke bvh.trace_closest
																if r0 ~= 1 then
																	r0 = 12
																else
																	addr_stack @a0, frame.hit
																	a0 = mem64[a0 + bvh.PtHit.nx]
																	movi @a1, bvh.PT_F64_NEG_ONE    // exact -1.0
																	invoke _near
																	if r0 == 0 then
																		r0 = 13
																	else
																		a0 = sc
																		invoke bvh.destroy
																		a0 = msh
																		invoke em.free
																		a0 = tree
																		invoke bt.destroy
																		invoke test_wave5b_bvh
																		if r0 == 0 then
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
				end
			end
		end
		ret
	end

// Wave 5B BVH verification: 80-mesh dynamic instance growth (>64 cap) + exact hit_tri & barycentric (u, v) recovery
align 4
test_wave5b_bvh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ray: u8[48], hit: u8[96], bmin: u8[24], bmax: u8[24], res: u64, rx: u64, ry: u64, rz: u64, bw: u64), align 16
			let sc @ abi.s0, marr @ abi.s1, idx @ abi.s2, mp @ abi.s3
			addr @sc, g_scene
			addr @marr, g_many_meshes
			t0 = 0
			mem64[stack + frame.res] = t0

			a0 = sc
			invoke bvh.init

			// Create 80 distinct 1x1x1 box meshes at x = 2*i (i = 0..79) and add all 80 to scene!
			idx = 0
			while idx <u 80 do
				mp = idx
				a0 = abi0.EditMesh.SIZE
				mp *= a0
				mp += marr
				a0 = mp
				movi @a1, bvh.PT_F64_ONE
				movi @a2, bvh.PT_F64_ONE
				movi @a3, bvh.PT_F64_ONE
				invoke em.make_box

				a0 = idx
				a0 <<= 1                            // 2 * idx
				invoke fm.from_i64
				a1 = r0
				a0 = mp
				a2 = 0
				a3 = 0
				invoke em.move

				a0 = sc
				a1 = mp
				a2 = idx
				invoke bvh.add_mesh
				if r0 ~= idx then
					t0 = 30
					mem64[stack + frame.res] = t0
					break
				end
				idx += 1
			end

			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				t0 = mem32[sc + bvh.PtScene.inst_count]
				if t0 ~= 80 then
					t0 = 31
					mem64[stack + frame.res] = t0
				end
			end

			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = sc
				invoke bvh.build_bvh
				if r0 ~= 0 then
					t0 = 32
					mem64[stack + frame.res] = t0
				end
			end

			// Verify scene_bounds diagonal > 150.0
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = sc
				addr_stack @a1, frame.bmin
				addr_stack @a2, frame.bmax
				invoke bvh.scene_bounds
				a0 := r0
				movi @a1, 0x4062C00000000000        // 150.0
				invoke fm.cmp_gt
				if r0 == 0 then
					t0 = 33
					mem64[stack + frame.res] = t0
				end
			end

			// Trace ray hitting mesh 75 (centered at x=150.0, offset x=150.15, y=0.2, z=-5 -> +Z)
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @t0, 0x4062C4CCCCCCCCCD        // 150.15
				mem64[a0 + bvh.PtRay.ox] = t0
				movi @t0, 0x3FC999999999999A        // 0.2
				mem64[a0 + bvh.PtRay.oy] = t0
				movi @t0, 0xC014000000000000        // -5.0
				mem64[a0 + bvh.PtRay.oz] = t0
				t0 = 0
				mem64[a0 + bvh.PtRay.dx] = t0
				mem64[a0 + bvh.PtRay.dy] = t0
				movi @t0, bvh.PT_F64_ONE
				mem64[a0 + bvh.PtRay.dz] = t0

				a0 = sc
				addr_stack @a1, frame.ray
				movi @a2, bvh.PT_F64_SDF_TOL
				movi @a3, 0x4059000000000000        // 100.0
				addr_stack @a4, frame.hit
				invoke bvh.trace_closest
				if r0 ~= 1 then
					t0 = 34
					mem64[stack + frame.res] = t0
				else
					addr_stack @a0, frame.hit
					t0 = mem32[a0 + bvh.PtHit.inst_idx]
					if t0 ~= 75 then
						t0 = 35
						mem64[stack + frame.res] = t0
					else
						// Verify barycentric coordinates (u, v) reconstruct exact hit.px on mesh 75[hit_tri]!
						t0 = mem32[a0 + bvh.PtHit.hit_tri]
						t1 = mem32[a0 + bvh.PtHit.prim_id]
						if t0 ~= t1 then
							t0 = 36
							mem64[stack + frame.res] = t0
						else
							// w = 1 - u - v >= 0
							movi @a0, bvh.PT_F64_ONE
							addr_stack @t0, frame.hit
							a1 = mem64[t0 + bvh.PtHit.bary_u]
							invoke fm.sub
							a0 := r0
							addr_stack @t0, frame.hit
							a1 = mem64[t0 + bvh.PtHit.bary_v]
							invoke fm.sub
							mem64[stack + frame.bw] = r0

							// Reconstruct X = w*v0.x + u*v1.x + v*v2.x and compare with hit.px!
							mp = 75
							a0 = abi0.EditMesh.SIZE
							mp *= a0
							mp += marr
							addr_stack @t0, frame.hit
							idx = mem32[t0 + bvh.PtHit.hit_tri]
							idx <<= 2

							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a0 = mem32[a0 + idx]
							a0 <<= 3
							a1 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a1 + a0]
							a1 = mem64[stack + frame.bw]
							invoke fm.mul
							mem64[stack + frame.rx] = r0

							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a0 = mem32[a0 + idx]
							a0 <<= 3
							a1 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a1 + a0]
							addr_stack @t0, frame.hit
							a1 = mem64[t0 + bvh.PtHit.bary_u]
							invoke fm.mul
							a0 := r0
							a1 = mem64[stack + frame.rx]
							invoke fm.add
							mem64[stack + frame.rx] = r0

							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a0 = mem32[a0 + idx]
							a0 <<= 3
							a1 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a1 + a0]
							addr_stack @t0, frame.hit
							a1 = mem64[t0 + bvh.PtHit.bary_v]
							invoke fm.mul
							a0 := r0
							a1 = mem64[stack + frame.rx]
							invoke fm.add
							a0 := r0
							addr_stack @t0, frame.hit
							a1 = mem64[t0 + bvh.PtHit.px]
							invoke _near
							if r0 == 0 then
								t0 = 37
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			// Cleanup all 80 meshes + dynamic PtScene!
			a0 = sc
			invoke bvh.destroy
			idx = 0
			while idx <u 80 do
				mp = idx
				a0 = abi0.EditMesh.SIZE
				mp *= a0
				mp += marr
				a0 = mp
				invoke em.free
				idx += 1
			end

			r0 = mem64[stack + frame.res]
		end
		ret
	end

emit mem.text
emit atom.text
emit slab.text
emit slab.linux
emit f16.text
emit fb.text
emit m3d.text
emit blake3.text
emit linux.text
emit vm.text
emit fm.text
emit em.text
emit bt.text
emit tv.text
emit sdf.text
emit bvh.text
emit pt_fast.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_scene_bvh (unified mixed-scene TLAS: Tri-Mesh Moller-Trumbore + Analytic SDF + Voxel 3D DDA + certified SDF interior exit)\n"
s_pass_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_scene:       reserve bvh.PtScene, align=64
g_mesh:        reserve abi0.EditMesh, align=64
g_tree:        reserve bt.BrickTree, align=64
g_many_meshes: reserve u8[7680], align=64
mem_end:
end
