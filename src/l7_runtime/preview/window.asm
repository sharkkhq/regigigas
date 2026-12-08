// src/l7_runtime/preview/window.asm — Layer 7: General-Purpose Pure-4-Quadrant Uncapped Live Preview Window
//                                     with Independent Free Camera per Quadrant & Real-Time glTF Animation Playback
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,store}.asm, src/l4_render/studio.asm,
//               src/l5_lang/eval.asm, src/l6_io/anim_glb.asm, src/l7_runtime/preview/events.asm,
//               std/abi/{linux,wayland}.asm, std/{mem,atomic}.asm, std/os/{linux,epoll_linux,thread_linux,linux_window}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Features:
//   - Pure 4-quadrant native full-resolution viewport (win_w x win_h edge-to-edge, NO HUD bar, up to 2048x2048).
//   - Independent Free Camera (QuadCam) for EACH of the 4 quadrants (TL, TR, BL, BR):
//       Left-drag         : Orbit (yaw + pitch) that quadrant's camera
//       Right/Middle-drag : Pan that quadrant's camera
//       Scroll / W, S     : Zoom that quadrant's camera
//       A, D              : Orbit left / right hovered quadrant
//       R                 : Reset hovered quadrant's camera to default preset
//       Space             : Pause / Resume uncapped live animation
//       [ / ] / Left/Right: Scrub Revision history; L = Live head; Esc/Close = Exit
//   - Uncapped continuous real-time playback via CLOCK_MONOTONIC (zero artificial FPS cap!) ticking
//     all bound glTF skeletal animations (glb_tick_mesh_anim) & bone-socket attachments (glb_update_attached).

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/store.asm" as store
import "src/l3_domain/sdf/grid_sdf.asm" as gsdf
import "src/l4_render/studio.asm" as studio
import "src/l5_lang/eval.asm" as ev
import "src/l6_io/anim_glb.asm" as aglb
import "src/l7_runtime/preview/events.asm" as pev
import "std/abi/linux.asm" as sys
import "std/abi/wayland.asm" as wl
import "std/mem.asm" as mem
import "std/atomic.asm" as atom
import "std/os/linux.asm" as linux
import "std/os/epoll_linux.asm" as epl
import "std/os/sync_linux.asm" as sync
import "std/os/thread_linux.asm" as thr
import "std/os/linux_window.asm" as lwin

if_arch x86
    bits 64
end

// ---- Geometry & Keycode Constants ----
NWIN_W              = 1024
NWIN_H              = 768
NWIN_MAX_DIM        = 2048              // dynamic resize up to 2048x2048 (demand-paged!)

NWIN_KEY_LBRACKET   = 26                // '['
NWIN_KEY_RBRACKET   = 27                // ']'
NWIN_KEY_L          = 38                // 'L'
NWIN_KEY_V          = 47                // 'V' toggle Q3 MagicaCSG SDF vs Triangle mode
NWIN_KEY_M          = 50                // 'M' cycle MagicaCSG smooth-union radius k

NWIN_TAG_EFD        = 1
NWIN_TAG_WIN        = 2
CLOCK_MONOTONIC     = 1

// Workspace mmap layout (demand-paged):
//   [0 .. 16496):            lwin.LinuxWindow (16,496 B)
//   [16512 .. 16800):        wl.LinuxInput    (288 B)
//   [16896 .. 16794112):     XRGB8888 pixel buffer (up to 2048 * 2048 * 4 = 16 MiB)
//   [16797696 .. 16863232):  Dedicated 64 KiB preview thread stack
//   [16863232 .. 17321984):  7 x 64 KiB persistent render worker stacks (8-core parallel quadrants + 256^3 SDF!)
NWIN_OFF_LW         = 0
NWIN_OFF_INP        = 16512
NWIN_OFF_XRGB       = 16896
NWIN_OFF_STACK_TOP  = 16863232
NWIN_WORK_BYTES     = 17321984

// ---- Native Window Preview State (1472 bytes, caller-owned) ----
struct NativePreview, layout=c
    st:          u64                    // +0   *store.Store
    bus:         u64                    // +8   *pev.PreviewBus
    envp:        u64                    // +16  char** process envp
    work_base:   u64                    // +24  demand-paged mmap workspace
    epfd:        i32                    // +32
    ctid:        u32                    // +36  4-byte aligned thread tid/futex word
    started:     u32                    // +40  1 = background thread running
    anim_paused: u32                    // +44  1 = live animation paused
    lease:       u8[64]                 // +48  pev.ViewerLease (<= 2 pinned Revisions)
    fb:          u8[96]                 // +112 studio.StudioFb (2048x2048 demand-paged, png_cap=0)
    quad_cams:   u8[256]                // +208 studio.QuadCam[4] (independent free cam per quadrant!)
    drag_quad:   u32                    // +464 active quadrant 0..3 during drag
    drag_mode:   u32                    // +468 0=none, 1=orbit (LMB), 2=pan (RMB/MMB)
    last_mx:     i32                    // +472 last pointer X
    last_my:     i32                    // +476 last pointer Y
    t0_sec:      u64                    // +480 monotonic start seconds
    t0_nsec:     u64                    // +488 monotonic start nanoseconds
    anim_t:      u64                    // +496 f64 current animation elapsed seconds
    has_anim:    u32                    // +504 1 if active revision contains animated meshes
    sdf_enabled: u32                    // +508 1 = Q3 renders live Triangle -> 256^3 MagicaCSG SDF volume!
    sdf_grid:    u8[128]                // +512 gsdf.SdfGrid (sparse 256^3 2-level brick volume)
    qjob:        u8[640]                // +640 studio.QuadJob (shared 8-thread parallel render job)
    bar_start:   u8[16]                 // +1280 thr.Barrier (target=8, start frame)
    bar_done:    u8[16]                 // +1296 thr.Barrier (target=8, frame done)
    w_ctids:     u32[8]                 // +1312..1343 worker 1..7 join ctids
    w_args:      u64[16]                // +1344..1471 worker 0..7 {np, wid} pairs
    pool_stop:    u32                   // +1472 atomic u32 shutdown flag
    pool_up:      u32                   // +1476 1 if 7 workers spawned
    _pad2:        u64                   // +1480
    bar_mid:      u8[16]                // +1488 thr.Barrier (target=8, end of 8-core SDF build)
    bar_ren:      u8[16]                // +1504 thr.Barrier (target=8, start of 8-core render)
    sdf_last_rev: u64                   // +1520 cached revision ptr for zero-cost paused camera orbit
    sdf_last_t:   u64                   // +1528 cached anim_t bits
    sdf_last_pre: u32                   // +1536 cached smooth_preset
    sdf_cached:   u32                   // +1540 1 if SDF cache valid
    _pad3:        u64                   // +1544..1551
end
assert NativePreview.SIZE == 1552
assert NativePreview.ctid == 36
assert NativePreview.lease == 48
assert NativePreview.fb == 112
assert NativePreview.quad_cams == 208
assert NativePreview.sdf_grid == 512
assert NativePreview.qjob == 640
assert NativePreview.bar_start == 1280
assert NativePreview.bar_done == 1296

// ---- Contracts ----

contract native_preview_start
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract native_preview_stop
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract native_thread_main
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 20480
    stack_net 0
end

contract _nwin_render_and_present
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 6656
    stack_net 0
end

contract _nwin_poll_input
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1280
    stack_net 0
end

contract _nwin_worker_main
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

region rodata

s_win_title: byte "Regigigas Live Preview", 0

end

region text

// ---- Helper: Tick Live Animations & Socket Attachments, Render Full-Res 4 Free-Cam Quadrants, Present ----
// _nwin_render_and_present(arg0=*NativePreview) -> ret0=0 ok / <0 err
align 4
_nwin_render_and_present:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(meshes: u64[64], mcnt: u64, win_w: u64, win_h: u64, mi: u64, mp: u64, any_a: u64), align 16
            let np @ abi.s0, xrgb @ abi.s1, rgba @ abi.s2, ww @ abi.s3
            np = a0

            xrgb = mem64[np + NativePreview.work_base]
            ww = mem32[xrgb + lwin.LinuxWindow.width]
            t0 = mem32[xrgb + lwin.LinuxWindow.height]
            if ww <u 256 then
                ww = NWIN_W
            end
            if ww >u NWIN_MAX_DIM then
                ww = NWIN_MAX_DIM
            end
            if t0 <u 256 then
                t0 = NWIN_H
            end
            if t0 >u NWIN_MAX_DIM then
                t0 = NWIN_MAX_DIM
            end
            mem64[stack + frame.win_w] = ww
            mem64[stack + frame.win_h] = t0

            movi @t0, NWIN_OFF_XRGB
            xrgb += t0

            // 1. Collect meshes from active pinned Revision
            a0 = np
            a0 += NativePreview.lease
            invoke pev.viewer_lease_active_rev
            if r0 ~= 0 then
                a0 = r0
                addr_stack @a1, frame.meshes
                a2 = 64
                invoke ev.eval_collect_meshes
                mem64[stack + frame.mcnt] = r0
            else
                t0 = 0
                mem64[stack + frame.mcnt] = t0
            end

            // 2. Update monotonic uncapped animation timer (unless paused) via epl.clock_monotonic_ns
            t0 = mem32[np + NativePreview.anim_paused]
            if t0 == 0 then
                invoke epl.clock_monotonic_ns
                a0 = r0
                a1 = mem64[np + NativePreview.t0_sec]       // start monotonic ns
                a0 -= a1
                invoke fm.i64_to_f64
                a0 = r0
                movi @a1, 0x3E112E0BE826D695                // 1e-9 -> seconds
                invoke fm.f64_mul
                mem64[np + NativePreview.anim_t] = r0
            end

            // 3. Pass A: Tick all meshes with live bound glTF skeletal animations!
            t0 = 0
            mem64[stack + frame.any_a] = t0
            mem64[stack + frame.mi] = t0
            t1 = mem64[stack + frame.mcnt]
            while t0 <u t1 do
                t0 <<= 3
                addr_stack @a0, frame.meshes
                a0 = mem64[a0 + t0]
                mem64[stack + frame.mp] = a0
                a1 = mem32[a0 + abi0.EditMesh.flags]
                a1 &= abi0.MESH_FLAG_HAS_EXTRA
                if a1 ~= 0 then
                    a1 = mem64[a0 + abi0.EditMesh.name_off]
                    if a1 ~= 0 then
                        a2 = mem32[a1 + abi0.MeshExtra.anim_active]
                        if a2 ~= 0 then
                            t0 = 1
                            mem64[stack + frame.any_a] = t0
                            a1 = mem64[np + NativePreview.anim_t]
                            invoke aglb.glb_tick_mesh_anim
                        end
                    end
                end
                t0 = mem64[stack + frame.mi]
                t0 += 1
                mem64[stack + frame.mi] = t0
                t1 = mem64[stack + frame.mcnt]
            end

            // 4. Pass B: Update all bone-socket attached weapons/items/accessories!
            t0 = 0
            mem64[stack + frame.mi] = t0
            t1 = mem64[stack + frame.mcnt]
            while t0 <u t1 do
                t0 <<= 3
                addr_stack @a0, frame.meshes
                a0 = mem64[a0 + t0]
                a1 = mem32[a0 + abi0.EditMesh.flags]
                a1 &= abi0.MESH_FLAG_HAS_EXTRA
                if a1 ~= 0 then
                    a1 = mem64[a0 + abi0.EditMesh.name_off]
                    if a1 ~= 0 then
                        a2 = mem64[a1 + abi0.MeshExtra.attach_parent]
                        if a2 ~= 0 then
                            invoke aglb.glb_update_attached
                        end
                    end
                end
                t0 = mem64[stack + frame.mi]
                t0 += 1
                mem64[stack + frame.mi] = t0
                t1 = mem64[stack + frame.mcnt]
            end

            t0 = mem64[stack + frame.any_a]
            mem32[np + NativePreview.has_anim] = t0:32

            // 5. Render ALL 4 quadrants IN PARALLEL across 8 CPU cores (Q0, Q1, Q2 + 6-band 1x1 256^3 SDF Q3!)
            mem32[np + NativePreview.fb + studio.StudioFb.width] = ww:32
            t0 = mem64[stack + frame.win_h]
            mem32[np + NativePreview.fb + studio.StudioFb.height] = t0:32

            a0 = np
            a0 += NativePreview.qjob
            t0 = np
            t0 += NativePreview.fb
            mem64[a0 + studio.QuadJob.fb] = t0
            addr_stack @t0, frame.meshes
            mem64[a0 + studio.QuadJob.arr] = t0
            t0 = mem64[stack + frame.mcnt]
            mem64[a0 + studio.QuadJob.mcnt] = t0
            t0 = np
            t0 += NativePreview.quad_cams
            mem64[a0 + studio.QuadJob.qcams] = t0
            t0 = 0
            t1 = mem32[np + NativePreview.sdf_enabled]
            if t1 ~= 0 then
                t0 = np
                t0 += NativePreview.sdf_grid
            end
            mem64[a0 + studio.QuadJob.sdf_g] = t0

            // Compute sdf_dirty: rebuild 256^3 SDF ONLY when revision, anim_t, or smoothness changed!
            t1 = 0
            if t0 ~= 0 then
                a1 = mem64[stack + frame.mcnt]
                if a1 >u 0 then
                    a0 = np
                    a0 += NativePreview.lease
                    invoke pev.viewer_lease_active_rev
                    t1 = mem32[np + NativePreview.sdf_cached]
                    if t1 == 0 then
                        t1 = 1
                    else
                        a1 = mem64[np + NativePreview.sdf_last_rev]
                        if r0 ~= a1 then
                            t1 = 1
                        else
                            a1 = mem64[np + NativePreview.sdf_last_t]
                            a2 = mem64[np + NativePreview.anim_t]
                            if a1 ~= a2 then
                                t1 = 1
                            else
                                a1 = mem32[np + NativePreview.sdf_last_pre]
                                a2 = mem32[np + NativePreview.sdf_grid + gsdf.SdfGrid.smooth_preset]
                                if a1 ~= a2 then
                                    t1 = 1
                                else
                                    t1 = 0
                                end
                            end
                        end
                    end
                    if t1 ~= 0 then
                        mem64[np + NativePreview.sdf_last_rev] = r0
                        a2 = mem64[np + NativePreview.anim_t]
                        mem64[np + NativePreview.sdf_last_t] = a2
                        a2 = mem32[np + NativePreview.sdf_grid + gsdf.SdfGrid.smooth_preset]
                        mem32[np + NativePreview.sdf_last_pre] = a2:32
                        a2 = 1
                        mem32[np + NativePreview.sdf_cached] = a2:32
                    end
                end
            end
            a0 = np
            a0 += NativePreview.qjob
            mem32[a0 + studio.QuadJob.sdf_dirty] = t1:32

            // Prepare scene AABB, 4 cameras, & clear 32^3 SDF directory (if sdf_dirty)
            invoke studio.studio_quad_prepare

            t0 = mem32[np + NativePreview.pool_up]
            if t0 ~= 0 then
                // Wake 7 persistent worker threads via futex barrier!
                a0 = np
                a0 += NativePreview.bar_start
                invoke thr.barrier_wait

                // Phase 1 (8-core parallel!): Lock-free Z-slab 256^3 brick voxelization if sdf_dirty!
                t0 = mem32[np + NativePreview.qjob + studio.QuadJob.sdf_dirty]
                if t0 ~= 0 then
                    a0 = mem64[np + NativePreview.qjob + studio.QuadJob.sdf_g]
                    a1 = mem64[np + NativePreview.qjob + studio.QuadJob.arr]
                    a2 = mem64[np + NativePreview.qjob + studio.QuadJob.mcnt]
                    a3 = 0
                    invoke gsdf.sdf_grid_build_zslab

                    a0 = np
                    a0 += NativePreview.bar_mid
                    invoke thr.barrier_wait

                    // Merge 8 slab AABBs & sweep 32^3 macro grid (~0.05 ms!)
                    a0 = mem64[np + NativePreview.qjob + studio.QuadJob.sdf_g]
                    invoke gsdf.sdf_grid_finish_build

                    a0 = np
                    a0 += NativePreview.bar_ren
                    invoke thr.barrier_wait
                end

                // Phase 2 (8-core parallel!): Q0 + Q1 + Q2 Triangles + 6-band 1x1 256^3 SDF raymarch!
                a0 = np
                a0 += NativePreview.qjob
                a1 = 0
                invoke studio.studio_quad_run_slice

                // Join all 8 threads at frame-done barrier
                a0 = np
                a0 += NativePreview.bar_done
                invoke thr.barrier_wait
            else
                // Fallback sequential if worker pool unavailable
                a0 = np
                a0 += NativePreview.fb
                addr_stack @a1, frame.meshes
                a2 = mem64[stack + frame.mcnt]
                a3 = np
                a3 += NativePreview.quad_cams
                a4 = mem64[np + NativePreview.qjob + studio.QuadJob.sdf_g]
                invoke studio.studio_render_quad_free
            end

            t0 = mem32[np + NativePreview.pool_up]
            if t0 ~= 0 then
                a0 = np
                a0 += NativePreview.qjob
                invoke studio.studio_quad_finish
            end

            // 6. Crisp 1:1 native pixel-for-pixel RGBA8888 -> XRGB8888 blit across entire win_w x win_h!
            rgba = mem64[np + NativePreview.fb + studio.StudioFb.rgba]
            a0 = xrgb
            a1 = ww
            t0 = mem64[stack + frame.win_h]
            a1 *= t0
            t0 = 0
            while t0 <u a1 do
                t1 = mem32[rgba]
                a2 = t1
                a2 &= 0xFF                      // R
                a2 <<= 16
                a3 = t1
                a3 &= 0xFF00                    // G << 8
                a2 |= a3
                a3 = t1
                a3 >>= 16
                a3 &= 0xFF                      // B
                a2 |= a3
                movi @t1, 0xFF000000
                a2 |= t1
                mem32[a0] = a2:32
                rgba += 4
                a0 += 4
                t0 += 1
            end

            // 7. Present XRGB8888 framebuffer via Wayland SHM / X11
            a0 = mem64[np + NativePreview.work_base]
            a1 = xrgb
            invoke lwin.win_present_xrgb32
        end
        ret
    end

// ---- Helper: Drain Input FIFO — Per-Quadrant Free Camera (Orbit/Pan/Zoom/Reset) + Animation Pause + Scrub ----
// _nwin_poll_input(arg0=*NativePreview) -> ret0=1 dirty / 0 unchanged
align 4
_nwin_poll_input:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ev: u8[24], tmp_cams: u8[256], inp_p: u64, dx: i64, dy: i64, cy: u64, sy: u64, cp: u64, sp: u64, pstep: u64, fdx: u64, fdy: u64), align 16
            let np @ abi.s0, lw @ abi.s1, dirty @ abi.s2, qc @ abi.s3
            np = a0
            lw = mem64[np + NativePreview.work_base]
            a1 = lw
            movi @t0, NWIN_OFF_INP
            a1 += t0
            mem64[stack + frame.inp_p] = a1
            dirty = 0

            // Handle dynamic compositor resize cleanly (up to 2048x2048!)
            a0 = lw
            movi @a2, NWIN_MAX_DIM
            movi @a3, NWIN_MAX_DIM
            invoke lwin.win_check_resize
            if r0 == 1 then
                dirty = 1
            end

            repeat
                a0 = lw
                addr_stack @a1, frame.ev
                invoke lwin.win_next_event
                if r0 == 0 then
                    break
                end

                addr_stack @a0, frame.ev
                t0 = mem32[a0 + wl.InputEvent.type]
                if t0 == wl.WIN_EV_EXPOSE then
                    dirty = 1
                elseif t0 == wl.WIN_EV_CONFIGURE then
                    dirty = 1
                elseif t0 == wl.WIN_EV_BUTTON then
                    t1 = mem32[a0 + wl.InputEvent.val]
                    a1 = mem64[stack + frame.inp_p]
                    if t1 == 1 then
                        // Mouse button press: lock active quadrant & start drag!
                        a2 = mem32[a1 + wl.LinuxInput.mouse_x]
                        a3 = mem32[a1 + wl.LinuxInput.mouse_y]
                        mem32[np + NativePreview.last_mx] = a2:32
                        mem32[np + NativePreview.last_my] = a3:32

                        t0 = mem32[lw + lwin.LinuxWindow.width]
                        t0 >>= 1
                        t1 = 0
                        if a2 >=u t0 then
                            t1 |= 1
                        end
                        t0 = mem32[lw + lwin.LinuxWindow.height]
                        t0 >>= 1
                        if a3 >=u t0 then
                            t1 |= 2
                        end
                        mem32[np + NativePreview.drag_quad] = t1:32

                        // LMB (bit 0) -> orbit (1); RMB/MMB (bits 1|2) -> pan (2)
                        t0 = mem32[a1 + wl.LinuxInput.mouse_buttons]
                        t1 = t0
                        t1 &= 6
                        if t1 ~= 0 then
                            t0 = 2
                        else
                            t0 = 1
                        end
                        mem32[np + NativePreview.drag_mode] = t0:32
                    else
                        t0 = mem32[a1 + wl.LinuxInput.mouse_buttons]
                        t0 &= 7
                        if t0 == 0 then
                            mem32[np + NativePreview.drag_mode] = t0:32
                        end
                    end

                elseif t0 == wl.WIN_EV_MOTION then
                    a1 = mem32[a0 + wl.InputEvent.val]      // x (i32)
                    a2 = mem32[a0 + wl.InputEvent.aux]      // y (i32)
                    // Sign-extend dx = x - last_mx, dy = y - last_my
                    t0 = mem32[np + NativePreview.last_mx]
                    a3 = a1
                    a3 -= t0
                    a3 <<= 32
                    if a3 <s 0 then
                        a3 = -a3
                        a3 >>= 32
                        a3 = -a3
                    else
                        a3 >>= 32
                    end
                    mem64[stack + frame.dx] = a3

                    t0 = mem32[np + NativePreview.last_my]
                    a3 = a2
                    a3 -= t0
                    a3 <<= 32
                    if a3 <s 0 then
                        a3 = -a3
                        a3 >>= 32
                        a3 = -a3
                    else
                        a3 >>= 32
                    end
                    mem64[stack + frame.dy] = a3

                    mem32[np + NativePreview.last_mx] = a1:32
                    mem32[np + NativePreview.last_my] = a2:32

                    t0 = mem32[np + NativePreview.drag_mode]
                    if t0 ~= 0 then
                        a1 = mem32[np + NativePreview.drag_quad]
                        a1 <<= 6                            // * 64 B (QuadCam.SIZE)
                        qc = np
                        qc += NativePreview.quad_cams
                        qc += a1

                        if t0 == 1 then
                            // FREE ORBIT: yaw += dx * 0.008, pitch = clamp(pitch + dy * 0.008, -1.55, +1.55)
                            a0 = mem64[stack + frame.dx]
                            invoke fm.i64_to_f64
                            a0 = r0
                            movi @a1, 0x3F80624DD2F1A9FC    // 0.008
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[qc + studio.QuadCam.yaw]
                            invoke fm.f64_add
                            mem64[qc + studio.QuadCam.yaw] = r0

                            a0 = mem64[stack + frame.dy]
                            invoke fm.i64_to_f64
                            a0 = r0
                            movi @a1, 0x3F80624DD2F1A9FC    // 0.008
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[qc + studio.QuadCam.pitch]
                            invoke fm.f64_add
                            a0 = r0
                            movi @a1, 0xBFF8CCCCCCCCCCCD    // -1.55
                            invoke fm.f64_max
                            a0 = r0
                            movi @a1, 0x3FF8CCCCCCCCCCCD    // +1.55
                            invoke fm.f64_min
                            mem64[qc + studio.QuadCam.pitch] = r0
                            dirty = 1
                        else
                            // FREE PAN along this quadrant's camera right/up vectors (scaled inversely by zoom!)
                            movi @a0, 0x3F747AE147AE147B    // 0.005 world units/px
                            a1 = mem64[qc + studio.QuadCam.zoom]
                            invoke fm.f64_div
                            mem64[stack + frame.pstep] = r0

                            a0 = mem64[stack + frame.dx]
                            invoke fm.i64_to_f64
                            a0 = r0
                            a1 = mem64[stack + frame.pstep]
                            invoke fm.f64_mul
                            mem64[stack + frame.fdx] = r0

                            a0 = mem64[stack + frame.dy]
                            invoke fm.i64_to_f64
                            a0 = r0
                            a1 = mem64[stack + frame.pstep]
                            invoke fm.f64_mul
                            mem64[stack + frame.fdy] = r0

                            a0 = mem64[qc + studio.QuadCam.yaw]
                            invoke fm.f64_cos
                            mem64[stack + frame.cy] = r0
                            a0 = mem64[qc + studio.QuadCam.yaw]
                            invoke fm.f64_sin
                            mem64[stack + frame.sy] = r0
                            a0 = mem64[qc + studio.QuadCam.pitch]
                            invoke fm.f64_cos
                            mem64[stack + frame.cp] = r0
                            a0 = mem64[qc + studio.QuadCam.pitch]
                            invoke fm.f64_sin
                            mem64[stack + frame.sp] = r0

                            // pan_x -= fdx * cy + fdy * sp * sy
                            a0 = mem64[stack + frame.fdx]
                            a1 = mem64[stack + frame.cy]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[qc + studio.QuadCam.pan_x]
                            invoke fm.f64_sub
                            mem64[qc + studio.QuadCam.pan_x] = r0

                            a0 = mem64[stack + frame.fdy]
                            a1 = mem64[stack + frame.sp]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.sy]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[qc + studio.QuadCam.pan_x]
                            invoke fm.f64_sub
                            mem64[qc + studio.QuadCam.pan_x] = r0

                            // pan_y -= fdx * sy - fdy * sp * cy
                            a0 = mem64[stack + frame.fdx]
                            a1 = mem64[stack + frame.sy]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[qc + studio.QuadCam.pan_y]
                            invoke fm.f64_sub
                            mem64[qc + studio.QuadCam.pan_y] = r0

                            a0 = mem64[stack + frame.fdy]
                            a1 = mem64[stack + frame.sp]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.cy]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[qc + studio.QuadCam.pan_y]
                            invoke fm.f64_add
                            mem64[qc + studio.QuadCam.pan_y] = r0

                            // pan_z += fdy * cp
                            a0 = mem64[stack + frame.fdy]
                            a1 = mem64[stack + frame.cp]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[qc + studio.QuadCam.pan_z]
                            invoke fm.f64_add
                            mem64[qc + studio.QuadCam.pan_z] = r0
                            dirty = 1
                        end
                    end

                elseif t0 == wl.WIN_EV_SCROLL then
                    t1 = mem32[a0 + wl.InputEvent.code]
                    if t1 == 0 then
                        // Vertical scroll zooms the HOVERED quadrant!
                        a3 = mem32[a0 + wl.InputEvent.val]
                        a3 <<= 32                           // sign bit in bit 63
                        a1 = mem64[stack + frame.inp_p]
                        a2 = mem32[a1 + wl.LinuxInput.mouse_x]
                        t0 = mem32[lw + lwin.LinuxWindow.width]
                        t0 >>= 1
                        t1 = 0
                        if a2 >=u t0 then
                            t1 |= 1
                        end
                        a2 = mem32[a1 + wl.LinuxInput.mouse_y]
                        t0 = mem32[lw + lwin.LinuxWindow.height]
                        t0 >>= 1
                        if a2 >=u t0 then
                            t1 |= 2
                        end
                        t1 <<= 6
                        qc = np
                        qc += NativePreview.quad_cams
                        qc += t1

                        a0 = mem64[qc + studio.QuadCam.zoom]
                        if a3 <s 0 then
                            movi @a1, 0x3FF1EB851EB851EC    // * 1.12 (zoom in)
                        else
                            movi @a1, 0x3FEC7AE147AE147B    // * 0.89 (zoom out)
                        end
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x3FC0000000000000        // min 0.125
                        invoke fm.f64_max
                        a0 = r0
                        movi @a1, 0x4030000000000000        // max 16.0
                        invoke fm.f64_min
                        mem64[qc + studio.QuadCam.zoom] = r0
                        dirty = 1
                    end

                elseif t0 == wl.WIN_EV_KEY then
                    t1 = mem32[a0 + wl.InputEvent.val]
                    if t1 == 1 then
                        t0 = mem32[a0 + wl.InputEvent.code]
                        if t0 == wl.LINUX_KEY_SPACE then
                            t1 = mem32[np + NativePreview.anim_paused]
                            t1 ^= 1
                            mem32[np + NativePreview.anim_paused] = t1:32
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_R then
                            // Reset ONLY the hovered quadrant's camera to its default preset!
                            a1 = mem64[stack + frame.inp_p]
                            a2 = mem32[a1 + wl.LinuxInput.mouse_x]
                            t0 = mem32[lw + lwin.LinuxWindow.width]
                            t0 >>= 1
                            qc = 0
                            if a2 >=u t0 then
                                qc |= 1
                            end
                            a2 = mem32[a1 + wl.LinuxInput.mouse_y]
                            t0 = mem32[lw + lwin.LinuxWindow.height]
                            t0 >>= 1
                            if a2 >=u t0 then
                                qc |= 2
                            end
                            qc <<= 6
                            addr_stack @a0, frame.tmp_cams
                            invoke studio.studio_quad_cams_init
                            a0 = np
                            a0 += NativePreview.quad_cams
                            a0 += qc
                            addr_stack @a1, frame.tmp_cams
                            a1 += qc
                            a2 = 64
                            invoke mem.copy
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_W then
                            // Zoom in hovered quadrant
                            a1 = mem64[stack + frame.inp_p]
                            a2 = mem32[a1 + wl.LinuxInput.mouse_x]
                            t0 = mem32[lw + lwin.LinuxWindow.width]
                            t0 >>= 1
                            t1 = 0
                            if a2 >=u t0 then
                                t1 |= 1
                            end
                            a2 = mem32[a1 + wl.LinuxInput.mouse_y]
                            t0 = mem32[lw + lwin.LinuxWindow.height]
                            t0 >>= 1
                            if a2 >=u t0 then
                                t1 |= 2
                            end
                            t1 <<= 6
                            qc = np
                            qc += NativePreview.quad_cams
                            qc += t1
                            a0 = mem64[qc + studio.QuadCam.zoom]
                            movi @a1, 0x3FF1EB851EB851EC
                            invoke fm.f64_mul
                            a0 = r0
                            movi @a1, 0x4030000000000000
                            invoke fm.f64_min
                            mem64[qc + studio.QuadCam.zoom] = r0
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_S then
                            a1 = mem64[stack + frame.inp_p]
                            a2 = mem32[a1 + wl.LinuxInput.mouse_x]
                            t0 = mem32[lw + lwin.LinuxWindow.width]
                            t0 >>= 1
                            t1 = 0
                            if a2 >=u t0 then
                                t1 |= 1
                            end
                            a2 = mem32[a1 + wl.LinuxInput.mouse_y]
                            t0 = mem32[lw + lwin.LinuxWindow.height]
                            t0 >>= 1
                            if a2 >=u t0 then
                                t1 |= 2
                            end
                            t1 <<= 6
                            qc = np
                            qc += NativePreview.quad_cams
                            qc += t1
                            a0 = mem64[qc + studio.QuadCam.zoom]
                            movi @a1, 0x3FEC7AE147AE147B
                            invoke fm.f64_mul
                            a0 = r0
                            movi @a1, 0x3FC0000000000000
                            invoke fm.f64_max
                            mem64[qc + studio.QuadCam.zoom] = r0
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_A then
                            a1 = mem64[stack + frame.inp_p]
                            a2 = mem32[a1 + wl.LinuxInput.mouse_x]
                            t0 = mem32[lw + lwin.LinuxWindow.width]
                            t0 >>= 1
                            t1 = 0
                            if a2 >=u t0 then
                                t1 |= 1
                            end
                            a2 = mem32[a1 + wl.LinuxInput.mouse_y]
                            t0 = mem32[lw + lwin.LinuxWindow.height]
                            t0 >>= 1
                            if a2 >=u t0 then
                                t1 |= 2
                            end
                            t1 <<= 6
                            qc = np
                            qc += NativePreview.quad_cams
                            qc += t1
                            a0 = mem64[qc + studio.QuadCam.yaw]
                            movi @a1, 0x3FC3333333333333    // 0.15 rad
                            invoke fm.f64_sub
                            mem64[qc + studio.QuadCam.yaw] = r0
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_D then
                            a1 = mem64[stack + frame.inp_p]
                            a2 = mem32[a1 + wl.LinuxInput.mouse_x]
                            t0 = mem32[lw + lwin.LinuxWindow.width]
                            t0 >>= 1
                            t1 = 0
                            if a2 >=u t0 then
                                t1 |= 1
                            end
                            a2 = mem32[a1 + wl.LinuxInput.mouse_y]
                            t0 = mem32[lw + lwin.LinuxWindow.height]
                            t0 >>= 1
                            if a2 >=u t0 then
                                t1 |= 2
                            end
                            t1 <<= 6
                            qc = np
                            qc += NativePreview.quad_cams
                            qc += t1
                            a0 = mem64[qc + studio.QuadCam.yaw]
                            movi @a1, 0x3FC3333333333333    // 0.15 rad
                            invoke fm.f64_add
                            mem64[qc + studio.QuadCam.yaw] = r0
                            dirty = 1
                        elseif t0 == NWIN_KEY_LBRACKET then
                            a0 = np
                            a0 += NativePreview.lease
                            invoke pev.viewer_lease_active_rev
                            if r0 ~= 0 then
                                a2 = mem64[r0 + abi0.Revision.revision_id]
                                if a2 >u 0 then
                                    a2 -= 1
                                    a0 = np
                                    a0 += NativePreview.lease
                                    a1 = mem64[np + NativePreview.st]
                                    invoke pev.viewer_lease_scrub
                                    if r0 ~= 0 then
                                        dirty = 1
                                    end
                                end
                            end
                        elseif t0 == wl.LINUX_KEY_LEFT then
                            a0 = np
                            a0 += NativePreview.lease
                            invoke pev.viewer_lease_active_rev
                            if r0 ~= 0 then
                                a2 = mem64[r0 + abi0.Revision.revision_id]
                                if a2 >u 0 then
                                    a2 -= 1
                                    a0 = np
                                    a0 += NativePreview.lease
                                    a1 = mem64[np + NativePreview.st]
                                    invoke pev.viewer_lease_scrub
                                    if r0 ~= 0 then
                                        dirty = 1
                                    end
                                end
                            end
                        elseif t0 == NWIN_KEY_RBRACKET then
                            a0 = np
                            a0 += NativePreview.lease
                            invoke pev.viewer_lease_active_rev
                            if r0 ~= 0 then
                                a2 = mem64[r0 + abi0.Revision.revision_id]
                                a2 += 1
                                a0 = np
                                a0 += NativePreview.lease
                                a1 = mem64[np + NativePreview.st]
                                invoke pev.viewer_lease_scrub
                                if r0 ~= 0 then
                                    dirty = 1
                                end
                            end
                        elseif t0 == wl.LINUX_KEY_RIGHT then
                            a0 = np
                            a0 += NativePreview.lease
                            invoke pev.viewer_lease_active_rev
                            if r0 ~= 0 then
                                a2 = mem64[r0 + abi0.Revision.revision_id]
                                a2 += 1
                                a0 = np
                                a0 += NativePreview.lease
                                a1 = mem64[np + NativePreview.st]
                                invoke pev.viewer_lease_scrub
                                if r0 ~= 0 then
                                    dirty = 1
                                end
                            end
                        elseif t0 == NWIN_KEY_L then
                            a0 = np
                            a0 += NativePreview.lease
                            a1 = mem64[np + NativePreview.st]
                            invoke pev.viewer_lease_set_live
                            dirty = 1
                        elseif t0 == NWIN_KEY_M then
                            // Cycle MagicaCSG smin smoothness (crisp -> smooth clay -> organic -> metaball!)
                            a0 = np
                            a0 += NativePreview.sdf_grid
                            invoke gsdf.sdf_grid_cycle_smooth
                            dirty = 1
                        elseif t0 == NWIN_KEY_V then
                            // Toggle Q3 between live MagicaCSG SDF volume & triangle mesh!
                            t1 = mem32[np + NativePreview.sdf_enabled]
                            t1 ^= 1
                            mem32[np + NativePreview.sdf_enabled] = t1:32
                            dirty = 1
                        end
                    end
                end
            until np == 0

            r0 = dirty
        end
        ret
    end

// ---- Persistent Render Pool Worker Thread (Workers 1..7, Futex-Barrier Synchronized) ----
align 4
_nwin_worker_main:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, align 16
            let np @ abi.s0, wid @ abi.s1
            np = mem64[a0 + 0]
            wid = mem64[a0 + 8]

            repeat
                a0 = np
                a0 += NativePreview.bar_start
                invoke thr.barrier_wait

                a0 = np
                a0 += NativePreview.pool_stop
                invoke atom.atomic_load_acq_u32
                if r0 ~= 0 then
                    break
                end

                // Phase 1 (8-core parallel): Lock-free Z-slab 256^3 SDF build if sdf_dirty != 0!
                t0 = mem32[np + NativePreview.qjob + studio.QuadJob.sdf_dirty]
                if t0 ~= 0 then
                    a0 = mem64[np + NativePreview.qjob + studio.QuadJob.sdf_g]
                    a1 = mem64[np + NativePreview.qjob + studio.QuadJob.arr]
                    a2 = mem64[np + NativePreview.qjob + studio.QuadJob.mcnt]
                    a3 = wid
                    invoke gsdf.sdf_grid_build_zslab

                    a0 = np
                    a0 += NativePreview.bar_mid
                    invoke thr.barrier_wait

                    a0 = np
                    a0 += NativePreview.bar_ren
                    invoke thr.barrier_wait
                end

                // Phase 2 (8-core parallel): Render assigned quadrant / 1x1 SDF scanline band!
                a0 = np
                a0 += NativePreview.qjob
                a1 = wid
                invoke studio.studio_quad_run_slice

                a0 = np
                a0 += NativePreview.bar_done
                invoke thr.barrier_wait
            until np == 0
        end
        ret
    end

// ---- Native Window Background Thread Entry (Uncapped Live Loop!) ----
align 4
native_thread_main:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ev_arr: u8[128], dirty: u64, n_ev: u64, i: u64, win_open: u64), align 16
            let np @ abi.s0, lw @ abi.s1, inp @ abi.s2, epfd @ abi.s3
            np = a0
            lw = mem64[np + NativePreview.work_base]
            inp = lw
            movi @t0, NWIN_OFF_INP
            inp += t0
            epfd = mem32[np + NativePreview.epfd]
            t0 = 0
            mem64[stack + frame.win_open] = t0

            invoke epl.clock_monotonic_ns
            mem64[np + NativePreview.t0_sec] = r0

            // 1. Open native Wayland / X11 window
            a0 = lw
            a1 = inp
            a2 = mem64[np + NativePreview.envp]
            movi @a3, NWIN_W
            movi @a4, NWIN_H
            addr @a5, s_win_title
            invoke lwin.win_open
            if r0 == 0 then
                t0 = 1
                mem64[stack + frame.win_open] = t0

                a0 = lw
                invoke lwin.win_fd
                if r0 >=s 0 then
                    a2 = r0
                    a0 = epfd
                    a1 = sys.EPOLL_CTL_ADD
                    a3 = sys.EPOLLIN
                    a4 = NWIN_TAG_WIN
                    invoke epl.epoll_ctl
                end

                a0 = np
                a0 += NativePreview.lease
                invoke pev.viewer_lease_init
                a0 = np
                a0 += NativePreview.lease
                a1 = mem64[np + NativePreview.st]
                invoke pev.viewer_lease_sync_live

                a0 = np
                invoke _nwin_render_and_present

                // 2. Uncapped event + real-time animation loop!
                repeat
                    a0 = mem64[np + NativePreview.bus]
                    a0 += pev.PreviewBus.stop_flag
                    invoke atom.atomic_load_acq_u32
                    if r0 ~= 0 then
                        break
                    end

                    t0 = mem32[inp + wl.LinuxInput.quit_req]
                    if t0 ~= 0 then
                        break
                    end

                    t0 = mem32[np + NativePreview.has_anim]
                    t1 = mem32[np + NativePreview.anim_paused]
                    if t0 ~= 0 then
                        if t1 == 0 then
                            a3 = 0                  // UNCAPPED! Zero artificial sleep!
                        else
                            a3 = 16
                        end
                    else
                        a3 = 16
                    end

                    a0 = epfd
                    addr_stack @a1, frame.ev_arr
                    a2 = 8
                    invoke epl.epoll_wait
                    mem64[stack + frame.n_ev] = r0

                    t0 = mem32[np + NativePreview.has_anim]
                    t1 = mem32[np + NativePreview.anim_paused]
                    if t0 ~= 0 then
                        if t1 == 0 then
                            a0 = 1
                            mem64[stack + frame.dirty] = a0
                        else
                            a0 = 0
                            mem64[stack + frame.dirty] = a0
                        end
                    else
                        a0 = 0
                        mem64[stack + frame.dirty] = a0
                    end

                    t0 = 0
                    mem64[stack + frame.i] = t0
                    t1 = mem64[stack + frame.n_ev]
                    while t0 <s t1 do
                        a0 = t0
                        a0 <<= 4
                        addr_stack @a1, frame.ev_arr
                        a1 += a0
                        a2 = mem64[a1 + epl.EvResult.data]
                        if a2 == NWIN_TAG_EFD then
                            a0 = np
                            a0 += NativePreview.lease
                            a1 = mem64[np + NativePreview.bus]
                            a2 = mem64[np + NativePreview.st]
                            invoke pev.viewer_lease_consume_chan
                            if r0 ~= 0 then
                                a0 = 1
                                mem64[stack + frame.dirty] = a0
                            end
                        end
                        t0 = mem64[stack + frame.i]
                        t0 += 1
                        mem64[stack + frame.i] = t0
                        t1 = mem64[stack + frame.n_ev]
                    end

                    a0 = lw
                    a1 = 0
                    invoke lwin.win_pump
                    a0 = np
                    invoke _nwin_poll_input
                    if r0 ~= 0 then
                        a0 = 1
                        mem64[stack + frame.dirty] = a0
                    end

                    t0 = mem32[inp + wl.LinuxInput.quit_req]
                    if t0 ~= 0 then
                        break
                    end

                    t0 = mem64[stack + frame.dirty]
                    if t0 ~= 0 then
                        a0 = np
                        invoke _nwin_render_and_present
                    end
                until np == 0
            end

            a0 = np
            a0 += NativePreview.lease
            a1 = mem64[np + NativePreview.st]
            invoke pev.viewer_lease_release_all

            t0 = mem64[stack + frame.win_open]
            if t0 ~= 0 then
                a0 = lw
                invoke lwin.win_close
            end
        end
        ret
    end

// ---- Public Lifecycle API ----

align 4
native_preview_start:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(env_v: u64, spawned: u64, err_c: i64), align 16
            let np @ abi.s0, st @ abi.s1, bus @ abi.s2, wbase @ abi.s3
            np = a0
            st = a1
            bus = a2
            mem64[stack + frame.env_v] = a3
            t0 = 0
            mem64[stack + frame.spawned] = t0

            a0 = np
            a1 = NativePreview.SIZE
            invoke mem.zero

            mem64[np + NativePreview.st] = st
            mem64[np + NativePreview.bus] = bus
            t0 = mem64[stack + frame.env_v]
            mem64[np + NativePreview.envp] = t0
            t0 = -1
            mem32[np + NativePreview.epfd] = t0:32

            a0 = np
            a0 += NativePreview.quad_cams
            invoke studio.studio_quad_cams_init

            // Enable live MagicaCSG Triangle -> SDF Volume conversion in Quadrant 3 (BR)!
            t0 = 1
            mem32[np + NativePreview.sdf_enabled] = t0:32
            a0 = np
            a0 += NativePreview.sdf_grid
            invoke gsdf.sdf_grid_init

            a0 = bus
            a1 = pev.PREVIEW_CHAN_WIN
            invoke pev.preview_bus_enable_chan
            if r0 ~= 0 then
                a0 = np
                a0 += NativePreview.sdf_grid
                invoke gsdf.sdf_grid_destroy
                r0 = abi0.REGI_ERR_IO
            else
                a0 = np
                a0 += NativePreview.fb
                movi @a1, NWIN_MAX_DIM
                movi @a2, NWIN_MAX_DIM
                invoke studio.studio_fb_init
                if r0 ~= 0 then
                    a0 = np
                    a0 += NativePreview.sdf_grid
                    invoke gsdf.sdf_grid_destroy
                    r0 = abi0.REGI_ERR_OOM
                else
                    t0 = 0
                    mem64[np + NativePreview.fb + studio.StudioFb.png_cap] = t0

                    movi @a0, NWIN_WORK_BYTES
                    a1 = sys.PROT_READ | sys.PROT_WRITE
                    invoke linux.mmap_anon
                    if r0 <s 0 then
                        a0 = np
                        a0 += NativePreview.fb
                        invoke studio.studio_fb_destroy
                        a0 = np
                        a0 += NativePreview.sdf_grid
                        invoke gsdf.sdf_grid_destroy
                        r0 = abi0.REGI_ERR_OOM
                    else
                        wbase = r0
                        mem64[np + NativePreview.work_base] = wbase

                        movi @a0, sys.EPOLL_CLOEXEC
                        invoke epl.epoll_create
                        if r0 <s 0 then
                            a0 = wbase
                            movi @a1, NWIN_WORK_BYTES
                            invoke linux.munmap
                            t0 = 0
                            mem64[np + NativePreview.work_base] = t0
                            a0 = np
                            a0 += NativePreview.fb
                            invoke studio.studio_fb_destroy
                            a0 = np
                            a0 += NativePreview.sdf_grid
                            invoke gsdf.sdf_grid_destroy
                            r0 = abi0.REGI_ERR_IO
                        else
                            mem32[np + NativePreview.epfd] = r0:32
                            a0 = r0
                            a1 = sys.EPOLL_CTL_ADD
                            a2 = mem32[bus + pev.PreviewChan.efd]
                            a3 = sys.EPOLLIN
                            a4 = NWIN_TAG_EFD
                            invoke epl.epoll_ctl

                            // Initialize 8-thread futex barriers & spawn 7 persistent render workers!
                            a0 = np
                            a0 += NativePreview.bar_start
                            a1 = 8
                            invoke thr.barrier_init
                            a0 = np
                            a0 += NativePreview.bar_mid
                            a1 = 8
                            invoke thr.barrier_init
                            a0 = np
                            a0 += NativePreview.bar_ren
                            a1 = 8
                            invoke thr.barrier_init
                            a0 = np
                            a0 += NativePreview.bar_done
                            a1 = 8
                            invoke thr.barrier_init

                            a4 = 1                      // worker_id = 1..7
                            while a4 <u 8 do
                                a1 = a4
                                a1 <<= 4                // * 16 B per {np, wid} arg pair
                                a1 += np
                                a1 += NativePreview.w_args
                                mem64[a1 + 0] = np
                                mem64[a1 + 8] = a4

                                a2 = a4
                                a2 <<= 16               // + a4 * 65536 (top of worker a4's 64KiB stack!)
                                movi @a3, NWIN_OFF_STACK_TOP
                                a2 += a3
                                a2 += wbase

                                a3 = a4
                                a3 <<= 2
                                a3 += np
                                a3 += NativePreview.w_ctids

                                addr @a0, _nwin_worker_main
                                mem64[stack + frame.env_v] = a4
                                invoke thr.thread_spawn
                                a4 = mem64[stack + frame.env_v]
                                if r0 <=s 0 then
                                    break
                                end
                                mem64[stack + frame.spawned] = a4
                                a4 += 1
                            end

                            t0 = mem64[stack + frame.spawned]
                            if t0 == 7 then
                                t0 = 1
                                mem32[np + NativePreview.pool_up] = t0:32

                                addr @a0, native_thread_main
                                a1 = np
                                a2 = wbase
                                movi @t0, NWIN_OFF_STACK_TOP
                                a2 += t0
                                a3 = np
                                a3 += NativePreview.ctid
                                invoke thr.thread_spawn
                                if r0 >s 0 then
                                    t0 = 1
                                    mem32[np + NativePreview.started] = t0:32
                                    t0 = abi0.REGI_OK
                                    mem64[stack + frame.err_c] = t0
                                else
                                    t0 = abi0.REGI_ERR_IO
                                    mem64[stack + frame.err_c] = t0
                                end
                            else
                                t0 = abi0.REGI_ERR_IO
                                mem64[stack + frame.err_c] = t0
                            end

                            // Partial-init cleanup if worker spawn OR main preview thread spawn failed!
                            // MUST wake & join all spawned workers BEFORE munmapping their stacks!
                            t0 = mem64[stack + frame.err_c]
                            if t0 ~= 0 then
                                a4 = mem64[stack + frame.spawned]
                                if a4 >u 0 then
                                    a0 = np
                                    a0 += NativePreview.pool_stop
                                    a1 = 1
                                    invoke atom.atomic_store_rel_u32

                                    // Wait until all `spawned` workers (1..7 < target=8) have arrived at bar_start (epoch=0)
                                    repeat
                                        a0 = np
                                        a0 += NativePreview.bar_start + thr.Barrier.arrived
                                        invoke atom.atomic_load_acq_u32
                                        a4 = mem64[stack + frame.spawned]
                                    until r0:32 == a4:32

                                    // Advance bar_start.epoch to 1 & futex_wake all waiting workers so they exit!
                                    a0 = np
                                    a0 += NativePreview.bar_start + thr.Barrier.epoch
                                    a1 = 1
                                    invoke atom.atomic_store_rel_u32

                                    a0 = np
                                    a0 += NativePreview.bar_start + thr.Barrier.epoch
                                    movi @a1, 0x7fffffff
                                    invoke sync.futex_wake

                                    // Join workers 1..spawned before unmapping their stacks
                                    a1 = 1
                                    a4 = mem64[stack + frame.spawned]
                                    while a1 <=u a4 do
                                        a0 = a1
                                        a0 <<= 2
                                        a0 += np
                                        a0 += NativePreview.w_ctids
                                        mem64[stack + frame.env_v] = a1
                                        invoke thr.thread_join
                                        a1 = mem64[stack + frame.env_v]
                                        a1 += 1
                                        a4 = mem64[stack + frame.spawned]
                                    end
                                end
                                t0 = 0
                                mem32[np + NativePreview.pool_up] = t0:32

                                a0 = mem32[np + NativePreview.epfd]
                                if a0 >=s 0 then
                                    invoke linux.close
                                    t0 = -1
                                    mem32[np + NativePreview.epfd] = t0:32
                                end
                                a0 = np
                                a0 += NativePreview.fb
                                invoke studio.studio_fb_destroy
                                a0 = np
                                a0 += NativePreview.sdf_grid
                                invoke gsdf.sdf_grid_destroy
                                a0 = wbase
                                movi @a1, NWIN_WORK_BYTES
                                invoke linux.munmap
                                t0 = 0
                                mem64[np + NativePreview.work_base] = t0
                            end
                            r0 = mem64[stack + frame.err_c]
                        end
                    end
                end
            end
        end
        ret
    end

align 4
native_preview_stop:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, align 16
            let np @ abi.s0
            np = a0

            t0 = mem32[np + NativePreview.started]
            if t0 ~= 0 then
                a0 = mem64[np + NativePreview.bus]
                invoke pev.preview_bus_signal_stop

                a0 = np
                a0 += NativePreview.ctid
                invoke thr.thread_join

                t0 = 0
                mem32[np + NativePreview.started] = t0:32
            end

            // Cleanly wake & join all 7 persistent render worker threads!
            t0 = mem32[np + NativePreview.pool_up]
            if t0 ~= 0 then
                a0 = np
                a0 += NativePreview.pool_stop
                a1 = 1
                invoke atom.atomic_store_rel_u32

                a0 = np
                a0 += NativePreview.bar_start
                invoke thr.barrier_wait

                a1 = 1
                while a1 <u 8 do
                    a0 = a1
                    a0 <<= 2
                    a0 += np
                    a0 += NativePreview.w_ctids
                    mem64[np + NativePreview._pad2] = a1
                    invoke thr.thread_join
                    a1 = mem64[np + NativePreview._pad2]
                    a1 += 1
                end

                t0 = 0
                mem32[np + NativePreview.pool_up] = t0:32
            end

            t0 = mem32[np + NativePreview.epfd]
            if t0 >=s 0 then
                a0 = t0
                invoke linux.close
                t0 = -1
                mem32[np + NativePreview.epfd] = t0:32
            end

            a0 = np
            a0 += NativePreview.fb
            invoke studio.studio_fb_destroy

            a0 = np
            a0 += NativePreview.sdf_grid
            invoke gsdf.sdf_grid_destroy

            a0 = mem64[np + NativePreview.work_base]
            if a0 ~= 0 then
                movi @a1, NWIN_WORK_BYTES
                invoke linux.munmap
                t0 = 0
                mem64[np + NativePreview.work_base] = t0
            end
        end
        ret
    end

end
