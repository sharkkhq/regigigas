// tests/test_wal_hardening.asm — Dual-Arch Verification of Crash-Safe .regigigas/intent.wal Recovery
//                                (Torn Tail Truncation + Incomplete Intent Detection) & Streaming Zlib Bomb Guard

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/abi/linux.asm" as sys
import "std/mem.hydro" as mem
import "std/os/linux.asm" as linux
import "std/os/fs.asm" as os_fs
import "std/os/vm.asm" as vm
import "std/hash/crc32c.hydro" as crc32c
import "std/storage/wal.asm" as wal
import "std/compress/deflate.hydro" as def
import "l7_runtime/wal_intent.asm" as wiw

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 2048
	stack_net 0
end

contract test_symlinkat
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.syscall_clobbers, flags
	stack_max 0
	stack_net 0
end

contract test_publish_atomic
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 1536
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

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(rfd: i64, zlen: u64), align 16
			let iw @ abi.s0, fd_l @ abi.s1, blen @ abi.s2
			addr @iw, g_iw

			// 1. Setup clean test dir /tmp/opencode/wal_test and chdir into it
			a0 = sys.AT_FDCWD
			addr @a1, s_wal_dir
			a2 = 493
			invoke os_fs.mkdirat
			addr @a0, s_wal_dir
			invoke os_fs.chdir
			if r0 <s 0 then
				r0 = 1
			else
				// Remove old intent.wal if any
				a0 = sys.AT_FDCWD
				addr @a1, s_wal_rel
				a2 = 0
				invoke os_fs.unlinkat

				a0 = sys.AT_FDCWD
				addr @a1, s_dot
				movi @a2, sys.O_RDONLY | sys.O_DIRECTORY | sys.O_CLOEXEC
				a3 = 0
				invoke linux.openat
				mem64[stack + frame.rfd] = r0

				// Open fresh WAL and write PREPARED(r1)->COMMITTED(r1)->APPLIED(r1) + incomplete PREPARED(r2)
				a1 = r0
				a0 = iw
				invoke wiw.open
				if r0 ~= 0 then
					r0 = 2
				else
					a0 = iw
					a1 = wiw.WalPhase.PREPARED
					a2 = 1
					addr @a3, s_art1
					a4 = 8
					invoke wiw.log

					a0 = iw
					a1 = wiw.WalPhase.COMMITTED
					a2 = 1
					addr @a3, s_art1
					a4 = 8
					invoke wiw.log

					a0 = iw
					a1 = wiw.WalPhase.APPLIED
					a2 = 1
					addr @a3, s_art1
					a4 = 8
					invoke wiw.log

					// Duplicate APPLIED(r1) MUST NOT cancel out incomplete PREPARED(r2)!
					a0 = iw
					a1 = wiw.WalPhase.APPLIED
					a2 = 1
					addr @a3, s_art1
					a4 = 8
					invoke wiw.log

					a0 = iw
					a1 = wiw.WalPhase.PREPARED
					a2 = 2
					addr @a3, s_art2
					a4 = 8
					invoke wiw.log

					// Simulate unclean crash: append 9 torn garbage bytes to .regigigas/intent.wal!
					t0 = mem64[iw + wal.Wal.write_off]
					a0 = mem64[iw + wal.Wal.fd]
					addr @a1, s_torn
					a2 = 9
					a3 = t0
					invoke os_fs.pwrite

					a0 = iw
					invoke wiw.close

					// 2. Re-open & recover! Must truncate torn tail, recover 4 valid recs, detect 1 incomplete PREPARED(r2)!
					a0 = iw
					a1 = mem64[stack + frame.rfd]
					invoke wiw.open
					if r0 ~= 0 then
						r0 = 3
					else
						t0 = mem64[iw + wiw.IntentWal.truncated_tail]
						if t0 ~= 1 then
							r0 = 4
						else
							t0 = mem64[iw + wiw.IntentWal.recovered_recs]
							if t0 ~= 5 then
								r0 = 5
							else
								t0 = mem64[iw + wiw.IntentWal.last_applied]
								if t0 ~= 1 then
									r0 = 6
								else
									t0 = mem64[iw + wiw.IntentWal.last_prepared]
									if t0 ~= 2 then
										r0 = 7
									else
										t0 = mem32[iw + wiw.IntentWal.incomplete_count]
										if t0 ~= 1 then
											r0 = 8
										else
											a0 = iw
											invoke wiw.close
											a0 = mem64[stack + frame.rfd]
											invoke linux.close

											// 3. Test Streaming Zlib Bomb Guard!
											// Compress 32 KiB zeros -> ~50 B zlib stream (> 500:1 bomb ratio!)
											addr @a0, g_zeros
											movi @a1, 32768
											addr @a2, g_zbuf
											movi @a3, 4096
											addr @a4, g_dscr
											invoke def.zlib_compress
											if r1 == 0 then
												r0 = 9
											else
												blen = r0
												// Inflate with max_ratio=20 -> MUST reject with REGI_ERR_CAP (-7)!
												addr @a0, g_zbuf
												a1 = blen
												addr @a2, g_outbuf
												movi @a3, 32768
												a4 = 20
												invoke wiw.bomb_guard_zlib_inflate
												t0 = abi0.REGI_ERR_CAP
												if r1 ~= t0 then
													r0 = 10
												else
													// Normal benign zlib payload -> MUST succeed and match bytes!
													addr @a0, s_benign
													a1 = 15
													addr @a2, g_zbuf
													movi @a3, 4096
													addr @a4, g_dscr
													invoke def.zlib_compress
													blen = r0
													addr @a0, g_zbuf
													a1 = blen
													addr @a2, g_outbuf
													movi @a3, 4096
													a4 = 20
													invoke wiw.bomb_guard_zlib_inflate
													if r1 ~= 0 then
														r0 = 11
													elseif r0 ~= 15 then
														r0 = 12
													else
														addr @a0, g_outbuf
														addr @a1, s_benign
														a2 = 15
														invoke mem.eq
														if r0 == 0 then
															r0 = 13
														else
															// 4. Regression: bomb_guard_zlib_inflate with dst_cap=0 must return REGI_ERR_CAP without OOB write!
															addr @t0, g_outbuf
															t1 = 0xAA
															mem8[t0] = t1
															addr @a0, g_zbuf
															a1 = blen
															addr @a2, g_outbuf
															a3 = 0
															a4 = 20
															invoke wiw.bomb_guard_zlib_inflate
															t0 = abi0.REGI_ERR_CAP
															if r1 ~= t0 then
																r0 = 14
															else
																addr @t0, g_outbuf
																t1 = mem8[t0]
																if t1 ~= 0xAA then
																	r0 = 15
																else
																	// 4b. Corrupt zlib stream -> REGI_ERR_PARSE with out_len == 0!
																	addr @a0, s_torn
																	a1 = 9
																	addr @a2, g_outbuf
																	movi @a3, 4096
																	a4 = 20
																	invoke wiw.bomb_guard_zlib_inflate
																	t0 = abi0.REGI_ERR_PARSE
																	if r1 ~= t0 then
																		r0 = 19
																	elseif r0 ~= 0 then
																		r0 = 20
																	else
																		// 5. Regression: wal_intent_open honors root_fd != CWD!
																		a0 = sys.AT_FDCWD
																		addr @a1, s_sub_dir
																		a2 = 493
																		invoke os_fs.mkdirat
																		a0 = sys.AT_FDCWD
																		addr @a1, s_sub_dir
																		movi @a2, sys.O_RDONLY | sys.O_DIRECTORY | sys.O_CLOEXEC
																		a3 = 0
																		invoke linux.openat
																		if r0 <s 0 then
																			r0 = 16
																		else
																			mem64[stack + frame.rfd] = r0
																			a0 := r0
																			addr @a1, s_wal_rel
																			a2 = 0
																			invoke os_fs.unlinkat
																			a0 = iw
																			a1 = mem64[stack + frame.rfd]
																			invoke wiw.open
																			if r0 ~= 0 then
																				r0 = 17
																			else
																				a0 = iw
																				a1 = wiw.WalPhase.PREPARED
																				a2 = 7
																				addr @a3, s_art1
																				a4 = 8
																				invoke wiw.log
																				a0 = iw
																				invoke wiw.close
																				a0 = iw
																				a1 = mem64[stack + frame.rfd]
																				invoke wiw.open
																				blen = mem64[iw + wiw.IntentWal.recovered_recs]
																				a0 = iw
																				invoke wiw.close
																				a0 = mem64[stack + frame.rfd]
																				invoke linux.close
																				if blen ~= 1 then
																					r0 = 18
																				else
																					invoke test_publish_atomic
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
		ret
	end

// test_symlinkat(arg0=target, arg1=newdirfd, arg2=linkpath) -> ret0=0 or -errno
align 4
test_symlinkat:
	do
		if_arch aarch64
			sys_trap 36
		elseif_arch x86
			sys_trap 266
		else
			assert 0
		end
		ret
	end

// test_publish_atomic() -> ret0=0 on pass, nonzero error code on failure
align 4
test_publish_atomic:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let iw @ abi.s0, pfd @ abi.s1, err @ abi.s2
			addr @iw, g_iw
			pfd = -1
			err = 0

			// Ensure pub_root exists under /tmp/opencode/wal_test and clean prior artifacts
			a0 = sys.AT_FDCWD
			addr @a1, s_pub_root
			a2 = 493
			invoke os_fs.mkdirat

			a0 = sys.AT_FDCWD
			addr @a1, s_esc_name
			a2 = 0
			invoke os_fs.unlinkat

			a0 = sys.AT_FDCWD
			addr @a1, s_pub_root
			movi @a2, sys.O_RDONLY | sys.O_DIRECTORY | sys.O_CLOEXEC
			a3 = 0
			invoke linux.openat
			if r0 <s 0 then
				err = 29
			else
				pfd = r0

				// Clean previous run files inside pub_root
				a0 = pfd
				addr @a1, s_wal_rel
				a2 = 0
				invoke os_fs.unlinkat
				a0 = pfd
				addr @a1, s_tmp_rel
				a2 = 0
				invoke os_fs.unlinkat
				a0 = pfd
				addr @a1, s_nested
				a2 = 0
				invoke os_fs.unlinkat
				a0 = pfd
				addr @a1, s_sym_dir
				a2 = 0
				invoke os_fs.unlinkat
				a0 = pfd
				addr @a1, s_sym_file
				a2 = 0
				invoke os_fs.unlinkat

				// 6a. Atomic publish to nested subdir out/sub/test.bin with IntentWal active
				a0 = iw
				a1 = pfd
				invoke wiw.open
				if r0 ~= 0 then
					err = 30
				else
					a0 = iw
					a1 = pfd
					addr @a2, s_nested
					addr @a3, s_pub_data
					a4 = 18
					a5 = 42
					invoke wiw.publish_jailed_atomic
					if r0 ~= 0 then
						err = 31
					end

					if err == 0 then
						a0 = pfd
						addr @a1, s_nested
						addr @a2, g_outbuf
						a3 = 256
						invoke os_fs.read_file_jailed_buf
						if r0 ~= 18 then
							err = 32
						else
							addr @a0, g_outbuf
							addr @a1, s_pub_data
							a2 = 18
							invoke mem.eq
							if r0 == 0 then
								err = 33
							end
						end
					end

					// Verify tmp_pub was atomically moved away
					if err == 0 then
						a0 = pfd
						addr @a1, s_tmp_rel
						addr @a2, g_outbuf
						a3 = 64
						invoke os_fs.read_file_jailed_buf
						if r0 >=s 0 then
							err = 34
						end
					end

					// Close & reopen WAL: must recover 3 records (PREPARED->COMMITTED->APPLIED), rev 42, incomplete_count == 0
					a0 = iw
					invoke wiw.close
					if err == 0 then
						a0 = iw
						a1 = pfd
						invoke wiw.open
						if r0 ~= 0 then
							err = 35
						else
							t0 = mem64[iw + wiw.IntentWal.recovered_recs]
							if t0 ~= 3 then
								err = 36
							end
							t0 = mem64[iw + wiw.IntentWal.last_prepared]
							if t0 ~= 42 then
								err = 37
							end
							t0 = mem64[iw + wiw.IntentWal.last_committed]
							if t0 ~= 42 then
								err = 37
							end
							t0 = mem64[iw + wiw.IntentWal.last_applied]
							if t0 ~= 42 then
								err = 37
							end
							t0 = mem32[iw + wiw.IntentWal.incomplete_count]
							if t0 ~= 0 then
								err = 38
							end
							a0 = iw
							invoke wiw.close
						end
					end
				end

				// 6b. Atomic overwrite with iw == 0 (null WAL)
				if err == 0 then
					a0 = 0
					a1 = pfd
					addr @a2, s_nested
					addr @a3, s_pub_data2
					a4 = 12
					a5 = 43
					invoke wiw.publish_jailed_atomic
					if r0 ~= 0 then
						err = 39
					else
						a0 = pfd
						addr @a1, s_nested
						addr @a2, g_outbuf
						a3 = 256
						invoke os_fs.read_file_jailed_buf
						if r0 ~= 12 then
							err = 40
						else
							addr @a0, g_outbuf
							addr @a1, s_pub_data2
							a2 = 12
							invoke mem.eq
							if r0 == 0 then
								err = 41
							end
						end
					end
				end

				// 6c. Reject empty path, leading '/', '../escape.bin', and 'out/../escape.bin'
				if err == 0 then
					a0 = 0
					a1 = pfd
					addr @a2, s_empty
					addr @a3, s_pub_data
					a4 = 18
					a5 = 44
					invoke wiw.publish_jailed_atomic
					t0 = abi0.REGI_ERR_IO
					if r0 ~= t0 then
						err = 42
					end
				end

				if err == 0 then
					a0 = 0
					a1 = pfd
					addr @a2, s_abs_path
					addr @a3, s_pub_data
					a4 = 18
					a5 = 44
					invoke wiw.publish_jailed_atomic
					t0 = abi0.REGI_ERR_IO
					if r0 ~= t0 then
						err = 43
					end
				end

				if err == 0 then
					a0 = 0
					a1 = pfd
					addr @a2, s_dotdot_esc
					addr @a3, s_pub_data
					a4 = 18
					a5 = 44
					invoke wiw.publish_jailed_atomic
					t0 = abi0.REGI_ERR_IO
					if r0 ~= t0 then
						err = 44
					else
						addr @a0, s_esc_name
						invoke os_fs.exists
						if r0 ~= 0 then
							err = 45
						end
					end
				end

				if err == 0 then
					a0 = 0
					a1 = pfd
					addr @a2, s_mid_dotdot
					addr @a3, s_pub_data
					a4 = 18
					a5 = 44
					invoke wiw.publish_jailed_atomic
					t0 = abi0.REGI_ERR_IO
					if r0 ~= t0 then
						err = 46
					else
						addr @a0, s_esc_name
						invoke os_fs.exists
						if r0 ~= 0 then
							err = 47
						end
					end
				end

				// 6d. Reject symlink parent directory escape (sym_dir -> ..)
				if err == 0 then
					addr @a0, s_dotdot
					a1 = pfd
					addr @a2, s_sym_dir
					invoke test_symlinkat
					if r0 <s 0 then
						err = 48
					else
						a0 = 0
						a1 = pfd
						addr @a2, s_sym_parent_esc
						addr @a3, s_pub_data
						a4 = 18
						a5 = 45
						invoke wiw.publish_jailed_atomic
						t0 = abi0.REGI_ERR_IO
						if r0 ~= t0 then
							err = 49
						else
							addr @a0, s_esc_name
							invoke os_fs.exists
							if r0 ~= 0 then
								err = 50
							end
						end
					end
				end

				// 6e. Reject symlink target file escape (sym_file -> ../escape.bin)
				if err == 0 then
					addr @a0, s_dotdot_esc
					a1 = pfd
					addr @a2, s_sym_file
					invoke test_symlinkat
					if r0 <s 0 then
						err = 51
					else
						a0 = 0
						a1 = pfd
						addr @a2, s_sym_file
						addr @a3, s_pub_data
						a4 = 18
						a5 = 46
						invoke wiw.publish_jailed_atomic
						t0 = abi0.REGI_ERR_IO
						if r0 ~= t0 then
							err = 52
						else
							addr @a0, s_esc_name
							invoke os_fs.exists
							if r0 ~= 0 then
								err = 53
							end
						end
					end
				end

				// Clean up symlinks & close pub_root fd
				a0 = pfd
				addr @a1, s_sym_dir
				a2 = 0
				invoke os_fs.unlinkat
				a0 = pfd
				addr @a1, s_sym_file
				a2 = 0
				invoke os_fs.unlinkat
				a0 = pfd
				invoke linux.close
			end
			r0 = err
		end
		ret
	end

emit mem.text
emit linux.text
emit os_fs.text
emit vm.text
emit crc32c.text
emit wal.text
emit def.text
emit wiw.text

align 0x1000
rx_end:

ro_start:
s_wal_dir:        byte "/tmp/opencode/wal_test", 0
s_sub_dir:        byte "sub_root", 0
s_pub_root:       byte "pub_root", 0
s_wal_rel:        byte ".regigigas/intent.wal", 0
s_tmp_rel:        byte ".regigigas/tmp_pub", 0
s_dot:            byte ".", 0
s_dotdot:         byte "..", 0
s_empty:          byte 0
s_nested:         byte "out/sub/test.bin", 0
s_abs_path:       byte "/tmp/opencode/wal_test/escape.bin", 0
s_dotdot_esc:     byte "../escape.bin", 0
s_mid_dotdot:     byte "out/../escape.bin", 0
s_esc_name:       byte "escape.bin", 0
s_sym_dir:        byte "sym_dir", 0
s_sym_parent_esc: byte "sym_dir/escape.bin", 0
s_sym_file:       byte "sym_file", 0
s_pub_data:       byte "atomic-payload-m1b"
s_pub_data2:      byte "overwrite-ok"
s_art1:           byte "part.glb"
s_art2:           byte "next.stl"
s_torn:           byte "WAL1\x01\x00\x00\x00\xFF"
s_benign:         byte "Regigigas M1 ok"
s_pass:           byte "PASS: test_wal_hardening (.regigigas/intent.wal crash recovery + atomic jailed publish + streaming zlib bomb guard)\n"
s_pass_end:

emit crc32c.rodata
emit def.rodata
emit wiw.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_iw:     reserve wiw.IntentWal, align=8
g_zeros:  reserve u8[32768], align=16
g_zbuf:   reserve u8[4096], align=16
g_outbuf: reserve u8[32768], align=16
g_dscr:   reserve u8[8192], align=16
mem_end:
end
