// src/l7_runtime/preview/events.asm — Layer 7: Lock-Free Out-of-Band PreviewEvent Bus & Bounded Viewer Leases
// Dependencies: src/l0_abi/core.asm, src/l2_core/store.asm, std/abi/linux.asm, std/mem.asm,
//               std/atomic.asm, std/ds/spsc.asm, std/os/{linux,linux_proc,epoll_linux}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Zero-Leak Lifetime Invariant (docs/spec/05 §3.1):
//   - PreviewEvent carries revision_id BY VALUE only (never owns a Revision refcount!).
//   - Dropped ring events, coalesced eventfd2 wakes, stalled clients, or disconnects can NEVER leak a Revision.
//   - Each ViewerLease holds AT MOST 2 pinned Revision* pointers (live_rev + scrub_rev), released idempotently
//     on disconnect, timeout, resync, or shutdown.
//   - Up to 2 independent SPSC preview channels (slot 0 = native desktop window, slot 1 = HTTP/WS browser).

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/store.asm" as store
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/atomic.asm" as atom
import "std/ds/spsc.asm" as spsc
import "std/os/linux.asm" as linux
import "std/os/linux_proc.asm" as lproc
import "std/os/epoll_linux.asm" as epl

if_arch x86
    bits 64
end

// ---- Preview Bus Constants ----
PREVIEW_RING_CAP    = 1024              // 1024 * 64 B = 64 KiB per active channel
PREVIEW_RING_BYTES  = 65536
PREVIEW_MAX_CHANS   = 2                 // 0 = native window, 1 = HTTP/WS browser
PREVIEW_CHAN_WIN    = 0
PREVIEW_CHAN_HTTP   = 1

// ---- Single SPSC Preview Channel (256 bytes = SpscRing 192 B + metadata 64 B) ----
struct PreviewChan, layout=c
    ring:        u8[192]                // +0   spsc.SpscRing (elem_size=64, cap=1024)
    ring_buf:    u64                    // +192 64 KiB mmap base
    efd:         i32                    // +200 eventfd2 fd (-1 if disabled)
    active:      u32                    // +204 1 = enabled, 0 = disabled
    dropped_seq: u32                    // +208 atomic highest seq_no dropped on full ring
    drop_count:  u32                    // +212 atomic total dropped events
    _reserved:   u8[40]                 // +216..255
end
assert PreviewChan.SIZE == 256
assert PreviewChan.ring_buf == 192
assert PreviewChan.efd == 200
assert PreviewChan.active == 204
assert PreviewChan.dropped_seq == 208

// ---- Preview Event Bus (576 bytes: 2 SPSC channels + shared sequence & stop flag) ----
struct PreviewBus, layout=c
    chans:       u8[512]                // +0   PreviewChan[2] (0=win, 1=http)
    seq_no:      u32                    // +512 monotonic sequence counter (1, 2, 3...)
    stop_flag:   u32                    // +516 atomic 1 = shutdown requested
    active_op:   u8[24]                 // +520 inline label of current op (best-effort HUD)
    _reserved:   u8[32]                 // +544..575
end
assert PreviewBus.SIZE == 576
assert PreviewBus.seq_no == 512
assert PreviewBus.stop_flag == 516

// ---- Bounded Zero-Leak Viewer Lease (64 bytes, AT MOST 2 pinned Revisions!) ----
struct ViewerLease, layout=c
    live_rev:     u64                   // +0   *Revision (owned refcount pin or 0)
    scrub_rev:    u64                   // +8   *Revision (owned refcount pin or 0)
    last_seq:     u32                   // +16  last processed PreviewEvent.seq_no
    scrub_active: u32                   // +20  1 = viewing scrub_rev, 0 = viewing live_rev
    view_mode:    u32                   // +24  0=Iso, 1=Front, 2=Right, 3=Top, 4=Quad
    gap_resyncs:  u32                   // +28  counter of overflow/gap resyncs performed
    op_label:     u8[24]                // +32..55 last active op label for HUD
    op_in_flight: u32                   // +56  1 = agent op running
    _pad0:        u32                   // +60
end
assert ViewerLease.SIZE == 64

// ---- Contracts ----

contract preview_bus_init
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract preview_bus_enable_chan
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract preview_bus_signal_stop
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract preview_bus_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract preview_bus_emit
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 320
    stack_net 0
end

contract preview_chan_drain_efd
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract preview_chan_pop
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract viewer_lease_init
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract viewer_lease_sync_live
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract viewer_lease_scrub
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract viewer_lease_set_live
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 448
    stack_net 0
end

contract viewer_lease_release_all
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract viewer_lease_active_rev
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.t0, flags
    stack_max 0
    stack_net 0
end

contract viewer_lease_consume_chan
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

region text

// ---- PreviewBus Lifecycle ----

// preview_bus_init(arg0=*PreviewBus)
align 4
preview_bus_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, t0 @ abi.t0
        frame save abi.lr, abi.s0, align 16
            let bus @ abi.s0
            bus = a0
            a1 = PreviewBus.SIZE
            invoke mem.zero
            t0 = -1
            mem32[bus + PreviewChan.efd] = t0:32
            mem32[bus + PreviewChan.SIZE + PreviewChan.efd] = t0:32
        end
        ret
    end

// preview_bus_enable_chan(arg0=*PreviewBus, arg1=chan_idx 0|1) -> ret0=REGI_OK / error
align 4
preview_bus_enable_chan:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, align 16
            let chn @ abi.s0, buf @ abi.s1
            if a1 >=u PREVIEW_MAX_CHANS then
                r0 = abi0.REGI_ERR_INVAL
            else
                // chn = bus + chan_idx * 256
                chn = a1
                chn <<= 8
                chn += a0

                t0 = mem32[chn + PreviewChan.active]
                if t0 ~= 0 then
                    r0 = abi0.REGI_OK
                else
                    // Allocate 64 KiB SPSC ring buffer (1024 * 64 B)
                    movi @a0, PREVIEW_RING_BYTES
                    a1 = sys.PROT_READ | sys.PROT_WRITE
                    invoke linux.mmap_anon
                    if r0 <s 0 then
                        r0 = abi0.REGI_ERR_OOM
                    else
                        buf = r0
                        mem64[chn + PreviewChan.ring_buf] = buf

                        a0 = chn
                        a1 = buf
                        movi @a2, PREVIEW_RING_CAP
                        a3 = abi0.PreviewEvent.SIZE
                        invoke spsc.spsc_init
                        if r0 == 0 then
                            r0 = abi0.REGI_ERR_INVAL
                        else
                            // Create non-blocking eventfd2 for epoll wakeups
                            a0 = 0
                            movi @a1, sys.EFD_NONBLOCK | sys.EFD_CLOEXEC
                            invoke lproc.eventfd2
                            if r0 <s 0 then
                                a0 = buf
                                movi @a1, PREVIEW_RING_BYTES
                                invoke linux.munmap
                                r0 = abi0.REGI_ERR_IO
                            else
                                mem32[chn + PreviewChan.efd] = r0:32
                                t0 = 1
                                a0 = chn
                                a0 += PreviewChan.active
                                a1 = t0
                                invoke atom.atomic_store_rel_u32
                                r0 = abi0.REGI_OK
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// preview_bus_signal_stop(arg0=*PreviewBus)
// Sets atomic stop_flag=1 and wakes all active channel eventfd2 descriptors.
align 4
preview_bus_signal_stop:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, locals(one_u64: u64), align 16
            let bus @ abi.s0, i @ abi.s1
            bus = a0

            a0 = bus
            a0 += PreviewBus.stop_flag
            a1 = 1
            invoke atom.atomic_store_rel_u32

            t0 = 1
            mem64[stack + frame.one_u64] = t0
            i = 0
            while i <u PREVIEW_MAX_CHANS do
                a0 = i
                a0 <<= 8
                a0 += bus
                t0 = mem32[a0 + PreviewChan.active]
                if t0 ~= 0 then
                    a0 = mem32[a0 + PreviewChan.efd]
                    if a0 >=s 0 then
                        addr_stack @a1, frame.one_u64
                        a2 = 8
                        invoke linux.write
                    end
                end
                i += 1
            end
        end
        ret
    end

// preview_bus_destroy(arg0=*PreviewBus)
align 4
preview_bus_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, align 16
            let bus @ abi.s0, i @ abi.s1
            bus = a0
            i = 0
            while i <u PREVIEW_MAX_CHANS do
                a0 = i
                a0 <<= 8
                a0 += bus
                t0 = mem32[a0 + PreviewChan.active]
                if t0 ~= 0 then
                    t0 = 0
                    mem32[a0 + PreviewChan.active] = t0:32
                    a1 = mem32[a0 + PreviewChan.efd]
                    if a1 >=s 0 then
                        a0 = a1
                        invoke linux.close
                    end
                    a0 = i
                    a0 <<= 8
                    a0 += bus
                    a0 = mem64[a0 + PreviewChan.ring_buf]
                    if a0 ~= 0 then
                        movi @a1, PREVIEW_RING_BYTES
                        invoke linux.munmap
                    end
                end
                i += 1
            end
        end
        ret
    end

// ---- Lock-Free Event Emission (Zero Blocking, Zero MCP Tokens, Zero Refcounts) ----

// preview_bus_emit(arg0=*PreviewBus, arg1=kind, arg2=rev_id, arg3=label_ptr, arg4=label_len) -> ret0=seq_no
align 4
preview_bus_emit:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ev: u8[64], one_u64: u64, seq_v: u64, lptr: u64, llen: u64), align 16
            let bus @ abi.s0, kind @ abi.s1, rid @ abi.s2, i @ abi.s3
            bus = a0
            kind = a1
            rid = a2
            mem64[stack + frame.lptr] = a3
            mem64[stack + frame.llen] = a4

            // Advance monotonic seq_no (1, 2, 3...)
            a0 = bus
            a0 += PreviewBus.seq_no
            a1 = 1
            invoke atom.atomic_fetch_add_u32
            r0 += 1
            mem64[stack + frame.seq_v] = r0

            // Build 64-byte PreviewEvent on stack
            addr_stack @a0, frame.ev
            a1 = abi0.PreviewEvent.SIZE
            invoke mem.zero

            invoke epl.clock_monotonic_ns
            addr_stack @t0, frame.ev
            mem16[t0 + abi0.PreviewEvent.kind] = kind
            t1 = mem64[stack + frame.seq_v]
            mem32[t0 + abi0.PreviewEvent.seq_no] = t1:32
            mem64[t0 + abi0.PreviewEvent.revision_id] = rid
            mem64[t0 + abi0.PreviewEvent.timestamp_ns] = r0

            a1 = mem64[stack + frame.lptr]
            a2 = mem64[stack + frame.llen]
            if a1 ~= 0 then
                if a2 >u 0 then
                    if a2 >u 23 then
                        a2 = 23
                    end
                    addr_stack @a0, frame.ev
                    a0 += abi0.PreviewEvent.label
                    invoke mem.copy
                end
            end

            t0 = 1
            mem64[stack + frame.one_u64] = t0

            // Fan-out to each active SPSC channel (non-blocking; drop + bump dropped_seq if full!)
            i = 0
            while i <u PREVIEW_MAX_CHANS do
                a0 = i
                a0 <<= 8
                a0 += bus
                a0 += PreviewChan.active
                invoke atom.atomic_load_acq_u32
                if r0 ~= 0 then
                    a0 = i
                    a0 <<= 8
                    a0 += bus
                    addr_stack @a1, frame.ev
                    invoke spsc.spsc_push
                    if r0 == 0 then
                        // Ring full: record dropped_seq watermark & increment drop_count!
                        a0 = i
                        a0 <<= 8
                        a0 += bus
                        a0 += PreviewChan.dropped_seq
                        a1 = mem64[stack + frame.seq_v]
                        invoke atom.atomic_store_rel_u32

                        a0 = i
                        a0 <<= 8
                        a0 += bus
                        a0 += PreviewChan.drop_count
                        a1 = 1
                        invoke atom.atomic_fetch_add_u32
                    end

                    // Always signal eventfd2 (even on drop!) so viewer wakes and resyncs!
                    a0 = i
                    a0 <<= 8
                    a0 += bus
                    a0 = mem32[a0 + PreviewChan.efd]
                    if a0 >=s 0 then
                        addr_stack @a1, frame.one_u64
                        a2 = 8
                        invoke linux.write
                    end
                end
                i += 1
            end

            r0 = mem64[stack + frame.seq_v]
        end
        ret
    end

// preview_chan_drain_efd(arg0=*PreviewChan)
align 4
preview_chan_drain_efd:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        frame save abi.lr, locals(cnt_u64: u64), align 16
            a0 = mem32[a0 + PreviewChan.efd]
            if a0 >=s 0 then
                addr_stack @a1, frame.cnt_u64
                a2 = 8
                invoke linux.read
            end
        end
        ret
    end

// preview_chan_pop(arg0=*PreviewChan, arg1=*PreviewEvent out) -> ret0=1 popped / 0 empty
align 4
preview_chan_pop:
    do
        frame save abi.lr, align 16
            invoke spsc.spsc_pop
        end
        ret
    end

// ---- Bounded Zero-Leak ViewerLease Operations (At Most 2 Pinned Revisions!) ----

// viewer_lease_init(arg0=*ViewerLease)
align 4
viewer_lease_init:
    do
        let a1 @ abi.arg1
        frame save abi.lr, align 16
            a1 = ViewerLease.SIZE
            invoke mem.zero
        end
        ret
    end

// viewer_lease_sync_live(arg0=*ViewerLease, arg1=*Store) -> ret0=*Revision (new live_rev)
// Acquires current head Revision atomically and releases any previous live_rev (zero leaks!).
align 4
viewer_lease_sync_live:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let ls @ abi.s0, st @ abi.s1, nrev @ abi.s2
            ls = a0
            st = a1

            a0 = st
            invoke store.store_head_acquire
            nrev = r0

            a1 = mem64[ls + ViewerLease.live_rev]
            mem64[ls + ViewerLease.live_rev] = nrev
            if a1 ~= 0 then
                a0 = st
                invoke store.store_rev_release
            end

            r0 = nrev
        end
        ret
    end

// viewer_lease_scrub(arg0=*ViewerLease, arg1=*Store, arg2=target_rev_id) -> ret0=1 ok / 0 not_found
// Pins target historical revision in scrub_rev (releasing any previous scrub_rev; total pins <= 2!).
align 4
viewer_lease_scrub:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let ls @ abi.s0, st @ abi.s1, trev @ abi.s2
            ls = a0
            st = a1

            a0 = st
            a1 = a2
            invoke store.store_rev_acquire_by_id
            if r0 == 0 then
                r0 = 0
            else
                trev = r0
                a1 = mem64[ls + ViewerLease.scrub_rev]
                mem64[ls + ViewerLease.scrub_rev] = trev
                if a1 ~= 0 then
                    a0 = st
                    invoke store.store_rev_release
                end
                t0 = 1
                mem32[ls + ViewerLease.scrub_active] = t0:32
                r0 = 1
            end
        end
        ret
    end

// viewer_lease_set_live(arg0=*ViewerLease, arg1=*Store)
// Exits scrub mode, releases scrub_rev immediately, and resyncs live_rev to head!
align 4
viewer_lease_set_live:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, align 16
            let ls @ abi.s0, st @ abi.s1
            ls = a0
            st = a1

            t0 = 0
            mem32[ls + ViewerLease.scrub_active] = t0:32
            a1 = mem64[ls + ViewerLease.scrub_rev]
            mem64[ls + ViewerLease.scrub_rev] = t0
            if a1 ~= 0 then
                a0 = st
                invoke store.store_rev_release
            end

            a0 = ls
            a1 = st
            invoke viewer_lease_sync_live
        end
        ret
    end

// viewer_lease_release_all(arg0=*ViewerLease, arg1=*Store)
// Idempotently releases both live_rev and scrub_rev on disconnect, timeout, or shutdown!
align 4
viewer_lease_release_all:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, align 16
            let ls @ abi.s0, st @ abi.s1
            ls = a0
            st = a1

            t0 = 0
            mem32[ls + ViewerLease.scrub_active] = t0:32

            a1 = mem64[ls + ViewerLease.scrub_rev]
            mem64[ls + ViewerLease.scrub_rev] = t0
            if a1 ~= 0 then
                a0 = st
                invoke store.store_rev_release
            end

            t0 = 0
            a1 = mem64[ls + ViewerLease.live_rev]
            mem64[ls + ViewerLease.live_rev] = t0
            if a1 ~= 0 then
                a0 = st
                invoke store.store_rev_release
            end
        end
        ret
    end

// viewer_lease_active_rev(arg0=*ViewerLease) -> ret0=*Revision (scrub_rev if scrubbing, else live_rev)
align 4
viewer_lease_active_rev:
    do
        let ls @ abi.arg0, res @ abi.ret0, t0 @ abi.t0
        t0 = mem32[ls + ViewerLease.scrub_active]
        if t0 ~= 0 then
            res = mem64[ls + ViewerLease.scrub_rev]
        else
            res = mem64[ls + ViewerLease.live_rev]
        end
        ret
    end

// viewer_lease_consume_chan(arg0=*ViewerLease, arg1=*PreviewChan, arg2=*Store) -> ret0=1 dirty/needs_redraw, 0 idle
// Drains all pending PreviewEvents from chan, detects any seq_no gap or overflow dropped_seq watermark,
// and syncs live_rev cleanly (never losing a final dropped commit!).
align 4
viewer_lease_consume_chan:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ev: u8[64], need_sync: u64), align 16
            let ls @ abi.s0, chn @ abi.s1, st @ abi.s2, dirty @ abi.s3
            ls = a0
            chn = a1
            st = a2
            dirty = 0
            t0 = 0
            mem64[stack + frame.need_sync] = t0

            // Drain eventfd2 counter
            a0 = chn
            invoke preview_chan_drain_efd

            // Pop all queued PreviewEvents
            repeat
                a0 = chn
                addr_stack @a1, frame.ev
                invoke preview_chan_pop
                if r0 == 0 then
                    break
                end

                // Gap check: expected = last_seq + 1
                addr_stack @a0, frame.ev
                t0 = mem32[a0 + abi0.PreviewEvent.seq_no]
                t1 = mem32[ls + ViewerLease.last_seq]
                t1 += 1
                if t0 ~= t1 then
                    // Sequence gap detected -> bump gap_resyncs & force head resync
                    a1 = mem32[ls + ViewerLease.gap_resyncs]
                    a1 += 1
                    mem32[ls + ViewerLease.gap_resyncs] = a1:32
                    a1 = 1
                    mem64[stack + frame.need_sync] = a1
                end
                mem32[ls + ViewerLease.last_seq] = t0:32

                // Update HUD op state & revision dirty flag
                t1 = mem16[a0 + abi0.PreviewEvent.kind]
                if t1 == abi0.EV_REVISION_COMMITTED then
                    t0 = 1
                    mem64[stack + frame.need_sync] = t0
                    dirty = 1
                elseif t1 == abi0.EV_AGENT_OP_BEGIN then
                    t0 = 1
                    mem32[ls + ViewerLease.op_in_flight] = t0:32
                    a0 = ls
                    a0 += ViewerLease.op_label
                    addr_stack @a1, frame.ev
                    a1 += abi0.PreviewEvent.label
                    a2 = 24
                    invoke mem.copy
                    dirty = 1
                elseif t1 == abi0.EV_AGENT_OP_END then
                    t0 = 0
                    mem32[ls + ViewerLease.op_in_flight] = t0:32
                    dirty = 1
                end
            until chn == 0

            // Check atomic dropped_seq watermark (handles the case where the FINAL event was dropped!)
            a0 = chn
            a0 += PreviewChan.dropped_seq
            invoke atom.atomic_load_acq_u32
            t1 = mem32[ls + ViewerLease.last_seq]
            if r0 >u t1 then
                mem32[ls + ViewerLease.last_seq] = r0:32
                a1 = mem32[ls + ViewerLease.gap_resyncs]
                a1 += 1
                mem32[ls + ViewerLease.gap_resyncs] = a1:32
                t0 = 1
                mem64[stack + frame.need_sync] = t0
                dirty = 1
            end

            t0 = mem64[stack + frame.need_sync]
            if t0 ~= 0 then
                a0 = ls
                a1 = st
                invoke viewer_lease_sync_live
                dirty = 1
            end

            r0 = dirty
        end
        ret
    end

end
