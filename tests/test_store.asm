// tests/test_store.asm — Dual-Arch Verification of O(1) CoW Store, Persistent Trie, BLAKE3 Change Hashes,
//                        Savepoint Rollback, Stale-Base CAS Conflict, O(1) Restore & Deferred EBR Reclamation

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/atomic.asm" as atom
import "std/os/linux.asm" as linux
import "std/slab.asm" as slab
import "std/ds/seqlock.asm" as seqlock
import "std/crypto/blake3.asm" as blake3
import "src/l2_core/store.asm" as store

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 3072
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rev1: u64, rev2: u64, rev3: u64, slot_before: u64, loop_i: u64, last_rev_id: u64), align 16
            let st @ abi.s0, tx @ abi.s1, ua @ abi.s2, rec @ abi.s3
            addr @st, g_store
            addr @tx, g_tx
            addr @ua, g_ua

            // 1. Init Store
            a0 = st
            a1 = 4096
            invoke store.store_init
            if r0 ~= 0 then
                r0 = 1
            else
                // Compute distinct BLAKE3-128 category hashes: geo1, mat1, mat2, xform1
                addr @a0, s_geo1
                a1 = 4
                addr @a2, g_h_geo1
                invoke store.store_hash_128

                addr @a0, s_mat1
                a1 = 4
                addr @a2, g_h_mat1
                invoke store.store_hash_128

                addr @a0, s_mat2
                a1 = 4
                addr @a2, g_h_mat2
                invoke store.store_hash_128

                addr @a0, s_xform1
                a1 = 6
                addr @a2, g_h_xform1
                invoke store.store_hash_128

                // 2. Commit r1 with named record "Pad"
                a0 = st
                a1 = tx
                a2 = 0
                invoke store.store_tx_begin
                if r0 ~= 0 then
                    r0 = 2
                else
                    a0 = ua
                    a1 = store.UpsertArgs.SIZE
                    invoke mem.zero
                    addr @t0, s_pad
                    mem64[ua + store.UpsertArgs.name_ptr] = t0
                    t0 = 3
                    mem64[ua + store.UpsertArgs.name_len] = t0
                    t0 = 0x1111
                    mem64[ua + store.UpsertArgs.payload_ptr] = t0
                    addr @t0, g_h_geo1
                    mem64[ua + store.UpsertArgs.geo_hash] = t0
                    addr @t0, g_h_mat1
                    mem64[ua + store.UpsertArgs.mat_hash] = t0
                    addr @t0, g_h_xform1
                    mem64[ua + store.UpsertArgs.xform_hash] = t0
                    t0 = abi0.KIND_MESH
                    mem32[ua + store.UpsertArgs.kind] = t0:32
                    t0 = abi0.MESH_INTENT_SOLID
                    mem16[ua + store.UpsertArgs.mesh_intent] = t0
                    t0 = abi0.DIRTY_GEO | abi0.DIRTY_MAT | abi0.DIRTY_XFORM
                    mem16[ua + store.UpsertArgs.dirty_mask] = t0

                    a0 = st
                    a1 = tx
                    a2 = ua
                    invoke store.store_tx_upsert
                    if r1 ~= 0 then
                        r0 = 3
                    else
                        a0 = st
                        a1 = tx
                        invoke store.store_tx_commit
                        if r1 ~= 0 then
                            r0 = 4
                        else
                            mem64[stack + frame.rev1] = r0
                            t0 = mem64[r0 + abi0.Revision.revision_id]
                            if t0 ~= 1 then
                                r0 = 5
                            else
                                // 3. Commit r2 with material-only update to "Pad" + savepoint/rollback test!
                                a0 = st
                                a1 = tx
                                a2 = 1
                                invoke store.store_tx_begin
                                if r0 ~= 0 then
                                    r0 = 6
                                else
                                    // Take savepoint BEFORE adding "Temp", then upsert "Temp", then roll back!
                                    a0 = tx
                                    addr @a1, g_sp
                                    invoke store.store_tx_savepoint

                                    addr @t0, s_temp
                                    mem64[ua + store.UpsertArgs.name_ptr] = t0
                                    t0 = 4
                                    mem64[ua + store.UpsertArgs.name_len] = t0
                                    a0 = st
                                    a1 = tx
                                    a2 = ua
                                    invoke store.store_tx_upsert

                                    a0 = st
                                    a1 = tx
                                    addr @a2, g_sp
                                    invoke store.store_tx_rollback

                                    // Now do material-only update on "Pad" (geo_hash=0 & xform_hash=0 -> inherit!)
                                    a0 = ua
                                    a1 = store.UpsertArgs.SIZE
                                    invoke mem.zero
                                    addr @t0, s_pad
                                    mem64[ua + store.UpsertArgs.name_ptr] = t0
                                    t0 = 3
                                    mem64[ua + store.UpsertArgs.name_len] = t0
                                    t0 = 0x1111
                                    mem64[ua + store.UpsertArgs.payload_ptr] = t0
                                    addr @t0, g_h_mat2
                                    mem64[ua + store.UpsertArgs.mat_hash] = t0
                                    t0 = abi0.KIND_MESH
                                    mem32[ua + store.UpsertArgs.kind] = t0:32
                                    t0 = abi0.MESH_INTENT_SOLID
                                    mem16[ua + store.UpsertArgs.mesh_intent] = t0
                                    t0 = abi0.DIRTY_MAT
                                    mem16[ua + store.UpsertArgs.dirty_mask] = t0

                                    a0 = st
                                    a1 = tx
                                    a2 = ua
                                    invoke store.store_tx_upsert
                                    if r1 ~= 0 then
                                        r0 = 7
                                    else
                                        a0 = st
                                        a1 = tx
                                        invoke store.store_tx_commit
                                        if r1 ~= 0 then
                                            r0 = 8
                                        else
                                            mem64[stack + frame.rev2] = r0

                                            // Verify "Temp" was rolled back (not present in r2)
                                            a0 = r0
                                            addr @a1, s_temp
                                            a2 = 4
                                            invoke store.store_find_by_name
                                            if r0 ~= 0 then
                                                r0 = 9
                                            else
                                                // Verify "Pad" in r2 has unchanged geo_hash & changed mat_hash!
                                                a0 = mem64[stack + frame.rev2]
                                                addr @a1, s_pad
                                                a2 = 3
                                                invoke store.store_find_by_name
                                                if r0 == 0 then
                                                    r0 = 10
                                                else
                                                    rec = r0
                                                    a0 = rec
                                                    a0 += store.RecordChunk.rec + abi0.Record.geo_hash
                                                    addr @a1, g_h_geo1
                                                    a2 = 16
                                                    invoke mem.eq
                                                    if r0 == 0 then
                                                        r0 = 11
                                                    else
                                                        a0 = rec
                                                        a0 += store.RecordChunk.rec + abi0.Record.mat_hash
                                                        addr @a1, g_h_mat2
                                                        a2 = 16
                                                        invoke mem.eq
                                                        if r0 == 0 then
                                                            r0 = 12
                                                        else
                                                            // Verify r1.scene_hash != r2.scene_hash
                                                            a0 = mem64[stack + frame.rev1]
                                                            a0 += abi0.Revision.scene_hash
                                                            a1 = mem64[stack + frame.rev2]
                                                            a1 += abi0.Revision.scene_hash
                                                            a2 = 32
                                                            invoke mem.eq
                                                            if r0 ~= 0 then
                                                                r0 = 13
                                                            else
                                                                // 4. Stale-base CAS rejection: begin with base=0 when head is r2 -> REGI_ERR_CONFLICT (-5)
                                                                a0 = st
                                                                a1 = tx
                                                                a2 = 0
                                                                invoke store.store_tx_begin
                                                                t0 = abi0.REGI_ERR_CONFLICT
                                                                if r0 ~= t0 then
                                                                    r0 = 14
                                                                else
                                                                    // 5. O(1) Restore r1 -> creates r3 sharing r1's root_trie_ptr & scene_hash!
                                                                    a0 = st
                                                                    a1 = 1
                                                                    invoke store.store_restore_rev
                                                                    if r1 ~= 0 then
                                                                        r0 = 15
                                                                    else
                                                                        mem64[stack + frame.rev3] = r0
                                                                        t0 = mem64[r0 + abi0.Revision.revision_id]
                                                                        if t0 ~= 3 then
                                                                            r0 = 16
                                                                        else
                                                                            t0 = mem64[r0 + abi0.Revision.root_trie_ptr]
                                                                            a1 = mem64[stack + frame.rev1]
                                                                            t1 = mem64[a1 + abi0.Revision.root_trie_ptr]
                                                                            if t0 ~= t1 then
                                                                                r0 = 17
                                                                            else
                                                                                // Verify r3.scene_hash == r1.scene_hash
                                                                                a0 = mem64[stack + frame.rev3]
                                                                                a0 += abi0.Revision.scene_hash
                                                                                a1 = mem64[stack + frame.rev1]
                                                                                a1 += abi0.Revision.scene_hash
                                                                                a2 = 32
                                                                                invoke mem.eq
                                                                                if r0 == 0 then
                                                                                    r0 = 18
                                                                                else
                                                                                    // 6. Drain deferred EBR reclamation queue (rolled-back Temp nodes freed!)
                                                                                    a0 = st
                                                                                    a1 = mem64[st + store.Store.reclaim_epoch]
                                                                                    invoke store.store_reclaim_drain
                                                                                    if r0 == 0 then
                                                                                        r0 = 19
                                                                                    else
                                                                                        // 7. Regression: aborted tx must NOT leak Store.next_slot
                                                                                        t0 = mem32[st + store.Store.next_slot]
                                                                                        mem64[stack + frame.slot_before] = t0
                                                                                        a0 = st
                                                                                        a1 = tx
                                                                                        movi @a2, store.STORE_ANY_BASE
                                                                                        invoke store.store_tx_begin
                                                                                        if r0 ~= 0 then
                                                                                            r0 = 20
                                                                                        else
                                                                                            a0 = ua
                                                                                            a1 = store.UpsertArgs.SIZE
                                                                                            invoke mem.zero
                                                                                            addr @t0, s_temp
                                                                                            mem64[ua + store.UpsertArgs.name_ptr] = t0
                                                                                            t0 = 4
                                                                                            mem64[ua + store.UpsertArgs.name_len] = t0
                                                                                            t0 = abi0.KIND_MESH
                                                                                            mem32[ua + store.UpsertArgs.kind] = t0:32
                                                                                            a0 = st
                                                                                            a1 = tx
                                                                                            a2 = ua
                                                                                            invoke store.store_tx_upsert
                                                                                            a0 = st
                                                                                            a1 = tx
                                                                                            invoke store.store_tx_abort
                                                                                            t0 = mem32[st + store.Store.next_slot]
                                                                                            t1 = mem64[stack + frame.slot_before]
                                                                                            if t0 ~= t1 then
                                                                                                r0 = 21
                                                                                            else
                                                                                                // 8. Regression: >260 commits succeed via ring eviction + EBR drain without OOM
                                                                                                a0 = ua
                                                                                                a1 = store.UpsertArgs.SIZE
                                                                                                invoke mem.zero
                                                                                                addr @t0, s_pad
                                                                                                mem64[ua + store.UpsertArgs.name_ptr] = t0
                                                                                                t0 = 3
                                                                                                mem64[ua + store.UpsertArgs.name_len] = t0
                                                                                                t0 = 0x2222
                                                                                                mem64[ua + store.UpsertArgs.payload_ptr] = t0
                                                                                                t0 = abi0.KIND_MESH
                                                                                                mem32[ua + store.UpsertArgs.kind] = t0:32

                                                                                                t0 = 0
                                                                                                mem64[stack + frame.loop_i] = t0
                                                                                                r0 = 0
                                                                                                while t0 <u 270 do
                                                                                                    a0 = st
                                                                                                    a1 = tx
                                                                                                    movi @a2, store.STORE_ANY_BASE
                                                                                                    invoke store.store_tx_begin
                                                                                                    if r0 ~= 0 then
                                                                                                        r0 = 22
                                                                                                        t0 = 270
                                                                                                        mem64[stack + frame.loop_i] = t0
                                                                                                    else
                                                                                                        a0 = st
                                                                                                        a1 = tx
                                                                                                        a2 = ua
                                                                                                        invoke store.store_tx_upsert
                                                                                                        if r1 ~= 0 then
                                                                                                            r0 = 23
                                                                                                            t0 = 270
                                                                                                            mem64[stack + frame.loop_i] = t0
                                                                                                        else
                                                                                                            a0 = st
                                                                                                            a1 = tx
                                                                                                            invoke store.store_tx_commit
                                                                                                            if r1 ~= 0 then
                                                                                                                r0 = 24
                                                                                                                t0 = 270
                                                                                                                mem64[stack + frame.loop_i] = t0
                                                                                                            else
                                                                                                                t1 = mem64[r0 + abi0.Revision.revision_id]
                                                                                                                mem64[stack + frame.last_rev_id] = t1
                                                                                                                t0 = mem64[stack + frame.loop_i]
                                                                                                                t0 += 1
                                                                                                                mem64[stack + frame.loop_i] = t0
                                                                                                                r0 = 0
                                                                                                            end
                                                                                                        end
                                                                                                    end
                                                                                                end

                                                                                                if r0 == 0 then
                                                                                                    // Verify rev0 was evicted and last_rev_id is still lookup-able
                                                                                                    a0 = st
                                                                                                    a1 = 0
                                                                                                    invoke store.store_rev_by_id
                                                                                                    if r0 ~= 0 then
                                                                                                        r0 = 25
                                                                                                    else
                                                                                                        a0 = st
                                                                                                        a1 = mem64[stack + frame.last_rev_id]
                                                                                                        invoke store.store_rev_by_id
                                                                                                        if r0 == 0 then
                                                                                                            r0 = 26
                                                                                                        else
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
emit slab.text
emit slab.linux
emit seqlock.text
emit blake3.text
emit store.text

align 0x1000
rx_end:

ro_start:
s_pad:    byte "Pad"
s_temp:   byte "Temp"
s_geo1:   byte "geo1"
s_mat1:   byte "mat1"
s_mat2:   byte "mat2"
s_xform1: byte "xform1"
s_pass:   byte "PASS: test_store (CoW trie, BLAKE3-128/256 hashes, savepoint/rollback, stale-base CAS, O(1) restore, EBR drain)\n"
s_pass_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_store:    reserve store.Store, align=64
    g_tx:       reserve store.StoreTx, align=8
    g_sp:       reserve store.StoreSavepoint, align=8
    g_ua:       reserve store.UpsertArgs, align=8
    g_h_geo1:   reserve u8[16], align=8
    g_h_mat1:   reserve u8[16], align=8
    g_h_mat2:   reserve u8[16], align=8
    g_h_xform1: reserve u8[16], align=8
mem_end:
end
