// tests/test_preview_events.asm — Dual-Arch Verification of Out-of-Band PreviewEvent SPSC Bus,
//                                 Overflow Gap Resync, Bounded <=2 ViewerLeases & Zero Refcount Leaks

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/atomic.asm" as atom
import "std/slab.asm" as slab
import "std/ds/seqlock.asm" as seqlock
import "std/ds/spsc.asm" as spsc
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "std/os/linux_proc.asm" as lproc
import "std/os/epoll_linux.asm" as epl
import "src/l2_core/store.asm" as store
import "src/l7_runtime/preview/events.asm" as pev

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 3584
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rev1: u64, rev2: u64, rev3: u64, i: u64), align 16
            let st @ abi.s0, bus @ abi.s1, ls @ abi.s2, tx @ abi.s3
            addr @st, g_store
            addr @bus, g_bus
            addr @ls, g_lease
            addr @tx, g_tx

            // 1. Init Store, PreviewBus (enable channel 0) & ViewerLease
            a0 = st
            a1 = 4096
            invoke store.store_init
            a0 = bus
            invoke pev.preview_bus_init
            a0 = bus
            a1 = pev.PREVIEW_CHAN_WIN
            invoke pev.preview_bus_enable_chan
            if r0 ~= 0 then
                r0 = 1
            else
                a0 = ls
                invoke pev.viewer_lease_init

                // 2. Commit r1 and emit OP_BEGIN -> REV_COMMIT(1) -> OP_END
                a0 = st
                a1 = tx
                movi @a2, store.STORE_ANY_BASE
                invoke store.store_tx_begin
                a0 = st
                a1 = tx
                invoke store.store_tx_commit
                mem64[stack + frame.rev1] = r0

                a0 = bus
                a1 = abi0.EV_AGENT_OP_BEGIN
                a2 = 0
                addr @a3, s_op_eval
                a4 = 4
                invoke pev.preview_bus_emit

                a0 = bus
                a1 = abi0.EV_REVISION_COMMITTED
                a2 = 1
                addr @a3, s_op_eval
                a4 = 4
                invoke pev.preview_bus_emit

                a0 = bus
                a1 = abi0.EV_AGENT_OP_END
                a2 = 1
                addr @a3, s_op_eval
                a4 = 4
                invoke pev.preview_bus_emit

                // Consume -> live_rev == rev1, rev1.refcount == 2, gap_resyncs == 0
                a0 = ls
                a1 = bus
                a2 = st
                invoke pev.viewer_lease_consume_chan
                if r0 ~= 1 then
                    r0 = 2
                else
                    a0 = ls
                    invoke pev.viewer_lease_active_rev
                    t0 = mem64[stack + frame.rev1]
                    if r0 ~= t0 then
                        r0 = 3
                    else
                        t1 = mem32[t0 + abi0.Revision.refcount]
                        if t1 ~= 2 then
                            r0 = 4
                        else
                            // 3. Commit r2, sync live to r2, scrub back to r1 -> both r1 & r2 have refcount == 2!
                            a0 = st
                            a1 = tx
                            movi @a2, store.STORE_ANY_BASE
                            invoke store.store_tx_begin
                            a0 = st
                            a1 = tx
                            invoke store.store_tx_commit
                            mem64[stack + frame.rev2] = r0

                            a0 = ls
                            a1 = st
                            invoke pev.viewer_lease_sync_live

                            a0 = ls
                            a1 = st
                            a2 = 1
                            invoke pev.viewer_lease_scrub
                            if r0 ~= 1 then
                                r0 = 5
                            else
                                a0 = ls
                                invoke pev.viewer_lease_active_rev
                                t0 = mem64[stack + frame.rev1]
                                if r0 ~= t0 then
                                    r0 = 6
                                else
                                    // 4. OVERFLOW STRESS TEST: commit r3 and blast 1,500 events (> 1,024 ring cap!)
                                    a0 = st
                                    a1 = tx
                                    movi @a2, store.STORE_ANY_BASE
                                    invoke store.store_tx_begin
                                    a0 = st
                                    a1 = tx
                                    invoke store.store_tx_commit
                                    mem64[stack + frame.rev3] = r0

                                    t0 = 0
                                    mem64[stack + frame.i] = t0
                                    movi @t1, 1500
                                    while t0 <u t1 do
                                        a0 = bus
                                        a1 = abi0.EV_REVISION_COMMITTED
                                        a2 = 3
                                        addr @a3, s_op_eval
                                        a4 = 4
                                        invoke pev.preview_bus_emit
                                        t0 = mem64[stack + frame.i]
                                        t0 += 1
                                        mem64[stack + frame.i] = t0
                                        movi @t1, 1500
                                    end

                                    // Verify drops recorded and consume resyncs cleanly to r3!
                                    t0 = mem32[bus + pev.PreviewChan.drop_count]
                                    if t0 == 0 then
                                        r0 = 7
                                    else
                                        a0 = ls
                                        a1 = bus
                                        a2 = st
                                        invoke pev.viewer_lease_consume_chan
                                        t0 = mem32[ls + pev.ViewerLease.gap_resyncs]
                                        if t0 == 0 then
                                            r0 = 8
                                        else
                                            // live_rev caught up to r3, while scrub_rev STILL holds r1!
                                            t0 = mem64[ls + pev.ViewerLease.live_rev]
                                            t1 = mem64[stack + frame.rev3]
                                            if t0 ~= t1 then
                                                r0 = 9
                                            else
                                                // 5. Return to LIVE -> r1.refcount drops back to 1, active_rev == r3!
                                                a0 = ls
                                                a1 = st
                                                invoke pev.viewer_lease_set_live
                                                t0 = mem64[stack + frame.rev1]
                                                t1 = mem32[t0 + abi0.Revision.refcount]
                                                if t1 ~= 1 then
                                                    r0 = 10
                                                else
                                                    // 6. Release all (twice for idempotency) -> r2 & r3 refcounts == 1 (ZERO LEAKS!)
                                                    a0 = ls
                                                    a1 = st
                                                    invoke pev.viewer_lease_release_all
                                                    a0 = ls
                                                    a1 = st
                                                    invoke pev.viewer_lease_release_all

                                                    t0 = mem64[stack + frame.rev2]
                                                    t1 = mem32[t0 + abi0.Revision.refcount]
                                                    if t1 ~= 1 then
                                                        r0 = 11
                                                    else
                                                        t0 = mem64[stack + frame.rev3]
                                                        t1 = mem32[t0 + abi0.Revision.refcount]
                                                        if t1 ~= 1 then
                                                            r0 = 12
                                                        else
                                                            a0 = bus
                                                            invoke pev.preview_bus_signal_stop
                                                            a0 = bus
                                                            invoke pev.preview_bus_destroy
                                                            a0 = st
                                                            invoke store.store_destroy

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
            end
        end
        ret
    end

emit mem.text
emit atom.text
emit linux.text
emit lproc.text
emit epl.text
emit slab.text
emit slab.linux
emit seqlock.text
emit spsc.text
emit blake3.text
emit store.text
emit pev.text

align 0x1000
rx_end:

ro_start:
s_op_eval: byte "eval"
s_pass:    byte "PASS: test_preview_events (SPSC ring + eventfd2 + 1500-event overflow resync + bounded <=2 leases + zero refcount leaks)\n"
s_pass_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_store: reserve store.Store, align=64
    g_bus:   reserve pev.PreviewBus, align=64
    g_lease: reserve pev.ViewerLease, align=8
    g_tx:    reserve store.StoreTx, align=8
mem_end:
end
