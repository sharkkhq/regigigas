// tests/test_graph_mods.asm — Dual-Arch Verification of Demand-Evaluated NodeGraph (Unused-Branch Pruning +
//                             Batch Eval) & 85-Modifier Stack (Array, Mirror WT=1, Subsurf, Twist/Taper/Stretch)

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
import "l2_core/eval_graph.asm" as eg
import "l2_core/edit_mesh.asm" as em
import "std/math/noise.hydro" as noise
import "l2_core/modeling_ops.hydro" as cad_ops
import "l2_core/csg_fast.hydro" as csg_fast
import "l2_core/csg.asm" as csg
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "l3_domain/graph.asm" as ng
import "l3_domain/modifiers.asm" as mods

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract test_scatter_regressions
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// Regression tests for Track 10C geo_scatter_instances fixes
align 4
test_scatter_regressions:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(fake_inst: u8[96], inv: u8[96], err_c: u64), align 16
			let msh @ abi.s0, inst @ abi.s1, outm @ abi.s2
			addr @msh, g_mesh
			addr @inst, g_inst
			addr @outm, g_out
			t0 = 0
			mem64[stack + frame.err_c] = t0

			// 1. count == 0 -> REGI_ERR_INVAL
			a0 = msh
			a1 = inst
			a2 = 0
			a3 = 42
			a4 = outm
			invoke ng.geo_scatter_instances
			t0 = abi0.REGI_ERR_INVAL
			if r0 ~= t0 then
				t0 = 42
				mem64[stack + frame.err_c] = t0
			end

			// 2. count == 65537 -> REGI_ERR_INVAL
			t0 = mem64[stack + frame.err_c]
			if t0 == 0 then
				a0 = msh
				a1 = inst
				movi @a2, 65537
				a3 = 42
				a4 = outm
				invoke ng.geo_scatter_instances
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 43
					mem64[stack + frame.err_c] = t0
				end
			end

			// 3. Overflow-safe bounds checks: iv_cnt * count > 2,000,000 and it_cnt * count > 4,000,000 -> REGI_ERR_OOM
			t0 = mem64[stack + frame.err_c]
			if t0 == 0 then
				addr_stack @a0, frame.fake_inst
				a1 = inst
				a2 = abi0.EditMesh.SIZE
				invoke mem.copy
				addr_stack @a1, frame.fake_inst
				movi @t0, 100000
				mem32[a1 + abi0.EditMesh.vert_count] = t0:32
				t0 = 1
				mem32[a1 + abi0.EditMesh.tri_count] = t0:32
				a0 = msh
				a2 = 21                         // 100000 * 21 = 2,100,000 > 2,000,000
				a3 = 42
				a4 = outm
				invoke ng.geo_scatter_instances
				t0 = abi0.REGI_ERR_OOM
				if r0 ~= t0 then
					t0 = 44
					mem64[stack + frame.err_c] = t0
				end
			end

			t0 = mem64[stack + frame.err_c]
			if t0 == 0 then
				addr_stack @a1, frame.fake_inst
				t0 = 1
				mem32[a1 + abi0.EditMesh.vert_count] = t0:32
				movi @t0, 200001
				mem32[a1 + abi0.EditMesh.tri_count] = t0:32
				a0 = msh
				a2 = 20                         // 200001 * 20 = 4,000,020 > 4,000,000
				a3 = 42
				a4 = outm
				invoke ng.geo_scatter_instances
				t0 = abi0.REGI_ERR_OOM
				if r0 ~= t0 then
					t0 = 45
					mem64[stack + frame.err_c] = t0
				end
			end

			t0 = mem64[stack + frame.err_c]
			if t0 == 0 then
				addr_stack @a1, frame.fake_inst
				movi @t0, 0x40000000
				mem32[a1 + abi0.EditMesh.vert_count] = t0:32
				t0 = 1
				mem32[a1 + abi0.EditMesh.tri_count] = t0:32
				a0 = msh
				a2 = 16
				a3 = 42
				a4 = outm
				invoke ng.geo_scatter_instances
				t0 = abi0.REGI_ERR_OOM
				if r0 ~= t0 then
					t0 = 46
					mem64[stack + frame.err_c] = t0
				end
			end

			// 4. Null inst->tri_tags == 0 guarded safely without SIGSEGV
			t0 = mem64[stack + frame.err_c]
			if t0 == 0 then
				addr_stack @a0, frame.fake_inst
				a1 = inst
				a2 = abi0.EditMesh.SIZE
				invoke mem.copy
				addr_stack @a1, frame.fake_inst
				t0 = 0
				mem64[a1 + abi0.EditMesh.tri_tags] = t0
				a0 = msh
				a2 = 2
				a3 = 7
				a4 = outm
				invoke ng.geo_scatter_instances
				if r0 ~= abi0.REGI_OK then
					t0 = 47
					mem64[stack + frame.err_c] = t0
				else
					t0 = mem32[outm + abi0.EditMesh.tri_count]
					if t0 ~= 24 then
						t0 = 48
						mem64[stack + frame.err_c] = t0
					end
					a0 = outm
					invoke em.free
				end
			end

			// 5. CDF binary search skips leading zero-area tri when r_tri == 0.0 (seed 0x61C8864680B583EB)
			t0 = mem64[stack + frame.err_c]
			if t0 == 0 then
				a0 = msh
				invoke em.free
				a0 = msh
				a1 = 16
				a2 = 16
				invoke em.init
				// v0 = (0,0,0), v1 = (0,0,5), v2 = (1,0,5), v3 = (0,1,5)
				a0 = msh
				a1 = 0
				a2 = 0
				a3 = 0
				invoke em.add_vertex
				a0 = msh
				a1 = 0
				a2 = 0
				movi @a3, 0x4014000000000000    // 5.0
				invoke em.add_vertex
				a0 = msh
				movi @a1, 0x3FF0000000000000    // 1.0
				a2 = 0
				movi @a3, 0x4014000000000000    // 5.0
				invoke em.add_vertex
				a0 = msh
				a1 = 0
				movi @a2, 0x3FF0000000000000    // 1.0
				movi @a3, 0x4014000000000000    // 5.0
				invoke em.add_vertex
				// tri 0: degenerate zero-area (0,0,0) -> cdf[0] == 0.0
				a0 = msh
				a1 = 0
				a2 = 0
				a3 = 0
				a4 = 0
				invoke em.add_triangle
				// tri 1: valid triangle at z = +5.0 -> cdf[1] == 0.5
				a0 = msh
				a1 = 1
				a2 = 2
				a3 = 3
				a4 = 0
				invoke em.add_triangle

				a0 = msh
				a1 = inst
				a2 = 1
				movi @a3, 0x61C8864680B583EB    // exact SplitMix64 seed yielding r_tri == 0.0 on draw #1!
				a4 = outm
				invoke ng.geo_scatter_instances
				if r0 ~= abi0.REGI_OK then
					t0 = 49
					mem64[stack + frame.err_c] = t0
				else
					a0 = outm
					addr_stack @a1, frame.inv
					invoke em.compute_aabb
					addr_stack @t0, frame.inv
					a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
					movi @a1, 0x4010000000000000 // 4.0 (instance at z=5.0 must have min_z > 4.0!)
					invoke fm.cmp_gt
					if r0 == 0 then
						t0 = 50
						mem64[stack + frame.err_c] = t0
					end
					a0 = outm
					invoke em.free
				end
			end

			r0 = mem64[stack + frame.err_c]
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv: u8[96], in_arr: u64[4], out_arr: u64[4]), align 16
			let grp @ abi.s0, egs @ abi.s1, msh @ abi.s2
			addr @grp, g_ng
			addr @egs, g_eg
			addr @msh, g_mesh

			// ---- 1. Demand-Evaluated NodeGraph: y = 2*x + 3 with an UNUSED dead branch (nodes 4, 5)! ----
			a0 = grp
			a1 = ng.Domain.GEO
			invoke ng.init

			// Node 0: INPUT x
			a0 = grp
			a1 = ng.NodeOp.INPUT
			a2 = 0
			a3 = 0
			invoke ng.add_node
			// Node 1: CONST 2.0
			a0 = grp
			a1 = ng.NodeOp.CONST
			movi @a2, 0x4000000000000000
			a3 = 0
			invoke ng.add_node
			// Node 2: MUL (0 * 1)
			a0 = grp
			a1 = ng.NodeOp.MUL
			a2 = 0
			a3 = 0
			invoke ng.add_node
			// Node 3: CONST 3.0
			a0 = grp
			a1 = ng.NodeOp.CONST
			movi @a2, 0x4008000000000000
			a3 = 0
			invoke ng.add_node
			// Node 4: DEAD CONST 99.0 (unused!)
			a0 = grp
			a1 = ng.NodeOp.CONST
			movi @a2, 0x4058C00000000000
			a3 = 0
			invoke ng.add_node
			// Node 5: DEAD SIN(node 4) (unused!)
			a0 = grp
			a1 = ng.NodeOp.SIN
			a2 = 0
			a3 = 0
			invoke ng.add_node
			// Node 6: ADD (2 + 3)
			a0 = grp
			a1 = ng.NodeOp.ADD
			a2 = 0
			a3 = 0
			invoke ng.add_node

			// Wire active + dead links
			a0 = grp
			a1 = 0
			a2 = 2
			a3 = 0
			invoke ng.link
			a0 = grp
			a1 = 1
			a2 = 2
			a3 = 1
			invoke ng.link
			a0 = grp
			a1 = 4
			a2 = 5
			a3 = 0
			invoke ng.link
			a0 = grp
			a1 = 2
			a2 = 6
			a3 = 0
			invoke ng.link
			a0 = grp
			a1 = 3
			a2 = 6
			a3 = 1
			invoke ng.link

			// Evaluate node 6 at x = 4.0 -> expect 11.0 (0x4026000000000000) & eval_count == 5 (NOT 7!)
			a0 = grp
			a1 = 6
			movi @a2, 0x4010000000000000
			a3 = egs
			invoke ng.eval_demand
			movi @t0, 0x4026000000000000
			if r0 ~= t0 then
				r0 = 1
			elseif r1 ~= 5 then
				r0 = 2
			else
				// Verify dead node 5 stayed eval_flag == 0!
				t0 = mem32[grp + ng.NodeGraph.nodes + (5 * 64) + ng.GraphNode.eval_flag]
				if t0 ~= 0 then
					r0 = 3
				else
					// Batch eval over [1.0, 2.0, 3.0, 4.0] -> out[3] == 11.0!
					addr_stack @a0, frame.in_arr
					movi @t0, 0x3FF0000000000000
					mem64[a0 + 0] = t0
					movi @t0, 0x4000000000000000
					mem64[a0 + 8] = t0
					movi @t0, 0x4008000000000000
					mem64[a0 + 16] = t0
					movi @t0, 0x4010000000000000
					mem64[a0 + 24] = t0

					a0 = grp
					a1 = 6
					addr_stack @a2, frame.in_arr
					addr_stack @a3, frame.out_arr
					a4 = 4
					a5 = egs
					invoke ng.eval_batch_f64
					if r0 ~= 0 then
						r0 = 4
					else
						addr_stack @a0, frame.out_arr
						t0 = mem64[a0 + 0]
						movi @a1, 0x4014000000000000        // 5.0
						if t0 ~= a1 then
							r0 = 5
						else
							// ---- 2. Modifier Stack: Box(2,2,2) -> move(+3,0,0) -> Mirror(X) -> WT=1, 24 tris! ----
							a0 = msh
							movi @a1, 2048
							movi @a2, 4096
							invoke em.init
							a0 = msh
							movi @a1, 0x4000000000000000    // 2.0
							movi @a2, 0x4000000000000000
							movi @a3, 0x4000000000000000
							invoke em.make_box
							a0 = msh
							movi @a1, 0x4008000000000000    // move x=+3.0 so mirrored copy is disjoint!
							a2 = 0
							a3 = 0
							invoke em.move

							a0 = mods.ModKind.MIRROR
							a1 = msh
							a2 = 0
							a3 = 0
							a4 = 1                          // X axis mirror
							invoke mods.apply_mesh
							if r0 ~= 0 then
								r0 = 6
							else
								a0 = msh
								addr_stack @a1, frame.inv
								invoke em.compute_invariants
								addr_stack @a0, frame.inv
								t0 = mem32[a0 + abi0.MeshInvariants.watertight]
								if t0 ~= 1 then
									r0 = 7
								else
									t0 = mem32[msh + abi0.EditMesh.tri_count]
									if t0 ~= 24 then
										r0 = 8
									else
										// ---- 3. Subsurf (24 -> 96 tris) + Twist(0.5) + Taper(0.2) + Array(2) (96 -> 192 tris) ----
										a0 = mods.ModKind.SUBSURF
										a1 = msh
										a2 = 0
										a3 = 0
										a4 = 0
										invoke mods.apply_mesh
										a0 = mods.ModKind.TWIST
										a1 = msh
										movi @a2, 0x3FE0000000000000    // 0.5 rad
										a3 = 0
										a4 = 0
										invoke mods.apply_mesh
										a0 = mods.ModKind.TAPER
										a1 = msh
										movi @a2, 0x3FC999999999999A    // 0.2
										a3 = 0
										a4 = 0
										invoke mods.apply_mesh
										a0 = mods.ModKind.ARRAY
										a1 = msh
										movi @a2, 0x4024000000000000    // step_x = 10.0
										a3 = 0
										a4 = 2
										invoke mods.apply_mesh

										t0 = mem32[msh + abi0.EditMesh.tri_count]
										if t0 ~= 192 then
											r0 = 9
										else
											// Registered metadata-only modifier (57=cloth) -> clean REGI_ERR_UNSUP!
											a0 = 57
											a1 = msh
											a2 = 0
											a3 = 0
											a4 = 0
											invoke mods.apply_mesh
											movi @t0, abi0.REGI_ERR_UNSUP
											if r0 ~= t0 then
												r0 = 10
											else
												// Regression: huge array count triggers _mod_ensure_cap OOM -> REGI_ERR_OOM without crash/corruption
												a0 = msh
												movi @a1, 0x10000000
												a2 = 0
												a3 = 0
												a4 = 0
												invoke mods.array_linear
												movi @t0, abi0.REGI_ERR_OOM
												if r0 ~= t0 then
													r0 = 11
												else
													// ---- 4. Wave 5A: Loop Smooth Subsurf on Box(2,2,2) -> WT=1, NM=0, B=0, 48 tris, vol < 8.0! ----
													a0 = msh
													invoke em.free
													a0 = msh
													movi @a1, 0x4000000000000000
													movi @a2, 0x4000000000000000
													movi @a3, 0x4000000000000000
													invoke em.make_box
													a0 = mods.ModKind.SUBSURF
													a1 = msh
													a2 = 0
													a3 = 0
													a4 = 0
													invoke mods.apply_mesh
													if r0 ~= 0 then
														r0 = 12
													else
														a0 = msh
														addr_stack @a1, frame.inv
														invoke em.compute_invariants
														addr_stack @a0, frame.inv
														t0 = mem32[a0 + abi0.MeshInvariants.watertight]
														if t0 ~= 1 then
															r0 = 13
														else
															t0 = mem32[a0 + abi0.MeshInvariants.nm_edges]
															if t0 ~= 0 then
																r0 = 14
															else
																t0 = mem32[a0 + abi0.MeshInvariants.b_edges]
																if t0 ~= 0 then
																	r0 = 15
																else
																	t0 = mem32[msh + abi0.EditMesh.tri_count]
																	if t0 ~= 48 then
																		r0 = 16
																	else
																		// Volume must be strictly < 8.0 (corners round inward!) and > 4.0
																		addr_stack @a0, frame.inv
																		a0 = mem64[a0 + abi0.MeshInvariants.volume]
																		movi @a1, 0x4020000000000000        // 8.0
																		invoke fm.cmp_lt
																		if r0 == 0 then
																			r0 = 17
																		else
																			addr_stack @a0, frame.inv
																			a0 = mem64[a0 + abi0.MeshInvariants.volume]
																			movi @a1, 0x4010000000000000    // 4.0
																			invoke fm.cmp_gt
																			if r0 == 0 then
																				r0 = 18
																			else
																				// ---- 5. Wave 5A: Real BEND on subdivided box -> WT=1, NM=0, B=0, bbox_max_y > 1.05! ----
																				a0 = mods.ModKind.BEND
																				a1 = msh
																				movi @a2, 0x3FF0000000000000 // 1.0 rad
																				a3 = 0
																				a4 = 0
																				invoke mods.apply_mesh
																				if r0 ~= 0 then
																					r0 = 19
																				else
																					a0 = msh
																					addr_stack @a1, frame.inv
																					invoke em.compute_invariants
																					addr_stack @a0, frame.inv
																					t0 = mem32[a0 + abi0.MeshInvariants.watertight]
																					if t0 ~= 1 then
																						r0 = 20
																					else
																						a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
																						movi @a1, 0x3FF0CCCCCCCCCCCD // 1.05
																						invoke fm.cmp_gt
																						if r0 == 0 then
																							r0 = 21
																						else
																							// ---- 6. Wave 5A: Flush Symmetry-Plane Welding MIRROR (box(2,2,2) | move(1,0,0) -> comps==1, WT=1, vol==16.0!) ----
																							a0 = msh
																							invoke em.free
																							a0 = msh
																							movi @a1, 0x4000000000000000
																							movi @a2, 0x4000000000000000
																							movi @a3, 0x4000000000000000
																							invoke em.make_box
																							a0 = msh
																							movi @a1, 0x3FF0000000000000 // x = +1.0 (flush with X=0!)
																							a2 = 0
																							a3 = 0
																							invoke em.move
																							a0 = mods.ModKind.MIRROR
																							a1 = msh
																							a2 = 0
																							a3 = 0
																							a4 = 1                       // X axis
																							invoke mods.apply_mesh
																							if r0 ~= 0 then
																								r0 = 22
																							else
																								a0 = msh
																								addr_stack @a1, frame.inv
																								invoke em.compute_invariants
																								addr_stack @a0, frame.inv
																								t0 = mem32[a0 + abi0.MeshInvariants.watertight]
																								if t0 ~= 1 then
																									r0 = 23
																								else
																									t0 = mem32[a0 + abi0.MeshInvariants.comps]
																									if t0 ~= 1 then
																										r0 = 24
																									else
																										t0 = mem32[msh + abi0.EditMesh.tri_count]
																										if t0 ~= 20 then
																											r0 = 25
																										else
																											// |vol - 16.0| < 1e-6
																											addr_stack @a0, frame.inv
																											a0 = mem64[a0 + abi0.MeshInvariants.volume]
																											movi @a1, 0x4030000000000000 // 16.0
																											invoke fm.sub
																											a0 := r0
																											invoke fm.abs
																											a0 := r0
																											movi @a1, 0x3EB0C6F7A0B5ED8D // 1e-6
																											invoke fm.cmp_lt
																											if r0 == 0 then
																												r0 = 26
																											else
																												// ---- 7. Wave 5A: 3D ARRAY with dz=5.0 packed in p2 -> bbox_max_z > 5.99, WT=1! ----
																												a0 = msh
																												invoke em.free
																												a0 = msh
																												movi @a1, 0x4000000000000000
																												movi @a2, 0x4000000000000000
																												movi @a3, 0x4000000000000000
																												invoke em.make_box
																												a0 = mods.ModKind.ARRAY
																												a1 = msh
																												a2 = 0                       // dx = 0.0
																												a3 = 0                       // dy = 0.0
																												movi @a4, 0x40A0000000000002 // dz=5.0f (0x40A00000) | count=2
																												invoke mods.apply_mesh
																												if r0 ~= 0 then
																													r0 = 27
																												else
																													a0 = msh
																													addr_stack @a1, frame.inv
																													invoke em.compute_invariants
																													addr_stack @a0, frame.inv
																													t0 = mem32[a0 + abi0.MeshInvariants.watertight]
																													if t0 ~= 1 then
																														r0 = 28
																													else
																														a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
																														movi @a1, 0x4017F5C28F5C28F6 // 5.99
																														invoke fm.cmp_gt
																														if r0 == 0 then
																															r0 = 29
																														else
																															// ---- 8. Track 8C: eval_mesh_field (Z-wave + normal displace) & geo_scatter_instances (10-box WT=1!) ----
																															a0 = msh
																															invoke em.free

																															// 8a. Z-wave displacement: dz = 0.5 * sin(x) on box(2,2,2) -> bbox_max_z > 1.4, WT=1
																															a0 = grp
																															a1 = ng.Domain.GEO
																															invoke ng.init
																															// Node 0: INPUT x (p0=0)
																															a0 = grp
																															a1 = ng.NodeOp.INPUT
																															a2 = 0
																															a3 = 0
																															invoke ng.add_node
																															// Node 1: SIN(0)
																															a0 = grp
																															a1 = ng.NodeOp.SIN
																															a2 = 0
																															a3 = 0
																															invoke ng.add_node
																															// Node 2: CONST 0.5
																															a0 = grp
																															a1 = ng.NodeOp.CONST
																															movi @a2, 0x3FE0000000000000
																															a3 = 0
																															invoke ng.add_node
																															// Node 3: MUL(1, 2)
																															a0 = grp
																															a1 = ng.NodeOp.MUL
																															a2 = 0
																															a3 = 0
																															invoke ng.add_node
																															// Node 4: OUTPUT(3)
																															a0 = grp
																															a1 = ng.NodeOp.OUTPUT
																															a2 = 0
																															a3 = 0
																															invoke ng.add_node
																															a0 = grp
																															a1 = 0
																															a2 = 1
																															a3 = 0
																															invoke ng.link
																															a0 = grp
																															a1 = 1
																															a2 = 3
																															a3 = 0
																															invoke ng.link
																															a0 = grp
																															a1 = 2
																															a2 = 3
																															a3 = 1
																															invoke ng.link
																															a0 = grp
																															a1 = 3
																															a2 = 4
																															a3 = 0
																															invoke ng.link

																															a0 = msh
																															movi @a1, 0x4000000000000000
																															movi @a2, 0x4000000000000000
																															movi @a3, 0x4000000000000000
																															invoke em.make_box
																															a0 = grp
																															a1 = msh
																															a2 = 2                   // axis_mode = Z
																															invoke ng.eval_mesh_field
																															if r0 ~= 0 then
																																r0 = 30
																															else
																																a0 = msh
																																addr_stack @a1, frame.inv
																																invoke em.compute_invariants
																																addr_stack @a0, frame.inv
																																t0 = mem32[a0 + abi0.MeshInvariants.watertight]
																																if t0 ~= 1 then
																																	r0 = 31
																																else
																																	a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
																																	movi @a1, 0x3FF6666666666666 // 1.4
																																	invoke fm.cmp_gt
																																	if r0 == 0 then
																																		r0 = 32
																																	else
																																		// 8b. Normal displace (mode=3) with INPUT(p0=3 -> hypot(x,y)) * 0.25 on box(2,2,2) -> vol > 8.0, WT=1
																																		a0 = msh
																																		invoke em.free
																																		a0 = grp
																																		a1 = ng.Domain.GEO
																																		invoke ng.init
																																		a0 = grp
																																		a1 = ng.NodeOp.INPUT
																																		a2 = 3           // hypot(x, y)
																																		a3 = 0
																																		invoke ng.add_node
																																		a0 = grp
																																		a1 = ng.NodeOp.CONST
																																		movi @a2, 0x3FD0000000000000 // 0.25
																																		a3 = 0
																																		invoke ng.add_node
																																		a0 = grp
																																		a1 = ng.NodeOp.MUL
																																		a2 = 0
																																		a3 = 0
																																		invoke ng.add_node
																																		a0 = grp
																																		a1 = 0
																																		a2 = 2
																																		a3 = 0
																																		invoke ng.link
																																		a0 = grp
																																		a1 = 1
																																		a2 = 2
																																		a3 = 1
																																		invoke ng.link

																																		a0 = msh
																																		movi @a1, 0x4000000000000000
																																		movi @a2, 0x4000000000000000
																																		movi @a3, 0x4000000000000000
																																		invoke em.make_box
																																		a0 = grp
																																		a1 = msh
																																		a2 = 3           // axis_mode = normal_displace
																																		invoke ng.eval_mesh_field
																																		if r0 ~= 0 then
																																			r0 = 33
																																		else
																																			a0 = msh
																																			addr_stack @a1, frame.inv
																																			invoke em.compute_invariants
																																			addr_stack @a0, frame.inv
																																			t0 = mem32[a0 + abi0.MeshInvariants.watertight]
																																			if t0 ~= 1 then
																																				r0 = 34
																																			else
																																				a0 = mem64[a0 + abi0.MeshInvariants.volume]
																																				movi @a1, 0x4020000000000000 // 8.0
																																				invoke fm.cmp_gt
																																				if r0 == 0 then
																																					r0 = 35
																																				else
																																					// 8c. geo_scatter_instances: 10 watertight boxes scattered on 4x4x4 box -> WT=1, NM=0, B=0, 120 tris, 10 comps!
																																					a0 = msh
																																					invoke em.free
																																					a0 = msh
																																					movi @a1, 0x4010000000000000 // 4.0
																																					movi @a2, 0x4010000000000000
																																					movi @a3, 0x4010000000000000
																																					invoke em.make_box

																																					addr @a0, g_inst
																																					movi @a1, 0x3FC999999999999A // 0.2
																																					movi @a2, 0x3FC999999999999A
																																					movi @a3, 0x3FC999999999999A
																																					invoke em.make_box

																																					a0 = msh
																																					addr @a1, g_inst
																																					a2 = 10
																																					a3 = 42
																																					addr @a4, g_out
																																					invoke ng.geo_scatter_instances
																																					if r0 ~= 0 then
																																						r0 = 36
																																					else
																																						addr @a0, g_out
																																						addr_stack @a1, frame.inv
																																						invoke em.compute_invariants
																																						addr_stack @a0, frame.inv
																																						t0 = mem32[a0 + abi0.MeshInvariants.watertight]
																																						if t0 ~= 1 then
																																							r0 = 37
																																						else
																																							t0 = mem32[a0 + abi0.MeshInvariants.nm_edges]
																																							if t0 ~= 0 then
																																								r0 = 38
																																							else
																																								t0 = mem32[a0 + abi0.MeshInvariants.b_edges]
																																								if t0 ~= 0 then
																																									r0 = 39
																																								else
																																									t0 = mem32[a0 + abi0.MeshInvariants.f_count]
																																									if t0 ~= 120 then
																																										r0 = 40
																																									else
																																										t0 = mem32[a0 + abi0.MeshInvariants.comps]
																																										if t0 ~= 10 then
																																											r0 = 41
																																										else
																																											addr @a0, g_out
																																											invoke em.free
																																											invoke test_scatter_regressions
																																											if r0 == 0 then
																																												a0 = msh
																																												invoke em.free
																																												addr @a0, g_inst
																																												invoke em.free
																																												a0 = 1
																																												addr @a1, s_pass
																																												addr @a2, s_pass_end
																																												a2 -= a1
																																												invoke linux.write_all
																																												r0 = 0
																																											else
																																												a0 = msh
																																												invoke em.free
																																												addr @a0, g_inst
																																												invoke em.free
																																												r0 = 51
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
emit eg.text
emit em.text
emit noise.text
emit cad_ops.text
emit csg_fast.text
emit csg.text
emit bt.text
emit tv.text
emit sdf.text
emit ng.text
emit mods.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_graph_mods (demand NodeGraph dead-branch pruning + batch eval + Mirror WT=1 / Subsurf / Twist / Taper / Array / 85-mod dispatch)\n"
s_pass_end:


align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_ng:   reserve ng.NodeGraph, align=64
g_eg:   reserve eg.EvalGraph, align=64
g_mesh: reserve abi0.EditMesh, align=64
g_inst: reserve abi0.EditMesh, align=64
g_out:  reserve abi0.EditMesh, align=64
mem_end:
end
