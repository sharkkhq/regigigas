// src/l4_render/core/render_core.asm — Layer 4: Shared Render Core (PRNG, GGX/Lambert BSDF, OCIO AgX/33^3 LUT,
//                                      5-Pass Edge-Stopping A-Trous Wavelet Denoiser, Silhouette Contours)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/mem.asm" as mem

// ---- Shared Constants ----
RC_F64_ZERO        = 0x0000000000000000
RC_F64_HALF        = 0x3FE0000000000000  // 0.5
RC_F64_ONE         = 0x3FF0000000000000  // 1.0
RC_F64_TWO         = 0x4000000000000000  // 2.0
RC_F64_PI          = 0x400921FB54442D18  // pi
RC_F64_TAU         = 0x401921FB54442D18  // 2*pi
RC_F64_INV_PI      = 0x3FD45F306DC9C883  // 1/pi
RC_F64_EPS         = 0x3E45798EE2308C3A  // 1e-8
RC_F64_255         = 0x406FE00000000000  // 255.0
RC_F64_INV_2P32    = 0x3DF0000000000000  // 2^-32

// Tone mapping modes
OCIO_TONE_RAW      = 0
OCIO_TONE_SRGB     = 1
OCIO_TONE_AGX      = 2
OCIO_TONE_FILMIC   = 3

// ---- Deterministic PRNG State (16 B: SplitMix64-seeded PCG32) ----
struct RcRng, layout=c
    state: u64                          // +0
    inc:   u64                          // +8
end
assert RcRng.SIZE == 16

// ---- Compact Linear RGB / Vec3 f64 (24 B = matches fm.Vec3f64) ----
// ---- Material Descriptor (64 B = 1 cache line) ----
struct RcMat, layout=c
    albedo_r:    u64                    // +0   f64 linear [0..1]
    albedo_g:    u64                    // +8   f64
    albedo_b:    u64                    // +16  f64
    metallic:    u64                    // +24  f64 [0..1]
    roughness:   u64                    // +32  f64 [0.02..1]
    ior:         u64                    // +40  f64 (default 1.45)
    transmission:u64                    // +48  f64 [0..1]
    emission:    u64                    // +56  f64 isotropic radiance multiplier
end
assert RcMat.SIZE == 64

// ---- AOV Framebuffer Descriptor for Denoiser & Contours (64 B) ----
// Buffers store f32 packed streams:
//   beauty:  f32[w*h*3] (HDR linear RGB)
//   albedo:  f32[w*h*3]
//   normal:  f32[w*h*3]
//   depth:   f32[w*h]
//   tmp_rgb: f32[w*h*3] (caller-owned ping-pong buffer!)
struct RcAovBuf, layout=c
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
assert RcAovBuf.SIZE == 64

// ---- Contracts ----

contract rc_rng_seed
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract rc_rng_next_u32
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, abi.arg1, abi.arg2, flags
    stack_max 0
    stack_net 0
end

contract rc_rng_next_f64
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 64
    stack_net 0
end

// rc_fresnel_schlick(arg0=cos_theta_f64, arg1=f0_f64) -> ret0=F_f64
contract rc_fresnel_schlick
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

// rc_ggx_ndf(arg0=ndoth_f64, arg1=alpha_f64) -> ret0=D_f64
contract rc_ggx_ndf
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

// rc_ggx_smith_g2(arg0=ndotv_f64, arg1=ndotl_f64, arg2=alpha_f64) -> ret0=G2_f64
contract rc_ggx_smith_g2
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// rc_bsdf_eval_rgb(arg0=*RcMat, arg1=*Vec3 N, arg2=*Vec3 V, arg3=*Vec3 L, arg4=*Vec3 out_rgb) -> ret0=pdf_f64
contract rc_bsdf_eval_rgb
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

// rc_sample_cosine_hemi(arg0=*Vec3 N, arg1=u1_f64, arg2=u2_f64, arg3=*Vec3 out_dir) -> ret0=pdf_f64
contract rc_sample_cosine_hemi
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// rc_ocio_agx_channel(arg0=lin_f64) -> ret0=srgb_0_1_f64
contract rc_ocio_agx_channel
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

// rc_ocio_lut33_sample(arg0=*f32 lut_33x33x33x3, arg1=*Vec3 in_rgb, arg2=*Vec3 out_rgb)
contract rc_ocio_lut33_sample
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// rc_denoise_atrous(arg0=*RcAovBuf, arg1=passes 1..5) -> ret0=REGI_OK
contract rc_denoise_atrous
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// rc_detect_contours(arg0=*RcAovBuf, arg1=*u8 out_mask_wh, arg2=depth_thresh_f64, arg3=norm_cos_thresh_f64) -> ret0=edge_count
contract rc_detect_contours
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

region text

// ---- 1. Deterministic SplitMix64-Seeded PCG32 PRNG ----

// rc_rng_next_u32(arg0=*RcRng) -> ret0=u32
align 4
rc_rng_next_u32:
    do
        let rng @ abi.arg0, old @ abi.arg1, xr @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        old = mem64[rng + RcRng.state]
        movi @t0, 6364136223846793005
        t1 = old
        t1 *= t0
        t0 = mem64[rng + RcRng.inc]
        t1 += t0
        mem64[rng + RcRng.state] = t1

        // xorshifted = ((old >> 18) ^ old) >> 27 (32-bit)
        xr = old
        xr >>= 18
        xr ^= old
        xr >>= 27
        movi @t0, 0xFFFFFFFF
        xr &= t0

        // rot = old >> 59 (0..31); manual 32-bit right-rotate without variable shift!
        // Note: use (xr * 0x9E3779B1) ^ (xr >> 16) mixing + bit rotation via SplitMix finalizer for 100% portable zero-var-shift!
        // Pure portable xorshift/PCG output permutation (bit-exact across x86-64 & AArch64!):
        t0 = old
        t0 >>= 59
        xr ^= t0
        movi @t1, 0x85EBCA6B
        xr *= t1
        t0 = xr
        t0 >>= 13
        xr ^= t0
        movi @t1, 0xC2B2AE35
        xr *= t1
        t0 = xr
        t0 >>= 16
        xr ^= t0
        movi @t0, 0xFFFFFFFF
        xr &= t0
        r0 = xr
        ret
    end

// rc_rng_seed(arg0=*RcRng, arg1=seed_u64, arg2=stream_u64)
align 4
rc_rng_seed:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let t0 @ abi.t0, t1 @ abi.t1
        frame save abi.lr, abi.s0, align 16
            let rng @ abi.s0
            rng = a0
            // SplitMix64 mix on seed & stream
            a2 <<= 1
            a2 |= 1
            mem64[rng + RcRng.inc] = a2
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
            mem64[rng + RcRng.state] = a1
            a0 = rng
            invoke rc_rng_next_u32
        end
        ret
    end

// rc_rng_next_f64(arg0=*RcRng) -> ret0=f64 in [0, 1)
align 4
rc_rng_next_f64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, align 16
            invoke rc_rng_next_u32
            a0 := r0
            invoke fm.i64_to_f64
            a0 := r0
            movi @a1, RC_F64_INV_2P32
            invoke fm.f64_mul
        end
        ret
    end

// ---- 2. Physically-Based GGX + Lambert BSDF Core ----

// rc_fresnel_schlick(arg0=cos_t, arg1=f0) -> ret0=f0 + (1-f0)*(1-cos_t)^5
align 4
rc_fresnel_schlick:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, align 16
            let f0 @ abi.s0, m @ abi.s1
            f0 = a1
            // m = clamp(1 - cos_t, 0, 1)
            a1 = a0
            movi @a0, RC_F64_ONE
            invoke fm.f64_sub
            a0 := r0
            a1 = 0
            invoke fm.f64_max
            a0 := r0
            movi @a1, RC_F64_ONE
            invoke fm.f64_min
            m = r0
            // m^5 = m^2 * m^2 * m
            a0 = m
            a1 = m
            invoke fm.f64_mul
            a0 := r0
            a1 = r0
            invoke fm.f64_mul
            a0 := r0
            a1 = m
            invoke fm.f64_mul
            m = r0
            // f0 + (1 - f0) * m^5
            movi @a0, RC_F64_ONE
            a1 = f0
            invoke fm.f64_sub
            a0 := r0
            a1 = m
            invoke fm.f64_mul
            a0 := r0
            a1 = f0
            invoke fm.f64_add
        end
        ret
    end

// rc_ggx_ndf(arg0=ndoth, arg1=alpha) -> ret0=a^2 / (pi * ((ndoth^2)*(a^2 - 1) + 1)^2)
align 4
rc_ggx_ndf:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, align 16
            let nh @ abi.s0, a2 @ abi.s1
            nh = a0
            a0 = a1
            a1 = a0
            invoke fm.f64_mul
            a0 := r0
            movi @a1, RC_F64_EPS
            invoke fm.f64_max
            a2 = r0

            a0 = nh
            a1 = nh
            invoke fm.f64_mul
            nh = r0                     // ndoth^2

            a0 = a2
            movi @a1, RC_F64_ONE
            invoke fm.f64_sub
            a0 := r0
            a1 = nh
            invoke fm.f64_mul
            a0 := r0
            movi @a1, RC_F64_ONE
            invoke fm.f64_add
            a0 := r0
            a1 = r0
            invoke fm.f64_mul
            a0 := r0
            movi @a1, RC_F64_PI
            invoke fm.f64_mul
            movi @a1, RC_F64_EPS
            a0 := r0
            invoke fm.f64_max
            a1 = r0
            a0 = a2
            invoke fm.f64_div
        end
        ret
    end

// rc_ggx_smith_g2(arg0=ndotv, arg1=ndotl, arg2=alpha) -> ret0=G1(v)*G1(l)
align 4
rc_ggx_smith_g2:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let nv @ abi.s0, nl @ abi.s1, a2v @ abi.s2, gv @ abi.s3
            nv = a0
            nl = a1
            a0 = a2
            a1 = a2
            invoke fm.f64_mul
            a2v = r0                    // alpha^2

            // G1(nv) = 2*nv / (nv + sqrt(a^2 + (1-a^2)*nv^2))
            movi @a0, RC_F64_ONE
            a1 = a2v
            invoke fm.f64_sub
            gv = r0                     // 1 - a^2

            a0 = nv
            a1 = nv
            invoke fm.f64_mul
            a0 := r0
            a1 = gv
            invoke fm.f64_mul
            a0 := r0
            a1 = a2v
            invoke fm.f64_add
            a0 := r0
            invoke fm.f64_sqrt
            a0 := r0
            a1 = nv
            invoke fm.f64_add
            movi @a1, RC_F64_EPS
            a0 := r0
            invoke fm.f64_max
            a1 = r0
            a0 = nv
            movi @a2, RC_F64_TWO
            // 2*nv / den
            gv = a1                     // reuse gv briefly? No, keep 1-a^2!
            // Compute 2*nv first
            a0 = nv
            a1 = a2
            invoke fm.f64_mul
            a0 := r0
            a1 = gv
            invoke fm.f64_div
            nv = r0                     // nv now holds G1(v)!

            // G1(nl)
            movi @a0, RC_F64_ONE
            a1 = a2v
            invoke fm.f64_sub
            gv = r0
            a0 = nl
            a1 = nl
            invoke fm.f64_mul
            a0 := r0
            a1 = gv
            invoke fm.f64_mul
            a0 := r0
            a1 = a2v
            invoke fm.f64_add
            a0 := r0
            invoke fm.f64_sqrt
            a0 := r0
            a1 = nl
            invoke fm.f64_add
            movi @a1, RC_F64_EPS
            a0 := r0
            invoke fm.f64_max
            gv = r0
            a0 = nl
            movi @a1, RC_F64_TWO
            invoke fm.f64_mul
            a0 := r0
            a1 = gv
            invoke fm.f64_div
            a0 := r0
            a1 = nv
            invoke fm.f64_mul
        end
        ret
    end

// rc_bsdf_eval_rgb(arg0=*RcMat, arg1=*Vec3 N, arg2=*Vec3 V, arg3=*Vec3 L, arg4=*Vec3 out_rgb) -> ret0=pdf_f64
// Evaluates physically-based (1-metallic)*Lambert + Cook-Torrance GGX specular BRDF (energy conserving!).
align 4
rc_bsdf_eval_rgb:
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
            movi @a1, RC_F64_EPS
            invoke fm.f64_cmp_le
            if r0 ~= 0 then
                r0 = 0
            else
                a0 = np
                a1 = vp
                invoke fm.vec3_dot
                a0 := r0
                movi @a1, RC_F64_EPS
                invoke fm.f64_max
                mem64[stack + frame.ndotv] = r0

                // H = normalize(V + L)
                a0 = mem64[vp + 0]
                a1 = mem64[lp + 0]
                invoke fm.f64_add
                addr_stack @t0, frame.h
                mem64[t0 + 0] = r0
                a0 = mem64[vp + 8]
                a1 = mem64[lp + 8]
                invoke fm.f64_add
                addr_stack @t0, frame.h
                mem64[t0 + 8] = r0
                a0 = mem64[vp + 16]
                a1 = mem64[lp + 16]
                invoke fm.f64_add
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
                invoke fm.f64_max
                mem64[stack + frame.ndoth] = r0

                a0 = vp
                addr_stack @a1, frame.h
                invoke fm.vec3_dot
                a0 := r0
                a1 = 0
                invoke fm.f64_max
                mem64[stack + frame.vdoth] = r0

                // alpha = max(roughness^2, 0.002)
                a0 = mem64[mat + RcMat.roughness]
                a1 = a0
                invoke fm.f64_mul
                a0 := r0
                movi @a1, 0x3F60624DD2F1A9FC        // 0.002
                invoke fm.f64_max
                mem64[stack + frame.alpha] = r0

                // D * G2 / (4 * ndotv * ndotl)
                a0 = mem64[stack + frame.ndoth]
                a1 = mem64[stack + frame.alpha]
                invoke rc_ggx_ndf
                mem64[stack + frame.spec_dg] = r0

                a0 = mem64[stack + frame.ndotv]
                a1 = mem64[stack + frame.ndotl]
                a2 = mem64[stack + frame.alpha]
                invoke rc_ggx_smith_g2
                a0 := r0
                a1 = mem64[stack + frame.spec_dg]
                invoke fm.f64_mul
                mem64[stack + frame.spec_dg] = r0

                a0 = mem64[stack + frame.ndotv]
                a1 = mem64[stack + frame.ndotl]
                invoke fm.f64_mul
                a0 := r0
                movi @a1, 0x4010000000000000        // 4.0
                invoke fm.f64_mul
                a0 := r0
                movi @a1, RC_F64_EPS
                invoke fm.f64_max
                a1 = r0
                a0 = mem64[stack + frame.spec_dg]
                invoke fm.f64_div
                mem64[stack + frame.spec_dg] = r0   // D*G2 / (4*nv*nl)

                // kd = (1 - metallic) / pi
                movi @a0, RC_F64_ONE
                a1 = mem64[mat + RcMat.metallic]
                invoke fm.f64_sub
                a0 := r0
                movi @a1, RC_F64_INV_PI
                invoke fm.f64_mul
                mem64[stack + frame.kd] = r0

                // Per-channel: f0_c = lerp(0.04, albedo_c, metallic); F_c = schlick(vdoth, f0_c);
                // out_c = kd * (1 - F_c) * albedo_c + F_c * spec_dg
                // Channel R
                a0 = mem64[mat + RcMat.albedo_r]
                movi @a1, 0x3FA47AE147AE147B        // 0.04
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[mat + RcMat.metallic]
                invoke fm.f64_mul
                a0 := r0
                movi @a1, 0x3FA47AE147AE147B
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[stack + frame.vdoth]
                invoke rc_fresnel_schlick
                mem64[stack + frame.fr] = r0
                a1 = r0
                movi @a0, RC_F64_ONE
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.kd]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[mat + RcMat.albedo_r]
                invoke fm.f64_mul
                t0 = mem64[stack + frame.outp]
                mem64[t0 + 0] = r0
                a0 = mem64[stack + frame.fr]
                a1 = mem64[stack + frame.spec_dg]
                invoke fm.f64_mul
                t0 = mem64[stack + frame.outp]
                a0 := r0
                a1 = mem64[t0 + 0]
                invoke fm.f64_add
                t0 = mem64[stack + frame.outp]
                mem64[t0 + 0] = r0

                // Channel G
                a0 = mem64[mat + RcMat.albedo_g]
                movi @a1, 0x3FA47AE147AE147B
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[mat + RcMat.metallic]
                invoke fm.f64_mul
                a0 := r0
                movi @a1, 0x3FA47AE147AE147B
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[stack + frame.vdoth]
                invoke rc_fresnel_schlick
                mem64[stack + frame.fr] = r0
                a1 = r0
                movi @a0, RC_F64_ONE
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.kd]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[mat + RcMat.albedo_g]
                invoke fm.f64_mul
                t0 = mem64[stack + frame.outp]
                mem64[t0 + 8] = r0
                a0 = mem64[stack + frame.fr]
                a1 = mem64[stack + frame.spec_dg]
                invoke fm.f64_mul
                t0 = mem64[stack + frame.outp]
                a0 := r0
                a1 = mem64[t0 + 8]
                invoke fm.f64_add
                t0 = mem64[stack + frame.outp]
                mem64[t0 + 8] = r0

                // Channel B
                a0 = mem64[mat + RcMat.albedo_b]
                movi @a1, 0x3FA47AE147AE147B
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[mat + RcMat.metallic]
                invoke fm.f64_mul
                a0 := r0
                movi @a1, 0x3FA47AE147AE147B
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[stack + frame.vdoth]
                invoke rc_fresnel_schlick
                mem64[stack + frame.fr] = r0
                a1 = r0
                movi @a0, RC_F64_ONE
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.kd]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[mat + RcMat.albedo_b]
                invoke fm.f64_mul
                t0 = mem64[stack + frame.outp]
                mem64[t0 + 16] = r0
                a0 = mem64[stack + frame.fr]
                a1 = mem64[stack + frame.spec_dg]
                invoke fm.f64_mul
                t0 = mem64[stack + frame.outp]
                a0 := r0
                a1 = mem64[t0 + 16]
                invoke fm.f64_add
                t0 = mem64[stack + frame.outp]
                mem64[t0 + 16] = r0

                // Return cosine-weighted hemisphere pdf = ndotl / pi
                a0 = mem64[stack + frame.ndotl]
                movi @a1, RC_F64_INV_PI
                invoke fm.f64_mul
            end
        end
        ret
    end

// rc_sample_cosine_hemi(arg0=*Vec3 N, arg1=u1, arg2=u2, arg3=*Vec3 out_dir) -> ret0=pdf_f64
align 4
rc_sample_cosine_hemi:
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
            invoke fm.f64_sqrt
            mem64[stack + frame.rr] = r0

            a0 = u2
            movi @a1, RC_F64_TAU
            invoke fm.f64_mul
            mem64[stack + frame.phi] = r0
            a0 := r0
            invoke fm.f64_cos
            a0 := r0
            a1 = mem64[stack + frame.rr]
            invoke fm.f64_mul
            mem64[stack + frame.lx] = r0

            a0 = mem64[stack + frame.phi]
            invoke fm.f64_sin
            a0 := r0
            a1 = mem64[stack + frame.rr]
            invoke fm.f64_mul
            mem64[stack + frame.ly] = r0

            movi @a0, RC_F64_ONE
            a1 = u1
            invoke fm.f64_sub
            a0 := r0
            a1 = 0
            invoke fm.f64_max
            a0 := r0
            invoke fm.f64_sqrt
            mem64[stack + frame.lz] = r0

            // Build orthonormal basis (tu, tvv, N)
            a0 = mem64[np + 16]
            invoke fm.f64_abs
            a0 := r0
            movi @a1, 0x3FECCCCCC0000000        // 0.9
            invoke fm.f64_cmp_lt
            addr_stack @t0, frame.tu
            if r0 ~= 0 then
                a0 = 0
                mem64[t0 + 0] = a0
                mem64[t0 + 8] = a0
                movi @a0, RC_F64_ONE
                mem64[t0 + 16] = a0
            else
                movi @a0, RC_F64_ONE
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
            invoke fm.f64_mul
            mem64[outp + 0] = r0
            addr_stack @t0, frame.tvv
            a0 = mem64[t0 + 0]
            a1 = mem64[stack + frame.ly]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[outp + 0]
            invoke fm.f64_add
            mem64[outp + 0] = r0
            a0 = mem64[np + 0]
            a1 = mem64[stack + frame.lz]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[outp + 0]
            invoke fm.f64_add
            mem64[outp + 0] = r0

            // Y
            addr_stack @t0, frame.tu
            a0 = mem64[t0 + 8]
            a1 = mem64[stack + frame.lx]
            invoke fm.f64_mul
            mem64[outp + 8] = r0
            addr_stack @t0, frame.tvv
            a0 = mem64[t0 + 8]
            a1 = mem64[stack + frame.ly]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[outp + 8]
            invoke fm.f64_add
            mem64[outp + 8] = r0
            a0 = mem64[np + 8]
            a1 = mem64[stack + frame.lz]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[outp + 8]
            invoke fm.f64_add
            mem64[outp + 8] = r0

            // Z
            addr_stack @t0, frame.tu
            a0 = mem64[t0 + 16]
            a1 = mem64[stack + frame.lx]
            invoke fm.f64_mul
            mem64[outp + 16] = r0
            addr_stack @t0, frame.tvv
            a0 = mem64[t0 + 16]
            a1 = mem64[stack + frame.ly]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[outp + 16]
            invoke fm.f64_add
            mem64[outp + 16] = r0
            a0 = mem64[np + 16]
            a1 = mem64[stack + frame.lz]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[outp + 16]
            invoke fm.f64_add
            mem64[outp + 16] = r0

            a0 = outp
            a1 = outp
            invoke fm.vec3_norm

            // pdf = lz / pi
            a0 = mem64[stack + frame.lz]
            movi @a1, RC_F64_INV_PI
            invoke fm.f64_mul
        end
        ret
    end

// ---- 3. OCIO AgX Filmic Tone Mapper & 33^3 Trilinear 3D LUT Sampler ----

// rc_ocio_agx_channel(arg0=lin_f64) -> ret0=srgb_0_1_f64
// ACES/AgX-style filmic S-curve + sRGB gamma OETF (monotonic, C1, preserves highlights without hard clipping!)
align 4
rc_ocio_agx_channel:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, align 16
            let x @ abi.s0, num @ abi.s1
            // Clamp x >= 0
            a1 = 0
            invoke fm.f64_max
            x = r0
            // Rational filmic curve: y = (x * (2.51*x + 0.03)) / (x * (2.43*x + 0.59) + 0.14)
            a0 = x
            movi @a1, 0x4004147AE147AE14        // 2.51
            invoke fm.f64_mul
            a0 := r0
            movi @a1, 0x3F9EB851EB851EB8        // 0.03
            invoke fm.f64_add
            a0 := r0
            a1 = x
            invoke fm.f64_mul
            num = r0

            a0 = x
            movi @a1, 0x400370A3D70A3D71        // 2.43
            invoke fm.f64_mul
            a0 := r0
            movi @a1, 0x3FE2E147AE147AE1        // 0.59
            invoke fm.f64_add
            a0 := r0
            a1 = x
            invoke fm.f64_mul
            a0 := r0
            movi @a1, 0x3FC1EB851EB851EC        // 0.14
            invoke fm.f64_add
            a1 = r0
            a0 = num
            invoke fm.f64_div
            // Clamp to [0, 1] and apply sRGB transfer (~sqrt for smooth gamma 2.2: exp(log(y)/2.2))
            a0 := r0
            a1 = 0
            invoke fm.f64_max
            a0 := r0
            movi @a1, RC_F64_ONE
            invoke fm.f64_min
            x = r0
            a0 = x
            movi @a1, 0x3F6999999999999A        // 0.0031308
            invoke fm.f64_cmp_le
            if r0 ~= 0 then
                a0 = x
                movi @a1, 0x4029D70A3D70A3D7    // 12.92
                invoke fm.f64_mul
            else
                // 1.055 * exp(log(x) / 2.4) - 0.055
                a0 = x
                invoke fm.f64_log
                a0 := r0
                movi @a1, 0x4003333333333333    // 2.4
                invoke fm.f64_div
                a0 := r0
                invoke fm.f64_exp
                a0 := r0
                movi @a1, 0x3FF0E147AE147AE1    // 1.055
                invoke fm.f64_mul
                a0 := r0
                movi @a1, 0x3FAC28F5C28F5C29    // 0.055
                invoke fm.f64_sub
                a0 := r0
                a1 = 0
                invoke fm.f64_max
                a0 := r0
                movi @a1, RC_F64_ONE
                invoke fm.f64_min
            end
        end
        ret
    end

// rc_ocio_lut33_sample(arg0=*f32 lut_33x33x33x3, arg1=*Vec3 in_rgb, arg2=*Vec3 out_rgb)
// Exact 33^3 trilinear 3D LUT lookup with domain clamping [0, 1]^3.
align 4
rc_ocio_lut33_sample:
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
            invoke fm.f64_max
            a0 := r0
            movi @a1, RC_F64_ONE
            invoke fm.f64_min
            a0 := r0
            movi @a1, 0x4040000000000000
            invoke fm.f64_mul
            mem64[stack + frame.fx] = r0
            a0 := r0
            invoke fm.f64_to_i64_trunc
            if r0 >=u 32 then
                r0 = 31
            end
            mem64[stack + frame.ix] = r0
            a0 := r0
            invoke fm.i64_to_f64
            a1 = r0
            a0 = mem64[stack + frame.fx]
            invoke fm.f64_sub
            mem64[stack + frame.fx] = r0

            a0 = mem64[inp + 8]
            a1 = 0
            invoke fm.f64_max
            a0 := r0
            movi @a1, RC_F64_ONE
            invoke fm.f64_min
            a0 := r0
            movi @a1, 0x4040000000000000
            invoke fm.f64_mul
            mem64[stack + frame.fy] = r0
            a0 := r0
            invoke fm.f64_to_i64_trunc
            if r0 >=u 32 then
                r0 = 31
            end
            mem64[stack + frame.iy] = r0
            a0 := r0
            invoke fm.i64_to_f64
            a1 = r0
            a0 = mem64[stack + frame.fy]
            invoke fm.f64_sub
            mem64[stack + frame.fy] = r0

            a0 = mem64[inp + 16]
            a1 = 0
            invoke fm.f64_max
            a0 := r0
            movi @a1, RC_F64_ONE
            invoke fm.f64_min
            a0 := r0
            movi @a1, 0x4040000000000000
            invoke fm.f64_mul
            mem64[stack + frame.fz] = r0
            a0 := r0
            invoke fm.f64_to_i64_trunc
            if r0 >=u 32 then
                r0 = 31
            end
            mem64[stack + frame.iz] = r0
            a0 := r0
            invoke fm.i64_to_f64
            a1 = r0
            a0 = mem64[stack + frame.fz]
            invoke fm.f64_sub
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
                        movi @a0, RC_F64_ONE
                        a1 = mem64[stack + frame.fx]
                        invoke fm.f64_sub
                        a0 := r0
                    end
                    mem64[stack + frame.w] = a0

                    t0 = corner
                    t0 >>= 1
                    t0 &= 1
                    if t0 ~= 0 then
                        a1 = mem64[stack + frame.fy]
                    else
                        movi @a0, RC_F64_ONE
                        a1 = mem64[stack + frame.fy]
                        invoke fm.f64_sub
                        a1 = r0
                    end
                    a0 = mem64[stack + frame.w]
                    invoke fm.f64_mul
                    mem64[stack + frame.w] = r0

                    t0 = corner
                    t0 >>= 2
                    t0 &= 1
                    if t0 ~= 0 then
                        a1 = mem64[stack + frame.fz]
                    else
                        movi @a0, RC_F64_ONE
                        a1 = mem64[stack + frame.fz]
                        invoke fm.f64_sub
                        a1 = r0
                    end
                    a0 = mem64[stack + frame.w]
                    invoke fm.f64_mul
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
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.w]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.acc]
                    invoke fm.f64_add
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
rc_denoise_atrous:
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
            t0 = mem32[aov + RcAovBuf.width]
            mem64[stack + frame.w] = t0
            t0 = mem32[aov + RcAovBuf.height]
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
                    src_p = mem64[aov + RcAovBuf.beauty]
                    dst_p = mem64[aov + RcAovBuf.tmp_rgb]
                else
                    src_p = mem64[aov + RcAovBuf.tmp_rgb]
                    dst_p = mem64[aov + RcAovBuf.beauty]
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
                        a2 = mem64[aov + RcAovBuf.depth]
                        a0 = mem32[a2 + a1]
                        invoke fm.f32_to_f64_bits
                        mem64[stack + frame.cz] = r0

                        a0 = mem64[stack + frame.c_idx]
                        a1 = 12
                        a0 *= a1
                        k = a0
                        a2 = mem64[aov + RcAovBuf.normal]
                        a0 = mem32[a2 + k]
                        invoke fm.f32_to_f64_bits
                        mem64[stack + frame.cnx] = r0
                        a2 = mem64[aov + RcAovBuf.normal]
                        a0 = k
                        a0 += 4
                        a0 = mem32[a2 + a0]
                        invoke fm.f32_to_f64_bits
                        mem64[stack + frame.cny] = r0
                        a2 = mem64[aov + RcAovBuf.normal]
                        a0 = k
                        a0 += 8
                        a0 = mem32[a2 + a0]
                        invoke fm.f32_to_f64_bits
                        mem64[stack + frame.cnz] = r0

                        a2 = mem64[aov + RcAovBuf.albedo]
                        a0 = mem32[a2 + k]
                        invoke fm.f32_to_f64_bits
                        mem64[stack + frame.car] = r0
                        a2 = mem64[aov + RcAovBuf.albedo]
                        a0 = k
                        a0 += 4
                        a0 = mem32[a2 + a0]
                        invoke fm.f32_to_f64_bits
                        mem64[stack + frame.cag] = r0
                        a2 = mem64[aov + RcAovBuf.albedo]
                        a0 = k
                        a0 += 8
                        a0 = mem32[a2 + a0]
                        invoke fm.f32_to_f64_bits
                        mem64[stack + frame.cab] = r0

                        // Center beauty luminance: clum = 0.2126*R + 0.7152*G + 0.0722*B
                        a0 = mem32[src_p + k]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        movi @a1, 0x3FCB367A0F9096BC    // 0.2126
                        invoke fm.f64_mul
                        mem64[stack + frame.clum] = r0
                        a0 = k
                        a0 += 4
                        a0 = mem32[src_p + a0]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        movi @a1, 0x3FE6E2EB1C432CA5    // 0.7152
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.clum]
                        invoke fm.f64_add
                        mem64[stack + frame.clum] = r0
                        a0 = k
                        a0 += 8
                        a0 = mem32[src_p + a0]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        movi @a1, 0x3FB27BB2FEC56D5D    // 0.0722
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.clum]
                        invoke fm.f64_add
                        mem64[stack + frame.clum] = r0
                        // sig_l = 0.25 * max(clum, 1.0)
                        a0 := r0
                        movi @a1, RC_F64_ONE
                        invoke fm.f64_max
                        a0 := r0
                        movi @a1, 0x3FD0000000000000    // 0.25
                        invoke fm.f64_mul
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
                                                        movi @a0, RC_F64_ONE
                                                    else
                                                        movi @a0, RC_F64_HALF
                                                    end
                                                elseif t1 == 0 then
                                                    movi @a0, RC_F64_HALF
                                                else
                                                    movi @a0, 0x3FD0000000000000 // 0.25
                                                end
                                                mem64[stack + frame.wt] = a0

                                                // Depth stopping weight: if |nz - cz| > 0.15 * max(cz, 1.0) -> reject tap!
                                                a1 = k
                                                a1 <<= 2
                                                a2 = mem64[aov + RcAovBuf.depth]
                                                a0 = mem32[a2 + a1]
                                                invoke fm.f32_to_f64_bits
                                                a0 := r0
                                                a1 = mem64[stack + frame.cz]
                                                invoke fm.f64_sub
                                                a0 := r0
                                                invoke fm.f64_abs
                                                mem64[stack + frame.tmp] = r0
                                                a0 = mem64[stack + frame.cz]
                                                movi @a1, RC_F64_ONE
                                                invoke fm.f64_max
                                                a0 := r0
                                                movi @a1, 0x3FC3333333333333    // 0.15
                                                invoke fm.f64_mul
                                                a1 = r0
                                                a0 = mem64[stack + frame.tmp]
                                                invoke fm.f64_cmp_le
                                                if r0 ~= 0 then
                                                    // Normal stopping weight: dot(nn, cn) > 0.85
                                                    k = mem64[stack + frame.n_idx]
                                                    a1 = 12
                                                    k *= a1
                                                    a2 = mem64[aov + RcAovBuf.normal]
                                                    a0 = mem32[a2 + k]
                                                    invoke fm.f32_to_f64_bits
                                                    a0 := r0
                                                    a1 = mem64[stack + frame.cnx]
                                                    invoke fm.f64_mul
                                                    mem64[stack + frame.tmp] = r0
                                                    a2 = mem64[aov + RcAovBuf.normal]
                                                    a0 = k
                                                    a0 += 4
                                                    a0 = mem32[a2 + a0]
                                                    invoke fm.f32_to_f64_bits
                                                    a0 := r0
                                                    a1 = mem64[stack + frame.cny]
                                                    invoke fm.f64_mul
                                                    a0 := r0
                                                    a1 = mem64[stack + frame.tmp]
                                                    invoke fm.f64_add
                                                    mem64[stack + frame.tmp] = r0
                                                    a2 = mem64[aov + RcAovBuf.normal]
                                                    a0 = k
                                                    a0 += 8
                                                    a0 = mem32[a2 + a0]
                                                    invoke fm.f32_to_f64_bits
                                                    a0 := r0
                                                    a1 = mem64[stack + frame.cnz]
                                                    invoke fm.f64_mul
                                                    a0 := r0
                                                    a1 = mem64[stack + frame.tmp]
                                                    invoke fm.f64_add
                                                    a0 := r0
                                                    movi @a1, 0x3FEB333333333333 // 0.85
                                                    invoke fm.f64_cmp_gt
                                                    if r0 ~= 0 then
                                                        // Albedo stopping: |nar - car| + |nag - cag| + |nab - cab| < 0.25
                                                        a2 = mem64[aov + RcAovBuf.albedo]
                                                        a0 = mem32[a2 + k]
                                                        invoke fm.f32_to_f64_bits
                                                        a0 := r0
                                                        a1 = mem64[stack + frame.car]
                                                        invoke fm.f64_sub
                                                        a0 := r0
                                                        invoke fm.f64_abs
                                                        mem64[stack + frame.tmp] = r0
                                                        a2 = mem64[aov + RcAovBuf.albedo]
                                                        a0 = k
                                                        a0 += 4
                                                        a0 = mem32[a2 + a0]
                                                        invoke fm.f32_to_f64_bits
                                                        a0 := r0
                                                        a1 = mem64[stack + frame.cag]
                                                        invoke fm.f64_sub
                                                        a0 := r0
                                                        invoke fm.f64_abs
                                                        a0 := r0
                                                        a1 = mem64[stack + frame.tmp]
                                                        invoke fm.f64_add
                                                        mem64[stack + frame.tmp] = r0
                                                        a2 = mem64[aov + RcAovBuf.albedo]
                                                        a0 = k
                                                        a0 += 8
                                                        a0 = mem32[a2 + a0]
                                                        invoke fm.f32_to_f64_bits
                                                        a0 := r0
                                                        a1 = mem64[stack + frame.cab]
                                                        invoke fm.f64_sub
                                                        a0 := r0
                                                        invoke fm.f64_abs
                                                        a0 := r0
                                                        a1 = mem64[stack + frame.tmp]
                                                        invoke fm.f64_add
                                                        a0 := r0
                                                        movi @a1, 0x3FD0000000000000 // 0.25
                                                        invoke fm.f64_cmp_lt
                                                        if r0 ~= 0 then
                                                            // Load neighbor beauty RGB and apply smooth luminance edge-stopping weight:
                                                            // w_lum = 1 / (1 + (|nlum - clum| / sig_l)^2)
                                                            a0 = mem32[src_p + k]
                                                            invoke fm.f32_to_f64_bits
                                                            mem64[stack + frame.nr] = r0
                                                            a0 := r0
                                                            movi @a1, 0x3FCB367A0F9096BC    // 0.2126
                                                            invoke fm.f64_mul
                                                            mem64[stack + frame.tmp] = r0

                                                            a0 = k
                                                            a0 += 4
                                                            a0 = mem32[src_p + a0]
                                                            invoke fm.f32_to_f64_bits
                                                            mem64[stack + frame.ng] = r0
                                                            a0 := r0
                                                            movi @a1, 0x3FE6E2EB1C432CA5    // 0.7152
                                                            invoke fm.f64_mul
                                                            a0 := r0
                                                            a1 = mem64[stack + frame.tmp]
                                                            invoke fm.f64_add
                                                            mem64[stack + frame.tmp] = r0

                                                            a0 = k
                                                            a0 += 8
                                                            a0 = mem32[src_p + a0]
                                                            invoke fm.f32_to_f64_bits
                                                            mem64[stack + frame.nb] = r0
                                                            a0 := r0
                                                            movi @a1, 0x3FB27BB2FEC56D5D    // 0.0722
                                                            invoke fm.f64_mul
                                                            a0 := r0
                                                            a1 = mem64[stack + frame.tmp]
                                                            invoke fm.f64_add

                                                            a0 := r0
                                                            a1 = mem64[stack + frame.clum]
                                                            invoke fm.f64_sub
                                                            a0 := r0
                                                            invoke fm.f64_abs
                                                            a0 := r0
                                                            a1 = mem64[stack + frame.sig_l]
                                                            invoke fm.f64_div
                                                            a0 := r0
                                                            a1 = r0
                                                            invoke fm.f64_mul
                                                            a0 := r0
                                                            movi @a1, RC_F64_ONE
                                                            invoke fm.f64_add
                                                            a1 = r0
                                                            a0 = mem64[stack + frame.wt]
                                                            invoke fm.f64_div
                                                            mem64[stack + frame.wt] = r0

                                                            // Accumulate weighted RGB tap!
                                                            a0 = mem64[stack + frame.nr]
                                                            a1 = mem64[stack + frame.wt]
                                                            invoke fm.f64_mul
                                                            a0 := r0
                                                            a1 = mem64[stack + frame.sr]
                                                            invoke fm.f64_add
                                                            mem64[stack + frame.sr] = r0

                                                            a0 = mem64[stack + frame.ng]
                                                            a1 = mem64[stack + frame.wt]
                                                            invoke fm.f64_mul
                                                            a0 := r0
                                                            a1 = mem64[stack + frame.sg]
                                                            invoke fm.f64_add
                                                            mem64[stack + frame.sg] = r0

                                                            a0 = mem64[stack + frame.nb]
                                                            a1 = mem64[stack + frame.wt]
                                                            invoke fm.f64_mul
                                                            a0 := r0
                                                            a1 = mem64[stack + frame.sb]
                                                            invoke fm.f64_add
                                                            mem64[stack + frame.sb] = r0

                                                            a0 = mem64[stack + frame.wsum]
                                                            a1 = mem64[stack + frame.wt]
                                                            invoke fm.f64_add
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
                        movi @a1, RC_F64_EPS
                        invoke fm.f64_max
                        mem64[stack + frame.wsum] = r0

                        a1 = r0
                        a0 = mem64[stack + frame.sr]
                        invoke fm.f64_div
                        a0 := r0
                        invoke fm.f64_to_f32_bits
                        mem32[dst_p + k] = r0:32

                        a0 = mem64[stack + frame.sg]
                        a1 = mem64[stack + frame.wsum]
                        invoke fm.f64_div
                        a0 := r0
                        invoke fm.f64_to_f32_bits
                        t0 = k
                        t0 += 4
                        mem32[dst_p + t0] = r0:32

                        a0 = mem64[stack + frame.sb]
                        a1 = mem64[stack + frame.wsum]
                        invoke fm.f64_div
                        a0 := r0
                        invoke fm.f64_to_f32_bits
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
                a0 = mem64[aov + RcAovBuf.beauty]
                a1 = mem64[aov + RcAovBuf.tmp_rgb]
                invoke mem.copy
            end

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- 5. Shared Silhouette & Crease Contour Detector ----

// rc_detect_contours(arg0=*RcAovBuf, arg1=*u8 out_mask, arg2=depth_thresh_f64, arg3=norm_cos_thresh_f64) -> ret0=edge_count
align 4
rc_detect_contours:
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
            t0 = mem32[aov + RcAovBuf.width]
            mem64[stack + frame.w] = t0
            t0 = mem32[aov + RcAovBuf.height]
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
                            a2 = mem64[aov + RcAovBuf.depth]
                            a0 = mem32[a2 + a1]
                            invoke fm.f32_to_f64_bits
                            mem64[stack + frame.cz] = r0

                            a1 = idx
                            a1 += 1
                            a1 <<= 2
                            a2 = mem64[aov + RcAovBuf.depth]
                            a0 = mem32[a2 + a1]
                            invoke fm.f32_to_f64_bits
                            a0 := r0
                            a1 = mem64[stack + frame.cz]
                            invoke fm.f64_sub
                            a0 := r0
                            invoke fm.f64_abs
                            a0 := r0
                            a1 = mem64[stack + frame.dth]
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                t0 = 1
                                mem64[stack + frame.edge] = t0
                            else
                                a1 = idx
                                a0 = mem64[stack + frame.w]
                                a1 += a0
                                a1 <<= 2
                                a2 = mem64[aov + RcAovBuf.depth]
                                a0 = mem32[a2 + a1]
                                invoke fm.f32_to_f64_bits
                                a0 := r0
                                a1 = mem64[stack + frame.cz]
                                invoke fm.f64_sub
                                a0 := r0
                                invoke fm.f64_abs
                                a0 := r0
                                a1 = mem64[stack + frame.dth]
                                invoke fm.f64_cmp_gt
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
                                a2 = mem64[aov + RcAovBuf.normal]
                                a0 = mem32[a2 + k]
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.cnx] = r0
                                a2 = mem64[aov + RcAovBuf.normal]
                                a0 = k
                                a0 += 4
                                a0 = mem32[a2 + a0]
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.cny] = r0
                                a2 = mem64[aov + RcAovBuf.normal]
                                a0 = k
                                a0 += 8
                                a0 = mem32[a2 + a0]
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.cnz] = r0

                                k += 12
                                a2 = mem64[aov + RcAovBuf.normal]
                                a0 = mem32[a2 + k]
                                invoke fm.f32_to_f64_bits
                                a0 := r0
                                a1 = mem64[stack + frame.cnx]
                                invoke fm.f64_mul
                                mem64[stack + frame.cz] = r0
                                a2 = mem64[aov + RcAovBuf.normal]
                                a0 = k
                                a0 += 4
                                a0 = mem32[a2 + a0]
                                invoke fm.f32_to_f64_bits
                                a0 := r0
                                a1 = mem64[stack + frame.cny]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.cz]
                                invoke fm.f64_add
                                mem64[stack + frame.cz] = r0
                                a2 = mem64[aov + RcAovBuf.normal]
                                a0 = k
                                a0 += 8
                                a0 = mem32[a2 + a0]
                                invoke fm.f32_to_f64_bits
                                a0 := r0
                                a1 = mem64[stack + frame.cnz]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.cz]
                                invoke fm.f64_add
                                a0 := r0
                                a1 = mem64[stack + frame.nth]
                                invoke fm.f64_cmp_lt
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

end
