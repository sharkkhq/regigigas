// src/l3_domain/sdf/grid_sdf.asm — Layer 3: Real-Time Triangle-Soup -> MagicaCSG 3D SDF Volume
//                                  (Exact Voronoi Narrow-Band + Polynomial smin Color/Shape Blend +
//                                   Fast-Sweeping Eikonal + Trilinear Sphere-Tracing Clay Renderer)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l4_render/studio.asm (struct offsets only -> decoupled via explicit args),
//               std/abi/linux.asm, std/mem.asm, std/math_ops.asm, std/os/linux.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Design:
//   - Converts ANY set of EditMesh triangle meshes (CAD solids, organic sculptures, or live animated
//     multi-material glTF characters) into a 64^3 Q16.16 Signed Distance Field + per-voxel RGB albedo.
//   - Polynomial MagicaCSG smooth union smin(a, b, k) carves organic fillets & blends UV-transferred
//     colors smoothly wherever surfaces meet, then 2-pass 3D Fast Sweeping guarantees a globally valid
//     Lipschitz-1 Euclidean SDF for artifact-free sphere tracing.
//   - Real-time sphere-tracing viewport renderer computes analytical central-difference SDF normals,
//     3-tap MagicaCSG soft SDF ambient occlusion, subsurface wrap fill, rim highlight & clay specular!

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_ops.asm" as mops
import "std/os/linux.asm" as linux

if_arch x86
    bits 64
end

// ---- Grid Constants (64^3 Q16.16 = 2 MiB resident in L3 cache!) ----
GSDF_N          = 64
GSDF_N2         = 4096
GSDF_N3         = 262144
GSDF_UNIT       = 65536                 // 1.0 voxel in Q16.16
GSDF_HALF       = 32768                 // 0.5 voxel in Q16.16
GSDF_FAR        = 4194304               // 64.0 voxels in Q16.16
GSDF_MAP_BYTES  = 4194304               // 1 MiB dist + 1 MiB rgb + 1 MiB mesh_dist + 1 MiB mesh_rgb

// Default MagicaCSG parameters (Q16.16 voxels)
GSDF_DEF_SMOOTH = 98304                 // 1.5 voxels smooth-union k
GSDF_DEF_SHELL  = 52428                 // 0.80 voxels clay shell thickness

// ---- SdfGrid Descriptor (128 bytes, caller-owned) ----
struct SdfGrid, layout=c
    dist_p:        u64                  // +0   *i32[262144] Q16.16 signed distance
    rgb_p:         u64                  // +8   *u32[262144] 0x00RRGGBB smooth-blended albedo
    map_p:         u64                  // +16  mmap base
    map_sz:        u64                  // +24  mmap size (2 MiB)
    ox:            u64                  // +32  f64 world origin x of grid (0,0,0)
    oy:            u64                  // +40  f64 world origin y
    oz:            u64                  // +48  f64 world origin z
    cell:          u64                  // +56  f64 world size of 1 voxel
    inv_cell:      u64                  // +64  f64 1.0 / cell
    smooth_k:      i32                  // +72  Q16.16 polynomial smin radius k
    shell_r:       i32                  // +76  Q16.16 shell thickness offset
    smooth_preset: u32                  // +80  0..3 live MagicaCSG preset index
    valid:         u32                  // +84  1 if grid contains a valid scene
    gmin_x:        i32                  // +88  active tight grid AABB min (Q16.16)
    gmin_y:        i32                  // +92
    gmin_z:        i32                  // +96
    gmax_x:        i32                  // +100 active tight grid AABB max (Q16.16)
    gmax_y:        i32                  // +104
    gmax_z:        i32                  // +108
    mdist_p:       u64                  // +112 *i32[262144] per-mesh exact hard-min scratch
    mrgb_p:        u64                  // +120 *u32[262144] per-mesh albedo scratch
end
assert SdfGrid.SIZE == 128

// ---- Decoupled View/FB Target Struct (mirrors StudioFb/StudioCam/StudioVp offsets cleanly) ----
// Passed to sdf_grid_render_vp via raw pointers to avoid circular imports with studio.asm!
struct SdfRenderTarget, layout=c
    rgba:   u64                         // +0   *u32 RGBA8 framebuffer
    zbuf:   u64                         // +8   *u32 Z-buffer
    fb_w:   u32                         // +16  framebuffer total width
    fb_h:   u32                         // +20  framebuffer total height
    vp_x:   u32                         // +24  viewport x
    vp_y:   u32                         // +28  viewport y
    vp_w:   u32                         // +32  viewport width
    vp_h:   u32                         // +36  viewport height
    step:   u32                         // +40  pixel step (1 = native full-res, 2 = fast 2x2)
    _pad:   u32                         // +44
    cam_p:  u64                         // +48  *StudioCam (112 B: cx,cy,cz, rx,ry,rz, ux,uy,uz, fx,fy,fz, scale, inv_span)
end
assert SdfRenderTarget.SIZE == 56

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

contract sdf_grid_build_from_meshes
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

contract sdf_grid_sample
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract sdf_grid_render_vp
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

// Internal helpers
contract _gsdf_pt_tri_dist_q16
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract _gsdf_lerp_rgb
    inputs    abi.arg0, abi.arg1, abi.arg2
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

_GF1_ABX = 0
_GF1_ABY = 8
_GF1_ABZ = 16
_GF1_ACX = 24
_GF1_ACY = 32
_GF1_ACZ = 40
_GF1_APX = 48
_GF1_APY = 56
_GF1_APZ = 64
_GF1_BPX = 72
_GF1_BPY = 80
_GF1_BPZ = 88
_GF1_CPX = 96
_GF1_CPY = 104
_GF1_CPZ = 112
_GF1_D1 = 120
_GF1_D2 = 128
_GF1_D3 = 136
_GF1_D4 = 144
_GF1_D5 = 152
_GF1_D6 = 160
_GF1_QX = 168
_GF1_QY = 176
_GF1_QZ = 184
_GF1_DONE = 192
_GF2_PA = 0
_GF2_PB = 24
_GF2_PC = 48
_GF2_PV = 72
_GF2_MCNT = 96
_GF2_MI = 104
_GF2_MP = 112
_GF2_TI = 120
_GF2_TCNT = 128
_GF2_IX0 = 136
_GF2_IX1 = 144
_GF2_IY0 = 152
_GF2_IY1 = 160
_GF2_IZ0 = 168
_GF2_IZ1 = 176
_GF2_IX = 184
_GF2_IY = 192
_GF2_IZ = 200
_GF2_PAD = 208
_GF2_K_SM = 216
_GF2_INV_4K = 224
_GF2_INV_K128 = 232
_GF2_TRI_RGB = 240
_GF2_EX_P = 248
_GF2_SPAN = 256
_GF2_CX = 264
_GF2_CY = 272
_GF2_CZ = 280
_GF2_IDX = 288
_GF2_D_OLD = 296
_GF2_D_NEW = 304
_GF2_GMIN_X = 312
_GF2_GMIN_Y = 320
_GF2_GMIN_Z = 328
_GF2_GMAX_X = 336
_GF2_GMAX_Y = 344
_GF2_GMAX_Z = 352
_GF3_FX = 0
_GF3_FY = 8
_GF3_FZ = 16
_GF3_C00 = 24
_GF3_C10 = 32
_GF3_C01 = 40
_GF3_C11 = 48
_GF4_GCX = 0
_GF4_GCY = 8
_GF4_GCZ = 16
_GF4_DRX = 24
_GF4_DRY = 32
_GF4_DRZ = 40
_GF4_DUX = 48
_GF4_DUY = 56
_GF4_DUZ = 64
_GF4_RDX = 72
_GF4_RDY = 80
_GF4_RDZ = 88
_GF4_HVW = 96
_GF4_HVH = 104
_GF4_PX = 112
_GF4_PY = 120
_GF4_STEP = 128
_GF4_ROX = 136
_GF4_ROY = 144
_GF4_ROZ = 152
_GF4_GX = 160
_GF4_GY = 168
_GF4_GZ = 176
_GF4_MARCH_T = 184
_GF4_HIT = 192
_GF4_NX = 200
_GF4_NY = 208
_GF4_NZ = 216
_GF4_AO = 224
_GF4_COL = 232
_GF4_KSCALE = 240
_GF4_BG_COL = 248

region text

// ---- Lifecycle: Init / Destroy / Cycle Smoothness ----

align 4
sdf_grid_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0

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
                mem64[g + SdfGrid.dist_p] = r0
                movi @t0, 1048576
                r0 += t0
                mem64[g + SdfGrid.rgb_p] = r0
                r0 += t0
                mem64[g + SdfGrid.mdist_p] = r0
                r0 += t0
                mem64[g + SdfGrid.mrgb_p] = r0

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
                mem64[g + SdfGrid.dist_p] = t0
                mem64[g + SdfGrid.rgb_p] = t0
                mem32[g + SdfGrid.valid] = t0:32
            end
        end
        ret
    end

// Cycle MagicaCSG smoothness presets:
//   0: Crisp SDF       (k = 0.0,  shell = 0.72)
//   1: MagicaCSG Clay  (k = 1.5,  shell = 0.80) [default]
//   2: Organic Blend   (k = 3.2,  shell = 0.90)
//   3: Soft Metaball   (k = 5.5,  shell = 1.05)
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
            movi @t1, 47186                     // 0.72
            mem32[a0 + SdfGrid.shell_r] = t1:32
        elseif t0 == 1 then
            movi @t1, 98304                     // 1.50
            mem32[a0 + SdfGrid.smooth_k] = t1:32
            movi @t1, 52428                     // 0.80
            mem32[a0 + SdfGrid.shell_r] = t1:32
        elseif t0 == 2 then
            movi @t1, 209715                    // 3.20
            mem32[a0 + SdfGrid.smooth_k] = t1:32
            movi @t1, 58982                     // 0.90
            mem32[a0 + SdfGrid.shell_r] = t1:32
        else
            movi @t1, 360448                    // 5.50
            mem32[a0 + SdfGrid.smooth_k] = t1:32
            movi @t1, 68812                     // 1.05
            mem32[a0 + SdfGrid.shell_r] = t1:32
        end
        r0 = t0
        ret
    end

// ---- Helper: Fast RGB Lerp (0x00RRGGBB, w in [0..256]) ----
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
        a3 -= a2                                // inv_w = 256 - w

        // R (bits 0..7 in RGBA8 byte order)
        t0 = a0
        t0 &= 0xFF
        t0 *= a3
        t1 = a1
        t1 &= 0xFF
        t1 *= a2
        t0 += t1
        t0 >>= 8
        a4 = t0

        // G (bits 8..15)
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

        // B (bits 16..23)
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

// ---- Helper: Smooth Trilinear Voxel RGB Albedo Sampler (Q16.16 grid coords -> 0x00BBGGRR) ----
align 4
_gsdf_sample_rgb:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[64]), align 16
            let rp @ abi.s0, base @ abi.s1, sv0 @ abi.s2, sv1 @ abi.s3
            rp = mem64[a0 + SdfGrid.rgb_p]

            movi @t0, GSDF_HALF
            a1 -= t0
            a2 -= t0
            a3 -= t0

            movi @t0, 4128767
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
            t0 >>= 8
            t0 &= 0xFF
            mem64[stack + frame.s + _GF3_FX] = t0
            t0 = a2
            t0 >>= 8
            t0 &= 0xFF
            mem64[stack + frame.s + _GF3_FY] = t0
            t0 = a3
            t0 >>= 8
            t0 &= 0xFF
            mem64[stack + frame.s + _GF3_FZ] = t0

            a1 >>= 16
            a2 >>= 16
            a3 >>= 16
            base = a3
            base <<= 12
            a2 <<= 6
            base |= a2
            base |= a1
            base <<= 2

            // 4 X-lerps
            a0 = mem32[rp + base]
            t0 = base
            t0 += 4
            a1 = mem32[rp + t0]
            a2 = mem64[stack + frame.s + _GF3_FX]
            invoke _gsdf_lerp_rgb
            mem64[stack + frame.s + _GF3_C00] = r0

            t0 = base
            t0 += 256
            a0 = mem32[rp + t0]
            t0 = base
            t0 += 260
            a1 = mem32[rp + t0]
            a2 = mem64[stack + frame.s + _GF3_FX]
            invoke _gsdf_lerp_rgb
            mem64[stack + frame.s + _GF3_C10] = r0

            t0 = base
            movi @t1, 16384
            t0 += t1
            a0 = mem32[rp + t0]
            t0 = base
            movi @t1, 16388
            t0 += t1
            a1 = mem32[rp + t0]
            a2 = mem64[stack + frame.s + _GF3_FX]
            invoke _gsdf_lerp_rgb
            mem64[stack + frame.s + _GF3_C01] = r0

            t0 = base
            movi @t1, 16640
            t0 += t1
            a0 = mem32[rp + t0]
            t0 = base
            movi @t1, 16644
            t0 += t1
            a1 = mem32[rp + t0]
            a2 = mem64[stack + frame.s + _GF3_FX]
            invoke _gsdf_lerp_rgb
            mem64[stack + frame.s + _GF3_C11] = r0

            // 2 Y-lerps + 1 Z-lerp
            a0 = mem64[stack + frame.s + _GF3_C00]
            a1 = mem64[stack + frame.s + _GF3_C10]
            a2 = mem64[stack + frame.s + _GF3_FY]
            invoke _gsdf_lerp_rgb
            sv0 = r0

            a0 = mem64[stack + frame.s + _GF3_C01]
            a1 = mem64[stack + frame.s + _GF3_C11]
            a2 = mem64[stack + frame.s + _GF3_FY]
            invoke _gsdf_lerp_rgb
            sv1 = r0

            a0 = sv0
            a1 = sv1
            a2 = mem64[stack + frame.s + _GF3_FZ]
            invoke _gsdf_lerp_rgb
        end
        ret
    end

// ---- Helper: Exact 7-Region Voronoi Closest-Point-on-Triangle Distance in Q8.8 -> Q16.16 ----
// _gsdf_pt_tri_dist_q16(arg0=*i64 p[3], arg1=*i64 a[3], arg2=*i64 b[3], arg3=*i64 c[3]) -> ret0=dist_q16
// Coordinates are in Q8.8 (256 = 1.0 voxel), so max squared length <= 3 * 16384^2 = 805M (fits in i32/i64 cleanly!).
align 4
_gsdf_pt_tri_dist_q16:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[208]), align 16
            let pp @ abi.s0, ap @ abi.s1, pbp @ abi.s2, cp @ abi.s3
            pp = a0
            ap = a1
            pbp = a2
            cp = a3
            t0 = 0
            mem64[stack + frame.s + _GF1_DONE] = t0

            // ab = B - A, ac = C - A, ap = P - A
            t0 = mem64[pbp + 0]
            t1 = mem64[ap + 0]
            t0 -= t1
            mem64[stack + frame.s + _GF1_ABX] = t0
            t0 = mem64[pbp + 8]
            t1 = mem64[ap + 8]
            t0 -= t1
            mem64[stack + frame.s + _GF1_ABY] = t0
            t0 = mem64[pbp + 16]
            t1 = mem64[ap + 16]
            t0 -= t1
            mem64[stack + frame.s + _GF1_ABZ] = t0

            t0 = mem64[cp + 0]
            t1 = mem64[ap + 0]
            t0 -= t1
            mem64[stack + frame.s + _GF1_ACX] = t0
            t0 = mem64[cp + 8]
            t1 = mem64[ap + 8]
            t0 -= t1
            mem64[stack + frame.s + _GF1_ACY] = t0
            t0 = mem64[cp + 16]
            t1 = mem64[ap + 16]
            t0 -= t1
            mem64[stack + frame.s + _GF1_ACZ] = t0

            t0 = mem64[pp + 0]
            t1 = mem64[ap + 0]
            t0 -= t1
            mem64[stack + frame.s + _GF1_APX] = t0
            t0 = mem64[pp + 8]
            t1 = mem64[ap + 8]
            t0 -= t1
            mem64[stack + frame.s + _GF1_APY] = t0
            t0 = mem64[pp + 16]
            t1 = mem64[ap + 16]
            t0 -= t1
            mem64[stack + frame.s + _GF1_APZ] = t0

            // d1 = dot(ab, ap), d2 = dot(ac, ap)
            a0 = mem64[stack + frame.s + _GF1_ABX]
            a1 = mem64[stack + frame.s + _GF1_APX]
            a0 *= a1
            t0 = mem64[stack + frame.s + _GF1_ABY]
            t1 = mem64[stack + frame.s + _GF1_APY]
            t0 *= t1
            a0 += t0
            t0 = mem64[stack + frame.s + _GF1_ABZ]
            t1 = mem64[stack + frame.s + _GF1_APZ]
            t0 *= t1
            a0 += t0
            a1 = 8
            invoke mops.sar_mask64
            mem64[stack + frame.s + _GF1_D1] = r0

            a0 = mem64[stack + frame.s + _GF1_ACX]
            a1 = mem64[stack + frame.s + _GF1_APX]
            a0 *= a1
            t0 = mem64[stack + frame.s + _GF1_ACY]
            t1 = mem64[stack + frame.s + _GF1_APY]
            t0 *= t1
            a0 += t0
            t0 = mem64[stack + frame.s + _GF1_ACZ]
            t1 = mem64[stack + frame.s + _GF1_APZ]
            t0 *= t1
            a0 += t0
            a1 = 8
            invoke mops.sar_mask64
            mem64[stack + frame.s + _GF1_D2] = r0

            // Region 1: Vertex A
            t0 = mem64[stack + frame.s + _GF1_D1]
            t1 = mem64[stack + frame.s + _GF1_D2]
            if t0 <=s 0 then
                if t1 <=s 0 then
                    t0 = mem64[ap + 0]
                    mem64[stack + frame.s + _GF1_QX] = t0
                    t0 = mem64[ap + 8]
                    mem64[stack + frame.s + _GF1_QY] = t0
                    t0 = mem64[ap + 16]
                    mem64[stack + frame.s + _GF1_QZ] = t0
                    t0 = 1
                    mem64[stack + frame.s + _GF1_DONE] = t0
                end
            end

            t0 = mem64[stack + frame.s + _GF1_DONE]
            if t0 == 0 then
                // pbp = P - B; d3 = dot(ab, pbp), d4 = dot(ac, pbp)
                t0 = mem64[pp + 0]
                t1 = mem64[pbp + 0]
                t0 -= t1
                mem64[stack + frame.s + _GF1_BPX] = t0
                t0 = mem64[pp + 8]
                t1 = mem64[pbp + 8]
                t0 -= t1
                mem64[stack + frame.s + _GF1_BPY] = t0
                t0 = mem64[pp + 16]
                t1 = mem64[pbp + 16]
                t0 -= t1
                mem64[stack + frame.s + _GF1_BPZ] = t0

                a0 = mem64[stack + frame.s + _GF1_ABX]
                a1 = mem64[stack + frame.s + _GF1_BPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_ABY]
                t1 = mem64[stack + frame.s + _GF1_BPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _GF1_ABZ]
                t1 = mem64[stack + frame.s + _GF1_BPZ]
                t0 *= t1
                a0 += t0
                a1 = 8
                invoke mops.sar_mask64
                mem64[stack + frame.s + _GF1_D3] = r0

                a0 = mem64[stack + frame.s + _GF1_ACX]
                a1 = mem64[stack + frame.s + _GF1_BPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_ACY]
                t1 = mem64[stack + frame.s + _GF1_BPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _GF1_ACZ]
                t1 = mem64[stack + frame.s + _GF1_BPZ]
                t0 *= t1
                a0 += t0
                a1 = 8
                invoke mops.sar_mask64
                mem64[stack + frame.s + _GF1_D4] = r0

                // Region 2: Vertex B
                t0 = mem64[stack + frame.s + _GF1_D3]
                t1 = mem64[stack + frame.s + _GF1_D4]
                if t0 >=s 0 then
                    if t1 <=s t0 then
                        t0 = mem64[pbp + 0]
                        mem64[stack + frame.s + _GF1_QX] = t0
                        t0 = mem64[pbp + 8]
                        mem64[stack + frame.s + _GF1_QY] = t0
                        t0 = mem64[pbp + 16]
                        mem64[stack + frame.s + _GF1_QZ] = t0
                        t0 = 1
                        mem64[stack + frame.s + _GF1_DONE] = t0
                    end
                end
            end

            t0 = mem64[stack + frame.s + _GF1_DONE]
            if t0 == 0 then
                // Region 3: Edge AB (vc = d1*d4 - d3*d2 <= 0 && d1 >= 0 && d3 <= 0)
                a0 = mem64[stack + frame.s + _GF1_D1]
                a1 = mem64[stack + frame.s + _GF1_D4]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_D3]
                t1 = mem64[stack + frame.s + _GF1_D2]
                t0 *= t1
                a0 -= t0                                // vc
                if a0 <=s 0 then
                    t0 = mem64[stack + frame.s + _GF1_D1]
                    t1 = mem64[stack + frame.s + _GF1_D3]
                    if t0 >=s 0 then
                        if t1 <=s 0 then
                            a1 = t0
                            a1 -= t1                    // denom = d1 - d3 > 0
                            if a1 >s 0 then
                                a0 = t0
                                a0 <<= 12               // v_q12 = (d1 << 12) / (d1 - d3)
                                invoke mops.div_s64_checked
                                a2 = r0
                                a0 = mem64[stack + frame.s + _GF1_ABX]
                                a0 *= a2
                                a1 = 12
                                invoke mops.sar_mask64
                                t0 = mem64[ap + 0]
                                t0 += r0
                                mem64[stack + frame.s + _GF1_QX] = t0
                                a0 = mem64[stack + frame.s + _GF1_ABY]
                                a0 *= a2
                                a1 = 12
                                invoke mops.sar_mask64
                                t0 = mem64[ap + 8]
                                t0 += r0
                                mem64[stack + frame.s + _GF1_QY] = t0
                                a0 = mem64[stack + frame.s + _GF1_ABZ]
                                a0 *= a2
                                a1 = 12
                                invoke mops.sar_mask64
                                t0 = mem64[ap + 16]
                                t0 += r0
                                mem64[stack + frame.s + _GF1_QZ] = t0
                                t0 = 1
                                mem64[stack + frame.s + _GF1_DONE] = t0
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.s + _GF1_DONE]
            if t0 == 0 then
                // cp = P - C; d5 = dot(ab, cp), d6 = dot(ac, cp)
                t0 = mem64[pp + 0]
                t1 = mem64[cp + 0]
                t0 -= t1
                mem64[stack + frame.s + _GF1_CPX] = t0
                t0 = mem64[pp + 8]
                t1 = mem64[cp + 8]
                t0 -= t1
                mem64[stack + frame.s + _GF1_CPY] = t0
                t0 = mem64[pp + 16]
                t1 = mem64[cp + 16]
                t0 -= t1
                mem64[stack + frame.s + _GF1_CPZ] = t0

                a0 = mem64[stack + frame.s + _GF1_ABX]
                a1 = mem64[stack + frame.s + _GF1_CPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_ABY]
                t1 = mem64[stack + frame.s + _GF1_CPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _GF1_ABZ]
                t1 = mem64[stack + frame.s + _GF1_CPZ]
                t0 *= t1
                a0 += t0
                a1 = 8
                invoke mops.sar_mask64
                mem64[stack + frame.s + _GF1_D5] = r0

                a0 = mem64[stack + frame.s + _GF1_ACX]
                a1 = mem64[stack + frame.s + _GF1_CPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_ACY]
                t1 = mem64[stack + frame.s + _GF1_CPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _GF1_ACZ]
                t1 = mem64[stack + frame.s + _GF1_CPZ]
                t0 *= t1
                a0 += t0
                a1 = 8
                invoke mops.sar_mask64
                mem64[stack + frame.s + _GF1_D6] = r0

                // Region 4: Vertex C
                t0 = mem64[stack + frame.s + _GF1_D6]
                t1 = mem64[stack + frame.s + _GF1_D5]
                if t0 >=s 0 then
                    if t1 <=s t0 then
                        t0 = mem64[cp + 0]
                        mem64[stack + frame.s + _GF1_QX] = t0
                        t0 = mem64[cp + 8]
                        mem64[stack + frame.s + _GF1_QY] = t0
                        t0 = mem64[cp + 16]
                        mem64[stack + frame.s + _GF1_QZ] = t0
                        t0 = 1
                        mem64[stack + frame.s + _GF1_DONE] = t0
                    end
                end
            end

            t0 = mem64[stack + frame.s + _GF1_DONE]
            if t0 == 0 then
                // Region 5: Edge AC (vb = d5*d2 - d1*d6 <= 0 && d2 >= 0 && d6 <= 0)
                a0 = mem64[stack + frame.s + _GF1_D5]
                a1 = mem64[stack + frame.s + _GF1_D2]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_D1]
                t1 = mem64[stack + frame.s + _GF1_D6]
                t0 *= t1
                a0 -= t0                                // vb
                if a0 <=s 0 then
                    t0 = mem64[stack + frame.s + _GF1_D2]
                    t1 = mem64[stack + frame.s + _GF1_D6]
                    if t0 >=s 0 then
                        if t1 <=s 0 then
                            a1 = t0
                            a1 -= t1
                            if a1 >s 0 then
                                a0 = t0
                                a0 <<= 12
                                invoke mops.div_s64_checked
                                a2 = r0
                                a0 = mem64[stack + frame.s + _GF1_ACX]
                                a0 *= a2
                                a1 = 12
                                invoke mops.sar_mask64
                                t0 = mem64[ap + 0]
                                t0 += r0
                                mem64[stack + frame.s + _GF1_QX] = t0
                                a0 = mem64[stack + frame.s + _GF1_ACY]
                                a0 *= a2
                                a1 = 12
                                invoke mops.sar_mask64
                                t0 = mem64[ap + 8]
                                t0 += r0
                                mem64[stack + frame.s + _GF1_QY] = t0
                                a0 = mem64[stack + frame.s + _GF1_ACZ]
                                a0 *= a2
                                a1 = 12
                                invoke mops.sar_mask64
                                t0 = mem64[ap + 16]
                                t0 += r0
                                mem64[stack + frame.s + _GF1_QZ] = t0
                                t0 = 1
                                mem64[stack + frame.s + _GF1_DONE] = t0
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.s + _GF1_DONE]
            if t0 == 0 then
                // Region 6: Edge BC (va = d3*d6 - d5*d4 <= 0 && (d4-d3) >= 0 && (d5-d6) >= 0)
                a0 = mem64[stack + frame.s + _GF1_D3]
                a1 = mem64[stack + frame.s + _GF1_D6]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_D5]
                t1 = mem64[stack + frame.s + _GF1_D4]
                t0 *= t1
                a0 -= t0                                // va
                if a0 <=s 0 then
                    t0 = mem64[stack + frame.s + _GF1_D4]
                    t1 = mem64[stack + frame.s + _GF1_D3]
                    t0 -= t1                            // d4 - d3
                    a2 = mem64[stack + frame.s + _GF1_D5]
                    a3 = mem64[stack + frame.s + _GF1_D6]
                    a2 -= a3                            // d5 - d6
                    if t0 >=s 0 then
                        if a2 >=s 0 then
                            a1 = t0
                            a1 += a2
                            if a1 >s 0 then
                                a0 = t0
                                a0 <<= 12
                                invoke mops.div_s64_checked
                                a2 = r0                 // w_q12 along B->C
                                a0 = mem64[cp + 0]
                                t0 = mem64[pbp + 0]
                                a0 -= t0
                                a0 *= a2
                                a1 = 12
                                invoke mops.sar_mask64
                                t0 = mem64[pbp + 0]
                                t0 += r0
                                mem64[stack + frame.s + _GF1_QX] = t0
                                a0 = mem64[cp + 8]
                                t0 = mem64[pbp + 8]
                                a0 -= t0
                                a0 *= a2
                                a1 = 12
                                invoke mops.sar_mask64
                                t0 = mem64[pbp + 8]
                                t0 += r0
                                mem64[stack + frame.s + _GF1_QY] = t0
                                a0 = mem64[cp + 16]
                                t0 = mem64[pbp + 16]
                                a0 -= t0
                                a0 *= a2
                                a1 = 12
                                invoke mops.sar_mask64
                                t0 = mem64[pbp + 16]
                                t0 += r0
                                mem64[stack + frame.s + _GF1_QZ] = t0
                                t0 = 1
                                mem64[stack + frame.s + _GF1_DONE] = t0
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.s + _GF1_DONE]
            if t0 == 0 then
                // Region 7: Interior of triangle (va, vb, vc > 0)
                // va = d3*d6 - d5*d4, vb = d5*d2 - d1*d6, vc = d1*d4 - d3*d2
                a0 = mem64[stack + frame.s + _GF1_D3]
                a1 = mem64[stack + frame.s + _GF1_D6]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_D5]
                t1 = mem64[stack + frame.s + _GF1_D4]
                t0 *= t1
                a0 -= t0                                // va -> keep in a2
                a2 = a0

                a0 = mem64[stack + frame.s + _GF1_D5]
                a1 = mem64[stack + frame.s + _GF1_D2]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_D1]
                t1 = mem64[stack + frame.s + _GF1_D6]
                t0 *= t1
                a0 -= t0                                // vb -> keep in a3
                a3 = a0

                a0 = mem64[stack + frame.s + _GF1_D1]
                a1 = mem64[stack + frame.s + _GF1_D4]
                a0 *= a1
                t0 = mem64[stack + frame.s + _GF1_D3]
                t1 = mem64[stack + frame.s + _GF1_D2]
                t0 *= t1
                a0 -= t0                                // vc

                a1 = a2
                a1 += a3
                a1 += a0                                // denom = va + vb + vc
                if a1 >s 0 then
                    // v_q12 = (vb << 12) / denom, w_q12 = (vc << 12) / denom
                    // Reuse bpx/bpy as v_q12/w_q12 temp storage
                    mem64[stack + frame.s + _GF1_CPX] = a0       // save vc
                    mem64[stack + frame.s + _GF1_CPY] = a1       // save denom
                    a0 = a3
                    a0 <<= 12
                    invoke mops.div_s64_checked
                    mem64[stack + frame.s + _GF1_BPX] = r0       // v_q12
                    a0 = mem64[stack + frame.s + _GF1_CPX]
                    a0 <<= 12
                    a1 = mem64[stack + frame.s + _GF1_CPY]
                    invoke mops.div_s64_checked
                    mem64[stack + frame.s + _GF1_BPY] = r0       // w_q12

                    a2 = mem64[stack + frame.s + _GF1_BPX]
                    a3 = mem64[stack + frame.s + _GF1_BPY]
                    // Q = A + (ab * v_q12 + ac * w_q12) >> 12
                    a0 = mem64[stack + frame.s + _GF1_ABX]
                    a0 *= a2
                    t0 = mem64[stack + frame.s + _GF1_ACX]
                    t0 *= a3
                    a0 += t0
                    a1 = 12
                    invoke mops.sar_mask64
                    t0 = mem64[ap + 0]
                    t0 += r0
                    mem64[stack + frame.s + _GF1_QX] = t0

                    a2 = mem64[stack + frame.s + _GF1_BPX]
                    a3 = mem64[stack + frame.s + _GF1_BPY]
                    a0 = mem64[stack + frame.s + _GF1_ABY]
                    a0 *= a2
                    t0 = mem64[stack + frame.s + _GF1_ACY]
                    t0 *= a3
                    a0 += t0
                    a1 = 12
                    invoke mops.sar_mask64
                    t0 = mem64[ap + 8]
                    t0 += r0
                    mem64[stack + frame.s + _GF1_QY] = t0

                    a2 = mem64[stack + frame.s + _GF1_BPX]
                    a3 = mem64[stack + frame.s + _GF1_BPY]
                    a0 = mem64[stack + frame.s + _GF1_ABZ]
                    a0 *= a2
                    t0 = mem64[stack + frame.s + _GF1_ACZ]
                    t0 *= a3
                    a0 += t0
                    a1 = 12
                    invoke mops.sar_mask64
                    t0 = mem64[ap + 16]
                    t0 += r0
                    mem64[stack + frame.s + _GF1_QZ] = t0
                else
                    // Degenerate zero-area triangle -> vertex A
                    t0 = mem64[ap + 0]
                    mem64[stack + frame.s + _GF1_QX] = t0
                    t0 = mem64[ap + 8]
                    mem64[stack + frame.s + _GF1_QY] = t0
                    t0 = mem64[ap + 16]
                    mem64[stack + frame.s + _GF1_QZ] = t0
                end
            end

            // Return exact dist_q16 = sqrt((P - Q)^2 in Q8.8) * 256.0
            t0 = mem64[pp + 0]
            t1 = mem64[stack + frame.s + _GF1_QX]
            t0 -= t1
            t0 *= t0
            a0 = t0
            t0 = mem64[pp + 8]
            t1 = mem64[stack + frame.s + _GF1_QY]
            t0 -= t1
            t0 *= t0
            a0 += t0
            t0 = mem64[pp + 16]
            t1 = mem64[stack + frame.s + _GF1_QZ]
            t0 -= t1
            t0 *= t0
            a0 += t0
            invoke fm.i64_to_f64
            a0 = r0
            invoke fm.f64_sqrt
            a0 = r0
            movi @a1, 0x4070000000000000                // * 256.0 (Q8.8 -> Q16.16)
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
        end
        ret
    end

// ---- Main Converter: Triangle Soup -> MagicaCSG 64^3 SDF + Blended Color Volume ----
// sdf_grid_build_from_meshes(arg0=*SdfGrid, arg1=**EditMesh arr, arg2=mcnt, arg3=*MeshInvariants scene_inv) -> ret0=REGI_OK
align 4
sdf_grid_build_from_meshes:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(s: u8[368]), align 16
            let g @ abi.s0, arr @ abi.s1, inv @ abi.s2, dist_p @ abi.s3, rgb_p @ abi.s4
            g = a0
            arr = a1
            mem64[stack + frame.s + _GF2_MCNT] = a2
            inv = a3
            dist_p = mem64[g + SdfGrid.dist_p]
            rgb_p = mem64[g + SdfGrid.rgb_p]

            if dist_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                // 1. Fit cubic 64^3 world bounds around scene_inv with 16% margin
                a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_sub
                mem64[stack + frame.s + _GF2_SPAN] = r0

                a0 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_sub
                a0 = r0
                a1 = mem64[stack + frame.s + _GF2_SPAN]
                invoke fm.f64_max
                mem64[stack + frame.s + _GF2_SPAN] = r0

                a0 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_sub
                a0 = r0
                a1 = mem64[stack + frame.s + _GF2_SPAN]
                invoke fm.f64_max
                a0 = r0
                movi @a1, 0x3F1A36E2EB1C432D            // min span 1e-4
                invoke fm.f64_max
                a0 = r0
                movi @a1, 0x3FF2E147AE147AE1            // * 1.18 margin
                invoke fm.f64_mul
                mem64[stack + frame.s + _GF2_SPAN] = r0

                // cell = span / 64.0, inv_cell = 64.0 / span
                a0 = r0
                movi @a1, 0x4050000000000000            // 64.0
                invoke fm.f64_div
                mem64[g + SdfGrid.cell] = r0
                movi @a0, 0x4050000000000000            // 64.0
                a1 = mem64[stack + frame.s + _GF2_SPAN]
                invoke fm.f64_div
                mem64[g + SdfGrid.inv_cell] = r0

                // half_span = span * 0.5; origin = center - half_span
                a0 = mem64[stack + frame.s + _GF2_SPAN]
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                mem64[stack + frame.s + _GF2_SPAN] = r0          // reuse as half_span

                a0 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_add
                a0 = r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.s + _GF2_SPAN]
                invoke fm.f64_sub
                mem64[g + SdfGrid.ox] = r0

                a0 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_add
                a0 = r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.s + _GF2_SPAN]
                invoke fm.f64_sub
                mem64[g + SdfGrid.oy] = r0

                a0 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_add
                a0 = r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.s + _GF2_SPAN]
                invoke fm.f64_sub
                mem64[g + SdfGrid.oz] = r0

                // 2. Clear dist[] = GSDF_FAR + GSDF_BIAS (biased +1048576 so Fast Sweeping stays strictly positive!), rgb[] = warm clay default
                t0 = 0
                movi @t1, GSDF_N3
                movi @a0, 5242880                       // GSDF_FAR (4194304) + BIAS (1048576)
                movi @a1, 0x00C8C0B8
                while t0 <u t1 do
                    a2 = t0
                    a2 <<= 2
                    mem32[dist_p + a2] = a0:32
                    mem32[rgb_p + a2] = a1:32
                    t0 += 1
                end

                // Precompute smin reciprocals & narrow-band padding
                t0 = mem32[g + SdfGrid.smooth_k]
                mem64[stack + frame.s + _GF2_K_SM] = t0
                if t0 >s 0 then
                    // inv_4k = floor(2^32 / (4 * k))
                    a0 = t0
                    a0 <<= 2
                    invoke fm.i64_to_f64
                    a1 = r0
                    movi @a0, 0x41F0000000000000        // 2^32
                    invoke fm.f64_div
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.s + _GF2_INV_4K] = r0

                    // inv_k128 = floor(128 * 65536 / k)
                    a0 = mem64[stack + frame.s + _GF2_K_SM]
                    invoke fm.i64_to_f64
                    a1 = r0
                    movi @a0, 0x4160000000000000        // 8388608.0 = 128 * 65536
                    invoke fm.f64_div
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.s + _GF2_INV_K128] = r0

                    t0 = mem64[stack + frame.s + _GF2_K_SM]
                    t0 >>= 16
                    t0 += 2
                    if t0 >s 4 then
                        t0 = 4                          // cap narrow band at +-4 voxels for real-time speed!
                    end
                    mem64[stack + frame.s + _GF2_PAD] = t0
                else
                    t0 = 0
                    mem64[stack + frame.s + _GF2_INV_4K] = t0
                    mem64[stack + frame.s + _GF2_INV_K128] = t0
                    t0 = 2
                    mem64[stack + frame.s + _GF2_PAD] = t0
                end

                // Track active tight grid AABB
                t0 = 63
                mem64[stack + frame.s + _GF2_GMIN_X] = t0
                mem64[stack + frame.s + _GF2_GMIN_Y] = t0
                mem64[stack + frame.s + _GF2_GMIN_Z] = t0
                t0 = 0
                mem64[stack + frame.s + _GF2_GMAX_X] = t0
                mem64[stack + frame.s + _GF2_GMAX_Y] = t0
                mem64[stack + frame.s + _GF2_GMAX_Z] = t0

                // 3. Per-Mesh Exact Voronoi Hard-Min -> Cross-Mesh MagicaCSG Polynomial smin + RGB Blend!
                //    (Eliminates all internal triangle-edge seam ripples while keeping lush MagicaCSG fillets between parts!)
                t0 = 0
                mem64[stack + frame.s + _GF2_MI] = t0
                t1 = mem64[stack + frame.s + _GF2_MCNT]
                while t0 <u t1 do
                    a0 = t0
                    a0 <<= 3
                    a0 = mem64[arr + a0]
                    mem64[stack + frame.s + _GF2_MP] = a0

                    // Clear per-mesh scratch mdist_p to GSDF_FAR + BIAS (5242880)
                    a1 = mem64[g + SdfGrid.mdist_p]
                    t0 = 0
                    movi @t1, GSDF_N3
                    movi @a2, 5242880
                    while t0 <u t1 do
                        a3 = t0
                        a3 <<= 2
                        mem32[a1 + a3] = a2:32
                        t0 += 1
                    end

                    a0 = mem64[stack + frame.s + _GF2_MP]
                    t0 = 0
                    mem64[stack + frame.s + _GF2_EX_P] = t0
                    t0 = mem32[a0 + abi0.EditMesh.flags]
                    t0 &= abi0.MESH_FLAG_HAS_EXTRA
                    if t0 ~= 0 then
                        t0 = mem64[a0 + abi0.EditMesh.name_off]
                        mem64[stack + frame.s + _GF2_EX_P] = t0
                    end

                    t0 = mem32[a0 + abi0.EditMesh.tri_count]
                    mem64[stack + frame.s + _GF2_TCNT] = t0
                    t0 = 0
                    mem64[stack + frame.s + _GF2_TI] = t0
                    t1 = mem64[stack + frame.s + _GF2_TCNT]
                    while t0 <u t1 do
                        a0 = mem64[stack + frame.s + _GF2_MP]
                        a1 = t0
                        a1 <<= 2

                        // Load sv0, sv1, v2 indices -> store in cx, cy, cz temporarily
                        a2 = mem64[a0 + abi0.EditMesh.tris_i0]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + _GF2_CX] = a3
                        a2 = mem64[a0 + abi0.EditMesh.tris_i1]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + _GF2_CY] = a3
                        a2 = mem64[a0 + abi0.EditMesh.tris_i2]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + _GF2_CZ] = a3

                        // Sample triangle albedo RGB (UV centroid from active material slot, or EditMesh.mat_rgba!)
                        a3 = mem32[a0 + abi0.EditMesh.mat_rgba]
                        a3 &= 0x00FFFFFF
                        mem64[stack + frame.s + _GF2_TRI_RGB] = a3

                        t0 = mem64[stack + frame.s + _GF2_EX_P]
                        if t0 ~= 0 then
                            // Select texture slot from tri_tags[ti] (0..3, fallback slot 0)
                            a1 = 0
                            a2 = mem64[a0 + abi0.EditMesh.tri_tags]
                            if a2 ~= 0 then
                                t1 = mem64[stack + frame.s + _GF2_TI]
                                t1 <<= 1
                                a1 = mem16[a2 + t1]
                                if a1 >u 3 then
                                    a1 = 0
                                end
                            end
                            a3 = 0
                            a2 = 0                      // tex_w
                            t1 = 0                      // tex_h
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
                                        // Sample texture at triangle centroid UV = (u0+u1+u2)/3, (sv0+sv1+v2)/3
                                        mem64[stack + frame.s + _GF2_IDX] = a3           // save tex_rgba
                                        mem64[stack + frame.s + _GF2_D_OLD] = a2         // save tex_w
                                        mem64[stack + frame.s + _GF2_D_NEW] = t1         // save tex_h

                                        a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                        a0 = mem64[stack + frame.s + _GF2_CX]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PA
                                        mem64[a1 + 0] = r0
                                        t0 = mem64[stack + frame.s + _GF2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                        a0 = mem64[stack + frame.s + _GF2_CY]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 = r0
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PA
                                        a1 = mem64[a1 + 0]
                                        invoke fm.f64_add
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PA
                                        mem64[a1 + 0] = r0
                                        t0 = mem64[stack + frame.s + _GF2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                        a0 = mem64[stack + frame.s + _GF2_CZ]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 = r0
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PA
                                        a1 = mem64[a1 + 0]
                                        invoke fm.f64_add
                                        a0 = r0
                                        movi @a1, 0x3FD5555555555555
                                        invoke fm.f64_mul    // * 1/3
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PA
                                        mem64[a1 + 0] = r0
                                        a0 = mem64[stack + frame.s + _GF2_D_OLD]
                                        invoke fm.i64_to_f64
                                        a0 = r0
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PA
                                        a1 = mem64[a1 + 0]
                                        invoke fm.f64_mul
                                        a0 = r0
                                        invoke fm.f64_to_i64_trunc
                                        a1 = mem64[stack + frame.s + _GF2_D_OLD]
                                        a1 -= 1
                                        r0 &= a1
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PA
                                        mem64[a1 + 0] = r0    // tx

                                        t0 = mem64[stack + frame.s + _GF2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                        a0 = mem64[stack + frame.s + _GF2_CX]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PB
                                        mem64[a1 + 0] = r0
                                        t0 = mem64[stack + frame.s + _GF2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                        a0 = mem64[stack + frame.s + _GF2_CY]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 = r0
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PB
                                        a1 = mem64[a1 + 0]
                                        invoke fm.f64_add
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PB
                                        mem64[a1 + 0] = r0
                                        t0 = mem64[stack + frame.s + _GF2_EX_P]
                                        a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                        a0 = mem64[stack + frame.s + _GF2_CZ]
                                        a0 <<= 2
                                        a0 = mem32[a2 + a0]
                                        invoke fm.f32_to_f64_bits
                                        a0 = r0
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PB
                                        a1 = mem64[a1 + 0]
                                        invoke fm.f64_add
                                        a0 = r0
                                        movi @a1, 0x3FD5555555555555
                                        invoke fm.f64_mul
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PB
                                        mem64[a1 + 0] = r0
                                        a0 = mem64[stack + frame.s + _GF2_D_NEW]
                                        invoke fm.i64_to_f64
                                        a0 = r0
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PB
                                        a1 = mem64[a1 + 0]
                                        invoke fm.f64_mul
                                        a0 = r0
                                        invoke fm.f64_to_i64_trunc
                                        a1 = mem64[stack + frame.s + _GF2_D_NEW]
                                        a1 -= 1
                                        r0 &= a1    // ty

                                        a2 = mem64[stack + frame.s + _GF2_D_OLD]
                                        r0 *= a2
                                        addr_stack @a1, frame.s
                                        a1 += _GF2_PA
                                        a1 = mem64[a1 + 0]
                                        r0 += a1
                                        r0 <<= 2
                                        a3 = mem64[stack + frame.s + _GF2_IDX]
                                        a0 = mem32[a3 + r0]
                                        a0 &= 0x00FFFFFF
                                        mem64[stack + frame.s + _GF2_TRI_RGB] = a0
                                    end
                                end
                            end
                        end

                        // Convert sv0, sv1, v2 to grid Q8.8 (256 = 1.0 voxel): g_q8 = (v - origin) * inv_cell * 256.0
                        // Vertex A (cx)
                        a2 = mem64[stack + frame.s + _GF2_MP]
                        a3 = mem64[stack + frame.s + _GF2_CX]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.ox]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        addr_stack @t0, frame.s
                        t0 += _GF2_PA
                        mem64[t0 + 0] = r0

                        a2 = mem64[stack + frame.s + _GF2_MP]
                        a3 = mem64[stack + frame.s + _GF2_CX]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oy]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        addr_stack @t0, frame.s
                        t0 += _GF2_PA
                        mem64[t0 + 8] = r0

                        a2 = mem64[stack + frame.s + _GF2_MP]
                        a3 = mem64[stack + frame.s + _GF2_CX]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oz]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        addr_stack @t0, frame.s
                        t0 += _GF2_PA
                        mem64[t0 + 16] = r0

                        // Vertex B (cy)
                        a2 = mem64[stack + frame.s + _GF2_MP]
                        a3 = mem64[stack + frame.s + _GF2_CY]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.ox]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        addr_stack @t0, frame.s
                        t0 += _GF2_PB
                        mem64[t0 + 0] = r0

                        a2 = mem64[stack + frame.s + _GF2_MP]
                        a3 = mem64[stack + frame.s + _GF2_CY]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oy]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        addr_stack @t0, frame.s
                        t0 += _GF2_PB
                        mem64[t0 + 8] = r0

                        a2 = mem64[stack + frame.s + _GF2_MP]
                        a3 = mem64[stack + frame.s + _GF2_CY]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oz]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        addr_stack @t0, frame.s
                        t0 += _GF2_PB
                        mem64[t0 + 16] = r0

                        // Vertex C (cz)
                        a2 = mem64[stack + frame.s + _GF2_MP]
                        a3 = mem64[stack + frame.s + _GF2_CZ]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.ox]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        addr_stack @t0, frame.s
                        t0 += _GF2_PC
                        mem64[t0 + 0] = r0

                        a2 = mem64[stack + frame.s + _GF2_MP]
                        a3 = mem64[stack + frame.s + _GF2_CZ]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oy]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        addr_stack @t0, frame.s
                        t0 += _GF2_PC
                        mem64[t0 + 8] = r0

                        a2 = mem64[stack + frame.s + _GF2_MP]
                        a3 = mem64[stack + frame.s + _GF2_CZ]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + SdfGrid.oz]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[g + SdfGrid.inv_cell]
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        addr_stack @t0, frame.s
                        t0 += _GF2_PC
                        mem64[t0 + 16] = r0

                        // Compute padded voxel AABB [ix0..ix1] x [iy0..iy1] x [iz0..iz1] clamped to [1..62]
                        addr_stack @a0, frame.s
                        a0 += _GF2_PA
                        addr_stack @a1, frame.s
                        a1 += _GF2_PB
                        addr_stack @a2, frame.s
                        a2 += _GF2_PC
                        // X
                        t0 = mem64[a0 + 0]
                        t1 = mem64[a1 + 0]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        t1 = mem64[a2 + 0]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        a3 = t0
                        a0 = a3
                        a1 = 8
                        invoke mops.sar_mask64
                        t0 = r0
                        t1 = mem64[stack + frame.s + _GF2_PAD]
                        t0 -= t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 62 then
                            t0 = 62
                        end
                        mem64[stack + frame.s + _GF2_IX0] = t0
                        t1 = mem64[stack + frame.s + _GF2_GMIN_X]
                        if t0 <s t1 then
                            mem64[stack + frame.s + _GF2_GMIN_X] = t0
                        end

                        addr_stack @a0, frame.s
                        a0 += _GF2_PA
                        addr_stack @a1, frame.s
                        a1 += _GF2_PB
                        addr_stack @a2, frame.s
                        a2 += _GF2_PC
                        t0 = mem64[a0 + 0]
                        t1 = mem64[a1 + 0]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        t1 = mem64[a2 + 0]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        a0 = t0
                        a1 = 8
                        invoke mops.sar_mask64
                        t0 = r0
                        t1 = mem64[stack + frame.s + _GF2_PAD]
                        t0 += t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 62 then
                            t0 = 62
                        end
                        mem64[stack + frame.s + _GF2_IX1] = t0
                        t1 = mem64[stack + frame.s + _GF2_GMAX_X]
                        if t0 >s t1 then
                            mem64[stack + frame.s + _GF2_GMAX_X] = t0
                        end

                        // Y
                        addr_stack @a0, frame.s
                        a0 += _GF2_PA
                        addr_stack @a1, frame.s
                        a1 += _GF2_PB
                        addr_stack @a2, frame.s
                        a2 += _GF2_PC
                        t0 = mem64[a0 + 8]
                        t1 = mem64[a1 + 8]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        t1 = mem64[a2 + 8]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        a0 = t0
                        a1 = 8
                        invoke mops.sar_mask64
                        t0 = r0
                        t1 = mem64[stack + frame.s + _GF2_PAD]
                        t0 -= t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 62 then
                            t0 = 62
                        end
                        mem64[stack + frame.s + _GF2_IY0] = t0
                        t1 = mem64[stack + frame.s + _GF2_GMIN_Y]
                        if t0 <s t1 then
                            mem64[stack + frame.s + _GF2_GMIN_Y] = t0
                        end

                        addr_stack @a0, frame.s
                        a0 += _GF2_PA
                        addr_stack @a1, frame.s
                        a1 += _GF2_PB
                        addr_stack @a2, frame.s
                        a2 += _GF2_PC
                        t0 = mem64[a0 + 8]
                        t1 = mem64[a1 + 8]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        t1 = mem64[a2 + 8]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        a0 = t0
                        a1 = 8
                        invoke mops.sar_mask64
                        t0 = r0
                        t1 = mem64[stack + frame.s + _GF2_PAD]
                        t0 += t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 62 then
                            t0 = 62
                        end
                        mem64[stack + frame.s + _GF2_IY1] = t0
                        t1 = mem64[stack + frame.s + _GF2_GMAX_Y]
                        if t0 >s t1 then
                            mem64[stack + frame.s + _GF2_GMAX_Y] = t0
                        end

                        // Z
                        addr_stack @a0, frame.s
                        a0 += _GF2_PA
                        addr_stack @a1, frame.s
                        a1 += _GF2_PB
                        addr_stack @a2, frame.s
                        a2 += _GF2_PC
                        t0 = mem64[a0 + 16]
                        t1 = mem64[a1 + 16]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        t1 = mem64[a2 + 16]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        a0 = t0
                        a1 = 8
                        invoke mops.sar_mask64
                        t0 = r0
                        t1 = mem64[stack + frame.s + _GF2_PAD]
                        t0 -= t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 62 then
                            t0 = 62
                        end
                        mem64[stack + frame.s + _GF2_IZ0] = t0
                        t1 = mem64[stack + frame.s + _GF2_GMIN_Z]
                        if t0 <s t1 then
                            mem64[stack + frame.s + _GF2_GMIN_Z] = t0
                        end

                        addr_stack @a0, frame.s
                        a0 += _GF2_PA
                        addr_stack @a1, frame.s
                        a1 += _GF2_PB
                        addr_stack @a2, frame.s
                        a2 += _GF2_PC
                        t0 = mem64[a0 + 16]
                        t1 = mem64[a1 + 16]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        t1 = mem64[a2 + 16]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        a0 = t0
                        a1 = 8
                        invoke mops.sar_mask64
                        t0 = r0
                        t1 = mem64[stack + frame.s + _GF2_PAD]
                        t0 += t1
                        if t0 <s 1 then
                            t0 = 1
                        end
                        if t0 >s 62 then
                            t0 = 62
                        end
                        mem64[stack + frame.s + _GF2_IZ1] = t0
                        t1 = mem64[stack + frame.s + _GF2_GMAX_Z]
                        if t0 >s t1 then
                            mem64[stack + frame.s + _GF2_GMAX_Z] = t0
                        end

                        // Rasterize triangle into narrow-band voxels with exact Voronoi + MagicaCSG smin!
                        t0 = mem64[stack + frame.s + _GF2_IZ0]
                        mem64[stack + frame.s + _GF2_IZ] = t0
                        t1 = mem64[stack + frame.s + _GF2_IZ1]
                        while t0 <=s t1 do
                            a0 = t0
                            a0 <<= 8
                            a0 += 128
                            addr_stack @a1, frame.s
                            a1 += _GF2_PV
                            mem64[a1 + 16] = a0

                            t0 = mem64[stack + frame.s + _GF2_IY0]
                            mem64[stack + frame.s + _GF2_IY] = t0
                            t1 = mem64[stack + frame.s + _GF2_IY1]
                            while t0 <=s t1 do
                                a0 = t0
                                a0 <<= 8
                                a0 += 128
                                addr_stack @a1, frame.s
                                a1 += _GF2_PV
                                mem64[a1 + 8] = a0

                                t0 = mem64[stack + frame.s + _GF2_IX0]
                                mem64[stack + frame.s + _GF2_IX] = t0
                                t1 = mem64[stack + frame.s + _GF2_IX1]
                                while t0 <=s t1 do
                                    a0 = t0
                                    a0 <<= 8
                                    a0 += 128
                                    addr_stack @a1, frame.s
                                    a1 += _GF2_PV
                                    mem64[a1 + 0] = a0

                                    // Compute exact Euclidean distance (Q16.16) + BIAS (1048576) so all stored values > 0!
                                    addr_stack @a0, frame.s
                                    a0 += _GF2_PV
                                    addr_stack @a1, frame.s
                                    a1 += _GF2_PA
                                    addr_stack @a2, frame.s
                                    a2 += _GF2_PB
                                    addr_stack @a3, frame.s
                                    a3 += _GF2_PC
                                    invoke _gsdf_pt_tri_dist_q16
                                    movi @t0, 1048576
                                    r0 += t0
                                    mem64[stack + frame.s + _GF2_D_NEW] = r0

                                    // Linear voxel offset = ((iz << 12) | (iy << 6) | ix) << 2
                                    a0 = mem64[stack + frame.s + _GF2_IZ]
                                    a0 <<= 12
                                    a1 = mem64[stack + frame.s + _GF2_IY]
                                    a1 <<= 6
                                    a0 |= a1
                                    a1 = mem64[stack + frame.s + _GF2_IX]
                                    a0 |= a1
                                    a0 <<= 2
                                    mem64[stack + frame.s + _GF2_IDX] = a0

                                    // Exact hard-min within this mesh into (mdist_p, mrgb_p) -> glass-smooth faces & cylinders!
                                    a1 = mem64[g + SdfGrid.mdist_p]
                                    r0 = mem32[a1 + a0]
                                    a3 = mem64[stack + frame.s + _GF2_D_NEW]
                                    if a3 <s r0 then
                                        mem32[a1 + a0] = a3:32
                                        a2 = mem64[g + SdfGrid.mrgb_p]
                                        t0 = mem64[stack + frame.s + _GF2_TRI_RGB]
                                        mem32[a2 + a0] = t0:32
                                    end

                                    t0 = mem64[stack + frame.s + _GF2_IX]
                                    t0 += 1
                                    mem64[stack + frame.s + _GF2_IX] = t0
                                    t1 = mem64[stack + frame.s + _GF2_IX1]
                                end
                                t0 = mem64[stack + frame.s + _GF2_IY]
                                t0 += 1
                                mem64[stack + frame.s + _GF2_IY] = t0
                                t1 = mem64[stack + frame.s + _GF2_IY1]
                            end
                            t0 = mem64[stack + frame.s + _GF2_IZ]
                            t0 += 1
                            mem64[stack + frame.s + _GF2_IZ] = t0
                            t1 = mem64[stack + frame.s + _GF2_IZ1]
                        end

                        t0 = mem64[stack + frame.s + _GF2_TI]
                        t0 += 1
                        mem64[stack + frame.s + _GF2_TI] = t0
                        t1 = mem64[stack + frame.s + _GF2_TCNT]
                    end

                    // Merge this mesh's exact distance field (mdist_p, mrgb_p) into global (dist_p, rgb_p)
                    // via MagicaCSG Polynomial smin(dist, mdist, smooth_k) + smooth RGB color blend!
                    t0 = 0
                    mem64[stack + frame.s + _GF2_IDX] = t0
                    movi @t1, GSDF_N3
                    while t0 <u t1 do
                        a0 = t0
                        a0 <<= 2
                        a1 = mem64[g + SdfGrid.mdist_p]
                        a3 = mem32[a1 + a0]                 // d_mesh
                        movi @a2, 5242880
                        if a3 <s a2 then
                            r0 = mem32[dist_p + a0]         // d_scene
                            a2 = mem64[stack + frame.s + _GF2_K_SM]
                            if a2 <=s 0 then
                                if a3 <s r0 then
                                    mem32[dist_p + a0] = a3:32
                                    a1 = mem64[g + SdfGrid.mrgb_p]
                                    t0 = mem32[a1 + a0]
                                    mem32[rgb_p + a0] = t0:32
                                end
                            else
                                // diff = d_scene - d_mesh; adiff = |diff|
                                t0 = r0
                                t0 -= a3
                                t1 = t0
                                if t1 <s 0 then
                                    t1 = -t1
                                end
                                if t1 <s a2 then
                                    // h = k - adiff; smin = min(d_scene, d_mesh) - ((h*h)>>16)*inv_4k >> 16
                                    mem64[stack + frame.s + _GF2_D_OLD] = a0    // save byte offset
                                    mem64[stack + frame.s + _GF2_D_NEW] = t0    // save diff
                                    a0 = a2
                                    a0 -= t1
                                    a0 *= a0
                                    a0 >>= 16
                                    a1 = mem64[stack + frame.s + _GF2_INV_4K]
                                    a0 *= a1
                                    a0 >>= 16
                                    a1 = r0
                                    if a3 <s a1 then
                                        a1 = a3
                                    end
                                    a1 -= a0
                                    a0 = mem64[stack + frame.s + _GF2_D_OLD]
                                    mem32[dist_p + a0] = a1:32

                                    // Smooth MagicaCSG color blend across the inter-part fillet!
                                    a0 = mem64[stack + frame.s + _GF2_D_NEW]
                                    a1 = mem64[stack + frame.s + _GF2_INV_K128]
                                    a0 *= a1
                                    a1 = 16
                                    invoke mops.sar_mask64
                                    a2 = r0
                                    a2 += 128
                                    t0 = mem64[stack + frame.s + _GF2_D_OLD]
                                    a0 = mem32[rgb_p + t0]
                                    a1 = mem64[g + SdfGrid.mrgb_p]
                                    a1 = mem32[a1 + t0]
                                    invoke _gsdf_lerp_rgb
                                    t0 = mem64[stack + frame.s + _GF2_D_OLD]
                                    mem32[rgb_p + t0] = r0:32
                                else
                                    if a3 <s r0 then
                                        mem32[dist_p + a0] = a3:32
                                        a1 = mem64[g + SdfGrid.mrgb_p]
                                        t0 = mem32[a1 + a0]
                                        mem32[rgb_p + a0] = t0:32
                                    end
                                end
                            end
                        end
                        t0 = mem64[stack + frame.s + _GF2_IDX]
                        t0 += 1
                        mem64[stack + frame.s + _GF2_IDX] = t0
                        movi @t1, GSDF_N3
                    end

                    t0 = mem64[stack + frame.s + _GF2_MI]
                    t0 += 1
                    mem64[stack + frame.s + _GF2_MI] = t0
                    t1 = mem64[stack + frame.s + _GF2_MCNT]
                end

                // 4. 2-Pass 3D Fast Sweeping Eikonal Distance Propagation (Forward + Backward)
                // Guarantees a globally valid Lipschitz-1 Euclidean SDF for fast, zero-overshoot sphere tracing!
                // Pass A: Forward (z=1..62, y=1..62, x=1..62)
                t0 = 1
                mem64[stack + frame.s + _GF2_IZ] = t0
                while t0 <=s 62 do
                    t1 = 1
                    mem64[stack + frame.s + _GF2_IY] = t1
                    while t1 <=s 62 do
                        a0 = t0
                        a0 <<= 12
                        a1 = t1
                        a1 <<= 6
                        a0 |= a1
                        a0 += 1
                        a0 <<= 2                                // byte offset of (1, iy, iz)
                        a2 = 1                                  // ix = 1..62
                        while a2 <=s 62 do
                            // Sign-extend current d
                            a3 = mem32[dist_p + a0]
                            a3 <<= 32
                            a3 >>= 32
                            // Note: unsigned shift ok here because before shell subtraction all distances >= -k!
                            // Use explicit sign test via high bit if needed:
                            // Check -X neighbor (a0 - 4)
                            t0 = a0
                            t0 -= 4
                            t1 = mem32[dist_p + t0]
                            movi @a1, GSDF_UNIT
                            t1 += a1
                            if t1 <s a3 then
                                a3 = t1
                                mem32[dist_p + a0] = a3:32
                                t1 = mem32[rgb_p + t0]
                                mem32[rgb_p + a0] = t1:32
                            end
                            // Check -Y neighbor (a0 - 256)
                            t0 = a0
                            t0 -= 256
                            t1 = mem32[dist_p + t0]
                            t1 += a1
                            if t1 <s a3 then
                                a3 = t1
                                mem32[dist_p + a0] = a3:32
                                t1 = mem32[rgb_p + t0]
                                mem32[rgb_p + a0] = t1:32
                            end
                            // Check -Z neighbor (a0 - 16384)
                            t0 = a0
                            movi @t1, 16384
                            t0 -= t1
                            t1 = mem32[dist_p + t0]
                            t1 += a1
                            if t1 <s a3 then
                                a3 = t1
                                mem32[dist_p + a0] = a3:32
                                t1 = mem32[rgb_p + t0]
                                mem32[rgb_p + a0] = t1:32
                            end

                            a0 += 4
                            a2 += 1
                        end
                        t1 = mem64[stack + frame.s + _GF2_IY]
                        t1 += 1
                        mem64[stack + frame.s + _GF2_IY] = t1
                        t0 = mem64[stack + frame.s + _GF2_IZ]
                    end
                    t0 = mem64[stack + frame.s + _GF2_IZ]
                    t0 += 1
                    mem64[stack + frame.s + _GF2_IZ] = t0
                end

                // Pass B: Backward (z=62..1, y=62..1, x=62..1)
                t0 = 62
                mem64[stack + frame.s + _GF2_IZ] = t0
                while t0 >=s 1 do
                    t1 = 62
                    mem64[stack + frame.s + _GF2_IY] = t1
                    while t1 >=s 1 do
                        a0 = t0
                        a0 <<= 12
                        a1 = t1
                        a1 <<= 6
                        a0 |= a1
                        a0 += 62
                        a0 <<= 2
                        a2 = 62
                        while a2 >=s 1 do
                            a3 = mem32[dist_p + a0]
                            movi @a1, GSDF_UNIT
                            // +X neighbor
                            t0 = a0
                            t0 += 4
                            t1 = mem32[dist_p + t0]
                            t1 += a1
                            if t1 <s a3 then
                                a3 = t1
                                mem32[dist_p + a0] = a3:32
                                t1 = mem32[rgb_p + t0]
                                mem32[rgb_p + a0] = t1:32
                            end
                            // +Y neighbor
                            t0 = a0
                            t0 += 256
                            t1 = mem32[dist_p + t0]
                            t1 += a1
                            if t1 <s a3 then
                                a3 = t1
                                mem32[dist_p + a0] = a3:32
                                t1 = mem32[rgb_p + t0]
                                mem32[rgb_p + a0] = t1:32
                            end
                            // +Z neighbor
                            t0 = a0
                            movi @t1, 16384
                            t0 += t1
                            t1 = mem32[dist_p + t0]
                            t1 += a1
                            if t1 <s a3 then
                                a3 = t1
                                mem32[dist_p + a0] = a3:32
                                t1 = mem32[rgb_p + t0]
                                mem32[rgb_p + a0] = t1:32
                            end

                            a0 -= 4
                            a2 -= 1
                        end
                        t1 = mem64[stack + frame.s + _GF2_IY]
                        t1 -= 1
                        mem64[stack + frame.s + _GF2_IY] = t1
                        t0 = mem64[stack + frame.s + _GF2_IZ]
                    end
                    t0 = mem64[stack + frame.s + _GF2_IZ]
                    t0 -= 1
                    mem64[stack + frame.s + _GF2_IZ] = t0
                end

                // 5. Subtract (BIAS 1048576 + clay shell thickness shell_r) from all voxels -> watertight signed distance field!
                a1 = mem32[g + SdfGrid.shell_r]
                movi @t0, 1048576
                a1 += t0
                t0 = 0
                movi @t1, GSDF_N3
                while t0 <u t1 do
                    a0 = t0
                    a0 <<= 2
                    a2 = mem32[dist_p + a0]
                    a2 -= a1
                    mem32[dist_p + a0] = a2:32
                    t0 += 1
                end

                // Save padded tight grid AABB (Q16.16) for fast raymarching slab rejection
                t0 = mem64[stack + frame.s + _GF2_GMIN_X]
                if t0 >s 1 then
                    t0 -= 1
                end
                t0 <<= 16
                mem32[g + SdfGrid.gmin_x] = t0:32
                t0 = mem64[stack + frame.s + _GF2_GMIN_Y]
                if t0 >s 1 then
                    t0 -= 1
                end
                t0 <<= 16
                mem32[g + SdfGrid.gmin_y] = t0:32
                t0 = mem64[stack + frame.s + _GF2_GMIN_Z]
                if t0 >s 1 then
                    t0 -= 1
                end
                t0 <<= 16
                mem32[g + SdfGrid.gmin_z] = t0:32
                t0 = mem64[stack + frame.s + _GF2_GMAX_X]
                t0 += 2
                if t0 >s 63 then
                    t0 = 63
                end
                t0 <<= 16
                mem32[g + SdfGrid.gmax_x] = t0:32
                t0 = mem64[stack + frame.s + _GF2_GMAX_Y]
                t0 += 2
                if t0 >s 63 then
                    t0 = 63
                end
                t0 <<= 16
                mem32[g + SdfGrid.gmax_y] = t0:32
                t0 = mem64[stack + frame.s + _GF2_GMAX_Z]
                t0 += 2
                if t0 >s 63 then
                    t0 = 63
                end
                t0 <<= 16
                mem32[g + SdfGrid.gmax_z] = t0:32

                t0 = 1
                mem32[g + SdfGrid.valid] = t0:32
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Fast Trilinear SDF Volume Sampler (Q16.16 grid coords -> Q16.16 signed distance) ----
// sdf_grid_sample(arg0=*SdfGrid, arg1=gx_q16, arg2=gy_q16, arg3=gz_q16) -> ret0=dist_q16
align 4
sdf_grid_sample:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[64]), align 16
            let dp @ abi.s0, base @ abi.s1, sv0 @ abi.s2, sv1 @ abi.s3
            dp = mem64[a0 + SdfGrid.dist_p]

            // Offset by -0.5 voxel so integer indices align with voxel centers (ix + 0.5)!
            movi @t0, GSDF_HALF
            a1 -= t0
            a2 -= t0
            a3 -= t0

            // Clamp to [0 .. 62.999] in Q16.16
            if a1 <s 0 then
                a1 = 0
            end
            movi @t0, 4128767                           // 62.9999 * 65536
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

            // Fractional weights in [0..255] (Q8)
            t0 = a1
            t0 >>= 8
            t0 &= 0xFF
            mem64[stack + frame.s + _GF3_FX] = t0
            t0 = a2
            t0 >>= 8
            t0 &= 0xFF
            mem64[stack + frame.s + _GF3_FY] = t0
            t0 = a3
            t0 >>= 8
            t0 &= 0xFF
            mem64[stack + frame.s + _GF3_FZ] = t0

            // Base voxel byte offset = ((iz << 12) | (iy << 6) | ix) << 2
            a1 >>= 16
            a2 >>= 16
            a3 >>= 16
            base = a3
            base <<= 12
            a2 <<= 6
            base |= a2
            base |= a1
            base <<= 2

            // Helper macro-style sign-extended i32 loads & X-lerps for 4 Z/Y corners
            // (0,0,0) & (1,0,0)
            a0 = mem32[dp + base]
            a0 <<= 32
            a1 = 32
            invoke mops.sar_mask64
            sv0 = r0
            t0 = base
            t0 += 4
            a0 = mem32[dp + t0]
            a0 <<= 32
            a1 = 32
            invoke mops.sar_mask64
            sv1 = r0
            a0 = sv1
            a0 -= sv0
            t1 = mem64[stack + frame.s + _GF3_FX]
            a0 *= t1
            a1 = 8
            invoke mops.sar_mask64
            r0 += sv0
            mem64[stack + frame.s + _GF3_C00] = r0

            // (0,1,0) & (1,1,0)
            t0 = base
            t0 += 256
            a0 = mem32[dp + t0]
            a0 <<= 32
            a1 = 32
            invoke mops.sar_mask64
            sv0 = r0
            t0 = base
            t0 += 260
            a0 = mem32[dp + t0]
            a0 <<= 32
            a1 = 32
            invoke mops.sar_mask64
            sv1 = r0
            a0 = sv1
            a0 -= sv0
            t1 = mem64[stack + frame.s + _GF3_FX]
            a0 *= t1
            a1 = 8
            invoke mops.sar_mask64
            r0 += sv0
            mem64[stack + frame.s + _GF3_C10] = r0

            // (0,0,1) & (1,0,1)
            t0 = base
            movi @t1, 16384
            t0 += t1
            a0 = mem32[dp + t0]
            a0 <<= 32
            a1 = 32
            invoke mops.sar_mask64
            sv0 = r0
            t0 = base
            movi @t1, 16388
            t0 += t1
            a0 = mem32[dp + t0]
            a0 <<= 32
            a1 = 32
            invoke mops.sar_mask64
            sv1 = r0
            a0 = sv1
            a0 -= sv0
            t1 = mem64[stack + frame.s + _GF3_FX]
            a0 *= t1
            a1 = 8
            invoke mops.sar_mask64
            r0 += sv0
            mem64[stack + frame.s + _GF3_C01] = r0

            // (0,1,1) & (1,1,1)
            t0 = base
            movi @t1, 16640
            t0 += t1
            a0 = mem32[dp + t0]
            a0 <<= 32
            a1 = 32
            invoke mops.sar_mask64
            sv0 = r0
            t0 = base
            movi @t1, 16644
            t0 += t1
            a0 = mem32[dp + t0]
            a0 <<= 32
            a1 = 32
            invoke mops.sar_mask64
            sv1 = r0
            a0 = sv1
            a0 -= sv0
            t1 = mem64[stack + frame.s + _GF3_FX]
            a0 *= t1
            a1 = 8
            invoke mops.sar_mask64
            r0 += sv0
            mem64[stack + frame.s + _GF3_C11] = r0

            // Y-lerps: c0 = lerp(c00, c10, fy), c1 = lerp(c01, c11, fy)
            sv0 = mem64[stack + frame.s + _GF3_C00]
            a0 = mem64[stack + frame.s + _GF3_C10]
            a0 -= sv0
            t1 = mem64[stack + frame.s + _GF3_FY]
            a0 *= t1
            a1 = 8
            invoke mops.sar_mask64
            sv0 += r0                                    // c0

            sv1 = mem64[stack + frame.s + _GF3_C01]
            a0 = mem64[stack + frame.s + _GF3_C11]
            a0 -= sv1
            t1 = mem64[stack + frame.s + _GF3_FY]
            a0 *= t1
            a1 = 8
            invoke mops.sar_mask64
            sv1 += r0                                    // c1

            // Z-lerp: lerp(c0, c1, fz)
            a0 = sv1
            a0 -= sv0
            t1 = mem64[stack + frame.s + _GF3_FZ]
            a0 *= t1
            a1 = 8
            invoke mops.sar_mask64
            r0 += sv0
        end
        ret
    end

// ---- Real-Time MagicaCSG Sphere-Tracing Clay Viewport Renderer ----
// sdf_grid_render_vp(arg0=*SdfGrid, arg1=*SdfRenderTarget)
align 4
sdf_grid_render_vp:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        // StudioCam offsets: cx=+0, cy=+8, cz=+16, rx=+24, ry=+32, rz=+40, ux=+48, uy=+56, uz=+64, fx=+72, fy=+80, fz=+88, scale=+96
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(s: u8[256]), align 16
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
            mem64[stack + frame.s + _GF4_STEP] = t0

            // 1. Precompute grid-space camera basis in Q16.16:
            //    kscale = inv_cell * 65536.0 / cam.scale (grid Q16.16 units per screen pixel!)
            a0 = mem64[g + SdfGrid.inv_cell]
            movi @a1, 0x40F0000000000000                // 65536.0
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[cam + 96]                        // StudioCam.scale
            invoke fm.f64_div
            mem64[stack + frame.s + _GF4_KSCALE] = r0

            // Grid-space camera center (gcx, gcy, gcz) in Q16.16
            a0 = mem64[cam + 0]
            a1 = mem64[g + SdfGrid.ox]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[g + SdfGrid.inv_cell]
            invoke fm.f64_mul
            a0 = r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_GCX] = r0

            a0 = mem64[cam + 8]
            a1 = mem64[g + SdfGrid.oy]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[g + SdfGrid.inv_cell]
            invoke fm.f64_mul
            a0 = r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_GCY] = r0

            a0 = mem64[cam + 16]
            a1 = mem64[g + SdfGrid.oz]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[g + SdfGrid.inv_cell]
            invoke fm.f64_mul
            a0 = r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_GCZ] = r0

            // Per-pixel right vector (drx, dry, drz) = cam.right * kscale
            a0 = mem64[cam + 24]
            a1 = mem64[stack + frame.s + _GF4_KSCALE]
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_DRX] = r0
            a0 = mem64[cam + 32]
            a1 = mem64[stack + frame.s + _GF4_KSCALE]
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_DRY] = r0
            a0 = mem64[cam + 40]
            a1 = mem64[stack + frame.s + _GF4_KSCALE]
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_DRZ] = r0

            // Per-pixel down vector (dux, duy, duz) = -cam.up * kscale (screen +y goes down!)
            a0 = mem64[cam + 48]
            a1 = mem64[stack + frame.s + _GF4_KSCALE]
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_neg
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_DUX] = r0
            a0 = mem64[cam + 56]
            a1 = mem64[stack + frame.s + _GF4_KSCALE]
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_neg
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_DUY] = r0
            a0 = mem64[cam + 64]
            a1 = mem64[stack + frame.s + _GF4_KSCALE]
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_neg
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_DUZ] = r0

            // Unit ray direction rd = -cam.fwd in Q16.16 (since cam.fwd points toward eye, ray marches along -fwd!)
            a0 = mem64[cam + 72]
            invoke fm.f64_neg
            a0 = r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_RDX] = r0
            a0 = mem64[cam + 80]
            invoke fm.f64_neg
            a0 = r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_RDY] = r0
            a0 = mem64[cam + 88]
            invoke fm.f64_neg
            a0 = r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _GF4_RDZ] = r0

            t0 = mem32[rt + SdfRenderTarget.vp_w]
            t0 >>= 1
            mem64[stack + frame.s + _GF4_HVW] = t0
            t0 = mem32[rt + SdfRenderTarget.vp_h]
            t0 >>= 1
            mem64[stack + frame.s + _GF4_HVH] = t0

            // 2. Sphere-trace every (step x step) block across viewport!
            t0 = 0
            mem64[stack + frame.s + _GF4_PY] = t0
            t1 = mem32[rt + SdfRenderTarget.vp_h]
            while t0 <u t1 do
                // Subtle warm-charcoal MagicaCSG studio backdrop gradient for this scanline
                // R: 34->22, G: 37->25, B: 46->33
                a0 = t0
                a0 <<= 4
                a1 = t1
                invoke mops.div_s64_checked
                a2 = 34
                a2 -= r0    // R
                a3 = 37
                a3 -= r0
                a3 <<= 8
                a2 |= a3    // G
                a3 = 46
                a3 -= r0
                a3 <<= 16
                a2 |= a3    // B
                movi @a3, 0xFF000000
                a2 |= a3
                mem64[stack + frame.s + _GF4_BG_COL] = a2

                t0 = 0
                mem64[stack + frame.s + _GF4_PX] = t0
                t1 = mem32[rt + SdfRenderTarget.vp_w]
                while t0 <u t1 do
                    // Ray origin in grid Q16.16: ro = gc + (px - hvw)*dr + (py - hvh)*du - 54.0 * rd
                    a0 = t0
                    a1 = mem64[stack + frame.s + _GF4_HVW]
                    a0 -= a1                            // sx = px - hvw
                    a1 = mem64[stack + frame.s + _GF4_PY]
                    a2 = mem64[stack + frame.s + _GF4_HVH]
                    a1 -= a2                            // sy = py - hvh

                    // rox
                    t0 = mem64[stack + frame.s + _GF4_DRX]
                    t0 *= a0
                    t1 = mem64[stack + frame.s + _GF4_DUX]
                    t1 *= a1
                    t0 += t1
                    a2 = mem64[stack + frame.s + _GF4_GCX]
                    t0 += a2
                    a2 = mem64[stack + frame.s + _GF4_RDX]
                    a3 = 54
                    a2 *= a3
                    t0 -= a2
                    mem64[stack + frame.s + _GF4_ROX] = t0

                    // roy
                    t0 = mem64[stack + frame.s + _GF4_DRY]
                    t0 *= a0
                    t1 = mem64[stack + frame.s + _GF4_DUY]
                    t1 *= a1
                    t0 += t1
                    a2 = mem64[stack + frame.s + _GF4_GCY]
                    t0 += a2
                    a2 = mem64[stack + frame.s + _GF4_RDY]
                    a3 = 54
                    a2 *= a3
                    t0 -= a2
                    mem64[stack + frame.s + _GF4_ROY] = t0

                    // roz
                    t0 = mem64[stack + frame.s + _GF4_DRZ]
                    t0 *= a0
                    t1 = mem64[stack + frame.s + _GF4_DUZ]
                    t1 *= a1
                    t0 += t1
                    a2 = mem64[stack + frame.s + _GF4_GCZ]
                    t0 += a2
                    a2 = mem64[stack + frame.s + _GF4_RDZ]
                    a3 = 54
                    a2 *= a3
                    t0 -= a2
                    mem64[stack + frame.s + _GF4_ROZ] = t0

                    // Exact 3-axis Ray-AABB Slab Intersection against tight active box [gmin..gmax] (Q16.16)!
                    // Starts sphere tracing RIGHT ON the front face of [gmin..gmax] (zero boundary teleport!)
                    t0 = 0
                    mem64[stack + frame.s + _GF4_MARCH_T] = t0          // t_enter = 0
                    movi @t0, 8388608                                   // t_exit = 128.0 voxels
                    mem64[stack + frame.s + _GF4_COL] = t0
                    t0 = 1
                    mem64[stack + frame.s + _GF4_HIT] = t0              // slab_ok = 1

                    // X slab
                    a1 = mem64[stack + frame.s + _GF4_RDX]
                    a2 = a1
                    if a2 <s 0 then
                        a2 = -a2
                    end
                    if a2 >s 64 then
                        a0 = mem32[g + SdfGrid.gmin_x]
                        t0 = mem64[stack + frame.s + _GF4_ROX]
                        a0 -= t0
                        a0 <<= 16
                        invoke mops.div_s64_checked
                        mem64[stack + frame.s + _GF4_NX] = r0           // t0x
                        a0 = mem32[g + SdfGrid.gmax_x]
                        t0 = mem64[stack + frame.s + _GF4_ROX]
                        a0 -= t0
                        a0 <<= 16
                        a1 = mem64[stack + frame.s + _GF4_RDX]
                        invoke mops.div_s64_checked
                        t0 = mem64[stack + frame.s + _GF4_NX]
                        t1 = r0
                        if t0 >s t1 then
                            a2 = t0
                            t0 = t1
                            t1 = a2
                        end
                        a2 = mem64[stack + frame.s + _GF4_MARCH_T]
                        if t0 >s a2 then
                            mem64[stack + frame.s + _GF4_MARCH_T] = t0
                        end
                        a2 = mem64[stack + frame.s + _GF4_COL]
                        if t1 <s a2 then
                            mem64[stack + frame.s + _GF4_COL] = t1
                        end
                    else
                        t0 = mem64[stack + frame.s + _GF4_ROX]
                        a0 = mem32[g + SdfGrid.gmin_x]
                        a1 = mem32[g + SdfGrid.gmax_x]
                        if t0 <s a0 then
                            t1 = 0
                            mem64[stack + frame.s + _GF4_HIT] = t1
                        elseif t0 >s a1 then
                            t1 = 0
                            mem64[stack + frame.s + _GF4_HIT] = t1
                        end
                    end

                    // Y slab
                    t0 = mem64[stack + frame.s + _GF4_HIT]
                    if t0 ~= 0 then
                        a1 = mem64[stack + frame.s + _GF4_RDY]
                        a2 = a1
                        if a2 <s 0 then
                            a2 = -a2
                        end
                        if a2 >s 64 then
                            a0 = mem32[g + SdfGrid.gmin_y]
                            t0 = mem64[stack + frame.s + _GF4_ROY]
                            a0 -= t0
                            a0 <<= 16
                            invoke mops.div_s64_checked
                            mem64[stack + frame.s + _GF4_NX] = r0
                            a0 = mem32[g + SdfGrid.gmax_y]
                            t0 = mem64[stack + frame.s + _GF4_ROY]
                            a0 -= t0
                            a0 <<= 16
                            a1 = mem64[stack + frame.s + _GF4_RDY]
                            invoke mops.div_s64_checked
                            t0 = mem64[stack + frame.s + _GF4_NX]
                            t1 = r0
                            if t0 >s t1 then
                                a2 = t0
                                t0 = t1
                                t1 = a2
                            end
                            a2 = mem64[stack + frame.s + _GF4_MARCH_T]
                            if t0 >s a2 then
                                mem64[stack + frame.s + _GF4_MARCH_T] = t0
                            end
                            a2 = mem64[stack + frame.s + _GF4_COL]
                            if t1 <s a2 then
                                mem64[stack + frame.s + _GF4_COL] = t1
                            end
                        else
                            t0 = mem64[stack + frame.s + _GF4_ROY]
                            a0 = mem32[g + SdfGrid.gmin_y]
                            a1 = mem32[g + SdfGrid.gmax_y]
                            if t0 <s a0 then
                                t1 = 0
                                mem64[stack + frame.s + _GF4_HIT] = t1
                            elseif t0 >s a1 then
                                t1 = 0
                                mem64[stack + frame.s + _GF4_HIT] = t1
                            end
                        end
                    end

                    // Z slab
                    t0 = mem64[stack + frame.s + _GF4_HIT]
                    if t0 ~= 0 then
                        a1 = mem64[stack + frame.s + _GF4_RDZ]
                        a2 = a1
                        if a2 <s 0 then
                            a2 = -a2
                        end
                        if a2 >s 64 then
                            a0 = mem32[g + SdfGrid.gmin_z]
                            t0 = mem64[stack + frame.s + _GF4_ROZ]
                            a0 -= t0
                            a0 <<= 16
                            invoke mops.div_s64_checked
                            mem64[stack + frame.s + _GF4_NX] = r0
                            a0 = mem32[g + SdfGrid.gmax_z]
                            t0 = mem64[stack + frame.s + _GF4_ROZ]
                            a0 -= t0
                            a0 <<= 16
                            a1 = mem64[stack + frame.s + _GF4_RDZ]
                            invoke mops.div_s64_checked
                            t0 = mem64[stack + frame.s + _GF4_NX]
                            t1 = r0
                            if t0 >s t1 then
                                a2 = t0
                                t0 = t1
                                t1 = a2
                            end
                            a2 = mem64[stack + frame.s + _GF4_MARCH_T]
                            if t0 >s a2 then
                                mem64[stack + frame.s + _GF4_MARCH_T] = t0
                            end
                            a2 = mem64[stack + frame.s + _GF4_COL]
                            if t1 <s a2 then
                                mem64[stack + frame.s + _GF4_COL] = t1
                            end
                        else
                            t0 = mem64[stack + frame.s + _GF4_ROZ]
                            a0 = mem32[g + SdfGrid.gmin_z]
                            a1 = mem32[g + SdfGrid.gmax_z]
                            if t0 <s a0 then
                                t1 = 0
                                mem64[stack + frame.s + _GF4_HIT] = t1
                            elseif t0 >s a1 then
                                t1 = 0
                                mem64[stack + frame.s + _GF4_HIT] = t1
                            end
                        end
                    end

                    t0 = mem64[stack + frame.s + _GF4_HIT]
                    a2 = mem64[stack + frame.s + _GF4_MARCH_T]
                    a3 = mem64[stack + frame.s + _GF4_COL]
                    t1 = 0
                    mem64[stack + frame.s + _GF4_HIT] = t1              // reset hit = 0
                    if t0 ~= 0 then
                        if a2 <=s a3 then
                            // Sphere-trace cleanly inside [gmin..gmax] up to 52 iterations!
                            t1 = 0
                            mem64[stack + frame.s + _GF4_NX] = t1
                            while t1 <u 52 do
                                a2 = mem64[stack + frame.s + _GF4_MARCH_T]
                                a3 = mem64[stack + frame.s + _GF4_COL]
                                if a2 >s a3 then
                                    break
                                end

                                // p = ro + march_t * rd
                                a0 = mem64[stack + frame.s + _GF4_RDX]
                                a0 *= a2
                                a1 = 16
                                invoke mops.sar_mask64
                                t0 = mem64[stack + frame.s + _GF4_ROX]
                                t0 += r0
                                mem64[stack + frame.s + _GF4_GX] = t0
                                a0 = mem64[stack + frame.s + _GF4_RDY]
                                a0 *= a2
                                a1 = 16
                                invoke mops.sar_mask64
                                t0 = mem64[stack + frame.s + _GF4_ROY]
                                t0 += r0
                                mem64[stack + frame.s + _GF4_GY] = t0
                                a0 = mem64[stack + frame.s + _GF4_RDZ]
                                a0 *= a2
                                a1 = 16
                                invoke mops.sar_mask64
                                t0 = mem64[stack + frame.s + _GF4_ROZ]
                                t0 += r0
                                mem64[stack + frame.s + _GF4_GZ] = t0

                                a0 = g
                                a1 = mem64[stack + frame.s + _GF4_GX]
                                a2 = mem64[stack + frame.s + _GF4_GY]
                                a3 = mem64[stack + frame.s + _GF4_GZ]
                                invoke sdf_grid_sample
                                // Hit threshold = 2048 (0.031 voxel)
                                if r0 <=s 2048 then
                                    t0 = 1
                                    mem64[stack + frame.s + _GF4_HIT] = t0
                                    break
                                end

                                // Safe sphere-trace step = clamp(0.85 * d, 0.20, 6.0 voxels)
                                a0 = r0
                                movi @a1, 55705                 // 0.85 in Q16
                                a0 *= a1
                                a1 = 16
                                invoke mops.sar_mask64
                                movi @t0, 13107
                                if r0 <s t0 then
                                    r0 = t0
                                end
                                movi @t0, 393216                // max 6.0 voxels/step safety
                                if r0 >s t0 then
                                    r0 = t0
                                end
                                t0 = mem64[stack + frame.s + _GF4_MARCH_T]
                                t0 += r0
                                mem64[stack + frame.s + _GF4_MARCH_T] = t0

                                t1 = mem64[stack + frame.s + _GF4_NX]
                                t1 += 1
                                mem64[stack + frame.s + _GF4_NX] = t1
                            end
                        end
                    end

                    // 3. Shade surface hit (Analytical SDF Normal + 3-Tap Soft SDF AO + MagicaCSG Clay Specular!)
                    t0 = mem64[stack + frame.s + _GF4_HIT]
                    if t0 ~= 0 then
                        // Central-difference gradient (h = 32768 = 0.5 voxel)
                        a0 = g
                        a1 = mem64[stack + frame.s + _GF4_GX]
                        movi @t0, GSDF_HALF
                        a1 += t0
                        a2 = mem64[stack + frame.s + _GF4_GY]
                        a3 = mem64[stack + frame.s + _GF4_GZ]
                        invoke sdf_grid_sample
                        mem64[stack + frame.s + _GF4_NX] = r0
                        a0 = g
                        a1 = mem64[stack + frame.s + _GF4_GX]
                        movi @t0, GSDF_HALF
                        a1 -= t0
                        a2 = mem64[stack + frame.s + _GF4_GY]
                        a3 = mem64[stack + frame.s + _GF4_GZ]
                        invoke sdf_grid_sample
                        t0 = mem64[stack + frame.s + _GF4_NX]
                        t0 -= r0
                        mem64[stack + frame.s + _GF4_NX] = t0

                        a0 = g
                        a1 = mem64[stack + frame.s + _GF4_GX]
                        a2 = mem64[stack + frame.s + _GF4_GY]
                        movi @t0, GSDF_HALF
                        a2 += t0
                        a3 = mem64[stack + frame.s + _GF4_GZ]
                        invoke sdf_grid_sample
                        mem64[stack + frame.s + _GF4_NY] = r0
                        a0 = g
                        a1 = mem64[stack + frame.s + _GF4_GX]
                        a2 = mem64[stack + frame.s + _GF4_GY]
                        movi @t0, GSDF_HALF
                        a2 -= t0
                        a3 = mem64[stack + frame.s + _GF4_GZ]
                        invoke sdf_grid_sample
                        t0 = mem64[stack + frame.s + _GF4_NY]
                        t0 -= r0
                        mem64[stack + frame.s + _GF4_NY] = t0

                        a0 = g
                        a1 = mem64[stack + frame.s + _GF4_GX]
                        a2 = mem64[stack + frame.s + _GF4_GY]
                        a3 = mem64[stack + frame.s + _GF4_GZ]
                        movi @t0, GSDF_HALF
                        a3 += t0
                        invoke sdf_grid_sample
                        mem64[stack + frame.s + _GF4_NZ] = r0
                        a0 = g
                        a1 = mem64[stack + frame.s + _GF4_GX]
                        a2 = mem64[stack + frame.s + _GF4_GY]
                        a3 = mem64[stack + frame.s + _GF4_GZ]
                        movi @t0, GSDF_HALF
                        a3 -= t0
                        invoke sdf_grid_sample
                        t0 = mem64[stack + frame.s + _GF4_NZ]
                        t0 -= r0
                        mem64[stack + frame.s + _GF4_NZ] = t0

                        // Normalize (nx, ny, nz) to Q12 (-4096..+4096)
                        a0 = mem64[stack + frame.s + _GF4_NX]
                        a1 = 8
                        invoke mops.sar_mask64
                        t0 = r0
                        t0 *= t0
                        mem64[stack + frame.s + _GF4_AO] = t0
                        a0 = mem64[stack + frame.s + _GF4_NY]
                        a1 = 8
                        invoke mops.sar_mask64
                        t0 = r0
                        t0 *= t0
                        t1 = mem64[stack + frame.s + _GF4_AO]
                        t1 += t0
                        mem64[stack + frame.s + _GF4_AO] = t1
                        a0 = mem64[stack + frame.s + _GF4_NZ]
                        a1 = 8
                        invoke mops.sar_mask64
                        t0 = r0
                        t0 *= t0
                        a0 = mem64[stack + frame.s + _GF4_AO]
                        a0 += t0
                        if a0 <s 1 then
                            a0 = 1
                        end
                        invoke fm.i64_to_f64
                        a0 = r0
                        invoke fm.f64_sqrt
                        a0 = r0
                        movi @a1, 0x4070000000000000
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        if r0 <s 1 then
                            r0 = 1
                        end
                        a3 = r0                         // |grad| in Q16.16

                        a0 = mem64[stack + frame.s + _GF4_NX]
                        a0 <<= 12
                        a1 = a3
                        invoke mops.div_s64_checked
                        mem64[stack + frame.s + _GF4_NX] = r0
                        a0 = mem64[stack + frame.s + _GF4_NY]
                        a0 <<= 12
                        a1 = a3
                        invoke mops.div_s64_checked
                        mem64[stack + frame.s + _GF4_NY] = r0
                        a0 = mem64[stack + frame.s + _GF4_NZ]
                        a0 <<= 12
                        a1 = a3
                        invoke mops.div_s64_checked
                        mem64[stack + frame.s + _GF4_NZ] = r0

                        // 3-Tap MagicaCSG Soft SDF Ambient Occlusion!
                        // Sample at s = 1.25, 2.5, 4.5 voxels along N
                        // ao_acc starts at 256 (full open sky) and subtracts occlusion
                        t0 = 256
                        mem64[stack + frame.s + _GF4_AO] = t0

                        // Tap 1: s = 1.25 voxels (81920 -> shift N_q12 by *20)
                        a1 = mem64[stack + frame.s + _GF4_NX]
                        movi @t1, 20
                        a1 *= t1
                        t0 = mem64[stack + frame.s + _GF4_GX]
                        a1 += t0
                        a2 = mem64[stack + frame.s + _GF4_NY]
                        movi @t1, 20
                        a2 *= t1
                        t0 = mem64[stack + frame.s + _GF4_GY]
                        a2 += t0
                        a3 = mem64[stack + frame.s + _GF4_NZ]
                        movi @t1, 20
                        a3 *= t1
                        t0 = mem64[stack + frame.s + _GF4_GZ]
                        a3 += t0
                        a0 = g
                        invoke sdf_grid_sample
                        movi @t0, 81920
                        t0 -= r0
                        if t0 >s 0 then
                            t0 >>= 10                   // 0..80
                            t1 = mem64[stack + frame.s + _GF4_AO]
                            t1 -= t0
                            mem64[stack + frame.s + _GF4_AO] = t1
                        end

                        // Tap 2: s = 2.5 voxels (163840 -> N_q12 * 40)
                        a1 = mem64[stack + frame.s + _GF4_NX]
                        movi @t1, 40
                        a1 *= t1
                        t0 = mem64[stack + frame.s + _GF4_GX]
                        a1 += t0
                        a2 = mem64[stack + frame.s + _GF4_NY]
                        movi @t1, 40
                        a2 *= t1
                        t0 = mem64[stack + frame.s + _GF4_GY]
                        a2 += t0
                        a3 = mem64[stack + frame.s + _GF4_NZ]
                        movi @t1, 40
                        a3 *= t1
                        t0 = mem64[stack + frame.s + _GF4_GZ]
                        a3 += t0
                        a0 = g
                        invoke sdf_grid_sample
                        movi @t0, 163840
                        t0 -= r0
                        if t0 >s 0 then
                            t0 >>= 12                   // weight 0.5
                            t1 = mem64[stack + frame.s + _GF4_AO]
                            t1 -= t0
                            mem64[stack + frame.s + _GF4_AO] = t1
                        end

                        // Tap 3: s = 4.5 voxels (294912 -> N_q12 * 72)
                        a1 = mem64[stack + frame.s + _GF4_NX]
                        movi @t1, 72
                        a1 *= t1
                        t0 = mem64[stack + frame.s + _GF4_GX]
                        a1 += t0
                        a2 = mem64[stack + frame.s + _GF4_NY]
                        movi @t1, 72
                        a2 *= t1
                        t0 = mem64[stack + frame.s + _GF4_GY]
                        a2 += t0
                        a3 = mem64[stack + frame.s + _GF4_NZ]
                        movi @t1, 72
                        a3 *= t1
                        t0 = mem64[stack + frame.s + _GF4_GZ]
                        a3 += t0
                        a0 = g
                        invoke sdf_grid_sample
                        movi @t0, 294912
                        t0 -= r0
                        if t0 >s 0 then
                            t0 >>= 13                   // weight 0.25
                            t1 = mem64[stack + frame.s + _GF4_AO]
                            t1 -= t0
                            mem64[stack + frame.s + _GF4_AO] = t1
                        end

                        t0 = mem64[stack + frame.s + _GF4_AO]
                        if t0 <s 85 then
                            t0 = 85
                        end
                        if t0 >s 256 then
                            t0 = 256
                        end
                        mem64[stack + frame.s + _GF4_AO] = t0

                        // Fetch smooth trilinearly-blended MagicaCSG voxel RGB albedo at hit point!
                        a0 = g
                        a1 = mem64[stack + frame.s + _GF4_GX]
                        a2 = mem64[stack + frame.s + _GF4_GY]
                        a3 = mem64[stack + frame.s + _GF4_GZ]
                        invoke _gsdf_sample_rgb
                        mem64[stack + frame.s + _GF4_COL] = r0

                        // MagicaCSG Clay Lighting:
                        //   Key light L = (2250, -2250, 2580) in Q12
                        //   ndotl = (nx*2250 - ny*2250 + nz*2580) >> 12 in [-4096..+4096]
                        a0 = mem64[stack + frame.s + _GF4_NX]
                        movi @t1, 2250
                        a0 *= t1
                        t0 = mem64[stack + frame.s + _GF4_NY]
                        movi @t1, 2250
                        t0 *= t1
                        a0 -= t0
                        t0 = mem64[stack + frame.s + _GF4_NZ]
                        movi @t1, 2580
                        t0 *= t1
                        a0 += t0
                        a1 = 12
                        invoke mops.sar_mask64
                        // Wrap diffuse (subsurface clay feel): max(0, (ndotl + 1200) * 160 / 5296)
                        a2 = r0
                        a2 += 1200
                        if a2 <s 0 then
                            a2 = 0
                        end
                        a2 >>= 5                        // ~0..165

                        // View-facing camera key + soft rim: ndotv = -dot(N, rd) >> 16
                        a0 = mem64[stack + frame.s + _GF4_NX]
                        a1 = mem64[stack + frame.s + _GF4_RDX]
                        a0 *= a1
                        t0 = mem64[stack + frame.s + _GF4_NY]
                        t1 = mem64[stack + frame.s + _GF4_RDY]
                        t0 *= t1
                        a0 += t0
                        t0 = mem64[stack + frame.s + _GF4_NZ]
                        t1 = mem64[stack + frame.s + _GF4_RDZ]
                        t0 *= t1
                        a0 += t0
                        a0 = -a0
                        a1 = 16
                        invoke mops.sar_mask64    // ndotv in [-4096..+4096]
                        if r0 <s 0 then
                            r0 = 0
                        end
                        a3 = r0                         // save ndotv in a3 (0..4096)

                        // Hemisphere top fill: (nz + 4096) >> 7 (0..64)
                        t0 = mem64[stack + frame.s + _GF4_NZ]
                        movi @t1, 4096
                        t0 += t1
                        t0 >>= 7
                        // Total diffuse = (48 ambient + key + fill + view_fill) * ao >> 8
                        t1 = a3
                        t1 >>= 6    // 0..64 soft camera fill
                        a2 += 48
                        a2 += t0
                        a2 += t1
                        t0 = mem64[stack + frame.s + _GF4_AO]
                        a2 *= t0
                        a2 >>= 8
                        if a2 >s 275 then
                            a2 = 275    // slight warm bounce allowed
                        end

                        // Glossy clay Fresnel rim + specular highlight (adds plush MagicaCSG sheen!)
                        t0 = 4096
                        t0 -= a3    // 1 - ndotv
                        if t0 <s 0 then
                            t0 = 0
                        end
                        t0 *= t0
                        t0 >>= 19    // rim in 0..32
                        a1 = mem64[stack + frame.s + _GF4_AO]
                        t0 *= a1
                        t0 >>= 8

                        // Modulate albedo RGB by diffuse a2 + rim specular t0
                        a3 = mem64[stack + frame.s + _GF4_COL]
                        // R
                        a0 = a3
                        a0 &= 0xFF
                        a0 *= a2
                        a0 >>= 8
                        a0 += t0
                        if a0 >s 255 then
                            a0 = 255
                        end
                        a1 = a0
                        // G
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
                        // B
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
                        mem64[stack + frame.s + _GF4_COL] = a1
                    else
                        t0 = mem64[stack + frame.s + _GF4_BG_COL]
                        mem64[stack + frame.s + _GF4_COL] = t0
                    end

                    // 4. Write (step x step) pixel block cleanly clipped to viewport
                    a3 = mem64[stack + frame.s + _GF4_COL]
                    t0 = 0                              // dy
                    a1 = mem64[stack + frame.s + _GF4_STEP]
                    while t0 <u a1 do
                        a2 = mem64[stack + frame.s + _GF4_PY]
                        a2 += t0
                        t1 = mem32[rt + SdfRenderTarget.vp_h]
                        if a2 <u t1 then
                            t1 = mem32[rt + SdfRenderTarget.vp_y]
                            a2 += t1
                            a2 *= fb_w
                            t1 = mem32[rt + SdfRenderTarget.vp_x]
                            a2 += t1
                            t1 = mem64[stack + frame.s + _GF4_PX]
                            a2 += t1                    // pixel index of (vp_x+px, vp_y+py+dy)
                            a0 = 0                      // dx
                            while a0 <u a1 do
                                t1 = mem64[stack + frame.s + _GF4_PX]
                                t1 += a0
                                r0 = mem32[rt + SdfRenderTarget.vp_w]
                                if t1 <u r0 then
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

                    t0 = mem64[stack + frame.s + _GF4_PX]
                    a1 = mem64[stack + frame.s + _GF4_STEP]
                    t0 += a1
                    mem64[stack + frame.s + _GF4_PX] = t0
                    t1 = mem32[rt + SdfRenderTarget.vp_w]
                end

                t0 = mem64[stack + frame.s + _GF4_PY]
                a1 = mem64[stack + frame.s + _GF4_STEP]
                t0 += a1
                mem64[stack + frame.s + _GF4_PY] = t0
                t1 = mem32[rt + SdfRenderTarget.vp_h]
            end
        end
        ret
    end

end
