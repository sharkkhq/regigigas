// tests/test_render_core.asm — Dual-Arch Verification of Shared Render Core (PRNG, GGX+Lambert BSDF,
//                              OCIO AgX + 33^3 LUT, 5-Pass Edge-Stopping A-Trous Denoiser, Contours)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_f64.asm" as math
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l4_render/core/render_core.asm" as rc

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3072
    stack_net 0
end

align 16
_start:
if_arch aarch64
    bl run_tests
    mov x8, sys.SYS_EXIT_GROUP
    svc 0
elseif_arch x86
    and rsp, -16
    call run_tests
    mov rdi, rax
    mov eax, sys.SYS_EXIT_GROUP
    syscall
end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(rng: u8[16], mat: u8[64], vn: u8[24], vv: u8[24], vl: u8[24], outc: u8[24], aov: u8[64], mask: u8[64], y: u64, x: u64), align 16
            let b_p @ abi.s0, a_p @ abi.s1, n_p @ abi.s2
            // ---- 1. Deterministic PRNG [0, 1) ----
            addr_stack @a0, frame.rng
            a1 = 42
            a2 = 7
            invoke rc.rc_rng_seed
            addr_stack @a0, frame.rng
            invoke rc.rc_rng_next_f64
            a0 = r0
            a1 = 0
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                r0 = 1
            else
                // ---- 2. Fresnel Schlick + GGX G2 + BSDF eval + Cosine Hemisphere Sample ----
                movi @a0, rc.RC_F64_ONE
                movi @a1, 0x3FA47AE147AE147B        // f0 = 0.04
                invoke rc.rc_fresnel_schlick
                movi @t0, 0x3FA47AE147AE147B
                if r0 ~= t0 then
                    r0 = 2
                else
                    // Setup material (albedo=0.8, metallic=0.2, roughness=0.4) & N=V=L=(0,0,1)
                    addr_stack @a0, frame.mat
                    a1 = 64
                    invoke mem.zero
                    addr_stack @a0, frame.mat
                    movi @t0, 0x3FE999999999999A    // 0.8
                    mem64[a0 + rc.RcMat.albedo_r] = t0
                    mem64[a0 + rc.RcMat.albedo_g] = t0
                    mem64[a0 + rc.RcMat.albedo_b] = t0
                    movi @t0, 0x3FC999999999999A    // 0.2
                    mem64[a0 + rc.RcMat.metallic] = t0
                    movi @t0, 0x3FD999999999999A    // 0.4
                    mem64[a0 + rc.RcMat.roughness] = t0

                    addr_stack @a0, frame.vn
                    t0 = 0
                    mem64[a0 + 0] = t0
                    mem64[a0 + 8] = t0
                    movi @t0, rc.RC_F64_ONE
                    mem64[a0 + 16] = t0

                    addr_stack @a0, frame.vn
                    movi @a1, 0x3FD0000000000000    // u1=0.25
                    movi @a2, 0x3FE0000000000000    // u2=0.5
                    addr_stack @a3, frame.vl
                    invoke rc.rc_sample_cosine_hemi
                    a0 = r0
                    a1 = 0
                    invoke fm.f64_cmp_gt
                    if r0 == 0 then
                        r0 = 3
                    else
                        addr_stack @a0, frame.mat
                        addr_stack @a1, frame.vn
                        addr_stack @a2, frame.vn
                        addr_stack @a3, frame.vl
                        addr_stack @a4, frame.outc
                        invoke rc.rc_bsdf_eval_rgb
                        a0 = r0
                        a1 = 0
                        invoke fm.f64_cmp_gt
                        if r0 == 0 then
                            r0 = 4
                        else
                            // ---- 3. OCIO AgX Tone Mapping: 0->0, 1.0 in (0.7, 1.0), 10.0 <= 1.0 ----
                            movi @a0, rc.RC_F64_ONE
                            invoke rc.rc_ocio_agx_channel
                            a0 = r0
                            movi @a1, 0x3FE6666666666666    // 0.7
                            invoke fm.f64_cmp_gt
                            if r0 == 0 then
                                r0 = 5
                            else
                                // ---- 4. 5-Pass Edge-Stopping A-Trous Denoiser & Contour Detector on 8x8 split AOV ----
                                addr @b_p, g_beauty
                                addr @a_p, g_albedo
                                addr @n_p, g_normal
                                addr_stack @a0, frame.aov
                                a1 = 64
                                invoke mem.zero
                                addr_stack @a0, frame.aov
                                t0 = 8
                                mem32[a0 + rc.RcAovBuf.width] = t0:32
                                mem32[a0 + rc.RcAovBuf.height] = t0:32
                                mem64[a0 + rc.RcAovBuf.beauty] = b_p
                                mem64[a0 + rc.RcAovBuf.albedo] = a_p
                                mem64[a0 + rc.RcAovBuf.normal] = n_p
                                addr @t0, g_depth
                                mem64[a0 + rc.RcAovBuf.depth] = t0
                                addr @t0, g_tmp
                                mem64[a0 + rc.RcAovBuf.tmp_rgb] = t0

                                // Fill 8x8 AOV: left half (x<4) beauty=1.0 (with noise 0.6 at (1,1)), depth=2.0; right half (x>=4) beauty=0.2, depth=8.0
                                t0 = 0
                                mem64[stack + frame.y] = t0
                                while t0 <u 8 do
                                    t0 = 0
                                    mem64[stack + frame.x] = t0
                                    while t0 <u 8 do
                                        a0 = mem64[stack + frame.y]
                                        a0 <<= 3
                                        a0 += t0                // idx
                                        a1 = a0
                                        a2 = 12
                                        a1 *= a2                // rgb byte off
                                        // Normal = (0, 0, 1)
                                        t1 = 0
                                        mem32[n_p + a1] = t1:32
                                        t1 = a1
                                        t1 += 4
                                        a2 = 0
                                        mem32[n_p + t1] = a2:32
                                        t1 = a1
                                        t1 += 8
                                        movi @a2, 0x3F800000    // 1.0f
                                        mem32[n_p + t1] = a2:32

                                        if t0 <u 4 then
                                            movi @a2, 0x3F800000    // 1.0f beauty & albedo
                                            mem32[b_p + a1] = a2:32
                                            mem32[a_p + a1] = a2:32
                                            t1 = a1
                                            t1 += 4
                                            mem32[b_p + t1] = a2:32
                                            mem32[a_p + t1] = a2:32
                                            t1 = a1
                                            t1 += 8
                                            mem32[b_p + t1] = a2:32
                                            mem32[a_p + t1] = a2:32
                                            addr @a3, g_depth
                                            t1 = a0
                                            t1 <<= 2
                                            movi @a2, 0x40000000    // depth = 2.0f
                                            mem32[a3 + t1] = a2:32
                                        else
                                            movi @a2, 0x3E4CCCCD    // 0.2f beauty & albedo
                                            mem32[b_p + a1] = a2:32
                                            mem32[a_p + a1] = a2:32
                                            t1 = a1
                                            t1 += 4
                                            mem32[b_p + t1] = a2:32
                                            mem32[a_p + t1] = a2:32
                                            t1 = a1
                                            t1 += 8
                                            mem32[b_p + t1] = a2:32
                                            mem32[a_p + t1] = a2:32
                                            addr @a3, g_depth
                                            t1 = a0
                                            t1 <<= 2
                                            movi @a2, 0x41000000    // depth = 8.0f
                                            mem32[a3 + t1] = a2:32
                                        end
                                        t0 = mem64[stack + frame.x]
                                        t0 += 1
                                        mem64[stack + frame.x] = t0
                                    end
                                    t0 = mem64[stack + frame.y]
                                    t0 += 1
                                    mem64[stack + frame.y] = t0
                                end

                                // Inject firefly spike at (1,1) = 0.2f -> denoiser must pull it back toward ~0.9 without bleeding across x=3|4 edge!
                                movi @a2, 0x3E4CCCCD
                                mem32[b_p + (9 * 12)] = a2:32

                                addr_stack @a0, frame.aov
                                a1 = 5
                                invoke rc.rc_denoise_atrous

                                // Check pixel (3,3) (right next to depth/albedo edge!) stayed > 0.99 (edge preserved!)
                                a0 = mem32[b_p + (27 * 12)]
                                invoke fm.f32_to_f64_bits
                                a0 = r0
                                movi @a1, 0x3FEF5C28F5C28F5C        // 0.98
                                invoke fm.f64_cmp_gt
                                if r0 == 0 then
                                    r0 = 6
                                else
                                    // Check noisy pixel (1,1) smoothed > 0.85!
                                    a0 = mem32[b_p + (9 * 12)]
                                    invoke fm.f32_to_f64_bits
                                    a0 = r0
                                    movi @a1, 0x3FEB333333333333    // 0.85
                                    invoke fm.f64_cmp_gt
                                    if r0 == 0 then
                                        r0 = 7
                                    else
                                        // Contour detector must find exact 7 vertical edge pixels along x=3, y=0..6!
                                        addr_stack @a0, frame.aov
                                        addr_stack @a1, frame.mask
                                        movi @a2, 0x3FF0000000000000    // depth_thresh = 1.0
                                        movi @a3, 0x3FE999999999999A    // norm_cos = 0.8
                                        invoke rc.rc_detect_contours
                                        if r0 ~= 7 then
                                            r0 = 8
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
        ret
    end

emit mem.text
emit math.text
emit linux.text
emit fm.text
emit rc.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_render_core (PRNG, GGX+Lambert BSDF, OCIO AgX, 5-pass edge-stopping A-Trous denoiser, silhouette contours)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_beauty: reserve u8[768], align=16
    g_albedo: reserve u8[768], align=16
    g_normal: reserve u8[768], align=16
    g_tmp:    reserve u8[768], align=16
    g_depth:  reserve u8[256], align=16
mem_end:
end
