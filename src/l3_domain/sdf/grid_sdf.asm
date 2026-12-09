// src/l3_domain/sdf/grid_sdf.asm — Layer 3: High-Detail Sparse 256^3 2-Level Brick MagicaCSG SDF Engine
//                                  (32^3 Macro-Grid + 8^3 Sparse Bricks + Exact Voronoi + Barycentric UV
//                                   Color Transfer + Cross-Mesh smin + Multi-Thread-Ready 1x1 Sphere Tracer)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/abi/linux.asm, std/mem.asm,
//               std/math_ops.asm, std/os/linux.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_ops.asm" as mops
import "std/os/linux.asm" as linux

// ---- Sparse 256^3 Brick Volume Constants ----
GSDF_N           = 256
GSDF_B           = 32
GSDF_B3          = 32768
GSDF_MAX_BRICKS  = 16384

// Fixed-point scales:
//   - Stored voxel distance: i16 Q8.8 (256 = 1.0 fine voxel, range -128..+127 voxels)
//   - Narrow-band triangle math: Q6.6 (64 = 1.0 fine voxel -> 0..16384, guaranteed zero i64 overflow!)
GSDF_UNIT        = 256
GSDF_HALF        = 128
GSDF_GRAD_H      = 64                   // 0.25 fine voxel gradient delta (strictly < shell_r!)
GSDF_BIAS        = 4096
GSDF_EMPTY_DIST  = 2048

// Demand-paged mmap layout (67,293,184 B = ~64.2 MiB virtual, only ~2-6 MiB faulted):
GSDF_OFF_DIR     = 0                    // i32[32768]         =   131,072 B
GSDF_OFF_MACRO   = 131072               // u8[32768]          =    32,768 B
GSDF_OFF_ACTIVE  = 163840               // u32[16384]         =    65,536 B
GSDF_OFF_DIST    = 229376               // i16[16384 * 512]   = 16,777,216 B
GSDF_OFF_RGB     = 17006592             // u32[16384 * 512]   = 33,554,432 B
GSDF_OFF_MTAG    = 50561024             // u16[16384 * 512]   = 16,777,216 B
GSDF_MAP_BYTES   = 67338240

// Default crisp high-detail MagicaCSG parameters (Q8.8 fine voxels):
GSDF_DEF_SMOOTH  = 384                  // 1.5 fine voxels (~12mm subtle fillet across distinct parts!)
GSDF_DEF_SHELL   = 154                  // 0.60 fine voxels (~5mm crisp solid thickness, > 2 * GSDF_GRAD_H!)

// ---- SdfGrid Descriptor (128 bytes, caller-owned) ----
struct SdfGrid, layout=c
    map_p:         u64                  // +0   mmap base
    map_sz:        u64                  // +8   GSDF_MAP_BYTES
    b_dist_p:      u64                  // +16  *i16[4096 * 512]
    b_rgb_p:       u64                  // +24  *u32[4096 * 512]
    ox:            u64                  // +32  f64 world origin x
    oy:            u64                  // +40  f64 world origin y
    oz:            u64                  // +48  f64 world origin z
    cell:          u64                  // +56  f64 world size of 1 fine voxel
    inv_cell:      u64                  // +64  f64 256.0 / span
    smooth_k:      i32                  // +72  Q8.8 polynomial smin radius k
    shell_r:       i32                  // +76  Q8.8 thin clay shell thickness
    smooth_preset: u32                  // +80  0..3 live MagicaCSG preset index
    brick_count:   u32                  // +84  active allocated 8^3 bricks
    gmin_x:        i32                  // +88  tight active AABB min (Q8.8 fine voxels)
    gmin_y:        i32                  // +92
    gmin_z:        i32                  // +96
    gmax_x:        i32                  // +100 tight active AABB max (Q8.8 fine voxels)
    gmax_y:        i32                  // +104
    gmax_z:        i32                  // +108
    b_mtag_p:      u64                  // +112 *u16[4096 * 512]
    valid:         u32                  // +120 1 if grid holds a built scene
    _pad0:         u32                  // +124
end
assert SdfGrid.SIZE == 128

// ---- Band-Parallel Viewport Render Target (64 bytes) ----
struct SdfRenderTarget, layout=c
    rgba:    u64                        // +0   *u32 RGBA8 framebuffer
    zbuf:    u64                        // +8   *u32 Z-buffer
    fb_w:    u32                        // +16  framebuffer total width
    fb_h:    u32                        // +20  framebuffer total height
    vp_x:    u32                        // +24  viewport x
    vp_y:    u32                        // +28  viewport y
    vp_w:    u32                        // +32  viewport width
    vp_h:    u32                        // +36  viewport height
    step:    u32                        // +40  pixel step (1 = full native 1x1!)
    y_start: u32                        // +44  band start row in [0..vp_h)
    cam_p:   u64                        // +48  *StudioCam (112 B)
    y_end:   u32                        // +56  band end row (0 = full vp_h)
    _pad1:   u32                        // +60
end
assert SdfRenderTarget.SIZE == 64

// ---- Contracts ----

contract sdf_grid_init
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract sdf_grid_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract sdf_grid_cycle_smooth
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract sdf_grid_begin_build
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract sdf_grid_build_zslab
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

contract sdf_grid_finish_build
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract sdf_grid_build_from_meshes
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2560
    stack_net 0
end

contract sdf_grid_sample
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract sdf_grid_render_vp
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

contract _gsdf_lerp_rgb
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _gsdf_get_or_alloc_brick
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _gsdf_sample_vox_dist
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _gsdf_sample_vox_rgb
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _gsdf_sample_rgb
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract _gsdf_pt_tri_d2_bary
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// Packed single-local byte offsets
_G1_ABX     = 0
_G1_ABY     = 8
_G1_ABZ     = 16
_G1_ACX     = 24
_G1_ACY     = 32
_G1_ACZ     = 40
_G1_APX     = 48
_G1_APY     = 56
_G1_APZ     = 64
_G1_BPX     = 72
_G1_BPY     = 80
_G1_BPZ     = 88
_G1_CPX     = 96
_G1_CPY     = 104
_G1_CPZ     = 112
_G1_D1      = 120
_G1_D2      = 128
_G1_D3      = 136
_G1_D4      = 144
_G1_D5      = 152
_G1_D6      = 160
_G1_QX      = 168
_G1_QY      = 176
_G1_QZ      = 184
_G1_DONE    = 192
_G1_OUTVW   = 200
_G1_VQ      = 208
_G1_WQ      = 216

_G2_PA      = 0
_G2_PB      = 24
_G2_PC      = 48
_G2_PV      = 72
_G2_VW      = 96
_G2_MCNT    = 112
_G2_MI      = 120
_G2_MP      = 128
_G2_TI      = 136
_G2_TCNT    = 144
_G2_IX0     = 152
_G2_IX1     = 160
_G2_IY0     = 168
_G2_IY1     = 176
_G2_IZ0     = 184
_G2_IZ1     = 192
_G2_IX      = 200
_G2_IY      = 208
_G2_IZ      = 216
_G2_PAD     = 224
_G2_KSM     = 232
_G2_INV4K   = 240
_G2_INVK128 = 248
_G2_EX_P    = 256
_G2_SPAN    = 264
_G2_CX      = 272
_G2_CY      = 280
_G2_CZ      = 288
_G2_TEX_P   = 296
_G2_TEX_W   = 304
_G2_TEX_H   = 312
_G2_U0      = 320
_G2_U1      = 328
_G2_U2      = 336
_G2_V0      = 344
_G2_V1      = 352
_G2_V2      = 360
_G2_FLATRGB = 368
_G2_NX      = 376
_G2_NY      = 384
_G2_NZ      = 392
_G2_MAXD2   = 400
_G2_MAXDP   = 408
_G2_GMIN_X  = 416
_G2_GMIN_Y  = 424
_G2_GMIN_Z  = 432
_G2_GMAX_X  = 440
_G2_GMAX_Y  = 448
_G2_GMAX_Z  = 456
_G2_DNEW    = 464
_G2_VOXOFF  = 472
_G2_TRI_RGB = 480
_G2_FTW     = 488
_G2_FTH     = 496
_G2_ZLO     = 504
_G2_ZHI     = 512
_G2_WID     = 520

_G3_FX      = 0
_G3_FY      = 8
_G3_FZ      = 16
_G3_C00     = 24
_G3_C10     = 32
_G3_C01     = 40
_G3_C11     = 48
_G3_VX      = 56
_G3_VY      = 64
_G3_VZ      = 72

_G4_GCX     = 0
_G4_GCY     = 8
_G4_GCZ     = 16
_G4_DRX     = 24
_G4_DRY     = 32
_G4_DRZ     = 40
_G4_DUX     = 48
_G4_DUY     = 56
_G4_DUZ     = 64
_G4_RDX     = 72
_G4_RDY     = 80
_G4_RDZ     = 88
_G4_HVW     = 96
_G4_HVH     = 104
_G4_PX      = 112
_G4_PY      = 120
_G4_STEP    = 128
_G4_ROX     = 136
_G4_ROY     = 144
_G4_ROZ     = 152
_G4_GX      = 160
_G4_GY      = 168
_G4_GZ      = 176
_G4_MARCH_T = 184
_G4_HIT     = 192
_G4_NX      = 200
_G4_NY      = 208
_G4_NZ      = 216
_G4_AO      = 224
_G4_COL     = 232
_G4_KSCALE  = 240
_G4_BG_COL  = 248
_G4_YEND    = 256

region text

// ---- Lifecycle: Init / Destroy / Cycle Smoothness ----

align 4
sdf_grid_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, align 16
            let g @ abi.s0
            g = a0

            a0 = g
            a1 = SdfGrid.SIZE
            invoke mem.zero

            movi @a0, GSDF_MAP_BYTES
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[g + SdfGrid.map_p] = r0
                movi @t0, GSDF_MAP_BYTES
                mem64[g + SdfGrid.map_sz] = t0

                t1 = r0
                movi @t0, GSDF_OFF_DIST
                t1 += t0
                mem64[g + SdfGrid.b_dist_p] = t1

                t1 = r0
                movi @t0, GSDF_OFF_RGB
                t1 += t0
                mem64[g + SdfGrid.b_rgb_p] = t1

                t1 = r0
                movi @t0, GSDF_OFF_MTAG
                t1 += t0
                mem64[g + SdfGrid.b_mtag_p] = t1

                movi @t0, GSDF_DEF_SMOOTH
                mem32[g + SdfGrid.smooth_k] = t0:32
                movi @t0, GSDF_DEF_SHELL
                mem32[g + SdfGrid.shell_r] = t0:32
                t0 = 1
                mem32[g + SdfGrid.smooth_preset] = t0:32
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

align 4
sdf_grid_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, align 16
            let g @ abi.s0
            g = a0
            a0 = mem64[g + SdfGrid.map_p]
            if a0 ~= 0 then
                a1 = mem64[g + SdfGrid.map_sz]
                invoke linux.munmap
                t0 = 0
                mem64[g + SdfGrid.map_p] = t0
                mem64[g + SdfGrid.b_dist_p] = t0
                mem64[g + SdfGrid.b_rgb_p] = t0
                mem64[g + SdfGrid.b_mtag_p] = t0
                mem32[g + SdfGrid.valid] = t0:32
            end
        end
        ret
    end

align 4
sdf_grid_cycle_smooth:
    do
        let a0 @ abi.arg0
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = mem32[a0 + SdfGrid.smooth_preset]
        t0 += 1
        t0 &= 3
        mem32[a0 + SdfGrid.smooth_preset] = t0:32
        if t0 == 0 then
            t1 = 0
            mem32[a0 + SdfGrid.smooth_k] = t1:32
            movi @t1, 148
            mem32[a0 + SdfGrid.shell_r] = t1:32
        elseif t0 == 1 then
            movi @t1, 384
            mem32[a0 + SdfGrid.smooth_k] = t1:32
            movi @t1, 154
            mem32[a0 + SdfGrid.shell_r] = t1:32
        elseif t0 == 2 then
            movi @t1, 896
            mem32[a0 + SdfGrid.smooth_k] = t1:32
            movi @t1, 179
            mem32[a0 + SdfGrid.shell_r] = t1:32
        else
            movi @t1, 1792
            mem32[a0 + SdfGrid.smooth_k] = t1:32
            movi @t1, 210
            mem32[a0 + SdfGrid.shell_r] = t1:32
        end
        r0 = t0
        ret
    end

align 4
_gsdf_lerp_rgb:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        let a3 @ abi.arg3, a4 @ abi.arg4

        if a2 <s 0 then
            a2 = 0
        elseif a2 >s 256 then
            a2 = 256
        end
        a3 = 256
        a3 -= a2

        t0 = a0
        t0 &= 0xFF
        t0 *= a3
        t1 = a1
        t1 &= 0xFF
        t1 *= a2
        t0 += t1
        t0 >>= 8
        a4 = t0

        t0 = a0
        t0 >>= 8
        t0 &= 0xFF
        t0 *= a3
        t1 = a1
        t1 >>= 8
        t1 &= 0xFF
        t1 *= a2
        t0 += t1
        t0 >>= 8
        t0 <<= 8
        a4 |= t0

        t0 = a0
        t0 >>= 16
        t0 &= 0xFF
        t0 *= a3
        t1 = a1
        t1 >>= 16
        t1 &= 0xFF
        t1 *= a2
        t0 += t1
        t0 >>= 8
        t0 <<= 16
        a4 |= t0

        r0 = a4
        ret
    end

// Lock-free per-Z-slab brick allocator: worker wid (0..7) owns bricks [wid*2048 .. wid*2048 + 2047]!
// Per-slab state lives at map_p + GSDF_OFF_ACTIVE + wid*64 (+0 cnt:u64, +8..+48 gmin/gmax).
align 4
_gsdf_get_or_alloc_brick:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        let a4 @ abi.arg4, a5 @ abi.arg5

        // Save wid (a4) into high bits? No, compute dir offset first, keep wid in a4!
        t0 = a3
        t0 <<= 10
        t1 = a2
        t1 <<= 5
        t0 |= t1
        t0 |= a1
        t0 <<= 2                                // dir byte offset

        a3 = a0                                 // save grid_p across r0 (=x0 on aapcs64)
        a5 = mem64[a3 + SdfGrid.map_p]
        r0 = mem32[a5 + t0]
        movi @t1, 0xFFFFFFFF
        if r0 == t1 then
            // Read worker wid's private brick counter at map_p + GSDF_OFF_ACTIVE + wid*64
            a1 = a4
            a1 <<= 6
            movi @a2, GSDF_OFF_ACTIVE
            a1 += a2
            a1 += a5                            // &slab[wid].cnt
            r0 = mem64[a1 + 0]
            movi @t1, 2048                      // 16384 / 8 bricks per Z-slab!
            if r0 >=u t1 then
                r0 = -1
            else
                t1 = r0
                t1 += 1
                mem64[a1 + 0] = t1
                a4 <<= 11                       // wid * 2048
                r0 += a4                        // global brick_id in [wid*2048 .. wid*2048+2047]
                mem32[a5 + t0] = r0:32

                a1 = r0
                a1 <<= 10
                a2 = mem64[a3 + SdfGrid.b_dist_p]
                a2 += a1
                a5 = mem64[a3 + SdfGrid.b_mtag_p]
                a5 += a1
                movi @a4, 0x7FFF7FFF7FFF7FFF
                t1 = -1
                t0 = 0
                while t0 <u 1024 do
                    mem64[a2 + t0] = a4
                    mem64[a5 + t0] = t1
                    t0 += 8
                end
                a1 = r0
                a1 <<= 11
                a2 = mem64[a3 + SdfGrid.b_rgb_p]
                a2 += a1
                movi @a4, 0x00B8C0C800B8C0C8
                t0 = 0
                while t0 <u 2048 do
                    mem64[a2 + t0] = a4
                    t0 += 8
                end
            end
        end
        ret
    end

align 4
_gsdf_pt_tri_d2_bary:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[224]), align 16
            let pp @ abi.s0, ap @ abi.s1, pbp @ abi.s2, cp @ abi.s3
            pp = a0
            ap = a1
            pbp = a2
            cp = a3
            mem64[stack + frame.s + _G1_OUTVW] = a4
            t0 = 0
            mem64[stack + frame.s + _G1_DONE] = t0
            mem64[stack + frame.s + _G1_VQ] = t0
            mem64[stack + frame.s + _G1_WQ] = t0

            t0 = mem64[pbp + 0]
            t1 = mem64[ap + 0]
            t0 -= t1
            mem64[stack + frame.s + _G1_ABX] = t0
            t0 = mem64[pbp + 8]
            t1 = mem64[ap + 8]
            t0 -= t1
            mem64[stack + frame.s + _G1_ABY] = t0
            t0 = mem64[pbp + 16]
            t1 = mem64[ap + 16]
            t0 -= t1
            mem64[stack + frame.s + _G1_ABZ] = t0

            t0 = mem64[cp + 0]
            t1 = mem64[ap + 0]
            t0 -= t1
            mem64[stack + frame.s + _G1_ACX] = t0
            t0 = mem64[cp + 8]
            t1 = mem64[ap + 8]
            t0 -= t1
            mem64[stack + frame.s + _G1_ACY] = t0
            t0 = mem64[cp + 16]
            t1 = mem64[ap + 16]
            t0 -= t1
            mem64[stack + frame.s + _G1_ACZ] = t0

            t0 = mem64[pp + 0]
            t1 = mem64[ap + 0]
            t0 -= t1
            mem64[stack + frame.s + _G1_APX] = t0
            t0 = mem64[pp + 8]
            t1 = mem64[ap + 8]
            t0 -= t1
            mem64[stack + frame.s + _G1_APY] = t0
            t0 = mem64[pp + 16]
            t1 = mem64[ap + 16]
            t0 -= t1
            mem64[stack + frame.s + _G1_APZ] = t0

            a0 = mem64[stack + frame.s + _G1_ABX]
            a1 = mem64[stack + frame.s + _G1_APX]
            a0 *= a1
            t0 = mem64[stack + frame.s + _G1_ABY]
            t1 = mem64[stack + frame.s + _G1_APY]
            t0 *= t1
            a0 += t0
            t0 = mem64[stack + frame.s + _G1_ABZ]
            t1 = mem64[stack + frame.s + _G1_APZ]
            t0 *= t1
            a0 += t0
            if_arch aarch64
                asr @a0, @a0, 8
            elseif_arch x86_64
                sar @a0, 8
            end
            mem64[stack + frame.s + _G1_D1] = a0

            a0 = mem64[stack + frame.s + _G1_ACX]
            a1 = mem64[stack + frame.s + _G1_APX]
            a0 *= a1
            t0 = mem64[stack + frame.s + _G1_ACY]
            t1 = mem64[stack + frame.s + _G1_APY]
            t0 *= t1
            a0 += t0
            t0 = mem64[stack + frame.s + _G1_ACZ]
            t1 = mem64[stack + frame.s + _G1_APZ]
            t0 *= t1
            a0 += t0
            if_arch aarch64
                asr @a0, @a0, 8
            elseif_arch x86_64
                sar @a0, 8
            end
            mem64[stack + frame.s + _G1_D2] = a0

            t0 = mem64[stack + frame.s + _G1_D1]
            t1 = mem64[stack + frame.s + _G1_D2]
            if t0 <=s 0 then
                if t1 <=s 0 then
                    t0 = mem64[ap + 0]
                    mem64[stack + frame.s + _G1_QX] = t0
                    t0 = mem64[ap + 8]
                    mem64[stack + frame.s + _G1_QY] = t0
                    t0 = mem64[ap + 16]
                    mem64[stack + frame.s + _G1_QZ] = t0
                    t0 = 1
                    mem64[stack + frame.s + _G1_DONE] = t0
                end
            end

            t0 = mem64[stack + frame.s + _G1_DONE]
            if t0 == 0 then
                t0 = mem64[pp + 0]
                t1 = mem64[pbp + 0]
                t0 -= t1
                mem64[stack + frame.s + _G1_BPX] = t0
                t0 = mem64[pp + 8]
                t1 = mem64[pbp + 8]
                t0 -= t1
                mem64[stack + frame.s + _G1_BPY] = t0
                t0 = mem64[pp + 16]
                t1 = mem64[pbp + 16]
                t0 -= t1
                mem64[stack + frame.s + _G1_BPZ] = t0

                a0 = mem64[stack + frame.s + _G1_ABX]
                a1 = mem64[stack + frame.s + _G1_BPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_ABY]
                t1 = mem64[stack + frame.s + _G1_BPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _G1_ABZ]
                t1 = mem64[stack + frame.s + _G1_BPZ]
                t0 *= t1
                a0 += t0
                if_arch aarch64
                    asr @a0, @a0, 8
                elseif_arch x86_64
                    sar @a0, 8
                end
                mem64[stack + frame.s + _G1_D3] = a0

                a0 = mem64[stack + frame.s + _G1_ACX]
                a1 = mem64[stack + frame.s + _G1_BPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_ACY]
                t1 = mem64[stack + frame.s + _G1_BPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _G1_ACZ]
                t1 = mem64[stack + frame.s + _G1_BPZ]
                t0 *= t1
                a0 += t0
                if_arch aarch64
                    asr @a0, @a0, 8
                elseif_arch x86_64
                    sar @a0, 8
                end
                mem64[stack + frame.s + _G1_D4] = a0

                t0 = mem64[stack + frame.s + _G1_D3]
                t1 = mem64[stack + frame.s + _G1_D4]
                if t0 >=s 0 then
                    if t1 <=s t0 then
                        t0 = mem64[pbp + 0]
                        mem64[stack + frame.s + _G1_QX] = t0
                        t0 = mem64[pbp + 8]
                        mem64[stack + frame.s + _G1_QY] = t0
                        t0 = mem64[pbp + 16]
                        mem64[stack + frame.s + _G1_QZ] = t0
                        movi @t0, 4096
                        mem64[stack + frame.s + _G1_VQ] = t0
                        t0 = 1
                        mem64[stack + frame.s + _G1_DONE] = t0
                    end
                end
            end

            t0 = mem64[stack + frame.s + _G1_DONE]
            if t0 == 0 then
                a0 = mem64[stack + frame.s + _G1_D1]
                a1 = mem64[stack + frame.s + _G1_D4]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_D3]
                t1 = mem64[stack + frame.s + _G1_D2]
                t0 *= t1
                a0 -= t0
                if a0 <=s 0 then
                    t0 = mem64[stack + frame.s + _G1_D1]
                    t1 = mem64[stack + frame.s + _G1_D3]
                    if t0 >=s 0 then
                        if t1 <=s 0 then
                            a1 = t0
                            a1 -= t1
                            if a1 >s 0 then
                                a0 = t0
                                a0 <<= 12
                                invoke mops.div_s64_checked
                                a2 = r0
                                mem64[stack + frame.s + _G1_VQ] = a2
                                a0 = mem64[stack + frame.s + _G1_ABX]
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 12
                                elseif_arch x86_64
                                    sar @a0, 12
                                end
                                t0 = mem64[ap + 0]
                                t0 += a0
                                mem64[stack + frame.s + _G1_QX] = t0

                                a0 = mem64[stack + frame.s + _G1_ABY]
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 12
                                elseif_arch x86_64
                                    sar @a0, 12
                                end
                                t0 = mem64[ap + 8]
                                t0 += a0
                                mem64[stack + frame.s + _G1_QY] = t0

                                a0 = mem64[stack + frame.s + _G1_ABZ]
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 12
                                elseif_arch x86_64
                                    sar @a0, 12
                                end
                                t0 = mem64[ap + 16]
                                t0 += a0
                                mem64[stack + frame.s + _G1_QZ] = t0
                                t0 = 1
                                mem64[stack + frame.s + _G1_DONE] = t0
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.s + _G1_DONE]
            if t0 == 0 then
                t0 = mem64[pp + 0]
                t1 = mem64[cp + 0]
                t0 -= t1
                mem64[stack + frame.s + _G1_CPX] = t0
                t0 = mem64[pp + 8]
                t1 = mem64[cp + 8]
                t0 -= t1
                mem64[stack + frame.s + _G1_CPY] = t0
                t0 = mem64[pp + 16]
                t1 = mem64[cp + 16]
                t0 -= t1
                mem64[stack + frame.s + _G1_CPZ] = t0

                a0 = mem64[stack + frame.s + _G1_ABX]
                a1 = mem64[stack + frame.s + _G1_CPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_ABY]
                t1 = mem64[stack + frame.s + _G1_CPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _G1_ABZ]
                t1 = mem64[stack + frame.s + _G1_CPZ]
                t0 *= t1
                a0 += t0
                if_arch aarch64
                    asr @a0, @a0, 8
                elseif_arch x86_64
                    sar @a0, 8
                end
                mem64[stack + frame.s + _G1_D5] = a0

                a0 = mem64[stack + frame.s + _G1_ACX]
                a1 = mem64[stack + frame.s + _G1_CPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_ACY]
                t1 = mem64[stack + frame.s + _G1_CPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _G1_ACZ]
                t1 = mem64[stack + frame.s + _G1_CPZ]
                t0 *= t1
                a0 += t0
                if_arch aarch64
                    asr @a0, @a0, 8
                elseif_arch x86_64
                    sar @a0, 8
                end
                mem64[stack + frame.s + _G1_D6] = a0

                t0 = mem64[stack + frame.s + _G1_D6]
                t1 = mem64[stack + frame.s + _G1_D5]
                if t0 >=s 0 then
                    if t1 <=s t0 then
                        t0 = mem64[cp + 0]
                        mem64[stack + frame.s + _G1_QX] = t0
                        t0 = mem64[cp + 8]
                        mem64[stack + frame.s + _G1_QY] = t0
                        t0 = mem64[cp + 16]
                        mem64[stack + frame.s + _G1_QZ] = t0
                        movi @t0, 4096
                        mem64[stack + frame.s + _G1_WQ] = t0
                        t0 = 1
                        mem64[stack + frame.s + _G1_DONE] = t0
                    end
                end
            end

            t0 = mem64[stack + frame.s + _G1_DONE]
            if t0 == 0 then
                a0 = mem64[stack + frame.s + _G1_D5]
                a1 = mem64[stack + frame.s + _G1_D2]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_D1]
                t1 = mem64[stack + frame.s + _G1_D6]
                t0 *= t1
                a0 -= t0
                if a0 <=s 0 then
                    t0 = mem64[stack + frame.s + _G1_D2]
                    t1 = mem64[stack + frame.s + _G1_D6]
                    if t0 >=s 0 then
                        if t1 <=s 0 then
                            a1 = t0
                            a1 -= t1
                            if a1 >s 0 then
                                a0 = t0
                                a0 <<= 12
                                invoke mops.div_s64_checked
                                a2 = r0
                                mem64[stack + frame.s + _G1_WQ] = a2
                                a0 = mem64[stack + frame.s + _G1_ACX]
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 12
                                elseif_arch x86_64
                                    sar @a0, 12
                                end
                                t0 = mem64[ap + 0]
                                t0 += a0
                                mem64[stack + frame.s + _G1_QX] = t0

                                a0 = mem64[stack + frame.s + _G1_ACY]
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 12
                                elseif_arch x86_64
                                    sar @a0, 12
                                end
                                t0 = mem64[ap + 8]
                                t0 += a0
                                mem64[stack + frame.s + _G1_QY] = t0

                                a0 = mem64[stack + frame.s + _G1_ACZ]
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 12
                                elseif_arch x86_64
                                    sar @a0, 12
                                end
                                t0 = mem64[ap + 16]
                                t0 += a0
                                mem64[stack + frame.s + _G1_QZ] = t0
                                t0 = 1
                                mem64[stack + frame.s + _G1_DONE] = t0
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.s + _G1_DONE]
            if t0 == 0 then
                a0 = mem64[stack + frame.s + _G1_D3]
                a1 = mem64[stack + frame.s + _G1_D6]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_D5]
                t1 = mem64[stack + frame.s + _G1_D4]
                t0 *= t1
                a0 -= t0
                if a0 <=s 0 then
                    t0 = mem64[stack + frame.s + _G1_D4]
                    t1 = mem64[stack + frame.s + _G1_D3]
                    t0 -= t1
                    a2 = mem64[stack + frame.s + _G1_D5]
                    a3 = mem64[stack + frame.s + _G1_D6]
                    a2 -= a3
                    if t0 >=s 0 then
                        if a2 >=s 0 then
                            a1 = t0
                            a1 += a2
                            if a1 >s 0 then
                                a0 = t0
                                a0 <<= 12
                                invoke mops.div_s64_checked
                                a2 = r0
                                mem64[stack + frame.s + _G1_WQ] = a2
                                movi @t0, 4096
                                t0 -= a2
                                mem64[stack + frame.s + _G1_VQ] = t0

                                a0 = mem64[cp + 0]
                                t0 = mem64[pbp + 0]
                                a0 -= t0
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 12
                                elseif_arch x86_64
                                    sar @a0, 12
                                end
                                t0 += a0
                                mem64[stack + frame.s + _G1_QX] = t0

                                a0 = mem64[cp + 8]
                                t0 = mem64[pbp + 8]
                                a0 -= t0
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 12
                                elseif_arch x86_64
                                    sar @a0, 12
                                end
                                t0 += a0
                                mem64[stack + frame.s + _G1_QY] = t0

                                a0 = mem64[cp + 16]
                                t0 = mem64[pbp + 16]
                                a0 -= t0
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 12
                                elseif_arch x86_64
                                    sar @a0, 12
                                end
                                t0 += a0
                                mem64[stack + frame.s + _G1_QZ] = t0
                                t0 = 1
                                mem64[stack + frame.s + _G1_DONE] = t0
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.s + _G1_DONE]
            if t0 == 0 then
                a0 = mem64[stack + frame.s + _G1_D3]
                a1 = mem64[stack + frame.s + _G1_D6]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_D5]
                t1 = mem64[stack + frame.s + _G1_D4]
                t0 *= t1
                a0 -= t0
                a2 = a0

                a0 = mem64[stack + frame.s + _G1_D5]
                a1 = mem64[stack + frame.s + _G1_D2]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_D1]
                t1 = mem64[stack + frame.s + _G1_D6]
                t0 *= t1
                a0 -= t0
                a3 = a0

                a0 = mem64[stack + frame.s + _G1_D1]
                a1 = mem64[stack + frame.s + _G1_D4]
                a0 *= a1
                t0 = mem64[stack + frame.s + _G1_D3]
                t1 = mem64[stack + frame.s + _G1_D2]
                t0 *= t1
                a0 -= t0

                a1 = a2
                a1 += a3
                a1 += a0
                if a1 >s 0 then
                    mem64[stack + frame.s + _G1_CPX] = a0
                    mem64[stack + frame.s + _G1_CPY] = a1
                    a0 = a3
                    a0 <<= 12
                    invoke mops.div_s64_checked
                    mem64[stack + frame.s + _G1_VQ] = r0
                    a0 = mem64[stack + frame.s + _G1_CPX]
                    a0 <<= 12
                    a1 = mem64[stack + frame.s + _G1_CPY]
                    invoke mops.div_s64_checked
                    mem64[stack + frame.s + _G1_WQ] = r0

                    a2 = mem64[stack + frame.s + _G1_VQ]
                    a3 = mem64[stack + frame.s + _G1_WQ]

                    a0 = mem64[stack + frame.s + _G1_ABX]
                    a0 *= a2
                    t0 = mem64[stack + frame.s + _G1_ACX]
                    t0 *= a3
                    a0 += t0
                    if_arch aarch64
                        asr @a0, @a0, 12
                    elseif_arch x86_64
                        sar @a0, 12
                    end
                    t0 = mem64[ap + 0]
                    t0 += a0
                    mem64[stack + frame.s + _G1_QX] = t0

                    a0 = mem64[stack + frame.s + _G1_ABY]
                    a0 *= a2
                    t0 = mem64[stack + frame.s + _G1_ACY]
                    t0 *= a3
                    a0 += t0
                    if_arch aarch64
                        asr @a0, @a0, 12
                    elseif_arch x86_64
                        sar @a0, 12
                    end
                    t0 = mem64[ap + 8]
                    t0 += a0
                    mem64[stack + frame.s + _G1_QY] = t0

                    a0 = mem64[stack + frame.s + _G1_ABZ]
                    a0 *= a2
                    t0 = mem64[stack + frame.s + _G1_ACZ]
                    t0 *= a3
                    a0 += t0
                    if_arch aarch64
                        asr @a0, @a0, 12
                    elseif_arch x86_64
                        sar @a0, 12
                    end
                    t0 = mem64[ap + 16]
                    t0 += a0
                    mem64[stack + frame.s + _G1_QZ] = t0
                else
                    t0 = mem64[ap + 0]
                    mem64[stack + frame.s + _G1_QX] = t0
                    t0 = mem64[ap + 8]
                    mem64[stack + frame.s + _G1_QY] = t0
                    t0 = mem64[ap + 16]
                    mem64[stack + frame.s + _G1_QZ] = t0
                end
            end

            a0 = mem64[stack + frame.s + _G1_OUTVW]
            t0 = mem64[stack + frame.s + _G1_VQ]
            mem64[a0 + 0] = t0
            t0 = mem64[stack + frame.s + _G1_WQ]
            mem64[a0 + 8] = t0

            t0 = mem64[pp + 0]
            t1 = mem64[stack + frame.s + _G1_QX]
            t0 -= t1
            t0 *= t0
            r0 = t0
            t0 = mem64[pp + 8]
            t1 = mem64[stack + frame.s + _G1_QY]
            t0 -= t1
            t0 *= t0
            r0 += t0
            t0 = mem64[pp + 16]
            t1 = mem64[stack + frame.s + _G1_QZ]
            t0 -= t1
            t0 *= t0
            r0 += t0
        end
        ret
    end

// ---- Phase 0: Prepare 256^3 Bounds & Clear 32^3 Directory (~0.02 ms) ----
align 4
sdf_grid_begin_build:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, locals(s: u8[32]), align 16
            let g @ abi.s0, inv @ abi.s1
            g = a0
            inv = a1
            t0 = mem64[g + SdfGrid.b_dist_p]
            if t0 == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_sub
                mem64[stack + frame.s + 0] = r0

                a0 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.s + 0]
                invoke fm.f64_max
                mem64[stack + frame.s + 0] = r0

                a0 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.s + 0]
                invoke fm.f64_max
                a0 := r0
                movi @a1, 0x3F1A36E2EB1C432D
                invoke fm.f64_max
                a0 := r0
                movi @a1, 0x3FF147AE147AE148
                invoke fm.f64_mul
                mem64[stack + frame.s + 0] = r0

                a0 := r0
                movi @a1, 0x4070000000000000
                invoke fm.f64_div
                mem64[g + SdfGrid.cell] = r0
                movi @a0, 0x4070000000000000
                a1 = mem64[stack + frame.s + 0]
                invoke fm.f64_div
                mem64[g + SdfGrid.inv_cell] = r0

                a0 = mem64[stack + frame.s + 0]
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                mem64[stack + frame.s + 0] = r0

                a0 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_add
                a0 := r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.s + 0]
                invoke fm.f64_sub
                mem64[g + SdfGrid.ox] = r0

                a0 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_add
                a0 := r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.s + 0]
                invoke fm.f64_sub
                mem64[g + SdfGrid.oy] = r0

                a0 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_add
                a0 := r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.s + 0]
                invoke fm.f64_sub
                mem64[g + SdfGrid.oz] = r0

                // Clear 32^3 brick directory (128 KiB -> ~15us)
                a0 = mem64[g + SdfGrid.map_p]
                t0 = 0
                movi @t1, 131072
                a1 = -1
                while t0 <u t1 do
                    mem64[a0 + t0] = a1
                    t0 += 8
                end

                // Reset 8 per-slab states (cnt=0, gmin=254, gmax=1) at map_p + GSDF_OFF_ACTIVE
                movi @t0, GSDF_OFF_ACTIVE
                a0 += t0
                t0 = 0
                while t0 <u 8 do
                    a1 = t0
                    a1 <<= 6
                    a1 += a0
                    t1 = 0
                    mem64[a1 + 0] = t1
                    t1 = 254
                    mem64[a1 + 8] = t1
                    mem64[a1 + 16] = t1
                    mem64[a1 + 24] = t1
                    t1 = 1
                    mem64[a1 + 32] = t1
                    mem64[a1 + 40] = t1
                    mem64[a1 + 48] = t1
                    t0 += 1
                end
                t0 = 0
                mem32[g + SdfGrid.brick_count] = t0:32
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Phase 1 (8-Way Lock-Free Parallel!): Voxelize Z-Slab wid (0..7) + Intra-Brick Sweep! ----
align 4
sdf_grid_build_zslab:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(s: u8[544]), align 16
            let g @ abi.s0, arr @ abi.s1, wid @ abi.s2, bdist @ abi.s3, brgb @ abi.s4
            g = a0
            arr = a1
            mem64[stack + frame.s + _G2_MCNT] = a2
            wid = a3
            mem64[stack + frame.s + _G2_WID] = a3
            bdist = mem64[g + SdfGrid.b_dist_p]
            brgb = mem64[g + SdfGrid.b_rgb_p]

            if bdist ~= 0 then
                // This worker owns disjoint Z-slab [wid*32 .. wid*32+31] clamped to [1..254]!
                t0 = wid
                t0 <<= 5
                if t0 <s 1 then
                    t0 = 1
                end
                mem64[stack + frame.s + _G2_ZLO] = t0
                t0 = wid
                t0 <<= 5
                t0 += 31
                if t0 >s 254 then
                    t0 = 254
                end
                mem64[stack + frame.s + _G2_ZHI] = t0

                t0 = mem32[g + SdfGrid.smooth_k]
                mem64[stack + frame.s + _G2_KSM] = t0
                if t0 >s 0 then
                    a0 = t0
                    a0 <<= 2
                    invoke fm.i64_to_f64
                    a1 = r0
                    movi @a0, 0x4170000000000000
                    invoke fm.f64_div
                    a0 := r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.s + _G2_INV4K] = r0

                    a0 = mem64[stack + frame.s + _G2_KSM]
                    invoke fm.i64_to_f64
                    a1 = r0
                    movi @a0, 0x40E0000000000000
                    invoke fm.f64_div
                    a0 := r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.s + _G2_INVK128] = r0

                    // Tight pad = 1 for crisp presets (k <= 384 -> 4x faster!), pad = 2 for smooth/organic!
                    t0 = mem64[stack + frame.s + _G2_KSM]
                    if t0 <=s 384 then
                        t0 = 1
                    else
                        t0 = 2
                    end
                    mem64[stack + frame.s + _G2_PAD] = t0
                else
                    t0 = 0
                    mem64[stack + frame.s + _G2_INV4K] = t0
                    mem64[stack + frame.s + _G2_INVK128] = t0
                    t0 = 1
                    mem64[stack + frame.s + _G2_PAD] = t0
                end

                t0 = mem64[stack + frame.s + _G2_PAD]
                t0 <<= 6
                t0 += 32
                mem64[stack + frame.s + _G2_MAXDP] = t0
                t0 *= t0
                mem64[stack + frame.s + _G2_MAXD2] = t0

                t0 = 254
                mem64[stack + frame.s + _G2_GMIN_X] = t0
                mem64[stack + frame.s + _G2_GMIN_Y] = t0
                mem64[stack + frame.s + _G2_GMIN_Z] = t0
                t0 = 1
                mem64[stack + frame.s + _G2_GMAX_X] = t0
                mem64[stack + frame.s + _G2_GMAX_Y] = t0
                mem64[stack + frame.s + _G2_GMAX_Z] = t0

                t0 = 0
                mem64[stack + frame.s + _G2_MI] = t0
                t1 = mem64[stack + frame.s + _G2_MCNT]
                while t0 <u t1 do
                    a0 = t0
                    a0 <<= 3
                    a0 = mem64[arr + a0]
                    mem64[stack + frame.s + _G2_MP] = a0

                    t0 = 0
                    mem64[stack + frame.s + _G2_EX_P] = t0
                    t0 = mem32[a0 + abi0.EditMesh.flags]
                    t0 &= abi0.MESH_FLAG_HAS_EXTRA
                    if t0 ~= 0 then
                        t0 = mem64[a0 + abi0.EditMesh.name_off]
                        mem64[stack + frame.s + _G2_EX_P] = t0
                    end

                    t0 = mem32[a0 + abi0.EditMesh.mat_rgba]
                    t0 &= 0x00FFFFFF
                    mem64[stack + frame.s + _G2_FLATRGB] = t0

                    t0 = mem32[a0 + abi0.EditMesh.tri_count]
                    mem64[stack + frame.s + _G2_TCNT] = t0
                    t0 = 0
                    mem64[stack + frame.s + _G2_TI] = t0
                    t1 = mem64[stack + frame.s + _G2_TCNT]
                    while t0 <u t1 do
                        a0 = mem64[stack + frame.s + _G2_MP]
                        a1 = t0
                        a1 <<= 2

                        a2 = mem64[a0 + abi0.EditMesh.tris_i0]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + _G2_CX] = a3
                        a2 = mem64[a0 + abi0.EditMesh.tris_i1]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + _G2_CY] = a3
                        a2 = mem64[a0 + abi0.EditMesh.tris_i2]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + _G2_CZ] = a3

                        // FAST Z-SLAB EARLY REJECT: skip ~87% of triangles per worker BEFORE UV/X/Y/Normal!
                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CX]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PA + 16] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CY]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PB + 16] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CZ]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PC + 16] = r0

                        // Compute triangle [iz0..iz1] and test overlap with [ZLO..ZHI]!
                        t0 = mem64[stack + frame.s + _G2_PA + 16]
                        t1 = mem64[stack + frame.s + _G2_PB + 16]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _G2_PC + 16]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                            asr @t0, @t0, 6
                        elseif_arch x86_64
                            sar @t0, 6
                        end
                        t1 = mem64[stack + frame.s + _G2_PAD]
                        t0 -= t1
                        a0 = t0                         // tri_iz0

                        t0 = mem64[stack + frame.s + _G2_PA + 16]
                        t1 = mem64[stack + frame.s + _G2_PB + 16]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _G2_PC + 16]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                            asr @t0, @t0, 6
                        elseif_arch x86_64
                            sar @t0, 6
                        end
                        t1 = mem64[stack + frame.s + _G2_PAD]
                        t0 += t1                        // tri_iz1

                        a1 = mem64[stack + frame.s + _G2_ZLO]
                        a2 = mem64[stack + frame.s + _G2_ZHI]
                        if t0 <s a1 then
                            a3 = 0                      // outside below slab -> skip!
                        elseif a0 >s a2 then
                            a3 = 0                      // outside above slab -> skip!
                        else
                            a3 = 1
                        end

                        if a3 ~= 0 then
                        a0 = mem64[stack + frame.s + _G2_MP]
                        t0 = 0
                        mem64[stack + frame.s + _G2_TEX_P] = t0
                        t0 = mem64[stack + frame.s + _G2_EX_P]
                        if t0 ~= 0 then
                            a1 = 0
                            a2 = mem64[a0 + abi0.EditMesh.tri_tags]
                            if a2 ~= 0 then
                                t1 = mem64[stack + frame.s + _G2_TI]
                                t1 <<= 1
                                a1 = mem16[a2 + t1]
                                if a1 >u 3 then
                                    a1 = 0
                                end
                            end
                            a3 = 0
                            a2 = 0
                            t1 = 0
                            if a1 >=u 1 then
                                a1 -= 1
                                a2 = 24
                                a1 *= a2
                                a2 = t0
                                a2 += abi0.MeshExtra.tex_extra
                                a2 += a1
                                a3 = mem64[a2 + 0]
                                if a3 ~= 0 then
                                    t1 = mem32[a2 + 12]
                                    a2 = mem32[a2 + 8]
                                end
                            end
                            if a3 == 0 then
                                a3 = mem64[t0 + abi0.MeshExtra.tex_rgba]
                                a2 = mem32[t0 + abi0.MeshExtra.tex_w]
                                t1 = mem32[t0 + abi0.MeshExtra.tex_h]
                            end
                            if a3 ~= 0 then
                                if a2 >u 0 then
                                    if t1 >u 0 then
                                        mem64[stack + frame.s + _G2_TEX_P] = a3
                                        mem64[stack + frame.s + _G2_TEX_W] = a2
                                        mem64[stack + frame.s + _G2_TEX_H] = t1
                                        a0 = a2
                                        a0 <<= 12
                                        invoke fm.i64_to_f64
                                        mem64[stack + frame.s + _G2_FTW] = r0
                                        a0 = mem64[stack + frame.s + _G2_TEX_H]
                                        a0 <<= 12
                                        invoke fm.i64_to_f64
                                        mem64[stack + frame.s + _G2_FTH] = r0

                                        t0 = mem64[stack + frame.s + _G2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                        a0 = mem64[stack + frame.s + _G2_CX]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 := r0
                                        a1 = mem64[stack + frame.s + _G2_FTW]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        invoke fm.f64_to_i64_trunc
                                        mem64[stack + frame.s + _G2_U0] = r0

                                        t0 = mem64[stack + frame.s + _G2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                        a0 = mem64[stack + frame.s + _G2_CY]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 := r0
                                        a1 = mem64[stack + frame.s + _G2_FTW]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        invoke fm.f64_to_i64_trunc
                                        mem64[stack + frame.s + _G2_U1] = r0

                                        t0 = mem64[stack + frame.s + _G2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                        a0 = mem64[stack + frame.s + _G2_CZ]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 := r0
                                        a1 = mem64[stack + frame.s + _G2_FTW]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        invoke fm.f64_to_i64_trunc
                                        mem64[stack + frame.s + _G2_U2] = r0

                                        t0 = mem64[stack + frame.s + _G2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                        a0 = mem64[stack + frame.s + _G2_CX]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 := r0
                                        a1 = mem64[stack + frame.s + _G2_FTH]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        invoke fm.f64_to_i64_trunc
                                        mem64[stack + frame.s + _G2_V0] = r0

                                        t0 = mem64[stack + frame.s + _G2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                        a0 = mem64[stack + frame.s + _G2_CY]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 := r0
                                        a1 = mem64[stack + frame.s + _G2_FTH]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        invoke fm.f64_to_i64_trunc
                                        mem64[stack + frame.s + _G2_V1] = r0

                                        t0 = mem64[stack + frame.s + _G2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                        a0 = mem64[stack + frame.s + _G2_CZ]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 := r0
                                        a1 = mem64[stack + frame.s + _G2_FTH]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        invoke fm.f64_to_i64_trunc
                                        mem64[stack + frame.s + _G2_V2] = r0
                                    end
                                end
                            end
                        end

                        // Convert v0, v1, v2 to grid Q6.6 (64 = 1.0 fine voxel)
                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CX]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.ox]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PA + 0] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CX]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oy]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PA + 8] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CX]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PA + 16] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CY]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.ox]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PB + 0] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CY]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oy]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PB + 8] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CY]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PB + 16] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CZ]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.ox]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PC + 0] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CZ]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oy]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PC + 8] = r0

                        a2 = mem64[stack + frame.s + _G2_MP]
                        a3 = mem64[stack + frame.s + _G2_CZ]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _G2_PC + 16] = r0

                        // Unit plane normal (nx, ny, nz) in Q12
                        a0 = mem64[stack + frame.s + _G2_PB + 8]
                        t0 = mem64[stack + frame.s + _G2_PA + 8]
                        a0 -= t0
                        a1 = mem64[stack + frame.s + _G2_PC + 16]
                        t0 = mem64[stack + frame.s + _G2_PA + 16]
                        a1 -= t0
                        a0 *= a1
                        a2 = mem64[stack + frame.s + _G2_PB + 16]
                        t0 = mem64[stack + frame.s + _G2_PA + 16]
                        a2 -= t0
                        a3 = mem64[stack + frame.s + _G2_PC + 8]
                        t0 = mem64[stack + frame.s + _G2_PA + 8]
                        a3 -= t0
                        a2 *= a3
                        a0 -= a2
                        mem64[stack + frame.s + _G2_NX] = a0

                        a0 = mem64[stack + frame.s + _G2_PB + 16]
                        t0 = mem64[stack + frame.s + _G2_PA + 16]
                        a0 -= t0
                        a1 = mem64[stack + frame.s + _G2_PC + 0]
                        t0 = mem64[stack + frame.s + _G2_PA + 0]
                        a1 -= t0
                        a0 *= a1
                        a2 = mem64[stack + frame.s + _G2_PB + 0]
                        t0 = mem64[stack + frame.s + _G2_PA + 0]
                        a2 -= t0
                        a3 = mem64[stack + frame.s + _G2_PC + 16]
                        t0 = mem64[stack + frame.s + _G2_PA + 16]
                        a3 -= t0
                        a2 *= a3
                        a0 -= a2
                        mem64[stack + frame.s + _G2_NY] = a0

                        a0 = mem64[stack + frame.s + _G2_PB + 0]
                        t0 = mem64[stack + frame.s + _G2_PA + 0]
                        a0 -= t0
                        a1 = mem64[stack + frame.s + _G2_PC + 8]
                        t0 = mem64[stack + frame.s + _G2_PA + 8]
                        a1 -= t0
                        a0 *= a1
                        a2 = mem64[stack + frame.s + _G2_PB + 8]
                        t0 = mem64[stack + frame.s + _G2_PA + 8]
                        a2 -= t0
                        a3 = mem64[stack + frame.s + _G2_PC + 0]
                        t0 = mem64[stack + frame.s + _G2_PA + 0]
                        a3 -= t0
                        a2 *= a3
                        a0 -= a2
                        mem64[stack + frame.s + _G2_NZ] = a0

                        a0 = mem64[stack + frame.s + _G2_NX]
                        invoke fm.i64_to_f64
                        a0 := r0
                        a1 = r0
                        invoke fm.f64_mul
                        mem64[stack + frame.s + _G2_DNEW] = r0
                        a0 = mem64[stack + frame.s + _G2_NY]
                        invoke fm.i64_to_f64
                        a0 := r0
                        a1 = r0
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.s + _G2_DNEW]
                        invoke fm.f64_add
                        mem64[stack + frame.s + _G2_DNEW] = r0
                        a0 = mem64[stack + frame.s + _G2_NZ]
                        invoke fm.i64_to_f64
                        a0 := r0
                        a1 = r0
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.s + _G2_DNEW]
                        invoke fm.f64_add
                        a0 := r0
                        invoke fm.f64_sqrt
                        mem64[stack + frame.s + _G2_DNEW] = r0
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        if r0 >=s 1 then
                            movi @a0, 0x40B0000000000000
                            a1 = mem64[stack + frame.s + _G2_DNEW]
                            invoke fm.f64_div
                            mem64[stack + frame.s + _G2_DNEW] = r0
                            a0 = mem64[stack + frame.s + _G2_NX]
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = mem64[stack + frame.s + _G2_DNEW]
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + _G2_NX] = r0
                            a0 = mem64[stack + frame.s + _G2_NY]
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = mem64[stack + frame.s + _G2_DNEW]
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + _G2_NY] = r0
                            a0 = mem64[stack + frame.s + _G2_NZ]
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = mem64[stack + frame.s + _G2_DNEW]
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + _G2_NZ] = r0
                        else
                            t0 = 0
                            mem64[stack + frame.s + _G2_NX] = t0
                            mem64[stack + frame.s + _G2_NY] = t0
                            mem64[stack + frame.s + _G2_NZ] = t0
                        end

                        // Tight padded voxel AABB [1..254]
                        t0 = mem64[stack + frame.s + _G2_PA + 0]
                        t1 = mem64[stack + frame.s + _G2_PB + 0]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _G2_PC + 0]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                            asr @t0, @t0, 6
                        elseif_arch x86_64
                            sar @t0, 6
                        end
                        t1 = mem64[stack + frame.s + _G2_PAD]
                        t0 -= t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 254 then
                            t0 = 254
                        end
                        mem64[stack + frame.s + _G2_IX0] = t0
                        t1 = mem64[stack + frame.s + _G2_GMIN_X]
                        if t0 <s t1 then
                            mem64[stack + frame.s + _G2_GMIN_X] = t0
                        end

                        t0 = mem64[stack + frame.s + _G2_PA + 0]
                        t1 = mem64[stack + frame.s + _G2_PB + 0]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _G2_PC + 0]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                            asr @t0, @t0, 6
                        elseif_arch x86_64
                            sar @t0, 6
                        end
                        t1 = mem64[stack + frame.s + _G2_PAD]
                        t0 += t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 254 then
                            t0 = 254
                        end
                        mem64[stack + frame.s + _G2_IX1] = t0
                        t1 = mem64[stack + frame.s + _G2_GMAX_X]
                        if t0 >s t1 then
                            mem64[stack + frame.s + _G2_GMAX_X] = t0
                        end

                        t0 = mem64[stack + frame.s + _G2_PA + 8]
                        t1 = mem64[stack + frame.s + _G2_PB + 8]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _G2_PC + 8]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                            asr @t0, @t0, 6
                        elseif_arch x86_64
                            sar @t0, 6
                        end
                        t1 = mem64[stack + frame.s + _G2_PAD]
                        t0 -= t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 254 then
                            t0 = 254
                        end
                        mem64[stack + frame.s + _G2_IY0] = t0
                        t1 = mem64[stack + frame.s + _G2_GMIN_Y]
                        if t0 <s t1 then
                            mem64[stack + frame.s + _G2_GMIN_Y] = t0
                        end

                        t0 = mem64[stack + frame.s + _G2_PA + 8]
                        t1 = mem64[stack + frame.s + _G2_PB + 8]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _G2_PC + 8]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                            asr @t0, @t0, 6
                        elseif_arch x86_64
                            sar @t0, 6
                        end
                        t1 = mem64[stack + frame.s + _G2_PAD]
                        t0 += t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 254 then
                            t0 = 254
                        end
                        mem64[stack + frame.s + _G2_IY1] = t0
                        t1 = mem64[stack + frame.s + _G2_GMAX_Y]
                        if t0 >s t1 then
                            mem64[stack + frame.s + _G2_GMAX_Y] = t0
                        end

                        t0 = mem64[stack + frame.s + _G2_PA + 16]
                        t1 = mem64[stack + frame.s + _G2_PB + 16]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _G2_PC + 16]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                            asr @t0, @t0, 6
                        elseif_arch x86_64
                            sar @t0, 6
                        end
                        t1 = mem64[stack + frame.s + _G2_PAD]
                        t0 -= t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 254 then
                            t0 = 254
                        end
                        mem64[stack + frame.s + _G2_IZ0] = t0
                        t1 = mem64[stack + frame.s + _G2_GMIN_Z]
                        if t0 <s t1 then
                            mem64[stack + frame.s + _G2_GMIN_Z] = t0
                        end

                        t0 = mem64[stack + frame.s + _G2_PA + 16]
                        t1 = mem64[stack + frame.s + _G2_PB + 16]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _G2_PC + 16]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                            asr @t0, @t0, 6
                        elseif_arch x86_64
                            sar @t0, 6
                        end
                        t1 = mem64[stack + frame.s + _G2_PAD]
                        t0 += t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 254 then
                            t0 = 254
                        end
                        mem64[stack + frame.s + _G2_IZ1] = t0
                        t1 = mem64[stack + frame.s + _G2_GMAX_Z]
                        if t0 >s t1 then
                            mem64[stack + frame.s + _G2_GMAX_Z] = t0
                        end

                        // Clamp [iz0..iz1] to THIS worker's disjoint Z-slab [ZLO..ZHI]!
                        t0 = mem64[stack + frame.s + _G2_IZ0]
                        t1 = mem64[stack + frame.s + _G2_ZLO]
                        if t0 <s t1 then
                            t0 = t1
                            mem64[stack + frame.s + _G2_IZ0] = t0
                        end
                        t0 = mem64[stack + frame.s + _G2_IZ1]
                        t1 = mem64[stack + frame.s + _G2_ZHI]
                        if t0 >s t1 then
                            t0 = t1
                            mem64[stack + frame.s + _G2_IZ1] = t0
                        end

                        t0 = mem64[stack + frame.s + _G2_IZ0]
                        mem64[stack + frame.s + _G2_IZ] = t0
                        t1 = mem64[stack + frame.s + _G2_IZ1]
                        while t0 <=s t1 do
                            a0 = t0
                            a0 <<= 6
                            a0 += 32
                            mem64[stack + frame.s + _G2_PV + 16] = a0

                            t0 = mem64[stack + frame.s + _G2_IY0]
                            mem64[stack + frame.s + _G2_IY] = t0
                            t1 = mem64[stack + frame.s + _G2_IY1]
                            while t0 <=s t1 do
                                a0 = t0
                                a0 <<= 6
                                a0 += 32
                                mem64[stack + frame.s + _G2_PV + 8] = a0

                                t0 = mem64[stack + frame.s + _G2_IX0]
                                mem64[stack + frame.s + _G2_IX] = t0
                                t1 = mem64[stack + frame.s + _G2_IX1]
                                while t0 <=s t1 do
                                    a0 = t0
                                    a0 <<= 6
                                    a0 += 32
                                    mem64[stack + frame.s + _G2_PV + 0] = a0

                                    // Fast 1-step plane-distance early reject
                                    a1 = mem64[stack + frame.s + _G2_PA + 0]
                                    a0 -= a1
                                    a1 = mem64[stack + frame.s + _G2_NX]
                                    a0 *= a1
                                    a2 = mem64[stack + frame.s + _G2_PV + 8]
                                    a3 = mem64[stack + frame.s + _G2_PA + 8]
                                    a2 -= a3
                                    a3 = mem64[stack + frame.s + _G2_NY]
                                    a2 *= a3
                                    a0 += a2
                                    a2 = mem64[stack + frame.s + _G2_PV + 16]
                                    a3 = mem64[stack + frame.s + _G2_PA + 16]
                                    a2 -= a3
                                    a3 = mem64[stack + frame.s + _G2_NZ]
                                    a2 *= a3
                                    a0 += a2
                                    if_arch aarch64
                                        asr @a0, @a0, 12
                                    elseif_arch x86_64
                                        sar @a0, 12
                                    end
                                    if a0 <s 0 then
                                        a0 = -a0
                                    end
                                    a1 = mem64[stack + frame.s + _G2_MAXDP]
                                    if a0 <=s a1 then
                                        addr_stack @a0, frame.s
                                        a0 += _G2_PV
                                        addr_stack @a1, frame.s
                                        a1 += _G2_PA
                                        addr_stack @a2, frame.s
                                        a2 += _G2_PB
                                        addr_stack @a3, frame.s
                                        a3 += _G2_PC
                                        addr_stack @a4, frame.s
                                        a4 += _G2_VW
                                        invoke _gsdf_pt_tri_d2_bary
                                        a1 = mem64[stack + frame.s + _G2_MAXD2]
                                        if r0 <=u a1 then
                                            a0 := r0
                                            invoke fm.i64_to_f64
                                            a0 := r0
                                            invoke fm.f64_sqrt
                                            a0 := r0
                                            movi @a1, 0x4010000000000000
                                            invoke fm.f64_mul
                                            a0 := r0
                                            invoke fm.f64_to_i64_trunc
                                            movi @t0, GSDF_BIAS
                                            r0 += t0
                                            mem64[stack + frame.s + _G2_DNEW] = r0

                                            a0 = g
                                            a1 = mem64[stack + frame.s + _G2_IX]
                                            a1 >>= 3
                                            a2 = mem64[stack + frame.s + _G2_IY]
                                            a2 >>= 3
                                            a3 = mem64[stack + frame.s + _G2_IZ]
                                            a3 >>= 3
                                            a4 = wid
                                            invoke _gsdf_get_or_alloc_brick
                                            if r0 >=s 0 then
                                                a0 := r0
                                                a0 <<= 9
                                                t0 = mem64[stack + frame.s + _G2_IZ]
                                                t0 &= 7
                                                t0 <<= 6
                                                a0 |= t0
                                                t0 = mem64[stack + frame.s + _G2_IY]
                                                t0 &= 7
                                                t0 <<= 3
                                                a0 |= t0
                                                t0 = mem64[stack + frame.s + _G2_IX]
                                                t0 &= 7
                                                a0 |= t0
                                                mem64[stack + frame.s + _G2_VOXOFF] = a0

                                                a1 = a0
                                                a1 <<= 1
                                                r0 = mem16[bdist + a1]
                                                a2 = mem64[g + SdfGrid.b_mtag_p]
                                                t1 = mem16[a2 + a1]
                                                a3 = mem64[stack + frame.s + _G2_DNEW]
                                                t0 = mem64[stack + frame.s + _G2_MI]

                                                a4 = 0
                                                movi @a5, 0xFFFF
                                                if t1 == a5 then
                                                    a4 = 1
                                                elseif t1 == t0 then
                                                    if a3 <s r0 then
                                                        a4 = 1
                                                    end
                                                else
                                                    a5 = mem64[stack + frame.s + _G2_KSM]
                                                    if a5 <=s 0 then
                                                        if a3 <s r0 then
                                                            a4 = 1
                                                        end
                                                    else
                                                        t0 = r0
                                                        t0 -= a3
                                                        if t0 <s 0 then
                                                            t0 = -t0
                                                        end
                                                        if t0 <s a5 then
                                                            a4 = 2
                                                        elseif a3 <s r0 then
                                                            a4 = 1
                                                        end
                                                    end
                                                end

                                                if a4 ~= 0 then
                                                    a0 = mem64[stack + frame.s + _G2_FLATRGB]
                                                    mem64[stack + frame.s + _G2_TRI_RGB] = a0
                                                    a2 = mem64[stack + frame.s + _G2_TEX_P]
                                                    if a2 ~= 0 then
                                                        a0 = mem64[stack + frame.s + _G2_VW + 0]
                                                        a1 = mem64[stack + frame.s + _G2_VW + 8]
                                                        t0 = mem64[stack + frame.s + _G2_U1]
                                                        t1 = mem64[stack + frame.s + _G2_U0]
                                                        t0 -= t1
                                                        t0 *= a0
                                                        a3 = mem64[stack + frame.s + _G2_U2]
                                                        a3 -= t1
                                                        a3 *= a1
                                                        t0 += a3
                                                        if_arch aarch64
                                                            asr @t0, @t0, 12
                                                        elseif_arch x86_64
                                                            sar @t0, 12
                                                        end
                                                        t0 += t1
                                                        if_arch aarch64
                                                            asr @t0, @t0, 12
                                                        elseif_arch x86_64
                                                            sar @t0, 12
                                                        end
                                                        t1 = mem64[stack + frame.s + _G2_TEX_W]
                                                        t1 -= 1
                                                        t0 &= t1
                                                        a5 = t0

                                                        t0 = mem64[stack + frame.s + _G2_V1]
                                                        t1 = mem64[stack + frame.s + _G2_V0]
                                                        t0 -= t1
                                                        t0 *= a0
                                                        a3 = mem64[stack + frame.s + _G2_V2]
                                                        a3 -= t1
                                                        a3 *= a1
                                                        t0 += a3
                                                        if_arch aarch64
                                                            asr @t0, @t0, 12
                                                        elseif_arch x86_64
                                                            sar @t0, 12
                                                        end
                                                        t0 += t1
                                                        if_arch aarch64
                                                            asr @t0, @t0, 12
                                                        elseif_arch x86_64
                                                            sar @t0, 12
                                                        end
                                                        t1 = mem64[stack + frame.s + _G2_TEX_H]
                                                        t1 -= 1
                                                        t0 &= t1

                                                        t1 = mem64[stack + frame.s + _G2_TEX_W]
                                                        t0 *= t1
                                                        t0 += a5
                                                        t0 <<= 2
                                                        t0 = mem32[a2 + t0]
                                                        t0 &= 0x00FFFFFF
                                                        mem64[stack + frame.s + _G2_TRI_RGB] = t0
                                                    end

                                                    a0 = mem64[stack + frame.s + _G2_VOXOFF]
                                                    a1 = a0
                                                    a1 <<= 1
                                                    a2 = a0
                                                    a2 <<= 2
                                                    a3 = mem64[stack + frame.s + _G2_DNEW]

                                                    if a4 == 1 then
                                                        mem16[bdist + a1] = a3
                                                        t0 = mem64[stack + frame.s + _G2_TRI_RGB]
                                                        mem32[brgb + a2] = t0:32
                                                        t0 = mem64[stack + frame.s + _G2_MI]
                                                        a5 = mem64[g + SdfGrid.b_mtag_p]
                                                        mem16[a5 + a1] = t0
                                                    else
                                                        a2 = mem16[bdist + a1]
                                                        t0 = a2
                                                        t0 -= a3
                                                        t1 = t0
                                                        if t1 <s 0 then
                                                            t1 = -t1
                                                        end
                                                        a5 = mem64[stack + frame.s + _G2_KSM]
                                                        a5 -= t1
                                                        a5 *= a5
                                                        a5 >>= 8
                                                        a0 = mem64[stack + frame.s + _G2_INV4K]
                                                        a5 *= a0
                                                        a5 >>= 16
                                                        a0 = a2
                                                        if a3 <s a0 then
                                                            a0 = a3
                                                        end
                                                        a0 -= a5
                                                        if a0 <s 0 then
                                                            a0 = 0
                                                        end
                                                        mem16[bdist + a1] = a0
                                                        if a3 <s a2 then
                                                            a5 = mem64[g + SdfGrid.b_mtag_p]
                                                            a0 = mem64[stack + frame.s + _G2_MI]
                                                            mem16[a5 + a1] = a0
                                                        end

                                                        a0 = t0
                                                        a1 = mem64[stack + frame.s + _G2_INVK128]
                                                        a0 *= a1
                                                        if_arch aarch64
                                                            asr @a0, @a0, 8
                                                        elseif_arch x86_64
                                                            sar @a0, 8
                                                        end
                                                        a2 = a0
                                                        a2 += 128
                                                        t0 = mem64[stack + frame.s + _G2_VOXOFF]
                                                        t0 <<= 2
                                                        a0 = mem32[brgb + t0]
                                                        a1 = mem64[stack + frame.s + _G2_TRI_RGB]
                                                        invoke _gsdf_lerp_rgb
                                                        t0 = mem64[stack + frame.s + _G2_VOXOFF]
                                                        t0 <<= 2
                                                        mem32[brgb + t0] = r0:32
                                                    end
                                                end
                                            end
                                        end
                                    end

                                    t0 = mem64[stack + frame.s + _G2_IX]
                                    t0 += 1
                                    mem64[stack + frame.s + _G2_IX] = t0
                                    t1 = mem64[stack + frame.s + _G2_IX1]
                                end
                                t0 = mem64[stack + frame.s + _G2_IY]
                                t0 += 1
                                mem64[stack + frame.s + _G2_IY] = t0
                                t1 = mem64[stack + frame.s + _G2_IY1]
                            end
                            t0 = mem64[stack + frame.s + _G2_IZ]
                            t0 += 1
                            mem64[stack + frame.s + _G2_IZ] = t0
                            t1 = mem64[stack + frame.s + _G2_IZ1]
                        end
                        end

                        t0 = mem64[stack + frame.s + _G2_TI]
                        t0 += 1
                        mem64[stack + frame.s + _G2_TI] = t0
                        t1 = mem64[stack + frame.s + _G2_TCNT]
                    end

                    t0 = mem64[stack + frame.s + _G2_MI]
                    t0 += 1
                    mem64[stack + frame.s + _G2_MI] = t0
                    t1 = mem64[stack + frame.s + _G2_MCNT]
                end

                // 4. Local 8^3 Intra-Brick Sweep + Subtract (GSDF_BIAS + shell_r) ONLY on THIS worker's bricks!
                a0 = wid
                a0 <<= 6
                movi @t0, GSDF_OFF_ACTIVE
                a0 += t0
                t0 = mem64[g + SdfGrid.map_p]
                a0 += t0
                t1 = mem64[stack + frame.s + _G2_GMIN_X]
                mem64[a0 + 8] = t1
                t1 = mem64[stack + frame.s + _G2_GMIN_Y]
                mem64[a0 + 16] = t1
                t1 = mem64[stack + frame.s + _G2_GMIN_Z]
                mem64[a0 + 24] = t1
                t1 = mem64[stack + frame.s + _G2_GMAX_X]
                mem64[a0 + 32] = t1
                t1 = mem64[stack + frame.s + _G2_GMAX_Y]
                mem64[a0 + 40] = t1
                t1 = mem64[stack + frame.s + _G2_GMAX_Z]
                mem64[a0 + 48] = t1

                t1 = mem64[a0 + 0]                      // my brick count in [0..2048]
                mem64[stack + frame.s + _G2_TCNT] = t1
                t0 = 0
                mem64[stack + frame.s + _G2_MI] = t0
                while t0 <u t1 do
                    a5 = wid
                    a5 <<= 11
                    a5 += t0                            // global brick_id = wid*2048 + t0
                    a1 = a5
                    a5 <<= 10
                    a5 += bdist
                    a1 <<= 11
                    a1 += brgb

                    a2 = 0
                    while a2 <u 512 do
                        a3 = a2
                        a3 <<= 1
                        r0 = mem16[a5 + a3]
                        t0 = a2
                        t0 &= 7
                        if t0 ~= 0 then
                            t1 = a3
                            t1 -= 2
                            t0 = mem16[a5 + t1]
                            t0 += GSDF_UNIT
                            if t0 <s r0 then
                                r0 = t0
                                mem16[a5 + a3] = r0
                                t0 = a2
                                t0 -= 1
                                t0 <<= 2
                                t0 = mem32[a1 + t0]
                                t1 = a2
                                t1 <<= 2
                                mem32[a1 + t1] = t0:32
                            end
                        end
                        t0 = a2
                        t0 &= 56
                        if t0 ~= 0 then
                            t1 = a3
                            t1 -= 16
                            t0 = mem16[a5 + t1]
                            t0 += GSDF_UNIT
                            if t0 <s r0 then
                                r0 = t0
                                mem16[a5 + a3] = r0
                                t0 = a2
                                t0 -= 8
                                t0 <<= 2
                                t0 = mem32[a1 + t0]
                                t1 = a2
                                t1 <<= 2
                                mem32[a1 + t1] = t0:32
                            end
                        end
                        if a2 >=u 64 then
                            t1 = a3
                            t1 -= 128
                            t0 = mem16[a5 + t1]
                            t0 += GSDF_UNIT
                            if t0 <s r0 then
                                r0 = t0
                                mem16[a5 + a3] = r0
                                t0 = a2
                                t0 -= 64
                                t0 <<= 2
                                t0 = mem32[a1 + t0]
                                t1 = a2
                                t1 <<= 2
                                mem32[a1 + t1] = t0:32
                            end
                        end
                        a2 += 1
                    end

                    a2 = 511
                    while a2 >=s 0 do
                        a3 = a2
                        a3 <<= 1
                        r0 = mem16[a5 + a3]
                        t0 = a2
                        t0 &= 7
                        if t0 <u 7 then
                            t1 = a3
                            t1 += 2
                            t0 = mem16[a5 + t1]
                            t0 += GSDF_UNIT
                            if t0 <s r0 then
                                r0 = t0
                                mem16[a5 + a3] = r0
                                t0 = a2
                                t0 += 1
                                t0 <<= 2
                                t0 = mem32[a1 + t0]
                                t1 = a2
                                t1 <<= 2
                                mem32[a1 + t1] = t0:32
                            end
                        end
                        t0 = a2
                        t0 &= 56
                        if t0 <u 56 then
                            t1 = a3
                            t1 += 16
                            t0 = mem16[a5 + t1]
                            t0 += GSDF_UNIT
                            if t0 <s r0 then
                                r0 = t0
                                mem16[a5 + a3] = r0
                                t0 = a2
                                t0 += 8
                                t0 <<= 2
                                t0 = mem32[a1 + t0]
                                t1 = a2
                                t1 <<= 2
                                mem32[a1 + t1] = t0:32
                            end
                        end
                        if a2 <u 448 then
                            t1 = a3
                            t1 += 128
                            t0 = mem16[a5 + t1]
                            t0 += GSDF_UNIT
                            if t0 <s r0 then
                                r0 = t0
                                mem16[a5 + a3] = r0
                                t0 = a2
                                t0 += 64
                                t0 <<= 2
                                t0 = mem32[a1 + t0]
                                t1 = a2
                                t1 <<= 2
                                mem32[a1 + t1] = t0:32
                            end
                        end
                        a2 -= 1
                    end

                    // Separate final pass: subtract (GSDF_BIAS + shell_r) AFTER sweep finishes!
                    a4 = mem32[g + SdfGrid.shell_r]
                    movi @t0, GSDF_BIAS
                    a4 += t0
                    a2 = 0
                    while a2 <u 512 do
                        a3 = a2
                        a3 <<= 1
                        r0 = mem16[a5 + a3]
                        r0 -= a4
                        mem16[a5 + a3] = r0
                        a2 += 1
                    end

                    t0 = mem64[stack + frame.s + _G2_MI]
                    t0 += 1
                    mem64[stack + frame.s + _G2_MI] = t0
                    t1 = mem64[stack + frame.s + _G2_TCNT]
                end
            end
        end
        ret
    end

// ---- Phase 2: Merge 8 Slab AABBs & Build 32^3 Macro Distance Field (~0.05 ms) ----
align 4
sdf_grid_finish_build:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, locals(s: u8[64]), align 16
            let g @ abi.s0
            g = a0

            // Merge 8 slab AABBs & sum total bricks
            t0 = 254
            mem64[stack + frame.s + 0] = t0             // gmin_x
            mem64[stack + frame.s + 8] = t0             // gmin_y
            mem64[stack + frame.s + 16] = t0            // gmin_z
            t0 = 1
            mem64[stack + frame.s + 24] = t0            // gmax_x
            mem64[stack + frame.s + 32] = t0            // gmax_y
            mem64[stack + frame.s + 40] = t0            // gmax_z
            t0 = 0
            mem64[stack + frame.s + 48] = t0            // total bricks

            a0 = mem64[g + SdfGrid.map_p]
            movi @t0, GSDF_OFF_ACTIVE
            a0 += t0
            a2 = 0
            while a2 <u 8 do
                a1 = a2
                a1 <<= 6
                a1 += a0
                t0 = mem64[a1 + 0]
                t1 = mem64[stack + frame.s + 48]
                t1 += t0
                mem64[stack + frame.s + 48] = t1
                if t0 >u 0 then
                    t0 = mem64[a1 + 8]
                    t1 = mem64[stack + frame.s + 0]
                    if t0 <s t1 then
                        mem64[stack + frame.s + 0] = t0
                    end
                    t0 = mem64[a1 + 16]
                    t1 = mem64[stack + frame.s + 8]
                    if t0 <s t1 then
                        mem64[stack + frame.s + 8] = t0
                    end
                    t0 = mem64[a1 + 24]
                    t1 = mem64[stack + frame.s + 16]
                    if t0 <s t1 then
                        mem64[stack + frame.s + 16] = t0
                    end
                    t0 = mem64[a1 + 32]
                    t1 = mem64[stack + frame.s + 24]
                    if t0 >s t1 then
                        mem64[stack + frame.s + 24] = t0
                    end
                    t0 = mem64[a1 + 40]
                    t1 = mem64[stack + frame.s + 32]
                    if t0 >s t1 then
                        mem64[stack + frame.s + 32] = t0
                    end
                    t0 = mem64[a1 + 48]
                    t1 = mem64[stack + frame.s + 40]
                    if t0 >s t1 then
                        mem64[stack + frame.s + 40] = t0
                    end
                end
                a2 += 1
            end
            t0 = mem64[stack + frame.s + 48]
            mem32[g + SdfGrid.brick_count] = t0:32

            // 5. Build 32^3 Macro Distance Field (u8[32768])
            a0 = mem64[g + SdfGrid.map_p]
            a1 = a0
            movi @t0, GSDF_OFF_MACRO
            a1 += t0
            t0 = 0
            movi @t1, GSDF_B3
            movi @a3, 0xFFFFFFFF
            while t0 <u t1 do
                a2 = t0
                a2 <<= 2
                a2 = mem32[a0 + a2]
                if a2 == a3 then
                    a2 = 32
                else
                    a2 = 0
                end
                mem8[a1 + t0] = a2
                t0 += 1
            end
            t0 = 0
            movi @t1, GSDF_B3
            while t0 <u t1 do
                a2 = mem8[a1 + t0]
                a3 = t0
                a3 &= 31
                if a3 ~= 0 then
                    a3 = t0
                    a3 -= 1
                    a3 = mem8[a1 + a3]
                    a3 += 1
                    if a3 <u a2 then
                        a2 = a3
                    end
                end
                a3 = t0
                a3 &= 992
                if a3 ~= 0 then
                    a3 = t0
                    a3 -= 32
                    a3 = mem8[a1 + a3]
                    a3 += 1
                    if a3 <u a2 then
                        a2 = a3
                    end
                end
                if t0 >=u 1024 then
                    a3 = t0
                    a3 -= 1024
                    a3 = mem8[a1 + a3]
                    a3 += 1
                    if a3 <u a2 then
                        a2 = a3
                    end
                end
                mem8[a1 + t0] = a2
                t0 += 1
            end
            movi @t0, GSDF_B3 - 1
            while t0 >=s 0 do
                a2 = mem8[a1 + t0]
                a3 = t0
                a3 &= 31
                if a3 <u 31 then
                    a3 = t0
                    a3 += 1
                    a3 = mem8[a1 + a3]
                    a3 += 1
                    if a3 <u a2 then
                        a2 = a3
                    end
                end
                a3 = t0
                a3 &= 992
                if a3 <u 992 then
                    a3 = t0
                    a3 += 32
                    a3 = mem8[a1 + a3]
                    a3 += 1
                    if a3 <u a2 then
                        a2 = a3
                    end
                end
                movi @a3, GSDF_B3 - 1024
                if t0 <u a3 then
                    a3 = t0
                    a3 += 1024
                    a3 = mem8[a1 + a3]
                    a3 += 1
                    if a3 <u a2 then
                        a2 = a3
                    end
                end
                mem8[a1 + t0] = a2
                t0 -= 1
            end

            t0 = mem64[stack + frame.s + 0]
            if t0 >s 1 then
                t0 -= 1
            end
            t0 <<= 8
            mem32[g + SdfGrid.gmin_x] = t0:32
            t0 = mem64[stack + frame.s + 8]
            if t0 >s 1 then
                t0 -= 1
            end
            t0 <<= 8
            mem32[g + SdfGrid.gmin_y] = t0:32
            t0 = mem64[stack + frame.s + 16]
            if t0 >s 1 then
                t0 -= 1
            end
            t0 <<= 8
            mem32[g + SdfGrid.gmin_z] = t0:32
            t0 = mem64[stack + frame.s + 24]
            t0 += 2
            if t0 >s 255 then
                t0 = 255
            end
            t0 <<= 8
            mem32[g + SdfGrid.gmax_x] = t0:32
            t0 = mem64[stack + frame.s + 32]
            t0 += 2
            if t0 >s 255 then
                t0 = 255
            end
            t0 <<= 8
            mem32[g + SdfGrid.gmax_y] = t0:32
            t0 = mem64[stack + frame.s + 40]
            t0 += 2
            if t0 >s 255 then
                t0 = 255
            end
            t0 <<= 8
            mem32[g + SdfGrid.gmax_z] = t0:32

            t0 = 1
            mem32[g + SdfGrid.valid] = t0:32
        end
        ret
    end

// Sequential convenience wrapper (calls begin -> 8 slabs -> finish)
align 4
sdf_grid_build_from_meshes:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let g @ abi.s0, arr @ abi.s1, cnt @ abi.s2, w @ abi.s3
            g = a0
            arr = a1
            cnt = a2
            a1 = a3
            invoke sdf_grid_begin_build
            if r0 == abi0.REGI_OK then
                w = 0
                while w <u 8 do
                    a0 = g
                    a1 = arr
                    a2 = cnt
                    a3 = w
                    invoke sdf_grid_build_zslab
                    w += 1
                end
                a0 = g
                invoke sdf_grid_finish_build
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

align 4
_gsdf_sample_vox_dist:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = a3
        t0 >>= 3
        t0 <<= 10
        t1 = a2
        t1 >>= 3
        t1 <<= 5
        t0 |= t1
        t1 = a1
        t1 >>= 3
        t0 |= t1
        t0 <<= 2
        t1 = mem64[a0 + SdfGrid.map_p]
        t0 = mem32[t1 + t0]
        t1 = mem64[a0 + SdfGrid.b_dist_p]
        r0 = t0
        movi @t0, 0xFFFFFFFF
        if r0 == t0 then
            movi @r0, GSDF_EMPTY_DIST
        else
            r0 <<= 9
            t0 = a3
            t0 &= 7
            t0 <<= 6
            r0 |= t0
            t0 = a2
            t0 &= 7
            t0 <<= 3
            r0 |= t0
            t0 = a1
            t0 &= 7
            r0 |= t0
            r0 <<= 1
            r0 = mem16[t1 + r0]
            r0 <<= 48
            if_arch aarch64
                asr @r0, @r0, 48
            elseif_arch x86_64
                sar @r0, 48
            end
        end
        ret
    end

align 4
_gsdf_sample_vox_rgb:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = a3
        t0 >>= 3
        t0 <<= 10
        t1 = a2
        t1 >>= 3
        t1 <<= 5
        t0 |= t1
        t1 = a1
        t1 >>= 3
        t0 |= t1
        t0 <<= 2
        t1 = mem64[a0 + SdfGrid.map_p]
        t0 = mem32[t1 + t0]
        t1 = mem64[a0 + SdfGrid.b_rgb_p]
        r0 = t0
        movi @t0, 0xFFFFFFFF
        if r0 == t0 then
            movi @r0, 0x00C8C0B8
        else
            r0 <<= 9
            t0 = a3
            t0 &= 7
            t0 <<= 6
            r0 |= t0
            t0 = a2
            t0 &= 7
            t0 <<= 3
            r0 |= t0
            t0 = a1
            t0 &= 7
            r0 |= t0
            r0 <<= 2
            r0 = mem32[t1 + r0]
        end
        ret
    end

align 4
sdf_grid_sample:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[80]), align 16
            let g @ abi.s0, base @ abi.s1, sv0 @ abi.s2, sv1 @ abi.s3
            g = a0

            a1 -= GSDF_HALF
            a2 -= GSDF_HALF
            a3 -= GSDF_HALF

            movi @t0, 65279
            if a1 <s 0 then
                a1 = 0
            end
            if a1 >s t0 then
                a1 = t0
            end
            if a2 <s 0 then
                a2 = 0
            end
            if a2 >s t0 then
                a2 = t0
            end
            if a3 <s 0 then
                a3 = 0
            end
            if a3 >s t0 then
                a3 = t0
            end

            t0 = a1
            t0 &= 0xFF
            mem64[stack + frame.s + _G3_FX] = t0
            t0 = a2
            t0 &= 0xFF
            mem64[stack + frame.s + _G3_FY] = t0
            t0 = a3
            t0 &= 0xFF
            mem64[stack + frame.s + _G3_FZ] = t0

            a1 >>= 8
            a2 >>= 8
            a3 >>= 8
            mem64[stack + frame.s + _G3_VX] = a1
            mem64[stack + frame.s + _G3_VY] = a2
            mem64[stack + frame.s + _G3_VZ] = a3

            movi @r0, GSDF_EMPTY_DIST
            t0 = a1
            t0 &= 7
            t1 = a2
            t1 &= 7
            sv0 = a3
            sv0 &= 7
            if t0 <u 7 then
                if t1 <u 7 then
                    if sv0 <u 7 then
                        a0 = a3
                        a0 >>= 3
                        a0 <<= 10
                        sv1 = a2
                        sv1 >>= 3
                        sv1 <<= 5
                        a0 |= sv1
                        sv1 = a1
                        sv1 >>= 3
                        a0 |= sv1
                        a0 <<= 2
                        sv1 = mem64[g + SdfGrid.map_p]
                        r0 = mem32[sv1 + a0]
                        movi @sv1, 0xFFFFFFFF
                        if r0 == sv1 then
                            movi @r0, GSDF_EMPTY_DIST
                        else
                            base = r0
                            base <<= 9
                            sv0 <<= 6
                            base |= sv0
                            t1 <<= 3
                            base |= t1
                            base |= t0
                            base <<= 1
                            sv1 = mem64[g + SdfGrid.b_dist_p]
                            base += sv1

                            t1 = mem64[stack + frame.s + _G3_FX]
                            a0 = mem16[base + 0]
                            a0 <<= 48
                            if_arch aarch64
                                asr @a0, @a0, 48
                            elseif_arch x86_64
                                sar @a0, 48
                            end
                            a1 = mem16[base + 2]
                            a1 <<= 48
                            if_arch aarch64
                                asr @a1, @a1, 48
                            elseif_arch x86_64
                                sar @a1, 48
                            end
                            a1 -= a0
                            a1 *= t1
                            if_arch aarch64
                                asr @a1, @a1, 8
                            elseif_arch x86_64
                                sar @a1, 8
                            end
                            a1 += a0
                            mem64[stack + frame.s + _G3_C00] = a1

                            a0 = mem16[base + 16]
                            a0 <<= 48
                            if_arch aarch64
                                asr @a0, @a0, 48
                            elseif_arch x86_64
                                sar @a0, 48
                            end
                            a1 = mem16[base + 18]
                            a1 <<= 48
                            if_arch aarch64
                                asr @a1, @a1, 48
                            elseif_arch x86_64
                                sar @a1, 48
                            end
                            a1 -= a0
                            a1 *= t1
                            if_arch aarch64
                                asr @a1, @a1, 8
                            elseif_arch x86_64
                                sar @a1, 8
                            end
                            a1 += a0
                            mem64[stack + frame.s + _G3_C10] = a1

                            a0 = mem16[base + 128]
                            a0 <<= 48
                            if_arch aarch64
                                asr @a0, @a0, 48
                            elseif_arch x86_64
                                sar @a0, 48
                            end
                            a1 = mem16[base + 130]
                            a1 <<= 48
                            if_arch aarch64
                                asr @a1, @a1, 48
                            elseif_arch x86_64
                                sar @a1, 48
                            end
                            a1 -= a0
                            a1 *= t1
                            if_arch aarch64
                                asr @a1, @a1, 8
                            elseif_arch x86_64
                                sar @a1, 8
                            end
                            a1 += a0
                            mem64[stack + frame.s + _G3_C01] = a1

                            a0 = mem16[base + 144]
                            a0 <<= 48
                            if_arch aarch64
                                asr @a0, @a0, 48
                            elseif_arch x86_64
                                sar @a0, 48
                            end
                            a1 = mem16[base + 146]
                            a1 <<= 48
                            if_arch aarch64
                                asr @a1, @a1, 48
                            elseif_arch x86_64
                                sar @a1, 48
                            end
                            a1 -= a0
                            a1 *= t1
                            if_arch aarch64
                                asr @a1, @a1, 8
                            elseif_arch x86_64
                                sar @a1, 8
                            end
                            a1 += a0
                            mem64[stack + frame.s + _G3_C11] = a1

                            t1 = mem64[stack + frame.s + _G3_FY]
                            sv0 = mem64[stack + frame.s + _G3_C00]
                            a0 = mem64[stack + frame.s + _G3_C10]
                            a0 -= sv0
                            a0 *= t1
                            if_arch aarch64
                                asr @a0, @a0, 8
                            elseif_arch x86_64
                                sar @a0, 8
                            end
                            sv0 += a0

                            sv1 = mem64[stack + frame.s + _G3_C01]
                            a0 = mem64[stack + frame.s + _G3_C11]
                            a0 -= sv1
                            a0 *= t1
                            if_arch aarch64
                                asr @a0, @a0, 8
                            elseif_arch x86_64
                                sar @a0, 8
                            end
                            sv1 += a0

                            t1 = mem64[stack + frame.s + _G3_FZ]
                            r0 = sv1
                            r0 -= sv0
                            r0 *= t1
                            if_arch aarch64
                                asr @r0, @r0, 8
                            elseif_arch x86_64
                                sar @r0, 8
                            end
                            r0 += sv0
                        end
                        a0 = 0
                    else
                        a0 = 1
                    end
                else
                    a0 = 1
                end
            else
                a0 = 1
            end

            if a0 ~= 0 then
                a0 = g
                a1 = mem64[stack + frame.s + _G3_VX]
                a2 = mem64[stack + frame.s + _G3_VY]
                a3 = mem64[stack + frame.s + _G3_VZ]
                invoke _gsdf_sample_vox_dist
                sv0 = r0
                a0 = g
                a1 = mem64[stack + frame.s + _G3_VX]
                a1 += 1
                a2 = mem64[stack + frame.s + _G3_VY]
                a3 = mem64[stack + frame.s + _G3_VZ]
                invoke _gsdf_sample_vox_dist
                r0 -= sv0
                t1 = mem64[stack + frame.s + _G3_FX]
                r0 *= t1
                if_arch aarch64
                    asr @r0, @r0, 8
                elseif_arch x86_64
                    sar @r0, 8
                end
                r0 += sv0
                mem64[stack + frame.s + _G3_C00] = r0

                a0 = g
                a1 = mem64[stack + frame.s + _G3_VX]
                a2 = mem64[stack + frame.s + _G3_VY]
                a2 += 1
                a3 = mem64[stack + frame.s + _G3_VZ]
                invoke _gsdf_sample_vox_dist
                sv0 = r0
                a0 = g
                a1 = mem64[stack + frame.s + _G3_VX]
                a1 += 1
                a2 = mem64[stack + frame.s + _G3_VY]
                a2 += 1
                a3 = mem64[stack + frame.s + _G3_VZ]
                invoke _gsdf_sample_vox_dist
                r0 -= sv0
                t1 = mem64[stack + frame.s + _G3_FX]
                r0 *= t1
                if_arch aarch64
                    asr @r0, @r0, 8
                elseif_arch x86_64
                    sar @r0, 8
                end
                r0 += sv0
                mem64[stack + frame.s + _G3_C10] = r0

                a0 = g
                a1 = mem64[stack + frame.s + _G3_VX]
                a2 = mem64[stack + frame.s + _G3_VY]
                a3 = mem64[stack + frame.s + _G3_VZ]
                a3 += 1
                invoke _gsdf_sample_vox_dist
                sv0 = r0
                a0 = g
                a1 = mem64[stack + frame.s + _G3_VX]
                a1 += 1
                a2 = mem64[stack + frame.s + _G3_VY]
                a3 = mem64[stack + frame.s + _G3_VZ]
                a3 += 1
                invoke _gsdf_sample_vox_dist
                r0 -= sv0
                t1 = mem64[stack + frame.s + _G3_FX]
                r0 *= t1
                if_arch aarch64
                    asr @r0, @r0, 8
                elseif_arch x86_64
                    sar @r0, 8
                end
                r0 += sv0
                mem64[stack + frame.s + _G3_C01] = r0

                a0 = g
                a1 = mem64[stack + frame.s + _G3_VX]
                a2 = mem64[stack + frame.s + _G3_VY]
                a2 += 1
                a3 = mem64[stack + frame.s + _G3_VZ]
                a3 += 1
                invoke _gsdf_sample_vox_dist
                sv0 = r0
                a0 = g
                a1 = mem64[stack + frame.s + _G3_VX]
                a1 += 1
                a2 = mem64[stack + frame.s + _G3_VY]
                a2 += 1
                a3 = mem64[stack + frame.s + _G3_VZ]
                a3 += 1
                invoke _gsdf_sample_vox_dist
                r0 -= sv0
                t1 = mem64[stack + frame.s + _G3_FX]
                r0 *= t1
                if_arch aarch64
                    asr @r0, @r0, 8
                elseif_arch x86_64
                    sar @r0, 8
                end
                r0 += sv0
                mem64[stack + frame.s + _G3_C11] = r0

                t1 = mem64[stack + frame.s + _G3_FY]
                sv0 = mem64[stack + frame.s + _G3_C00]
                a0 = mem64[stack + frame.s + _G3_C10]
                a0 -= sv0
                a0 *= t1
                if_arch aarch64
                    asr @a0, @a0, 8
                elseif_arch x86_64
                    sar @a0, 8
                end
                sv0 += a0

                sv1 = mem64[stack + frame.s + _G3_C01]
                a0 = mem64[stack + frame.s + _G3_C11]
                a0 -= sv1
                a0 *= t1
                if_arch aarch64
                    asr @a0, @a0, 8
                elseif_arch x86_64
                    sar @a0, 8
                end
                sv1 += a0

                t1 = mem64[stack + frame.s + _G3_FZ]
                r0 = sv1
                r0 -= sv0
                r0 *= t1
                if_arch aarch64
                    asr @r0, @r0, 8
                elseif_arch x86_64
                    sar @r0, 8
                end
                r0 += sv0
            end
        end
        ret
    end

align 4
_gsdf_sample_rgb:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[80]), align 16
            let g @ abi.s0, base @ abi.s1, sv0 @ abi.s2, sv1 @ abi.s3
            g = a0
            a1 -= GSDF_HALF
            a2 -= GSDF_HALF
            a3 -= GSDF_HALF
            movi @t0, 65279
            if a1 <s 0 then
                a1 = 0
            end
            if a1 >s t0 then
                a1 = t0
            end
            if a2 <s 0 then
                a2 = 0
            end
            if a2 >s t0 then
                a2 = t0
            end
            if a3 <s 0 then
                a3 = 0
            end
            if a3 >s t0 then
                a3 = t0
            end

            t0 = a1
            t0 &= 0xFF
            mem64[stack + frame.s + _G3_FX] = t0
            t0 = a2
            t0 &= 0xFF
            mem64[stack + frame.s + _G3_FY] = t0
            t0 = a3
            t0 &= 0xFF
            mem64[stack + frame.s + _G3_FZ] = t0
            a1 >>= 8
            a2 >>= 8
            a3 >>= 8
            mem64[stack + frame.s + _G3_VX] = a1
            mem64[stack + frame.s + _G3_VY] = a2
            mem64[stack + frame.s + _G3_VZ] = a3

            a0 = g
            a1 = mem64[stack + frame.s + _G3_VX]
            a2 = mem64[stack + frame.s + _G3_VY]
            a3 = mem64[stack + frame.s + _G3_VZ]
            invoke _gsdf_sample_vox_rgb
            sv0 = r0
            a0 = g
            a1 = mem64[stack + frame.s + _G3_VX]
            a1 += 1
            a2 = mem64[stack + frame.s + _G3_VY]
            a3 = mem64[stack + frame.s + _G3_VZ]
            invoke _gsdf_sample_vox_rgb
            a1 = r0
            a0 = sv0
            a2 = mem64[stack + frame.s + _G3_FX]
            invoke _gsdf_lerp_rgb
            mem64[stack + frame.s + _G3_C00] = r0

            a0 = g
            a1 = mem64[stack + frame.s + _G3_VX]
            a2 = mem64[stack + frame.s + _G3_VY]
            a2 += 1
            a3 = mem64[stack + frame.s + _G3_VZ]
            invoke _gsdf_sample_vox_rgb
            sv0 = r0
            a0 = g
            a1 = mem64[stack + frame.s + _G3_VX]
            a1 += 1
            a2 = mem64[stack + frame.s + _G3_VY]
            a2 += 1
            a3 = mem64[stack + frame.s + _G3_VZ]
            invoke _gsdf_sample_vox_rgb
            a1 = r0
            a0 = sv0
            a2 = mem64[stack + frame.s + _G3_FX]
            invoke _gsdf_lerp_rgb
            mem64[stack + frame.s + _G3_C10] = r0

            a0 = g
            a1 = mem64[stack + frame.s + _G3_VX]
            a2 = mem64[stack + frame.s + _G3_VY]
            a3 = mem64[stack + frame.s + _G3_VZ]
            a3 += 1
            invoke _gsdf_sample_vox_rgb
            sv0 = r0
            a0 = g
            a1 = mem64[stack + frame.s + _G3_VX]
            a1 += 1
            a2 = mem64[stack + frame.s + _G3_VY]
            a3 = mem64[stack + frame.s + _G3_VZ]
            a3 += 1
            invoke _gsdf_sample_vox_rgb
            a1 = r0
            a0 = sv0
            a2 = mem64[stack + frame.s + _G3_FX]
            invoke _gsdf_lerp_rgb
            mem64[stack + frame.s + _G3_C01] = r0

            a0 = g
            a1 = mem64[stack + frame.s + _G3_VX]
            a2 = mem64[stack + frame.s + _G3_VY]
            a2 += 1
            a3 = mem64[stack + frame.s + _G3_VZ]
            a3 += 1
            invoke _gsdf_sample_vox_rgb
            sv0 = r0
            a0 = g
            a1 = mem64[stack + frame.s + _G3_VX]
            a1 += 1
            a2 = mem64[stack + frame.s + _G3_VY]
            a2 += 1
            a3 = mem64[stack + frame.s + _G3_VZ]
            a3 += 1
            invoke _gsdf_sample_vox_rgb
            a1 = r0
            a0 = sv0
            a2 = mem64[stack + frame.s + _G3_FX]
            invoke _gsdf_lerp_rgb
            mem64[stack + frame.s + _G3_C11] = r0

            a0 = mem64[stack + frame.s + _G3_C00]
            a1 = mem64[stack + frame.s + _G3_C10]
            a2 = mem64[stack + frame.s + _G3_FY]
            invoke _gsdf_lerp_rgb
            sv0 = r0

            a0 = mem64[stack + frame.s + _G3_C01]
            a1 = mem64[stack + frame.s + _G3_C11]
            a2 = mem64[stack + frame.s + _G3_FY]
            invoke _gsdf_lerp_rgb
            sv1 = r0

            a0 = sv0
            a1 = sv1
            a2 = mem64[stack + frame.s + _G3_FZ]
            invoke _gsdf_lerp_rgb
        end
        ret
    end

// ---- Real-Time 2-Level Hierarchical Sphere-Tracing MagicaCSG Clay Renderer (Band-Parallel, 1x1 Full-Res!) ----
align 4
sdf_grid_render_vp:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(s: u8[272]), align 16
            let g @ abi.s0, rt @ abi.s1, cam @ abi.s2, fb_rgba @ abi.s3, fb_w @ abi.s4
            g = a0
            rt = a1
            cam = mem64[rt + SdfRenderTarget.cam_p]
            fb_rgba = mem64[rt + SdfRenderTarget.rgba]
            fb_w = mem32[rt + SdfRenderTarget.fb_w]

            t0 = mem32[rt + SdfRenderTarget.step]
            if t0 <u 1 then
                t0 = 1
            end
            if t0 >u 4 then
                t0 = 4
            end
            mem64[stack + frame.s + _G4_STEP] = t0

            t0 = mem32[rt + SdfRenderTarget.y_start]
            mem64[stack + frame.s + _G4_PY] = t0
            t1 = mem32[rt + SdfRenderTarget.y_end]
            a0 = mem32[rt + SdfRenderTarget.vp_h]
            if t1 == 0 then
                t1 = a0
            elseif t1 >u a0 then
                t1 = a0
            end
            mem64[stack + frame.s + _G4_YEND] = t1

            a0 = mem64[g + SdfGrid.inv_cell]
            movi @a1, 0x4070000000000000
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[cam + 96]
            invoke fm.f64_div
            mem64[stack + frame.s + _G4_KSCALE] = r0

            a0 = mem64[cam + 0]
            a1 = mem64[g + SdfGrid.ox]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[g + SdfGrid.inv_cell]
            invoke fm.f64_mul
            a0 := r0
            movi @a1, 0x4070000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_GCX] = r0

            a0 = mem64[cam + 8]
            a1 = mem64[g + SdfGrid.oy]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[g + SdfGrid.inv_cell]
            invoke fm.f64_mul
            a0 := r0
            movi @a1, 0x4070000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_GCY] = r0

            a0 = mem64[cam + 16]
            a1 = mem64[g + SdfGrid.oz]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[g + SdfGrid.inv_cell]
            invoke fm.f64_mul
            a0 := r0
            movi @a1, 0x4070000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_GCZ] = r0

            a0 = mem64[cam + 24]
            a1 = mem64[stack + frame.s + _G4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_DRX] = r0
            a0 = mem64[cam + 32]
            a1 = mem64[stack + frame.s + _G4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_DRY] = r0
            a0 = mem64[cam + 40]
            a1 = mem64[stack + frame.s + _G4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_DRZ] = r0

            a0 = mem64[cam + 48]
            a1 = mem64[stack + frame.s + _G4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_neg
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_DUX] = r0
            a0 = mem64[cam + 56]
            a1 = mem64[stack + frame.s + _G4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_neg
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_DUY] = r0
            a0 = mem64[cam + 64]
            a1 = mem64[stack + frame.s + _G4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_neg
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_DUZ] = r0

            a0 = mem64[cam + 72]
            invoke fm.f64_neg
            a0 := r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_RDX] = r0
            a0 = mem64[cam + 80]
            invoke fm.f64_neg
            a0 := r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_RDY] = r0
            a0 = mem64[cam + 88]
            invoke fm.f64_neg
            a0 := r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _G4_RDZ] = r0

            t0 = mem32[rt + SdfRenderTarget.vp_w]
            t0 >>= 1
            mem64[stack + frame.s + _G4_HVW] = t0
            t0 = mem32[rt + SdfRenderTarget.vp_h]
            t0 >>= 1
            mem64[stack + frame.s + _G4_HVH] = t0

            t0 = mem64[stack + frame.s + _G4_PY]
            t1 = mem64[stack + frame.s + _G4_YEND]
            while t0 <u t1 do
                a0 = t0
                a0 <<= 4
                a1 = mem32[rt + SdfRenderTarget.vp_h]
                invoke mops.div_s64_checked
                a2 = 34
                a2 -= r0
                a3 = 37
                a3 -= r0
                a3 <<= 8
                a2 |= a3
                a3 = 46
                a3 -= r0
                a3 <<= 16
                a2 |= a3
                movi @a3, 0xFF000000
                a2 |= a3
                mem64[stack + frame.s + _G4_BG_COL] = a2

                t0 = 0
                mem64[stack + frame.s + _G4_PX] = t0
                t1 = mem32[rt + SdfRenderTarget.vp_w]
                while t0 <u t1 do
                    a0 = t0
                    a1 = mem64[stack + frame.s + _G4_HVW]
                    a0 -= a1
                    a1 = mem64[stack + frame.s + _G4_PY]
                    a2 = mem64[stack + frame.s + _G4_HVH]
                    a1 -= a2

                    t0 = mem64[stack + frame.s + _G4_DRX]
                    t0 *= a0
                    t1 = mem64[stack + frame.s + _G4_DUX]
                    t1 *= a1
                    t0 += t1
                    a2 = mem64[stack + frame.s + _G4_GCX]
                    t0 += a2
                    a2 = mem64[stack + frame.s + _G4_RDX]
                    if_arch aarch64
                        asr @a2, @a2, 8
                    elseif_arch x86_64
                        sar @a2, 8
                    end
                    movi @a3, 220
                    a2 *= a3
                    t0 -= a2
                    mem64[stack + frame.s + _G4_ROX] = t0

                    t0 = mem64[stack + frame.s + _G4_DRY]
                    t0 *= a0
                    t1 = mem64[stack + frame.s + _G4_DUY]
                    t1 *= a1
                    t0 += t1
                    a2 = mem64[stack + frame.s + _G4_GCY]
                    t0 += a2
                    a2 = mem64[stack + frame.s + _G4_RDY]
                    if_arch aarch64
                        asr @a2, @a2, 8
                    elseif_arch x86_64
                        sar @a2, 8
                    end
                    movi @a3, 220
                    a2 *= a3
                    t0 -= a2
                    mem64[stack + frame.s + _G4_ROY] = t0

                    t0 = mem64[stack + frame.s + _G4_DRZ]
                    t0 *= a0
                    t1 = mem64[stack + frame.s + _G4_DUZ]
                    t1 *= a1
                    t0 += t1
                    a2 = mem64[stack + frame.s + _G4_GCZ]
                    t0 += a2
                    a2 = mem64[stack + frame.s + _G4_RDZ]
                    if_arch aarch64
                        asr @a2, @a2, 8
                    elseif_arch x86_64
                        sar @a2, 8
                    end
                    movi @a3, 220
                    a2 *= a3
                    t0 -= a2
                    mem64[stack + frame.s + _G4_ROZ] = t0

                    t0 = 0
                    mem64[stack + frame.s + _G4_MARCH_T] = t0
                    movi @t0, 131072
                    mem64[stack + frame.s + _G4_COL] = t0
                    t0 = 1
                    mem64[stack + frame.s + _G4_HIT] = t0

                    // X slab
                    a1 = mem64[stack + frame.s + _G4_RDX]
                    a2 = a1
                    if a2 <s 0 then
                        a2 = -a2
                    end
                    if a2 >s 64 then
                        a0 = mem32[g + SdfGrid.gmin_x]
                        t0 = mem64[stack + frame.s + _G4_ROX]
                        a0 -= t0
                        a0 <<= 16
                        invoke mops.div_s64_checked
                        mem64[stack + frame.s + _G4_NX] = r0
                        a0 = mem32[g + SdfGrid.gmax_x]
                        t0 = mem64[stack + frame.s + _G4_ROX]
                        a0 -= t0
                        a0 <<= 16
                        a1 = mem64[stack + frame.s + _G4_RDX]
                        invoke mops.div_s64_checked
                        t0 = mem64[stack + frame.s + _G4_NX]
                        t1 = r0
                        if t0 >s t1 then
                            a2 = t0
                            t0 = t1
                            t1 = a2
                        end
                        a2 = mem64[stack + frame.s + _G4_MARCH_T]
                        if t0 >s a2 then
                            mem64[stack + frame.s + _G4_MARCH_T] = t0
                        end
                        a2 = mem64[stack + frame.s + _G4_COL]
                        if t1 <s a2 then
                            mem64[stack + frame.s + _G4_COL] = t1
                        end
                    else
                        t0 = mem64[stack + frame.s + _G4_ROX]
                        a0 = mem32[g + SdfGrid.gmin_x]
                        a1 = mem32[g + SdfGrid.gmax_x]
                        if t0 <s a0 then
                            t1 = 0
                            mem64[stack + frame.s + _G4_HIT] = t1
                        elseif t0 >s a1 then
                            t1 = 0
                            mem64[stack + frame.s + _G4_HIT] = t1
                        end
                    end

                    // Y slab
                    t0 = mem64[stack + frame.s + _G4_HIT]
                    if t0 ~= 0 then
                        a1 = mem64[stack + frame.s + _G4_RDY]
                        a2 = a1
                        if a2 <s 0 then
                            a2 = -a2
                        end
                        if a2 >s 64 then
                            a0 = mem32[g + SdfGrid.gmin_y]
                            t0 = mem64[stack + frame.s + _G4_ROY]
                            a0 -= t0
                            a0 <<= 16
                            invoke mops.div_s64_checked
                            mem64[stack + frame.s + _G4_NX] = r0
                            a0 = mem32[g + SdfGrid.gmax_y]
                            t0 = mem64[stack + frame.s + _G4_ROY]
                            a0 -= t0
                            a0 <<= 16
                            a1 = mem64[stack + frame.s + _G4_RDY]
                            invoke mops.div_s64_checked
                            t0 = mem64[stack + frame.s + _G4_NX]
                            t1 = r0
                            if t0 >s t1 then
                                a2 = t0
                                t0 = t1
                                t1 = a2
                            end
                            a2 = mem64[stack + frame.s + _G4_MARCH_T]
                            if t0 >s a2 then
                                mem64[stack + frame.s + _G4_MARCH_T] = t0
                            end
                            a2 = mem64[stack + frame.s + _G4_COL]
                            if t1 <s a2 then
                                mem64[stack + frame.s + _G4_COL] = t1
                            end
                        else
                            t0 = mem64[stack + frame.s + _G4_ROY]
                            a0 = mem32[g + SdfGrid.gmin_y]
                            a1 = mem32[g + SdfGrid.gmax_y]
                            if t0 <s a0 then
                                t1 = 0
                                mem64[stack + frame.s + _G4_HIT] = t1
                            elseif t0 >s a1 then
                                t1 = 0
                                mem64[stack + frame.s + _G4_HIT] = t1
                            end
                        end
                    end

                    // Z slab
                    t0 = mem64[stack + frame.s + _G4_HIT]
                    if t0 ~= 0 then
                        a1 = mem64[stack + frame.s + _G4_RDZ]
                        a2 = a1
                        if a2 <s 0 then
                            a2 = -a2
                        end
                        if a2 >s 64 then
                            a0 = mem32[g + SdfGrid.gmin_z]
                            t0 = mem64[stack + frame.s + _G4_ROZ]
                            a0 -= t0
                            a0 <<= 16
                            invoke mops.div_s64_checked
                            mem64[stack + frame.s + _G4_NX] = r0
                            a0 = mem32[g + SdfGrid.gmax_z]
                            t0 = mem64[stack + frame.s + _G4_ROZ]
                            a0 -= t0
                            a0 <<= 16
                            a1 = mem64[stack + frame.s + _G4_RDZ]
                            invoke mops.div_s64_checked
                            t0 = mem64[stack + frame.s + _G4_NX]
                            t1 = r0
                            if t0 >s t1 then
                                a2 = t0
                                t0 = t1
                                t1 = a2
                            end
                            a2 = mem64[stack + frame.s + _G4_MARCH_T]
                            if t0 >s a2 then
                                mem64[stack + frame.s + _G4_MARCH_T] = t0
                            end
                            a2 = mem64[stack + frame.s + _G4_COL]
                            if t1 <s a2 then
                                mem64[stack + frame.s + _G4_COL] = t1
                            end
                        else
                            t0 = mem64[stack + frame.s + _G4_ROZ]
                            a0 = mem32[g + SdfGrid.gmin_z]
                            a1 = mem32[g + SdfGrid.gmax_z]
                            if t0 <s a0 then
                                t1 = 0
                                mem64[stack + frame.s + _G4_HIT] = t1
                            elseif t0 >s a1 then
                                t1 = 0
                                mem64[stack + frame.s + _G4_HIT] = t1
                            end
                        end
                    end

                    // 2-Level Hierarchical Macro-Leap + Fine 256^3 Sphere Trace!
                    t0 = mem64[stack + frame.s + _G4_HIT]
                    a2 = mem64[stack + frame.s + _G4_MARCH_T]
                    a3 = mem64[stack + frame.s + _G4_COL]
                    t1 = 0
                    mem64[stack + frame.s + _G4_HIT] = t1
                    if t0 ~= 0 then
                        if a2 <=s a3 then
                            t1 = 0
                            mem64[stack + frame.s + _G4_NX] = t1
                            while t1 <u 80 do
                                a2 = mem64[stack + frame.s + _G4_MARCH_T]
                                a3 = mem64[stack + frame.s + _G4_COL]
                                if a2 >s a3 then
                                    break
                                end

                                a0 = mem64[stack + frame.s + _G4_RDX]
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 16
                                elseif_arch x86_64
                                    sar @a0, 16
                                end
                                t0 = mem64[stack + frame.s + _G4_ROX]
                                t0 += a0
                                mem64[stack + frame.s + _G4_GX] = t0

                                a0 = mem64[stack + frame.s + _G4_RDY]
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 16
                                elseif_arch x86_64
                                    sar @a0, 16
                                end
                                t0 = mem64[stack + frame.s + _G4_ROY]
                                t0 += a0
                                mem64[stack + frame.s + _G4_GY] = t0

                                a0 = mem64[stack + frame.s + _G4_RDZ]
                                a0 *= a2
                                if_arch aarch64
                                    asr @a0, @a0, 16
                                elseif_arch x86_64
                                    sar @a0, 16
                                end
                                t0 = mem64[stack + frame.s + _G4_ROZ]
                                t0 += a0
                                mem64[stack + frame.s + _G4_GZ] = t0

                                a0 = mem64[stack + frame.s + _G4_GX]
                                if_arch aarch64
                                    asr @a0, @a0, 11
                                elseif_arch x86_64
                                    sar @a0, 11
                                end
                                a1 = mem64[stack + frame.s + _G4_GY]
                                if_arch aarch64
                                    asr @a1, @a1, 11
                                elseif_arch x86_64
                                    sar @a1, 11
                                end
                                a3 = mem64[stack + frame.s + _G4_GZ]
                                if_arch aarch64
                                    asr @a3, @a3, 11
                                elseif_arch x86_64
                                    sar @a3, 11
                                end
                                if a0 <s 0 then
                                    a0 = 0
                                end
                                if a0 >s 31 then
                                    a0 = 31
                                end
                                if a1 <s 0 then
                                    a1 = 0
                                end
                                if a1 >s 31 then
                                    a1 = 31
                                end
                                if a3 <s 0 then
                                    a3 = 0
                                end
                                if a3 >s 31 then
                                    a3 = 31
                                end

                                a3 <<= 10
                                a1 <<= 5
                                a3 |= a1
                                a3 |= a0
                                t0 = mem64[g + SdfGrid.map_p]
                                movi @a0, GSDF_OFF_MACRO
                                t0 += a0
                                a0 = mem8[t0 + a3]

                                if a0 >=u 2 then
                                    a0 -= 1
                                    movi @a1, 1408
                                    a0 *= a1
                                    t0 = mem64[stack + frame.s + _G4_MARCH_T]
                                    t0 += a0
                                    mem64[stack + frame.s + _G4_MARCH_T] = t0
                                elseif a0 == 1 then
                                    t0 = mem64[stack + frame.s + _G4_MARCH_T]
                                    t0 += 512
                                    mem64[stack + frame.s + _G4_MARCH_T] = t0
                                else
                                    a0 = g
                                    a1 = mem64[stack + frame.s + _G4_GX]
                                    a2 = mem64[stack + frame.s + _G4_GY]
                                    a3 = mem64[stack + frame.s + _G4_GZ]
                                    invoke sdf_grid_sample
                                    if r0 <=s 16 then
                                        // Pull hit point cleanly back onto exact outer d=0 surface (never past triangle plane!)
                                        if r0 <s 0 then
                                            t0 = mem64[stack + frame.s + _G4_MARCH_T]
                                            t0 += r0
                                            mem64[stack + frame.s + _G4_MARCH_T] = t0
                                            a0 = mem64[stack + frame.s + _G4_RDX]
                                            a0 *= t0
                                            if_arch aarch64
                                                asr @a0, @a0, 16
                                            elseif_arch x86_64
                                                sar @a0, 16
                                            end
                                            a1 = mem64[stack + frame.s + _G4_ROX]
                                            a1 += a0
                                            mem64[stack + frame.s + _G4_GX] = a1
                                            a0 = mem64[stack + frame.s + _G4_RDY]
                                            a0 *= t0
                                            if_arch aarch64
                                                asr @a0, @a0, 16
                                            elseif_arch x86_64
                                                sar @a0, 16
                                            end
                                            a1 = mem64[stack + frame.s + _G4_ROY]
                                            a1 += a0
                                            mem64[stack + frame.s + _G4_GY] = a1
                                            a0 = mem64[stack + frame.s + _G4_RDZ]
                                            a0 *= t0
                                            if_arch aarch64
                                                asr @a0, @a0, 16
                                            elseif_arch x86_64
                                                sar @a0, 16
                                            end
                                            a1 = mem64[stack + frame.s + _G4_ROZ]
                                            a1 += a0
                                            mem64[stack + frame.s + _G4_GZ] = a1
                                        end
                                        t0 = 1
                                        mem64[stack + frame.s + _G4_HIT] = t0
                                        break
                                    end
                                    movi @a1, 192
                                    r0 *= a1
                                    if_arch aarch64
                                        asr @r0, @r0, 8
                                    elseif_arch x86_64
                                        sar @r0, 8
                                    end
                                    if r0 <s 28 then
                                        r0 = 28
                                    end
                                    movi @t0, 1024
                                    if r0 >s t0 then
                                        r0 = t0
                                    end
                                    t0 = mem64[stack + frame.s + _G4_MARCH_T]
                                    t0 += r0
                                    mem64[stack + frame.s + _G4_MARCH_T] = t0
                                end

                                t1 = mem64[stack + frame.s + _G4_NX]
                                t1 += 1
                                mem64[stack + frame.s + _G4_NX] = t1
                            end
                        end
                    end

                    // 3. Shade surface hit (crisp h=64=0.25vox gradient strictly inside shell + front-facing normal guard!)
                    t0 = mem64[stack + frame.s + _G4_HIT]
                    if t0 ~= 0 then
                        a0 = g
                        a1 = mem64[stack + frame.s + _G4_GX]
                        a1 += GSDF_GRAD_H
                        a2 = mem64[stack + frame.s + _G4_GY]
                        a3 = mem64[stack + frame.s + _G4_GZ]
                        invoke sdf_grid_sample
                        mem64[stack + frame.s + _G4_NX] = r0
                        a0 = g
                        a1 = mem64[stack + frame.s + _G4_GX]
                        a1 -= GSDF_GRAD_H
                        a2 = mem64[stack + frame.s + _G4_GY]
                        a3 = mem64[stack + frame.s + _G4_GZ]
                        invoke sdf_grid_sample
                        t0 = mem64[stack + frame.s + _G4_NX]
                        t0 -= r0
                        mem64[stack + frame.s + _G4_NX] = t0

                        a0 = g
                        a1 = mem64[stack + frame.s + _G4_GX]
                        a2 = mem64[stack + frame.s + _G4_GY]
                        a2 += GSDF_GRAD_H
                        a3 = mem64[stack + frame.s + _G4_GZ]
                        invoke sdf_grid_sample
                        mem64[stack + frame.s + _G4_NY] = r0
                        a0 = g
                        a1 = mem64[stack + frame.s + _G4_GX]
                        a2 = mem64[stack + frame.s + _G4_GY]
                        a2 -= GSDF_GRAD_H
                        a3 = mem64[stack + frame.s + _G4_GZ]
                        invoke sdf_grid_sample
                        t0 = mem64[stack + frame.s + _G4_NY]
                        t0 -= r0
                        mem64[stack + frame.s + _G4_NY] = t0

                        a0 = g
                        a1 = mem64[stack + frame.s + _G4_GX]
                        a2 = mem64[stack + frame.s + _G4_GY]
                        a3 = mem64[stack + frame.s + _G4_GZ]
                        a3 += GSDF_GRAD_H
                        invoke sdf_grid_sample
                        mem64[stack + frame.s + _G4_NZ] = r0
                        a0 = g
                        a1 = mem64[stack + frame.s + _G4_GX]
                        a2 = mem64[stack + frame.s + _G4_GY]
                        a3 = mem64[stack + frame.s + _G4_GZ]
                        a3 -= GSDF_GRAD_H
                        invoke sdf_grid_sample
                        t0 = mem64[stack + frame.s + _G4_NZ]
                        t0 -= r0
                        mem64[stack + frame.s + _G4_NZ] = t0

                        t0 = mem64[stack + frame.s + _G4_NX]
                        t0 *= t0
                        a0 = t0
                        t0 = mem64[stack + frame.s + _G4_NY]
                        t0 *= t0
                        a0 += t0
                        t0 = mem64[stack + frame.s + _G4_NZ]
                        t0 *= t0
                        a0 += t0
                        if a0 <s 1 then
                            a0 = 1
                        end
                        invoke fm.i64_to_f64
                        a0 := r0
                        invoke fm.f64_sqrt
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        if r0 <s 1 then
                            r0 = 1
                        end
                        a3 = r0

                        a0 = mem64[stack + frame.s + _G4_NX]
                        a0 <<= 12
                        a1 = a3
                        invoke mops.div_s64_checked
                        mem64[stack + frame.s + _G4_NX] = r0
                        a0 = mem64[stack + frame.s + _G4_NY]
                        a0 <<= 12
                        a1 = a3
                        invoke mops.div_s64_checked
                        mem64[stack + frame.s + _G4_NY] = r0
                        a0 = mem64[stack + frame.s + _G4_NZ]
                        a0 <<= 12
                        a1 = a3
                        invoke mops.div_s64_checked
                        mem64[stack + frame.s + _G4_NZ] = r0

                        // Two-sided normal guard: ensure N faces eye (-rd) so thin shells never flip black!
                        a0 = mem64[stack + frame.s + _G4_NX]
                        a1 = mem64[stack + frame.s + _G4_RDX]
                        a0 *= a1
                        t0 = mem64[stack + frame.s + _G4_NY]
                        t1 = mem64[stack + frame.s + _G4_RDY]
                        t0 *= t1
                        a0 += t0
                        t0 = mem64[stack + frame.s + _G4_NZ]
                        t1 = mem64[stack + frame.s + _G4_RDZ]
                        t0 *= t1
                        a0 += t0
                        if a0 >s 0 then
                            t0 = mem64[stack + frame.s + _G4_NX]
                            t0 = -t0
                            mem64[stack + frame.s + _G4_NX] = t0
                            t0 = mem64[stack + frame.s + _G4_NY]
                            t0 = -t0
                            mem64[stack + frame.s + _G4_NY] = t0
                            t0 = mem64[stack + frame.s + _G4_NZ]
                            t0 = -t0
                            mem64[stack + frame.s + _G4_NZ] = t0
                        end

                        t0 = 256
                        mem64[stack + frame.s + _G4_AO] = t0

                        // Tap 1: s = 1.5 fine voxels
                        a1 = mem64[stack + frame.s + _G4_NX]
                        t1 = 3
                        a1 *= t1
                        if_arch aarch64
                            asr @a1, @a1, 5
                        elseif_arch x86_64
                            sar @a1, 5
                        end
                        t0 = mem64[stack + frame.s + _G4_GX]
                        a1 += t0
                        a2 = mem64[stack + frame.s + _G4_NY]
                        a2 *= t1
                        if_arch aarch64
                            asr @a2, @a2, 5
                        elseif_arch x86_64
                            sar @a2, 5
                        end
                        t0 = mem64[stack + frame.s + _G4_GY]
                        a2 += t0
                        a3 = mem64[stack + frame.s + _G4_NZ]
                        a3 *= t1
                        if_arch aarch64
                            asr @a3, @a3, 5
                        elseif_arch x86_64
                            sar @a3, 5
                        end
                        t0 = mem64[stack + frame.s + _G4_GZ]
                        a3 += t0
                        a0 = g
                        invoke sdf_grid_sample
                        t0 = 384
                        t0 -= r0
                        if t0 >s 0 then
                            t0 >>= 3
                            t1 = mem64[stack + frame.s + _G4_AO]
                            t1 -= t0
                            mem64[stack + frame.s + _G4_AO] = t1
                        end

                        // Tap 2: s = 3.5 fine voxels
                        a1 = mem64[stack + frame.s + _G4_NX]
                        t1 = 7
                        a1 *= t1
                        if_arch aarch64
                            asr @a1, @a1, 5
                        elseif_arch x86_64
                            sar @a1, 5
                        end
                        t0 = mem64[stack + frame.s + _G4_GX]
                        a1 += t0
                        a2 = mem64[stack + frame.s + _G4_NY]
                        a2 *= t1
                        if_arch aarch64
                            asr @a2, @a2, 5
                        elseif_arch x86_64
                            sar @a2, 5
                        end
                        t0 = mem64[stack + frame.s + _G4_GY]
                        a2 += t0
                        a3 = mem64[stack + frame.s + _G4_NZ]
                        a3 *= t1
                        if_arch aarch64
                            asr @a3, @a3, 5
                        elseif_arch x86_64
                            sar @a3, 5
                        end
                        t0 = mem64[stack + frame.s + _G4_GZ]
                        a3 += t0
                        a0 = g
                        invoke sdf_grid_sample
                        t0 = 896
                        t0 -= r0
                        if t0 >s 0 then
                            t0 >>= 4
                            t1 = mem64[stack + frame.s + _G4_AO]
                            t1 -= t0
                            mem64[stack + frame.s + _G4_AO] = t1
                        end

                        // Tap 3: s = 7.0 fine voxels
                        a1 = mem64[stack + frame.s + _G4_NX]
                        t1 = 7
                        a1 *= t1
                        if_arch aarch64
                            asr @a1, @a1, 4
                        elseif_arch x86_64
                            sar @a1, 4
                        end
                        t0 = mem64[stack + frame.s + _G4_GX]
                        a1 += t0
                        a2 = mem64[stack + frame.s + _G4_NY]
                        a2 *= t1
                        if_arch aarch64
                            asr @a2, @a2, 4
                        elseif_arch x86_64
                            sar @a2, 4
                        end
                        t0 = mem64[stack + frame.s + _G4_GY]
                        a2 += t0
                        a3 = mem64[stack + frame.s + _G4_NZ]
                        a3 *= t1
                        if_arch aarch64
                            asr @a3, @a3, 4
                        elseif_arch x86_64
                            sar @a3, 4
                        end
                        t0 = mem64[stack + frame.s + _G4_GZ]
                        a3 += t0
                        a0 = g
                        invoke sdf_grid_sample
                        movi @t0, 1792
                        t0 -= r0
                        if t0 >s 0 then
                            t0 >>= 6
                            t1 = mem64[stack + frame.s + _G4_AO]
                            t1 -= t0
                            mem64[stack + frame.s + _G4_AO] = t1
                        end

                        t0 = mem64[stack + frame.s + _G4_AO]
                        if t0 <s 88 then
                            t0 = 88
                        end
                        if t0 >s 256 then
                            t0 = 256
                        end
                        mem64[stack + frame.s + _G4_AO] = t0

                        a0 = g
                        a1 = mem64[stack + frame.s + _G4_GX]
                        a2 = mem64[stack + frame.s + _G4_GY]
                        a3 = mem64[stack + frame.s + _G4_GZ]
                        invoke _gsdf_sample_rgb
                        mem64[stack + frame.s + _G4_COL] = r0

                        a0 = mem64[stack + frame.s + _G4_NX]
                        movi @t1, 2250
                        a0 *= t1
                        t0 = mem64[stack + frame.s + _G4_NY]
                        t0 *= t1
                        a0 -= t0
                        t0 = mem64[stack + frame.s + _G4_NZ]
                        movi @t1, 2580
                        t0 *= t1
                        a0 += t0
                        if_arch aarch64
                            asr @a0, @a0, 12
                        elseif_arch x86_64
                            sar @a0, 12
                        end
                        a2 = a0
                        a2 += 1100
                        if a2 <s 0 then
                            a2 = 0
                        end
                        a2 >>= 5

                        a0 = mem64[stack + frame.s + _G4_NX]
                        a1 = mem64[stack + frame.s + _G4_RDX]
                        a0 *= a1
                        t0 = mem64[stack + frame.s + _G4_NY]
                        t1 = mem64[stack + frame.s + _G4_RDY]
                        t0 *= t1
                        a0 += t0
                        t0 = mem64[stack + frame.s + _G4_NZ]
                        t1 = mem64[stack + frame.s + _G4_RDZ]
                        t0 *= t1
                        a0 += t0
                        a0 = -a0
                        if_arch aarch64
                            asr @a0, @a0, 16
                        elseif_arch x86_64
                            sar @a0, 16
                        end
                        if a0 <s 0 then
                            a0 = 0
                        end
                        a3 = a0

                        t0 = mem64[stack + frame.s + _G4_NZ]
                        movi @t1, 4096
                        t0 += t1
                        t0 >>= 7
                        t1 = a3
                        t1 >>= 6
                        a2 += 50
                        a2 += t0
                        a2 += t1
                        t0 = mem64[stack + frame.s + _G4_AO]
                        a2 *= t0
                        a2 >>= 8
                        if a2 >s 278 then
                            a2 = 278
                        end

                        movi @t0, 4096
                        t0 -= a3
                        if t0 <s 0 then
                            t0 = 0
                        end
                        t0 *= t0
                        t0 >>= 19
                        a1 = mem64[stack + frame.s + _G4_AO]
                        t0 *= a1
                        t0 >>= 8

                        a3 = mem64[stack + frame.s + _G4_COL]
                        a0 = a3
                        a0 &= 0xFF
                        a0 *= a2
                        a0 >>= 8
                        a0 += t0
                        if a0 >s 255 then
                            a0 = 255
                        end
                        a1 = a0
                        a0 = a3
                        a0 >>= 8
                        a0 &= 0xFF
                        a0 *= a2
                        a0 >>= 8
                        a0 += t0
                        if a0 >s 255 then
                            a0 = 255
                        end
                        a0 <<= 8
                        a1 |= a0
                        a0 = a3
                        a0 >>= 16
                        a0 &= 0xFF
                        a0 *= a2
                        a0 >>= 8
                        a0 += t0
                        if a0 >s 255 then
                            a0 = 255
                        end
                        a0 <<= 16
                        a1 |= a0
                        movi @a0, 0xFF000000
                        a1 |= a0
                        mem64[stack + frame.s + _G4_COL] = a1
                    else
                        t0 = mem64[stack + frame.s + _G4_BG_COL]
                        mem64[stack + frame.s + _G4_COL] = t0
                    end

                    // 4. Write pixel (1x1 fast path or step x step)
                    a3 = mem64[stack + frame.s + _G4_COL]
                    a1 = mem64[stack + frame.s + _G4_STEP]
                    if a1 == 1 then
                        a2 = mem64[stack + frame.s + _G4_PY]
                        t0 = mem32[rt + SdfRenderTarget.vp_y]
                        a2 += t0
                        a2 *= fb_w
                        t0 = mem32[rt + SdfRenderTarget.vp_x]
                        a2 += t0
                        t0 = mem64[stack + frame.s + _G4_PX]
                        a2 += t0
                        a2 <<= 2
                        mem32[fb_rgba + a2] = a3:32
                    else
                        t0 = 0
                        while t0 <u a1 do
                            a2 = mem64[stack + frame.s + _G4_PY]
                            a2 += t0
                            t1 = mem32[rt + SdfRenderTarget.vp_h]
                            if a2 <u t1 then
                                t1 = mem32[rt + SdfRenderTarget.vp_y]
                                a2 += t1
                                a2 *= fb_w
                                t1 = mem32[rt + SdfRenderTarget.vp_x]
                                a2 += t1
                                t1 = mem64[stack + frame.s + _G4_PX]
                                a2 += t1
                                a4 = mem32[rt + SdfRenderTarget.vp_w]
                                a0 = 0
                                while a0 <u a1 do
                                    t1 = mem64[stack + frame.s + _G4_PX]
                                    t1 += a0
                                    if t1 <u a4 then
                                        t1 = a2
                                        t1 += a0
                                        t1 <<= 2
                                        mem32[fb_rgba + t1] = a3:32
                                    end
                                    a0 += 1
                                end
                            end
                            t0 += 1
                        end
                    end

                    t0 = mem64[stack + frame.s + _G4_PX]
                    a1 = mem64[stack + frame.s + _G4_STEP]
                    t0 += a1
                    mem64[stack + frame.s + _G4_PX] = t0
                    t1 = mem32[rt + SdfRenderTarget.vp_w]
                end

                t0 = mem64[stack + frame.s + _G4_PY]
                a1 = mem64[stack + frame.s + _G4_STEP]
                t0 += a1
                mem64[stack + frame.s + _G4_PY] = t0
                t1 = mem64[stack + frame.s + _G4_YEND]
            end
        end
        ret
    end

end
