// tests/test_store.asm — Dual-Arch Verification of O(1) CoW Store, Persistent Trie, BLAKE3 Change Hashes,
//                        Savepoint Rollback, Stale-Base CAS Conflict, O(1) Restore & Deferred EBR Reclamation

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/atomic.asm" as atom
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/alloc/slab.asm" as slab
import "std/ds/seqlock.hydro" as seqlock
import "std/crypto/blake3.hydro" as blake3
import "l2_core/store.asm" as store

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 3200
	stack_net 0
end

contract _test_tx_delete
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 3072
	stack_net 0
end

contract _test_savepoint_uaf
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 3072
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rev1: u64, rev2: u64, rev3: u64, slot_before: u64, loop_i: u64, last_rev_id: u64), align 16
			let st @ abi.s0, tx @ abi.s1, ua @ abi.s2, rec @ abi.s3
			addr @st, g_store
			addr @tx, g_tx
			addr @ua, g_ua

			// 1. Init Store
			a0 = st
			a1 = 4096
			invoke store.init
			if r0 ~= 0 then
				r0 = 1
			else
				// Compute distinct BLAKE3-128 category hashes: geo1, mat1, mat2, xform1
				addr @a0, s_geo1
				a1 = 4
				addr @a2, g_h_geo1
				invoke store.hash_128

				addr @a0, s_mat1
				a1 = 4
				addr @a2, g_h_mat1
				invoke store.hash_128

				addr @a0, s_mat2
				a1 = 4
				addr @a2, g_h_mat2
				invoke store.hash_128

				addr @a0, s_xform1
				a1 = 6
				addr @a2, g_h_xform1
				invoke store.hash_128

				// 2. Commit r1 with named record "Pad"
				a0 = st
				a1 = tx
				a2 = 0
				invoke store.tx_begin
				if r0 ~= 0 then
					r0 = 2
				else
					a0 = ua
					a1 = store.UpsertArgs.SIZE
					invoke mem.zero
					addr @t0, s_pad
					mem64[ua + store.UpsertArgs.name_ptr] = t0
					t0 = 3
					mem64[ua + store.UpsertArgs.name_len] = t0
					t0 = 0x1111
					mem64[ua + store.UpsertArgs.payload_ptr] = t0
					addr @t0, g_h_geo1
					mem64[ua + store.UpsertArgs.geo_hash] = t0
					addr @t0, g_h_mat1
					mem64[ua + store.UpsertArgs.mat_hash] = t0
					addr @t0, g_h_xform1
					mem64[ua + store.UpsertArgs.xform_hash] = t0
					t0 = abi0.Kind.MESH
					mem32[ua + store.UpsertArgs.kind] = t0:32
					t0 = abi0.MeshIntent.SOLID
					mem16[ua + store.UpsertArgs.mesh_intent] = t0
					t0 = abi0.DIRTY_GEO | abi0.DIRTY_MAT | abi0.DIRTY_XFORM
					mem16[ua + store.UpsertArgs.dirty_mask] = t0

					a0 = st
					a1 = tx
					a2 = ua
					invoke store.tx_upsert
					if r1 ~= 0 then
						r0 = 3
					else
						a0 = st
						a1 = tx
						invoke store.tx_commit
						if r1 ~= 0 then
							r0 = 4
						else
							mem64[stack + frame.rev1] = r0
							t0 = mem64[r0 + abi0.Revision.revision_id]
							if t0 ~= 1 then
								r0 = 5
							else
								// 3. Commit r2 with material-only update to "Pad" + savepoint/rollback test!
								a0 = st
								a1 = tx
								a2 = 1
								invoke store.tx_begin
								if r0 ~= 0 then
									r0 = 6
								else
									// Take savepoint BEFORE adding "Temp", then upsert "Temp", then roll back!
									a0 = tx
									addr @a1, g_sp
									invoke store.tx_savepoint

									addr @t0, s_temp
									mem64[ua + store.UpsertArgs.name_ptr] = t0
									t0 = 4
									mem64[ua + store.UpsertArgs.name_len] = t0
									a0 = st
									a1 = tx
									a2 = ua
									invoke store.tx_upsert

									a0 = st
									a1 = tx
									addr @a2, g_sp
									invoke store.tx_rollback

									// Now do material-only update on "Pad" (geo_hash=0 & xform_hash=0 -> inherit!)
									a0 = ua
									a1 = store.UpsertArgs.SIZE
									invoke mem.zero
									addr @t0, s_pad
									mem64[ua + store.UpsertArgs.name_ptr] = t0
									t0 = 3
									mem64[ua + store.UpsertArgs.name_len] = t0
									t0 = 0x1111
									mem64[ua + store.UpsertArgs.payload_ptr] = t0
									addr @t0, g_h_mat2
									mem64[ua + store.UpsertArgs.mat_hash] = t0
									t0 = abi0.Kind.MESH
									mem32[ua + store.UpsertArgs.kind] = t0:32
									t0 = abi0.MeshIntent.SOLID
									mem16[ua + store.UpsertArgs.mesh_intent] = t0
									t0 = abi0.DIRTY_MAT
									mem16[ua + store.UpsertArgs.dirty_mask] = t0

									a0 = st
									a1 = tx
									a2 = ua
									invoke store.tx_upsert
									if r1 ~= 0 then
										r0 = 7
									else
										a0 = st
										a1 = tx
										invoke store.tx_commit
										if r1 ~= 0 then
											r0 = 8
										else
											mem64[stack + frame.rev2] = r0

											// Verify "Temp" was rolled back (not present in r2)
											a0 := r0
											addr @a1, s_temp
											a2 = 4
											invoke store.find_by_name
											if r0 ~= 0 then
												r0 = 9
											else
												// Verify "Pad" in r2 has unchanged geo_hash & changed mat_hash!
												a0 = mem64[stack + frame.rev2]
												addr @a1, s_pad
												a2 = 3
												invoke store.find_by_name
												if r0 == 0 then
													r0 = 10
												else
													rec = r0
													a0 = rec
													a0 += store.RecordChunk.rec + abi0.Record.geo_hash
													addr @a1, g_h_geo1
													a2 = 16
													invoke mem.eq
													if r0 == 0 then
														r0 = 11
													else
														a0 = rec
														a0 += store.RecordChunk.rec + abi0.Record.mat_hash
														addr @a1, g_h_mat2
														a2 = 16
														invoke mem.eq
														if r0 == 0 then
															r0 = 12
														else
															// Verify r1.scene_hash != r2.scene_hash
															a0 = mem64[stack + frame.rev1]
															a0 += abi0.Revision.scene_hash
															a1 = mem64[stack + frame.rev2]
															a1 += abi0.Revision.scene_hash
															a2 = 32
															invoke mem.eq
															if r0 ~= 0 then
																r0 = 13
															else
																// 4. Stale-base CAS rejection: begin with base=0 when head is r2 -> REGI_ERR_CONFLICT (-5)
																a0 = st
																a1 = tx
																a2 = 0
																invoke store.tx_begin
																t0 = abi0.REGI_ERR_CONFLICT
																if r0 ~= t0 then
																	r0 = 14
																else
																	// 5. O(1) Restore r1 -> creates r3 sharing r1's root_trie_ptr & scene_hash!
																	a0 = st
																	a1 = 1
																	invoke store.restore_revision
																	if r1 ~= 0 then
																		r0 = 15
																	else
																		mem64[stack + frame.rev3] = r0
																		t0 = mem64[r0 + abi0.Revision.revision_id]
																		if t0 ~= 3 then
																			r0 = 16
																		else
																			t0 = mem64[r0 + abi0.Revision.root_trie_ptr]
																			a1 = mem64[stack + frame.rev1]
																			t1 = mem64[a1 + abi0.Revision.root_trie_ptr]
																			if t0 ~= t1 then
																				r0 = 17
																			else
																				// Verify r3.scene_hash == r1.scene_hash
																				a0 = mem64[stack + frame.rev3]
																				a0 += abi0.Revision.scene_hash
																				a1 = mem64[stack + frame.rev1]
																				a1 += abi0.Revision.scene_hash
																				a2 = 32
																				invoke mem.eq
																				if r0 == 0 then
																					r0 = 18
																				else
																					// 6. Drain deferred EBR reclamation queue (rolled-back Temp nodes freed!)
																					a0 = st
																					a1 = mem64[st + store.Store.reclaim_epoch]
																					invoke store.reclaim_drain
																					if r0 == 0 then
																						r0 = 19
																					else
																						// 7. Regression: aborted tx must NOT leak Store.next_slot
																						t0 = mem32[st + store.Store.next_slot]
																						mem64[stack + frame.slot_before] = t0
																						a0 = st
																						a1 = tx
																						movi @a2, store.ANY_BASE
																						invoke store.tx_begin
																						if r0 ~= 0 then
																							r0 = 20
																						else
																							a0 = ua
																							a1 = store.UpsertArgs.SIZE
																							invoke mem.zero
																							addr @t0, s_temp
																							mem64[ua + store.UpsertArgs.name_ptr] = t0
																							t0 = 4
																							mem64[ua + store.UpsertArgs.name_len] = t0
																							t0 = abi0.Kind.MESH
																							mem32[ua + store.UpsertArgs.kind] = t0:32
																							a0 = st
																							a1 = tx
																							a2 = ua
																							invoke store.tx_upsert
																							a0 = st
																							a1 = tx
																							invoke store.tx_abort
																							t0 = mem32[st + store.Store.next_slot]
																							t1 = mem64[stack + frame.slot_before]
																							if t0 ~= t1 then
																								r0 = 21
																							else
																								// 8. Regression: >260 commits succeed via ring eviction + EBR drain without OOM
																								a0 = ua
																								a1 = store.UpsertArgs.SIZE
																								invoke mem.zero
																								addr @t0, s_pad
																								mem64[ua + store.UpsertArgs.name_ptr] = t0
																								t0 = 3
																								mem64[ua + store.UpsertArgs.name_len] = t0
																								t0 = 0x2222
																								mem64[ua + store.UpsertArgs.payload_ptr] = t0
																								t0 = abi0.Kind.MESH
																								mem32[ua + store.UpsertArgs.kind] = t0:32

																								t0 = 0
																								mem64[stack + frame.loop_i] = t0
																								r0 = 0
																								while t0 <u 270 do
																									a0 = st
																									a1 = tx
																									movi @a2, store.ANY_BASE
																									invoke store.tx_begin
																									if r0 ~= 0 then
																										r0 = 22
																										t0 = 270
																										mem64[stack + frame.loop_i] = t0
																									else
																										a0 = st
																										a1 = tx
																										a2 = ua
																										invoke store.tx_upsert
																										if r1 ~= 0 then
																											r0 = 23
																											t0 = 270
																											mem64[stack + frame.loop_i] = t0
																										else
																											a0 = st
																											a1 = tx
																											invoke store.tx_commit
																											if r1 ~= 0 then
																												r0 = 24
																												t0 = 270
																												mem64[stack + frame.loop_i] = t0
																											else
																												t1 = mem64[r0 + abi0.Revision.revision_id]
																												mem64[stack + frame.last_rev_id] = t1
																												t0 = mem64[stack + frame.loop_i]
																												t0 += 1
																												mem64[stack + frame.loop_i] = t0
																												r0 = 0
																											end
																										end
																									end
																								end

																								if r0 == 0 then
																									// Verify rev0 was evicted and last_rev_id is still lookup-able
																									a0 = st
																									a1 = 0
																									invoke store.revision_by_id
																									if r0 ~= 0 then
																										r0 = 25
																									else
																										a0 = st
																										a1 = mem64[stack + frame.last_rev_id]
																										invoke store.revision_by_id
																										if r0 == 0 then
																											r0 = 26
																										else
																											// 9. tx_delete: CoW immutability, NOTFOUND, savepoint rollback, empty-leaf delete
																											a0 = st
																											a1 = tx
																											a2 = ua
																											invoke _test_tx_delete
																											if r0 == 0 then
																												a0 = st
																												invoke store.destroy
																												// 10. Regression: fresh store savepoint -> upsert -> rollback -> commit + 8 commits (EBR drain) -> zero UAF/SIGSEGV!
																												a0 = st
																												a1 = 4096
																												invoke store.init
																												if r0 ~= 0 then
																													r0 = 59
																												else
																													a0 = st
																													a1 = tx
																													a2 = ua
																													invoke _test_savepoint_uaf
																													if r0 == 0 then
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
					end
				end
			end
		end
		ret
	end

// _test_tx_delete(arg0=*Store, arg1=*StoreTx, arg2=*UpsertArgs) -> ret0=0 on pass, 30..49 on fail
align 4
_test_tx_delete:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rev_pre: u64, rev_rb: u64, rev_del: u64, hdl_a: u64, hdl_b: u64, hdl_pad: u64, pre_cnt: u64), align 16
			let st @ abi.s0, tx @ abi.s1, ua @ abi.s2, err @ abi.s3
			st = a0
			tx = a1
			ua = a2
			err = 0

			// 9a. Begin tx and upsert "DelA" and "KeepB", commit -> rev_pre
			a0 = st
			a1 = tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin
			if r0 ~= 0 then
				err = 30
			end

			if err == 0 then
				a0 = ua
				a1 = store.UpsertArgs.SIZE
				invoke mem.zero
				addr @t0, s_dela
				mem64[ua + store.UpsertArgs.name_ptr] = t0
				t0 = 4
				mem64[ua + store.UpsertArgs.name_len] = t0
				t0 = 0x3333
				mem64[ua + store.UpsertArgs.payload_ptr] = t0
				t0 = abi0.Kind.MESH
				mem32[ua + store.UpsertArgs.kind] = t0:32
				a0 = st
				a1 = tx
				a2 = ua
				invoke store.tx_upsert
				if r1 ~= 0 then
					err = 31
				else
					t0 = mem64[r0 + store.RecordChunk.rec + abi0.Record.handle]
					mem64[stack + frame.hdl_a] = t0
				end
			end

			if err == 0 then
				addr @t0, s_keepb
				mem64[ua + store.UpsertArgs.name_ptr] = t0
				t0 = 5
				mem64[ua + store.UpsertArgs.name_len] = t0
				t0 = 0x4444
				mem64[ua + store.UpsertArgs.payload_ptr] = t0
				a0 = st
				a1 = tx
				a2 = ua
				invoke store.tx_upsert
				if r1 ~= 0 then
					err = 32
				else
					t0 = mem64[r0 + store.RecordChunk.rec + abi0.Record.handle]
					mem64[stack + frame.hdl_b] = t0
				end
			end

			if err == 0 then
				a0 = st
				a1 = tx
				invoke store.tx_commit
				if r1 ~= 0 then
					err = 33
				else
					mem64[stack + frame.rev_pre] = r0
					t0 = mem32[r0 + abi0.Revision.record_count]
					mem64[stack + frame.pre_cnt] = t0
				end
			end

			// Capture "Pad" handle from rev_pre as well
			if err == 0 then
				a0 = mem64[stack + frame.rev_pre]
				addr @a1, s_pad
				a2 = 3
				invoke store.find_by_name
				if r0 == 0 then
					err = 34
				else
					t0 = mem64[r0 + store.RecordChunk.rec + abi0.Record.handle]
					mem64[stack + frame.hdl_pad] = t0
				end
			end

			// 9b. Savepoint + tx_delete + double-delete NOTFOUND + rollback restores deleted record!
			if err == 0 then
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				if r0 ~= 0 then
					err = 35
				end
			end

			if err == 0 then
				a0 = tx
				addr @a1, g_sp
				invoke store.tx_savepoint

				a0 = tx
				a1 = mem64[stack + frame.hdl_a]
				invoke store.tx_delete
				if r0 ~= 0 then
					err = 36
				end
			end

			if err == 0 then
				// Verify tx is marked dirty and record_count decremented
				t0 = mem32[tx + store.StoreTx.dirty]
				t1 = mem32[tx + store.StoreTx.record_count]
				a0 = mem64[stack + frame.pre_cnt]
				a0 -= 1
				if t0 == 0 then
					err = 37
				elseif t1 ~= a0 then
					err = 38
				end
			end

			if err == 0 then
				// Second delete of already-deleted handle -> REGI_ERR_NOTFOUND
				a0 = tx
				a1 = mem64[stack + frame.hdl_a]
				invoke store.tx_delete
				t0 = store.REGI_ERR_NOTFOUND
				if r0 ~= t0 then
					err = 39
				end
			end

			if err == 0 then
				// Out-of-range handle -> REGI_ERR_NOTFOUND
				a0 = tx
				movi @a1, 0x0001000000009999
				invoke store.tx_delete
				t0 = store.REGI_ERR_NOTFOUND
				if r0 ~= t0 then
					err = 40
				end
			end

			if err == 0 then
				// Rollback restores "DelA" and record_count!
				a0 = st
				a1 = tx
				addr @a2, g_sp
				invoke store.tx_rollback

				t0 = mem32[tx + store.StoreTx.record_count]
				t1 = mem64[stack + frame.pre_cnt]
				if t0 ~= t1 then
					err = 41
				end
			end

			if err == 0 then
				a0 = st
				a1 = tx
				invoke store.tx_commit
				if r1 ~= 0 then
					err = 42
				else
					mem64[stack + frame.rev_rb] = r0
					a0 := r0
					addr @a1, s_dela
					a2 = 4
					invoke store.find_by_name
					if r0 == 0 then
						err = 43
					end
				end
			end

			// 9c. Delete "DelA" and commit -> absent in rev_del, KeepB still present, rev_pre STILL has "DelA" (CoW!)
			if err == 0 then
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				if r0 ~= 0 then
					err = 44
				else
					a0 = tx
					a1 = mem64[stack + frame.hdl_a]
					invoke store.tx_delete
					if r0 ~= 0 then
						err = 45
					else
						a0 = st
						a1 = tx
						invoke store.tx_commit
						if r1 ~= 0 then
							err = 46
						else
							mem64[stack + frame.rev_del] = r0
						end
					end
				end
			end

			if err == 0 then
				// Absent in rev_del
				a0 = mem64[stack + frame.rev_del]
				addr @a1, s_dela
				a2 = 4
				invoke store.find_by_name
				if r0 ~= 0 then
					err = 47
				end
			end

			if err == 0 then
				// KeepB still present in rev_del
				a0 = mem64[stack + frame.rev_del]
				addr @a1, s_keepb
				a2 = 5
				invoke store.find_by_name
				if r0 == 0 then
					err = 48
				end
			end

			if err == 0 then
				// CoW immutability: prior rev_pre STILL has "DelA"!
				a0 = mem64[stack + frame.rev_pre]
				addr @a1, s_dela
				a2 = 4
				invoke store.find_by_name
				if r0 == 0 then
					err = 49
				end
			end

			// 9d. Delete all remaining records ("KeepB", "Pad") -> empty leaf & record_count == 0, rev_pre still intact
			if err == 0 then
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				if r0 ~= 0 then
					err = 50
				else
					a0 = tx
					a1 = mem64[stack + frame.hdl_b]
					invoke store.tx_delete
					if r0 ~= 0 then
						err = 51
					else
						a0 = tx
						a1 = mem64[stack + frame.hdl_pad]
						invoke store.tx_delete
						if r0 ~= 0 then
							err = 52
						else
							a0 = st
							a1 = tx
							invoke store.tx_commit
							if r1 ~= 0 then
								err = 53
							else
								t0 = mem32[r0 + abi0.Revision.record_count]
								if t0 ~= 0 then
									err = 54
								else
									// rev_pre still has "DelA" & "KeepB"
									a0 = mem64[stack + frame.rev_pre]
									addr @a1, s_keepb
									a2 = 5
									invoke store.find_by_name
									if r0 == 0 then
										err = 55
									end
								end
							end
						end
					end
				end
			end

			r0 = err
		end
		ret
	end

// _test_savepoint_uaf(arg0=*Store, arg1=*StoreTx, arg2=*UpsertArgs) -> ret0=0 on pass, 60..79 on fail
align 4
_test_savepoint_uaf:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rev_svp: u64, i: u64), align 16
			let st @ abi.s0, tx @ abi.s1, ua @ abi.s2, err @ abi.s3
			st = a0
			tx = a1
			ua = a2
			err = 0

			// 10a. tx_begin -> tx_upsert(SvpA) -> tx_savepoint -> tx_upsert(SvpB) -> tx_rollback -> tx_commit (rev_svp)
			a0 = st
			a1 = tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin
			if r0 ~= 0 then
				err = 60
			end

			if err == 0 then
				a0 = ua
				a1 = store.UpsertArgs.SIZE
				invoke mem.zero
				addr @t0, s_svpa
				mem64[ua + store.UpsertArgs.name_ptr] = t0
				t0 = 4
				mem64[ua + store.UpsertArgs.name_len] = t0
				t0 = 0xAAAA
				mem64[ua + store.UpsertArgs.payload_ptr] = t0
				t0 = abi0.Kind.MESH
				mem32[ua + store.UpsertArgs.kind] = t0:32
				a0 = st
				a1 = tx
				a2 = ua
				invoke store.tx_upsert
				if r1 ~= 0 then
					err = 61
				end
			end

			if err == 0 then
				a0 = tx
				addr @a1, g_sp
				invoke store.tx_savepoint

				addr @t0, s_svpb
				mem64[ua + store.UpsertArgs.name_ptr] = t0
				t0 = 4
				mem64[ua + store.UpsertArgs.name_len] = t0
				t0 = 0xBBBB
				mem64[ua + store.UpsertArgs.payload_ptr] = t0
				a0 = st
				a1 = tx
				a2 = ua
				invoke store.tx_upsert
				if r1 ~= 0 then
					err = 62
				end
			end

			if err == 0 then
				a0 = st
				a1 = tx
				addr @a2, g_sp
				invoke store.tx_rollback

				a0 = st
				a1 = tx
				invoke store.tx_commit
				if r1 ~= 0 then
					err = 63
				else
					mem64[stack + frame.rev_svp] = r0
				end
			end

			// 10b. Perform 8 more commits + EBR drain to force reclamation/reuse of any prematurely retired chunks
			if err == 0 then
				t0 = 0
				mem64[stack + frame.i] = t0
				while t0 <u 8 do
					a0 = st
					a1 = tx
					movi @a2, store.ANY_BASE
					invoke store.tx_begin
					if r0 ~= 0 then
						err = 64
						break
					end
					a0 = ua
					a1 = store.UpsertArgs.SIZE
					invoke mem.zero
					addr @t0, s_svpc
					mem64[ua + store.UpsertArgs.name_ptr] = t0
					t0 = 4
					mem64[ua + store.UpsertArgs.name_len] = t0
					t0 = 0xCCCC
					t1 = mem64[stack + frame.i]
					t0 += t1
					mem64[ua + store.UpsertArgs.payload_ptr] = t0
					t0 = abi0.Kind.MESH
					mem32[ua + store.UpsertArgs.kind] = t0:32
					a0 = st
					a1 = tx
					a2 = ua
					invoke store.tx_upsert
					if r1 ~= 0 then
						err = 65
						break
					end
					a0 = st
					a1 = tx
					invoke store.tx_commit
					if r1 ~= 0 then
						err = 66
						break
					end
					a0 = st
					a1 = mem64[st + store.Store.reclaim_epoch]
					invoke store.reclaim_drain
					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end
			end

			// 10c. Verify rev_svp STILL cleanly contains SvpA (payload 0xAAAA), NOT SvpB, NOT SvpC!
			if err == 0 then
				a0 = mem64[stack + frame.rev_svp]
				addr @a1, s_svpa
				a2 = 4
				invoke store.find_by_name
				if r0 == 0 then
					err = 67
				else
					t0 = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
					t1 = 0xAAAA
					if t0 ~= t1 then
						err = 68
					end
				end
			end

			if err == 0 then
				a0 = mem64[stack + frame.rev_svp]
				addr @a1, s_svpb
				a2 = 4
				invoke store.find_by_name
				if r0 ~= 0 then
					err = 69
				end
			end

			if err == 0 then
				a0 = mem64[stack + frame.rev_svp]
				addr @a1, s_svpc
				a2 = 4
				invoke store.find_by_name
				if r0 ~= 0 then
					err = 70
				end
			end

			// 10d. Verify tx_savepoint -> tx_upsert -> tx_savepoint_drop -> tx_commit has clean refcounts (zero leaks)
			if err == 0 then
				a0 = st
				a1 = tx
				movi @a2, store.ANY_BASE
				invoke store.tx_begin
				if r0 ~= 0 then
					err = 71
				end
			end

			if err == 0 then
				a0 = tx
				addr @a1, g_sp
				invoke store.tx_savepoint

				// Savepoint retained root: refcount must be >= 2 while savepoint is live!
				addr @a0, g_sp
				a0 = mem64[a0 + store.StoreSavepoint.work_root_trie]
				if a0 == 0 then
					err = 72
				else
					t0 = mem32[a0 + abi0.Chunk.refcount]
					if t0 <u 2 then
						err = 73
					end
				end
			end

			if err == 0 then
				a0 = ua
				a1 = store.UpsertArgs.SIZE
				invoke mem.zero
				addr @t0, s_svpd
				mem64[ua + store.UpsertArgs.name_ptr] = t0
				t0 = 4
				mem64[ua + store.UpsertArgs.name_len] = t0
				t0 = 0xDDDD
				mem64[ua + store.UpsertArgs.payload_ptr] = t0
				t0 = abi0.Kind.MESH
				mem32[ua + store.UpsertArgs.kind] = t0:32
				a0 = st
				a1 = tx
				a2 = ua
				invoke store.tx_upsert
				if r1 ~= 0 then
					err = 74
				end
			end

			if err == 0 then
				// Savepoint's retained root refcount dropped by 1 when tx_upsert swapped work_root_trie; drop it now!
				a0 = st
				addr @a1, g_sp
				invoke store.tx_savepoint_drop

				addr @a0, g_sp
				t0 = mem64[a0 + store.StoreSavepoint.work_root_trie]
				if t0 ~= 0 then
					err = 75
				end
			end

			if err == 0 then
				a0 = st
				a1 = tx
				invoke store.tx_commit
				if r1 ~= 0 then
					err = 76
				else
					// Committed root refcount must be exactly 1 (no leaked savepoint ref!)
					t0 = mem64[r0 + abi0.Revision.root_trie_ptr]
					t1 = mem32[t0 + abi0.Chunk.refcount]
					if t1 ~= 1 then
						err = 77
					else
						a0 := r0
						addr @a1, s_svpd
						a2 = 4
						invoke store.find_by_name
						if r0 == 0 then
							err = 78
						end
					end
				end
			end

			r0 = err
		end
		ret
	end

emit mem.text
emit atom.text
emit linux.text
emit vm.text
emit slab.text
emit slab.linux
emit seqlock.text
emit blake3.text
emit store.text

align 0x1000
rx_end:

ro_start:
s_pad:    byte "Pad"
s_temp:   byte "Temp"
s_dela:   byte "DelA"
s_keepb:  byte "KeepB"
s_svpa:   byte "SvpA"
s_svpb:   byte "SvpB"
s_svpc:   byte "SvpC"
s_svpd:   byte "SvpD"
s_geo1:   byte "geo1"
s_mat1:   byte "mat1"
s_mat2:   byte "mat2"
s_xform1: byte "xform1"
s_pass:   byte "PASS: test_store (CoW trie, BLAKE3-128/256 hashes, savepoint/rollback, stale-base CAS, O(1) restore, EBR drain)\n"
s_pass_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_store:    reserve store.Store, align=64
g_tx:       reserve store.StoreTx, align=8
g_sp:       reserve store.StoreSavepoint, align=8
g_ua:       reserve store.UpsertArgs, align=8
g_h_geo1:   reserve u8[16], align=8
g_h_mat1:   reserve u8[16], align=8
g_h_mat2:   reserve u8[16], align=8
g_h_xform1: reserve u8[16], align=8
mem_end:
end
