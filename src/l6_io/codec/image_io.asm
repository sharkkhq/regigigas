// src/l6_io/codec/image_io.asm — Layer 6: Production HDR & Lossless Image Codecs
//   1. QOI (Quite OK Image) lossless RGBA8 encoder & decoder (all 6 opcodes)
//   2. OpenEXR 2.0 HALF-float (f16) single-part scanline encoder (planar A, B, G, R)
//   3. Radiance RGBE (.hdr) shared-exponent HDR encoder
//
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/math_f16.asm,
//               std/ds/bytebuf.asm, std/gfx/qoi.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/math/f16.hydro" as f16
import "std/ds/bytebuf.asm" as bb
import "std/image/types.asm" as it
import "std/image/qoi.hydro" as qoi

// ---- Format Magic Constants ----
QOI_MAGIC_BE        = 0x716F6966        // "qoif" big-endian
QOI_MAGIC_LE        = 0x66696F71        // "qoif" little-endian

EXR_MAGIC_LE        = 0x01312F76        // OpenEXR 2.0 magic: 76 2F 31 01
EXR_VERSION         = 2

// ---- IEEE-754 f64 Constants (IEC 61966-2-1 sRGB -> Linear) ----
IMG_F64_255         = 0x406FE00000000000    // 255.0
IMG_F64_SRGB_THRESH = 0x3FA4B5DCC63F1412    // 0.04045
IMG_F64_SRGB_SLOPE  = 0x4029D70A3D70A3D7    // 12.92
IMG_F64_SRGB_A      = 0x3FAC28F5C28F5C29    // 0.055
IMG_F64_SRGB_A1     = 0x3FF0E147AE147AE1    // 1.055
IMG_F64_SRGB_GAMMA  = 0x4003333333333333    // 2.4

// ---- Portable Contracts ----

// qoi_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract qoi_encode_rgba8
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 640
	stack_net 0
end

// qoi_decode_rgba8(arg0=*u8 data, arg1=len, arg2=*u8 out_rgba8, arg3=max_pixels) -> (ret0=w_h_packed, ret1=REGI_OK|err)
contract qoi_decode_rgba8
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile_gp, flags
	stack_max 640
	stack_net 0
end

// exr_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract exr_encode_rgba8
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// exr_encode_rgb_f32(arg0=*f32 rgb_interleaved_3ch, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract exr_encode_rgb_f32
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// hdr_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract hdr_encode_rgba8
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// hdr_encode_rgb_f32(arg0=*f32 rgb_interleaved_3ch, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract hdr_encode_rgb_f32
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// ---- Private Helper Contracts ----

contract _img_srgb_u8_to_linear
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _img_sanitize_f32
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _img_exr_emit_header
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _img_hdr_emit_header
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _img_rgbe_pack_f64
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// ============================================================================
// Read-Only Data
// ============================================================================

region rodata

// ---- OpenEXR 2.0 Static Header Segments ----

s_exr_hdr_pre:
	dword EXR_MAGIC_LE                  // +0  76 2F 31 01
	dword EXR_VERSION                   // +4  version 2, single-part scanline

	// Attribute: channels (chlist, 73 bytes: A, B, G, R in alphabetical order + NUL)
	byte "channels", 0
	byte "chlist", 0
	dword 73
	// Channel A: name="A\0"(2B), pixel_type=1 HALF(4B), pLinear=0(1B), pad(3B), xSamp=1(4B), ySamp=1(4B)
	byte "A", 0
	dword 1
	byte 0, 0, 0, 0
	dword 1
	dword 1
	// Channel B
	byte "B", 0
	dword 1
	byte 0, 0, 0, 0
	dword 1
	dword 1
	// Channel G
	byte "G", 0
	dword 1
	byte 0, 0, 0, 0
	dword 1
	dword 1
	// Channel R
	byte "R", 0
	dword 1
	byte 0, 0, 0, 0
	dword 1
	dword 1
	// End of chlist
	byte 0

	// Attribute: compression (compression, 1 byte: 0 = NO_COMPRESSION)
	byte "compression", 0
	byte "compression", 0
	dword 1
	byte 0

	// Attribute: dataWindow header (box2i, 16 bytes follow)
	byte "dataWindow", 0
	byte "box2i", 0
	dword 16
s_exr_hdr_pre_end:

s_exr_hdr_mid:
	// Attribute: displayWindow header (box2i, 16 bytes follow)
	byte "displayWindow", 0
	byte "box2i", 0
	dword 16
s_exr_hdr_mid_end:

s_exr_hdr_post:
	// Attribute: lineOrder (lineOrder, 1 byte: 0 = INCREASING_Y)
	byte "lineOrder", 0
	byte "lineOrder", 0
	dword 1
	byte 0

	// Attribute: pixelAspectRatio (float, 4 bytes: 1.0f = 0x3F800000)
	byte "pixelAspectRatio", 0
	byte "float", 0
	dword 4
	dword 0x3F800000

	// Attribute: screenWindowCenter (v2f, 8 bytes: 0.0f, 0.0f)
	byte "screenWindowCenter", 0
	byte "v2f", 0
	dword 8
	dword 0
	dword 0

	// Attribute: screenWindowWidth (float, 4 bytes: 1.0f = 0x3F800000)
	byte "screenWindowWidth", 0
	byte "float", 0
	dword 4
	dword 0x3F800000

	// End of header null byte
	byte 0
s_exr_hdr_post_end:

	// ---- Radiance RGBE HDR Static Header Strings ----

s_hdr_pre:
	byte "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y "
s_hdr_pre_end:

s_hdr_mid:
	byte " +X "
s_hdr_mid_end:

end

// ============================================================================
// Portable Dual-Arch Implementation
// ============================================================================

region text

// ============================================================================
// 1. QOI (Quite OK Image) Lossless RGBA8 Encoder & Decoder (via std/gfx/qoi.asm)
// ============================================================================

// qoi_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
qoi_encode_rgba8:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ed: u8[80], out_n: u64), align 16
			let src_p @ abi.s0, img_w @ abi.s1, img_h @ abi.s2, out_b @ abi.s3, dst_p @ abi.s4
			src_p = a0
			img_w = a1
			img_h = a2
			out_b = a3

			// Validate pointers, non-zero u32 dimensions, and pixel-count overflow
			t1 = 1
			if src_p == 0 then
				t1 = 0
			elseif out_b == 0 then
				t1 = 0
			elseif img_w == 0 then
				t1 = 0
			elseif img_h == 0 then
				t1 = 0
			else
				movi @t0, 0xFFFFFFFF
				if img_w >u t0 then
					t1 = 0
				elseif img_h >u t0 then
					t1 = 0
				else
					t0 = img_w
					t0 *= img_h
					t0 >>= 62
					if t0 ~= 0 then
						t1 = 0
					end
				end
			end

			if t1 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				a0 = out_b
				invoke bb.error
				if r0 ~= 0 then
					r0 = abi0.REGI_ERR_CAP
				else
					a0 = out_b
					invoke bb.data
					dst_p = r0
					if dst_p == 0 then
						a0 = out_b
						a1 = 22
						invoke bb.ensure_capacity
						r0 = abi0.REGI_ERR_CAP
					else
						a0 = out_b
						invoke bb.len
						dst_p += r0

						a0 = out_b
						invoke bb.remaining
						t0 = r0
						if t0 <u 22 then
							a0 = out_b
							a1 = 22
							invoke bb.ensure_capacity
							r0 = abi0.REGI_ERR_CAP
						else
							addr_stack @a0, frame.ed
							t1 = 0
							mem64[a0 + it.EncodeDesc.src] = src_p
							mem64[a0 + it.EncodeDesc.dst] = dst_p
							mem64[a0 + it.EncodeDesc.dst_capacity] = t0
							mem64[a0 + it.EncodeDesc.scratch_ptr] = t1
							mem64[a0 + it.EncodeDesc.scratch_len] = t1
							addr_stack @a1, frame.out_n
							mem64[a1] = t1
							mem64[a0 + it.EncodeDesc.out_bytes] = a1
							mem32[a0 + it.EncodeDesc.width] = img_w:32
							mem32[a0 + it.EncodeDesc.height] = img_h:32
							a2 = img_w
							a2 <<= 2
							mem32[a0 + it.EncodeDesc.stride_bytes] = a2:32
							a2 = it.FMT_RGBA8
							mem32[a0 + it.EncodeDesc.src_format] = a2:32
							mem32[a0 + it.EncodeDesc.quality] = t1:32
							mem32[a0 + it.EncodeDesc.flags] = t1:32
							mem64[a0 + it.EncodeDesc.color_space] = t1
							invoke qoi.encode
							if r0 ~= it.OK then
								t0 = mem32[out_b + bb.ByteBuf.err]
								t0 |= bb.ERR_OVERFLOW
								mem32[out_b + bb.ByteBuf.err] = t0:32
								r0 = abi0.REGI_ERR_CAP
							else
								t0 = mem64[out_b + bb.ByteBuf.len]
								t1 = mem64[stack + frame.out_n]
								t0 += t1
								mem64[out_b + bb.ByteBuf.len] = t0
								r0 = abi0.REGI_OK
							end
						end
					end
				end
			end
		end
		ret
	end

// qoi_decode_rgba8(arg0=*u8 data, arg1=len, arg2=*u8 out_rgba8, arg3=max_pixels) -> (ret0=w_h_packed, ret1=REGI_OK|err)
align 4
qoi_decode_rgba8:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, locals(dd: u8[80], info: u8[64]), align 16
			// Convert max_pixels -> dst_cap in bytes (saturating if max_pixels >= 2^62)
			t0 = a3
			t0 >>= 62
			if t0 ~= 0 then
				movi @a3, -4
			else
				a3 <<= 2
			end

			addr_stack @t1, frame.dd
			mem64[t1 + it.DecodeDesc.src] = a0
			mem64[t1 + it.DecodeDesc.src_len] = a1
			mem64[t1 + it.DecodeDesc.dst] = a2
			mem64[t1 + it.DecodeDesc.dst_capacity] = a3
			a4 = 0
			mem64[t1 + it.DecodeDesc.scratch_ptr] = a4
			mem64[t1 + it.DecodeDesc.scratch_len] = a4
			addr_stack @a0, frame.info
			mem64[t1 + it.DecodeDesc.info_out] = a0
			mem64[t1 + it.DecodeDesc.frame_out] = a4
			mem32[t1 + it.DecodeDesc.frame_index] = a4:32
			a0 = it.FMT_RGBA8
			mem32[t1 + it.DecodeDesc.desired_format] = a0:32
			mem32[t1 + it.DecodeDesc.mip_level] = a4:32
			mem32[t1 + it.DecodeDesc.flags] = a4:32
			a0 = t1
			invoke qoi.decode
			if r0 ~= it.OK then
				r0 = 0
				r1 = abi0.REGI_ERR_INVAL
			else
				addr_stack @a0, frame.info
				t0 = mem32[a0 + it.ImageInfo.height]
				t0 <<= 32
				t1 = mem32[a0 + it.ImageInfo.width]
				t0 |= t1
				r0 = t0
				r1 = abi0.REGI_OK
			end
		end
		ret
	end

// ============================================================================
// Private Helpers (IEC 61966-2-1 sRGB->Linear, f32 Sanitizer, Headers, RGBE)
// ============================================================================

// _img_srgb_u8_to_linear(arg0=u8_val) -> ret0=linear_f64_bits (exact 0->0.0, 255->1.0)
align 4
_img_srgb_u8_to_linear:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, align 16
			let c @ abi.s0
			a0 &= 0xFF
			if a0 == 0 then
				r0 = 0
			elseif a0 == 255 then
				movi @r0, fm.F64_ONE
			else
				invoke fm.from_i64
				a0 := r0
				movi @a1, IMG_F64_255
				invoke fm.div
				c = r0

				a0 = c
				movi @a1, IMG_F64_SRGB_THRESH
				invoke fm.cmp_le
				if r0 ~= 0 then
					a0 = c
					movi @a1, IMG_F64_SRGB_SLOPE
					invoke fm.div
				else
					a0 = c
					movi @a1, IMG_F64_SRGB_A
					invoke fm.add
					a0 := r0
					movi @a1, IMG_F64_SRGB_A1
					invoke fm.div
					a0 := r0
					invoke fm.log
					a0 := r0
					movi @a1, IMG_F64_SRGB_GAMMA
					invoke fm.mul
					a0 := r0
					invoke fm.exp
				end
			end
		end
		ret
	end

// _img_sanitize_f32(arg0=f32_bits) -> ret0=nonneg_finite_f32_bits
align 4
_img_sanitize_f32:
	do
		let a0 @ abi.arg0
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		r0:32 = a0:32
		t0:32 = r0:32
		t0:32 &= 0x80000000
		if t0:32 ~= 0 then
			r0 = 0
		else
			t0:32 = r0:32
			t0:32 >>= 23
			t0:32 &= 0xFF
			if t0:32 == 0xFF then
				t1:32 = r0:32
				t1:32 &= 0x7FFFFF
				if t1:32 ~= 0 then
					r0 = 0
				else
					movi @r0, 0x7F7FFFFF
				end
			end
		end
		ret
	end

// _img_exr_emit_header(arg0=*bb.ByteBuf out_bb, arg1=w, arg2=h)
align 4
_img_exr_emit_header:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(start_off: u64, cur_off: u64, chunk_stride: u64, row_y: u64), align 16
			let out_b @ abi.s0, img_w @ abi.s1, img_h @ abi.s2
			out_b = a0
			img_w = a1
			img_h = a2

			// Record starting ByteBuf offset for exact file-relative scanline offsets
			a0 = out_b
			invoke bb.len
			mem64[stack + frame.start_off] = r0

			// Emit OpenEXR 2.0 header part 1: magic, version, channels(A,B,G,R), compression, dataWindow header
			a0 = out_b
			addr @a1, s_exr_hdr_pre
			addr @a2, s_exr_hdr_pre_end
			a2 -= a1
			invoke bb.push_bytes

			// dataWindow: (0, 0, w-1, h-1)
			a0 = out_b
			a1 = 0
			invoke bb.push_u32_le
			a0 = out_b
			a1 = 0
			invoke bb.push_u32_le
			a0 = out_b
			a1 = img_w
			a1 -= 1
			invoke bb.push_u32_le
			a0 = out_b
			a1 = img_h
			a1 -= 1
			invoke bb.push_u32_le

			// Emit displayWindow header
			a0 = out_b
			addr @a1, s_exr_hdr_mid
			addr @a2, s_exr_hdr_mid_end
			a2 -= a1
			invoke bb.push_bytes

			// displayWindow: (0, 0, w-1, h-1)
			a0 = out_b
			a1 = 0
			invoke bb.push_u32_le
			a0 = out_b
			a1 = 0
			invoke bb.push_u32_le
			a0 = out_b
			a1 = img_w
			a1 -= 1
			invoke bb.push_u32_le
			a0 = out_b
			a1 = img_h
			a1 -= 1
			invoke bb.push_u32_le

			// Emit lineOrder, pixelAspectRatio, screenWindowCenter, screenWindowWidth, end-of-header NUL
			a0 = out_b
			addr @a1, s_exr_hdr_post
			addr @a2, s_exr_hdr_post_end
			a2 -= a1
			invoke bb.push_bytes

			// Compute scanline offset table entries (h * u64 LE)
			a0 = out_b
			invoke bb.len
			t0 = r0
			t1 = mem64[stack + frame.start_off]
			t0 -= t1                        // header byte length
			t1 = img_h
			t1 <<= 3                        // offset table byte length = h * 8
			t0 += t1
			mem64[stack + frame.cur_off] = t0

			t0 = img_w
			t0 <<= 3                        // payload per scanline = w * 4 * 2
			t0 += 8                         // + y:i32 + data_size:u32
			mem64[stack + frame.chunk_stride] = t0

			t0 = 0
			mem64[stack + frame.row_y] = t0
			while t0 <u img_h do
				a0 = out_b
				a1 = mem64[stack + frame.cur_off]
				invoke bb.push_u64_le

				t0 = mem64[stack + frame.cur_off]
				t1 = mem64[stack + frame.chunk_stride]
				t0 += t1
				mem64[stack + frame.cur_off] = t0

				t0 = mem64[stack + frame.row_y]
				t0 += 1
				mem64[stack + frame.row_y] = t0
			end
		end
		ret
	end

// _img_hdr_emit_header(arg0=*bb.ByteBuf out_bb, arg1=w, arg2=h)
align 4
_img_hdr_emit_header:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let out_b @ abi.s0, img_w @ abi.s1, img_h @ abi.s2
			out_b = a0
			img_w = a1
			img_h = a2

			// Emit Radiance header: "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y <h> +X <w>\n"
			a0 = out_b
			addr @a1, s_hdr_pre
			addr @a2, s_hdr_pre_end
			a2 -= a1
			invoke bb.push_bytes

			a0 = out_b
			a1 = img_h
			invoke bb.push_u64_dec

			a0 = out_b
			addr @a1, s_hdr_mid
			addr @a2, s_hdr_mid_end
			a2 -= a1
			invoke bb.push_bytes

			a0 = out_b
			a1 = img_w
			invoke bb.push_u64_dec

			a0 = out_b
			a1 = 10
			invoke bb.push_u8
		end
		ret
	end

// _img_rgbe_pack_f64(arg0=r_f64, arg1=g_f64, arg2=b_f64) -> ret0=rgbe_u32
// Expects non-negative finite IEEE-754 f64 linear radiance (including > 1.0 HDR values).
align 4
_img_rgbe_pack_f64:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(scale_f: u64, rgbe_e: u64, out_r: u64, out_g: u64), align 16
			let rv @ abi.s0, gv @ abi.s1, bv @ abi.s2, maxv @ abi.s3
			rv = a0
			gv = a1
			bv = a2

			// Non-negative finite IEEE-754 f64 values compare identically as unsigned u64
			maxv = rv
			if gv >u maxv then
				maxv = gv
			end
			if bv >u maxv then
				maxv = bv
			end

			// Extract biased f64 exponent: valid RGBE E = exp_bits - 894 in [1..255] => exp_bits in [895..1149]
			t0 = maxv
			t0 >>= 52
			t0 &= 0x7FF
			movi @t1, 895
			if t0 <u t1 then
				r0 = 0
			else
				movi @t1, 1149
				if t0 >u t1 then
					t0 = t1
				end

				t1 = t0
				t1 -= 894
				mem64[stack + frame.rgbe_e] = t1

				// scale = 2^(8 - e) = 2^(1030 - exp_bits) -> f64 biased exp = 2053 - exp_bits
				movi @t1, 2053
				t1 -= t0
				t1 <<= 52
				mem64[stack + frame.scale_f] = t1

				a0 = rv
				a1 = mem64[stack + frame.scale_f]
				invoke fm.mul
				a0 := r0
				invoke fm.to_i64_trunc
				t0 = r0
				if t0 >u 255 then
					t0 = 255
				end
				mem64[stack + frame.out_r] = t0

				a0 = gv
				a1 = mem64[stack + frame.scale_f]
				invoke fm.mul
				a0 := r0
				invoke fm.to_i64_trunc
				t0 = r0
				if t0 >u 255 then
					t0 = 255
				end
				mem64[stack + frame.out_g] = t0

				a0 = bv
				a1 = mem64[stack + frame.scale_f]
				invoke fm.mul
				a0 := r0
				invoke fm.to_i64_trunc
				t0 = r0
				if t0 >u 255 then
					t0 = 255
				end

				// Pack (R, G, B, E) as LE u32
				r0 = mem64[stack + frame.out_r]
				t1 = mem64[stack + frame.out_g]
				t1 <<= 8
				r0 |= t1
				t0 <<= 16
				r0 |= t0
				t1 = mem64[stack + frame.rgbe_e]
				t1 <<= 24
				r0 |= t1
			end
		end
		ret
	end

// ============================================================================
// 2. OpenEXR 2.0 HALF-float (f16) Scanline Encoders (sRGB->Linear RGBA8 + Linear HDR RGB f32)
// ============================================================================

// exr_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
exr_encode_rgba8:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(f16_lut: u8[512], row_y: u64, col_x: u64, ch_pass: u64, lut_i: u64, row_base: u64, chan_ptr: u64), align 16
			let src_p @ abi.s0, img_w @ abi.s1, img_h @ abi.s2, out_b @ abi.s3, err_st @ abi.s4
			src_p = a0
			img_w = a1
			img_h = a2
			out_b = a3
			err_st = abi0.REGI_ERR_INVAL

			// Validate inputs (w, h must fit in positive i32 for box2i)
			a2 = 1
			if src_p == 0 then
				a2 = 0
			elseif out_b == 0 then
				a2 = 0
			elseif img_w == 0 then
				a2 = 0
			elseif img_h == 0 then
				a2 = 0
			else
				movi @t0, 0x7FFFFFFF
				if img_w >u t0 then
					a2 = 0
				elseif img_h >u t0 then
					a2 = 0
				end
			end

			if a2 ~= 0 then
				// Build 256-entry IEC 61966-2-1 sRGB u8 -> linear IEEE-754 binary16 (f16) LUT for RGB
				t0 = 0
				mem64[stack + frame.lut_i] = t0
				while t0 <u 256 do
					a0 = t0
					invoke _img_srgb_u8_to_linear
					a0 := r0
					invoke fm.to_f32
					a0 := r0
					invoke f16.f32_to_f16_bits
					t0 = r0

					t1 = mem64[stack + frame.lut_i]
					a2 = t1
					a2 <<= 1
					addr_stack @a3, frame.f16_lut
					a3 += a2
					mem16[a3] = t0:32

					t1 += 1
					mem64[stack + frame.lut_i] = t1
					t0 = t1
				end

				a0 = out_b
				a1 = img_w
				a2 = img_h
				invoke _img_exr_emit_header

				// Emit h scanline chunks: y:i32, data_size:u32 (w*8), planar A[w] (linear), B[w], G[w], R[w] (sRGB->linear)
				t0 = 0
				mem64[stack + frame.row_y] = t0
				mem64[stack + frame.row_base] = src_p
				while t0 <u img_h do
					a0 = out_b
					a1 = t0
					invoke bb.push_u32_le

					a0 = out_b
					a1 = img_w
					a1 <<= 3
					invoke bb.push_u32_le

					// ch_pass 0..3 -> RGBA8 byte offset 3, 2, 1, 0 (A, B, G, R alphabetical)
					t0 = 0
					mem64[stack + frame.ch_pass] = t0
					while t0 <u 4 do
						t1 = 3
						t1 -= t0
						a2 = mem64[stack + frame.row_base]
						a2 += t1
						mem64[stack + frame.chan_ptr] = a2

						t0 = 0
						mem64[stack + frame.col_x] = t0
						while t0 <u img_w do
							a2 = mem64[stack + frame.chan_ptr]
							t1 = mem8[a2]
							a2 += 4
							mem64[stack + frame.chan_ptr] = a2

							a3 = mem64[stack + frame.ch_pass]
							if a3 == 0 then
								// Alpha channel stays linear (u8 / 255.0 -> f16)
								if t1 == 0 then
									a1 = 0
								elseif t1 == 255 then
									movi @a1, 0x3C00
								else
									a0 = t1
									invoke fm.from_i64
									a0 := r0
									movi @a1, IMG_F64_255
									invoke fm.div
									a0 := r0
									invoke fm.to_f32
									a0 := r0
									invoke f16.f32_to_f16_bits
									a1 = r0
								end
							else
								t1 <<= 1
								addr_stack @a3, frame.f16_lut
								a3 += t1
								a1 = mem16[a3]
							end
							a0 = out_b
							invoke bb.push_u16_le

							t0 = mem64[stack + frame.col_x]
							t0 += 1
							mem64[stack + frame.col_x] = t0
						end

						t0 = mem64[stack + frame.ch_pass]
						t0 += 1
						mem64[stack + frame.ch_pass] = t0
					end

					t0 = mem64[stack + frame.row_base]
					t1 = img_w
					t1 <<= 2
					t0 += t1
					mem64[stack + frame.row_base] = t0

					t0 = mem64[stack + frame.row_y]
					t0 += 1
					mem64[stack + frame.row_y] = t0
				end

				a0 = out_b
				invoke bb.error
				if r0 ~= 0 then
					err_st = abi0.REGI_ERR_CAP
				else
					err_st = abi0.REGI_OK
				end
			end

			r0 = err_st
		end
		ret
	end

// exr_encode_rgb_f32(arg0=*f32 rgb_interleaved_3ch, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
// Encodes true linear floating-point RGB radiance (including HDR values > 1.0) directly to OpenEXR 2.0 HALF f16.
align 4
exr_encode_rgb_f32:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(row_y: u64, col_x: u64, ch_pass: u64, row_base: u64, chan_ptr: u64, row_bytes: u64), align 16
			let src_p @ abi.s0, img_w @ abi.s1, img_h @ abi.s2, out_b @ abi.s3, err_st @ abi.s4
			src_p = a0
			img_w = a1
			img_h = a2
			out_b = a3
			err_st = abi0.REGI_ERR_INVAL

			// Validate inputs (w, h fit in positive i32 for box2i and w*h*12 cannot overflow)
			a2 = 1
			if src_p == 0 then
				a2 = 0
			elseif out_b == 0 then
				a2 = 0
			elseif img_w == 0 then
				a2 = 0
			elseif img_h == 0 then
				a2 = 0
			else
				movi @t0, 0x7FFFFFFF
				if img_w >u t0 then
					a2 = 0
				elseif img_h >u t0 then
					a2 = 0
				else
					t0 = img_w
					t0 *= img_h
					t0 >>= 59
					if t0 ~= 0 then
						a2 = 0
					end
				end
			end

			if a2 ~= 0 then
				a0 = out_b
				a1 = img_w
				a2 = img_h
				invoke _img_exr_emit_header

				// Row byte stride = w * 12 (3 f32 channels per pixel)
				t0 = img_w
				t1 = 12
				t0 *= t1
				mem64[stack + frame.row_bytes] = t0

				// Emit h scanline chunks: y:i32, data_size:u32 (w*8), planar A[w]=1.0h, B[w], G[w], R[w] in f16 LE
				t0 = 0
				mem64[stack + frame.row_y] = t0
				mem64[stack + frame.row_base] = src_p
				while t0 <u img_h do
					a0 = out_b
					a1 = t0
					invoke bb.push_u32_le

					a0 = out_b
					a1 = img_w
					a1 <<= 3
					invoke bb.push_u32_le

					// Channel A: w copies of 1.0h (0x3C00)
					t0 = 0
					mem64[stack + frame.col_x] = t0
					while t0 <u img_w do
						a0 = out_b
						movi @a1, 0x3C00
						invoke bb.push_u16_le

						t0 = mem64[stack + frame.col_x]
						t0 += 1
						mem64[stack + frame.col_x] = t0
					end

					// Channels B (+8), G (+4), R (+0): ch_pass = 1..3 -> byte offset = (3 - ch_pass) * 4
					t0 = 1
					mem64[stack + frame.ch_pass] = t0
					while t0 <u 4 do
						t1 = 3
						t1 -= t0
						t1 <<= 2
						a2 = mem64[stack + frame.row_base]
						a2 += t1
						mem64[stack + frame.chan_ptr] = a2

						t0 = 0
						mem64[stack + frame.col_x] = t0
						while t0 <u img_w do
							a2 = mem64[stack + frame.chan_ptr]
							a0 = mem32[a2]
							a2 += 12
							mem64[stack + frame.chan_ptr] = a2

							invoke _img_sanitize_f32
							a0 := r0
							invoke f16.f32_to_f16_bits
							a1 = r0
							a0 = out_b
							invoke bb.push_u16_le

							t0 = mem64[stack + frame.col_x]
							t0 += 1
							mem64[stack + frame.col_x] = t0
						end

						t0 = mem64[stack + frame.ch_pass]
						t0 += 1
						mem64[stack + frame.ch_pass] = t0
					end

					t0 = mem64[stack + frame.row_base]
					t1 = mem64[stack + frame.row_bytes]
					t0 += t1
					mem64[stack + frame.row_base] = t0

					t0 = mem64[stack + frame.row_y]
					t0 += 1
					mem64[stack + frame.row_y] = t0
				end

				a0 = out_b
				invoke bb.error
				if r0 ~= 0 then
					err_st = abi0.REGI_ERR_CAP
				else
					err_st = abi0.REGI_OK
				end
			end

			r0 = err_st
		end
		ret
	end

// ============================================================================
// 3. Radiance RGBE (.hdr) Shared-Exponent HDR Encoders (sRGB->Linear RGBA8 + Linear HDR RGB f32)
// ============================================================================

// hdr_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
hdr_encode_rgba8:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(total_px: u64, px_i: u64, lin_r: u64, lin_g: u64), align 16
			let src_p @ abi.s0, img_w @ abi.s1, img_h @ abi.s2, out_b @ abi.s3, err_st @ abi.s4
			src_p = a0
			img_w = a1
			img_h = a2
			out_b = a3
			err_st = abi0.REGI_ERR_INVAL

			a2 = 1
			if src_p == 0 then
				a2 = 0
			elseif out_b == 0 then
				a2 = 0
			elseif img_w == 0 then
				a2 = 0
			elseif img_h == 0 then
				a2 = 0
			else
				movi @t0, 0xFFFFFFFF
				if img_w >u t0 then
					a2 = 0
				elseif img_h >u t0 then
					a2 = 0
				else
					t0 = img_w
					t0 *= img_h
					t0 >>= 61
					if t0 ~= 0 then
						a2 = 0
					end
				end
			end

			if a2 ~= 0 then
				a0 = out_b
				a1 = img_w
				a2 = img_h
				invoke _img_hdr_emit_header

				t0 = img_w
				t0 *= img_h
				mem64[stack + frame.total_px] = t0
				t0 = 0
				mem64[stack + frame.px_i] = t0

				t1 = mem64[stack + frame.total_px]
				while t0 <u t1 do
					a0 = mem8[src_p + 0]
					invoke _img_srgb_u8_to_linear
					mem64[stack + frame.lin_r] = r0

					a0 = mem8[src_p + 1]
					invoke _img_srgb_u8_to_linear
					mem64[stack + frame.lin_g] = r0

					a0 = mem8[src_p + 2]
					invoke _img_srgb_u8_to_linear
					a2 = r0
					a0 = mem64[stack + frame.lin_r]
					a1 = mem64[stack + frame.lin_g]
					src_p += 4

					invoke _img_rgbe_pack_f64
					a1 = r0
					a0 = out_b
					invoke bb.push_u32_le

					t0 = mem64[stack + frame.px_i]
					t0 += 1
					mem64[stack + frame.px_i] = t0
					t1 = mem64[stack + frame.total_px]
				end

				a0 = out_b
				invoke bb.error
				if r0 ~= 0 then
					err_st = abi0.REGI_ERR_CAP
				else
					err_st = abi0.REGI_OK
				end
			end

			r0 = err_st
		end
		ret
	end

// hdr_encode_rgb_f32(arg0=*f32 rgb_interleaved_3ch, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
// Encodes true linear floating-point RGB radiance (including HDR values > 1.0) into Radiance RGBE.
align 4
hdr_encode_rgb_f32:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(total_px: u64, px_i: u64, lin_r: u64, lin_g: u64), align 16
			let src_p @ abi.s0, img_w @ abi.s1, img_h @ abi.s2, out_b @ abi.s3, err_st @ abi.s4
			src_p = a0
			img_w = a1
			img_h = a2
			out_b = a3
			err_st = abi0.REGI_ERR_INVAL

			a2 = 1
			if src_p == 0 then
				a2 = 0
			elseif out_b == 0 then
				a2 = 0
			elseif img_w == 0 then
				a2 = 0
			elseif img_h == 0 then
				a2 = 0
			else
				movi @t0, 0xFFFFFFFF
				if img_w >u t0 then
					a2 = 0
				elseif img_h >u t0 then
					a2 = 0
				else
					t0 = img_w
					t0 *= img_h
					t0 >>= 59
					if t0 ~= 0 then
						a2 = 0
					end
				end
			end

			if a2 ~= 0 then
				a0 = out_b
				a1 = img_w
				a2 = img_h
				invoke _img_hdr_emit_header

				t0 = img_w
				t0 *= img_h
				mem64[stack + frame.total_px] = t0
				t0 = 0
				mem64[stack + frame.px_i] = t0

				t1 = mem64[stack + frame.total_px]
				while t0 <u t1 do
					a0 = mem32[src_p + 0]
					invoke _img_sanitize_f32
					a0 := r0
					invoke fm.from_f32
					mem64[stack + frame.lin_r] = r0

					a0 = mem32[src_p + 4]
					invoke _img_sanitize_f32
					a0 := r0
					invoke fm.from_f32
					mem64[stack + frame.lin_g] = r0

					a0 = mem32[src_p + 8]
					invoke _img_sanitize_f32
					a0 := r0
					invoke fm.from_f32
					a2 = r0
					a0 = mem64[stack + frame.lin_r]
					a1 = mem64[stack + frame.lin_g]
					src_p += 12

					invoke _img_rgbe_pack_f64
					a1 = r0
					a0 = out_b
					invoke bb.push_u32_le

					t0 = mem64[stack + frame.px_i]
					t0 += 1
					mem64[stack + frame.px_i] = t0
					t1 = mem64[stack + frame.total_px]
				end

				a0 = out_b
				invoke bb.error
				if r0 ~= 0 then
					err_st = abi0.REGI_ERR_CAP
				else
					err_st = abi0.REGI_OK
				end
			end

			r0 = err_st
		end
		ret
	end

end
