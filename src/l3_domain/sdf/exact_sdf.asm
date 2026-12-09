// src/l3_domain/sdf/exact_sdf.asm — Layer 3: Multi-Resolution (256^3 / 512^3 / 1024^3) Zero-Inflation
//                                   True-Signed Sparse-Brick SDF + SurfaceRef Exact-UV Engine
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/abi/linux.asm, std/mem.asm,
//               std/math_ops.asm, std/os/linux.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Scientific Goal:
//   Measure how close triangle-to-SDF conversion gets to the original triangle mesh in geometry,
//   texture fidelity, memory, build time, and runtime sphere-tracing performance across:
//     - Resolutions: 256^3 (~8.4mm), 512^3 (~4.2mm), 1024^3 (~2.1mm)
//     - Zero-inflation true signed distance via area-weighted vertex pseudonormals (shell_r = 0!)
//     - Exact linear zero-crossing refinement on d = 0
//     - Baked per-voxel barycentric RGB vs SurfaceRef ((mesh_id<<24)|tri_id) exact continuous UV

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_ops.asm" as mops
import "std/os/linux.asm" as linux

// ---- Multi-Resolution Sparse Brick Constants ----
ESDF_UNIT       = 256                   // 1.0 fine voxel in Q8.8
ESDF_HALF       = 128                   // 0.5 fine voxel in Q8.8
ESDF_GRAD_H     = 96                    // 0.375 fine voxel gradient step
ESDF_EMPTY_DIST = 2048                  // +8.0 fine voxels outside occupied bricks
ESDF_UNSET      = 32767                 // 0x7FFF sentinel for untouched voxels

// Demand-paged anonymous mmap layout (179,307,008 B = ~171 MiB virtual; only touched bricks fault RAM!):
ESDF_OFF_DIR    = 0                     // i32[128^3]        =  8,388,608 B (only B^3*4 touched)
ESDF_OFF_MACRO  = 8388608               // u8[128^3]         =  2,097,152 B (only B^3 touched)
ESDF_OFF_SLAB   = 10485760              // 8 * 64 B          =        512 B
ESDF_OFF_VN     = 10486272              // i32[65536 * 4]    =  1,048,576 B (vertex pseudonormals Q12)
ESDF_OFF_DIST   = 11534848              // i16[32768 * 512]  = 33,554,432 B (4096 bricks/slab * 8 slabs)
ESDF_OFF_RGB    = 45089280              // u32[32768 * 512]  = 67,108,864 B (baked barycentric RGB)
ESDF_OFF_SREF   = 112198144             // u32[32768 * 512]  = 67,108,864 B (SurfaceRef: (mi<<24)|ti)
ESDF_MAP_BYTES  = 179307008             // ESDF_OFF_SREF + 67,108,864 (kernel rounds mmap up to 43777 * 4096)

// ---- ExactSdf Descriptor (256 bytes, caller-owned) ----
struct ExactSdf, layout=c
    map_p:      u64                     // +0   mmap base
    map_sz:     u64                     // +8   ESDF_MAP_BYTES
    b_dist_p:   u64                     // +16  *i16[32768 * 512]
    b_rgb_p:    u64                     // +24  *u32[32768 * 512]
    b_sref_p:   u64                     // +32  *u32[32768 * 512]
    vn_p:       u64                     // +40  *i32[65536 * 4] (nx, ny, nz, pad)
    ox:         u64                     // +48  f64 world origin x
    oy:         u64                     // +56  f64 world origin y
    oz:         u64                     // +64  f64 world origin z
    cell:       u64                     // +72  f64 meters per fine voxel
    inv_cell:   u64                     // +80  f64 N / span
    dim_n:      u32                     // +88  256, 512, or 1024
    dim_b:      u32                     // +92  32, 64, or 128
    b_shift:    u32                     // +96  5, 6, or 7
    b_mask:     u32                     // +100 31, 63, or 127
    b_total:    u32                     // +104 B^3 (32768, 262144, 2097152)
    slab_z:     u32                     // +108 N / 8 (32, 64, or 128)
    brick_cnt:  u32                     // +112 total active allocated 8^3 bricks
    shade_mode: u32                     // +116 0=bakedRGB+AO, 1=SurfaceRef+AO, 2=SurfaceRef+TriLight
    gmin_x:     i32                     // +120 tight active AABB in Q8.8 fine voxels
    gmin_y:     i32                     // +124
    gmin_z:     i32                     // +128
    gmax_x:     i32                     // +132
    gmax_y:     i32                     // +136
    gmax_z:     i32                     // +140
    meshes_arr: u64                     // +144 **EditMesh (for SurfaceRef UV lookup on hit)
    meshes_cnt: u64                     // +152
    err_hits:   u64                     // +160 geometric error probe: total hit pixels
    err_sum_um: u64                     // +168 sum of exact point-to-tri error in micrometers (1e-6 m)
    err_max_um: u64                     // +176 max error in micrometers
    err_le100:  u64                     // +184 count <= 0.1 mm (100 um)
    err_le500:  u64                     // +192 count <= 0.5 mm (500 um)
    err_le2000: u64                     // +200 count <= 2.0 mm (2000 um)
    vn_off:     u32[8]                  // +208..239 per-mesh start offset in vn_p (up to 8 meshes)
    _pad:       u8[16]                  // +240..255
end
assert ExactSdf.SIZE == 256

// ---- Render Target (64 bytes, identical layout to gsdf.SdfRenderTarget!) ----
struct ExactRenderTarget, layout=c
    rgba:    u64                        // +0
    zbuf:    u64                        // +8
    fb_w:    u32                        // +16
    fb_h:    u32                        // +20
    vp_x:    u32                        // +24
    vp_y:    u32                        // +28
    vp_w:    u32                        // +32
    vp_h:    u32                        // +36
    step:    u32                        // +40
    y_start: u32                        // +44
    cam_p:   u64                        // +48
    y_end:   u32                        // +56
    measure: u32                        // +60  1 = record exact 3D point-to-tri geometric error!
end
assert ExactRenderTarget.SIZE == 64

// ---- Contracts ----

contract exact_sdf_init
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract exact_sdf_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract exact_sdf_set_res
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract exact_sdf_begin_build
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

contract exact_sdf_build_zslab
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

contract exact_sdf_finish_build
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract exact_sdf_sample
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract exact_sdf_render_vp
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 2560
    stack_net 0
end

contract _esdf_alloc_brick
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _esdf_sample_vox_dist
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _esdf_sample_vox_rgb
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _esdf_sample_vox_sref
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _esdf_lerp_rgb
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _esdf_pt_tri_exact
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract _esdf_pick_best_sref
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

contract _esdf_sref_shade
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

// Packed frame-local byte offsets
_E1_ABX     = 0
_E1_ABY     = 8
_E1_ABZ     = 16
_E1_ACX     = 24
_E1_ACY     = 32
_E1_ACZ     = 40
_E1_APX     = 48
_E1_APY     = 56
_E1_APZ     = 64
_E1_BPX     = 72
_E1_BPY     = 80
_E1_BPZ     = 88
_E1_CPX     = 96
_E1_CPY     = 104
_E1_CPZ     = 112
_E1_D1      = 120
_E1_D2      = 128
_E1_D3      = 136
_E1_D4      = 144
_E1_D5      = 152
_E1_D6      = 160
_E1_QX      = 168
_E1_QY      = 176
_E1_QZ      = 184
_E1_DONE    = 192
_E1_OUT     = 200
_E1_VQ      = 208
_E1_WQ      = 216

_E2_PA      = 0
_E2_PB      = 24
_E2_PC      = 48
_E2_PV      = 72
_E2_OUT5    = 96    // i64[5]: v_q12, w_q12, dx, dy, dz (40 B)
_E2_MCNT    = 136
_E2_MI      = 144
_E2_MP      = 152
_E2_TI      = 160
_E2_TCNT    = 168
_E2_IX0     = 176
_E2_IX1     = 184
_E2_IY0     = 192
_E2_IY1     = 200
_E2_IZ0     = 208
_E2_IZ1     = 216
_E2_IX      = 224
_E2_IY      = 232
_E2_IZ      = 240
_E2_EX_P    = 248
_E2_CX      = 256
_E2_CY      = 264
_E2_CZ      = 272
_E2_TEX_P   = 280
_E2_TEX_W   = 288
_E2_TEX_H   = 296
_E2_U0      = 304
_E2_U1      = 312
_E2_U2      = 320
_E2_V0      = 328
_E2_V1      = 336
_E2_V2      = 344
_E2_FLATRGB = 352
_E2_NX      = 360
_E2_NY      = 368
_E2_NZ      = 376
_E2_GMIN_X  = 384
_E2_GMIN_Y  = 392
_E2_GMIN_Z  = 400
_E2_GMAX_X  = 408
_E2_GMAX_Y  = 416
_E2_GMAX_Z  = 424
_E2_DNEW    = 432
_E2_VOXOFF  = 440
_E2_TRI_RGB = 448
_E2_FTW     = 456
_E2_FTH     = 464
_E2_ZLO     = 472
_E2_ZHI     = 480
_E2_VNOFF   = 488
_E2_NMAX    = 496

_E3_FX      = 0
_E3_FY      = 8
_E3_FZ      = 16
_E3_C00     = 24
_E3_C10     = 32
_E3_C01     = 40
_E3_C11     = 48
_E3_VX      = 56
_E3_VY      = 64
_E3_VZ      = 72

_E4_GCX     = 0
_E4_GCY     = 8
_E4_GCZ     = 16
_E4_DRX     = 24
_E4_DRY     = 32
_E4_DRZ     = 40
_E4_DUX     = 48
_E4_DUY     = 56
_E4_DUZ     = 64
_E4_RDX     = 72
_E4_RDY     = 80
_E4_RDZ     = 88
_E4_HVW     = 96
_E4_HVH     = 104
_E4_PX      = 112
_E4_PY      = 120
_E4_STEP    = 128
_E4_ROX     = 136
_E4_ROY     = 144
_E4_ROZ     = 152
_E4_GX      = 160
_E4_GY      = 168
_E4_GZ      = 176
_E4_MARCH_T = 184
_E4_HIT     = 192
_E4_NX      = 200
_E4_NY      = 208
_E4_NZ      = 216
_E4_AO      = 224
_E4_COL     = 232
_E4_KSCALE  = 240
_E4_BG_COL  = 248
_E4_YEND    = 256
_E4_PREVD   = 264
_E4_PREVT   = 272
_E4_OUTN    = 280   // i64[3] = 24B for _esdf_sref_shade returned triangle normal Q12

region text

// ---- Lifecycle ----

// exact_sdf_set_res(arg0=*ExactSdf, arg1=dim_n_256_512_1024)
align 4
exact_sdf_set_res:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0
        if a1 == 1024 then
            movi @t0, 1024
            mem32[a0 + ExactSdf.dim_n] = t0:32
            t0 = 128
            mem32[a0 + ExactSdf.dim_b] = t0:32
            t0 = 7
            mem32[a0 + ExactSdf.b_shift] = t0:32
            t0 = 127
            mem32[a0 + ExactSdf.b_mask] = t0:32
            movi @t0, 2097152
            mem32[a0 + ExactSdf.b_total] = t0:32
            t0 = 128
            mem32[a0 + ExactSdf.slab_z] = t0:32
        elseif a1 == 512 then
            movi @t0, 512
            mem32[a0 + ExactSdf.dim_n] = t0:32
            t0 = 64
            mem32[a0 + ExactSdf.dim_b] = t0:32
            t0 = 6
            mem32[a0 + ExactSdf.b_shift] = t0:32
            t0 = 63
            mem32[a0 + ExactSdf.b_mask] = t0:32
            movi @t0, 262144
            mem32[a0 + ExactSdf.b_total] = t0:32
            t0 = 64
            mem32[a0 + ExactSdf.slab_z] = t0:32
        else
            t0 = 256
            mem32[a0 + ExactSdf.dim_n] = t0:32
            t0 = 32
            mem32[a0 + ExactSdf.dim_b] = t0:32
            t0 = 5
            mem32[a0 + ExactSdf.b_shift] = t0:32
            t0 = 31
            mem32[a0 + ExactSdf.b_mask] = t0:32
            movi @t0, 32768
            mem32[a0 + ExactSdf.b_total] = t0:32
            t0 = 32
            mem32[a0 + ExactSdf.slab_z] = t0:32
        end
        ret
    end

// exact_sdf_init(arg0=*ExactSdf, arg1=dim_n_256_512_1024) -> ret0=REGI_OK|err
align 4
exact_sdf_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, align 16
            let g @ abi.s0, dn @ abi.s1
            g = a0
            dn = a1

            a0 = g
            a1 = ExactSdf.SIZE
            invoke mem.zero

            movi @a0, ESDF_MAP_BYTES
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[g + ExactSdf.map_p] = r0
                movi @t0, ESDF_MAP_BYTES
                mem64[g + ExactSdf.map_sz] = t0

                t1 = r0
                movi @t0, ESDF_OFF_DIST
                t1 += t0
                mem64[g + ExactSdf.b_dist_p] = t1
                t1 = r0
                movi @t0, ESDF_OFF_RGB
                t1 += t0
                mem64[g + ExactSdf.b_rgb_p] = t1
                t1 = r0
                movi @t0, ESDF_OFF_SREF
                t1 += t0
                mem64[g + ExactSdf.b_sref_p] = t1
                t1 = r0
                movi @t0, ESDF_OFF_VN
                t1 += t0
                mem64[g + ExactSdf.vn_p] = t1

                a0 = g
                a1 = dn
                invoke exact_sdf_set_res
                t0 = 1                          // default shade_mode = SurfaceRef Exact UV + SDF AO!
                mem32[g + ExactSdf.shade_mode] = t0:32
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

align 4
exact_sdf_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, align 16
            let g @ abi.s0
            g = a0
            a0 = mem64[g + ExactSdf.map_p]
            if a0 ~= 0 then
                a1 = mem64[g + ExactSdf.map_sz]
                invoke linux.munmap
                t0 = 0
                mem64[g + ExactSdf.map_p] = t0
                mem64[g + ExactSdf.b_dist_p] = t0
                mem64[g + ExactSdf.b_rgb_p] = t0
                mem64[g + ExactSdf.b_sref_p] = t0
            end
        end
        ret
    end

// ---- Helper: Fast RGB Lerp ----
align 4
_esdf_lerp_rgb:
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

// ---- Helper: Lock-Free Per-Z-Slab Brick Allocator (4096 bricks/slab * 8 slabs = 32,768 max!) ----
// _esdf_alloc_brick(arg0=*ExactSdf, arg1=bx, arg2=by, arg3=bz, arg4=wid) -> ret0=brick_id|-1
align 4
_esdf_alloc_brick:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        let a4 @ abi.arg4, a5 @ abi.arg5

        // dir_idx = ((bz << b_shift) | by) << b_shift | bx
        a5 = mem32[a0 + ExactSdf.b_shift]
        t0 = a3
        if a5 == 7 then
            t0 <<= 14
            t1 = a2
            t1 <<= 7
        elseif a5 == 6 then
            t0 <<= 12
            t1 = a2
            t1 <<= 6
        else
            t0 <<= 10
            t1 = a2
            t1 <<= 5
        end
        t0 |= t1
        t0 |= a1
        t0 <<= 2

        a3 = a0                                 // save grid_p across r0 (=x0 on aapcs64)
        a5 = mem64[a3 + ExactSdf.map_p]
        r0 = mem32[a5 + t0]
        movi @t1, 0xFFFFFFFF
        if r0 == t1 then
            a1 = a4
            a1 <<= 6
            movi @a2, ESDF_OFF_SLAB
            a1 += a2
            a1 += a5
            r0 = mem64[a1 + 0]
            movi @t1, 4096
            if r0 >=u t1 then
                r0 = -1
            else
                t1 = r0
                t1 += 1
                mem64[a1 + 0] = t1
                a4 <<= 12                               // wid * 4096
                r0 += a4
                mem32[a5 + t0] = r0:32

                // Init dist[512] = 0x7FFF (ESDF_UNSET), sref[512] = 0xFFFFFFFF, rgb[512] = 0x00B8C0C8
                a1 = r0
                a1 <<= 10
                a2 = mem64[a3 + ExactSdf.b_dist_p]
                a2 += a1
                movi @a4, 0x7FFF7FFF7FFF7FFF
                t0 = 0
                while t0 <u 1024 do
                    mem64[a2 + t0] = a4
                    t0 += 8
                end
                a1 = r0
                a1 <<= 11
                a2 = mem64[a3 + ExactSdf.b_sref_p]
                a2 += a1
                a5 = mem64[a3 + ExactSdf.b_rgb_p]
                a5 += a1
                a4 = -1
                movi @t1, 0x00B8C0C800B8C0C8
                t0 = 0
                while t0 <u 2048 do
                    mem64[a2 + t0] = a4
                    mem64[a5 + t0] = t1
                    t0 += 8
                end
            end
        end
        ret
    end

// ---- Helper: Exact 7-Region Voronoi Closest-Point-on-Triangle (Q6.6 with >>10 -> safe up to 1024^3!) ----
// _esdf_pt_tri_exact(arg0=*i64 p[3], arg1=*i64 a[3], arg2=*i64 b[3], arg3=*i64 c[3], arg4=*i64 out5) -> ret0=dist2
// out5 = [v_q12, w_q12, P.x - Q.x, P.y - Q.y, P.z - Q.z]
align 4
_esdf_pt_tri_exact:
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
            mem64[stack + frame.s + _E1_OUT] = a4
            t0 = 0
            mem64[stack + frame.s + _E1_DONE] = t0
            mem64[stack + frame.s + _E1_VQ] = t0
            mem64[stack + frame.s + _E1_WQ] = t0

            t0 = mem64[pbp + 0]
            t1 = mem64[ap + 0]
            t0 -= t1
            mem64[stack + frame.s + _E1_ABX] = t0
            t0 = mem64[pbp + 8]
            t1 = mem64[ap + 8]
            t0 -= t1
            mem64[stack + frame.s + _E1_ABY] = t0
            t0 = mem64[pbp + 16]
            t1 = mem64[ap + 16]
            t0 -= t1
            mem64[stack + frame.s + _E1_ABZ] = t0
            t0 = mem64[cp + 0]
            t1 = mem64[ap + 0]
            t0 -= t1
            mem64[stack + frame.s + _E1_ACX] = t0
            t0 = mem64[cp + 8]
            t1 = mem64[ap + 8]
            t0 -= t1
            mem64[stack + frame.s + _E1_ACY] = t0
            t0 = mem64[cp + 16]
            t1 = mem64[ap + 16]
            t0 -= t1
            mem64[stack + frame.s + _E1_ACZ] = t0
            t0 = mem64[pp + 0]
            t1 = mem64[ap + 0]
            t0 -= t1
            mem64[stack + frame.s + _E1_APX] = t0
            t0 = mem64[pp + 8]
            t1 = mem64[ap + 8]
            t0 -= t1
            mem64[stack + frame.s + _E1_APY] = t0
            t0 = mem64[pp + 16]
            t1 = mem64[ap + 16]
            t0 -= t1
            mem64[stack + frame.s + _E1_APZ] = t0

            // Shift >> 10 so even 1024-voxel triangles never overflow va*4096!
            a0 = mem64[stack + frame.s + _E1_ABX]
            a1 = mem64[stack + frame.s + _E1_APX]
            a0 *= a1
            t0 = mem64[stack + frame.s + _E1_ABY]
            t1 = mem64[stack + frame.s + _E1_APY]
            t0 *= t1
            a0 += t0
            t0 = mem64[stack + frame.s + _E1_ABZ]
            t1 = mem64[stack + frame.s + _E1_APZ]
            t0 *= t1
            a0 += t0
            if_arch aarch64
            asr @a0, @a0, 10
            elseif_arch x86_64
            sar @a0, 10
            end
            mem64[stack + frame.s + _E1_D1] = a0

            a0 = mem64[stack + frame.s + _E1_ACX]
            a1 = mem64[stack + frame.s + _E1_APX]
            a0 *= a1
            t0 = mem64[stack + frame.s + _E1_ACY]
            t1 = mem64[stack + frame.s + _E1_APY]
            t0 *= t1
            a0 += t0
            t0 = mem64[stack + frame.s + _E1_ACZ]
            t1 = mem64[stack + frame.s + _E1_APZ]
            t0 *= t1
            a0 += t0
            if_arch aarch64
            asr @a0, @a0, 10
            elseif_arch x86_64
            sar @a0, 10
            end
            mem64[stack + frame.s + _E1_D2] = a0

            t0 = mem64[stack + frame.s + _E1_D1]
            t1 = mem64[stack + frame.s + _E1_D2]
            if t0 <=s 0 then
                if t1 <=s 0 then
                    t0 = mem64[ap + 0]
                    mem64[stack + frame.s + _E1_QX] = t0
                    t0 = mem64[ap + 8]
                    mem64[stack + frame.s + _E1_QY] = t0
                    t0 = mem64[ap + 16]
                    mem64[stack + frame.s + _E1_QZ] = t0
                    t0 = 1
                    mem64[stack + frame.s + _E1_DONE] = t0
                end
            end

            t0 = mem64[stack + frame.s + _E1_DONE]
            if t0 == 0 then
                t0 = mem64[pp + 0]
                t1 = mem64[pbp + 0]
                t0 -= t1
                mem64[stack + frame.s + _E1_BPX] = t0
                t0 = mem64[pp + 8]
                t1 = mem64[pbp + 8]
                t0 -= t1
                mem64[stack + frame.s + _E1_BPY] = t0
                t0 = mem64[pp + 16]
                t1 = mem64[pbp + 16]
                t0 -= t1
                mem64[stack + frame.s + _E1_BPZ] = t0

                a0 = mem64[stack + frame.s + _E1_ABX]
                a1 = mem64[stack + frame.s + _E1_BPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_ABY]
                t1 = mem64[stack + frame.s + _E1_BPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _E1_ABZ]
                t1 = mem64[stack + frame.s + _E1_BPZ]
                t0 *= t1
                a0 += t0
                if_arch aarch64
                asr @a0, @a0, 10
                elseif_arch x86_64
                sar @a0, 10
                end
                mem64[stack + frame.s + _E1_D3] = a0

                a0 = mem64[stack + frame.s + _E1_ACX]
                a1 = mem64[stack + frame.s + _E1_BPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_ACY]
                t1 = mem64[stack + frame.s + _E1_BPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _E1_ACZ]
                t1 = mem64[stack + frame.s + _E1_BPZ]
                t0 *= t1
                a0 += t0
                if_arch aarch64
                asr @a0, @a0, 10
                elseif_arch x86_64
                sar @a0, 10
                end
                mem64[stack + frame.s + _E1_D4] = a0

                t0 = mem64[stack + frame.s + _E1_D3]
                t1 = mem64[stack + frame.s + _E1_D4]
                if t0 >=s 0 then
                    if t1 <=s t0 then
                        t0 = mem64[pbp + 0]
                        mem64[stack + frame.s + _E1_QX] = t0
                        t0 = mem64[pbp + 8]
                        mem64[stack + frame.s + _E1_QY] = t0
                        t0 = mem64[pbp + 16]
                        mem64[stack + frame.s + _E1_QZ] = t0
                        movi @t0, 4096
                        mem64[stack + frame.s + _E1_VQ] = t0
                        t0 = 1
                        mem64[stack + frame.s + _E1_DONE] = t0
                    end
                end
            end

            t0 = mem64[stack + frame.s + _E1_DONE]
            if t0 == 0 then
                a0 = mem64[stack + frame.s + _E1_D1]
                a1 = mem64[stack + frame.s + _E1_D4]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_D3]
                t1 = mem64[stack + frame.s + _E1_D2]
                t0 *= t1
                a0 -= t0
                if a0 <=s 0 then
                    t0 = mem64[stack + frame.s + _E1_D1]
                    t1 = mem64[stack + frame.s + _E1_D3]
                    if t0 >=s 0 then
                        if t1 <=s 0 then
                            a1 = t0
                            a1 -= t1
                            if a1 >s 0 then
                                a0 = t0
                                a0 <<= 12
                                invoke mops.div_s64_checked
                                a2 = r0
                                mem64[stack + frame.s + _E1_VQ] = a2
                                a0 = mem64[stack + frame.s + _E1_ABX]
                                a0 *= a2
                                if_arch aarch64
                                asr @a0, @a0, 12
                                elseif_arch x86_64
                                sar @a0, 12
                                end
                                t0 = mem64[ap + 0]
                                t0 += a0
                                mem64[stack + frame.s + _E1_QX] = t0
                                a0 = mem64[stack + frame.s + _E1_ABY]
                                a0 *= a2
                                if_arch aarch64
                                asr @a0, @a0, 12
                                elseif_arch x86_64
                                sar @a0, 12
                                end
                                t0 = mem64[ap + 8]
                                t0 += a0
                                mem64[stack + frame.s + _E1_QY] = t0
                                a0 = mem64[stack + frame.s + _E1_ABZ]
                                a0 *= a2
                                if_arch aarch64
                                asr @a0, @a0, 12
                                elseif_arch x86_64
                                sar @a0, 12
                                end
                                t0 = mem64[ap + 16]
                                t0 += a0
                                mem64[stack + frame.s + _E1_QZ] = t0
                                t0 = 1
                                mem64[stack + frame.s + _E1_DONE] = t0
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.s + _E1_DONE]
            if t0 == 0 then
                t0 = mem64[pp + 0]
                t1 = mem64[cp + 0]
                t0 -= t1
                mem64[stack + frame.s + _E1_CPX] = t0
                t0 = mem64[pp + 8]
                t1 = mem64[cp + 8]
                t0 -= t1
                mem64[stack + frame.s + _E1_CPY] = t0
                t0 = mem64[pp + 16]
                t1 = mem64[cp + 16]
                t0 -= t1
                mem64[stack + frame.s + _E1_CPZ] = t0

                a0 = mem64[stack + frame.s + _E1_ABX]
                a1 = mem64[stack + frame.s + _E1_CPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_ABY]
                t1 = mem64[stack + frame.s + _E1_CPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _E1_ABZ]
                t1 = mem64[stack + frame.s + _E1_CPZ]
                t0 *= t1
                a0 += t0
                if_arch aarch64
                asr @a0, @a0, 10
                elseif_arch x86_64
                sar @a0, 10
                end
                mem64[stack + frame.s + _E1_D5] = a0

                a0 = mem64[stack + frame.s + _E1_ACX]
                a1 = mem64[stack + frame.s + _E1_CPX]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_ACY]
                t1 = mem64[stack + frame.s + _E1_CPY]
                t0 *= t1
                a0 += t0
                t0 = mem64[stack + frame.s + _E1_ACZ]
                t1 = mem64[stack + frame.s + _E1_CPZ]
                t0 *= t1
                a0 += t0
                if_arch aarch64
                asr @a0, @a0, 10
                elseif_arch x86_64
                sar @a0, 10
                end
                mem64[stack + frame.s + _E1_D6] = a0

                t0 = mem64[stack + frame.s + _E1_D6]
                t1 = mem64[stack + frame.s + _E1_D5]
                if t0 >=s 0 then
                    if t1 <=s t0 then
                        t0 = mem64[cp + 0]
                        mem64[stack + frame.s + _E1_QX] = t0
                        t0 = mem64[cp + 8]
                        mem64[stack + frame.s + _E1_QY] = t0
                        t0 = mem64[cp + 16]
                        mem64[stack + frame.s + _E1_QZ] = t0
                        movi @t0, 4096
                        mem64[stack + frame.s + _E1_WQ] = t0
                        t0 = 1
                        mem64[stack + frame.s + _E1_DONE] = t0
                    end
                end
            end

            t0 = mem64[stack + frame.s + _E1_DONE]
            if t0 == 0 then
                a0 = mem64[stack + frame.s + _E1_D5]
                a1 = mem64[stack + frame.s + _E1_D2]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_D1]
                t1 = mem64[stack + frame.s + _E1_D6]
                t0 *= t1
                a0 -= t0
                if a0 <=s 0 then
                    t0 = mem64[stack + frame.s + _E1_D2]
                    t1 = mem64[stack + frame.s + _E1_D6]
                    if t0 >=s 0 then
                        if t1 <=s 0 then
                            a1 = t0
                            a1 -= t1
                            if a1 >s 0 then
                                a0 = t0
                                a0 <<= 12
                                invoke mops.div_s64_checked
                                a2 = r0
                                mem64[stack + frame.s + _E1_WQ] = a2
                                a0 = mem64[stack + frame.s + _E1_ACX]
                                a0 *= a2
                                if_arch aarch64
                                asr @a0, @a0, 12
                                elseif_arch x86_64
                                sar @a0, 12
                                end
                                t0 = mem64[ap + 0]
                                t0 += a0
                                mem64[stack + frame.s + _E1_QX] = t0
                                a0 = mem64[stack + frame.s + _E1_ACY]
                                a0 *= a2
                                if_arch aarch64
                                asr @a0, @a0, 12
                                elseif_arch x86_64
                                sar @a0, 12
                                end
                                t0 = mem64[ap + 8]
                                t0 += a0
                                mem64[stack + frame.s + _E1_QY] = t0
                                a0 = mem64[stack + frame.s + _E1_ACZ]
                                a0 *= a2
                                if_arch aarch64
                                asr @a0, @a0, 12
                                elseif_arch x86_64
                                sar @a0, 12
                                end
                                t0 = mem64[ap + 16]
                                t0 += a0
                                mem64[stack + frame.s + _E1_QZ] = t0
                                t0 = 1
                                mem64[stack + frame.s + _E1_DONE] = t0
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.s + _E1_DONE]
            if t0 == 0 then
                a0 = mem64[stack + frame.s + _E1_D3]
                a1 = mem64[stack + frame.s + _E1_D6]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_D5]
                t1 = mem64[stack + frame.s + _E1_D4]
                t0 *= t1
                a0 -= t0
                if a0 <=s 0 then
                    t0 = mem64[stack + frame.s + _E1_D4]
                    t1 = mem64[stack + frame.s + _E1_D3]
                    t0 -= t1
                    a2 = mem64[stack + frame.s + _E1_D5]
                    a3 = mem64[stack + frame.s + _E1_D6]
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
                                mem64[stack + frame.s + _E1_WQ] = a2
                                movi @t0, 4096
                                t0 -= a2
                                mem64[stack + frame.s + _E1_VQ] = t0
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
                                mem64[stack + frame.s + _E1_QX] = t0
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
                                mem64[stack + frame.s + _E1_QY] = t0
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
                                mem64[stack + frame.s + _E1_QZ] = t0
                                t0 = 1
                                mem64[stack + frame.s + _E1_DONE] = t0
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.s + _E1_DONE]
            if t0 == 0 then
                a0 = mem64[stack + frame.s + _E1_D3]
                a1 = mem64[stack + frame.s + _E1_D6]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_D5]
                t1 = mem64[stack + frame.s + _E1_D4]
                t0 *= t1
                a0 -= t0
                a2 = a0
                a0 = mem64[stack + frame.s + _E1_D5]
                a1 = mem64[stack + frame.s + _E1_D2]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_D1]
                t1 = mem64[stack + frame.s + _E1_D6]
                t0 *= t1
                a0 -= t0
                a3 = a0
                a0 = mem64[stack + frame.s + _E1_D1]
                a1 = mem64[stack + frame.s + _E1_D4]
                a0 *= a1
                t0 = mem64[stack + frame.s + _E1_D3]
                t1 = mem64[stack + frame.s + _E1_D2]
                t0 *= t1
                a0 -= t0
                a1 = a2
                a1 += a3
                a1 += a0
                if a1 >s 0 then
                    mem64[stack + frame.s + _E1_CPX] = a0
                    mem64[stack + frame.s + _E1_CPY] = a1
                    a0 = a3
                    a0 <<= 12
                    invoke mops.div_s64_checked
                    mem64[stack + frame.s + _E1_VQ] = r0
                    a0 = mem64[stack + frame.s + _E1_CPX]
                    a0 <<= 12
                    a1 = mem64[stack + frame.s + _E1_CPY]
                    invoke mops.div_s64_checked
                    mem64[stack + frame.s + _E1_WQ] = r0
                    a2 = mem64[stack + frame.s + _E1_VQ]
                    a3 = mem64[stack + frame.s + _E1_WQ]
                    a0 = mem64[stack + frame.s + _E1_ABX]
                    a0 *= a2
                    t0 = mem64[stack + frame.s + _E1_ACX]
                    t0 *= a3
                    a0 += t0
                    if_arch aarch64
                    asr @a0, @a0, 12
                    elseif_arch x86_64
                    sar @a0, 12
                    end
                    t0 = mem64[ap + 0]
                    t0 += a0
                    mem64[stack + frame.s + _E1_QX] = t0
                    a0 = mem64[stack + frame.s + _E1_ABY]
                    a0 *= a2
                    t0 = mem64[stack + frame.s + _E1_ACY]
                    t0 *= a3
                    a0 += t0
                    if_arch aarch64
                    asr @a0, @a0, 12
                    elseif_arch x86_64
                    sar @a0, 12
                    end
                    t0 = mem64[ap + 8]
                    t0 += a0
                    mem64[stack + frame.s + _E1_QY] = t0
                    a0 = mem64[stack + frame.s + _E1_ABZ]
                    a0 *= a2
                    t0 = mem64[stack + frame.s + _E1_ACZ]
                    t0 *= a3
                    a0 += t0
                    if_arch aarch64
                    asr @a0, @a0, 12
                    elseif_arch x86_64
                    sar @a0, 12
                    end
                    t0 = mem64[ap + 16]
                    t0 += a0
                    mem64[stack + frame.s + _E1_QZ] = t0
                else
                    t0 = mem64[ap + 0]
                    mem64[stack + frame.s + _E1_QX] = t0
                    t0 = mem64[ap + 8]
                    mem64[stack + frame.s + _E1_QY] = t0
                    t0 = mem64[ap + 16]
                    mem64[stack + frame.s + _E1_QZ] = t0
                end
            end

            // Write out [v_q12, w_q12, dx, dy, dz] & return d2
            a1 = mem64[stack + frame.s + _E1_OUT]
            t0 = mem64[stack + frame.s + _E1_VQ]
            mem64[a1 + 0] = t0
            t0 = mem64[stack + frame.s + _E1_WQ]
            mem64[a1 + 8] = t0
            t0 = mem64[pp + 0]
            t1 = mem64[stack + frame.s + _E1_QX]
            t0 -= t1
            mem64[a1 + 16] = t0
            t0 *= t0
            r0 = t0
            t0 = mem64[pp + 8]
            t1 = mem64[stack + frame.s + _E1_QY]
            t0 -= t1
            mem64[a1 + 24] = t0
            t0 *= t0
            r0 += t0
            t0 = mem64[pp + 16]
            t1 = mem64[stack + frame.s + _E1_QZ]
            t0 -= t1
            mem64[a1 + 32] = t0
            t0 *= t0
            r0 += t0
        end
        ret
    end

// ---- Phase 0: Bounds, Clear B^3 Dir, & Compute Area-Weighted Vertex Pseudonormals (~0.3 ms) ----
// exact_sdf_begin_build(arg0=*ExactSdf, arg1=**EditMesh arr, arg2=mcnt, arg3=*MeshInvariants scene_inv) -> ret0=REGI_OK|err
align 4
exact_sdf_begin_build:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(s: u8[144]), align 16
            let g @ abi.s0, arr @ abi.s1, inv @ abi.s2, mi @ abi.s3, ti @ abi.s4
            g = a0
            arr = a1
            mem64[stack + frame.s + 0] = a2             // mcnt
            inv = a3
            mem64[g + ExactSdf.meshes_arr] = arr
            mem64[g + ExactSdf.meshes_cnt] = a2

            t0 = mem64[g + ExactSdf.b_dist_p]
            if t0 == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                // 1. Fit tight cubic bounds (6% padding) to N^3
                a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_sub
                mem64[stack + frame.s + 8] = r0
                a0 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.s + 8]
                invoke fm.f64_max
                mem64[stack + frame.s + 8] = r0
                a0 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.s + 8]
                invoke fm.f64_max
                a0 := r0
                movi @a1, 0x3F1A36E2EB1C432D
                invoke fm.f64_max
                a0 := r0
                movi @a1, 0x3FF0F5C28F5C28F6
                invoke fm.f64_mul    // * 1.06 tight fit!
                mem64[stack + frame.s + 8] = r0

                a0 = mem32[g + ExactSdf.dim_n]
                invoke fm.i64_to_f64
                mem64[stack + frame.s + 16] = r0    // f64(N)
                a1 = r0
                a0 = mem64[stack + frame.s + 8]
                invoke fm.f64_div
                mem64[g + ExactSdf.cell] = r0
                a0 = mem64[stack + frame.s + 16]
                a1 = mem64[stack + frame.s + 8]
                invoke fm.f64_div
                mem64[g + ExactSdf.inv_cell] = r0

                a0 = mem64[stack + frame.s + 8]
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                mem64[stack + frame.s + 8] = r0
                a0 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_add
                a0 := r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.s + 8]
                invoke fm.f64_sub
                mem64[g + ExactSdf.ox] = r0
                a0 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_add
                a0 := r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.s + 8]
                invoke fm.f64_sub
                mem64[g + ExactSdf.oy] = r0
                a0 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
                a1 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_add
                a0 := r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.s + 8]
                invoke fm.f64_sub
                mem64[g + ExactSdf.oz] = r0

                // 2. Clear active B^3 brick directory to -1
                a0 = mem64[g + ExactSdf.map_p]
                t1 = mem32[g + ExactSdf.b_total]
                t1 <<= 2
                t0 = 0
                a1 = -1
                while t0 <u t1 do
                    mem64[a0 + t0] = a1
                    t0 += 8
                end

                // Reset 8 per-slab states
                movi @t0, ESDF_OFF_SLAB
                a0 += t0
                t0 = 0
                while t0 <u 8 do
                    a1 = t0
                    a1 <<= 6
                    a1 += a0
                    t1 = 0
                    mem64[a1 + 0] = t1
                    t1 = mem32[g + ExactSdf.dim_n]
                    t1 -= 2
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
                mem32[g + ExactSdf.brick_cnt] = t0:32
                mem64[g + ExactSdf.err_hits] = t0
                mem64[g + ExactSdf.err_sum_um] = t0
                mem64[g + ExactSdf.err_max_um] = t0
                mem64[g + ExactSdf.err_le100] = t0
                mem64[g + ExactSdf.err_le500] = t0
                mem64[g + ExactSdf.err_le2000] = t0

                // 3. Accumulate Area-Weighted Vertex Pseudonormals (Q12) in vn_p for exact Bærentzen-Aanæs sign!
                t0 = 0
                mem64[stack + frame.s + 24] = t0        // running vn vertex offset
                mi = 0
                t1 = mem64[stack + frame.s + 0]
                while mi <u t1 do
                    // Record vn_off[mi]
                    t0 = mem64[stack + frame.s + 24]
                    if mi <u 8 then
                        a0 = mi
                        a0 <<= 2
                        a0 += g
                        a0 += ExactSdf.vn_off
                        mem32[a0] = t0:32
                    end
                    a0 = mi
                    a0 <<= 3
                    a0 = mem64[arr + a0]
                    mem64[stack + frame.s + 32] = a0    // mp
                    a1 = mem32[a0 + abi0.EditMesh.vert_count]
                    t1 = t0
                    t1 += a1
                    movi @a2, 65536
                    if t1 <=u a2 then
                        // Zero vn_p[t0 .. t0+vcnt) (16 bytes per vertex)
                        a0 = mem64[g + ExactSdf.vn_p]
                        a2 = t0
                        a2 <<= 4
                        a0 += a2
                        a1 <<= 4
                        invoke mem.zero

                        // Loop over triangles & add unit face normal (Q12) to its 3 vertices!
                        ti = 0
                        a0 = mem64[stack + frame.s + 32]
                        t1 = mem32[a0 + abi0.EditMesh.tri_count]
                        mem64[stack + frame.s + 40] = t1
                        while ti <u t1 do
                            a0 = mem64[stack + frame.s + 32]
                            a1 = ti
                            a1 <<= 2
                            a2 = mem64[a0 + abi0.EditMesh.tris_i0]
                            a3 = mem32[a2 + a1]
                            mem64[stack + frame.s + 48] = a3
                            a2 = mem64[a0 + abi0.EditMesh.tris_i1]
                            a3 = mem32[a2 + a1]
                            mem64[stack + frame.s + 56] = a3
                            a2 = mem64[a0 + abi0.EditMesh.tris_i2]
                            a3 = mem32[a2 + a1]
                            mem64[stack + frame.s + 64] = a3

                            // e1 = B - A at s+72 (24B), e2 = C - A at s+96 (24B), nrm at s+120 (24B)
                            a2 = mem64[stack + frame.s + 48]
                            // e1 = B - A at s+72 (24B), e2 = C - A at s+96 (24B), nrm at s+120 (24B)
                            a0 = mem64[stack + frame.s + 32]
                            a2 = mem64[stack + frame.s + 48]
                            a2 <<= 3
                            a3 = mem64[stack + frame.s + 56]
                            a3 <<= 3
                            a1 = mem64[a0 + abi0.EditMesh.verts_x]
                            a0 = mem64[a1 + a3]
                            a1 = mem64[a1 + a2]
                            invoke fm.f64_sub
                            mem64[stack + frame.s + 72] = r0

                            a0 = mem64[stack + frame.s + 32]
                            a2 = mem64[stack + frame.s + 48]
                            a2 <<= 3
                            a3 = mem64[stack + frame.s + 56]
                            a3 <<= 3
                            a1 = mem64[a0 + abi0.EditMesh.verts_y]
                            a0 = mem64[a1 + a3]
                            a1 = mem64[a1 + a2]
                            invoke fm.f64_sub
                            mem64[stack + frame.s + 80] = r0

                            a0 = mem64[stack + frame.s + 32]
                            a2 = mem64[stack + frame.s + 48]
                            a2 <<= 3
                            a3 = mem64[stack + frame.s + 56]
                            a3 <<= 3
                            a1 = mem64[a0 + abi0.EditMesh.verts_z]
                            a0 = mem64[a1 + a3]
                            a1 = mem64[a1 + a2]
                            invoke fm.f64_sub
                            mem64[stack + frame.s + 88] = r0

                            a0 = mem64[stack + frame.s + 32]
                            a2 = mem64[stack + frame.s + 48]
                            a2 <<= 3
                            a3 = mem64[stack + frame.s + 64]
                            a3 <<= 3
                            a1 = mem64[a0 + abi0.EditMesh.verts_x]
                            a0 = mem64[a1 + a3]
                            a1 = mem64[a1 + a2]
                            invoke fm.f64_sub
                            mem64[stack + frame.s + 96] = r0

                            a0 = mem64[stack + frame.s + 32]
                            a2 = mem64[stack + frame.s + 48]
                            a2 <<= 3
                            a3 = mem64[stack + frame.s + 64]
                            a3 <<= 3
                            a1 = mem64[a0 + abi0.EditMesh.verts_y]
                            a0 = mem64[a1 + a3]
                            a1 = mem64[a1 + a2]
                            invoke fm.f64_sub
                            mem64[stack + frame.s + 104] = r0

                            a0 = mem64[stack + frame.s + 32]
                            a2 = mem64[stack + frame.s + 48]
                            a2 <<= 3
                            a3 = mem64[stack + frame.s + 64]
                            a3 <<= 3
                            a1 = mem64[a0 + abi0.EditMesh.verts_z]
                            a0 = mem64[a1 + a3]
                            a1 = mem64[a1 + a2]
                            invoke fm.f64_sub
                            mem64[stack + frame.s + 112] = r0

                            addr_stack @a0, frame.s
                            a0 += 72
                            addr_stack @a1, frame.s
                            a1 += 96
                            addr_stack @a2, frame.s
                            a2 += 120
                            invoke fm.vec3_cross
                            addr_stack @a0, frame.s
                            a0 += 120
                            addr_stack @a1, frame.s
                            a1 += 120
                            invoke fm.vec3_norm

                            // Convert unit normal -> Q12 i64 in s+72, s+80, s+88
                            a0 = mem64[stack + frame.s + 120]
                            movi @a1, 0x40B0000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 72] = r0
                            a0 = mem64[stack + frame.s + 128]
                            movi @a1, 0x40B0000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 80] = r0
                            a0 = mem64[stack + frame.s + 136]
                            movi @a1, 0x40B0000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 88] = r0

                            // Add to all 3 vertices (i0, i1, i2)
                            a3 = mem64[g + ExactSdf.vn_p]
                            a2 = mem64[stack + frame.s + 24]
                            // v0
                            a0 = mem64[stack + frame.s + 48]
                            a0 += a2
                            a0 <<= 4
                            a0 += a3
                            t0 = mem32[a0 + 0]
                            t0 <<= 32
                            if_arch aarch64
                            asr @t0, @t0, 32
                            elseif_arch x86_64
                            sar @t0, 32
                            end
                            t1 = mem64[stack + frame.s + 72]
                            t0 += t1
                            mem32[a0 + 0] = t0:32
                            t0 = mem32[a0 + 4]
                            t0 <<= 32
                            if_arch aarch64
                            asr @t0, @t0, 32
                            elseif_arch x86_64
                            sar @t0, 32
                            end
                            t1 = mem64[stack + frame.s + 80]
                            t0 += t1
                            mem32[a0 + 4] = t0:32
                            t0 = mem32[a0 + 8]
                            t0 <<= 32
                            if_arch aarch64
                            asr @t0, @t0, 32
                            elseif_arch x86_64
                            sar @t0, 32
                            end
                            t1 = mem64[stack + frame.s + 88]
                            t0 += t1
                            mem32[a0 + 8] = t0:32
                            // v1
                            a0 = mem64[stack + frame.s + 56]
                            a0 += a2
                            a0 <<= 4
                            a0 += a3
                            t0 = mem32[a0 + 0]
                            t0 <<= 32
                            if_arch aarch64
                            asr @t0, @t0, 32
                            elseif_arch x86_64
                            sar @t0, 32
                            end
                            t1 = mem64[stack + frame.s + 72]
                            t0 += t1
                            mem32[a0 + 0] = t0:32
                            t0 = mem32[a0 + 4]
                            t0 <<= 32
                            if_arch aarch64
                            asr @t0, @t0, 32
                            elseif_arch x86_64
                            sar @t0, 32
                            end
                            t1 = mem64[stack + frame.s + 80]
                            t0 += t1
                            mem32[a0 + 4] = t0:32
                            t0 = mem32[a0 + 8]
                            t0 <<= 32
                            if_arch aarch64
                            asr @t0, @t0, 32
                            elseif_arch x86_64
                            sar @t0, 32
                            end
                            t1 = mem64[stack + frame.s + 88]
                            t0 += t1
                            mem32[a0 + 8] = t0:32
                            // v2
                            a0 = mem64[stack + frame.s + 64]
                            a0 += a2
                            a0 <<= 4
                            a0 += a3
                            t0 = mem32[a0 + 0]
                            t0 <<= 32
                            if_arch aarch64
                            asr @t0, @t0, 32
                            elseif_arch x86_64
                            sar @t0, 32
                            end
                            t1 = mem64[stack + frame.s + 72]
                            t0 += t1
                            mem32[a0 + 0] = t0:32
                            t0 = mem32[a0 + 4]
                            t0 <<= 32
                            if_arch aarch64
                            asr @t0, @t0, 32
                            elseif_arch x86_64
                            sar @t0, 32
                            end
                            t1 = mem64[stack + frame.s + 80]
                            t0 += t1
                            mem32[a0 + 4] = t0:32
                            t0 = mem32[a0 + 8]
                            t0 <<= 32
                            if_arch aarch64
                            asr @t0, @t0, 32
                            elseif_arch x86_64
                            sar @t0, 32
                            end
                            t1 = mem64[stack + frame.s + 88]
                            t0 += t1
                            mem32[a0 + 8] = t0:32

                            ti += 1
                            t1 = mem64[stack + frame.s + 40]
                        end

                        a0 = mem64[stack + frame.s + 32]
                        t0 = mem64[stack + frame.s + 24]
                        t1 = mem32[a0 + abi0.EditMesh.vert_count]
                        t0 += t1
                        mem64[stack + frame.s + 24] = t0
                    end
                    mi += 1
                    t1 = mem64[stack + frame.s + 0]
                end
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Phase 1 (8-Way Lock-Free Parallel!): Zero-Inflation True-Signed Z-Slab Voxelizer + SurfaceRef ----
align 4
exact_sdf_build_zslab:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(s: u8[512]), align 16
            let g @ abi.s0, arr @ abi.s1, wid @ abi.s2, bdist @ abi.s3, bsref @ abi.s4
            g = a0
            arr = a1
            mem64[stack + frame.s + _E2_MCNT] = a2
            wid = a3
            bdist = mem64[g + ExactSdf.b_dist_p]
            bsref = mem64[g + ExactSdf.b_sref_p]

            if bdist ~= 0 then
                t0 = mem32[g + ExactSdf.dim_n]
                t0 -= 2
                mem64[stack + frame.s + _E2_NMAX] = t0
                t1 = mem32[g + ExactSdf.slab_z]
                a0 = wid
                a0 *= t1
                if a0 <s 1 then
                    a0 = 1
                end
                mem64[stack + frame.s + _E2_ZLO] = a0
                a0 = wid
                a0 += 1
                a0 *= t1
                a0 -= 1
                if a0 >s t0 then
                    a0 = t0
                end
                mem64[stack + frame.s + _E2_ZHI] = a0

                mem64[stack + frame.s + _E2_GMIN_X] = t0
                mem64[stack + frame.s + _E2_GMIN_Y] = t0
                mem64[stack + frame.s + _E2_GMIN_Z] = t0
                t0 = 1
                mem64[stack + frame.s + _E2_GMAX_X] = t0
                mem64[stack + frame.s + _E2_GMAX_Y] = t0
                mem64[stack + frame.s + _E2_GMAX_Z] = t0

                t0 = 0
                mem64[stack + frame.s + _E2_MI] = t0
                t1 = mem64[stack + frame.s + _E2_MCNT]
                while t0 <u t1 do
                    a0 = t0
                    a0 <<= 3
                    a0 = mem64[arr + a0]
                    mem64[stack + frame.s + _E2_MP] = a0
                    a1 = 0
                    if t0 <u 8 then
                        a2 = t0
                        a2 <<= 2
                        a2 += g
                        a2 += ExactSdf.vn_off
                        a1 = mem32[a2]
                    end
                    mem64[stack + frame.s + _E2_VNOFF] = a1

                    t0 = 0
                    mem64[stack + frame.s + _E2_EX_P] = t0
                    t0 = mem32[a0 + abi0.EditMesh.flags]
                    t0 &= abi0.MESH_FLAG_HAS_EXTRA
                    if t0 ~= 0 then
                        t0 = mem64[a0 + abi0.EditMesh.name_off]
                    mem64[stack + frame.s + _E2_EX_P] = t0
                    end
                    t0 = mem32[a0 + abi0.EditMesh.mat_rgba]
                    t0 &= 0x00FFFFFF
                    mem64[stack + frame.s + _E2_FLATRGB] = t0

                    t0 = mem32[a0 + abi0.EditMesh.tri_count]
                    mem64[stack + frame.s + _E2_TCNT] = t0
                    t0 = 0
                    mem64[stack + frame.s + _E2_TI] = t0
                    t1 = mem64[stack + frame.s + _E2_TCNT]
                    while t0 <u t1 do
                        a0 = mem64[stack + frame.s + _E2_MP]
                        a1 = t0
                        a1 <<= 2
                        a2 = mem64[a0 + abi0.EditMesh.tris_i0]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + _E2_CX] = a3
                        a2 = mem64[a0 + abi0.EditMesh.tris_i1]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + _E2_CY] = a3
                        a2 = mem64[a0 + abi0.EditMesh.tris_i2]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + _E2_CZ] = a3

                        // FAST Z-SLAB EARLY REJECT (pad = 2 fine voxels so d=0 crossing always has clean +/-2 neighbors!)
                        a2 = mem64[stack + frame.s + _E2_MP]
                        a3 = mem64[stack + frame.s + _E2_CX]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _E2_PA + 16] = r0

                        a2 = mem64[stack + frame.s + _E2_MP]
                        a3 = mem64[stack + frame.s + _E2_CY]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _E2_PB + 16] = r0

                        a2 = mem64[stack + frame.s + _E2_MP]
                        a3 = mem64[stack + frame.s + _E2_CZ]
                        a3 <<= 3
                        a0 = mem64[a2 + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + _E2_PC + 16] = r0

                        t0 = mem64[stack + frame.s + _E2_PA + 16]
                        t1 = mem64[stack + frame.s + _E2_PB + 16]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _E2_PC + 16]
                        if t1 <s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                        asr @t0, @t0, 6
                        elseif_arch x86_64
                        sar @t0, 6
                        end
                        t0 -= 2
                        a0 = t0    // tri_iz0

                        t0 = mem64[stack + frame.s + _E2_PA + 16]
                        t1 = mem64[stack + frame.s + _E2_PB + 16]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        t1 = mem64[stack + frame.s + _E2_PC + 16]
                        if t1 >s t0 then
                            t0 = t1
                        end
                        if_arch aarch64
                        asr @t0, @t0, 6
                        elseif_arch x86_64
                        sar @t0, 6
                        end
                        t0 += 2                                 // tri_iz1

                        a1 = mem64[stack + frame.s + _E2_ZLO]
                        a2 = mem64[stack + frame.s + _E2_ZHI]
                        if t0 <s a1 then
                            a3 = 0
                        elseif a0 >s a2 then
                            a3 = 0
                        else
                            if a0 <s a1 then
                                a0 = a1
                            end
                            if t0 >s a2 then
                                t0 = a2
                            end
                            mem64[stack + frame.s + _E2_IZ0] = a0
                            mem64[stack + frame.s + _E2_IZ1] = t0
                            a3 = 1
                        end

                        if a3 ~= 0 then
                            // Load X, Y in Q6.6
                            a2 = mem64[stack + frame.s + _E2_MP]
                            a3 = mem64[stack + frame.s + _E2_CX]
                            a3 <<= 3
                            a0 = mem64[a2 + abi0.EditMesh.verts_x]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.ox]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + _E2_PA + 0] = r0
                            a2 = mem64[stack + frame.s + _E2_MP]
                            a3 = mem64[stack + frame.s + _E2_CX]
                            a3 <<= 3
                            a0 = mem64[a2 + abi0.EditMesh.verts_y]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.oy]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + _E2_PA + 8] = r0

                            a2 = mem64[stack + frame.s + _E2_MP]
                            a3 = mem64[stack + frame.s + _E2_CY]
                            a3 <<= 3
                            a0 = mem64[a2 + abi0.EditMesh.verts_x]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.ox]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + _E2_PB + 0] = r0
                            a2 = mem64[stack + frame.s + _E2_MP]
                            a3 = mem64[stack + frame.s + _E2_CY]
                            a3 <<= 3
                            a0 = mem64[a2 + abi0.EditMesh.verts_y]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.oy]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + _E2_PB + 8] = r0

                            a2 = mem64[stack + frame.s + _E2_MP]
                            a3 = mem64[stack + frame.s + _E2_CZ]
                            a3 <<= 3
                            a0 = mem64[a2 + abi0.EditMesh.verts_x]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.ox]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + _E2_PC + 0] = r0
                            a2 = mem64[stack + frame.s + _E2_MP]
                            a3 = mem64[stack + frame.s + _E2_CZ]
                            a3 <<= 3
                            a0 = mem64[a2 + abi0.EditMesh.verts_y]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.oy]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + _E2_PC + 8] = r0

                            // Active texture slot + per-vertex Q12 UVs (for baked RGB mode comparison)
                            t0 = 0
                            mem64[stack + frame.s + _E2_TEX_P] = t0
                            t0 = mem64[stack + frame.s + _E2_EX_P]
                            if t0 ~= 0 then
                                a0 = mem64[stack + frame.s + _E2_MP]
                                a1 = 0
                                a2 = mem64[a0 + abi0.EditMesh.tri_tags]
                                if a2 ~= 0 then
                                    t1 = mem64[stack + frame.s + _E2_TI]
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
                                            mem64[stack + frame.s + _E2_TEX_P] = a3
                                            mem64[stack + frame.s + _E2_TEX_W] = a2
                                            mem64[stack + frame.s + _E2_TEX_H] = t1
                                            a0 = a2
                                            a0 <<= 12
                                            invoke fm.i64_to_f64
                                            mem64[stack + frame.s + _E2_FTW] = r0
                                            a0 = mem64[stack + frame.s + _E2_TEX_H]
                                            a0 <<= 12
                                            invoke fm.i64_to_f64
                                            mem64[stack + frame.s + _E2_FTH] = r0
                                            t0 = mem64[stack + frame.s + _E2_EX_P]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                            a0 = mem64[stack + frame.s + _E2_CX]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + _E2_FTW]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            invoke fm.f64_to_i64_trunc
                                            mem64[stack + frame.s + _E2_U0] = r0
                                            t0 = mem64[stack + frame.s + _E2_EX_P]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                            a0 = mem64[stack + frame.s + _E2_CY]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + _E2_FTW]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            invoke fm.f64_to_i64_trunc
                                            mem64[stack + frame.s + _E2_U1] = r0
                                            t0 = mem64[stack + frame.s + _E2_EX_P]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                            a0 = mem64[stack + frame.s + _E2_CZ]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + _E2_FTW]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            invoke fm.f64_to_i64_trunc
                                            mem64[stack + frame.s + _E2_U2] = r0
                                            t0 = mem64[stack + frame.s + _E2_EX_P]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                            a0 = mem64[stack + frame.s + _E2_CX]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + _E2_FTH]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            invoke fm.f64_to_i64_trunc
                                            mem64[stack + frame.s + _E2_V0] = r0
                                            t0 = mem64[stack + frame.s + _E2_EX_P]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                            a0 = mem64[stack + frame.s + _E2_CY]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + _E2_FTH]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            invoke fm.f64_to_i64_trunc
                                            mem64[stack + frame.s + _E2_V1] = r0
                                            t0 = mem64[stack + frame.s + _E2_EX_P]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                            a0 = mem64[stack + frame.s + _E2_CZ]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + _E2_FTH]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            invoke fm.f64_to_i64_trunc
                                            mem64[stack + frame.s + _E2_V2] = r0
                                        end
                                    end
                                end
                            end

                            // Unit face normal N_tri in Q12 (for plane early-reject AND interior exact sign!)
                            a0 = mem64[stack + frame.s + _E2_PB + 8]
                            t0 = mem64[stack + frame.s + _E2_PA + 8]
                            a0 -= t0
                            a1 = mem64[stack + frame.s + _E2_PC + 16]
                            t0 = mem64[stack + frame.s + _E2_PA + 16]
                            a1 -= t0
                            a0 *= a1
                            a2 = mem64[stack + frame.s + _E2_PB + 16]
                            t0 = mem64[stack + frame.s + _E2_PA + 16]
                            a2 -= t0
                            a3 = mem64[stack + frame.s + _E2_PC + 8]
                            t0 = mem64[stack + frame.s + _E2_PA + 8]
                            a3 -= t0
                            a2 *= a3
                            a0 -= a2
                            mem64[stack + frame.s + _E2_NX] = a0

                            a0 = mem64[stack + frame.s + _E2_PB + 16]
                            t0 = mem64[stack + frame.s + _E2_PA + 16]
                            a0 -= t0
                            a1 = mem64[stack + frame.s + _E2_PC + 0]
                            t0 = mem64[stack + frame.s + _E2_PA + 0]
                            a1 -= t0
                            a0 *= a1
                            a2 = mem64[stack + frame.s + _E2_PB + 0]
                            t0 = mem64[stack + frame.s + _E2_PA + 0]
                            a2 -= t0
                            a3 = mem64[stack + frame.s + _E2_PC + 16]
                            t0 = mem64[stack + frame.s + _E2_PA + 16]
                            a3 -= t0
                            a2 *= a3
                            a0 -= a2
                            mem64[stack + frame.s + _E2_NY] = a0

                            a0 = mem64[stack + frame.s + _E2_PB + 0]
                            t0 = mem64[stack + frame.s + _E2_PA + 0]
                            a0 -= t0
                            a1 = mem64[stack + frame.s + _E2_PC + 8]
                            t0 = mem64[stack + frame.s + _E2_PA + 8]
                            a1 -= t0
                            a0 *= a1
                            a2 = mem64[stack + frame.s + _E2_PB + 8]
                            t0 = mem64[stack + frame.s + _E2_PA + 8]
                            a2 -= t0
                            a3 = mem64[stack + frame.s + _E2_PC + 0]
                            t0 = mem64[stack + frame.s + _E2_PA + 0]
                            a3 -= t0
                            a2 *= a3
                            a0 -= a2
                            mem64[stack + frame.s + _E2_NZ] = a0

                            a0 = mem64[stack + frame.s + _E2_NX]
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = r0
                            invoke fm.f64_mul
                            mem64[stack + frame.s + _E2_DNEW] = r0
                            a0 = mem64[stack + frame.s + _E2_NY]
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = r0
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.s + _E2_DNEW]
                            invoke fm.f64_add
                            mem64[stack + frame.s + _E2_DNEW] = r0
                            a0 = mem64[stack + frame.s + _E2_NZ]
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = r0
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.s + _E2_DNEW]
                            invoke fm.f64_add
                            a0 := r0
                            invoke fm.f64_sqrt
                            mem64[stack + frame.s + _E2_DNEW] = r0
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            if r0 >=s 1 then
                                movi @a0, 0x40B0000000000000
                                a1 = mem64[stack + frame.s + _E2_DNEW]
                                invoke fm.f64_div
                                mem64[stack + frame.s + _E2_DNEW] = r0
                                a0 = mem64[stack + frame.s + _E2_NX]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.s + _E2_DNEW]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                mem64[stack + frame.s + _E2_NX] = r0
                                a0 = mem64[stack + frame.s + _E2_NY]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.s + _E2_DNEW]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                mem64[stack + frame.s + _E2_NY] = r0
                                a0 = mem64[stack + frame.s + _E2_NZ]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.s + _E2_DNEW]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                mem64[stack + frame.s + _E2_NZ] = r0
                            else
                                t0 = 0
                                mem64[stack + frame.s + _E2_NX] = t0
                                mem64[stack + frame.s + _E2_NY] = t0
                                mem64[stack + frame.s + _E2_NZ] = t0
                            end

                            // Tight X, Y AABB clamped to [1..N-2] (pad = 2)
                            a3 = mem64[stack + frame.s + _E2_NMAX]
                            t0 = mem64[stack + frame.s + _E2_PA + 0]
                            t1 = mem64[stack + frame.s + _E2_PB + 0]
                            if t1 <s t0 then
                                t0 = t1
                            end
                            t1 = mem64[stack + frame.s + _E2_PC + 0]
                            if t1 <s t0 then
                                t0 = t1
                            end
                            if_arch aarch64
                            asr @t0, @t0, 6
                            elseif_arch x86_64
                            sar @t0, 6
                            end
                            t0 -= 2
                            if t0 <s 1 then
                                t0 = 1
                            end
                            if t0 >s a3 then
                                t0 = a3
                            end
                            mem64[stack + frame.s + _E2_IX0] = t0
                            t1 = mem64[stack + frame.s + _E2_GMIN_X]
                            if t0 <s t1 then
                                mem64[stack + frame.s + _E2_GMIN_X] = t0
                            end

                            t0 = mem64[stack + frame.s + _E2_PA + 0]
                            t1 = mem64[stack + frame.s + _E2_PB + 0]
                            if t1 >s t0 then
                                t0 = t1
                            end
                            t1 = mem64[stack + frame.s + _E2_PC + 0]
                            if t1 >s t0 then
                                t0 = t1
                            end
                            if_arch aarch64
                            asr @t0, @t0, 6
                            elseif_arch x86_64
                            sar @t0, 6
                            end
                            t0 += 2
                            if t0 <s 1 then
                                t0 = 1
                            end
                            if t0 >s a3 then
                                t0 = a3
                            end
                            mem64[stack + frame.s + _E2_IX1] = t0
                            t1 = mem64[stack + frame.s + _E2_GMAX_X]
                            if t0 >s t1 then
                                mem64[stack + frame.s + _E2_GMAX_X] = t0
                            end

                            t0 = mem64[stack + frame.s + _E2_PA + 8]
                            t1 = mem64[stack + frame.s + _E2_PB + 8]
                            if t1 <s t0 then
                                t0 = t1
                            end
                            t1 = mem64[stack + frame.s + _E2_PC + 8]
                            if t1 <s t0 then
                                t0 = t1
                            end
                            if_arch aarch64
                            asr @t0, @t0, 6
                            elseif_arch x86_64
                            sar @t0, 6
                            end
                            t0 -= 2
                            if t0 <s 1 then
                                t0 = 1
                            end
                            if t0 >s a3 then
                                t0 = a3
                            end
                            mem64[stack + frame.s + _E2_IY0] = t0
                            t1 = mem64[stack + frame.s + _E2_GMIN_Y]
                            if t0 <s t1 then
                                mem64[stack + frame.s + _E2_GMIN_Y] = t0
                            end

                            t0 = mem64[stack + frame.s + _E2_PA + 8]
                            t1 = mem64[stack + frame.s + _E2_PB + 8]
                            if t1 >s t0 then
                                t0 = t1
                            end
                            t1 = mem64[stack + frame.s + _E2_PC + 8]
                            if t1 >s t0 then
                                t0 = t1
                            end
                            if_arch aarch64
                            asr @t0, @t0, 6
                            elseif_arch x86_64
                            sar @t0, 6
                            end
                            t0 += 2
                            if t0 <s 1 then
                                t0 = 1
                            end
                            if t0 >s a3 then
                                t0 = a3
                            end
                            mem64[stack + frame.s + _E2_IY1] = t0
                            t1 = mem64[stack + frame.s + _E2_GMAX_Y]
                            if t0 >s t1 then
                                mem64[stack + frame.s + _E2_GMAX_Y] = t0
                            end

                            t0 = mem64[stack + frame.s + _E2_IZ0]
                            t1 = mem64[stack + frame.s + _E2_GMIN_Z]
                            if t0 <s t1 then
                                mem64[stack + frame.s + _E2_GMIN_Z] = t0
                            end
                            t0 = mem64[stack + frame.s + _E2_IZ1]
                            t1 = mem64[stack + frame.s + _E2_GMAX_Z]
                            if t0 >s t1 then
                                mem64[stack + frame.s + _E2_GMAX_Z] = t0
                            end

                            // Rasterize narrow band (radius <= 2.2 voxels -> max_d2 = 19881, max_dp = 144)
                            t0 = mem64[stack + frame.s + _E2_IZ0]
                            mem64[stack + frame.s + _E2_IZ] = t0
                            t1 = mem64[stack + frame.s + _E2_IZ1]
                            while t0 <=s t1 do
                                a0 = t0
                                a0 <<= 6
                                a0 += 32
                                mem64[stack + frame.s + _E2_PV + 16] = a0
                                t0 = mem64[stack + frame.s + _E2_IY0]
                                mem64[stack + frame.s + _E2_IY] = t0
                                t1 = mem64[stack + frame.s + _E2_IY1]
                                while t0 <=s t1 do
                                    a0 = t0
                                    a0 <<= 6
                                    a0 += 32
                                    mem64[stack + frame.s + _E2_PV + 8] = a0
                                    t0 = mem64[stack + frame.s + _E2_IX0]
                                    mem64[stack + frame.s + _E2_IX] = t0
                                    t1 = mem64[stack + frame.s + _E2_IX1]
                                    while t0 <=s t1 do
                                        a0 = t0
                                        a0 <<= 6
                                        a0 += 32
                                        mem64[stack + frame.s + _E2_PV + 0] = a0

                                        // Plane early-reject (max_dp = 144 = 2.25 voxels in Q6.6)
                                        a1 = mem64[stack + frame.s + _E2_PA + 0]
                                        a0 -= a1
                                        a1 = mem64[stack + frame.s + _E2_NX]
                                        a0 *= a1
                                        a2 = mem64[stack + frame.s + _E2_PV + 8]
                                        a3 = mem64[stack + frame.s + _E2_PA + 8]
                                        a2 -= a3
                                        a3 = mem64[stack + frame.s + _E2_NY]
                                        a2 *= a3
                                        a0 += a2
                                        a2 = mem64[stack + frame.s + _E2_PV + 16]
                                        a3 = mem64[stack + frame.s + _E2_PA + 16]
                                        a2 -= a3
                                        a3 = mem64[stack + frame.s + _E2_NZ]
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
                                        if a0 <=s 144 then
                                            addr_stack @a0, frame.s
                                            a0 += _E2_PV
                                            addr_stack @a1, frame.s
                                            a1 += _E2_PA
                                            addr_stack @a2, frame.s
                                            a2 += _E2_PB
                                            addr_stack @a3, frame.s
                                            a3 += _E2_PC
                                            addr_stack @a4, frame.s
                                            a4 += _E2_OUT5
                                            invoke _esdf_pt_tri_exact
                                            movi @a1, 20736         // (2.25 * 64)^2
                                            if r0 <=u a1 then
                                                // Unsigned distance d_abs in Q8.8 = sqrt(d2) * 4.0
                                                a0 := r0
                                                invoke fm.i64_to_f64
                                                a0 := r0
                                                invoke fm.f64_sqrt
                                                a0 := r0
                                                movi @a1, 0x4010000000000000
                                                invoke fm.f64_mul
                                                a0 := r0
                                                invoke fm.f64_to_i64_trunc
                                                mem64[stack + frame.s + _E2_DNEW] = r0

                                                a0 = g
                                                a1 = mem64[stack + frame.s + _E2_IX]
                                                a1 >>= 3
                                                a2 = mem64[stack + frame.s + _E2_IY]
                                                a2 >>= 3
                                                a3 = mem64[stack + frame.s + _E2_IZ]
                                                a3 >>= 3
                                                a4 = wid
                                                invoke _esdf_alloc_brick
                                                if r0 >=s 0 then
                                                    a0 := r0
                                                    a0 <<= 9
                                                    t0 = mem64[stack + frame.s + _E2_IZ]
                                                    t0 &= 7
                                                    t0 <<= 6
                                                    a0 |= t0
                                                    t0 = mem64[stack + frame.s + _E2_IY]
                                                    t0 &= 7
                                                    t0 <<= 3
                                                    a0 |= t0
                                                    t0 = mem64[stack + frame.s + _E2_IX]
                                                    t0 &= 7
                                                    a0 |= t0
                                                    mem64[stack + frame.s + _E2_VOXOFF] = a0

                                                    a1 = a0
                                                    a1 <<= 1
                                                    r0 = mem16[bdist + a1]
                                                    r0 <<= 48
                                                    if_arch aarch64
                                                    asr @r0, @r0, 48
                                                    elseif_arch x86_64
                                                    sar @r0, 48
                                                    end
                                                    if r0 <s 0 then
                                                        r0 = -r0    // |d_old| (32767 if untouched)
                                                    end
                                                    a3 = mem64[stack + frame.s + _E2_DNEW]
                                                    if a3 <s r0 then
                                                        // Closest triangle! Compute EXACT Bærentzen-Aanæs pseudonormal sign!
                                                        a0 = mem64[stack + frame.s + _E2_OUT5 + 0]    // v_q12
                                                        a1 = mem64[stack + frame.s + _E2_OUT5 + 8]    // w_q12
                                                        movi @a2, 4096
                                                        a2 -= a0
                                                        a2 -= a1    // u_q12
                                                        // Interior -> use exact face normal N_tri; Edge/Vertex -> use interpolated vertex pseudonormal!
                                                        t0 = 0
                                                        if a0 >s 0 then
                                                            if a1 >s 0 then
                                                                if a2 >s 0 then
                                                                    t0 = 1
                                                                end
                                                            end
                                                        end
                                                        if t0 ~= 0 then
                                                            a0 = mem64[stack + frame.s + _E2_OUT5 + 16]
                                                            a1 = mem64[stack + frame.s + _E2_NX]
                                                            a0 *= a1
                                                            t0 = mem64[stack + frame.s + _E2_OUT5 + 24]
                                                            t1 = mem64[stack + frame.s + _E2_NY]
                                                            t0 *= t1
                                                            a0 += t0
                                                            t0 = mem64[stack + frame.s + _E2_OUT5 + 32]
                                                            t1 = mem64[stack + frame.s + _E2_NZ]
                                                            t0 *= t1
                                                            a0 += t0
                                                        else
                                                            // Interpolated vertex pseudonormal N_v = u*VN[i0] + v*VN[i1] + w*VN[i2]
                                                            a4 = mem64[g + ExactSdf.vn_p]
                                                            a5 = mem64[stack + frame.s + _E2_VNOFF]
                                                            // nx_v
                                                            t0 = mem64[stack + frame.s + _E2_CX]
                                                            t0 += a5
                                                            t0 <<= 4
                                                            t0 = mem32[a4 + t0]
                                                            t0 <<= 32
                                                            if_arch aarch64
                                                            asr @t0, @t0, 32
                                                            elseif_arch x86_64
                                                            sar @t0, 32
                                                            end
                                                            t0 *= a2
                                                            r0 = t0
                                                            t0 = mem64[stack + frame.s + _E2_CY]
                                                            t0 += a5
                                                            t0 <<= 4
                                                            t0 = mem32[a4 + t0]
                                                            t0 <<= 32
                                                            if_arch aarch64
                                                            asr @t0, @t0, 32
                                                            elseif_arch x86_64
                                                            sar @t0, 32
                                                            end
                                                            t0 *= a0
                                                            r0 += t0
                                                            t0 = mem64[stack + frame.s + _E2_CZ]
                                                            t0 += a5
                                                            t0 <<= 4
                                                            t0 = mem32[a4 + t0]
                                                            t0 <<= 32
                                                            if_arch aarch64
                                                            asr @t0, @t0, 32
                                                            elseif_arch x86_64
                                                            sar @t0, 32
                                                            end
                                                            t0 *= a1
                                                            r0 += t0
                                                            if_arch aarch64
                                                            asr @r0, @r0, 12
                                                            elseif_arch x86_64
                                                            sar @r0, 12
                                                            end
                                                            t1 = mem64[stack + frame.s + _E2_OUT5 + 16]
                                                            r0 *= t1
                                                            mem64[stack + frame.s + _E2_TRI_RGB] = r0
                                                            // ny_v
                                                            t0 = mem64[stack + frame.s + _E2_CX]
                                                            t0 += a5
                                                            t0 <<= 4
                                                            t0 += 4
                                                            t0 = mem32[a4 + t0]
                                                            t0 <<= 32
                                                            if_arch aarch64
                                                            asr @t0, @t0, 32
                                                            elseif_arch x86_64
                                                            sar @t0, 32
                                                            end
                                                            t0 *= a2
                                                            r0 = t0
                                                            t0 = mem64[stack + frame.s + _E2_CY]
                                                            t0 += a5
                                                            t0 <<= 4
                                                            t0 += 4
                                                            t0 = mem32[a4 + t0]
                                                            t0 <<= 32
                                                            if_arch aarch64
                                                            asr @t0, @t0, 32
                                                            elseif_arch x86_64
                                                            sar @t0, 32
                                                            end
                                                            t0 *= a0
                                                            r0 += t0
                                                            t0 = mem64[stack + frame.s + _E2_CZ]
                                                            t0 += a5
                                                            t0 <<= 4
                                                            t0 += 4
                                                            t0 = mem32[a4 + t0]
                                                            t0 <<= 32
                                                            if_arch aarch64
                                                            asr @t0, @t0, 32
                                                            elseif_arch x86_64
                                                            sar @t0, 32
                                                            end
                                                            t0 *= a1
                                                            r0 += t0
                                                            if_arch aarch64
                                                            asr @r0, @r0, 12
                                                            elseif_arch x86_64
                                                            sar @r0, 12
                                                            end
                                                            t1 = mem64[stack + frame.s + _E2_OUT5 + 24]
                                                            r0 *= t1
                                                            t0 = mem64[stack + frame.s + _E2_TRI_RGB]
                                                            t0 += r0
                                                            mem64[stack + frame.s + _E2_TRI_RGB] = t0
                                                            // nz_v
                                                            t0 = mem64[stack + frame.s + _E2_CX]
                                                            t0 += a5
                                                            t0 <<= 4
                                                            t0 += 8
                                                            t0 = mem32[a4 + t0]
                                                            t0 <<= 32
                                                            if_arch aarch64
                                                            asr @t0, @t0, 32
                                                            elseif_arch x86_64
                                                            sar @t0, 32
                                                            end
                                                            t0 *= a2
                                                            r0 = t0
                                                            t0 = mem64[stack + frame.s + _E2_CY]
                                                            t0 += a5
                                                            t0 <<= 4
                                                            t0 += 8
                                                            t0 = mem32[a4 + t0]
                                                            t0 <<= 32
                                                            if_arch aarch64
                                                            asr @t0, @t0, 32
                                                            elseif_arch x86_64
                                                            sar @t0, 32
                                                            end
                                                            t0 *= a0
                                                            r0 += t0
                                                            t0 = mem64[stack + frame.s + _E2_CZ]
                                                            t0 += a5
                                                            t0 <<= 4
                                                            t0 += 8
                                                            t0 = mem32[a4 + t0]
                                                            t0 <<= 32
                                                            if_arch aarch64
                                                            asr @t0, @t0, 32
                                                            elseif_arch x86_64
                                                            sar @t0, 32
                                                            end
                                                            t0 *= a1
                                                            r0 += t0
                                                            if_arch aarch64
                                                            asr @r0, @r0, 12
                                                            elseif_arch x86_64
                                                            sar @r0, 12
                                                            end
                                                            t1 = mem64[stack + frame.s + _E2_OUT5 + 32]
                                                            r0 *= t1
                                                            t0 = mem64[stack + frame.s + _E2_TRI_RGB]
                                                            t0 += r0
                                                            a0 = t0
                                                        end

                                                        // Signed distance! ZERO shell inflation!
                                                        if a0 <s 0 then
                                                            a3 = -a3
                                                        end
                                                        a0 = mem64[stack + frame.s + _E2_VOXOFF]
                                                        a1 = a0
                                                        a1 <<= 1
                                                        mem16[bdist + a1] = a3

                                                        // Store SurfaceRef = (mi << 24) | ti
                                                        a2 = a0
                                                        a2 <<= 2
                                                        t0 = mem64[stack + frame.s + _E2_MI]
                                                        t0 <<= 24
                                                        t1 = mem64[stack + frame.s + _E2_TI]
                                                        t0 |= t1
                                                        mem32[bsref + a2] = t0:32

                                                        // Also store barycentric UV RGB for baked-RGB mode comparison
                                                        t0 = mem64[stack + frame.s + _E2_FLATRGB]
                                                        a4 = mem64[stack + frame.s + _E2_TEX_P]
                                                        if a4 ~= 0 then
                                                            a0 = mem64[stack + frame.s + _E2_OUT5 + 0]
                                                            a1 = mem64[stack + frame.s + _E2_OUT5 + 8]
                                                            t0 = mem64[stack + frame.s + _E2_U1]
                                                            t1 = mem64[stack + frame.s + _E2_U0]
                                                            t0 -= t1
                                                            t0 *= a0
                                                            a3 = mem64[stack + frame.s + _E2_U2]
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
                                                            t1 = mem64[stack + frame.s + _E2_TEX_W]
                                                            t1 -= 1
                                                            t0 &= t1
                                                            a5 = t0

                                                            t0 = mem64[stack + frame.s + _E2_V1]
                                                            t1 = mem64[stack + frame.s + _E2_V0]
                                                            t0 -= t1
                                                            t0 *= a0
                                                            a3 = mem64[stack + frame.s + _E2_V2]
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
                                                            t1 = mem64[stack + frame.s + _E2_TEX_H]
                                                            t1 -= 1
                                                            t0 &= t1
                                                            t1 = mem64[stack + frame.s + _E2_TEX_W]
                                                            t0 *= t1
                                                            t0 += a5
                                                            t0 <<= 2
                                                            t0 = mem32[a4 + t0]
                                                            t0 &= 0x00FFFFFF
                                                        end
                                                        a4 = mem64[g + ExactSdf.b_rgb_p]
                                                        mem32[a4 + a2] = t0:32
                                                    end
                                                end
                                            end
                                        end

                                        t0 = mem64[stack + frame.s + _E2_IX]
                                        t0 += 1
                                        mem64[stack + frame.s + _E2_IX] = t0
                                        t1 = mem64[stack + frame.s + _E2_IX1]
                                    end
                                    t0 = mem64[stack + frame.s + _E2_IY]
                                    t0 += 1
                                    mem64[stack + frame.s + _E2_IY] = t0
                                    t1 = mem64[stack + frame.s + _E2_IY1]
                                end
                                t0 = mem64[stack + frame.s + _E2_IZ]
                                t0 += 1
                                mem64[stack + frame.s + _E2_IZ] = t0
                                t1 = mem64[stack + frame.s + _E2_IZ1]
                            end
                        end

                        t0 = mem64[stack + frame.s + _E2_TI]
                        t0 += 1
                        mem64[stack + frame.s + _E2_TI] = t0
                        t1 = mem64[stack + frame.s + _E2_TCNT]
                    end
                    t0 = mem64[stack + frame.s + _E2_MI]
                    t0 += 1
                    mem64[stack + frame.s + _E2_MI] = t0
                    t1 = mem64[stack + frame.s + _E2_MCNT]
                end

                // Save slab AABB & run POSITIVE-ONLY intra-brick sweep on THIS worker's bricks!
                // (Never leaks negative interior values into untouched exterior voxels!)
                a0 = wid
                a0 <<= 6
                movi @t0, ESDF_OFF_SLAB
                a0 += t0
                t0 = mem64[g + ExactSdf.map_p]
                a0 += t0
                t1 = mem64[stack + frame.s + _E2_GMIN_X]
                mem64[a0 + 8] = t1
                t1 = mem64[stack + frame.s + _E2_GMIN_Y]
                mem64[a0 + 16] = t1
                t1 = mem64[stack + frame.s + _E2_GMIN_Z]
                mem64[a0 + 24] = t1
                t1 = mem64[stack + frame.s + _E2_GMAX_X]
                mem64[a0 + 32] = t1
                t1 = mem64[stack + frame.s + _E2_GMAX_Y]
                mem64[a0 + 40] = t1
                t1 = mem64[stack + frame.s + _E2_GMAX_Z]
                mem64[a0 + 48] = t1

                t1 = mem64[a0 + 0]
                mem64[stack + frame.s + _E2_TCNT] = t1
                t0 = 0
                mem64[stack + frame.s + _E2_MI] = t0
                while t0 <u t1 do
                    arr = wid
                    arr <<= 12
                    arr += t0
                    a1 = arr
                    arr <<= 10
                    arr += bdist
                    a4 = a1
                    a4 <<= 11
                    a5 = mem64[g + ExactSdf.b_rgb_p]
                    a5 += a4
                    a1 <<= 11
                    a1 += bsref

                    // Forward positive-only sweep
                    a2 = 0
                    while a2 <u 512 do
                        a3 = a2
                        a3 <<= 1
                        r0 = mem16[arr + a3]
                        r0 <<= 48
                        if_arch aarch64
                        asr @r0, @r0, 48
                        elseif_arch x86_64
                        sar @r0, 48
                        end
                        if r0 >s 0 then
                            t0 = a2
                            t0 &= 7
                            if t0 ~= 0 then
                                t1 = a3
                                t1 -= 2
                                t0 = mem16[arr + t1]
                                t0 <<= 48
                                if_arch aarch64
                                asr @t0, @t0, 48
                                elseif_arch x86_64
                                sar @t0, 48
                                end
                                if t0 >=s 0 then
                                    t0 += ESDF_UNIT
                                    if t0 <s r0 then
                                        r0 = t0
                                        mem16[arr + a3] = r0
                                        t0 = a2
                                        t0 -= 1
                                        t0 <<= 2
                                        t1 = a2
                                        t1 <<= 2
                                        a4 = mem32[a1 + t0]
                                        mem32[a1 + t1] = a4:32
                                        a4 = mem32[a5 + t0]
                                        mem32[a5 + t1] = a4:32
                                    end
                                end
                            end
                            t0 = a2
                            t0 &= 56
                            if t0 ~= 0 then
                                t1 = a3
                                t1 -= 16
                                t0 = mem16[arr + t1]
                                t0 <<= 48
                                if_arch aarch64
                                asr @t0, @t0, 48
                                elseif_arch x86_64
                                sar @t0, 48
                                end
                                if t0 >=s 0 then
                                    t0 += ESDF_UNIT
                                    if t0 <s r0 then
                                        r0 = t0
                                        mem16[arr + a3] = r0
                                        t0 = a2
                                        t0 -= 8
                                        t0 <<= 2
                                        t1 = a2
                                        t1 <<= 2
                                        a4 = mem32[a1 + t0]
                                        mem32[a1 + t1] = a4:32
                                        a4 = mem32[a5 + t0]
                                        mem32[a5 + t1] = a4:32
                                    end
                                end
                            end
                            if a2 >=u 64 then
                                t1 = a3
                                t1 -= 128
                                t0 = mem16[arr + t1]
                                t0 <<= 48
                                if_arch aarch64
                                asr @t0, @t0, 48
                                elseif_arch x86_64
                                sar @t0, 48
                                end
                                if t0 >=s 0 then
                                    t0 += ESDF_UNIT
                                    if t0 <s r0 then
                                        r0 = t0
                                        mem16[arr + a3] = r0
                                        t0 = a2
                                        t0 -= 64
                                        t0 <<= 2
                                        t1 = a2
                                        t1 <<= 2
                                        a4 = mem32[a1 + t0]
                                        mem32[a1 + t1] = a4:32
                                        a4 = mem32[a5 + t0]
                                        mem32[a5 + t1] = a4:32
                                    end
                                end
                            end
                        end
                        a2 += 1
                    end

                    // Backward positive-only sweep
                    a2 = 511
                    while a2 >=s 0 do
                        a3 = a2
                        a3 <<= 1
                        r0 = mem16[arr + a3]
                        r0 <<= 48
                        if_arch aarch64
                        asr @r0, @r0, 48
                        elseif_arch x86_64
                        sar @r0, 48
                        end
                        if r0 >s 0 then
                            t0 = a2
                            t0 &= 7
                            if t0 <u 7 then
                                t1 = a3
                                t1 += 2
                                t0 = mem16[arr + t1]
                                t0 <<= 48
                                if_arch aarch64
                                asr @t0, @t0, 48
                                elseif_arch x86_64
                                sar @t0, 48
                                end
                                if t0 >=s 0 then
                                    t0 += ESDF_UNIT
                                    if t0 <s r0 then
                                        r0 = t0
                                        mem16[arr + a3] = r0
                                        t0 = a2
                                        t0 += 1
                                        t0 <<= 2
                                        t1 = a2
                                        t1 <<= 2
                                        a4 = mem32[a1 + t0]
                                        mem32[a1 + t1] = a4:32
                                        a4 = mem32[a5 + t0]
                                        mem32[a5 + t1] = a4:32
                                    end
                                end
                            end
                            t0 = a2
                            t0 &= 56
                            if t0 <u 56 then
                                t1 = a3
                                t1 += 16
                                t0 = mem16[arr + t1]
                                t0 <<= 48
                                if_arch aarch64
                                asr @t0, @t0, 48
                                elseif_arch x86_64
                                sar @t0, 48
                                end
                                if t0 >=s 0 then
                                    t0 += ESDF_UNIT
                                    if t0 <s r0 then
                                        r0 = t0
                                        mem16[arr + a3] = r0
                                        t0 = a2
                                        t0 += 8
                                        t0 <<= 2
                                        t1 = a2
                                        t1 <<= 2
                                        a4 = mem32[a1 + t0]
                                        mem32[a1 + t1] = a4:32
                                        a4 = mem32[a5 + t0]
                                        mem32[a5 + t1] = a4:32
                                    end
                                end
                            end
                            if a2 <u 448 then
                                t1 = a3
                                t1 += 128
                                t0 = mem16[arr + t1]
                                t0 <<= 48
                                if_arch aarch64
                                asr @t0, @t0, 48
                                elseif_arch x86_64
                                sar @t0, 48
                                end
                                if t0 >=s 0 then
                                    t0 += ESDF_UNIT
                                    if t0 <s r0 then
                                        r0 = t0
                                        mem16[arr + a3] = r0
                                        t0 = a2
                                        t0 += 64
                                        t0 <<= 2
                                        t1 = a2
                                        t1 <<= 2
                                        a4 = mem32[a1 + t0]
                                        mem32[a1 + t1] = a4:32
                                        a4 = mem32[a5 + t0]
                                        mem32[a5 + t1] = a4:32
                                    end
                                end
                            end
                        end
                        a2 -= 1
                    end

                    t0 = mem64[stack + frame.s + _E2_MI]
                    t0 += 1
                    mem64[stack + frame.s + _E2_MI] = t0
                    t1 = mem64[stack + frame.s + _E2_TCNT]
                end
            end
        end
        ret
    end

// ---- Phase 2: Merge Slab AABBs & Build B^3 Macro Distance Field ----
align 4
exact_sdf_finish_build:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, locals(s: u8[64]), align 16
            let g @ abi.s0, b2mb @ abi.s1
            g = a0

            t0 = mem32[g + ExactSdf.dim_n]
            t0 -= 2
            mem64[stack + frame.s + 0] = t0
            mem64[stack + frame.s + 8] = t0
            mem64[stack + frame.s + 16] = t0
            t0 = 1
            mem64[stack + frame.s + 24] = t0
            mem64[stack + frame.s + 32] = t0
            mem64[stack + frame.s + 40] = t0
            t0 = 0
            mem64[stack + frame.s + 48] = t0

            a0 = mem64[g + ExactSdf.map_p]
            movi @t0, ESDF_OFF_SLAB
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
            mem32[g + ExactSdf.brick_cnt] = t0:32

            // Build B^3 macro distance field (u8[B^3])
            a0 = mem64[g + ExactSdf.map_p]
            a1 = a0
            movi @t0, ESDF_OFF_MACRO
            a1 += t0
            t1 = mem32[g + ExactSdf.b_total]
            a4 = mem32[g + ExactSdf.dim_b]              // B (32, 64, or 128)
            a5 = a4
            a5 *= a4    // B^2 (1024, 4096, or 16384)
            b2mb = a5
            b2mb -= a4                                  // B^2 - B
            movi @a3, 0xFFFFFFFF
            t0 = 0
            while t0 <u t1 do
                a2 = t0
                a2 <<= 2
                a2 = mem32[a0 + a2]
                if a2 == a3 then
                    a2 = 127
                else
                    a2 = 0
                end
                mem8[a1 + t0] = a2
                t0 += 1
            end

            // Forward sweep on B^3
            t0 = 0
            a3 = mem32[g + ExactSdf.b_mask]             // B - 1
            while t0 <u t1 do
                a2 = mem8[a1 + t0]
                r0 = t0
                r0 &= a3
                if r0 ~= 0 then
                    r0 = t0
                    r0 -= 1
                    r0 = mem8[a1 + r0]
                    r0 += 1
                    if r0 <u a2 then
                        a2 = r0
                    end
                end
                r0 = a5
                r0 -= 1
                r0 &= t0
                if r0 >=u a4 then
                    r0 = t0
                    r0 -= a4
                    r0 = mem8[a1 + r0]
                    r0 += 1
                    if r0 <u a2 then
                        a2 = r0
                    end
                end
                if t0 >=u a5 then
                    r0 = t0
                    r0 -= a5
                    r0 = mem8[a1 + r0]
                    r0 += 1
                    if r0 <u a2 then
                        a2 = r0
                    end
                end
                mem8[a1 + t0] = a2
                t0 += 1
            end

            // Backward sweep on B^3
            t0 = t1
            t0 -= 1
            while t0 >=s 0 do
                a2 = mem8[a1 + t0]
                r0 = t0
                r0 &= a3
                if r0 <u a3 then
                    r0 = t0
                    r0 += 1
                    r0 = mem8[a1 + r0]
                    r0 += 1
                    if r0 <u a2 then
                        a2 = r0
                    end
                end
                r0 = a5
                r0 -= 1
                r0 &= t0
                if r0 <u b2mb then
                    r0 = t0
                    r0 += a4
                    r0 = mem8[a1 + r0]
                    r0 += 1
                    if r0 <u a2 then
                        a2 = r0
                    end
                end
                a0 = t1
                a0 -= a5
                if t0 <u a0 then
                    r0 = t0
                    r0 += a5
                    r0 = mem8[a1 + r0]
                    r0 += 1
                    if r0 <u a2 then
                        a2 = r0
                    end
                end
                mem8[a1 + t0] = a2
                t0 -= 1
            end

            // Tight active AABB in Q8.8
            a0 = mem32[g + ExactSdf.dim_n]
            a0 -= 1
            t0 = mem64[stack + frame.s + 0]
            if t0 >s 1 then
                t0 -= 1
            end
            t0 <<= 8
            mem32[g + ExactSdf.gmin_x] = t0:32
            t0 = mem64[stack + frame.s + 8]
            if t0 >s 1 then
                t0 -= 1
            end
            t0 <<= 8
            mem32[g + ExactSdf.gmin_y] = t0:32
            t0 = mem64[stack + frame.s + 16]
            if t0 >s 1 then
                t0 -= 1
            end
            t0 <<= 8
            mem32[g + ExactSdf.gmin_z] = t0:32
            t0 = mem64[stack + frame.s + 24]
            t0 += 2
            if t0 >s a0 then
                t0 = a0
            end
            t0 <<= 8
            mem32[g + ExactSdf.gmax_x] = t0:32
            t0 = mem64[stack + frame.s + 32]
            t0 += 2
            if t0 >s a0 then
                t0 = a0
            end
            t0 <<= 8
            mem32[g + ExactSdf.gmax_y] = t0:32
            t0 = mem64[stack + frame.s + 40]
            t0 += 2
            if t0 >s a0 then
                t0 = a0
            end
            t0 <<= 8
            mem32[g + ExactSdf.gmax_z] = t0:32
        end
        ret
    end

// ---- Multi-Res Sparse Voxel Fetchers (b_shift = 5/6/7 -> 256^3 / 512^3 / 1024^3) ----

align 4
_esdf_sample_vox_dist:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        a4 = a0                                 // save grid_p across r0 (=x0 on aapcs64)
        r0 = mem32[a4 + ExactSdf.b_shift]
        t0 = a3
        t0 >>= 3
        t1 = a2
        t1 >>= 3
        if r0 == 7 then
            t0 <<= 14
            t1 <<= 7
        elseif r0 == 6 then
            t0 <<= 12
            t1 <<= 6
        else
            t0 <<= 10
            t1 <<= 5
        end
        t0 |= t1
        t1 = a1
        t1 >>= 3
        t0 |= t1
        t0 <<= 2
        t1 = mem64[a4 + ExactSdf.map_p]
        r0 = mem32[t1 + t0]
        movi @t0, 0xFFFFFFFF
        if r0 == t0 then
            movi @r0, ESDF_EMPTY_DIST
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
            t1 = mem64[a4 + ExactSdf.b_dist_p]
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
_esdf_sample_vox_rgb:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        a4 = a0                                 // save grid_p across r0 (=x0 on aapcs64)
        r0 = mem32[a4 + ExactSdf.b_shift]
        t0 = a3
        t0 >>= 3
        t1 = a2
        t1 >>= 3
        if r0 == 7 then
            t0 <<= 14
            t1 <<= 7
        elseif r0 == 6 then
            t0 <<= 12
            t1 <<= 6
        else
            t0 <<= 10
            t1 <<= 5
        end
        t0 |= t1
        t1 = a1
        t1 >>= 3
        t0 |= t1
        t0 <<= 2
        t1 = mem64[a4 + ExactSdf.map_p]
        r0 = mem32[t1 + t0]
        movi @t0, 0xFFFFFFFF
        if r0 == t0 then
            movi @r0, 0x00B8C0C8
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
            t1 = mem64[a4 + ExactSdf.b_rgb_p]
            r0 = mem32[t1 + r0]
        end
        ret
    end

align 4
_esdf_sample_vox_sref:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        a4 = a0                                 // save grid_p across r0 (=x0 on aapcs64)
        r0 = mem32[a4 + ExactSdf.b_shift]
        t0 = a3
        t0 >>= 3
        t1 = a2
        t1 >>= 3
        if r0 == 7 then
            t0 <<= 14
            t1 <<= 7
        elseif r0 == 6 then
            t0 <<= 12
            t1 <<= 6
        else
            t0 <<= 10
            t1 <<= 5
        end
        t0 |= t1
        t1 = a1
        t1 >>= 3
        t0 |= t1
        t0 <<= 2
        t1 = mem64[a4 + ExactSdf.map_p]
        r0 = mem32[t1 + t0]
        movi @t0, 0xFFFFFFFF
        if r0 ~= t0 then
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
            t1 = mem64[a4 + ExactSdf.b_sref_p]
            r0 = mem32[t1 + r0]
        end
        ret
    end

// ---- Multi-Res Trilinear SDF Sampler (Q8.8 coords -> Q8.8 signed distance) ----
align 4
exact_sdf_sample:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[80]), align 16
            let g @ abi.s0, base @ abi.s1, sv0 @ abi.s2, sv1 @ abi.s3
            g = a0
            a1 -= ESDF_HALF
            a2 -= ESDF_HALF
            a3 -= ESDF_HALF
            t0 = mem32[g + ExactSdf.dim_n]
            t0 -= 1
            t0 <<= 8
            t0 -= 1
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
            mem64[stack + frame.s + _E3_FX] = t0
            t0 = a2
            t0 &= 0xFF
            mem64[stack + frame.s + _E3_FY] = t0
            t0 = a3
            t0 &= 0xFF
            mem64[stack + frame.s + _E3_FZ] = t0
            a1 >>= 8
            a2 >>= 8
            a3 >>= 8
            mem64[stack + frame.s + _E3_VX] = a1
            mem64[stack + frame.s + _E3_VY] = a2
            mem64[stack + frame.s + _E3_VZ] = a3

            movi @r0, ESDF_EMPTY_DIST
            t0 = a1
            t0 &= 7
            t1 = a2
            t1 &= 7
            sv0 = a3
            sv0 &= 7
            if t0 <u 7 then
                if t1 <u 7 then
                    if sv0 <u 7 then
                        sv1 = mem32[g + ExactSdf.b_shift]
                        a0 = a3
                        a0 >>= 3
                        base = a2
                        base >>= 3
                        if sv1 == 7 then
                            a0 <<= 14
                            base <<= 7
                        elseif sv1 == 6 then
                            a0 <<= 12
                            base <<= 6
                        else
                            a0 <<= 10
                            base <<= 5
                        end
                        a0 |= base
                        base = a1
                        base >>= 3
                        a0 |= base
                        a0 <<= 2
                        sv1 = mem64[g + ExactSdf.map_p]
                        base = mem32[sv1 + a0]
                        movi @a0, 0xFFFFFFFF
                        if base == a0 then
                            movi @r0, ESDF_EMPTY_DIST
                        else
                            base <<= 9
                            sv0 <<= 6
                            base |= sv0
                            t1 <<= 3
                            base |= t1
                            base |= t0
                            base <<= 1
                            sv1 = mem64[g + ExactSdf.b_dist_p]
                            base += sv1

                            t1 = mem64[stack + frame.s + _E3_FX]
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
                            mem64[stack + frame.s + _E3_C00] = a1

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
                            mem64[stack + frame.s + _E3_C10] = a1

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
                            mem64[stack + frame.s + _E3_C01] = a1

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
                            mem64[stack + frame.s + _E3_C11] = a1

                            t1 = mem64[stack + frame.s + _E3_FY]
                            sv0 = mem64[stack + frame.s + _E3_C00]
                            a0 = mem64[stack + frame.s + _E3_C10]
                            a0 -= sv0
                            a0 *= t1
                            if_arch aarch64
                            asr @a0, @a0, 8
                            elseif_arch x86_64
                            sar @a0, 8
                            end
                            sv0 += a0
                            sv1 = mem64[stack + frame.s + _E3_C01]
                            a0 = mem64[stack + frame.s + _E3_C11]
                            a0 -= sv1
                            a0 *= t1
                            if_arch aarch64
                            asr @a0, @a0, 8
                            elseif_arch x86_64
                            sar @a0, 8
                            end
                            sv1 += a0
                            t1 = mem64[stack + frame.s + _E3_FZ]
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
                a1 = mem64[stack + frame.s + _E3_VX]
                a2 = mem64[stack + frame.s + _E3_VY]
                a3 = mem64[stack + frame.s + _E3_VZ]
                invoke _esdf_sample_vox_dist
                sv0 = r0
                a0 = g
                a1 = mem64[stack + frame.s + _E3_VX]
                a1 += 1
                a2 = mem64[stack + frame.s + _E3_VY]
                a3 = mem64[stack + frame.s + _E3_VZ]
                invoke _esdf_sample_vox_dist
                r0 -= sv0
                t1 = mem64[stack + frame.s + _E3_FX]
                r0 *= t1
                if_arch aarch64
                asr @r0, @r0, 8
                elseif_arch x86_64
                sar @r0, 8
                end
                r0 += sv0
                mem64[stack + frame.s + _E3_C00] = r0

                a0 = g
                a1 = mem64[stack + frame.s + _E3_VX]
                a2 = mem64[stack + frame.s + _E3_VY]
                a2 += 1
                a3 = mem64[stack + frame.s + _E3_VZ]
                invoke _esdf_sample_vox_dist
                sv0 = r0
                a0 = g
                a1 = mem64[stack + frame.s + _E3_VX]
                a1 += 1
                a2 = mem64[stack + frame.s + _E3_VY]
                a2 += 1
                a3 = mem64[stack + frame.s + _E3_VZ]
                invoke _esdf_sample_vox_dist
                r0 -= sv0
                t1 = mem64[stack + frame.s + _E3_FX]
                r0 *= t1
                if_arch aarch64
                asr @r0, @r0, 8
                elseif_arch x86_64
                sar @r0, 8
                end
                r0 += sv0
                mem64[stack + frame.s + _E3_C10] = r0

                a0 = g
                a1 = mem64[stack + frame.s + _E3_VX]
                a2 = mem64[stack + frame.s + _E3_VY]
                a3 = mem64[stack + frame.s + _E3_VZ]
                a3 += 1
                invoke _esdf_sample_vox_dist
                sv0 = r0
                a0 = g
                a1 = mem64[stack + frame.s + _E3_VX]
                a1 += 1
                a2 = mem64[stack + frame.s + _E3_VY]
                a3 = mem64[stack + frame.s + _E3_VZ]
                a3 += 1
                invoke _esdf_sample_vox_dist
                r0 -= sv0
                t1 = mem64[stack + frame.s + _E3_FX]
                r0 *= t1
                if_arch aarch64
                asr @r0, @r0, 8
                elseif_arch x86_64
                sar @r0, 8
                end
                r0 += sv0
                mem64[stack + frame.s + _E3_C01] = r0

                a0 = g
                a1 = mem64[stack + frame.s + _E3_VX]
                a2 = mem64[stack + frame.s + _E3_VY]
                a2 += 1
                a3 = mem64[stack + frame.s + _E3_VZ]
                a3 += 1
                invoke _esdf_sample_vox_dist
                sv0 = r0
                a0 = g
                a1 = mem64[stack + frame.s + _E3_VX]
                a1 += 1
                a2 = mem64[stack + frame.s + _E3_VY]
                a2 += 1
                a3 = mem64[stack + frame.s + _E3_VZ]
                a3 += 1
                invoke _esdf_sample_vox_dist
                r0 -= sv0
                t1 = mem64[stack + frame.s + _E3_FX]
                r0 *= t1
                if_arch aarch64
                asr @r0, @r0, 8
                elseif_arch x86_64
                sar @r0, 8
                end
                r0 += sv0
                mem64[stack + frame.s + _E3_C11] = r0

                t1 = mem64[stack + frame.s + _E3_FY]
                sv0 = mem64[stack + frame.s + _E3_C00]
                a0 = mem64[stack + frame.s + _E3_C10]
                a0 -= sv0
                a0 *= t1
                if_arch aarch64
                asr @a0, @a0, 8
                elseif_arch x86_64
                sar @a0, 8
                end
                sv0 += a0
                sv1 = mem64[stack + frame.s + _E3_C01]
                a0 = mem64[stack + frame.s + _E3_C11]
                a0 -= sv1
                a0 *= t1
                if_arch aarch64
                asr @a0, @a0, 8
                elseif_arch x86_64
                sar @a0, 8
                end
                sv1 += a0
                t1 = mem64[stack + frame.s + _E3_FZ]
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

// ---- SurfaceRef Exact Backing-Triangle UV + Face Normal + Micrometer Error Probe ----
// _esdf_pick_best_sref(arg0=*ExactSdf, arg1=gx_q8, arg2=gy_q8, arg3=gz_q8) -> ret0=best_sref_u32
// Inspects the 2x2x2 trilinear cell around (gx,gy,gz), deduplicates SurfaceRef triangle candidates,
// and when >=2 unique triangles meet at a material/UV seam (e.g. eyelids/eyelashes), selects the
// exact closest backing triangle to the continuous sub-voxel hit point P!
align 4
_esdf_pick_best_sref:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[320]), align 16
            let g @ abi.s0, mp @ abi.s1, ti @ abi.s2, bit @ abi.s3
            g = a0
            mem64[stack + frame.s + 0] = a1             // gx_q8
            mem64[stack + frame.s + 8] = a2             // gy_q8
            mem64[stack + frame.s + 16] = a3            // gz_q8

            // Base corner of the 2x2x2 cell-centered trilinear cube: ix0 = floor((gx_q8 - 128) / 256)
            t0 = mem32[g + ExactSdf.dim_n]
            t0 -= 2
            a1 -= ESDF_HALF
            if_arch aarch64
            asr @a1, @a1, 8
            elseif_arch x86_64
            sar @a1, 8
            end
            if a1 <s 0 then
                a1 = 0
            end
            if a1 >s t0 then
                a1 = t0
            end
            mem64[stack + frame.s + 24] = a1

            a2 -= ESDF_HALF
            if_arch aarch64
            asr @a2, @a2, 8
            elseif_arch x86_64
            sar @a2, 8
            end
            if a2 <s 0 then
                a2 = 0
            end
            if a2 >s t0 then
                a2 = t0
            end
            mem64[stack + frame.s + 32] = a2

            a3 -= ESDF_HALF
            if_arch aarch64
            asr @a3, @a3, 8
            elseif_arch x86_64
            sar @a3, 8
            end
            if a3 <s 0 then
                a3 = 0
            end
            if a3 >s t0 then
                a3 = t0
            end
            mem64[stack + frame.s + 40] = a3

            // Collect unique non-0xFFFFFFFF SurfaceRef candidates across the 8 corners
            t0 = 0
            mem64[stack + frame.s + 80] = t0            // cnt = 0
            bit = 0
            while bit <u 8 do
                a0 = g
                a1 = mem64[stack + frame.s + 24]
                t0 = bit
                t0 &= 1
                a1 += t0
                a2 = mem64[stack + frame.s + 32]
                t0 = bit
                t0 >>= 1
                t0 &= 1
                a2 += t0
                a3 = mem64[stack + frame.s + 40]
                t0 = bit
                t0 >>= 2
                a3 += t0
                invoke _esdf_sample_vox_sref

                a2 = r0
                movi @t0, 0xFFFFFFFF
                if a2 ~= t0 then
                    t0 = mem64[stack + frame.s + 80]    // cnt
                    t1 = 0
                    a4 = 0                              // dup flag
                    while t1 <u t0 do
                        addr_stack @a0, frame.s
                        a0 += 48
                        a1 = t1
                        a1 <<= 2
                        a1 = mem32[a0 + a1]
                        if a1 == a2 then
                            a4 = 1
                        end
                        t1 += 1
                    end
                    if a4 == 0 then
                        addr_stack @a0, frame.s
                        a0 += 48
                        a1 = t0
                        a1 <<= 2
                        mem32[a0 + a1] = a2:32
                        t0 += 1
                        mem64[stack + frame.s + 80] = t0
                    end
                end
                bit += 1
            end

            t0 = mem64[stack + frame.s + 80]
            if t0 == 0 then
                movi @r0, 0xFFFFFFFF
            elseif t0 == 1 then
                r0 = mem32[stack + frame.s + 48]
            else
                // Multiple unique triangles in 2x2x2 cell: pick exact minimum point-to-triangle distance!
                t0 = mem64[stack + frame.s + 0]
                if_arch aarch64
                asr @t0, @t0, 2
                elseif_arch x86_64
                sar @t0, 2
                end
                mem64[stack + frame.s + 136] = t0
                t0 = mem64[stack + frame.s + 8]
                if_arch aarch64
                asr @t0, @t0, 2
                elseif_arch x86_64
                sar @t0, 2
                end
                mem64[stack + frame.s + 144] = t0
                t0 = mem64[stack + frame.s + 16]
                if_arch aarch64
                asr @t0, @t0, 2
                elseif_arch x86_64
                sar @t0, 2
                end
                mem64[stack + frame.s + 152] = t0

                t0 = mem32[stack + frame.s + 48]
                mem64[stack + frame.s + 88] = t0        // best_sref
                movi @t0, 0x7FFFFFFFFFFFFFFF
                mem64[stack + frame.s + 96] = t0        // best_d2

                bit = 0
                t1 = mem64[stack + frame.s + 80]
                while bit <u t1 do
                    addr_stack @a0, frame.s
                    a0 += 48
                    a1 = bit
                    a1 <<= 2
                    t0 = mem32[a0 + a1]
                    mem64[stack + frame.s + 104] = t0   // cur_sref
                    a1 = t0
                    a1 >>= 24                           // mesh_id
                    ti = t0
                    movi @a2, 0x00FFFFFF
                    ti &= a2                            // tri_id
                    a2 = mem64[g + ExactSdf.meshes_cnt]
                    if a1 <u a2 then
                        a2 = mem64[g + ExactSdf.meshes_arr]
                        a1 <<= 3
                        mp = mem64[a2 + a1]
                        a2 = mem32[mp + abi0.EditMesh.tri_count]
                        if ti <u a2 then
                            a1 = ti
                            a1 <<= 2
                            a2 = mem64[mp + abi0.EditMesh.tris_i0]
                            a3 = mem32[a2 + a1]
                            mem64[stack + frame.s + 112] = a3
                            a2 = mem64[mp + abi0.EditMesh.tris_i1]
                            a3 = mem32[a2 + a1]
                            mem64[stack + frame.s + 120] = a3
                            a2 = mem64[mp + abi0.EditMesh.tris_i2]
                            a3 = mem32[a2 + a1]
                            mem64[stack + frame.s + 128] = a3

                            // PA
                            a3 = mem64[stack + frame.s + 112]
                            a3 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.ox]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 160] = r0
                            a3 = mem64[stack + frame.s + 112]
                            a3 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.oy]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 168] = r0
                            a3 = mem64[stack + frame.s + 112]
                            a3 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.oz]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 176] = r0

                            // PB
                            a3 = mem64[stack + frame.s + 120]
                            a3 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.ox]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 184] = r0
                            a3 = mem64[stack + frame.s + 120]
                            a3 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.oy]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 192] = r0
                            a3 = mem64[stack + frame.s + 120]
                            a3 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.oz]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 200] = r0

                            // PC
                            a3 = mem64[stack + frame.s + 128]
                            a3 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.ox]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 208] = r0
                            a3 = mem64[stack + frame.s + 128]
                            a3 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.oy]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 216] = r0
                            a3 = mem64[stack + frame.s + 128]
                            a3 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                            a0 = mem64[a0 + a3]
                            a1 = mem64[g + ExactSdf.oz]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[g + ExactSdf.inv_cell]
                            invoke fm.f64_mul
                            a0 := r0
                            movi @a1, 0x4050000000000000
                            invoke fm.f64_mul
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.s + 224] = r0

                            addr_stack @a0, frame.s
                            a0 += 136
                            addr_stack @a1, frame.s
                            a1 += 160
                            addr_stack @a2, frame.s
                            a2 += 184
                            addr_stack @a3, frame.s
                            a3 += 208
                            addr_stack @a4, frame.s
                            a4 += 232
                            invoke _esdf_pt_tri_exact

                            t0 = mem64[stack + frame.s + 96]
                            if r0 <u t0 then
                                mem64[stack + frame.s + 96] = r0
                                t0 = mem64[stack + frame.s + 104]
                                mem64[stack + frame.s + 88] = t0
                            end
                        end
                    end
                    bit += 1
                    t1 = mem64[stack + frame.s + 80]
                end
                r0 = mem64[stack + frame.s + 88]
            end
        end
        ret
    end

// _esdf_sref_shade(arg0=*ExactSdf, arg1=gx_q8, arg2=gy_q8, arg3=gz_q8, arg4=*i64 out_nrm3_q12)
//   -> (ret0=rgb_00BBGGRR, ret1=err_um_u64)
align 4
_esdf_sref_shade:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[256]), align 16
            let g @ abi.s0, mp @ abi.s1, ti @ abi.s2, outn @ abi.s3
            g = a0
            outn = a4
            mem64[stack + frame.s + 0] = a1             // gx_q8
            mem64[stack + frame.s + 8] = a2             // gy_q8
            mem64[stack + frame.s + 16] = a3            // gz_q8

            // Store nearest cell-centered voxel for fallback RGB lookup
            a1 >>= 8
            a2 >>= 8
            a3 >>= 8
            t0 = mem32[g + ExactSdf.dim_n]
            t0 -= 1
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
            mem64[stack + frame.s + 24] = a1
            mem64[stack + frame.s + 32] = a2
            mem64[stack + frame.s + 40] = a3

            // Pick exact closest backing triangle across the 2x2x2 trilinear cell!
            a0 = g
            a1 = mem64[stack + frame.s + 0]
            a2 = mem64[stack + frame.s + 8]
            a3 = mem64[stack + frame.s + 16]
            invoke _esdf_pick_best_sref

            movi @t0, 0xFFFFFFFF
            if r0 == t0 then
                // Fallback to baked RGB + default +Z normal
                if outn ~= 0 then
                    t0 = 0
                    mem64[outn + 0] = t0
                    mem64[outn + 8] = t0
                    movi @t0, 4096
                    mem64[outn + 16] = t0
                end
                a0 = g
                a1 = mem64[stack + frame.s + 24]
                a2 = mem64[stack + frame.s + 32]
                a3 = mem64[stack + frame.s + 40]
                invoke _esdf_sample_vox_rgb
                r1 = 0
            else
                a1 = r0
                a1 >>= 24    // mesh_id
                ti = r0
                movi @t0, 0x00FFFFFF
                ti &= t0    // tri_id
                a2 = mem64[g + ExactSdf.meshes_cnt]
                if a1 >=u a2 then
                    movi @r0, 0x00B8C0C8
                    r1 = 0
                else
                    a2 = mem64[g + ExactSdf.meshes_arr]
                    a1 <<= 3
                    mp = mem64[a2 + a1]
                    t0 = mem32[mp + abi0.EditMesh.tri_count]
                    if ti >=u t0 then
                        movi @r0, 0x00B8C0C8
                        r1 = 0
                    else
                        // Load v0, v1, v2 indices (s+48, 56, 64) & convert to Q6.6 (s+72 PA, s+96 PB, s+120 PC, s+144 PV)
                        a1 = ti
                        a1 <<= 2
                        a2 = mem64[mp + abi0.EditMesh.tris_i0]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + 48] = a3
                        a2 = mem64[mp + abi0.EditMesh.tris_i1]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + 56] = a3
                        a2 = mem64[mp + abi0.EditMesh.tris_i2]
                        a3 = mem32[a2 + a1]
                        mem64[stack + frame.s + 64] = a3

                        // PV in Q6.6 = gx_q8 >> 2 (exact continuous sub-voxel hit point!)
                        t0 = mem64[stack + frame.s + 0]
                        if_arch aarch64
                        asr @t0, @t0, 2
                        elseif_arch x86_64
                        sar @t0, 2
                        end
                        mem64[stack + frame.s + 144] = t0
                        t0 = mem64[stack + frame.s + 8]
                        if_arch aarch64
                        asr @t0, @t0, 2
                        elseif_arch x86_64
                        sar @t0, 2
                        end
                        mem64[stack + frame.s + 152] = t0
                        t0 = mem64[stack + frame.s + 16]
                        if_arch aarch64
                        asr @t0, @t0, 2
                        elseif_arch x86_64
                        sar @t0, 2
                        end
                        mem64[stack + frame.s + 160] = t0

                        // PA, PB, PC in Q6.6
                        a3 = mem64[stack + frame.s + 48]
                        a3 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.ox]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 72] = r0
                        a3 = mem64[stack + frame.s + 48]
                        a3 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.oy]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 80] = r0
                        a3 = mem64[stack + frame.s + 48]
                        a3 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 88] = r0

                        a3 = mem64[stack + frame.s + 56]
                        a3 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.ox]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 96] = r0
                        a3 = mem64[stack + frame.s + 56]
                        a3 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.oy]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 104] = r0
                        a3 = mem64[stack + frame.s + 56]
                        a3 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 112] = r0

                        a3 = mem64[stack + frame.s + 64]
                        a3 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.ox]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 120] = r0
                        a3 = mem64[stack + frame.s + 64]
                        a3 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.oy]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 128] = r0
                        a3 = mem64[stack + frame.s + 64]
                        a3 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a3]
                        a1 = mem64[g + ExactSdf.oz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[g + ExactSdf.inv_cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x4050000000000000
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 136] = r0

                        // Exact closest point & barycentric (v_q12, w_q12) at s+168 (40 B)
                        addr_stack @a0, frame.s
                        a0 += 144
                        addr_stack @a1, frame.s
                        a1 += 72
                        addr_stack @a2, frame.s
                        a2 += 96
                        addr_stack @a3, frame.s
                        a3 += 120
                        addr_stack @a4, frame.s
                        a4 += 168
                        invoke _esdf_pt_tri_exact

                        // Compute exact micrometer error: err_um = sqrt(d2) * (cell / 64.0) * 1e6
                        a0 := r0
                        invoke fm.i64_to_f64
                        a0 := r0
                        invoke fm.f64_sqrt
                        a0 := r0
                        a1 = mem64[g + ExactSdf.cell]
                        invoke fm.f64_mul
                        a0 := r0
                        movi @a1, 0x40CE848000000000
                        invoke fm.f64_mul    // 1e6 / 64.0 = 15625.0
                        a0 := r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.s + 208] = r0                           // err_um

                        // Compute backing triangle unit face normal in Q12 -> outn[0..2]
                        if outn ~= 0 then
                            a0 = mem64[stack + frame.s + 104]
                            t0 = mem64[stack + frame.s + 80]
                            a0 -= t0
                            a1 = mem64[stack + frame.s + 136]
                            t0 = mem64[stack + frame.s + 88]
                            a1 -= t0
                            a0 *= a1
                            a2 = mem64[stack + frame.s + 112]
                            t0 = mem64[stack + frame.s + 88]
                            a2 -= t0
                            a3 = mem64[stack + frame.s + 128]
                            t0 = mem64[stack + frame.s + 80]
                            a3 -= t0
                            a2 *= a3
                            a0 -= a2
                            mem64[outn + 0] = a0

                            a0 = mem64[stack + frame.s + 112]
                            t0 = mem64[stack + frame.s + 88]
                            a0 -= t0
                            a1 = mem64[stack + frame.s + 120]
                            t0 = mem64[stack + frame.s + 72]
                            a1 -= t0
                            a0 *= a1
                            a2 = mem64[stack + frame.s + 96]
                            t0 = mem64[stack + frame.s + 72]
                            a2 -= t0
                            a3 = mem64[stack + frame.s + 136]
                            t0 = mem64[stack + frame.s + 88]
                            a3 -= t0
                            a2 *= a3
                            a0 -= a2
                            mem64[outn + 8] = a0

                            a0 = mem64[stack + frame.s + 96]
                            t0 = mem64[stack + frame.s + 72]
                            a0 -= t0
                            a1 = mem64[stack + frame.s + 128]
                            t0 = mem64[stack + frame.s + 80]
                            a1 -= t0
                            a0 *= a1
                            a2 = mem64[stack + frame.s + 104]
                            t0 = mem64[stack + frame.s + 80]
                            a2 -= t0
                            a3 = mem64[stack + frame.s + 120]
                            t0 = mem64[stack + frame.s + 72]
                            a3 -= t0
                            a2 *= a3
                            a0 -= a2
                            mem64[outn + 16] = a0

                            a0 = mem64[outn + 0]
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = r0
                            invoke fm.f64_mul
                            mem64[stack + frame.s + 216] = r0
                            a0 = mem64[outn + 8]
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = r0
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.s + 216]
                            invoke fm.f64_add
                            mem64[stack + frame.s + 216] = r0
                            a0 = mem64[outn + 16]
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = r0
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.s + 216]
                            invoke fm.f64_add
                            a0 := r0
                            invoke fm.f64_sqrt
                            mem64[stack + frame.s + 216] = r0
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            if r0 >=s 1 then
                                movi @a0, 0x40B0000000000000
                                a1 = mem64[stack + frame.s + 216]
                                invoke fm.f64_div
                                mem64[stack + frame.s + 216] = r0
                                a0 = mem64[outn + 0]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.s + 216]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                mem64[outn + 0] = r0
                                a0 = mem64[outn + 8]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.s + 216]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                mem64[outn + 8] = r0
                                a0 = mem64[outn + 16]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.s + 216]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                mem64[outn + 16] = r0
                            end
                        end

                        // Sample FULL-RES texture at exact continuous barycentric (v_q12, w_q12)!
                        t0 = mem32[mp + abi0.EditMesh.mat_rgba]
                        t0 &= 0x00FFFFFF
                        mem64[stack + frame.s + 224] = t0
                        t0 = mem32[mp + abi0.EditMesh.flags]
                        t0 &= abi0.MESH_FLAG_HAS_EXTRA
                        if t0 ~= 0 then
                            t0 = mem64[mp + abi0.EditMesh.name_off]
                            if t0 ~= 0 then
                                mem64[stack + frame.s + 232] = t0       // ex_p
                                a1 = 0
                                a2 = mem64[mp + abi0.EditMesh.tri_tags]
                                if a2 ~= 0 then
                                    t1 = ti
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
                                            mem64[stack + frame.s + 240] = a3   // tex_rgba
                                            mem64[stack + frame.s + 248] = a2   // tex_w
                                            mem64[stack + frame.s + 216] = t1   // tex_h

                                            // Interpolate u_f64 = u0 + v*(u1-u0) + w*(u2-u0) -> exact pixel!
                                            a0 = mem64[stack + frame.s + 168]
                                            invoke fm.i64_to_f64
                                            a0 := r0
                                            movi @a1, 0x3F30000000000000
                                            invoke fm.f64_mul
                                            mem64[stack + frame.s + 168] = r0    // v_f64
                                            a0 = mem64[stack + frame.s + 176]
                                            invoke fm.i64_to_f64
                                            a0 := r0
                                            movi @a1, 0x3F30000000000000
                                            invoke fm.f64_mul
                                            mem64[stack + frame.s + 176] = r0    // w_f64

                                            t0 = mem64[stack + frame.s + 232]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                            a0 = mem64[stack + frame.s + 48]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            mem64[stack + frame.s + 184] = r0    // u0
                                            t0 = mem64[stack + frame.s + 232]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                            a0 = mem64[stack + frame.s + 56]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 184]
                                            invoke fm.f64_sub
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 168]
                                            invoke fm.f64_mul
                                            mem64[stack + frame.s + 192] = r0
                                            t0 = mem64[stack + frame.s + 232]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_u]
                                            a0 = mem64[stack + frame.s + 64]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 184]
                                            invoke fm.f64_sub
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 176]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 192]
                                            invoke fm.f64_add
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 184]
                                            invoke fm.f64_add
                                            mem64[stack + frame.s + 184] = r0
                                            a0 = mem64[stack + frame.s + 248]
                                            invoke fm.i64_to_f64
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 184]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            invoke fm.f64_to_i64_trunc
                                            a1 = mem64[stack + frame.s + 248]
                                            a1 -= 1
                                            r0 &= a1
                                            mem64[stack + frame.s + 184] = r0    // tx

                                            t0 = mem64[stack + frame.s + 232]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                            a0 = mem64[stack + frame.s + 48]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            mem64[stack + frame.s + 192] = r0    // v0
                                            t0 = mem64[stack + frame.s + 232]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                            a0 = mem64[stack + frame.s + 56]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 192]
                                            invoke fm.f64_sub
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 168]
                                            invoke fm.f64_mul
                                            mem64[stack + frame.s + 200] = r0
                                            t0 = mem64[stack + frame.s + 232]
                                            a2 = mem64[t0 + abi0.MeshExtra.uv_v]
                                            a0 = mem64[stack + frame.s + 64]
                                            a0 <<= 2
                                            a0 = mem32[a2 + a0]
                                            invoke fm.f32_to_f64_bits
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 192]
                                            invoke fm.f64_sub
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 176]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 200]
                                            invoke fm.f64_add
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 192]
                                            invoke fm.f64_add
                                            mem64[stack + frame.s + 192] = r0
                                            a0 = mem64[stack + frame.s + 216]
                                            invoke fm.i64_to_f64
                                            a0 := r0
                                            a1 = mem64[stack + frame.s + 192]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            invoke fm.f64_to_i64_trunc
                                            a1 = mem64[stack + frame.s + 216]
                                            a1 -= 1
                                            r0 &= a1    // ty

                                            a2 = mem64[stack + frame.s + 248]
                                            r0 *= a2
                                            a1 = mem64[stack + frame.s + 184]
                                            r0 += a1
                                            r0 <<= 2
                                            a3 = mem64[stack + frame.s + 240]
                                            r0 = mem32[a3 + r0]
                                            r0 &= 0x00FFFFFF
                                            movi @a1, 0x01000000    // bit 24 = textured flag (Studio +96 boost)
                                            r0 |= a1
                                            mem64[stack + frame.s + 224] = r0
                                        end
                                    end
                                end
                            end
                        end
                        r0 = mem64[stack + frame.s + 224]
                        r1 = mem64[stack + frame.s + 208]
                    end
                end
            end
        end
        ret
    end

// ---- Multi-Res Exact Zero-Crossing Sphere Tracer + Optional Error Probe ----
align 4
exact_sdf_render_vp:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(s: u8[320]), align 16
            let g @ abi.s0, rt @ abi.s1, cam @ abi.s2, fb_rgba @ abi.s3, fb_w @ abi.s4
            g = a0
            rt = a1
            cam = mem64[rt + ExactRenderTarget.cam_p]
            fb_rgba = mem64[rt + ExactRenderTarget.rgba]
            fb_w = mem32[rt + ExactRenderTarget.fb_w]

            t0 = mem32[rt + ExactRenderTarget.step]
            if t0 <u 1 then
                t0 = 1
            end
            mem64[stack + frame.s + _E4_STEP] = t0

            t0 = mem32[rt + ExactRenderTarget.y_start]
            mem64[stack + frame.s + _E4_PY] = t0
            t1 = mem32[rt + ExactRenderTarget.y_end]
            a0 = mem32[rt + ExactRenderTarget.vp_h]
            if t1 == 0 then
                t1 = a0
            elseif t1 >u a0 then
                t1 = a0
            end
            mem64[stack + frame.s + _E4_YEND] = t1

            // Grid-space camera basis: GC in Q8.8, DR/DU in Q16.16 (zero pixel-drift at high zoom!)
            a0 = mem64[g + ExactSdf.inv_cell]
            movi @a1, 0x40F0000000000000    // 65536.0 (Q16.16)
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[cam + 96]
            invoke fm.f64_div
            mem64[stack + frame.s + _E4_KSCALE] = r0

            a0 = mem64[cam + 0]
            a1 = mem64[g + ExactSdf.ox]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[g + ExactSdf.inv_cell]
            invoke fm.f64_mul
            a0 := r0
            movi @a1, 0x4070000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_GCX] = r0
            a0 = mem64[cam + 8]
            a1 = mem64[g + ExactSdf.oy]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[g + ExactSdf.inv_cell]
            invoke fm.f64_mul
            a0 := r0
            movi @a1, 0x4070000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_GCY] = r0
            a0 = mem64[cam + 16]
            a1 = mem64[g + ExactSdf.oz]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[g + ExactSdf.inv_cell]
            invoke fm.f64_mul
            a0 := r0
            movi @a1, 0x4070000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_GCZ] = r0

            a0 = mem64[cam + 24]
            a1 = mem64[stack + frame.s + _E4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_DRX] = r0
            a0 = mem64[cam + 32]
            a1 = mem64[stack + frame.s + _E4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_DRY] = r0
            a0 = mem64[cam + 40]
            a1 = mem64[stack + frame.s + _E4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_DRZ] = r0

            a0 = mem64[cam + 48]
            a1 = mem64[stack + frame.s + _E4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_neg
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_DUX] = r0
            a0 = mem64[cam + 56]
            a1 = mem64[stack + frame.s + _E4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_neg
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_DUY] = r0
            a0 = mem64[cam + 64]
            a1 = mem64[stack + frame.s + _E4_KSCALE]
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_neg
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_DUZ] = r0

            a0 = mem64[cam + 72]
            invoke fm.f64_neg
            a0 := r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_RDX] = r0
            a0 = mem64[cam + 80]
            invoke fm.f64_neg
            a0 := r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_RDY] = r0
            a0 = mem64[cam + 88]
            invoke fm.f64_neg
            a0 := r0
            movi @a1, 0x40F0000000000000
            invoke fm.f64_mul
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.s + _E4_RDZ] = r0

            t0 = mem32[rt + ExactRenderTarget.vp_w]
            t0 >>= 1
            mem64[stack + frame.s + _E4_HVW] = t0
            t0 = mem32[rt + ExactRenderTarget.vp_h]
            t0 >>= 1
            mem64[stack + frame.s + _E4_HVH] = t0

            // Background = exact Studio slate 0xFF2C2622 when shade_mode == 2 for apples-to-apples PSNR!
            t0 = mem64[stack + frame.s + _E4_PY]
            t1 = mem64[stack + frame.s + _E4_YEND]
            while t0 <u t1 do
                a2 = mem32[g + ExactSdf.shade_mode]
                if a2 == 2 then
                    movi @a2, 0xFF2C2622
                else
                    a0 = t0
                    a0 <<= 4
                    a1 = mem32[rt + ExactRenderTarget.vp_h]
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
                end
                mem64[stack + frame.s + _E4_BG_COL] = a2

                t0 = 0
                mem64[stack + frame.s + _E4_PX] = t0
                t1 = mem32[rt + ExactRenderTarget.vp_w]
                while t0 <u t1 do
                    // Ray origin pulled back by dim_n voxels along -rd!
                    a0 = t0
                    a1 = mem64[stack + frame.s + _E4_HVW]
                    a0 -= a1
                    a1 = mem64[stack + frame.s + _E4_PY]
                    a2 = mem64[stack + frame.s + _E4_HVH]
                    a1 -= a2
                    a3 = mem32[g + ExactSdf.dim_n]

                    t0 = mem64[stack + frame.s + _E4_DRX]
                    t0 *= a0
                    t1 = mem64[stack + frame.s + _E4_DUX]
                    t1 *= a1
                    t0 += t1
                    if_arch aarch64
                    asr @t0, @t0, 8
                    elseif_arch x86_64
                    sar @t0, 8
                    end
                    a2 = mem64[stack + frame.s + _E4_GCX]
                    t0 += a2
                    a2 = mem64[stack + frame.s + _E4_RDX]
                    a2 *= a3
                    if_arch aarch64
                    asr @a2, @a2, 8
                    elseif_arch x86_64
                    sar @a2, 8
                    end
                    t0 -= a2
                    mem64[stack + frame.s + _E4_ROX] = t0

                    t0 = mem64[stack + frame.s + _E4_DRY]
                    t0 *= a0
                    t1 = mem64[stack + frame.s + _E4_DUY]
                    t1 *= a1
                    t0 += t1
                    if_arch aarch64
                    asr @t0, @t0, 8
                    elseif_arch x86_64
                    sar @t0, 8
                    end
                    a2 = mem64[stack + frame.s + _E4_GCY]
                    t0 += a2
                    a2 = mem64[stack + frame.s + _E4_RDY]
                    a2 *= a3
                    if_arch aarch64
                    asr @a2, @a2, 8
                    elseif_arch x86_64
                    sar @a2, 8
                    end
                    t0 -= a2
                    mem64[stack + frame.s + _E4_ROY] = t0

                    t0 = mem64[stack + frame.s + _E4_DRZ]
                    t0 *= a0
                    t1 = mem64[stack + frame.s + _E4_DUZ]
                    t1 *= a1
                    t0 += t1
                    if_arch aarch64
                    asr @t0, @t0, 8
                    elseif_arch x86_64
                    sar @t0, 8
                    end
                    a2 = mem64[stack + frame.s + _E4_GCZ]
                    t0 += a2
                    a2 = mem64[stack + frame.s + _E4_RDZ]
                    a2 *= a3
                    if_arch aarch64
                    asr @a2, @a2, 8
                    elseif_arch x86_64
                    sar @a2, 8
                    end
                    t0 -= a2
                    mem64[stack + frame.s + _E4_ROZ] = t0

                    // Exact 3-axis Ray-AABB slab against [gmin..gmax]
                    t0 = 0
                    mem64[stack + frame.s + _E4_MARCH_T] = t0
                    t0 = mem32[g + ExactSdf.dim_n]
                    t0 <<= 10
                    mem64[stack + frame.s + _E4_COL] = t0    // 4 * N * 256
                    t0 = 1
                    mem64[stack + frame.s + _E4_HIT] = t0

                    // X slab
                    a1 = mem64[stack + frame.s + _E4_RDX]
                    a2 = a1
                    if a2 <s 0 then
                        a2 = -a2
                    end
                    if a2 >s 64 then
                        a0 = mem32[g + ExactSdf.gmin_x]
                        t0 = mem64[stack + frame.s + _E4_ROX]
                        a0 -= t0
                        a0 <<= 16
                        invoke mops.div_s64_checked
                        mem64[stack + frame.s + _E4_NX] = r0
                        a0 = mem32[g + ExactSdf.gmax_x]
                        t0 = mem64[stack + frame.s + _E4_ROX]
                        a0 -= t0
                        a0 <<= 16
                        a1 = mem64[stack + frame.s + _E4_RDX]
                        invoke mops.div_s64_checked
                        t0 = mem64[stack + frame.s + _E4_NX]
                        t1 = r0
                        if t0 >s t1 then
                            a2 = t0
                        t0 = t1
                        t1 = a2
                        end
                        a2 = mem64[stack + frame.s + _E4_MARCH_T]
                        if t0 >s a2 then
                            mem64[stack + frame.s + _E4_MARCH_T] = t0
                        end
                        a2 = mem64[stack + frame.s + _E4_COL]
                        if t1 <s a2 then
                            mem64[stack + frame.s + _E4_COL] = t1
                        end
                    else
                        t0 = mem64[stack + frame.s + _E4_ROX]
                        a0 = mem32[g + ExactSdf.gmin_x]
                        a1 = mem32[g + ExactSdf.gmax_x]
                        if t0 <s a0 then
                            t1 = 0
                        mem64[stack + frame.s + _E4_HIT] = t1
                        elseif t0 >s a1 then
                            t1 = 0
                        mem64[stack + frame.s + _E4_HIT] = t1
                        end
                    end

                    // Y slab
                    t0 = mem64[stack + frame.s + _E4_HIT]
                    if t0 ~= 0 then
                        a1 = mem64[stack + frame.s + _E4_RDY]
                        a2 = a1
                        if a2 <s 0 then
                            a2 = -a2
                        end
                        if a2 >s 64 then
                            a0 = mem32[g + ExactSdf.gmin_y]
                            t0 = mem64[stack + frame.s + _E4_ROY]
                            a0 -= t0
                            a0 <<= 16
                            invoke mops.div_s64_checked
                            mem64[stack + frame.s + _E4_NX] = r0
                            a0 = mem32[g + ExactSdf.gmax_y]
                            t0 = mem64[stack + frame.s + _E4_ROY]
                            a0 -= t0
                            a0 <<= 16
                            a1 = mem64[stack + frame.s + _E4_RDY]
                            invoke mops.div_s64_checked
                            t0 = mem64[stack + frame.s + _E4_NX]
                            t1 = r0
                            if t0 >s t1 then
                                a2 = t0
                            t0 = t1
                            t1 = a2
                            end
                            a2 = mem64[stack + frame.s + _E4_MARCH_T]
                            if t0 >s a2 then
                                mem64[stack + frame.s + _E4_MARCH_T] = t0
                            end
                            a2 = mem64[stack + frame.s + _E4_COL]
                            if t1 <s a2 then
                                mem64[stack + frame.s + _E4_COL] = t1
                            end
                        else
                            t0 = mem64[stack + frame.s + _E4_ROY]
                            a0 = mem32[g + ExactSdf.gmin_y]
                            a1 = mem32[g + ExactSdf.gmax_y]
                            if t0 <s a0 then
                                t1 = 0
                            mem64[stack + frame.s + _E4_HIT] = t1
                            elseif t0 >s a1 then
                                t1 = 0
                            mem64[stack + frame.s + _E4_HIT] = t1
                            end
                        end
                    end

                    // Z slab
                    t0 = mem64[stack + frame.s + _E4_HIT]
                    if t0 ~= 0 then
                        a1 = mem64[stack + frame.s + _E4_RDZ]
                        a2 = a1
                        if a2 <s 0 then
                            a2 = -a2
                        end
                        if a2 >s 64 then
                            a0 = mem32[g + ExactSdf.gmin_z]
                            t0 = mem64[stack + frame.s + _E4_ROZ]
                            a0 -= t0
                            a0 <<= 16
                            invoke mops.div_s64_checked
                            mem64[stack + frame.s + _E4_NX] = r0
                            a0 = mem32[g + ExactSdf.gmax_z]
                            t0 = mem64[stack + frame.s + _E4_ROZ]
                            a0 -= t0
                            a0 <<= 16
                            a1 = mem64[stack + frame.s + _E4_RDZ]
                            invoke mops.div_s64_checked
                            t0 = mem64[stack + frame.s + _E4_NX]
                            t1 = r0
                            if t0 >s t1 then
                                a2 = t0
                            t0 = t1
                            t1 = a2
                            end
                            a2 = mem64[stack + frame.s + _E4_MARCH_T]
                            if t0 >s a2 then
                                mem64[stack + frame.s + _E4_MARCH_T] = t0
                            end
                            a2 = mem64[stack + frame.s + _E4_COL]
                            if t1 <s a2 then
                                mem64[stack + frame.s + _E4_COL] = t1
                            end
                        else
                            t0 = mem64[stack + frame.s + _E4_ROZ]
                            a0 = mem32[g + ExactSdf.gmin_z]
                            a1 = mem32[g + ExactSdf.gmax_z]
                            if t0 <s a0 then
                                t1 = 0
                            mem64[stack + frame.s + _E4_HIT] = t1
                            elseif t0 >s a1 then
                                t1 = 0
                            mem64[stack + frame.s + _E4_HIT] = t1
                            end
                        end
                    end

                    // Hierarchical Macro-Leap + Exact Zero-Crossing Linear Refinement!
                    t0 = mem64[stack + frame.s + _E4_HIT]
                    a2 = mem64[stack + frame.s + _E4_MARCH_T]
                    a3 = mem64[stack + frame.s + _E4_COL]
                    t1 = 0
                    mem64[stack + frame.s + _E4_HIT] = t1
                    movi @t1, ESDF_EMPTY_DIST
                    mem64[stack + frame.s + _E4_PREVD] = t1
                    mem64[stack + frame.s + _E4_PREVT] = a2
                    if t0 ~= 0 then
                        if a2 <=s a3 then
                            t1 = 0
                            mem64[stack + frame.s + _E4_NX] = t1
                            while t1 <u 128 do
                                a2 = mem64[stack + frame.s + _E4_MARCH_T]
                                a3 = mem64[stack + frame.s + _E4_COL]
                                if a2 >s a3 then
                                    break
                                end

                                a0 = mem64[stack + frame.s + _E4_RDX]
                                a0 *= a2
                                if_arch aarch64
                                asr @a0, @a0, 16
                                elseif_arch x86_64
                                sar @a0, 16
                                end
                                t0 = mem64[stack + frame.s + _E4_ROX]
                                t0 += a0
                                mem64[stack + frame.s + _E4_GX] = t0
                                a0 = mem64[stack + frame.s + _E4_RDY]
                                a0 *= a2
                                if_arch aarch64
                                asr @a0, @a0, 16
                                elseif_arch x86_64
                                sar @a0, 16
                                end
                                t0 = mem64[stack + frame.s + _E4_ROY]
                                t0 += a0
                                mem64[stack + frame.s + _E4_GY] = t0
                                a0 = mem64[stack + frame.s + _E4_RDZ]
                                a0 *= a2
                                if_arch aarch64
                                asr @a0, @a0, 16
                                elseif_arch x86_64
                                sar @a0, 16
                                end
                                t0 = mem64[stack + frame.s + _E4_ROZ]
                                t0 += a0
                                mem64[stack + frame.s + _E4_GZ] = t0

                                // B^3 macro distance lookup
                                a4 = mem32[g + ExactSdf.b_mask]
                                a0 = mem64[stack + frame.s + _E4_GX]
                                if_arch aarch64
                                asr @a0, @a0, 11
                                elseif_arch x86_64
                                sar @a0, 11
                                end
                                if a0 <s 0 then
                                    a0 = 0
                                end
                                if a0 >s a4 then
                                    a0 = a4
                                end
                                a1 = mem64[stack + frame.s + _E4_GY]
                                if_arch aarch64
                                asr @a1, @a1, 11
                                elseif_arch x86_64
                                sar @a1, 11
                                end
                                if a1 <s 0 then
                                    a1 = 0
                                end
                                if a1 >s a4 then
                                    a1 = a4
                                end
                                a3 = mem64[stack + frame.s + _E4_GZ]
                                if_arch aarch64
                                asr @a3, @a3, 11
                                elseif_arch x86_64
                                sar @a3, 11
                                end
                                if a3 <s 0 then
                                    a3 = 0
                                end
                                if a3 >s a4 then
                                    a3 = a4
                                end
                                t0 = mem32[g + ExactSdf.b_shift]
                                if t0 == 7 then
                                    a3 <<= 14
                                    a1 <<= 7
                                elseif t0 == 6 then
                                    a3 <<= 12
                                    a1 <<= 6
                                else
                                    a3 <<= 10
                                    a1 <<= 5
                                end
                                a3 |= a1
                                a3 |= a0
                                t0 = mem64[g + ExactSdf.map_p]
                                movi @a0, ESDF_OFF_MACRO
                                t0 += a0
                                a0 = mem8[t0 + a3]

                                if a0 >=u 2 then
                                    a0 -= 1
                                    movi @a1, 1408
                                    a0 *= a1
                                    t0 = mem64[stack + frame.s + _E4_MARCH_T]
                                    mem64[stack + frame.s + _E4_PREVT] = t0
                                    t0 += a0
                                    mem64[stack + frame.s + _E4_MARCH_T] = t0
                                    movi @t0, ESDF_EMPTY_DIST
                                    mem64[stack + frame.s + _E4_PREVD] = t0
                                elseif a0 == 1 then
                                    t0 = mem64[stack + frame.s + _E4_MARCH_T]
                                    mem64[stack + frame.s + _E4_PREVT] = t0
                                    t0 += 512
                                    mem64[stack + frame.s + _E4_MARCH_T] = t0
                                    movi @t0, ESDF_EMPTY_DIST
                                    mem64[stack + frame.s + _E4_PREVD] = t0
                                else
                                    a0 = g
                                    a1 = mem64[stack + frame.s + _E4_GX]
                                    a2 = mem64[stack + frame.s + _E4_GY]
                                    a3 = mem64[stack + frame.s + _E4_GZ]
                                    invoke exact_sdf_sample
                                    // Exact zero-crossing check: |r0| <= 12 OR signed crossing (prev_d > 0 && r0 <= 0) OR (prev_d < 0 && r0 >= 0)!
                                    t0 = mem64[stack + frame.s + _E4_PREVD]
                                    a4 = 0
                                    if r0 <=s 12 then
                                        movi @t1, -12
                                        if r0 >=s t1 then
                                            a4 = 1
                                        elseif t0 >s 0 then
                                            if t0 <s 1024 then
                                                a4 = 2          // exact front zero-crossing!
                                            end
                                        end
                                    elseif t0 <s 0 then
                                        a4 = 2                  // exact back-of-1-sided-card zero-crossing!
                                    end

                                    if a4 ~= 0 then
                                        if a4 == 2 then
                                            // Exact linear zero-crossing interpolation: t_hit = prev_t + (cur_t - prev_t) * prev_d / (prev_d - r0)
                                            a1 = t0
                                            a1 -= r0    // denom != 0
                                            if a1 ~= 0 then
                                                a0 = mem64[stack + frame.s + _E4_MARCH_T]
                                                a2 = mem64[stack + frame.s + _E4_PREVT]
                                                a0 -= a2
                                                a0 *= t0
                                                invoke mops.div_s64_checked
                                                a2 = mem64[stack + frame.s + _E4_PREVT]
                                                a2 += r0
                                                mem64[stack + frame.s + _E4_MARCH_T] = a2
                                                a0 = mem64[stack + frame.s + _E4_RDX]
                                                a0 *= a2
                                                if_arch aarch64
                                                asr @a0, @a0, 16
                                                elseif_arch x86_64
                                                sar @a0, 16
                                                end
                                                t0 = mem64[stack + frame.s + _E4_ROX]
                                                t0 += a0
                                                mem64[stack + frame.s + _E4_GX] = t0
                                                a0 = mem64[stack + frame.s + _E4_RDY]
                                                a0 *= a2
                                                if_arch aarch64
                                                asr @a0, @a0, 16
                                                elseif_arch x86_64
                                                sar @a0, 16
                                                end
                                                t0 = mem64[stack + frame.s + _E4_ROY]
                                                t0 += a0
                                                mem64[stack + frame.s + _E4_GY] = t0
                                                a0 = mem64[stack + frame.s + _E4_RDZ]
                                                a0 *= a2
                                                if_arch aarch64
                                                asr @a0, @a0, 16
                                                elseif_arch x86_64
                                                sar @a0, 16
                                                end
                                                t0 = mem64[stack + frame.s + _E4_ROZ]
                                                t0 += a0
                                                mem64[stack + frame.s + _E4_GZ] = t0
                                            end
                                        end
                                        t0 = 1
                                        mem64[stack + frame.s + _E4_HIT] = t0
                                        break
                                    end

                                    mem64[stack + frame.s + _E4_PREVD] = r0
                                    t0 = mem64[stack + frame.s + _E4_MARCH_T]
                                    mem64[stack + frame.s + _E4_PREVT] = t0
                                    // Step forward by clamp(0.75 * |r0|, 28, 768)
                                    if r0 <s 0 then
                                        r0 = -r0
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
                                    movi @a1, 768
                                    if r0 >s a1 then
                                        r0 = a1
                                    end
                                    t0 += r0
                                    mem64[stack + frame.s + _E4_MARCH_T] = t0
                                end

                                t1 = mem64[stack + frame.s + _E4_NX]
                                t1 += 1
                                mem64[stack + frame.s + _E4_NX] = t1
                            end
                        end
                    end

                    // 3. Shade Hit + Optional Exact 3D Geometric Error Probe!
                    t0 = mem64[stack + frame.s + _E4_HIT]
                    if t0 ~= 0 then
                        a4 = mem32[g + ExactSdf.shade_mode]
                        if a4 >=u 1 then
                            // SurfaceRef exact UV + backing triangle normal + exact micrometer error!
                            a0 = g
                            a1 = mem64[stack + frame.s + _E4_GX]
                            a2 = mem64[stack + frame.s + _E4_GY]
                            a3 = mem64[stack + frame.s + _E4_GZ]
                            addr_stack @a4, frame.s
                            a4 += _E4_OUTN
                            invoke _esdf_sref_shade
                            mem64[stack + frame.s + _E4_COL] = r0

                            // Record exact geometric error histogram if measure == 1!
                            t0 = mem32[rt + ExactRenderTarget.measure]
                            if t0 ~= 0 then
                                t0 = mem64[g + ExactSdf.err_hits]
                                t0 += 1
                                mem64[g + ExactSdf.err_hits] = t0
                                t0 = mem64[g + ExactSdf.err_sum_um]
                                t0 += r1
                                mem64[g + ExactSdf.err_sum_um] = t0
                                t0 = mem64[g + ExactSdf.err_max_um]
                                if r1 >u t0 then
                                    mem64[g + ExactSdf.err_max_um] = r1
                                end
                                if r1 <=u 100 then
                                    t0 = mem64[g + ExactSdf.err_le100]
                                t0 += 1
                                mem64[g + ExactSdf.err_le100] = t0
                                end
                                if r1 <=u 500 then
                                    t0 = mem64[g + ExactSdf.err_le500]
                                t0 += 1
                                mem64[g + ExactSdf.err_le500] = t0
                                end
                                movi @t1, 2000
                                if r1 <=u t1 then
                                    t0 = mem64[g + ExactSdf.err_le2000]
                                t0 += 1
                                mem64[g + ExactSdf.err_le2000] = t0
                                end
                            end
                        else
                            a0 = g
                            a1 = mem64[stack + frame.s + _E4_GX]
                            a1 >>= 8
                            a2 = mem64[stack + frame.s + _E4_GY]
                            a2 >>= 8
                            a3 = mem64[stack + frame.s + _E4_GZ]
                            a3 >>= 8
                            invoke _esdf_sample_vox_rgb
                            mem64[stack + frame.s + _E4_COL] = r0
                        end

                        a4 = mem32[g + ExactSdf.shade_mode]
                        if a4 == 2 then
                            // Exact 1:1 Triangle-Matched 3-Point Studio Lighting (for apples-to-apples PSNR!)
                            // shade = min(1.0, 0.55 * |dot(N_tri, cam.fwd)| + 0.22 * (N_tri.z*0.5+0.5) + 0.22)
                            a0 = mem64[stack + frame.s + _E4_OUTN + 0]
                            a1 = mem64[stack + frame.s + _E4_RDX]
                            a0 *= a1
                            t0 = mem64[stack + frame.s + _E4_OUTN + 8]
                            t1 = mem64[stack + frame.s + _E4_RDY]
                            t0 *= t1
                            a0 += t0
                            t0 = mem64[stack + frame.s + _E4_OUTN + 16]
                            t1 = mem64[stack + frame.s + _E4_RDZ]
                            t0 *= t1
                            a0 += t0
                            if_arch aarch64
                            asr @a0, @a0, 16
                            elseif_arch x86_64
                            sar @a0, 16
                            end
                            if a0 <s 0 then
                                a0 = -a0    // |ndf| in 0..4096
                            end
                            movi @t0, 141
                            a0 *= t0
                            a0 >>= 12    // 0.55 * 256 = 141
                            t0 = mem64[stack + frame.s + _E4_OUTN + 16]
                            movi @t1, 4096
                            t0 += t1
                            movi @t1, 28
                            t0 *= t1
                            t0 >>= 12    // 0.22*256/2 = 28
                            a2 = a0
                            a2 += t0
                            a2 += 56    // +0.22 * 256 = 56
                            if a2 >s 256 then
                                a2 = 256
                            end

                            a3 = mem64[stack + frame.s + _E4_COL]
                            movi @t0, 0x01000000
                            t0 &= a3
                            if t0 ~= 0 then
                                a2 += 96    // exact Studio textured albedo boost (studio.asm:1362)
                                if a2 >s 256 then
                                    a2 = 256
                                end
                            end
                            a0 = a3
                            a0 &= 0xFF
                            a0 *= a2
                            a0 >>= 8
                            a1 = a0
                            a0 = a3
                            a0 >>= 8
                            a0 &= 0xFF
                            a0 *= a2
                            a0 >>= 8
                            a0 <<= 8
                            a1 |= a0
                            a0 = a3
                            a0 >>= 16
                            a0 &= 0xFF
                            a0 *= a2
                            a0 >>= 8
                            a0 <<= 16
                            a1 |= a0
                            movi @a0, 0xFF000000
                            a1 |= a0
                            mem64[stack + frame.s + _E4_COL] = a1
                        else
                            // SDF Analytical Gradient Normal + 3-Tap Soft SDF Ambient Occlusion!
                            a0 = g
                            a1 = mem64[stack + frame.s + _E4_GX]
                            a1 += ESDF_GRAD_H
                            a2 = mem64[stack + frame.s + _E4_GY]
                            a3 = mem64[stack + frame.s + _E4_GZ]
                            invoke exact_sdf_sample
                            mem64[stack + frame.s + _E4_NX] = r0
                            a0 = g
                            a1 = mem64[stack + frame.s + _E4_GX]
                            a1 -= ESDF_GRAD_H
                            a2 = mem64[stack + frame.s + _E4_GY]
                            a3 = mem64[stack + frame.s + _E4_GZ]
                            invoke exact_sdf_sample
                            t0 = mem64[stack + frame.s + _E4_NX]
                            t0 -= r0
                            mem64[stack + frame.s + _E4_NX] = t0
                            a0 = g
                            a1 = mem64[stack + frame.s + _E4_GX]
                            a2 = mem64[stack + frame.s + _E4_GY]
                            a2 += ESDF_GRAD_H
                            a3 = mem64[stack + frame.s + _E4_GZ]
                            invoke exact_sdf_sample
                            mem64[stack + frame.s + _E4_NY] = r0
                            a0 = g
                            a1 = mem64[stack + frame.s + _E4_GX]
                            a2 = mem64[stack + frame.s + _E4_GY]
                            a2 -= ESDF_GRAD_H
                            a3 = mem64[stack + frame.s + _E4_GZ]
                            invoke exact_sdf_sample
                            t0 = mem64[stack + frame.s + _E4_NY]
                            t0 -= r0
                            mem64[stack + frame.s + _E4_NY] = t0
                            a0 = g
                            a1 = mem64[stack + frame.s + _E4_GX]
                            a2 = mem64[stack + frame.s + _E4_GY]
                            a3 = mem64[stack + frame.s + _E4_GZ]
                            a3 += ESDF_GRAD_H
                            invoke exact_sdf_sample
                            mem64[stack + frame.s + _E4_NZ] = r0
                            a0 = g
                            a1 = mem64[stack + frame.s + _E4_GX]
                            a2 = mem64[stack + frame.s + _E4_GY]
                            a3 = mem64[stack + frame.s + _E4_GZ]
                            a3 -= ESDF_GRAD_H
                            invoke exact_sdf_sample
                            t0 = mem64[stack + frame.s + _E4_NZ]
                            t0 -= r0
                            mem64[stack + frame.s + _E4_NZ] = t0

                            t0 = mem64[stack + frame.s + _E4_NX]
                            t0 *= t0
                            a0 = t0
                            t0 = mem64[stack + frame.s + _E4_NY]
                            t0 *= t0
                            a0 += t0
                            t0 = mem64[stack + frame.s + _E4_NZ]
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
                            a0 = mem64[stack + frame.s + _E4_NX]
                            a0 <<= 12
                            a1 = a3
                            invoke mops.div_s64_checked
                            mem64[stack + frame.s + _E4_NX] = r0
                            a0 = mem64[stack + frame.s + _E4_NY]
                            a0 <<= 12
                            a1 = a3
                            invoke mops.div_s64_checked
                            mem64[stack + frame.s + _E4_NY] = r0
                            a0 = mem64[stack + frame.s + _E4_NZ]
                            a0 <<= 12
                            a1 = a3
                            invoke mops.div_s64_checked
                            mem64[stack + frame.s + _E4_NZ] = r0

                            // Front-facing normal guard
                            a0 = mem64[stack + frame.s + _E4_NX]
                            a1 = mem64[stack + frame.s + _E4_RDX]
                            a0 *= a1
                            t0 = mem64[stack + frame.s + _E4_NY]
                            t1 = mem64[stack + frame.s + _E4_RDY]
                            t0 *= t1
                            a0 += t0
                            t0 = mem64[stack + frame.s + _E4_NZ]
                            t1 = mem64[stack + frame.s + _E4_RDZ]
                            t0 *= t1
                            a0 += t0
                            if a0 >s 0 then
                                t0 = mem64[stack + frame.s + _E4_NX]
                                t0 = -t0
                                mem64[stack + frame.s + _E4_NX] = t0
                                t0 = mem64[stack + frame.s + _E4_NY]
                                t0 = -t0
                                mem64[stack + frame.s + _E4_NY] = t0
                                t0 = mem64[stack + frame.s + _E4_NZ]
                                t0 = -t0
                                mem64[stack + frame.s + _E4_NZ] = t0
                            end

                            // 2-tap crisp SDF AO
                            t0 = 256
                            mem64[stack + frame.s + _E4_AO] = t0
                            a1 = mem64[stack + frame.s + _E4_NX]
                            t1 = 5
                            a1 *= t1
                            if_arch aarch64
                            asr @a1, @a1, 5
                            elseif_arch x86_64
                            sar @a1, 5
                            end
                            t0 = mem64[stack + frame.s + _E4_GX]
                            a1 += t0
                            a2 = mem64[stack + frame.s + _E4_NY]
                            a2 *= t1
                            if_arch aarch64
                            asr @a2, @a2, 5
                            elseif_arch x86_64
                            sar @a2, 5
                            end
                            t0 = mem64[stack + frame.s + _E4_GY]
                            a2 += t0
                            a3 = mem64[stack + frame.s + _E4_NZ]
                            a3 *= t1
                            if_arch aarch64
                            asr @a3, @a3, 5
                            elseif_arch x86_64
                            sar @a3, 5
                            end
                            t0 = mem64[stack + frame.s + _E4_GZ]
                            a3 += t0
                            a0 = g
                            invoke exact_sdf_sample
                            t0 = 640
                            t0 -= r0
                            if t0 >s 0 then
                                t0 >>= 4
                            t1 = mem64[stack + frame.s + _E4_AO]
                            t1 -= t0
                            mem64[stack + frame.s + _E4_AO] = t1
                            end
                            t0 = mem64[stack + frame.s + _E4_AO]
                            if t0 <s 110 then
                                t0 = 110
                            end
                            if t0 >s 256 then
                                t0 = 256
                            end
                            mem64[stack + frame.s + _E4_AO] = t0

                            a0 = mem64[stack + frame.s + _E4_NX]
                            movi @t1, 2250
                            a0 *= t1
                            t0 = mem64[stack + frame.s + _E4_NY]
                            t0 *= t1
                            a0 -= t0
                            t0 = mem64[stack + frame.s + _E4_NZ]
                            movi @t1, 2580
                            t0 *= t1
                            a0 += t0
                            if_arch aarch64
                            asr @a0, @a0, 12
                            elseif_arch x86_64
                            sar @a0, 12
                            end
                            a2 = a0
                            a2 += 1200
                            if a2 <s 0 then
                                a2 = 0
                            end
                            a2 >>= 5
                            t0 = mem64[stack + frame.s + _E4_NZ]
                            movi @t1, 4096
                            t0 += t1
                            t0 >>= 7
                            a2 += 84
                            a2 += t0
                            t0 = mem64[stack + frame.s + _E4_AO]
                            a2 *= t0
                            a2 >>= 8
                            if a2 >s 265 then
                                a2 = 265
                            end

                            a3 = mem64[stack + frame.s + _E4_COL]
                            a0 = a3
                            a0 &= 0xFF
                            a0 *= a2
                            a0 >>= 8
                            if a0 >s 255 then
                                a0 = 255
                            end
                            a1 = a0
                            a0 = a3
                            a0 >>= 8
                            a0 &= 0xFF
                            a0 *= a2
                            a0 >>= 8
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
                            if a0 >s 255 then
                                a0 = 255
                            end
                            a0 <<= 16
                            a1 |= a0
                            movi @a0, 0xFF000000
                            a1 |= a0
                            mem64[stack + frame.s + _E4_COL] = a1
                        end
                    else
                        t0 = mem64[stack + frame.s + _E4_BG_COL]
                        mem64[stack + frame.s + _E4_COL] = t0
                    end

                    // Write pixel (1x1)
                    a3 = mem64[stack + frame.s + _E4_COL]
                    a2 = mem64[stack + frame.s + _E4_PY]
                    t0 = mem32[rt + ExactRenderTarget.vp_y]
                    a2 += t0
                    a2 *= fb_w
                    t0 = mem32[rt + ExactRenderTarget.vp_x]
                    a2 += t0
                    t0 = mem64[stack + frame.s + _E4_PX]
                    a2 += t0
                    a2 <<= 2
                    mem32[fb_rgba + a2] = a3:32

                    t0 = mem64[stack + frame.s + _E4_PX]
                    t0 += 1
                    mem64[stack + frame.s + _E4_PX] = t0
                    t1 = mem32[rt + ExactRenderTarget.vp_w]
                end

                t0 = mem64[stack + frame.s + _E4_PY]
                t0 += 1
                mem64[stack + frame.s + _E4_PY] = t0
                t1 = mem64[stack + frame.s + _E4_YEND]
            end
        end
        ret
    end

end
