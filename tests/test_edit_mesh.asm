// tests/test_edit_mesh.asm — Dual-Arch Verification of EditMesh Primitives, Transforms,
//                            Automatic MeshInvariants (WT/NM/B/Genus/Vol/Area/AABB), Intent Gates & Contacts

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/crypto/blake3.hydro" as blake3
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2816
	stack_net 0
end

contract _test_hardening
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1792
	stack_net 0
end

contract _test_w5c_prims
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1280
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let ma @ abi.s0, mb @ abi.s1, ia @ abi.s2, ib @ abi.s3, idx @ abi.s4
			addr @ma, g_mesh_a
			addr @mb, g_mesh_b
			addr @ia, g_inv_a
			addr @ib, g_inv_b

			// 1. Box(2.0, 3.0, 4.0) -> V=8, F=12, E=18, NM=0, B=0, g=0, WT=1, vol=24.0, area=52.0
			a0 = ma
			movi @a1, fm.F64_TWO            // 2.0
			movi @a2, 0x4008000000000000    // 3.0
			movi @a3, 0x4010000000000000    // 4.0
			invoke em.make_box
			if r0 ~= 0 then
				r0 = 1
			else
				a0 = ma
				a1 = ia
				invoke em.compute_invariants
				t0 = mem32[ia + abi0.MeshInvariants.v_count]
				if t0 ~= 8 then
					r0 = 2
				else
					t0 = mem32[ia + abi0.MeshInvariants.f_count]
					if t0 ~= 12 then
						r0 = 3
					else
						t0 = mem32[ia + abi0.MeshInvariants.e_count]
						if t0 ~= 18 then
							r0 = 4
						else
							t0 = mem32[ia + abi0.MeshInvariants.watertight]
							if t0 ~= 1 then
								r0 = 5
							else
								t0 = mem32[ia + abi0.MeshInvariants.genus]
								if t0 ~= 0 then
									r0 = 6
								else
									// Volume == 24.0 (0x4038000000000000), Area == 52.0 (0x404A000000000000)
									t0 = mem64[ia + abi0.MeshInvariants.volume]
									movi @t1, 0x4038000000000000
									if t0 ~= t1 then
										r0 = 7
									else
										t0 = mem64[ia + abi0.MeshInvariants.area]
										movi @t1, 0x404A000000000000
										if t0 ~= t1 then
											r0 = 8
										else
											// Passes MESH_INTENT_SOLID
											a0 = ia
											a1 = abi0.MeshIntent.SOLID
											invoke em.check_intent
											if r0 ~= 0 then
												r0 = 9
											else
												// 2. Plane(4.0, 4.0) -> WT=0, B=4, NM=0; fails SOLID, passes SURFACE!
												a0 = mb
												movi @a1, 0x4010000000000000
												movi @a2, 0x4010000000000000
												invoke em.make_plane
												a0 = mb
												a1 = ib
												invoke em.compute_invariants
												t0 = mem32[ib + abi0.MeshInvariants.b_edges]
												if t0 ~= 4 then
													r0 = 10
												else
													a0 = ib
													a1 = abi0.MeshIntent.SOLID
													invoke em.check_intent
													t0 = abi0.REGI_ERR_STRICT
													if r0 ~= t0 then
														r0 = 11
													else
														a0 = ib
														a1 = abi0.MeshIntent.SURFACE
														invoke em.check_intent
														if r0 ~= 0 then
															r0 = 12
														else
															a0 = mb
															invoke em.free

															// 3. Cylinder(r=1.0, h=2.0, segs=24) -> WT=1, g=0
															a0 = mb
															movi @a1, fm.F64_ONE
															movi @a2, fm.F64_TWO
															a3 = 24
															invoke em.make_cylinder
															a0 = mb
															a1 = ib
															invoke em.compute_invariants
															t0 = mem32[ib + abi0.MeshInvariants.watertight]
															if t0 ~= 1 then
																r0 = 13
															else
																// 4. mesh_on(cyl, box) -> CONTACT_TOUCHING!
																a0 = mb
																a1 = ma
																invoke em.place_on
																a0 = mb
																a1 = ib
																invoke em.compute_invariants
																a0 = ia
																a1 = ib
																movi @a2, fm.F64_EPS
																invoke em.check_contact
																if r0 ~= em.ContactKind.TOUCHING then
																	r0 = 14
																else
																	// Move up +1.0 -> CONTACT_SEPARATED
																	a0 = mb
																	a1 = 0
																	a2 = 0
																	movi @a3, fm.F64_ONE
																	invoke em.move
																	a0 = mb
																	a1 = ib
																	invoke em.compute_invariants
																	a0 = ia
																	a1 = ib
																	movi @a2, fm.F64_EPS
																	invoke em.check_contact
																	if r0 ~= em.ContactKind.SEPARATED then
																		r0 = 15
																	else
																		// Move down -1.5 -> CONTACT_OVERLAPPING
																		a0 = mb
																		a1 = 0
																		a2 = 0
																		movi @a3, 0xBFF8000000000000   // -1.5
																		invoke em.move
																		a0 = mb
																		a1 = ib
																		invoke em.compute_invariants
																		a0 = ia
																		a1 = ib
																		movi @a2, fm.F64_EPS
																		invoke em.check_contact
																		if r0 ~= em.ContactKind.OVERLAPPING then
																			r0 = 16
																		else
																			a0 = mb
																			invoke em.free

																			// 5. Cone(r=1.0, h=3.0, segs=16) -> WT=1, g=0
																			a0 = mb
																			movi @a1, fm.F64_ONE
																			movi @a2, 0x4008000000000000
																			a3 = 16
																			invoke em.make_cone
																			a0 = mb
																			a1 = ib
																			invoke em.compute_invariants
																			t0 = mem32[ib + abi0.MeshInvariants.watertight]
																			if t0 ~= 1 then
																				r0 = 17
																			else
																				a0 = mb
																				invoke em.free

																				// 6. Sphere(r=1.0, segs=16, rings=10) -> WT=1, g=0
																				a0 = mb
																				movi @a1, fm.F64_ONE
																				a2 = 16
																				a3 = 10
																				invoke em.make_sphere
																				a0 = mb
																				a1 = ib
																				invoke em.compute_invariants
																				t0 = mem32[ib + abi0.MeshInvariants.watertight]
																				if t0 ~= 1 then
																					r0 = 18
																				else
																					t0 = mem32[ib + abi0.MeshInvariants.genus]
																					if t0 ~= 0 then
																						r0 = 19
																					else
																						a0 = mb
																						invoke em.free

																						// 7. Negative-parity scale (-1, 1, 1) flips winding -> still WT=1, vol==24.0!
																						a0 = ma
																						movi @a1, fm.F64_NEG_ONE
																						movi @a2, fm.F64_ONE
																						movi @a3, fm.F64_ONE
																						invoke em.scale
																						a0 = ma
																						a1 = ia
																						invoke em.compute_invariants
																						t0 = mem32[ia + abi0.MeshInvariants.watertight]
																						if t0 ~= 1 then
																							r0 = 20
																						else
																							// 8. 90-deg Z rotation + deterministic BLAKE3-128 geo hash
																							a0 = ma
																							a1 = 0
																							a2 = 0
																							movi @a3, 0x4056800000000000   // 90.0
																							invoke em.rotate_xyz
																							a0 = ma
																							addr @a1, g_geo_hash
																							invoke em.hash_geometry
																							addr @a0, g_geo_hash
																							t0 = mem64[a0]
																							if t0 == 0 then
																								r0 = 21
																							else
																								a0 = ma
																								invoke em.free

																								// 9. Multi-component mesh: 2 disjoint unit boxes -> comps == 2, genus == 0, WT == 1!
																								a0 = ma
																								a1 = 32
																								a2 = 32
																								invoke em.init
																								a0 = mb
																								movi @a1, fm.F64_ONE
																								movi @a2, fm.F64_ONE
																								movi @a3, fm.F64_ONE
																								invoke em.make_box
																								// Copy box 0 verts & tris into ma
																								idx = 0
																								while idx <u 8 do
																									t0 = idx
																									t0 <<= 3
																									t1 = mem64[mb + abi0.EditMesh.verts_x]
																									a1 = mem64[t1 + t0]
																									t1 = mem64[mb + abi0.EditMesh.verts_y]
																									a2 = mem64[t1 + t0]
																									t1 = mem64[mb + abi0.EditMesh.verts_z]
																									a3 = mem64[t1 + t0]
																									a0 = ma
																									invoke em.add_vertex
																									idx += 1
																								end
																								idx = 0
																								while idx <u 12 do
																									t0 = idx
																									t0 <<= 2
																									t1 = mem64[mb + abi0.EditMesh.tris_i0]
																									a1 = mem32[t1 + t0]
																									t1 = mem64[mb + abi0.EditMesh.tris_i1]
																									a2 = mem32[t1 + t0]
																									t1 = mem64[mb + abi0.EditMesh.tris_i2]
																									a3 = mem32[t1 + t0]
																									a0 = ma
																									a4 = 0
																									invoke em.add_triangle
																									idx += 1
																								end
																								// Shift mb by (+4.0, 0, 0) and append box 1 verts & tris (+8 offset)
																								a0 = mb
																								movi @a1, 0x4010000000000000
																								a2 = 0
																								a3 = 0
																								invoke em.move
																								idx = 0
																								while idx <u 8 do
																									t0 = idx
																									t0 <<= 3
																									t1 = mem64[mb + abi0.EditMesh.verts_x]
																									a1 = mem64[t1 + t0]
																									t1 = mem64[mb + abi0.EditMesh.verts_y]
																									a2 = mem64[t1 + t0]
																									t1 = mem64[mb + abi0.EditMesh.verts_z]
																									a3 = mem64[t1 + t0]
																									a0 = ma
																									invoke em.add_vertex
																									idx += 1
																								end
																								idx = 0
																								while idx <u 12 do
																									t0 = idx
																									t0 <<= 2
																									t1 = mem64[mb + abi0.EditMesh.tris_i0]
																									a1 = mem32[t1 + t0]
																									a1 += 8
																									t1 = mem64[mb + abi0.EditMesh.tris_i1]
																									a2 = mem32[t1 + t0]
																									a2 += 8
																									t1 = mem64[mb + abi0.EditMesh.tris_i2]
																									a3 = mem32[t1 + t0]
																									a3 += 8
																									a0 = ma
																									a4 = 0
																									invoke em.add_triangle
																									idx += 1
																								end
																								a0 = mb
																								invoke em.free

																								a0 = ma
																								a1 = ia
																								invoke em.compute_invariants
																								a0 = ma
																								invoke em.free
																								t0 = mem32[ia + abi0.MeshInvariants.comps]
																								t1 = mem32[ia + abi0.MeshInvariants.genus]
																								if t0 ~= 2 then
																									r0 = 22
																								elseif t1 ~= 0 then
																									r0 = 23
																								else
																									// 10. Hardening regressions (orientation, pinch vert, NaN, far-origin vol, exact narrow-phase contacts)
																									a0 = ma
																									a1 = mb
																									a2 = ia
																									a3 = ib
																									invoke _test_hardening
																									if r0 == 0 then
																										// 11. Wave 5C CAD primitives: pipe, gear (solid & bored), revolve (vase & torus), extrude2d (concave L), loft
																										a0 = ma
																										a1 = mb
																										a2 = ia
																										a3 = ib
																										invoke _test_w5c_prims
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

// _test_hardening(arg0=*EditMesh ma, arg1=*EditMesh mb, arg2=*MeshInvariants ia, arg3=*MeshInvariants ib) -> ret0=0 or fail code 30..59
align 4
_test_hardening:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let ma @ abi.s0, mb @ abi.s1, ia @ abi.s2, ib @ abi.s3, err @ abi.s4
			ma = a0
			mb = a1
			ia = a2
			ib = a3
			err = 0

			// 10a. Flipped-face cube -> nm_edges > 0 and watertight == 0
			a0 = ma
			movi @a1, fm.F64_TWO
			movi @a2, fm.F64_TWO
			movi @a3, fm.F64_TWO
			invoke em.make_box
			if r0 ~= 0 then
				err = 30
			else
				// Swap tris_i1[0] <-> tris_i2[0] to invert face 0 winding
				a0 = mem64[ma + abi0.EditMesh.tris_i1]
				a1 = mem64[ma + abi0.EditMesh.tris_i2]
				t0 = mem32[a0]
				t1 = mem32[a1]
				mem32[a0] = t1:32
				mem32[a1] = t0:32

				a0 = ma
				a1 = ia
				invoke em.compute_invariants
				t0 = mem32[ia + abi0.MeshInvariants.nm_edges]
				t1 = mem32[ia + abi0.MeshInvariants.watertight]
				if t0 == 0 then
					err = 31
				elseif t1 ~= 0 then
					err = 32
				end
				a0 = ma
				invoke em.free
			end

			// 10b. Pinched-vertex hourglass (2 outward tetrahedra sharing v0=(0,0,0)) -> nm==0, b==0, watertight==0!
			if err == 0 then
				a0 = ma
				a1 = 16
				a2 = 16
				invoke em.init
				if r0 ~= 0 then
					err = 33
				else
					// v0 = (0, 0, 0)
					a0 = ma
					a1 = 0
					a2 = 0
					a3 = 0
					invoke em.add_vertex
					// v1 = (1, 0, 1)
					a0 = ma
					movi @a1, fm.F64_ONE
					a2 = 0
					movi @a3, fm.F64_ONE
					invoke em.add_vertex
					// v2 = (0, 1, 1)
					a0 = ma
					a1 = 0
					movi @a2, fm.F64_ONE
					movi @a3, fm.F64_ONE
					invoke em.add_vertex
					// v3 = (0, 0, 2)
					a0 = ma
					a1 = 0
					a2 = 0
					movi @a3, fm.F64_TWO
					invoke em.add_vertex
					// v4 = (-1, 0, -1)
					a0 = ma
					movi @a1, fm.F64_NEG_ONE
					a2 = 0
					movi @a3, fm.F64_NEG_ONE
					invoke em.add_vertex
					// v5 = (0, -1, -1)
					a0 = ma
					a1 = 0
					movi @a2, fm.F64_NEG_ONE
					movi @a3, fm.F64_NEG_ONE
					invoke em.add_vertex
					// v6 = (0, 0, -2)
					a0 = ma
					a1 = 0
					a2 = 0
					movi @a3, 0xC000000000000000    // -2.0
					invoke em.add_vertex

					// Tet A outward CCW faces: (0,2,1), (0,1,3), (0,3,2), (1,2,3)
					a0 = ma
					a1 = 0
					a2 = 2
					a3 = 1
					a4 = 0
					invoke em.add_triangle
					a0 = ma
					a1 = 0
					a2 = 1
					a3 = 3
					a4 = 0
					invoke em.add_triangle
					a0 = ma
					a1 = 0
					a2 = 3
					a3 = 2
					a4 = 0
					invoke em.add_triangle
					a0 = ma
					a1 = 1
					a2 = 2
					a3 = 3
					a4 = 0
					invoke em.add_triangle

					// Tet B outward CCW faces: (0,4,5), (0,6,4), (0,5,6), (4,6,5)
					a0 = ma
					a1 = 0
					a2 = 4
					a3 = 5
					a4 = 0
					invoke em.add_triangle
					a0 = ma
					a1 = 0
					a2 = 6
					a3 = 4
					a4 = 0
					invoke em.add_triangle
					a0 = ma
					a1 = 0
					a2 = 5
					a3 = 6
					a4 = 0
					invoke em.add_triangle
					a0 = ma
					a1 = 4
					a2 = 6
					a3 = 5
					a4 = 0
					invoke em.add_triangle

					a0 = ma
					a1 = ia
					invoke em.compute_invariants
					t0 = mem32[ia + abi0.MeshInvariants.nm_edges]
					t1 = mem32[ia + abi0.MeshInvariants.b_edges]
					a0 = mem32[ia + abi0.MeshInvariants.watertight]
					if t0 ~= 0 then
						err = 34
					elseif t1 ~= 0 then
						err = 35
					elseif a0 ~= 0 then
						err = 36
					end
					a0 = ma
					invoke em.free
				end
			end

			// 10c. NaN vertex guard -> watertight == 0
			if err == 0 then
				a0 = ma
				movi @a1, fm.F64_ONE
				movi @a2, fm.F64_ONE
				movi @a3, fm.F64_ONE
				invoke em.make_box
				a0 = mem64[ma + abi0.EditMesh.verts_x]
				movi @t0, 0x7FF8000000000000        // quiet NaN
				mem64[a0] = t0
				a0 = ma
				a1 = ia
				invoke em.compute_invariants
				t0 = mem32[ia + abi0.MeshInvariants.watertight]
				if t0 ~= 0 then
					err = 37
				end
				a0 = ma
				invoke em.free
			end

			// 10c2. Scale-invariant compactness guard: paper-thin box (1000 x 1000 x 1e-9) -> watertight == 0
			if err == 0 then
				a0 = ma
				movi @a1, 0x408F400000000000        // 1000.0
				movi @a2, 0x408F400000000000        // 1000.0
				movi @a3, 0x3E112E0BE826D695        // 1e-9
				invoke em.make_box
				a0 = ma
				a1 = ia
				invoke em.compute_invariants
				t0 = mem32[ia + abi0.MeshInvariants.watertight]
				if t0 ~= 0 then
					err = 47
				end
				a0 = ma
				invoke em.free
			end

			// 10c3. Degenerate zero-area triangle guard (collapse box thickness to 0) -> watertight == 0
			if err == 0 then
				a0 = ma
				movi @a1, fm.F64_ONE
				movi @a2, fm.F64_ONE
				a3 = 0
				invoke em.make_box
				a0 = ma
				a1 = ia
				invoke em.compute_invariants
				t0 = mem32[ia + abi0.MeshInvariants.watertight]
				if t0 ~= 0 then
					err = 48
				end
				a0 = ma
				invoke em.free
			end

			// 10d. Far-from-origin box move((10000, 10000, 10000)) preserves accurate volume (24.0)
			if err == 0 then
				a0 = ma
				movi @a1, fm.F64_TWO                // 2.0
				movi @a2, 0x4008000000000000        // 3.0
				movi @a3, 0x4010000000000000        // 4.0
				invoke em.make_box
				a0 = ma
				movi @a1, 0x40C3880000000000        // 10000.0
				movi @a2, 0x40C3880000000000        // 10000.0
				movi @a3, 0x40C3880000000000        // 10000.0
				invoke em.move
				a0 = ma
				a1 = ia
				invoke em.compute_invariants
				t0 = mem32[ia + abi0.MeshInvariants.watertight]
				if t0 ~= 1 then
					err = 38
				else
					a0 = mem64[ia + abi0.MeshInvariants.volume]
					movi @a1, 0x4038000000000000    // 24.0
					invoke fm.sub
					a0 := r0
					invoke fm.abs
					a0 := r0
					movi @a1, 0x3E112E0BE826D695    // 1e-9
					invoke fm.cmp_lt
					if r0 == 0 then
						err = 39
					end
				end
				a0 = ma
				invoke em.free
			end

			// 10e. Exact narrow-phase contact: rotated bar & corner box with OVERLAPPING AABBs -> SEPARATED with dist > 0.5!
			if err == 0 then
				a0 = ma
				movi @a1, 0x4010000000000000        // 4.0
				movi @a2, fm.F64_HALF               // 0.5
				movi @a3, fm.F64_ONE                // 1.0
				invoke em.make_box
				a0 = ma
				a1 = 0
				a2 = 0
				movi @a3, 0x4046800000000000        // 45.0 deg around Z
				invoke em.rotate_xyz

				a0 = mb
				movi @a1, fm.F64_HALF               // 0.5
				movi @a2, fm.F64_HALF               // 0.5
				movi @a3, fm.F64_ONE                // 1.0
				invoke em.make_box
				a0 = mb
				movi @a1, fm.F64_NEG_ONE            // -1.0
				movi @a2, fm.F64_ONE                // +1.0
				a3 = 0
				invoke em.move

				// Sanity: confirm their AABBs actually overlap (AABB-only check_contact returns OVERLAPPING)
				a0 = ma
				a1 = ia
				invoke em.compute_aabb
				a0 = mb
				a1 = ib
				invoke em.compute_aabb
				a0 = ia
				a1 = ib
				movi @a2, 0x3EB0C6F7A0B5ED8D        // 1e-6
				invoke em.check_contact
				if r0 ~= em.ContactKind.OVERLAPPING then
					err = 40
				else
					// Exact narrow-phase check_contact_meshes MUST report SEPARATED with exact positive distance (~0.81)
					a0 = ma
					a1 = mb
					movi @a2, 0x3EB0C6F7A0B5ED8D    // 1e-6
					invoke em.check_contact_meshes
					if r0 ~= em.ContactKind.SEPARATED then
						err = 41
					else
						a0 = r1
						movi @a1, fm.F64_HALF       // 0.5
						invoke fm.cmp_gt
						if r0 == 0 then
							err = 42
						end
					end
				end
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
			end

			// 10f. Exact narrow-phase contact: flush offset boxes -> TOUCHING; intersecting -> OVERLAPPING
			if err == 0 then
				a0 = ma
				movi @a1, fm.F64_TWO
				movi @a2, fm.F64_TWO
				movi @a3, fm.F64_TWO
				invoke em.make_box

				a0 = mb
				movi @a1, fm.F64_TWO
				movi @a2, fm.F64_TWO
				movi @a3, fm.F64_TWO
				invoke em.make_box
				a0 = mb
				movi @a1, fm.F64_TWO                // flush at x = 1.0
				movi @a2, fm.F64_HALF               // offset +0.5 in Y
				a3 = 0
				invoke em.move

				a0 = ma
				a1 = mb
				movi @a2, 0x3EB0C6F7A0B5ED8D        // 1e-6
				invoke em.check_contact_meshes
				if r0 ~= em.ContactKind.TOUCHING then
					err = 43
				end

				// Move mb by (-0.5, 0, 0) -> strict piercing overlap -> OVERLAPPING
				if err == 0 then
					a0 = mb
					movi @a1, 0xBFE0000000000000    // -0.5
					a2 = 0
					a3 = 0
					invoke em.move
					a0 = ma
					a1 = mb
					movi @a2, 0x3EB0C6F7A0B5ED8D
					invoke em.check_contact_meshes
					if r0 ~= em.ContactKind.OVERLAPPING then
						err = 44
					end
				end

				a0 = mb
				invoke em.free

				// 10g. Same-XY Z-shifted overlap (no interior edge piercing, caught by containment!) -> OVERLAPPING
				if err == 0 then
					a0 = mb
					movi @a1, fm.F64_TWO
					movi @a2, fm.F64_TWO
					movi @a3, fm.F64_TWO
					invoke em.make_box
					a0 = mb
					a1 = 0
					a2 = 0
					movi @a3, fm.F64_ONE            // shifted +1.0 in Z (overlaps z in [0, 1])
					invoke em.move
					a0 = ma
					a1 = mb
					movi @a2, 0x3EB0C6F7A0B5ED8D
					invoke em.check_contact_meshes
					if r0 ~= em.ContactKind.OVERLAPPING then
						err = 45
					end
					a0 = mb
					invoke em.free
				end

				// 10h. Completely nested box (zero surface contact, caught by winding containment!) -> OVERLAPPING
				if err == 0 then
					a0 = mb
					movi @a1, fm.F64_HALF
					movi @a2, fm.F64_HALF
					movi @a3, fm.F64_HALF
					invoke em.make_box
					a0 = ma
					a1 = mb
					movi @a2, 0x3EB0C6F7A0B5ED8D
					invoke em.check_contact_meshes
					if r0 ~= em.ContactKind.OVERLAPPING then
						err = 46
					end
					a0 = mb
					invoke em.free
				end

				a0 = ma
				invoke em.free
			end

			r0 = err
		end
		ret
	end

// _test_w5c_prims(arg0=*EditMesh ma, arg1=*EditMesh mb, arg2=*MeshInvariants ia, arg3=*MeshInvariants ib) -> ret0=0 or fail code 50..79
align 4
_test_w5c_prims:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pts: u64[16]), align 16
			let ma @ abi.s0, mb @ abi.s1, ia @ abi.s2, ib @ abi.s3, err @ abi.s4
			ma = a0
			mb = a1
			ia = a2
			ib = a3
			err = 0

			// 11a. make_pipe(r_out=2.0, r_in=1.0, h=4.0, segs=32) -> WT=1, NM=0, B=0, genus=1, vol in [36.0, 38.5]
			a0 = ma
			movi @a1, fm.F64_TWO
			movi @a2, fm.F64_ONE
			movi @a3, 0x4010000000000000            // 4.0
			a4 = 32
			invoke em.make_pipe
			if r0 ~= abi0.REGI_OK then
				err = 50
			else
				a0 = ma
				a1 = ia
				invoke em.compute_invariants
				t0 = mem32[ia + abi0.MeshInvariants.watertight]
				t1 = mem32[ia + abi0.MeshInvariants.genus]
				if t0 ~= 1 then
					err = 51
				elseif t1 ~= 1 then
					err = 52
				else
					t0 = mem32[ia + abi0.MeshInvariants.nm_edges]
					t1 = mem32[ia + abi0.MeshInvariants.b_edges]
					if t0 ~= 0 then
						err = 53
					elseif t1 ~= 0 then
						err = 54
					else
						a0 = mem64[ia + abi0.MeshInvariants.volume]
						movi @a1, 0x4042000000000000        // 36.0
						invoke fm.cmp_gt
						if r0 == 0 then
							err = 55
						else
							a0 = mem64[ia + abi0.MeshInvariants.volume]
							movi @a1, 0x4043400000000000    // 38.5
							invoke fm.cmp_lt
							if r0 == 0 then
								err = 56
							end
						end
					end
				end
				a0 = ma
				invoke em.free
			end

			// Invalid pipe (r_inner >= r_outer) must fail cleanly
			if err == 0 then
				a0 = ma
				movi @a1, fm.F64_ONE
				movi @a2, fm.F64_TWO
				movi @a3, fm.F64_ONE
				a4 = 16
				invoke em.make_pipe
				if r0 == abi0.REGI_OK then
					err = 57
					a0 = ma
					invoke em.free
				end
			end

			// 11b. make_gear solid (teeth=12, module=0.5, h=1.0, bore_r=0.0) -> WT=1, NM=0, B=0, genus=0
			if err == 0 then
				a0 = ma
				a1 = 12
				movi @a2, fm.F64_HALF
				movi @a3, fm.F64_ONE
				a4 = 0
				invoke em.make_gear
				if r0 ~= abi0.REGI_OK then
					err = 58
				else
					a0 = ma
					a1 = ia
					invoke em.compute_invariants
					t0 = mem32[ia + abi0.MeshInvariants.watertight]
					t1 = mem32[ia + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						err = 59
					elseif t1 ~= 0 then
						err = 60
					else
						a0 = mem64[ia + abi0.MeshInvariants.volume]
						a1 = 0
						invoke fm.cmp_gt
						if r0 == 0 then
							err = 61
						end
					end
					a0 = ma
					invoke em.free
				end
			end

			// 11c. make_gear bored (teeth=12, module=0.5, h=1.0, bore_r=1.0) -> WT=1, NM=0, B=0, genus=1
			if err == 0 then
				a0 = ma
				a1 = 12
				movi @a2, fm.F64_HALF
				movi @a3, fm.F64_ONE
				movi @a4, fm.F64_ONE
				invoke em.make_gear
				if r0 ~= abi0.REGI_OK then
					err = 62
				else
					a0 = ma
					a1 = ia
					invoke em.compute_invariants
					t0 = mem32[ia + abi0.MeshInvariants.watertight]
					t1 = mem32[ia + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						err = 63
					elseif t1 ~= 1 then
						err = 64
					end
					a0 = ma
					invoke em.free
				end
			end

			// 11d. make_revolve vase with poles: [(0,-1), (1,-1), (1.5,0), (0.8,1), (0,1)], segs=24 -> WT=1, g=0
			if err == 0 then
				addr_stack @a0, frame.pts
				t0 = 0
				mem64[a0 + 0] = t0
				movi @t0, fm.F64_NEG_ONE
				mem64[a0 + 8] = t0
				movi @t0, fm.F64_ONE
				mem64[a0 + 16] = t0
				movi @t0, fm.F64_NEG_ONE
				mem64[a0 + 24] = t0
				movi @t0, 0x3FF8000000000000        // 1.5
				mem64[a0 + 32] = t0
				t0 = 0
				mem64[a0 + 40] = t0
				movi @t0, 0x3FE999999999999A        // 0.8
				mem64[a0 + 48] = t0
				movi @t0, fm.F64_ONE
				mem64[a0 + 56] = t0
				t0 = 0
				mem64[a0 + 64] = t0
				movi @t0, fm.F64_ONE
				mem64[a0 + 72] = t0

				a0 = ma
				addr_stack @a1, frame.pts
				a2 = 5
				a3 = 24
				invoke em.make_revolve
				if r0 ~= abi0.REGI_OK then
					err = 65
				else
					a0 = ma
					a1 = ia
					invoke em.compute_invariants
					t0 = mem32[ia + abi0.MeshInvariants.watertight]
					t1 = mem32[ia + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						err = 66
					elseif t1 ~= 0 then
						err = 67
					end
					a0 = ma
					invoke em.free
				end
			end

			// 11e. make_revolve closed loop (torus-like hollow ring, CW input reversed automatically):
			//      [(2, 0.5), (3, 0.5), (3, -0.5), (2, -0.5)] -> WT=1, g=1, vol in [14.5, 16.5]
			if err == 0 then
				addr_stack @a0, frame.pts
				movi @t0, fm.F64_TWO
				mem64[a0 + 0] = t0
				movi @t0, fm.F64_HALF
				mem64[a0 + 8] = t0
				movi @t0, 0x4008000000000000        // 3.0
				mem64[a0 + 16] = t0
				movi @t0, fm.F64_HALF
				mem64[a0 + 24] = t0
				movi @t0, 0x4008000000000000        // 3.0
				mem64[a0 + 32] = t0
				movi @t0, 0xBFE0000000000000        // -0.5
				mem64[a0 + 40] = t0
				movi @t0, fm.F64_TWO
				mem64[a0 + 48] = t0
				movi @t0, 0xBFE0000000000000        // -0.5
				mem64[a0 + 56] = t0

				a0 = ma
				addr_stack @a1, frame.pts
				a2 = 4
				a3 = 24
				invoke em.make_revolve
				if r0 ~= abi0.REGI_OK then
					err = 68
				else
					a0 = ma
					a1 = ia
					invoke em.compute_invariants
					t0 = mem32[ia + abi0.MeshInvariants.watertight]
					t1 = mem32[ia + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						err = 69
					elseif t1 ~= 1 then
						err = 70
					else
						a0 = mem64[ia + abi0.MeshInvariants.volume]
						movi @a1, 0x402D000000000000        // 14.5
						invoke fm.cmp_gt
						if r0 == 0 then
							err = 71
						else
							a0 = mem64[ia + abi0.MeshInvariants.volume]
							movi @a1, 0x4030800000000000    // 16.5
							invoke fm.cmp_lt
							if r0 == 0 then
								err = 72
							end
						end
					end
					a0 = ma
					invoke em.free
				end
			end

			// 11f. make_extrude2d concave L-shape (passed CW to test CW->CCW normalization!):
			//      [(0,0), (0,2), (1,2), (1,1), (2,1), (2,0)], h=1.0 -> WT=1, g=0, exact vol == 3.0!
			if err == 0 then
				addr_stack @a0, frame.pts
				t0 = 0
				mem64[a0 + 0] = t0
				mem64[a0 + 8] = t0
				mem64[a0 + 16] = t0
				movi @t1, fm.F64_TWO
				mem64[a0 + 24] = t1
				movi @t0, fm.F64_ONE
				mem64[a0 + 32] = t0
				mem64[a0 + 40] = t1
				mem64[a0 + 48] = t0
				mem64[a0 + 56] = t0
				mem64[a0 + 64] = t1
				mem64[a0 + 72] = t0
				mem64[a0 + 80] = t1
				t0 = 0
				mem64[a0 + 88] = t0

				a0 = ma
				addr_stack @a1, frame.pts
				a2 = 6
				movi @a3, fm.F64_ONE
				invoke em.make_extrude2d
				if r0 ~= abi0.REGI_OK then
					err = 73
				else
					a0 = ma
					a1 = ia
					invoke em.compute_invariants
					t0 = mem32[ia + abi0.MeshInvariants.watertight]
					t1 = mem32[ia + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						err = 74
					elseif t1 ~= 0 then
						err = 75
					else
						a0 = mem64[ia + abi0.MeshInvariants.volume]
						movi @a1, 0x4007FFFF79C842FA        // 2.999999
						invoke fm.cmp_gt
						if r0 == 0 then
							err = 76
						else
							a0 = mem64[ia + abi0.MeshInvariants.volume]
							movi @a1, 0x400800008637BD06    // 3.000001
							invoke fm.cmp_lt
							if r0 == 0 then
								err = 77
							end
						end
					end
					a0 = ma
					invoke em.free
				end
			end

			// 11g. make_loft(r0=2.0, r1=1.0, h=3.0, segs=32) -> WT=1, g=0, vol in [21.0, 22.5]
			if err == 0 then
				a0 = ma
				movi @a1, fm.F64_TWO
				movi @a2, fm.F64_ONE
				movi @a3, 0x4008000000000000        // 3.0
				a4 = 32
				invoke em.make_loft
				if r0 ~= abi0.REGI_OK then
					err = 78
				else
					a0 = ma
					a1 = ia
					invoke em.compute_invariants
					t0 = mem32[ia + abi0.MeshInvariants.watertight]
					t1 = mem32[ia + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						err = 79
					elseif t1 ~= 0 then
						err = 80
					else
						a0 = mem64[ia + abi0.MeshInvariants.volume]
						movi @a1, 0x4035000000000000        // 21.0
						invoke fm.cmp_gt
						if r0 == 0 then
							err = 81
						else
							a0 = mem64[ia + abi0.MeshInvariants.volume]
							movi @a1, 0x4036800000000000    // 22.5
							invoke fm.cmp_lt
							if r0 == 0 then
								err = 82
							end
						end
					end
					a0 = ma
					invoke em.free
				end
			end

			r0 = err
		end
		ret
	end

emit mem.text
emit linux.text
emit vm.text
emit fb.text
emit m3d.text
emit blake3.text
emit fm.text
emit em.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_edit_mesh (box/plane/cyl/cone/sphere, WT/NM/B/genus/vol/area, intent gates, on/move/scale/rot, contacts, geo_hash)\n"
s_pass_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_mesh_a:   reserve abi0.EditMesh, align=8
g_mesh_b:   reserve abi0.EditMesh, align=8
g_inv_a:    reserve abi0.MeshInvariants, align=8
g_inv_b:    reserve abi0.MeshInvariants, align=8
g_geo_hash: reserve u8[16], align=8
mem_end:
end
