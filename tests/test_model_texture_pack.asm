// tests/test_model_texture_pack.asm — Dual-Arch Verification of Native MEX1 (.model/.model.txt), TEX1 (.texture), & SPK1 (.pack) Codecs

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/ds/bytebuf.asm" as bb
import "std/crypto/blake3.hydro" as blake3
import "std/hash/crc32c.hydro" as crc32c
import "std/compress/lz4.hydro" as lz4
import "std/compress/zstd.hydro" as zstd
import "std/compress/corphish.hydro" as corphish
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/scene/model.hydro" as model_core
import "std/scene/model_mat.hydro" as model_mat
import "std/scene/model_text.hydro" as model_text
import "std/image/texture.hydro" as tex_core
import "std/image/texture_mip.hydro" as tex_mip
import "std/image/texture_codec.hydro" as tex_codec
import "std/storage/pack.hydro" as pack_core
import "l6_io/codec_model.hydro" as cmod
import "l6_io/codec_texture.hydro" as ctex
import "l6_io/codec_pack.hydro" as cpack

pin rt @ sysv_x64:r15, aapcs64:x28

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract _verify_gpu_tex
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract _test_multi_mat_tri_tags
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract _test_model_vextra
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, rt, flags
	stack_max 2048
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// _verify_gpu_tex(arg0=*src_rgba, arg1=fmt, arg2=mip_mode, arg3=exp_blk_bytes, arg4=is_bc5) -> ret0=0 ok | !=0 err
align 4
_verify_gpu_tex:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cfg: u8[16], hdr: u8[128], desc: u8[32], tlen: u64, out_w: u32, out_h: u32, is_bc5: u64, mip_m: u64), align 16
			let srcp @ abi.s0, fmt_v @ abi.s1, exp_b @ abi.s2, err_sum @ abi.s3, idx @ abi.s4
			srcp = a0
			fmt_v = a1
			mem64[stack + frame.mip_m] = a2
			exp_b = a3
			mem64[stack + frame.is_bc5] = a4

			// Build TextureExportCfg (17x11 NPOT)
			addr_stack @a0, frame.cfg
			a1 = ctex.TextureExportCfg.SIZE
			invoke mem.zero
			t0 = 17
			mem32[stack + frame.cfg + ctex.TextureExportCfg.w] = t0:32
			t0 = 11
			mem32[stack + frame.cfg + ctex.TextureExportCfg.h] = t0:32
			mem16[stack + frame.cfg + ctex.TextureExportCfg.fmt] = fmt_v
			t0 = tex_core.CS_SRGB
			mem8[stack + frame.cfg + ctex.TextureExportCfg.color_space] = t0
			t0 = mem64[stack + frame.mip_m]
			mem8[stack + frame.cfg + ctex.TextureExportCfg.mip_mode] = t0
			if t0 == tex_mip.ALPHA_COVERAGE then
				t0 = 128
				mem8[stack + frame.cfg + ctex.TextureExportCfg.alpha_ref_u8] = t0
			end

			// Export GPU .texture
			addr @a0, g_bb
			addr @a1, g_tex_buf
			movi @a2, 65536
			invoke bb.init
			a0 = srcp
			addr_stack @a1, frame.cfg
			addr @a2, g_bb
			invoke ctex.export_texture_gpu
			if r0 ~= 0 then
				r0 = 60
			else
				addr @a0, g_bb
				invoke bb.len
				mem64[stack + frame.tlen] = r0
				if r0 == 0 then
					r0 = 61
				else
					// Validate via tex_core.validate
					addr @a0, g_tex_buf
					a1 = mem64[stack + frame.tlen]
					addr @a2, g_scratch
					invoke tex_core.validate
					if r0 ~= tex_core.OK then
						r0 = 62
					else
						// Open header & check pixel_format, linear/normal flags for BC5
						addr @a0, g_tex_buf
						a1 = mem64[stack + frame.tlen]
						addr_stack @a2, frame.hdr
						invoke tex_core.open_header
						if r0 ~= tex_core.OK then
							r0 = 63
						else
							t0 = mem16[stack + frame.hdr + tex_core.Header.pixel_format]
							if t0 ~= fmt_v then
								r0 = 64
							else
								t1 = mem64[stack + frame.is_bc5]
								if t1 == 1 then
									t0 = mem8[stack + frame.hdr + tex_core.Header.color_space]
									if t0 ~= tex_core.CS_LINEAR then
										r0 = 65
									else
										t0 = mem32[stack + frame.hdr + tex_core.Header.flags]
										t0 &= tex_core.F_NORMAL_DERIVE_Z
										if t0 == 0 then
											r0 = 66
										else
											r0 = 0
										end
									end
								elseif t1 == 2 then
									t0 = mem8[stack + frame.hdr + tex_core.Header.color_space]
									if t0 ~= tex_core.CS_LINEAR then
										r0 = 65
									else
										r0 = 0
									end
								else
									r0 = 0
								end
							end
						end
					end
				end
			end

			// Verify mip-0 GPU block byte size == exp_b (4x-8x smaller than RGBA8)
			if r0 == 0 then
				addr @a0, g_tex_buf
				a1 = mem64[stack + frame.tlen]
				addr_stack @a2, frame.hdr
				a3 = 0
				addr_stack @a4, frame.desc
				invoke tex_core.get_mip_desc
				if r0 ~= tex_core.OK then
					r0 = 67
				else
					t0 = mem32[stack + frame.desc + tex_core.MipDesc.uncompressed_bytes]
					if t0 ~= exp_b then
						r0 = 68
					else
						r0 = 0
					end
				end
			end

			// Decode back to RGBA8 via ctex.import_texture_rgba8 & check fidelity
			if r0 == 0 then
				addr @a0, g_tex_dst
				movi @a1, 4096
				invoke mem.zero
				addr @a0, g_tex_buf
				a1 = mem64[stack + frame.tlen]
				addr @a2, g_tex_dst
				movi @a3, 4096
				addr_stack @a4, frame.out_w
				addr_stack @a5, frame.out_h
				invoke ctex.import_texture_rgba8
				if r0 ~= 0 then
					r0 = 69
				else
					t0 = mem32[stack + frame.out_w]
					t1 = mem32[stack + frame.out_h]
					if t0 ~= 17 then
						r0 = 70
					elseif t1 ~= 11 then
						r0 = 71
					else
						err_sum = 0
						idx = 0
						addr @a0, g_tex_dst
						t1 = mem64[stack + frame.is_bc5]
						if t1 == 1 then
							// BC5: verify RG fidelity and reconstructed unit Z >= 200, A == 255
							while idx <u 187 do
								a4 = idx
								a4 <<= 2
								a4 += srcp
								a5 = idx
								a5 <<= 2
								a5 += a0

								a2 = mem8[a4]
								a3 = mem8[a5]
								a2 -= a3
								if a2 <s 0 then
									a2 = -a2
								end
								err_sum += a2

								a2 = mem8[a4 + 1]
								a3 = mem8[a5 + 1]
								a2 -= a3
								if a2 <s 0 then
									a2 = -a2
								end
								err_sum += a2

								a3 = mem8[a5 + 2]
								if a3 <u 200 then
									movi @t0, 10000
									err_sum += t0
								end
								a3 = mem8[a5 + 3]
								if a3 ~= 255 then
									movi @t0, 10000
									err_sum += t0
								end
								idx += 1
							end
							movi @t0, 1500
							if err_sum >u t0 then
								r0 = 72
							else
								r0 = 0
							end
						elseif t1 == 2 then
							// BC4: verify R-channel linear mask fidelity (MAE < 8 across 187 pixels)
							while idx <u 187 do
								a4 = idx
								a4 <<= 2
								a4 += srcp
								a5 = idx
								a5 <<= 2
								a5 += a0

								a2 = mem8[a4]
								a3 = mem8[a5]
								a2 -= a3
								if a2 <s 0 then
									a2 = -a2
								end
								err_sum += a2
								idx += 1
							end
							movi @t0, 1496
							if err_sum >u t0 then
								r0 = 74
							else
								r0 = 0
							end
						else
							// Color/Alpha formats: verify RGBA MAE < 8 across all 187*4 = 748 samples
							while idx <u 748 do
								a2 = mem8[srcp + idx]
								a3 = mem8[a0 + idx]
								a2 -= a3
								if a2 <s 0 then
									a2 = -a2
								end
								err_sum += a2
								idx += 1
							end
							movi @t0, 5984
							if err_sum >u t0 then
								r0 = 73
							else
								r0 = 0
							end
						end
					end
				end
			end
		end
		ret
	end

// _test_multi_mat_tri_tags(arg0=*EditMesh, arg1=*mesh_arr, arg2=*ByteBuf) -> ret0=0 ok | !=0 err
// Verifies Issue #3: EditMesh.tri_tags multi-material bucketing -> model_core.SEC_MATS + MDESC + import_model_binary round-trip.
align 4
_test_multi_mat_tri_tags:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(sec: u8[48], model_bin_len: u64, c0: u64, c1: u64, c2: u64, rc: u64), align 16
			let ma @ abi.s0, arr @ abi.s1, bbp @ abi.s2, ptr @ abi.s3, idx @ abi.s4
			ma = a0
			arr = a1
			bbp = a2
			t0 = 0
			mem64[stack + frame.rc] = t0

			// Assign interleaved material tags [0, 2, 1, 0, 2, 1, 0, 2, 1, 0, 2, 1] to the 12 box triangles
			ptr = mem64[ma + abi0.EditMesh.tri_tags]
			if ptr == 0 then
				t0 = 199
				mem64[stack + frame.rc] = t0
			else
				idx = 0
				a3 = 0
				while idx <u 12 do
					if a3 == 0 then
						t0 = 0
						a3 = 1
					elseif a3 == 1 then
						t0 = 2
						a3 = 2
					else
						t0 = 1
						a3 = 0
					end
					t1 = idx
					t1 <<= 1
					mem16[ptr + t1] = t0
					idx += 1
				end
			end

			// Export .model
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = bbp
				addr @a1, g_model_bin_buf
				movi @a2, 65536
				invoke bb.init
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke cmod.export_model
				if r0 ~= 0 then
					t0 = 200
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.model_bin_len] = r0
					if r0 == 0 then
						t0 = 201
						mem64[stack + frame.rc] = t0
					end
				end
			end

			// Validate .model
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_model_bin_buf
				a1 = mem64[stack + frame.model_bin_len]
				addr @a2, g_scratch
				movi @a3, 262144
				invoke model_core.validate
				t0 = sext32(r0)
				if t0 ~= model_core.OK then
					t0 = 202
					mem64[stack + frame.rc] = t0
				end
			end

			// Verify model_core.SEC_MATS reports material_count == 3
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_model_bin_buf
				a1 = mem64[stack + frame.model_bin_len]
				a2 = model_core.SEC_MATS
				addr_stack @a3, frame.sec
				invoke model_core.find_section
				t0 = sext32(r0)
				if t0 ~= model_core.OK then
					t0 = 203
					mem64[stack + frame.rc] = t0
				else
					addr @ptr, g_model_bin_buf
					t0 = mem64[stack + frame.sec + model_core.SectionDesc.byte_off]
					ptr += t0
					t0 = mem32[ptr + model_mat.MatSectionHeader.material_count]
					if t0 ~= 3 then
						t0 = 204
						mem64[stack + frame.rc] = t0
					end
				end
			end

			// Verify model_core.SEC_MDESC meshlets carry material IDs 0, 1, and 2 (bitmask == 7)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_model_bin_buf
				a1 = mem64[stack + frame.model_bin_len]
				a2 = model_core.SEC_MDESC
				addr_stack @a3, frame.sec
				invoke model_core.find_section
				t0 = sext32(r0)
				if t0 ~= model_core.OK then
					t0 = 205
					mem64[stack + frame.rc] = t0
				else
					addr @ptr, g_model_bin_buf
					t0 = mem64[stack + frame.sec + model_core.SectionDesc.byte_off]
					ptr += t0
					a2 = mem32[stack + frame.sec + model_core.SectionDesc.elem_count]
					idx = 0
					a3 = 0 // mat_mask
					while idx <u a2 do
						t0 = mem32[ptr + model_core.MeshletDesc.chunk_and_mat]
						t0 >>= 16
						t0 &= 0xFFFF
						if t0 == 0 then
							a3 |= 1
						elseif t0 == 1 then
							a3 |= 2
						elseif t0 == 2 then
							a3 |= 4
						else
							t1 = 206
							mem64[stack + frame.rc] = t1
						end
						ptr += model_core.MeshletDesc.SIZE
						idx += 1
					end
					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						if a3 ~= 7 then
							t0 = 207
							mem64[stack + frame.rc] = t0
						end
					end
				end
			end

			// Re-import via cmod.import_model_binary & verify tri_count == 12, tri_tags != 0, counts (4, 4, 4)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @ptr, g_rt_model_bin
				a0 = ptr
				a1 = abi0.EditMesh.SIZE
				invoke mem.zero
				addr @a0, g_model_bin_buf
				a1 = mem64[stack + frame.model_bin_len]
				a2 = ptr
				invoke cmod.import_model_binary
				if r0 ~= 0 then
					t0 = 208
					mem64[stack + frame.rc] = t0
				else
					t0 = mem32[ptr + abi0.EditMesh.tri_count]
					if t0 ~= 12 then
						t0 = 209
						mem64[stack + frame.rc] = t0
					else
						a0 = mem64[ptr + abi0.EditMesh.tri_tags]
						if a0 == 0 then
							t0 = 210
							mem64[stack + frame.rc] = t0
						else
							t0 = 0
							mem64[stack + frame.c0] = t0
							mem64[stack + frame.c1] = t0
							mem64[stack + frame.c2] = t0
							idx = 0
							while idx <u 12 do
								t1 = idx
								t1 <<= 1
								t0 = mem16[a0 + t1]
								if t0 == 0 then
									t1 = mem64[stack + frame.c0]
									t1 += 1
									mem64[stack + frame.c0] = t1
								elseif t0 == 1 then
									t1 = mem64[stack + frame.c1]
									t1 += 1
									mem64[stack + frame.c1] = t1
								elseif t0 == 2 then
									t1 = mem64[stack + frame.c2]
									t1 += 1
									mem64[stack + frame.c2] = t1
								else
									t1 = 211
									mem64[stack + frame.rc] = t1
								end
								idx += 1
							end
							t0 = mem64[stack + frame.rc]
							if t0 == 0 then
								t0 = mem64[stack + frame.c0]
								if t0 ~= 4 then
									t0 = 212
									mem64[stack + frame.rc] = t0
								end
								t0 = mem64[stack + frame.c1]
								if t0 ~= 4 then
									t0 = 213
									mem64[stack + frame.rc] = t0
								end
								t0 = mem64[stack + frame.c2]
								if t0 ~= 4 then
									t0 = 214
									mem64[stack + frame.rc] = t0
								end
							end
						end
					end
					a0 = ptr
					invoke em.free
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// _test_model_vextra(arg0=*EditMesh, arg1=*mesh_arr, arg2=*ByteBuf) -> ret0=0 ok | !=0 err
// Verifies Issue #5 Stream A: single-UV emits no VEXTRA, multi-UV emits model_core.SEC_VEXTRA +
// layered uv_set_index 0..3, and mixed scenes replicate UV0 across missing uv4_ptr meshes.
align 4
_test_model_vextra:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(sec: u8[48], model_bin_len: u64, rc: u64), align 16
			let ma @ abi.s0, arr @ abi.s1, bbp @ abi.s2, ptr @ abi.s3, idx @ abi.s4
			ma = a0
			arr = a1
			bbp = a2
			t0 = 0
			mem64[stack + frame.rc] = t0

			// Clear any prior Test 8 tri_tags so each mesh is single-material
			t0 = 0
			mem64[ma + abi0.EditMesh.tri_tags] = t0
			mem64[arr] = ma

			// Zero static extras
			addr @a0, g_skin_extra
			a1 = abi0.MeshExtra.SIZE
			invoke mem.zero
			addr @a0, g_skin_extra2
			a1 = abi0.MeshExtra.SIZE
			invoke mem.zero

			// Fill UV0 arrays (8 verts) and UV4 array (8 verts x 8 f32) with distinct f32 bit patterns
			addr @a0, g_uv_u
			addr @a1, g_uv_v
			idx = 0
			while idx <u 8 do
				a2 = idx
				a2 <<= 2
				a3 = a2
				a2 += a0
				t0 = idx
				t0 <<= 16
				movi @t1, 0x3F000000
				t1 += t0
				mem32[a2] = t1:32
				a3 += a1
				movi @t1, 0x3E800000
				t1 += t0
				mem32[a3] = t1:32
				idx += 1
			end

			addr @a0, g_uv4_data
			idx = 0
			while idx <u 64 do
				a2 = idx
				a2 <<= 2
				a2 += a0
				t0 = idx
				t0 <<= 16
				movi @t1, 0x3F200000
				t1 += t0
				mem32[a2] = t1:32
				idx += 1
			end

			// ================================================================
			// Test 9a — Single-UV mesh (uv4_ptr == 0) emits NO model_core.SEC_VEXTRA
			// ================================================================
			addr @ptr, g_skin_extra
			addr @t0, g_uv_u
			mem64[ptr + abi0.MeshExtra.uv_u] = t0
			addr @t0, g_uv_v
			mem64[ptr + abi0.MeshExtra.uv_v] = t0
			addr @t0, g_tex_src
			mem64[ptr + abi0.MeshExtra.tex_rgba] = t0
			t1 = 17
			mem32[ptr + abi0.MeshExtra.tex_w] = t1:32
			t1 = 11
			mem32[ptr + abi0.MeshExtra.tex_h] = t1:32
			a0 = ptr
			a0 += abi0.MeshExtra.tex_extra
			mem64[a0] = t0
			t1 = 17
			mem32[a0 + 8] = t1:32
			t1 = 11
			mem32[a0 + 12] = t1:32
			mem64[ma + abi0.EditMesh.name_off] = ptr
			t0 = mem32[ma + abi0.EditMesh.flags]
			t0 |= abi0.MESH_FLAG_HAS_EXTRA
			mem32[ma + abi0.EditMesh.flags] = t0:32

			a0 = bbp
			addr @a1, g_model_bin_buf
			movi @a2, 65536
			invoke bb.init
			a0 = arr
			a1 = 1
			a2 = bbp
			invoke cmod.export_model
			if r0 ~= 0 then
				t0 = 300
				mem64[stack + frame.rc] = t0
			else
				a0 = bbp
				invoke bb.len
				mem64[stack + frame.model_bin_len] = r0
				if r0 == 0 then
					t0 = 301
					mem64[stack + frame.rc] = t0
				else
					addr @a0, g_model_bin_buf
					a1 = mem64[stack + frame.model_bin_len]
					addr @a2, g_scratch
					movi @a3, 262144
					invoke model_core.validate
					t0 = sext32(r0)
					if t0 ~= model_core.OK then
						t0 = 302
						mem64[stack + frame.rc] = t0
					else
						// model_core.SEC_VEXTRA must be absent
						addr @a0, g_model_bin_buf
						a1 = mem64[stack + frame.model_bin_len]
						a2 = model_core.SEC_VEXTRA
						addr_stack @a3, frame.sec
						invoke model_core.find_section
						t0 = sext32(r0)
						if t0 == model_core.OK then
							t0 = 303
							mem64[stack + frame.rc] = t0
						else
							// Both texture refs stay on uv_set_index 0
							addr @a0, g_model_bin_buf
							a1 = mem64[stack + frame.model_bin_len]
							a2 = model_core.SEC_MATS
							addr_stack @a3, frame.sec
							invoke model_core.find_section
							t0 = sext32(r0)
							if t0 ~= model_core.OK then
								t0 = 304
								mem64[stack + frame.rc] = t0
							else
								addr @ptr, g_model_bin_buf
								t0 = mem64[stack + frame.sec + model_core.SectionDesc.byte_off]
								ptr += t0
								t0 = mem32[ptr + model_mat.MatSectionHeader.tex_ref_count]
								if t0 ~= 2 then
									t0 = 305
									mem64[stack + frame.rc] = t0
								else
									t1 = mem64[ptr + model_mat.MatSectionHeader.tex_refs_off]
									ptr += t1
									t0 = mem8[ptr + model_mat.TextureRef.uv_set_index]
									if t0 ~= 0 then
										t0 = 306
										mem64[stack + frame.rc] = t0
									end
									ptr += model_mat.TextureRef.SIZE
									t0 = mem8[ptr + model_mat.TextureRef.uv_set_index]
									if t0 ~= 0 then
										t0 = 307
										mem64[stack + frame.rc] = t0
									end
								end
							end
						end
					end
				end
			end

			// Import single-UV .model -> extra exists, uv4_ptr must be 0
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_rt_model_bin
				a1 = abi0.EditMesh.SIZE
				invoke mem.zero
				addr @a0, g_model_bin_buf
				a1 = mem64[stack + frame.model_bin_len]
				addr @a2, g_rt_model_bin
				invoke cmod.import_model_binary
				if r0 ~= 0 then
					t0 = 308
					mem64[stack + frame.rc] = t0
				else
					addr @ptr, g_rt_model_bin
					t0 = mem32[ptr + abi0.EditMesh.flags]
					t0 &= abi0.MESH_FLAG_HAS_EXTRA
					if t0 == 0 then
						t0 = 309
						mem64[stack + frame.rc] = t0
					else
						a0 = mem64[ptr + abi0.EditMesh.name_off]
						if a0 == 0 then
							t0 = 310
							mem64[stack + frame.rc] = t0
						else
							t0 = mem64[a0 + abi0.MeshExtra.uv4_ptr]
							if t0 ~= 0 then
								t0 = 311
								mem64[stack + frame.rc] = t0
							end
						end
					end
					addr @a0, g_rt_model_bin
					invoke em.free
				end
			end

			// Detach static extra from ma
			t0 = 0
			mem64[ma + abi0.EditMesh.name_off] = t0
			t0 = mem32[ma + abi0.EditMesh.flags]
			t0 &= ~abi0.MESH_FLAG_HAS_EXTRA
			mem32[ma + abi0.EditMesh.flags] = t0:32

			// ================================================================
			// Test 9b — Multi-UV mesh emits model_core.SEC_VEXTRA + uv_set_index 0..3
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @ptr, g_skin_extra
				addr @t0, g_uv4_data
				mem64[ptr + abi0.MeshExtra.uv4_ptr] = t0
				addr @t0, g_tex_src
				mem64[ptr + abi0.MeshExtra.tex_rgba] = t0
				t1 = 17
				mem32[ptr + abi0.MeshExtra.tex_w] = t1:32
				t1 = 11
				mem32[ptr + abi0.MeshExtra.tex_h] = t1:32
				a0 = ptr
				a0 += abi0.MeshExtra.tex_extra
				mem64[a0 + 0] = t0
				t1 = 17
				mem32[a0 + 8] = t1:32
				t1 = 11
				mem32[a0 + 12] = t1:32
				mem64[a0 + 24] = t0
				t1 = 17
				mem32[a0 + 32] = t1:32
				t1 = 11
				mem32[a0 + 36] = t1:32
				mem64[a0 + 48] = t0
				t1 = 17
				mem32[a0 + 56] = t1:32
				t1 = 11
				mem32[a0 + 60] = t1:32
				mem64[ma + abi0.EditMesh.name_off] = ptr
				t0 = mem32[ma + abi0.EditMesh.flags]
				t0 |= abi0.MESH_FLAG_HAS_EXTRA
				mem32[ma + abi0.EditMesh.flags] = t0:32

				a0 = bbp
				addr @a1, g_model_bin_buf
				movi @a2, 65536
				invoke bb.init
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke cmod.export_model
				if r0 ~= 0 then
					t0 = 320
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.model_bin_len] = r0
					if r0 == 0 then
						t0 = 321
						mem64[stack + frame.rc] = t0
					else
						addr @a0, g_model_bin_buf
						a1 = mem64[stack + frame.model_bin_len]
						addr @a2, g_scratch
						movi @a3, 262144
						invoke model_core.validate
						t0 = sext32(r0)
						if t0 ~= model_core.OK then
							t0 = 322
							mem64[stack + frame.rc] = t0
						else
							addr @a0, g_model_bin_buf
							a1 = mem64[stack + frame.model_bin_len]
							a2 = model_core.SEC_VEXTRA
							addr_stack @a3, frame.sec
							invoke model_core.find_section
							t0 = sext32(r0)
							if t0 ~= model_core.OK then
								t0 = 323
								mem64[stack + frame.rc] = t0
							else
								t0 = mem32[stack + frame.sec + model_core.SectionDesc.elem_stride]
								if t0 ~= 32 then
									t0 = 324
									mem64[stack + frame.rc] = t0
								end
								t0 = mem32[stack + frame.sec + model_core.SectionDesc.elem_count]
								if t0 ~= 8 then
									t0 = 325
									mem64[stack + frame.rc] = t0
								end
								t0 = mem64[stack + frame.sec + model_core.SectionDesc.byte_len]
								if t0 ~= 256 then
									t0 = 326
									mem64[stack + frame.rc] = t0
								end
								t0 = mem32[stack + frame.sec + model_core.SectionDesc.flags]
								t0 &= model_core.SEC_F_GPU_UPLOAD
								if t0 == 0 then
									t0 = 327
									mem64[stack + frame.rc] = t0
								end
								// Verify section bytes match g_uv4_data bit-identically
								addr @ptr, g_model_bin_buf
								t0 = mem64[stack + frame.sec + model_core.SectionDesc.byte_off]
								ptr += t0
								addr @a0, g_uv4_data
								idx = 0
								while idx <u 64 do
									a1 = idx
									a1 <<= 2
									a2 = ptr
									a2 += a1
									a3 = a0
									a3 += a1
									t0 = mem32[a2]
									t1 = mem32[a3]
									if t0 ~= t1 then
										t0 = 328
										mem64[stack + frame.rc] = t0
									end
									idx += 1
								end
							end
						end
					end
				end

				// MATS: 4 refs, LAYER_BLEND + MODULATE2X, uv_set_index 0..3
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					addr @a0, g_model_bin_buf
					a1 = mem64[stack + frame.model_bin_len]
					a2 = model_core.SEC_MATS
					addr_stack @a3, frame.sec
					invoke model_core.find_section
					t0 = sext32(r0)
					if t0 ~= model_core.OK then
						t0 = 329
						mem64[stack + frame.rc] = t0
					else
						addr @ptr, g_model_bin_buf
						t0 = mem64[stack + frame.sec + model_core.SectionDesc.byte_off]
						ptr += t0
						t0 = mem32[ptr + model_mat.MatSectionHeader.tex_ref_count]
						if t0 ~= 4 then
							t0 = 330
							mem64[stack + frame.rc] = t0
						else
							t1 = mem64[ptr + model_mat.MatSectionHeader.params_off]
							a0 = ptr
							a0 += t1
							t0 = mem32[a0 + model_mat.MaterialParams.material_flags]
							t1 = model_mat.MAT_F_LAYER_BLEND
							t1 |= model_mat.MAT_F_MODULATE2X
							t0 &= t1
							if t0 ~= t1 then
								t0 = 331
								mem64[stack + frame.rc] = t0
							end
							t1 = mem64[ptr + model_mat.MatSectionHeader.tex_refs_off]
							ptr += t1
							idx = 0
							while idx <u 4 do
								t0 = mem8[ptr + model_mat.TextureRef.uv_set_index]
								if t0 ~= idx then
									t0 = 332
									mem64[stack + frame.rc] = t0
								end
								ptr += model_mat.TextureRef.SIZE
								idx += 1
							end
						end
					end
				end

				// Import and verify uv4_ptr round-trips all 64 f32 values bit-identically
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					addr @a0, g_rt_model_bin
					a1 = abi0.EditMesh.SIZE
					invoke mem.zero
					addr @a0, g_model_bin_buf
					a1 = mem64[stack + frame.model_bin_len]
					addr @a2, g_rt_model_bin
					invoke cmod.import_model_binary
					if r0 ~= 0 then
						t0 = 333
						mem64[stack + frame.rc] = t0
					else
						addr @ptr, g_rt_model_bin
						t0 = mem32[ptr + abi0.EditMesh.flags]
						t0 &= abi0.MESH_FLAG_HAS_EXTRA
						if t0 == 0 then
							t0 = 334
							mem64[stack + frame.rc] = t0
						else
							a0 = mem64[ptr + abi0.EditMesh.name_off]
							if a0 == 0 then
								t0 = 335
								mem64[stack + frame.rc] = t0
							else
								a4 = mem64[a0 + abi0.MeshExtra.uv4_ptr]
								if a4 == 0 then
									t0 = 336
									mem64[stack + frame.rc] = t0
								else
									addr @a0, g_uv4_data
									idx = 0
									while idx <u 64 do
										a1 = idx
										a1 <<= 2
										a2 = a4
										a2 += a1
										a3 = a0
										a3 += a1
										t0 = mem32[a2]
										t1 = mem32[a3]
										if t0 ~= t1 then
											t0 = 337
											mem64[stack + frame.rc] = t0
										end
										idx += 1
									end
								end
							end
						end
						addr @a0, g_rt_model_bin
						invoke em.free
					end
				end

				// Detach static extra from ma
				t0 = 0
				mem64[ma + abi0.EditMesh.name_off] = t0
				t0 = mem32[ma + abi0.EditMesh.flags]
				t0 &= ~abi0.MESH_FLAG_HAS_EXTRA
				mem32[ma + abi0.EditMesh.flags] = t0:32
			end

			// ================================================================
			// Test 9c — Mixed 2-mesh scene replicates UV0 for mesh lacking uv4_ptr
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_skin_extra2
				a1 = abi0.MeshExtra.SIZE
				invoke mem.zero

				addr @a0, g_box2
				movi @a1, 0x3FA47AE147AE147B
				movi @a2, 0x3F9EB851EB851EB8
				movi @a3, 0x3F947AE147AE147B
				invoke em.make_box
				if r0 ~= 0 then
					t0 = 340
					mem64[stack + frame.rc] = t0
				else
					addr @a0, g_box2
					t0 = 0
					mem64[a0 + abi0.EditMesh.tri_tags] = t0

					// Mesh 1: UV0 only (uv4_ptr == 0)
					addr @ptr, g_skin_extra2
					addr @t0, g_uv_u
					mem64[ptr + abi0.MeshExtra.uv_u] = t0
					addr @t0, g_uv_v
					mem64[ptr + abi0.MeshExtra.uv_v] = t0
					addr @a0, g_box2
					mem64[a0 + abi0.EditMesh.name_off] = ptr
					t0 = mem32[a0 + abi0.EditMesh.flags]
					t0 |= abi0.MESH_FLAG_HAS_EXTRA
					mem32[a0 + abi0.EditMesh.flags] = t0:32

					// Mesh 0: UV4 (g_uv4_data)
					addr @ptr, g_skin_extra
					mem64[ma + abi0.EditMesh.name_off] = ptr
					t0 = mem32[ma + abi0.EditMesh.flags]
					t0 |= abi0.MESH_FLAG_HAS_EXTRA
					mem32[ma + abi0.EditMesh.flags] = t0:32

					mem64[arr] = ma
					addr @a0, g_box2
					a1 = arr
					a1 += 8
					mem64[a1] = a0

					a0 = bbp
					addr @a1, g_model_bin_buf
					movi @a2, 65536
					invoke bb.init
					a0 = arr
					a1 = 2
					a2 = bbp
					invoke cmod.export_model
					if r0 ~= 0 then
						t0 = 341
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.model_bin_len] = r0
						if r0 == 0 then
							t0 = 342
							mem64[stack + frame.rc] = t0
						else
							addr @a0, g_model_bin_buf
							a1 = mem64[stack + frame.model_bin_len]
							addr @a2, g_scratch
							movi @a3, 262144
							invoke model_core.validate
							t0 = sext32(r0)
							if t0 ~= model_core.OK then
								t0 = 343
								mem64[stack + frame.rc] = t0
							else
								addr @a0, g_model_bin_buf
								a1 = mem64[stack + frame.model_bin_len]
								a2 = model_core.SEC_VEXTRA
								addr_stack @a3, frame.sec
								invoke model_core.find_section
								t0 = sext32(r0)
								if t0 ~= model_core.OK then
									t0 = 344
									mem64[stack + frame.rc] = t0
								else
									t0 = mem32[stack + frame.sec + model_core.SectionDesc.elem_stride]
									if t0 ~= 32 then
										t0 = 345
										mem64[stack + frame.rc] = t0
									end
									t0 = mem32[stack + frame.sec + model_core.SectionDesc.elem_count]
									if t0 ~= 16 then
										t0 = 346
										mem64[stack + frame.rc] = t0
									end
									t0 = mem64[stack + frame.sec + model_core.SectionDesc.byte_len]
									if t0 ~= 512 then
										t0 = 347
										mem64[stack + frame.rc] = t0
									end
									addr @ptr, g_model_bin_buf
									t0 = mem64[stack + frame.sec + model_core.SectionDesc.byte_off]
									ptr += t0
									// Mesh 0 portion must match g_uv4_data
									addr @a0, g_uv4_data
									idx = 0
									while idx <u 64 do
										a1 = idx
										a1 <<= 2
										a2 = ptr
										a2 += a1
										a3 = a0
										a3 += a1
										t0 = mem32[a2]
										t1 = mem32[a3]
										if t0 ~= t1 then
											t0 = 348
											mem64[stack + frame.rc] = t0
										end
										idx += 1
									end
									// Mesh 1 portion at +256: [u,v,u,v,u,v,u,v] from g_uv_u/g_uv_v
									a0 = ptr
									a0 += 256
									idx = 0
									while idx <u 8 do
										t0 = idx
										t0 <<= 5
										a1 = a0
										a1 += t0
										a3 = 0
										while a3 <u 8 do
											t0 = a3
											t0 <<= 2
											a2 = a1
											a2 += t0
											t1 = idx
											t1 <<= 2
											t0 = a3
											t0 &= 1
											if t0 == 0 then
												addr @a4, g_uv_u
											else
												addr @a4, g_uv_v
											end
											a4 += t1
											t0 = mem32[a2]
											t1 = mem32[a4]
											if t0 ~= t1 then
												t0 = 349
												mem64[stack + frame.rc] = t0
											end
											a3 += 1
										end
										idx += 1
									end
								end
							end
						end
					end

					// Detach extras and free second box
					addr @a0, g_box2
					t0 = 0
					mem64[a0 + abi0.EditMesh.name_off] = t0
					t1 = mem32[a0 + abi0.EditMesh.flags]
					t1 &= ~abi0.MESH_FLAG_HAS_EXTRA
					mem32[a0 + abi0.EditMesh.flags] = t1:32
					invoke em.free
					t0 = 0
					mem64[ma + abi0.EditMesh.name_off] = t0
					t0 = mem32[ma + abi0.EditMesh.flags]
					t0 &= ~abi0.MESH_FLAG_HAS_EXTRA
					mem32[ma + abi0.EditMesh.flags] = t0:32
					t0 = 0
					a1 = arr
					a1 += 8
					mem64[a1] = t0
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv_base: u8[96], inv_rt: u8[96], pack_arch: u8[144], read_req: u8[48], pack_dir: u8[24], pack_blob: u8[72], pack_digest: u8[32], model_bin_len: u64, model_text_len: u64, tex_len: u64, pack_len: u64, out_w: u32, out_h: u32, dir_idx: u32, pack_bidx: u32, pack_badidx: u32, pad0: u32, rc: u64), align 16
			let ma @ abi.s0, arr @ abi.s1, bbp @ abi.s2, rtm @ abi.s3, idx @ abi.s4

			addr @rt, g_thread_ctx
			addr @ma, g_box
			addr @arr, g_mesh_arr
			addr @bbp, g_bb
			t0 = 0
			mem64[stack + frame.rc] = t0

			// ================================================================
			// Test 1 — MEX1 .model Round-Trip + REGI_ERR_CAP Fixed-Buffer Check
			// ================================================================
			// Build procedural EditMesh box (0.04m x 0.03m x 0.02m) with custom mat_rgba & mat_mr
			a0 = ma
			movi @a1, 0x3FA47AE147AE147B // 0.04
			movi @a2, 0x3F9EB851EB851EB8 // 0.03
			movi @a3, 0x3F947AE147AE147B // 0.02
			invoke em.make_box
			if r0 ~= 0 then
				t0 = 1
				mem64[stack + frame.rc] = t0
			end

			movi @t0, 0xFFD9AD8C         // RGBA = (140, 173, 217, 255)
			mem32[ma + abi0.EditMesh.mat_rgba] = t0:32
			movi @t0, 0x4000E666         // metallic=0.9 (0xE666), roughness=0.25 (0x4000)
			mem32[ma + abi0.EditMesh.mat_mr] = t0:32
			mem64[arr] = ma

			// Compute baseline MeshInvariants
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = ma
				addr_stack @a1, frame.inv_base
				invoke em.compute_invariants
				if r0 ~= 0 then
					t0 = 2
					mem64[stack + frame.rc] = t0
				end
			end

			// Export .model
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = bbp
				addr @a1, g_model_bin_buf
				movi @a2, 65536
				invoke bb.init
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke cmod.export_model
				if r0 ~= 0 then
					t0 = 3
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.model_bin_len] = r0
					if r0 == 0 then
						t0 = 4
						mem64[stack + frame.rc] = t0
					end
				end
			end

			// Validate .model via model_core.validate -> model_core.OK (0)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_model_bin_buf
				a1 = mem64[stack + frame.model_bin_len]
				addr @a2, g_scratch
				movi @a3, 262144
				invoke model_core.validate
				t0 = sext32(r0)
				if t0 ~= model_core.OK then
					t0 = 5
					mem64[stack + frame.rc] = t0
				end
			end

			// Import .model into fresh EditMesh & verify invariants + material parity
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @rtm, g_rt_model_bin
				a0 = rtm
				a1 = abi0.EditMesh.SIZE
				invoke mem.zero
				addr @a0, g_model_bin_buf
				a1 = mem64[stack + frame.model_bin_len]
				a2 = rtm
				invoke cmod.import_model
				if r0 ~= 0 then
					t0 = 6
					mem64[stack + frame.rc] = t0
				else
					a0 = rtm
					addr_stack @a1, frame.inv_rt
					invoke em.compute_invariants
					if r0 ~= 0 then
						t0 = 7
						mem64[stack + frame.rc] = t0
					else
						t0 = mem32[stack + frame.inv_rt + abi0.MeshInvariants.v_count]
						t1 = mem32[stack + frame.inv_base + abi0.MeshInvariants.v_count]
						if t0 ~= t1 then
							t0 = 8
							mem64[stack + frame.rc] = t0
						end
						t0 = mem32[stack + frame.inv_rt + abi0.MeshInvariants.f_count]
						t1 = mem32[stack + frame.inv_base + abi0.MeshInvariants.f_count]
						if t0 ~= t1 then
							t0 = 9
							mem64[stack + frame.rc] = t0
						end
						t0 = mem32[stack + frame.inv_rt + abi0.MeshInvariants.watertight]
						t1 = mem32[stack + frame.inv_base + abi0.MeshInvariants.watertight]
						if t0 ~= t1 then
							t0 = 10
							mem64[stack + frame.rc] = t0
						end
						if t0 ~= 1 then
							t0 = 11
							mem64[stack + frame.rc] = t0
						end
						t0 = mem32[rtm + abi0.EditMesh.mat_rgba]
						t1 = mem32[ma + abi0.EditMesh.mat_rgba]
						if t0 ~= t1 then
							t0 = 12
							mem64[stack + frame.rc] = t0
						end
						t0 = mem32[rtm + abi0.EditMesh.mat_mr]
						t1 = mem32[ma + abi0.EditMesh.mat_mr]
						if t0 ~= t1 then
							t0 = 13
							mem64[stack + frame.rc] = t0
						end
					end
					a0 = rtm
					invoke em.free
				end
			end

			// Verify fixed-buffer REGI_ERR_CAP (-7) when bb.flags == 0 and bb.cap == 64
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_small_bb
				addr @a1, g_small_buf
				a2 = 64
				invoke bb.init
				addr @t1, g_small_bb
				t0 = 0
				mem32[t1 + bb.ByteBuf.flags] = t0:32
				a0 = arr
				a1 = 1
				a2 = t1
				invoke cmod.export_model
				movi @t0, abi0.REGI_ERR_CAP
				if r0 ~= t0 then
					t0 = 14
					mem64[stack + frame.rc] = t0
				end
			end

			// ================================================================
			// Test 2 — MEX1 .model.txt Text Round-Trip
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = bbp
				addr @a1, g_model_text_buf
				movi @a2, 65536
				invoke bb.init
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke cmod.export_model_text
				if r0 ~= 0 then
					t0 = 15
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.model_text_len] = r0
					if r0 == 0 then
						t0 = 16
						mem64[stack + frame.rc] = t0
					end
				end
			end

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @rtm, g_rt_model_text
				a0 = rtm
				a1 = abi0.EditMesh.SIZE
				invoke mem.zero
				addr @a0, g_model_text_buf
				a1 = mem64[stack + frame.model_text_len]
				a2 = rtm
				invoke cmod.import_model
				if r0 ~= 0 then
					t0 = 17
					mem64[stack + frame.rc] = t0
				else
					t0 = mem32[rtm + abi0.EditMesh.vert_count]
					if t0 ~= 8 then
						t0 = 18
						mem64[stack + frame.rc] = t0
					end
					t0 = mem32[rtm + abi0.EditMesh.tri_count]
					if t0 ~= 12 then
						t0 = 18
						mem64[stack + frame.rc] = t0
					end
					t0 = mem32[rtm + abi0.EditMesh.mat_rgba]
					t1 = mem32[ma + abi0.EditMesh.mat_rgba]
					if t0 ~= t1 then
						t0 = 19
						mem64[stack + frame.rc] = t0
					end
					t0 = mem32[rtm + abi0.EditMesh.mat_mr]
					t1 = mem32[ma + abi0.EditMesh.mat_mr]
					a0 = t0
					a0 &= 0xFFFF
					a1 = t1
					a1 &= 0xFFFF
					a0 -= a1
					if a0 <s 0 then
						a0 = -a0
					end
					if a0 >u 64 then
						t0 = 20
						mem64[stack + frame.rc] = t0
					end
					a0 = t0
					a0 >>= 16
					a1 = t1
					a1 >>= 16
					a0 -= a1
					if a0 <s 0 then
						a0 = -a0
					end
					if a0 >u 64 then
						t0 = 20
						mem64[stack + frame.rc] = t0
					end
					a0 = rtm
					invoke em.free
				end
			end

			// ================================================================
			// Test 3 — TEX1 .texture Round-Trip (17x11 NPOT RGBA8 + textureless=1)
			// ================================================================
			// Build 17x11 checkerboard (187 pixels = 748 bytes)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @rtm, g_tex_src
				idx = 0
				while idx <u 187 do
					t0 = idx
					t0 &= 1
					if t0 == 0 then
						movi @t1, 0xFF2040E0
					else
						movi @t1, 0xC0D8A018
					end
					t0 = idx
					t0 <<= 2
					mem32[rtm + t0] = t1:32
					idx += 1
				end

				a0 = bbp
				addr @a1, g_tex_buf
				movi @a2, 65536
				invoke bb.init
				addr @a0, g_tex_src
				a1 = 17
				a2 = 11
				a3 = tex_core.CS_SRGB
				a4 = bbp
				invoke ctex.export_texture_rgba8
				if r0 ~= 0 then
					t0 = 21
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.tex_len] = r0
					if r0 == 0 then
						t0 = 22
						mem64[stack + frame.rc] = t0
					end
				end
			end

			// Validate .texture via tex_core.validate -> OK (0)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_tex_buf
				a1 = mem64[stack + frame.tex_len]
				addr @a2, g_scratch
				invoke tex_core.validate
				if r0 ~= tex_core.OK then
					t0 = 23
					mem64[stack + frame.rc] = t0
				end
			end

			// Import .texture & verify w == 17, h == 11, bit-exact 748-byte pixel equality
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_tex_dst
				movi @a1, 4096
				invoke mem.zero
				addr @a0, g_tex_buf
				a1 = mem64[stack + frame.tex_len]
				addr @a2, g_tex_dst
				movi @a3, 4096
				addr_stack @a4, frame.out_w
				addr_stack @a5, frame.out_h
				invoke ctex.import_texture_rgba8
				if r0 ~= 0 then
					t0 = 24
					mem64[stack + frame.rc] = t0
				else
					t0 = mem32[stack + frame.out_w]
					if t0 ~= 17 then
						t0 = 25
						mem64[stack + frame.rc] = t0
					end
					t0 = mem32[stack + frame.out_h]
					if t0 ~= 11 then
						t0 = 26
						mem64[stack + frame.rc] = t0
					end
					addr @a0, g_tex_src
					addr @a1, g_tex_dst
					movi @a2, 748
					invoke mem.eq
					if r0 ~= 1 then
						t0 = 27
						mem64[stack + frame.rc] = t0
					end
				end
			end

			// Verify ctex.export_texture_from_meshes returns 1 on textureless EditMesh
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = bbp
				invoke bb.reset
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke ctex.export_texture_from_meshes
				if r0 ~= 1 then
					t0 = 28
					mem64[stack + frame.rc] = t0
				end
			end

			// ================================================================
			// Test 4 — SPK1 .pack Bundle Round-Trip
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = bbp
				addr @a1, g_pack_buf
				movi @a2, 131072
				invoke bb.init
				addr @a0, g_model_bin_buf
				a1 = mem64[stack + frame.model_bin_len]
				a2 = arr
				a3 = 1
				a4 = bbp
				invoke cpack.export_pack_bundle
				if r0 ~= 0 then
					t0 = 29
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.pack_len] = r0
					if r0 == 0 then
						t0 = 30
						mem64[stack + frame.rc] = t0
					end
				end
			end

			// Validate .pack via pack_core.validate -> pack_core.OK (0)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_pack_buf
				a1 = mem64[stack + frame.pack_len]
				addr_stack @a2, frame.pack_arch
				addr @a3, g_scratch
				movi @a4, 262144
				invoke pack_core.validate
				t0 = sext32(r0)
				if t0 ~= pack_core.OK then
					t0 = 31
					mem64[stack + frame.rc] = t0
				end
			end

			// Locate "assets/scene.model" via pack_core.find -> pack_core.OK (0)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.pack_arch
				addr @a1, s_model_path
				a2 = 18
				addr_stack @a3, frame.dir_idx
				invoke pack_core.find
				t0 = sext32(r0)
				if t0 ~= pack_core.OK then
					t0 = 32
					mem64[stack + frame.rc] = t0
				end
			end

			// Extract payload via pack_core.read_range & verify exact byte identity with .model
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @rtm, frame.read_req
				a0 = rtm
				a1 = pack_core.ReadRange.SIZE
				invoke mem.zero

				t0 = mem32[stack + frame.dir_idx]
				mem32[rtm + pack_core.ReadRange.dir_idx] = t0:32
				t0 = 0
				mem64[rtm + pack_core.ReadRange.off] = t0
				addr @t0, g_pack_extract
				mem64[rtm + pack_core.ReadRange.dst] = t0
				t0 = mem64[stack + frame.model_bin_len]
				mem64[rtm + pack_core.ReadRange.len] = t0
				addr @t0, g_scratch
				mem64[rtm + pack_core.ReadRange.scratch] = t0
				movi @t0, 262144
				mem64[rtm + pack_core.ReadRange.scratch_cap] = t0

				addr_stack @a0, frame.pack_arch
				a1 = rtm
				invoke pack_core.read_range
				t0 = sext32(r0)
				if t0 ~= pack_core.OK then
					t0 = 33
					mem64[stack + frame.rc] = t0
				else
					addr @a0, g_pack_extract
					addr @a1, g_model_bin_buf
					a2 = mem64[stack + frame.model_bin_len]
					invoke mem.eq
					if r0 ~= 1 then
						t0 = 34
						mem64[stack + frame.rc] = t0
					end
				end
			end

			// Verify pack_core.find_blob_by_blake3 locates the model blob by BLAKE3 digest
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.pack_arch
				a1 = mem32[stack + frame.dir_idx]
				addr_stack @a2, frame.pack_dir
				invoke pack_core.get_dir
				t0 = sext32(r0)
				if t0 ~= pack_core.OK then
					t0 = 90
					mem64[stack + frame.rc] = t0
				else
					addr_stack @a0, frame.pack_arch
					a1 = mem32[stack + frame.pack_dir + pack_core.Entry.blob_index]
					addr_stack @a2, frame.pack_blob
					invoke pack_core.get_blob
					t0 = sext32(r0)
					if t0 ~= pack_core.OK then
						t0 = 91
						mem64[stack + frame.rc] = t0
					else
						addr_stack @a0, frame.pack_digest
						addr_stack @a1, frame.pack_blob
						a1 += pack_core.BlobEntry.blake3_256
						a2 = 32
						invoke mem.copy
						t0 = -1
						mem32[stack + frame.pack_bidx] = t0:32
						addr_stack @a0, frame.pack_arch
						addr_stack @a1, frame.pack_digest
						addr_stack @a2, frame.pack_bidx
						invoke pack_core.find_blob_by_blake3
						t0 = sext32(r0)
						if t0 ~= pack_core.OK then
							t0 = 92
							mem64[stack + frame.rc] = t0
						else
							t0 = mem32[stack + frame.pack_bidx]
							t1 = mem32[stack + frame.pack_dir + pack_core.Entry.blob_index]
							if t0 ~= t1 then
								t0 = 93
								mem64[stack + frame.rc] = t0
							else
								// Flip one digest byte -> not found (pack_core.ERR_NOT_FOUND)
								t0 = mem8[stack + frame.pack_digest]
								t0 ^= 0xFF
								mem8[stack + frame.pack_digest] = t0
								addr_stack @a0, frame.pack_arch
								addr_stack @a1, frame.pack_digest
								addr_stack @a2, frame.pack_badidx
								invoke pack_core.find_blob_by_blake3
								t0 = sext32(r0)
								t0 += 3 // pack_core.ERR_NOT_FOUND == -3
								if t0 ~= 0 then
									t0 = 94
									mem64[stack + frame.rc] = t0
								end
							end
						end
					end
				end
			end

			// ================================================================
			// Test 5 — Skeletal MEX1 .model Round-Trip (VSKIN + Extended SKEL IBMs & Bone Names)
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Zero static MeshExtra & skin buffers (skin_map_p == 0 so em.free won't munmap BSS)
				addr @a0, g_skin_extra
				a1 = abi0.MeshExtra.SIZE
				invoke mem.zero
				addr @a0, g_skin_joints
				a1 = 64
				invoke mem.zero
				addr @a0, g_skin_weights
				a1 = 128
				invoke mem.zero
				addr @a0, g_skin_ibms
				a1 = 128
				invoke mem.zero
				addr @a0, g_skin_names
				a1 = 64
				invoke mem.zero

				// Verts 0..3 -> bone 0 (weight 1.0); Verts 4..7 -> bone 1 (0.6) + bone 0 (0.4)
				addr @rtm, g_skin_joints
				addr @t1, g_skin_weights
				idx = 0
				while idx <u 8 do
					a0 = idx
					a0 <<= 3            // vi * 4 * 2 bytes (joints)
					a0 += rtm
					a1 = idx
					a1 <<= 4            // vi * 4 * 4 bytes (weights)
					a1 += t1
					if idx <u 4 then
						t0 = 0
						mem16[a0] = t0
						movi @t0, 0x3F800000 // 1.0f
						mem32[a1] = t0:32
					else
						t0 = 1
						mem16[a0] = t0
						t0 = 0
						mem16[a0 + 2] = t0
						movi @t0, 0x3F19999A // 0.6f (153/255)
						mem32[a1] = t0:32
						movi @t0, 0x3ECCCCCD // 0.4f (102/255)
						mem32[a1 + 4] = t0:32
					end
					idx += 1
				end

				// Non-identity IBMs for bone 0 and bone 1 (32 f32s = 128 bytes)
				addr @rtm, g_skin_ibms
				movi @t0, 0x3F800000 // 1.0f
				mem32[rtm + 0] = t0:32
				mem32[rtm + 20] = t0:32
				mem32[rtm + 40] = t0:32
				mem32[rtm + 60] = t0:32
				movi @t0, 0xBF000000 // -0.5f
				mem32[rtm + 48] = t0:32
				movi @t0, 0x3FA00000 // 1.25f
				mem32[rtm + 52] = t0:32
				movi @t0, 0xC0000000 // -2.0f
				mem32[rtm + 56] = t0:32

				movi @t0, 0x3F000000 // 0.5f
				mem32[rtm + 64] = t0:32
				movi @t0, 0x40000000 // 2.0f
				mem32[rtm + 84] = t0:32
				movi @t0, 0xBF800000 // -1.0f
				mem32[rtm + 104] = t0:32
				movi @t0, 0x3F800000 // 1.0f
				mem32[rtm + 124] = t0:32
				movi @t0, 0x40600000 // 3.5f
				mem32[rtm + 112] = t0:32
				movi @t0, 0xBE800000 // -0.25f
				mem32[rtm + 116] = t0:32
				movi @t0, 0x3F400000 // 0.75f
				mem32[rtm + 120] = t0:32

				// Bone names: "root" at +0, "tip" at +32
				addr @a0, g_skin_names
				addr @a1, s_bone_root
				a2 = 5
				invoke mem.copy
				addr @a0, g_skin_names
				a0 += 32
				addr @a1, s_bone_tip
				a2 = 4
				invoke mem.copy

				// Wire g_skin_extra onto ma
				addr @rtm, g_skin_extra
				addr @t0, g_skin_joints
				mem64[rtm + abi0.MeshExtra.joints] = t0
				addr @t0, g_skin_weights
				mem64[rtm + abi0.MeshExtra.weights] = t0
				addr @t0, g_skin_ibms
				mem64[rtm + abi0.MeshExtra.ibms] = t0
				addr @t0, g_skin_names
				mem64[rtm + abi0.MeshExtra.bone_names] = t0
				t0 = 2
				mem32[rtm + abi0.MeshExtra.joint_count] = t0:32
				t0 = 8
				mem32[rtm + abi0.MeshExtra.vert_count] = t0:32
				t0 = -1
				mem32[rtm + abi0.MeshExtra.attach_bone_idx] = t0:32

				mem64[ma + abi0.EditMesh.name_off] = rtm
				t0 = mem32[ma + abi0.EditMesh.flags]
				t0 |= abi0.MESH_FLAG_HAS_EXTRA
				mem32[ma + abi0.EditMesh.flags] = t0:32

				// Export skinned .model
				a0 = bbp
				addr @a1, g_model_bin_buf
				movi @a2, 65536
				invoke bb.init
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke cmod.export_model
				if r0 ~= 0 then
					t0 = 35
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.model_bin_len] = r0
					if r0 == 0 then
						t0 = 36
						mem64[stack + frame.rc] = t0
					end
				end

				// Validate skinned .model
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					addr @a0, g_model_bin_buf
					a1 = mem64[stack + frame.model_bin_len]
					addr @a2, g_scratch
					movi @a3, 262144
					invoke model_core.validate
					t0 = sext32(r0)
					if t0 ~= model_core.OK then
						t0 = 37
						mem64[stack + frame.rc] = t0
					end
				end

				// Import skinned .model & verify joint_count, joints, weights, IBMs, bone_names, joint_map
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					addr @rtm, g_rt_skin
					a0 = rtm
					a1 = abi0.EditMesh.SIZE
					invoke mem.zero
					addr @a0, g_model_bin_buf
					a1 = mem64[stack + frame.model_bin_len]
					a2 = rtm
					invoke cmod.import_model_binary
					if r0 ~= 0 then
						t0 = 38
						mem64[stack + frame.rc] = t0
					else
						t0 = mem32[rtm + abi0.EditMesh.flags]
						t0 &= abi0.MESH_FLAG_HAS_EXTRA
						if t0 == 0 then
							t0 = 39
							mem64[stack + frame.rc] = t0
						end
						idx = mem64[rtm + abi0.EditMesh.name_off]
						if idx == 0 then
							t0 = 40
							mem64[stack + frame.rc] = t0
						end
						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							t0 = mem32[idx + abi0.MeshExtra.joint_count]
							if t0 ~= 2 then
								t0 = 41
								mem64[stack + frame.rc] = t0
							end
						end
						// Verify vertex 0 & vertex 4 joints and weights
						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							a0 = mem64[idx + abi0.MeshExtra.joints]
							a1 = mem64[idx + abi0.MeshExtra.weights]
							if a0 == 0 then
								t0 = 42
								mem64[stack + frame.rc] = t0
							elseif a1 == 0 then
								t0 = 42
								mem64[stack + frame.rc] = t0
							else
								t0 = mem16[a0 + 0]
								if t0 ~= 0 then
									t0 = 43
									mem64[stack + frame.rc] = t0
								end
								t0 = mem32[a1 + 0]
								movi @t1, 0x3F800000
								if t0 ~= t1 then
									t0 = 44
									mem64[stack + frame.rc] = t0
								end
								t0 = mem16[a0 + 32]
								if t0 ~= 1 then
									t0 = 45
									mem64[stack + frame.rc] = t0
								end
								t0 = mem16[a0 + 34]
								if t0 ~= 0 then
									t0 = 45
									mem64[stack + frame.rc] = t0
								end
								t0 = mem32[a1 + 64]
								movi @t1, 0x3F19999A
								if t0 ~= t1 then
									t0 = 46
									mem64[stack + frame.rc] = t0
								end
								t0 = mem32[a1 + 68]
								movi @t1, 0x3ECCCCCD
								if t0 ~= t1 then
									t0 = 46
									mem64[stack + frame.rc] = t0
								end
							end
						end
						// Verify bit-exact IBMs (all 32 f32s = 128 bytes)
						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							a0 = mem64[idx + abi0.MeshExtra.ibms]
							if a0 == 0 then
								t0 = 47
								mem64[stack + frame.rc] = t0
							else
								addr @a1, g_skin_ibms
								a2 = 128
								invoke mem.eq
								if r0 ~= 1 then
									t0 = 48
									mem64[stack + frame.rc] = t0
								end
							end
						end
						// Verify bone names "root\0" and "tip\0"
						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							a0 = mem64[idx + abi0.MeshExtra.bone_names]
							if a0 == 0 then
								t0 = 49
								mem64[stack + frame.rc] = t0
							else
								addr @a1, s_bone_root
								a2 = 5
								invoke mem.eq
								if r0 ~= 1 then
									t0 = 50
									mem64[stack + frame.rc] = t0
								end
								a0 = mem64[idx + abi0.MeshExtra.bone_names]
								a0 += 32
								addr @a1, s_bone_tip
								a2 = 4
								invoke mem.eq
								if r0 ~= 1 then
									t0 = 51
									mem64[stack + frame.rc] = t0
								end
							end
						end
						// Verify joint_map initialized to -1
						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							a0 = mem64[idx + abi0.MeshExtra.joint_map]
							if a0 == 0 then
								t0 = 52
								mem64[stack + frame.rc] = t0
							else
								t0 = mem32[a0 + 0]
								movi @t1, 0xFFFFFFFF
								if t0 ~= t1 then
									t0 = 53
									mem64[stack + frame.rc] = t0
								end
								t0 = mem32[a0 + 4]
								if t0 ~= t1 then
									t0 = 53
									mem64[stack + frame.rc] = t0
								end
							end
						end
						a0 = rtm
						invoke em.free
					end
				end

				// Detach static BSS g_skin_extra from ma before em.free
				t0 = 0
				mem64[ma + abi0.EditMesh.name_off] = t0
				t0 = mem32[ma + abi0.EditMesh.flags]
				t0 &= ~abi0.MESH_FLAG_HAS_EXTRA
				mem32[ma + abi0.EditMesh.flags] = t0:32
			end

			// ================================================================
			// Test 6 — Native GPU Block Compression Round-Trip (BC1, BC3, BC5, BC7, ASTC_4X4)
			// ================================================================
			// 6a: Smooth 17x11 NPOT opaque gradient -> BC1 (120 B), BC7 (240 B), ASTC_4X4 (240 B)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @rtm, g_tex_src
				idx = 0
				a2 = 0
				while a2 <u 11 do
					a3 = 0
					while a3 <u 17 do
						a5 = idx
						a5 <<= 2
						a5 += rtm
						t0 = a3
						a1 = 14
						t0 *= a1                // R = x * 14 (0..224)
						t1 = a2
						a1 = 22
						t1 *= a1                // G = y * 22 (0..220)
						a4 = a3
						a1 = 5
						a4 *= a1
						a4 += 100               // B = 100 + x * 5 (100..180)
						mem8[a5] = t0
						mem8[a5 + 1] = t1
						mem8[a5 + 2] = a4
						t0 = 255
						mem8[a5 + 3] = t0
						idx += 1
						a3 += 1
					end
					a2 += 1
				end

				// BC1: 5x3 blocks * 8 B = 120 B
				addr @a0, g_tex_src
				a1 = tex_core.FMT_BC1
				a2 = tex_mip.SRGB_ALBEDO
				a3 = 120
				a4 = 0
				invoke _verify_gpu_tex
				if r0 ~= 0 then
					mem64[stack + frame.rc] = r0
				end

				// BC7: 5x3 blocks * 16 B = 240 B
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					addr @a0, g_tex_src
					a1 = tex_core.FMT_BC7
					a2 = tex_mip.SRGB_ALBEDO
					a3 = 240
					a4 = 0
					invoke _verify_gpu_tex
					if r0 ~= 0 then
						r0 += 20
						mem64[stack + frame.rc] = r0
					end
				end

				// ASTC_4X4: 5x3 blocks * 16 B = 240 B
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					addr @a0, g_tex_src
					a1 = tex_core.FMT_ASTC_4X4
					a2 = tex_mip.SRGB_ALBEDO
					a3 = 240
					a4 = 0
					invoke _verify_gpu_tex
					if r0 ~= 0 then
						r0 += 40
						mem64[stack + frame.rc] = r0
					end
				end
			end

			// 6b: 17x11 NPOT foliage cutout -> BC3 + ALPHA_COVERAGE (240 B)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @rtm, g_tex_src
				idx = 0
				a2 = 0
				while a2 <u 11 do
					a3 = 0
					while a3 <u 17 do
						a5 = idx
						a5 <<= 2
						a5 += rtm
						t0 = 40
						mem8[a5] = t0
						t0 = 160
						mem8[a5 + 1] = t0
						t0 = 48
						mem8[a5 + 2] = t0
						if a3 <u 9 then
							t0 = 255
						else
							t0 = 0
						end
						mem8[a5 + 3] = t0
						idx += 1
						a3 += 1
					end
					a2 += 1
				end

				addr @a0, g_tex_src
				a1 = tex_core.FMT_BC3
				a2 = tex_mip.ALPHA_COVERAGE
				a3 = 240
				a4 = 0
				invoke _verify_gpu_tex
				if r0 ~= 0 then
					r0 += 60
					mem64[stack + frame.rc] = r0
				end
			end

			// 6c: 17x11 NPOT tangent-space normal map -> BC5 + NORMAL + tex_core.CS_LINEAR (240 B)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @rtm, g_tex_src
				idx = 0
				a2 = 0
				while a2 <u 11 do
					a3 = 0
					while a3 <u 17 do
						a5 = idx
						a5 <<= 2
						a5 += rtm
						t0 = a3
						a1 = 3
						t0 *= a1
						t0 += 104               // Nx in [104..152]
						t1 = a2
						t1 <<= 2
						t1 += 108               // Ny in [108..148]
						mem8[a5] = t0
						mem8[a5 + 1] = t1
						t0 = 252
						mem8[a5 + 2] = t0
						t0 = 255
						mem8[a5 + 3] = t0
						idx += 1
						a3 += 1
					end
					a2 += 1
				end

				addr @a0, g_tex_src
				a1 = tex_core.FMT_BC5
				a2 = tex_mip.NORMAL
				a3 = 240
				a4 = 1
				invoke _verify_gpu_tex
				if r0 ~= 0 then
					r0 += 80
					mem64[stack + frame.rc] = r0
				end
			end

			// 6d: 17x11 NPOT linear blend mask -> BC4 + LINEAR + tex_core.CS_LINEAR (120 B)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @rtm, g_tex_src
				idx = 0
				a2 = 0
				while a2 <u 11 do
					a3 = 0
					while a3 <u 17 do
						a5 = idx
						a5 <<= 2
						a5 += rtm
						t0 = a3
						a1 = 15
						t0 *= a1                // R = x * 15 (0..240)
						mem8[a5] = t0
						mem8[a5 + 1] = t0
						mem8[a5 + 2] = t0
						t0 = 255
						mem8[a5 + 3] = t0
						idx += 1
						a3 += 1
					end
					a2 += 1
				end

				addr @a0, g_tex_src
				a1 = tex_core.FMT_BC4
				a2 = tex_mip.LINEAR
				a3 = 120
				a4 = 2
				invoke _verify_gpu_tex
				if r0 ~= 0 then
					r0 += 100
					mem64[stack + frame.rc] = r0
				end
			end

			// ================================================================
			// Test 7 — Multi-Layer Blend Material (model_mat.MAT_F_LAYER_BLEND | model_mat.MAT_F_MODULATE2X) + pack
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_skin_extra
				a1 = abi0.MeshExtra.SIZE
				invoke mem.zero
				addr @rtm, g_skin_extra
				addr @t0, g_tex_src
				mem64[rtm + abi0.MeshExtra.tex_rgba] = t0
				t1 = 17
				mem32[rtm + abi0.MeshExtra.tex_w] = t1:32
				t1 = 11
				mem32[rtm + abi0.MeshExtra.tex_h] = t1:32
				// Populate tex_extra[0..2] (3 slots * 24 B at offset 192)
				a0 = rtm
				a0 += abi0.MeshExtra.tex_extra
				mem64[a0 + 0] = t0
				t1 = 17
				mem32[a0 + 8] = t1:32
				t1 = 11
				mem32[a0 + 12] = t1:32
				mem64[a0 + 24] = t0
				t1 = 17
				mem32[a0 + 32] = t1:32
				t1 = 11
				mem32[a0 + 36] = t1:32
				mem64[a0 + 48] = t0
				t1 = 17
				mem32[a0 + 56] = t1:32
				t1 = 11
				mem32[a0 + 60] = t1:32

				mem64[ma + abi0.EditMesh.name_off] = rtm
				t0 = mem32[ma + abi0.EditMesh.flags]
				t0 |= abi0.MESH_FLAG_HAS_EXTRA
				mem32[ma + abi0.EditMesh.flags] = t0:32

				// Export .model & validate
				a0 = bbp
				addr @a1, g_model_bin_buf
				movi @a2, 65536
				invoke bb.init
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke cmod.export_model
				if r0 ~= 0 then
					t0 = 190
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.model_bin_len] = r0
					addr @a0, g_model_bin_buf
					a1 = mem64[stack + frame.model_bin_len]
					addr @a2, g_scratch
					movi @a3, 262144
					invoke model_core.validate
					t0 = sext32(r0)
					if t0 ~= model_core.OK then
						t0 = 191
						mem64[stack + frame.rc] = t0
					else
						// Find model_core.SEC_MATS and check tex_ref_count == 4 and material_flags has LAYER_BLEND | MODULATE2X
						addr @a0, g_model_bin_buf
						a1 = mem64[stack + frame.model_bin_len]
						a2 = model_core.SEC_MATS
						addr_stack @a3, frame.read_req
						invoke model_core.find_section
						t0 = sext32(r0)
						if t0 ~= model_core.OK then
							t0 = 192
							mem64[stack + frame.rc] = t0
						else
							addr @rtm, g_model_bin_buf
							t0 = mem64[stack + frame.read_req + model_core.SectionDesc.byte_off]
							rtm += t0
							t0 = mem32[rtm + model_mat.MatSectionHeader.tex_ref_count]
							if t0 ~= 4 then
								t0 = 193
								mem64[stack + frame.rc] = t0
							else
								t0 = mem64[rtm + model_mat.MatSectionHeader.params_off]
								rtm += t0
								t0 = mem32[rtm + model_mat.MaterialParams.material_flags]
								t1 = model_mat.MAT_F_LAYER_BLEND
								t1 |= model_mat.MAT_F_MODULATE2X
								t0 &= t1
								if t0 ~= t1 then
									t0 = 194
									mem64[stack + frame.rc] = t0
								end
							end
						end
					end
				end

				// Export SPK bundle and verify blend_layer1.texture, blend_mask.texture, detail_overlay.texture exist
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = bbp
					addr @a1, g_pack_buf
					movi @a2, 131072
					invoke bb.init
					addr @a0, g_model_bin_buf
					a1 = mem64[stack + frame.model_bin_len]
					a2 = arr
					a3 = 1
					a4 = bbp
					invoke cpack.export_pack_bundle
					if r0 ~= 0 then
						t0 = 195
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.pack_len] = r0
						addr @a0, g_pack_buf
						a1 = mem64[stack + frame.pack_len]
						addr_stack @a2, frame.pack_arch
						addr @a3, g_scratch
						movi @a4, 262144
						invoke pack_core.validate
						t0 = sext32(r0)
						if t0 ~= pack_core.OK then
							t0 = 196
							mem64[stack + frame.rc] = t0
						else
							addr_stack @a0, frame.pack_arch
							addr @a1, s_blend_mask_path
							a2 = 25
							addr_stack @a3, frame.dir_idx
							invoke pack_core.find
							t0 = sext32(r0)
							if t0 ~= pack_core.OK then
								t0 = 197
								mem64[stack + frame.rc] = t0
							end
						end
					end
				end

				// Detach static BSS g_skin_extra from ma before em.free
				t0 = 0
				mem64[ma + abi0.EditMesh.name_off] = t0
				t0 = mem32[ma + abi0.EditMesh.flags]
				t0 &= ~abi0.MESH_FLAG_HAS_EXTRA
				mem32[ma + abi0.EditMesh.flags] = t0:32
			end

			// ================================================================
			// Test 8 — Multi-Material tri_tags Bucketing & Round-Trip (Issue #3)
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = ma
				a1 = arr
				a2 = bbp
				invoke _test_multi_mat_tri_tags
				if r0 ~= 0 then
					mem64[stack + frame.rc] = r0
				end
			end

			// ================================================================
			// Test 9 — Multi-UV (model_core.SEC_VEXTRA) & Layered uv_set_index (Issue #5 Stream A)
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = ma
				a1 = arr
				a2 = bbp
				invoke _test_model_vextra
				if r0 ~= 0 then
					mem64[stack + frame.rc] = r0
				end
			end

			a0 = ma
			invoke em.free

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = 1
				addr @a1, s_pass
				addr @a2, s_pass_end
				a2 -= a1
				invoke linux.write_all
				r0 = 0
			else
				r0 = t0
			end
		end
		ret
	end

emit mem.text
emit linux.text
emit vm.text
emit fb.text
emit m3d.text
emit bb.text
emit blake3.text
emit crc32c.text
emit lz4.text
emit zstd.text
emit corphish.text
emit fm.text
emit em.text
emit model_core.text
emit model_mat.text
emit model_text.text
emit tex_core.text
emit tex_mip.text
emit tex_codec.text
emit pack_core.text
emit cmod.text
emit ctex.text
emit cpack.text

align 0x1000
rx_end:

ro_start:
s_model_path:      byte "assets/scene.model", 0
s_blend_mask_path: byte "assets/blend_mask.texture", 0
s_bone_root:       byte "root", 0
s_bone_tip:        byte "tip", 0
s_pass:            byte "PASS: test_model_texture_pack (MEX1 .model + REGI_ERR_CAP, MEX1 .model.txt text, TEX1 17x11 NPOT + textureless=1, SPK1 bundle extract, MEX1 skeletal VSKIN+SKEL, GPU BC1/BC3/BC4/BC5/BC7/ASTC_4X4, Multi-Layer Blend, Multi-Mat tri_tags, Multi-UV VEXTRA)\n"
s_pass_end:

emit corphish.rodata
emit model_text.rodata
emit cmod.rodata
emit cpack.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_thread_ctx:  reserve abi0.ThreadContext, align=64
g_box:         reserve abi0.EditMesh, align=8
g_box2:        reserve abi0.EditMesh, align=8
g_rt_model_bin:     reserve abi0.EditMesh, align=8
g_rt_model_text:     reserve abi0.EditMesh, align=8
g_rt_skin:     reserve abi0.EditMesh, align=8
g_skin_extra:  reserve abi0.MeshExtra, align=16
g_skin_extra2: reserve abi0.MeshExtra, align=16
g_uv_u:        reserve u32[8], align=16
g_uv_v:        reserve u32[8], align=16
g_uv4_data:    reserve u32[64], align=16
g_skin_joints: reserve u16[32], align=16
g_skin_weights: reserve u32[32], align=16
g_skin_ibms:   reserve u32[32], align=16
g_skin_names:  reserve u8[64], align=16
g_mesh_arr:    reserve u64[4], align=8
g_bb:          reserve bb.ByteBuf, align=8
g_small_bb:    reserve bb.ByteBuf, align=8
g_small_buf:   reserve u8[64], align=16
g_model_bin_buf:    reserve u8[65536], align=16
g_model_text_buf:    reserve u8[65536], align=16
g_tex_src:     reserve u8[1024], align=16
g_tex_dst:     reserve u8[4096], align=16
g_tex_buf:     reserve u8[65536], align=16
g_pack_buf:     reserve u8[131072], align=16
g_pack_extract: reserve u8[65536], align=16
g_scratch:     reserve u8[262144], align=64
mem_end:
end
