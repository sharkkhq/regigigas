// tests/test_blend_sdna.asm — Dual-Arch Verification of Native Blender .blend Format 504.13
//                             (v1 17B "BLENDER17-01v0504" + LargeBHead8 + SDNA + Bit-Exact Geo-Hash Round-Trip + v0 Header)

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.asm" as mem
import "std/ds/bytebuf.asm" as bb
import "std/math_f64_bits.asm" as fb
import "std/gfx/math3d_f64.asm" as m3d
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l6_io/codec/blend.asm" as blnd

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, locals(outb: u8[32], mptrs: u64[2], hinfo: u8[32], h_orig: u8[16], h_rt: u8[16], inv: u8[96], blen: u64), align 16
			let m0 @ abi.s0, m1 @ abi.s1
			addr @m0, g_src0
			addr @m1, g_src1

			// Build 2 meshes: 2x2x2 box + cylinder
			a0 = m0
			movi @a1, 0x4000000000000000
			movi @a2, 0x4000000000000000
			movi @a3, 0x4000000000000000
			invoke em.make_box

			a0 = m1
			movi @a1, 0x3FE0000000000000
			movi @a2, 0x4000000000000000
			a3 = 12
			invoke em.make_cylinder

			addr_stack @t0, frame.mptrs
			mem64[t0 + 0] = m0
			mem64[t0 + 8] = m1

			// 1. Write native .blend 504.13 (v1 17B + LargeBHead8 + SDNA + ENDB)
			addr_stack @a0, frame.outb
			addr @a1, g_buf
			movi @a2, 65536
			invoke bb.init

			addr_stack @a0, frame.mptrs
			a1 = 2
			addr_stack @a2, frame.outb
			invoke blnd.write_meshes
			if r0 ~= 0 then
				r0 = 1
			else
				addr_stack @a0, frame.outb
				invoke bb.len
				mem64[stack + frame.blen] = r0

				// 2. Round-trip read back into g_dst[2] & inspect BlendHeaderInfo!
				a1 = r0
				addr @a0, g_buf
				addr @a2, g_dst
				a3 = 2
				addr_stack @a4, frame.hinfo
				invoke blnd.read_meshes
				if r0 ~= 2 then
					r0 = 2
				else
					addr_stack @a0, frame.hinfo
					t0 = mem32[a0 + blnd.BlendHeaderInfo.format_ver]
					if t0 ~= 1 then
						r0 = 3
					else
						t0 = mem32[a0 + blnd.BlendHeaderInfo.file_version]
						if t0 ~= 504 then
							r0 = 4
						else
							t0 = mem32[a0 + blnd.BlendHeaderInfo.sdna_structs]
							if t0 ~= 4 then
								r0 = 5
							else
								// 3. Verify BIT-EXACT BLAKE3-128 geometry hash match on mesh 1 (cylinder) + WT=1!
								a0 = m1
								addr_stack @a1, frame.h_orig
								invoke em.hash_geometry

								addr @a0, g_dst
								a0 += abi0.EditMesh.SIZE
								addr_stack @a1, frame.h_rt
								invoke em.hash_geometry

								addr_stack @a0, frame.h_orig
								addr_stack @a1, frame.h_rt
								a2 = 16
								invoke mem.eq
								if r0 == 0 then
									r0 = 6
								else
									addr @a0, g_dst
									addr_stack @a1, frame.inv
									invoke em.compute_invariants
									addr_stack @a0, frame.inv
									t0 = mem32[a0 + abi0.MeshInvariants.watertight]
									if t0 ~= 1 then
										r0 = 7
									else
										// 4. Verify legacy v0 12-byte header parsing ("BLENDER-v305")!
										addr @a0, s_v0_hdr
										a1 = 12
										addr_stack @a2, frame.hinfo
										invoke blnd.parse_header
										if r0 ~= 0 then
											r0 = 8
										else
											addr_stack @a0, frame.hinfo
											t0 = mem32[a0 + blnd.BlendHeaderInfo.file_version]
											if t0 ~= 305 then
												r0 = 9
											else
												a0 = m0
												invoke em.free
												a0 = m1
												invoke em.free
												addr @a0, g_dst
												invoke em.free
												addr @a0, g_dst
												a0 += abi0.EditMesh.SIZE
												invoke em.free

												// 4b. Verify max_meshes=1 on 2-mesh .blend does not corrupt mesh 0 with mesh 1's DATA blocks
												addr @a0, g_buf
												a1 = mem64[stack + frame.blen]
												addr @a2, g_dst
												a3 = 1
												a4 = 0
												invoke blnd.read_meshes
												if r0 ~= 1 then
													r0 = 13
												else
													addr @a0, g_dst
													t0 = mem32[a0 + abi0.EditMesh.vert_count]
													if t0 ~= 8 then
														r0 = 14
													else
														addr @a0, g_dst
														invoke em.free

														// 5. P0 regression: crafted blen = 0xFFFFFFFFFFFFFFE0 (64-bit wraparound) must fail cleanly
														addr @a0, g_buf
														a1 = 128
														invoke mem.zero
														addr @a0, g_buf
														addr @a1, s_v1_hdr
														a2 = 17
														invoke mem.copy
														addr @a0, g_buf
														movi @t0, blnd.BLEND_CODE_GLOB
														mem32[a0 + 17] = t0:32
														movi @t0, 0xFFFFFFFFFFFFFFE0
														mem64[a0 + 33] = t0             // LargeBHead8.len at 17 + 16
														a1 = 64
														addr @a2, g_dst
														a3 = 2
														a4 = 0
														invoke blnd.read_meshes
														if r0 >=s 0 then
															r0 = 10
														else
															// 6. P0 regression: truncated ME block (blen = 8 < 32) must fail cleanly
															addr @a0, g_buf
															movi @t0, blnd.BLEND_CODE_ME
															mem32[a0 + 17] = t0:32
															t0 = 8
															mem64[a0 + 33] = t0         // blen = 8
															t0 = 1
															mem64[a0 + 41] = t0         // nr = 1
															a1 = 64
															addr @a2, g_dst
															a3 = 2
															a4 = 0
															invoke blnd.read_meshes
															if r0 >=s 0 then
																r0 = 11
															else
																// 7. P0 regression: valid ME + truncated VERT block (bnr=10, blen=24) must fail cleanly
																addr @a0, g_buf
																a1 = 160
																invoke mem.zero
																addr @a0, g_buf
																addr @a1, s_v1_hdr
																a2 = 17
																invoke mem.copy
																addr @a0, g_buf
																movi @t0, blnd.BLEND_CODE_ME
																mem32[a0 + 17] = t0:32
																t0 = 32
																mem64[a0 + 33] = t0     // ME blen = 32
																t0 = 1
																mem64[a0 + 41] = t0     // ME nr = 1
																t0 = 10
																mem32[a0 + 49] = t0:32  // BlendMeshRec.vert_count = 10
																// Second block at 17 + 32 + 32 = 81: DATA / SDNA_IDX_VERT with blen=24, bnr=10
																movi @t0, blnd.BLEND_CODE_DATA
																mem32[a0 + 81] = t0:32
																t0 = blnd.SdnaIndex.VERT
																mem32[a0 + 85] = t0:32
																t0 = 24
																mem64[a0 + 97] = t0     // blen = 24
																t0 = 10
																mem64[a0 + 105] = t0    // bnr = 10 (needs 240 B!)
																a1 = 137
																addr @a2, g_dst
																a3 = 2
																a4 = 0
																invoke blnd.read_meshes
																if r0 >=s 0 then
																	r0 = 12
																else
																	// 8. Dynamic bound regression: adversarial 50M vert claim in 100B buffer rejected without OOM
																	addr @a0, g_buf
																	movi @t0, 50000000
																	mem32[a0 + 49] = t0:32
																	a1 = 100
																	addr @a2, g_dst
																	a3 = 2
																	a4 = 0
																	invoke blnd.read_meshes
																	if r0 >=s 0 then
																		r0 = 15
																	else
																		// 9. Hardening regression: out-of-bounds tri index (i2=999 with vert_count=1) rejected
																		addr @a0, g_buf
																		a1 = 224
																		invoke mem.zero
																		addr @a0, g_buf
																		addr @a1, s_v1_hdr
																		a2 = 17
																		invoke mem.copy
																		addr @a0, g_buf
																		movi @t0, blnd.BLEND_CODE_ME
																		mem32[a0 + 17] = t0:32
																		t0 = 32
																		mem64[a0 + 33] = t0
																		t0 = 1
																		mem64[a0 + 41] = t0
																		t0 = 1
																		mem32[a0 + 49] = t0:32      // vert_count = 1
																		mem32[a0 + 53] = t0:32      // tri_count = 1
																		// Block 2 at +81: DATA(VERT), len=24, nr=1 -> ends at 81+32+24=137
																		movi @t0, blnd.BLEND_CODE_DATA
																		mem32[a0 + 81] = t0:32
																		t0 = blnd.SdnaIndex.VERT
																		mem32[a0 + 85] = t0:32
																		t0 = 24
																		mem64[a0 + 97] = t0
																		t0 = 1
																		mem64[a0 + 105] = t0
																		// Block 3 at +137: DATA(TRI), len=16, nr=1, i2=999 -> ends at 137+32+16=185
																		movi @t0, blnd.BLEND_CODE_DATA
																		mem32[a0 + 137] = t0:32
																		t0 = blnd.SdnaIndex.TRI
																		mem32[a0 + 141] = t0:32
																		t0 = 16
																		mem64[a0 + 153] = t0
																		t0 = 1
																		mem64[a0 + 161] = t0
																		movi @t0, 999
																		mem32[a0 + 177] = t0:32     // i2 = 999 >= vert_count (1)!
																		a1 = 185
																		addr @a2, g_dst
																		a3 = 2
																		a4 = 0
																		invoke blnd.read_meshes
																		if r0 >=s 0 then
																			r0 = 16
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

emit mem.text
emit bb.text
emit fb.text
emit m3d.text
emit blake3.text
emit linux.text
emit vm.text
emit fm.text
emit em.text
emit blnd.text

align 0x1000
rx_end:

ro_start:
s_v0_hdr: byte "BLENDER-v305"
s_v1_hdr: byte "BLENDER17-01v0504"
s_pass:   byte "PASS: test_blend_sdna (.blend 504.13 v1 17B + LargeBHead8 + SDNA 4 structs + bit-exact BLAKE3-128 round-trip + v0 305 header + P0 bounds)\n"
s_pass_end:

emit blnd.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_src0: reserve abi0.EditMesh, align=64
g_src1: reserve abi0.EditMesh, align=64
g_dst:  reserve u8[256], align=64
g_buf:  reserve u8[65536], align=64
mem_end:
end
