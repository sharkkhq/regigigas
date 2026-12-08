// src/l2_core/store.asm — Layer 2: O(1) Copy-on-Write Persistent Store, Revision, Record & Chunk Engine
// Dependencies: src/l0_abi/core.asm, std/mem.asm, std/atomic.asm, std/slab.asm,
//               std/ds/seqlock.asm, std/crypto/blake3.asm, std/os/linux.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Design:
//   - 2-level 64-way persistent radix trie (up to 4,096 records per revision) with O(1) structural sharing.
//   - Immutable refcounted TrieNode (576 B) and RecordChunk (256 B) backed by guard-paged std/slab.asm pools.
//   - Lock-free head Revision acquisition via std/ds/seqlock.asm + atomic refcounting & deferred EBR reclamation.
//   - Exact BLAKE3-128 per-category Record change hashes (geo/mat/xform/node/anim/sim) and
//     BLAKE3-256 Chunk & Scene Merkle root hashes via std/crypto/blake3.asm.
//   - O(1) Transaction savepoint/rollback, stale-base CAS rejection (REGI_ERR_CONFLICT), and
//     O(1) undo/restore as a new monotonic Revision sharing historical trie roots.

import "src/l0_abi/core.asm" as abi0
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/atomic.asm" as atom
import "std/slab.asm" as slab
import "std/ds/seqlock.asm" as seqlock
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux

if_arch x86
    bits 64
end

// ---- Store Capacity & Sentinel Constants ----
STORE_MAX_SLOTS     = 4096              // 64 x 64 persistent radix trie
STORE_MAX_REVS      = 256               // Revision history ring capacity
STORE_MAX_TRIE      = 1024              // Persistent TrieNode slab slots
STORE_MAX_RECS      = 2048              // Persistent RecordChunk slab slots
STORE_MAX_RECLAIM   = 256               // Deferred EBR reclamation queue capacity
STORE_ANY_BASE      = 0xFFFFFFFFFFFFFFFF

// ---- Persistent 64-way Radix Trie Node (576 bytes = 64 B Chunk hdr + 512 B u64[64]) ----
struct TrieNode, layout=c
    hdr:     u8[64]                     // +0   abi0.Chunk
    entries: u64[64]                    // +64  child *TrieNode (L0) or *RecordChunk (L1)
end
assert TrieNode.SIZE == 576
assert TrieNode.entries == 64

// ---- Persistent Named Record Chunk (256 bytes = 64 B Chunk hdr + 128 B Record + 64 B name) ----
struct RecordChunk, layout=c
    hdr:      u8[64]                    // +0   abi0.Chunk
    rec:      u8[128]                   // +64  abi0.Record
    name_len: u32                       // +192 byte length (0..59)
    slot_idx: u32                       // +196 trie slot index (0..4095)
    name:     u8[56]                    // +200 NUL-terminated UTF-8 record name
end
assert RecordChunk.SIZE == 256
assert RecordChunk.rec == 64
assert RecordChunk.name_len == 192
assert RecordChunk.slot_idx == 196
assert RecordChunk.name == 200

// ---- Deferred EBR Reclamation Entry (32 bytes, power-of-2 stride) ----
struct ReclaimEntry, layout=c
    ptr:        u64                     // +0   pointer to free
    pool_kind:  u32                     // +8   0=rev, 1=trie, 2=rec
    _pad0:      u32                     // +12
    retire_ep:  u64                     // +16  epoch when retired
    _pad1:      u64                     // +24
end
assert ReclaimEntry.SIZE == 32

// ---- Open Transaction Context (64 bytes) ----
struct StoreTx, layout=c
    base_rev_ptr:   u64                 // +0   *Revision pinned at tx_begin
    base_rev_id:    u64                 // +8   expected head revision_id for CAS
    work_root_trie: u64                 // +16  current CoW *TrieNode root (0 if empty)
    record_count:   u32                 // +24  active record count in working trie
    active:         u32                 // +28  1 = open, 0 = closed
    next_slot_snap: u32                 // +32  next_slot snapshot for rollback
    _pad0:          u32                 // +36
    _reserved:      u8[24]              // +40..63
end
assert StoreTx.SIZE == 64

// ---- O(1) Transaction Savepoint (24 bytes) ----
struct StoreSavepoint, layout=c
    work_root_trie: u64                 // +0
    record_count:   u32                 // +8
    next_slot_snap: u32                 // +12
    _pad0:          u64                 // +16
end
assert StoreSavepoint.SIZE == 24

// ---- Upsert Parameter Bundle (80 bytes, keeps register arg count <= 4!) ----
struct UpsertArgs, layout=c
    name_ptr:    u64                    // +0
    name_len:    u64                    // +8
    payload_ptr: u64                    // +16
    geo_hash:    u64                    // +24  *u8[16] or 0
    mat_hash:    u64                    // +32  *u8[16] or 0
    xform_hash:  u64                    // +40  *u8[16] or 0
    kind:        u32                    // +48  KIND_*
    mesh_intent: u16                    // +52  MESH_INTENT_*
    dirty_mask:  u16                    // +54  DIRTY_*
    node_hash:   u64                    // +56  *u8[16] or 0
    anim_hash:   u64                    // +64  *u8[16] or 0
    sim_hash:    u64                    // +72  *u8[16] or 0
end
assert UpsertArgs.SIZE == 80

// ---- Project Store (384 bytes, caller-owned) ----
struct Store, layout=c
    head_lock:      u8[64]              // +0   seqlock.Seqlock
    rev_pool:       u8[80]              // +64  slab.SlabPool (Revision 128 B)
    trie_pool:      u8[80]              // +144 slab.SlabPool (TrieNode 576 B)
    rec_pool:       u8[80]              // +224 slab.SlabPool (RecordChunk 256 B)
    head_rev:       u64                 // +304 *Revision (current published head)
    next_rev_id:    u64                 // +312 next monotonic revision ID
    rev_history:    u64                 // +320 *u64[STORE_MAX_REVS] mmap table
    reclaim_buf:    u64                 // +328 *ReclaimEntry[STORE_MAX_RECLAIM] mmap table
    reclaim_epoch:  u64                 // +336 global EBR reclamation epoch
    reclaim_len:    u32                 // +344 queued deferred items
    next_slot:      u32                 // +348 monotonic slot allocator (0..4095)
    next_gen:       u32                 // +352 monotonic handle generation (1..)
    _pad0:          u32                 // +356
    page_size:      u64                 // +360 runtime page size
    _reserved:      u8[16]              // +368..383
end
assert Store.SIZE == 384
assert Store.rev_pool == 64
assert Store.trie_pool == 144
assert Store.rec_pool == 224
assert Store.head_rev == 304

// ---- Contracts ----

contract store_hash_128
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 2688
    stack_net 0
end

contract store_init
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract store_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract store_head_acquire
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract store_rev_release
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract store_rev_by_id
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract store_rev_acquire_by_id
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract store_get_slot
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract store_find_by_name
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract store_tx_begin
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 576
    stack_net 0
end

contract store_tx_savepoint
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.t0, flags
    stack_max 0
    stack_net 0
end

contract store_tx_rollback
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract store_tx_abort
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 576
    stack_net 0
end

contract store_tx_upsert
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 2880
    stack_net 0
end

contract store_tx_commit
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 2880
    stack_net 0
end

contract store_restore_rev
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 640
    stack_net 0
end

contract store_reclaim_drain
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

// Internal helpers
contract _chunk_retain
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _trie_release
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract _reclaim_push
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

region text

// ---- Internal Refcount & Deferred Reclamation Helpers ----

// _chunk_retain(arg0=*Chunk)
align 4
_chunk_retain:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        frame save abi.lr, align 16
            if a0 ~= 0 then
                a1 = 1
                invoke atom.atomic_fetch_add_u32
            end
        end
        ret
    end

// _reclaim_push(arg0=*Store, arg1=ptr, arg2=pool_kind)
align 4
_reclaim_push:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let t0 @ abi.t0, t1 @ abi.t1
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let st @ abi.s0, ptr @ abi.s1, pkind @ abi.s2
            st = a0
            ptr = a1
            pkind = a2
            t0 = mem32[st + Store.reclaim_len]
            if t0 >=u STORE_MAX_RECLAIM then
                a0 = st
                a1 = mem64[st + Store.reclaim_epoch]
                invoke store_reclaim_drain
                t0 = mem32[st + Store.reclaim_len]
            end
            if t0 <u STORE_MAX_RECLAIM then
                t1 = t0
                t1 <<= 5
                t0 = mem64[st + Store.reclaim_buf]
                t1 += t0
                mem64[t1 + ReclaimEntry.ptr] = ptr
                mem32[t1 + ReclaimEntry.pool_kind] = pkind:32
                t0 = mem64[st + Store.reclaim_epoch]
                mem64[t1 + ReclaimEntry.retire_ep] = t0
                t0 = mem32[st + Store.reclaim_len]
                t0 += 1
                mem32[st + Store.reclaim_len] = t0:32
            end
        end
        ret
    end

// _trie_release(arg0=*Store, arg1=*TrieNode, arg2=level: 0=root, 1=leaf)
// Strictly non-recursive 2-level release (zero recursion, tiny bounded stack).
align 4
_trie_release:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(i0: u64), align 16
            let st @ abi.s0, node @ abi.s1, lvl @ abi.s2, leaf @ abi.s3, i1 @ abi.s4
            st = a0
            node = a1
            lvl = a2

            if node ~= 0 then
                a0 = node
                a1 = 1
                invoke atom.atomic_fetch_sub_u32
                if r0 == 1 then
                    if lvl == 0 then
                        t0 = 0
                        mem64[stack + frame.i0] = t0
                        while t0 <u 64 do
                            t0 <<= 3
                            t0 += node
                            leaf = mem64[t0 + TrieNode.entries]
                            if leaf ~= 0 then
                                a0 = leaf
                                a1 = 1
                                invoke atom.atomic_fetch_sub_u32
                                if r0 == 1 then
                                    i1 = 0
                                    while i1 <u 64 do
                                        t0 = i1
                                        t0 <<= 3
                                        t0 += leaf
                                        a0 = mem64[t0 + TrieNode.entries]
                                        if a0 ~= 0 then
                                            a1 = 1
                                            invoke atom.atomic_fetch_sub_u32
                                            if r0 == 1 then
                                                t0 = i1
                                                t0 <<= 3
                                                t0 += leaf
                                                a1 = mem64[t0 + TrieNode.entries]
                                                a0 = st
                                                a2 = 2
                                                invoke _reclaim_push
                                            end
                                        end
                                        i1 += 1
                                    end
                                    a0 = st
                                    a1 = leaf
                                    a2 = 1
                                    invoke _reclaim_push
                                end
                            end
                            t0 = mem64[stack + frame.i0]
                            t0 += 1
                            mem64[stack + frame.i0] = t0
                        end
                    else
                        // lvl == 1: node is a leaf TrieNode holding *RecordChunk entries
                        i1 = 0
                        while i1 <u 64 do
                            t0 = i1
                            t0 <<= 3
                            t0 += node
                            a0 = mem64[t0 + TrieNode.entries]
                            if a0 ~= 0 then
                                a1 = 1
                                invoke atom.atomic_fetch_sub_u32
                                if r0 == 1 then
                                    t0 = i1
                                    t0 <<= 3
                                    t0 += node
                                    a1 = mem64[t0 + TrieNode.entries]
                                    a0 = st
                                    a2 = 2
                                    invoke _reclaim_push
                                end
                            end
                            i1 += 1
                        end
                    end
                    a0 = st
                    a1 = node
                    a2 = 1
                    invoke _reclaim_push
                end
            end
        end
        ret
    end

// ---- Public API ----

// store_hash_128(arg0=data_ptr, arg1=data_len, arg2=out16_ptr)
// Computes deterministic BLAKE3-128 (first 16 bytes of BLAKE3) directly into out16_ptr.
align 4
store_hash_128:
    do
        let a3 @ abi.arg3
        frame save abi.lr, align 16
            a3 = 16
            invoke blake3.hash
        end
        ret
    end

// store_init(arg0=*Store, arg1=page_size) -> ret0=REGI_OK or negative error
align 4
store_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let st @ abi.s0, pgsz @ abi.s1, rev0 @ abi.s2
            st = a0
            pgsz = a1
            if pgsz == 0 then
                pgsz = 4096
            end

            // Zero entire Store struct
            a0 = st
            a1 = Store.SIZE
            invoke mem.zero
            mem64[st + Store.page_size] = pgsz
            t0 = 1
            mem32[st + Store.next_gen] = t0:32

            // Init Seqlock
            a0 = st
            invoke seqlock.init

            // Init Revision slab (128 B x 256, guard-paged + zero-on-alloc)
            a0 = st
            a0 += Store.rev_pool
            a1 = abi0.Revision.SIZE
            a2 = STORE_MAX_REVS
            a3 = slab.FLAG_GUARD_PAGES | slab.FLAG_ZERO_ALLOC
            a4 = pgsz
            invoke slab.init_mmap
            if r0 ~= 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                // Init TrieNode slab (576 B x 1024)
                a0 = st
                a0 += Store.trie_pool
                a1 = TrieNode.SIZE
                a2 = STORE_MAX_TRIE
                a3 = slab.FLAG_GUARD_PAGES | slab.FLAG_ZERO_ALLOC
                a4 = pgsz
                invoke slab.init_mmap
                if r0 ~= 0 then
                    a0 = st
                    a0 += Store.rev_pool
                    invoke slab.destroy_mmap
                    r0 = abi0.REGI_ERR_OOM
                else
                    // Init RecordChunk slab (256 B x 2048)
                    a0 = st
                    a0 += Store.rec_pool
                    a1 = RecordChunk.SIZE
                    a2 = STORE_MAX_RECS
                    a3 = slab.FLAG_GUARD_PAGES | slab.FLAG_ZERO_ALLOC
                    a4 = pgsz
                    invoke slab.init_mmap
                    if r0 ~= 0 then
                        a0 = st
                        a0 += Store.trie_pool
                        invoke slab.destroy_mmap
                        a0 = st
                        a0 += Store.rev_pool
                        invoke slab.destroy_mmap
                        r0 = abi0.REGI_ERR_OOM
                    else
                        // Allocate rev_history table (STORE_MAX_REVS * 8 = 2048 B -> 4096 B)
                        a0 = 4096
                        a1 = sys.PROT_READ | sys.PROT_WRITE
                        invoke linux.mmap_anon
                        if r0 <s 0 then
                            a0 = st
                            a0 += Store.rec_pool
                            invoke slab.destroy_mmap
                            a0 = st
                            a0 += Store.trie_pool
                            invoke slab.destroy_mmap
                            a0 = st
                            a0 += Store.rev_pool
                            invoke slab.destroy_mmap
                            r0 = abi0.REGI_ERR_OOM
                        else
                            mem64[st + Store.rev_history] = r0

                            // Allocate reclaim_buf (STORE_MAX_RECLAIM * 32 = 8192 B)
                            a0 = 8192
                            a1 = sys.PROT_READ | sys.PROT_WRITE
                            invoke linux.mmap_anon
                            if r0 <s 0 then
                                a0 = mem64[st + Store.rev_history]
                                a1 = 4096
                                invoke linux.munmap
                                t0 = 0
                                mem64[st + Store.rev_history] = t0
                                a0 = st
                                a0 += Store.rec_pool
                                invoke slab.destroy_mmap
                                a0 = st
                                a0 += Store.trie_pool
                                invoke slab.destroy_mmap
                                a0 = st
                                a0 += Store.rev_pool
                                invoke slab.destroy_mmap
                                r0 = abi0.REGI_ERR_OOM
                            else
                                mem64[st + Store.reclaim_buf] = r0

                                // Commit initial empty Revision r0
                                a0 = st
                                a0 += Store.rev_pool
                                invoke slab.alloc
                                if r1 ~= 0 then
                                    a0 = mem64[st + Store.reclaim_buf]
                                    a1 = 8192
                                    invoke linux.munmap
                                    a0 = mem64[st + Store.rev_history]
                                    a1 = 4096
                                    invoke linux.munmap
                                    t0 = 0
                                    mem64[st + Store.reclaim_buf] = t0
                                    mem64[st + Store.rev_history] = t0
                                    a0 = st
                                    a0 += Store.rec_pool
                                    invoke slab.destroy_mmap
                                    a0 = st
                                    a0 += Store.trie_pool
                                    invoke slab.destroy_mmap
                                    a0 = st
                                    a0 += Store.rev_pool
                                    invoke slab.destroy_mmap
                                    r0 = abi0.REGI_ERR_OOM
                                else
                                    rev0 = r0
                                    t0 = 1
                                    mem32[rev0 + abi0.Revision.refcount] = t0:32
                                    mem64[st + Store.head_rev] = rev0
                                    mem64[st + Store.next_rev_id] = t0
                                    t1 = mem64[st + Store.rev_history]
                                    mem64[t1] = rev0
                                    r0 = abi0.REGI_OK
                                end
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// store_destroy(arg0=*Store)
align 4
store_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, align 16
            let st @ abi.s0
            st = a0

            t0 = mem64[st + Store.rev_history]
            if t0 ~= 0 then
                a0 = t0
                a1 = 4096
                invoke linux.munmap
            end
            t0 = mem64[st + Store.reclaim_buf]
            if t0 ~= 0 then
                a0 = t0
                a1 = 8192
                invoke linux.munmap
            end

            a0 = st
            a0 += Store.rec_pool
            invoke slab.destroy_mmap
            a0 = st
            a0 += Store.trie_pool
            invoke slab.destroy_mmap
            a0 = st
            a0 += Store.rev_pool
            invoke slab.destroy_mmap
        end
        ret
    end

// store_head_acquire(arg0=*Store) -> ret0=*Revision (atomic refcount incremented)
align 4
store_head_acquire:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let st @ abi.s0, seq @ abi.s1, rev @ abi.s2
            st = a0
            repeat
                a0 = st
                invoke seqlock.read_begin
                seq = r0
                rev = mem64[st + Store.head_rev]
                a0 = st
                a1 = seq
                invoke seqlock.read_retry
            until r0 == 0

            if rev ~= 0 then
                a0 = rev
                a0 += abi0.Revision.refcount
                a1 = 1
                invoke atom.atomic_fetch_add_u32
            end
            r0 = rev
        end
        ret
    end

// store_rev_release(arg0=*Store, arg1=*Revision)
align 4
store_rev_release:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, align 16
            let st @ abi.s0, rev @ abi.s1
            st = a0
            rev = a1
            if rev ~= 0 then
                a0 = rev
                a0 += abi0.Revision.refcount
                a1 = 1
                invoke atom.atomic_fetch_sub_u32
                if r0 == 1 then
                    // Release root trie and defer-reclaim revision struct
                    a1 = mem64[rev + abi0.Revision.root_trie_ptr]
                    if a1 ~= 0 then
                        a0 = st
                        a2 = 0
                        invoke _trie_release
                    end
                    a0 = st
                    a1 = rev
                    a2 = 0
                    invoke _reclaim_push
                end
            end
        end
        ret
    end

// store_rev_by_id(arg0=*Store, arg1=rev_id) -> ret0=*Revision or 0
align 4
store_rev_by_id:
    do
        let st @ abi.arg0, rid @ abi.arg1, res @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        t0 = mem64[st + Store.rev_history]
        t1 = rid
        t1 &= 255
        t1 <<= 3
        res = mem64[t0 + t1]
        if res ~= 0 then
            t0 = mem64[res + abi0.Revision.revision_id]
            if t0 ~= rid then
                res = 0
            end
        end
        ret
    end

// store_rev_acquire_by_id(arg0=*Store, arg1=rev_id) -> ret0=*Revision (refcount++) or 0
align 4
store_rev_acquire_by_id:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let st @ abi.s0, rid @ abi.s1, seq @ abi.s2, rev @ abi.s3
            st = a0
            rid = a1
            repeat
                a0 = st
                invoke seqlock.read_begin
                seq = r0
                a0 = st
                a1 = rid
                invoke store_rev_by_id
                rev = r0
                a0 = st
                a1 = seq
                invoke seqlock.read_retry
            until r0 == 0

            if rev ~= 0 then
                a0 = rev
                a0 += abi0.Revision.refcount
                a1 = 1
                invoke atom.atomic_fetch_add_u32
            end
            r0 = rev
        end
        ret
    end

// store_get_slot(arg0=*Revision, arg1=slot_idx) -> ret0=*RecordChunk or 0
align 4
store_get_slot:
    do
        let rev @ abi.arg0, slot @ abi.arg1, res @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        movi @t0, STORE_MAX_SLOTS
        if slot <u t0 then
            t0 = mem64[rev + abi0.Revision.root_trie_ptr]
            if t0 ~= 0 then
                t1 = slot
                t1 >>= 6
                t1 <<= 3
                t0 += t1
                t0 = mem64[t0 + TrieNode.entries]
                if t0 ~= 0 then
                    t1 = slot
                    t1 &= 63
                    t1 <<= 3
                    t0 += t1
                    res = mem64[t0 + TrieNode.entries]
                else
                    res = 0
                end
            else
                res = 0
            end
        else
            res = 0
        end
        ret
    end

// store_find_by_name(arg0=*Revision, arg1=name_ptr, arg2=name_len) -> ret0=*RecordChunk or 0
align 4
store_find_by_name:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(i0: u64, i1: u64), align 16
            let root @ abi.s0, nptr @ abi.s1, nlen @ abi.s2, leaf @ abi.s3, found @ abi.s4
            root = mem64[a0 + abi0.Revision.root_trie_ptr]
            nptr = a1
            nlen = a2
            found = 0

            if root ~= 0 then
                t0 = 0
                mem64[stack + frame.i0] = t0
                while t0 <u 64 do
                    t1 = t0
                    t1 <<= 3
                    t1 += root
                    leaf = mem64[t1 + TrieNode.entries]
                    if leaf ~= 0 then
                        t1 = 0
                        mem64[stack + frame.i1] = t1
                        while t1 <u 64 do
                            a0 = t1
                            a0 <<= 3
                            a0 += leaf
                            a0 = mem64[a0 + TrieNode.entries]
                            if a0 ~= 0 then
                                a1 = mem32[a0 + RecordChunk.name_len]
                                if a1 == nlen then
                                    a0 += RecordChunk.name
                                    a1 = nptr
                                    a2 = nlen
                                    invoke mem.eq
                                    if r0 ~= 0 then
                                        t1 = mem64[stack + frame.i1]
                                        t1 <<= 3
                                        t1 += leaf
                                        found = mem64[t1 + TrieNode.entries]
                                        break
                                    end
                                end
                            end
                            t1 = mem64[stack + frame.i1]
                            t1 += 1
                            mem64[stack + frame.i1] = t1
                        end
                    end
                    if found ~= 0 then
                        break
                    end
                    t0 = mem64[stack + frame.i0]
                    t0 += 1
                    mem64[stack + frame.i0] = t0
                end
            end
            r0 = found
        end
        ret
    end

// store_tx_begin(arg0=*Store, arg1=*StoreTx, arg2=expected_base_rev_id or STORE_ANY_BASE) -> ret0=REGI_OK / REGI_ERR_CONFLICT
align 4
store_tx_begin:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let st @ abi.s0, tx @ abi.s1, exp @ abi.s2
            st = a0
            tx = a1
            exp = a2

            a0 = st
            invoke store_head_acquire
            // r0 = *Revision (refcount incremented)
            t0 = mem64[r0 + abi0.Revision.revision_id]

            movi @t1, STORE_ANY_BASE
            if exp ~= t1 then
                if t0 ~= exp then
                    a1 = r0
                    a0 = st
                    invoke store_rev_release
                    r0 = abi0.REGI_ERR_CONFLICT
                else
                    mem64[tx + StoreTx.base_rev_ptr] = r0
                    mem64[tx + StoreTx.base_rev_id] = t0
                    t1 = mem64[r0 + abi0.Revision.root_trie_ptr]
                    mem64[tx + StoreTx.work_root_trie] = t1
                    a0 = t1
                    invoke _chunk_retain
                    t0 = mem64[tx + StoreTx.base_rev_ptr]
                    t1 = mem32[t0 + abi0.Revision.record_count]
                    mem32[tx + StoreTx.record_count] = t1:32
                    t1 = mem32[st + Store.next_slot]
                    mem32[tx + StoreTx.next_slot_snap] = t1:32
                    t1 = 1
                    mem32[tx + StoreTx.active] = t1:32
                    r0 = abi0.REGI_OK
                end
            else
                mem64[tx + StoreTx.base_rev_ptr] = r0
                mem64[tx + StoreTx.base_rev_id] = t0
                t1 = mem64[r0 + abi0.Revision.root_trie_ptr]
                mem64[tx + StoreTx.work_root_trie] = t1
                a0 = t1
                invoke _chunk_retain
                t0 = mem64[tx + StoreTx.base_rev_ptr]
                t1 = mem32[t0 + abi0.Revision.record_count]
                mem32[tx + StoreTx.record_count] = t1:32
                t1 = mem32[st + Store.next_slot]
                mem32[tx + StoreTx.next_slot_snap] = t1:32
                t1 = 1
                mem32[tx + StoreTx.active] = t1:32
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// store_tx_savepoint(arg0=*StoreTx, arg1=*StoreSavepoint)
align 4
store_tx_savepoint:
    do
        let tx @ abi.arg0, svp @ abi.arg1, t0 @ abi.t0
        t0 = mem64[tx + StoreTx.work_root_trie]
        mem64[svp + StoreSavepoint.work_root_trie] = t0
        t0 = mem32[tx + StoreTx.record_count]
        mem32[svp + StoreSavepoint.record_count] = t0:32
        t0 = mem32[tx + StoreTx.next_slot_snap]
        mem32[svp + StoreSavepoint.next_slot_snap] = t0:32
        ret
    end

// store_tx_rollback(arg0=*Store, arg1=*StoreTx, arg2=*StoreSavepoint)
// O(1) rollback: retains savepoint root, releases current working root, restores counts.
align 4
store_tx_rollback:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let st @ abi.s0, tx @ abi.s1, svp @ abi.s2
            st = a0
            tx = a1
            svp = a2

            a0 = mem64[svp + StoreSavepoint.work_root_trie]
            invoke _chunk_retain

            a1 = mem64[tx + StoreTx.work_root_trie]
            a0 = st
            a2 = 0
            invoke _trie_release

            t0 = mem64[svp + StoreSavepoint.work_root_trie]
            mem64[tx + StoreTx.work_root_trie] = t0
            t0 = mem32[svp + StoreSavepoint.record_count]
            mem32[tx + StoreTx.record_count] = t0:32
            t0 = mem32[svp + StoreSavepoint.next_slot_snap]
            mem32[tx + StoreTx.next_slot_snap] = t0:32
        end
        ret
    end

// store_tx_abort(arg0=*Store, arg1=*StoreTx)
align 4
store_tx_abort:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, abi.s1, align 16
            let st @ abi.s0, tx @ abi.s1
            st = a0
            tx = a1

            t0 = mem32[tx + StoreTx.active]
            if t0 ~= 0 then
                a1 = mem64[tx + StoreTx.work_root_trie]
                a0 = st
                a2 = 0
                invoke _trie_release

                a1 = mem64[tx + StoreTx.base_rev_ptr]
                a0 = st
                invoke store_rev_release

                t0 = 0
                mem64[tx + StoreTx.work_root_trie] = t0
                mem64[tx + StoreTx.base_rev_ptr] = t0
                mem32[tx + StoreTx.active] = t0:32
            end
        end
        ret
    end

// store_tx_upsert(arg0=*Store, arg1=*StoreTx, arg2=*UpsertArgs) -> (ret0=*RecordChunk, ret1=status)
// Performs O(1) Copy-on-Write path copy in the 2-level 64-way radix trie and hashes the new RecordChunk.
align 4
store_tx_upsert:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(old_rec: u64, slot: u64, new_root: u64, new_leaf: u64, new_rec: u64, idx: u64, tmp_rev: u8[128]), align 16
            let st @ abi.s0, tx @ abi.s1, ua @ abi.s2, p @ abi.s3, q @ abi.s4
            st = a0
            tx = a1
            ua = a2

            // Validate name length (1..55)
            t0 = mem64[ua + UpsertArgs.name_len]
            if t0 == 0 then
                r0 = 0
                r1 = abi0.REGI_ERR_INVAL
            elseif t0 >u 55 then
                r0 = 0
                r1 = abi0.REGI_ERR_INVAL
            else
                // Look up existing record in working trie via temporary Revision wrapper
                addr_stack @p, frame.tmp_rev
                t0 = mem64[tx + StoreTx.work_root_trie]
                mem64[p + abi0.Revision.root_trie_ptr] = t0
                a0 = p
                a1 = mem64[ua + UpsertArgs.name_ptr]
                a2 = mem64[ua + UpsertArgs.name_len]
                invoke store_find_by_name
                mem64[stack + frame.old_rec] = r0

                if r0 ~= 0 then
                    t0 = mem32[r0 + RecordChunk.slot_idx]
                    mem64[stack + frame.slot] = t0
                else
                    t0 = mem32[tx + StoreTx.next_slot_snap]
                    mem64[stack + frame.slot] = t0
                end

                t0 = mem64[stack + frame.slot]
                movi @t1, STORE_MAX_SLOTS
                if t0 >=u t1 then
                    r0 = 0
                    r1 = abi0.REGI_ERR_CAP
                else
                    // Allocate new RecordChunk
                    a0 = st
                    a0 += Store.rec_pool
                    invoke slab.alloc
                    if r1 ~= 0 then
                        r0 = 0
                        r1 = abi0.REGI_ERR_OOM
                    else
                    mem64[stack + frame.new_rec] = r0
                    p = r0

                    // Initialize Chunk header (refcount = 1, byte_len = 192, CHUNK_FLAG_PUBLISHED | CHUNK_FLAG_HAS_HASH)
                    t0 = 1
                    mem32[p + abi0.Chunk.refcount] = t0:32
                    t0 = abi0.CHUNK_FLAG_PUBLISHED | abi0.CHUNK_FLAG_HAS_HASH
                    mem16[p + abi0.Chunk.flags] = t0
                    t0 = 192
                    mem32[p + abi0.Chunk.byte_len] = t0:32

                    // Pack Handle = (gen:32 << 32) | (kind:8 << 24) | slot:24
                    t0 = mem32[st + Store.next_gen]
                    t1 = t0
                    t1 += 1
                    mem32[st + Store.next_gen] = t1:32
                    t0 <<= 32
                    t1 = mem32[ua + UpsertArgs.kind]
                    t1 &= 0xFF
                    t1 <<= 24
                    t0 |= t1
                    t1 = mem64[stack + frame.slot]
                    t1 &= 0xFFFFFF
                    t0 |= t1
                    mem64[p + RecordChunk.rec + abi0.Record.handle] = t0

                    t0 = mem64[ua + UpsertArgs.payload_ptr]
                    mem64[p + RecordChunk.rec + abi0.Record.payload_ptr] = t0
                    t0 = mem16[ua + UpsertArgs.mesh_intent]
                    mem16[p + RecordChunk.rec + abi0.Record.mesh_intent] = t0
                    t0 = mem16[ua + UpsertArgs.dirty_mask]
                    mem16[p + RecordChunk.rec + abi0.Record.dirty_mask] = t0

                    // Copy any provided 16-byte BLAKE3-128 category hashes (inherit from old_rec if 0!)
                    q = mem64[stack + frame.old_rec]
                    if q ~= 0 then
                        a0 = p
                        a0 += RecordChunk.rec + abi0.Record.geo_hash
                        a1 = q
                        a1 += RecordChunk.rec + abi0.Record.geo_hash
                        a2 = 96                 // 6 x 16 bytes
                        invoke mem.copy
                    end

                    t0 = mem64[ua + UpsertArgs.geo_hash]
                    if t0 ~= 0 then
                        t1 = mem64[t0]
                        mem64[p + RecordChunk.rec + abi0.Record.geo_hash] = t1
                        t1 = mem64[t0 + 8]
                        mem64[p + RecordChunk.rec + abi0.Record.geo_hash + 8] = t1
                    end
                    t0 = mem64[ua + UpsertArgs.mat_hash]
                    if t0 ~= 0 then
                        t1 = mem64[t0]
                        mem64[p + RecordChunk.rec + abi0.Record.mat_hash] = t1
                        t1 = mem64[t0 + 8]
                        mem64[p + RecordChunk.rec + abi0.Record.mat_hash + 8] = t1
                    end
                    t0 = mem64[ua + UpsertArgs.xform_hash]
                    if t0 ~= 0 then
                        t1 = mem64[t0]
                        mem64[p + RecordChunk.rec + abi0.Record.xform_hash] = t1
                        t1 = mem64[t0 + 8]
                        mem64[p + RecordChunk.rec + abi0.Record.xform_hash + 8] = t1
                    end
                    t0 = mem64[ua + UpsertArgs.node_hash]
                    if t0 ~= 0 then
                        t1 = mem64[t0]
                        mem64[p + RecordChunk.rec + abi0.Record.node_hash] = t1
                        t1 = mem64[t0 + 8]
                        mem64[p + RecordChunk.rec + abi0.Record.node_hash + 8] = t1
                    end
                    t0 = mem64[ua + UpsertArgs.anim_hash]
                    if t0 ~= 0 then
                        t1 = mem64[t0]
                        mem64[p + RecordChunk.rec + abi0.Record.anim_hash] = t1
                        t1 = mem64[t0 + 8]
                        mem64[p + RecordChunk.rec + abi0.Record.anim_hash + 8] = t1
                    end
                    t0 = mem64[ua + UpsertArgs.sim_hash]
                    if t0 ~= 0 then
                        t1 = mem64[t0]
                        mem64[p + RecordChunk.rec + abi0.Record.sim_hash] = t1
                        t1 = mem64[t0 + 8]
                        mem64[p + RecordChunk.rec + abi0.Record.sim_hash + 8] = t1
                    end

                    // Copy name and slot_idx
                    t0 = mem64[ua + UpsertArgs.name_len]
                    mem32[p + RecordChunk.name_len] = t0:32
                    t1 = mem64[stack + frame.slot]
                    mem32[p + RecordChunk.slot_idx] = t1:32
                    a0 = p
                    a0 += RecordChunk.name
                    a1 = mem64[ua + UpsertArgs.name_ptr]
                    a2 = t0
                    invoke mem.copy

                    // Compute BLAKE3-256 Chunk.content_hash over RecordChunk[64..256] (192 bytes)
                    let a3 @ abi.arg3
                    a0 = p
                    a0 += RecordChunk.rec
                    a1 = 192
                    a2 = p
                    a2 += abi0.Chunk.content_hash
                    a3 = 32
                    invoke blake3.hash

                    // CoW-clone root TrieNode (L0) and leaf TrieNode (L1)
                    a0 = st
                    a0 += Store.trie_pool
                    invoke slab.alloc
                    if r1 ~= 0 then
                        a0 = st
                        a0 += Store.rec_pool
                        a1 = mem64[stack + frame.new_rec]
                        invoke slab.free
                        r0 = 0
                        r1 = abi0.REGI_ERR_OOM
                    else
                        mem64[stack + frame.new_root] = r0
                        p = r0
                        t0 = 1
                        mem32[p + abi0.Chunk.refcount] = t0:32

                        // Copy existing L0 entries & retain siblings
                        q = mem64[tx + StoreTx.work_root_trie]
                        if q ~= 0 then
                            a0 = p
                            a0 += TrieNode.entries
                            a1 = q
                            a1 += TrieNode.entries
                            a2 = 512
                            invoke mem.copy

                            t0 = 0
                            mem64[stack + frame.idx] = t0
                            while t0 <u 64 do
                                t1 = t0
                                t1 <<= 3
                                t1 += p
                                a0 = mem64[t1 + TrieNode.entries]
                                if a0 ~= 0 then
                                    invoke _chunk_retain
                                end
                                t0 = mem64[stack + frame.idx]
                                t0 += 1
                                mem64[stack + frame.idx] = t0
                            end
                        end

                        // Allocate new L1 leaf TrieNode
                        a0 = st
                        a0 += Store.trie_pool
                        invoke slab.alloc
                        if r1 ~= 0 then
                            // Release retained sibling L1 leaves in new_root, then free new_root & new_rec
                            p = mem64[stack + frame.new_root]
                            t0 = 0
                            mem64[stack + frame.idx] = t0
                            while t0 <u 64 do
                                t1 = t0
                                t1 <<= 3
                                t1 += p
                                a1 = mem64[t1 + TrieNode.entries]
                                if a1 ~= 0 then
                                    a0 = st
                                    a2 = 1
                                    invoke _trie_release
                                end
                                t0 = mem64[stack + frame.idx]
                                t0 += 1
                                mem64[stack + frame.idx] = t0
                            end
                            a0 = st
                            a0 += Store.trie_pool
                            a1 = p
                            invoke slab.free
                            a0 = st
                            a0 += Store.rec_pool
                            a1 = mem64[stack + frame.new_rec]
                            invoke slab.free
                            r0 = 0
                            r1 = abi0.REGI_ERR_OOM
                        else
                            mem64[stack + frame.new_leaf] = r0
                            p = r0
                            t0 = 1
                            mem32[p + abi0.Chunk.refcount] = t0:32

                            // Look up old L1 leaf in new_root
                            t0 = mem64[stack + frame.slot]
                            t0 >>= 6
                            t0 <<= 3
                            t1 = mem64[stack + frame.new_root]
                            t0 += t1
                            q = mem64[t0 + TrieNode.entries]
                            if q ~= 0 then
                                // Copy existing L1 entries & retain sibling RecordChunks
                                a0 = p
                                a0 += TrieNode.entries
                                a1 = q
                                a1 += TrieNode.entries
                                a2 = 512
                                invoke mem.copy

                                t0 = 0
                                mem64[stack + frame.idx] = t0
                                while t0 <u 64 do
                                    t1 = t0
                                    t1 <<= 3
                                    t1 += p
                                    a0 = mem64[t1 + TrieNode.entries]
                                    if a0 ~= 0 then
                                        invoke _chunk_retain
                                    end
                                    t0 = mem64[stack + frame.idx]
                                    t0 += 1
                                    mem64[stack + frame.idx] = t0
                                end

                                // Release our extra ref to the replaced old leaf q
                                a0 = st
                                a1 = q
                                a2 = 1
                                invoke _trie_release
                            end

                            // Install new_rec into new_leaf[slot & 63], releasing replaced entry if any
                            t0 = mem64[stack + frame.slot]
                            t0 &= 63
                            t0 <<= 3
                            t0 += p
                            q = mem64[t0 + TrieNode.entries]
                            if q ~= 0 then
                                a0 = q
                                a1 = 1
                                invoke atom.atomic_fetch_sub_u32
                                if r0 == 1 then
                                    a0 = st
                                    a1 = q
                                    a2 = 2
                                    invoke _reclaim_push
                                end
                            end
                            t0 = mem64[stack + frame.slot]
                            t0 &= 63
                            t0 <<= 3
                            t0 += p
                            t1 = mem64[stack + frame.new_rec]
                            mem64[t0 + TrieNode.entries] = t1

                            // Install new_leaf into new_root[slot >> 6]
                            t0 = mem64[stack + frame.slot]
                            t0 >>= 6
                            t0 <<= 3
                            t1 = mem64[stack + frame.new_root]
                            t0 += t1
                            mem64[t0 + TrieNode.entries] = p

                            // Swap tx.work_root_trie -> new_root (releasing old working root)
                            a1 = mem64[tx + StoreTx.work_root_trie]
                            t0 = mem64[stack + frame.new_root]
                            mem64[tx + StoreTx.work_root_trie] = t0
                            if a1 ~= 0 then
                                a0 = st
                                a2 = 0
                                invoke _trie_release
                            end

                            // Commit tx-local slot & record count increments for newly inserted records
                            t0 = mem64[stack + frame.old_rec]
                            if t0 == 0 then
                                t1 = mem32[tx + StoreTx.next_slot_snap]
                                t1 += 1
                                mem32[tx + StoreTx.next_slot_snap] = t1:32
                                t1 = mem32[tx + StoreTx.record_count]
                                t1 += 1
                                mem32[tx + StoreTx.record_count] = t1:32
                            end

                            r0 = mem64[stack + frame.new_rec]
                            r1 = abi0.REGI_OK
                        end
                    end
                end
                end
            end
        end
        ret
    end

// store_tx_commit(arg0=*Store, arg1=*StoreTx) -> (ret0=*Revision, ret1=status)
// Validates CAS against Store.head_rev, computes BLAKE3-256 scene_hash, publishes atomically via Seqlock.
align 4
store_tx_commit:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(i0: u64, i1: u64, b3ctx: u8[1920]), align 16
            let st @ abi.s0, tx @ abi.s1, nrev @ abi.s2, leaf @ abi.s3
            st = a0
            tx = a1

            t0 = mem32[tx + StoreTx.active]
            if t0 == 0 then
                r0 = 0
                r1 = abi0.REGI_ERR_INVAL
            else
                // Stale-base conflict check against current head_rev
                t0 = mem64[st + Store.head_rev]
                t1 = mem64[tx + StoreTx.base_rev_ptr]
                if t0 ~= t1 then
                    r0 = 0
                    r1 = abi0.REGI_ERR_CONFLICT
                else
                    // Evict oldest revision if history ring slot is occupied
                    t0 = mem64[st + Store.next_rev_id]
                    t0 &= 255
                    t0 <<= 3
                    t1 = mem64[st + Store.rev_history]
                    t0 += t1
                    a1 = mem64[t0]
                    if a1 ~= 0 then
                        t1 = 0
                        mem64[t0] = t1
                        a0 = st
                        invoke store_rev_release
                        a0 = st
                        a1 = mem64[st + Store.reclaim_epoch]
                        invoke store_reclaim_drain
                    end

                    // Allocate new Revision
                    a0 = st
                    a0 += Store.rev_pool
                    invoke slab.alloc
                    if r1 ~= 0 then
                        r0 = 0
                        r1 = abi0.REGI_ERR_OOM
                    else
                        nrev = r0
                        t0 = mem64[st + Store.next_rev_id]
                        mem64[nrev + abi0.Revision.revision_id] = t0
                        t1 = t0
                        t1 += 1
                        mem64[st + Store.next_rev_id] = t1

                        t1 = mem64[tx + StoreTx.base_rev_id]
                        mem64[nrev + abi0.Revision.parent_revision] = t1

                        // Transfer working trie ownership to nrev
                        t1 = mem64[tx + StoreTx.work_root_trie]
                        mem64[nrev + abi0.Revision.root_trie_ptr] = t1
                        t1 = mem32[tx + StoreTx.record_count]
                        mem32[nrev + abi0.Revision.record_count] = t1:32
                        t1 = 1
                        mem32[nrev + abi0.Revision.refcount] = t1:32

                        // Compute deterministic BLAKE3-256 scene Merkle root over ordered active RecordChunks
                        addr_stack @a0, frame.b3ctx
                        invoke blake3.init

                        t0 = mem64[nrev + abi0.Revision.root_trie_ptr]
                        if t0 ~= 0 then
                            t0 = 0
                            mem64[stack + frame.i0] = t0
                            while t0 <u 64 do
                                t1 = t0
                                t1 <<= 3
                                a0 = mem64[nrev + abi0.Revision.root_trie_ptr]
                                t1 += a0
                                leaf = mem64[t1 + TrieNode.entries]
                                if leaf ~= 0 then
                                    t1 = 0
                                    mem64[stack + frame.i1] = t1
                                    while t1 <u 64 do
                                        a1 = t1
                                        a1 <<= 3
                                        a1 += leaf
                                        a1 = mem64[a1 + TrieNode.entries]
                                        if a1 ~= 0 then
                                            a1 += abi0.Chunk.content_hash
                                            addr_stack @a0, frame.b3ctx
                                            a2 = 32
                                            invoke blake3.update
                                        end
                                        t1 = mem64[stack + frame.i1]
                                        t1 += 1
                                        mem64[stack + frame.i1] = t1
                                    end
                                end
                                t0 = mem64[stack + frame.i0]
                                t0 += 1
                                mem64[stack + frame.i0] = t0
                            end
                        end

                        addr_stack @a0, frame.b3ctx
                        a1 = nrev
                        a1 += abi0.Revision.scene_hash
                        a2 = 32
                        invoke blake3.finish

                        // Record in history ring (modulo STORE_MAX_REVS = 256)
                        t0 = mem64[nrev + abi0.Revision.revision_id]
                        t0 &= 255
                        t0 <<= 3
                        a0 = mem64[st + Store.rev_history]
                        t0 += a0
                        mem64[t0] = nrev

                        // Publish committed slot high-water mark & new head atomically under Seqlock
                        t0 = mem32[tx + StoreTx.next_slot_snap]
                        mem32[st + Store.next_slot] = t0:32

                        a0 = st
                        invoke seqlock.write_begin
                        mem64[st + Store.head_rev] = nrev
                        a0 = st
                        invoke seqlock.write_end

                        // Advance global EBR epoch & release tx's base_rev pin
                        t0 = mem64[st + Store.reclaim_epoch]
                        t0 += 1
                        mem64[st + Store.reclaim_epoch] = t0

                        a1 = mem64[tx + StoreTx.base_rev_ptr]
                        a0 = st
                        invoke store_rev_release

                        t0 = 0
                        mem64[tx + StoreTx.work_root_trie] = t0
                        mem64[tx + StoreTx.base_rev_ptr] = t0
                        mem32[tx + StoreTx.active] = t0:32

                        r0 = nrev
                        r1 = abi0.REGI_OK
                    end
                end
            end
        end
        ret
    end

// store_restore_rev(arg0=*Store, arg1=target_rev_id) -> (ret0=*Revision, ret1=status)
// O(1) non-destructive undo/restore: creates a NEW monotonic Revision sharing target_rev's trie root & scene_hash!
align 4
store_restore_rev:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(trie_p: u64, rcnt: u64, shash: u8[32]), align 16
            let st @ abi.s0, trev @ abi.s1, nrev @ abi.s2
            st = a0

            invoke store_rev_by_id
            if r0 == 0 then
                r0 = 0
                r1 = abi0.REGI_ERR_INVAL
            else
                trev = r0
                // Snapshot & retain target revision's fields before ring eviction (in case trev is the evicted slot!)
                t0 = mem64[trev + abi0.Revision.root_trie_ptr]
                mem64[stack + frame.trie_p] = t0
                a0 = t0
                invoke _chunk_retain

                t0 = mem32[trev + abi0.Revision.record_count]
                mem64[stack + frame.rcnt] = t0

                addr_stack @a0, frame.shash
                a1 = trev
                a1 += abi0.Revision.scene_hash
                a2 = 32
                invoke mem.copy

                // Evict oldest revision if history ring slot is occupied
                t0 = mem64[st + Store.next_rev_id]
                t0 &= 255
                t0 <<= 3
                t1 = mem64[st + Store.rev_history]
                t0 += t1
                a1 = mem64[t0]
                if a1 ~= 0 then
                    t1 = 0
                    mem64[t0] = t1
                    a0 = st
                    invoke store_rev_release
                    a0 = st
                    a1 = mem64[st + Store.reclaim_epoch]
                    invoke store_reclaim_drain
                end

                a0 = st
                a0 += Store.rev_pool
                invoke slab.alloc
                if r1 ~= 0 then
                    a1 = mem64[stack + frame.trie_p]
                    if a1 ~= 0 then
                        a0 = st
                        a2 = 0
                        invoke _trie_release
                    end
                    r0 = 0
                    r1 = abi0.REGI_ERR_OOM
                else
                    nrev = r0
                    t0 = mem64[st + Store.next_rev_id]
                    mem64[nrev + abi0.Revision.revision_id] = t0
                    t1 = t0
                    t1 += 1
                    mem64[st + Store.next_rev_id] = t1

                    t0 = mem64[st + Store.head_rev]
                    t1 = mem64[t0 + abi0.Revision.revision_id]
                    mem64[nrev + abi0.Revision.parent_revision] = t1

                    // O(1) structural sharing of historical root trie!
                    t0 = mem64[stack + frame.trie_p]
                    mem64[nrev + abi0.Revision.root_trie_ptr] = t0
                    t0 = mem64[stack + frame.rcnt]
                    mem32[nrev + abi0.Revision.record_count] = t0:32
                    t0 = 1
                    mem32[nrev + abi0.Revision.refcount] = t0:32

                    // Copy identical scene_hash (32 bytes)
                    a0 = nrev
                    a0 += abi0.Revision.scene_hash
                    addr_stack @a1, frame.shash
                    a2 = 32
                    invoke mem.copy

                    // Record in history ring & publish under Seqlock
                    t0 = mem64[nrev + abi0.Revision.revision_id]
                    t0 &= 255
                    t0 <<= 3
                    a0 = mem64[st + Store.rev_history]
                    t0 += a0
                    mem64[t0] = nrev

                    a0 = st
                    invoke seqlock.write_begin
                    mem64[st + Store.head_rev] = nrev
                    a0 = st
                    invoke seqlock.write_end

                    t0 = mem64[st + Store.reclaim_epoch]
                    t0 += 1
                    mem64[st + Store.reclaim_epoch] = t0

                    r0 = nrev
                    r1 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// store_reclaim_drain(arg0=*Store, arg1=safe_epoch) -> ret0=freed_count
// Frees all deferred EBR items whose retire_ep <= safe_epoch back to their SlabPools.
align 4
store_reclaim_drain:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let st @ abi.s0, safe_ep @ abi.s1, i @ abi.s2, keep @ abi.s3, freed @ abi.s4
            st = a0
            safe_ep = a1
            i = 0
            keep = 0
            freed = 0

            t0 = mem32[st + Store.reclaim_len]
            while i <u t0 do
                t1 = i
                t1 <<= 5
                a0 = mem64[st + Store.reclaim_buf]
                t1 += a0
                a0 = mem64[t1 + ReclaimEntry.retire_ep]
                if a0 <=u safe_ep then
                    a1 = mem64[t1 + ReclaimEntry.ptr]
                    a0 = mem32[t1 + ReclaimEntry.pool_kind]
                    if a0 == 0 then
                        a0 = st
                        a0 += Store.rev_pool
                    elseif a0 == 1 then
                        a0 = st
                        a0 += Store.trie_pool
                    else
                        a0 = st
                        a0 += Store.rec_pool
                    end
                    invoke slab.free
                    freed += 1
                else
                    // Compact live entry into slot `keep`
                    if keep ~= i then
                        a0 = keep
                        a0 <<= 5
                        a1 = mem64[st + Store.reclaim_buf]
                        a0 += a1
                        a1 = mem64[t1 + ReclaimEntry.ptr]
                        mem64[a0 + ReclaimEntry.ptr] = a1
                        a1 = mem32[t1 + ReclaimEntry.pool_kind]
                        mem32[a0 + ReclaimEntry.pool_kind] = a1:32
                        a1 = mem64[t1 + ReclaimEntry.retire_ep]
                        mem64[a0 + ReclaimEntry.retire_ep] = a1
                    end
                    keep += 1
                end
                i += 1
                t0 = mem32[st + Store.reclaim_len]
            end
            mem32[st + Store.reclaim_len] = keep:32
            r0 = freed
        end
        ret
    end

end
