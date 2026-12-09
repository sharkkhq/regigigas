// src/l7_runtime/preview/window.asm — Layer 7: Per-Quadrant Declarative Live Preview Window
//                                     with PreviewLayout, Race-Free Shadow Animation, Adaptive 60/30Hz Pacing & Toggleable HUD
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/store.asm, src/l3_domain/sdf/grid_sdf.asm,
//               src/l4_render/studio.asm, src/l5_lang/eval.asm, src/l6_io/anim_glb.asm, src/l7_runtime/preview/events.asm,
//               std/abi/{linux,wayland}.asm, std/{mem,atomic,math_ops}.asm, std/gfx/font5x7.asm,
//               std/os/{linux,epoll_linux,sync_linux,thread_linux,linux_window}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Features:
//   - Embedded pev.PreviewLayout (576 B) driving per-quadrant studio.QuadWsConfig (ws_kind, per-quad Revision,
//     dirty_mask, focused_quad, solo_quad, split_x_q16/split_y_q16, cam_sync_mask, and built-in presets 1..4).
//   - Zero shared-Revision mutation race: viewer-owned shadow EditMesh + vx/vy/vz scratch buffer populated via
//     aglb.glb_tick_mesh_anim_into (and shadow bone-socket updates), never mutating shared Revision vertices in-place.
//   - Adaptive 60/30 Hz frame pacing (target 33ms while MCP op_in_flight != 0, else 16ms; wait_ms = max(1, target - last_frame_ms)).
//   - Coarse-to-fine drag tracking (sdf_step = 2 while dragging, fine refinement pass sdf_step = 1 on release).
//   - Toggleable 20px top HUD bar (f57) showing rev, preset, focused quadrant/ws, LIVE/SCRUB/PREV, and active MCP op.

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
import "std/math_ops.asm" as mops
import "std/gfx/font5x7.asm" as f57
import "std/os/linux.asm" as linux
import "std/os/epoll_linux.asm" as epl
import "std/os/sync_linux.asm" as sync
import "std/os/thread_linux.asm" as thr
import "std/os/linux_window.asm" as lwin

if_arch x86
    bits 64
end

// ---- Geometry & Linux Evdev Keycode Constants ----
NWIN_W              = 1024
NWIN_H              = 768
NWIN_MAX_DIM        = 2048              // dynamic resize up to 2048x2048 (demand-paged!)

NWIN_KEY_TAB        = 15                // Tab (evdev KEY_TAB)
NWIN_KEY_LBRACKET   = 26                // '[' (evdev KEY_LEFTBRACE)
NWIN_KEY_RBRACKET   = 27                // ']' (evdev KEY_RIGHTBRACE)
NWIN_KEY_F          = 33                // 'F' (evdev KEY_F) toggle solo_quad
NWIN_KEY_H          = 35                // 'H' (evdev KEY_H) toggle HUD visibility
NWIN_KEY_L          = 38                // 'L' (evdev KEY_L) return focused_quad to LIVE_HEAD
NWIN_KEY_V          = 47                // 'V' toggle SDF enabled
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

// ---- Native Window Preview State (2160 bytes, caller-owned) ----
struct NativePreview, layout=c
    st:             u64                 // +0    *store.Store
    bus:            u64                 // +8    *pev.PreviewBus
    envp:           u64                 // +16   char** process envp
    work_base:      u64                 // +24   demand-paged mmap workspace
    epfd:           i32                 // +32
    ctid:           u32                 // +36   4-byte aligned thread tid/futex word
    started:        u32                 // +40   1 = background thread running
    anim_paused:    u32                 // +44   1 = live animation paused
    lease:          u8[64]              // +48   pev.ViewerLease (<= 2 pinned Revisions)
    fb:             u8[96]              // +112  studio.StudioFb (2048x2048 demand-paged, png_cap=0)
    quad_cams:      u8[256]             // +208  studio.QuadCam[4] (independent free cam per quadrant!)
    drag_quad:      u32                 // +464  active quadrant 0..3 during drag
    drag_mode:      u32                 // +468  0=none, 1=orbit (LMB), 2=pan (RMB/MMB)
    last_mx:        i32                 // +472  last pointer X
    last_my:        i32                 // +476  last pointer Y
    t0_sec:         u64                 // +480  monotonic start ns
    t0_nsec:        u64                 // +488  reserved
    anim_t:         u64                 // +496  f64 current animation elapsed seconds
    has_anim:       u32                 // +504  1 if active revision contains animated meshes
    sdf_enabled:    u32                 // +508  1 = SDF volume enabled
    sdf_grid:       u8[128]             // +512  gsdf.SdfGrid (sparse 256^3 2-level brick volume)
    qjob:           u8[640]             // +640  studio.QuadJob (shared 8-thread parallel render job)
    bar_start:      u8[16]              // +1280 thr.Barrier (target=8, start frame)
    bar_done:       u8[16]              // +1296 thr.Barrier (target=8, frame done)
    w_ctids:        u32[8]              // +1312..1343 worker 1..7 join ctids
    w_args:         u64[16]             // +1344..1471 worker 0..7 {np, wid} pairs
    pool_stop:      u32                 // +1472 atomic u32 shutdown flag
    pool_up:        u32                 // +1476 1 if 7 workers spawned
    _pad2:          u64                 // +1480
    bar_mid:        u8[16]              // +1488 thr.Barrier (target=8, end of 8-core SDF build)
    bar_ren:        u8[16]              // +1504 thr.Barrier (target=8, start of 8-core render)
    sdf_last_rev:   u64                 // +1520 cached revision ptr for zero-cost paused camera orbit
    sdf_last_t:     u64                 // +1528 cached anim_t bits
    sdf_last_pre:   u32                 // +1536 cached smooth_preset
    sdf_cached:     u32                 // +1540 1 if SDF cache valid
    frame_drawn:    u32                 // +1544 1 once initial framebuffer rendered (enables <0.2ms HUD-only fast path)
    init_preset:    u32                 // +1548 initial PRESET_* applied on thread start (0=Classic, 4=Multi-Rev)
    layout:         u8[576]             // +1552 pev.PreviewLayout (per-quadrant ws/src/focus/solo/dirty/HUD)
    shadow_base:    u64                 // +2128 viewer-owned shadow EditMesh + vx/vy/vz scratch mmap
    shadow_cap:     u64                 // +2136 byte capacity of shadow_base
    last_frame_ms:  u64                 // +2144 last render+present duration in ms (adaptive pacing)
    sdf_step:       u32                 // +2152 2 during drag (coarse), 1 idle/refine (fine)
    refine_pending: u32                 // +2156 1 = schedule fine refinement pass after drag release
end
assert NativePreview.SIZE == 2160
assert NativePreview.ctid == 36
assert NativePreview.lease == 48
assert NativePreview.fb == 112
assert NativePreview.quad_cams == 208
assert NativePreview.sdf_grid == 512
assert NativePreview.qjob == 640
assert NativePreview.bar_start == 1280
assert NativePreview.bar_done == 1296
assert NativePreview.layout == 1552
assert NativePreview.shadow_base == 2128

// ---- Contracts ----

contract native_preview_set_init_preset
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.arg1, flags
    stack_max 0
    stack_net 0
end

contract native_preview_start
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract native_preview_wait_close
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract native_preview_stop
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 768
    stack_net 0
end

contract native_thread_main
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 24576
    stack_net 0
end

contract _nwin_hover_quad
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.arg3, abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract _nwin_apply_orbit_sync
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _nwin_apply_zoom_sync
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _nwin_draw_hud
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract _nwin_render_and_present
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 10240
    stack_net 0
end

contract _nwin_poll_input
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2560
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
s_app_id:    byte "regigigas", 0
s_hud_r:     byte "R", 0
s_hud_sep_p: byte " / P", 0
s_hud_sep_q: byte " / Q", 0
s_hud_ws:    byte ":WS", 0
s_hud_live:  byte " / LIVE", 0
s_hud_scrub: byte " / SCRUB", 0
s_hud_prev:  byte " / PREV", 0
s_hud_sep:   byte " / ", 0

end

region text

// ---- Helper: Deduplicated Quadrant Hit-Test ----
// _nwin_hover_quad(arg0=*NativePreview, arg1=mx, arg2=my) -> ret0=0..3
align 4
_nwin_hover_quad:
    do
        let np @ abi.arg0, mx @ abi.arg1, my @ abi.arg2, q @ abi.arg3
        let res @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.solo_quad]
        if t0 <u 4 then
            q = t0
        else
            q = 0
            t0 = mem64[np + NativePreview.work_base]
            t1 = mem32[t0 + lwin.LinuxWindow.width]
            t0 = mem32[np + NativePreview.layout + pev.PreviewLayout.split_x_q16]
            if t0 ~= 0 then
                t1 *= t0
                t1 >>= 16
            else
                t1 >>= 1
            end
            if mx >=u t1 then
                q |= 1
            end

            t0 = mem64[np + NativePreview.work_base]
            t1 = mem32[t0 + lwin.LinuxWindow.height]
            t0 = mem32[np + NativePreview.layout + pev.PreviewLayout.split_y_q16]
            if t0 ~= 0 then
                t1 *= t0
                t1 >>= 16
            else
                t1 >>= 1
            end
            if my >=u t1 then
                q |= 2
            end
        end
        res = q
        ret
    end

// ---- Helper: Apply Orbit (dyaw, dpitch) to Quadrant + Synced Quadrants ----
// _nwin_apply_orbit_sync(arg0=*NativePreview, arg1=q_idx, arg2=dyaw_f64, arg3=dpitch_f64)
align 4
_nwin_apply_orbit_sync:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(dyaw: u64, dpitch: u64, targets: u64), align 16
            let np @ abi.s0, k @ abi.s1, bit @ abi.s2, qc @ abi.s3
            np = a0
            mem64[stack + frame.dyaw] = a2
            mem64[stack + frame.dpitch] = a3

            // Compute bit = 1 << (q_idx & 3)
            a1 &= 3
            bit = 1
            while a1 >u 0 do
                bit <<= 1
                a1 -= 1
            end

            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.cam_sync_mask]
            t1 = t0
            t1 &= bit
            if t1 ~= 0 then
                t0 &= 0x0F
                mem64[stack + frame.targets] = t0
            else
                mem64[stack + frame.targets] = bit
            end

            k = 0
            bit = 1
            while k <u 4 do
                t0 = mem64[stack + frame.targets]
                t0 &= bit
                if t0 ~= 0 then
                    qc = k
                    qc <<= 6
                    qc += np
                    qc += NativePreview.quad_cams

                    a0 = mem64[stack + frame.dyaw]
                    if a0 ~= 0 then
                        a1 = mem64[qc + studio.QuadCam.yaw]
                        invoke fm.f64_add
                        mem64[qc + studio.QuadCam.yaw] = r0
                    end

                    a0 = mem64[stack + frame.dpitch]
                    if a0 ~= 0 then
                        a1 = mem64[qc + studio.QuadCam.pitch]
                        invoke fm.f64_add
                        a0 = r0
                        movi @a1, 0xBFF8CCCCCCCCCCCD        // -1.55
                        invoke fm.f64_max
                        a0 = r0
                        movi @a1, 0x3FF8CCCCCCCCCCCD        // +1.55
                        invoke fm.f64_min
                        mem64[qc + studio.QuadCam.pitch] = r0
                    end
                end
                bit <<= 1
                k += 1
            end

            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
            t1 = mem64[stack + frame.targets]
            t0 |= t1
            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
        end
        ret
    end

// ---- Helper: Apply Zoom Factor to Quadrant + Synced Quadrants ----
// _nwin_apply_zoom_sync(arg0=*NativePreview, arg1=q_idx, arg2=zmul_f64)
align 4
_nwin_apply_zoom_sync:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(zmul: u64, targets: u64), align 16
            let np @ abi.s0, k @ abi.s1, bit @ abi.s2, qc @ abi.s3
            np = a0
            mem64[stack + frame.zmul] = a2

            a1 &= 3
            bit = 1
            while a1 >u 0 do
                bit <<= 1
                a1 -= 1
            end

            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.cam_sync_mask]
            t1 = t0
            t1 &= bit
            if t1 ~= 0 then
                t0 &= 0x0F
                mem64[stack + frame.targets] = t0
            else
                mem64[stack + frame.targets] = bit
            end

            k = 0
            bit = 1
            while k <u 4 do
                t0 = mem64[stack + frame.targets]
                t0 &= bit
                if t0 ~= 0 then
                    qc = k
                    qc <<= 6
                    qc += np
                    qc += NativePreview.quad_cams

                    a0 = mem64[qc + studio.QuadCam.zoom]
                    a1 = mem64[stack + frame.zmul]
                    invoke fm.f64_mul
                    a0 = r0
                    movi @a1, 0x3FC0000000000000            // min 0.125
                    invoke fm.f64_max
                    a0 = r0
                    movi @a1, 0x4030000000000000            // max 16.0
                    invoke fm.f64_min
                    mem64[qc + studio.QuadCam.zoom] = r0
                end
                bit <<= 1
                k += 1
            end

            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
            t1 = mem64[stack + frame.targets]
            t0 |= t1
            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
        end
        ret
    end

// ---- Helper: Toggleable 20px Top HUD Overlay (std/gfx/font5x7.asm) ----
// _nwin_draw_hud(arg0=*NativePreview, arg1=u32* xrgb, arg2=win_w)
align 4
_nwin_draw_hud:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(fq: u64, rev_id: u64, ws_k: u64, src_k: u64), align 16
            let np @ abi.s0, xrgb @ abi.s1, ww @ abi.s2, cur_x @ abi.s3
            np = a0
            xrgb = a1
            ww = a2

            // 1. 20px semi-dark bar [0..ww, 0..20) + 1px bottom divider at y=19
            a0 = xrgb
            a1 = ww
            a2 = 0
            movi @a3, 0x00140000                            // h=20 << 16
            a3 |= ww
            movi @a4, 0xFF1A1E26
            a5 = ww
            invoke f57.fill_rect

            a0 = xrgb
            a1 = ww
            movi @a2, 0x00130000                            // y=19 << 16
            movi @a3, 0x00010000                            // h=1 << 16
            a3 |= ww
            movi @a4, 0xFF3A4458
            a5 = ww
            invoke f57.fill_rect

            // Gather focused quadrant metadata
            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
            t0 &= 3
            mem64[stack + frame.fq] = t0

            a0 = np
            a0 += NativePreview.layout
            a1 = t0
            invoke pev.preview_layout_resolve_rev
            t1 = 0
            if r0 ~= 0 then
                t1 = mem64[r0 + abi0.Revision.revision_id]
            end
            mem64[stack + frame.rev_id] = t1

            t0 = mem64[stack + frame.fq]
            t0 <<= 7
            t0 += np
            t0 += NativePreview.layout
            t1 = mem8[t0 + pev.QuadSlot.ws_kind]
            mem64[stack + frame.ws_k] = t1
            t1 = mem8[t0 + pev.QuadSlot.src_kind]
            mem64[stack + frame.src_k] = t1

            // 2. Draw "R<rev> / P<preset> / Q<focus>:WS<ws> / <LIVE|SCRUB|PREV> [ / <op_label>]"
            cur_x = 8

            a0 = xrgb
            a1 = ww
            a2 = cur_x
            a3 = 6
            addr @a4, s_hud_r
            movi @a5, 0x00000001FFE8EEFC
            invoke f57.draw_string
            cur_x = r0

            a0 = xrgb
            a1 = ww
            a2 = cur_x
            a3 = 6
            a4 = mem64[stack + frame.rev_id]
            movi @a5, 0x00000001FF58D068
            invoke f57.draw_u64
            cur_x = r0

            a0 = xrgb
            a1 = ww
            a2 = cur_x
            a3 = 6
            addr @a4, s_hud_sep_p
            movi @a5, 0x00000001FF9AA8BC
            invoke f57.draw_string
            cur_x = r0

            a0 = xrgb
            a1 = ww
            a2 = cur_x
            a3 = 6
            a4 = mem8[np + NativePreview.layout + pev.PreviewLayout.active_preset]
            movi @a5, 0x00000001FFE8EEFC
            invoke f57.draw_u64
            cur_x = r0

            a0 = xrgb
            a1 = ww
            a2 = cur_x
            a3 = 6
            addr @a4, s_hud_sep_q
            movi @a5, 0x00000001FF9AA8BC
            invoke f57.draw_string
            cur_x = r0

            a0 = xrgb
            a1 = ww
            a2 = cur_x
            a3 = 6
            a4 = mem64[stack + frame.fq]
            movi @a5, 0x00000001FF48C8E8
            invoke f57.draw_u64
            cur_x = r0

            a0 = xrgb
            a1 = ww
            a2 = cur_x
            a3 = 6
            addr @a4, s_hud_ws
            movi @a5, 0x00000001FF9AA8BC
            invoke f57.draw_string
            cur_x = r0

            a0 = xrgb
            a1 = ww
            a2 = cur_x
            a3 = 6
            a4 = mem64[stack + frame.ws_k]
            movi @a5, 0x00000001FFE8EEFC
            invoke f57.draw_u64
            cur_x = r0

            t0 = mem64[stack + frame.src_k]
            a0 = xrgb
            a1 = ww
            a2 = cur_x
            a3 = 6
            if t0 == pev.QSRC_PINNED_REV then
                addr @a4, s_hud_scrub
                movi @a5, 0x00000001FFF0B048
            elseif t0 == pev.QSRC_PREV_REV then
                addr @a4, s_hud_prev
                movi @a5, 0x00000001FFF0B048
            else
                addr @a4, s_hud_live
                movi @a5, 0x00000001FF58D068
            end
            invoke f57.draw_string
            cur_x = r0

            // Optional active MCP op label when op_in_flight != 0
            t0 = mem32[np + NativePreview.lease + pev.ViewerLease.op_in_flight]
            if t0 ~= 0 then
                a0 = xrgb
                a1 = ww
                a2 = cur_x
                a3 = 6
                addr @a4, s_hud_sep
                movi @a5, 0x00000001FF9AA8BC
                invoke f57.draw_string
                cur_x = r0

                a0 = xrgb
                a1 = ww
                a2 = cur_x
                a3 = 6
                a4 = np
                a4 += NativePreview.lease + pev.ViewerLease.op_label
                movi @a5, 0x00000001FFF0B048
                invoke f57.draw_string
            end
        end
        ret
    end

// ---- Helper: Shadow-Buffered Non-Mutating Animation, Per-Quadrant Workspaces, 8-Core Render, HUD & Present ----
// _nwin_render_and_present(arg0=*NativePreview) -> ret0=0 ok / <0 err
align 4
_nwin_render_and_present:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(q_meshes: u64[256], q_revs: u64[4], q_arr_ptrs: u64[4], q_cnt: u64[4], q_uniq: u64[4], wm_orig: u64[64], wm_sh: u64[64], ws_cfg: u8[48], win_w: u64, win_h: u64, qi: u64, mi: u64, mp: u64, any_a: u64, need_b: u64, cursor: u64, sh_mp: u64, svx: u64, svy: u64, svz: u64, sh_wm: u64, wm_cnt: u64, prim_q: u64), align 16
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

            // Fast path (<0.2ms): HUD-only dirty update (e.g. EV_AGENT_OP_BEGIN/END while loading new models/textures!)
            t0 = mem32[np + NativePreview.frame_drawn]
            if t0 ~= 0 then
                t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                t1 = t0
                t1 &= 0x0F
                if t1 == 0 then
                    t0 &= 0x10
                    if t0 ~= 0 then
                        t0 = 0
                        t1 = mem32[np + NativePreview.has_anim]
                        if t1 ~= 0 then
                            t1 = mem32[np + NativePreview.anim_paused]
                            if t1 == 0 then
                                t0 = 1
                            end
                        end
                        t1 = mem32[np + NativePreview.refine_pending]
                        if t1 ~= 0 then
                            t0 = 1
                        end
                        if t0 == 0 then
                            goto .hud_present
                        end
                    end
                end
            end

            // 1. Resolve per-quadrant Revisions from PreviewLayout (deduplicating identical Revision* pins!)
            t0 = 0
            mem64[stack + frame.qi] = t0
            while t0 <u 4 do
                a0 = np
                a0 += NativePreview.layout
                a1 = t0
                invoke pev.preview_layout_resolve_rev
                mem64[stack + frame.mp] = r0                // save resolved *Revision (avoids a0/r0 alias on aapcs64)

                t0 = mem64[stack + frame.qi]
                a1 = t0
                a1 <<= 3
                addr_stack @a2, frame.q_revs
                a0 = mem64[stack + frame.mp]
                mem64[a2 + a1] = a0

                // Check if an earlier quadrant p < qi resolved to the exact same *Revision
                a3 = 0
                a4 = 0                                      // found = 0
                while a3 <u t0 do
                    t1 = a3
                    t1 <<= 3
                    addr_stack @a0, frame.q_revs
                    a0 = mem64[a0 + t1]
                    a2 = mem64[stack + frame.mp]
                    if a0 == a2 then
                        addr_stack @a0, frame.q_arr_ptrs
                        a2 = mem64[a0 + t1]
                        mem64[a0 + a1] = a2
                        addr_stack @a0, frame.q_cnt
                        a2 = mem64[a0 + t1]
                        mem64[a0 + a1] = a2
                        addr_stack @a0, frame.q_uniq
                        a2 = 0
                        mem64[a0 + a1] = a2
                        a4 = 1
                        break
                    end
                    a3 += 1
                end

                if a4 == 0 then
                    // Unique Revision for quadrant qi: collect meshes into q_meshes[qi * 64]
                    a2 = t0
                    a2 <<= 9                                // qi * 512 B (64 * 8)
                    addr_stack @a3, frame.q_meshes
                    a3 += a2
                    addr_stack @a0, frame.q_arr_ptrs
                    mem64[a0 + a1] = a3
                    addr_stack @a0, frame.q_uniq
                    a2 = 1
                    mem64[a0 + a1] = a2

                    a0 = mem64[stack + frame.mp]
                    if a0 ~= 0 then
                        a1 = a3
                        a2 = 64
                        invoke ev.eval_collect_meshes
                        t0 = mem64[stack + frame.qi]
                        a1 = t0
                        a1 <<= 3
                        addr_stack @a2, frame.q_cnt
                        mem64[a2 + a1] = r0
                    else
                        addr_stack @a0, frame.q_cnt
                        a2 = 0
                        mem64[a0 + a1] = a2
                    end
                end

                t0 = mem64[stack + frame.qi]
                t0 += 1
                mem64[stack + frame.qi] = t0
            end

            // 2. Update monotonic animation timer (unless paused) via epl.clock_monotonic_ns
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

            // 3. Size viewer-owned shadow scratch buffer for all animated & bone-attached meshes (ZERO shared-Revision mutation!)
            t0 = 0
            mem64[stack + frame.any_a] = t0
            mem64[stack + frame.need_b] = t0
            mem64[stack + frame.qi] = t0
            while t0 <u 4 do
                a1 = t0
                a1 <<= 3
                addr_stack @a0, frame.q_uniq
                a2 = mem64[a0 + a1]
                if a2 ~= 0 then
                    addr_stack @a0, frame.q_cnt
                    a3 = mem64[a0 + a1]
                    a4 = 0
                    while a4 <u a3 do
                        addr_stack @a0, frame.q_arr_ptrs
                        a0 = mem64[a0 + a1]
                        t1 = a4
                        t1 <<= 3
                        a0 = mem64[a0 + t1]
                        t1 = mem32[a0 + abi0.EditMesh.flags]
                        t1 &= abi0.MESH_FLAG_HAS_EXTRA
                        if t1 ~= 0 then
                            t1 = mem64[a0 + abi0.EditMesh.name_off]
                            if t1 ~= 0 then
                                a2 = mem32[t1 + abi0.MeshExtra.anim_active]
                                if a2 ~= 0 then
                                    // Reserve optional shadow world_mats (joint_count * 128 B) for race-free live bone attachments
                                    a5 = mem32[t1 + abi0.MeshExtra.joint_count]
                                    if a5 <=u aglb.ANIM_MAX_JOINTS then
                                        a5 <<= 7
                                    else
                                        a5 = 0
                                    end
                                else
                                    a5 = 0
                                    a2 = mem64[t1 + abi0.MeshExtra.attach_parent]
                                end
                                if a2 ~= 0 then
                                    // Need 96B EditMesh header + 3 * align16(vert_count * 8) + optional shadow world_mats
                                    t1 = mem32[a0 + abi0.EditMesh.vert_count]
                                    t1 <<= 3
                                    t1 += 15
                                    movi @a2, 0xFFFFFFFFFFFFFFF0
                                    t1 &= a2
                                    a2 = t1
                                    a2 += t1
                                    a2 += t1
                                    a2 += abi0.EditMesh.SIZE
                                    a2 += a5
                                    t1 = mem64[stack + frame.need_b]
                                    t1 += a2
                                    mem64[stack + frame.need_b] = t1
                                end
                            end
                        end
                        a4 += 1
                    end
                end
                t0 = mem64[stack + frame.qi]
                t0 += 1
                mem64[stack + frame.qi] = t0
            end

            // Lazily allocate / grow viewer-owned shadow scratch mmap if needed
            t0 = mem64[stack + frame.need_b]
            if t0 >u 0 then
                t1 = mem64[np + NativePreview.shadow_cap]
                if t0 >u t1 then
                    // Round up to 4096 B page, min 65536 B
                    t0 += 4095
                    movi @a1, 0xFFFFFFFFFFFFF000
                    t0 &= a1
                    movi @a1, 65536
                    if t0 <u a1 then
                        t0 = a1
                    end
                    mem64[stack + frame.cursor] = t0

                    a0 = mem64[np + NativePreview.shadow_base]
                    if a0 ~= 0 then
                        a1 = mem64[np + NativePreview.shadow_cap]
                        invoke linux.munmap
                        t0 = 0
                        mem64[np + NativePreview.shadow_base] = t0
                        mem64[np + NativePreview.shadow_cap] = t0
                    end

                    a0 = mem64[stack + frame.cursor]
                    a1 = sys.PROT_READ | sys.PROT_WRITE
                    invoke linux.mmap_anon
                    if r0 >=s 0 then
                        mem64[np + NativePreview.shadow_base] = r0
                        t0 = mem64[stack + frame.cursor]
                        mem64[np + NativePreview.shadow_cap] = t0
                    end
                end

                a0 = mem64[np + NativePreview.shadow_base]
                t0 = mem64[stack + frame.need_b]
                t1 = mem64[np + NativePreview.shadow_cap]
                if a0 ~= 0 then
                    if t1 >=u t0 then
                        mem64[stack + frame.cursor] = a0

                        // Pass A: Evaluate skeletal animation (+ shadow world_mats) via glb_tick_mesh_anim_into_wm!
                        t0 = 0
                        mem64[stack + frame.wm_cnt] = t0
                        mem64[stack + frame.qi] = t0
                        while t0 <u 4 do
                            a1 = t0
                            a1 <<= 3
                            addr_stack @a0, frame.q_uniq
                            a2 = mem64[a0 + a1]
                            if a2 ~= 0 then
                                t1 = 0
                                mem64[stack + frame.mi] = t1
                                addr_stack @a0, frame.q_cnt
                                a3 = mem64[a0 + a1]
                                while t1 <u a3 do
                                    addr_stack @a0, frame.q_arr_ptrs
                                    a0 = mem64[a0 + a1]
                                    t1 <<= 3
                                    a0 = mem64[a0 + t1]
                                    mem64[stack + frame.mp] = a0
                                    a2 = mem32[a0 + abi0.EditMesh.flags]
                                    a2 &= abi0.MESH_FLAG_HAS_EXTRA
                                    if a2 ~= 0 then
                                        a2 = mem64[a0 + abi0.EditMesh.name_off]
                                        if a2 ~= 0 then
                                            a2 = mem32[a2 + abi0.MeshExtra.anim_active]
                                            if a2 ~= 0 then
                                                t0 = 1
                                                mem64[stack + frame.any_a] = t0

                                                // Carve shadow EditMesh (96B) + svx/svy/svz + shadow world_mats from viewer-owned scratch
                                                a0 = mem64[stack + frame.cursor]
                                                mem64[stack + frame.sh_mp] = a0
                                                a1 = mem64[stack + frame.mp]
                                                a2 = abi0.EditMesh.SIZE
                                                invoke mem.copy

                                                a0 = mem64[stack + frame.cursor]
                                                a0 += abi0.EditMesh.SIZE
                                                a1 = mem64[stack + frame.mp]
                                                t1 = mem32[a1 + abi0.EditMesh.vert_count]
                                                t1 <<= 3
                                                t1 += 15
                                                movi @a2, 0xFFFFFFFFFFFFFFF0
                                                t1 &= a2

                                                mem64[stack + frame.svx] = a0
                                                a0 += t1
                                                mem64[stack + frame.svy] = a0
                                                a0 += t1
                                                mem64[stack + frame.svz] = a0
                                                a0 += t1

                                                // Carve shadow world_mats (joint_count * 128 B) when joints <= ANIM_MAX_JOINTS
                                                a2 = mem64[a1 + abi0.EditMesh.name_off]
                                                t1 = mem32[a2 + abi0.MeshExtra.joint_count]
                                                if t1 >u 0 then
                                                    if t1 <=u aglb.ANIM_MAX_JOINTS then
                                                        mem64[stack + frame.sh_wm] = a0
                                                        t1 <<= 7
                                                        a0 += t1
                                                    else
                                                        t0 = 0
                                                        mem64[stack + frame.sh_wm] = t0
                                                    end
                                                else
                                                    t0 = 0
                                                    mem64[stack + frame.sh_wm] = t0
                                                end
                                                mem64[stack + frame.cursor] = a0

                                                a0 = mem64[stack + frame.sh_mp]
                                                t0 = mem64[stack + frame.svx]
                                                mem64[a0 + abi0.EditMesh.verts_x] = t0
                                                t0 = mem64[stack + frame.svy]
                                                mem64[a0 + abi0.EditMesh.verts_y] = t0
                                                t0 = mem64[stack + frame.svz]
                                                mem64[a0 + abi0.EditMesh.verts_z] = t0

                                                // Tick animation + shadow world_mats into viewer-owned buffers (NEVER mutates shared Revision!)
                                                a0 = mem64[stack + frame.mp]
                                                a1 = mem64[np + NativePreview.anim_t]
                                                a2 = mem64[stack + frame.svx]
                                                a3 = mem64[stack + frame.svy]
                                                a4 = mem64[stack + frame.svz]
                                                a5 = mem64[stack + frame.sh_wm]
                                                invoke aglb.glb_tick_mesh_anim_into_wm

                                                // Record (orig_mp -> sh_wm) so Pass B bone-attached props follow live animated joints!
                                                t1 = mem64[stack + frame.sh_wm]
                                                if t1 ~= 0 then
                                                    t0 = mem64[stack + frame.wm_cnt]
                                                    if t0 <u 64 then
                                                        a2 = t0
                                                        a2 <<= 3
                                                        addr_stack @a0, frame.wm_orig
                                                        a1 = mem64[stack + frame.mp]
                                                        mem64[a0 + a2] = a1
                                                        addr_stack @a0, frame.wm_sh
                                                        mem64[a0 + a2] = t1
                                                        t0 += 1
                                                        mem64[stack + frame.wm_cnt] = t0
                                                    end
                                                end

                                                // Swap shadow EditMesh* into this quadrant's mesh pointer array
                                                t0 = mem64[stack + frame.qi]
                                                t0 <<= 3
                                                addr_stack @a0, frame.q_arr_ptrs
                                                a0 = mem64[a0 + t0]
                                                t1 = mem64[stack + frame.mi]
                                                t1 <<= 3
                                                a2 = mem64[stack + frame.sh_mp]
                                                mem64[a0 + t1] = a2
                                            end
                                        end
                                    end
                                    t1 = mem64[stack + frame.mi]
                                    t1 += 1
                                    mem64[stack + frame.mi] = t1
                                    t0 = mem64[stack + frame.qi]
                                    a1 = t0
                                    a1 <<= 3
                                    addr_stack @a0, frame.q_cnt
                                    a3 = mem64[a0 + a1]
                                end
                            end
                            t0 = mem64[stack + frame.qi]
                            t0 += 1
                            mem64[stack + frame.qi] = t0
                        end

                        // Pass B: Update bone-socket attached children into viewer-owned shadow EditMesh using live parent sh_wm!
                        t0 = 0
                        mem64[stack + frame.qi] = t0
                        while t0 <u 4 do
                            a1 = t0
                            a1 <<= 3
                            addr_stack @a0, frame.q_uniq
                            a2 = mem64[a0 + a1]
                            if a2 ~= 0 then
                                t1 = 0
                                mem64[stack + frame.mi] = t1
                                addr_stack @a0, frame.q_cnt
                                a3 = mem64[a0 + a1]
                                while t1 <u a3 do
                                    addr_stack @a0, frame.q_arr_ptrs
                                    a0 = mem64[a0 + a1]
                                    t1 <<= 3
                                    a0 = mem64[a0 + t1]
                                    mem64[stack + frame.mp] = a0
                                    a2 = mem32[a0 + abi0.EditMesh.flags]
                                    a2 &= abi0.MESH_FLAG_HAS_EXTRA
                                    if a2 ~= 0 then
                                        a2 = mem64[a0 + abi0.EditMesh.name_off]
                                        if a2 ~= 0 then
                                            a2 = mem64[a2 + abi0.MeshExtra.attach_parent]
                                            if a2 ~= 0 then
                                                mem64[stack + frame.sh_wm] = a2             // temporarily hold parent_orig ptr
                                                a0 = mem64[stack + frame.cursor]
                                                mem64[stack + frame.sh_mp] = a0
                                                a1 = mem64[stack + frame.mp]
                                                a2 = abi0.EditMesh.SIZE
                                                invoke mem.copy

                                                a0 = mem64[stack + frame.cursor]
                                                a0 += abi0.EditMesh.SIZE
                                                a1 = mem64[stack + frame.mp]
                                                t1 = mem32[a1 + abi0.EditMesh.vert_count]
                                                t1 <<= 3
                                                t1 += 15
                                                movi @a2, 0xFFFFFFFFFFFFFFF0
                                                t1 &= a2

                                                mem64[stack + frame.svx] = a0
                                                a0 += t1
                                                mem64[stack + frame.svy] = a0
                                                a0 += t1
                                                mem64[stack + frame.svz] = a0
                                                a0 += t1
                                                mem64[stack + frame.cursor] = a0

                                                a0 = mem64[stack + frame.sh_mp]
                                                t0 = mem64[stack + frame.svx]
                                                mem64[a0 + abi0.EditMesh.verts_x] = t0
                                                t0 = mem64[stack + frame.svy]
                                                mem64[a0 + abi0.EditMesh.verts_y] = t0
                                                t0 = mem64[stack + frame.svz]
                                                mem64[a0 + abi0.EditMesh.verts_z] = t0

                                                // Lookup parent's freshly ticked shadow world_mats (0 fallback if parent static)
                                                a1 = 0
                                                a2 = mem64[stack + frame.sh_wm]             // parent_orig
                                                t0 = 0
                                                t1 = mem64[stack + frame.wm_cnt]
                                                while t0 <u t1 do
                                                    a3 = t0
                                                    a3 <<= 3
                                                    addr_stack @a4, frame.wm_orig
                                                    a4 = mem64[a4 + a3]
                                                    if a4 == a2 then
                                                        addr_stack @a4, frame.wm_sh
                                                        a1 = mem64[a4 + a3]
                                                        break
                                                    end
                                                    t0 += 1
                                                end

                                                a0 = mem64[stack + frame.sh_mp]
                                                invoke aglb.glb_update_attached_wm

                                                t0 = mem64[stack + frame.qi]
                                                t0 <<= 3
                                                addr_stack @a0, frame.q_arr_ptrs
                                                a0 = mem64[a0 + t0]
                                                t1 = mem64[stack + frame.mi]
                                                t1 <<= 3
                                                a2 = mem64[stack + frame.sh_mp]
                                                mem64[a0 + t1] = a2
                                            end
                                        end
                                    end
                                    t1 = mem64[stack + frame.mi]
                                    t1 += 1
                                    mem64[stack + frame.mi] = t1
                                    t0 = mem64[stack + frame.qi]
                                    a1 = t0
                                    a1 <<= 3
                                    addr_stack @a0, frame.q_cnt
                                    a3 = mem64[a0 + a1]
                                end
                            end
                            t0 = mem64[stack + frame.qi]
                            t0 += 1
                            mem64[stack + frame.qi] = t0
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.any_a]
            mem32[np + NativePreview.has_anim] = t0:32

            // 4. Configure QuadJob + QuadWsConfig from PreviewLayout and invoke studio_quad_set_workspaces!
            mem32[np + NativePreview.fb + studio.StudioFb.width] = ww:32
            t0 = mem64[stack + frame.win_h]
            mem32[np + NativePreview.fb + studio.StudioFb.height] = t0:32

            // Choose primary quadrant matching live_rev (fallback Q0) for scene AABB & SDF build
            t0 = 0
            mem64[stack + frame.prim_q] = t0
            a2 = mem64[np + NativePreview.layout + pev.PreviewLayout.live_rev]
            if a2 ~= 0 then
                a3 = 0
                while a3 <u 4 do
                    t1 = a3
                    t1 <<= 3
                    addr_stack @a0, frame.q_revs
                    a0 = mem64[a0 + t1]
                    if a0 == a2 then
                        mem64[stack + frame.prim_q] = a3
                        break
                    end
                    a3 += 1
                end
            end

            a0 = np
            a0 += NativePreview.qjob
            t0 = np
            t0 += NativePreview.fb
            mem64[a0 + studio.QuadJob.fb] = t0
            t1 = mem64[stack + frame.prim_q]
            t1 <<= 3
            addr_stack @a1, frame.q_arr_ptrs
            a1 = mem64[a1 + t1]
            mem64[a0 + studio.QuadJob.arr] = a1
            addr_stack @a1, frame.q_cnt
            a1 = mem64[a1 + t1]
            mem64[a0 + studio.QuadJob.mcnt] = a1
            t0 = np
            t0 += NativePreview.quad_cams
            mem64[a0 + studio.QuadJob.qcams] = t0

            // Enable sdf_grid if sdf_enabled != 0 and any quadrant uses SDF_VOLUME or SDF_SLICE
            t0 = 0
            t1 = mem32[np + NativePreview.sdf_enabled]
            if t1 ~= 0 then
                a2 = 0
                while a2 <u 4 do
                    a3 = a2
                    a3 <<= 7
                    a3 += np
                    a3 += NativePreview.layout
                    a4 = mem8[a3 + pev.QuadSlot.ws_kind]
                    if a4 == pev.WS_SDF_VOLUME then
                        t0 = np
                        t0 += NativePreview.sdf_grid
                        break
                    elseif a4 == pev.WS_SDF_SLICE then
                        t0 = np
                        t0 += NativePreview.sdf_grid
                        break
                    end
                    a2 += 1
                end
            end
            mem64[a0 + studio.QuadJob.sdf_g] = t0

            // Compute sdf_dirty: rebuild 256^3 SDF ONLY when revision, anim_t, or smoothness changed!
            t1 = 0
            if t0 ~= 0 then
                a1 = mem64[a0 + studio.QuadJob.mcnt]
                if a1 >u 0 then
                    r0 = mem64[np + NativePreview.layout + pev.PreviewLayout.live_rev]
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
                        // Avoid starving active MCP model/texture loads with 8-core 256^3 SDF rebuilds when a cached SDF is already present
                        a1 = mem32[np + NativePreview.lease + pev.ViewerLease.op_in_flight]
                        if a1 ~= 0 then
                            a2 = mem32[np + NativePreview.sdf_cached]
                            if a2 ~= 0 then
                                t1 = 0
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

            // Build studio.QuadWsConfig from PreviewLayout
            addr_stack @a1, frame.ws_cfg
            t0 = mem8[np + NativePreview.layout + pev.QuadSlot.ws_kind]
            mem8[a1 + studio.QuadWsConfig.ws_modes + 0] = t0
            t0 = mem8[np + NativePreview.layout + pev.QuadSlot.SIZE + pev.QuadSlot.ws_kind]
            mem8[a1 + studio.QuadWsConfig.ws_modes + 1] = t0
            t0 = mem8[np + NativePreview.layout + 256 + pev.QuadSlot.ws_kind]
            mem8[a1 + studio.QuadWsConfig.ws_modes + 2] = t0
            t0 = mem8[np + NativePreview.layout + 384 + pev.QuadSlot.ws_kind]
            mem8[a1 + studio.QuadWsConfig.ws_modes + 3] = t0

            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
            t0 &= 0x0F
            t1 = mem32[np + NativePreview.has_anim]
            if t1 ~= 0 then
                t1 = mem32[np + NativePreview.anim_paused]
                if t1 == 0 then
                    t0 = 0x0F
                end
            end
            if t0 == 0 then
                t0 = 0x0F
            end
            mem8[a1 + studio.QuadWsConfig.dirty_mask] = t0

            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
            mem8[a1 + studio.QuadWsConfig.focus_q] = t0
            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.solo_quad]
            mem8[a1 + studio.QuadWsConfig.solo_q] = t0
            t0 = 0
            mem8[a1 + studio.QuadWsConfig._pad0] = t0

            t0 = mem32[np + NativePreview.layout + pev.PreviewLayout.split_x_q16]
            mem32[a1 + studio.QuadWsConfig.split_x_q16] = t0:32
            t0 = mem32[np + NativePreview.layout + pev.PreviewLayout.split_y_q16]
            mem32[a1 + studio.QuadWsConfig.split_y_q16] = t0:32

            addr_stack @t0, frame.q_arr_ptrs
            mem64[a1 + studio.QuadWsConfig.rev_arr4] = t0
            addr_stack @t0, frame.q_cnt
            mem64[a1 + studio.QuadWsConfig.rev_cnt4] = t0

            t0 = mem32[np + NativePreview.sdf_step]
            mem64[a1 + studio.QuadWsConfig.param0] = t0
            t0 = 0
            mem64[a1 + studio.QuadWsConfig.param1] = t0

            invoke studio.studio_quad_set_workspaces

            // Prepare scene AABB, 4 cameras, viewport-scoped clear, & SDF directory (if sdf_dirty)
            a0 = np
            a0 += NativePreview.qjob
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

                // Phase 2 (8-core parallel!): Per-quadrant workspaces + 5/8-band SDF raymarch!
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
                a1 = mem64[np + NativePreview.qjob + studio.QuadJob.arr]
                a2 = mem64[np + NativePreview.qjob + studio.QuadJob.mcnt]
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

            // 5. Crisp 1:1 native pixel-for-pixel RGBA8888 -> XRGB8888 blit across entire win_w x win_h!
            rgba = mem64[np + NativePreview.fb + studio.StudioFb.rgba]
            a0 = xrgb
            a1 = ww
            t0 = mem64[stack + frame.win_h]
            a1 *= t0
            t0 = 0
            while t0 <u a1 do
                t1 = mem32[rgba]
                a2 = t1
                a2 &= 0xFF                                  // R
                a2 <<= 16
                a3 = t1
                a3 &= 0xFF00                                // G << 8
                a2 |= a3
                a3 = t1
                a3 >>= 16
                a3 &= 0xFF                                  // B
                a2 |= a3
                movi @t1, 0xFF000000
                a2 |= t1
                mem32[a0] = a2:32
                rgba += 4
                a0 += 4
                t0 += 1
            end

            t0 = 1
            mem32[np + NativePreview.frame_drawn] = t0:32

        .hud_present:
            // 6. Toggleable 20px top HUD overlay (std/gfx/font5x7.asm)
            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.hud_visible]
            if t0 ~= 0 then
                a0 = np
                a1 = xrgb
                a2 = ww
                invoke _nwin_draw_hud
            end

            // 7. Present XRGB8888 framebuffer via Wayland SHM / X11
            a0 = mem64[np + NativePreview.work_base]
            a1 = xrgb
            invoke lwin.present_xrgb32

            // 8. Clear layout.dirty_mask after presenting
            t0 = 0
            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
        end
        ret
    end

// ---- Helper: Drain Input FIFO — Deduplicated Per-Quadrant Controls, Camera Sync & Coarse-to-Fine Drag ----
// _nwin_poll_input(arg0=*NativePreview) -> ret0=1 dirty / 0 unchanged
align 4
_nwin_poll_input:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ev: u8[24], tmp_cams: u8[256], inp_p: u64, dx: i64, dy: i64, cy: u64, sy: u64, cp: u64, sp: u64, pstep: u64, fdx: u64, fdy: u64, dyaw: u64, dpitch: u64, fq_tmp: u64), align 16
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
            invoke lwin.check_resize
            if r0 == 1 then
                t0 = 0x1F
                mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                dirty = 1
            end

            repeat
                a0 = lw
                addr_stack @a1, frame.ev
                invoke lwin.next_event
                if r0 == 0 then
                    break
                end

                addr_stack @a0, frame.ev
                t0 = mem32[a0 + wl.InputEvent.type]
                if t0 == wl.WIN_EV_EXPOSE then
                    t0 = 0x1F
                    mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                    dirty = 1
                elseif t0 == wl.WIN_EV_CONFIGURE then
                    t0 = 0x1F
                    mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                    dirty = 1
                elseif t0 == wl.WIN_EV_BUTTON then
                    t1 = mem32[a0 + wl.InputEvent.val]
                    a1 = mem64[stack + frame.inp_p]
                    if t1 == 1 then
                        // Mouse button press: lock active quadrant, update focused_quad, start coarse drag!
                        a2 = mem32[a1 + wl.LinuxInput.mouse_x]
                        a3 = mem32[a1 + wl.LinuxInput.mouse_y]
                        mem32[np + NativePreview.last_mx] = a2:32
                        mem32[np + NativePreview.last_my] = a3:32

                        a0 = np
                        a1 = a2
                        a2 = a3
                        invoke _nwin_hover_quad
                        mem32[np + NativePreview.drag_quad] = r0:32
                        mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad] = r0

                        // LMB (bit 0) -> orbit (1); RMB/MMB (bits 1|2) -> pan (2)
                        a1 = mem64[stack + frame.inp_p]
                        t0 = mem32[a1 + wl.LinuxInput.mouse_buttons]
                        t1 = t0
                        t1 &= 6
                        if t1 ~= 0 then
                            t0 = 2
                        else
                            t0 = 1
                        end
                        mem32[np + NativePreview.drag_mode] = t0:32

                        // Coarse 2x2 step during interactive drag
                        t0 = 2
                        mem32[np + NativePreview.sdf_step] = t0:32
                        t0 = 0
                        mem32[np + NativePreview.refine_pending] = t0:32

                        t0 = 0x1F
                        mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                        dirty = 1
                    else
                        t0 = mem32[a1 + wl.LinuxInput.mouse_buttons]
                        t0 &= 7
                        if t0 == 0 then
                            t1 = mem32[np + NativePreview.drag_mode]
                            mem32[np + NativePreview.drag_mode] = t0:32
                            if t1 ~= 0 then
                                // Drag release: restore fine sdf_step=1 & schedule refinement pass!
                                t0 = 1
                                mem32[np + NativePreview.sdf_step] = t0:32
                                mem32[np + NativePreview.refine_pending] = t0:32
                                t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                                t0 |= 0x0F
                                mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                                dirty = 1
                            end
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

                    // Update focused_quad on hover (only mark dirty when crossing quadrant boundary)
                    t0 = mem32[np + NativePreview.drag_mode]
                    if t0 == 0 then
                        a0 = np
                        invoke _nwin_hover_quad
                        t1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                        if r0 ~= t1 then
                            mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad] = r0
                            t0 = 0x1F
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                            dirty = 1
                        end
                    else
                        if t0 == 1 then
                            // FREE ORBIT (synced across cam_sync_mask if drag_quad bit is set!)
                            a0 = mem64[stack + frame.dx]
                            invoke fm.i64_to_f64
                            a0 = r0
                            movi @a1, 0x3F80624DD2F1A9FC    // 0.008
                            invoke fm.f64_mul
                            mem64[stack + frame.dyaw] = r0

                            a0 = mem64[stack + frame.dy]
                            invoke fm.i64_to_f64
                            a0 = r0
                            movi @a1, 0x3F80624DD2F1A9FC    // 0.008
                            invoke fm.f64_mul
                            mem64[stack + frame.dpitch] = r0

                            a0 = np
                            a1 = mem32[np + NativePreview.drag_quad]
                            a2 = mem64[stack + frame.dyaw]
                            a3 = mem64[stack + frame.dpitch]
                            invoke _nwin_apply_orbit_sync
                            dirty = 1
                        else
                            // FREE PAN along this quadrant's camera right/up vectors (scaled inversely by zoom!)
                            a1 = mem32[np + NativePreview.drag_quad]
                            a1 &= 3
                            mem64[stack + frame.fq_tmp] = a1
                            a1 <<= 6                        // * 64 B (QuadCam.SIZE)
                            qc = np
                            qc += NativePreview.quad_cams
                            qc += a1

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

                            // Mark dragged quadrant dirty
                            t1 = mem64[stack + frame.fq_tmp]
                            t0 = 1
                            while t1 >u 0 do
                                t0 <<= 1
                                t1 -= 1
                            end
                            t1 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                            t1 |= t0
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t1
                            dirty = 1
                        end
                    end

                elseif t0 == wl.WIN_EV_SCROLL then
                    t1 = mem32[a0 + wl.InputEvent.code]
                    if t1 == 0 then
                        a3 = mem32[a0 + wl.InputEvent.val]
                        a3 <<= 32                           // sign bit in bit 63
                        mem64[stack + frame.dy] = a3

                        a1 = mem64[stack + frame.inp_p]
                        a0 = np
                        a2 = mem32[a1 + wl.LinuxInput.mouse_y]
                        a1 = mem32[a1 + wl.LinuxInput.mouse_x]
                        invoke _nwin_hover_quad
                        mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad] = r0

                        a1 = r0
                        a0 = np
                        a3 = mem64[stack + frame.dy]
                        if a3 <s 0 then
                            movi @a2, 0x3FF1EB851EB851EC    // * 1.12 (zoom in)
                        else
                            movi @a2, 0x3FEC7AE147AE147B    // * 0.89 (zoom out)
                        end
                        invoke _nwin_apply_zoom_sync
                        dirty = 1
                    end

                elseif t0 == wl.WIN_EV_KEY then
                    t1 = mem32[a0 + wl.InputEvent.val]
                    if t1 == 1 then
                        t0 = mem32[a0 + wl.InputEvent.code]
                        if t0 == wl.LINUX_KEY_SPACE then
                            // Pause / resume animation
                            t1 = mem32[np + NativePreview.anim_paused]
                            t1 ^= 1
                            mem32[np + NativePreview.anim_paused] = t1:32
                            dirty = 1
                        elseif t0 == NWIN_KEY_TAB then
                            // Cycle ws_kind = (ws_kind + 1) % WS_KIND_COUNT on focused_quad!
                            a1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            a1 &= 3
                            a2 = a1
                            a2 <<= 7
                            a2 += np
                            a2 += NativePreview.layout
                            t1 = mem8[a2 + pev.QuadSlot.ws_kind]
                            t1 += 1
                            if t1 >=u pev.WS_KIND_COUNT then
                                t1 = 0
                            end
                            mem8[a2 + pev.QuadSlot.ws_kind] = t1

                            t0 = 1
                            while a1 >u 0 do
                                t0 <<= 1
                                a1 -= 1
                            end
                            t0 |= 0x10                      // + HUD dirty
                            t1 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                            t1 |= t0
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t1
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_1 then
                            a0 = np
                            a0 += NativePreview.layout
                            a1 = pev.PRESET_CLASSIC_QUAD
                            invoke pev.preview_layout_apply_preset
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_2 then
                            a0 = np
                            a0 += NativePreview.layout
                            a1 = pev.PRESET_MODELING
                            invoke pev.preview_layout_apply_preset
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_3 then
                            a0 = np
                            a0 += NativePreview.layout
                            a1 = pev.PRESET_AGENT_DIFF
                            invoke pev.preview_layout_apply_preset
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_4 then
                            a0 = np
                            a0 += NativePreview.layout
                            a1 = pev.PRESET_LOOKDEV
                            invoke pev.preview_layout_apply_preset
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_5 then
                            a0 = np
                            a0 += NativePreview.layout
                            a1 = pev.PRESET_MULTI_REV
                            invoke pev.preview_layout_apply_preset
                            a0 = np
                            a0 += NativePreview.layout
                            a1 = mem64[np + NativePreview.st]
                            invoke pev.preview_layout_sync_live
                            dirty = 1
                        elseif t0 == NWIN_KEY_F then
                            // Toggle solo_quad (0xFF <-> focused_quad) & mark dirty_mask = 0x1F
                            t1 = mem8[np + NativePreview.layout + pev.PreviewLayout.solo_quad]
                            if t1 >=u 4 then
                                t1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                                t1 &= 3
                            else
                                t1 = 0xFF
                            end
                            mem8[np + NativePreview.layout + pev.PreviewLayout.solo_quad] = t1
                            t0 = 0x1F
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                            dirty = 1
                        elseif t0 == NWIN_KEY_H then
                            // Toggle HUD visibility (0/1) & mark full redraw so hiding HUD restores top 20px
                            t1 = mem8[np + NativePreview.layout + pev.PreviewLayout.hud_visible]
                            t1 ^= 1
                            mem8[np + NativePreview.layout + pev.PreviewLayout.hud_visible] = t1
                            t0 = 0x1F
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_C then
                            // Toggle cam_sync_mask bit for focused_quad
                            a1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            a1 &= 3
                            t0 = 1
                            while a1 >u 0 do
                                t0 <<= 1
                                a1 -= 1
                            end
                            t1 = mem8[np + NativePreview.layout + pev.PreviewLayout.cam_sync_mask]
                            t1 ^= t0
                            mem8[np + NativePreview.layout + pev.PreviewLayout.cam_sync_mask] = t1
                            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                            t0 |= 0x10
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_R then
                            // Reset ONLY focused_quad's camera to its default preset!
                            qc = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            qc &= 3
                            mem64[stack + frame.fq_tmp] = qc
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

                            a1 = mem64[stack + frame.fq_tmp]
                            t0 = 1
                            while a1 >u 0 do
                                t0 <<= 1
                                a1 -= 1
                            end
                            t1 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                            t1 |= t0
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t1
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_W then
                            a0 = np
                            a1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            movi @a2, 0x3FF1EB851EB851EC    // * 1.12
                            invoke _nwin_apply_zoom_sync
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_A then
                            a0 = np
                            a1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            movi @a2, 0xBFC3333333333333    // -0.15 rad
                            a3 = 0
                            invoke _nwin_apply_orbit_sync
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_D then
                            a0 = np
                            a1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            movi @a2, 0x3FC3333333333333    // +0.15 rad
                            a3 = 0
                            invoke _nwin_apply_orbit_sync
                            dirty = 1
                        elseif t0 == NWIN_KEY_LBRACKET then
                            // Scrub ONLY focused_quad backward (clamped >= 0)
                            a1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            a1 &= 3
                            mem64[stack + frame.fq_tmp] = a1
                            a0 = np
                            a0 += NativePreview.layout
                            invoke pev.preview_layout_resolve_rev
                            if r0 ~= 0 then
                                a5 = mem64[r0 + abi0.Revision.revision_id]
                                if a5 >u 0 then
                                    a5 -= 1
                                end
                                a2 = mem64[stack + frame.fq_tmp]
                                t0 = a2
                                t0 <<= 7
                                t0 += np
                                t0 += NativePreview.layout
                                a3 = mem8[t0 + pev.QuadSlot.ws_kind]
                                a4 = pev.QSRC_PINNED_REV
                                a0 = np
                                a0 += NativePreview.layout
                                a1 = mem64[np + NativePreview.st]
                                invoke pev.preview_layout_set_quad
                                t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                                t0 |= 0x10
                                mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                                dirty = 1
                            end
                        elseif t0 == wl.LINUX_KEY_LEFT then
                            // Scrub ONLY focused_quad backward (clamped >= 0)
                            a1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            a1 &= 3
                            mem64[stack + frame.fq_tmp] = a1
                            a0 = np
                            a0 += NativePreview.layout
                            invoke pev.preview_layout_resolve_rev
                            if r0 ~= 0 then
                                a5 = mem64[r0 + abi0.Revision.revision_id]
                                if a5 >u 0 then
                                    a5 -= 1
                                end
                                a2 = mem64[stack + frame.fq_tmp]
                                t0 = a2
                                t0 <<= 7
                                t0 += np
                                t0 += NativePreview.layout
                                a3 = mem8[t0 + pev.QuadSlot.ws_kind]
                                a4 = pev.QSRC_PINNED_REV
                                a0 = np
                                a0 += NativePreview.layout
                                a1 = mem64[np + NativePreview.st]
                                invoke pev.preview_layout_set_quad
                                t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                                t0 |= 0x10
                                mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                                dirty = 1
                            end
                        elseif t0 == NWIN_KEY_RBRACKET then
                            // Scrub ONLY focused_quad forward (clamped <= live_rev.revision_id)
                            a1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            a1 &= 3
                            mem64[stack + frame.fq_tmp] = a1
                            a0 = np
                            a0 += NativePreview.layout
                            invoke pev.preview_layout_resolve_rev
                            if r0 ~= 0 then
                                a5 = mem64[r0 + abi0.Revision.revision_id]
                                t1 = mem64[np + NativePreview.layout + pev.PreviewLayout.live_rev]
                                if t1 ~= 0 then
                                    t1 = mem64[t1 + abi0.Revision.revision_id]
                                    if a5 <u t1 then
                                        a5 += 1
                                    end
                                else
                                    a5 += 1
                                end
                                a2 = mem64[stack + frame.fq_tmp]
                                t0 = a2
                                t0 <<= 7
                                t0 += np
                                t0 += NativePreview.layout
                                a3 = mem8[t0 + pev.QuadSlot.ws_kind]
                                a4 = pev.QSRC_PINNED_REV
                                a0 = np
                                a0 += NativePreview.layout
                                a1 = mem64[np + NativePreview.st]
                                invoke pev.preview_layout_set_quad
                                t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                                t0 |= 0x10
                                mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                                dirty = 1
                            end
                        elseif t0 == wl.LINUX_KEY_RIGHT then
                            // Scrub ONLY focused_quad forward (clamped <= live_rev.revision_id)
                            a1 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            a1 &= 3
                            mem64[stack + frame.fq_tmp] = a1
                            a0 = np
                            a0 += NativePreview.layout
                            invoke pev.preview_layout_resolve_rev
                            if r0 ~= 0 then
                                a5 = mem64[r0 + abi0.Revision.revision_id]
                                t1 = mem64[np + NativePreview.layout + pev.PreviewLayout.live_rev]
                                if t1 ~= 0 then
                                    t1 = mem64[t1 + abi0.Revision.revision_id]
                                    if a5 <u t1 then
                                        a5 += 1
                                    end
                                else
                                    a5 += 1
                                end
                                a2 = mem64[stack + frame.fq_tmp]
                                t0 = a2
                                t0 <<= 7
                                t0 += np
                                t0 += NativePreview.layout
                                a3 = mem8[t0 + pev.QuadSlot.ws_kind]
                                a4 = pev.QSRC_PINNED_REV
                                a0 = np
                                a0 += NativePreview.layout
                                a1 = mem64[np + NativePreview.st]
                                invoke pev.preview_layout_set_quad
                                t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                                t0 |= 0x10
                                mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                                dirty = 1
                            end
                        elseif t0 == NWIN_KEY_L then
                            // Return focused_quad to QSRC_LIVE_HEAD
                            a2 = mem8[np + NativePreview.layout + pev.PreviewLayout.focused_quad]
                            a2 &= 3
                            t0 = a2
                            t0 <<= 7
                            t0 += np
                            t0 += NativePreview.layout
                            a3 = mem8[t0 + pev.QuadSlot.ws_kind]
                            a4 = pev.QSRC_LIVE_HEAD
                            a5 = 0
                            a0 = np
                            a0 += NativePreview.layout
                            a1 = mem64[np + NativePreview.st]
                            invoke pev.preview_layout_set_quad

                            a0 = np
                            a0 += NativePreview.lease
                            a1 = mem64[np + NativePreview.st]
                            invoke pev.viewer_lease_set_live

                            a0 = np
                            a0 += NativePreview.layout
                            a1 = mem64[np + NativePreview.st]
                            invoke pev.preview_layout_sync_live

                            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                            t0 |= 0x10
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_S then
                            // Cycle MagicaCSG SDF smooth-union preset
                            a0 = np
                            a0 += NativePreview.sdf_grid
                            invoke gsdf.sdf_grid_cycle_smooth
                            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                            t0 |= 0x0F
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                            dirty = 1
                        elseif t0 == NWIN_KEY_M then
                            // Legacy alias: cycle MagicaCSG SDF smooth-union preset
                            a0 = np
                            a0 += NativePreview.sdf_grid
                            invoke gsdf.sdf_grid_cycle_smooth
                            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                            t0 |= 0x0F
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                            dirty = 1
                        elseif t0 == NWIN_KEY_V then
                            // Toggle SDF enabled
                            t1 = mem32[np + NativePreview.sdf_enabled]
                            t1 ^= 1
                            mem32[np + NativePreview.sdf_enabled] = t1:32
                            t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                            t0 |= 0x0F
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_ESC then
                            // Cancel solo mode / active drag without closing the persistent live preview window
                            t1 = 0xFF
                            mem8[np + NativePreview.layout + pev.PreviewLayout.solo_quad] = t1
                            t1 = 0
                            mem32[np + NativePreview.drag_mode] = t1:32
                            t1 = 1
                            mem32[np + NativePreview.sdf_step] = t1:32
                            t0 = 0x1F
                            mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
                            dirty = 1
                        elseif t0 == wl.LINUX_KEY_Q then
                            // Close preview window
                            a1 = mem64[stack + frame.inp_p]
                            t1 = 1
                            mem32[a1 + wl.LinuxInput.quit_req] = t1:32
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
                invoke atom.load_acquire_u32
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

                // Phase 2 (8-core parallel): Render assigned quadrant / SDF scanline band!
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

// ---- Native Window Background Thread Entry (Adaptive 60/30 Hz Paced Live Loop!) ----
align 4
native_thread_main:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ev_arr: u8[128], dirty: u64, n_ev: u64, i: u64, win_open: u64, t_frame0: u64), align 16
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
            // Configure persistent live preview window (app_id="regigigas", never auto-close on ESC)
            a0 = lw
            addr @a1, s_app_id
            invoke lwin.set_app_id

            a0 = lw
            a1 = wl.WIN_CFG_NO_ESC_QUIT
            invoke lwin.set_config

            a0 = lw
            a1 = inp
            a2 = mem64[np + NativePreview.envp]
            movi @a3, NWIN_W
            movi @a4, NWIN_H
            addr @a5, s_win_title
            invoke lwin.open
            if r0 == 0 then
                t0 = 1
                mem64[stack + frame.win_open] = t0

                a0 = lw
                invoke lwin.fd
                if r0 >=s 0 then
                    a2 = r0
                    a0 = epfd
                    a1 = sys.EPOLL_CTL_ADD
                    a3 = sys.EPOLLIN
                    a4 = NWIN_TAG_WIN
                    invoke epl.ctl
                end

                a0 = np
                a0 += NativePreview.lease
                invoke pev.viewer_lease_init
                a0 = np
                a0 += NativePreview.lease
                a1 = mem64[np + NativePreview.st]
                invoke pev.viewer_lease_sync_live

                // Sync PreviewLayout live_rev + prev_rev on startup
                a0 = np
                a0 += NativePreview.layout
                a1 = mem64[np + NativePreview.st]
                invoke pev.preview_layout_sync_live

                invoke epl.clock_monotonic_ns
                mem64[stack + frame.t_frame0] = r0
                a0 = np
                invoke _nwin_render_and_present
                invoke epl.clock_monotonic_ns
                a0 = r0
                a1 = mem64[stack + frame.t_frame0]
                a0 -= a1
                movi @a1, 1000000
                invoke mops.div_u64_checked
                mem64[np + NativePreview.last_frame_ms] = r0

                // 2. Adaptive 60/30 Hz paced event + live animation loop (zero 100% CPU spin!)
                repeat
                    a0 = mem64[np + NativePreview.bus]
                    a0 += pev.PreviewBus.stop_flag
                    invoke atom.load_acquire_u32
                    if r0 ~= 0 then
                        break
                    end

                    t0 = mem32[inp + wl.LinuxInput.quit_req]
                    if t0 ~= 0 then
                        break
                    end

                    // Adaptive target_ms: 33 ms (~30 Hz) when MCP op_in_flight != 0, else 16 ms (~60 Hz)
                    t0 = mem32[np + NativePreview.lease + pev.ViewerLease.op_in_flight]
                    if t0 ~= 0 then
                        a3 = 33
                    else
                        a3 = 16
                    end

                    // Compute wait_ms = max(1, target_ms - last_frame_ms) during active animation or refinement
                    t0 = 0
                    t1 = mem32[np + NativePreview.has_anim]
                    if t1 ~= 0 then
                        t1 = mem32[np + NativePreview.anim_paused]
                        if t1 == 0 then
                            t0 = 1
                        end
                    end
                    t1 = mem32[np + NativePreview.refine_pending]
                    if t1 ~= 0 then
                        t0 = 1
                    end
                    if t0 ~= 0 then
                        t1 = mem64[np + NativePreview.last_frame_ms]
                        if t1 >=u a3 then
                            a3 = 1
                        else
                            a3 -= t1
                            if a3 <u 1 then
                                a3 = 1
                            end
                        end
                    end

                    a0 = epfd
                    addr_stack @a1, frame.ev_arr
                    a2 = 8
                    invoke epl.wait
                    mem64[stack + frame.n_ev] = r0

                    t0 = 0
                    t1 = mem32[np + NativePreview.has_anim]
                    if t1 ~= 0 then
                        t1 = mem32[np + NativePreview.anim_paused]
                        if t1 == 0 then
                            t0 = 1
                        end
                    end
                    t1 = mem32[np + NativePreview.refine_pending]
                    if t1 ~= 0 then
                        t0 = 1
                    end
                    mem64[stack + frame.dirty] = t0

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
                                // Mirror op_in_flight & op_label into PreviewLayout and sync live_rev + prev_rev!
                                t0 = mem32[np + NativePreview.lease + pev.ViewerLease.op_in_flight]
                                mem32[np + NativePreview.layout + pev.PreviewLayout.op_in_flight] = t0:32
                                a0 = np
                                a0 += NativePreview.layout + pev.PreviewLayout.op_label
                                a1 = np
                                a1 += NativePreview.lease + pev.ViewerLease.op_label
                                a2 = 24
                                invoke mem.copy

                                a0 = np
                                a0 += NativePreview.layout
                                a1 = mem64[np + NativePreview.st]
                                invoke pev.preview_layout_sync_live

                                t0 = mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask]
                                t0 |= 0x10
                                mem8[np + NativePreview.layout + pev.PreviewLayout.dirty_mask] = t0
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
                    invoke lwin.pump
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
                        invoke epl.clock_monotonic_ns
                        mem64[stack + frame.t_frame0] = r0

                        a0 = np
                        invoke _nwin_render_and_present

                        invoke epl.clock_monotonic_ns
                        a0 = r0
                        a1 = mem64[stack + frame.t_frame0]
                        a0 -= a1
                        movi @a1, 1000000
                        invoke mops.div_u64_checked
                        mem64[np + NativePreview.last_frame_ms] = r0

                        // Clear refine_pending once fine refinement frame completes with drag_mode == 0
                        t0 = mem32[np + NativePreview.drag_mode]
                        if t0 == 0 then
                            t1 = mem32[np + NativePreview.refine_pending]
                            if t1 ~= 0 then
                                t0 = 0
                                mem32[np + NativePreview.refine_pending] = t0:32
                            end
                        end
                    end
                until np == 0
            end

            a0 = np
            a0 += NativePreview.layout
            a1 = mem64[np + NativePreview.st]
            invoke pev.preview_layout_release_all

            a0 = np
            a0 += NativePreview.lease
            a1 = mem64[np + NativePreview.st]
            invoke pev.viewer_lease_release_all

            t0 = mem64[stack + frame.win_open]
            if t0 ~= 0 then
                a0 = lw
                invoke lwin.close
            end
        end
        ret
    end

// ---- Public Lifecycle API ----

align 4
native_preview_set_init_preset:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        if a1 >=u pev.PRESET_COUNT then
            a1 = pev.PRESET_CLASSIC_QUAD
        end
        mem32[a0 + NativePreview.init_preset] = a1:32
        ret
    end

align 4
native_preview_start:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(env_v: u64, spawned: u64, err_c: i64, save_pre: u64), align 16
            let np @ abi.s0, st @ abi.s1, bus @ abi.s2, wbase @ abi.s3
            np = a0
            st = a1
            bus = a2
            mem64[stack + frame.env_v] = a3
            t0 = mem32[np + NativePreview.init_preset]
            mem64[stack + frame.save_pre] = t0
            t0 = 0
            mem64[stack + frame.spawned] = t0

            a0 = np
            movi @a1, NativePreview.SIZE
            invoke mem.zero

            t0 = mem64[stack + frame.save_pre]
            if t0 >=u pev.PRESET_COUNT then
                t0 = pev.PRESET_CLASSIC_QUAD
            end
            mem32[np + NativePreview.init_preset] = t0:32

            mem64[np + NativePreview.st] = st
            mem64[np + NativePreview.bus] = bus
            t0 = mem64[stack + frame.env_v]
            mem64[np + NativePreview.envp] = t0
            t0 = -1
            mem32[np + NativePreview.epfd] = t0:32
            t0 = 1
            mem32[np + NativePreview.sdf_step] = t0:32

            a0 = np
            a0 += NativePreview.quad_cams
            invoke studio.studio_quad_cams_init

            // Initialize declarative 4-quadrant PreviewLayout (HUD visible by default, toggleable with 'H')
            a0 = np
            a0 += NativePreview.layout
            invoke pev.preview_layout_init
            a1 = mem32[np + NativePreview.init_preset]
            if a1 ~= 0 then
                a0 = np
                a0 += NativePreview.layout
                invoke pev.preview_layout_apply_preset
            end
            t0 = 1
            mem8[np + NativePreview.layout + pev.PreviewLayout.hud_visible] = t0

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
                        invoke epl.create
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
                            invoke epl.ctl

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

                            a4 = 1                          // worker_id = 1..7
                            while a4 <u 8 do
                                a1 = a4
                                a1 <<= 4                    // * 16 B per {np, wid} arg pair
                                a1 += np
                                a1 += NativePreview.w_args
                                mem64[a1 + 0] = np
                                mem64[a1 + 8] = a4

                                a2 = a4
                                a2 <<= 16                   // + a4 * 65536 (top of worker a4's 64KiB stack!)
                                movi @a3, NWIN_OFF_STACK_TOP
                                a2 += a3
                                a2 += wbase

                                a3 = a4
                                a3 <<= 2
                                a3 += np
                                a3 += NativePreview.w_ctids

                                addr @a0, _nwin_worker_main
                                mem64[stack + frame.env_v] = a4
                                invoke thr.spawn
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
                                invoke thr.spawn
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
                            t0 = mem64[stack + frame.err_c]
                            if t0 ~= 0 then
                                a4 = mem64[stack + frame.spawned]
                                if a4 >u 0 then
                                    a0 = np
                                    a0 += NativePreview.pool_stop
                                    a1 = 1
                                    invoke atom.store_release_u32

                                    repeat
                                        a0 = np
                                        a0 += NativePreview.bar_start + thr.Barrier.arrived
                                        invoke atom.load_acquire_u32
                                        a4 = mem64[stack + frame.spawned]
                                    until r0:32 == a4:32

                                    a0 = np
                                    a0 += NativePreview.bar_start + thr.Barrier.epoch
                                    a1 = 1
                                    invoke atom.store_release_u32

                                    a0 = np
                                    a0 += NativePreview.bar_start + thr.Barrier.epoch
                                    movi @a1, 0x7fffffff
                                    invoke sync.futex_wake

                                    a1 = 1
                                    a4 = mem64[stack + frame.spawned]
                                    while a1 <=u a4 do
                                        a0 = a1
                                        a0 <<= 2
                                        a0 += np
                                        a0 += NativePreview.w_ctids
                                        mem64[stack + frame.env_v] = a1
                                        invoke thr.join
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
native_preview_wait_close:
    do
        let a0 @ abi.arg0, t0 @ abi.t0

        frame save abi.lr, abi.s0, align 16
            let np @ abi.s0
            np = a0
            t0 = mem32[np + NativePreview.started]
            if t0 ~= 0 then
                a0 = np
                a0 += NativePreview.ctid
                invoke thr.join
                t0 = 0
                mem32[np + NativePreview.started] = t0:32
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
                invoke thr.join

                t0 = 0
                mem32[np + NativePreview.started] = t0:32
            end

            // Cleanly wake & join all 7 persistent render worker threads!
            t0 = mem32[np + NativePreview.pool_up]
            if t0 ~= 0 then
                a0 = np
                a0 += NativePreview.pool_stop
                a1 = 1
                invoke atom.store_release_u32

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
                    invoke thr.join
                    a1 = mem64[np + NativePreview._pad2]
                    a1 += 1
                end

                t0 = 0
                mem32[np + NativePreview.pool_up] = t0:32
            end

            // Idempotent release of PreviewLayout pins (zero leaks even if thread never opened window)
            a1 = mem64[np + NativePreview.st]
            if a1 ~= 0 then
                a0 = np
                a0 += NativePreview.layout
                invoke pev.preview_layout_release_all
            end

            // Unmap viewer-owned shadow animation scratch buffer if allocated
            a0 = mem64[np + NativePreview.shadow_base]
            if a0 ~= 0 then
                a1 = mem64[np + NativePreview.shadow_cap]
                invoke linux.munmap
                t0 = 0
                mem64[np + NativePreview.shadow_base] = t0
                mem64[np + NativePreview.shadow_cap] = t0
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
