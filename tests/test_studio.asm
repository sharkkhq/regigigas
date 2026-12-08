// tests/test_studio.asm — Dual-Arch Verification of Zero-GPU CPU Studio Rasterizer (512x512 Four-View PNG)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "std/math_ops.asm" as mops
import "std/math_f64.asm" as math
import "std/crypto/blake3.asm" as blake3
import "std/compress/deflate.asm" as def
import "std/gfx/png.asm" as png
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l3_domain/sdf/grid_sdf.asm" as gsdf
import "src/l4_render/studio.asm" as studio

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4608
    stack_net 0
end

contract test_workspaces
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(png_len: u64), align 16
            let fb @ abi.s0, ma @ abi.s1, mb @ abi.s2, arr @ abi.s3
            addr @fb, g_fb
            addr @ma, g_box
            addr @mb, g_cyl
            addr @arr, g_mesh_arr

            // 1. Create 2-part scene: Box(4, 3, 1.5) + Cylinder(1.0, 2.0, 24) placed ON top of Box!
            a0 = ma
            movi @a1, 0x4010000000000000    // 4.0
            movi @a2, 0x4008000000000000    // 3.0
            movi @a3, 0x3FF8000000000000    // 1.5
            invoke em.mesh_make_box
            if r0 ~= 0 then
                r0 = 1
            else
                a0 = mb
                movi @a1, fm.F64_ONE
                movi @a2, fm.F64_TWO
                a3 = 24
                invoke em.mesh_make_cyl
                if r0 ~= 0 then
                    r0 = 2
                else
                    // Give cylinder a terracotta accent RGBA8 (R=220, G=120, B=90, A=255 -> 0xFF5A78DC LE)
                    movi @t0, 0xFF5A78DC
                    mem32[mb + abi0.EditMesh.mat_rgba] = t0:32

                    a0 = mb
                    a1 = ma
                    invoke em.mesh_on

                    mem64[arr] = ma
                    mem64[arr + 8] = mb

                    // 2. Init 512x512 StudioFb
                    a0 = fb
                    a1 = 512
                    a2 = 512
                    invoke studio.studio_fb_init
                    if r0 ~= 0 then
                        r0 = 3
                    else
                        // 3. Render 512x512 Four-View PNG!
                        a0 = fb
                        a1 = arr
                        a2 = 2
                        invoke studio.studio_render_quad_png
                        if r1 ~= 0 then
                            r0 = 4
                        else
                            mem64[stack + frame.png_len] = r0
                            // Verify valid PNG signature (first 4 bytes: 89 50 4E 47 -> 0x474E5089 LE)
                            a0 = mem64[fb + studio.StudioFb.png_out]
                            t0 = mem32[a0]
                            movi @t1, 0x474E5089
                            if t0 ~= t1 then
                                r0 = 5
                            else
                                // Verify center pixel of ALL 4 quadrants (128,128), (384,128), (128,384), (384,384) is NOT background!
                                a0 = mem64[fb + studio.StudioFb.rgba]
                                movi @t1, studio.STUDIO_BG_RGBA

                                // TL (128, 128): idx = (128*512 + 128)*4 = 262656
                                movi @a1, 262656
                                t0 = mem32[a0 + a1]
                                if t0 == t1 then
                                    r0 = 6
                                else
                                    // TR (384, 128): idx = (128*512 + 384)*4 = 263680
                                    movi @a1, 263680
                                    t0 = mem32[a0 + a1]
                                    if t0 == t1 then
                                        r0 = 7
                                    else
                                        // BL (128, 384): idx = (384*512 + 128)*4 = 786944
                                        movi @a1, 786944
                                        t0 = mem32[a0 + a1]
                                        if t0 == t1 then
                                            r0 = 8
                                        else
                                            // BR (384, 384): idx = (384*512 + 384)*4 = 787968
                                            movi @a1, 787968
                                            t0 = mem32[a0 + a1]
                                            if t0 == t1 then
                                                r0 = 9
                                            else
                                                // Write PNG to /tmp/opencode/studio_quad.png for external validation!
                                                addr @a0, s_out_path
                                                a1 = mem64[fb + studio.StudioFb.png_out]
                                                a2 = mem64[stack + frame.png_len]
                                                invoke linux_fs.write_file_all

                                                // 4. Exercise viewport-scoped clear/edge-pass & all per-quadrant workspaces!
                                                a0 = fb
                                                a1 = arr
                                                a2 = 2
                                                invoke test_workspaces
                                                mem64[stack + frame.png_len] = r0

                                                a0 = fb
                                                invoke studio.studio_fb_destroy
                                                a0 = mb
                                                invoke em.mesh_free
                                                a0 = ma
                                                invoke em.mesh_free

                                                r0 = mem64[stack + frame.png_len]
                                                if r0 == 0 then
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
            end
        end
        ret
    end

// test_workspaces(arg0=*StudioFb fb, arg1=**EditMesh arr, arg2=cnt) -> ret0=0 (pass) or 10..29 (fail code)
align 4
test_workspaces:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vp: u8[16], cam: u8[112], inv: u8[96], desc: u8[80], cfg: u8[48], found: u64, px: u64, py: u64), align 16
            let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, i @ abi.s3
            fb = a0
            arr = a1
            cnt = a2

            // Setup shared camera for 256x256 pane tests
            a0 = arr
            a1 = cnt
            addr_stack @a2, frame.inv
            invoke studio._studio_compute_scene_aabb

            addr_stack @a0, frame.cam
            addr_stack @a1, frame.inv
            a2 = 256
            a3 = studio.STUDIO_VIEW_ISO
            invoke studio.studio_cam_setup

            // ---- Test A: studio_clear_vp isolates strictly to [0..255] x [0..255] ----
            a0 = fb
            invoke studio.studio_clear

            addr_stack @a1, frame.vp
            t0 = 0
            mem32[a1 + studio.StudioVp.x] = t0:32
            mem32[a1 + studio.StudioVp.y] = t0:32
            t0 = 256
            mem32[a1 + studio.StudioVp.w] = t0:32
            mem32[a1 + studio.StudioVp.h] = t0:32
            a0 = fb
            movi @a2, 0xFF112233
            invoke studio.studio_clear_vp

            // Inside Q0 (10,10) must be 0xFF112233 and zbuf == 0xFFFFFFFF
            a0 = mem64[fb + studio.StudioFb.rgba]
            movi @t0, (10 * 512 + 10) * 4
            t1 = mem32[a0 + t0]
            movi @a2, 0xFF112233
            if t1 ~= a2 then
                r0 = 10
            else
                a0 = mem64[fb + studio.StudioFb.zbuf]
                t1 = mem32[a0 + t0]
                movi @a2, 0xFFFFFFFF
                if t1 ~= a2 then
                    r0 = 11
                else
                    // Outside Q0 (300,10) must still be STUDIO_BG_RGBA!
                    a0 = mem64[fb + studio.StudioFb.rgba]
                    movi @t0, (10 * 512 + 300) * 4
                    t1 = mem32[a0 + t0]
                    movi @a2, studio.STUDIO_BG_RGBA
                    if t1 ~= a2 then
                        r0 = 12
                    else
                        // ---- Test B: studio_edge_pass_vp darkens inside vp and never touches seam or outside ----
                        // Put a synthetic bright pixel + near depth at (255, 20) (right edge of vp) and far depth at (256, 20) (outside vp),
                        // AND a depth jump strictly inside vp at (20, 20) vs (21, 20).
                        a0 = mem64[fb + studio.StudioFb.rgba]
                        a1 = mem64[fb + studio.StudioFb.zbuf]
                        movi @t0, (20 * 512 + 20) * 4
                        movi @t1, 0xFF808080
                        mem32[a0 + t0] = t1:32
                        t1 = 1000
                        mem32[a1 + t0] = t1:32
                        // Seam pixel at x=255 (vp.x+vp.w-1) must NOT be darkened by x=256!
                        movi @t0, (20 * 512 + 255) * 4
                        movi @t1, 0xFF808080
                        mem32[a0 + t0] = t1:32
                        t1 = 1000
                        mem32[a1 + t0] = t1:32

                        a0 = fb
                        addr_stack @a1, frame.vp
                        invoke studio.studio_edge_pass_vp

                        a0 = mem64[fb + studio.StudioFb.rgba]
                        movi @t0, (20 * 512 + 20) * 4
                        t1 = mem32[a0 + t0]
                        movi @a2, 0xFF404040
                        if t1 ~= a2 then
                            r0 = 13
                        else
                            movi @t0, (20 * 512 + 255) * 4
                            t1 = mem32[a0 + t0]
                            movi @a2, 0xFF808080
                            if t1 ~= a2 then
                                r0 = 14
                            else
                                // ---- Test C: STUDIO_WS_WIREFRAME in Q0 draws cyan wireframe pixels ----
                                addr_stack @a0, frame.desc
                                mem64[a0 + studio.StudioPaneDesc.fb] = fb
                                addr_stack @t0, frame.vp
                                mem64[a0 + studio.StudioPaneDesc.vp] = t0
                                addr_stack @t0, frame.cam
                                mem64[a0 + studio.StudioPaneDesc.cam] = t0
                                mem64[a0 + studio.StudioPaneDesc.arr] = arr
                                mem64[a0 + studio.StudioPaneDesc.cnt] = cnt
                                t0 = 0
                                mem64[a0 + studio.StudioPaneDesc.sdf_g] = t0
                                mem64[a0 + studio.StudioPaneDesc.param0] = t0
                                mem64[a0 + studio.StudioPaneDesc.param1] = t0
                                mem32[a0 + studio.StudioPaneDesc.diff_mask] = t0:32
                                mem32[a0 + studio.StudioPaneDesc.tint_rgba] = t0:32
                                t0 = studio.STUDIO_WS_WIREFRAME
                                mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
                                invoke studio.studio_render_pane_ws

                                // Scan Q0 for STUDIO_WIRE_RGBA pixels
                                t0 = 0
                                mem64[stack + frame.found] = t0
                                mem64[stack + frame.py] = t0
                                while t0 <u 256 do
                                    a1 = 0
                                    while a1 <u 256 do
                                        t1 = t0
                                        t1 <<= 9
                                        t1 += a1
                                        t1 <<= 2
                                        a0 = mem64[fb + studio.StudioFb.rgba]
                                        a2 = mem32[a0 + t1]
                                        movi @a3, studio.STUDIO_WIRE_RGBA
                                        if a2 == a3 then
                                            a3 = mem64[stack + frame.found]
                                            a3 += 1
                                            mem64[stack + frame.found] = a3
                                        end
                                        a1 += 1
                                    end
                                    t0 += 1
                                end
                                t0 = mem64[stack + frame.found]
                                if t0 <u 20 then
                                    r0 = 15
                                else
                                    // ---- Test D: STUDIO_WS_NORMALS_AOV in Q1 (256..511, 0..255) ----
                                    addr_stack @a1, frame.vp
                                    t0 = 256
                                    mem32[a1 + studio.StudioVp.x] = t0:32
                                    t0 = 0
                                    mem32[a1 + studio.StudioVp.y] = t0:32
                                    a0 = fb
                                    a2 = 0
                                    invoke studio.studio_clear_vp

                                    addr_stack @a0, frame.desc
                                    t0 = studio.STUDIO_WS_NORMALS_AOV
                                    mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
                                    invoke studio.studio_render_pane_ws

                                    a0 = mem64[fb + studio.StudioFb.rgba]
                                    movi @t0, (128 * 512 + 384) * 4
                                    t1 = mem32[a0 + t0]
                                    movi @a2, studio.STUDIO_BG_RGBA
                                    if t1 == a2 then
                                        r0 = 16
                                    else
                                        // ---- Test E: STUDIO_WS_UV_ATLAS in Q2 (0..255, 256..511) ----
                                        addr_stack @a1, frame.vp
                                        t0 = 0
                                        mem32[a1 + studio.StudioVp.x] = t0:32
                                        t0 = 256
                                        mem32[a1 + studio.StudioVp.y] = t0:32
                                        addr_stack @a0, frame.desc
                                        t0 = studio.STUDIO_WS_UV_ATLAS
                                        mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
                                        invoke studio.studio_render_pane_ws

                                        // Scan Q2 for UV wire pixels (STUDIO_WIRE_RGBA)
                                        t0 = 0
                                        mem64[stack + frame.found] = t0
                                        t0 = 256
                                        while t0 <u 512 do
                                            a1 = 0
                                            while a1 <u 256 do
                                                t1 = t0
                                                t1 <<= 9
                                                t1 += a1
                                                t1 <<= 2
                                                a0 = mem64[fb + studio.StudioFb.rgba]
                                                a2 = mem32[a0 + t1]
                                                movi @a3, studio.STUDIO_WIRE_RGBA
                                                if a2 == a3 then
                                                    a3 = mem64[stack + frame.found]
                                                    a3 += 1
                                                    mem64[stack + frame.found] = a3
                                                end
                                                a1 += 1
                                            end
                                            t0 += 1
                                        end
                                        t0 = mem64[stack + frame.found]
                                        if t0 <u 20 then
                                            r0 = 17
                                        else
                                            // ---- Test F: STUDIO_WS_NODE_GRAPH in Q3 (256..511, 256..511) ----
                                            addr_stack @a1, frame.vp
                                            t0 = 256
                                            mem32[a1 + studio.StudioVp.x] = t0:32
                                            mem32[a1 + studio.StudioVp.y] = t0:32
                                            addr_stack @a0, frame.desc
                                            t0 = studio.STUDIO_WS_NODE_GRAPH
                                            mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
                                            invoke studio.studio_render_pane_ws

                                            // Root Scene node is centered at (384, 448) with STUDIO_HDR_BG_RGBA
                                            a0 = mem64[fb + studio.StudioFb.rgba]
                                            movi @t0, (448 * 512 + 384) * 4
                                            t1 = mem32[a0 + t0]
                                            movi @a2, studio.STUDIO_HDR_BG_RGBA
                                            if t1 ~= a2 then
                                                r0 = 18
                                            else
                                                // ---- Test G: STUDIO_WS_TIMELINE in Q3 ----
                                                addr_stack @a0, frame.desc
                                                t0 = 500
                                                mem64[a0 + studio.StudioPaneDesc.param0] = t0
                                                t0 = 1000
                                                mem64[a0 + studio.StudioPaneDesc.param1] = t0
                                                t0 = studio.STUDIO_WS_TIMELINE
                                                mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
                                                invoke studio.studio_render_pane_ws

                                                // Playhead at 50% of track: tx=270, tw=228 -> px=384, ty=384
                                                a0 = mem64[fb + studio.StudioFb.rgba]
                                                movi @t0, (384 * 512 + 384) * 4
                                                t1 = mem32[a0 + t0]
                                                movi @a2, studio.STUDIO_ACCENT_RED
                                                if t1 ~= a2 then
                                                    r0 = 19
                                                else
                                                    // ---- Test H: STUDIO_WS_DIAGNOSTICS in Q3 ----
                                                    addr_stack @a0, frame.desc
                                                    t0 = 12
                                                    mem64[a0 + studio.StudioPaneDesc.param0] = t0
                                                    t0 = 0
                                                    mem64[a0 + studio.StudioPaneDesc.param1] = t0
                                                    t0 = studio.STUDIO_WS_DIAGNOSTICS
                                                    mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
                                                    invoke studio.studio_render_pane_ws

                                                    // Header bar at (260, 260) must be STUDIO_HDR_BG_RGBA
                                                    a0 = mem64[fb + studio.StudioFb.rgba]
                                                    movi @t0, (260 * 512 + 260) * 4
                                                    t1 = mem32[a0 + t0]
                                                    movi @a2, studio.STUDIO_HDR_BG_RGBA
                                                    if t1 ~= a2 then
                                                        r0 = 20
                                                    else
                                                        // ---- Test I: Parallel QuadJob with 4 distinct workspaces + focus border ----
                                                        addr @a0, g_qcams
                                                        invoke studio.studio_quad_cams_init

                                                        addr @a0, g_qjob
                                                        a1 = studio.QuadJob.SIZE
                                                        invoke mem.zero
                                                        addr @a0, g_qjob
                                                        mem64[a0 + studio.QuadJob.fb] = fb
                                                        mem64[a0 + studio.QuadJob.arr] = arr
                                                        mem64[a0 + studio.QuadJob.mcnt] = cnt
                                                        addr @t0, g_qcams
                                                        mem64[a0 + studio.QuadJob.qcams] = t0

                                                        addr_stack @a1, frame.cfg
                                                        t0 = studio.STUDIO_WS_STUDIO_CLAY
                                                        mem8[a1 + 0] = t0
                                                        t0 = studio.STUDIO_WS_WIREFRAME
                                                        mem8[a1 + 1] = t0
                                                        t0 = studio.STUDIO_WS_NORMALS_AOV
                                                        mem8[a1 + 2] = t0
                                                        t0 = studio.STUDIO_WS_DIAGNOSTICS
                                                        mem8[a1 + 3] = t0
                                                        t0 = 0x0F
                                                        mem8[a1 + studio.QuadWsConfig.dirty_mask] = t0
                                                        t0 = 1
                                                        mem8[a1 + studio.QuadWsConfig.focus_q] = t0
                                                        t0 = 0xFF
                                                        mem8[a1 + studio.QuadWsConfig.solo_q] = t0
                                                        t0 = 0
                                                        mem32[a1 + studio.QuadWsConfig.split_x_q16] = t0:32
                                                        mem32[a1 + studio.QuadWsConfig.split_y_q16] = t0:32
                                                        mem64[a1 + studio.QuadWsConfig.rev_arr4] = t0
                                                        mem64[a1 + studio.QuadWsConfig.rev_cnt4] = t0
                                                        invoke studio.studio_quad_set_workspaces

                                                        addr @a0, g_qjob
                                                        invoke studio.studio_quad_prepare

                                                        i = 0
                                                        while i <u 8 do
                                                            addr @a0, g_qjob
                                                            a1 = i
                                                            invoke studio.studio_quad_run_slice
                                                            i += 1
                                                        end

                                                        addr @a0, g_qjob
                                                        invoke studio.studio_quad_finish

                                                        // Focus border on Q1 top-left corner (256, 0) must be STUDIO_FOCUS_RGBA!
                                                        a0 = mem64[fb + studio.StudioFb.rgba]
                                                        movi @t0, 256 * 4
                                                        t1 = mem32[a0 + t0]
                                                        movi @a2, studio.STUDIO_FOCUS_RGBA
                                                        if t1 ~= a2 then
                                                            r0 = 21
                                                        else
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
                    end
                end
            end
        end
        ret
    end

emit mem.text
emit linux.text
emit linux_fs.text
emit mops.text
emit math.text
emit blake3.text
emit def.text
emit png.text
emit fm.text
emit em.text
emit gsdf.text
emit studio.text

align 0x1000
rx_end:

ro_start:
s_out_path: byte "/tmp/opencode/studio_quad.png", 0
s_pass:     byte "PASS: test_studio (512x512 4-view PNG + vp clear/edge + wireframe/normals/uv/graph/timeline/diag + 8-worker QuadJob)\n"
s_pass_end:
emit math.rodata
emit def.rodata
emit png.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_fb:       reserve studio.StudioFb, align=8
    g_box:      reserve abi0.EditMesh, align=8
    g_cyl:      reserve abi0.EditMesh, align=8
    g_mesh_arr: reserve u64[4], align=8
    g_qcams:    reserve u8[256], align=8
    g_qjob:     reserve studio.QuadJob, align=8
mem_end:
end
