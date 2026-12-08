// src/l2_core/eval_graph.asm — Layer 2: Iterative Acyclic Dependency Graph (Kahn Topo Sort + Dirty Propagation)
// Dependencies: src/l0_abi/core.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64, zero recursion!)

import "src/l0_abi/core.asm" as abi0
import "std/mem.asm" as mem

if_arch x86
    bits 64
end

EG_MAX_NODES   = 256
EG_MAX_EDGES   = 1024

// Orthogonal 6-category dirty mask (mirrors Record's 6 BLAKE3-128 change hashes!)
EG_DIRTY_GEO   = 1 << 0
EG_DIRTY_MAT   = 1 << 1
EG_DIRTY_XFORM = 1 << 2
EG_DIRTY_NODE  = 1 << 3
EG_DIRTY_ANIM  = 1 << 4
EG_DIRTY_SIM   = 1 << 5
EG_DIRTY_ALL   = 0x3F

// Directed dependency edge: src -> dst filtered by dirty mask (16 bytes)
struct EgEdge, layout=c
    src:  u32                           // +0  producer node index
    dst:  u32                           // +4  consumer node index
    mask: u32                           // +8  EG_DIRTY_* categories propagated across this edge
    next: u32                           // +12 working adjacency linked-list next edge index (0xFFFFFFFF = end)
end
assert EgEdge.SIZE == 16

// Caller-owned EvalGraph workspace (22,568 bytes; zero heap, zero globals!)
struct EvalGraph, layout=c
    node_count: u32                     // +0
    edge_count: u32                     // +4
    handles:    u64[256]                // +8     2048 B: Record Handle per node
    dirty:      u32[256]                // +2056  1024 B: current dirty mask per node
    indeg:      u32[256]                // +3080  1024 B: working Kahn in-degree scratch
    queue:      u32[256]                // +4104  1024 B: working Kahn FIFO queue
    head:       u32[256]                // +5128  1024 B: working O(V+E) adjacency list head per node
    edges:      u8[16384]               // +6152  1024 * 16 B EgEdge array
    _pad:       u8[32]                  // +22536..22567
end
assert EvalGraph.SIZE == 22568
assert EvalGraph.edges == 6152

// ---- Contracts ----

contract eg_init
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract eg_add_node
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract eg_add_edge
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract eg_mark_dirty
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract eg_clear_dirty
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract eg_schedule
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

region text

// eg_init(arg0=*EvalGraph)
align 4
eg_init:
    do
        let a1 @ abi.arg1
        frame save abi.lr, align 16
            movi @a1, EvalGraph.SIZE
            invoke mem.zero
        end
        ret
    end

// eg_add_node(arg0=*EvalGraph, arg1=handle_u64, arg2=initial_dirty_u32) -> ret0=node_idx or -1
align 4
eg_add_node:
    do
        let eg @ abi.arg0, h @ abi.arg1, dm @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = mem32[eg + EvalGraph.node_count]
        if t0 >=u EG_MAX_NODES then
            r0 = -1
        else
            t1 = t0
            t1 <<= 3
            t1 += eg
            mem64[t1 + EvalGraph.handles] = h

            t1 = t0
            t1 <<= 2
            t1 += eg
            mem32[t1 + EvalGraph.dirty] = dm:32

            t1 = t0
            t1 += 1
            mem32[eg + EvalGraph.node_count] = t1:32
            r0 = t0
        end
        ret
    end

// eg_add_edge(arg0=*EvalGraph, arg1=src_idx, arg2=dst_idx, arg3=mask_u32) -> ret0=REGI_OK / REGI_ERR_INVAL / REGI_ERR_CYCLE / REGI_ERR_CAP
align 4
eg_add_edge:
    do
        let eg @ abi.arg0, src @ abi.arg1, dst @ abi.arg2, msk @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = mem32[eg + EvalGraph.node_count]
        if src >=u t0 then
            r0 = abi0.REGI_ERR_INVAL
        elseif dst >=u t0 then
            r0 = abi0.REGI_ERR_INVAL
        elseif src == dst then
            r0 = abi0.REGI_ERR_CYCLE
        else
            t0 = mem32[eg + EvalGraph.edge_count]
            movi @t1, EG_MAX_EDGES
            if t0 >=u t1 then
                r0 = abi0.REGI_ERR_CAP
            else
                t1 = t0
                t1 <<= 4                        // * 16 B (EgEdge.SIZE)
                t1 += eg
                mem32[t1 + EvalGraph.edges + EgEdge.src] = src:32
                mem32[t1 + EvalGraph.edges + EgEdge.dst] = dst:32
                mem32[t1 + EvalGraph.edges + EgEdge.mask] = msk:32
                t0 += 1
                mem32[eg + EvalGraph.edge_count] = t0:32
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// eg_mark_dirty(arg0=*EvalGraph, arg1=node_idx, arg2=mask_u32)
align 4
eg_mark_dirty:
    do
        let eg @ abi.arg0, idx @ abi.arg1, msk @ abi.arg2
        let t0 @ abi.t0, t1 @ abi.t1
        t0 = mem32[eg + EvalGraph.node_count]
        if idx <u t0 then
            t1 = idx
            t1 <<= 2
            t1 += eg
            t0 = mem32[t1 + EvalGraph.dirty]
            t0 |= msk
            mem32[t1 + EvalGraph.dirty] = t0:32
        end
        ret
    end

// eg_clear_dirty(arg0=*EvalGraph)
align 4
eg_clear_dirty:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0
        frame save abi.lr, align 16
            movi @t0, EvalGraph.dirty
            a0 += t0
            movi @a1, 1024
            invoke mem.zero
        end
        ret
    end

// eg_schedule(arg0=*EvalGraph, arg1=*u32 out_order, arg2=*u32 out_dirty_or_0) -> (ret0=count, ret1=REGI_OK|REGI_ERR_CYCLE)
// Iterative O(V+E) Kahn's topological sort with deterministic ascending node order and edge-masked dirty propagation.
align 4
eg_schedule:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ncnt: u64, ecnt: u64, qh: u64, qt: u64, out_n: u64, cur: u64), align 16
            let eg @ abi.s0, out_ord @ abi.s1, out_dir @ abi.s2, i @ abi.s3
            eg = a0
            out_ord = a1
            out_dir = a2

            t0 = mem32[eg + EvalGraph.node_count]
            mem64[stack + frame.ncnt] = t0
            t1 = mem32[eg + EvalGraph.edge_count]
            mem64[stack + frame.ecnt] = t1

            // 1. Zero working indeg[0..255] and initialize head[0..255] = 0xFFFFFFFF (-1)
            a0 = eg
            movi @t0, EvalGraph.indeg
            a0 += t0
            movi @a1, 1024
            invoke mem.zero

            a0 = eg
            movi @t0, EvalGraph.head
            a0 += t0
            a1 = 0xFF
            movi @a2, 1024
            invoke mem.set

            // 2. Count in-degree and build O(V+E) linked-edge adjacency list in descending edge order
            //    (so head[u] iterates outgoing edges in ascending edge index order!)
            i = mem64[stack + frame.ecnt]
            while i >u 0 do
                i -= 1
                t0 = i
                t0 <<= 4
                t0 += eg
                a0 = mem32[t0 + EvalGraph.edges + EgEdge.dst]
                a0 <<= 2
                a0 += eg
                a1 = mem32[a0 + EvalGraph.indeg]
                a1 += 1
                mem32[a0 + EvalGraph.indeg] = a1:32

                a0 = mem32[t0 + EvalGraph.edges + EgEdge.src]
                a0 <<= 2
                a0 += eg
                a1 = mem32[a0 + EvalGraph.head]
                mem32[t0 + EvalGraph.edges + EgEdge.next] = a1:32
                mem32[a0 + EvalGraph.head] = i:32
            end

            // 3. Seed FIFO queue with all zero-indegree nodes in ascending index order
            t0 = 0
            mem64[stack + frame.qh] = t0
            mem64[stack + frame.qt] = t0
            mem64[stack + frame.out_n] = t0

            i = 0
            t1 = mem64[stack + frame.ncnt]
            while i <u t1 do
                t0 = i
                t0 <<= 2
                t0 += eg
                a0 = mem32[t0 + EvalGraph.indeg]
                if a0 == 0 then
                    a1 = mem64[stack + frame.qt]
                    a2 = a1
                    a2 <<= 2
                    a2 += eg
                    mem32[a2 + EvalGraph.queue] = i:32
                    a1 += 1
                    mem64[stack + frame.qt] = a1
                end
                i += 1
            end

            // 4. Kahn BFS: pop u, emit to out_order, propagate dirty masks along outgoing adjacency list!
            t0 = mem64[stack + frame.qh]
            t1 = mem64[stack + frame.qt]
            while t0 <u t1 do
                a0 = t0
                a0 <<= 2
                a0 += eg
                a1 = mem32[a0 + EvalGraph.queue]
                mem64[stack + frame.cur] = a1
                t0 += 1
                mem64[stack + frame.qh] = t0

                // Emit u to out_ord[out_n]
                a2 = mem64[stack + frame.out_n]
                if out_ord ~= 0 then
                    t0 = a2
                    t0 <<= 2
                    mem32[out_ord + t0] = a1:32
                end
                if out_dir ~= 0 then
                    t0 = a1
                    t0 <<= 2
                    t0 += eg
                    t1 = mem32[t0 + EvalGraph.dirty]
                    t0 = a2
                    t0 <<= 2
                    mem32[out_dir + t0] = t1:32
                end
                a2 += 1
                mem64[stack + frame.out_n] = a2

                // Walk outgoing adjacency list head[cur] -> next in O(outdeg(u))
                a1 = mem64[stack + frame.cur]
                t0 = a1
                t0 <<= 2
                t0 += eg
                i = mem32[t0 + EvalGraph.head]
                movi @t1, 0xFFFFFFFF
                while i ~= t1 do
                    t0 = i
                    t0 <<= 4
                    t0 += eg
                    // Advance i to next edge now, saving edge ptr in a2? No, read next at end!
                    // Propagate (dirty[u] & edge.mask) into dirty[dst]
                    a2 = mem32[t0 + EvalGraph.edges + EgEdge.mask]
                    a0 = mem64[stack + frame.cur]
                    a0 <<= 2
                    a0 += eg
                    a0 = mem32[a0 + EvalGraph.dirty]
                    a0 &= a2

                    a1 = mem32[t0 + EvalGraph.edges + EgEdge.dst]
                    i = mem32[t0 + EvalGraph.edges + EgEdge.next]

                    t0 = a1
                    t0 <<= 2
                    t0 += eg
                    a2 = mem32[t0 + EvalGraph.dirty]
                    a2 |= a0
                    mem32[t0 + EvalGraph.dirty] = a2:32

                    // Decrement indeg[dst]; if 0, push onto queue
                    a2 = mem32[t0 + EvalGraph.indeg]
                    if a2 >u 0 then
                        a2 -= 1
                        mem32[t0 + EvalGraph.indeg] = a2:32
                        if a2 == 0 then
                            a0 = mem64[stack + frame.qt]
                            t0 = a0
                            t0 <<= 2
                            t0 += eg
                            mem32[t0 + EvalGraph.queue] = a1:32
                            a0 += 1
                            mem64[stack + frame.qt] = a0
                        end
                    end
                    movi @t1, 0xFFFFFFFF
                end

                t0 = mem64[stack + frame.qh]
                t1 = mem64[stack + frame.qt]
            end

            // 5. Cycle check: out_n must equal node_count!
            t0 = mem64[stack + frame.out_n]
            t1 = mem64[stack + frame.ncnt]
            if t0 ~= t1 then
                r0 = 0
                r1 = abi0.REGI_ERR_CYCLE
            else
                r0 = t0
                r1 = abi0.REGI_OK
            end
        end
        ret
    end

end
