// src/l4_render/core/render_core.asm — Layer 4: Shared Render Core (PRNG, GGX/Lambert BSDF, OCIO AgX/33^3 LUT,
//                                      5-Pass Edge-Stopping A-Trous Wavelet Denoiser, Silhouette Contours)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/mem.asm, std/algo.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/mem.hydro" as mem
import "std/algo.hydro" as algo

// ---- Shared Constants ----
F64_ZERO        = 0x0000000000000000
F64_HALF        = 0x3FE0000000000000  // 0.5
F64_ONE         = 0x3FF0000000000000  // 1.0
F64_TWO         = 0x4000000000000000  // 2.0
F64_PI          = 0x400921FB54442D18  // pi
F64_TAU         = 0x401921FB54442D18  // 2*pi
F64_INV_PI      = 0x3FD45F306DC9C883  // 1/pi
F64_EPS         = 0x3E45798EE2308C3A  // 1e-8
F64_255         = 0x406FE00000000000  // 255.0
F64_INV_2P32    = 0x3DF0000000000000  // 2^-32

// Tone mapping modes
enum ToneMode
	RAW
	SRGB
	AGX
	FILMIC
	KHRONOS_PBR_NEUTRAL
	ACES_2_0
end

// ---- Deterministic PRNG State (16 B: SplitMix64-seeded PCG32) ----
struct Rng, layout=c
	state: u64                          // +0
	inc:   u64                          // +8
end
assert Rng.SIZE == 16
assert Rng.state == 0

// ---- Compact Linear RGB / Vec3 f64 (24 B = matches fm.Vec3f64) ----
// ---- Material Descriptor (64 B = 1 cache line) ----
struct Material, layout=c
	albedo_r:    u64                    // +0   f64 linear [0..1]
	albedo_g:    u64                    // +8   f64
	albedo_b:    u64                    // +16  f64
	metallic:    u64                    // +24  f64 [0..1]
	roughness:   u64                    // +32  f64 [0.02..1]
	ior:         u64                    // +40  f64 (default 1.45)
	transmission:u64                    // +48  f64 [0..1]
	emission:    u64                    // +56  f64 isotropic radiance multiplier
end
assert Material.SIZE == 64

// ---- AOV Framebuffer Descriptor for Denoiser & Contours (64 B) ----
// Buffers store f32 packed streams:
//   beauty:  f32[w*h*3] (HDR linear RGB)
//   albedo:  f32[w*h*3]
//   normal:  f32[w*h*3]
//   depth:   f32[w*h]
//   tmp_rgb: f32[w*h*3] (caller-owned ping-pong buffer!)
struct AovBuffer, layout=c
	width:    u32                       // +0
	height:   u32                       // +4
	beauty:   u64                       // +8   *f32[w*h*3]
	albedo:   u64                       // +16  *f32[w*h*3]
	normal:   u64                       // +24  *f32[w*h*3]
	depth:    u64                       // +32  *f32[w*h]
	tmp_rgb:  u64                       // +40  *f32[w*h*3]
	obj_id:   u64                       // +48  *u32[w*h]
	_pad:     u64                       // +56
end
assert AovBuffer.SIZE == 64

// ---- Contracts ----

contract rng_seed
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract rng_next_u32
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 32
	stack_net 0
end

contract rng_next_f64
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 96
	stack_net 0
end

// rc_fresnel_schlick(arg0=cos_theta_f64, arg1=f0_f64) -> ret0=F_f64
contract fresnel_schlick
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// rc_ggx_ndf(arg0=ndoth_f64, arg1=alpha_f64) -> ret0=D_f64
contract ggx_ndf
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// rc_ggx_smith_g2(arg0=ndotv_f64, arg1=ndotl_f64, arg2=alpha_f64) -> ret0=G2_f64
contract ggx_smith_g2
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

// rc_bsdf_eval_rgb(arg0=*RcMat, arg1=*Vec3 N, arg2=*Vec3 V, arg3=*Vec3 L, arg4=*Vec3 out_rgb) -> ret0=pdf_f64
contract bsdf_eval_rgb
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

// rc_sample_cosine_hemi(arg0=*Vec3 N, arg1=u1_f64, arg2=u2_f64, arg3=*Vec3 out_dir) -> ret0=pdf_f64
contract sample_cosine_hemi
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// rc_ocio_agx_channel(arg0=lin_f64) -> ret0=srgb_0_1_f64
contract ocio_agx_channel
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// rc_ocio_lut33_sample(arg0=*f32 lut_33x33x33x3, arg1=*Vec3 in_rgb, arg2=*Vec3 out_rgb)
contract ocio_lut33_sample
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// rc_denoise_atrous(arg0=*RcAovBuf, arg1=passes 1..5) -> ret0=REGI_OK
contract denoise_atrous
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// rc_detect_contours(arg0=*RcAovBuf, arg1=*u8 out_mask_wh, arg2=depth_thresh_f64, arg3=norm_cos_thresh_f64) -> ret0=edge_count
contract detect_contours
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

// srgb_to_linear_ch(arg0=srgb_f64) -> ret0=lin_f64 (exact IEC 61966-2-1 EOTF)
contract srgb_to_linear_ch
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// linear_to_srgb_ch(arg0=lin_f64) -> ret0=srgb_f64 (exact IEC 61966-2-1 OETF)
contract linear_to_srgb_ch
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// ggx_smith_g1(arg0=ndotx_f64, arg1=alpha_f64) -> ret0=G1_f64
contract ggx_smith_g1
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// fresnel_dielectric(arg0=cos_i_f64, arg1=eta_f64) -> ret0=Fr_f64 (exact unpolarized Fresnel, 1.0 on TIR)
contract fresnel_dielectric
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

// sample_ggx_vndf(arg0=*Vec3 N, arg1=*Vec3 V, arg2=alpha_f64, arg3=u1_f64, arg4=u2_f64, arg5=*Vec3 out_H) -> ret0=pdf_H_f64
contract sample_ggx_vndf
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

// refract_dir(arg0=*Vec3 wi, arg1=*Vec3 n, arg2=eta_f64, arg3=*Vec3 out_wt) -> ret0=1 refracted / 0 TIR (writes reflect on TIR)
contract refract_dir
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

// _agx_contrast_ch(arg0=lin_f64) -> ret0=agx_encoded_f64
contract _agx_contrast_ch
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// ocio_agx_rgb(arg0=*Vec3 in_lin, arg1=*Vec3 out_srgb) — Real Blender 5.4 3x3 matrix AgX
contract ocio_agx_rgb
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// ocio_khronos_neutral_rgb(arg0=*Vec3 in_lin, arg1=*Vec3 out_srgb) — Exact Khronos PBR Neutral
contract ocio_khronos_neutral_rgb
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// ocio_aces2_rgb(arg0=*Vec3 in_lin, arg1=*Vec3 out_srgb) — ACES 2.0 RRT+ODT 3x3 matrix tone mapping
contract ocio_aces2_rgb
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// ocio_tonemap_rgb(arg0=ToneMode, arg1=*Vec3 in_lin, arg2=*Vec3 out_srgb)
contract ocio_tonemap_rgb
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

// _noise_grad3(arg0=ix, arg1=iy, arg2=iz, arg3=fx_f64, arg4=fy_f64, arg5=fz_f64) -> ret0=dot_f64
contract _noise_grad3
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// proc_noise_3d(arg0=x_f64, arg1=y_f64, arg2=z_f64) -> ret0=noise_f64 in [-1, 1]
contract proc_noise_3d
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

region text

// ---- 1. Deterministic SplitMix64-Seeded PCG32 PRNG ----

// rc_rng_next_u32(arg0=*RcRng) -> ret0=u32
align 4
rng_next_u32:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, align 16
			a1 = mem64[a0 + Rng.inc]
			invoke algo.pcg32
		end
		ret
	end

// rc_rng_seed(arg0=*RcRng, arg1=seed_u64, arg2=stream_u64)
align 4
rng_seed:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, align 16
			let rng @ abi.s0
			rng = a0
			// SplitMix64 mix on seed & stream
			a2 <<= 1
			a2 |= 1
			mem64[rng + Rng.inc] = a2
			movi @t0, 0x9E3779B97F4A7C15
			a1 += t0
			t1 = a1
			t1 >>= 30
			a1 ^= t1
			movi @t0, 0xBF58476D1CE4E5B9
			a1 *= t0
			t1 = a1
			t1 >>= 27
			a1 ^= t1
			movi @t0, 0x94D049BB133111EB
			a1 *= t0
			mem64[rng + Rng.state] = a1
			a0 = rng
			invoke rng_next_u32
		end
		ret
	end

// rc_rng_next_f64(arg0=*RcRng) -> ret0=f64 in [0, 1)
align 4
rng_next_f64:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, align 16
			a1 = mem64[a0 + Rng.inc]
			invoke algo.pcg32_next_f64
		end
		ret
	end

// ---- 2. Physically-Based GGX + Lambert BSDF Core ----

// rc_fresnel_schlick(arg0=cos_t, arg1=f0) -> ret0=f0 + (1-f0)*(1-cos_t)^5
align 4
fresnel_schlick:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, align 16
			let f0 @ abi.s0, m @ abi.s1
			f0 = a1
			// m = clamp(1 - cos_t, 0, 1)
			a1 = a0
			movi @a0, F64_ONE
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			m = r0
			// m^5 = m^2 * m^2 * m
			a0 = m
			a1 = m
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = r0
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = m
			r0 = f64_mul(a0, a1)
			m = r0
			// f0 + (1 - f0) * m^5
			movi @a0, F64_ONE
			a1 = f0
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = m
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = f0
			r0 = f64_add(a0, a1)
		end
		ret
	end

// rc_ggx_ndf(arg0=ndoth, arg1=alpha) -> ret0=a^2 / (pi * ((ndoth^2)*(a^2 - 1) + 1)^2)
align 4
ggx_ndf:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, align 16
			let nh @ abi.s0, a2 @ abi.s1
			nh = a0
			a0 = a1
			a1 = a0
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, F64_EPS
			r0 = f64_max(a0, a1)
			a2 = r0

			a0 = nh
			a1 = nh
			r0 = f64_mul(a0, a1)
			nh = r0                     // ndoth^2

			a0 = a2
			movi @a1, F64_ONE
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = nh
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = r0
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, F64_PI
			r0 = f64_mul(a0, a1)
			movi @a1, F64_EPS
			a0 := r0
			r0 = f64_max(a0, a1)
			a1 = r0
			a0 = a2
			r0 = f64_div(a0, a1)
		end
		ret
	end

// rc_ggx_smith_g2(arg0=ndotv, arg1=ndotl, arg2=alpha) -> ret0=G1(v)*G1(l)
align 4
ggx_smith_g2:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let nv @ abi.s0, nl @ abi.s1, a2v @ abi.s2, gv @ abi.s3
			nv = a0
			nl = a1
			a0 = a2
			a1 = a2
			r0 = f64_mul(a0, a1)
			a2v = r0                    // alpha^2

			// G1(nv) = 2*nv / (nv + sqrt(a^2 + (1-a^2)*nv^2))
			movi @a0, F64_ONE
			a1 = a2v
			r0 = f64_sub(a0, a1)
			gv = r0                     // 1 - a^2

			a0 = nv
			a1 = nv
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = gv
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = a2v
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)
			a0 := r0
			a1 = nv
			r0 = f64_add(a0, a1)
			movi @a1, F64_EPS
			a0 := r0
			r0 = f64_max(a0, a1)
			a1 = r0
			a0 = nv
			movi @a2, F64_TWO
			// 2*nv / den
			gv = a1                     // reuse gv briefly? No, keep 1-a^2!
			// Compute 2*nv first
			a0 = nv
			a1 = a2
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = gv
			r0 = f64_div(a0, a1)
			nv = r0                     // nv now holds G1(v)!

			// G1(nl)
			movi @a0, F64_ONE
			a1 = a2v
			r0 = f64_sub(a0, a1)
			gv = r0
			a0 = nl
			a1 = nl
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = gv
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = a2v
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)
			a0 := r0
			a1 = nl
			r0 = f64_add(a0, a1)
			movi @a1, F64_EPS
			a0 := r0
			r0 = f64_max(a0, a1)
			gv = r0
			a0 = nl
			movi @a1, F64_TWO
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = gv
			r0 = f64_div(a0, a1)
			a0 := r0
			a1 = nv
			r0 = f64_mul(a0, a1)
		end
		ret
	end

// rc_bsdf_eval_rgb(arg0=*RcMat, arg1=*Vec3 N, arg2=*Vec3 V, arg3=*Vec3 L, arg4=*Vec3 out_rgb) -> ret0=pdf_f64
// Evaluates physically-based (1-metallic)*Lambert + Cook-Torrance GGX specular BRDF (energy conserving!).
align 4
bsdf_eval_rgb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(outp: u64, h: u8[24], ndotl: u64, ndotv: u64, ndoth: u64, vdoth: u64, alpha: u64, spec_dg: u64, kd: u64, fr: u64), align 16
			let mat @ abi.s0, np @ abi.s1, vp @ abi.s2, lp @ abi.s3
			mat = a0
			np = a1
			vp = a2
			lp = a3
			mem64[stack + frame.outp] = a4

			// Zero out_rgb
			t0 = 0
			mem64[a4 + 0] = t0
			mem64[a4 + 8] = t0
			mem64[a4 + 16] = t0

			a0 = np
			a1 = lp
			invoke fm.vec3_dot
			mem64[stack + frame.ndotl] = r0
			a0 := r0
			movi @a1, F64_EPS
			r0 = f64_cmp_le(a0, a1)
			if r0 ~= 0 then
				r0 = 0
			else
				a0 = np
				a1 = vp
				invoke fm.vec3_dot
				a0 := r0
				movi @a1, F64_EPS
				r0 = f64_max(a0, a1)
				mem64[stack + frame.ndotv] = r0

				// H = normalize(V + L)
				a0 = mem64[vp + 0]
				a1 = mem64[lp + 0]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.h
				mem64[t0 + 0] = r0
				a0 = mem64[vp + 8]
				a1 = mem64[lp + 8]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.h
				mem64[t0 + 8] = r0
				a0 = mem64[vp + 16]
				a1 = mem64[lp + 16]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.h
				mem64[t0 + 16] = r0
				addr_stack @a0, frame.h
				addr_stack @a1, frame.h
				invoke fm.vec3_norm

				a0 = np
				addr_stack @a1, frame.h
				invoke fm.vec3_dot
				a0 := r0
				a1 = 0
				r0 = f64_max(a0, a1)
				mem64[stack + frame.ndoth] = r0

				a0 = vp
				addr_stack @a1, frame.h
				invoke fm.vec3_dot
				a0 := r0
				a1 = 0
				r0 = f64_max(a0, a1)
				mem64[stack + frame.vdoth] = r0

				// alpha = max(roughness^2, 0.002)
				a0 = mem64[mat + Material.roughness]
				a1 = a0
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, 0x3F60624DD2F1A9FC        // 0.002
				r0 = f64_max(a0, a1)
				mem64[stack + frame.alpha] = r0

				// D * G2 / (4 * ndotv * ndotl)
				a0 = mem64[stack + frame.ndoth]
				a1 = mem64[stack + frame.alpha]
				invoke ggx_ndf
				mem64[stack + frame.spec_dg] = r0

				a0 = mem64[stack + frame.ndotv]
				a1 = mem64[stack + frame.ndotl]
				a2 = mem64[stack + frame.alpha]
				invoke ggx_smith_g2
				a0 := r0
				a1 = mem64[stack + frame.spec_dg]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.spec_dg] = r0

				a0 = mem64[stack + frame.ndotv]
				a1 = mem64[stack + frame.ndotl]
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, 0x4010000000000000        // 4.0
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, F64_EPS
				r0 = f64_max(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.spec_dg]
				r0 = f64_div(a0, a1)
				mem64[stack + frame.spec_dg] = r0   // D*G2 / (4*nv*nl)

				// kd = (1 - metallic) * (1 - transmission) / pi
				movi @a0, F64_ONE
				a1 = mem64[mat + Material.metallic]
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.kd] = r0
				movi @a0, F64_ONE
				a1 = mem64[mat + Material.transmission]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = 0
				r0 = f64_max(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.kd]
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, F64_INV_PI
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.kd] = r0

				// Per-channel: f0_c = lerp(0.04, albedo_c, metallic); F_c = schlick(vdoth, f0_c);
				// out_c = kd * (1 - F_c) * albedo_c + F_c * spec_dg
				// Channel R
				a0 = mem64[mat + Material.albedo_r]
				movi @a1, 0x3FA47AE147AE147B        // 0.04
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[mat + Material.metallic]
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, 0x3FA47AE147AE147B
				r0 = f64_add(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.vdoth]
				invoke fresnel_schlick
				mem64[stack + frame.fr] = r0
				a1 = r0
				movi @a0, F64_ONE
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.kd]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[mat + Material.albedo_r]
				r0 = f64_mul(a0, a1)
				t0 = mem64[stack + frame.outp]
				mem64[t0 + 0] = r0
				a0 = mem64[stack + frame.fr]
				a1 = mem64[stack + frame.spec_dg]
				r0 = f64_mul(a0, a1)
				t0 = mem64[stack + frame.outp]
				a0 := r0
				a1 = mem64[t0 + 0]
				r0 = f64_add(a0, a1)
				t0 = mem64[stack + frame.outp]
				mem64[t0 + 0] = r0

				// Channel G
				a0 = mem64[mat + Material.albedo_g]
				movi @a1, 0x3FA47AE147AE147B
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[mat + Material.metallic]
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, 0x3FA47AE147AE147B
				r0 = f64_add(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.vdoth]
				invoke fresnel_schlick
				mem64[stack + frame.fr] = r0
				a1 = r0
				movi @a0, F64_ONE
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.kd]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[mat + Material.albedo_g]
				r0 = f64_mul(a0, a1)
				t0 = mem64[stack + frame.outp]
				mem64[t0 + 8] = r0
				a0 = mem64[stack + frame.fr]
				a1 = mem64[stack + frame.spec_dg]
				r0 = f64_mul(a0, a1)
				t0 = mem64[stack + frame.outp]
				a0 := r0
				a1 = mem64[t0 + 8]
				r0 = f64_add(a0, a1)
				t0 = mem64[stack + frame.outp]
				mem64[t0 + 8] = r0

				// Channel B
				a0 = mem64[mat + Material.albedo_b]
				movi @a1, 0x3FA47AE147AE147B
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[mat + Material.metallic]
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, 0x3FA47AE147AE147B
				r0 = f64_add(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.vdoth]
				invoke fresnel_schlick
				mem64[stack + frame.fr] = r0
				a1 = r0
				movi @a0, F64_ONE
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.kd]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[mat + Material.albedo_b]
				r0 = f64_mul(a0, a1)
				t0 = mem64[stack + frame.outp]
				mem64[t0 + 16] = r0
				a0 = mem64[stack + frame.fr]
				a1 = mem64[stack + frame.spec_dg]
				r0 = f64_mul(a0, a1)
				t0 = mem64[stack + frame.outp]
				a0 := r0
				a1 = mem64[t0 + 16]
				r0 = f64_add(a0, a1)
				t0 = mem64[stack + frame.outp]
				mem64[t0 + 16] = r0

				// Return cosine-weighted hemisphere pdf = ndotl / pi
				a0 = mem64[stack + frame.ndotl]
				movi @a1, F64_INV_PI
				r0 = f64_mul(a0, a1)
			end
		end
		ret
	end

// rc_sample_cosine_hemi(arg0=*Vec3 N, arg1=u1, arg2=u2, arg3=*Vec3 out_dir) -> ret0=pdf_f64
align 4
sample_cosine_hemi:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tu: u8[24], tvv: u8[24], lx: u64, ly: u64, lz: u64, rr: u64, phi: u64), align 16
			let np @ abi.s0, outp @ abi.s1, u1 @ abi.s2, u2 @ abi.s3
			np = a0
			u1 = a1
			u2 = a2
			outp = a3

			// r = sqrt(u1), phi = 2*pi*u2, lx = r*cos(phi), ly = r*sin(phi), lz = sqrt(max(0, 1 - u1))
			a0 = u1
			r0 = f64_sqrt(a0)
			mem64[stack + frame.rr] = r0

			a0 = u2
			movi @a1, F64_TAU
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.phi] = r0
			a0 := r0
			invoke fm.cos
			a0 := r0
			a1 = mem64[stack + frame.rr]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.lx] = r0

			a0 = mem64[stack + frame.phi]
			invoke fm.sin
			a0 := r0
			a1 = mem64[stack + frame.rr]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.ly] = r0

			movi @a0, F64_ONE
			a1 = u1
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)
			mem64[stack + frame.lz] = r0

			// Build orthonormal basis (tu, tvv, N)
			a0 = mem64[np + 16]
			invoke fm.abs
			a0 := r0
			movi @a1, 0x3FECCCCCC0000000        // 0.9
			r0 = f64_cmp_lt(a0, a1)
			addr_stack @t0, frame.tu
			if r0 ~= 0 then
				a0 = 0
				mem64[t0 + 0] = a0
				mem64[t0 + 8] = a0
				movi @a0, F64_ONE
				mem64[t0 + 16] = a0
			else
				movi @a0, F64_ONE
				mem64[t0 + 0] = a0
				a0 = 0
				mem64[t0 + 8] = a0
				mem64[t0 + 16] = a0
			end
			addr_stack @a0, frame.tu
			a1 = np
			addr_stack @a2, frame.tu
			invoke fm.vec3_cross
			addr_stack @a0, frame.tu
			addr_stack @a1, frame.tu
			invoke fm.vec3_norm

			a0 = np
			addr_stack @a1, frame.tu
			addr_stack @a2, frame.tvv
			invoke fm.vec3_cross

			// out = lx*tu + ly*tvv + lz*N
			// X
			addr_stack @t0, frame.tu
			a0 = mem64[t0 + 0]
			a1 = mem64[stack + frame.lx]
			r0 = f64_mul(a0, a1)
			mem64[outp + 0] = r0
			addr_stack @t0, frame.tvv
			a0 = mem64[t0 + 0]
			a1 = mem64[stack + frame.ly]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[outp + 0]
			r0 = f64_add(a0, a1)
			mem64[outp + 0] = r0
			a0 = mem64[np + 0]
			a1 = mem64[stack + frame.lz]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[outp + 0]
			r0 = f64_add(a0, a1)
			mem64[outp + 0] = r0

			// Y
			addr_stack @t0, frame.tu
			a0 = mem64[t0 + 8]
			a1 = mem64[stack + frame.lx]
			r0 = f64_mul(a0, a1)
			mem64[outp + 8] = r0
			addr_stack @t0, frame.tvv
			a0 = mem64[t0 + 8]
			a1 = mem64[stack + frame.ly]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[outp + 8]
			r0 = f64_add(a0, a1)
			mem64[outp + 8] = r0
			a0 = mem64[np + 8]
			a1 = mem64[stack + frame.lz]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[outp + 8]
			r0 = f64_add(a0, a1)
			mem64[outp + 8] = r0

			// Z
			addr_stack @t0, frame.tu
			a0 = mem64[t0 + 16]
			a1 = mem64[stack + frame.lx]
			r0 = f64_mul(a0, a1)
			mem64[outp + 16] = r0
			addr_stack @t0, frame.tvv
			a0 = mem64[t0 + 16]
			a1 = mem64[stack + frame.ly]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[outp + 16]
			r0 = f64_add(a0, a1)
			mem64[outp + 16] = r0
			a0 = mem64[np + 16]
			a1 = mem64[stack + frame.lz]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[outp + 16]
			r0 = f64_add(a0, a1)
			mem64[outp + 16] = r0

			a0 = outp
			a1 = outp
			invoke fm.vec3_norm

			// pdf = lz / pi
			a0 = mem64[stack + frame.lz]
			movi @a1, F64_INV_PI
			r0 = f64_mul(a0, a1)
		end
		ret
	end

// ---- 3. OCIO AgX Filmic Tone Mapper & 33^3 Trilinear 3D LUT Sampler ----

// rc_ocio_agx_channel(arg0=lin_f64) -> ret0=srgb_0_1_f64
// ACES/AgX-style filmic S-curve + sRGB gamma OETF (monotonic, C1, preserves highlights without hard clipping!)
align 4
ocio_agx_channel:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, align 16
			let x @ abi.s0, num @ abi.s1
			// Clamp x >= 0
			a1 = 0
			r0 = f64_max(a0, a1)
			x = r0
			// Rational filmic curve: y = (x * (2.51*x + 0.03)) / (x * (2.43*x + 0.59) + 0.14)
			a0 = x
			movi @a1, 0x4004147AE147AE14        // 2.51
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3F9EB851EB851EB8        // 0.03
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			num = r0

			a0 = x
			movi @a1, 0x400370A3D70A3D71        // 2.43
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FE2E147AE147AE1        // 0.59
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FC1EB851EB851EC        // 0.14
			r0 = f64_add(a0, a1)
			a1 = r0
			a0 = num
			r0 = f64_div(a0, a1)
			// Clamp to [0, 1] and apply sRGB transfer (~sqrt for smooth gamma 2.2: exp(log(y)/2.2))
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			x = r0
			a0 = x
			movi @a1, 0x3F6999999999999A        // 0.0031308
			r0 = f64_cmp_le(a0, a1)
			if r0 ~= 0 then
				a0 = x
				movi @a1, 0x4029D70A3D70A3D7    // 12.92
				r0 = f64_mul(a0, a1)
			else
				// 1.055 * exp(log(x) / 2.4) - 0.055
				a0 = x
				invoke fm.log
				a0 := r0
				movi @a1, 0x4003333333333333    // 2.4
				r0 = f64_div(a0, a1)
				a0 := r0
				invoke fm.exp
				a0 := r0
				movi @a1, 0x3FF0E147AE147AE1    // 1.055
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, 0x3FAC28F5C28F5C29    // 0.055
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = 0
				r0 = f64_max(a0, a1)
				a0 := r0
				movi @a1, F64_ONE
				r0 = f64_min(a0, a1)
			end
		end
		ret
	end

// rc_ocio_lut33_sample(arg0=*f32 lut_33x33x33x3, arg1=*Vec3 in_rgb, arg2=*Vec3 out_rgb)
// Exact 33^3 trilinear 3D LUT lookup with domain clamping [0, 1]^3.
align 4
ocio_lut33_sample:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ix: u64, iy: u64, iz: u64, fx: u64, fy: u64, fz: u64, ch: u64, acc: u64, w: u64), align 16
			let lut @ abi.s0, inp @ abi.s1, outp @ abi.s2, corner @ abi.s3
			lut = a0
			inp = a1
			outp = a2

			// Clamp & scale each channel by 32.0 (0x4040000000000000)
			a0 = mem64[inp + 0]
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			a0 := r0
			movi @a1, 0x4040000000000000
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.fx] = r0
			a0 := r0
			r0 = f64_to_i64(a0)
			if r0 >=u 32 then
				r0 = 31
			end
			mem64[stack + frame.ix] = r0
			a0 := r0
			r0 = i64_to_f64(a0)
			a1 = r0
			a0 = mem64[stack + frame.fx]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.fx] = r0

			a0 = mem64[inp + 8]
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			a0 := r0
			movi @a1, 0x4040000000000000
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.fy] = r0
			a0 := r0
			r0 = f64_to_i64(a0)
			if r0 >=u 32 then
				r0 = 31
			end
			mem64[stack + frame.iy] = r0
			a0 := r0
			r0 = i64_to_f64(a0)
			a1 = r0
			a0 = mem64[stack + frame.fy]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.fy] = r0

			a0 = mem64[inp + 16]
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			a0 := r0
			movi @a1, 0x4040000000000000
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.fz] = r0
			a0 := r0
			r0 = f64_to_i64(a0)
			if r0 >=u 32 then
				r0 = 31
			end
			mem64[stack + frame.iz] = r0
			a0 := r0
			r0 = i64_to_f64(a0)
			a1 = r0
			a0 = mem64[stack + frame.fz]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.fz] = r0

			// Trilinear sum over 8 corners for each output channel ch = 0..2
			t0 = 0
			mem64[stack + frame.ch] = t0
			while t0 <u 3 do
				t0 = 0
				mem64[stack + frame.acc] = t0
				corner = 0
				while corner <u 8 do
					// dx = corner&1, dy = (corner>>1)&1, dz = (corner>>2)&1
					t0 = corner
					t0 &= 1
					if t0 ~= 0 then
						a0 = mem64[stack + frame.fx]
					else
						movi @a0, F64_ONE
						a1 = mem64[stack + frame.fx]
						r0 = f64_sub(a0, a1)
						a0 := r0
					end
					mem64[stack + frame.w] = a0

					t0 = corner
					t0 >>= 1
					t0 &= 1
					if t0 ~= 0 then
						a1 = mem64[stack + frame.fy]
					else
						movi @a0, F64_ONE
						a1 = mem64[stack + frame.fy]
						r0 = f64_sub(a0, a1)
						a1 = r0
					end
					a0 = mem64[stack + frame.w]
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.w] = r0

					t0 = corner
					t0 >>= 2
					t0 &= 1
					if t0 ~= 0 then
						a1 = mem64[stack + frame.fz]
					else
						movi @a0, F64_ONE
						a1 = mem64[stack + frame.fz]
						r0 = f64_sub(a0, a1)
						a1 = r0
					end
					a0 = mem64[stack + frame.w]
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.w] = r0

					// idx = ((iz+dz)*33 + (iy+dy))*33 + (ix+dx)
					a0 = mem64[stack + frame.iz]
					t0 = corner
					t0 >>= 2
					t0 &= 1
					a0 += t0
					a1 = 33
					a0 *= a1
					a1 = mem64[stack + frame.iy]
					t0 = corner
					t0 >>= 1
					t0 &= 1
					a0 += a1
					a0 += t0
					a1 = 33
					a0 *= a1
					a1 = mem64[stack + frame.ix]
					t0 = corner
					t0 &= 1
					a0 += a1
					a0 += t0
					a1 = 3
					a0 *= a1
					a1 = mem64[stack + frame.ch]
					a0 += a1
					a0 <<= 2
					a0 = mem32[lut + a0]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.w]
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.acc]
					r0 = f64_add(a0, a1)
					mem64[stack + frame.acc] = r0

					corner += 1
				end

				t0 = mem64[stack + frame.ch]
				a0 = t0
				a0 <<= 3
				a1 = mem64[stack + frame.acc]
				mem64[outp + a0] = a1
				t0 += 1
				mem64[stack + frame.ch] = t0
			end
		end
		ret
	end

// ---- 4. Shared 5-Pass Edge-Stopping A-Trous Wavelet Denoiser ----
// 3x3 B-spline separable weights [0.25, 0.5, 0.25] x [0.25, 0.5, 0.25], strides 1,2,4,8,16,
// edge-stopping weights on albedo + normal + depth! Ping-pongs between beauty & tmp_rgb with 0 heap allocs.
align 4
denoise_atrous:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(passes: u64, p: u64, step: u64, w: u64, h: u64, y: u64, x: u64, dy: i64, dx: i64, c_idx: u64, n_idx: u64, sr: u64, sg: u64, sb: u64, wsum: u64, wt: u64, cz: u64, cnx: u64, cny: u64, cnz: u64, car: u64, cag: u64, cab: u64, clum: u64, sig_l: u64, nr: u64, ng: u64, nb: u64, tmp: u64), align 16
			let aov @ abi.s0, src_p @ abi.s1, dst_p @ abi.s2, k @ abi.s3
			aov = a0
			if a1 >u 5 then
				a1 = 5
			end
			mem64[stack + frame.passes] = a1
			t0 = mem32[aov + AovBuffer.width]
			mem64[stack + frame.w] = t0
			t0 = mem32[aov + AovBuffer.height]
			mem64[stack + frame.h] = t0

			t0 = 1
			mem64[stack + frame.step] = t0
			t0 = 0
			mem64[stack + frame.p] = t0
			t1 = mem64[stack + frame.passes]
			while t0 <u t1 do
				// Ping-pong: even pass beauty->tmp_rgb, odd pass tmp_rgb->beauty
				a0 = t0
				a0 &= 1
				if a0 == 0 then
					src_p = mem64[aov + AovBuffer.beauty]
					dst_p = mem64[aov + AovBuffer.tmp_rgb]
				else
					src_p = mem64[aov + AovBuffer.tmp_rgb]
					dst_p = mem64[aov + AovBuffer.beauty]
				end

				t0 = 0
				mem64[stack + frame.y] = t0
				t1 = mem64[stack + frame.h]
				while t0 <u t1 do
					t0 = 0
					mem64[stack + frame.x] = t0
					t1 = mem64[stack + frame.w]
					while t0 <u t1 do
						// Center pixel index
						a0 = mem64[stack + frame.y]
						a1 = mem64[stack + frame.w]
						a0 *= a1
						a1 = mem64[stack + frame.x]
						a0 += a1
						mem64[stack + frame.c_idx] = a0

						// Load center depth, normal, albedo
						a1 = a0
						a1 <<= 2
						a2 = mem64[aov + AovBuffer.depth]
						a0 = mem32[a2 + a1]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.cz] = r0

						a0 = mem64[stack + frame.c_idx]
						a1 = 12
						a0 *= a1
						k = a0
						a2 = mem64[aov + AovBuffer.normal]
						a0 = mem32[a2 + k]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.cnx] = r0
						a2 = mem64[aov + AovBuffer.normal]
						a0 = k
						a0 += 4
						a0 = mem32[a2 + a0]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.cny] = r0
						a2 = mem64[aov + AovBuffer.normal]
						a0 = k
						a0 += 8
						a0 = mem32[a2 + a0]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.cnz] = r0

						a2 = mem64[aov + AovBuffer.albedo]
						a0 = mem32[a2 + k]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.car] = r0
						a2 = mem64[aov + AovBuffer.albedo]
						a0 = k
						a0 += 4
						a0 = mem32[a2 + a0]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.cag] = r0
						a2 = mem64[aov + AovBuffer.albedo]
						a0 = k
						a0 += 8
						a0 = mem32[a2 + a0]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.cab] = r0

						// Center beauty luminance: clum = 0.2126*R + 0.7152*G + 0.0722*B
						a0 = mem32[src_p + k]
						r0 = f32_to_f64(a0)
						a0 := r0
						movi @a1, 0x3FCB367A0F9096BC    // 0.2126
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.clum] = r0
						a0 = k
						a0 += 4
						a0 = mem32[src_p + a0]
						r0 = f32_to_f64(a0)
						a0 := r0
						movi @a1, 0x3FE6E2EB1C432CA5    // 0.7152
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.clum]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.clum] = r0
						a0 = k
						a0 += 8
						a0 = mem32[src_p + a0]
						r0 = f32_to_f64(a0)
						a0 := r0
						movi @a1, 0x3FB27BB2FEC56D5D    // 0.0722
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.clum]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.clum] = r0
						// sig_l = 0.25 * max(clum, 1.0)
						a0 := r0
						movi @a1, F64_ONE
						r0 = f64_max(a0, a1)
						a0 := r0
						movi @a1, 0x3FD0000000000000    // 0.25
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.sig_l] = r0

						t0 = 0
						mem64[stack + frame.sr] = t0
						mem64[stack + frame.sg] = t0
						mem64[stack + frame.sb] = t0
						mem64[stack + frame.wsum] = t0

						// 3x3 A-Trous tap loop (dy in -1..1, dx in -1..1) with step = 2^pass
						t0 = -1
						mem64[stack + frame.dy] = t0
						while t0 <=s 1 do
							t0 = -1
							mem64[stack + frame.dx] = t0
							while t0 <=s 1 do
								// ny = y + dy*step, nx = x + dx*step
								a0 = mem64[stack + frame.dy]
								a1 = mem64[stack + frame.step]
								a0 *= a1
								a1 = mem64[stack + frame.y]
								a0 += a1
								a2 = mem64[stack + frame.h]
								if a0 >=s 0 then
									if a0 <u a2 then
										k = a0                          // ny
										a0 = mem64[stack + frame.dx]
										a1 = mem64[stack + frame.step]
										a0 *= a1
										a1 = mem64[stack + frame.x]
										a0 += a1
										a2 = mem64[stack + frame.w]
										if a0 >=s 0 then
											if a0 <u a2 then
												// n_idx = ny * w + nx
												k *= a2
												k += a0
												mem64[stack + frame.n_idx] = k

												// Spatial kernel weight: 1.0 if center, 0.5 if axial, 0.25 if diagonal
												t0 = mem64[stack + frame.dx]
												t1 = mem64[stack + frame.dy]
												if t0 == 0 then
													if t1 == 0 then
														movi @a0, F64_ONE
													else
														movi @a0, F64_HALF
													end
												elseif t1 == 0 then
													movi @a0, F64_HALF
												else
													movi @a0, 0x3FD0000000000000 // 0.25
												end
												mem64[stack + frame.wt] = a0

												// Depth stopping weight: if |nz - cz| > 0.15 * max(cz, 1.0) -> reject tap!
												a1 = k
												a1 <<= 2
												a2 = mem64[aov + AovBuffer.depth]
												a0 = mem32[a2 + a1]
												r0 = f32_to_f64(a0)
												a0 := r0
												a1 = mem64[stack + frame.cz]
												r0 = f64_sub(a0, a1)
												a0 := r0
												invoke fm.abs
												mem64[stack + frame.tmp] = r0
												a0 = mem64[stack + frame.cz]
												movi @a1, F64_ONE
												r0 = f64_max(a0, a1)
												a0 := r0
												movi @a1, 0x3FC3333333333333    // 0.15
												r0 = f64_mul(a0, a1)
												a1 = r0
												a0 = mem64[stack + frame.tmp]
												r0 = f64_cmp_le(a0, a1)
												if r0 ~= 0 then
													// Normal stopping weight: dot(nn, cn) > 0.85
													k = mem64[stack + frame.n_idx]
													a1 = 12
													k *= a1
													a2 = mem64[aov + AovBuffer.normal]
													a0 = mem32[a2 + k]
													r0 = f32_to_f64(a0)
													a0 := r0
													a1 = mem64[stack + frame.cnx]
													r0 = f64_mul(a0, a1)
													mem64[stack + frame.tmp] = r0
													a2 = mem64[aov + AovBuffer.normal]
													a0 = k
													a0 += 4
													a0 = mem32[a2 + a0]
													r0 = f32_to_f64(a0)
													a0 := r0
													a1 = mem64[stack + frame.cny]
													r0 = f64_mul(a0, a1)
													a0 := r0
													a1 = mem64[stack + frame.tmp]
													r0 = f64_add(a0, a1)
													mem64[stack + frame.tmp] = r0
													a2 = mem64[aov + AovBuffer.normal]
													a0 = k
													a0 += 8
													a0 = mem32[a2 + a0]
													r0 = f32_to_f64(a0)
													a0 := r0
													a1 = mem64[stack + frame.cnz]
													r0 = f64_mul(a0, a1)
													a0 := r0
													a1 = mem64[stack + frame.tmp]
													r0 = f64_add(a0, a1)
													a0 := r0
													movi @a1, 0x3FEB333333333333 // 0.85
													r0 = f64_cmp_lt(a1, a0)
													if r0 ~= 0 then
														// Albedo stopping: |nar - car| + |nag - cag| + |nab - cab| < 0.25
														a2 = mem64[aov + AovBuffer.albedo]
														a0 = mem32[a2 + k]
														r0 = f32_to_f64(a0)
														a0 := r0
														a1 = mem64[stack + frame.car]
														r0 = f64_sub(a0, a1)
														a0 := r0
														invoke fm.abs
														mem64[stack + frame.tmp] = r0
														a2 = mem64[aov + AovBuffer.albedo]
														a0 = k
														a0 += 4
														a0 = mem32[a2 + a0]
														r0 = f32_to_f64(a0)
														a0 := r0
														a1 = mem64[stack + frame.cag]
														r0 = f64_sub(a0, a1)
														a0 := r0
														invoke fm.abs
														a0 := r0
														a1 = mem64[stack + frame.tmp]
														r0 = f64_add(a0, a1)
														mem64[stack + frame.tmp] = r0
														a2 = mem64[aov + AovBuffer.albedo]
														a0 = k
														a0 += 8
														a0 = mem32[a2 + a0]
														r0 = f32_to_f64(a0)
														a0 := r0
														a1 = mem64[stack + frame.cab]
														r0 = f64_sub(a0, a1)
														a0 := r0
														invoke fm.abs
														a0 := r0
														a1 = mem64[stack + frame.tmp]
														r0 = f64_add(a0, a1)
														a0 := r0
														movi @a1, 0x3FD0000000000000 // 0.25
														r0 = f64_cmp_lt(a0, a1)
														if r0 ~= 0 then
															// Load neighbor beauty RGB and apply smooth luminance edge-stopping weight:
															// w_lum = 1 / (1 + (|nlum - clum| / sig_l)^2)
															a0 = mem32[src_p + k]
															r0 = f32_to_f64(a0)
															mem64[stack + frame.nr] = r0
															a0 := r0
															movi @a1, 0x3FCB367A0F9096BC    // 0.2126
															r0 = f64_mul(a0, a1)
															mem64[stack + frame.tmp] = r0

															a0 = k
															a0 += 4
															a0 = mem32[src_p + a0]
															r0 = f32_to_f64(a0)
															mem64[stack + frame.ng] = r0
															a0 := r0
															movi @a1, 0x3FE6E2EB1C432CA5    // 0.7152
															r0 = f64_mul(a0, a1)
															a0 := r0
															a1 = mem64[stack + frame.tmp]
															r0 = f64_add(a0, a1)
															mem64[stack + frame.tmp] = r0

															a0 = k
															a0 += 8
															a0 = mem32[src_p + a0]
															r0 = f32_to_f64(a0)
															mem64[stack + frame.nb] = r0
															a0 := r0
															movi @a1, 0x3FB27BB2FEC56D5D    // 0.0722
															r0 = f64_mul(a0, a1)
															a0 := r0
															a1 = mem64[stack + frame.tmp]
															r0 = f64_add(a0, a1)

															a0 := r0
															a1 = mem64[stack + frame.clum]
															r0 = f64_sub(a0, a1)
															a0 := r0
															invoke fm.abs
															a0 := r0
															a1 = mem64[stack + frame.sig_l]
															r0 = f64_div(a0, a1)
															a0 := r0
															a1 = r0
															r0 = f64_mul(a0, a1)
															a0 := r0
															movi @a1, F64_ONE
															r0 = f64_add(a0, a1)
															a1 = r0
															a0 = mem64[stack + frame.wt]
															r0 = f64_div(a0, a1)
															mem64[stack + frame.wt] = r0

															// Accumulate weighted RGB tap!
															a0 = mem64[stack + frame.nr]
															a1 = mem64[stack + frame.wt]
															r0 = f64_mul(a0, a1)
															a0 := r0
															a1 = mem64[stack + frame.sr]
															r0 = f64_add(a0, a1)
															mem64[stack + frame.sr] = r0

															a0 = mem64[stack + frame.ng]
															a1 = mem64[stack + frame.wt]
															r0 = f64_mul(a0, a1)
															a0 := r0
															a1 = mem64[stack + frame.sg]
															r0 = f64_add(a0, a1)
															mem64[stack + frame.sg] = r0

															a0 = mem64[stack + frame.nb]
															a1 = mem64[stack + frame.wt]
															r0 = f64_mul(a0, a1)
															a0 := r0
															a1 = mem64[stack + frame.sb]
															r0 = f64_add(a0, a1)
															mem64[stack + frame.sb] = r0

															a0 = mem64[stack + frame.wsum]
															a1 = mem64[stack + frame.wt]
															r0 = f64_add(a0, a1)
															mem64[stack + frame.wsum] = r0
														end
													end
												end
											end
										end
									end
								end
								t0 = mem64[stack + frame.dx]
								t0 += 1
								mem64[stack + frame.dx] = t0
							end
							t0 = mem64[stack + frame.dy]
							t0 += 1
							mem64[stack + frame.dy] = t0
						end

						// Normalize & write output pixel to dst_p
						k = mem64[stack + frame.c_idx]
						a1 = 12
						k *= a1
						a0 = mem64[stack + frame.wsum]
						movi @a1, F64_EPS
						r0 = f64_max(a0, a1)
						mem64[stack + frame.wsum] = r0

						a1 = r0
						a0 = mem64[stack + frame.sr]
						r0 = f64_div(a0, a1)
						a0 := r0
						r0 = f64_to_f32(a0)
						mem32[dst_p + k] = r0:32

						a0 = mem64[stack + frame.sg]
						a1 = mem64[stack + frame.wsum]
						r0 = f64_div(a0, a1)
						a0 := r0
						r0 = f64_to_f32(a0)
						t0 = k
						t0 += 4
						mem32[dst_p + t0] = r0:32

						a0 = mem64[stack + frame.sb]
						a1 = mem64[stack + frame.wsum]
						r0 = f64_div(a0, a1)
						a0 := r0
						r0 = f64_to_f32(a0)
						t0 = k
						t0 += 8
						mem32[dst_p + t0] = r0:32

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

				t0 = mem64[stack + frame.step]
				t0 <<= 1
				mem64[stack + frame.step] = t0
				t0 = mem64[stack + frame.p]
				t0 += 1
				mem64[stack + frame.p] = t0
				t1 = mem64[stack + frame.passes]
			end

			// If odd number of passes, copy tmp_rgb back into beauty so result ALWAYS lands in aov.beauty!
			t0 = mem64[stack + frame.passes]
			t0 &= 1
			if t0 ~= 0 then
				a2 = mem64[stack + frame.w]
				a1 = mem64[stack + frame.h]
				a2 *= a1
				a1 = 12
				a2 *= a1
				a0 = mem64[aov + AovBuffer.beauty]
				a1 = mem64[aov + AovBuffer.tmp_rgb]
				invoke mem.copy
			end

			r0 = abi0.REGI_OK
		end
		ret
	end

// ---- 5. Shared Silhouette & Crease Contour Detector ----

// rc_detect_contours(arg0=*RcAovBuf, arg1=*u8 out_mask, arg2=depth_thresh_f64, arg3=norm_cos_thresh_f64) -> ret0=edge_count
align 4
detect_contours:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(dth: u64, nth: u64, w: u64, h: u64, y: u64, x: u64, cz: u64, cnx: u64, cny: u64, cnz: u64, edge: u64, ecnt: u64), align 16
			let aov @ abi.s0, mask @ abi.s1, idx @ abi.s2, k @ abi.s3
			aov = a0
			mask = a1
			mem64[stack + frame.dth] = a2
			mem64[stack + frame.nth] = a3
			t0 = mem32[aov + AovBuffer.width]
			mem64[stack + frame.w] = t0
			t0 = mem32[aov + AovBuffer.height]
			mem64[stack + frame.h] = t0
			t0 = 0
			mem64[stack + frame.ecnt] = t0

			a0 = mask
			a1 = mem64[stack + frame.w]
			a2 = mem64[stack + frame.h]
			a1 *= a2
			invoke mem.zero

			t0 = 0
			mem64[stack + frame.y] = t0
			t1 = mem64[stack + frame.h]
			if t1 >u 1 then
				t1 -= 1
				while t0 <u t1 do
					t0 = 0
					mem64[stack + frame.x] = t0
					t1 = mem64[stack + frame.w]
					if t1 >u 1 then
						t1 -= 1
						while t0 <u t1 do
							idx = mem64[stack + frame.y]
							a0 = mem64[stack + frame.w]
							idx *= a0
							a0 = mem64[stack + frame.x]
							idx += a0

							t0 = 0
							mem64[stack + frame.edge] = t0

							// Check depth jump vs right (idx+1) and down (idx+w)
							a1 = idx
							a1 <<= 2
							a2 = mem64[aov + AovBuffer.depth]
							a0 = mem32[a2 + a1]
							r0 = f32_to_f64(a0)
							mem64[stack + frame.cz] = r0

							a1 = idx
							a1 += 1
							a1 <<= 2
							a2 = mem64[aov + AovBuffer.depth]
							a0 = mem32[a2 + a1]
							r0 = f32_to_f64(a0)
							a0 := r0
							a1 = mem64[stack + frame.cz]
							r0 = f64_sub(a0, a1)
							a0 := r0
							invoke fm.abs
							a0 := r0
							a1 = mem64[stack + frame.dth]
							r0 = f64_cmp_lt(a1, a0)
							if r0 ~= 0 then
								t0 = 1
								mem64[stack + frame.edge] = t0
							else
								a1 = idx
								a0 = mem64[stack + frame.w]
								a1 += a0
								a1 <<= 2
								a2 = mem64[aov + AovBuffer.depth]
								a0 = mem32[a2 + a1]
								r0 = f32_to_f64(a0)
								a0 := r0
								a1 = mem64[stack + frame.cz]
								r0 = f64_sub(a0, a1)
								a0 := r0
								invoke fm.abs
								a0 := r0
								a1 = mem64[stack + frame.dth]
								r0 = f64_cmp_lt(a1, a0)
								if r0 ~= 0 then
									t0 = 1
									mem64[stack + frame.edge] = t0
								end
							end

							// Also check normal crease dot(N[idx], N[idx+1]) < nth
							t0 = mem64[stack + frame.edge]
							if t0 == 0 then
								k = idx
								a0 = 12
								k *= a0
								a2 = mem64[aov + AovBuffer.normal]
								a0 = mem32[a2 + k]
								r0 = f32_to_f64(a0)
								mem64[stack + frame.cnx] = r0
								a2 = mem64[aov + AovBuffer.normal]
								a0 = k
								a0 += 4
								a0 = mem32[a2 + a0]
								r0 = f32_to_f64(a0)
								mem64[stack + frame.cny] = r0
								a2 = mem64[aov + AovBuffer.normal]
								a0 = k
								a0 += 8
								a0 = mem32[a2 + a0]
								r0 = f32_to_f64(a0)
								mem64[stack + frame.cnz] = r0

								k += 12
								a2 = mem64[aov + AovBuffer.normal]
								a0 = mem32[a2 + k]
								r0 = f32_to_f64(a0)
								a0 := r0
								a1 = mem64[stack + frame.cnx]
								r0 = f64_mul(a0, a1)
								mem64[stack + frame.cz] = r0
								a2 = mem64[aov + AovBuffer.normal]
								a0 = k
								a0 += 4
								a0 = mem32[a2 + a0]
								r0 = f32_to_f64(a0)
								a0 := r0
								a1 = mem64[stack + frame.cny]
								r0 = f64_mul(a0, a1)
								a0 := r0
								a1 = mem64[stack + frame.cz]
								r0 = f64_add(a0, a1)
								mem64[stack + frame.cz] = r0
								a2 = mem64[aov + AovBuffer.normal]
								a0 = k
								a0 += 8
								a0 = mem32[a2 + a0]
								r0 = f32_to_f64(a0)
								a0 := r0
								a1 = mem64[stack + frame.cnz]
								r0 = f64_mul(a0, a1)
								a0 := r0
								a1 = mem64[stack + frame.cz]
								r0 = f64_add(a0, a1)
								a0 := r0
								a1 = mem64[stack + frame.nth]
								r0 = f64_cmp_lt(a0, a1)
								if r0 ~= 0 then
									t0 = 1
									mem64[stack + frame.edge] = t0
								end
							end

							t0 = mem64[stack + frame.edge]
							if t0 ~= 0 then
								t1 = 255
								mem8[mask + idx] = t1
								t0 = mem64[stack + frame.ecnt]
								t0 += 1
								mem64[stack + frame.ecnt] = t0
							end

							t0 = mem64[stack + frame.x]
							t0 += 1
							mem64[stack + frame.x] = t0
							t1 = mem64[stack + frame.w]
							t1 -= 1
						end
					end
					t0 = mem64[stack + frame.y]
					t0 += 1
					mem64[stack + frame.y] = t0
					t1 = mem64[stack + frame.h]
					t1 -= 1
				end
			end

			r0 = mem64[stack + frame.ecnt]
		end
		ret
	end

// ---- 6. IEC 61966-2-1 sRGB EOTF / OETF Helpers ----

// srgb_to_linear_ch(arg0=srgb_f64) -> ret0=lin_f64
align 4
srgb_to_linear_ch:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let x @ abi.s0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			x = r0
			a0 = x
			movi @a1, 0x3FA4B5DCC63F1412        // 0.04045
			r0 = f64_cmp_le(a0, a1)
			if r0 ~= 0 then
				a0 = x
				movi @a1, 0x4029D70A3D70A3D7    // 12.92
				r0 = f64_div(a0, a1)
			else
				a0 = x
				movi @a1, 0x3FAC28F5C28F5C29    // 0.055
				r0 = f64_add(a0, a1)
				a0 := r0
				movi @a1, 0x3FF0E147AE147AE1    // 1.055
				r0 = f64_div(a0, a1)
				a0 := r0
				invoke fm.log
				a0 := r0
				movi @a1, 0x4003333333333333    // 2.4
				r0 = f64_mul(a0, a1)
				a0 := r0
				invoke fm.exp
			end
		end
		ret
	end

// linear_to_srgb_ch(arg0=lin_f64) -> ret0=srgb_f64
align 4
linear_to_srgb_ch:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let x @ abi.s0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			x = r0
			a0 = x
			movi @a1, 0x3F69A5C37387B719        // 0.0031308
			r0 = f64_cmp_le(a0, a1)
			if r0 ~= 0 then
				a0 = x
				movi @a1, 0x4029D70A3D70A3D7    // 12.92
				r0 = f64_mul(a0, a1)
			else
				a0 = x
				invoke fm.log
				a0 := r0
				movi @a1, 0x4003333333333333    // 2.4
				r0 = f64_div(a0, a1)
				a0 := r0
				invoke fm.exp
				a0 := r0
				movi @a1, 0x3FF0E147AE147AE1    // 1.055
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, 0x3FAC28F5C28F5C29    // 0.055
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = 0
				r0 = f64_max(a0, a1)
				a0 := r0
				movi @a1, F64_ONE
				r0 = f64_min(a0, a1)
			end
		end
		ret
	end

// ---- 7. GGX Smith G1, Exact Dielectric Fresnel, Heitz 2018 GGX VNDF & Snell Refraction ----

// ggx_smith_g1(arg0=ndotx, arg1=alpha) -> ret0=2*nx / (nx + sqrt(a^2 + (1-a^2)*nx^2))
align 4
ggx_smith_g1:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let nx @ abi.s0, a2v @ abi.s1, om @ abi.s2
			om = a1
			a1 = 0
			r0 = f64_max(a0, a1)
			nx = r0
			a0 = om
			a1 = om
			r0 = f64_mul(a0, a1)
			a2v = r0
			movi @a0, F64_ONE
			a1 = a2v
			r0 = f64_sub(a0, a1)
			om = r0
			a0 = nx
			a1 = nx
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = om
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = a2v
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)
			a0 := r0
			a1 = nx
			r0 = f64_add(a0, a1)
			a0 := r0
			movi @a1, F64_EPS
			r0 = f64_max(a0, a1)
			om = r0
			a0 = nx
			movi @a1, F64_TWO
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = om
			r0 = f64_div(a0, a1)
		end
		ret
	end

// fresnel_dielectric(arg0=cos_i, arg1=eta=ni/nt) -> ret0=Fr in [0, 1] (returns 1.0 on TIR)
align 4
fresnel_dielectric:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rs: u64, tmp: u64), align 16
			let ci @ abi.s0, eta @ abi.s1, ct @ abi.s2, eci @ abi.s3
			eta = a1
			invoke fm.abs
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			ci = r0

			// sin2_t = eta^2 * max(0, 1 - ci^2)
			a0 = ci
			a1 = ci
			r0 = f64_mul(a0, a1)
			a1 = r0
			movi @a0, F64_ONE
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.tmp] = r0
			a0 = eta
			a1 = eta
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.tmp]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.tmp] = r0

			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_cmp_lt(a0, a1)
			if r0 == 0 then
				movi @r0, F64_ONE
			else
				movi @a0, F64_ONE
				a1 = mem64[stack + frame.tmp]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = 0
				r0 = f64_max(a0, a1)
				a0 := r0
				r0 = f64_sqrt(a0)
				ct = r0

				// Rs = (eta*ci - ct) / (eta*ci + ct)
				a0 = eta
				a1 = ci
				r0 = f64_mul(a0, a1)
				eci = r0
				a0 = eci
				a1 = ct
				r0 = f64_add(a0, a1)
				a0 := r0
				movi @a1, F64_EPS
				r0 = f64_max(a0, a1)
				mem64[stack + frame.tmp] = r0
				a0 = eci
				a1 = ct
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				r0 = f64_div(a0, a1)
				a0 := r0
				a1 = r0
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.rs] = r0        // Rs^2

				// Rp = (ci - eta*ct) / (ci + eta*ct)
				a0 = eta
				a1 = ct
				r0 = f64_mul(a0, a1)
				eci = r0                            // eta*ct
				a0 = ci
				a1 = eci
				r0 = f64_add(a0, a1)
				a0 := r0
				movi @a1, F64_EPS
				r0 = f64_max(a0, a1)
				mem64[stack + frame.tmp] = r0
				a0 = ci
				a1 = eci
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				r0 = f64_div(a0, a1)
				a0 := r0
				a1 = r0
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.rs]
				r0 = f64_add(a0, a1)
				a0 := r0
				movi @a1, F64_HALF
				r0 = f64_mul(a0, a1)
			end
		end
		ret
	end

// sample_ggx_vndf(arg0=*Vec3 N, arg1=*Vec3 V, arg2=alpha, arg3=u1, arg4=u2, arg5=*Vec3 out_H) -> ret0=pdf_H_f64
// Exact Heitz 2018 GGX Visible Normal Distribution Function importance sampler!
align 4
sample_ggx_vndf:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tu: u8[24], tvv: u8[24], vh: u8[24], t1v: u8[24], t2v: u8[24], nh: u8[24], alpha: u64, u1: u64, u2: u64, outp: u64, vx: u64, vy: u64, vz: u64, t1s: u64, t2s: u64, t3s: u64, ss: u64, rr: u64, phi: u64), align 16
			let np @ abi.s0, vp @ abi.s1, tmp0 @ abi.s2, tmp1 @ abi.s3
			np = a0
			vp = a1
			mem64[stack + frame.u1] = a3
			mem64[stack + frame.u2] = a4
			mem64[stack + frame.outp] = a5

			// alpha = clamp(alpha, 0.002, 1.0)
			a0 = a2
			movi @a1, 0x3F60624DD2F1A9FC            // 0.002
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			mem64[stack + frame.alpha] = r0

			// 1. Build orthonormal tangent frame (tu, tvv, N)
			a0 = mem64[np + 16]
			invoke fm.abs
			a0 := r0
			movi @a1, 0x3FECCCCCC0000000            // 0.9
			r0 = f64_cmp_lt(a0, a1)
			addr_stack @t0, frame.tu
			if r0 ~= 0 then
				a0 = 0
				mem64[t0 + 0] = a0
				mem64[t0 + 8] = a0
				movi @a0, F64_ONE
				mem64[t0 + 16] = a0
			else
				movi @a0, F64_ONE
				mem64[t0 + 0] = a0
				a0 = 0
				mem64[t0 + 8] = a0
				mem64[t0 + 16] = a0
			end
			addr_stack @a0, frame.tu
			a1 = np
			addr_stack @a2, frame.tu
			invoke fm.vec3_cross
			addr_stack @a0, frame.tu
			addr_stack @a1, frame.tu
			invoke fm.vec3_norm
			a0 = np
			addr_stack @a1, frame.tu
			addr_stack @a2, frame.tvv
			invoke fm.vec3_cross

			// 2. Transform V into local tangent space (vx, vy, vz)
			a0 = vp
			addr_stack @a1, frame.tu
			invoke fm.vec3_dot
			mem64[stack + frame.vx] = r0
			a0 = vp
			addr_stack @a1, frame.tvv
			invoke fm.vec3_dot
			mem64[stack + frame.vy] = r0
			a0 = vp
			a1 = np
			invoke fm.vec3_dot
			a0 := r0
			movi @a1, 0x3EB0C6F7A0B5ED8D            // 1e-6
			r0 = f64_max(a0, a1)
			mem64[stack + frame.vz] = r0

			// 3. Stretch view vector Vh = normalize(alpha*vx, alpha*vy, vz)
			a0 = mem64[stack + frame.vx]
			a1 = mem64[stack + frame.alpha]
			r0 = f64_mul(a0, a1)
			addr_stack @t0, frame.vh
			mem64[t0 + 0] = r0
			a0 = mem64[stack + frame.vy]
			a1 = mem64[stack + frame.alpha]
			r0 = f64_mul(a0, a1)
			addr_stack @t0, frame.vh
			mem64[t0 + 8] = r0
			a0 = mem64[stack + frame.vz]
			addr_stack @t0, frame.vh
			mem64[t0 + 16] = a0
			addr_stack @a0, frame.vh
			addr_stack @a1, frame.vh
			invoke fm.vec3_norm

			// 4. Orthonormal basis (t1v, t2v) perpendicular to Vh
			addr_stack @t0, frame.vh
			a0 = mem64[t0 + 0]
			a1 = a0
			r0 = f64_mul(a0, a1)
			tmp0 = r0
			addr_stack @t0, frame.vh
			a0 = mem64[t0 + 8]
			a1 = a0
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			tmp0 = r0                               // lensq = Vh.x^2 + Vh.y^2
			a0 := r0
			movi @a1, 0x3D719799812DEA11            // 1e-12
			r0 = f64_cmp_lt(a1, a0)
			if r0 ~= 0 then
				a0 = tmp0
				r0 = f64_sqrt(a0)
				a1 = r0
				movi @a0, F64_ONE
				r0 = f64_div(a0, a1)
				tmp1 = r0                           // inv_len
				addr_stack @t0, frame.vh
				a0 = mem64[t0 + 8]
				invoke fm.neg
				a0 := r0
				a1 = tmp1
				r0 = f64_mul(a0, a1)
				addr_stack @t0, frame.t1v
				mem64[t0 + 0] = r0
				addr_stack @t0, frame.vh
				a0 = mem64[t0 + 0]
				a1 = tmp1
				r0 = f64_mul(a0, a1)
				addr_stack @t0, frame.t1v
				mem64[t0 + 8] = r0
				a0 = 0
				mem64[t0 + 16] = a0
			else
				addr_stack @t0, frame.t1v
				movi @a0, F64_ONE
				mem64[t0 + 0] = a0
				a0 = 0
				mem64[t0 + 8] = a0
				mem64[t0 + 16] = a0
			end
			addr_stack @a0, frame.vh
			addr_stack @a1, frame.t1v
			addr_stack @a2, frame.t2v
			invoke fm.vec3_cross

			// 5. Parameterization of projected area: r = sqrt(u1), phi = 2*pi*u2
			a0 = mem64[stack + frame.u1]
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)
			mem64[stack + frame.rr] = r0

			a0 = mem64[stack + frame.u2]
			movi @a1, F64_TAU
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.phi] = r0
			a0 := r0
			invoke fm.cos
			a0 := r0
			a1 = mem64[stack + frame.rr]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.t1s] = r0           // t1 = r * cos(phi)

			a0 = mem64[stack + frame.phi]
			invoke fm.sin
			a0 := r0
			a1 = mem64[stack + frame.rr]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.t2s] = r0           // t2 = r * sin(phi)

			// s = 0.5 * (1 + Vh.z)
			addr_stack @t0, frame.vh
			a0 = mem64[t0 + 16]
			movi @a1, F64_ONE
			r0 = f64_add(a0, a1)
			a0 := r0
			movi @a1, F64_HALF
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.ss] = r0

			// t2 = (1 - s) * sqrt(max(0, 1 - t1^2)) + s * t2
			a0 = mem64[stack + frame.t1s]
			a1 = a0
			r0 = f64_mul(a0, a1)
			a1 = r0
			movi @a0, F64_ONE
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)
			tmp0 = r0
			movi @a0, F64_ONE
			a1 = mem64[stack + frame.ss]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_mul(a0, a1)
			tmp0 = r0
			a0 = mem64[stack + frame.ss]
			a1 = mem64[stack + frame.t2s]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			mem64[stack + frame.t2s] = r0

			// 6. t3 = sqrt(max(0, 1 - t1^2 - t2^2)), Nh = t1*T1 + t2*T2 + t3*Vh
			a0 = mem64[stack + frame.t1s]
			a1 = a0
			r0 = f64_mul(a0, a1)
			tmp0 = r0
			a0 = mem64[stack + frame.t2s]
			a1 = a0
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			a1 = r0
			movi @a0, F64_ONE
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)
			mem64[stack + frame.t3s] = r0

			// Nh.x
			addr_stack @t0, frame.t1v
			a0 = mem64[t0 + 0]
			a1 = mem64[stack + frame.t1s]
			r0 = f64_mul(a0, a1)
			tmp0 = r0
			addr_stack @t0, frame.t2v
			a0 = mem64[t0 + 0]
			a1 = mem64[stack + frame.t2s]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			tmp0 = r0
			addr_stack @t0, frame.vh
			a0 = mem64[t0 + 0]
			a1 = mem64[stack + frame.t3s]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			// Unstretch X: alpha * Nh.x
			a0 := r0
			a1 = mem64[stack + frame.alpha]
			r0 = f64_mul(a0, a1)
			addr_stack @t0, frame.nh
			mem64[t0 + 0] = r0

			// Nh.y
			addr_stack @t0, frame.t1v
			a0 = mem64[t0 + 8]
			a1 = mem64[stack + frame.t1s]
			r0 = f64_mul(a0, a1)
			tmp0 = r0
			addr_stack @t0, frame.t2v
			a0 = mem64[t0 + 8]
			a1 = mem64[stack + frame.t2s]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			tmp0 = r0
			addr_stack @t0, frame.vh
			a0 = mem64[t0 + 8]
			a1 = mem64[stack + frame.t3s]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			// Unstretch Y: alpha * Nh.y
			a0 := r0
			a1 = mem64[stack + frame.alpha]
			r0 = f64_mul(a0, a1)
			addr_stack @t0, frame.nh
			mem64[t0 + 8] = r0

			// Nh.z (T1.z == 0)
			addr_stack @t0, frame.t2v
			a0 = mem64[t0 + 16]
			a1 = mem64[stack + frame.t2s]
			r0 = f64_mul(a0, a1)
			tmp0 = r0
			addr_stack @t0, frame.vh
			a0 = mem64[t0 + 16]
			a1 = mem64[stack + frame.t3s]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			addr_stack @t0, frame.nh
			mem64[t0 + 16] = r0

			// Normalize Ne in local space
			addr_stack @a0, frame.nh
			addr_stack @a1, frame.nh
			invoke fm.vec3_norm

			// 7. Transform Ne back to world space: out_H = Ne.x*tu + Ne.y*tvv + Ne.z*N
			// X
			addr_stack @t0, frame.tu
			a0 = mem64[t0 + 0]
			addr_stack @t0, frame.nh
			a1 = mem64[t0 + 0]
			r0 = f64_mul(a0, a1)
			tmp0 = r0
			addr_stack @t0, frame.tvv
			a0 = mem64[t0 + 0]
			addr_stack @t0, frame.nh
			a1 = mem64[t0 + 8]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			tmp0 = r0
			a0 = mem64[np + 0]
			addr_stack @t0, frame.nh
			a1 = mem64[t0 + 16]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			t0 = mem64[stack + frame.outp]
			mem64[t0 + 0] = r0

			// Y
			addr_stack @t0, frame.tu
			a0 = mem64[t0 + 8]
			addr_stack @t0, frame.nh
			a1 = mem64[t0 + 0]
			r0 = f64_mul(a0, a1)
			tmp0 = r0
			addr_stack @t0, frame.tvv
			a0 = mem64[t0 + 8]
			addr_stack @t0, frame.nh
			a1 = mem64[t0 + 8]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			tmp0 = r0
			a0 = mem64[np + 8]
			addr_stack @t0, frame.nh
			a1 = mem64[t0 + 16]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			t0 = mem64[stack + frame.outp]
			mem64[t0 + 8] = r0

			// Z
			addr_stack @t0, frame.tu
			a0 = mem64[t0 + 16]
			addr_stack @t0, frame.nh
			a1 = mem64[t0 + 0]
			r0 = f64_mul(a0, a1)
			tmp0 = r0
			addr_stack @t0, frame.tvv
			a0 = mem64[t0 + 16]
			addr_stack @t0, frame.nh
			a1 = mem64[t0 + 8]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			tmp0 = r0
			a0 = mem64[np + 16]
			addr_stack @t0, frame.nh
			a1 = mem64[t0 + 16]
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_add(a0, a1)
			t0 = mem64[stack + frame.outp]
			mem64[t0 + 16] = r0

			a0 = mem64[stack + frame.outp]
			a1 = a0
			invoke fm.vec3_norm

			// 8. Compute exact VNDF PDF: D_v(H) = G1(V) * max(dot(V, H), 0) * D(H) / max(vz, eps)
			a0 = mem64[stack + frame.vz]
			a1 = mem64[stack + frame.alpha]
			invoke ggx_smith_g1
			tmp0 = r0
			addr_stack @t0, frame.nh
			a0 = mem64[t0 + 16]                     // ndoth = Ne.z
			a1 = mem64[stack + frame.alpha]
			invoke ggx_ndf
			a0 := r0
			a1 = tmp0
			r0 = f64_mul(a0, a1)
			tmp0 = r0                               // G1(V) * D(H)
			a0 = vp
			a1 = mem64[stack + frame.outp]
			invoke fm.vec3_dot
			a0 := r0
			movi @a1, F64_EPS
			r0 = f64_max(a0, a1)
			a0 := r0
			a1 = tmp0
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.vz]
			r0 = f64_div(a0, a1)
		end
		ret
	end

// refract_dir(arg0=*Vec3 wi, arg1=*Vec3 n, arg2=eta=ni/nt, arg3=*Vec3 out_wt) -> ret0=1 refracted / 0 TIR
// wi is unit incident ray direction pointing INTO surface (dot(wi, n) <= 0); writes reflect(wi, n) into out_wt on TIR!
align 4
refract_dir:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(eta: u64, ci: u64, kk: u64, tmp: u64), align 16
			let wip @ abi.s0, np @ abi.s1, outp @ abi.s2, dnd @ abi.s3
			wip = a0
			np = a1
			mem64[stack + frame.eta] = a2
			outp = a3

			a0 = wip
			a1 = np
			invoke fm.vec3_dot
			dnd = r0
			a0 := r0
			invoke fm.neg
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			mem64[stack + frame.ci] = r0            // cos_i = clamp(-dot(wi, n), 0, 1)

			// sin2_t = eta^2 * max(0, 1 - cos_i^2)
			a0 := r0
			a1 = r0
			r0 = f64_mul(a0, a1)
			a1 = r0
			movi @a0, F64_ONE
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.tmp] = r0
			a0 = mem64[stack + frame.eta]
			a1 = a0
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.tmp]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.tmp] = r0

			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_cmp_lt(a0, a1)
			if r0 == 0 then
				// Total Internal Reflection: write reflected direction R = wi - 2*dot(wi, n)*n
				a0 = dnd
				movi @a1, F64_TWO
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.kk] = r0

				a0 = mem64[np + 0]
				a1 = mem64[stack + frame.kk]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[wip + 0]
				r0 = f64_sub(a0, a1)
				mem64[outp + 0] = r0

				a0 = mem64[np + 8]
				a1 = mem64[stack + frame.kk]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[wip + 8]
				r0 = f64_sub(a0, a1)
				mem64[outp + 8] = r0

				a0 = mem64[np + 16]
				a1 = mem64[stack + frame.kk]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[wip + 16]
				r0 = f64_sub(a0, a1)
				mem64[outp + 16] = r0

				a0 = outp
				a1 = outp
				invoke fm.vec3_norm
				r0 = 0
			else
				// Refracted: T = normalize(eta * wi + (eta*cos_i - cos_t) * n)
				movi @a0, F64_ONE
				a1 = mem64[stack + frame.tmp]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = 0
				r0 = f64_max(a0, a1)
				a0 := r0
				r0 = f64_sqrt(a0)
				mem64[stack + frame.tmp] = r0       // cos_t

				a0 = mem64[stack + frame.eta]
				a1 = mem64[stack + frame.ci]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.kk] = r0        // k = eta*cos_i - cos_t

				// X
				a0 = mem64[wip + 0]
				a1 = mem64[stack + frame.eta]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.tmp] = r0
				a0 = mem64[np + 0]
				a1 = mem64[stack + frame.kk]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				r0 = f64_add(a0, a1)
				mem64[outp + 0] = r0

				// Y
				a0 = mem64[wip + 8]
				a1 = mem64[stack + frame.eta]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.tmp] = r0
				a0 = mem64[np + 8]
				a1 = mem64[stack + frame.kk]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				r0 = f64_add(a0, a1)
				mem64[outp + 8] = r0

				// Z
				a0 = mem64[wip + 16]
				a1 = mem64[stack + frame.eta]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.tmp] = r0
				a0 = mem64[np + 16]
				a1 = mem64[stack + frame.kk]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				r0 = f64_add(a0, a1)
				mem64[outp + 16] = r0

				a0 = outp
				a1 = outp
				invoke fm.vec3_norm
				r0 = 1
			end
		end
		ret
	end

// ---- 8. Blender 5.4 3x3 Matrix AgX, Khronos PBR Neutral & ACES 2.0 Tone Mapping ----

// _agx_contrast_ch(arg0=lin_f64) -> ret0=agx_encoded_f64 in [0, 1]
align 4
_agx_contrast_ch:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let x @ abi.s0
			movi @a1, 0x3DDB7CDFD9D7BDBB            // 1e-10
			r0 = f64_max(a0, a1)
			a0 := r0
			invoke fm.log
			a0 := r0
			movi @a1, 0x3FF71547652B82FE            // 1 / ln(2)
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0xC028F2A6F3F52FC2            // -12.47393 (min_ev)
			r0 = f64_sub(a0, a1)
			a0 := r0
			movi @a1, 0x3FAF07C1F07C1F08            // 1 / 16.5
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			x = r0

			// 6th-order Horner AgX default contrast polynomial:
			// (((((15.5*x - 40.14)*x + 31.96)*x - 6.868)*x + 0.4298)*x + 0.1191)*x - 0.00232
			a0 = x
			movi @a1, 0x402F000000000000            // 15.5
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0xC04411EB851EB852            // -40.14
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x403FF5C28F5C28F6            // 31.96
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0xC01B78D4FDF3B646            // -6.868
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FDB81D7DBF487FD            // 0.4298
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FBE7D566CF41F21            // 0.1191
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0xBF630164840E171A            // -0.00232
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
		end
		ret
	end

// ocio_agx_rgb(arg0=*Vec3 in_lin, arg1=*Vec3 out_srgb)
// Real Blender 5.4 AgX: 3x3 inset matrix -> log2 encoding -> sigmoid contrast -> 3x3 outset -> linearize(2.2) -> IEC sRGB OETF
align 4
ocio_agx_rgb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ir: u64, ig: u64, ib: u64, cr: u64, cg: u64, cb: u64, tmp: u64), align 16
			let inp @ abi.s0, outp @ abi.s1, acc @ abi.s2, rr @ abi.s3
			inp = a0
			outp = a1

			// Clamp input RGB >= 0
			a0 = mem64[inp + 0]
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.ir] = r0
			a0 = mem64[inp + 8]
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.ig] = r0
			a0 = mem64[inp + 16]
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.ib] = r0

			// 1. AgX Inset 3x3 Matrix -> log2 + contrast polynomial per channel
			// Row 0
			a0 = mem64[stack + frame.ir]
			movi @a1, 0x3FEAF596A67E231E            // 0.842479062253094
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ig]
			movi @a1, 0x3FB4143972E854AF            // 0.0784335999999992
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ib]
			movi @a1, 0x3FB44801E279EDE7            // 0.0792237451477643
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			invoke _agx_contrast_ch
			mem64[stack + frame.cr] = r0

			// Row 1
			a0 = mem64[stack + frame.ir]
			movi @a1, 0x3FA5AC0C206A9AE2            // 0.0423282422610123
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ig]
			movi @a1, 0x3FEC1C6A4206615A            // 0.878468636469772
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ib]
			movi @a1, 0x3FB4443B3864DD47            // 0.0791661274605434
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			invoke _agx_contrast_ch
			mem64[stack + frame.cg] = r0

			// Row 2
			a0 = mem64[stack + frame.ir]
			movi @a1, 0x3FA5B24307EEE447            // 0.0423756549057051
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ig]
			movi @a1, 0x3FB4143972E854E9            // 0.0784336
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ib]
			movi @a1, 0x3FEC21F0721E62DA            // 0.879142973793104
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			invoke _agx_contrast_ch
			mem64[stack + frame.cb] = r0

			// 2. AgX Outset 3x3 Matrix -> pow(2.2) -> IEC sRGB OETF
			// Out R
			a0 = mem64[stack + frame.cr]
			movi @a1, 0x3FF3266A99842990            // 1.19687900512017
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cg]
			movi @a1, 0xBFB917E57ED26DFC            // -0.0980208811401368
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cb]
			movi @a1, 0xBFB95A036827558D            // -0.0990297440797205
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			rr = r0
			a0 = rr
			a1 = 0
			r0 = f64_cmp_lt(a1, a0)
			if r0 ~= 0 then
				a0 = rr
				invoke fm.log
				a0 := r0
				movi @a1, 0x400199999999999A        // 2.2
				r0 = f64_mul(a0, a1)
				a0 := r0
				invoke fm.exp
				a0 := r0
				invoke linear_to_srgb_ch
			else
				r0 = 0
			end
			mem64[outp + 0] = r0

			// Out G
			a0 = mem64[stack + frame.cr]
			movi @a1, 0xBFAB154BD0B82203            // -0.0528968517574562
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cg]
			movi @a1, 0x3FF26E31F9F19340            // 1.15190312990417
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cb]
			movi @a1, 0xBFB955850A1F4D61            // -0.0989611768448433
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			rr = r0
			a0 = rr
			a1 = 0
			r0 = f64_cmp_lt(a1, a0)
			if r0 ~= 0 then
				a0 = rr
				invoke fm.log
				a0 := r0
				movi @a1, 0x400199999999999A
				r0 = f64_mul(a0, a1)
				a0 := r0
				invoke fm.exp
				a0 := r0
				invoke linear_to_srgb_ch
			else
				r0 = 0
			end
			mem64[outp + 8] = r0

			// Out B
			a0 = mem64[stack + frame.cr]
			movi @a1, 0xBFAB1F19244CE2DB            // -0.0529716355144438
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cg]
			movi @a1, 0xBFB9196023D70DDF            // -0.0980434501171241
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cb]
			movi @a1, 0x3FF26ACC3A347C7C            // 1.15107367264116
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
			rr = r0
			a0 = rr
			a1 = 0
			r0 = f64_cmp_lt(a1, a0)
			if r0 ~= 0 then
				a0 = rr
				invoke fm.log
				a0 := r0
				movi @a1, 0x400199999999999A
				r0 = f64_mul(a0, a1)
				a0 := r0
				invoke fm.exp
				a0 := r0
				invoke linear_to_srgb_ch
			else
				r0 = 0
			end
			mem64[outp + 16] = r0
		end
		ret
	end

// ocio_khronos_neutral_rgb(arg0=*Vec3 in_lin, arg1=*Vec3 out_srgb)
// Exact Khronos PBR Neutral specification: linear below 0.76, smooth highlight rolloff + desaturation above!
align 4
ocio_khronos_neutral_rgb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cr: u64, cg: u64, cb: u64, off: u64, peak: u64, npeak: u64, gfac: u64), align 16
			let inp @ abi.s0, outp @ abi.s1, x @ abi.s2, tmp @ abi.s3
			inp = a0
			outp = a1

			a0 = mem64[inp + 0]
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.cr] = r0
			a0 = mem64[inp + 8]
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.cg] = r0
			a0 = mem64[inp + 16]
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.cb] = r0

			// x = min(r, g, b); offset = (x < 0.08) ? (x - 6.25 * x^2) : 0.04
			a0 = mem64[stack + frame.cr]
			a1 = mem64[stack + frame.cg]
			r0 = f64_min(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.cb]
			r0 = f64_min(a0, a1)
			x = r0
			a0 = x
			movi @a1, 0x3FB47AE147AE147B            // 0.08
			r0 = f64_cmp_lt(a0, a1)
			if r0 ~= 0 then
				a0 = x
				a1 = x
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, 0x4019000000000000        // 6.25
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = x
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.off] = r0
			else
				movi @tmp, 0x3FA47AE147AE147B       // 0.04
				mem64[stack + frame.off] = tmp
			end

			// color -= offset
			a0 = mem64[stack + frame.cr]
			a1 = mem64[stack + frame.off]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.cr] = r0
			a0 = mem64[stack + frame.cg]
			a1 = mem64[stack + frame.off]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.cg] = r0
			a0 = mem64[stack + frame.cb]
			a1 = mem64[stack + frame.off]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.cb] = r0

			// peak = max(r, g, b); if peak >= 0.76 -> compress + desaturate
			a0 = mem64[stack + frame.cr]
			a1 = mem64[stack + frame.cg]
			r0 = f64_max(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.cb]
			r0 = f64_max(a0, a1)
			mem64[stack + frame.peak] = r0
			a0 := r0
			movi @a1, 0x3FE851EB851EB852            // 0.76 (startCompression = 0.8 - 0.04)
			r0 = f64_cmp_lt(a0, a1)
			if r0 == 0 then
				// newPeak = 1.0 - d^2 / (peak + d - startCompression) = 1.0 - 0.0576 / (peak - 0.52)
				a0 = mem64[stack + frame.peak]
				movi @a1, 0x3FCEB851EB851EB8        // d = 0.24
				r0 = f64_add(a0, a1)
				a0 := r0
				movi @a1, 0x3FE851EB851EB852        // 0.76
				r0 = f64_sub(a0, a1)
				a1 = r0
				movi @a0, 0x3FAD7DBF487FCB92        // d^2 = 0.0576
				r0 = f64_div(a0, a1)
				a1 = r0
				movi @a0, F64_ONE
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.npeak] = r0

				// scale = newPeak / peak
				a0 := r0
				a1 = mem64[stack + frame.peak]
				r0 = f64_div(a0, a1)
				tmp = r0
				a0 = mem64[stack + frame.cr]
				a1 = tmp
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.cr] = r0
				a0 = mem64[stack + frame.cg]
				a1 = tmp
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.cg] = r0
				a0 = mem64[stack + frame.cb]
				a1 = tmp
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.cb] = r0

				// g = 1.0 - 1.0 / (0.15 * (peak - newPeak) + 1.0)
				a0 = mem64[stack + frame.peak]
				a1 = mem64[stack + frame.npeak]
				r0 = f64_sub(a0, a1)
				a0 := r0
				movi @a1, 0x3FC3333333333333        // 0.15
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, F64_ONE
				r0 = f64_add(a0, a1)
				a1 = r0
				movi @a0, F64_ONE
				r0 = f64_div(a0, a1)
				a1 = r0
				movi @a0, F64_ONE
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.gfac] = r0

				// color = lerp(color, newPeak, g)
				a0 = mem64[stack + frame.cr]
				a1 = mem64[stack + frame.npeak]
				a2 = mem64[stack + frame.gfac]
				invoke fm.lerp
				mem64[stack + frame.cr] = r0
				a0 = mem64[stack + frame.cg]
				a1 = mem64[stack + frame.npeak]
				a2 = mem64[stack + frame.gfac]
				invoke fm.lerp
				mem64[stack + frame.cg] = r0
				a0 = mem64[stack + frame.cb]
				a1 = mem64[stack + frame.npeak]
				a2 = mem64[stack + frame.gfac]
				invoke fm.lerp
				mem64[stack + frame.cb] = r0
			end

			a0 = mem64[stack + frame.cr]
			invoke linear_to_srgb_ch
			mem64[outp + 0] = r0
			a0 = mem64[stack + frame.cg]
			invoke linear_to_srgb_ch
			mem64[outp + 8] = r0
			a0 = mem64[stack + frame.cb]
			invoke linear_to_srgb_ch
			mem64[outp + 16] = r0
		end
		ret
	end

// ocio_aces2_rgb(arg0=*Vec3 in_lin, arg1=*Vec3 out_srgb)
// ACES 2.0 RRT+ODT 3x3 matrix tone mapping (sRGB -> AP1 -> rational RRT+ODT -> sRGB -> IEC OETF)
align 4
ocio_aces2_rgb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ir: u64, ig: u64, ib: u64, cr: u64, cg: u64, cb: u64, num: u64), align 16
			let inp @ abi.s0, outp @ abi.s1, acc @ abi.s2, vv @ abi.s3
			inp = a0
			outp = a1

			a0 = mem64[inp + 0]
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.ir] = r0
			a0 = mem64[inp + 8]
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.ig] = r0
			a0 = mem64[inp + 16]
			a1 = 0
			r0 = f64_max(a0, a1)
			mem64[stack + frame.ib] = r0

			// Input matrix -> RRT+ODT fit per channel
			// Ch 0
			a0 = mem64[stack + frame.ir]
			movi @a1, 0x3FE31C2E33EFF195            // 0.59719
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ig]
			movi @a1, 0x3FD6B1704FF4341A            // 0.35458
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ib]
			movi @a1, 0x3FA8B19A415F45E1            // 0.04823
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			vv = r0
			a0 = vv
			movi @a1, 0x3F992B21ECB9D21E            // 0.0245786
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = vv
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3F17BBD5D0F9CF87            // 0.000090537
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.num] = r0
			a0 = vv
			movi @a1, 0x3FEF7AB53D640E9D            // 0.983729
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FDBB5781C714FCE            // 0.4329510
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = vv
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FCE79702E6644D8            // 0.238081
			r0 = f64_add(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.num]
			r0 = f64_div(a0, a1)
			mem64[stack + frame.cr] = r0

			// Ch 1
			a0 = mem64[stack + frame.ir]
			movi @a1, 0x3FB374BC6A7EF9DB            // 0.07600
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ig]
			movi @a1, 0x3FED111F0C34C1A9            // 0.90834
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ib]
			movi @a1, 0x3F90092CCF6BE37E            // 0.01566
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			vv = r0
			a0 = vv
			movi @a1, 0x3F992B21ECB9D21E
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = vv
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3F17BBD5D0F9CF87
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.num] = r0
			a0 = vv
			movi @a1, 0x3FEF7AB53D640E9D
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FDBB5781C714FCE
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = vv
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FCE79702E6644D8
			r0 = f64_add(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.num]
			r0 = f64_div(a0, a1)
			mem64[stack + frame.cg] = r0

			// Ch 2
			a0 = mem64[stack + frame.ir]
			movi @a1, 0x3F9D14E3BCD35A86            // 0.02840
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ig]
			movi @a1, 0x3FC12157689CA18C            // 0.13383
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.ib]
			movi @a1, 0x3FEACF0307F23CC9            // 0.83777
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			vv = r0
			a0 = vv
			movi @a1, 0x3F992B21ECB9D21E
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = vv
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3F17BBD5D0F9CF87
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.num] = r0
			a0 = vv
			movi @a1, 0x3FEF7AB53D640E9D
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FDBB5781C714FCE
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = vv
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3FCE79702E6644D8
			r0 = f64_add(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.num]
			r0 = f64_div(a0, a1)
			mem64[stack + frame.cb] = r0

			// Output matrix -> IEC sRGB OETF
			a0 = mem64[stack + frame.cr]
			movi @a1, 0x3FF9AD0E56041893            // 1.60475
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cg]
			movi @a1, 0xBFE0FE9B7BF1E8E6            // -0.53108
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cb]
			movi @a1, 0xBFB2DC0980B24207            // -0.07367
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			invoke linear_to_srgb_ch
			mem64[outp + 0] = r0

			a0 = mem64[stack + frame.cr]
			movi @a1, 0xBFBA21EA35935FC4            // -0.10208
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cg]
			movi @a1, 0x3FF1BAE685DB76B4            // 1.10813
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cb]
			movi @a1, 0xBF78C7E28240B780            // -0.00605
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			invoke linear_to_srgb_ch
			mem64[outp + 8] = r0

			a0 = mem64[stack + frame.cr]
			movi @a1, 0xBF6AC9AFE1DA7B0B            // -0.00327
			r0 = f64_mul(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cg]
			movi @a1, 0xBFB2A0663C74FB55            // -0.07276
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			acc = r0
			a0 = mem64[stack + frame.cb]
			movi @a1, 0x3FF13760BF5D7881            // 1.07602
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			invoke linear_to_srgb_ch
			mem64[outp + 16] = r0
		end
		ret
	end

// ocio_tonemap_rgb(arg0=ToneMode, arg1=*Vec3 in_lin, arg2=*Vec3 out_srgb)
align 4
ocio_tonemap_rgb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let mode @ abi.s0, inp @ abi.s1, outp @ abi.s2
			mode = a0
			inp = a1
			outp = a2
			match mode
				when ToneMode.RAW then
					a0 = mem64[inp + 0]
					a1 = 0
					r0 = f64_max(a0, a1)
					a0 := r0
					movi @a1, F64_ONE
					r0 = f64_min(a0, a1)
					mem64[outp + 0] = r0
					a0 = mem64[inp + 8]
					a1 = 0
					r0 = f64_max(a0, a1)
					a0 := r0
					movi @a1, F64_ONE
					r0 = f64_min(a0, a1)
					mem64[outp + 8] = r0
					a0 = mem64[inp + 16]
					a1 = 0
					r0 = f64_max(a0, a1)
					a0 := r0
					movi @a1, F64_ONE
					r0 = f64_min(a0, a1)
					mem64[outp + 16] = r0
				when ToneMode.SRGB then
					a0 = mem64[inp + 0]
					invoke linear_to_srgb_ch
					mem64[outp + 0] = r0
					a0 = mem64[inp + 8]
					invoke linear_to_srgb_ch
					mem64[outp + 8] = r0
					a0 = mem64[inp + 16]
					invoke linear_to_srgb_ch
					mem64[outp + 16] = r0
				when ToneMode.FILMIC then
					a0 = mem64[inp + 0]
					invoke ocio_agx_channel
					mem64[outp + 0] = r0
					a0 = mem64[inp + 8]
					invoke ocio_agx_channel
					mem64[outp + 8] = r0
					a0 = mem64[inp + 16]
					invoke ocio_agx_channel
					mem64[outp + 16] = r0
				when ToneMode.KHRONOS_PBR_NEUTRAL then
					a0 = inp
					a1 = outp
					invoke ocio_khronos_neutral_rgb
				when ToneMode.ACES_2_0 then
					a0 = inp
					a1 = outp
					invoke ocio_aces2_rgb
				else
					a0 = inp
					a1 = outp
					invoke ocio_agx_rgb
			end
		end
		ret
	end

// ---- 9. Deterministic 3D Smooth Gradient Noise (Perlin Quintic Fade) ----

// _noise_grad3(arg0=ix, arg1=iy, arg2=iz, arg3=fx, arg4=fy, arg5=fz) -> ret0=dot_f64
align 4
_noise_grad3:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(uval: u64), align 16
			let h @ abi.s0, fx @ abi.s1, fy @ abi.s2, fz @ abi.s3
			fx = a3
			fy = a4
			fz = a5

			// Deterministic integer lattice hash (SplitMix64 mix)
			movi @t0, 0x9E3779B97F4A7C15
			a0 *= t0
			movi @t0, 0xBF58476D1CE4E5B9
			a1 *= t0
			movi @t0, 0x94D049BB133111EB
			a2 *= t0
			a0 ^= a1
			a0 ^= a2
			t1 = a0
			t1 >>= 30
			a0 ^= t1
			movi @t0, 0xBF58476D1CE4E5B9
			a0 *= t0
			t1 = a0
			t1 >>= 27
			a0 ^= t1
			a0 &= 15
			h = a0

			// Perlin 12 edge gradients: u = (h<8 ? fx : fy), v = (h<4 ? fy : ((h==12||h==14) ? fx : fz))
			if h <u 8 then
				a0 = fx
			else
				a0 = fy
			end
			t0 = h
			t0 &= 1
			if t0 ~= 0 then
				invoke fm.neg
				a0 := r0
			end
			mem64[stack + frame.uval] = a0

			if h <u 4 then
				a0 = fy
			elseif h == 12 then
				a0 = fx
			elseif h == 14 then
				a0 = fx
			else
				a0 = fz
			end
			t0 = h
			t0 &= 2
			if t0 ~= 0 then
				invoke fm.neg
				a0 := r0
			end
			a1 = mem64[stack + frame.uval]
			r0 = f64_add(a0, a1)
		end
		ret
	end

// proc_noise_3d(arg0=x_f64, arg1=y_f64, arg2=z_f64) -> ret0=noise_f64 in [-1, 1]
align 4
proc_noise_3d:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ix: i64, iy: i64, iz: i64, fx: u64, fy: u64, fz: u64, fx1: u64, fy1: u64, fz1: u64, uu: u64, vv: u64, ww: u64, c000: u64, c100: u64, c010: u64, c110: u64, c001: u64, c101: u64, c011: u64, c111: u64), align 16
			let x @ abi.s0, y @ abi.s1, z @ abi.s2, tmp @ abi.s3
			x = a0
			y = a1
			z = a2

			// Floor and fractional parts
			a0 = x
			invoke fm.floor
			tmp = r0
			a0 = x
			a1 = tmp
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.fx] = r0
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.fx1] = r0
			a0 = tmp
			r0 = f64_to_i64(a0)
			mem64[stack + frame.ix] = r0

			a0 = y
			invoke fm.floor
			tmp = r0
			a0 = y
			a1 = tmp
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.fy] = r0
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.fy1] = r0
			a0 = tmp
			r0 = f64_to_i64(a0)
			mem64[stack + frame.iy] = r0

			a0 = z
			invoke fm.floor
			tmp = r0
			a0 = z
			a1 = tmp
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.fz] = r0
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.fz1] = r0
			a0 = tmp
			r0 = f64_to_i64(a0)
			mem64[stack + frame.iz] = r0

			// Quintic fade: f(t) = t^3 * (t*(t*6 - 15) + 10)
			// uu = fade(fx)
			tmp = mem64[stack + frame.fx]
			a0 = tmp
			movi @a1, 0x4018000000000000            // 6.0
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x402E000000000000            // 15.0
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = tmp
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x4024000000000000            // 10.0
			r0 = f64_add(a0, a1)
			x = r0
			a0 = tmp
			a1 = tmp
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.uu] = r0

			// vv = fade(fy)
			tmp = mem64[stack + frame.fy]
			a0 = tmp
			movi @a1, 0x4018000000000000
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x402E000000000000
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = tmp
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x4024000000000000
			r0 = f64_add(a0, a1)
			x = r0
			a0 = tmp
			a1 = tmp
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.vv] = r0

			// ww = fade(fz)
			tmp = mem64[stack + frame.fz]
			a0 = tmp
			movi @a1, 0x4018000000000000
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x402E000000000000
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = tmp
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x4024000000000000
			r0 = f64_add(a0, a1)
			x = r0
			a0 = tmp
			a1 = tmp
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = tmp
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = x
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.ww] = r0

			// 8 corner gradient dot products
			a0 = mem64[stack + frame.ix]
			a1 = mem64[stack + frame.iy]
			a2 = mem64[stack + frame.iz]
			a3 = mem64[stack + frame.fx]
			a4 = mem64[stack + frame.fy]
			a5 = mem64[stack + frame.fz]
			invoke _noise_grad3
			mem64[stack + frame.c000] = r0

			a0 = mem64[stack + frame.ix]
			a0 += 1
			a1 = mem64[stack + frame.iy]
			a2 = mem64[stack + frame.iz]
			a3 = mem64[stack + frame.fx1]
			a4 = mem64[stack + frame.fy]
			a5 = mem64[stack + frame.fz]
			invoke _noise_grad3
			mem64[stack + frame.c100] = r0

			a0 = mem64[stack + frame.ix]
			a1 = mem64[stack + frame.iy]
			a1 += 1
			a2 = mem64[stack + frame.iz]
			a3 = mem64[stack + frame.fx]
			a4 = mem64[stack + frame.fy1]
			a5 = mem64[stack + frame.fz]
			invoke _noise_grad3
			mem64[stack + frame.c010] = r0

			a0 = mem64[stack + frame.ix]
			a0 += 1
			a1 = mem64[stack + frame.iy]
			a1 += 1
			a2 = mem64[stack + frame.iz]
			a3 = mem64[stack + frame.fx1]
			a4 = mem64[stack + frame.fy1]
			a5 = mem64[stack + frame.fz]
			invoke _noise_grad3
			mem64[stack + frame.c110] = r0

			a0 = mem64[stack + frame.ix]
			a1 = mem64[stack + frame.iy]
			a2 = mem64[stack + frame.iz]
			a2 += 1
			a3 = mem64[stack + frame.fx]
			a4 = mem64[stack + frame.fy]
			a5 = mem64[stack + frame.fz1]
			invoke _noise_grad3
			mem64[stack + frame.c001] = r0

			a0 = mem64[stack + frame.ix]
			a0 += 1
			a1 = mem64[stack + frame.iy]
			a2 = mem64[stack + frame.iz]
			a2 += 1
			a3 = mem64[stack + frame.fx1]
			a4 = mem64[stack + frame.fy]
			a5 = mem64[stack + frame.fz1]
			invoke _noise_grad3
			mem64[stack + frame.c101] = r0

			a0 = mem64[stack + frame.ix]
			a1 = mem64[stack + frame.iy]
			a1 += 1
			a2 = mem64[stack + frame.iz]
			a2 += 1
			a3 = mem64[stack + frame.fx]
			a4 = mem64[stack + frame.fy1]
			a5 = mem64[stack + frame.fz1]
			invoke _noise_grad3
			mem64[stack + frame.c011] = r0

			a0 = mem64[stack + frame.ix]
			a0 += 1
			a1 = mem64[stack + frame.iy]
			a1 += 1
			a2 = mem64[stack + frame.iz]
			a2 += 1
			a3 = mem64[stack + frame.fx1]
			a4 = mem64[stack + frame.fy1]
			a5 = mem64[stack + frame.fz1]
			invoke _noise_grad3
			mem64[stack + frame.c111] = r0

			// Trilinear lerp
			a0 = mem64[stack + frame.c000]
			a1 = mem64[stack + frame.c100]
			a2 = mem64[stack + frame.uu]
			invoke fm.lerp
			x = r0
			a0 = mem64[stack + frame.c010]
			a1 = mem64[stack + frame.c110]
			a2 = mem64[stack + frame.uu]
			invoke fm.lerp
			a1 = r0
			a0 = x
			a2 = mem64[stack + frame.vv]
			invoke fm.lerp
			y = r0

			a0 = mem64[stack + frame.c001]
			a1 = mem64[stack + frame.c101]
			a2 = mem64[stack + frame.uu]
			invoke fm.lerp
			x = r0
			a0 = mem64[stack + frame.c011]
			a1 = mem64[stack + frame.c111]
			a2 = mem64[stack + frame.uu]
			invoke fm.lerp
			a1 = r0
			a0 = x
			a2 = mem64[stack + frame.vv]
			invoke fm.lerp
			a1 = r0
			a0 = y
			a2 = mem64[stack + frame.ww]
			invoke fm.lerp

			// Clamp cleanly to [-1, 1]
			a0 := r0
			movi @a1, 0xBFF0000000000000            // -1.0
			r0 = f64_max(a0, a1)
			a0 := r0
			movi @a1, F64_ONE
			r0 = f64_min(a0, a1)
		end
		ret
	end

end
