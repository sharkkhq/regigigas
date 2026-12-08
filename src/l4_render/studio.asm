// src/l4_render/studio.asm — Layer 4: Zero-GPU CPU Studio Rasterizer (Single & Four-View 512x512 PNG)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/edit_mesh.asm,
//               std/abi/linux.asm, std/mem.asm, std/os/linux.asm, std/gfx/png.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Features:
//   - Caller/mmap-owned StudioFb workspace (RGBA8 + u32 depth buffer + PngScratch + PNG out)
//   - Auto-framed orthographic camera from scene AABB (Isometric 3/4, Front, Right, Top presets)
//   - Exact f64 per-triangle projection & 3-point studio clay lighting + pure-integer inner scanloop
//   - Depth-discontinuity silhouette & SSAO-lite crease pass + RFC 2083 PNG encoding via std/gfx/png.asm

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l3_domain/sdf/grid_sdf.asm" as gsdf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/gfx/png.asm" as png

if_arch x86
    bits 64
end

// ---- Studio Camera View Presets ----
STUDIO_VIEW_ISO     = 0                 // 3/4 Isometric
STUDIO_VIEW_FRONT   = 1                 // -Y looking +Y, up +Z
STUDIO_VIEW_RIGHT   = 2                 // +X looking -X, up +Z
STUDIO_VIEW_TOP     = 3                 // +Z looking -Z, up +Y

// Studio background color (cool drafting slate RGBA8: R=34, G=38, B=44, A=255 -> 0xFF2C2622 LE)
STUDIO_BG_RGBA      = 0xFF2C2622
STUDIO_DIV_RGBA     = 0xFF48423C
STUDIO_Z_FAR        = 0x7FFFFFFF

// ---- Studio Framebuffer Workspace (96 bytes, backed by 1 contiguous mmap) ----
struct StudioFb, layout=c
    rgba:        u64                    // +0   *u32[w * h]
    zbuf:        u64                    // +8   *u32[w * h]
    png_scratch: u8[16]                 // +16  png.PngScratch { buf, cap }
    png_out:     u64                    // +32  *u8[png_cap]
    png_cap:     u64                    // +40
    map_base:    u64                    // +48  raw mmap base for clean munmap
    map_len:     u64                    // +56
    width:       u32                    // +64
    height:      u32                    // +68
    _pad0:       u64                    // +72
    _reserved:   u8[16]                 // +80..95
end
assert StudioFb.SIZE == 96

// ---- Studio Ortho Camera Basis (112 bytes) ----
struct StudioCam, layout=c
    cx:       u64                       // +0   scene center (f64)
    cy:       u64                       // +8
    cz:       u64                       // +16
    rx:       u64                       // +24  right basis vector (f64)
    ry:       u64                       // +32
    rz:       u64                       // +40
    ux:       u64                       // +48  up basis vector (f64)
    uy:       u64                       // +56
    uz:       u64                       // +64
    fx:       u64                       // +72  forward (view-to-eye) vector (f64)
    fy:       u64                       // +80
    fz:       u64                       // +88
    scale:    u64                       // +96  pixels per world unit (f64)
    inv_span: u64                       // +104 1 / (4 * radius) for depth normalization
end
assert StudioCam.SIZE == 112

// ---- Contracts ----

contract studio_fb_init
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract studio_fb_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract studio_clear
    inputs    abi.arg0
    outputs   none
    clobbers  abi.t0, abi.t1, abi.arg1, abi.arg2, flags
    stack_max 0
    stack_net 0
end

contract studio_cam_setup
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

contract studio_draw_mesh_vp
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 896
    stack_net 0
end

contract studio_edge_pass
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract studio_render_single_png
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 1280
    stack_net 0
end

contract studio_render_quad_png
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 1280
    stack_net 0
end

// Per-quadrant independent free-camera state (64 bytes)
struct QuadCam, layout=c
    yaw:    u64                         // +0   f64 azimuth radians
    pitch:  u64                         // +8   f64 elevation radians [-1.55..+1.55]
    pan_x:  u64                         // +16  f64 world-space target pan offset
    pan_y:  u64                         // +24
    pan_z:  u64                         // +32
    zoom:   u64                         // +40  f64 zoom multiplier (default 1.0)
    flags:  u32                         // +48
    _pad:   u32                         // +52
    _res:   u64                         // +56..63
end
assert QuadCam.SIZE == 64

contract studio_quad_cams_init
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract studio_cam_from_quad
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract studio_render_quad_free
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 3584
    stack_net 0
end

// Parallel 4-Quadrant + Multi-Band SDF Render Job Descriptor (640 bytes)
struct QuadJob, layout=c
    fb:        u64                      // +0   *StudioFb
    arr:       u64                      // +8   **EditMesh
    mcnt:      u64                      // +16
    qcams:     u64                      // +24  *QuadCam[4]
    sdf_g:     u64                      // +32  *gsdf.SdfGrid (or 0 for triangle Q3)
    hw:        u64                      // +40  half width
    hh:        u64                      // +48  half height
    sdf_dirty: u32                      // +56  1 = rebuild 256^3 SDF across 8 Z-slabs this frame
    _pad:      u32                      // +60
    scene_inv: u8[96]                   // +64  combined scene MeshInvariants
    cams:      u8[448]                  // +160 precomputed StudioCam[4] (4 * 112B)
    _res:      u8[32]                   // +608..639
end
assert QuadJob.SIZE == 640

contract studio_quad_prepare
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 3584
    stack_net 0
end

contract studio_quad_run_slice
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 3584
    stack_net 0
end

contract studio_quad_finish
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// Viewport rect helper struct (16 bytes)
struct StudioVp, layout=c
    x: u32                              // +0
    y: u32                              // +4
    w: u32                              // +8
    h: u32                              // +12
end
assert StudioVp.SIZE == 16

region text

// ---- Framebuffer Lifecycle ----

// studio_fb_init(arg0=*StudioFb, arg1=width, arg2=height) -> ret0=REGI_OK / error
// Allocates one flat mmap covering rgba + zbuf + PngScratch + png_out.
align 4
studio_fb_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rgba_sz: u64, scr_sz: u64, png_sz: u64, tot_sz: u64), align 16
            let fb @ abi.s0, w @ abi.s1, h @ abi.s2, base @ abi.s3
            fb = a0
            w = a1
            h = a2

            a0 = fb
            a1 = StudioFb.SIZE
            invoke mem.zero

            // rgba_sz = w * h * 4 (aligned up to 64)
            t0 = w
            t0 *= h
            t0 <<= 2
            t0 += 63
            movi @t1, 0xFFFFFFFFFFFFFFC0
            t0 &= t1
            mem64[stack + frame.rgba_sz] = t0

            // scr_sz = 16384 + (w*4 + 1) * h (generous PngScratch >= 9216 + scanlines)
            t0 = w
            t0 <<= 2
            t0 += 1
            t0 *= h
            movi @t1, 16384
            t0 += t1
            t0 += 63
            movi @t1, 0xFFFFFFFFFFFFFFC0
            t0 &= t1
            mem64[stack + frame.scr_sz] = t0

            // png_sz = rgba_sz + 65536 (worst-case stored deflate PNG)
            t0 = mem64[stack + frame.rgba_sz]
            movi @t1, 65536
            t0 += t1
            mem64[stack + frame.png_sz] = t0

            // total = rgba_sz*2 + scr_sz + png_sz rounded up to 4096
            t0 = mem64[stack + frame.rgba_sz]
            t0 <<= 1
            t1 = mem64[stack + frame.scr_sz]
            t0 += t1
            t1 = mem64[stack + frame.png_sz]
            t0 += t1
            t0 += 4095
            movi @t1, 0xFFFFFFFFFFFFF000
            t0 &= t1
            mem64[stack + frame.tot_sz] = t0

            a0 = t0
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                base = r0
                mem64[fb + StudioFb.map_base] = base
                t0 = mem64[stack + frame.tot_sz]
                mem64[fb + StudioFb.map_len] = t0
                mem32[fb + StudioFb.width] = w:32
                mem32[fb + StudioFb.height] = h:32

                mem64[fb + StudioFb.rgba] = base
                t0 = mem64[stack + frame.rgba_sz]
                base += t0
                mem64[fb + StudioFb.zbuf] = base
                base += t0
                mem64[fb + StudioFb.png_scratch + png.PngScratch.buf] = base
                t0 = mem64[stack + frame.scr_sz]
                mem64[fb + StudioFb.png_scratch + png.PngScratch.cap] = t0
                base += t0
                mem64[fb + StudioFb.png_out] = base
                t0 = mem64[stack + frame.png_sz]
                mem64[fb + StudioFb.png_cap] = t0

                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// studio_fb_destroy(arg0=*StudioFb)
align 4
studio_fb_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        frame save abi.lr, abi.s0, align 16
            let fb @ abi.s0
            fb = a0
            a0 = mem64[fb + StudioFb.map_base]
            if a0 ~= 0 then
                a1 = mem64[fb + StudioFb.map_len]
                invoke linux.munmap
            end
            a0 = fb
            a1 = StudioFb.SIZE
            invoke mem.zero
        end
        ret
    end

// studio_clear(arg0=*StudioFb)
align 4
studio_clear:
    do
        let fb @ abi.arg0, p @ abi.arg1, z @ abi.arg2
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = mem32[fb + StudioFb.width]
        t1 = mem32[fb + StudioFb.height]
        t0 *= t1
        p = mem64[fb + StudioFb.rgba]
        z = mem64[fb + StudioFb.zbuf]
        movi @t1, STUDIO_BG_RGBA
        while t0 >u 0 do
            mem32[p] = t1:32
            p += 4
            t0 -= 1
        end

        t0 = mem32[fb + StudioFb.width]
        t1 = mem32[fb + StudioFb.height]
        t0 *= t1
        movi @t1, STUDIO_Z_FAR
        while t0 >u 0 do
            mem32[z] = t1:32
            z += 4
            t0 -= 1
        end
        ret
    end

// ---- Auto-Framed Orthographic Camera Setup ----

// studio_cam_setup(arg0=*StudioCam, arg1=*MeshInvariants scene_bbox, arg2=vp_dim_u64, arg3=view_preset)
align 4
studio_cam_setup:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ext_x: u64, ext_y: u64, ext_z: u64, radius: u64), align 16
            let cam @ abi.s0, inv @ abi.s1, vpdim @ abi.s2, preset @ abi.s3
            cam = a0
            inv = a1
            vpdim = a2
            preset = a3

            // Scene center = (min + max) * 0.5
            a0 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
            a1 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
            invoke fm.f64_add
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[cam + StudioCam.cx] = r0

            a0 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
            a1 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
            invoke fm.f64_add
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[cam + StudioCam.cy] = r0

            a0 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
            a1 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
            invoke fm.f64_add
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[cam + StudioCam.cz] = r0

            // Bounding sphere radius = 0.5 * sqrt(dx^2 + dy^2 + dz^2) (clamped >= 1e-3)
            a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
            a1 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
            invoke fm.f64_sub
            a0 = r0
            a1 = r0
            invoke fm.f64_mul
            mem64[stack + frame.ext_x] = r0

            a0 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
            a1 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
            invoke fm.f64_sub
            a0 = r0
            a1 = r0
            invoke fm.f64_mul
            mem64[stack + frame.ext_y] = r0

            a0 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
            a1 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
            invoke fm.f64_sub
            a0 = r0
            a1 = r0
            invoke fm.f64_mul
            mem64[stack + frame.ext_z] = r0

            a0 = mem64[stack + frame.ext_x]
            a1 = mem64[stack + frame.ext_y]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.ext_z]
            invoke fm.f64_add
            a0 = r0
            invoke fm.f64_sqrt
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            a0 = r0
            movi @a1, 0x3F50624DD2F1A9FC        // 0.001
            invoke fm.f64_max
            mem64[stack + frame.radius] = r0

            // scale = (vpdim * 0.42) / radius
            a0 = vpdim
            invoke fm.i64_to_f64
            a0 = r0
            movi @a1, 0x3FDAE147AE147AE1        // 0.42
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.radius]
            invoke fm.f64_div
            mem64[cam + StudioCam.scale] = r0

            // inv_span = 1.0 / (4.0 * radius)
            a0 = mem64[stack + frame.radius]
            movi @a1, 0x4010000000000000        // 4.0
            invoke fm.f64_mul
            a1 = r0
            movi @a0, fm.F64_ONE
            invoke fm.f64_div
            mem64[cam + StudioCam.inv_span] = r0

            // Basis vectors for the 4 presets (right-handed: right x up = forward toward eye)
            t1 = 0
            if preset == STUDIO_VIEW_FRONT then
                // Eye at -Y: right=(+1,0,0), up=(0,0,+1), fwd=(0,-1,0)
                movi @t0, fm.F64_ONE
                mem64[cam + StudioCam.rx] = t0
                mem64[cam + StudioCam.ry] = t1
                mem64[cam + StudioCam.rz] = t1
                mem64[cam + StudioCam.ux] = t1
                mem64[cam + StudioCam.uy] = t1
                mem64[cam + StudioCam.uz] = t0
                movi @t0, fm.F64_NEG_ONE
                mem64[cam + StudioCam.fx] = t1
                mem64[cam + StudioCam.fy] = t0
                mem64[cam + StudioCam.fz] = t1
            elseif preset == STUDIO_VIEW_RIGHT then
                // Eye at +X: right=(0,+1,0), up=(0,0,+1), fwd=(+1,0,0)
                movi @t0, fm.F64_ONE
                mem64[cam + StudioCam.rx] = t1
                mem64[cam + StudioCam.ry] = t0
                mem64[cam + StudioCam.rz] = t1
                mem64[cam + StudioCam.ux] = t1
                mem64[cam + StudioCam.uy] = t1
                mem64[cam + StudioCam.uz] = t0
                mem64[cam + StudioCam.fx] = t0
                mem64[cam + StudioCam.fy] = t1
                mem64[cam + StudioCam.fz] = t1
            elseif preset == STUDIO_VIEW_TOP then
                // Eye at +Z: right=(+1,0,0), up=(0,+1,0), fwd=(0,0,+1)
                movi @t0, fm.F64_ONE
                mem64[cam + StudioCam.rx] = t0
                mem64[cam + StudioCam.ry] = t1
                mem64[cam + StudioCam.rz] = t1
                mem64[cam + StudioCam.ux] = t1
                mem64[cam + StudioCam.uy] = t0
                mem64[cam + StudioCam.uz] = t1
                mem64[cam + StudioCam.fx] = t1
                mem64[cam + StudioCam.fy] = t1
                mem64[cam + StudioCam.fz] = t0
            else
                // STUDIO_VIEW_ISO: eye toward (+0.612372, -0.612372, +0.500000)
                // right = (+0.707107, +0.707107, 0)
                // up    = (-0.353553, +0.353553, +0.866025)
                movi @t0, 0x3FE6A09E667F3BCD    // +0.70710678
                mem64[cam + StudioCam.rx] = t0
                mem64[cam + StudioCam.ry] = t0
                mem64[cam + StudioCam.rz] = t1

                movi @t0, 0xBFD6A09E667F3BCD    // -0.35355339
                mem64[cam + StudioCam.ux] = t0
                movi @t0, 0x3FD6A09E667F3BCD    // +0.35355339
                mem64[cam + StudioCam.uy] = t0
                movi @t0, 0x3FEBB67AE8584CAA    // +0.86602540
                mem64[cam + StudioCam.uz] = t0

                movi @t0, 0x3FE3988E1409212E    // +0.61237244
                mem64[cam + StudioCam.fx] = t0
                movi @t0, 0xBFE3988E1409212E    // -0.61237244
                mem64[cam + StudioCam.fy] = t0
                movi @t0, fm.F64_HALF           // +0.5
                mem64[cam + StudioCam.fz] = t0
            end
        end
        ret
    end

// ---- Single-Viewport Triangle Rasterizer (f64 projection + 3-point clay lighting + integer scanloop) ----

// studio_draw_mesh_vp(arg0=*StudioFb, arg1=*EditMesh, arg2=*StudioCam, arg3=*StudioVp)
align 4
studio_draw_mesh_vp:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], sx0: i64, sy0: i64, sz0: i64, sx1: i64, sy1: i64, sz1: i64, sx2: i64, sy2: i64, sz2: i64, minx: i64, maxx: i64, miny: i64, maxy: i64, area: i64, inv_area: i64, shade_rgba: u64, shade_fp: u64, vp_cx: u64, vp_cy: u64, vpx0: i64, vpy0: i64, vpx1: i64, vpy1: i64, px: i64, py: i64, tri_i: u64, tmp_v: u64, w0: i64, w1: i64, w2: i64, ex_p: u64, cur_slot: i64, tex_p: u64, tex_w: u64, tex_h: u64, uv_u_p: u64, uv_v_p: u64, ftw: u64, fth: u64, u0: i64, u1: i64, u2: i64, tv0: i64, tv1: i64, tv2: i64, vi0: u64, vi1: u64, vi2: u64), align 16
            let fb @ abi.s0, mp @ abi.s1, cam @ abi.s2, vp @ abi.s3, k @ abi.s4
            fb = a0
            mp = a1
            cam = a2
            vp = a3

            // Check if mesh has UV + decoded RGBA8 textures (slots 0..3) attached via MeshExtra!
            t0 = 0
            mem64[stack + frame.tex_p] = t0
            mem64[stack + frame.ex_p] = t0
            t0 = -1
            mem64[stack + frame.cur_slot] = t0
            t0 = mem32[mp + abi0.EditMesh.flags]
            t0 &= abi0.MESH_FLAG_HAS_EXTRA
            if t0 ~= 0 then
                t1 = mem64[mp + abi0.EditMesh.name_off]
                if t1 ~= 0 then
                    mem64[stack + frame.ex_p] = t1
                    a0 = mem64[t1 + abi0.MeshExtra.uv_u]
                    mem64[stack + frame.uv_u_p] = a0
                    a0 = mem64[t1 + abi0.MeshExtra.uv_v]
                    mem64[stack + frame.uv_v_p] = a0
                    a0 = mem64[t1 + abi0.MeshExtra.tex_rgba]
                    if a0 ~= 0 then
                        mem64[stack + frame.tex_p] = a0
                        t0 = 0
                        mem64[stack + frame.cur_slot] = t0
                        a0 = mem32[t1 + abi0.MeshExtra.tex_w]
                        mem64[stack + frame.tex_w] = a0
                        a0 = mem32[t1 + abi0.MeshExtra.tex_h]
                        mem64[stack + frame.tex_h] = a0
                        a0 = mem64[stack + frame.tex_w]
                        a0 <<= 8
                        invoke fm.i64_to_f64
                        mem64[stack + frame.ftw] = r0
                        a0 = mem64[stack + frame.tex_h]
                        a0 <<= 8
                        invoke fm.i64_to_f64
                        mem64[stack + frame.fth] = r0
                    end
                end
            end

            // Viewport clip bounds [vpx0, vpx1) x [vpy0, vpy1) and f64 centers
            t0 = mem32[vp + StudioVp.x]
            mem64[stack + frame.vpx0] = t0
            t1 = mem32[vp + StudioVp.w]
            t0 += t1
            mem64[stack + frame.vpx1] = t0
            t1 >>= 1
            t0 = mem32[vp + StudioVp.x]
            t0 += t1
            a0 = t0
            invoke fm.i64_to_f64
            mem64[stack + frame.vp_cx] = r0

            t0 = mem32[vp + StudioVp.y]
            mem64[stack + frame.vpy0] = t0
            t1 = mem32[vp + StudioVp.h]
            t0 += t1
            mem64[stack + frame.vpy1] = t0
            t1 >>= 1
            t0 = mem32[vp + StudioVp.y]
            t0 += t1
            a0 = t0
            invoke fm.i64_to_f64
            mem64[stack + frame.vp_cy] = r0

            // Iterate over all triangles in EditMesh
            t0 = 0
            mem64[stack + frame.tri_i] = t0
            t1 = mem32[mp + abi0.EditMesh.tri_count]
            while t0 <u t1 do
                t1 = t0
                t1 <<= 2

                // Load v0, v1, v2 relative to camera center
                a0 = mem64[mp + abi0.EditMesh.tris_i0]
                k = mem32[a0 + t1]
                mem64[stack + frame.vi0] = k
                k <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + k]
                a1 = mem64[cam + StudioCam.cx]
                invoke fm.f64_sub
                addr_stack @t0, frame.v0
                mem64[t0 + fm.Vec3f64.x] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + k]
                a1 = mem64[cam + StudioCam.cy]
                invoke fm.f64_sub
                addr_stack @t0, frame.v0
                mem64[t0 + fm.Vec3f64.y] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + k]
                a1 = mem64[cam + StudioCam.cz]
                invoke fm.f64_sub
                addr_stack @t0, frame.v0
                mem64[t0 + fm.Vec3f64.z] = r0

                t1 = mem64[stack + frame.tri_i]
                t1 <<= 2
                a0 = mem64[mp + abi0.EditMesh.tris_i1]
                k = mem32[a0 + t1]
                mem64[stack + frame.vi1] = k
                k <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + k]
                a1 = mem64[cam + StudioCam.cx]
                invoke fm.f64_sub
                addr_stack @t0, frame.v1
                mem64[t0 + fm.Vec3f64.x] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + k]
                a1 = mem64[cam + StudioCam.cy]
                invoke fm.f64_sub
                addr_stack @t0, frame.v1
                mem64[t0 + fm.Vec3f64.y] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + k]
                a1 = mem64[cam + StudioCam.cz]
                invoke fm.f64_sub
                addr_stack @t0, frame.v1
                mem64[t0 + fm.Vec3f64.z] = r0

                t1 = mem64[stack + frame.tri_i]
                t1 <<= 2
                a0 = mem64[mp + abi0.EditMesh.tris_i2]
                k = mem32[a0 + t1]
                mem64[stack + frame.vi2] = k
                k <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + k]
                a1 = mem64[cam + StudioCam.cx]
                invoke fm.f64_sub
                addr_stack @t0, frame.v2
                mem64[t0 + fm.Vec3f64.x] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + k]
                a1 = mem64[cam + StudioCam.cy]
                invoke fm.f64_sub
                addr_stack @t0, frame.v2
                mem64[t0 + fm.Vec3f64.y] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + k]
                a1 = mem64[cam + StudioCam.cz]
                invoke fm.f64_sub
                addr_stack @t0, frame.v2
                mem64[t0 + fm.Vec3f64.z] = r0

                // Compute unit face normal nrm = normalize((v1-v0) x (v2-v0))
                addr_stack @k, frame.v0
                addr_stack @a2, frame.v1
                a0 = mem64[a2 + fm.Vec3f64.x]
                a1 = mem64[k + fm.Vec3f64.x]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + fm.Vec3f64.x] = r0
                addr_stack @a2, frame.v1
                a0 = mem64[a2 + fm.Vec3f64.y]
                a1 = mem64[k + fm.Vec3f64.y]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + fm.Vec3f64.y] = r0
                addr_stack @a2, frame.v1
                a0 = mem64[a2 + fm.Vec3f64.z]
                a1 = mem64[k + fm.Vec3f64.z]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + fm.Vec3f64.z] = r0

                addr_stack @a2, frame.v2
                a0 = mem64[a2 + fm.Vec3f64.x]
                a1 = mem64[k + fm.Vec3f64.x]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + fm.Vec3f64.x] = r0
                addr_stack @a2, frame.v2
                a0 = mem64[a2 + fm.Vec3f64.y]
                a1 = mem64[k + fm.Vec3f64.y]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + fm.Vec3f64.y] = r0
                addr_stack @a2, frame.v2
                a0 = mem64[a2 + fm.Vec3f64.z]
                a1 = mem64[k + fm.Vec3f64.z]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + fm.Vec3f64.z] = r0

                addr_stack @a0, frame.e1
                addr_stack @a1, frame.e2
                addr_stack @a2, frame.nrm
                invoke fm.vec3_cross
                addr_stack @a0, frame.nrm
                addr_stack @a1, frame.nrm
                invoke fm.vec3_norm

                // Compute 3-point clay lighting intensity in [0.22, 1.0]:
                //   ndf = |dot(nrm, cam.fwd)| (camera-facing key) + hemisphere Z-up fill
                addr_stack @a0, frame.nrm
                a1 = cam
                a1 += StudioCam.fx
                invoke fm.vec3_dot
                a0 = r0
                invoke fm.f64_abs
                a0 = r0
                movi @a1, 0x3FE199999999999A    // 0.55 key weight
                invoke fm.f64_mul
                mem64[stack + frame.tmp_v] = r0

                // Top hemisphere fill: 0.22 * (nrm.z * 0.5 + 0.5)
                addr_stack @t0, frame.nrm
                a0 = mem64[t0 + fm.Vec3f64.z]
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                a0 = r0
                movi @a1, fm.F64_HALF
                invoke fm.f64_add
                a0 = r0
                movi @a1, 0x3FCC28F5C28F5C29    // 0.22
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.tmp_v]
                invoke fm.f64_add
                a0 = r0
                movi @a1, 0x3FCC28F5C28F5C29    // +0.22 ambient floor
                invoke fm.f64_add
                a0 = r0
                movi @a1, fm.F64_ONE
                invoke fm.f64_min
                a0 = r0
                movi @a1, 0x4070000000000000    // * 256.0 -> fixed-point [0..256]
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_to_i64_trunc
                k = r0                          // shade_fp in [0..256]
                mem64[stack + frame.shade_fp] = k

                // Switch active material texture slot if triangle's mat_id (tri_tags[tri_i]) changed!
                t0 = mem64[stack + frame.ex_p]
                if t0 ~= 0 then
                    a0 = mem64[mp + abi0.EditMesh.tri_tags]
                    if a0 ~= 0 then
                        t1 = mem64[stack + frame.tri_i]
                        t1 <<= 1
                        a1 = mem16[a0 + t1]                 // mat_id (0..3)
                        if a1 >u 3 then
                            a1 = 0
                        end
                        a2 = mem64[stack + frame.cur_slot]
                        if a1 ~= a2 then
                            mem64[stack + frame.cur_slot] = a1
                            a3 = 0                          // candidate rgba
                            if a1 >=u 1 then
                                a2 = a1
                                a2 -= 1
                                k = 24
                                a2 *= k
                                k = t0
                                k += abi0.MeshExtra.tex_extra
                                k += a2
                                a3 = mem64[k + 0]
                                if a3 ~= 0 then
                                    mem64[stack + frame.tex_p] = a3
                                    a0 = mem32[k + 8]
                                    mem64[stack + frame.tex_w] = a0
                                    a0 = mem32[k + 12]
                                    mem64[stack + frame.tex_h] = a0
                                end
                            end
                            if a3 == 0 then
                                a3 = mem64[t0 + abi0.MeshExtra.tex_rgba]
                                mem64[stack + frame.tex_p] = a3
                                a0 = mem32[t0 + abi0.MeshExtra.tex_w]
                                mem64[stack + frame.tex_w] = a0
                                a0 = mem32[t0 + abi0.MeshExtra.tex_h]
                                mem64[stack + frame.tex_h] = a0
                            end
                            if a3 ~= 0 then
                                a0 = mem64[stack + frame.tex_w]
                                a0 <<= 8
                                invoke fm.i64_to_f64
                                mem64[stack + frame.ftw] = r0
                                a0 = mem64[stack + frame.tex_h]
                                a0 <<= 8
                                invoke fm.i64_to_f64
                                mem64[stack + frame.fth] = r0
                            end
                        end
                    end
                end

                // If textured, precompute per-vertex fixed-point texel coords (u * tex_w * 256, v * tex_h * 256)
                t0 = mem64[stack + frame.tex_p]
                if t0 ~= 0 then
                    t1 = mem64[stack + frame.vi0]
                    t1 <<= 2
                    a0 = mem64[stack + frame.uv_u_p]
                    a0 = mem32[a0 + t1]
                    invoke fm.f32_to_f64_bits
                    a0 = r0
                    a1 = mem64[stack + frame.ftw]
                    invoke fm.f64_mul
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.u0] = r0

                    t1 = mem64[stack + frame.vi0]
                    t1 <<= 2
                    a0 = mem64[stack + frame.uv_v_p]
                    a0 = mem32[a0 + t1]
                    invoke fm.f32_to_f64_bits
                    a0 = r0
                    a1 = mem64[stack + frame.fth]
                    invoke fm.f64_mul
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.tv0] = r0

                    t1 = mem64[stack + frame.vi1]
                    t1 <<= 2
                    a0 = mem64[stack + frame.uv_u_p]
                    a0 = mem32[a0 + t1]
                    invoke fm.f32_to_f64_bits
                    a0 = r0
                    a1 = mem64[stack + frame.ftw]
                    invoke fm.f64_mul
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.u1] = r0

                    t1 = mem64[stack + frame.vi1]
                    t1 <<= 2
                    a0 = mem64[stack + frame.uv_v_p]
                    a0 = mem32[a0 + t1]
                    invoke fm.f32_to_f64_bits
                    a0 = r0
                    a1 = mem64[stack + frame.fth]
                    invoke fm.f64_mul
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.tv1] = r0

                    t1 = mem64[stack + frame.vi2]
                    t1 <<= 2
                    a0 = mem64[stack + frame.uv_u_p]
                    a0 = mem32[a0 + t1]
                    invoke fm.f32_to_f64_bits
                    a0 = r0
                    a1 = mem64[stack + frame.ftw]
                    invoke fm.f64_mul
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.u2] = r0

                    t1 = mem64[stack + frame.vi2]
                    t1 <<= 2
                    a0 = mem64[stack + frame.uv_v_p]
                    a0 = mem32[a0 + t1]
                    invoke fm.f32_to_f64_bits
                    a0 = r0
                    a1 = mem64[stack + frame.fth]
                    invoke fm.f64_mul
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.tv2] = r0
                end
                k = mem64[stack + frame.shade_fp]

                // Modulate mesh.mat_rgba by shade_fp >> 8
                t0 = mem32[mp + abi0.EditMesh.mat_rgba]
                a0 = t0
                a0 &= 0xFF
                a0 *= k
                a0 >>= 8                        // R
                a1 = t0
                a1 >>= 8
                a1 &= 0xFF
                a1 *= k
                a1 >>= 8                        // G
                a1 <<= 8
                a0 |= a1
                a1 = t0
                a1 >>= 16
                a1 &= 0xFF
                a1 *= k
                a1 >>= 8                        // B
                a1 <<= 16
                a0 |= a1
                movi @t1, 0xFF000000
                a0 |= t1
                mem64[stack + frame.shade_rgba] = a0

                // Project v0, v1, v2 to integer screen coords (sx, sy) and quantized depth sz in [0..0x00FFFFFF]
                // Vertex 0:
                addr_stack @a0, frame.v0
                a1 = cam
                a1 += StudioCam.rx
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[cam + StudioCam.scale]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.vp_cx]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.sx0] = r0

                addr_stack @a0, frame.v0
                a1 = cam
                a1 += StudioCam.ux
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[cam + StudioCam.scale]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.vp_cy]
                invoke fm.f64_sub
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.sy0] = r0

                addr_stack @a0, frame.v0
                a1 = cam
                a1 += StudioCam.fx
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[cam + StudioCam.inv_span]
                invoke fm.f64_mul
                a1 = r0
                movi @a0, fm.F64_HALF
                invoke fm.f64_sub
                a0 = r0
                movi @a1, 0x416FFFFFE0000000    // 16777215.0 (smaller = closer to eye!)
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.sz0] = r0

                // Vertex 1:
                addr_stack @a0, frame.v1
                a1 = cam
                a1 += StudioCam.rx
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[cam + StudioCam.scale]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.vp_cx]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.sx1] = r0

                addr_stack @a0, frame.v1
                a1 = cam
                a1 += StudioCam.ux
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[cam + StudioCam.scale]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.vp_cy]
                invoke fm.f64_sub
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.sy1] = r0

                addr_stack @a0, frame.v1
                a1 = cam
                a1 += StudioCam.fx
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[cam + StudioCam.inv_span]
                invoke fm.f64_mul
                a1 = r0
                movi @a0, fm.F64_HALF
                invoke fm.f64_sub
                a0 = r0
                movi @a1, 0x416FFFFFE0000000
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.sz1] = r0

                // Vertex 2:
                addr_stack @a0, frame.v2
                a1 = cam
                a1 += StudioCam.rx
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[cam + StudioCam.scale]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.vp_cx]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.sx2] = r0

                addr_stack @a0, frame.v2
                a1 = cam
                a1 += StudioCam.ux
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[cam + StudioCam.scale]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.vp_cy]
                invoke fm.f64_sub
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.sy2] = r0

                addr_stack @a0, frame.v2
                a1 = cam
                a1 += StudioCam.fx
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[cam + StudioCam.inv_span]
                invoke fm.f64_mul
                a1 = r0
                movi @a0, fm.F64_HALF
                invoke fm.f64_sub
                a0 = r0
                movi @a1, 0x416FFFFFE0000000
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.sz2] = r0

                // Signed 2D triangle area = (sx1-sx0)*(sy2-sy0) - (sy1-sy0)*(sx2-sx0)
                t0 = mem64[stack + frame.sx1]
                t1 = mem64[stack + frame.sx0]
                t0 -= t1
                a0 = mem64[stack + frame.sy2]
                a1 = mem64[stack + frame.sy0]
                a0 -= a1
                t0 *= a0

                t1 = mem64[stack + frame.sy1]
                a0 = mem64[stack + frame.sy0]
                t1 -= a0
                a0 = mem64[stack + frame.sx2]
                a1 = mem64[stack + frame.sx0]
                a0 -= a1
                t1 *= a0
                t0 -= t1
                // Render both orientations cleanly (swap v1<->v2 if area < 0 so edge functions are >= 0!)
                if t0 <s 0 then
                    t1 = 0
                    t1 -= t0
                    t0 = t1
                    a0 = mem64[stack + frame.sx1]
                    a1 = mem64[stack + frame.sx2]
                    mem64[stack + frame.sx1] = a1
                    mem64[stack + frame.sx2] = a0
                    a0 = mem64[stack + frame.sy1]
                    a1 = mem64[stack + frame.sy2]
                    mem64[stack + frame.sy1] = a1
                    mem64[stack + frame.sy2] = a0
                    a0 = mem64[stack + frame.sz1]
                    a1 = mem64[stack + frame.sz2]
                    mem64[stack + frame.sz1] = a1
                    mem64[stack + frame.sz2] = a0
                    a0 = mem64[stack + frame.u1]
                    a1 = mem64[stack + frame.u2]
                    mem64[stack + frame.u1] = a1
                    mem64[stack + frame.u2] = a0
                    a0 = mem64[stack + frame.tv1]
                    a1 = mem64[stack + frame.tv2]
                    mem64[stack + frame.tv1] = a1
                    mem64[stack + frame.tv2] = a0
                end
                mem64[stack + frame.area] = t0

                if t0 >s 0 then
                    // Precompute fixed-point reciprocal inv_area = floor(16777216.0 / area) ONCE per triangle!
                    a0 = t0
                    invoke fm.i64_to_f64
                    a1 = r0
                    movi @a0, 0x4170000000000000        // 16777216.0 (2^24)
                    invoke fm.f64_div
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.inv_area] = r0

                    // Screen-space bounding box clipped to viewport [vpx0..vpx1-1] x [vpy0..vpy1-1]
                    t0 = mem64[stack + frame.sx0]
                    t1 = mem64[stack + frame.sx1]
                    if t1 <s t0 then
                        t0 = t1
                    end
                    t1 = mem64[stack + frame.sx2]
                    if t1 <s t0 then
                        t0 = t1
                    end
                    t1 = mem64[stack + frame.vpx0]
                    if t0 <s t1 then
                        t0 = t1
                    end
                    mem64[stack + frame.minx] = t0

                    t0 = mem64[stack + frame.sx0]
                    t1 = mem64[stack + frame.sx1]
                    if t1 >s t0 then
                        t0 = t1
                    end
                    t1 = mem64[stack + frame.sx2]
                    if t1 >s t0 then
                        t0 = t1
                    end
                    t1 = mem64[stack + frame.vpx1]
                    t1 -= 1
                    if t0 >s t1 then
                        t0 = t1
                    end
                    mem64[stack + frame.maxx] = t0

                    t0 = mem64[stack + frame.sy0]
                    t1 = mem64[stack + frame.sy1]
                    if t1 <s t0 then
                        t0 = t1
                    end
                    t1 = mem64[stack + frame.sy2]
                    if t1 <s t0 then
                        t0 = t1
                    end
                    t1 = mem64[stack + frame.vpy0]
                    if t0 <s t1 then
                        t0 = t1
                    end
                    mem64[stack + frame.miny] = t0

                    t0 = mem64[stack + frame.sy0]
                    t1 = mem64[stack + frame.sy1]
                    if t1 >s t0 then
                        t0 = t1
                    end
                    t1 = mem64[stack + frame.sy2]
                    if t1 >s t0 then
                        t0 = t1
                    end
                    t1 = mem64[stack + frame.vpy1]
                    t1 -= 1
                    if t0 >s t1 then
                        t0 = t1
                    end
                    mem64[stack + frame.maxy] = t0

                    // Pure-integer half-space rasterization loop!
                    t0 = mem64[stack + frame.miny]
                    mem64[stack + frame.py] = t0
                    t1 = mem64[stack + frame.maxy]
                    while t0 <=s t1 do
                        a0 = mem64[stack + frame.minx]
                        mem64[stack + frame.px] = a0
                        a1 = mem64[stack + frame.maxx]
                        while a0 <=s a1 do
                            // w0 = (sx2-sx1)*(py-sy1) - (sy2-sy1)*(px-sx1)
                            t0 = mem64[stack + frame.sx2]
                            t1 = mem64[stack + frame.sx1]
                            t0 -= t1
                            k = mem64[stack + frame.py]
                            t1 = mem64[stack + frame.sy1]
                            k -= t1
                            t0 *= k
                            t1 = mem64[stack + frame.sy2]
                            k = mem64[stack + frame.sy1]
                            t1 -= k
                            k = a0
                            a2 = mem64[stack + frame.sx1]
                            k -= a2
                            t1 *= k
                            t0 -= t1
                            if t0 >=s 0 then
                                mem64[stack + frame.w0] = t0
                                // w1 = (sx0-sx2)*(py-sy2) - (sy0-sy2)*(px-sx2)
                                t0 = mem64[stack + frame.sx0]
                                t1 = mem64[stack + frame.sx2]
                                t0 -= t1
                                k = mem64[stack + frame.py]
                                t1 = mem64[stack + frame.sy2]
                                k -= t1
                                t0 *= k
                                t1 = mem64[stack + frame.sy0]
                                k = mem64[stack + frame.sy2]
                                t1 -= k
                                k = a0
                                a2 = mem64[stack + frame.sx2]
                                k -= a2
                                t1 *= k
                                t0 -= t1
                                if t0 >=s 0 then
                                    mem64[stack + frame.w1] = t0
                                    // w2 = area - w0 - w1
                                    t1 = mem64[stack + frame.area]
                                    k = mem64[stack + frame.w0]
                                    t1 -= k
                                    t1 -= t0
                                    if t1 >=s 0 then
                                        mem64[stack + frame.w2] = t1
                                        // Interpolate depth z = (w0*sz0 + w1*sz1 + w2*sz2) / area
                                        k = mem64[stack + frame.w0]
                                        a2 = mem64[stack + frame.sz0]
                                        k *= a2
                                        a2 = mem64[stack + frame.w1]
                                        a3 = mem64[stack + frame.sz1]
                                        a2 *= a3
                                        k += a2
                                        a2 = mem64[stack + frame.sz2]
                                        t1 *= a2
                                        k += t1
                                        // Non-negative fixed-point depth multiply: (k >> 8) * inv_area >> 16
                                        if k <s 0 then
                                            k = 0
                                        end
                                        k >>= 8
                                        a2 = mem64[stack + frame.inv_area]
                                        k *= a2
                                        k >>= 16

                                        // Pixel index = (py * fb.width + px) * 4
                                        t0 = mem64[stack + frame.py]
                                        t1 = mem32[fb + StudioFb.width]
                                        t0 *= t1
                                        t0 += a0
                                        t0 <<= 2

                                        a2 = mem64[fb + StudioFb.zbuf]
                                        t1 = mem32[a2 + t0]
                                        if k <u t1 then
                                            a3 = mem64[stack + frame.tex_p]
                                            if a3 == 0 then
                                                mem32[a2 + t0] = k:32
                                                a2 = mem64[fb + StudioFb.rgba]
                                                t1 = mem64[stack + frame.shade_rgba]
                                                mem32[a2 + t0] = t1:32
                                            else
                                                // Barycentric UV sample + 3-point lighting modulation + alpha cutout!
                                                mem64[stack + frame.tmp_v] = k      // save z
                                                // ux = (w0*u0 + w1*u1 + w2*u2) * inv_area >> 32 (signed-safe!)
                                                k = mem64[stack + frame.w0]
                                                a2 = mem64[stack + frame.u0]
                                                k *= a2
                                                a2 = mem64[stack + frame.w1]
                                                t1 = mem64[stack + frame.u1]
                                                a2 *= t1
                                                k += a2
                                                a2 = mem64[stack + frame.w2]
                                                t1 = mem64[stack + frame.u2]
                                                a2 *= t1
                                                k += a2
                                                if k <s 0 then
                                                    k = -k
                                                    k >>= 8
                                                    a2 = mem64[stack + frame.inv_area]
                                                    k *= a2
                                                    k >>= 24
                                                    k = -k
                                                else
                                                    k >>= 8
                                                    a2 = mem64[stack + frame.inv_area]
                                                    k *= a2
                                                    k >>= 24
                                                end
                                                a2 = mem64[stack + frame.tex_w]
                                                a2 -= 1
                                                k &= a2                             // tx wrapped [0..tex_w-1]
                                                a3 = k                              // save tx in a3

                                                // ty = (w0*tv0 + w1*tv1 + w2*tv2) * inv_area >> 32
                                                k = mem64[stack + frame.w0]
                                                a2 = mem64[stack + frame.tv0]
                                                k *= a2
                                                a2 = mem64[stack + frame.w1]
                                                t1 = mem64[stack + frame.tv1]
                                                a2 *= t1
                                                k += a2
                                                a2 = mem64[stack + frame.w2]
                                                t1 = mem64[stack + frame.tv2]
                                                a2 *= t1
                                                k += a2
                                                if k <s 0 then
                                                    k = -k
                                                    k >>= 8
                                                    a2 = mem64[stack + frame.inv_area]
                                                    k *= a2
                                                    k >>= 24
                                                    k = -k
                                                else
                                                    k >>= 8
                                                    a2 = mem64[stack + frame.inv_area]
                                                    k *= a2
                                                    k >>= 24
                                                end
                                                a2 = mem64[stack + frame.tex_h]
                                                a2 -= 1
                                                k &= a2                             // ty wrapped [0..tex_h-1]

                                                // Sample texel at (ty * tex_w + tx) * 4
                                                a2 = mem64[stack + frame.tex_w]
                                                k *= a2
                                                k += a3
                                                k <<= 2
                                                a2 = mem64[stack + frame.tex_p]
                                                t1 = mem32[a2 + k]                  // [R, G, B, A]

                                                // Opaque PBR albedo modulated by studio shading (EQ2 alpha stores specular gloss!)
                                                k = mem64[stack + frame.shade_fp]
                                                k += 96
                                                if k >u 256 then
                                                    k = 256
                                                end
                                                a2 = t1
                                                a2 &= 0xFF
                                                a2 *= k
                                                a2 >>= 8                        // R
                                                a3 = t1
                                                a3 >>= 8
                                                a3 &= 0xFF
                                                a3 *= k
                                                a3 >>= 8                        // G
                                                a3 <<= 8
                                                a2 |= a3
                                                a3 = t1
                                                a3 >>= 16
                                                a3 &= 0xFF
                                                a3 *= k
                                                a3 >>= 8                        // B
                                                a3 <<= 16
                                                a2 |= a3
                                                movi @a3, 0xFF000000
                                                a2 |= a3

                                                a3 = mem64[fb + StudioFb.zbuf]
                                                k = mem64[stack + frame.tmp_v]
                                                mem32[a3 + t0] = k:32
                                                a3 = mem64[fb + StudioFb.rgba]
                                                mem32[a3 + t0] = a2:32
                                            end
                                        end
                                    end
                                end
                            end
                            a0 = mem64[stack + frame.px]
                            a0 += 1
                            mem64[stack + frame.px] = a0
                            a1 = mem64[stack + frame.maxx]
                        end
                        t0 = mem64[stack + frame.py]
                        t0 += 1
                        mem64[stack + frame.py] = t0
                        t1 = mem64[stack + frame.maxy]
                    end
                end

                t0 = mem64[stack + frame.tri_i]
                t0 += 1
                mem64[stack + frame.tri_i] = t0
                t1 = mem32[mp + abi0.EditMesh.tri_count]
            end
        end
        ret
    end

// ---- Depth-Discontinuity Silhouette & SSAO-Lite Crease Post-Pass ----

// studio_edge_pass(arg0=*StudioFb)
align 4
studio_edge_pass:
    do
        let fb @ abi.arg0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(w: u64, h: u64, y: u64, x: u64), align 16
            let fbp @ abi.s0, rgba @ abi.s1, zbuf @ abi.s2, stride @ abi.s3, thr @ abi.s4
            fbp = fb
            rgba = mem64[fbp + StudioFb.rgba]
            zbuf = mem64[fbp + StudioFb.zbuf]
            t0 = mem32[fbp + StudioFb.width]
            mem64[stack + frame.w] = t0
            stride = t0
            stride <<= 2
            t0 = mem32[fbp + StudioFb.height]
            mem64[stack + frame.h] = t0
            movi @thr, 650000           // true silhouette / overlap depth-jump threshold (clean organic limbs!)

            t0 = 1
            mem64[stack + frame.y] = t0
            t1 = mem64[stack + frame.h]
            t1 -= 1
            while t0 <u t1 do
                let a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
                a1 = 1
                mem64[stack + frame.x] = a1
                a2 = mem64[stack + frame.w]
                a2 -= 1
                while a1 <u a2 do
                    // Byte offset = (y * w + x) * 4
                    t0 = mem64[stack + frame.y]
                    t1 = mem64[stack + frame.w]
                    t0 *= t1
                    t0 += a1
                    t0 <<= 2

                    a3 = mem32[zbuf + t0]
                    movi @t1, STUDIO_Z_FAR
                    if a3 ~= t1 then
                        // Check right & bottom neighbor depth difference
                        a1 = t0
                        a1 += 4
                        t1 = mem32[zbuf + a1]
                        if t1 >u a3 then
                            t1 -= a3
                        else
                            a1 = a3
                            a1 -= t1
                            t1 = a1
                        end
                        if t1 <=u thr then
                            t1 = t0
                            t1 += stride
                            t1 = mem32[zbuf + t1]
                            if t1 >u a3 then
                                t1 -= a3
                            else
                                a3 -= t1
                                t1 = a3
                            end
                        end
                        if t1 >u thr then
                            // Crisp dark silhouette / crease outline (55% RGB)
                            a3 = mem32[rgba + t0]
                            t1 = a3
                            t1 &= 0xFF
                            t1 >>= 1
                            a1 = a3
                            a1 >>= 8
                            a1 &= 0xFF
                            a1 >>= 1
                            a1 <<= 8
                            t1 |= a1
                            a1 = a3
                            a1 >>= 16
                            a1 &= 0xFF
                            a1 >>= 1
                            a1 <<= 16
                            t1 |= a1
                            movi @a1, 0xFF000000
                            t1 |= a1
                            mem32[rgba + t0] = t1:32
                        end
                    end

                    a1 = mem64[stack + frame.x]
                    a1 += 1
                    mem64[stack + frame.x] = a1
                    a2 = mem64[stack + frame.w]
                    a2 -= 1
                end
                t0 = mem64[stack + frame.y]
                t0 += 1
                mem64[stack + frame.y] = t0
                t1 = mem64[stack + frame.h]
                t1 -= 1
            end
        end
        ret
    end

// ---- High-Level Scene Renderers (Single View & Four-View / Quad PNG) ----

// studio_render_single_png(arg0=*StudioFb, arg1=**EditMesh array, arg2=mesh_count, arg3=view_preset)
//   -> (ret0=png_bytes, ret1=status)
align 4
studio_render_single_png:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scene_inv: u8[96], tmp_inv: u8[96], cam: u8[112], vp: u8[16]), align 16
            let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, preset @ abi.s3, i @ abi.s4
            fb = a0
            arr = a1
            cnt = a2
            preset = a3

            // Clear framebuffer
            a0 = fb
            invoke studio_clear

            // Compute combined scene AABB
            addr_stack @a0, frame.scene_inv
            movi @t0, fm.F64_POS_INF
            mem64[a0 + abi0.MeshInvariants.bbox_min_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_z] = t0
            movi @t0, fm.F64_NEG_INF
            mem64[a0 + abi0.MeshInvariants.bbox_max_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_z] = t0

            i = 0
            while i <u cnt do
                t0 = i
                t0 <<= 3
                a0 = mem64[arr + t0]
                addr_stack @a1, frame.tmp_inv
                invoke em.mesh_compute_invariants

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_x] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_y] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_z] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_x] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_y] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_z] = r0

                i += 1
            end

            // Setup full-viewport camera (using min(w, h) for true 1:1 aspect ratio!) & rasterize all meshes
            addr_stack @a0, frame.cam
            addr_stack @a1, frame.scene_inv
            a2 = mem32[fb + StudioFb.width]
            t0 = mem32[fb + StudioFb.height]
            if t0 <u a2 then
                a2 = t0
            end
            a3 = preset
            invoke studio_cam_setup

            addr_stack @t0, frame.vp
            t1 = 0
            mem32[t0 + StudioVp.x] = t1:32
            mem32[t0 + StudioVp.y] = t1:32
            t1 = mem32[fb + StudioFb.width]
            mem32[t0 + StudioVp.w] = t1:32
            t1 = mem32[fb + StudioFb.height]
            mem32[t0 + StudioVp.h] = t1:32

            i = 0
            while i <u cnt do
                t0 = i
                t0 <<= 3
                a0 = fb
                a1 = mem64[arr + t0]
                addr_stack @a2, frame.cam
                addr_stack @a3, frame.vp
                invoke studio_draw_mesh_vp
                i += 1
            end

            // Silhouette edge pass
            a0 = fb
            invoke studio_edge_pass

            // Encode RFC 2083 PNG via official std/gfx/png.asm (skip if png_cap == 0 for live native preview!)
            a4 = mem64[fb + StudioFb.png_cap]
            if a4 == 0 then
                r0 = 0
                r1 = abi0.REGI_OK
            else
                a0 = mem64[fb + StudioFb.rgba]
                a1 = mem32[fb + StudioFb.width]
                a2 = mem32[fb + StudioFb.height]
                a3 = mem64[fb + StudioFb.png_out]
                a5 = fb
                a5 += StudioFb.png_scratch
                invoke png.png_encode
                if r1 == 0 then
                    r0 = 0
                    r1 = abi0.REGI_ERR_IO
                else
                    r1 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// studio_render_quad_png(arg0=*StudioFb, arg1=**EditMesh array, arg2=mesh_count)
//   -> (ret0=png_bytes, ret1=status)
// Renders 4-view orthographic/isometric sheet (TL=Iso, TR=Front, BL=Right, BR=Top) into one PNG!
align 4
studio_render_quad_png:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scene_inv: u8[96], tmp_inv: u8[96], cam: u8[112], vp: u8[16], hw: u64, hh: u64), align 16
            let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, q @ abi.s3, i @ abi.s4
            fb = a0
            arr = a1
            cnt = a2

            a0 = fb
            invoke studio_clear

            t0 = mem32[fb + StudioFb.width]
            t0 >>= 1
            mem64[stack + frame.hw] = t0
            t0 = mem32[fb + StudioFb.height]
            t0 >>= 1
            mem64[stack + frame.hh] = t0

            // Combined scene AABB
            addr_stack @a0, frame.scene_inv
            movi @t0, fm.F64_POS_INF
            mem64[a0 + abi0.MeshInvariants.bbox_min_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_z] = t0
            movi @t0, fm.F64_NEG_INF
            mem64[a0 + abi0.MeshInvariants.bbox_max_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_z] = t0

            i = 0
            while i <u cnt do
                t0 = i
                t0 <<= 3
                a0 = mem64[arr + t0]
                addr_stack @a1, frame.tmp_inv
                invoke em.mesh_compute_invariants

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_x] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_y] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_z] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_x] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_y] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_z] = r0

                i += 1
            end

            // Render 4 quadrants: q=0 (TL Iso), q=1 (TR Front), q=2 (BL Right), q=3 (BR Top)
            q = 0
            while q <u 4 do
                addr_stack @a0, frame.cam
                addr_stack @a1, frame.scene_inv
                a2 = mem64[stack + frame.hw]
                t0 = mem64[stack + frame.hh]
                if t0 <u a2 then
                    a2 = t0
                end
                a3 = q
                invoke studio_cam_setup

                addr_stack @t0, frame.vp
                t1 = q
                t1 &= 1
                if t1 ~= 0 then
                    t1 = mem64[stack + frame.hw]
                end
                mem32[t0 + StudioVp.x] = t1:32

                t1 = q
                t1 &= 2
                if t1 ~= 0 then
                    t1 = mem64[stack + frame.hh]
                end
                mem32[t0 + StudioVp.y] = t1:32

                t1 = mem64[stack + frame.hw]
                mem32[t0 + StudioVp.w] = t1:32
                t1 = mem64[stack + frame.hh]
                mem32[t0 + StudioVp.h] = t1:32

                i = 0
                while i <u cnt do
                    t0 = i
                    t0 <<= 3
                    a0 = fb
                    a1 = mem64[arr + t0]
                    addr_stack @a2, frame.cam
                    addr_stack @a3, frame.vp
                    invoke studio_draw_mesh_vp
                    i += 1
                end
                q += 1
            end

            // Silhouette edge pass
            a0 = fb
            invoke studio_edge_pass

            // Draw clean 1px quadrant divider crosshair
            i = 0
            t0 = mem32[fb + StudioFb.width]
            a1 = mem64[fb + StudioFb.rgba]
            movi @a2, STUDIO_DIV_RGBA
            while i <u t0 do
                t1 = mem64[stack + frame.hh]
                t1 *= t0
                t1 += i
                t1 <<= 2
                mem32[a1 + t1] = a2:32
                i += 1
            end
            i = 0
            t0 = mem32[fb + StudioFb.height]
            a0 = mem32[fb + StudioFb.width]
            while i <u t0 do
                t1 = i
                t1 *= a0
                a3 = mem64[stack + frame.hw]
                t1 += a3
                t1 <<= 2
                mem32[a1 + t1] = a2:32
                i += 1
            end

            // Encode RFC 2083 PNG (skip if png_cap == 0 for native live preview!)
            a4 = mem64[fb + StudioFb.png_cap]
            if a4 == 0 then
                r0 = 0
                r1 = abi0.REGI_OK
            else
                a0 = mem64[fb + StudioFb.rgba]
                a1 = mem32[fb + StudioFb.width]
                a2 = mem32[fb + StudioFb.height]
                a3 = mem64[fb + StudioFb.png_out]
                a5 = fb
                a5 += StudioFb.png_scratch
                invoke png.png_encode
                if r1 == 0 then
                    r0 = 0
                    r1 = abi0.REGI_ERR_IO
                else
                    r1 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- General-Purpose Independent Per-Quadrant Free Camera (QuadCam[4]) ----

// studio_quad_cams_init(arg0=*QuadCam cams_4)
align 4
studio_quad_cams_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, align 16
            let cp @ abi.s0
            cp = a0
            a1 = QuadCam.SIZE * 4
            invoke mem.zero

            // Q0 (TL): Iso 3/4 (yaw = -0.785398, pitch = 0.52, zoom = 1.0)
            movi @t0, 0xBFE921FB54442D18        // -pi/4
            mem64[cp + 0 + QuadCam.yaw] = t0
            movi @t0, 0x3FE0A3D70A3D70A4        // +0.52 rad (~30 deg)
            mem64[cp + 0 + QuadCam.pitch] = t0
            movi @t0, fm.F64_ONE
            mem64[cp + 0 + QuadCam.zoom] = t0

            // Q1 (TR): Front (yaw = 0.0, pitch = 0.0, zoom = 1.0)
            movi @t0, fm.F64_ONE
            mem64[cp + 64 + QuadCam.zoom] = t0

            // Q2 (BL): Right (yaw = +pi/2, pitch = 0.0, zoom = 1.0)
            movi @t0, 0x3FF921FB54442D18        // +pi/2
            mem64[cp + 128 + QuadCam.yaw] = t0
            movi @t0, fm.F64_ONE
            mem64[cp + 128 + QuadCam.zoom] = t0

            // Q3 (BR): 3/4 Front-Right Hero Angle for Live MagicaCSG SDF Volume (yaw=-0.55, pitch=+0.26, zoom=1.15)
            movi @t0, 0xBFE199999999999A        // -0.55 rad
            mem64[cp + 192 + QuadCam.yaw] = t0
            movi @t0, 0x3FD0A3D70A3D70A4        // +0.26 rad
            mem64[cp + 192 + QuadCam.pitch] = t0
            movi @t0, 0x3FF2666666666666        // 1.15 zoom
            mem64[cp + 192 + QuadCam.zoom] = t0
        end
        ret
    end

// studio_cam_from_quad(arg0=*StudioCam out, arg1=*MeshInvariants scene_inv, arg2=vp_dim_u64, arg3=*QuadCam qcam)
align 4
studio_cam_from_quad:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(cy: u64, sy: u64, cp: u64, sp: u64, vp_d: u64), align 16
            let cam @ abi.s0, inv @ abi.s1, qc @ abi.s2
            cam = a0
            inv = a1
            mem64[stack + frame.vp_d] = a2
            qc = a3

            // Start from studio_cam_setup(cam, inv, vp_dim, 0) to get exact scene center, radius, scale & inv_span!
            a0 = cam
            a1 = inv
            a2 = mem64[stack + frame.vp_d]
            a3 = 0
            invoke studio_cam_setup

            // Apply per-quadrant pan offset & zoom multiplier
            a0 = mem64[cam + StudioCam.cx]
            a1 = mem64[qc + QuadCam.pan_x]
            invoke fm.f64_add
            mem64[cam + StudioCam.cx] = r0

            a0 = mem64[cam + StudioCam.cy]
            a1 = mem64[qc + QuadCam.pan_y]
            invoke fm.f64_add
            mem64[cam + StudioCam.cy] = r0

            a0 = mem64[cam + StudioCam.cz]
            a1 = mem64[qc + QuadCam.pan_z]
            invoke fm.f64_add
            mem64[cam + StudioCam.cz] = r0

            a0 = mem64[cam + StudioCam.scale]
            a1 = mem64[qc + QuadCam.zoom]
            invoke fm.f64_mul
            mem64[cam + StudioCam.scale] = r0

            // Spherical orthonormal basis from (yaw, pitch):
            //   fwd = (cos(p)*sin(y), -cos(p)*cos(y), sin(p))  (points toward eye!)
            //   right = (cos(y), sin(y), 0)
            //   up = cross(fwd, right) = (-sin(p)*sin(y), sin(p)*cos(y), cos(p))
            a0 = mem64[qc + QuadCam.yaw]
            invoke fm.f64_cos
            mem64[stack + frame.cy] = r0
            a0 = mem64[qc + QuadCam.yaw]
            invoke fm.f64_sin
            mem64[stack + frame.sy] = r0
            a0 = mem64[qc + QuadCam.pitch]
            invoke fm.f64_cos
            mem64[stack + frame.cp] = r0
            a0 = mem64[qc + QuadCam.pitch]
            invoke fm.f64_sin
            mem64[stack + frame.sp] = r0

            // right = (cy, sy, 0)
            t0 = mem64[stack + frame.cy]
            mem64[cam + StudioCam.rx] = t0
            t0 = mem64[stack + frame.sy]
            mem64[cam + StudioCam.ry] = t0
            t0 = 0
            mem64[cam + StudioCam.rz] = t0

            // fwd = (cp*sy, -cp*cy, sp)
            a0 = mem64[stack + frame.cp]
            a1 = mem64[stack + frame.sy]
            invoke fm.f64_mul
            mem64[cam + StudioCam.fx] = r0
            a0 = mem64[stack + frame.cp]
            a1 = mem64[stack + frame.cy]
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_neg
            mem64[cam + StudioCam.fy] = r0
            t0 = mem64[stack + frame.sp]
            mem64[cam + StudioCam.fz] = t0

            // up = (-sp*sy, sp*cy, cp)
            a0 = mem64[stack + frame.sp]
            a1 = mem64[stack + frame.sy]
            invoke fm.f64_mul
            a0 = r0
            invoke fm.f64_neg
            mem64[cam + StudioCam.ux] = r0
            a0 = mem64[stack + frame.sp]
            a1 = mem64[stack + frame.cy]
            invoke fm.f64_mul
            mem64[cam + StudioCam.uy] = r0
            t0 = mem64[stack + frame.cp]
            mem64[cam + StudioCam.uz] = t0
        end
        ret
    end

// studio_render_quad_free(arg0=*StudioFb, arg1=**EditMesh arr, arg2=mcnt, arg3=*QuadCam cams_4, arg4=*gsdf.SdfGrid opt_sdf)
align 4
studio_render_quad_free:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scene_inv: u8[96], tmp_inv: u8[96], cam: u8[112], vp: u8[16], rt: u8[64], hw: u64, hh: u64, qcams: u64, sdf_g: u64), align 16
            let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, q @ abi.s3, i @ abi.s4
            fb = a0
            arr = a1
            cnt = a2
            mem64[stack + frame.qcams] = a3
            mem64[stack + frame.sdf_g] = a4

            a0 = fb
            invoke studio_clear

            t0 = mem32[fb + StudioFb.width]
            t0 >>= 1
            mem64[stack + frame.hw] = t0
            t0 = mem32[fb + StudioFb.height]
            t0 >>= 1
            mem64[stack + frame.hh] = t0

            // Combined scene AABB
            addr_stack @a0, frame.scene_inv
            movi @t0, fm.F64_POS_INF
            mem64[a0 + abi0.MeshInvariants.bbox_min_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_z] = t0
            movi @t0, fm.F64_NEG_INF
            mem64[a0 + abi0.MeshInvariants.bbox_max_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_z] = t0

            i = 0
            while i <u cnt do
                t0 = i
                t0 <<= 3
                a0 = mem64[arr + t0]
                addr_stack @a1, frame.tmp_inv
                invoke em.mesh_compute_invariants

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_x] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_y] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_z] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_x] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_y] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_z] = r0
                i += 1
            end

            // Render all 4 quadrants independently using QuadCam[q]!
            q = 0
            while q <u 4 do
                addr_stack @a0, frame.cam
                addr_stack @a1, frame.scene_inv
                a2 = mem64[stack + frame.hw]
                t0 = mem64[stack + frame.hh]
                if t0 <u a2 then
                    a2 = t0
                end
                a3 = q
                a3 <<= 6                        // * 64 B (QuadCam.SIZE)
                t0 = mem64[stack + frame.qcams]
                a3 += t0
                invoke studio_cam_from_quad

                addr_stack @t0, frame.vp
                t1 = q
                t1 &= 1
                if t1 ~= 0 then
                    t1 = mem64[stack + frame.hw]
                end
                mem32[t0 + StudioVp.x] = t1:32

                t1 = q
                t1 &= 2
                if t1 ~= 0 then
                    t1 = mem64[stack + frame.hh]
                end
                mem32[t0 + StudioVp.y] = t1:32

                t1 = mem64[stack + frame.hw]
                mem32[t0 + StudioVp.w] = t1:32
                t1 = mem64[stack + frame.hh]
                mem32[t0 + StudioVp.h] = t1:32

                t0 = mem64[stack + frame.sdf_g]
                if q == 3 then
                    if t0 ~= 0 then
                        if cnt >u 0 then
                            // Live Triangle -> MagicaCSG 64^3 SDF Volume conversion & sphere-traced clay render!
                            a0 = t0
                            a1 = arr
                            a2 = cnt
                            addr_stack @a3, frame.scene_inv
                            invoke gsdf.sdf_grid_build_from_meshes

                            addr_stack @a1, frame.rt
                            t1 = mem64[fb + StudioFb.rgba]
                            mem64[a1 + gsdf.SdfRenderTarget.rgba] = t1
                            t1 = mem64[fb + StudioFb.zbuf]
                            mem64[a1 + gsdf.SdfRenderTarget.zbuf] = t1
                            t1 = mem32[fb + StudioFb.width]
                            mem32[a1 + gsdf.SdfRenderTarget.fb_w] = t1:32
                            t1 = mem32[fb + StudioFb.height]
                            mem32[a1 + gsdf.SdfRenderTarget.fb_h] = t1:32
                            addr_stack @a2, frame.vp
                            t1 = mem32[a2 + StudioVp.x]
                            mem32[a1 + gsdf.SdfRenderTarget.vp_x] = t1:32
                            t1 = mem32[a2 + StudioVp.y]
                            mem32[a1 + gsdf.SdfRenderTarget.vp_y] = t1:32
                            t1 = mem32[a2 + StudioVp.w]
                            mem32[a1 + gsdf.SdfRenderTarget.vp_w] = t1:32
                            t1 = mem32[a2 + StudioVp.h]
                            mem32[a1 + gsdf.SdfRenderTarget.vp_h] = t1:32
                            t1 = 1
                            mem32[a1 + gsdf.SdfRenderTarget.step] = t1:32
                            t1 = 0
                            mem32[a1 + gsdf.SdfRenderTarget.y_start] = t1:32
                            mem32[a1 + gsdf.SdfRenderTarget.y_end] = t1:32
                            addr_stack @t1, frame.cam
                            mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t1

                            a0 = mem64[stack + frame.sdf_g]
                            invoke gsdf.sdf_grid_render_vp
                        end
                    else
                        i = 0
                        while i <u cnt do
                            t0 = i
                            t0 <<= 3
                            a0 = fb
                            a1 = mem64[arr + t0]
                            addr_stack @a2, frame.cam
                            addr_stack @a3, frame.vp
                            invoke studio_draw_mesh_vp
                            i += 1
                        end
                    end
                else
                    i = 0
                    while i <u cnt do
                        t0 = i
                        t0 <<= 3
                        a0 = fb
                        a1 = mem64[arr + t0]
                        addr_stack @a2, frame.cam
                        addr_stack @a3, frame.vp
                        invoke studio_draw_mesh_vp
                        i += 1
                    end
                end
                q += 1
            end

            a0 = fb
            invoke studio_edge_pass

            // Crisp 1px quadrant divider crosshair across full window
            i = 0
            t0 = mem32[fb + StudioFb.width]
            a1 = mem64[fb + StudioFb.rgba]
            movi @a2, STUDIO_DIV_RGBA
            while i <u t0 do
                t1 = mem64[stack + frame.hh]
                t1 *= t0
                t1 += i
                t1 <<= 2
                mem32[a1 + t1] = a2:32
                i += 1
            end
            i = 0
            t0 = mem32[fb + StudioFb.height]
            a0 = mem32[fb + StudioFb.width]
            while i <u t0 do
                t1 = i
                t1 *= a0
                a3 = mem64[stack + frame.hw]
                t1 += a3
                t1 <<= 2
                mem32[a1 + t1] = a2:32
                i += 1
            end
        end
        ret
    end

// ---- Parallel 8-Worker 4-Quadrant + 256^3 Sparse SDF Render Pipeline ----

// studio_quad_prepare(arg0=*QuadJob)
align 4
studio_quad_prepare:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tmp_inv: u8[96]), align 16
            let job @ abi.s0, fb @ abi.s1, i @ abi.s2, cnt @ abi.s3
            job = a0
            fb = mem64[job + QuadJob.fb]
            cnt = mem64[job + QuadJob.mcnt]

            a0 = fb
            invoke studio_clear

            t0 = mem32[fb + StudioFb.width]
            t0 >>= 1
            mem64[job + QuadJob.hw] = t0
            t0 = mem32[fb + StudioFb.height]
            t0 >>= 1
            mem64[job + QuadJob.hh] = t0

            a0 = job
            a0 += QuadJob.scene_inv
            movi @t0, fm.F64_POS_INF
            mem64[a0 + abi0.MeshInvariants.bbox_min_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_z] = t0
            movi @t0, fm.F64_NEG_INF
            mem64[a0 + abi0.MeshInvariants.bbox_max_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_z] = t0

            i = 0
            while i <u cnt do
                t0 = i
                t0 <<= 3
                a0 = mem64[job + QuadJob.arr]
                a0 = mem64[a0 + t0]
                addr_stack @a1, frame.tmp_inv
                invoke em.mesh_compute_invariants

                a0 = mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_min_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_min
                mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_min_x] = r0

                a0 = mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_min_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_min
                mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_min_y] = r0

                a0 = mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_min_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_min
                mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_min_z] = r0

                a0 = mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_max_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_max
                mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_max_x] = r0

                a0 = mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_max_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_max
                mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_max_y] = r0

                a0 = mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_max_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_max
                mem64[job + QuadJob.scene_inv + abi0.MeshInvariants.bbox_max_z] = r0
                i += 1
            end

            // Precompute all 4 StudioCam[0..3] once
            i = 0
            while i <u 4 do
                a0 = i
                t0 = 112
                a0 *= t0
                a0 += job
                a0 += QuadJob.cams
                a1 = job
                a1 += QuadJob.scene_inv
                a2 = mem64[job + QuadJob.hw]
                t0 = mem64[job + QuadJob.hh]
                if t0 <u a2 then
                    a2 = t0
                end
                a3 = i
                a3 <<= 6
                t0 = mem64[job + QuadJob.qcams]
                a3 += t0
                invoke studio_cam_from_quad
                i += 1
            end

            // Begin sparse 256^3 brick SDF build ONLY if sdf_dirty != 0 (0 ms when orbiting paused scene!)
            a0 = mem64[job + QuadJob.sdf_g]
            if a0 ~= 0 then
                if cnt >u 0 then
                    t0 = mem32[job + QuadJob.sdf_dirty]
                    if t0 ~= 0 then
                        a1 = job
                        a1 += QuadJob.scene_inv
                        invoke gsdf.sdf_grid_begin_build
                    end
                end
            end
        end
        ret
    end

// studio_quad_run_slice(arg0=*QuadJob, arg1=worker_id_0_to_7)
// Lock-free 8-way parallel work split:
//   worker 0: Q0 (TL triangles) + Q3 SDF Band 0 [0 .. hh/6)
//   worker 1: Q1 (TR triangles)
//   worker 2: Q2 (BL triangles)
//   worker 3..7: Q3 SDF Bands 1..5 at FULL 1x1 native resolution (or worker 3 draws Q3 triangles if SDF off)
align 4
studio_quad_run_slice:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[80]), align 16
            let job @ abi.s0, wid @ abi.s1, i @ abi.s2, cnt @ abi.s3
            job = a0
            wid = a1
            cnt = mem64[job + QuadJob.mcnt]

            // 1. Workers 0, 1, 2 rasterize Quadrants 0, 1, 2 (disjoint viewport rects!)
            if wid <u 3 then
                addr_stack @t0, frame.s                 // StudioVp at s+0 (16B)
                t1 = wid
                t1 &= 1
                if t1 ~= 0 then
                    t1 = mem64[job + QuadJob.hw]
                end
                mem32[t0 + StudioVp.x] = t1:32
                t1 = wid
                t1 &= 2
                if t1 ~= 0 then
                    t1 = mem64[job + QuadJob.hh]
                end
                mem32[t0 + StudioVp.y] = t1:32
                t1 = mem64[job + QuadJob.hw]
                mem32[t0 + StudioVp.w] = t1:32
                t1 = mem64[job + QuadJob.hh]
                mem32[t0 + StudioVp.h] = t1:32

                i = 0
                while i <u cnt do
                    t0 = i
                    t0 <<= 3
                    a0 = mem64[job + QuadJob.fb]
                    a1 = mem64[job + QuadJob.arr]
                    a1 = mem64[a1 + t0]
                    a2 = wid
                    t0 = 112
                    a2 *= t0
                    a2 += job
                    a2 += QuadJob.cams
                    addr_stack @a3, frame.s
                    invoke studio_draw_mesh_vp
                    i += 1
                end
            end

            // 2. Worker 0 (Band 0) + Workers 3..7 (Bands 1..5) render Quadrant 3 IN PARALLEL!
            t0 = 0
            if wid == 0 then
                t0 = 1                                  // band_idx = 0
            elseif wid >=u 3 then
                if wid <u 8 then
                    t0 = 1                              // band_idx = wid - 2 (1..5)
                end
            end

            if t0 ~= 0 then
                a0 = mem64[job + QuadJob.sdf_g]
                if a0 ~= 0 then
                    if cnt >u 0 then
                        // Compute band_idx in 0..5 -> 6 equal scanline bands of Q3 (hh rows)!
                        if wid == 0 then
                            i = 0
                        else
                            i = wid
                            i -= 2
                        end
                        // y0 = (hh * i) / 6, y1 = (hh * (i + 1)) / 6 (using * 10923 >> 16 ~= / 6!)
                        t0 = mem64[job + QuadJob.hh]
                        t1 = t0
                        t1 *= i
                        movi @a2, 10923
                        t1 *= a2
                        t1 >>= 16                       // y0

                        a3 = i
                        a3 += 1
                        if a3 >=u 6 then
                            a3 = t0                     // exact hh on last band
                        else
                            a3 *= t0
                            a3 *= a2
                            a3 >>= 16                   // y1
                        end

                        addr_stack @a1, frame.s         // SdfRenderTarget at s+0 (64B)
                        a2 = mem64[job + QuadJob.fb]
                        t0 = mem64[a2 + StudioFb.rgba]
                        mem64[a1 + gsdf.SdfRenderTarget.rgba] = t0
                        t0 = mem64[a2 + StudioFb.zbuf]
                        mem64[a1 + gsdf.SdfRenderTarget.zbuf] = t0
                        t0 = mem32[a2 + StudioFb.width]
                        mem32[a1 + gsdf.SdfRenderTarget.fb_w] = t0:32
                        t0 = mem32[a2 + StudioFb.height]
                        mem32[a1 + gsdf.SdfRenderTarget.fb_h] = t0:32
                        t0 = mem64[job + QuadJob.hw]
                        mem32[a1 + gsdf.SdfRenderTarget.vp_x] = t0:32
                        mem32[a1 + gsdf.SdfRenderTarget.vp_w] = t0:32
                        t0 = mem64[job + QuadJob.hh]
                        mem32[a1 + gsdf.SdfRenderTarget.vp_y] = t0:32
                        mem32[a1 + gsdf.SdfRenderTarget.vp_h] = t0:32
                        t0 = 1                          // FULL NATIVE 1x1 RESOLUTION!
                        mem32[a1 + gsdf.SdfRenderTarget.step] = t0:32
                        mem32[a1 + gsdf.SdfRenderTarget.y_start] = t1:32
                        mem32[a1 + gsdf.SdfRenderTarget.y_end] = a3:32
                        t0 = job
                        t0 += QuadJob.cams
                        t0 += 336                       // StudioCam[3] (3 * 112)
                        mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t0

                        a0 = mem64[job + QuadJob.sdf_g]
                        invoke gsdf.sdf_grid_render_vp
                    end
                elseif wid == 3 then
                    // SDF toggled off (V key) -> worker 3 renders Q3 as triangles!
                    addr_stack @t0, frame.s
                    t1 = mem64[job + QuadJob.hw]
                    mem32[t0 + StudioVp.x] = t1:32
                    mem32[t0 + StudioVp.w] = t1:32
                    t1 = mem64[job + QuadJob.hh]
                    mem32[t0 + StudioVp.y] = t1:32
                    mem32[t0 + StudioVp.h] = t1:32
                    i = 0
                    while i <u cnt do
                        t0 = i
                        t0 <<= 3
                        a0 = mem64[job + QuadJob.fb]
                        a1 = mem64[job + QuadJob.arr]
                        a1 = mem64[a1 + t0]
                        a2 = job
                        a2 += QuadJob.cams
                        a2 += 336
                        addr_stack @a3, frame.s
                        invoke studio_draw_mesh_vp
                        i += 1
                    end
                end
            end
        end
        ret
    end

// studio_quad_finish(arg0=*QuadJob)
align 4
studio_quad_finish:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, align 16
            let job @ abi.s0, fb @ abi.s1
            job = a0
            fb = mem64[job + QuadJob.fb]

            a0 = fb
            invoke studio_edge_pass

            a0 = 0
            t0 = mem32[fb + StudioFb.width]
            a1 = mem64[fb + StudioFb.rgba]
            movi @a2, STUDIO_DIV_RGBA
            while a0 <u t0 do
                t1 = mem64[job + QuadJob.hh]
                t1 *= t0
                t1 += a0
                t1 <<= 2
                mem32[a1 + t1] = a2:32
                a0 += 1
            end
            a0 = 0
            t0 = mem32[fb + StudioFb.height]
            a3 = mem32[fb + StudioFb.width]
            while a0 <u t0 do
                t1 = a0
                t1 *= a3
                a2 = mem64[job + QuadJob.hw]
                t1 += a2
                t1 <<= 2
                movi @a2, STUDIO_DIV_RGBA
                mem32[a1 + t1] = a2:32
                a0 += 1
            end
        end
        ret
    end

end
