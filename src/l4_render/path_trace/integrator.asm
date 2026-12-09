// src/l4_render/path_trace/integrator.asm — Layer 4: Certified f64 Mixed-Scene CPU Path Tracer
//                                           (Tri + SDF + Voxel + NEE Soft Shadows + Exit-Bounded Woodcock Scattering +
//                                            AOVs + 5-Pass A-Trous Denoiser + OCIO AgX PNG)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l4_render/core/render_core.asm,
//               src/l4_render/path_trace/scene_bvh.asm, std/{abi/linux,mem,os/linux,gfx/png}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l4_render/core/render_core.asm" as rc
import "l4_render/path_trace/scene_bvh.asm" as bvh
import "l4_render/compositor/compositor.asm" as comp
import "l3_domain/sequencer/sequencer.asm" as seq
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/gfx/png.asm" as png

// ---- Path Tracer Config (160 B, caller-owned) ----
struct PtConfig, layout=c
    width:          u32                 // +0
    height:         u32                 // +4
    spp:            u32                 // +8   samples per pixel (e.g. 4..32)
    max_bounces:    u32                 // +12  2 = Fast GI, 4+ = full Path Trace
    denoise_passes: u32                 // +16  0..5 (A-Trous passes)
    mat_count:      u32                 // +20
    mats_ptr:       u64                 // +24  *rc.RcMat[mat_count]
    seed:           u64                 // +32
    cam_pos:        u64[3]              // +40..63   f64[3]
    cam_target:     u64[3]              // +64..87   f64[3]
    cam_tan_half:   u64                 // +88       tan(fov/2) f64 (e.g. 0.45)
    light_pos:      u64[3]              // +96..119  f64[3] key area light center
    light_rgb:      u64[3]              // +120..143 f64[3] light radiance
    light_radius:   u64                 // +144      f64 soft shadow disk radius
    comp_flags:     u64                 // +152..159 bit0: M8 Compositor + Sequencer pipeline
end
assert PtConfig.SIZE == 160

// ---- Persistent Progressive Accumulation Buffer (80 B, caller-owned) ----
struct PtAccum, layout=c
    width:        u32                   // +0
    height:       u32                   // +4
    sample_count: u32                   // +8
    _pad0:        u32                   // +12
    beauty_ptr:   u64                   // +16  *f32[w*h*3] HDR running-average beauty
    albedo_ptr:   u64                   // +24  *f32[w*h*3]
    normal_ptr:   u64                   // +32  *f32[w*h*3]
    depth_ptr:    u64                   // +40  *f32[w*h]
    rgba_ptr:     u64                   // +48  *u8[w*h*4]  tonemapped RGBA8 preview
    tmp_ptr:      u64                   // +56  *f32[w*h*3] denoiser / scratch
    buf_base:     u64                   // +64  single mmap_anon base
    buf_sz:       u64                   // +72  mmap size
end
assert PtAccum.SIZE == 80

// ---- Contracts ----

// pt_accum_init(arg0=*PtAccum, arg1=width, arg2=height) -> ret0=REGI_OK|err
contract pt_accum_init
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

// pt_accum_reset(arg0=*PtAccum)
contract pt_accum_reset
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

// pt_accum_destroy(arg0=*PtAccum)
contract pt_accum_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

// pt_trace_tile_pass(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*PtAccum, arg3=sample_idx, arg4=x0|(y0<<32), arg5=x1|(y1<<32))
contract pt_trace_tile_pass
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 7680
    stack_net 0
end

// pt_render_png(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*u8 out_png, arg3=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
contract pt_render_png
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 9216
    stack_net 0
end

// pt_render_meshes_png(arg0=**EditMesh meshes, arg1=mcnt, arg2=fast_gi, arg3=*u8 out_png, arg4=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
contract pt_render_meshes_png
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 10240
    stack_net 0
end

// _pt_trace_sample(arg0=*PtScene, arg1=*PtConfig, arg2=*PtRay, arg3=*RcRng, arg4=*Vec3 out_rgb, arg5=*u64 out_aov_pack)
contract _pt_trace_sample
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 6656
    stack_net 0
end

region text

// ---- Single Path Sample (Multi-Bounce + NEE Soft Shadows + Exit-Bounded Woodcock Scattering) ----
// out_aov_pack (64 B): [0..23]=albedo(f64x3), [24..47]=normal(f64x3), [48..55]=depth(f64)
align 4
_pt_trace_sample:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ray: u8[48], sray: u8[48], hit: u8[96], shit: u8[96], rad: u8[24], thru: u8[24], v_view: u8[24], v_l: u8[24], brdf: u8[24], n_dir: u8[24], outp: u64, aovp: u64, bounce: u64, max_b: u64, ldist: u64, atten: u64, pdf: u64, inst_p: u64, t_exit: u64, s_ff: u64, ndotl: u64), align 16
            let sc @ abi.s0, cfg @ abi.s1, rng @ abi.s2, mat @ abi.s3
            sc = a0
            cfg = a1
            rng = a3
            mem64[stack + frame.outp] = a4
            mem64[stack + frame.aovp] = a5

            // Copy initial ray onto local stack
            addr_stack @a0, frame.ray
            a1 = a2
            a2 = bvh.PtRay.SIZE
            invoke mem.copy

            // rad = (0,0,0), thru = (1,1,1)
            addr_stack @a0, frame.rad
            a1 = 24
            invoke mem.zero
            addr_stack @a0, frame.thru
            movi @t0, rc.RC_F64_ONE
            mem64[a0 + 0] = t0
            mem64[a0 + 8] = t0
            mem64[a0 + 16] = t0

            // Default primary AOVs (miss = sky albedo, normal=(0,0,1), depth=100.0)
            a0 = mem64[stack + frame.aovp]
            if a0 ~= 0 then
                t0 = 0
                mem64[a0 + 0] = t0
                mem64[a0 + 8] = t0
                mem64[a0 + 16] = t0
                mem64[a0 + 24] = t0
                mem64[a0 + 32] = t0
                movi @t0, rc.RC_F64_ONE
                mem64[a0 + 40] = t0
                movi @t0, 0x4059000000000000        // depth = 100.0
                mem64[a0 + 48] = t0
            end

            t0 = mem32[cfg + PtConfig.max_bounces]
            if t0 == 0 then
                t0 = 2
            end
            mem64[stack + frame.max_b] = t0

            t0 = 0
            mem64[stack + frame.bounce] = t0
            t1 = mem64[stack + frame.max_b]
            while t0 <u t1 do
                a0 = sc
                addr_stack @a1, frame.ray
                movi @a2, 0x3F1A36E2EB1C432D        // t_min = 1e-4
                movi @a3, 0x4059000000000000        // t_max = 100.0
                addr_stack @a4, frame.hit
                invoke bvh.pt_trace_closest

                if r0 == 0 then
                    // ---- Environment Sky Gradient: horizon warm-gray (0.28,0.32,0.38) -> zenith (0.14,0.22,0.36) ----
                    addr_stack @a0, frame.ray
                    a0 = mem64[a0 + bvh.PtRay.dz]
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_add
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_max
                    a0 := r0
                    movi @a1, rc.RC_F64_ONE
                    invoke fm.f64_min
                    mem64[stack + frame.atten] = r0     // t_sky in [0, 1]

                    // sky_r = 0.28 + 0.14 * t_sky, sky_g = 0.30 + 0.20 * t_sky, sky_b = 0.35 + 0.28 * t_sky
                    a0 := r0
                    movi @a1, 0x3FC1EB851EB851EC        // 0.14
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, 0x3FD1EB851EB851EC        // 0.28
                    invoke fm.f64_add
                    addr_stack @t0, frame.thru
                    a0 := r0
                    a1 = mem64[t0 + 0]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.rad
                    a0 := r0
                    a1 = mem64[t0 + 0]
                    invoke fm.f64_add
                    addr_stack @t0, frame.rad
                    mem64[t0 + 0] = r0

                    a0 = mem64[stack + frame.atten]
                    movi @a1, 0x3FC999999999999A        // 0.20
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, 0x3FD3333333333333        // 0.30
                    invoke fm.f64_add
                    addr_stack @t0, frame.thru
                    a0 := r0
                    a1 = mem64[t0 + 8]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.rad
                    a0 := r0
                    a1 = mem64[t0 + 8]
                    invoke fm.f64_add
                    addr_stack @t0, frame.rad
                    mem64[t0 + 8] = r0

                    a0 = mem64[stack + frame.atten]
                    movi @a1, 0x3FD1EB851EB851EC        // 0.28
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, 0x3FD6666666666666        // 0.35
                    invoke fm.f64_add
                    addr_stack @t0, frame.thru
                    a0 := r0
                    a1 = mem64[t0 + 16]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.rad
                    a0 := r0
                    a1 = mem64[t0 + 16]
                    invoke fm.f64_add
                    addr_stack @t0, frame.rad
                    mem64[t0 + 16] = r0
                    break
                end

                // Look up hit material (clamp mat_id < mat_count)
                addr_stack @a0, frame.hit
                t0 = mem32[a0 + bvh.PtHit.mat_id]
                t1 = mem32[cfg + PtConfig.mat_count]
                if t0 >=u t1 then
                    t0 = 0
                end
                t0 <<= 6                                // * 64 B (RcMat.SIZE)
                mat = mem64[cfg + PtConfig.mats_ptr]
                mat += t0

                // Flip normal to face incoming ray if dot(N, D) > 0
                addr_stack @a0, frame.hit
                a0 += bvh.PtHit.nx
                addr_stack @a1, frame.ray
                a1 += bvh.PtRay.dx
                invoke fm.vec3_dot
                a0 := r0
                a1 = 0
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    addr_stack @t0, frame.hit
                    a0 = mem64[t0 + bvh.PtHit.nx]
                    invoke fm.f64_neg
                    addr_stack @t0, frame.hit
                    mem64[t0 + bvh.PtHit.nx] = r0
                    a0 = mem64[t0 + bvh.PtHit.ny]
                    invoke fm.f64_neg
                    addr_stack @t0, frame.hit
                    mem64[t0 + bvh.PtHit.ny] = r0
                    a0 = mem64[t0 + bvh.PtHit.nz]
                    invoke fm.f64_neg
                    addr_stack @t0, frame.hit
                    mem64[t0 + bvh.PtHit.nz] = r0
                end

                // Record primary-hit AOVs on bounce == 0!
                t0 = mem64[stack + frame.bounce]
                if t0 == 0 then
                    a0 = mem64[stack + frame.aovp]
                    if a0 ~= 0 then
                        t1 = mem64[mat + rc.RcMat.albedo_r]
                        mem64[a0 + 0] = t1
                        t1 = mem64[mat + rc.RcMat.albedo_g]
                        mem64[a0 + 8] = t1
                        t1 = mem64[mat + rc.RcMat.albedo_b]
                        mem64[a0 + 16] = t1
                        addr_stack @a1, frame.hit
                        t1 = mem64[a1 + bvh.PtHit.nx]
                        mem64[a0 + 24] = t1
                        t1 = mem64[a1 + bvh.PtHit.ny]
                        mem64[a0 + 32] = t1
                        t1 = mem64[a1 + bvh.PtHit.nz]
                        mem64[a0 + 40] = t1
                        t1 = mem64[a1 + bvh.PtHit.t]
                        mem64[a0 + 48] = t1
                    end
                end

                // Add self-emission if mat.emission > 0
                a0 = mem64[mat + rc.RcMat.emission]
                a1 = 0
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = mem64[mat + rc.RcMat.emission]
                    a1 = mem64[mat + rc.RcMat.albedo_r]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.thru
                    a0 := r0
                    a1 = mem64[t0 + 0]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.rad
                    a0 := r0
                    a1 = mem64[t0 + 0]
                    invoke fm.f64_add
                    addr_stack @t0, frame.rad
                    mem64[t0 + 0] = r0

                    a0 = mem64[mat + rc.RcMat.emission]
                    a1 = mem64[mat + rc.RcMat.albedo_g]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.thru
                    a0 := r0
                    a1 = mem64[t0 + 8]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.rad
                    a0 := r0
                    a1 = mem64[t0 + 8]
                    invoke fm.f64_add
                    addr_stack @t0, frame.rad
                    mem64[t0 + 8] = r0

                    a0 = mem64[mat + rc.RcMat.emission]
                    a1 = mem64[mat + rc.RcMat.albedo_b]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.thru
                    a0 := r0
                    a1 = mem64[t0 + 16]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.rad
                    a0 := r0
                    a1 = mem64[t0 + 16]
                    invoke fm.f64_add
                    addr_stack @t0, frame.rad
                    mem64[t0 + 16] = r0
                    break
                end

                // ---- Check Exit-Bounded Woodcock Scattering inside Negative-SDF Medium (SDF-23!) ----
                addr_stack @a0, frame.hit
                t0 = mem32[a0 + bvh.PtHit.inst_idx]
                t0 <<= 6
                t0 += sc
                t0 += bvh.PtScene.insts
                mem64[stack + frame.inst_p] = t0
                t1 = mem32[t0 + bvh.RayInstance.flags]
                t1 &= 1
                if t1 ~= 0 then
                    // Ray entered scattering SDF! Step slightly inside along ray.D & trace certified exact first exit t_exit!
                    addr_stack @a0, frame.hit
                    a0 = mem64[a0 + bvh.PtHit.px]
                    addr_stack @a1, frame.ray
                    a1 = mem64[a1 + bvh.PtRay.dx]
                    mem64[stack + frame.atten] = a0
                    a0 = a1
                    movi @a1, 0x3F60624DD2F1A9FC        // 0.002 step into medium
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.atten]
                    invoke fm.f64_add
                    addr_stack @t0, frame.sray
                    mem64[t0 + bvh.PtRay.ox] = r0

                    addr_stack @a0, frame.hit
                    a0 = mem64[a0 + bvh.PtHit.py]
                    addr_stack @a1, frame.ray
                    a1 = mem64[a1 + bvh.PtRay.dy]
                    mem64[stack + frame.atten] = a0
                    a0 = a1
                    movi @a1, 0x3F60624DD2F1A9FC
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.atten]
                    invoke fm.f64_add
                    addr_stack @t0, frame.sray
                    mem64[t0 + bvh.PtRay.oy] = r0

                    addr_stack @a0, frame.hit
                    a0 = mem64[a0 + bvh.PtHit.pz]
                    addr_stack @a1, frame.ray
                    a1 = mem64[a1 + bvh.PtRay.dz]
                    mem64[stack + frame.atten] = a0
                    a0 = a1
                    movi @a1, 0x3F60624DD2F1A9FC
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.atten]
                    invoke fm.f64_add
                    addr_stack @t0, frame.sray
                    mem64[t0 + bvh.PtRay.oz] = r0

                    addr_stack @a0, frame.ray
                    addr_stack @a1, frame.sray
                    t0 = mem64[a0 + bvh.PtRay.dx]
                    mem64[a1 + bvh.PtRay.dx] = t0
                    t0 = mem64[a0 + bvh.PtRay.dy]
                    mem64[a1 + bvh.PtRay.dy] = t0
                    t0 = mem64[a0 + bvh.PtRay.dz]
                    mem64[a1 + bvh.PtRay.dz] = t0

                    addr_stack @a0, frame.sray
                    a1 = mem64[stack + frame.inst_p]
                    movi @a2, 0x4034000000000000        // max 20.0
                    invoke bvh.pt_sdf_trace_exit
                    mem64[stack + frame.t_exit] = r0

                    // Sample free-flight s = -log(max(1 - u, 1e-6)) / sigma_t
                    a0 = rng
                    invoke rc.rc_rng_next_f64
                    a1 = r0
                    movi @a0, rc.RC_F64_ONE
                    invoke fm.f64_sub
                    a0 := r0
                    movi @a1, 0x3EB0C6F7A0B5ED8D        // 1e-6
                    invoke fm.f64_max
                    a0 := r0
                    invoke fm.f64_log
                    a0 := r0
                    invoke fm.f64_neg
                    mem64[stack + frame.s_ff] = r0

                    a0 = mem64[stack + frame.inst_p]
                    a0 = mem32[a0 + bvh.RayInstance.sigma_t]
                    invoke fm.f32_to_f64_bits
                    a1 = r0
                    a0 = mem64[stack + frame.s_ff]
                    invoke fm.f64_div
                    mem64[stack + frame.s_ff] = r0

                    // If s_ff < t_exit -> scatter inside medium! Else transmit straight out at t_exit + 0.002!
                    a0 := r0
                    a1 = mem64[stack + frame.t_exit]
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        // In-medium isotropic scatter at sray.O + s_ff * sray.D!
                        addr_stack @a0, frame.sray
                        a0 = mem64[a0 + bvh.PtRay.dx]
                        a1 = mem64[stack + frame.s_ff]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.sray
                        a0 := r0
                        a1 = mem64[t0 + bvh.PtRay.ox]
                        invoke fm.f64_add
                        addr_stack @t0, frame.ray
                        mem64[t0 + bvh.PtRay.ox] = r0

                        addr_stack @a0, frame.sray
                        a0 = mem64[a0 + bvh.PtRay.dy]
                        a1 = mem64[stack + frame.s_ff]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.sray
                        a0 := r0
                        a1 = mem64[t0 + bvh.PtRay.oy]
                        invoke fm.f64_add
                        addr_stack @t0, frame.ray
                        mem64[t0 + bvh.PtRay.oy] = r0

                        addr_stack @a0, frame.sray
                        a0 = mem64[a0 + bvh.PtRay.dz]
                        a1 = mem64[stack + frame.s_ff]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.sray
                        a0 := r0
                        a1 = mem64[t0 + bvh.PtRay.oz]
                        invoke fm.f64_add
                        addr_stack @t0, frame.ray
                        mem64[t0 + bvh.PtRay.oz] = r0

                        // Tint throughput by medium albedo & scatter toward light/hemisphere
                        addr_stack @t0, frame.thru
                        a0 = mem64[t0 + 0]
                        a1 = mem64[mat + rc.RcMat.albedo_r]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.thru
                        mem64[t0 + 0] = r0
                        a0 = mem64[t0 + 8]
                        a1 = mem64[mat + rc.RcMat.albedo_g]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.thru
                        mem64[t0 + 8] = r0
                        a0 = mem64[t0 + 16]
                        a1 = mem64[mat + rc.RcMat.albedo_b]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.thru
                        mem64[t0 + 16] = r0

                        // Isotropic random sphere scatter: cz = 1 - 2*u1, sz = sqrt(max(0, 1 - cz^2)), phi = 2*pi*u2
                        a0 = rng
                        invoke rc.rc_rng_next_f64
                        a0 := r0
                        movi @a1, rc.RC_F64_TWO
                        invoke fm.f64_mul
                        a1 = r0
                        movi @a0, rc.RC_F64_ONE
                        invoke fm.f64_sub
                        mem64[stack + frame.ndotl] = r0     // cz
                        addr_stack @t0, frame.ray
                        mem64[t0 + bvh.PtRay.dz] = r0

                        a0 := r0
                        a1 = r0
                        invoke fm.f64_mul
                        a1 = r0
                        movi @a0, rc.RC_F64_ONE
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = 0
                        invoke fm.f64_max
                        a0 := r0
                        invoke fm.f64_sqrt
                        mem64[stack + frame.atten] = r0     // sz

                        a0 = rng
                        invoke rc.rc_rng_next_f64
                        a0 := r0
                        movi @a1, rc.RC_F64_TAU
                        invoke fm.f64_mul
                        mem64[stack + frame.pdf] = r0       // phi

                        a0 := r0
                        invoke fm.f64_cos
                        a0 := r0
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.ray
                        mem64[t0 + bvh.PtRay.dx] = r0

                        a0 = mem64[stack + frame.pdf]
                        invoke fm.f64_sin
                        a0 := r0
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.ray
                        mem64[t0 + bvh.PtRay.dy] = r0
                    else
                        // Apply Beer-Lambert transmittance T = exp(-sigma_t * t_exit) to throughput!
                        a0 = mem64[stack + frame.inst_p]
                        a0 = mem32[a0 + bvh.RayInstance.sigma_t]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        a1 = mem64[stack + frame.t_exit]
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_neg
                        a0 := r0
                        invoke fm.f64_exp
                        mem64[stack + frame.atten] = r0

                        addr_stack @t0, frame.thru
                        a0 = mem64[t0 + 0]
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.thru
                        mem64[t0 + 0] = r0
                        a0 = mem64[t0 + 8]
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.thru
                        mem64[t0 + 8] = r0
                        a0 = mem64[t0 + 16]
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.thru
                        mem64[t0 + 16] = r0

                        // Exit cleanly at sray.O + (t_exit + 0.002) * sray.D!
                        a0 = mem64[stack + frame.t_exit]
                        movi @a1, 0x3F60624DD2F1A9FC
                        invoke fm.f64_add
                        mem64[stack + frame.t_exit] = r0

                        addr_stack @a0, frame.sray
                        a0 = mem64[a0 + bvh.PtRay.dx]
                        a1 = mem64[stack + frame.t_exit]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.sray
                        a0 := r0
                        a1 = mem64[t0 + bvh.PtRay.ox]
                        invoke fm.f64_add
                        addr_stack @t0, frame.ray
                        mem64[t0 + bvh.PtRay.ox] = r0

                        addr_stack @a0, frame.sray
                        a0 = mem64[a0 + bvh.PtRay.dy]
                        a1 = mem64[stack + frame.t_exit]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.sray
                        a0 := r0
                        a1 = mem64[t0 + bvh.PtRay.oy]
                        invoke fm.f64_add
                        addr_stack @t0, frame.ray
                        mem64[t0 + bvh.PtRay.oy] = r0

                        addr_stack @a0, frame.sray
                        a0 = mem64[a0 + bvh.PtRay.dz]
                        a1 = mem64[stack + frame.t_exit]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.sray
                        a0 := r0
                        a1 = mem64[t0 + bvh.PtRay.oz]
                        invoke fm.f64_add
                        addr_stack @t0, frame.ray
                        mem64[t0 + bvh.PtRay.oz] = r0
                    end
                    t0 = mem64[stack + frame.bounce]
                    t0 += 1
                    mem64[stack + frame.bounce] = t0
                    t1 = mem64[stack + frame.max_b]
                    // Continue to next bounce
                else
                    // ---- Standard Opaque Surface: NEE Soft Shadow + GGX/Lambert BSDF + Indirect Bounce ----
                    // View vector V = -ray.D
                    addr_stack @a0, frame.ray
                    a0 = mem64[a0 + bvh.PtRay.dx]
                    invoke fm.f64_neg
                    addr_stack @t0, frame.v_view
                    mem64[t0 + 0] = r0
                    addr_stack @a0, frame.ray
                    a0 = mem64[a0 + bvh.PtRay.dy]
                    invoke fm.f64_neg
                    addr_stack @t0, frame.v_view
                    mem64[t0 + 8] = r0
                    addr_stack @a0, frame.ray
                    a0 = mem64[a0 + bvh.PtRay.dz]
                    invoke fm.f64_neg
                    addr_stack @t0, frame.v_view
                    mem64[t0 + 16] = r0

                    // 1. NEE: jittered point on soft key light -> L = normalize(light_pt - hit.P)
                    a0 = rng
                    invoke rc.rc_rng_next_f64
                    a0 := r0
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[cfg + PtConfig.light_radius]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[cfg + PtConfig.light_pos + 0]
                    invoke fm.f64_add
                    addr_stack @t0, frame.hit
                    a1 = mem64[t0 + bvh.PtHit.px]
                    a0 := r0
                    invoke fm.f64_sub
                    addr_stack @t0, frame.v_l
                    mem64[t0 + 0] = r0

                    a0 = rng
                    invoke rc.rc_rng_next_f64
                    a0 := r0
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[cfg + PtConfig.light_radius]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[cfg + PtConfig.light_pos + 8]
                    invoke fm.f64_add
                    addr_stack @t0, frame.hit
                    a1 = mem64[t0 + bvh.PtHit.py]
                    a0 := r0
                    invoke fm.f64_sub
                    addr_stack @t0, frame.v_l
                    mem64[t0 + 8] = r0

                    a0 = mem64[cfg + PtConfig.light_pos + 16]
                    addr_stack @t0, frame.hit
                    a1 = mem64[t0 + bvh.PtHit.pz]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.v_l
                    mem64[t0 + 16] = r0

                    addr_stack @a0, frame.v_l
                    addr_stack @a1, frame.v_l
                    invoke fm.vec3_norm
                    mem64[stack + frame.ldist] = r0

                    addr_stack @a0, frame.hit
                    a0 += bvh.PtHit.nx
                    addr_stack @a1, frame.v_l
                    invoke fm.vec3_dot
                    mem64[stack + frame.ndotl] = r0
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        // Cast shadow ray from P + 1e-3*N toward light_pt
                        addr_stack @t0, frame.hit
                        a0 = mem64[t0 + bvh.PtHit.nx]
                        movi @a1, 0x3F50624DD2F1A9FC        // 1e-3
                        invoke fm.f64_mul
                        addr_stack @t0, frame.hit
                        a0 := r0
                        a1 = mem64[t0 + bvh.PtHit.px]
                        invoke fm.f64_add
                        addr_stack @t0, frame.sray
                        mem64[t0 + bvh.PtRay.ox] = r0

                        addr_stack @t0, frame.hit
                        a0 = mem64[t0 + bvh.PtHit.ny]
                        movi @a1, 0x3F50624DD2F1A9FC
                        invoke fm.f64_mul
                        addr_stack @t0, frame.hit
                        a0 := r0
                        a1 = mem64[t0 + bvh.PtHit.py]
                        invoke fm.f64_add
                        addr_stack @t0, frame.sray
                        mem64[t0 + bvh.PtRay.oy] = r0

                        addr_stack @t0, frame.hit
                        a0 = mem64[t0 + bvh.PtHit.nz]
                        movi @a1, 0x3F50624DD2F1A9FC
                        invoke fm.f64_mul
                        addr_stack @t0, frame.hit
                        a0 := r0
                        a1 = mem64[t0 + bvh.PtHit.pz]
                        invoke fm.f64_add
                        addr_stack @t0, frame.sray
                        mem64[t0 + bvh.PtRay.oz] = r0

                        addr_stack @a0, frame.v_l
                        addr_stack @a1, frame.sray
                        t0 = mem64[a0 + 0]
                        mem64[a1 + bvh.PtRay.dx] = t0
                        t0 = mem64[a0 + 8]
                        mem64[a1 + bvh.PtRay.dy] = t0
                        t0 = mem64[a0 + 16]
                        mem64[a1 + bvh.PtRay.dz] = t0

                        a0 = mem64[stack + frame.ldist]
                        movi @a1, 0x3F60624DD2F1A9FC
                        invoke fm.f64_sub
                        a3 = r0
                        a0 = sc
                        addr_stack @a1, frame.sray
                        movi @a2, 0x3F1A36E2EB1C432D
                        addr_stack @a4, frame.shit
                        invoke bvh.pt_trace_closest
                        if r0 == 0 then
                            // Unoccluded direct light! Evaluate GGX+Lambert BRDF * light_rgb * ndotl / (1 + 0.04*d^2)
                            a0 = mat
                            addr_stack @a1, frame.hit
                            a1 += bvh.PtHit.nx
                            addr_stack @a2, frame.v_view
                            addr_stack @a3, frame.v_l
                            addr_stack @a4, frame.brdf
                            invoke rc.rc_bsdf_eval_rgb

                            a0 = mem64[stack + frame.ldist]
                            a1 = a0
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x3FA47AE147AE147B    // 0.04 falloff
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, rc.RC_F64_ONE
                            invoke fm.f64_add
                            a1 = r0
                            a0 = mem64[stack + frame.ndotl]
                            invoke fm.f64_div
                            mem64[stack + frame.atten] = r0

                            // rad += thru * brdf * light_rgb * atten
                            // R
                            addr_stack @t0, frame.brdf
                            a0 = mem64[t0 + 0]
                            a1 = mem64[cfg + PtConfig.light_rgb + 0]
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.atten]
                            invoke fm.f64_mul
                            addr_stack @t0, frame.thru
                            a0 := r0
                            a1 = mem64[t0 + 0]
                            invoke fm.f64_mul
                            addr_stack @t0, frame.rad
                            a0 := r0
                            a1 = mem64[t0 + 0]
                            invoke fm.f64_add
                            addr_stack @t0, frame.rad
                            mem64[t0 + 0] = r0
                            // G
                            addr_stack @t0, frame.brdf
                            a0 = mem64[t0 + 8]
                            a1 = mem64[cfg + PtConfig.light_rgb + 8]
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.atten]
                            invoke fm.f64_mul
                            addr_stack @t0, frame.thru
                            a0 := r0
                            a1 = mem64[t0 + 8]
                            invoke fm.f64_mul
                            addr_stack @t0, frame.rad
                            a0 := r0
                            a1 = mem64[t0 + 8]
                            invoke fm.f64_add
                            addr_stack @t0, frame.rad
                            mem64[t0 + 8] = r0
                            // B
                            addr_stack @t0, frame.brdf
                            a0 = mem64[t0 + 16]
                            a1 = mem64[cfg + PtConfig.light_rgb + 16]
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.atten]
                            invoke fm.f64_mul
                            addr_stack @t0, frame.thru
                            a0 := r0
                            a1 = mem64[t0 + 16]
                            invoke fm.f64_mul
                            addr_stack @t0, frame.rad
                            a0 := r0
                            a1 = mem64[t0 + 16]
                            invoke fm.f64_add
                            addr_stack @t0, frame.rad
                            mem64[t0 + 16] = r0
                        end
                    end

                    // 2. Indirect Bounce: metallic mirror reflection or cosine-weighted diffuse bounce!
                    a0 = mem64[mat + rc.RcMat.metallic]
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        // Perfect/glossy specular reflection: R = D - 2*dot(D, N)*N
                        addr_stack @a0, frame.ray
                        a0 += bvh.PtRay.dx
                        addr_stack @a1, frame.hit
                        a1 += bvh.PtHit.nx
                        invoke fm.vec3_dot
                        a0 := r0
                        movi @a1, rc.RC_F64_TWO
                        invoke fm.f64_mul
                        mem64[stack + frame.atten] = r0

                        addr_stack @t0, frame.hit
                        a0 = mem64[t0 + bvh.PtHit.nx]
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_mul
                        a1 = r0
                        addr_stack @t0, frame.ray
                        a0 = mem64[t0 + bvh.PtRay.dx]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.n_dir
                        mem64[t0 + 0] = r0

                        addr_stack @t0, frame.hit
                        a0 = mem64[t0 + bvh.PtHit.ny]
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_mul
                        a1 = r0
                        addr_stack @t0, frame.ray
                        a0 = mem64[t0 + bvh.PtRay.dy]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.n_dir
                        mem64[t0 + 8] = r0

                        addr_stack @t0, frame.hit
                        a0 = mem64[t0 + bvh.PtHit.nz]
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_mul
                        a1 = r0
                        addr_stack @t0, frame.ray
                        a0 = mem64[t0 + bvh.PtRay.dz]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.n_dir
                        mem64[t0 + 16] = r0

                        addr_stack @a0, frame.n_dir
                        addr_stack @a1, frame.n_dir
                        invoke fm.vec3_norm

                        // Perturb mirror reflection by roughness^2 (glossy GGX-like lobe blend toward cosine hemisphere!)
                        a0 = mem64[mat + rc.RcMat.roughness]
                        a1 = a0
                        invoke fm.f64_mul
                        mem64[stack + frame.pdf] = r0           // alpha = rough * rough
                        a0 := r0
                        movi @a1, 0x3F60624DD2F1A9FC            // 0.002
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            a0 = rng
                            invoke rc.rc_rng_next_f64
                            mem64[stack + frame.atten] = r0
                            a0 = rng
                            invoke rc.rc_rng_next_f64
                            a2 = r0
                            addr_stack @a0, frame.hit
                            a0 += bvh.PtHit.nx
                            a1 = mem64[stack + frame.atten]
                            addr_stack @a3, frame.v_l           // diffuse hemisphere sample H
                            invoke rc.rc_sample_cosine_hemi

                            // n_dir = normalize(lerp(R, H, alpha))
                            addr_stack @t0, frame.n_dir
                            a0 = mem64[t0 + 0]
                            addr_stack @t1, frame.v_l
                            a1 = mem64[t1 + 0]
                            a2 = mem64[stack + frame.pdf]
                            invoke fm.f64_lerp
                            addr_stack @t0, frame.n_dir
                            mem64[t0 + 0] = r0

                            addr_stack @t0, frame.n_dir
                            a0 = mem64[t0 + 8]
                            addr_stack @t1, frame.v_l
                            a1 = mem64[t1 + 8]
                            a2 = mem64[stack + frame.pdf]
                            invoke fm.f64_lerp
                            addr_stack @t0, frame.n_dir
                            mem64[t0 + 8] = r0

                            addr_stack @t0, frame.n_dir
                            a0 = mem64[t0 + 16]
                            addr_stack @t1, frame.v_l
                            a1 = mem64[t1 + 16]
                            a2 = mem64[stack + frame.pdf]
                            invoke fm.f64_lerp
                            addr_stack @t0, frame.n_dir
                            mem64[t0 + 16] = r0

                            addr_stack @a0, frame.n_dir
                            addr_stack @a1, frame.n_dir
                            invoke fm.vec3_norm
                        end
                    else
                        a0 = rng
                        invoke rc.rc_rng_next_f64
                        mem64[stack + frame.atten] = r0
                        a0 = rng
                        invoke rc.rc_rng_next_f64
                        a2 = r0
                        addr_stack @a0, frame.hit
                        a0 += bvh.PtHit.nx
                        a1 = mem64[stack + frame.atten]
                        addr_stack @a3, frame.n_dir
                        invoke rc.rc_sample_cosine_hemi
                    end

                    // Update throughput *= albedo (exact cosine-weighted Lambertian cancellation: (albedo/pi)*cos / (cos/pi) = albedo!)
                    addr_stack @t0, frame.thru
                    a0 = mem64[t0 + 0]
                    a1 = mem64[mat + rc.RcMat.albedo_r]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.thru
                    mem64[t0 + 0] = r0
                    a0 = mem64[t0 + 8]
                    a1 = mem64[mat + rc.RcMat.albedo_g]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.thru
                    mem64[t0 + 8] = r0
                    a0 = mem64[t0 + 16]
                    a1 = mem64[mat + rc.RcMat.albedo_b]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.thru
                    mem64[t0 + 16] = r0

                    // Russian Roulette termination after bounce >= 2: p = clamp(max(thr_r, thr_g, thr_b), 0.1, 0.95)
                    t0 = mem64[stack + frame.bounce]
                    if t0 >=u 2 then
                        addr_stack @t0, frame.thru
                        a0 = mem64[t0 + 0]
                        a1 = mem64[t0 + 8]
                        invoke fm.f64_max
                        addr_stack @t0, frame.thru
                        a0 := r0
                        a1 = mem64[t0 + 16]
                        invoke fm.f64_max
                        a0 := r0
                        movi @a1, 0x3FB999999999999A        // 0.1
                        invoke fm.f64_max
                        a0 := r0
                        movi @a1, 0x3FEE666666666666        // 0.95
                        invoke fm.f64_min
                        mem64[stack + frame.atten] = r0     // survival prob p

                        a0 = rng
                        invoke rc.rc_rng_next_f64
                        a0 := r0
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            break
                        end

                        // Rescale surviving path throughput by 1/p
                        addr_stack @t0, frame.thru
                        a0 = mem64[t0 + 0]
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_div
                        addr_stack @t0, frame.thru
                        mem64[t0 + 0] = r0
                        a0 = mem64[t0 + 8]
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_div
                        addr_stack @t0, frame.thru
                        mem64[t0 + 8] = r0
                        a0 = mem64[t0 + 16]
                        a1 = mem64[stack + frame.atten]
                        invoke fm.f64_div
                        addr_stack @t0, frame.thru
                        mem64[t0 + 16] = r0
                    end

                    // Next ray origin = P + 1e-3*N, dir = n_dir
                    addr_stack @t0, frame.hit
                    a0 = mem64[t0 + bvh.PtHit.nx]
                    movi @a1, 0x3F50624DD2F1A9FC
                    invoke fm.f64_mul
                    addr_stack @t0, frame.hit
                    a0 := r0
                    a1 = mem64[t0 + bvh.PtHit.px]
                    invoke fm.f64_add
                    addr_stack @t0, frame.ray
                    mem64[t0 + bvh.PtRay.ox] = r0

                    addr_stack @t0, frame.hit
                    a0 = mem64[t0 + bvh.PtHit.ny]
                    movi @a1, 0x3F50624DD2F1A9FC
                    invoke fm.f64_mul
                    addr_stack @t0, frame.hit
                    a0 := r0
                    a1 = mem64[t0 + bvh.PtHit.py]
                    invoke fm.f64_add
                    addr_stack @t0, frame.ray
                    mem64[t0 + bvh.PtRay.oy] = r0

                    addr_stack @t0, frame.hit
                    a0 = mem64[t0 + bvh.PtHit.nz]
                    movi @a1, 0x3F50624DD2F1A9FC
                    invoke fm.f64_mul
                    addr_stack @t0, frame.hit
                    a0 := r0
                    a1 = mem64[t0 + bvh.PtHit.pz]
                    invoke fm.f64_add
                    addr_stack @t0, frame.ray
                    mem64[t0 + bvh.PtRay.oz] = r0

                    addr_stack @a0, frame.n_dir
                    addr_stack @a1, frame.ray
                    t0 = mem64[a0 + 0]
                    mem64[a1 + bvh.PtRay.dx] = t0
                    t0 = mem64[a0 + 8]
                    mem64[a1 + bvh.PtRay.dy] = t0
                    t0 = mem64[a0 + 16]
                    mem64[a1 + bvh.PtRay.dz] = t0

                    t0 = mem64[stack + frame.bounce]
                    t0 += 1
                    mem64[stack + frame.bounce] = t0
                    t1 = mem64[stack + frame.max_b]
                end
            end

            // Write accumulated radiance to out_rgb
            a0 = mem64[stack + frame.outp]
            addr_stack @a1, frame.rad
            t0 = mem64[a1 + 0]
            mem64[a0 + 0] = t0
            t0 = mem64[a1 + 8]
            mem64[a0 + 8] = t0
            t0 = mem64[a1 + 16]
            mem64[a0 + 16] = t0
        end
        ret
    end

// ---- Progressive Tile-Based Path Tracing Accumulation Buffer ----

// pt_accum_init(arg0=*PtAccum, arg1=width, arg2=height) -> ret0=REGI_OK|err
align 4
pt_accum_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(sz: u64), align 16
            let acc @ abi.s0, w @ abi.s1, h @ abi.s2
            acc = a0
            w = a1
            h = a2

            a0 = acc
            a1 = PtAccum.SIZE
            invoke mem.zero

            mem32[acc + PtAccum.width] = w:32
            mem32[acc + PtAccum.height] = h:32

            // Single mmap for beauty(12) + albedo(12) + normal(12) + tmp(12) + depth(4) + rgba(4) = 56 B/pix
            a0 = w
            a0 *= h
            a1 = 56
            a0 *= a1
            a0 += 4095
            movi @t0, 0xFFFFFFFFFFFFF000
            a0 &= t0
            if a0 == 0 then
                a0 = 4096
            end
            mem64[stack + frame.sz] = a0
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[acc + PtAccum.buf_base] = r0
                a2 = r0
                t0 = mem64[stack + frame.sz]
                mem64[acc + PtAccum.buf_sz] = t0

                a0 = w
                a0 *= h
                t0 = a0
                a1 = 12
                t0 *= a1                    // rgb_bytes = npix * 12

                mem64[acc + PtAccum.beauty_ptr] = a2
                a2 += t0
                mem64[acc + PtAccum.albedo_ptr] = a2
                a2 += t0
                mem64[acc + PtAccum.normal_ptr] = a2
                a2 += t0
                mem64[acc + PtAccum.tmp_ptr] = a2
                a2 += t0
                mem64[acc + PtAccum.depth_ptr] = a2
                t1 = a0
                t1 <<= 2
                a2 += t1
                mem64[acc + PtAccum.rgba_ptr] = a2
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// pt_accum_reset(arg0=*PtAccum)
align 4
pt_accum_reset:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, align 16
            let acc @ abi.s0
            acc = a0
            t0 = 0
            mem32[acc + PtAccum.sample_count] = t0:32
            a0 = mem64[acc + PtAccum.buf_base]
            a1 = mem64[acc + PtAccum.buf_sz]
            if a0 ~= 0 then
                if a1 ~= 0 then
                    invoke mem.zero
                end
            end
        end
        ret
    end

// pt_accum_destroy(arg0=*PtAccum)
align 4
pt_accum_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        frame save abi.lr, abi.s0, align 16
            let acc @ abi.s0
            acc = a0
            a0 = mem64[acc + PtAccum.buf_base]
            a1 = mem64[acc + PtAccum.buf_sz]
            if a0 ~= 0 then
                if a1 ~= 0 then
                    invoke linux.munmap
                end
            end
            a0 = acc
            a1 = PtAccum.SIZE
            invoke mem.zero
        end
        ret
    end

// pt_trace_tile_pass(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*PtAccum, arg3=sample_idx, arg4=x0|(y0<<32), arg5=x1|(y1<<32))
// Traces 1 sample (sample_idx) across tile [x0..x1) x [y0..y1), incrementally updates running-average HDR beauty
// (writing primary AOVs on sample_idx == 0), and immediately tonemaps [x0..x1) x [y0..y1) into accum.rgba_ptr!
align 4
pt_trace_tile_pass:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rng: u8[16], ray: u8[48], fwd: u8[24], right: u8[24], up: u8[24], srgb: u8[24], aov_s: u8[64], sidx: u64, x0: u64, y0: u64, x1: u64, y1: u64, w: u64, h: u64, fw: u64, fh: u64, aspect: u64, w_new: u64, y: u64, x: u64, ndc_x: u64, ndc_y: u64, idx: u64, br: u64, bg: u64, bb: u64), align 16
            let sc @ abi.s0, cfg @ abi.s1, acc @ abi.s2, k @ abi.s3
            sc = a0
            cfg = a1
            acc = a2
            mem64[stack + frame.sidx] = a3

            t0 = mem32[acc + PtAccum.width]
            mem64[stack + frame.w] = t0
            t1 = mem32[acc + PtAccum.height]
            mem64[stack + frame.h] = t1

            // Unpack x0, y0, x1, y1 and clamp to [0..w], [0..h]
            t0 = a4
            movi @t1, 0xFFFFFFFF
            t0 &= t1
            mem64[stack + frame.x0] = t0
            t0 = a4
            t0 >>= 32
            mem64[stack + frame.y0] = t0

            t0 = a5
            t0 &= t1
            a0 = mem64[stack + frame.w]
            if t0 == 0 then
                t0 = a0
            elseif t0 >u a0 then
                t0 = a0
            end
            mem64[stack + frame.x1] = t0

            t0 = a5
            t0 >>= 32
            a0 = mem64[stack + frame.h]
            if t0 == 0 then
                t0 = a0
            elseif t0 >u a0 then
                t0 = a0
            end
            mem64[stack + frame.y1] = t0

            // Precompute camera orthonormal basis (fwd, right, up)
            a0 = mem64[cfg + PtConfig.cam_target + 0]
            a1 = mem64[cfg + PtConfig.cam_pos + 0]
            invoke fm.f64_sub
            addr_stack @t0, frame.fwd
            mem64[t0 + 0] = r0
            a0 = mem64[cfg + PtConfig.cam_target + 8]
            a1 = mem64[cfg + PtConfig.cam_pos + 8]
            invoke fm.f64_sub
            addr_stack @t0, frame.fwd
            mem64[t0 + 8] = r0
            a0 = mem64[cfg + PtConfig.cam_target + 16]
            a1 = mem64[cfg + PtConfig.cam_pos + 16]
            invoke fm.f64_sub
            addr_stack @t0, frame.fwd
            mem64[t0 + 16] = r0
            addr_stack @a0, frame.fwd
            addr_stack @a1, frame.fwd
            invoke fm.vec3_norm

            addr_stack @t0, frame.up
            a0 = 0
            mem64[t0 + 0] = a0
            mem64[t0 + 8] = a0
            movi @a0, rc.RC_F64_ONE
            mem64[t0 + 16] = a0
            addr_stack @a0, frame.fwd
            addr_stack @a1, frame.up
            addr_stack @a2, frame.right
            invoke fm.vec3_cross
            addr_stack @a0, frame.right
            addr_stack @a1, frame.right
            invoke fm.vec3_norm
            addr_stack @a0, frame.right
            addr_stack @a1, frame.fwd
            addr_stack @a2, frame.up
            invoke fm.vec3_cross

            a0 = mem64[stack + frame.w]
            invoke fm.i64_to_f64
            mem64[stack + frame.fw] = r0
            a0 = mem64[stack + frame.h]
            invoke fm.i64_to_f64
            mem64[stack + frame.fh] = r0
            a1 = r0
            a0 = mem64[stack + frame.fw]
            invoke fm.f64_div
            mem64[stack + frame.aspect] = r0

            // Running-average weight w_new = 1.0 / (sample_idx + 1)
            a0 = mem64[stack + frame.sidx]
            a0 += 1
            invoke fm.i64_to_f64
            a1 = r0
            movi @a0, rc.RC_F64_ONE
            invoke fm.f64_div
            mem64[stack + frame.w_new] = r0

            // Tile loop: y in [y0..y1), x in [x0..x1)
            t0 = mem64[stack + frame.y0]
            mem64[stack + frame.y] = t0
            t1 = mem64[stack + frame.y1]
            while t0 <u t1 do
                t0 = mem64[stack + frame.x0]
                mem64[stack + frame.x] = t0
                t1 = mem64[stack + frame.x1]
                while t0 <u t1 do
                    a0 = mem64[stack + frame.y]
                    a1 = mem64[stack + frame.w]
                    a0 *= a1
                    a1 = mem64[stack + frame.x]
                    a0 += a1
                    mem64[stack + frame.idx] = a0

                    // Seed deterministic per-(pixel, sample_idx) PRNG
                    a1 = a0
                    a2 = mem64[stack + frame.sidx]
                    movi @t0, 0x9E3779B9
                    a2 *= t0
                    a1 ^= a2
                    a2 = mem64[cfg + PtConfig.seed]
                    a2 += 1337
                    t0 = mem64[stack + frame.sidx]
                    a2 += t0
                    addr_stack @a0, frame.rng
                    invoke rc.rc_rng_seed

                    // Jittered primary ray
                    addr_stack @a0, frame.rng
                    invoke rc.rc_rng_next_f64
                    mem64[stack + frame.ndc_x] = r0
                    a0 = mem64[stack + frame.x]
                    invoke fm.i64_to_f64
                    a0 := r0
                    a1 = mem64[stack + frame.ndc_x]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[stack + frame.fw]
                    invoke fm.f64_div
                    a0 := r0
                    movi @a1, rc.RC_F64_TWO
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, rc.RC_F64_ONE
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.aspect]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[cfg + PtConfig.cam_tan_half]
                    invoke fm.f64_mul
                    mem64[stack + frame.ndc_x] = r0

                    addr_stack @a0, frame.rng
                    invoke rc.rc_rng_next_f64
                    mem64[stack + frame.ndc_y] = r0
                    a0 = mem64[stack + frame.y]
                    invoke fm.i64_to_f64
                    a0 := r0
                    a1 = mem64[stack + frame.ndc_y]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[stack + frame.fh]
                    invoke fm.f64_div
                    a0 := r0
                    movi @a1, rc.RC_F64_TWO
                    invoke fm.f64_mul
                    a1 = r0
                    movi @a0, rc.RC_F64_ONE
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[cfg + PtConfig.cam_tan_half]
                    invoke fm.f64_mul
                    mem64[stack + frame.ndc_y] = r0

                    addr_stack @a0, frame.ray
                    t0 = mem64[cfg + PtConfig.cam_pos + 0]
                    mem64[a0 + bvh.PtRay.ox] = t0
                    t0 = mem64[cfg + PtConfig.cam_pos + 8]
                    mem64[a0 + bvh.PtRay.oy] = t0
                    t0 = mem64[cfg + PtConfig.cam_pos + 16]
                    mem64[a0 + bvh.PtRay.oz] = t0

                    // dx, dy, dz
                    addr_stack @t0, frame.right
                    a0 = mem64[t0 + 0]
                    a1 = mem64[stack + frame.ndc_x]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.fwd
                    a0 := r0
                    a1 = mem64[t0 + 0]
                    invoke fm.f64_add
                    addr_stack @t0, frame.ray
                    mem64[t0 + bvh.PtRay.dx] = r0
                    addr_stack @t0, frame.up
                    a0 = mem64[t0 + 0]
                    a1 = mem64[stack + frame.ndc_y]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.ray
                    a0 := r0
                    a1 = mem64[t0 + bvh.PtRay.dx]
                    invoke fm.f64_add
                    addr_stack @t0, frame.ray
                    mem64[t0 + bvh.PtRay.dx] = r0

                    addr_stack @t0, frame.right
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.ndc_x]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.fwd
                    a0 := r0
                    a1 = mem64[t0 + 8]
                    invoke fm.f64_add
                    addr_stack @t0, frame.ray
                    mem64[t0 + bvh.PtRay.dy] = r0
                    addr_stack @t0, frame.up
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.ndc_y]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.ray
                    a0 := r0
                    a1 = mem64[t0 + bvh.PtRay.dy]
                    invoke fm.f64_add
                    addr_stack @t0, frame.ray
                    mem64[t0 + bvh.PtRay.dy] = r0

                    addr_stack @t0, frame.right
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.ndc_x]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.fwd
                    a0 := r0
                    a1 = mem64[t0 + 16]
                    invoke fm.f64_add
                    addr_stack @t0, frame.ray
                    mem64[t0 + bvh.PtRay.dz] = r0
                    addr_stack @t0, frame.up
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.ndc_y]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.ray
                    a0 := r0
                    a1 = mem64[t0 + bvh.PtRay.dz]
                    invoke fm.f64_add
                    addr_stack @t0, frame.ray
                    mem64[t0 + bvh.PtRay.dz] = r0

                    addr_stack @a0, frame.ray
                    a0 += bvh.PtRay.dx
                    a1 = a0
                    invoke fm.vec3_norm

                    // Trace 1 sample (write AOVs when sample_idx == 0)
                    a0 = sc
                    a1 = cfg
                    addr_stack @a2, frame.ray
                    addr_stack @a3, frame.rng
                    addr_stack @a4, frame.srgb
                    t0 = mem64[stack + frame.sidx]
                    if t0 == 0 then
                        addr_stack @a5, frame.aov_s
                    else
                        a5 = 0
                    end
                    invoke _pt_trace_sample

                    // Running-average update of accum.beauty_ptr[idx]
                    k = mem64[stack + frame.idx]
                    a0 = 12
                    k *= a0

                    t0 = mem64[stack + frame.sidx]
                    if t0 == 0 then
                        addr_stack @t0, frame.srgb
                        a0 = mem64[t0 + 0]
                        mem64[stack + frame.br] = a0
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.beauty_ptr]
                        mem32[t1 + k] = r0:32

                        addr_stack @t0, frame.srgb
                        a0 = mem64[t0 + 8]
                        mem64[stack + frame.bg] = a0
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.beauty_ptr]
                        a1 = k
                        a1 += 4
                        mem32[t1 + a1] = r0:32

                        addr_stack @t0, frame.srgb
                        a0 = mem64[t0 + 16]
                        mem64[stack + frame.bb] = a0
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.beauty_ptr]
                        a1 = k
                        a1 += 8
                        mem32[t1 + a1] = r0:32

                        // Store primary AOVs (albedo, normal, depth)
                        addr_stack @a0, frame.aov_s
                        a0 = mem64[a0 + 0]
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.albedo_ptr]
                        mem32[t1 + k] = r0:32
                        addr_stack @a0, frame.aov_s
                        a0 = mem64[a0 + 8]
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.albedo_ptr]
                        a1 = k
                        a1 += 4
                        mem32[t1 + a1] = r0:32
                        addr_stack @a0, frame.aov_s
                        a0 = mem64[a0 + 16]
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.albedo_ptr]
                        a1 = k
                        a1 += 8
                        mem32[t1 + a1] = r0:32

                        addr_stack @a0, frame.aov_s
                        a0 = mem64[a0 + 24]
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.normal_ptr]
                        mem32[t1 + k] = r0:32
                        addr_stack @a0, frame.aov_s
                        a0 = mem64[a0 + 32]
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.normal_ptr]
                        a1 = k
                        a1 += 4
                        mem32[t1 + a1] = r0:32
                        addr_stack @a0, frame.aov_s
                        a0 = mem64[a0 + 40]
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.normal_ptr]
                        a1 = k
                        a1 += 8
                        mem32[t1 + a1] = r0:32

                        addr_stack @a0, frame.aov_s
                        a0 = mem64[a0 + 48]
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.depth_ptr]
                        a1 = mem64[stack + frame.idx]
                        a1 <<= 2
                        mem32[t1 + a1] = r0:32
                    else
                        // Incremental Welford running average: new = lerp(old, srgb, w_new)
                        t1 = mem64[acc + PtAccum.beauty_ptr]
                        a0 = mem32[t1 + k]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        addr_stack @t0, frame.srgb
                        a1 = mem64[t0 + 0]
                        a2 = mem64[stack + frame.w_new]
                        invoke fm.f64_lerp
                        mem64[stack + frame.br] = r0
                        a0 := r0
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.beauty_ptr]
                        mem32[t1 + k] = r0:32

                        t1 = mem64[acc + PtAccum.beauty_ptr]
                        a1 = k
                        a1 += 4
                        a0 = mem32[t1 + a1]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        addr_stack @t0, frame.srgb
                        a1 = mem64[t0 + 8]
                        a2 = mem64[stack + frame.w_new]
                        invoke fm.f64_lerp
                        mem64[stack + frame.bg] = r0
                        a0 := r0
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.beauty_ptr]
                        a1 = k
                        a1 += 4
                        mem32[t1 + a1] = r0:32

                        t1 = mem64[acc + PtAccum.beauty_ptr]
                        a1 = k
                        a1 += 8
                        a0 = mem32[t1 + a1]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        addr_stack @t0, frame.srgb
                        a1 = mem64[t0 + 16]
                        a2 = mem64[stack + frame.w_new]
                        invoke fm.f64_lerp
                        mem64[stack + frame.bb] = r0
                        a0 := r0
                        invoke fm.f64_to_f32_bits
                        t1 = mem64[acc + PtAccum.beauty_ptr]
                        a1 = k
                        a1 += 8
                        mem32[t1 + a1] = r0:32
                    end

                    // Immediate OCIO AgX tonemap into accum.rgba_ptr for live progressive preview!
                    a0 = mem64[stack + frame.br]
                    invoke rc.rc_ocio_agx_channel
                    a0 := r0
                    movi @a1, rc.RC_F64_255
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_add
                    a0 := r0
                    invoke fm.f64_to_i64_trunc
                    t0 = mem64[stack + frame.idx]
                    t0 <<= 2
                    t1 = mem64[acc + PtAccum.rgba_ptr]
                    mem8[t1 + t0] = r0

                    a0 = mem64[stack + frame.bg]
                    invoke rc.rc_ocio_agx_channel
                    a0 := r0
                    movi @a1, rc.RC_F64_255
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_add
                    a0 := r0
                    invoke fm.f64_to_i64_trunc
                    t0 = mem64[stack + frame.idx]
                    t0 <<= 2
                    t0 += 1
                    t1 = mem64[acc + PtAccum.rgba_ptr]
                    mem8[t1 + t0] = r0

                    a0 = mem64[stack + frame.bb]
                    invoke rc.rc_ocio_agx_channel
                    a0 := r0
                    movi @a1, rc.RC_F64_255
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_add
                    a0 := r0
                    invoke fm.f64_to_i64_trunc
                    t0 = mem64[stack + frame.idx]
                    t0 <<= 2
                    t0 += 2
                    t1 = mem64[acc + PtAccum.rgba_ptr]
                    mem8[t1 + t0] = r0

                    t0 = mem64[stack + frame.idx]
                    t0 <<= 2
                    t0 += 3
                    t1 = mem64[acc + PtAccum.rgba_ptr]
                    a0 = 255
                    mem8[t1 + t0] = a0

                    t0 = mem64[stack + frame.x]
                    t0 += 1
                    mem64[stack + frame.x] = t0
                    t1 = mem64[stack + frame.x1]
                end
                t0 = mem64[stack + frame.y]
                t0 += 1
                mem64[stack + frame.y] = t0
                t1 = mem64[stack + frame.y1]
            end

            t0 = mem64[stack + frame.sidx]
            t0 += 1
            t1 = mem32[acc + PtAccum.sample_count]
            if t0 >u t1 then
                mem32[acc + PtAccum.sample_count] = t0:32
            end
        end
        ret
    end

// ---- Full Image Renderer: Multi-SPP Progressive Passes -> 5-Pass A-Trous Denoiser -> OCIO AgX -> PNG ----

// pt_render_png(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*u8 out_png, arg3=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
align 4
pt_render_png:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(acc: u8[80], aov: u8[64], pscr: u8[16], cimg: u8[32], stl: u8[48], strips: u8[192], out_p: u64, out_c: u64, w: u64, h: u64, spp: u64, rgba_p: u64, y: u64, x: u64, s: u64, idx: u64), align 16
            let sc @ abi.s0, cfg @ abi.s1, wbase @ abi.s2, k @ abi.s3
            sc = a0
            cfg = a1
            mem64[stack + frame.out_p] = a2
            mem64[stack + frame.out_c] = a3

            t0 = mem32[cfg + PtConfig.width]
            mem64[stack + frame.w] = t0
            t0 = mem32[cfg + PtConfig.height]
            mem64[stack + frame.h] = t0
            t0 = mem32[cfg + PtConfig.spp]
            if t0 == 0 then
                t0 = 4
            end
            mem64[stack + frame.spp] = t0

            addr_stack @a0, frame.acc
            a1 = mem64[stack + frame.w]
            a2 = mem64[stack + frame.h]
            invoke pt_accum_init
            if r0 ~= 0 then
                r0 = 0
                r1 = abi0.REGI_ERR_OOM
            else
                addr_stack @t0, frame.acc
                wbase = mem64[t0 + PtAccum.buf_base]
                t1 = mem64[t0 + PtAccum.rgba_ptr]
                mem64[stack + frame.rgba_p] = t1

                // Progressive sample loop s = 0 .. spp - 1 via pt_trace_tile_pass!
                t0 = 0
                mem64[stack + frame.s] = t0
                t1 = mem64[stack + frame.spp]
                while t0 <u t1 do
                    a0 = sc
                    a1 = cfg
                    addr_stack @a2, frame.acc
                    a3 = t0
                    a4 = 0
                    a5 = mem64[stack + frame.h]
                    a5 <<= 32
                    t1 = mem64[stack + frame.w]
                    a5 |= t1
                    invoke pt_trace_tile_pass
                    t0 = mem64[stack + frame.s]
                    t0 += 1
                    mem64[stack + frame.s] = t0
                    t1 = mem64[stack + frame.spp]
                end

                // ---- Optional 5-Pass Edge-Stopping A-Trous Wavelet Denoiser ----
                a1 = mem32[cfg + PtConfig.denoise_passes]
                if a1 >u 0 then
                    addr_stack @t0, frame.aov
                    addr_stack @t1, frame.acc
                    a0 = mem32[t1 + PtAccum.width]
                    mem32[t0 + rc.RcAovBuf.width] = a0:32
                    a0 = mem32[t1 + PtAccum.height]
                    mem32[t0 + rc.RcAovBuf.height] = a0:32
                    a0 = mem64[t1 + PtAccum.beauty_ptr]
                    mem64[t0 + rc.RcAovBuf.beauty] = a0
                    a0 = mem64[t1 + PtAccum.albedo_ptr]
                    mem64[t0 + rc.RcAovBuf.albedo] = a0
                    a0 = mem64[t1 + PtAccum.normal_ptr]
                    mem64[t0 + rc.RcAovBuf.normal] = a0
                    a0 = mem64[t1 + PtAccum.tmp_ptr]
                    mem64[t0 + rc.RcAovBuf.tmp_rgb] = a0
                    a0 = mem64[t1 + PtAccum.depth_ptr]
                    mem64[t0 + rc.RcAovBuf.depth] = a0

                    addr_stack @a0, frame.aov
                    invoke rc.rc_denoise_atrous

                    // Re-tonemap denoised HDR beauty -> rgba_p
                    t0 = mem64[stack + frame.w]
                    t1 = mem64[stack + frame.h]
                    t0 *= t1
                    mem64[stack + frame.y] = t0
                    t0 = 0
                    mem64[stack + frame.x] = t0
                    t1 = mem64[stack + frame.y]
                    while t0 <u t1 do
                        k = t0
                        a0 = 12
                        k *= a0
                        addr_stack @a1, frame.acc
                        a1 = mem64[a1 + PtAccum.beauty_ptr]

                        a0 = mem32[a1 + k]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        invoke rc.rc_ocio_agx_channel
                        a0 := r0
                        movi @a1, rc.RC_F64_255
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, rc.RC_F64_HALF
                        invoke fm.f64_add
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        t0 = mem64[stack + frame.x]
                        t0 <<= 2
                        t1 = mem64[stack + frame.rgba_p]
                        mem8[t1 + t0] = r0

                        addr_stack @a1, frame.acc
                        a1 = mem64[a1 + PtAccum.beauty_ptr]
                        a0 = k
                        a0 += 4
                        a0 = mem32[a1 + a0]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        invoke rc.rc_ocio_agx_channel
                        a0 := r0
                        movi @a1, rc.RC_F64_255
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, rc.RC_F64_HALF
                        invoke fm.f64_add
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        t0 = mem64[stack + frame.x]
                        t0 <<= 2
                        t0 += 1
                        t1 = mem64[stack + frame.rgba_p]
                        mem8[t1 + t0] = r0

                        addr_stack @a1, frame.acc
                        a1 = mem64[a1 + PtAccum.beauty_ptr]
                        a0 = k
                        a0 += 8
                        a0 = mem32[a1 + a0]
                        invoke fm.f32_to_f64_bits
                        a0 := r0
                        invoke rc.rc_ocio_agx_channel
                        a0 := r0
                        movi @a1, rc.RC_F64_255
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, rc.RC_F64_HALF
                        invoke fm.f64_add
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        t0 = mem64[stack + frame.x]
                        t0 <<= 2
                        t0 += 2
                        t1 = mem64[stack + frame.rgba_p]
                        mem8[t1 + t0] = r0

                        t0 = mem64[stack + frame.x]
                        t0 <<= 2
                        t0 += 3
                        t1 = mem64[stack + frame.rgba_p]
                        a0 = 255
                        mem8[t1 + t0] = a0

                        t0 = mem64[stack + frame.x]
                        t0 += 1
                        mem64[stack + frame.x] = t0
                        t1 = mem64[stack + frame.y]
                    end
                end

                // ---- Optional M8 End-to-End Recipe: 87-Node Compositor (Bloom + Vignette) -> 128-Ch Sequencer ----
                t0 = mem64[cfg + PtConfig.comp_flags]
                if t0 ~= 0 then
                    addr_stack @a0, frame.cimg
                    a1 = mem64[stack + frame.rgba_p]
                    mem64[a0 + comp.CompImage.rgba8] = a1
                    t0 = mem64[stack + frame.w]
                    mem32[a0 + comp.CompImage.width] = t0:32
                    t0 = mem64[stack + frame.h]
                    mem32[a0 + comp.CompImage.height] = t0:32

                    // 1. Compositor Fog-Glow / Bloom Glare (thresh=190, radius=3)
                    addr_stack @a0, frame.cimg
                    a1 = 0
                    a2 = comp.COMP_GLARE_BLOOM
                    a3 = 190
                    a4 = 3
                    invoke comp.comp_apply_node

                    // 2. Compositor Radial Cinematic Vignette (32% edge darkening)
                    addr_stack @a0, frame.cimg
                    a1 = 0
                    a2 = comp.COMP_VIGNETTE
                    a3 = 32
                    a4 = 0
                    invoke comp.comp_apply_node

                    // 3. 128-Ch Sequence Timeline evaluation (Ch1: Rendered+Composited Image, Ch2: Warm Cinema Grade)
                    addr_stack @a0, frame.strips
                    a1 = 192
                    invoke mem.zero
                    addr_stack @a0, frame.strips
                    t0 = 1
                    mem32[a0 + seq.SeqStrip.channel] = t0:32
                    t0 = seq.StripKind.IMAGE
                    mem32[a0 + seq.SeqStrip.kind] = t0:32
                    t0 = 0
                    mem32[a0 + seq.SeqStrip.start_frame] = t0:32
                    t0 = 48
                    mem32[a0 + seq.SeqStrip.end_frame] = t0:32
                    t0 = seq.SEQ_TRANS_ALPHA_OVER
                    mem32[a0 + seq.SeqStrip.trans_kind] = t0:32
                    t0 = mem64[stack + frame.w]
                    mem32[a0 + seq.SeqStrip.width] = t0:32
                    t0 = mem64[stack + frame.h]
                    mem32[a0 + seq.SeqStrip.height] = t0:32
                    movi @t0, 0x3FF0000000000000        // opacity = 1.0
                    mem64[a0 + seq.SeqStrip.opacity] = t0
                    t0 = mem64[stack + frame.rgba_p]
                    mem64[a0 + seq.SeqStrip.img_ptr] = t0

                    // Strip 2 (Channel 2): subtle warm highlight lift via SEQ_TRANS_ADD
                    a0 += seq.SeqStrip.SIZE
                    t0 = 2
                    mem32[a0 + seq.SeqStrip.channel] = t0:32
                    t0 = seq.StripKind.COLOR
                    mem32[a0 + seq.SeqStrip.kind] = t0:32
                    t0 = 0
                    mem32[a0 + seq.SeqStrip.start_frame] = t0:32
                    t0 = 48
                    mem32[a0 + seq.SeqStrip.end_frame] = t0:32
                    t0 = seq.SEQ_TRANS_ADD
                    mem32[a0 + seq.SeqStrip.trans_kind] = t0:32
                    movi @t0, 0xFF060A10                // subtle warm grade (+16 R, +10 G, +6 B)
                    mem32[a0 + seq.SeqStrip.color_rgba] = t0:32
                    movi @t0, 0x3FE0000000000000        // opacity = 0.5
                    mem64[a0 + seq.SeqStrip.opacity] = t0

                    addr_stack @a0, frame.stl
                    a1 = seq.SeqTimeline.SIZE
                    invoke mem.zero
                    addr_stack @a0, frame.stl
                    addr_stack @t0, frame.strips
                    mem64[a0 + seq.SeqTimeline.strips_ptr] = t0
                    t0 = 2
                    mem32[a0 + seq.SeqTimeline.strip_count] = t0:32
                    t0 = 24
                    mem32[a0 + seq.SeqTimeline.fps] = t0:32
                    t0 = mem64[stack + frame.w]
                    mem32[a0 + seq.SeqTimeline.width] = t0:32
                    t0 = mem64[stack + frame.h]
                    mem32[a0 + seq.SeqTimeline.height] = t0:32
                    t0 = 48
                    mem32[a0 + seq.SeqTimeline.total_frames] = t0:32

                    // Render sequence frame 12 into scratch wbase, then copy back to rgba_p!
                    addr_stack @a0, frame.stl
                    a1 = 12
                    a2 = wbase
                    invoke seq.seq_eval_frame_rgba8

                    a0 = mem64[stack + frame.rgba_p]
                    a1 = wbase
                    a2 = mem64[stack + frame.w]
                    t0 = mem64[stack + frame.h]
                    a2 *= t0
                    a2 <<= 2
                    invoke mem.copy
                end

                // ---- Encode PNG via std/gfx/png.asm (reuse wbase[0 .. rgba_p - wbase) as PngScratch!) ----
                addr_stack @t0, frame.pscr
                mem64[t0 + png.PngScratch.buf] = wbase
                t1 = mem64[stack + frame.rgba_p]
                t1 -= wbase
                mem64[t0 + png.PngScratch.cap] = t1

                a0 = mem64[stack + frame.rgba_p]
                a1 = mem64[stack + frame.w]
                a2 = mem64[stack + frame.h]
                a3 = mem64[stack + frame.out_p]
                a4 = mem64[stack + frame.out_c]
                addr_stack @a5, frame.pscr
                invoke png.encode
                mem64[stack + frame.idx] = r0
                mem64[stack + frame.s] = r1

                // Free accumulation buffer cleanly via pt_accum_destroy!
                addr_stack @a0, frame.acc
                invoke pt_accum_destroy

                t0 = mem64[stack + frame.s]
                if t0 ~= 0 then
                    r0 = mem64[stack + frame.idx]
                    r1 = abi0.REGI_OK
                else
                    r0 = 0
                    r1 = abi0.REGI_ERR_IO
                end
            end
        end
        ret
    end

// ---- High-Level Revision Mesh Auto-Framed Path Trace Helper (CLI & MCP engine:"path_trace" / "fast_gi") ----
// pt_render_meshes_png(arg0=**EditMesh meshes, arg1=mcnt, arg2=fast_gi, arg3=*u8 out_png, arg4=out_cap) -> (ret0=png_len, ret1=err)
align 4
pt_render_meshes_png:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cfg: u8[160], bmin: u64[3], bmax: u64[3], cx: u64, cy: u64, cz: u64, rad: u64, mcnt: u64, fgi: u64, out_p: u64, out_c: u64, mbase: u64, sbase: u64), align 16
            let marr @ abi.s0, i @ abi.s1, mp @ abi.s2, mat @ abi.s3
            marr = a0
            if a1 >u 32 then
                a1 = 32
            end
            mem64[stack + frame.mcnt] = a1
            mem64[stack + frame.fgi] = a2
            mem64[stack + frame.out_p] = a3
            mem64[stack + frame.out_c] = a4

            // Allocate 8 KiB temporary scene + 32-material table via mmap_anon (keeps stack_max tiny!)
            movi @a0, 8192
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = 0
                r1 = abi0.REGI_ERR_OOM
            else
                mem64[stack + frame.sbase] = r0
                a0 := r0
                movi @t0, 4160
                a0 += t0
                mem64[stack + frame.mbase] = a0

                a0 = mem64[stack + frame.sbase]
                invoke bvh.pt_scene_init

                // Initialize union AABB
                movi @t0, bvh.PT_F64_INF
                mem64[stack + frame.bmin + 0] = t0
                mem64[stack + frame.bmin + 8] = t0
                mem64[stack + frame.bmin + 16] = t0
                a0 = t0
                invoke fm.f64_neg
                mem64[stack + frame.bmax + 0] = r0
                mem64[stack + frame.bmax + 8] = r0
                mem64[stack + frame.bmax + 16] = r0

                // Add each mesh & extract PBR material from EditMesh.mat_rgba + mat_mr!
                i = 0
                t1 = mem64[stack + frame.mcnt]
                while i <u t1 do
                    t0 = i
                    t0 <<= 3
                    mp = mem64[marr + t0]
                    a0 = mem64[stack + frame.sbase]
                    a1 = mp
                    a2 = i
                    invoke bvh.pt_scene_add_mesh

                    // Accumulate world AABB from newly added RayInstance[i]
                    a0 = i
                    a0 <<= 6
                    t0 = mem64[stack + frame.sbase]
                    a0 += t0
                    a0 += bvh.PtScene.insts
                    mem64[stack + frame.cx] = a0            // reuse as inst ptr temporarily
                    a0 = mem32[a0 + bvh.RayInstance.bmin_x]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmin + 0]
                    invoke fm.f64_min
                    mem64[stack + frame.bmin + 0] = r0
                    a0 = mem64[stack + frame.cx]
                    a0 = mem32[a0 + bvh.RayInstance.bmin_y]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmin + 8]
                    invoke fm.f64_min
                    mem64[stack + frame.bmin + 8] = r0
                    a0 = mem64[stack + frame.cx]
                    a0 = mem32[a0 + bvh.RayInstance.bmin_z]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmin + 16]
                    invoke fm.f64_min
                    mem64[stack + frame.bmin + 16] = r0

                    a0 = mem64[stack + frame.cx]
                    a0 = mem32[a0 + bvh.RayInstance.bmax_x]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmax + 0]
                    invoke fm.f64_max
                    mem64[stack + frame.bmax + 0] = r0
                    a0 = mem64[stack + frame.cx]
                    a0 = mem32[a0 + bvh.RayInstance.bmax_y]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmax + 8]
                    invoke fm.f64_max
                    mem64[stack + frame.bmax + 8] = r0
                    a0 = mem64[stack + frame.cx]
                    a0 = mem32[a0 + bvh.RayInstance.bmax_z]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmax + 16]
                    invoke fm.f64_max
                    mem64[stack + frame.bmax + 16] = r0

                    // Extract linear albedo (approx srgb^2) & metallic/roughness into mats[i]
                    mat = i
                    mat <<= 6
                    t0 = mem64[stack + frame.mbase]
                    mat += t0
                    a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                    a0 &= 0xFF
                    invoke fm.i64_to_f64
                    a0 := r0
                    movi @a1, rc.RC_F64_255
                    invoke fm.f64_div
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    mem64[mat + rc.RcMat.albedo_r] = r0

                    a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                    a0 >>= 8
                    a0 &= 0xFF
                    invoke fm.i64_to_f64
                    a0 := r0
                    movi @a1, rc.RC_F64_255
                    invoke fm.f64_div
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    mem64[mat + rc.RcMat.albedo_g] = r0

                    a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                    a0 >>= 16
                    a0 &= 0xFF
                    invoke fm.i64_to_f64
                    a0 := r0
                    movi @a1, rc.RC_F64_255
                    invoke fm.f64_div
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    mem64[mat + rc.RcMat.albedo_b] = r0

                    // Wire EditMesh.mat_mr: [15:0]=metallic_u16/65535, [31:16]=max(0.04, roughness_u16/65535)
                    a0 = mem32[mp + abi0.EditMesh.mat_mr]
                    a0 &= 0xFFFF
                    invoke fm.i64_to_f64
                    a0 := r0
                    movi @a1, 0x40EFFFE000000000            // 65535.0
                    invoke fm.f64_div
                    mem64[mat + rc.RcMat.metallic] = r0

                    a0 = mem32[mp + abi0.EditMesh.mat_mr]
                    a0 >>= 16
                    a0 &= 0xFFFF
                    invoke fm.i64_to_f64
                    a0 := r0
                    movi @a1, 0x40EFFFE000000000            // 65535.0
                    invoke fm.f64_div
                    a0 := r0
                    movi @a1, 0x3FA47AE147AE147B            // 0.04 min roughness
                    invoke fm.f64_max
                    mem64[mat + rc.RcMat.roughness] = r0

                    i += 1
                    t1 = mem64[stack + frame.mcnt]
                end

                // Compute scene center (cx, cy, cz) and bounding radius
                t0 = mem64[stack + frame.mcnt]
                if t0 == 0 then
                    t0 = 0
                    mem64[stack + frame.cx] = t0
                    mem64[stack + frame.cy] = t0
                    mem64[stack + frame.cz] = t0
                    movi @t0, rc.RC_F64_ONE
                    mem64[stack + frame.rad] = t0
                else
                    a0 = mem64[stack + frame.bmin + 0]
                    a1 = mem64[stack + frame.bmax + 0]
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_mul
                    mem64[stack + frame.cx] = r0

                    a0 = mem64[stack + frame.bmin + 8]
                    a1 = mem64[stack + frame.bmax + 8]
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_mul
                    mem64[stack + frame.cy] = r0

                    a0 = mem64[stack + frame.bmin + 16]
                    a1 = mem64[stack + frame.bmax + 16]
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, rc.RC_F64_HALF
                    invoke fm.f64_mul
                    mem64[stack + frame.cz] = r0

                    a0 = mem64[stack + frame.bmax + 0]
                    a1 = mem64[stack + frame.bmin + 0]
                    invoke fm.f64_sub
                    mem64[stack + frame.rad] = r0
                    a0 = mem64[stack + frame.bmax + 8]
                    a1 = mem64[stack + frame.bmin + 8]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.rad]
                    invoke fm.f64_max
                    mem64[stack + frame.rad] = r0
                    a0 = mem64[stack + frame.bmax + 16]
                    a1 = mem64[stack + frame.bmin + 16]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.rad]
                    invoke fm.f64_max
                    a0 := r0
                    movi @a1, 0x3F50624DD2F1A9FC            // >= 1e-3
                    invoke fm.f64_max
                    mem64[stack + frame.rad] = r0
                end

                // Setup auto-framed PtConfig (256x256, 4spp Fast GI or 8spp Path Trace, 5-pass A-Trous, AgX)
                addr_stack @a0, frame.cfg
                a1 = PtConfig.SIZE
                invoke mem.zero
                addr_stack @a0, frame.cfg
                t0 = 256
                mem32[a0 + PtConfig.width] = t0:32
                mem32[a0 + PtConfig.height] = t0:32
                t1 = mem64[stack + frame.fgi]
                if t1 == 2 then
                    t0 = 4
                    mem32[a0 + PtConfig.spp] = t0:32
                    t0 = 2
                    mem32[a0 + PtConfig.max_bounces] = t0:32
                    t0 = 1
                    mem64[a0 + PtConfig.comp_flags] = t0
                elseif t1 ~= 0 then
                    t0 = 4
                    mem32[a0 + PtConfig.spp] = t0:32
                    t0 = 2
                    mem32[a0 + PtConfig.max_bounces] = t0:32
                else
                    t0 = 8
                    mem32[a0 + PtConfig.spp] = t0:32
                    t0 = 3
                    mem32[a0 + PtConfig.max_bounces] = t0:32
                end
                t0 = 5
                mem32[a0 + PtConfig.denoise_passes] = t0:32
                t0 = mem64[stack + frame.mcnt]
                if t0 == 0 then
                    t0 = 1
                end
                mem32[a0 + PtConfig.mat_count] = t0:32
                t0 = mem64[stack + frame.mbase]
                mem64[a0 + PtConfig.mats_ptr] = t0
                t0 = 42
                mem64[a0 + PtConfig.seed] = t0

                // Target = center; Camera = center + (1.45*rad, -1.65*rad, 1.15*rad)
                t0 = mem64[stack + frame.cx]
                mem64[a0 + PtConfig.cam_target + 0] = t0
                t0 = mem64[stack + frame.cy]
                mem64[a0 + PtConfig.cam_target + 8] = t0
                t0 = mem64[stack + frame.cz]
                mem64[a0 + PtConfig.cam_target + 16] = t0
                movi @t0, 0x3FDC000000000000                // tan_half = 0.4375
                mem64[a0 + PtConfig.cam_tan_half] = t0

                a0 = mem64[stack + frame.rad]
                movi @a1, 0x3FF7333333333333                // 1.45
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.cx]
                invoke fm.f64_add
                addr_stack @t0, frame.cfg
                mem64[t0 + PtConfig.cam_pos + 0] = r0

                a0 = mem64[stack + frame.rad]
                movi @a1, 0xBFFA666666666666                // -1.65
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.cy]
                invoke fm.f64_add
                addr_stack @t0, frame.cfg
                mem64[t0 + PtConfig.cam_pos + 8] = r0

                a0 = mem64[stack + frame.rad]
                movi @a1, 0x3FF2666666666666                // +1.15
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.cz]
                invoke fm.f64_add
                addr_stack @t0, frame.cfg
                mem64[t0 + PtConfig.cam_pos + 16] = r0

                // Soft key area light at center + (2.0*rad, -1.8*rad, 2.8*rad), radius = 0.4*rad, warm white (5.0, 4.7, 4.3)
                a0 = mem64[stack + frame.rad]
                movi @a1, rc.RC_F64_TWO
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.cx]
                invoke fm.f64_add
                addr_stack @t0, frame.cfg
                mem64[t0 + PtConfig.light_pos + 0] = r0

                a0 = mem64[stack + frame.rad]
                movi @a1, 0xBFFCCCCCCCCCCCCD                // -1.8
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.cy]
                invoke fm.f64_add
                addr_stack @t0, frame.cfg
                mem64[t0 + PtConfig.light_pos + 8] = r0

                a0 = mem64[stack + frame.rad]
                movi @a1, 0x4006666666666666                // +2.8
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.cz]
                invoke fm.f64_add
                addr_stack @t0, frame.cfg
                mem64[t0 + PtConfig.light_pos + 16] = r0

                a0 = mem64[stack + frame.rad]
                movi @a1, 0x3FD999999999999A                // 0.4
                invoke fm.f64_mul
                addr_stack @t0, frame.cfg
                mem64[t0 + PtConfig.light_radius] = r0
                movi @a0, 0x400199999999999A                // 2.2 (balanced AgX exposure across mm & m!)
                mem64[t0 + PtConfig.light_rgb + 0] = a0
                movi @a0, 0x4000666666666666                // 2.05
                mem64[t0 + PtConfig.light_rgb + 8] = a0
                movi @a0, 0x3FFE666666666666                // 1.9
                mem64[t0 + PtConfig.light_rgb + 16] = a0

                // Build 2-level BVH2 (TLAS + per-mesh BLAS) before tracing!
                a0 = mem64[stack + frame.sbase]
                invoke bvh.pt_scene_build_bvh

                a0 = mem64[stack + frame.sbase]
                addr_stack @a1, frame.cfg
                a2 = mem64[stack + frame.out_p]
                a3 = mem64[stack + frame.out_c]
                invoke pt_render_png
                mem64[stack + frame.cx] = r0
                mem64[stack + frame.cy] = r1

                a0 = mem64[stack + frame.sbase]
                invoke bvh.pt_scene_destroy

                a0 = mem64[stack + frame.sbase]
                movi @a1, 8192
                invoke linux.munmap

                r0 = mem64[stack + frame.cx]
                r1 = mem64[stack + frame.cy]
            end
        end
        ret
    end

end
