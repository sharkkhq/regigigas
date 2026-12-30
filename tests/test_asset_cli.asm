// tests/test_asset_cli.asm — Dual-Arch Verification of Regigigas Native Asset Pipeline
// Tests:
//   1. Image (PNG & QOI) -> TEX1 (BC7+ZSTD and RGBA8+LZ4) via std/image/* + codec_texture
//   2. TOML Manifest -> Semantic SPK1 Archive (3 entries, content-addressed dedup, LZ4 + ZSTD)
//   3. Corphish (CRPH) Multi-Tier File & Buffer Compression / Decompression (TIER_VICE_GRIP + FACADE_AUTO)

org 0x400000

import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as lfs
import "std/os/vm.asm" as vm
import "std/ds/bytebuf.asm" as bb
import "std/crypto/blake3.hydro" as blake3
import "std/compress/lz4.hydro" as lz4
import "std/compress/zstd.hydro" as zstd
import "std/compress/deflate.hydro" as deflate
import "std/compress/corphish.hydro" as corphish
import "std/image/texture.hydro" as tex_core
import "std/image/texture_mip.hydro" as tex_mip
import "std/image/texture_codec.hydro" as tex_codec
import "std/image/jpeg_core.hydro" as gjpeg
import "std/parse/riff.hydro" as riff
import "std/parse/tiff_ifd.hydro" as tif
import "std/storage/pack.hydro" as pack_core
import "std/image/types.asm" as it
import "std/image/pixel.hydro" as px
import "std/image/vp8.hydro" as vp8
import "std/image/png.hydro" as png
import "std/image/jpeg.hydro" as jpeg
import "std/image/webp.hydro" as webp
import "std/image/bmp.hydro" as bmp
import "std/image/tga.hydro" as tga
import "std/image/qoi.hydro" as qoi
import "l6_io/codec_texture.hydro" as ctex
import "l6_io/codec_dds.hydro" as cdds
import "l6_io/asset_cli.hydro" as acli

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract _fmt_u64_dec
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _join_path
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _verify_pack_entry
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// _fmt_u64_dec(arg0=dst, arg1=val) -> ret0=bytes_written (hex encoding of pid, portable zero-div)
align 4
_fmt_u64_dec:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.s0, abi.s1, abi.s2, locals(digs: u8[24]), align 16
			let dst @ abi.s0, v @ abi.s1, cnt @ abi.s2
			dst = a0
			v = a1
			cnt = 0
			if v == 0 then
				t0 = 48
				mem8[dst] = t0
				r0 = 1
			else
				while v >u 0 do
					t1 = v
					t1 &= 15
					if t1 <u 10 then
						t1 += 48
					else
						t1 += 87
					end
					addr_stack @r0, frame.digs
					mem8[r0 + cnt] = t1
					cnt += 1
					v >>= 4
				end
				r0 = 0
				while cnt >u 0 do
					cnt -= 1
					addr_stack @t0, frame.digs
					t1 = mem8[t0 + cnt]
					mem8[dst + r0] = t1
					r0 += 1
				end
			end
		end
		ret
	end

// _join_path(arg0=dst, arg1=base_ptr, arg2=base_len, arg3=rel_cstr) -> ret0=dst
align 4
_join_path:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let dst @ abi.s0, blen @ abi.s1, rel @ abi.s2
			dst = a0
			blen = a2
			rel = a3
			invoke mem.copy
			t0 = 47 // '/'
			mem8[dst + blen] = t0
			blen += 1
			t1 = 0
			repeat
				t0 = mem8[rel + t1]
				mem8[dst + blen] = t0
				blen += 1
				t1 += 1
			until t0 == 0
			r0 = dst
		end
		ret
	end

// _verify_pack_entry(arg0=*arch, arg1=path_ptr, arg2=path_len, arg3=exp_ptr, arg4=exp_len) -> ret0=0 ok | !=0 err
align 4
_verify_pack_entry:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(dir_idx: u32, pad0: u32, read_req: u8[48]), align 16
			let archp @ abi.s0, exp_p @ abi.s1, exp_l @ abi.s2
			archp = a0
			exp_p = a3
			exp_l = a4
			addr_stack @a3, frame.dir_idx
			invoke pack_core.find
			t0 = sext32(r0)
			if t0 ~= pack_core.OK then
				r0 = 1
			else
				addr_stack @a0, frame.read_req
				a1 = pack_core.ReadRange.SIZE
				invoke mem.zero
				t0 = mem32[stack + frame.dir_idx]
				mem32[stack + frame.read_req + pack_core.ReadRange.dir_idx] = t0:32
				t0 = 0
				mem64[stack + frame.read_req + pack_core.ReadRange.off] = t0
				addr @t0, g_pack_ext
				mem64[stack + frame.read_req + pack_core.ReadRange.dst] = t0
				mem64[stack + frame.read_req + pack_core.ReadRange.len] = exp_l
				addr @t0, g_scratch
				mem64[stack + frame.read_req + pack_core.ReadRange.scratch] = t0
				movi @t0, 262144
				mem64[stack + frame.read_req + pack_core.ReadRange.scratch_cap] = t0

				a0 = archp
				addr_stack @a1, frame.read_req
				invoke pack_core.read_range
				t0 = sext32(r0)
				if t0 ~= pack_core.OK then
					r0 = 2
				else
					addr @a0, g_pack_ext
					a1 = exp_p
					a2 = exp_l
					invoke mem.eq
					if r0 ~= 1 then
						r0 = 3
					else
						r0 = 0
					end
				end
			end
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(enc_desc: u8[80], out_bytes: u64, out_w: u32, out_h: u32, tex_hdr: u8[128], tex_desc: u8[32], pack_arch: u8[144], bc7_len: u64, pack_len: u64, dir_len: u64, rc: u64), align 16
			let dirp @ abi.s0, idx @ abi.s1, p0 @ abi.s2, p1 @ abi.s3

			t0 = 0
			mem64[stack + frame.rc] = t0

			// Ensure /tmp/opencode exists & create /tmp/opencode/test_asset_cli_<pid>
			addr @a0, s_tmp_root
			movi @a1, 0x1ED // 0755
			invoke lfs.mkdir

			invoke linux.getpid
			p0 = r0
			addr @dirp, g_dir_path
			a0 = dirp
			addr @a1, s_dir_prefix
			addr @a2, s_dir_prefix_end
			a2 -= a1
			p1 = a2
			invoke mem.copy
			a0 = dirp
			a0 += p1
			a1 = p0
			invoke _fmt_u64_dec
			p1 += r0
			t0 = 0
			mem8[dirp + p1] = t0
			mem64[stack + frame.dir_len] = p1

			a0 = dirp
			movi @a1, 0x1ED
			invoke lfs.mkdir

			// ================================================================
			// Test 1 — Synthetic 32x32 RGBA8 Checkerboard -> PNG & QOI -> TEX1
			// ================================================================
			addr @p0, g_rgba_src
			idx = 0
			while idx <u 1024 do
				t0 = idx
				t0 >>= 5 // y = idx / 32
				t1 = idx
				t1 &= 31 // x = idx % 32
				t0 >>= 2
				t1 >>= 2
				t0 ^= t1
				t0 &= 1
				if t0 == 0 then
					movi @t1, 0xFF3080F0 // bright sky blue
				else
					movi @t1, 0xFFE86020 // warm orange
				end
				t0 = idx
				t0 <<= 2
				mem32[p0 + t0] = t1:32
				idx += 1
			end

			// 1a. Encode PNG via std/image/png.asm & write <dir>/checker.png
			addr_stack @a0, frame.enc_desc
			a1 = it.EncodeDesc.SIZE
			invoke mem.zero
			addr @t0, g_rgba_src
			mem64[stack + frame.enc_desc + it.EncodeDesc.src] = t0
			addr @t0, g_img_buf
			mem64[stack + frame.enc_desc + it.EncodeDesc.dst] = t0
			movi @t0, 65536
			mem64[stack + frame.enc_desc + it.EncodeDesc.dst_capacity] = t0
			addr @t0, g_scratch
			mem64[stack + frame.enc_desc + it.EncodeDesc.scratch_ptr] = t0
			movi @t0, 262144
			mem64[stack + frame.enc_desc + it.EncodeDesc.scratch_len] = t0
			addr_stack @t0, frame.out_bytes
			mem64[stack + frame.enc_desc + it.EncodeDesc.out_bytes] = t0
			t0 = 32
			mem32[stack + frame.enc_desc + it.EncodeDesc.width] = t0:32
			mem32[stack + frame.enc_desc + it.EncodeDesc.height] = t0:32
			t0 = 128
			mem32[stack + frame.enc_desc + it.EncodeDesc.stride_bytes] = t0:32
			t0 = it.FMT_RGBA8
			mem32[stack + frame.enc_desc + it.EncodeDesc.src_format] = t0:32

			addr_stack @a0, frame.enc_desc
			invoke png.encode
			t0 = sext32(r0)
			if t0 ~= it.OK then
				t0 = 10
				mem64[stack + frame.rc] = t0
			end

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_a
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_checker_png
				invoke _join_path
				a0 := r0
				addr @a1, g_img_buf
				a2 = mem64[stack + frame.out_bytes]
				invoke lfs.write_file_all
				if r0 <s 0 then
					t0 = 11
					mem64[stack + frame.rc] = t0
				end
			end

			// 1b. Convert checker.png -> checker_bc7.texture (BC7 + SRGB + ZSTD)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_b
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_checker_bc7
				invoke _join_path
				addr @a0, g_path_a
				addr @a1, g_path_b
				a2 = tex_core.FMT_BC7
				a3 = tex_core.CS_SRGB
				a4 = tex_mip.SRGB_ALBEDO
				a5 = 3 // ZSTD
				invoke acli.convert_image_to_texture
				if r0 ~= 0 then
					t0 = 12
					mem64[stack + frame.rc] = t0
				end
			end

			// 1c. Read checker_bc7.texture & decode back via ctex.import_texture_rgba8
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_b
				addr @a1, g_bc7_buf
				movi @a2, 65536
				invoke lfs.read_file_buf
				if r0 <=s 0 then
					t0 = 13
					mem64[stack + frame.rc] = t0
				else
					mem64[stack + frame.bc7_len] = r0
					addr @a0, g_rgba_dst
					movi @a1, 4096
					invoke mem.zero
					addr @a0, g_bc7_buf
					a1 = mem64[stack + frame.bc7_len]
					addr @a2, g_rgba_dst
					movi @a3, 4096
					addr_stack @a4, frame.out_w
					addr_stack @a5, frame.out_h
					invoke ctex.import_texture_rgba8
					if r0 ~= 0 then
						t0 = 14
						mem64[stack + frame.rc] = t0
					else
						t0 = mem32[stack + frame.out_w]
						t1 = mem32[stack + frame.out_h]
						if t0 ~= 32 then
							t0 = 15
							mem64[stack + frame.rc] = t0
						elseif t1 ~= 32 then
							t0 = 16
							mem64[stack + frame.rc] = t0
						else
							// Verify non-zero decoded pixels
							addr @p0, g_rgba_dst
							t0 = mem32[p0]
							if t0 == 0 then
								t0 = 17
								mem64[stack + frame.rc] = t0
							end
						end
					end
				end
			end

			// 1d. Encode QOI via std/image/qoi.asm & write <dir>/checker.qoi
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				t0 = 0
				mem64[stack + frame.out_bytes] = t0
				addr_stack @a0, frame.enc_desc
				invoke qoi.encode
				t0 = sext32(r0)
				if t0 ~= it.OK then
					t0 = 20
					mem64[stack + frame.rc] = t0
				end
			end

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_a
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_checker_qoi
				invoke _join_path
				a0 := r0
				addr @a1, g_img_buf
				a2 = mem64[stack + frame.out_bytes]
				invoke lfs.write_file_all
				if r0 <s 0 then
					t0 = 21
					mem64[stack + frame.rc] = t0
				end
			end

			// 1e. Convert checker.qoi -> checker_rgba8_lz4.texture (RGBA8 + SRGB + LZ4)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_b
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_checker_lz4
				invoke _join_path
				addr @a0, g_path_a
				addr @a1, g_path_b
				a2 = tex_core.FMT_RGBA8
				a3 = tex_core.CS_SRGB
				a4 = tex_mip.SRGB_ALBEDO
				a5 = 2 // LZ4
				invoke acli.convert_image_to_texture
				if r0 ~= 0 then
					t0 = 22
					mem64[stack + frame.rc] = t0
				end
			end

			// 1f. Read checker_rgba8_lz4.texture, verify tex_core.COMP_LZ4 + bit-exact RGBA8 round-trip
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_b
				addr @a1, g_tex_buf
				movi @a2, 65536
				invoke lfs.read_file_buf
				if r0 <=s 0 then
					t0 = 23
					mem64[stack + frame.rc] = t0
				else
					p0 = r0
					addr @a0, g_tex_buf
					a1 = p0
					addr_stack @a2, frame.tex_hdr
					invoke tex_core.open_header
					if r0 ~= tex_core.OK then
						t0 = 24
						mem64[stack + frame.rc] = t0
					else
						addr @a0, g_tex_buf
						a1 = p0
						addr_stack @a2, frame.tex_hdr
						a3 = 0
						addr_stack @a4, frame.tex_desc
						invoke tex_core.get_mip_desc
						if r0 ~= tex_core.OK then
							t0 = 25
							mem64[stack + frame.rc] = t0
						else
							t0 = mem8[stack + frame.tex_desc + tex_core.MipDesc.compression]
							if t0 ~= tex_core.COMP_LZ4 then
								t0 = 26
								mem64[stack + frame.rc] = t0
							else
								addr @a0, g_rgba_dst
								movi @a1, 4096
								invoke mem.zero
								addr @a0, g_tex_buf
								a1 = p0
								addr @a2, g_rgba_dst
								movi @a3, 4096
								addr_stack @a4, frame.out_w
								addr_stack @a5, frame.out_h
								invoke ctex.import_texture_rgba8
								if r0 ~= 0 then
									t0 = 27
									mem64[stack + frame.rc] = t0
								else
									t0 = mem32[stack + frame.out_w]
									t1 = mem32[stack + frame.out_h]
									if t0 ~= 32 then
										t0 = 28
										mem64[stack + frame.rc] = t0
									elseif t1 ~= 32 then
										t0 = 28
										mem64[stack + frame.rc] = t0
									else
										addr @a0, g_rgba_src
										addr @a1, g_rgba_dst
										movi @a2, 4096
										invoke mem.eq
										if r0 ~= 1 then
											t0 = 29
											mem64[stack + frame.rc] = t0
										end
									end
								end
							end
						end
					end
				end
			end

			// ================================================================
			// Test 2 — TOML Manifest -> Semantic SPK1 Archive (with Dedup & LZ4)
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Write <dir>/zone.toml
				addr @a0, g_path_a
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_zone_toml_file
				invoke _join_path
				a0 := r0
				addr @a1, s_zone_body
				addr @a2, s_zone_body_end
				a2 -= a1
				invoke lfs.write_file_all
				if r0 <s 0 then
					t0 = 30
					mem64[stack + frame.rc] = t0
				end
			end

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Write <dir>/manifest.toml
				addr @a0, g_path_a
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_manifest_file
				invoke _join_path
				a0 := r0
				addr @a1, s_manifest_body
				addr @a2, s_manifest_body_end
				a2 -= a1
				invoke lfs.write_file_all
				if r0 <s 0 then
					t0 = 31
					mem64[stack + frame.rc] = t0
				end
			end

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_b
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_bundle_pack
				invoke _join_path
				addr @a0, g_path_a
				addr @a1, g_path_b
				a2 = pack_core.COMP_ZSTD
				invoke acli.pack_manifest_to_pack
				if r0 ~= 0 then
					t0 = 32
					mem64[stack + frame.rc] = t0
				end
			end

			// Read bundle.pack, validate, check blob_count == 2 (dedup), verify all 3 entries
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_b
				addr @a1, g_pack_buf
				movi @a2, 131072
				invoke lfs.read_file_buf
				if r0 <=s 0 then
					t0 = 33
					mem64[stack + frame.rc] = t0
				else
					mem64[stack + frame.pack_len] = r0
					a1 = r0
					addr @a0, g_pack_buf
					addr_stack @a2, frame.pack_arch
					addr @a3, g_scratch
					movi @a4, 262144
					invoke pack_core.validate
					t0 = sext32(r0)
					if t0 ~= pack_core.OK then
						t0 = 34
						mem64[stack + frame.rc] = t0
					else
						t0 = mem32[stack + frame.pack_arch + pack_core.Reader.hdr + pack_core.Header.dir_count]
						t1 = mem32[stack + frame.pack_arch + pack_core.Reader.meta + pack_core.MetaHeader.blob_count]
						if t0 ~= 3 then
							t0 = 35
							mem64[stack + frame.rc] = t0
						elseif t1 ~= 2 then
							t0 = 36 // dedup failed!
							mem64[stack + frame.rc] = t0
						end
					end
				end
			end

			// Verify entry 1: "zones/ior/room01.texture"
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.pack_arch
				addr @a1, s_pack_p1
				a2 = 24
				addr @a3, g_bc7_buf
				a4 = mem64[stack + frame.bc7_len]
				invoke _verify_pack_entry
				if r0 ~= 0 then
					t0 = 37
					mem64[stack + frame.rc] = t0
				end
			end

			// Verify entry 2: "zones/ior/room01_dup.texture"
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.pack_arch
				addr @a1, s_pack_p2
				a2 = 28
				addr @a3, g_bc7_buf
				a4 = mem64[stack + frame.bc7_len]
				invoke _verify_pack_entry
				if r0 ~= 0 then
					t0 = 38
					mem64[stack + frame.rc] = t0
				end
			end

			// Verify entry 3: "meta/zone.toml"
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.pack_arch
				addr @a1, s_pack_p3
				a2 = 14
				addr @a3, s_zone_body
				addr @a4, s_zone_body_end
				a4 -= a3
				invoke _verify_pack_entry
				if r0 ~= 0 then
					t0 = 39
					mem64[stack + frame.rc] = t0
				end
			end

			// ================================================================
			// Test 3 — Corphish (CRPH) 32 KiB Structured Binary Round-Trip
			// ================================================================
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @p0, g_crph_src
				idx = 0
				while idx <u 2048 do
					// 2048 * 16 bytes = 32768 bytes structured vertex-like records
					t0 = idx
					t0 <<= 4
					a0 = p0
					a0 += t0
					mem32[a0 + 0] = idx:32
					t1 = idx
					t1 += idx
					t1 += idx
					t1 += 100
					mem32[a0 + 4] = t1:32
					movi @t1, 0x3F800000
					mem32[a0 + 8] = t1:32
					t1 = idx
					t1 &= 15
					mem32[a0 + 12] = t1:32
					idx += 1
				end

				// Write <dir>/payload.bin
				addr @a0, g_path_a
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_payload_bin
				invoke _join_path
				a0 := r0
				addr @a1, g_crph_src
				movi @a2, 32768
				invoke lfs.write_file_all
				if r0 <s 0 then
					t0 = 40
					mem64[stack + frame.rc] = t0
				end
			end

			// Compress via acli.corphish_compress_file (TIER_VICE_GRIP + FACADE_AUTO)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_b
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_payload_crph
				invoke _join_path
				addr @a0, g_path_a
				addr @a1, g_path_b
				a2 = corphish.TIER_VICE_GRIP
				a3 = corphish.FACADE_AUTO
				invoke acli.corphish_compress_file
				if r0 ~= 0 then
					t0 = 41
					mem64[stack + frame.rc] = t0
				end
			end

			// Verify compressed size < 32768 and "CRPH" magic
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_b
				addr @a1, g_crph_cmp
				movi @a2, 65536
				invoke lfs.read_file_buf
				if r0 <=s 0 then
					t0 = 42
					mem64[stack + frame.rc] = t0
				else
					movi @t0, 32768
					if r0 >=u t0 then
						t0 = 43
						mem64[stack + frame.rc] = t0
					else
						addr @p0, g_crph_cmp
						t0 = mem32[p0]
						movi @t1, corphish.MAGIC
						if t0 ~= t1 then
							t0 = 44
							mem64[stack + frame.rc] = t0
						end
					end
				end
			end

			// Decompress via acli.corphish_decompress_file & verify 32768-byte exact match
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_path_a
				a1 = dirp
				a2 = mem64[stack + frame.dir_len]
				addr @a3, s_payload_out
				invoke _join_path
				addr @a0, g_path_b
				addr @a1, g_path_a
				invoke acli.corphish_decompress_file
				if r0 ~= 0 then
					t0 = 45
					mem64[stack + frame.rc] = t0
				else
					addr @a0, g_path_a
					addr @a1, g_crph_dec
					movi @a2, 32768
					invoke lfs.read_file_buf
					movi @t0, 32768
					if r0 ~= t0 then
						t0 = 46
						mem64[stack + frame.rc] = t0
					else
						addr @a0, g_crph_src
						addr @a1, g_crph_dec
						movi @a2, 32768
						invoke mem.eq
						if r0 ~= 1 then
							t0 = 47
							mem64[stack + frame.rc] = t0
						end
					end
				end
			end

			// Pure memory buffer round-trip check
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_crph_src
				movi @a1, 32768
				a2 = corphish.TIER_VICE_GRIP
				a3 = corphish.FACADE_AUTO
				invoke acli.corphish_roundtrip_buf
				if r0 ~= 0 then
					t0 = 48
					mem64[stack + frame.rc] = t0
				end
			end

			// ================================================================
			// Cleanup temp files & temp directory
			// ================================================================
			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_checker_png
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_checker_qoi
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_checker_bc7
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_checker_lz4
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_zone_toml_file
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_manifest_file
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_bundle_pack
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_payload_bin
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_payload_crph
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			addr @a0, g_path_a
			a1 = dirp
			a2 = mem64[stack + frame.dir_len]
			addr @a3, s_payload_out
			invoke _join_path
			a0 := r0
			invoke lfs.unlink

			a0 = dirp
			invoke lfs.rmdir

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
emit lfs.text
emit vm.text
emit bb.text
emit blake3.text
emit lz4.text
emit zstd.text
emit deflate.text
emit corphish.text
emit tex_core.text
emit tex_mip.text
emit tex_codec.text
emit gjpeg.text
emit riff.text
emit tif.text
emit pack_core.text
emit px.text
emit vp8.text
emit png.text
emit jpeg.text
emit webp.text
emit bmp.text
emit tga.text
emit qoi.text
emit ctex.text
emit cdds.text
emit acli.text

align 0x1000
rx_end:

ro_start:
s_tmp_root:       byte "/tmp/opencode", 0
s_dir_prefix:     byte "/tmp/opencode/test_asset_cli_"
s_dir_prefix_end:
s_checker_png:    byte "checker.png", 0
s_checker_qoi:    byte "checker.qoi", 0
s_checker_bc7:    byte "checker_bc7.texture", 0
s_checker_lz4:    byte "checker_rgba8_lz4.texture", 0
s_zone_toml_file: byte "zone.toml", 0
s_manifest_file:  byte "manifest.toml", 0
s_bundle_pack:     byte "bundle.pack", 0
s_payload_bin:    byte "payload.bin", 0
s_payload_crph:   byte "payload.crph", 0
s_payload_out:    byte "payload.out", 0
s_pack_p1:         byte "zones/ior/room01.texture", 0
s_pack_p2:         byte "zones/ior/room01_dup.texture", 0
s_pack_p3:         byte "meta/zone.toml", 0

s_zone_body:
	byte "[zone]\nname = \"isle_of_ruin\"\nversion = 1\nrooms = 12\n"
s_zone_body_end:

s_manifest_body:
	byte "# Regigigas SPK1 semantic asset manifest\n"
	byte "[[entry]]\n"
	byte "path = \"zones/ior/room01.texture\"\n"
	byte "file = \"checker_bc7.texture\"\n\n"
	byte "[[entry]]\n"
	byte "path = \"zones/ior/room01_dup.texture\"\n"
	byte "file = \"checker_bc7.texture\"\n\n"
	byte "[[entry]]\n"
	byte "path = \"meta/zone.toml\"\n"
	byte "file = \"zone.toml\"\n"
	byte "comp = \"lz4\"\n"
s_manifest_body_end:

s_pass:
	byte "PASS: test_asset_cli (Image PNG/QOI -> TEX1 BC7+ZSTD & RGBA8+LZ4, TOML Manifest -> SPK1 Dedup+LZ4+ZSTD, Corphish CRPH VICE_GRIP+AUTO)\n"
s_pass_end:

emit deflate.rodata
emit corphish.rodata
emit acli.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_dir_path:   reserve u8[256], align=16
g_path_a:     reserve u8[512], align=16
g_path_b:     reserve u8[512], align=16
g_rgba_src:   reserve u8[4096], align=16
g_rgba_dst:   reserve u8[4096], align=16
g_img_buf:    reserve u8[65536], align=16
g_bc7_buf:    reserve u8[65536], align=16
g_tex_buf:    reserve u8[65536], align=16
g_pack_buf:    reserve u8[131072], align=16
g_pack_ext:    reserve u8[65536], align=16
g_crph_src:   reserve u8[32768], align=16
g_crph_cmp:   reserve u8[65536], align=16
g_crph_dec:   reserve u8[32768], align=16
g_scratch:    reserve u8[262144], align=64
mem_end:
end
