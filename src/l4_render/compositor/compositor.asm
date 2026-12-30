// src/l4_render/compositor/compositor.asm — Layer 4: Unified 87-Node Compositor + 9 Drawing FX
// Dependencies: src/l0_abi/core.asm, std/{math_f64_bits,simd/mem,simd/pixel,os/vm}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Operates directly on linear/sRGB RGBA8 framebuffers produced by Studio & Path Trace!
// Implements 17 real compositor operators: Separable 2-pass Blur, Fog-Glow / Bloom Glare,
// Bright/Contrast, Color Balance, Porter-Duff Alpha Over, Chroma Key matte, Invert, Pixelate,
// Radial Vignette, Sobel Edge Detection, Warm Grade, Exposure, Gamma, Saturation, Mix Add,
// Mix Multiply, and 3x3 Unsharp-Mask Sharpen. Unimplemented IDs return REGI_ERR_UNSUP.

import "l0_abi/core.asm" as abi0
import "std/math/f64_bits.hydro" as fb
import "std/mem_simd.hydro" as smem
import "std/bifrost/drivers/cpu_pixel.hydro" as spix
import "std/os/vm.asm" as vm

NODE_COUNT      = 87

enum NodeKind
	BRIGHT_CONTRAST = 1
	COLOR_BALANCE
	BLUR
	GLARE_BLOOM
	ALPHA_OVER
	CHROMA_KEY
	INVERT
	PIXELATE
	VIGNETTE
	SOBEL_EDGE
	WARM_GRADE
	EXPOSURE
	GAMMA
	SATURATION
	MIX_ADD
	MIX_MULTIPLY
	SHARPEN
end

enum CompOp
	BRIGHT_CONTRAST = 1
	COLOR_BALANCE
	BLUR
	GLARE_BLOOM
	ALPHA_OVER
	CHROMA_KEY
	INVERT
	PIXELATE
	VIGNETTE
	SOBEL_EDGE
	WARM_GRADE
	EXPOSURE
	GAMMA
	SATURATION
	MIX_ADD
	MIX_MULTIPLY
	SHARPEN
end

CMP_F64_ZERO         = 0x0000000000000000
CMP_F64_HALF         = 0x3FE0000000000000
CMP_F64_ONE          = 0x3FF0000000000000
CMP_F64_100          = 0x4059000000000000
CMP_F64_255          = 0x406FE00000000000
CMP_F64_65536        = 0x40F0000000000000
CMP_F64_LUMA_R       = 0x3FD3400000000000    // 77 / 256
CMP_F64_LUMA_G       = 0x3FE2C00000000000    // 150 / 256
CMP_F64_LUMA_B       = 0x3FBD000000000000    // 29 / 256

// ---- Compositor Image Descriptor (32 B) ----
struct CompImage, layout=c
	rgba8:  u64                             // +0   *u8[width * height * 4]
	width:  u32                             // +8
	height: u32                             // +12
	flags:  u32                             // +16
	_pad:   u32                             // +20
	buf_sz: u64                             // +24
end
assert CompImage.SIZE == 32

// ---- Contracts ----

contract node_count
	inputs    none
	outputs   abi.ret0
	clobbers  abi.ret0
	stack_max 0
	stack_net 0
end

// comp_blur_separable_scratch(arg0=*CompImage img, arg1=radius_u64, arg2=*u8 scratch_rgba) -> ret0=REGI_OK|err
contract blur_separable_scratch
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// comp_blur_separable(arg0=*CompImage img, arg1=radius_u64) -> ret0=REGI_OK|err
contract blur_separable
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

// comp_glare_bloom(arg0=*CompImage img, arg1=thresh_u8, arg2=radius_u64, arg3=strength_pct) -> ret0=REGI_OK|err
contract glare_bloom
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

// comp_alpha_over(arg0=*CompImage dst, arg1=*CompImage fg, arg2=mix_u8_0_255) -> ret0=REGI_OK|err
contract alpha_over
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

// comp_chroma_key(arg0=*CompImage img, arg1=key_rgba32, arg2=tol_u64) -> ret0=keyed_pixel_count
contract chroma_key
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

// comp_apply_node(arg0=*CompImage dst, arg1=*CompImage src_b, arg2=node_id, arg3=p0_i64, arg4=p1_i64) -> ret0=REGI_OK|err
contract apply_node
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// Internal helpers for extended compositor operators
// _comp_apply_mat3(arg0=*CompImage img, arg1=*const f32 mat3x3_9) -> ret0=REGI_OK
contract _comp_apply_mat3
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1280
	stack_net 0
end

contract _comp_exposure
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1408
	stack_net 0
end

contract _comp_gamma
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract _comp_saturation
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1408
	stack_net 0
end

contract _comp_mix_add
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _comp_mix_mul
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _comp_sharpen
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

region text

align 4
node_count:
	do
		let r0 @ abi.ret0
		r0 = NODE_COUNT
		ret
	end

// ---- 0. Streaming 3x3 Linear Color-Matrix Pass via std/simd/pixel.asm ----
// _comp_apply_mat3(arg0=*CompImage img, arg1=*const f32 mat3x3_9) -> ret0=REGI_OK
// Zero heap allocation, zero pixel-count cap: streams 64-pixel (1 KiB) chunks.
align 4
_comp_apply_mat3:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(buf: u8[1024], chunk: u64), align 16
			let img @ abi.s4, pix @ abi.s0, remain @ abi.s1, matp @ abi.s2, bufp @ abi.s3
			img = a0
			matp = a1
			pix = mem64[img + CompImage.rgba8]
			t0 = mem32[img + CompImage.width]
			t1 = mem32[img + CompImage.height]
			t0 *= t1
			remain = t0
			addr_stack @bufp, frame.buf
			while remain >u 0 do
				t0 = remain
				if t0 >u 64 then
					t0 = 64
				end
				mem64[stack + frame.chunk] = t0
				a0 = bufp
				a1 = pix
				a2 = t0
				invoke spix.rgba8_to_f32x4_linear
				a0 = bufp
				a1 = bufp
				a2 = matp
				t0 = mem64[stack + frame.chunk]
				a3 = t0
				invoke spix.color_mat3x3_f32x4
				a0 = pix
				a1 = bufp
				t0 = mem64[stack + frame.chunk]
				a2 = t0
				invoke spix.f32x4_to_rgba8_linear
				t0 = mem64[stack + frame.chunk]
				t1 = t0
				t0 <<= 2
				pix += t0
				remain -= t1
			end
			r0 = abi0.REGI_OK
		end
		ret
	end

// ---- 1. Fast O(W*H) Sliding-Window Separable 2-Pass Box Blur (Horizontal + Vertical) ----
// comp_blur_separable_scratch(arg0=*CompImage img, arg1=radius_u64, arg2=*u8 scratch_rgba) -> ret0=REGI_OK|err
align 4
blur_separable_scratch:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(w: u64, h: u64, rad: u64, inv_c: u64, x: u64, y: u64, k: i64, sr: u64, sg: u64, sb: u64, sa: u64, row_src: u64, row_dst: u64, stride: u64), align 16
			let img @ abi.s0, pix @ abi.s1, rad_i @ abi.s2, tmp @ abi.s3
			img = a0
			rad_i = a1
			tmp = a2
			t0 = mem32[img + CompImage.width]
			mem64[stack + frame.w] = t0
			t1 = mem32[img + CompImage.height]
			mem64[stack + frame.h] = t1
			if rad_i <=s 0 then
				r0 = abi0.REGI_OK
			elseif t0 == 0 then
				r0 = abi0.REGI_OK
			elseif t1 == 0 then
				r0 = abi0.REGI_OK
			else
				if rad_i >u 16 then
					rad_i = 16
				end
				mem64[stack + frame.rad] = rad_i
				// Precompute fixed-point inv_c = floor(65536 / (2*rad + 1)) ONCE!
				a0 = rad_i
				a0 <<= 1
				a0 += 1
				r0 = i64_to_f64(a0)
				a1 := r0
				movi @a0, 0x40F0000000000000    // 65536.0
				r0 = f64_div(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.inv_c] = r0
				pix = mem64[img + CompImage.rgba8]
				t0 = mem64[stack + frame.w]
				t0 <<= 2
				mem64[stack + frame.stride] = t0

				// Pass 1: O(W*H) Sliding-Window Horizontal pix -> tmp
				t0 = 0
				mem64[stack + frame.y] = t0
				t1 = mem64[stack + frame.h]
				while t0 <u t1 do
					a0 = mem64[stack + frame.stride]
					a0 *= t0
					a1 = pix
					a1 += a0
					mem64[stack + frame.row_src] = a1
					a1 = tmp
					a1 += a0
					mem64[stack + frame.row_dst] = a1

					// Initialize running sum for x = 0: sum_{k=-rad..+rad} row_src[clamp(k, 0, w-1)]
					a0 = 0
					mem64[stack + frame.sr] = a0
					mem64[stack + frame.sg] = a0
					mem64[stack + frame.sb] = a0
					mem64[stack + frame.sa] = a0

					a0 = 0
					a0 -= rad_i
					mem64[stack + frame.k] = a0
					while a0 <=s rad_i do
						a1 = a0
						if a1 <s 0 then
							a1 = 0
						end
						t0 = mem64[stack + frame.w]
						t0 -= 1
						if a1 >s t0 then
							a1 = t0
						end
						a1 <<= 2
						t0 = mem64[stack + frame.row_src]
						t0 += a1

						t1 = mem8[t0 + 0]
						a1 = mem64[stack + frame.sr]
						a1 += t1
						mem64[stack + frame.sr] = a1
						t1 = mem8[t0 + 1]
						a1 = mem64[stack + frame.sg]
						a1 += t1
						mem64[stack + frame.sg] = a1
						t1 = mem8[t0 + 2]
						a1 = mem64[stack + frame.sb]
						a1 += t1
						mem64[stack + frame.sb] = a1
						t1 = mem8[t0 + 3]
						a1 = mem64[stack + frame.sa]
						a1 += t1
						mem64[stack + frame.sa] = a1

						a0 = mem64[stack + frame.k]
						a0 += 1
						mem64[stack + frame.k] = a0
					end

					// Slide across x = 0 .. w-1 in O(1) per pixel
					t0 = 0
					mem64[stack + frame.x] = t0
					t1 = mem64[stack + frame.w]
					while t0 <u t1 do
						// Write averaged pixel to row_dst[x]
						t1 = t0
						t1 <<= 2
						a2 = mem64[stack + frame.row_dst]
						a2 += t1
						a1 = mem64[stack + frame.inv_c]

						a0 = mem64[stack + frame.sr]
						a0 *= a1
						a0 >>= 16
						mem8[a2 + 0] = a0
						a0 = mem64[stack + frame.sg]
						a0 *= a1
						a0 >>= 16
						mem8[a2 + 1] = a0
						a0 = mem64[stack + frame.sb]
						a0 *= a1
						a0 >>= 16
						mem8[a2 + 2] = a0
						a0 = mem64[stack + frame.sa]
						a0 *= a1
						a0 >>= 16
						mem8[a2 + 3] = a0

						// Slide window: add clamp(x + rad + 1, 0, w-1), sub clamp(x - rad, 0, w-1)
						a0 = t0
						a0 += rad_i
						a0 += 1
						a1 = mem64[stack + frame.w]
						a1 -= 1
						if a0 >s a1 then
							a0 = a1
						end
						a0 <<= 2
						a2 = mem64[stack + frame.row_src]
						a0 += a2                // add ptr

						a1 = t0
						a1 -= rad_i
						if a1 <s 0 then
							a1 = 0
						end
						a1 <<= 2
						a1 += a2                // sub ptr

						t0 = mem64[stack + frame.sr]
						t1 = mem8[a0 + 0]
						t0 += t1
						t1 = mem8[a1 + 0]
						t0 -= t1
						mem64[stack + frame.sr] = t0

						t0 = mem64[stack + frame.sg]
						t1 = mem8[a0 + 1]
						t0 += t1
						t1 = mem8[a1 + 1]
						t0 -= t1
						mem64[stack + frame.sg] = t0

						t0 = mem64[stack + frame.sb]
						t1 = mem8[a0 + 2]
						t0 += t1
						t1 = mem8[a1 + 2]
						t0 -= t1
						mem64[stack + frame.sb] = t0

						t0 = mem64[stack + frame.sa]
						t1 = mem8[a0 + 3]
						t0 += t1
						t1 = mem8[a1 + 3]
						t0 -= t1
						mem64[stack + frame.sa] = t0

						t0 = mem64[stack + frame.x]
						t0 += 1
						mem64[stack + frame.x] = t0
						t1 = mem64[stack + frame.w]
					end

					t0 = mem64[stack + frame.y]
					t0 += 1
					mem64[stack + frame.y] = t0
					t1 = mem64[stack + frame.h]
				end

				// Pass 2: O(W*H) Sliding-Window Vertical tmp -> pix
				t0 = 0
				mem64[stack + frame.x] = t0
				t1 = mem64[stack + frame.w]
				while t0 <u t1 do
					a0 = t0
					a0 <<= 2
					a1 = tmp
					a1 += a0
					mem64[stack + frame.row_src] = a1   // col_src
					a1 = pix
					a1 += a0
					mem64[stack + frame.row_dst] = a1   // col_dst

					// Initialize running sum for y = 0: sum_{k=-rad..+rad} col_src[clamp(k, 0, h-1) * stride]
					a0 = 0
					mem64[stack + frame.sr] = a0
					mem64[stack + frame.sg] = a0
					mem64[stack + frame.sb] = a0
					mem64[stack + frame.sa] = a0

					a0 = 0
					a0 -= rad_i
					mem64[stack + frame.k] = a0
					while a0 <=s rad_i do
						a1 = a0
						if a1 <s 0 then
							a1 = 0
						end
						t0 = mem64[stack + frame.h]
						t0 -= 1
						if a1 >s t0 then
							a1 = t0
						end
						t0 = mem64[stack + frame.stride]
						a1 *= t0
						t0 = mem64[stack + frame.row_src]
						t0 += a1

						t1 = mem8[t0 + 0]
						a1 = mem64[stack + frame.sr]
						a1 += t1
						mem64[stack + frame.sr] = a1
						t1 = mem8[t0 + 1]
						a1 = mem64[stack + frame.sg]
						a1 += t1
						mem64[stack + frame.sg] = a1
						t1 = mem8[t0 + 2]
						a1 = mem64[stack + frame.sb]
						a1 += t1
						mem64[stack + frame.sb] = a1
						t1 = mem8[t0 + 3]
						a1 = mem64[stack + frame.sa]
						a1 += t1
						mem64[stack + frame.sa] = a1

						a0 = mem64[stack + frame.k]
						a0 += 1
						mem64[stack + frame.k] = a0
					end

					// Slide down y = 0 .. h-1 in O(1) per pixel
					t0 = 0
					mem64[stack + frame.y] = t0
					t1 = mem64[stack + frame.h]
					while t0 <u t1 do
						a0 = mem64[stack + frame.stride]
						a0 *= t0
						a2 = mem64[stack + frame.row_dst]
						a2 += a0
						a1 = mem64[stack + frame.inv_c]

						a0 = mem64[stack + frame.sr]
						a0 *= a1
						a0 >>= 16
						mem8[a2 + 0] = a0
						a0 = mem64[stack + frame.sg]
						a0 *= a1
						a0 >>= 16
						mem8[a2 + 1] = a0
						a0 = mem64[stack + frame.sb]
						a0 *= a1
						a0 >>= 16
						mem8[a2 + 2] = a0
						a0 = mem64[stack + frame.sa]
						a0 *= a1
						a0 >>= 16
						mem8[a2 + 3] = a0

						// Slide window: add clamp(y + rad + 1, 0, h-1), sub clamp(y - rad, 0, h-1)
						a0 = t0
						a0 += rad_i
						a0 += 1
						a1 = mem64[stack + frame.h]
						a1 -= 1
						if a0 >s a1 then
							a0 = a1
						end
						a2 = mem64[stack + frame.stride]
						a0 *= a2
						t1 = mem64[stack + frame.row_src]
						a0 += t1                // add ptr

						a1 = t0
						a1 -= rad_i
						if a1 <s 0 then
							a1 = 0
						end
						a1 *= a2
						a1 += t1                // sub ptr

						t0 = mem64[stack + frame.sr]
						t1 = mem8[a0 + 0]
						t0 += t1
						t1 = mem8[a1 + 0]
						t0 -= t1
						mem64[stack + frame.sr] = t0

						t0 = mem64[stack + frame.sg]
						t1 = mem8[a0 + 1]
						t0 += t1
						t1 = mem8[a1 + 1]
						t0 -= t1
						mem64[stack + frame.sg] = t0

						t0 = mem64[stack + frame.sb]
						t1 = mem8[a0 + 2]
						t0 += t1
						t1 = mem8[a1 + 2]
						t0 -= t1
						mem64[stack + frame.sb] = t0

						t0 = mem64[stack + frame.sa]
						t1 = mem8[a0 + 3]
						t0 += t1
						t1 = mem8[a1 + 3]
						t0 -= t1
						mem64[stack + frame.sa] = t0

						t0 = mem64[stack + frame.y]
						t0 += 1
						mem64[stack + frame.y] = t0
						t1 = mem64[stack + frame.h]
					end

					t0 = mem64[stack + frame.x]
					t0 += 1
					mem64[stack + frame.x] = t0
					t1 = mem64[stack + frame.w]
				end

				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// comp_blur_separable(arg0=*CompImage img, arg1=radius_u64) -> ret0=REGI_OK|err
align 4
blur_separable:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(tmp_sz: u64), align 16
			let img @ abi.s0, rad_i @ abi.s1, tmp @ abi.s2
			img = a0
			rad_i = a1
			if rad_i <=s 0 then
				r0 = abi0.REGI_OK
			else
				t0 = mem32[img + CompImage.width]
				t1 = mem32[img + CompImage.height]
				a0 = t0
				a0 *= t1
				a0 <<= 2
				a0 += 4095
				movi @t0, 0xFFFFFFFFFFFFF000
				a0 &= t0
				if a0 == 0 then
					a0 = 4096
				end
				mem64[stack + frame.tmp_sz] = a0
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					tmp = r0
					a0 = img
					a1 = rad_i
					a2 = tmp
					invoke blur_separable_scratch
					a0 = tmp
					a1 = mem64[stack + frame.tmp_sz]
					invoke vm.free
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ---- 2. Fog Glow / Bloom Glare (Bright-Pass Extraction + 2-Pass Separable Blur + Additive Mix!) ----
align 4
glare_bloom:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(glow_img: u8[32], thr: u64, rad: u64, pct: u64, npix: u64, sz: u64, half_sz: u64), align 16
			let img @ abi.s0, pix @ abi.s1, gbuf @ abi.s2, i @ abi.s3
			img = a0
			mem64[stack + frame.thr] = a1
			mem64[stack + frame.rad] = a2
			mem64[stack + frame.pct] = a3

			pix = mem64[img + CompImage.rgba8]
			t0 = mem32[img + CompImage.width]
			t1 = mem32[img + CompImage.height]
			t0 *= t1
			mem64[stack + frame.npix] = t0

			// Single vm.alloc_rw for BOTH glow buffer + reusable blur scratch buffer!
			a0 = t0
			a0 <<= 2
			a0 += 4095
			movi @t1, 0xFFFFFFFFFFFFF000
			a0 &= t1
			if a0 == 0 then
				a0 = 4096
			end
			mem64[stack + frame.half_sz] = a0
			a0 <<= 1
			mem64[stack + frame.sz] = a0
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				gbuf = r0
				// 1. Bright-pass extract: keep RGB where luma > thr
				i = 0
				t1 = mem64[stack + frame.npix]
				while i <u t1 do
					t0 = i
					t0 <<= 2
					a0 = pix
					a0 += t0
					a1 = mem8[a0 + 0]
					a2 = mem8[a0 + 1]
					a3 = mem8[a0 + 2]
					// luma ~= (r + 2*g + b) >> 2
					t0 = a2
					t0 <<= 1
					t0 += a1
					t0 += a3
					t0 >>= 2
					t1 = mem64[stack + frame.thr]
					if t0 >u t1 then
						t0 = i
						t0 <<= 2
						t0 += gbuf
						mem8[t0 + 0] = a1
						mem8[t0 + 1] = a2
						mem8[t0 + 2] = a3
						a1 = 255
						mem8[t0 + 3] = a1
					end
					i += 1
					t1 = mem64[stack + frame.npix]
				end

				// 2. Separable blur of bright-pass buffer (2 iterations reusing single scratch buffer!)
				addr_stack @a0, frame.glow_img
				mem64[a0 + CompImage.rgba8] = gbuf
				t0 = mem32[img + CompImage.width]
				mem32[a0 + CompImage.width] = t0:32
				t0 = mem32[img + CompImage.height]
				mem32[a0 + CompImage.height] = t0:32
				a1 = mem64[stack + frame.rad]
				a2 = gbuf
				t0 = mem64[stack + frame.half_sz]
				a2 += t0
				invoke blur_separable_scratch
				addr_stack @a0, frame.glow_img
				a1 = mem64[stack + frame.rad]
				a2 = gbuf
				t0 = mem64[stack + frame.half_sz]
				a2 += t0
				invoke blur_separable_scratch

				// 3. Additive mix: pix.rgb = min(255, pix.rgb + (gbuf.rgb * pct * 655) >> 16)
				i = 0
				t1 = mem64[stack + frame.npix]
				while i <u t1 do
					t0 = i
					t0 <<= 2
					a0 = pix
					a0 += t0
					a1 = gbuf
					a1 += t0
					a3 = mem64[stack + frame.pct]
					movi @a2, 655

					t0 = mem8[a1 + 0]
					t0 *= a3
					t0 *= a2
					t0 >>= 16
					t1 = mem8[a0 + 0]
					t0 += t1
					if t0 >u 255 then
						t0 = 255
					end
					mem8[a0 + 0] = t0

					t0 = mem8[a1 + 1]
					t0 *= a3
					t0 *= a2
					t0 >>= 16
					t1 = mem8[a0 + 1]
					t0 += t1
					if t0 >u 255 then
						t0 = 255
					end
					mem8[a0 + 1] = t0

					t0 = mem8[a1 + 2]
					t0 *= a3
					t0 *= a2
					t0 >>= 16
					t1 = mem8[a0 + 2]
					t0 += t1
					if t0 >u 255 then
						t0 = 255
					end
					mem8[a0 + 2] = t0

					i += 1
					t1 = mem64[stack + frame.npix]
				end

				a0 = gbuf
				a1 = mem64[stack + frame.sz]
				invoke vm.free
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// ---- 3. Porter-Duff Alpha Over Compositing ----
align 4
alpha_over:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(npix: u64, mixv: u64), align 16
			let dst @ abi.s0, fg @ abi.s1, i @ abi.s2, d_p @ abi.s3
			dst = a0
			fg = a1
			mem64[stack + frame.mixv] = a2

			t0 = mem32[dst + CompImage.width]
			t1 = mem32[dst + CompImage.height]
			t0 *= t1
			mem64[stack + frame.npix] = t0

			i = 0
			while i <u t0 do
				t1 = i
				t1 <<= 2
				d_p = mem64[dst + CompImage.rgba8]
				d_p += t1
				a0 = mem64[fg + CompImage.rgba8]
				a0 += t1

				// eff_a = (fg.a * mixv + 128) * 257 >> 16 (exact /255 for 0..65025!)
				a1 = mem8[a0 + 3]
				a2 = mem64[stack + frame.mixv]
				a1 *= a2
				a1 += 128
				movi @a2, 257
				a1 *= a2
				a1 >>= 16
				if a1 >u 255 then
					a1 = 255
				end
				a3 = 255
				a3 -= a1                        // inv_a = 255 - eff_a

				t0 = mem8[a0 + 0]
				t0 *= a1
				t1 = mem8[d_p + 0]
				t1 *= a3
				t0 += t1
				t0 += 128
				t0 *= a2
				t0 >>= 16
				if t0 >u 255 then
					t0 = 255
				end
				mem8[d_p + 0] = t0

				t0 = mem8[a0 + 1]
				t0 *= a1
				t1 = mem8[d_p + 1]
				t1 *= a3
				t0 += t1
				t0 += 128
				t0 *= a2
				t0 >>= 16
				if t0 >u 255 then
					t0 = 255
				end
				mem8[d_p + 1] = t0

				t0 = mem8[a0 + 2]
				t0 *= a1
				t1 = mem8[d_p + 2]
				t1 *= a3
				t0 += t1
				t0 += 128
				t0 *= a2
				t0 >>= 16
				if t0 >u 255 then
					t0 = 255
				end
				mem8[d_p + 2] = t0

				t0 = mem8[d_p + 3]
				t0 += a1
				if t0 >u 255 then
					t0 = 255
				end
				mem8[d_p + 3] = t0

				i += 1
				t0 = mem64[stack + frame.npix]
			end
			r0 = abi0.REGI_OK
		end
		ret
	end

// ---- 4. Chroma Key Matte Extraction ----
align 4
chroma_key:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(kr: u64, kg: u64, kb: u64, tol: u64, npix: u64, cnt: u64), align 16
			let pix @ abi.s0, i @ abi.s1, p @ abi.s2, dsum @ abi.s3
			pix = mem64[a0 + CompImage.rgba8]
			t0 = mem32[a0 + CompImage.width]
			t1 = mem32[a0 + CompImage.height]
			t0 *= t1
			mem64[stack + frame.npix] = t0

			t0 = a1
			t0 &= 255
			mem64[stack + frame.kr] = t0
			t0 = a1
			t0 >>= 8
			t0 &= 255
			mem64[stack + frame.kg] = t0
			t0 = a1
			t0 >>= 16
			t0 &= 255
			mem64[stack + frame.kb] = t0
			mem64[stack + frame.tol] = a2
			t0 = 0
			mem64[stack + frame.cnt] = t0

			i = 0
			t1 = mem64[stack + frame.npix]
			while i <u t1 do
				p = i
				p <<= 2
				p += pix

				t0 = mem8[p + 0]
				a0 = mem64[stack + frame.kr]
				if t0 >=u a0 then
					t0 -= a0
				else
					a0 -= t0
					t0 = a0
				end
				dsum = t0

				t0 = mem8[p + 1]
				a0 = mem64[stack + frame.kg]
				if t0 >=u a0 then
					t0 -= a0
				else
					a0 -= t0
					t0 = a0
				end
				dsum += t0

				t0 = mem8[p + 2]
				a0 = mem64[stack + frame.kb]
				if t0 >=u a0 then
					t0 -= a0
				else
					a0 -= t0
					t0 = a0
				end
				dsum += t0

				a0 = mem64[stack + frame.tol]
				if dsum <=u a0 then
					t0 = 0
					mem8[p + 3] = t0
					t0 = mem64[stack + frame.cnt]
					t0 += 1
					mem64[stack + frame.cnt] = t0
				end
				i += 1
				t1 = mem64[stack + frame.npix]
			end
			r0 = mem64[stack + frame.cnt]
		end
		ret
	end

// ---- 5. Unified 87-Node Compositor Dispatcher ----
// comp_apply_node(arg0=*CompImage dst, arg1=*CompImage src_b, arg2=node_id, arg3=p0_i64, arg4=p1_i64) -> ret0=REGI_OK|err
align 4
apply_node:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(p0: i64, p1: i64, npix: u64, w: u64, h: u64, x: u64, y: u64, cx: i64, cy: i64, maxd2: u64, rg: u64, gg: u64, bg: u64, bs: u64, lbuf: u64, lsz: u64, gx: i64, gy: i64, py: u64, px: u64, c32: u64, mat: u8[36]), align 16
			let dst @ abi.s0, srcb @ abi.s1, nid @ abi.s2, i @ abi.s3
			dst = a0
			srcb = a1
			nid = a2
			mem64[stack + frame.p0] = a3
			mem64[stack + frame.p1] = a4

			if nid == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif nid >u NODE_COUNT then
				r0 = abi0.REGI_ERR_INVAL
			else
				match nid
					when NodeKind.BLUR then
						a1 = mem64[stack + frame.p0]
						if a1 <=s 0 then
							r0 = abi0.REGI_OK
						else
							a0 = dst
							invoke blur_separable
						end
					when NodeKind.GLARE_BLOOM then
						a0 = dst
						a1 = mem64[stack + frame.p0]    // thresh 0..255
						a2 = mem64[stack + frame.p1]    // radius
						a3 = 65                         // 65% bloom mix
						invoke glare_bloom
					when NodeKind.ALPHA_OVER then
						if srcb == 0 then
							r0 = abi0.REGI_ERR_INVAL
						else
							a0 = dst
							a1 = srcb
							a2 = mem64[stack + frame.p0]
							invoke alpha_over
						end
					when NodeKind.CHROMA_KEY then
						a0 = dst
						a1 = mem64[stack + frame.p0]
						a2 = mem64[stack + frame.p1]
						invoke chroma_key
						r0 = abi0.REGI_OK
					when NodeKind.INVERT then
						t0 = mem32[dst + CompImage.width]
						t1 = mem32[dst + CompImage.height]
						t0 *= t1
						mem64[stack + frame.npix] = t0
						a0 = mem64[dst + CompImage.rgba8]
						i = 0
						while i <u t0 do
							t1 = i
							t1 <<= 2
							a1 = a0
							a1 += t1
							t1 = 255
							a2 = mem8[a1 + 0]
							t1 -= a2
							mem8[a1 + 0] = t1
							t1 = 255
							a2 = mem8[a1 + 1]
							t1 -= a2
							mem8[a1 + 1] = t1
							t1 = 255
							a2 = mem8[a1 + 2]
							t1 -= a2
							mem8[a1 + 2] = t1
							i += 1
							t0 = mem64[stack + frame.npix]
						end
						r0 = abi0.REGI_OK
					when NodeKind.BRIGHT_CONTRAST then
						// p0 = brightness offset [-255..+255], p1 = contrast gain % (100 = 1.0x)
						t0 = mem32[dst + CompImage.width]
						t1 = mem32[dst + CompImage.height]
						t0 *= t1
						mem64[stack + frame.npix] = t0
						a0 = mem64[dst + CompImage.rgba8]
						a3 = mem64[stack + frame.p0]
						a4 = mem64[stack + frame.p1]
						if a4 == 0 then
							a4 = 100
						end
						i = 0
						while i <u t0 do
							t1 = i
							t1 <<= 2
							a1 = a0
							a1 += t1

							// c' = clamp(((c - 128) * a4 * 655) / 65536 + 128 + a3, 0, 255)
							movi @a2, 655
							t1 = mem8[a1 + 0]
							t1 -= 128
							t1 *= a4
							t1 *= a2
							if t1 <s 0 then
								t1 = -t1
								t1 >>= 16
								t1 = -t1
							else
								t1 >>= 16
							end
							t1 += 128
							t1 += a3
							if t1 <s 0 then
								t1 = 0
							end
							if t1 >s 255 then
								t1 = 255
							end
							mem8[a1 + 0] = t1

							t1 = mem8[a1 + 1]
							t1 -= 128
							t1 *= a4
							t1 *= a2
							if t1 <s 0 then
								t1 = -t1
								t1 >>= 16
								t1 = -t1
							else
								t1 >>= 16
							end
							t1 += 128
							t1 += a3
							if t1 <s 0 then
								t1 = 0
							end
							if t1 >s 255 then
								t1 = 255
							end
							mem8[a1 + 1] = t1

							t1 = mem8[a1 + 2]
							t1 -= 128
							t1 *= a4
							t1 *= a2
							if t1 <s 0 then
								t1 = -t1
								t1 >>= 16
								t1 = -t1
							else
								t1 >>= 16
							end
							t1 += 128
							t1 += a3
							if t1 <s 0 then
								t1 = 0
							end
							if t1 >s 255 then
								t1 = 255
							end
							mem8[a1 + 2] = t1

							i += 1
							t0 = mem64[stack + frame.npix]
						end
						r0 = abi0.REGI_OK
					when NodeKind.VIGNETTE then
						// Smooth radial vignette darkening corners by up to p0% (e.g. 35); p0 <= 0 -> no-op
						t0 = mem64[stack + frame.p0]
						if t0 <=s 0 then
							r0 = abi0.REGI_OK
						else
							t0 = mem32[dst + CompImage.width]
							mem64[stack + frame.w] = t0
							t1 = t0
							t1 >>= 1
							mem64[stack + frame.cx] = t1
							t0 = mem32[dst + CompImage.height]
							mem64[stack + frame.h] = t0
							t1 = t0
							t1 >>= 1
							mem64[stack + frame.cy] = t1
							a0 = mem64[stack + frame.cx]
							a0 *= a0
							a1 = mem64[stack + frame.cy]
							a1 *= a1
							a0 += a1
							if a0 == 0 then
								a0 = 1
							end
							// Precompute inv_d2 = floor((p0 * 65536) / maxd2) ONCE!
							r0 = i64_to_f64(a0)
							mem64[stack + frame.maxd2] = r0
							a0 = mem64[stack + frame.p0]
							r0 = i64_to_f64(a0)
							a0 := r0
							movi @a1, 0x40F0000000000000    // 65536.0
							r0 = f64_mul(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.maxd2]
							r0 = f64_div(a0, a1)
							a0 := r0
							r0 = f64_to_i64(a0)
							mem64[stack + frame.maxd2] = r0

							t0 = 0
							mem64[stack + frame.y] = t0
							t1 = mem64[stack + frame.h]
							while t0 <u t1 do
								t0 = 0
								mem64[stack + frame.x] = t0
								t1 = mem64[stack + frame.w]
								while t0 <u t1 do
									a0 = t0
									a1 = mem64[stack + frame.cx]
									a0 -= a1
									a0 *= a0
									a1 = mem64[stack + frame.y]
									a2 = mem64[stack + frame.cy]
									a1 -= a2
									a1 *= a1
									a0 += a1                // d2
									// atten = (d2 * inv_d2) >> 16
									a1 = mem64[stack + frame.maxd2]
									a0 *= a1
									a0 >>= 16
									if a0 >u 85 then
										a0 = 85
									end
									a1 = 100
									a1 -= a0                // scale 15..100

									t0 = mem64[stack + frame.y]
									t1 = mem64[stack + frame.w]
									t0 *= t1
									t1 = mem64[stack + frame.x]
									t0 += t1
									t0 <<= 2
									a0 = mem64[dst + CompImage.rgba8]
									a0 += t0
									movi @a2, 655

									t0 = mem8[a0 + 0]
									t0 *= a1
									t0 *= a2
									t0 >>= 16
									mem8[a0 + 0] = t0
									t0 = mem8[a0 + 1]
									t0 *= a1
									t0 *= a2
									t0 >>= 16
									mem8[a0 + 1] = t0
									t0 = mem8[a0 + 2]
									t0 *= a1
									t0 *= a2
									t0 >>= 16
									mem8[a0 + 2] = t0

									t0 = mem64[stack + frame.x]
									t0 += 1
									mem64[stack + frame.x] = t0
									t1 = mem64[stack + frame.w]
								end
								t0 = mem64[stack + frame.y]
								t0 += 1
								mem64[stack + frame.y] = t0
								t1 = mem64[stack + frame.h]
							end
							r0 = abi0.REGI_OK
						end
					when NodeKind.COLOR_BALANCE then
						// p0 = packed u16 RGB gain %: [15:0]=R%, [31:16]=G%, [47:32]=B% (0 -> identity 100/100/100)
						t0 = mem64[stack + frame.p0]
						if t0 == 0 then
							t1 = 100
							mem64[stack + frame.rg] = t1
							mem64[stack + frame.gg] = t1
							mem64[stack + frame.bg] = t1
						else
							t1 = t0
							t1 &= 0xFFFF
							mem64[stack + frame.rg] = t1
							t1 = t0
							t1 >>= 16
							t1 &= 0xFFFF
							mem64[stack + frame.gg] = t1
							t1 = t0
							t1 >>= 32
							t1 &= 0xFFFF
							mem64[stack + frame.bg] = t1
						end
						addr_stack @a2, frame.mat
						a1 = 0
						mem32[a2 + 4] = a1:32
						mem32[a2 + 8] = a1:32
						mem32[a2 + 12] = a1:32
						mem32[a2 + 20] = a1:32
						mem32[a2 + 24] = a1:32
						mem32[a2 + 28] = a1:32
						a0 = mem64[stack + frame.rg]
						r0 = i64_to_f64(a0)
						a0 := r0
						movi @a1, CMP_F64_100
						r0 = f64_div(a0, a1)
						a0 := r0
						r0 = f64_to_f32(a0)
						mem32[a2 + 0] = r0:32
						a0 = mem64[stack + frame.gg]
						r0 = i64_to_f64(a0)
						a0 := r0
						movi @a1, CMP_F64_100
						r0 = f64_div(a0, a1)
						a0 := r0
						r0 = f64_to_f32(a0)
						mem32[a2 + 16] = r0:32
						a0 = mem64[stack + frame.bg]
						r0 = i64_to_f64(a0)
						a0 := r0
						movi @a1, CMP_F64_100
						r0 = f64_div(a0, a1)
						a0 := r0
						r0 = f64_to_f32(a0)
						mem32[a2 + 32] = r0:32
						a0 = dst
						addr_stack @a1, frame.mat
						invoke _comp_apply_mat3
						r0 = abi0.REGI_OK
					when NodeKind.PIXELATE then
						// p0 = block size in pixels (default 4 if < 2)
						t0 = mem64[stack + frame.p0]
						if t0 <s 2 then
							t0 = 4
						end
						mem64[stack + frame.bs] = t0
						t0 = mem32[dst + CompImage.width]
						mem64[stack + frame.w] = t0
						t0 = mem32[dst + CompImage.height]
						mem64[stack + frame.h] = t0
						a0 = mem64[dst + CompImage.rgba8]

						t0 = 0
						mem64[stack + frame.y] = t0
						t1 = mem64[stack + frame.h]
						while t0 <u t1 do
							t0 = 0
							mem64[stack + frame.x] = t0
							t1 = mem64[stack + frame.w]
							while t0 <u t1 do
								// Sample representative top-left pixel (x, y)
								a1 = mem64[stack + frame.y]
								a2 = mem64[stack + frame.w]
								a1 *= a2
								a1 += t0
								a1 <<= 2
								a3 = mem32[a0 + a1]
								mem64[stack + frame.c32] = a3

								// Fill block [y..min(y+bs,h)) x [x..min(x+bs,w))
								a1 = mem64[stack + frame.y]
								mem64[stack + frame.py] = a1
								a2 = a1
								a3 = mem64[stack + frame.bs]
								a2 += a3
								t1 = mem64[stack + frame.h]
								if a2 >u t1 then
									a2 = t1
								end
								while a1 <u a2 do
									a3 = mem64[stack + frame.x]
									mem64[stack + frame.px] = a3
									t0 = a3
									t1 = mem64[stack + frame.bs]
									t0 += t1
									t1 = mem64[stack + frame.w]
									if t0 >u t1 then
										t0 = t1
									end
									while a3 <u t0 do
										t1 = a1
										a4 = mem64[stack + frame.w]
										t1 *= a4
										t1 += a3
										t1 <<= 2
										a4 = mem64[stack + frame.c32]
										mem32[a0 + t1] = a4:32
										a3 += 1
									end
									a1 += 1
								end

								t0 = mem64[stack + frame.x]
								t1 = mem64[stack + frame.bs]
								t0 += t1
								mem64[stack + frame.x] = t0
								t1 = mem64[stack + frame.w]
							end
							t0 = mem64[stack + frame.y]
							t1 = mem64[stack + frame.bs]
							t0 += t1
							mem64[stack + frame.y] = t0
							t1 = mem64[stack + frame.h]
						end
						r0 = abi0.REGI_OK
					when NodeKind.SOBEL_EDGE then
						// 3x3 Sobel luminance edge magnitude -> grayscale (mag, mag, mag, 255)
						t0 = mem32[dst + CompImage.width]
						mem64[stack + frame.w] = t0
						t1 = mem32[dst + CompImage.height]
						mem64[stack + frame.h] = t1
						t0 *= t1
						mem64[stack + frame.npix] = t0
						if t0 == 0 then
							r0 = abi0.REGI_OK
						else
							a0 = t0
							a0 += 4095
							movi @t1, 0xFFFFFFFFFFFFF000
							a0 &= t1
							mem64[stack + frame.lsz] = a0
							invoke vm.alloc_rw
							if r0 == 0 then
								r0 = abi0.REGI_ERR_OOM
							else
								mem64[stack + frame.lbuf] = r0
								// Pass 1: extract luma = (r + 2*g + b) >> 2 into lbuf
								a1 = r0
								a0 = mem64[dst + CompImage.rgba8]
								i = 0
								t1 = mem64[stack + frame.npix]
								while i <u t1 do
									t0 = i
									t0 <<= 2
									a2 = a0
									a2 += t0
									t0 = mem8[a2 + 1]
									t0 <<= 1
									a3 = mem8[a2 + 0]
									t0 += a3
									a3 = mem8[a2 + 2]
									t0 += a3
									t0 >>= 2
									mem8[a1 + i] = t0
									i += 1
								end

								// Pass 2: 3x3 Sobel gx, gy -> mag = min(255, |gx| + |gy|)
								t0 = 0
								mem64[stack + frame.y] = t0
								t1 = mem64[stack + frame.h]
								while t0 <u t1 do
									// ym = max(y-1, 0), yp = min(y+1, h-1)
									a0 = 0
									mem64[stack + frame.x] = a0
									a1 = mem64[stack + frame.w]
									while a0 <u a1 do
										// Compute 3 clamped row offsets (r0_off, r1_off, r2_off) & 3 clamped cols (xm, x, xp)
										// ym
										t0 = mem64[stack + frame.y]
										if t0 >u 0 then
											t0 -= 1
										end
										t1 = mem64[stack + frame.w]
										t0 *= t1
										mem64[stack + frame.rg] = t0    // row ym * w

										// y0
										t0 = mem64[stack + frame.y]
										t0 *= t1
										mem64[stack + frame.gg] = t0    // row y * w

										// yp
										t0 = mem64[stack + frame.y]
										t0 += 1
										a2 = mem64[stack + frame.h]
										a2 -= 1
										if t0 >u a2 then
											t0 = a2
										end
										t0 *= t1
										mem64[stack + frame.bg] = t0    // row yp * w

										// xm in cx, xp in cy
										t0 = a0
										if t0 >u 0 then
											t0 -= 1
										end
										mem64[stack + frame.cx] = t0
										t0 = a0
										t0 += 1
										a2 = a1
										a2 -= 1
										if t0 >u a2 then
											t0 = a2
										end
										mem64[stack + frame.cy] = t0

										a3 = mem64[stack + frame.lbuf]
										// gx = -tl + tr - 2*ml + 2*mr - bl + br
										// gy = -tl - 2*tc - tr + bl + 2*bc + br
										// tl = lbuf[rg + cx]
										t0 = mem64[stack + frame.rg]
										t1 = mem64[stack + frame.cx]
										t0 += t1
										t0 = mem8[a3 + t0]
										a4 = 0
										a4 -= t0
										mem64[stack + frame.gx] = a4
										mem64[stack + frame.gy] = a4

										// tc = lbuf[rg + x]
										t0 = mem64[stack + frame.rg]
										t0 += a0
										t0 = mem8[a3 + t0]
										t0 <<= 1
										t1 = mem64[stack + frame.gy]
										t1 -= t0
										mem64[stack + frame.gy] = t1

										// tr = lbuf[rg + cy]
										t0 = mem64[stack + frame.rg]
										t1 = mem64[stack + frame.cy]
										t0 += t1
										t0 = mem8[a3 + t0]
										t1 = mem64[stack + frame.gx]
										t1 += t0
										mem64[stack + frame.gx] = t1
										t1 = mem64[stack + frame.gy]
										t1 -= t0
										mem64[stack + frame.gy] = t1

										// ml = lbuf[gg + cx]
										t0 = mem64[stack + frame.gg]
										t1 = mem64[stack + frame.cx]
										t0 += t1
										t0 = mem8[a3 + t0]
										t0 <<= 1
										t1 = mem64[stack + frame.gx]
										t1 -= t0
										mem64[stack + frame.gx] = t1

										// mr = lbuf[gg + cy]
										t0 = mem64[stack + frame.gg]
										t1 = mem64[stack + frame.cy]
										t0 += t1
										t0 = mem8[a3 + t0]
										t0 <<= 1
										t1 = mem64[stack + frame.gx]
										t1 += t0
										mem64[stack + frame.gx] = t1

										// bl = lbuf[bg + cx]
										t0 = mem64[stack + frame.bg]
										t1 = mem64[stack + frame.cx]
										t0 += t1
										t0 = mem8[a3 + t0]
										t1 = mem64[stack + frame.gx]
										t1 -= t0
										mem64[stack + frame.gx] = t1
										t1 = mem64[stack + frame.gy]
										t1 += t0
										mem64[stack + frame.gy] = t1

										// bc = lbuf[bg + x]
										t0 = mem64[stack + frame.bg]
										t0 += a0
										t0 = mem8[a3 + t0]
										t0 <<= 1
										t1 = mem64[stack + frame.gy]
										t1 += t0
										mem64[stack + frame.gy] = t1

										// br = lbuf[bg + cy]
										t0 = mem64[stack + frame.bg]
										t1 = mem64[stack + frame.cy]
										t0 += t1
										t0 = mem8[a3 + t0]
										t1 = mem64[stack + frame.gx]
										t1 += t0
										mem64[stack + frame.gx] = t1
										t1 = mem64[stack + frame.gy]
										t1 += t0
										mem64[stack + frame.gy] = t1

										// mag = min(255, |gx| + |gy|)
										t0 = mem64[stack + frame.gx]
										if t0 <s 0 then
											t0 = -t0
										end
										t1 = mem64[stack + frame.gy]
										if t1 <s 0 then
											t1 = -t1
										end
										t0 += t1
										if t0 >u 255 then
											t0 = 255
										end

										// Write (mag, mag, mag, 255) to dst
										a2 = mem64[stack + frame.gg]
										a2 += a0
										a2 <<= 2
										a4 = mem64[dst + CompImage.rgba8]
										a4 += a2
										mem8[a4 + 0] = t0
										mem8[a4 + 1] = t0
										mem8[a4 + 2] = t0
										t1 = 255
										mem8[a4 + 3] = t1

										a0 = mem64[stack + frame.x]
										a0 += 1
										mem64[stack + frame.x] = a0
										a1 = mem64[stack + frame.w]
									end
									t0 = mem64[stack + frame.y]
									t0 += 1
									mem64[stack + frame.y] = t0
									t1 = mem64[stack + frame.h]
								end

								a0 = mem64[stack + frame.lbuf]
								a1 = mem64[stack + frame.lsz]
								invoke vm.free
								r0 = abi0.REGI_OK
							end
						end
					when NodeKind.WARM_GRADE then
						// Warm highlight / cool shadow split-tone; p0 = strength % (default 30, clamped 0..100)
						t0 = mem64[stack + frame.p0]
						if t0 <=s 0 then
							t0 = 30
						end
						if t0 >s 100 then
							t0 = 100
						end
						mem64[stack + frame.bs] = t0
						t0 = mem32[dst + CompImage.width]
						t1 = mem32[dst + CompImage.height]
						t0 *= t1
						mem64[stack + frame.npix] = t0
						a0 = mem64[dst + CompImage.rgba8]
						a4 = mem64[stack + frame.bs]
						i = 0
						while i <u t0 do
							t1 = i
							t1 <<= 2
							a1 = a0
							a1 += t1
							// luma = (r + 2*g + b) >> 2
							a2 = mem8[a1 + 1]
							a2 <<= 1
							a3 = mem8[a1 + 0]
							a2 += a3
							a3 = mem8[a1 + 2]
							a2 += a3
							a2 >>= 2                // hi = luma [0..255]
							a3 = 255
							a3 -= a2                // lo = 255 - luma [0..255]

							// R' = clamp(R + ((hi*str)>>8) - ((lo*str)>>9), 0, 255)
							t0 = a2
							t0 *= a4
							t0 >>= 8
							t1 = a3
							t1 *= a4
							t1 >>= 9
							t0 -= t1
							t1 = mem8[a1 + 0]
							t1 += t0
							if t1 <s 0 then
								t1 = 0
							end
							if t1 >s 255 then
								t1 = 255
							end
							mem8[a1 + 0] = t1

							// G' = clamp(G + ((hi*str)>>9), 0, 255)
							t0 = a2
							t0 *= a4
							t0 >>= 9
							t1 = mem8[a1 + 1]
							t1 += t0
							if t1 >s 255 then
								t1 = 255
							end
							mem8[a1 + 1] = t1

							// B' = clamp(B + ((lo*str)>>8) - ((hi*str)>>9), 0, 255)
							t0 = a3
							t0 *= a4
							t0 >>= 8
							t1 = a2
							t1 *= a4
							t1 >>= 9
							t0 -= t1
							t1 = mem8[a1 + 2]
							t1 += t0
							if t1 <s 0 then
								t1 = 0
							end
							if t1 >s 255 then
								t1 = 255
							end
							mem8[a1 + 2] = t1

							i += 1
							t0 = mem64[stack + frame.npix]
						end
						r0 = abi0.REGI_OK
					when NodeKind.EXPOSURE then
						a0 = dst
						a1 = mem64[stack + frame.p0]
						invoke _comp_exposure
					when NodeKind.GAMMA then
						a0 = dst
						a1 = mem64[stack + frame.p0]
						invoke _comp_gamma
					when NodeKind.SATURATION then
						a0 = dst
						a1 = mem64[stack + frame.p0]
						invoke _comp_saturation
					when NodeKind.MIX_ADD then
						a0 = dst
						a1 = srcb
						a2 = mem64[stack + frame.p0]
						invoke _comp_mix_add
					when NodeKind.MIX_MULTIPLY then
						a0 = dst
						a1 = srcb
						a2 = mem64[stack + frame.p0]
						invoke _comp_mix_mul
					when NodeKind.SHARPEN then
						a0 = dst
						a1 = mem64[stack + frame.p0]
						invoke _comp_sharpen
					else
						// Unimplemented compositor nodes (18..87)
						r0 = abi0.REGI_ERR_UNSUP
				end
			end
		end
		ret
	end

// ---- 6. Exposure (EV centi-stops: +100 => +1 EV = 2x, -100 => -1 EV = 0.5x) ----
align 4
_comp_exposure:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, locals(mat: u8[36]), align 16
			let img @ abi.s0, scale_f32 @ abi.s1
			img = a0

			// Clamp ev_centi to [-800, +800]
			t0 = a1
			movi @t1, -800
			if t0 <s t1 then
				t0 = t1
			end
			movi @t1, 800
			if t0 >s t1 then
				t0 = t1
			end

			// scale = exp2(ev_centi / 100.0), rounded to f32 for the SIMD color matrix
			a0 = t0
			r0 = i64_to_f64(a0)
			a0 := r0
			movi @a1, CMP_F64_100
			r0 = f64_div(a0, a1)
			a0 := r0
			invoke fb.exp2
			a0 := r0
			r0 = f64_to_f32(a0)
			scale_f32 = r0

			addr_stack @a2, frame.mat
			a0 = 0
			mem32[a2 + 4] = a0:32
			mem32[a2 + 8] = a0:32
			mem32[a2 + 12] = a0:32
			mem32[a2 + 20] = a0:32
			mem32[a2 + 24] = a0:32
			mem32[a2 + 28] = a0:32
			r0 = scale_f32
			mem32[a2 + 0] = r0:32
			mem32[a2 + 16] = r0:32
			mem32[a2 + 32] = r0:32

			a0 = img
			addr_stack @a1, frame.mat
			invoke _comp_apply_mat3
		end
		ret
	end

// ---- 7. Gamma Correction via 256-entry power-law LUT (p0 = gamma %: 100=1.0, 220=2.2, 50=0.5) ----
align 4
_comp_gamma:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(lut: u8[256], gam_f: u64), align 16
			let pix @ abi.s0, npix @ abi.s1, idx @ abi.s2, lptr @ abi.s3
			pix = mem64[a0 + CompImage.rgba8]
			t0 = mem32[a0 + CompImage.width]
			t1 = mem32[a0 + CompImage.height]
			t0 *= t1
			npix = t0

			// Clamp gamma_pct to [1..1000] (<= 0 defaults to 100 = 1.0)
			t0 = a1
			if t0 <=s 0 then
				t0 = 100
			end
			movi @t1, 1000
			if t0 >s t1 then
				t0 = t1
			end

			a0 = t0
			r0 = i64_to_f64(a0)
			a0 := r0
			movi @a1, CMP_F64_100
			r0 = f64_div(a0, a1)
			mem64[stack + frame.gam_f] = r0

			// Precompute 256-byte LUT: lut[k] = clamp(round(255 * (k/255)^gamma), 0, 255)
			addr_stack @lptr, frame.lut
			t0 = 0
			mem8[lptr + 0] = t0
			t0 = 255
			mem8[lptr + 255] = t0
			idx = 1
			while idx <u 255 do
				a0 = idx
				r0 = i64_to_f64(a0)
				a0 := r0
				movi @a1, CMP_F64_255
				r0 = f64_div(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.gam_f]
				invoke fb.pow
				a0 := r0
				movi @a1, CMP_F64_255
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, CMP_F64_HALF
				r0 = f64_add(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				if r0 <s 0 then
					r0 = 0
				end
				if r0 >s 255 then
					r0 = 255
				end
				mem8[lptr + idx] = r0
				idx += 1
			end

			// Apply LUT to RGB channels (preserve A)
			idx = 0
			while idx <u npix do
				t0 = idx
				t0 <<= 2
				a0 = pix
				a0 += t0

				t1 = mem8[a0 + 0]
				t1 = mem8[lptr + t1]
				mem8[a0 + 0] = t1

				t1 = mem8[a0 + 1]
				t1 = mem8[lptr + t1]
				mem8[a0 + 1] = t1

				t1 = mem8[a0 + 2]
				t1 = mem8[lptr + t1]
				mem8[a0 + 2] = t1

				idx += 1
			end
			r0 = abi0.REGI_OK
		end
		ret
	end

// ---- 8. Luma-Preserving Saturation (p0 = sat %: 0=grayscale, 100=identity, 200=2.0x) ----
align 4
_comp_saturation:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(mat: u8[36]), align 16
			let img @ abi.s0, sat_f @ abi.s1, inv_f @ abi.s2, matp @ abi.s3, prod_f @ abi.s4
			img = a0

			// Clamp sat_pct to [0..400]
			t0 = a1
			if t0 <s 0 then
				t0 = 0
			end
			movi @t1, 400
			if t0 >s t1 then
				t0 = t1
			end

			// s = sat_pct / 100.0; matrix M = s*I + (1-s)*luma_row (Rec.601 77/150/29)
			a0 = t0
			r0 = i64_to_f64(a0)
			a0 := r0
			movi @a1, CMP_F64_100
			r0 = f64_div(a0, a1)
			sat_f = r0
			movi @a0, CMP_F64_ONE
			a1 = sat_f
			r0 = f64_sub(a0, a1)
			inv_f = r0
			addr_stack @matp, frame.mat

			// Red column: p_r = (1-s)*77/256; m00 = s + p_r, m10 = m20 = p_r
			movi @a0, CMP_F64_LUMA_R
			a1 = inv_f
			r0 = f64_mul(a0, a1)
			prod_f = r0
			a0 = sat_f
			a1 = prod_f
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_to_f32(a0)
			mem32[matp + 0] = r0:32
			a0 = prod_f
			r0 = f64_to_f32(a0)
			mem32[matp + 12] = r0:32
			mem32[matp + 24] = r0:32

			// Green column: p_g = (1-s)*150/256; m11 = s + p_g, m01 = m21 = p_g
			movi @a0, CMP_F64_LUMA_G
			a1 = inv_f
			r0 = f64_mul(a0, a1)
			prod_f = r0
			a0 = sat_f
			a1 = prod_f
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_to_f32(a0)
			mem32[matp + 16] = r0:32
			a0 = prod_f
			r0 = f64_to_f32(a0)
			mem32[matp + 4] = r0:32
			mem32[matp + 28] = r0:32

			// Blue column: p_b = (1-s)*29/256; m22 = s + p_b, m02 = m12 = p_b
			movi @a0, CMP_F64_LUMA_B
			a1 = inv_f
			r0 = f64_mul(a0, a1)
			prod_f = r0
			a0 = sat_f
			a1 = prod_f
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_to_f32(a0)
			mem32[matp + 32] = r0:32
			a0 = prod_f
			r0 = f64_to_f32(a0)
			mem32[matp + 8] = r0:32
			mem32[matp + 20] = r0:32

			a0 = img
			a1 = matp
			invoke _comp_apply_mat3
		end
		ret
	end

// ---- 9. Additive Mix: dst.rgb = clamp(dst.rgb + src_b.rgb * fac / 255, 0, 255) ----
align 4
_comp_mix_add:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let dpix @ abi.s0, spix @ abi.s1, npix @ abi.s2, fac @ abi.s3, i @ abi.s4
			if a0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif a1 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				dpix = mem64[a0 + CompImage.rgba8]
				spix = mem64[a1 + CompImage.rgba8]
				if dpix == 0 then
					r0 = abi0.REGI_ERR_INVAL
				elseif spix == 0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					t0 = mem32[a0 + CompImage.width]
					t1 = mem32[a0 + CompImage.height]
					t0 *= t1
					npix = t0

					t0 = mem32[a1 + CompImage.width]
					t1 = mem32[a1 + CompImage.height]
					t0 *= t1
					if t0 <u npix then
						npix = t0
					end

					fac = a2
					if fac <s 0 then
						fac = 0
					end
					if fac >s 255 then
						fac = 255
					end

					movi @a3, 257
					i = 0
					while i <u npix do
						t0 = i
						t0 <<= 2
						a0 = dpix
						a0 += t0
						a1 = spix
						a1 += t0

						a2 = 0
						while a2 <u 3 do
							t0 = mem8[a1 + a2]
							t0 *= fac
							t0 += 128
							t0 *= a3
							t0 >>= 16
							t1 = mem8[a0 + a2]
							t0 += t1
							if t0 >u 255 then
								t0 = 255
							end
							mem8[a0 + a2] = t0
							a2 += 1
						end

						i += 1
					end
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ---- 10. Multiplicative Mix: dst.rgb = lerp(dst.rgb, dst.rgb * src_b.rgb / 255, fac / 255) ----
align 4
_comp_mix_mul:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv_f: u64), align 16
			let dpix @ abi.s0, spix @ abi.s1, npix @ abi.s2, fac @ abi.s3, i @ abi.s4
			if a0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif a1 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				dpix = mem64[a0 + CompImage.rgba8]
				spix = mem64[a1 + CompImage.rgba8]
				if dpix == 0 then
					r0 = abi0.REGI_ERR_INVAL
				elseif spix == 0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					t0 = mem32[a0 + CompImage.width]
					t1 = mem32[a0 + CompImage.height]
					t0 *= t1
					npix = t0

					t0 = mem32[a1 + CompImage.width]
					t1 = mem32[a1 + CompImage.height]
					t0 *= t1
					if t0 <u npix then
						npix = t0
					end

					fac = a2
					if fac <s 0 then
						fac = 0
					end
					if fac >s 255 then
						fac = 255
					end
					t0 = 255
					t0 -= fac
					mem64[stack + frame.inv_f] = t0

					movi @a3, 257
					i = 0
					while i <u npix do
						t0 = i
						t0 <<= 2
						a0 = dpix
						a0 += t0
						a1 = spix
						a1 += t0
						a4 = mem64[stack + frame.inv_f]

						a2 = 0
						while a2 <u 3 do
							// mul_c = (dst.c * src.c + 128) * 257 >> 16
							t0 = mem8[a0 + a2]
							t1 = mem8[a1 + a2]
							t1 *= t0
							t1 += 128
							t1 *= a3
							t1 >>= 16
							// out_c = (mul_c * fac + dst.c * inv_fac + 128) * 257 >> 16
							t1 *= fac
							t0 *= a4
							t0 += t1
							t0 += 128
							t0 *= a3
							t0 >>= 16
							if t0 >u 255 then
								t0 = 255
							end
							mem8[a0 + a2] = t0
							a2 += 1
						end

						i += 1
					end
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ---- 11. 3x3 Unsharp-Mask Sharpen (p0 = strength %: <=0 defaults to 100 = 1.0x, clamped 1..500) ----
align 4
_comp_sharpen:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(w: u64, h: u64, stride: u64, bsz: u64, amt_q: u64, y: u64, x: u64, rm: u64, r0_o: u64, rp: u64, xm: u64, x0_o: u64, xp: u64, acc: u64), align 16
			let dpix @ abi.s0, spix @ abi.s1, chan @ abi.s2, tmp @ abi.s3, rnd @ abi.s4
			dpix = mem64[a0 + CompImage.rgba8]
			t0 = mem32[a0 + CompImage.width]
			mem64[stack + frame.w] = t0
			t1 = mem32[a0 + CompImage.height]
			mem64[stack + frame.h] = t1

			movi @a2, 16384
			if dpix == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif t0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif t1 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif t0 >u a2 then
				r0 = abi0.REGI_ERR_INVAL
			elseif t1 >u a2 then
				r0 = abi0.REGI_ERR_INVAL
			else
				// Clamp strength % to [1..500] (default 100 if <= 0)
				tmp = a1
				if tmp <=s 0 then
					tmp = 100
				end
				movi @a2, 500
				if tmp >s a2 then
					tmp = a2
				end

				// amt_q = to_i64(strength * 65536.0 / 100.0 + 0.5)
				a0 = tmp
				r0 = i64_to_f64(a0)
				a0 := r0
				movi @a1, CMP_F64_65536
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, CMP_F64_100
				r0 = f64_div(a0, a1)
				a0 := r0
				movi @a1, CMP_F64_HALF
				r0 = f64_add(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.amt_q] = r0

				t0 = mem64[stack + frame.w]
				t1 = t0
				t1 <<= 2
				mem64[stack + frame.stride] = t1
				a2 = mem64[stack + frame.h]
				t1 *= a2                            // raw_bytes = w * h * 4
				tmp = t1
				t1 += 4095
				movi @a0, 0xFFFFFFFFFFFFF000
				t1 &= a0
				if t1 == 0 then
					t1 = 4096
				end
				mem64[stack + frame.bsz] = t1

				a0 = t1
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					spix = r0
					a0 = spix
					a1 = dpix
					a2 = tmp
					invoke smem.copy

					movi @rnd, 32768
					t0 = 0
					mem64[stack + frame.y] = t0
					t1 = mem64[stack + frame.h]
					while t0 <u t1 do
						// Clamped row byte offsets rm, r0_o, rp
						a2 = mem64[stack + frame.stride]
						a0 = t0
						if a0 >u 0 then
							a0 -= 1
						end
						a0 *= a2
						mem64[stack + frame.rm] = a0

						a0 = t0
						a0 *= a2
						mem64[stack + frame.r0_o] = a0

						a0 = t0
						a0 += 1
						a1 = t1
						a1 -= 1
						if a0 >u a1 then
							a0 = a1
						end
						a0 *= a2
						mem64[stack + frame.rp] = a0

						t0 = 0
						mem64[stack + frame.x] = t0
						t1 = mem64[stack + frame.w]
						while t0 <u t1 do
							// Clamped col byte offsets xm, x0_o, xp
							a0 = t0
							if a0 >u 0 then
								a0 -= 1
							end
							a0 <<= 2
							mem64[stack + frame.xm] = a0

							a0 = t0
							a0 <<= 2
							mem64[stack + frame.x0_o] = a0

							a0 = t0
							a0 += 1
							a1 = t1
							a1 -= 1
							if a0 >u a1 then
								a0 = a1
							end
							a0 <<= 2
							mem64[stack + frame.xp] = a0

							// 3x3 Gaussian blur [1 2 1; 2 4 2; 1 2 1] / 16 + unsharp mask per RGB channel
							chan = 0
							while chan <u 3 do
								// Top row: tl + 2*tc + tr
								a0 = mem64[stack + frame.rm]
								a0 += spix
								a0 += chan
								a1 = mem64[stack + frame.xm]
								tmp = mem8[a0 + a1]
								a1 = mem64[stack + frame.x0_o]
								a2 = mem8[a0 + a1]
								a2 <<= 1
								tmp += a2
								a1 = mem64[stack + frame.xp]
								a2 = mem8[a0 + a1]
								tmp += a2

								// Middle row: 2*ml + 4*mc + 2*mr
								a0 = mem64[stack + frame.r0_o]
								a0 += spix
								a0 += chan
								a1 = mem64[stack + frame.xm]
								a2 = mem8[a0 + a1]
								a2 <<= 1
								tmp += a2
								a1 = mem64[stack + frame.x0_o]
								a3 = mem8[a0 + a1]          // mc (center pixel)
								a2 = a3
								a2 <<= 2
								tmp += a2
								a1 = mem64[stack + frame.xp]
								a2 = mem8[a0 + a1]
								a2 <<= 1
								tmp += a2

								// Bottom row: bl + 2*bc + br
								a0 = mem64[stack + frame.rp]
								a0 += spix
								a0 += chan
								a1 = mem64[stack + frame.xm]
								a2 = mem8[a0 + a1]
								tmp += a2
								a1 = mem64[stack + frame.x0_o]
								a2 = mem8[a0 + a1]
								a2 <<= 1
								tmp += a2
								a1 = mem64[stack + frame.xp]
								a2 = mem8[a0 + a1]
								tmp += a2

								// blur = (sum + 8) >> 4; diff = mc - blur
								tmp += 8
								tmp >>= 4
								a4 = a3
								a4 -= tmp

								a2 = mem64[stack + frame.amt_q]
								if a4 <s 0 then
									a4 = -a4
									a4 *= a2
									a4 += rnd
									a4 >>= 16
									a4 = -a4
								else
									a4 *= a2
									a4 += rnd
									a4 >>= 16
								end

								a3 += a4
								if a3 <s 0 then
									a3 = 0
								end
								if a3 >s 255 then
									a3 = 255
								end

								a0 = mem64[stack + frame.r0_o]
								a1 = mem64[stack + frame.x0_o]
								a0 += a1
								a0 += chan
								mem8[dpix + a0] = a3

								chan += 1
							end

							t0 = mem64[stack + frame.x]
							t0 += 1
							mem64[stack + frame.x] = t0
							t1 = mem64[stack + frame.w]
						end

						t0 = mem64[stack + frame.y]
						t0 += 1
						mem64[stack + frame.y] = t0
						t1 = mem64[stack + frame.h]
					end

					a0 = spix
					a1 = mem64[stack + frame.bsz]
					invoke vm.free
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

end
