// src/l7_runtime/preview/window.asm — Layer 7: Native Desktop Live Preview Window (Wayland + X11) & 32px HUD
// Dependencies: src/l0_abi/core.asm, src/l2_core/store.asm, src/l4_render/studio.asm, src/l5_lang/eval.asm,
//               src/l7_runtime/preview/events.asm, std/abi/{linux,wayland}.asm, std/{mem,atomic}.asm,
//               std/gfx/font5x7.asm, std/os/{linux,epoll_linux,thread_linux,linux_window}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Features:
//   - Zero-libc native Wayland (preferred) / X11 fallback via std/os/linux_window.asm.
//   - Dedicated background thread woken via epoll on BOTH PreviewChan(0).efd AND win_fd (zero busy-wait).
//   - 512x544 window: top 32px HUD bar (LIVE/SCRUB badge, rN, view mode, part count, hotkey legend)
//     + 512x512 live CPU Studio 3D viewport.
//   - Keyboard controls: 1=Iso, 2=Front, 3=Right, 4=Top, Q=Quad, [=Scrub-, ]=Scrub+, L=Live, Esc/Close=Exit.
//   - Bounded zero-leak ViewerLease (<= 2 pinned Revisions), idempotently released on close or shutdown.

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/store.asm" as store
import "src/l4_render/studio.asm" as studio
import "src/l5_lang/eval.asm" as ev
import "src/l7_runtime/preview/events.asm" as pev
import "std/abi/linux.asm" as sys
import "std/abi/wayland.asm" as wl
import "std/mem.asm" as mem
import "std/atomic.asm" as atom
import "std/gfx/font5x7.asm" as f57
import "std/os/linux.asm" as linux
import "std/os/epoll_linux.asm" as epl
import "std/os/thread_linux.asm" as thr
import "std/os/linux_window.asm" as lwin

if_arch x86
    bits 64
end

// ---- Geometry & Keycode Constants ----
NWIN_W              = 512
NWIN_HUD_H          = 32
NWIN_SCENE_H        = 512
NWIN_H              = 544               // 32px HUD + 512px Studio viewport
NWIN_XRGB_BYTES     = 1114112           // 512 * 544 * 4

NWIN_KEY_LBRACKET   = 26                // Linux evdev KEY_LEFTBRACE '['
NWIN_KEY_RBRACKET   = 27                // Linux evdev KEY_RIGHTBRACE ']'
NWIN_KEY_L          = 38                // Linux evdev KEY_L 'L'

NWIN_TAG_EFD        = 1
NWIN_TAG_WIN        = 2

// Workspace mmap layout (1,245,184 B = 1.1875 MiB):
//   [0 .. 16496):         lwin.LinuxWindow (16,496 B)
//   [16512 .. 16800):     wl.LinuxInput    (288 B)
//   [16896 .. 1131008):   XRGB8888 pixel buffer (512 * 544 * 4 = 1,114,112 B)
//   [1179648 .. 1245184): Dedicated 64 KiB thread stack (top = base + 1,245,184)
NWIN_MAX_DIM        = 2048              // dynamic resize up to 2048x2048 (demand-paged!)
NWIN_OFF_LW         = 0
NWIN_OFF_INP        = 16512
NWIN_OFF_XRGB       = 16896
NWIN_OFF_STACK_TOP  = 16863232          // 16896 + 2048*2048*4 + 65536 (aligned 4096)
NWIN_WORK_BYTES     = 16863232

// ---- Native Window Preview State (256 bytes, caller-owned) ----
struct NativePreview, layout=c
    st:         u64                     // +0   *store.Store
    bus:        u64                     // +8   *pev.PreviewBus
    envp:       u64                     // +16  char** process envp (for WAYLAND_DISPLAY / DISPLAY)
    work_base:  u64                     // +24  1.19 MiB mmap workspace
    epfd:       i32                     // +32
    ctid:       u32                     // +36  4-byte aligned thread tid/futex word
    started:    u32                     // +40  1 = background thread running
    _pad0:      u32                     // +44
    lease:      u8[64]                  // +48  pev.ViewerLease (<= 2 pinned Revisions!)
    fb:         u8[96]                  // +112 studio.StudioFb (private to window thread!)
    prev_keys:  u8[16]                  // +208 edge-detection state for 8 hotkeys
    _reserved:  u8[32]                  // +224..255
end
assert NativePreview.SIZE == 256
assert NativePreview.ctid == 36
assert NativePreview.lease == 48
assert NativePreview.fb == 112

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
    stack_max 1792
    stack_net 0
end

contract _nwin_poll_keys
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 1024
    stack_net 0
end

region rodata
s_win_title:    byte "Regigigas Live Preview", 0
s_hud_live:     byte "LIVE ", 0
s_hud_scrub:    byte "SCRUB ", 0
s_hud_r:        byte "r", 0
s_hud_parts:    byte " P:", 0
s_btn_iso:      byte "ISO", 0
s_btn_quad:     byte "QUAD", 0
s_btn_prev:     byte "<<", 0
s_btn_next:     byte ">>", 0
s_btn_live:     byte "LIVE", 0
s_mode_iso:     byte " ISO", 0
s_mode_front:   byte " FRONT", 0
s_mode_right:   byte " RIGHT", 0
s_mode_top:     byte " TOP", 0
s_mode_quad:    byte " QUAD", 0
end

region text

// ---- Helper: Render Active Revision + 32px Bitmap HUD & Present XRGB8888 ----

// _nwin_render_and_present(arg0=*NativePreview) -> ret0=0 ok / -err
align 4
_nwin_render_and_present:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(meshes: u64[64], rev_id: u64, mcnt: u64, cur_x: u64, win_w: u64, win_h: u64, scene_h: u64, step_x: u64, step_y: u64, dy: u64, dx: u64, dst_row: u64, src_row: u64), align 16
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
            t0 -= NWIN_HUD_H
            mem64[stack + frame.scene_h] = t0

            movi @t0, NWIN_OFF_XRGB
            xrgb += t0

            // 1. Collect meshes from active pinned Revision (scrub_rev or live_rev)
            a0 = np
            a0 += NativePreview.lease
            invoke pev.viewer_lease_active_rev
            if r0 ~= 0 then
                t0 = mem64[r0 + abi0.Revision.revision_id]
                mem64[stack + frame.rev_id] = t0
                a0 = r0
                addr_stack @a1, frame.meshes
                a2 = 64
                invoke ev.eval_collect_meshes
                mem64[stack + frame.mcnt] = r0
            else
                t0 = 0
                mem64[stack + frame.rev_id] = t0
                mem64[stack + frame.mcnt] = t0
            end

            // 2. Render Studio 512x512 RGBA viewport into np.fb
            t0 = mem32[np + NativePreview.lease + pev.ViewerLease.view_mode]
            a0 = np
            a0 += NativePreview.fb
            addr_stack @a1, frame.meshes
            a2 = mem64[stack + frame.mcnt]
            if t0 == 4 then
                invoke studio.studio_render_quad_png
            else
                a3 = t0
                invoke studio.studio_render_single_png
            end

            // 3. Draw 32px top HUD bar across FULL live window width ww!
            a0 = xrgb
            a1 = ww
            a2 = 0                              // x=0, y=0
            movi @a3, 31 << 16
            a3 |= ww
            movi @a4, 0xFF1E222A
            a5 = ww
            invoke f57.font5x7_fill_rect

            a0 = xrgb
            a1 = ww
            movi @a2, 31 << 16                  // x=0, y=31
            movi @a3, 1 << 16
            a3 |= ww
            movi @a4, 0xFF3B4252
            a5 = ww
            invoke f57.font5x7_fill_rect

            // LIVE / SCRUB badge (2x scale crisp bitmap font at x=10, y=9)
            t0 = mem32[np + NativePreview.lease + pev.ViewerLease.scrub_active]
            a0 = xrgb
            a1 = ww
            a2 = 10
            a3 = 9
            if t0 ~= 0 then
                addr @a4, s_hud_scrub
                movi @a5, f57.FONT5X7_SCALE_2X | 0xFFEBCB8B
            else
                addr @a4, s_hud_live
                movi @a5, f57.FONT5X7_SCALE_2X | 0xFF88C0D0
            end
            invoke f57.font5x7_draw_str
            mem64[stack + frame.cur_x] = r0

            // "r<N>" revision counter
            a0 = xrgb
            a1 = ww
            a2 = mem64[stack + frame.cur_x]
            a3 = 9
            addr @a4, s_hud_r
            movi @a5, f57.FONT5X7_SCALE_2X | 0xFFECEFF4
            invoke f57.font5x7_draw_str
            a2 = r0
            a0 = xrgb
            a1 = ww
            a3 = 9
            a4 = mem64[stack + frame.rev_id]
            movi @a5, f57.FONT5X7_SCALE_2X | 0xFFECEFF4
            invoke f57.font5x7_draw_u64
            mem64[stack + frame.cur_x] = r0

            // View mode label (ISO / FRONT / RIGHT / TOP / QUAD)
            t0 = mem32[np + NativePreview.lease + pev.ViewerLease.view_mode]
            if t0 == 0 then
                addr @a4, s_mode_iso
            elseif t0 == 1 then
                addr @a4, s_mode_front
            elseif t0 == 2 then
                addr @a4, s_mode_right
            elseif t0 == 3 then
                addr @a4, s_mode_top
            else
                addr @a4, s_mode_quad
            end
            a0 = xrgb
            a1 = ww
            a2 = mem64[stack + frame.cur_x]
            a3 = 9
            movi @a5, f57.FONT5X7_SCALE_2X | 0xFFA3BE8C
            invoke f57.font5x7_draw_str
            mem64[stack + frame.cur_x] = r0

            // Part count " P:<mcnt>" at 1x scale + hotkey legend on right
            a0 = xrgb
            a1 = ww
            a2 = mem64[stack + frame.cur_x]
            a3 = 12
            addr @a4, s_hud_parts
            movi @a5, f57.FONT5X7_SCALE_1X | 0xFFD8DEE9
            invoke f57.font5x7_draw_str
            a2 = r0
            a0 = xrgb
            a1 = ww
            a3 = 12
            a4 = mem64[stack + frame.mcnt]
            movi @a5, f57.FONT5X7_SCALE_1X | 0xFFD8DEE9
            invoke f57.font5x7_draw_u64

            // Clickable HUD buttons (y=5..26, h=22): [ISO] [QUAD]  [<<] [>>] [LIVE]
            // [ISO] x=264..300
            a0 = xrgb
            a1 = ww
            movi @a2, (5 << 16) | 264
            movi @a3, (22 << 16) | 36
            movi @a4, 0xFF2E3440
            a5 = ww
            invoke f57.font5x7_fill_rect
            a0 = xrgb
            a1 = ww
            movi @a2, 273
            a3 = 12
            addr @a4, s_btn_iso
            movi @a5, f57.FONT5X7_SCALE_1X | 0xFFD8DEE9
            invoke f57.font5x7_draw_str

            // [QUAD] x=304..346
            a0 = xrgb
            a1 = ww
            movi @a2, (5 << 16) | 304
            movi @a3, (22 << 16) | 42
            movi @a4, 0xFF2E3440
            a5 = ww
            invoke f57.font5x7_fill_rect
            a0 = xrgb
            a1 = ww
            movi @a2, 313
            a3 = 12
            addr @a4, s_btn_quad
            movi @a5, f57.FONT5X7_SCALE_1X | 0xFFD8DEE9
            invoke f57.font5x7_draw_str

            // [<<] x=354..386
            a0 = xrgb
            a1 = ww
            movi @a2, (5 << 16) | 354
            movi @a3, (22 << 16) | 32
            movi @a4, 0xFF2E3440
            a5 = ww
            invoke f57.font5x7_fill_rect
            a0 = xrgb
            a1 = ww
            movi @a2, 364
            a3 = 12
            addr @a4, s_btn_prev
            movi @a5, f57.FONT5X7_SCALE_1X | 0xFFEBCB8B
            invoke f57.font5x7_draw_str

            // [>>] x=390..422
            a0 = xrgb
            a1 = ww
            movi @a2, (5 << 16) | 390
            movi @a3, (22 << 16) | 32
            movi @a4, 0xFF2E3440
            a5 = ww
            invoke f57.font5x7_fill_rect
            a0 = xrgb
            a1 = ww
            movi @a2, 400
            a3 = 12
            addr @a4, s_btn_next
            movi @a5, f57.FONT5X7_SCALE_1X | 0xFFEBCB8B
            invoke f57.font5x7_draw_str

            // [LIVE] x=426..474
            a0 = xrgb
            a1 = ww
            movi @a2, (5 << 16) | 426
            movi @a3, (22 << 16) | 48
            movi @a4, 0xFF2E3440
            a5 = ww
            invoke f57.font5x7_fill_rect
            a0 = xrgb
            a1 = ww
            movi @a2, 438
            a3 = 12
            addr @a4, s_btn_live
            movi @a5, f57.FONT5X7_SCALE_1X | 0xFF88C0D0
            invoke f57.font5x7_draw_str

            // 4. Scaled Full-Window Blit: 512x512 Studio RGBA -> win_w x (win_h - 32) XRGB8888!
            // Precompute 16.16 fixed-point steps: step_x = floor(512*65536 / ww), step_y = floor(512*65536 / scene_h)
            a0 = ww
            invoke fm.i64_to_f64
            a1 = r0
            movi @a0, 0x4180000000000000        // 512.0 * 65536.0 = 33554432.0
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.step_x] = r0

            a0 = mem64[stack + frame.scene_h]
            invoke fm.i64_to_f64
            a1 = r0
            movi @a0, 0x4180000000000000        // 33554432.0
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.step_y] = r0

            rgba = mem64[np + NativePreview.fb + studio.StudioFb.rgba]
            a0 = ww
            a0 <<= 7                            // ww * 32 * 4 = ww * 128
            a0 += xrgb
            mem64[stack + frame.dst_row] = a0

            t0 = 0
            mem64[stack + frame.dy] = t0
            t1 = mem64[stack + frame.scene_h]
            while t0 <u t1 do
                // sy = min((dy * step_y) >> 16, 511), src_row = rgba + (sy << 11)
                a1 = mem64[stack + frame.step_y]
                a1 *= t0
                a1 >>= 16
                if a1 >u 511 then
                    a1 = 511
                end
                a1 <<= 11                       // 512 * 4 = 2048 B/row
                a1 += rgba
                mem64[stack + frame.src_row] = a1

                a0 = mem64[stack + frame.dst_row]
                a4 = mem64[stack + frame.step_x]
                a5 = 0                          // sx_fp (16.16 accumulator -> zero mul in inner loop!)
                t0 = 0
                while t0 <u ww do
                    t1 = a5
                    t1 >>= 16
                    if t1 >u 511 then
                        t1 = 511
                    end
                    t1 <<= 2
                    t1 = mem32[a1 + t1]         // little-endian [R, G, B, A]
                    a2 = t1
                    a2 &= 0xFF                  // R
                    a2 <<= 16
                    a3 = t1
                    a3 &= 0xFF00                // G << 8
                    a2 |= a3
                    a3 = t1
                    a3 >>= 16
                    a3 &= 0xFF                  // B
                    a2 |= a3
                    movi @t1, 0xFF000000
                    a2 |= t1
                    mem32[a0] = a2:32
                    a0 += 4
                    a5 += a4
                    t0 += 1
                end

                mem64[stack + frame.dst_row] = a0
                t0 = mem64[stack + frame.dy]
                t0 += 1
                mem64[stack + frame.dy] = t0
                t1 = mem64[stack + frame.scene_h]
            end

            // 5. Present XRGB8888 framebuffer via Wayland SHM / X11
            a0 = mem64[np + NativePreview.work_base]
            a1 = xrgb
            invoke lwin.win_present_xrgb32
        end
        ret
    end

// ---- Helper: Drain Ordered Desktop InputEvent FIFO (1-4, Q, [/Left, ]/Right, L, Expose) ----

// _nwin_poll_keys(arg0=*NativePreview) -> ret0=1 dirty / 0 unchanged
align 4
_nwin_poll_keys:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(ev: u8[24]), align 16
            let np @ abi.s0, lw @ abi.s1, dirty @ abi.s2
            np = a0
            lw = mem64[np + NativePreview.work_base]
            dirty = 0

            // Handle dynamic Hyprland / Wayland / X11 compositor resize cleanly (up to 2048x2048!)
            a0 = lw
            a1 = lw
            movi @t0, NWIN_OFF_INP
            a1 += t0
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
                elseif t0 == wl.WIN_EV_BUTTON then
                    t1 = mem32[a0 + wl.InputEvent.val]
                    if t1 == 1 then
                        // Pointer click hit-test against top 32px HUD buttons
                        a1 = lw
                        movi @t0, NWIN_OFF_INP
                        a1 += t0
                        t0 = mem32[a1 + wl.LinuxInput.mouse_y]
                        if t0 <u 32 then
                            t0 = mem32[a1 + wl.LinuxInput.mouse_x]
                            if t0 >=u 264 then
                                if t0 <u 300 then
                                    // [ISO]
                                    t1 = 0
                                    mem32[np + NativePreview.lease + pev.ViewerLease.view_mode] = t1:32
                                    dirty = 1
                                elseif t0 >=u 304 then
                                    if t0 <u 346 then
                                        // [QUAD]
                                        t1 = 4
                                        mem32[np + NativePreview.lease + pev.ViewerLease.view_mode] = t1:32
                                        dirty = 1
                                    elseif t0 >=u 354 then
                                        if t0 <u 386 then
                                            // [<<] scrub backward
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
                                        elseif t0 >=u 390 then
                                            if t0 <u 422 then
                                                // [>>] scrub forward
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
                                            elseif t0 >=u 426 then
                                                if t0 <u 474 then
                                                    // [LIVE]
                                                    a0 = np
                                                    a0 += NativePreview.lease
                                                    a1 = mem64[np + NativePreview.st]
                                                    invoke pev.viewer_lease_set_live
                                                    dirty = 1
                                                end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                elseif t0 == wl.WIN_EV_KEY then
                    t1 = mem32[a0 + wl.InputEvent.val]
                    if t1 == 1 then
                        t0 = mem32[a0 + wl.InputEvent.code]
                        if t0 == wl.LINUX_KEY_1 then
                            t1 = 0
                            mem32[np + NativePreview.lease + pev.ViewerLease.view_mode] = t1:32
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_2 then
                            t1 = 1
                            mem32[np + NativePreview.lease + pev.ViewerLease.view_mode] = t1:32
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_3 then
                            t1 = 2
                            mem32[np + NativePreview.lease + pev.ViewerLease.view_mode] = t1:32
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_4 then
                            t1 = 3
                            mem32[np + NativePreview.lease + pev.ViewerLease.view_mode] = t1:32
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_Q then
                            t1 = 4
                            mem32[np + NativePreview.lease + pev.ViewerLease.view_mode] = t1:32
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
                        end
                    end
                end
            until np == 0

            r0 = dirty
        end
        ret
    end

// ---- Background Native Window Thread ----

// native_thread_main(arg0=*NativePreview)
align 4
native_thread_main:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(evs: u8[128], nev: i64, ei: u64, dirty: u64), align 16
            let np @ abi.s0, lw @ abi.s1, inp @ abi.s2, wfd @ abi.s3
            np = a0
            lw = mem64[np + NativePreview.work_base]
            inp = lw
            movi @t0, NWIN_OFF_INP
            inp += t0

            // 1. Configure WIN_CFG_NO_ESC_QUIT and open native Wayland (or X11 fallback) window (512 x 544)
            a0 = lw
            a1 = wl.WIN_CFG_NO_ESC_QUIT
            invoke lwin.win_set_config
            a0 = lw
            a1 = inp
            a2 = mem64[np + NativePreview.envp]
            movi @a3, NWIN_W
            movi @a4, NWIN_H
            addr @a5, s_win_title
            invoke lwin.win_open
            if r0 == 0 then
                // 2. Register window fd with epoll (channel 0 eventfd2 is already registered!)
                a0 = lw
                invoke lwin.win_fd
                wfd = r0
                if wfd >=s 0 then
                    a0 = mem32[np + NativePreview.epfd]
                    a1 = sys.EPOLL_CTL_ADD
                    a2 = wfd
                    a3 = sys.EPOLLIN
                    a4 = NWIN_TAG_WIN
                    invoke epl.epoll_ctl
                end

                // 3. Initial bounded ViewerLease sync (default Quad 4-view!) & first frame present
                a0 = np
                a0 += NativePreview.lease
                invoke pev.viewer_lease_init
                t0 = 4
                mem32[np + NativePreview.lease + pev.ViewerLease.view_mode] = t0:32
                a0 = np
                a0 += NativePreview.lease
                a1 = mem64[np + NativePreview.st]
                invoke pev.viewer_lease_sync_live

                a0 = np
                invoke _nwin_render_and_present

                // 4. Event loop: epoll on PreviewChan(0).efd + win_fd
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

                    t0 = 0
                    mem64[stack + frame.dirty] = t0

                    a0 = mem32[np + NativePreview.epfd]
                    addr_stack @a1, frame.evs
                    a2 = 8
                    a3 = 100
                    invoke epl.epoll_wait
                    if r0 >s 0 then
                        mem64[stack + frame.nev] = r0
                        t0 = 0
                        mem64[stack + frame.ei] = t0
                        t1 = mem64[stack + frame.nev]
                        while t0 <u t1 do
                            t1 = t0
                            t1 <<= 4
                            addr_stack @a0, frame.evs
                            a0 += t1
                            a1 = mem64[a0 + epl.EvResult.data]
                            if a1 == NWIN_TAG_EFD then
                                a0 = np
                                a0 += NativePreview.lease
                                a1 = mem64[np + NativePreview.bus]          // channel 0 = PREVIEW_CHAN_WIN
                                a2 = mem64[np + NativePreview.st]
                                invoke pev.viewer_lease_consume_chan
                                if r0 ~= 0 then
                                    t0 = 1
                                    mem64[stack + frame.dirty] = t0
                                end
                            elseif a1 == NWIN_TAG_WIN then
                                a0 = lw
                                a1 = 0
                                invoke lwin.win_pump
                                a0 = np
                                invoke _nwin_poll_keys
                                if r0 ~= 0 then
                                    t0 = 1
                                    mem64[stack + frame.dirty] = t0
                                end
                            end

                            t0 = mem64[stack + frame.ei]
                            t0 += 1
                            mem64[stack + frame.ei] = t0
                            t1 = mem64[stack + frame.nev]
                        end
                    end

                    // Always pump non-blocking once per wakeup to keep Wayland ping/pong & close responsive
                    a0 = lw
                    a1 = 0
                    invoke lwin.win_pump
                    a0 = np
                    invoke _nwin_poll_keys
                    if r0 ~= 0 then
                        t0 = 1
                        mem64[stack + frame.dirty] = t0
                    end

                    t0 = mem64[stack + frame.dirty]
                    if t0 ~= 0 then
                        a0 = np
                        invoke _nwin_render_and_present
                    end
                until np == 0

                // 5. Cleanly release ViewerLease & close native window before thread exits!
                a0 = np
                a0 += NativePreview.lease
                a1 = mem64[np + NativePreview.st]
                invoke pev.viewer_lease_release_all

                a0 = lw
                invoke lwin.win_close
            end
        end
        ret
    end

// ---- Public Start / Stop API ----

// native_preview_start(arg0=*NativePreview, arg1=*Store, arg2=*PreviewBus, arg3=envp) -> ret0=REGI_OK / err
align 4
native_preview_start:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(env_v: u64), align 16
            let np @ abi.s0, st @ abi.s1, bus @ abi.s2, wbase @ abi.s3
            np = a0
            st = a1
            bus = a2
            mem64[stack + frame.env_v] = a3

            a0 = np
            a1 = NativePreview.SIZE
            invoke mem.zero
            mem64[np + NativePreview.st] = st
            mem64[np + NativePreview.bus] = bus
            t0 = mem64[stack + frame.env_v]
            mem64[np + NativePreview.envp] = t0
            t0 = -1
            mem32[np + NativePreview.epfd] = t0:32

            // 1. Enable PREVIEW_CHAN_WIN on PreviewBus
            a0 = bus
            a1 = pev.PREVIEW_CHAN_WIN
            invoke pev.preview_bus_enable_chan
            if r0 ~= 0 then
                r0 = abi0.REGI_ERR_IO
            else
                // 2. Init private 512x512 StudioFb for native window thread
                a0 = np
                a0 += NativePreview.fb
                a1 = 512
                a2 = 512
                invoke studio.studio_fb_init
                if r0 ~= 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    // 3. Allocate 1.19 MiB workspace (LinuxWindow + LinuxInput + XRGB8888 + 64 KiB stack)
                    movi @a0, NWIN_WORK_BYTES
                    a1 = sys.PROT_READ | sys.PROT_WRITE
                    invoke linux.mmap_anon
                    if r0 <s 0 then
                        r0 = abi0.REGI_ERR_OOM
                    else
                        wbase = r0
                        mem64[np + NativePreview.work_base] = wbase

                        // 4. Create epoll watching PREVIEW_CHAN_WIN eventfd2
                        movi @a0, sys.EPOLL_CLOEXEC
                        invoke epl.epoll_create
                        if r0 <s 0 then
                            r0 = abi0.REGI_ERR_IO
                        else
                            mem32[np + NativePreview.epfd] = r0:32
                            a0 = r0
                            a1 = sys.EPOLL_CTL_ADD
                            a2 = mem32[bus + pev.PreviewChan.efd]
                            a3 = sys.EPOLLIN
                            a4 = NWIN_TAG_EFD
                            invoke epl.epoll_ctl

                            // 5. Spawn dedicated native window thread!
                            addr @a0, native_thread_main
                            a1 = np
                            a2 = wbase
                            movi @t0, NWIN_OFF_STACK_TOP
                            a2 += t0
                            a3 = np
                            a3 += NativePreview.ctid
                            invoke thr.thread_spawn
                            if r0 <=s 0 then
                                r0 = abi0.REGI_ERR_IO
                            else
                                t0 = 1
                                mem32[np + NativePreview.started] = t0:32
                                r0 = abi0.REGI_OK
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// native_preview_stop(arg0=*NativePreview)
align 4
native_preview_stop:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, t0 @ abi.t0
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

            a0 = mem32[np + NativePreview.epfd]
            if a0 >=s 0 then
                invoke linux.close
            end
            a0 = mem64[np + NativePreview.work_base]
            if a0 ~= 0 then
                movi @a1, NWIN_WORK_BYTES
                invoke linux.munmap
            end
            a0 = np
            a0 += NativePreview.fb
            invoke studio.studio_fb_destroy
        end
        ret
    end

end
