// tests/test_eval.asm — Dual-Arch Verification of Regigigas Script Parser, Transactional Evaluator,
//                       Units, Persistent `let`, Local `_tmp`, Pipelines, Strict Intent Gate & Queries

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/mem_simd.hydro" as smem
import "std/bifrost/drivers/cpu_pixel.hydro" as spix
import "std/str.hydro" as strings
import "std/algo.hydro" as algo
import "std/atomic.asm" as atom
import "std/alloc/slab.asm" as slab
import "std/ds/seqlock.hydro" as seqlock
import "std/ds/bytebuf.asm" as bb
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/os/fs.asm" as os_fs
import "std/math/f16.hydro" as f16
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/fmt.hydro" as fmt
import "std/fmt_float.hydro" as ff
import "std/parse.hydro" as prs
import "std/json.hydro" as js
import "std/compress/deflate.hydro" as def
import "std/image/png.hydro" as png
import "std/crypto/blake3.hydro" as blake3
import "std/hash/crc32c.hydro" as crc32c
import "l2_core/f64_ops.asm" as fm
import "l2_core/store.asm" as store
import "l2_core/eval_graph.asm" as eg
import "l2_core/edit_mesh.asm" as em
import "std/math/noise.hydro" as noise
import "l2_core/modeling_ops.hydro" as cad_ops
import "l2_core/csg_fast.hydro" as csg_fast
import "l2_core/csg.asm" as csg
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "l3_domain/sdf/mesh_sdf.asm" as msdf
import "l3_domain/sdf/to_mesh.asm" as tm
import "l3_domain/remesh.asm" as rm
import "l3_domain/sculpt/sculpt.asm" as sc
import "l3_domain/uv/uv.asm" as uv
import "l3_domain/rig/armature.asm" as rig
import "l3_domain/rig/constraints.asm" as con
import "l3_domain/anim/animation.asm" as anim
import "l3_domain/physics/rigid_sdf.asm" as phys
import "l3_domain/physics/soft_cloth.asm" as cloth
import "l3_domain/physics/fluid_vol.asm" as fvol
import "l3_domain/drawing/drawing.asm" as drw
import "l3_domain/sequencer/sequencer.asm" as seq
import "l3_domain/graph.asm" as ng
import "l4_render/core/render_core.asm" as rc
import "l4_render/compositor/compositor.asm" as comp
import "l6_io/io_util.asm" as iou
import "l6_io/import_glb.asm" as iglb
import "l6_io/import_mesh.asm" as imesh
import "l6_io/anim_glb.asm" as aglb
import "l3_domain/modifiers.asm" as mods
import "std/scene/model.hydro" as model_core
import "std/scene/model_mat.hydro" as model_mat
import "std/scene/model_text.hydro" as model_text
import "l6_io/codec_model.hydro" as cmod
import "l5_lang/eval.asm" as ev

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 9216
	stack_net 0
end

contract _test_script8
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8960
	stack_net 0
end

contract _test_m1c
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8960
	stack_net 0
end

contract _test_w4b
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8960
	stack_net 0
end

contract _test_w5c
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8960
	stack_net 0
end

contract _test_w6a
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8960
	stack_net 0
end

contract _test_w7a
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8960
	stack_net 0
end

contract _test_w9b
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8960
	stack_net 0
end

contract _cad_mesh_ok
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract _test_cad
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8960
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rev1: u64, inv: u8[96]), align 16
			let st @ abi.s0, sess @ abi.s1, tx @ abi.s2, outb @ abi.s3
			addr @st, g_store
			addr @sess, g_sess
			addr @tx, g_tx
			addr @outb, g_out_bb

			a0 = st
			a1 = 4096
			invoke store.init
			if r0 ~= 0 then
				r0 = 1
			else
				a0 = sess
				a1 = st
				a2 = 4096
				invoke ev.session_init
				if r0 ~= 0 then
					r0 = 2
				else
					// ==== Script 1: Multi-part CAD model with units, let, _tmp, pipelines, ?observe, ?lint, ?clearance ====
					a0 = outb
					addr @a1, g_out_buf
					movi @a2, 8192
					invoke bb.init

					a0 = st
					a1 = tx
					movi @a2, store.ANY_BASE
					invoke store.tx_begin

					a0 = sess
					a1 = tx
					addr @a2, s_script1
					addr @a3, s_script1_end
					a3 -= a2
					a4 = outb
					invoke ev.run_script
					if r0 ~= 0 then
						// Print error for diagnostics
						a0 = outb
						invoke bb.len
						a2 = r0
						a0 = 1
						addr @a1, g_out_buf
						invoke linux.write_all
						r0 = 3
					else
						a0 = st
						a1 = tx
						invoke store.tx_commit
						if r1 ~= 0 then
							r0 = 4
						else
							mem64[stack + frame.rev1] = r0
							// Verify exactly 2 persistent parts ("Base" and "Post"; "_tmp" was local!)
							t0 = mem32[r0 + abi0.Revision.record_count]
							if t0 ~= 2 then
								r0 = 5
							else
								// Print ?observe / ?lint / ?clearance output!
								a0 = outb
								invoke bb.len
								a2 = r0
								a0 = 1
								addr @a1, g_out_buf
								invoke linux.write_all

								// ==== Script 2: Failing strict SOLID check on open plane() must roll back atomically! ====
								a0 = outb
								invoke bb.reset
								a0 = st
								a1 = tx
								movi @a2, store.ANY_BASE
								invoke store.tx_begin

								a0 = sess
								a1 = tx
								addr @a2, s_script_fail
								addr @a3, s_script_fail_end
								a3 -= a2
								a4 = outb
								invoke ev.run_script
								t0 = abi0.REGI_ERR_STRICT
								if r0 ~= t0 then
									r0 = 6
								else
									// Abort failed tx and verify head is still r1 with 2 parts!
									a0 = st
									a1 = tx
									invoke store.tx_abort

									// ==== Script 3: Open plane with explicit mesh_intent(surface) succeeds! ====
									a0 = outb
									invoke bb.reset
									a0 = st
									a1 = tx
									movi @a2, store.ANY_BASE
									invoke store.tx_begin
									a0 = sess
									a1 = tx
									addr @a2, s_script_surf
									addr @a3, s_script_surf_end
									a3 -= a2
									a4 = outb
									invoke ev.run_script
									if r0 ~= 0 then
										r0 = 7
									else
										a0 = st
										a1 = tx
										invoke store.tx_commit
										t0 = mem32[r0 + abi0.Revision.record_count]
										if t0 ~= 3 then
											r0 = 8
										else
											// ==== Script 4 (P0 regression): let reassignment overwrites in-place ====
											a0 = outb
											invoke bb.reset
											a0 = st
											a1 = tx
											movi @a2, store.ANY_BASE
											invoke store.tx_begin
											a0 = sess
											a1 = tx
											addr @a2, s_script_relet
											addr @a3, s_script_relet_end
											a3 -= a2
											a4 = outb
											invoke ev.run_script
											if r0 ~= 0 then
												r0 = 9
											else
												a0 = st
												a1 = tx
												invoke store.tx_commit
												a0 := r0
												addr @a1, s_name_relet
												a2 = 8
												invoke store.find_by_name
												if r0 == 0 then
													r0 = 10
												else
													a0 = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
													addr_stack @a1, frame.inv
													invoke em.compute_invariants
													addr_stack @t0, frame.inv
													a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
													a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
													invoke fm.sub
													movi @t0, 0x4014000000000000        // 5.0
													if r0 ~= t0 then
														r0 = 11
													else
														// ==== Script 5 (P0 regression): truncated move( must return parse error cleanly ====
														a0 = outb
														invoke bb.reset
														a0 = st
														a1 = tx
														movi @a2, store.ANY_BASE
														invoke store.tx_begin
														a0 = sess
														a1 = tx
														addr @a2, s_script_trunc1
														addr @a3, s_script_trunc1_end
														a3 -= a2
														a4 = outb
														invoke ev.run_script
														if r0 >=s 0 then
															r0 = 12
														else
															a0 = st
															a1 = tx
															invoke store.tx_abort
															// ==== Script 6 (P0 regression): unterminated load("... must return parse error cleanly ====
															a0 = outb
															invoke bb.reset
															a0 = st
															a1 = tx
															movi @a2, store.ANY_BASE
															invoke store.tx_begin
															a0 = sess
															a1 = tx
															addr @a2, s_script_trunc2
															addr @a3, s_script_trunc2_end
															a3 -= a2
															a4 = outb
															invoke ev.run_script
															if r0 >=s 0 then
																r0 = 13
															else
																a0 = st
																a1 = tx
																invoke store.tx_abort
																// ==== Script 7: Zero-copy CSG (cut + bevel) + multi-part ?observe() ====
																a0 = outb
																invoke bb.reset
																a0 = st
																a1 = tx
																movi @a2, store.ANY_BASE
																invoke store.tx_begin
																a0 = sess
																a1 = tx
																addr @a2, s_script_csg
																addr @a3, s_script_csg_end
																a3 -= a2
																a4 = outb
																invoke ev.run_script
																if r0 ~= 0 then
																	r0 = 14
																else
																	a0 = st
																	a1 = tx
																	invoke store.tx_commit
																	if r1 ~= 0 then
																		r0 = 15
																	else
																		// ==== Script 8: Regressions for parens, sci-notation, dotted sdf.*/mod.*/drawing.*, hex/palette mat, seg:, axis:, stroke_fill, swirl, uv_unwrap ====
																		a0 = sess
																		a1 = st
																		a2 = tx
																		a3 = outb
																		invoke _test_script8
																		if r0 ~= 0 then
																			// propagate exact subtest error code (16..33)
																		else
																			// ==== Script 9 (M1C regressions): dimless array, named cyl, math/mod/um/ft, PBR mat_mr, atomic let/units rollback, ?observe() g=/size=/>32 parts, >256 sequential evals ====
																			a0 = sess
																			a1 = st
																			a2 = tx
																			a3 = outb
																			invoke _test_m1c
																			if r0 ~= 0 then
																				// propagate exact subtest error code (40..69)
																			else
																				// ==== Script 10 (Wave 4B regressions): dimensional units, deg/rad, +fn, 100 let vars, del(), uv_unwrap seams, cut at:[...], ?section, ?features, geom error msg, session_snapshot/restore ====
																				a0 = sess
																				a1 = st
																				a2 = tx
																				a3 = outb
																				invoke _test_w4b
																				if r0 ~= 0 then
																					// propagate exact subtest error code (70..99)
																				else
																					// ==== Script 11 (Wave 5C superpowers): 1-turn flange bolt circle (g=7), pipe/gear/revolve/extrude2d/loft, def macros, sdf.* & blends, mirror(axis:y), bend, 3D array ====
																					a0 = sess
																					a1 = st
																					a2 = tx
																					a3 = outb
																					invoke _test_w5c
																					if r0 ~= 0 then
																						// propagate exact subtest error code (100..139)
																					else
																						// ==== Script 12 (Wave 6A regressions): ?section boundary/coplanar, ?features L-bracket sym=[0,1,0], repeated uv_unwrap, strict at:[]/load(), session_mark_committed + session_restore + session_copy_vars ====
																						a0 = sess
																						a1 = st
																						a2 = tx
																						a3 = outb
																						invoke _test_w6a
																						if r0 ~= 0 then
																							// propagate exact subtest error code (140..169)
																						else
																							// ==== Script 13 (Wave 7A regressions): BVH-cached manifold sdf_cut/sdf_onion, atomic macro redefine rollback, dynamic decimate cap & cell<=0 reject, MESH_FLAG_BORROWED_EXTRA UAF protection ====
																							a0 = sess
																							a1 = st
																							a2 = tx
																							a3 = outb
																							invoke _test_w7a
																							if r0 ~= 0 then
																								// propagate exact subtest error code (170..199)
																							else
																								// ==== Script 14 (Track 9B): Scene/Rig/Timeline/Comp + Rollback + stroke_pts + fluid_sim + cloth_drape + geo_field + scatter + draw_fx + rigid_sim + rig.pose ====
																								a0 = sess
																								a1 = st
																								a2 = tx
																								a3 = outb
																								invoke _test_w9b
																								if r0 ~= 0 then
																									// propagate exact subtest error code (200..234)
																								else
																									// ==== Script 15 (CAD ops + lerp/ease + world directive + rollback) ====
																									invoke _test_cad
																									if r0 ~= 0 then
																										// propagate exact subtest error code (240..256)
																									else
																										a0 = sess
																										invoke ev.session_destroy
																										a0 = st
																										invoke store.destroy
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
		ret
	end

// _test_script8(arg0=*EvalSession, arg1=*Store, arg2=*StoreTx, arg3=*ByteBuf) -> ret0=0 on pass, 16..28 on fail
align 4
_test_script8:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], revp: u64, errc: u64), align 16
			let sess @ abi.s0, st @ abi.s1, tx @ abi.s2, outb @ abi.s3, mp @ abi.s4
			sess = a0
			st = a1
			tx = a2
			outb = a3
			t0 = 0
			mem64[stack + frame.errc] = t0

			a0 = outb
			invoke bb.reset
			a0 = st
			a1 = tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin

			a0 = sess
			a1 = tx
			addr @a2, s_script8
			addr @a3, s_script8_end
			a3 -= a2
			a4 = outb
			invoke ev.run_script
			if r0 ~= 0 then
				a0 = outb
				invoke bb.len
				a2 = r0
				a0 = 1
				addr @a1, g_out_buf
				invoke linux.write_all
				t0 = 16
				mem64[stack + frame.errc] = t0
			else
				a0 = st
				a1 = tx
				invoke store.tx_commit
				if r1 ~= 0 then
					t0 = 17
					mem64[stack + frame.errc] = t0
				else
					mem64[stack + frame.revp] = r0

					// 1. ParenBox: (1 + 2) * 3 == 9.0
					a0 = mem64[stack + frame.revp]
					addr @a1, s_n_paren
					a2 = 8
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 18
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @t0, frame.inv
						a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
						a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
						invoke fm.sub
						movi @t0, 0x4022000000000000    // 9.0
						if r0 ~= t0 then
							t0 = 19
							mem64[stack + frame.errc] = t0
						end
					end

					// 2. SciBox: 1e-3 * 1000 == 1.0, 2.5E+2 * 1e-2 == 2.5
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_sci
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 20
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
							invoke fm.sub
							movi @t0, 0x3FF0000000000000    // 1.0
							if r0 ~= t0 then
								t0 = 21
								mem64[stack + frame.errc] = t0
							else
								// 2. SciBox: 1e-3 * 1000 == 1.0, 2.5E+2 * 1e-2 == 2.5, 1e3mm == 1.0
								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
								a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
								invoke fm.sub
								movi @t0, 0x4004000000000000    // 2.5
								if r0 ~= t0 then
									t0 = 22
									mem64[stack + frame.errc] = t0
								else
									addr_stack @t0, frame.inv
									a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
									a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
									invoke fm.sub
									movi @t0, 0x3FF0000000000000    // 1.0 (1e3mm)
									if r0 ~= t0 then
										t0 = 32
										mem64[stack + frame.errc] = t0
									end
								end
							end
						end
					end

					// 3. DotTorus: sdf.torus(1.0, 0.3) -> tri_count > 0
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_torus
						a2 = 8
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 23
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.tri_count]
							if t0 == 0 then
								t0 = 23
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 4. ModMirror: box | move | mod.mirror() -> tri_count == 24
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_mirror
						a2 = 9
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 24
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.tri_count]
							if t0 ~= 24 then
								t0 = 24
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 5. HexBox (mat("#FF8800") == 0xFF0088FF), ClayBox (0xFFA8B8C8), AluBox (0xFFD8D4D0)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_hex
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 25
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mem32[mp + abi0.EditMesh.mat_rgba]
							movi @t0, 0xFF0088FF
							if a0 ~= t0 then
								t0 = 25
								mem64[stack + frame.errc] = t0
							end
						end
					end
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_clay
						a2 = 7
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 26
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mem32[mp + abi0.EditMesh.mat_rgba]
							movi @t0, 0xFFA8B8C8
							if a0 ~= t0 then
								t0 = 26
								mem64[stack + frame.errc] = t0
							end
						end
					end
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_alu
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 27
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mem32[mp + abi0.EditMesh.mat_rgba]
							movi @t0, 0xFFD8D4D0
							if a0 ~= t0 then
								t0 = 27
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 6. SegCyl: cyl(1, 2, seg:12) -> 12 * 4 == 48 tris (not default 96!)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_segcyl
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 28
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.tri_count]
							if t0 ~= 48 then
								t0 = 28
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 7. FillSlab (stroke_fill) + DotFill (drawing.fill | swirl | uv_unwrap)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_fill
						a2 = 8
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 29
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.tri_count]
							if t0 == 0 then
								t0 = 29
								mem64[stack + frame.errc] = t0
							end
						end
					end
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_dotfill
						a2 = 7
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 30
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.flags]
							t0 &= abi0.MESH_FLAG_HAS_EXTRA
							if t0 == 0 then
								t0 = 30
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 8. AlignBox: move((5,0,10)) | align(ParenBox, axis:z) -> bbox_min_x == 4.5 (X preserved!), bbox_min_z == -0.5 (Z aligned!)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_align
						a2 = 8
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 31
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
							movi @t0, 0x4012000000000000    // 4.5
							if a0 ~= t0 then
								t0 = 31
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 9. Malformed scientific notation ("10e") must return REGI_ERR_PARSE cleanly
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = outb
						invoke bb.reset
						a0 = st
						a1 = tx
						movi @a2, store.ANY_BASE
						invoke store.tx_begin
						a0 = sess
						a1 = tx
						addr @a2, s_script_bad_sci
						addr @a3, s_script_bad_sci_end
						a3 -= a2
						a4 = outb
						invoke ev.run_script
						if r0 >=s 0 then
							t0 = 33
							mem64[stack + frame.errc] = t0
						end
						a0 = st
						a1 = tx
						invoke store.tx_abort
					end
				end
			end

			r0 = mem64[stack + frame.errc]
		end
		ret
	end

// _test_m1c(arg0=*EvalSession, arg1=*Store, arg2=*StoreTx, arg3=*ByteBuf) -> ret0=0 on pass, 40..69 on fail
align 4
_test_m1c:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], scr: u8[64], revp: u64, errc: u64, idx: u64, batch: u64), align 16
			let sess @ abi.s0, st @ abi.s1, tx @ abi.s2, outb @ abi.s3, mp @ abi.s4
			sess = a0
			st = a1
			tx = a2
			outb = a3
			t0 = 0
			mem64[stack + frame.errc] = t0

			// 1-4. Main M1C feature script: dimless array under mm, named cyl(h:20mm,r:5mm), math/mod/um/ft, PBR mat()
			a0 = outb
			invoke bb.reset
			a0 = st
			a1 = tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin
			a0 = sess
			a1 = tx
			addr @a2, s_m1c_main
			addr @a3, s_m1c_main_end
			a3 -= a2
			a4 = outb
			invoke ev.run_script
			if r0 ~= 0 then
				a0 = outb
				invoke bb.len
				a2 = r0
				a0 = 1
				addr @a1, g_out_buf
				invoke linux.write_all
				t0 = 40
				mem64[stack + frame.errc] = t0
			else
				a0 = st
				a1 = tx
				invoke store.tx_commit
				if r1 ~= 0 then
					t0 = 41
					mem64[stack + frame.errc] = t0
				else
					mem64[stack + frame.revp] = r0

					// 1. ArrBox: units mm; box(10,10,10) | array(5, 20) -> 5*12 = 60 tris, dx = 90mm = 0.09m
					a0 = mem64[stack + frame.revp]
					addr @a1, s_n_arr
					a2 = 6
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 42
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						t0 = mem32[mp + abi0.EditMesh.tri_count]
						if t0 ~= 60 then
							t0 = 42
							mem64[stack + frame.errc] = t0
						else
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
							invoke fm.sub
							a0 := r0
							movi @a1, 0x3FB70A3D70A3D70A    // 0.09
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, 0x3EB0C6F7A0B5ED8D    // 1e-6
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 43
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 2. NamedCyl: cyl(h:20mm, r:5mm) -> height dz=0.02, diameter dx=0.01 (NOT swapped!)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_ncyl
						a2 = 8
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 44
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
							invoke fm.sub
							a0 := r0
							movi @a1, 0x3F947AE147AE147B    // 0.02 (20mm height)
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, 0x3EB0C6F7A0B5ED8D
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 44
								mem64[stack + frame.errc] = t0
							else
								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
								a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
								invoke fm.sub
								a0 := r0
								movi @a1, 0x3F847AE147AE147B    // 0.01 (2 * 5mm radius)
								invoke fm.sub
								a0 := r0
								invoke fm.abs
								a0 := r0
								movi @a1, 0x3EB0C6F7A0B5ED8D
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 45
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end

					// 3. MathBox: (11.0, 19.0, 2.0) + UnitBox: (1.0, 0.3048, 1.0)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_math
						a2 = 7
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 46
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
							invoke fm.sub
							movi @t0, 0x4026000000000000    // 11.0
							if r0 ~= t0 then
								t0 = 46
								mem64[stack + frame.errc] = t0
							else
								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
								a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
								invoke fm.sub
								movi @t0, 0x4033000000000000    // 19.0
								if r0 ~= t0 then
									t0 = 47
									mem64[stack + frame.errc] = t0
								else
									addr_stack @t0, frame.inv
									a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
									a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
									invoke fm.sub
									a0 := r0
									movi @a1, 0x4000000000000000    // 2.0
									invoke fm.sub
									a0 := r0
									invoke fm.abs
									a0 := r0
									movi @a1, 0x3EB0C6F7A0B5ED8D
									invoke fm.cmp_lt
									if r0 == 0 then
										t0 = 48
										mem64[stack + frame.errc] = t0
									end
								end
							end
						end
					end

					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_unit
						a2 = 7
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 49
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
							invoke fm.sub
							a0 := r0
							movi @a1, 0x3FF0000000000000    // 1.0 (1000000um)
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, 0x3EB0C6F7A0B5ED8D
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 49
								mem64[stack + frame.errc] = t0
							else
								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
								a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
								invoke fm.sub
								a0 := r0
								movi @a1, 0x3FD381D7DBF487FD    // 0.3048 (1ft)
								invoke fm.sub
								a0 := r0
								invoke fm.abs
								a0 := r0
								movi @a1, 0x3EB0C6F7A0B5ED8D
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 50
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end

					// 4. PBR mat(): MatSteel (mat_mr==0x4000E666), MatRgb (rgba==0xFFD9AD8C, mr==0x4000E666), MatHexMr (rgba==0xFF0088FF, mr==0x3333CCCC), MatGold (mr==0x2E14FAE1)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_msteel
						a2 = 8
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 51
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mem32[mp + abi0.EditMesh.mat_mr]
							movi @t0, 0x4000E666
							if a0 ~= t0 then
								t0 = 51
								mem64[stack + frame.errc] = t0
							end
						end
					end
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_mrgb
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 52
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mem32[mp + abi0.EditMesh.mat_rgba]
							movi @t0, 0xFFD9AD8C
							a1 = mem32[mp + abi0.EditMesh.mat_mr]
							movi @t1, 0x4000E666
							if a0 ~= t0 then
								t0 = 52
								mem64[stack + frame.errc] = t0
							elseif a1 ~= t1 then
								t0 = 52
								mem64[stack + frame.errc] = t0
							end
						end
					end
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_mhexmr
						a2 = 8
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 53
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mem32[mp + abi0.EditMesh.mat_rgba]
							movi @t0, 0xFF0088FF
							a1 = mem32[mp + abi0.EditMesh.mat_mr]
							movi @t1, 0x3333CCCC
							if a0 ~= t0 then
								t0 = 53
								mem64[stack + frame.errc] = t0
							elseif a1 ~= t1 then
								t0 = 53
								mem64[stack + frame.errc] = t0
							end
						end
					end
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_mgold
						a2 = 7
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 54
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mem32[mp + abi0.EditMesh.mat_mr]
							movi @t0, 0x2E14FAE1
							if a0 ~= t0 then
								t0 = 54
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end

			// 5. Reject unrecognized primitive kwarg & garbage numeric suffix cleanly!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_m1c_bad_kw
				addr @a3, s_m1c_bad_kw_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 55
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_m1c_bad_suf
				addr @a3, s_m1c_bad_suf_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 56
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 6. Atomic rollback of let variables & unit_scale on failed script!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_m1c_rb_setup
				addr @a3, s_m1c_rb_setup_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 57
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_commit
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_m1c_rb_fail
				addr @a3, s_m1c_rb_fail_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_STRICT
				if r0 ~= t0 then
					t0 = 58
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_m1c_rb_check
				addr @a3, s_m1c_rb_check_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 59
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					a0 := r0
					addr @a1, s_n_chkrb
					a2 = 7
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 59
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						// keep_v must still be 7.0 (NOT 99!), and bare 2 must still be 2.0m (NOT 2mm!)
						addr_stack @t0, frame.inv
						a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
						a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
						invoke fm.sub
						movi @t0, 0x401C000000000000        // 7.0
						if r0 ~= t0 then
							t0 = 60
							mem64[stack + frame.errc] = t0
						else
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
							invoke fm.sub
							movi @t0, 0x4000000000000000    // 2.0
							if r0 ~= t0 then
								t0 = 61
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end
			// Verify rolled-back new variable bad_new is undefined!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_m1c_rb_undef
				addr @a3, s_m1c_rb_undef_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 62
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 7. ?observe() emits g= and size=(...) AND observes >32 parts (40 parts: P00..P39)!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin

				t0 = 0
				mem64[stack + frame.idx] = t0
				while t0 <u 40 do
					// Build "P<dd>=box(1,1,1)|move((<dd*3>,0,0))" in stack frame.scr!
					addr_stack @a0, frame.scr
					t1 = 'P'
					mem8[a0 + 0] = t1
					// tens digit & ones digit of idx (0..39)
					a1 = t0
					a2 = 0
					while a1 >=u 10 do
						a1 -= 10
						a2 += 1
					end
					a2 += '0'
					a1 += '0'
					mem8[a0 + 1] = a2
					mem8[a0 + 2] = a1
					// Copy "=box(1,1,1)|move((" (18 bytes) at +3..+20
					a0 += 3
					addr @a1, s_m1c_p_mid
					a2 = 18
					invoke mem.copy
					// Write 3-digit x = idx * 3 (000..117) at +21..+23
					t0 = mem64[stack + frame.idx]
					a1 = t0
					a1 += t0
					a1 += t0
					a2 = 0
					while a1 >=u 100 do
						a1 -= 100
						a2 += 1
					end
					a3 = 0
					while a1 >=u 10 do
						a1 -= 10
						a3 += 1
					end
					a2 += '0'
					a3 += '0'
					a1 += '0'
					addr_stack @a0, frame.scr
					mem8[a0 + 21] = a2
					mem8[a0 + 22] = a3
					mem8[a0 + 23] = a1
					// Copy ",0,0))" (6 bytes) at +24..+29 -> total 30 bytes!
					a0 += 24
					addr @a1, s_m1c_p_end
					a2 = 6
					invoke mem.copy

					a0 = outb
					invoke bb.reset
					a0 = sess
					a1 = tx
					addr_stack @a2, frame.scr
					a3 = 30
					a4 = outb
					invoke ev.run_script
					if r0 ~= 0 then
						t0 = 63
						mem64[stack + frame.errc] = t0
						break
					end
					t0 = mem64[stack + frame.idx]
					t0 += 1
					mem64[stack + frame.idx] = t0
				end

				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					invoke bb.reset
					a0 = sess
					a1 = tx
					addr @a2, s_m1c_obs
					a3 = 10
					a4 = outb
					invoke ev.run_script
					if r0 ~= 0 then
						t0 = 64
						mem64[stack + frame.errc] = t0
					else
						// Check outb contains " g=0 ", " size=(1,1,1)", and "P39:" (part #40 > 32!)
						a0 = outb
						invoke bb.len
						mem64[stack + frame.idx] = r0
						a1 := r0
						addr @a0, g_out_buf
						addr @a2, s_chk_g
						a3 = 5
						invoke strings.find_substr
						if r1 == 0 then
							t0 = 65
							mem64[stack + frame.errc] = t0
						else
							addr @a0, g_out_buf
							a1 = mem64[stack + frame.idx]
							addr @a2, s_chk_size
							a3 = 13
							invoke strings.find_substr
							if r1 == 0 then
								t0 = 66
								mem64[stack + frame.errc] = t0
							else
								addr @a0, g_out_buf
								a1 = mem64[stack + frame.idx]
								addr @a2, s_chk_p39
								a3 = 4
								invoke strings.find_substr
								if r1 == 0 then
									t0 = 67
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end
				end

				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 8. >256 sequential evals (2 batches x 280 = 560 sequential evals -> exercises chained MeshChunks AND alloc_ptr growth past 512!)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = 0
				mem64[stack + frame.batch] = t0
				while t0 <u 2 do
					a0 = st
					a1 = tx
					movi @a2, store.ANY_BASE
					invoke store.tx_begin

					t0 = 0
					mem64[stack + frame.idx] = t0
					while t0 <u 280 do
						a0 = outb
						invoke bb.reset
						a0 = sess
						a1 = tx
						addr @a2, s_m1c_seq
						addr @a3, s_m1c_seq_end
						a3 -= a2
						a4 = outb
						invoke ev.run_script
						if r0 ~= 0 then
							t0 = 68
							mem64[stack + frame.errc] = t0
							break
						end
						t0 = mem64[stack + frame.idx]
						t0 += 1
						mem64[stack + frame.idx] = t0
					end

					a0 = st
					a1 = tx
					invoke store.tx_abort

					t0 = mem64[stack + frame.errc]
					if t0 ~= 0 then
						break
					end
					t0 = mem64[stack + frame.batch]
					t0 += 1
					mem64[stack + frame.batch] = t0
				end
			end

			r0 = mem64[stack + frame.errc]
		end
		ret
	end

// _test_w4b(arg0=*EvalSession, arg1=*Store, arg2=*StoreTx, arg3=*ByteBuf) -> ret0=0 on pass, 70..99 on fail
align 4
_test_w4b:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], scr: u8[64], revp: u64, errc: u64, idx: u64, alloc_snap: u64), align 16
			let sess @ abi.s0, st @ abi.s1, tx @ abi.s2, outb @ abi.s3, mp @ abi.s4
			sess = a0
			st = a1
			tx = a2
			outb = a3
			t0 = 0
			mem64[stack + frame.errc] = t0

			// 1. Dimensional units, real deg/rad, unary +fn, seam-safe uv_unwrap, cut at:[...], del(Name), ?section, ?features
			a0 = outb
			invoke bb.reset
			a0 = st
			a1 = tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin

			a0 = sess
			a1 = tx
			addr @a2, s_w4b_main
			addr @a3, s_w4b_main_end
			a3 -= a2
			a4 = outb
			invoke ev.run_script
			if r0 ~= 0 then
				a0 = outb
				invoke bb.len
				a2 = r0
				a0 = 1
				addr @a1, g_out_buf
				invoke linux.write_all
				t0 = 70
				mem64[stack + frame.errc] = t0
			else
				a0 = st
				a1 = tx
				invoke store.tx_commit
				if r1 ~= 0 then
					t0 = 71
					mem64[stack + frame.errc] = t0
				else
					mem64[stack + frame.revp] = r0

					// Print ?section & ?features output for auditability
					a0 = outb
					invoke bb.len
					mem64[stack + frame.idx] = r0
					a2 = r0
					a0 = 1
					addr @a1, g_out_buf
					invoke linux.write_all

					// 1a. DimBox1: (a*2 = 0.02m, 10mm/2 = 0.005m, (cos(pi)+2)*10mm = 0.01m)
					a0 = mem64[stack + frame.revp]
					addr @a1, s_n_dim1
					a2 = 7
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 72
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @t0, frame.inv
						a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
						a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
						invoke fm.sub
						a0 := r0
						movi @a1, 0x3F947AE147AE147B    // 0.02
						invoke fm.sub
						a0 := r0
						invoke fm.abs
						a0 := r0
						movi @a1, 0x3EB0C6F7A0B5ED8D
						invoke fm.cmp_lt
						if r0 == 0 then
							t0 = 72
							mem64[stack + frame.errc] = t0
						else
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
							invoke fm.sub
							a0 := r0
							movi @a1, 0x3F747AE147AE147B    // 0.005
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, 0x3EB0C6F7A0B5ED8D
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 73
								mem64[stack + frame.errc] = t0
							else
								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
								a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
								invoke fm.sub
								a0 := r0
								movi @a1, 0x3F847AE147AE147B    // 0.01
								invoke fm.sub
								a0 := r0
								invoke fm.abs
								a0 := r0
								movi @a1, 0x3EB0C6F7A0B5ED8D
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 74
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end

					// 1b. DimBox2 under units mm: (e = 17 -> 0.017m, sin(90deg) = 1.0 -> 0.001m, +sin(pi/2) = 1.0 -> 0.001m)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_dim2
						a2 = 7
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 75
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
							invoke fm.sub
							a0 := r0
							movi @a1, 0x3F916872B020C49C    // 0.017 (17mm)
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, 0x3EB0C6F7A0B5ED8D
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 75
								mem64[stack + frame.errc] = t0
							else
								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
								a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
								invoke fm.sub
								a0 := r0
								movi @a1, 0x3F50624DD2F1A9FC    // 0.001 (sin(90deg)=1.0 in mm)
								invoke fm.sub
								a0 := r0
								invoke fm.abs
								a0 := r0
								movi @a1, 0x3EB0C6F7A0B5ED8D
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 76
									mem64[stack + frame.errc] = t0
								else
									addr_stack @t0, frame.inv
									a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
									a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
									invoke fm.sub
									a0 := r0
									movi @a1, 0x3F50624DD2F1A9FC    // 0.001 (+sin(pi/2)=1.0 in mm)
									invoke fm.sub
									a0 := r0
									invoke fm.abs
									a0 := r0
									movi @a1, 0x3EB0C6F7A0B5ED8D
									invoke fm.cmp_lt
									if r0 == 0 then
										t0 = 77
										mem64[stack + frame.errc] = t0
									end
								end
							end
						end
					end

					// 1c. RadRot: box(2,1,1) | rot((0,0,1.5707963rad)) -> size ~ (1, 2, 1)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_radrot
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 78
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
							invoke fm.sub
							a0 := r0
							movi @a1, 0x3FF0000000000000    // 1.0
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, 0x3EE4F8B588E368F1    // 1e-5
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 78
								mem64[stack + frame.errc] = t0
							else
								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
								a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
								invoke fm.sub
								a0 := r0
								movi @a1, 0x4000000000000000    // 2.0
								invoke fm.sub
								a0 := r0
								invoke fm.abs
								a0 := r0
								movi @a1, 0x3EE4F8B588E368F1
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 79
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end

					// 1d. UvCube: box(2,2,2) | uv_unwrap() -> watertight V=8, F=12 + MESH_FLAG_HAS_EXTRA|MESH_FLAG_CORNER_UV (36 corner UVs)
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_uvcube
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 80
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.vert_count]
							if t0 ~= 8 then
								t0 = 80
								mem64[stack + frame.errc] = t0
							else
								t0 = mem32[mp + abi0.EditMesh.flags]
								t0 &= 3                         // MESH_FLAG_HAS_EXTRA | MESH_FLAG_CORNER_UV
								if t0 ~= 3 then
									t0 = 81
									mem64[stack + frame.errc] = t0
								else
									a0 = mem64[mp + abi0.EditMesh.name_off]
									t0 = mem32[a0 + abi0.MeshExtra.vert_count]
									if t0 ~= 36 then
										t0 = 81
										mem64[stack + frame.errc] = t0
									end
								end
							end
						end
					end

					// 1e. Plate: cut(_hole, at:[(-10mm,0,0), (10mm,0,0)]) -> genus == 2, watertight == 1
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_plate
						a2 = 5
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 82
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem32[t0 + abi0.MeshInvariants.watertight]
							a1 = mem32[t0 + abi0.MeshInvariants.genus]
							if a0 == 0 then
								t0 = 82
								mem64[stack + frame.errc] = t0
							elseif a1 ~= 2 then
								t0 = 83
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 1f. del(DelA) and del("DelB") removed both records from rev!
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.revp]
						addr @a1, s_n_dela
						a2 = 4
						invoke store.find_by_name
						if r0 ~= 0 then
							t0 = 84
							mem64[stack + frame.errc] = t0
						else
							a0 = mem64[stack + frame.revp]
							addr @a1, s_n_delb
							a2 = 4
							invoke store.find_by_name
							if r0 ~= 0 then
								t0 = 85
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 1g. Verify ?section(SecBox, 0), ?section(Plate, 0), and ?features(SecBox) output strings!
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						addr @a0, g_out_buf
						a1 = mem64[stack + frame.idx]
						addr @a2, s_chk_sec1
						addr @a3, s_chk_sec1_end
						a3 -= a2
						invoke strings.find_substr
						if r1 == 0 then
							t0 = 86
							mem64[stack + frame.errc] = t0
						else
							addr @a0, g_out_buf
							a1 = mem64[stack + frame.idx]
							addr @a2, s_chk_sec2
							addr @a3, s_chk_sec2_end
							a3 -= a2
							invoke strings.find_substr
							if r1 == 0 then
								t0 = 87
								mem64[stack + frame.errc] = t0
							else
								addr @a0, g_out_buf
								a1 = mem64[stack + frame.idx]
								addr @a2, s_chk_feat1
								addr @a3, s_chk_feat1_end
								a3 -= a2
								invoke strings.find_substr
								if r1 == 0 then
									t0 = 88
									mem64[stack + frame.errc] = t0
								else
									addr @a0, g_out_buf
									a1 = mem64[stack + frame.idx]
									addr @a2, s_chk_feat2
									addr @a3, s_chk_feat2_end
									a3 -= a2
									invoke strings.find_substr
									if r1 == 0 then
										t0 = 89
										mem64[stack + frame.errc] = t0
									end
								end
							end
						end
					end
				end
			end

			// 2. Define 100 let vars (v0..v99 -> grows vars_ptr past 64!) and verify v99 == 99!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin

				t0 = 0
				mem64[stack + frame.idx] = t0
				while t0 <u 100 do
					// Build "let v<dd>=<dd>" (10 bytes) in stack frame.scr
					addr_stack @a0, frame.scr
					addr @a1, s_w4b_letv
					a2 = 5
					invoke mem.copy
					t0 = mem64[stack + frame.idx]
					a1 = t0
					a2 = 0
					while a1 >=u 10 do
						a1 -= 10
						a2 += 1
					end
					a2 += '0'
					a1 += '0'
					addr_stack @a0, frame.scr
					mem8[a0 + 5] = a2
					mem8[a0 + 6] = a1
					t1 = '='
					mem8[a0 + 7] = t1
					mem8[a0 + 8] = a2
					mem8[a0 + 9] = a1

					a0 = outb
					invoke bb.reset
					a0 = sess
					a1 = tx
					addr_stack @a2, frame.scr
					a3 = 10
					a4 = outb
					invoke ev.run_script
					if r0 ~= 0 then
						t0 = 90
						mem64[stack + frame.errc] = t0
						break
					end
					t0 = mem64[stack + frame.idx]
					t0 += 1
					mem64[stack + frame.idx] = t0
				end

				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					invoke bb.reset
					a0 = sess
					a1 = tx
					addr @a2, s_w4b_v99_chk
					addr @a3, s_w4b_v99_chk_end
					a3 -= a2
					a4 = outb
					invoke ev.run_script
					if r0 ~= 0 then
						t0 = 91
						mem64[stack + frame.errc] = t0
					else
						a0 = st
						a1 = tx
						invoke store.tx_commit
						a0 := r0
						addr @a1, s_n_v99box
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 91
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
							invoke fm.sub
							movi @t0, 0x4058C00000000000    // 99.0
							if r0 ~= t0 then
								t0 = 92
								mem64[stack + frame.errc] = t0
							end
						end
					end
				else
					a0 = st
					a1 = tx
					invoke store.tx_abort
				end
			end

			// 3. Reject >31-byte let variable name + verify bevel(-2mm) produces geometry error message (NOT "undefined")!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w4b_longvar
				addr @a3, s_w4b_longvar_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 93
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w4b_badbev
				addr @a3, s_w4b_badbev_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 >=s 0 then
					t0 = 94
					mem64[stack + frame.errc] = t0
				else
					a0 = outb
					invoke bb.len
					a1 := r0
					addr @a0, g_out_buf
					addr @a2, s_chk_geomerr
					addr @a3, s_chk_geomerr_end
					a3 -= a2
					invoke strings.find_substr
					if r1 == 0 then
						t0 = 94
						mem64[stack + frame.errc] = t0
					end
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w4b_delmiss
				addr @a3, s_w4b_delmiss_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_NOTFOUND
				if r0 ~= t0 then
					t0 = 94
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 4. session_snapshot / session_restore restores unit_scale, vars, and reclaims uncommitted meshes!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w4b_snap_init
				addr @a3, s_w4b_snap_init_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 95
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_commit

				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					t0 = mem32[sess + ev.EvalSession.alloc_count]
					mem64[stack + frame.alloc_snap] = t0
					a0 = sess
					invoke ev.session_snapshot
					if r0 ~= 0 then
						t0 = 95
						mem64[stack + frame.errc] = t0
					else
						a0 = outb
						invoke bb.reset
						a0 = st
						a1 = tx
						movi @a2, store.ANY_BASE
						invoke store.tx_begin
						a0 = sess
						a1 = tx
						addr @a2, s_w4b_snap_mut
						addr @a3, s_w4b_snap_mut_end
						a3 -= a2
						a4 = outb
						invoke ev.run_script
						if r0 ~= 0 then
							t0 = 96
							mem64[stack + frame.errc] = t0
						end
						a0 = st
						a1 = tx
						invoke store.tx_abort

						a0 = sess
						invoke ev.session_restore

						// Verify alloc_count reclaimed back to alloc_snap!
						t0 = mem32[sess + ev.EvalSession.alloc_count]
						t1 = mem64[stack + frame.alloc_snap]
						if t0 ~= t1 then
							t0 = 97
							mem64[stack + frame.errc] = t0
						else
							// Verify snap_x == 3.0 and unit_scale == 1.0 (NOT 99 / mm!)
							a0 = outb
							invoke bb.reset
							a0 = st
							a1 = tx
							movi @a2, store.ANY_BASE
							invoke store.tx_begin
							a0 = sess
							a1 = tx
							addr @a2, s_w4b_snap_chk
							addr @a3, s_w4b_snap_chk_end
							a3 -= a2
							a4 = outb
							invoke ev.run_script
							if r0 ~= 0 then
								t0 = 98
								mem64[stack + frame.errc] = t0
								a0 = st
								a1 = tx
								invoke store.tx_abort
							else
								a0 = st
								a1 = tx
								invoke store.tx_commit
								a0 := r0
								addr @a1, s_n_snapbox
								a2 = 7
								invoke store.find_by_name
								if r0 == 0 then
									t0 = 98
									mem64[stack + frame.errc] = t0
								else
									mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
									a0 = mp
									addr_stack @a1, frame.inv
									invoke em.compute_invariants
									addr_stack @t0, frame.inv
									a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
									a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
									invoke fm.sub
									movi @t0, 0x4008000000000000    // 3.0
									if r0 ~= t0 then
										t0 = 98
										mem64[stack + frame.errc] = t0
									else
										// Verify snap_tmp is undefined after restore!
										a0 = outb
										invoke bb.reset
										a0 = st
										a1 = tx
										movi @a2, store.ANY_BASE
										invoke store.tx_begin
										a0 = sess
										a1 = tx
										addr @a2, s_w4b_snap_undef
										addr @a3, s_w4b_snap_undef_end
										a3 -= a2
										a4 = outb
										invoke ev.run_script
										t0 = abi0.REGI_ERR_INVAL
										if r0 ~= t0 then
											t0 = 99
											mem64[stack + frame.errc] = t0
										end
										a0 = st
										a1 = tx
										invoke store.tx_abort
									end
								end
							end
						end
					end
				end
			end

			r0 = mem64[stack + frame.errc]
		end
		ret
	end

// _test_w5c(arg0=*EvalSession, arg1=*Store, arg2=*StoreTx, arg3=*ByteBuf) -> ret0=0 or error code 100..139
align 4
_test_w5c:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], rev_p: u64, errc: i64), align 16
			let sess @ abi.s0, st @ abi.s1, tx @ abi.s2, outb @ abi.s3, mp @ abi.s4
			sess = a0
			st = a1
			tx = a2
			outb = a3
			t0 = 0
			mem64[stack + frame.errc] = t0

			// 1. Run Wave 5C core script: 1-turn flange bolt circle (g=7), inline cut pipe, pipe, gear (solid & bored),
			//    revolve, concave extrude2d, loft, def scalar+mesh macros, sdf.*, mirror(axis:y), bend(45deg), 3D array
			a0 = outb
			invoke bb.reset
			a0 = st
			a1 = tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin
			a0 = sess
			a1 = tx
			addr @a2, s_w5c_main
			addr @a3, s_w5c_main_end
			a3 -= a2
			a4 = outb
			invoke ev.run_script
			if r0 ~= abi0.REGI_OK then
				t0 = 100
				mem64[stack + frame.errc] = t0
				a0 = st
				a1 = tx
				invoke store.tx_abort
			else
				a0 = st
				a1 = tx
				invoke store.tx_commit
				mem64[stack + frame.rev_p] = r0

				// Print ?features(Flange) / ?features(BendBar) diagnostics from outb
				a0 = outb
				invoke bb.len
				if r0 >u 0 then
					a2 = r0
					a0 = 1
					addr @a1, g_out_buf
					invoke linux.write_all
				end

				// 1a. Verify Flange: WT=1, NM=0, B=0, genus == 7!
				a0 = mem64[stack + frame.rev_p]
				addr @a1, s_n_flange
				a2 = 6
				invoke store.find_by_name
				if r0 == 0 then
					t0 = 101
					mem64[stack + frame.errc] = t0
				else
					mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
					a0 = mp
					addr_stack @a1, frame.inv
					invoke em.compute_invariants
					addr_stack @a0, frame.inv
					t0 = mem32[a0 + abi0.MeshInvariants.watertight]
					t1 = mem32[a0 + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						t0 = 102
						mem64[stack + frame.errc] = t0
					elseif t1 ~= 7 then
						t0 = 103
						mem64[stack + frame.errc] = t0
					end
				end

				// 1b. Verify InlineCut: WT=1, genus == 1
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_inlinecut
					a2 = 9
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 104
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a0, frame.inv
						t0 = mem32[a0 + abi0.MeshInvariants.watertight]
						t1 = mem32[a0 + abi0.MeshInvariants.genus]
						if t0 ~= 1 then
							t0 = 105
							mem64[stack + frame.errc] = t0
						elseif t1 ~= 1 then
							t0 = 106
							mem64[stack + frame.errc] = t0
						end
					end
				end

				// 1c. Verify PipePart (g=1), GearSolid (g=0), GearBored (g=1), VasePart (g=0), LoftPart (g=0)
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_pipe
					a2 = 8
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 107
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a0, frame.inv
						t0 = mem32[a0 + abi0.MeshInvariants.watertight]
						t1 = mem32[a0 + abi0.MeshInvariants.genus]
						if t0 ~= 1 then
							t0 = 108
							mem64[stack + frame.errc] = t0
						elseif t1 ~= 1 then
							t0 = 109
							mem64[stack + frame.errc] = t0
						end
					end
				end

				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_gears
					a2 = 9
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 110
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a0, frame.inv
						t0 = mem32[a0 + abi0.MeshInvariants.watertight]
						t1 = mem32[a0 + abi0.MeshInvariants.genus]
						if t0 ~= 1 then
							t0 = 111
							mem64[stack + frame.errc] = t0
						elseif t1 ~= 0 then
							t0 = 112
							mem64[stack + frame.errc] = t0
						end
					end
				end

				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_gearb
					a2 = 9
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 113
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a0, frame.inv
						t0 = mem32[a0 + abi0.MeshInvariants.watertight]
						t1 = mem32[a0 + abi0.MeshInvariants.genus]
						if t0 ~= 1 then
							t0 = 114
							mem64[stack + frame.errc] = t0
						elseif t1 ~= 1 then
							t0 = 115
							mem64[stack + frame.errc] = t0
						end
					end
				end

				// 1d. Verify LBracket concave extrude2d: WT=1, g=0, vol == 3e-6 m^3
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_lbrack
					a2 = 8
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 116
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a0, frame.inv
						t0 = mem32[a0 + abi0.MeshInvariants.watertight]
						if t0 ~= 1 then
							t0 = 117
							mem64[stack + frame.errc] = t0
						else
							a0 = mem64[a0 + abi0.MeshInvariants.volume]
							movi @a1, 0x3EC9284DAF93DF79    // 2.999e-6
							invoke fm.cmp_gt
							if r0 == 0 then
								t0 = 118
								mem64[stack + frame.errc] = t0
							else
								addr_stack @a0, frame.inv
								a0 = mem64[a0 + abi0.MeshInvariants.volume]
								movi @a1, 0x3EC92C99328DE92F    // 3.001e-6
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 119
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end
				end

				// 1e. Verify MacroBox (pitch_r(10, 4mm) = 20mm -> dx == 0.020 m) & MacroCut (g=2)
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_mbox
					a2 = 8
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 120
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_aabb
						addr_stack @a2, frame.inv
						a0 = mem64[a2 + abi0.MeshInvariants.bbox_max_x]
						a1 = mem64[a2 + abi0.MeshInvariants.bbox_min_x]
						invoke fm.sub
						a0 := r0
						movi @a1, 0x3F9460AA64C2F838        // 0.0199
						invoke fm.cmp_gt
						if r0 == 0 then
							t0 = 121
							mem64[stack + frame.errc] = t0
						end
					end
				end

				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_mcut
					a2 = 8
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 122
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a0, frame.inv
						t0 = mem32[a0 + abi0.MeshInvariants.watertight]
						t1 = mem32[a0 + abi0.MeshInvariants.genus]
						if t0 ~= 1 then
							t0 = 123
							mem64[stack + frame.errc] = t0
						elseif t1 ~= 2 then
							t0 = 124
							mem64[stack + frame.errc] = t0
						end
					end
				end

				// 1f. Verify MirY (mirror(axis:y)): WT=1, bbox_min_y ~ -0.020, vol == 2e-6
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_miry
					a2 = 4
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 125
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a2, frame.inv
						t0 = mem32[a2 + abi0.MeshInvariants.watertight]
						if t0 ~= 1 then
							t0 = 126
							mem64[stack + frame.errc] = t0
						else
							a0 = mem64[a2 + abi0.MeshInvariants.bbox_min_y]
							movi @a1, 0xBF9460AA64C2F838    // -0.0199
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 127
								mem64[stack + frame.errc] = t0
							else
								addr_stack @a2, frame.inv
								a0 = mem64[a2 + abi0.MeshInvariants.volume]
								movi @a1, 0x3EC0C4D1DF38E8B2    // 1.999e-6
								invoke fm.cmp_gt
								if r0 == 0 then
									t0 = 128
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end
				end

				// 1g. Verify BendBar (bend(45deg)) bent around X into +Y: WT=1, bbox_max_y > 0.005
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_bend
					a2 = 7
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 129
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a2, frame.inv
						t0 = mem32[a2 + abi0.MeshInvariants.watertight]
						if t0 ~= 1 then
							t0 = 130
							mem64[stack + frame.errc] = t0
						else
							a0 = mem64[a2 + abi0.MeshInvariants.bbox_max_y]
							movi @a1, 0x3F747AE147AE147B    // 0.005
							invoke fm.cmp_gt
							if r0 == 0 then
								t0 = 131
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end

				// 1h. Verify Arr3D (array(3, 10mm, 5mm, 2mm)): WT=1, bbox_max_y > 0.011
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_n_arr3d
					a2 = 5
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 132
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a2, frame.inv
						t0 = mem32[a2 + abi0.MeshInvariants.watertight]
						if t0 ~= 1 then
							t0 = 133
							mem64[stack + frame.errc] = t0
						else
							a0 = mem64[a2 + abi0.MeshInvariants.bbox_max_y]
							movi @a1, 0x3F86872B020C49BA    // 0.011
							invoke fm.cmp_gt
							if r0 == 0 then
								t0 = 134
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end

				// 2. Verify comprehension loop variable 'i' did NOT leak into session variables!
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					invoke bb.reset
					a0 = st
					a1 = tx
					movi @a2, store.ANY_BASE
					invoke store.tx_begin
					a0 = sess
					a1 = tx
					addr @a2, s_w5c_ileak
					addr @a3, s_w5c_ileak_end
					a3 -= a2
					a4 = outb
					invoke ev.run_script
					t0 = abi0.REGI_ERR_INVAL
					if r0 ~= t0 then
						t0 = 135
						mem64[stack + frame.errc] = t0
					end
					a0 = st
					a1 = tx
					invoke store.tx_abort
				end
			end

			r0 = mem64[stack + frame.errc]
		end
		ret
	end

// _test_w6a(arg0=*EvalSession, arg1=*Store, arg2=*StoreTx, arg3=*ByteBuf) -> ret0=0 on pass, 140..169 on fail
align 4
_test_w6a:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], rev_p: u64, out_l: u64, ac0: u64, hit_p: u64, fval: u64, errc: u64), align 16
			let sess @ abi.s0, st @ abi.s1, tx @ abi.s2, outb @ abi.s3, mp @ abi.s4
			sess = a0
			st = a1
			tx = a2
			outb = a3
			t0 = 0
			mem64[stack + frame.errc] = t0

			// 1. Run Wave 6A geometry/query script: ?section boundary symmetry, holed plate top face, L-bracket sym=[0,1,0], repeated uv_unwrap
			a0 = outb
			invoke bb.reset
			a0 = st
			a1 = tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin
			a0 = sess
			a1 = tx
			addr @a2, s_w6a_main
			addr @a3, s_w6a_main_end
			a3 -= a2
			a4 = outb
			invoke ev.run_script
			if r0 ~= 0 then
				a0 = outb
				invoke bb.len
				a2 = r0
				a0 = 1
				addr @a1, g_out_buf
				invoke linux.write_all
				t0 = 140
				mem64[stack + frame.errc] = t0
				a0 = st
				a1 = tx
				invoke store.tx_abort
			else
				a0 = st
				a1 = tx
				invoke store.tx_commit
				if r1 ~= 0 then
					t0 = 141
					mem64[stack + frame.errc] = t0
				else
					mem64[stack + frame.rev_p] = r0
					a0 = outb
					invoke bb.len
					mem64[stack + frame.out_l] = r0
					a2 = r0
					a0 = 1
					addr @a1, g_out_buf
					invoke linux.write_all

					// 1a. ?section(W6Box, -3mm): loops=1, |area - 2e-4| < 1e-9, |perim - 0.06| < 1e-9
					addr @a0, g_out_buf
					a1 = mem64[stack + frame.out_l]
					addr @a2, s_w6a_chk_sneg
					addr @a3, s_w6a_chk_sneg_end
					a3 -= a2
					invoke strings.find_substr
					if r1 == 0 then
						t0 = 142
						mem64[stack + frame.errc] = t0
					else
						addr @a1, s_w6a_chk_sneg_end
						addr @a2, s_w6a_chk_sneg
						a1 -= a2
						a0 := r0
						a0 += a1
						addr @a2, g_out_buf
						a0 += a2
						a1 = a2
						t0 = mem64[stack + frame.out_l]
						a1 += t0
						invoke prs.scan_f64_bits
						if r0 == 0 then
							t0 = 142
							mem64[stack + frame.errc] = t0
						else
							mem64[stack + frame.hit_p] = r0
							a0 = r1
							movi @a1, 0x3F2A36E2EB1C432D        // 2e-4
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, 0x3E112E0BE826D695        // 1e-9
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 142
								mem64[stack + frame.errc] = t0
							else
								a0 = mem64[stack + frame.hit_p]
								a0 += 7                         // skip " perim="
								addr @a1, g_out_buf
								t0 = mem64[stack + frame.out_l]
								a1 += t0
								invoke prs.scan_f64_bits
								if r0 == 0 then
									t0 = 142
									mem64[stack + frame.errc] = t0
								else
									a0 = r1
									movi @a1, 0x3FAEB851EB851EB8 // 0.06
									invoke fm.sub
									a0 := r0
									invoke fm.abs
									a0 := r0
									movi @a1, 0x3E112E0BE826D695 // 1e-9
									invoke fm.cmp_lt
									if r0 == 0 then
										t0 = 142
										mem64[stack + frame.errc] = t0
									end
								end
							end
						end
					end

					// 1b. ?section(W6Box, +3mm): loops=1, |area - 2e-4| < 1e-9, |perim - 0.06| < 1e-9
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						addr @a0, g_out_buf
						a1 = mem64[stack + frame.out_l]
						addr @a2, s_w6a_chk_spos
						addr @a3, s_w6a_chk_spos_end
						a3 -= a2
						invoke strings.find_substr
						if r1 == 0 then
							t0 = 143
							mem64[stack + frame.errc] = t0
						else
							addr @a1, s_w6a_chk_spos_end
							addr @a2, s_w6a_chk_spos
							a1 -= a2
							a0 := r0
							a0 += a1
							addr @a2, g_out_buf
							a0 += a2
							a1 = a2
							t0 = mem64[stack + frame.out_l]
							a1 += t0
							invoke prs.scan_f64_bits
							if r0 == 0 then
								t0 = 143
								mem64[stack + frame.errc] = t0
							else
								mem64[stack + frame.hit_p] = r0
								a0 = r1
								movi @a1, 0x3F2A36E2EB1C432D    // 2e-4
								invoke fm.sub
								a0 := r0
								invoke fm.abs
								a0 := r0
								movi @a1, 0x3E112E0BE826D695    // 1e-9
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 143
									mem64[stack + frame.errc] = t0
								else
									a0 = mem64[stack + frame.hit_p]
									a0 += 7                     // skip " perim="
									addr @a1, g_out_buf
									t0 = mem64[stack + frame.out_l]
									a1 += t0
									invoke prs.scan_f64_bits
									if r0 == 0 then
										t0 = 143
										mem64[stack + frame.errc] = t0
									else
										a0 = r1
										movi @a1, 0x3FAEB851EB851EB8 // 0.06
										invoke fm.sub
										a0 := r0
										invoke fm.abs
										a0 := r0
										movi @a1, 0x3E112E0BE826D695 // 1e-9
										invoke fm.cmp_lt
										if r0 == 0 then
											t0 = 143
											mem64[stack + frame.errc] = t0
										end
									end
								end
							end
						end
					end

					// 1c. ?section(W6Box, 10mm) (out of Z range) == "loops=0 area=0 perim=0"
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						addr @a0, g_out_buf
						a1 = mem64[stack + frame.out_l]
						addr @a2, s_w6a_chk_soob
						addr @a3, s_w6a_chk_soob_end
						a3 -= a2
						invoke strings.find_substr
						if r1 == 0 then
							t0 = 144
							mem64[stack + frame.errc] = t0
						end
					end

					// 1d. ?section(W6Plate, 3mm) (exact top face of 2-hole plate): loops=3, 5.7e-4 < area < 5.8e-4, 0.12 < perim < 0.13
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						addr @a0, g_out_buf
						a1 = mem64[stack + frame.out_l]
						addr @a2, s_w6a_chk_plt
						addr @a3, s_w6a_chk_plt_end
						a3 -= a2
						invoke strings.find_substr
						if r1 == 0 then
							t0 = 145
							mem64[stack + frame.errc] = t0
						else
							// Advance past "section(W6Plate, z=3e-3): loops=3 area=" -> scan area f64
							addr @a1, s_w6a_chk_plt_end
							addr @a2, s_w6a_chk_plt
							a1 -= a2
							a0 := r0
							a0 += a1
							addr @a2, g_out_buf
							a0 += a2
							a1 = a2
							t0 = mem64[stack + frame.out_l]
							a1 += t0
							invoke prs.scan_f64_bits
							if r0 == 0 then
								t0 = 146
								mem64[stack + frame.errc] = t0
							else
								mem64[stack + frame.hit_p] = r0
								mem64[stack + frame.fval] = r1
								a0 = r1
								movi @a1, 0x3F42AD81ADEA8976    // 5.7e-4
								invoke fm.cmp_gt
								if r0 == 0 then
									t0 = 146
									mem64[stack + frame.errc] = t0
								else
									a0 = mem64[stack + frame.fval]
									movi @a1, 0x3F430164840E171A // 5.8e-4
									invoke fm.cmp_lt
									if r0 == 0 then
										t0 = 147
										mem64[stack + frame.errc] = t0
									else
										// Skip " perim=" (7 bytes) and scan perim f64: must be in (0.12, 0.13)
										a0 = mem64[stack + frame.hit_p]
										a0 += 7
										addr @a1, g_out_buf
										t0 = mem64[stack + frame.out_l]
										a1 += t0
										invoke prs.scan_f64_bits
										if r0 == 0 then
											t0 = 148
											mem64[stack + frame.errc] = t0
										else
											mem64[stack + frame.fval] = r1
											a0 = r1
											movi @a1, 0x3FBEB851EB851EB8 // 0.12
											invoke fm.cmp_gt
											if r0 == 0 then
												t0 = 148
												mem64[stack + frame.errc] = t0
											else
												a0 = mem64[stack + frame.fval]
												movi @a1, 0x3FC0A3D70A3D70A4 // 0.13
												invoke fm.cmp_lt
												if r0 == 0 then
													t0 = 149
													mem64[stack + frame.errc] = t0
												end
											end
										end
									end
								end
							end
						end
					end

					// 1e. ?features(W6L) (CSG union L-bracket) MUST report sym=[0,1,0]!
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						addr @a0, g_out_buf
						a1 = mem64[stack + frame.out_l]
						addr @a2, s_w6a_chk_lsym
						addr @a3, s_w6a_chk_lsym_end
						a3 -= a2
						invoke strings.find_substr
						if r1 == 0 then
							t0 = 150
							mem64[stack + frame.errc] = t0
						end
					end

					// 1f. Repeated uv_unwrap(): W6Uv2 has V=8, flags&3==3, MeshExtra.vert_count==36
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w6uv2
						a2 = 5
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 151
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.vert_count]
							t1 = mem32[mp + abi0.EditMesh.flags]
							t1 &= 3
							if t0 ~= 8 then
								t0 = 151
								mem64[stack + frame.errc] = t0
							elseif t1 ~= 3 then
								t0 = 152
								mem64[stack + frame.errc] = t0
							else
								a0 = mem64[mp + abi0.EditMesh.name_off]
								t0 = mem32[a0 + abi0.MeshExtra.vert_count]
								if t0 ~= 36 then
									t0 = 152
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end
				end
			end

			// 2. Strict parser rejections (missing comma in at:[], trailing comma in at:[], unclosed load())
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w6a_bad_at1
				addr @a3, s_w6a_bad_at1_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 153
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w6a_bad_at2
				addr @a3, s_w6a_bad_at2_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 154
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w6a_bad_load
				addr @a3, s_w6a_bad_load_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 155
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 3. session_mark_committed protects committed meshes across session_restore while reclaiming uncommitted ones!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem32[sess + ev.EvalSession.alloc_count]
				mem64[stack + frame.ac0] = t0
				a0 = sess
				invoke ev.session_snapshot
				if r0 ~= abi0.REGI_OK then
					t0 = 156
					mem64[stack + frame.errc] = t0
				else
					// 3a. Allocate uncommitted mesh U1 (aborted tx)
					a0 = outb
					invoke bb.reset
					a0 = st
					a1 = tx
					movi @a2, store.ANY_BASE
					invoke store.tx_begin
					a0 = sess
					a1 = tx
					addr @a2, s_w6a_u1
					addr @a3, s_w6a_u1_end
					a3 -= a2
					a4 = outb
					invoke ev.run_script
					a0 = st
					a1 = tx
					invoke store.tx_abort

					// 3b. Commit mesh W6Keep (2 x 3 x 4 -> vol=24) and mark committed via session_mark_committed
					a0 = outb
					invoke bb.reset
					a0 = st
					a1 = tx
					movi @a2, store.ANY_BASE
					invoke store.tx_begin
					a0 = sess
					a1 = tx
					addr @a2, s_w6a_keep
					addr @a3, s_w6a_keep_end
					a3 -= a2
					a4 = outb
					invoke ev.run_script
					if r0 ~= 0 then
						t0 = 157
						mem64[stack + frame.errc] = t0
						a0 = st
						a1 = tx
						invoke store.tx_abort
					else
						a0 = st
						a1 = tx
						invoke store.tx_commit
						if r1 ~= 0 then
							t0 = 158
							mem64[stack + frame.errc] = t0
						else
							mem64[stack + frame.rev_p] = r0
							a0 := r0
							invoke ev.session_mark_committed

							// 3c. Allocate uncommitted mesh U2 (aborted tx) AFTER committed mesh
							a0 = outb
							invoke bb.reset
							a0 = st
							a1 = tx
							movi @a2, store.ANY_BASE
							invoke store.tx_begin
							a0 = sess
							a1 = tx
							addr @a2, s_w6a_u2
							addr @a3, s_w6a_u2_end
							a3 -= a2
							a4 = outb
							invoke ev.run_script
							a0 = st
							a1 = tx
							invoke store.tx_abort

							// 3d. Call session_restore: MUST reclaim U1 & U2 and KEEP W6Keep intact!
							a0 = sess
							invoke ev.session_restore
							t0 = mem32[sess + ev.EvalSession.alloc_count]
							t1 = mem64[stack + frame.ac0]
							t1 += 1
							if t0 ~= t1 then
								t0 = 159
								mem64[stack + frame.errc] = t0
							else
								a0 = mem64[stack + frame.rev_p]
								addr @a1, s_n_w6keep
								a2 = 6
								invoke store.find_by_name
								if r0 == 0 then
									t0 = 160
									mem64[stack + frame.errc] = t0
								else
									mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
									t0 = mem32[mp + abi0.EditMesh.flags]
									t0 &= abi0.MESH_FLAG_COMMITTED
									t1 = mem32[mp + abi0.EditMesh.vert_count]
									if t0 == 0 then
										t0 = 160
										mem64[stack + frame.errc] = t0
									elseif t1 ~= 8 then
										t0 = 161
										mem64[stack + frame.errc] = t0
									else
										a0 = mp
										addr_stack @a1, frame.inv
										invoke em.compute_invariants
										addr_stack @t0, frame.inv
										t1 = mem32[t0 + abi0.MeshInvariants.watertight]
										if t1 ~= 1 then
											t0 = 162
											mem64[stack + frame.errc] = t0
										else
											a0 = mem64[t0 + abi0.MeshInvariants.volume]
											movi @a1, 0x4038000000000000 // 24.0
											invoke fm.sub
											a0 := r0
											invoke fm.abs
											a0 := r0
											movi @a1, 0x3EB0C6F7A0B5ED8D // 1e-6
											invoke fm.cmp_lt
											if r0 == 0 then
												t0 = 163
												mem64[stack + frame.errc] = t0
											end
										end
									end
								end
							end
						end
					end
				end
			end

			// 4. Verify cloning a committed mesh clears MESH_FLAG_COMMITTED and IS reclaimed by session_restore,
			//    and verify session_copy_vars copies unit_scale + vars + macros into an isolated EvalSession!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem32[sess + ev.EvalSession.alloc_count]
				mem64[stack + frame.ac0] = t0
				a0 = sess
				invoke ev.session_snapshot
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w6a_clone_tmp
				addr @a3, s_w6a_clone_tmp_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				a0 = st
				a1 = tx
				invoke store.tx_abort
				a0 = sess
				invoke ev.session_restore
				t0 = mem32[sess + ev.EvalSession.alloc_count]
				t1 = mem64[stack + frame.ac0]
				if t0 ~= t1 then
					t0 = 164
					mem64[stack + frame.errc] = t0
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w6a_cv_src
				addr @a3, s_w6a_cv_src_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				a0 = st
				a1 = tx
				invoke store.tx_abort

				addr @a0, g_sess2
				a1 = st
				a2 = 4096
				invoke ev.session_init
				if r0 ~= 0 then
					t0 = 165
					mem64[stack + frame.errc] = t0
				else
					addr @a0, g_sess2
					a1 = sess
					invoke ev.session_copy_vars
					if r0 ~= 0 then
						t0 = 166
						mem64[stack + frame.errc] = t0
					else
						a0 = outb
						invoke bb.reset
						a0 = st
						a1 = tx
						movi @a2, store.ANY_BASE
						invoke store.tx_begin
						addr @a0, g_sess2
						a1 = tx
						addr @a2, s_w6a_cv_use
						addr @a3, s_w6a_cv_use_end
						a3 -= a2
						a4 = outb
						invoke ev.run_script
						if r0 ~= 0 then
							t0 = 167
							mem64[stack + frame.errc] = t0
							a0 = st
							a1 = tx
							invoke store.tx_abort
						else
							a0 = st
							a1 = tx
							invoke store.tx_commit
							if r1 ~= 0 then
								t0 = 168
								mem64[stack + frame.errc] = t0
							else
								a0 := r0
								addr @a1, s_n_w6copy
								a2 = 8
								invoke store.find_by_name
								if r0 == 0 then
									t0 = 168
									mem64[stack + frame.errc] = t0
								else
									mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
									a0 = mp
									addr_stack @a1, frame.inv
									invoke em.compute_invariants
									addr_stack @t0, frame.inv
									a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
									a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
									invoke fm.sub
									a0 := r0
									movi @a1, 0x402C000000000000 // 14.0
									invoke fm.sub
									a0 := r0
									invoke fm.abs
									a0 := r0
									movi @a1, 0x3EB0C6F7A0B5ED8D
									invoke fm.cmp_lt
									if r0 == 0 then
										t0 = 169
										mem64[stack + frame.errc] = t0
									end
								end
							end
						end
					end
					addr @a0, g_sess2
					invoke ev.session_destroy
				end
			end

			r0 = mem64[stack + frame.errc]
		end
		ret
	end

// _test_w7a(arg0=*EvalSession, arg1=*Store, arg2=*StoreTx, arg3=*ByteBuf) -> ret0=0 on pass, 170..199 on fail
align 4
_test_w7a:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], rev_p: u64, ex_p: u64, errc: u64), align 16
			let sess @ abi.s0, st @ abi.s1, tx @ abi.s2, outb @ abi.s3, mp @ abi.s4
			tx = a2
			outb = a3
			addr @st, g_store2
			addr @sess, g_sess_w7
			t0 = 0
			mem64[stack + frame.errc] = t0
			mem64[stack + frame.ex_p] = t0

			a0 = st
			a1 = 4096
			invoke store.init
			a0 = sess
			a1 = st
			a2 = 4096
			invoke ev.session_init

			// 1a. Repro #1: units mm; A = sdf.box(20,20,10) | sdf_cut(sdf.cyl(4,20), 1); ?observe() -> WT=ok NM=0 B=0
			a0 = outb
			invoke bb.reset
			a0 = st
			a1 = tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin
			a0 = sess
			a1 = tx
			addr @a2, s_w7a_cut
			addr @a3, s_w7a_cut_end
			a3 -= a2
			a4 = outb
			invoke ev.run_script
			if r0 ~= 0 then
				t0 = 170
				mem64[stack + frame.errc] = t0
				a0 = st
				a1 = tx
				invoke store.tx_abort
			else
				a0 = st
				a1 = tx
				invoke store.tx_commit
				if r1 ~= 0 then
					t0 = 171
					mem64[stack + frame.errc] = t0
				else
					a0 := r0
					addr @a1, s_n_w7a_a
					a2 = 1
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 172
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @a2, frame.inv
						t0 = mem32[a2 + abi0.MeshInvariants.watertight]
						t1 = mem32[a2 + abi0.MeshInvariants.nm_edges]
						a0 = mem32[a2 + abi0.MeshInvariants.b_edges]
						if t0 ~= 1 then
							t0 = 173
							mem64[stack + frame.errc] = t0
						elseif t1 ~= 0 then
							t0 = 173
							mem64[stack + frame.errc] = t0
						elseif a0 ~= 0 then
							t0 = 173
							mem64[stack + frame.errc] = t0
						end
					end
				end
			end

			// 1b. Repro #2: units mm; A = sdf.sphere(12) | sdf_onion(2); ?observe() -> WT=ok NM=0 B=0
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_onion1
				addr @a3, s_w7a_onion1_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 174
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					if r1 ~= 0 then
						t0 = 175
						mem64[stack + frame.errc] = t0
					else
						a0 := r0
						addr @a1, s_n_w7a_a
						a2 = 1
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 176
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @a2, frame.inv
							t0 = mem32[a2 + abi0.MeshInvariants.watertight]
							t1 = mem32[a2 + abi0.MeshInvariants.nm_edges]
							a0 = mem32[a2 + abi0.MeshInvariants.b_edges]
							if t0 ~= 1 then
								t0 = 177
								mem64[stack + frame.errc] = t0
							elseif t1 ~= 0 then
								t0 = 177
								mem64[stack + frame.errc] = t0
							elseif a0 ~= 0 then
								t0 = 177
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end

			// 1c. Repro #3: units mm; A = sphere(12) | sdf_onion(2); ?observe() -> WT=ok NM=0 B=0
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_onion2
				addr @a3, s_w7a_onion2_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 178
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					if r1 ~= 0 then
						t0 = 179
						mem64[stack + frame.errc] = t0
					else
						a0 := r0
						addr @a1, s_n_w7a_a
						a2 = 1
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 180
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @a2, frame.inv
							t0 = mem32[a2 + abi0.MeshInvariants.watertight]
							t1 = mem32[a2 + abi0.MeshInvariants.nm_edges]
							a0 = mem32[a2 + abi0.MeshInvariants.b_edges]
							if t0 ~= 1 then
								t0 = 181
								mem64[stack + frame.errc] = t0
							elseif t1 ~= 0 then
								t0 = 181
								mem64[stack + frame.errc] = t0
							elseif a0 ~= 0 then
								t0 = 181
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end

			// 1d. Repro #4: units mm; A = sdf.box(10,10,10) | sdf_cut(sdf.box(30,30,30), 1); ?observe() -> fast REGI_ERR_INVAL (empty)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_cut_empty
				addr @a3, s_w7a_cut_empty_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 182
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 2. Blocking #4: Atomic rollback of redefined def macros (run_script + session_snapshot/restore)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_mac_def
				addr @a3, s_w7a_mac_def_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 183
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				// Failing script redefines f(x) = x + 100 -> must roll back!
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_mac_fail
				addr @a3, s_w7a_mac_fail_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 == 0 then
					t0 = 184
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				// Verify f(9) == 10.0 (not 109.0!)
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_mac_use
				addr @a3, s_w7a_mac_use_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 185
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					if r1 ~= 0 then
						t0 = 185
						mem64[stack + frame.errc] = t0
					else
						a0 := r0
						addr @a1, s_n_w7mac
						a2 = 5
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 185
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
							invoke fm.sub
							a0 := r0
							movi @a1, 0x4024000000000000 // 10.0
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, 0x3EB0C6F7A0B5ED8D // 1e-6
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 186
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end

			// 2b. Verify session_snapshot / session_restore also restores redefined macros!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = sess
				invoke ev.session_snapshot
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_mac_redef
				addr @a3, s_w7a_mac_redef_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				a0 = st
				a1 = tx
				invoke store.tx_abort
				a0 = sess
				invoke ev.session_restore

				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_mac_use
				addr @a3, s_w7a_mac_use_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 187
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					if r1 ~= 0 then
						t0 = 187
						mem64[stack + frame.errc] = t0
					else
						a0 := r0
						addr @a1, s_n_w7mac
						a2 = 5
						invoke store.find_by_name
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @t0, frame.inv
						a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
						a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
						invoke fm.sub
						a0 := r0
						movi @a1, 0x4024000000000000 // 10.0
						invoke fm.sub
						a0 := r0
						invoke fm.abs
						a0 := r0
						movi @a1, 0x3EB0C6F7A0B5ED8D
						invoke fm.cmp_lt
						if r0 == 0 then
							t0 = 187
							mem64[stack + frame.errc] = t0
						end
					end
				end
			end

			// 3. Should-Fix #6: Dynamic decimate cap (>9k verts!) & reject decimate(-1) / decimate(0)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_dec_hi
				addr @a3, s_w7a_dec_hi_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 188
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					if r1 ~= 0 then
						t0 = 188
						mem64[stack + frame.errc] = t0
					else
						a0 := r0
						addr @a1, s_n_w7dec
						a2 = 5
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 189
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.vert_count]
							movi @t1, 9000
							if t0 <=u t1 then
								t0 = 189
								mem64[stack + frame.errc] = t0
							else
								a0 = mp
								addr_stack @a1, frame.inv
								invoke em.compute_invariants
								addr_stack @a2, frame.inv
								t0 = mem32[a2 + abi0.MeshInvariants.watertight]
								t1 = mem32[a2 + abi0.MeshInvariants.nm_edges]
								a0 = mem32[a2 + abi0.MeshInvariants.b_edges]
								if t0 ~= 1 then
									t0 = 190
									mem64[stack + frame.errc] = t0
								elseif t1 ~= 0 then
									t0 = 190
									mem64[stack + frame.errc] = t0
								elseif a0 ~= 0 then
									t0 = 190
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_dec_neg
				addr @a3, s_w7a_dec_neg_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 191
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 4. Blocking #1 & Should-Fix #7: MESH_FLAG_BORROWED_EXTRA on clones + isolated session Variants A/B/C + sdf_onion MeshExtra guard
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w7a_uv_src
				addr @a3, s_w7a_uv_src_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 192
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					if r1 ~= 0 then
						t0 = 192
						mem64[stack + frame.errc] = t0
					else
						mem64[stack + frame.rev_p] = r0
						a0 := r0
						invoke ev.session_mark_committed

						// Verify W7UvSrc owns MeshExtra (HAS_EXTRA=1, BORROWED_EXTRA=0, vert_count==36)
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w7uvs
						a2 = 7
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 193
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.flags]
							t1 = t0
							t1 &= abi0.MESH_FLAG_HAS_EXTRA
							a0 = t0
							a0 &= abi0.MESH_FLAG_BORROWED_EXTRA
							if t1 == 0 then
								t0 = 193
								mem64[stack + frame.errc] = t0
							elseif a0 ~= 0 then
								t0 = 193
								mem64[stack + frame.errc] = t0
							else
								t0 = mem64[mp + abi0.EditMesh.name_off]
								mem64[stack + frame.ex_p] = t0
								if t0 == 0 then
									t0 = 193
									mem64[stack + frame.errc] = t0
								end
							end
						end

						// Verify W7UvCln has MESH_FLAG_BORROWED_EXTRA set and shares name_off
						t0 = mem64[stack + frame.errc]
						if t0 == 0 then
							a0 = mem64[stack + frame.rev_p]
							addr @a1, s_n_w7uvc
							a2 = 7
							invoke store.find_by_name
							if r0 == 0 then
								t0 = 194
								mem64[stack + frame.errc] = t0
							else
								mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
								t0 = mem32[mp + abi0.EditMesh.flags]
								t0 &= abi0.MESH_FLAG_BORROWED_EXTRA
								t1 = mem64[mp + abi0.EditMesh.name_off]
								a0 = mem64[stack + frame.ex_p]
								if t0 == 0 then
									t0 = 194
									mem64[stack + frame.errc] = t0
								elseif t1 ~= a0 then
									t0 = 194
									mem64[stack + frame.errc] = t0
								end
							end
						end

						// Test isolated session g_sess2: Variants A (_tmp), B (uv_unwrap), C (rollback), and sdf_onion on borrowed + owned MeshExtra
						t0 = mem64[stack + frame.errc]
						if t0 == 0 then
							addr @a0, g_sess2
							a1 = st
							a2 = 4096
							invoke ev.session_init
							if r0 ~= 0 then
								t0 = 195
								mem64[stack + frame.errc] = t0
							else
								addr @a0, g_sess2
								a1 = sess
								invoke ev.session_copy_vars

								// Variant A: _tmp = W7UvSrc | move(...) -> reclaimed at end of run_script; W7UvSrc MeshExtra MUST stay intact!
								a0 = outb
								invoke bb.reset
								a0 = st
								a1 = tx
								movi @a2, store.ANY_BASE
								invoke store.tx_begin
								addr @a0, g_sess2
								a1 = tx
								addr @a2, s_w7a_var_a
								addr @a3, s_w7a_var_a_end
								a3 -= a2
								a4 = outb
								invoke ev.run_script
								if r0 ~= 0 then
									t0 = 195
									mem64[stack + frame.errc] = t0
								end
								a0 = st
								a1 = tx
								invoke store.tx_abort

								t0 = mem64[stack + frame.errc]
								if t0 == 0 then
									a0 = mem64[stack + frame.ex_p]
									t0 = mem32[a0 + abi0.MeshExtra.vert_count]
									if t0 ~= 36 then
										t0 = 196
										mem64[stack + frame.errc] = t0
									end
								end

								// Variant B: W7UvB = W7UvSrc | uv_unwrap() -> new owned MeshExtra (BORROWED_EXTRA=0); W7UvSrc MeshExtra MUST stay intact!
								t0 = mem64[stack + frame.errc]
								if t0 == 0 then
									a0 = outb
									invoke bb.reset
									a0 = st
									a1 = tx
									movi @a2, store.ANY_BASE
									invoke store.tx_begin
									addr @a0, g_sess2
									a1 = tx
									addr @a2, s_w7a_var_b
									addr @a3, s_w7a_var_b_end
									a3 -= a2
									a4 = outb
									invoke ev.run_script
									if r0 ~= 0 then
										t0 = 196
										mem64[stack + frame.errc] = t0
									end
									a0 = st
									a1 = tx
									invoke store.tx_abort
									t0 = mem64[stack + frame.errc]
									if t0 == 0 then
										a0 = mem64[stack + frame.ex_p]
										t0 = mem32[a0 + abi0.MeshExtra.vert_count]
										if t0 ~= 36 then
											t0 = 197
											mem64[stack + frame.errc] = t0
										end
									end
								end

								// Variant C: failed staged script cloning W7UvSrc -> rollback; W7UvSrc MeshExtra MUST stay intact!
								t0 = mem64[stack + frame.errc]
								if t0 == 0 then
									a0 = outb
									invoke bb.reset
									a0 = st
									a1 = tx
									movi @a2, store.ANY_BASE
									invoke store.tx_begin
									addr @a0, g_sess2
									a1 = tx
									addr @a2, s_w7a_var_c
									addr @a3, s_w7a_var_c_end
									a3 -= a2
									a4 = outb
									invoke ev.run_script
									if r0 == 0 then
										t0 = 197
										mem64[stack + frame.errc] = t0
									end
									a0 = st
									a1 = tx
									invoke store.tx_abort
									t0 = mem64[stack + frame.errc]
									if t0 == 0 then
										a0 = mem64[stack + frame.ex_p]
										t0 = mem32[a0 + abi0.MeshExtra.vert_count]
										if t0 ~= 36 then
											t0 = 198
											mem64[stack + frame.errc] = t0
										end
									end
								end

								// Should-Fix #7: sdf_onion on W7UvSrc (borrowed) AND on owned uv_unwrap() mesh -> zero UAF, zero leak!
								t0 = mem64[stack + frame.errc]
								if t0 == 0 then
									a0 = outb
									invoke bb.reset
									a0 = st
									a1 = tx
									movi @a2, store.ANY_BASE
									invoke store.tx_begin
									addr @a0, g_sess2
									a1 = tx
									addr @a2, s_w7a_uv_onion
									addr @a3, s_w7a_uv_onion_end
									a3 -= a2
									a4 = outb
									invoke ev.run_script
									if r0 ~= 0 then
										t0 = 198
										mem64[stack + frame.errc] = t0
									end
									a0 = st
									a1 = tx
									invoke store.tx_abort
									t0 = mem64[stack + frame.errc]
									if t0 == 0 then
										a0 = mem64[stack + frame.ex_p]
										t0 = mem32[a0 + abi0.MeshExtra.vert_count]
										if t0 ~= 36 then
											t0 = 199
											mem64[stack + frame.errc] = t0
										end
									end
								end

								addr @a0, g_sess2
								invoke ev.session_destroy
								t0 = mem64[stack + frame.errc]
								if t0 == 0 then
									a0 = mem64[stack + frame.ex_p]
									t0 = mem32[a0 + abi0.MeshExtra.vert_count]
									if t0 ~= 36 then
										t0 = 199
										mem64[stack + frame.errc] = t0
									end
								end
							end
						end
					end
				end
			end

			a0 = sess
			invoke ev.session_destroy
			a0 = st
			invoke store.destroy
			r0 = mem64[stack + frame.errc]
		end
		ret
	end

// ---- Script 14 (Track 9B): All Optional Blender 5.4 Domain Modules Wired End-to-End ----
align 4
_test_w9b:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], rev_p: u64, meta_p: u64, errc: u64), align 16
			let st @ abi.s0, sess @ abi.s1, tx @ abi.s2, outb @ abi.s3, mp @ abi.s4
			addr @st, g_store2
			addr @sess, g_sess_w9
			tx = a2
			outb = a3
			t0 = 0
			mem64[stack + frame.errc] = t0

			a0 = st
			movi @a1, 4096
			invoke store.init
			if r0 ~= 0 then
				t0 = 200
				mem64[stack + frame.errc] = t0
			else
				a0 = sess
				a1 = st
				movi @a2, 4096
				invoke ev.session_init
				if r0 ~= 0 then
					t0 = 200
					mem64[stack + frame.errc] = t0
				end
			end

			// 1. Fresh session has null scene_meta; snapshot before directives -> directives -> verify -> restore -> null again!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = sess
				invoke ev.get_scene_meta
				if r0 ~= 0 then
					t0 = 201
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = sess
				invoke ev.session_snapshot
				if r0 ~= abi0.REGI_OK then
					t0 = 202
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w9b_scene
				addr @a3, s_w9b_scene_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= abi0.REGI_OK then
					t0 = 203
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					a0 = sess
					invoke ev.get_scene_meta
					mem64[stack + frame.meta_p] = r0
					if r0 == 0 then
						t0 = 204
						mem64[stack + frame.errc] = t0
					else
						t0 = mem32[r0 + ev.EvalSceneMeta.has_cam]
						t1 = mem32[r0 + ev.EvalSceneMeta.has_light]
						if t0 ~= 1 then
							t0 = 204
							mem64[stack + frame.errc] = t0
						elseif t1 ~= 1 then
							t0 = 204
							mem64[stack + frame.errc] = t0
						end
					end
				end
			end
			// Verify camera, light, comp, tone, seq.strip, rig.bone, rig.key, rig.constrain fields
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				mp = mem64[stack + frame.meta_p]
				t0 = mem64[mp + ev.EvalSceneMeta.cam_pos + 0]
				movi @t1, 0x4000000000000000            // 2.0
				if t0 ~= t1 then
					t0 = 205
					mem64[stack + frame.errc] = t0
				else
					t0 = mem64[mp + ev.EvalSceneMeta.cam_fov_deg]
					movi @t1, 0x4049000000000000        // 50.0
					if t0 ~= t1 then
						t0 = 205
						mem64[stack + frame.errc] = t0
					else
						t0 = mem64[mp + ev.EvalSceneMeta.light_rgb + 0]
						movi @t1, 0x4024000000000000    // 10.0
						if t0 ~= t1 then
							t0 = 205
							mem64[stack + frame.errc] = t0
						else
							t0 = mem64[mp + ev.EvalSceneMeta.light_radius]
							movi @t1, 0x3FE0000000000000 // 0.5
							if t0 ~= t1 then
								t0 = 205
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				mp = mem64[stack + frame.meta_p]
				t0 = mem32[mp + ev.EvalSceneMeta.comp_op]
				t1 = mem32[mp + ev.EvalSceneMeta.comp_p0]
				if t0 ~= comp.CompOp.EXPOSURE then
					t0 = 206
					mem64[stack + frame.errc] = t0
				elseif t1 ~= 150 then
					t0 = 206
					mem64[stack + frame.errc] = t0
				else
					t0 = mem32[mp + ev.EvalSceneMeta.tone_mode]
					if t0 ~= rc.ToneMode.ACES_2_0 then
						t0 = 206
						mem64[stack + frame.errc] = t0
					end
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				mp = mem64[stack + frame.meta_p]
				t0 = mem32[mp + ev.EvalSceneMeta.strip_count]
				t1 = mem32[mp + ev.EvalSceneMeta.seq_fps]
				if t0 ~= 1 then
					t0 = 207
					mem64[stack + frame.errc] = t0
				elseif t1 ~= 24 then
					t0 = 207
					mem64[stack + frame.errc] = t0
				else
					a0 = mp
					movi @t0, ev.EvalSceneMeta.strips
					a0 += t0
					t0 = mem32[a0 + seq.SeqStrip.channel]
					t1 = mem32[a0 + seq.SeqStrip.start_frame]
					if t0 ~= 2 then
						t0 = 207
						mem64[stack + frame.errc] = t0
					elseif t1 ~= 10 then
						t0 = 207
						mem64[stack + frame.errc] = t0
					else
						t0 = mem32[a0 + seq.SeqStrip.end_frame]
						if t0 ~= 58 then
							t0 = 207
							mem64[stack + frame.errc] = t0
						else
							a0 += seq.SeqStrip.name
							addr @a1, s_w9b_shot01
							a2 = 6
							invoke mem.eq
							if r0 == 0 then
								t0 = 207
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				mp = mem64[stack + frame.meta_p]
				t0 = mem32[mp + ev.EvalSceneMeta.bone_count]
				t1 = mem32[mp + ev.EvalSceneMeta.key_count]
				if t0 ~= 2 then
					t0 = 208
					mem64[stack + frame.errc] = t0
				elseif t1 ~= 2 then
					t0 = 208
					mem64[stack + frame.errc] = t0
				else
					// Bone 1 Z-rotation was clamped from 90 deg to 30 deg: qz = sin(15 deg) ~= 0.258819 (in [0.25, 0.27])
					a0 = mp
					a0 += ev.EvalSceneMeta.bones
					a0 += rig.Bone.SIZE
					a0 = mem64[a0 + rig.Bone.pose_rot + 16]
					movi @a1, 0x3FD0000000000000        // 0.25
					invoke fm.cmp_gt
					if r0 == 0 then
						t0 = 209
						mem64[stack + frame.errc] = t0
					else
						a0 = mp
						a0 += ev.EvalSceneMeta.bones
						a0 += rig.Bone.SIZE
						a0 = mem64[a0 + rig.Bone.pose_rot + 16]
						movi @a1, 0x3FD147AE147AE148    // 0.27
						invoke fm.cmp_lt
						if r0 == 0 then
							t0 = 209
							mem64[stack + frame.errc] = t0
						end
					end
				end
			end

			// 1b. Unknown comp op returns REGI_ERR_UNSUP honestly and leaves meta untouched!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w9b_bad_comp
				addr @a3, s_w9b_bad_comp_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_UNSUP
				if r0 ~= t0 then
					t0 = 210
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 1c. session_restore back to before first directive clears scene_meta to 0!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = sess
				invoke ev.session_restore
				a0 = sess
				invoke ev.get_scene_meta
				if r0 ~= 0 then
					t0 = 211
					mem64[stack + frame.errc] = t0
				end
			end

			// 1d. Existing-meta session_snapshot -> mutate -> session_restore restores exact pre-mutation state!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w9b_rig_base
				addr @a3, s_w9b_rig_base_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 212
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					a0 = sess
					invoke ev.session_snapshot
					a0 = outb
					invoke bb.reset
					a0 = st
					a1 = tx
					movi @a2, store.ANY_BASE
					invoke store.tx_begin
					a0 = sess
					a1 = tx
					addr @a2, s_w9b_rig_mut
					addr @a3, s_w9b_rig_mut_end
					a3 -= a2
					a4 = outb
					invoke ev.run_script
					a0 = st
					a1 = tx
					invoke store.tx_abort
					a0 = sess
					invoke ev.session_restore
					a0 = sess
					invoke ev.get_scene_meta
					if r0 == 0 then
						t0 = 212
						mem64[stack + frame.errc] = t0
					else
						t0 = mem32[r0 + ev.EvalSceneMeta.bone_count]
						t1 = mem32[r0 + ev.EvalSceneMeta.comp_op]
						if t0 ~= 2 then
							t0 = 212
							mem64[stack + frame.errc] = t0
						elseif t1 ~= 0 then
							t0 = 212
							mem64[stack + frame.errc] = t0
						else
							t0 = mem64[r0 + ev.EvalSceneMeta.cam_pos + 0]
							movi @t1, 0x3FF0000000000000 // 1.0
							if t0 ~= t1 then
								t0 = 212
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end

			// 2. rig.pose(10) (evaluating anim.fcurve_eval across keys!) + copy_loc + track_to!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w9b_pose
				addr @a3, s_w9b_pose_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 213
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					a0 := r0
					addr @a1, s_n_w9pose
					a2 = 6
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 213
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @t0, frame.inv
						t1 = mem32[t0 + abi0.MeshInvariants.watertight]
						if t1 ~= 1 then
							t0 = 213
							mem64[stack + frame.errc] = t0
						end
					end
				end
			end

			// 3. stroke_pts open & closed watertight tubes (WT=ok, NM=0, B=0)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w9b_strokes
				addr @a3, s_w9b_strokes_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 214
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					mem64[stack + frame.rev_p] = r0
					a0 := r0
					addr @a1, s_n_w9sopen
					a2 = 7
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 214
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @t0, frame.inv
						t1 = mem32[t0 + abi0.MeshInvariants.watertight]
						a0 = mem32[t0 + abi0.MeshInvariants.nm_edges]
						a1 = mem32[t0 + abi0.MeshInvariants.b_edges]
						if t1 ~= 1 then
							t0 = 214
							mem64[stack + frame.errc] = t0
						elseif a0 ~= 0 then
							t0 = 214
							mem64[stack + frame.errc] = t0
						elseif a1 ~= 0 then
							t0 = 214
							mem64[stack + frame.errc] = t0
						else
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							movi @a1, 0x3FFE666666666666 // 1.9
							invoke fm.cmp_gt
							if r0 == 0 then
								t0 = 214
								mem64[stack + frame.errc] = t0
							end
						end
					end

					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w9scls
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 215
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							t1 = mem32[t0 + abi0.MeshInvariants.watertight]
							a0 = mem32[t0 + abi0.MeshInvariants.nm_edges]
							a1 = mem32[t0 + abi0.MeshInvariants.b_edges]
							if t1 ~= 1 then
								t0 = 215
								mem64[stack + frame.errc] = t0
							elseif a0 ~= 0 then
								t0 = 215
								mem64[stack + frame.errc] = t0
							elseif a1 ~= 0 then
								t0 = 215
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end

			// 4. fluid_sim(16, 4) -> non-empty WT=ok mesh + reject out-of-range dim <8 or >32!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w9b_fluid
				addr @a3, s_w9b_fluid_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 216
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					a0 := r0
					addr @a1, s_n_w9fluid
					a2 = 7
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 216
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						t0 = mem32[mp + abi0.EditMesh.tri_count]
						if t0 == 0 then
							t0 = 216
							mem64[stack + frame.errc] = t0
						else
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							t1 = mem32[t0 + abi0.MeshInvariants.watertight]
							a0 = mem32[t0 + abi0.MeshInvariants.nm_edges]
							a1 = mem32[t0 + abi0.MeshInvariants.b_edges]
							if t1 ~= 1 then
								t0 = 216
								mem64[stack + frame.errc] = t0
							elseif a0 ~= 0 then
								t0 = 216
								mem64[stack + frame.errc] = t0
							elseif a1 ~= 0 then
								t0 = 216
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w9b_bad_fl
				addr @a3, s_w9b_bad_fl_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 217
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 5. All new mesh pipeline ops: cloth_drape, geo_field("z" & "normal"), scatter, draw_fx("wave", "flip", "colorize"), rigid_sim!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w9b_pipes
				addr @a3, s_w9b_pipes_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 218
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					mem64[stack + frame.rev_p] = r0

					// 5a. W9Cloth: vertices deformed cleanly (floor_z = -sph_r = -0.3 pushes z=-0.5 face up -> bbox_min_z > -0.4!)
					a0 := r0
					addr @a1, s_n_w9cloth
					a2 = 7
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 218
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a0 = mp
						addr_stack @a1, frame.inv
						invoke em.compute_invariants
						addr_stack @t0, frame.inv
						a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
						movi @a1, 0xBFD999999999999A    // -0.4
						invoke fm.cmp_gt
						if r0 == 0 then
							t0 = 218
							mem64[stack + frame.errc] = t0
						end
					end

					// 5b. W9FieldZ: geo_field("z", 0.2, 3.0) -> WT=1 and bbox_max_z > 0.25!
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w9fz
						a2 = 8
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 219
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							t1 = mem32[t0 + abi0.MeshInvariants.watertight]
							if t1 ~= 1 then
								t0 = 219
								mem64[stack + frame.errc] = t0
							else
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
								movi @a1, 0x3FD0000000000000 // 0.25
								invoke fm.cmp_gt
								if r0 == 0 then
									t0 = 219
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end

					// 5c. W9FieldN: geo_field("normal", 0.1, 2.0) -> WT=1
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w9fn
						a2 = 8
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 220
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							t1 = mem32[t0 + abi0.MeshInvariants.watertight]
							if t1 ~= 1 then
								t0 = 220
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 5d. W9Scat: box(4,4,0.2) | scatter(W9Pin, 6, 42) -> WT=1, NM=0, B=0, exact 6*12 = 72 tris!
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w9scat
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 221
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							t0 = mem32[mp + abi0.EditMesh.tri_count]
							if t0 ~= 72 then
								t0 = 221
								mem64[stack + frame.errc] = t0
							else
								a0 = mp
								addr_stack @a1, frame.inv
								invoke em.compute_invariants
								addr_stack @t0, frame.inv
								t1 = mem32[t0 + abi0.MeshInvariants.watertight]
								a0 = mem32[t0 + abi0.MeshInvariants.nm_edges]
								a1 = mem32[t0 + abi0.MeshInvariants.b_edges]
								if t1 ~= 1 then
									t0 = 221
									mem64[stack + frame.errc] = t0
								elseif a0 ~= 0 then
									t0 = 221
									mem64[stack + frame.errc] = t0
								elseif a1 ~= 0 then
									t0 = 221
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end

					// 5e. W9Wave: box(1,1,1) | draw_fx("wave", 0.2, 2.0) -> WT=1 and bbox_max_z ~= 0.668 > 0.65!
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w9wave
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 222
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							t1 = mem32[t0 + abi0.MeshInvariants.watertight]
							if t1 ~= 1 then
								t0 = 222
								mem64[stack + frame.errc] = t0
							else
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
								movi @a1, 0x3FE4CCCCCCCCCCCD // 0.65
								invoke fm.cmp_gt
								if r0 == 0 then
									t0 = 222
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end

					// 5f. W9Flip: move(2,0,0) | draw_fx("flip", 0) -> WT=1 and bbox_min_x < -2.0!
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w9flip
						a2 = 6
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 223
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							t1 = mem32[t0 + abi0.MeshInvariants.watertight]
							if t1 ~= 1 then
								t0 = 223
								mem64[stack + frame.errc] = t0
							else
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
								movi @a1, 0xC000000000000000 // -2.0
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 223
									mem64[stack + frame.errc] = t0
								end
							end
						end
					end

					// 5g. W9Col: draw_fx("colorize", 0.5) -> WT=1
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w9col
						a2 = 5
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 224
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							t1 = mem32[t0 + abi0.MeshInvariants.watertight]
							if t1 ~= 1 then
								t0 = 224
								mem64[stack + frame.errc] = t0
							end
						end
					end

					// 5h. W9Rigid: box(1,1,1) | move(0,0,2) | rigid_sim(30, 1.5, 0, 0) -> WT=1, moved +X, fell & bounced!
					t0 = mem64[stack + frame.errc]
					if t0 == 0 then
						a0 = mem64[stack + frame.rev_p]
						addr @a1, s_n_w9rigid
						a2 = 7
						invoke store.find_by_name
						if r0 == 0 then
							t0 = 225
							mem64[stack + frame.errc] = t0
						else
							mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
							a0 = mp
							addr_stack @a1, frame.inv
							invoke em.compute_invariants
							addr_stack @t0, frame.inv
							t1 = mem32[t0 + abi0.MeshInvariants.watertight]
							a0 = mem32[t0 + abi0.MeshInvariants.nm_edges]
							a1 = mem32[t0 + abi0.MeshInvariants.b_edges]
							if t1 ~= 1 then
								t0 = 225
								mem64[stack + frame.errc] = t0
							elseif a0 ~= 0 then
								t0 = 225
								mem64[stack + frame.errc] = t0
							elseif a1 ~= 0 then
								t0 = 225
								mem64[stack + frame.errc] = t0
							else
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
								movi @a1, 0x3FF0000000000000 // > 1.0 (moved +X)
								invoke fm.cmp_gt
								if r0 == 0 then
									t0 = 225
									mem64[stack + frame.errc] = t0
								else
									addr_stack @t0, frame.inv
									a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
									movi @a1, 0x400199999999999A // < 2.2 (fell from 2.5)
									invoke fm.cmp_lt
									if r0 == 0 then
										t0 = 225
										mem64[stack + frame.errc] = t0
									end
								end
							end
						end
					end
				end
			end

			// 6. Unknown draw_fx returns REGI_ERR_UNSUP honestly!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_w9b_bad_fx
				addr @a3, s_w9b_bad_fx_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_UNSUP
				if r0 ~= t0 then
					t0 = 224
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 7a. Review #4B #1: scatter huge count (overflow & >10000) rejected with REGI_ERR_INVAL
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_scat_huge
				addr @a3, s_r4_scat_huge_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 226
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_scat_max
				addr @a3, s_r4_scat_max_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 227
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 7b. Review #4B #2: uv_unwrap() | scatter(...) frees prior owned MeshExtra cleanly (0 leak)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_uv_scat
				addr @a3, s_r4_uv_scat_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= abi0.REGI_OK then
					t0 = 228
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					a0 := r0
					addr @a1, s_n_r4uvscat
					a2 = 8
					invoke store.find_by_name
					if r0 == 0 then
						t0 = 228
						mem64[stack + frame.errc] = t0
					else
						mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
						t0 = mem32[mp + abi0.EditMesh.tri_count]
						t1 = mem32[mp + abi0.EditMesh.flags]
						t1 &= abi0.MESH_FLAG_HAS_EXTRA
						if t0 ~= 48 then
							t0 = 228
							mem64[stack + frame.errc] = t0
						elseif t1 ~= 0 then
							t0 = 228
							mem64[stack + frame.errc] = t0
						end
					end
				end
			end

			// 7c. Review #4B #3: cloth_drape steps=50000 rejected with REGI_ERR_INVAL
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_cloth_max
				addr @a3, s_r4_cloth_max_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 229
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 7d. Review #4B #4: rig.key negative frame & >1000000 rejected with REGI_ERR_INVAL
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_key_neg
				addr @a3, s_r4_key_neg_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 230
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_key_hi
				addr @a3, s_r4_key_hi_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 230
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 7e. Review #4B #5: seq.strip 32-bit end_frame overflow & negative start rejected with REGI_ERR_INVAL
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_seq_ovf
				addr @a3, s_r4_seq_ovf_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 231
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_seq_neg
				addr @a3, s_r4_seq_neg_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 231
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 7f. Review #4B #6: degenerate camera(1,1,1,1,1,1) rejected with REGI_ERR_INVAL
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_cam_deg
				addr @a3, s_r4_cam_deg_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 232
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 7g. Review #4B #9a: limit_rot(45, -45) (min > max) rejected with REGI_ERR_INVAL
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_lim_inv
				addr @a3, s_r4_lim_inv_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 233
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			// 7h. Review #4B #9b: stroke_pts trailing comma rejected with REGI_ERR_PARSE
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_r4_strk_tr
				addr @a3, s_r4_strk_tr_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 234
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			a0 = sess
			invoke ev.session_destroy
			a0 = st
			invoke store.destroy
			r0 = mem64[stack + frame.errc]
		end
		ret
	end

// _cad_mesh_ok(arg0=rev_ptr, arg1=name_ptr, arg2=name_len) -> ret0=1 if WT==1 && NM==0 && B==0 && vol>0
align 4
_cad_mesh_ok:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96]), align 16
			let rev @ abi.s0, np @ abi.s1, nl @ abi.s2, invp @ abi.s3
			rev = a0
			np = a1
			nl = a2
			addr_stack @invp, frame.inv
			a0 = rev
			a1 = np
			a2 = nl
			invoke store.find_by_name
			if r0 == 0 then
				r0 = 0
			else
				a0 = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
				a1 = invp
				invoke em.compute_invariants
				t0 = mem32[invp + abi0.MeshInvariants.watertight]
				t1 = mem32[invp + abi0.MeshInvariants.nm_edges]
				if t0 ~= 1 then
					r0 = 0
				elseif t1 ~= 0 then
					r0 = 0
				else
					t0 = mem32[invp + abi0.MeshInvariants.b_edges]
					if t0 ~= 0 then
						r0 = 0
					else
						a0 = mem64[invp + abi0.MeshInvariants.volume]
						a1 = 0
						invoke fm.cmp_gt
						if r0 == 0 then
							r0 = 0
						else
							r0 = 1
						end
					end
				end
			end
		end
		ret
	end

// _test_cad — CAD primitives (terrain/icosphere/arc_tube), modifiers (solidify/radial/semantic bevel),
//             lerp/ease math fns and photoreal world(...) directive + rollback
align 4
_test_cad:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], rev_p: u64, meta_p: u64, errc: u64), align 16
			let st @ abi.s0, sess @ abi.s1, tx @ abi.s2, outb @ abi.s3
			addr @st, g_store_cad
			addr @sess, g_sess_cad
			addr @tx, g_tx_cad
			addr @outb, g_out_bb
			t0 = 0
			mem64[stack + frame.errc] = t0

			a0 = st
			movi @a1, 4096
			invoke store.init
			if r0 ~= 0 then
				t0 = 240
				mem64[stack + frame.errc] = t0
			else
				a0 = sess
				a1 = st
				movi @a2, 4096
				invoke ev.session_init
				if r0 ~= 0 then
					t0 = 240
					mem64[stack + frame.errc] = t0
				end
			end

			// 1. CAD primitives + modifiers + lerp/ease math in one script
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_cad_script
				addr @a3, s_cad_script_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					a0 = outb
					invoke bb.len
					a2 = r0
					a0 = 1
					addr @a1, g_out_buf
					invoke linux.write_all
					t0 = 241
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					if r1 ~= 0 then
						t0 = 242
						mem64[stack + frame.errc] = t0
					else
						mem64[stack + frame.rev_p] = r0
					end
				end
			end

			// 2. LerpBox == box(12.5, 0.5, 0.15625) from let lerp/ease expressions
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rev_p]
				addr @a1, s_n_lerpbox
				a2 = 7
				invoke store.find_by_name
				if r0 == 0 then
					t0 = 243
					mem64[stack + frame.errc] = t0
				else
					a0 = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
					addr_stack @a1, frame.inv
					invoke em.compute_invariants
					addr_stack @t0, frame.inv
					a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
					a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
					invoke fm.sub
					movi @t0, 0x4029000000000000        // 12.5
					if r0 ~= t0 then
						t0 = 243
						mem64[stack + frame.errc] = t0
					else
						addr_stack @t0, frame.inv
						a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
						a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
						invoke fm.sub
						movi @t0, 0x3FE0000000000000    // 0.5
						if r0 ~= t0 then
							t0 = 243
							mem64[stack + frame.errc] = t0
						else
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
							a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
							invoke fm.sub
							movi @t0, 0x3FC4000000000000    // 0.15625
							if r0 ~= t0 then
								t0 = 243
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rev_p]
				addr @a1, s_n_cadterrain
				a2 = 10
				invoke _cad_mesh_ok
				if r0 == 0 then
					t0 = 244
					mem64[stack + frame.errc] = t0
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rev_p]
				addr @a1, s_n_cadico
				a2 = 6
				invoke _cad_mesh_ok
				if r0 == 0 then
					t0 = 245
					mem64[stack + frame.errc] = t0
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rev_p]
				addr @a1, s_n_cadarc
				a2 = 6
				invoke _cad_mesh_ok
				if r0 == 0 then
					t0 = 246
					mem64[stack + frame.errc] = t0
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rev_p]
				addr @a1, s_n_cadslab
				a2 = 7
				invoke _cad_mesh_ok
				if r0 == 0 then
					t0 = 247
					mem64[stack + frame.errc] = t0
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rev_p]
				addr @a1, s_n_cadrad
				a2 = 6
				invoke _cad_mesh_ok
				if r0 == 0 then
					t0 = 248
					mem64[stack + frame.errc] = t0
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rev_p]
				addr @a1, s_n_cadbev
				a2 = 6
				invoke _cad_mesh_ok
				if r0 == 0 then
					t0 = 249
					mem64[stack + frame.errc] = t0
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rev_p]
				addr @a1, s_n_cadbevvar
				a2 = 9
				invoke _cad_mesh_ok
				if r0 == 0 then
					t0 = 249
					mem64[stack + frame.errc] = t0
				end
			end

			// 3. Photoreal world(...) directive: flags = 32|8|16|4 == 60 at EvalSceneMeta._pad
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_cad_world
				addr @a3, s_cad_world_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				if r0 ~= 0 then
					t0 = 250
					mem64[stack + frame.errc] = t0
					a0 = st
					a1 = tx
					invoke store.tx_abort
				else
					a0 = st
					a1 = tx
					invoke store.tx_commit
					if r1 ~= 0 then
						t0 = 251
						mem64[stack + frame.errc] = t0
					else
						a0 = sess
						invoke ev.get_scene_meta
						mem64[stack + frame.meta_p] = r0
						if r0 == 0 then
							t0 = 252
							mem64[stack + frame.errc] = t0
						else
							t0 = mem64[r0 + ev.EvalSceneMeta._pad]
							if t0 ~= 60 then
								t0 = 253
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end

			// 4. world flags roll back cleanly when a script fails (strict plane)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = sess
				invoke ev.session_snapshot
				if r0 ~= abi0.REGI_OK then
					t0 = 254
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_cad_world_fail
				addr @a3, s_cad_world_fail_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_STRICT
				if r0 ~= t0 then
					t0 = 255
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = sess
				invoke ev.get_scene_meta
				if r0 == 0 then
					t0 = 256
					mem64[stack + frame.errc] = t0
				else
					t0 = mem64[r0 + ev.EvalSceneMeta._pad]
					if t0 ~= 60 then
						t0 = 256
						mem64[stack + frame.errc] = t0
					end
				end
			end

			// 5. Parser & bounds edge-case rejections (missing comma, negative octaves, bad world kw/comma)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_cad_bad_comma
				addr @a3, s_cad_bad_comma_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 257
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_cad_bad_oct
				addr @a3, s_cad_bad_oct_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					t0 = 258
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_cad_bad_world_kw
				addr @a3, s_cad_bad_world_kw_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 259
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				a0 = sess
				a1 = tx
				addr @a2, s_cad_bad_world_comma
				addr @a3, s_cad_bad_world_comma_end
				a3 -= a2
				a4 = outb
				invoke ev.run_script
				t0 = abi0.REGI_ERR_PARSE
				if r0 ~= t0 then
					t0 = 260
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = tx
				invoke store.tx_abort
			end

			a0 = sess
			invoke ev.session_destroy
			a0 = st
			invoke store.destroy
			r0 = mem64[stack + frame.errc]
		end
		ret
	end

emit mem.text
emit smem.text
emit spix.text
emit strings.text
emit algo.text
emit atom.text
emit linux.text
emit vm.text
emit os_fs.text
emit slab.text
emit slab.linux
emit seqlock.text
emit bb.text
emit bb.text_fmt
emit f16.text
emit fb.text
emit m3d.text
emit fmt.text
emit ff.text
emit prs.text
emit prs.text_fp
emit js.text
emit js.text_fp
emit def.text
emit png.text
emit blake3.text
emit crc32c.text
emit fm.text
emit store.text
emit eg.text
emit em.text
emit noise.text
emit cad_ops.text
emit csg_fast.text
emit csg.text
emit bt.text
emit tv.text
emit sdf.text
emit msdf.text
emit tm.text
emit rm.text
emit sc.text
emit uv.text
emit rig.text
emit con.text
emit anim.text
emit phys.text
emit cloth.text
emit fvol.text
emit drw.text
emit seq.text
emit ng.text
emit rc.text
emit comp.text
emit iou.text_f64
emit iou.text_fs
emit iou.text_glb
emit iglb.text
emit imesh.text
emit aglb.text
emit mods.text
emit ev.text
emit model_core.text
emit model_mat.text
emit model_text.text
emit cmod.text

align 0x1000
rx_end:

ro_start:
s_script1:
	byte "units mm; let w = 40mm; _tmp = box(w, 30mm, 15mm); Base = _tmp | mat(clay); Post = cyl(r:10mm, h:20mm) | on(Base) | mat(terracotta); ?observe(); ?lint(); ?clearance(Post, Base)"
s_script1_end:

s_script_fail:
	byte "BadSheet = plane(20mm, 20mm)"
s_script_fail_end:

s_script_surf:
	byte "Sheet = plane(20mm, 20mm) | mesh_intent(surface) | move((0mm, 0mm, -10mm))"
s_script_surf_end:

s_script_relet:
	byte "units m; let x = 1; let x = 5; ReletBox = box(x, 1, 1)"
s_script_relet_end:

s_name_relet:
	byte "ReletBox"

s_script_trunc1:
	byte "A = box(1,1,1) | move("
s_script_trunc1_end:

s_script_trunc2:
	byte "A = load(\"unterminated"
s_script_trunc2_end:

s_script_csg:
	byte "units m; _hole = box(0.4, 0.4, 2); CutBox = box(1, 1, 1) | cut(_hole) | bevel(0.05); ?observe()"
s_script_csg_end:

s_script8:
	byte "units m; ParenBox = box((1 + 2) * 3, 1, 1); SciBox = box(1e-3 * 1000, 2.5E+2 * 1e-2, 1e3mm); DotTorus = sdf.torus(1.0, 0.35); ModMirror = box(1, 1, 1) | move((1, 0, 0)) | mod.mirror(); HexBox = box(1, 1, 1) | mat(\"#FF8800\"); ClayBox = box(1, 1, 1) | mat(clay); AluBox = box(1, 1, 1) | mat(aluminum); SegCyl = cyl(1, 2, seg:12); FillSlab = stroke_fill(1.0, 0.2); DotFill = drawing.fill(1.0, 0.2) | swirl(0.5) | uv_unwrap(); AlignBox = box(1, 1, 1) | move((5, 0, 10)) | align(ParenBox, axis:z)"
s_script8_end:

s_script_bad_sci:
	byte "BadSci = box(10e, 1, 1)"
s_script_bad_sci_end:

s_n_paren:   byte "ParenBox"
s_n_sci:     byte "SciBox"
s_n_torus:   byte "DotTorus"
s_n_mirror:  byte "ModMirror"
s_n_hex:     byte "HexBox"
s_n_clay:    byte "ClayBox"
s_n_alu:     byte "AluBox"
s_n_segcyl:  byte "SegCyl"
s_n_fill:    byte "FillSlab"
s_n_dotfill: byte "DotFill"
s_n_align:   byte "AlignBox"

s_m1c_main:
	byte "units mm; ArrBox = box(10, 10, 10) | array(5, 20); NamedCyl = cyl(h:20mm, r:5mm); units m; let m_a = sqrt(9) + floor(2.7) + ceil(2.1) + round(2.5); let m_b = min(10, max(3, clamp(50, 1, 7))) + abs(-2) + pow(2, 3) + ((-1) % 3); let m_c = sin(pi / 2) + cos(0) + tan(0) + atan2(0, 1); MathBox = box(m_a, m_b, m_c); UnitBox = box(1000000um, 1ft, 100cm); MatSteel = box(1, 1, 1) | mat(steel, metallic:0.9, roughness:0.25); MatRgb = box(1, 1, 1) | mat(color:(0.55, 0.68, 0.85), metallic:0.9, roughness:0.25); MatHexMr = box(1, 1, 1) | mat(\"#ff8800\", metallic:0.8, roughness:0.2); MatGold = box(1, 1, 1) | mat(gold)"
s_m1c_main_end:

s_m1c_bad_kw:
	byte "BadKw = cyl(foo:5mm)"
s_m1c_bad_kw_end:

s_m1c_bad_suf:
	byte "BadSuf = box(10foo, 1, 1)"
s_m1c_bad_suf_end:

s_m1c_rb_setup:
	byte "units m; let keep_v = 7"
s_m1c_rb_setup_end:

s_m1c_rb_fail:
	byte "units mm; let keep_v = 99; let bad_new = 42; BadOpen = plane(10, 10)"
s_m1c_rb_fail_end:

s_m1c_rb_check:
	byte "CheckRb = box(keep_v, 2, 1)"
s_m1c_rb_check_end:

s_m1c_rb_undef:
	byte "CheckUndef = box(bad_new, 1, 1)"
s_m1c_rb_undef_end:

s_m1c_p_mid: byte "=box(1,1,1)|move(("
s_m1c_p_end: byte ",0,0))"
s_m1c_obs:   byte "?observe()"
s_chk_g:     byte " g=0 "
s_chk_size:  byte " size=(1,1,1)"
s_chk_p39:   byte "P39:"
s_m1c_seq:   byte "units m; _t = box(1,1,1); S = _t | move((1,0,0))"
s_m1c_seq_end:

s_n_arr:     byte "ArrBox"
s_n_ncyl:    byte "NamedCyl"
s_n_math:    byte "MathBox"
s_n_unit:    byte "UnitBox"
s_n_msteel:  byte "MatSteel"
s_n_mrgb:    byte "MatRgb"
s_n_mhexmr:  byte "MatHexMr"
s_n_mgold:   byte "MatGold"
s_n_chkrb:   byte "CheckRb"

s_w4b_main:
	byte "units mm; let a = 10mm; let b = a * 2; let c = 10mm / 2; let d = (cos(pi) + 2) * 10mm; let e = abs(min(-5, max(-10, -2))) + floor(3.7) + ceil(1.2) + round(2.5) + sqrt(16); DimBox1 = box(b, c, d); DimBox2 = box(e, sin(90deg), +sin(pi / 2)); _hole = box(6mm, 6mm, 20mm); Plate = box(40mm, 20mm, 10mm) | cut(_hole, at:[(-10mm, 0, 0), (10mm, 0, 0)]); _boss = box(6mm, 6mm, 6mm); BossPlate = box(40mm, 20mm, 10mm) | union(_boss, at:[(-10mm, 0, 5mm), (10mm, 0, 5mm)]); units m; RadRot = box(2, 1, 1) | rot((0, 0, 1.5707963rad)); UvCube = box(2, 2, 2) | uv_unwrap(); SecBox = box(2, 2, 2); DelA = box(1, 1, 1); DelB = box(1, 1, 1); del(DelA); del(\"DelB\"); ?section(SecBox, 0); ?section(Plate, 0); ?features(SecBox)"
s_w4b_main_end:

s_n_dim1:    byte "DimBox1"
s_n_dim2:    byte "DimBox2"
s_n_radrot:  byte "RadRot"
s_n_uvcube:  byte "UvCube"
s_n_plate:   byte "Plate"
s_n_dela:    byte "DelA"
s_n_delb:    byte "DelB"
s_n_v99box:  byte "V99Box"
s_n_snapbox: byte "SnapBox"

s_chk_sec1:      byte "section(SecBox, z=0): loops=1 area=4 perim=8"
s_chk_sec1_end:
s_chk_sec2:      byte "section(Plate, z=0): loops=3 "
s_chk_sec2_end:
s_chk_feat1:     byte "features(SecBox): size=(2,2,2) vol=8 g=0 sym=[1,1,1] "
s_chk_feat1_end:
s_chk_feat2:     byte "faces(+z=4 -z=4 +x=4 -x=4 +y=4 -y=4 oblique=0)"
s_chk_feat2_end:

s_w4b_letv:      byte "let v"
s_w4b_v99_chk:   byte "units m; V99Box = box(v99, 1, 1)"
s_w4b_v99_chk_end:
s_w4b_longvar:   byte "let a_very_long_variable_name_over_31_bytes = 1"
s_w4b_longvar_end:
s_w4b_badbev:    byte "units mm; BadBev = box(10mm, 10mm, 10mm) | bevel(-2mm)"
s_w4b_badbev_end:
s_w4b_delmiss:   byte "del(NoSuchPart)"
s_w4b_delmiss_end:
s_chk_geomerr:   byte "invalid parameter or geometry operation"
s_chk_geomerr_end:

s_w4b_snap_init:  byte "units m; let snap_x = 3"
s_w4b_snap_init_end:
s_w4b_snap_mut:   byte "units mm; let snap_x = 99; let snap_tmp = 5; SnapPart = box(10, 10, 10)"
s_w4b_snap_mut_end:
s_w4b_snap_chk:   byte "SnapBox = box(snap_x, 1, 1)"
s_w4b_snap_chk_end:
s_w4b_snap_undef: byte "SnapUndef = box(snap_tmp, 1, 1)"
s_w4b_snap_undef_end:

s_w5c_main:
	byte "units mm; Flange = box(60mm, 60mm, 8mm) | cut(cyl(8mm, 20mm)) | cut(cyl(3mm, 20mm), at:[(20mm*cos(2*pi*i/6), 20mm*sin(2*pi*i/6), 0) for i in range(6)]); InlineCut = box(30mm, 30mm, 10mm) | cut(box(10mm, 10mm, 20mm) | move((5mm, 0, 0))); PipePart = pipe(r_out:20mm, r_in:12mm, h:40mm, seg:24); GearSolid = gear(12, 2mm, 8mm); GearBored = gear(12, 2mm, 8mm, bore:4mm); VasePart = revolve([(0, -10mm), (12mm, -10mm), (18mm, 0), (10mm, 15mm), (0, 15mm)], seg:24); LBracket = extrude2d([(0, 0), (20mm, 0), (20mm, 10mm), (10mm, 10mm), (10mm, 20mm), (0, 20mm)], 10mm); LoftPart = loft(15mm, 8mm, 25mm, seg:24); def pitch_r(z, m) = z * m / 2; def hole(r) = cyl(r, 20mm); def boss_plate(w, r) = box(w, w, 6mm) | cut(hole(r)); MacroBox = box(pitch_r(10, 4mm), 10mm, 10mm); MacroPlate = boss_plate(40mm, 4mm) | move((0, 0, 5mm)); MacroCut = box(40mm, 20mm, 6mm) | cut(hole(3mm), at:[(-10mm, 0, 0), (10mm, 0, 0)]); SdfBox = sdf.box(20mm, 20mm, 20mm); SdfSph = sdf.sphere(10mm); SdfCyl = sdf.cyl(8mm, 20mm); SdfCone = sdf.cone(10mm, 4mm, 20mm); SdfCap = sdf.capsule(6mm, 16mm); SdfUnion = box(20mm, 20mm, 20mm) | sdf_union(sphere(12mm) | move((10mm, 0, 0)), 3mm); SdfCut = box(20mm, 20mm, 20mm) | sdf_cut(sphere(10mm) | move((8mm, 0, 0)), 2mm); SdfOnion = sphere(12mm) | sdf_onion(2.5mm); MirY = box(10mm, 10mm, 10mm) | move((0, 15mm, 0)) | mirror(axis:y); BendBar = box(4mm, 4mm, 40mm) | subsurf() | bend(45deg); Arr3D = box(4mm, 4mm, 4mm) | array(3, 10mm, 5mm, 2mm); ?features(Flange); ?features(BendBar)"
s_w5c_main_end:

s_w5c_ileak: byte "LeakBox = box(i, 1, 1)"
s_w5c_ileak_end:

s_n_flange:    byte "Flange"
s_n_inlinecut: byte "InlineCut"
s_n_pipe:      byte "PipePart"
s_n_gears:     byte "GearSolid"
s_n_gearb:     byte "GearBored"
s_n_lbrack:    byte "LBracket"
s_n_mbox:      byte "MacroBox"
s_n_mcut:      byte "MacroCut"
s_n_miry:      byte "MirY"
s_n_bend:      byte "BendBar"
s_n_arr3d:     byte "Arr3D"

s_w6a_main:
	byte "units mm; W6Box = box(20mm, 10mm, 6mm); W6Plate = box(30mm, 20mm, 6mm) | cut(cyl(2mm, 20mm) | move((-5mm, 0, 0))) | cut(cyl(2mm, 20mm) | move((5mm, 0, 0))); W6L = box(30mm, 10mm, 10mm) | union(box(10mm, 10mm, 25mm) | move((-10mm, 0, 7.5mm))); W6Uv2 = box(1, 1, 1) | uv_unwrap() | uv_unwrap(); ?section(W6Box, -3mm); ?section(W6Box, 3mm); ?section(W6Box, 10mm); ?section(W6Plate, 3mm); ?features(W6L)"
s_w6a_main_end:

s_w6a_chk_sneg:    byte "section(W6Box, z=-3e-3): loops=1 area="
s_w6a_chk_sneg_end:
s_w6a_chk_spos:    byte "section(W6Box, z=3e-3): loops=1 area="
s_w6a_chk_spos_end:
s_w6a_chk_soob:    byte "section(W6Box, z=0.01): loops=0 area=0 perim=0"
s_w6a_chk_soob_end:
s_w6a_chk_plt:     byte "section(W6Plate, z=3e-3): loops=3 area="
s_w6a_chk_plt_end:
s_w6a_chk_lsym:    byte "sym=[0,1,0] "
s_w6a_chk_lsym_end:
s_n_w6uv2:         byte "W6Uv2"
s_n_w6keep:        byte "W6Keep"
s_n_w6copy:        byte "W6Copied"

s_w6a_bad_at1:     byte "units mm; BadAt1 = box(30mm, 20mm, 6mm) | cut(cyl(2mm, 20mm), at:[(0, 0, 0) (10mm, 0, 0)])"
s_w6a_bad_at1_end:
s_w6a_bad_at2:     byte "units mm; BadAt2 = box(30mm, 20mm, 6mm) | cut(cyl(2mm, 20mm), at:[(0, 0, 0),])"
s_w6a_bad_at2_end:
s_w6a_bad_load:    byte "BadLoad = load(\"x.obj\""
s_w6a_bad_load_end:

s_w6a_u1:          byte "units m; Uncomm1 = box(1, 1, 1)"
s_w6a_u1_end:
s_w6a_keep:        byte "units m; W6Keep = box(2, 3, 4)"
s_w6a_keep_end:
s_w6a_u2:          byte "units m; Uncomm2 = box(1, 1, 1)"
s_w6a_u2_end:
s_w6a_clone_tmp:   byte "units m; W6CloneTmp = W6Keep | move((1, 0, 0))"
s_w6a_clone_tmp_end:
s_w6a_cv_src:      byte "units m; let w6_k = 7; def w6_dbl(x) = x * 2"
s_w6a_cv_src_end:
s_w6a_cv_use:      byte "W6Copied = box(w6_dbl(w6_k), 1, 1)"
s_w6a_cv_use_end:

s_n_w7a_a:         byte "A"
s_n_w7mac:         byte "W7Mac"
s_n_w7dec:         byte "W7Dec"
s_n_w7uvs:         byte "W7UvSrc"
s_n_w7uvc:         byte "W7UvCln"

s_w7a_cut:         byte "units mm; A = sdf.box(20, 20, 10) | sdf_cut(sdf.cyl(4, 20), 1); ?observe()"
s_w7a_cut_end:
s_w7a_onion1:      byte "units mm; A = sdf.sphere(12) | sdf_onion(2); ?observe()"
s_w7a_onion1_end:
s_w7a_onion2:      byte "units mm; A = sphere(12) | sdf_onion(2); ?observe()"
s_w7a_onion2_end:
s_w7a_cut_empty:   byte "units mm; A = sdf.box(10, 10, 10) | sdf_cut(sdf.box(30, 30, 30), 1); ?observe()"
s_w7a_cut_empty_end:

s_w7a_mac_def:     byte "units m; def f(x) = x + 1"
s_w7a_mac_def_end:
s_w7a_mac_fail:    byte "def f(x) = x + 100; W7BadMac = plane(1, 1)"
s_w7a_mac_fail_end:
s_w7a_mac_redef:   byte "def f(x) = x + 200"
s_w7a_mac_redef_end:
s_w7a_mac_use:     byte "units m; W7Mac = box(f(9), 1, 1)"
s_w7a_mac_use_end:

s_w7a_dec_hi:      byte "units mm; W7Dec = sphere(10) | subsurf() | subsurf() | subsurf() | decimate(0.1)"
s_w7a_dec_hi_end:
s_w7a_dec_neg:     byte "units mm; W7BadDec = sphere(10) | decimate(-1)"
s_w7a_dec_neg_end:

s_w7a_uv_src:      byte "units mm; W7UvSrc = box(10, 10, 10) | uv_unwrap(); W7UvCln = W7UvSrc | move((20, 0, 0))"
s_w7a_uv_src_end:
s_w7a_var_a:       byte "units mm; _tmp = W7UvSrc | move((1, 0, 0))"
s_w7a_var_a_end:
s_w7a_var_b:       byte "units mm; W7UvB = W7UvSrc | uv_unwrap()"
s_w7a_var_b_end:
s_w7a_var_c:       byte "units mm; W7UvC = W7UvSrc | move((1, 0, 0)); W7BadC = plane(1, 1)"
s_w7a_var_c_end:
s_w7a_uv_onion:    byte "units mm; W7UvO1 = W7UvSrc | sdf_onion(2); W7UvO2 = box(10, 10, 10) | uv_unwrap() | sdf_onion(2)"
s_w7a_uv_onion_end:

s_w9b_scene:
	byte "units m; camera(2, -5, 3, 0, 0, 1, 50); light(4, -3, 6, 10, 9, 8, 0.5); comp(\"exposure\", 1.5); comp(\"aces2\"); seq.strip(10, 48, 2, \"shot01\"); rig.bone(-1, 0, 0, 0, 0, 0, 1); rig.bone(0, 0, 0, 1, 0, 0, 2); rig.key(1, 0, 0, 0, 0); rig.key(1, 10, 0, 0, 90); rig.constrain(1, \"limit_rot\", -30, 30)"
s_w9b_scene_end:
s_w9b_shot01:      byte "shot01"
s_w9b_bad_comp:    byte "comp(\"unknown_op\", 1)"
s_w9b_bad_comp_end:
s_w9b_rig_base:
	byte "units m; camera(1, 2, 3, 0, 0, 0); rig.bone(-1, 0, 0, 0, 0, 0, 1); rig.bone(0, 0, 0, 1, 0, 0, 2); rig.key(1, 0, 0, 0, 0); rig.key(1, 20, 0, 0, 60)"
s_w9b_rig_base_end:
s_w9b_rig_mut:
	byte "units m; camera(9, 9, 9, 0, 0, 0); comp(\"blur\", 5); rig.bone(1, 0, 0, 2, 0, 0, 3)"
s_w9b_rig_mut_end:
s_w9b_pose:
	byte "units m; rig.constrain(0, \"copy_loc\", 0, 0, 0); rig.constrain(0, \"track_to\", 0, 0, 5); W9Pose = box(0.4, 0.4, 2) | move((0, 0, 1)) | subsurf(1) | rig.pose(10)"
s_w9b_pose_end:
s_w9b_strokes:
	byte "units m; W9SOpen = stroke_pts(0, 0, 0, 0.1, 1, 0, 0.5, 0.1, 2, 0, 0, 0.1); W9SCls = stroke_pts(0, 0, 0, 0.1, 1, 0, 0, 0.1, 1, 1, 0, 0.1, 0, 1, 0, 0.1, closed:1, sides:6)"
s_w9b_strokes_end:
s_w9b_fluid:       byte "units m; W9Fluid = fluid_sim(16, 4)"
s_w9b_fluid_end:
s_w9b_bad_fl:      byte "units m; W9BadFl = fluid_sim(4, 2)"
s_w9b_bad_fl_end:
s_w9b_pipes:
	byte "units m; W9Cloth = box(1, 1, 1) | subsurf(2) | cloth_drape(0.4, 0.3, 2.0, 10); W9FieldZ = box(2, 2, 0.2) | subsurf(2) | geo_field(\"z\", 0.2, 3.0); W9FieldN = box(2, 2, 2) | subsurf(1) | geo_field(\"normal\", 0.1, 2.0); W9Pin = box(0.2, 0.2, 0.2); W9Scat = box(4, 4, 0.2) | scatter(W9Pin, 6, 42); W9Wave = box(1, 1, 1) | draw_fx(\"wave\", 0.2, 2.0); W9Flip = box(1, 1, 1) | move((2, 0, 0)) | draw_fx(\"flip\", 0); W9Col = box(1, 1, 1) | draw_fx(\"colorize\", 0.5); W9Rigid = box(1, 1, 1) | move(0, 0, 2) | rigid_sim(30, 1.5, 0, 0)"
s_w9b_pipes_end:
s_w9b_bad_fx:      byte "units m; W9BadFx = box(1, 1, 1) | draw_fx(\"bogus\", 1)"
s_w9b_bad_fx_end:
s_r4_scat_huge:    byte "units m; _b = box(1, 1, 1); R4ScatHuge = box(1, 1, 1) | scatter(_b, 288230376151711744)"
s_r4_scat_huge_end:
s_r4_scat_max:     byte "units m; _b = box(1, 1, 1); R4ScatMax = box(1, 1, 1) | scatter(_b, 10001)"
s_r4_scat_max_end:
s_r4_uv_scat:      byte "units m; _p = box(0.2, 0.2, 0.2); R4UvScat = box(2, 2, 0.2) | uv_unwrap() | scatter(_p, 4, 7)"
s_r4_uv_scat_end:
s_r4_cloth_max:    byte "units m; R4ClothMax = box(1, 1, 1) | cloth_drape(0.4, 0.3, 0.0, 50000)"
s_r4_cloth_max_end:
s_r4_key_neg:      byte "rig.key(0, -5, 0, 0, 30)"
s_r4_key_neg_end:
s_r4_key_hi:       byte "rig.key(0, 1000001, 0, 0, 30)"
s_r4_key_hi_end:
s_r4_seq_ovf:      byte "seq.strip(2000000000, 2000000000, 1, \"ovf\")"
s_r4_seq_ovf_end:
s_r4_seq_neg:      byte "seq.strip(-5, 10, 1, \"neg\")"
s_r4_seq_neg_end:
s_r4_cam_deg:      byte "camera(1, 1, 1, 1, 1, 1)"
s_r4_cam_deg_end:
s_r4_lim_inv:      byte "rig.constrain(0, \"limit_rot\", 45, -45)"
s_r4_lim_inv_end:
s_r4_strk_tr:      byte "units m; R4StrkTr = stroke_pts(0, 0, 0, 0.1, 1, 0, 0, 0.1,)"
s_r4_strk_tr_end:
s_n_r4uvscat:      byte "R4UvScat"
s_n_w9pose:        byte "W9Pose"
s_n_w9sopen:       byte "W9SOpen"
s_n_w9scls:        byte "W9SCls"
s_n_w9fluid:       byte "W9Fluid"
s_n_w9cloth:       byte "W9Cloth"
s_n_w9fz:          byte "W9FieldZ"
s_n_w9fn:          byte "W9FieldN"
s_n_w9scat:        byte "W9Scat"
s_n_w9wave:        byte "W9Wave"
s_n_w9flip:        byte "W9Flip"
s_n_w9col:         byte "W9Col"
s_n_w9rigid:       byte "W9Rigid"

s_cad_script:
	byte "units m; let lv = lerp(10, 20, 0.25); let e1 = ease(0.5); let e2 = ease(0.25); LerpBox = box(lv, e1, e2); CADTerrain = terrain(4m, 4m, 1m, res:16, seed:7); CADIco = icosphere(0.5m, subdiv:2); CADArc = arc_tube(0.1m, bend:0.5m, deg:90); CADSlab = plane(1m, 1m) | solidify(0.05m); CADRad = box(0.2m, 0.2m, 0.5m) | move((0.5m, 0m, 0m)) | radial(4); CADBev = box(1m, 1m, 1m) | bevel(top, 0.1m); let top = 0.05m; CADBevVar = box(1m, 1m, 1m) | bevel(top)"
s_cad_script_end:
s_cad_world:
	byte "world(sky:1, bloom:1, lens:1, firefly:1)"
s_cad_world_end:
s_cad_world_fail:
	byte "world(sky:0, bloom:0, lens:0, firefly:0); CADBadWorld = plane(1, 1)"
s_cad_world_fail_end:
s_cad_bad_comma:
	byte "BadT = terrain(4m 4m 1m)"
s_cad_bad_comma_end:
s_cad_bad_oct:
	byte "BadO = terrain(4m, 4m, 1m, octaves:-1)"
s_cad_bad_oct_end:
s_cad_bad_world_kw:
	byte "world(bogus:1)"
s_cad_bad_world_kw_end:
s_cad_bad_world_comma:
	byte "world(sky:1,,bloom:1)"
s_cad_bad_world_comma_end:
s_n_lerpbox:       byte "LerpBox"
s_n_cadterrain:    byte "CADTerrain"
s_n_cadico:        byte "CADIco"
s_n_cadarc:        byte "CADArc"
s_n_cadslab:       byte "CADSlab"
s_n_cadrad:        byte "CADRad"
s_n_cadbev:        byte "CADBev"
s_n_cadbevvar:     byte "CADBevVar"

s_pass: byte "PASS: test_eval (Regigigas script units/let/_tmp/pipelines/?observe/?lint/?clearance + strict rollback + P0 relet/truncated + parens/sci/dotted/hex/seg/axis/fill/swirl/uv + M1C dimless/named/math/pbr/rollback/40parts/560evals + W4B dim-units/deg-rad/+fn/100vars/del/seams/at-bool/?section/?features/snapshot + W5C flange-g7/pipe/gear/revolve/extrude2d/loft/def-macros/sdf.*/sdf_union-cut-onion/mirror-y/bend/array3d + W6A section-boundary/L-sym/uv-repeat/strict-parse/committed-restore/copy-vars + W7A bvh-manifold-sdf/macro-redef-rollback/decimate-dyn-cap/borrowed-extra + W9B camera/light/comp/seq.strip/rig.bone-key-constrain-pose/snapshot-rollback/stroke_pts/fluid_sim/cloth_drape/geo_field/scatter/draw_fx/rigid_sim)\n"
s_pass_end:

emit spix.rodata
emit crc32c.rodata
emit def.rodata
emit con.rodata
emit fvol.rodata
emit seq.rodata
emit ev.rodata
emit model_text.rodata
emit cmod.rodata
emit iou.rodata
emit iglb.rodata
emit aglb.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_store:   reserve store.Store, align=64
g_store2:  reserve store.Store, align=64
g_sess:    reserve ev.EvalSession, align=8
g_sess2:   reserve ev.EvalSession, align=8
g_sess_w7: reserve ev.EvalSession, align=8
g_sess_w9: reserve ev.EvalSession, align=8
g_store_cad: reserve store.Store, align=64
g_sess_cad:  reserve ev.EvalSession, align=8
g_tx_cad:    reserve store.StoreTx, align=8
g_tx:      reserve store.StoreTx, align=8
g_out_bb:  reserve bb.ByteBuf, align=8
g_out_buf: reserve u8[8192], align=16
mem_end:
end
