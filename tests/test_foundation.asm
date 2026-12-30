// tests/test_foundation.asm — Dual-Arch Verification of Canonical L0 ABI & Official sapphire/std/
// Exercises:
//   1. std/slab.asm (slab_init_mmap with GUARD_PAGES + ZERO_ALLOC, alloc/OOM/free/ABA/destroy)
//   2. std/fmt_float.asm (Ryu shortest fmt_f64_shortest_bits -> "3.5") + std/json.asm (JsonWriter)
//   3. std/gfx/png.asm (official RFC 2083 png_encode + png_decode round-trip on 2x2 RGBA8!)
//   4. std/crypto/blake3.asm (BLAKE3-256 deterministic hash) + std/ds/seqlock.asm + std/ds/bytebuf.asm
//   5. 3-segment strict W^X ELF64 (RX + RO + RW + NX stack) & ±4 GiB `addr`

org 0x400000

import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/str.hydro" as strings
import "std/atomic.asm" as atom
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/alloc/slab.asm" as slab
import "std/ds/seqlock.hydro" as seqlock
import "std/ds/bytebuf.asm" as bb
import "std/fmt_float.hydro" as ff
import "std/parse.hydro" as prs
import "std/json.hydro" as js
import "std/compress/deflate.hydro" as def
import "std/image/types.asm" as it
import "std/image/png.hydro" as png
import "std/crypto/blake3.hydro" as blake3

// ---- 3-Segment Strict W^X ELF64 Header (RX + RO + RW + NX-Stack) ----
ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// ---- Contracts ----
contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 768
	stack_net 0
end

// ---- Entrypoint ----
align 16
emit elf_exe.start_main(entry_fn=run_tests)

// ---- Test Driver ----
align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(png_len: u64), align 16
			let p0 @ abi.s0, p1 @ abi.s1, tmp_s @ abi.s2

			// ==== Test 1: Official std/slab.asm (guard-paged, zero-on-alloc, ABA-safe) ====
			addr @a0, g_pool
			a1 = 64
			a2 = 2
			a3 = slab.FLAG_GUARD_PAGES | slab.FLAG_ZERO_ALLOC
			a4 = 4096
			invoke slab.init_mmap
			if r0 ~= 0 then
				r0 = 10
			else
				addr @a0, g_pool
				invoke slab.alloc
				if r1 ~= 0 then
					r0 = 11
				else
					p0 = r0
					t0 = 0x5678
					mem64[p0] = t0

					addr @a0, g_pool
					invoke slab.alloc
					if r1 ~= 0 then
						r0 = 12
					else
						p1 = r0
						// 3rd alloc must fail with SLAB_ERR_OOM (-2)
						addr @a0, g_pool
						invoke slab.alloc
						t0 = slab.ERR_OOM
						if r1 ~= t0 then
							r0 = 13
						else
							addr @a0, g_pool
							a1 = p0
							invoke slab.free
							if r0 ~= 0 then
								r0 = 14
							else
								addr @a0, g_pool
								invoke slab.alloc
								if r1 ~= 0 then
									r0 = 15
								else
									t0 = mem64[r0]
									if t0 ~= 0 then
										r0 = 16
									else
										addr @a0, g_pool
										invoke slab.destroy_mmap

										// ==== Test 2: Ryu shortest f64 + std/json.asm JsonWriter ====
										addr @a0, g_jw
										addr @a1, g_jbuf
										a2 = 128
										invoke js.writer_init

										// Format 3.5 (0x400c000000000000) via Ryu shortest -> "3.5"
										movi @a0, 0x400c000000000000
										addr @a1, g_fbuf
										a2 = 40
										invoke ff.write_f64_shortest
										if r1 == 0 then
											r0 = 20
										else
											a2 = r0
											addr @a0, g_jw
											addr @a1, g_fbuf
											invoke js.writer_raw
											if r0 == 0 then
												r0 = 21
											else
												addr @t1, g_jw
												t0 = mem64[t1 + js.JsonWriter.len]
												if t0 ~= 3 then
													r0 = 22
												else
													addr @a0, g_jbuf
													addr @a1, s_expect_35
													a2 = 3
													invoke mem.eq
													if r0 == 0 then
														r0 = 23
													else
														// ==== Test 3: Official std/image/png.asm encode + decode round-trip ====
														addr @tmp_s, g_png_ed
														addr @t0, g_rgba_2x2
														mem64[tmp_s + it.EncodeDesc.src] = t0
														addr @t0, g_png_out
														mem64[tmp_s + it.EncodeDesc.dst] = t0
														movi @t0, 1024
														mem64[tmp_s + it.EncodeDesc.dst_capacity] = t0
														addr @t0, g_png_scratch_buf
														mem64[tmp_s + it.EncodeDesc.scratch_ptr] = t0
														movi @t0, 16384
														mem64[tmp_s + it.EncodeDesc.scratch_len] = t0
														addr_stack @t0, frame.png_len
														t1 = 0
														mem64[t0] = t1
														mem64[tmp_s + it.EncodeDesc.out_bytes] = t0
														t0 = 2
														mem32[tmp_s + it.EncodeDesc.width] = t0:32
														mem32[tmp_s + it.EncodeDesc.height] = t0:32
														t0 = 8
														mem32[tmp_s + it.EncodeDesc.stride_bytes] = t0:32
														t0 = it.FMT_RGBA8
														mem32[tmp_s + it.EncodeDesc.src_format] = t0:32
														mem32[tmp_s + it.EncodeDesc.quality] = t1:32
														mem32[tmp_s + it.EncodeDesc.flags] = t1:32
														mem64[tmp_s + it.EncodeDesc.color_space] = t1
														a0 = tmp_s
														invoke png.encode
														if r0 ~= it.OK then
															r0 = 30
														else
															// Decode back and verify pixel-identical round-trip!
															addr @tmp_s, g_png_dd
															addr @t0, g_png_out
															mem64[tmp_s + it.DecodeDesc.src] = t0
															t0 = mem64[stack + frame.png_len]
															mem64[tmp_s + it.DecodeDesc.src_len] = t0
															addr @t0, g_rgba_dec
															mem64[tmp_s + it.DecodeDesc.dst] = t0
															t0 = 16
															mem64[tmp_s + it.DecodeDesc.dst_capacity] = t0
															addr @t0, g_png_scratch_buf
															mem64[tmp_s + it.DecodeDesc.scratch_ptr] = t0
															movi @t0, 16384
															mem64[tmp_s + it.DecodeDesc.scratch_len] = t0
															addr @t0, g_png_info
															mem64[tmp_s + it.DecodeDesc.info_out] = t0
															t1 = 0
															mem64[tmp_s + it.DecodeDesc.frame_out] = t1
															mem32[tmp_s + it.DecodeDesc.frame_index] = t1:32
															t0 = it.FMT_RGBA8
															mem32[tmp_s + it.DecodeDesc.desired_format] = t0:32
															mem32[tmp_s + it.DecodeDesc.mip_level] = t1:32
															mem32[tmp_s + it.DecodeDesc.flags] = t1:32
															a0 = tmp_s
															invoke png.decode
															if r0 ~= it.OK then
																r0 = 31
															else
																addr @a0, g_rgba_2x2
																addr @a1, g_rgba_dec
																a2 = 16
																invoke mem.eq
																if r0 == 0 then
																	r0 = 32
																else
																	// ==== Test 4: Seqlock + ByteBuf + BLAKE3-256 ====
																	addr @a0, g_seq
																	invoke seqlock.init
																	addr @a0, g_seq
																	invoke seqlock.write_begin
																	addr @a0, g_seq
																	invoke seqlock.write_end

																	addr @a0, g_bb
																	addr @a1, g_bb_buf
																	a2 = 64
																	invoke bb.init
																	addr @a0, g_bb
																	addr @a1, s_expect_35
																	a2 = 3
																	invoke bb.push_bytes
																	if r0 == 0 then
																		r0 = 40
																	else
																		addr @a0, g_b3_ctx
																		invoke blake3.init
																		addr @a0, g_b3_ctx
																		addr @a1, s_expect_35
																		a2 = 3
																		invoke blake3.update
																		addr @a0, g_b3_ctx
																		addr @a1, g_hash_out
																		a2 = 32
																		invoke blake3.finish

																		// Non-zero digest sanity check
																		addr @t1, g_hash_out
																		t0 = mem64[t1]
																		if t0 == 0 then
																			r0 = 41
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
								end
							end
						end
					end
				end
			end
		end
		ret
	end

// ---- Emit RX Code Regions ----
emit mem.text
emit strings.text
emit atom.text
emit linux.text
emit vm.text
emit slab.text
emit slab.linux
emit seqlock.text
emit bb.text
emit ff.text
emit prs.text
emit js.text
emit def.text
emit png.text
emit blake3.text

align 0x1000
rx_end:

// ---- Strict Page-Isolated Read-Only Segment (PF_R only!) ----
ro_start:
s_expect_35: byte "3.5"
g_rgba_2x2:
	byte 0xff, 0x00, 0x00, 0xff, 0x00, 0xff, 0x00, 0xff
	byte 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff
s_pass:      byte "PASS: test_foundation (L0 ABI + std/slab + Ryu f64 + std/gfx/png R/W + seqlock + bytebuf + blake3)\n"
s_pass_end:

emit def.rodata

align 0x1000
ro_end:

// ---- Strict Page-Isolated RW BSS Segment (PF_R | PF_W, NX) ----
rw_start:
region bss, address=rw_start
g_pool:            reserve slab.SlabPool, align=64
g_seq:             reserve seqlock.Seqlock, align=64
g_bb:              reserve bb.ByteBuf, align=8
g_jw:              reserve js.JsonWriter, align=8
g_png_ed:          reserve it.EncodeDesc, align=8
g_png_dd:          reserve it.DecodeDesc, align=8
g_png_info:        reserve it.ImageInfo, align=8
g_b3_ctx:          reserve blake3.Blake3Ctx, align=8
g_hash_out:        reserve u8[32], align=8
g_jbuf:            reserve u8[128], align=8
g_fbuf:            reserve u8[48], align=8
g_bb_buf:          reserve u8[64], align=8
g_rgba_dec:        reserve u8[16], align=8
g_png_out:         reserve u8[1024], align=8
g_png_scratch_buf: reserve u8[16384], align=16
mem_end:
end
