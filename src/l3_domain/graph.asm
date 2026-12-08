// src/l3_domain/graph.asm — Layer 3: Unified Demand-Evaluated Acyclic Graph Engine (geo / shader / comp / tex)
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,eval_graph}.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64, zero recursion!)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/eval_graph.asm" as eg
import "std/mem.asm" as mem

if_arch x86
    bits 64
end

NG_MAX_NODES    = 64
NG_MAX_LINKS    = 128
NG_F64_DIV_EPS  = 0x3D719799812DEA11    // +1e-12
NG_F64_NDIV_EPS = 0xBD719799812DEA11    // -1e-12

// Graph domains
NG_DOM_GEO      = 0
NG_DOM_SHADER   = 1
NG_DOM_COMP     = 2
NG_DOM_TEX      = 3

// Node opcodes
GN_CONST        = 1                     // out = p0
GN_INPUT        = 2                     // out = external batch input x
GN_ADD          = 3                     // in0 + in1
GN_SUB          = 4                     // in0 - in1
GN_MUL          = 5                     // in0 * in1
GN_DIV          = 6                     // in0 / max(|in1|, eps)
GN_MIN          = 7
GN_MAX          = 8
GN_SIN          = 9
GN_COS          = 10
GN_ABS          = 11
GN_CLAMP        = 12                    // clamp(in0, p0, p1)
GN_MIX          = 13                    // lerp(in0, in1, in2)
GN_OUTPUT       = 14                    // passes in0 through

// Node descriptor (64 bytes = 1 cache line)
struct GraphNode, layout=c
    op:         u32                     // +0   GN_*
    eval_flag:  u32                     // +4   1 if evaluated in last demand pass
    in0:        i32                     // +8   producer node idx or -1
    in1:        i32                     // +12  producer node idx or -1
    in2:        i32                     // +16  producer node idx or -1
    _pad0:      u32                     // +20
    p0:         u64                     // +24  f64 inline param 0
    p1:         u64                     // +32  f64 inline param 1
    out_val:    u64                     // +40  cached f64 result
    eval_epoch: u64                     // +48  monotonic evaluation counter
    _reserved:  u64                     // +56..63
end
assert GraphNode.SIZE == 64

// Caller-owned NodeGraph (4,160 bytes)
struct NodeGraph, layout=c
    domain:     u32                     // +0   NG_DOM_*
    node_count: u32                     // +4
    epoch:      u64                     // +8
    _pad:       u64[6]                  // +16..63
    nodes:      u8[4096]                // +64  64 * 64 B GraphNode array
end
assert NodeGraph.SIZE == 4160

// ---- Contracts ----

contract ng_init
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract ng_add_node
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.arg1, abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract ng_link
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

// ng_eval_demand(arg0=*NodeGraph, arg1=out_node_idx, arg2=ext_input_f64, arg3=*eg.EvalGraph scratch)
//   -> (ret0=f64_bits, ret1=eval_count_or_err)
contract ng_eval_demand
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

// ng_eval_batch_f64(arg0=*NodeGraph, arg1=out_node_idx, arg2=*u64 in_f64, arg3=*u64 out_f64, arg4=count, arg5=*eg.EvalGraph scratch) -> ret0=REGI_OK|err
contract ng_eval_batch_f64
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

// _ng_compile_demand(arg0=*NodeGraph, arg1=out_idx, arg2=*eg.EvalGraph scratch, arg3=*u32 out_active_ord)
//   -> (ret0=active_count, ret1=REGI_OK|err)
contract _ng_compile_demand
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// _ng_exec_schedule(arg0=*NodeGraph, arg1=out_idx, arg2=ext_x, arg3=*u32 active_ord, arg4=active_count)
//   -> (ret0=val_f64, ret1=eval_count)
contract _ng_exec_schedule
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

region text

// ng_init(arg0=*NodeGraph, arg1=domain)
align 4
ng_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        frame save abi.lr, abi.s0, abi.s1, align 16
            let ng @ abi.s0, dom @ abi.s1
            ng = a0
            dom = a1
            movi @a1, NodeGraph.SIZE
            invoke mem.zero
            mem32[ng + NodeGraph.domain] = dom:32
        end
        ret
    end

// ng_add_node(arg0=*NodeGraph, arg1=op, arg2=p0_f64, arg3=p1_f64) -> ret0=node_idx or -1
align 4
ng_add_node:
    do
        let ng @ abi.arg0, op @ abi.arg1, p0 @ abi.arg2, p1 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = mem32[ng + NodeGraph.node_count]
        if t0 >=u NG_MAX_NODES then
            r0 = -1
        else
            t1 = t0
            t1 <<= 6                            // * 64 B
            t1 += ng
            mem32[t1 + NodeGraph.nodes + GraphNode.op] = op:32
            mem64[t1 + NodeGraph.nodes + GraphNode.p0] = p0
            mem64[t1 + NodeGraph.nodes + GraphNode.p1] = p1
            op = -1
            mem32[t1 + NodeGraph.nodes + GraphNode.in0] = op:32
            mem32[t1 + NodeGraph.nodes + GraphNode.in1] = op:32
            mem32[t1 + NodeGraph.nodes + GraphNode.in2] = op:32
            t1 = t0
            t1 += 1
            mem32[ng + NodeGraph.node_count] = t1:32
            r0 = t0
        end
        ret
    end

// ng_link(arg0=*NodeGraph, arg1=src_idx, arg2=dst_idx, arg3=dst_slot 0|1|2) -> ret0=REGI_OK|err
align 4
ng_link:
    do
        let ng @ abi.arg0, src @ abi.arg1, dst @ abi.arg2, slot @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = mem32[ng + NodeGraph.node_count]
        if src >=u t0 then
            r0 = abi0.REGI_ERR_INVAL
        elseif dst >=u t0 then
            r0 = abi0.REGI_ERR_INVAL
        elseif src == dst then
            r0 = abi0.REGI_ERR_CYCLE
        elseif slot >u 2 then
            r0 = abi0.REGI_ERR_INVAL
        else
            t1 = dst
            t1 <<= 6
            t1 += ng
            if slot == 0 then
                mem32[t1 + NodeGraph.nodes + GraphNode.in0] = src:32
            elseif slot == 1 then
                mem32[t1 + NodeGraph.nodes + GraphNode.in1] = src:32
            else
                mem32[t1 + NodeGraph.nodes + GraphNode.in2] = src:32
            end
            r0 = abi0.REGI_OK
        end
        ret
    end

// _ng_compile_demand(arg0=*NodeGraph, arg1=out_idx, arg2=*eg.EvalGraph scratch, arg3=*u32 out_active_ord)
//   -> (ret0=active_count, ret1=REGI_OK|err)
// Marks ONLY ancestors reachable backward from out_idx, schedules via Kahn EvalGraph (rejecting cycles!),
// and compacts the reachable schedule into out_active_ord.
align 4
_ng_compile_demand:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(reach: u8[64], q: u32[64], ord: u32[64], out_i: u64, ncnt: u64, qh: u64, qt: u64, out_ord: u64, acnt: u64), align 16
            let ng @ abi.s0, g @ abi.s1, i @ abi.s2, np @ abi.s3
            ng = a0
            mem64[stack + frame.out_i] = a1
            g = a2
            mem64[stack + frame.out_ord] = a3

            t0 = mem32[ng + NodeGraph.node_count]
            mem64[stack + frame.ncnt] = t0
            if a1 >=u t0 then
                r0 = 0
                r1 = abi0.REGI_ERR_INVAL
            else
                // 1. Backward BFS from out_idx to mark reachable ancestors only!
                addr_stack @a0, frame.reach
                a1 = 64
                invoke mem.zero

                t0 = mem64[stack + frame.out_i]
                addr_stack @a0, frame.reach
                t1 = 1
                mem8[a0 + t0] = t1
                addr_stack @a0, frame.q
                mem32[a0] = t0:32
                t0 = 0
                mem64[stack + frame.qh] = t0
                t0 = 1
                mem64[stack + frame.qt] = t0

                t0 = mem64[stack + frame.qh]
                t1 = mem64[stack + frame.qt]
                while t0 <u t1 do
                    addr_stack @a0, frame.q
                    a1 = t0
                    a1 <<= 2
                    a1 = mem32[a0 + a1]
                    t0 += 1
                    mem64[stack + frame.qh] = t0

                    np = a1
                    np <<= 6
                    np += ng
                    np += NodeGraph.nodes

                    // Check in0, in1, in2
                    i = 0
                    while i <u 3 do
                        a0 = i
                        a0 <<= 2
                        a0 += np
                        a1 = mem32[a0 + GraphNode.in0]
                        if a1 <u NG_MAX_NODES then
                            addr_stack @a2, frame.reach
                            t0 = mem8[a2 + a1]
                            if t0 == 0 then
                                t0 = 1
                                mem8[a2 + a1] = t0
                                t1 = mem64[stack + frame.qt]
                                a0 = t1
                                a0 <<= 2
                                addr_stack @a2, frame.q
                                mem32[a2 + a0] = a1:32
                                t1 += 1
                                mem64[stack + frame.qt] = t1
                            end
                        end
                        i += 1
                    end

                    t0 = mem64[stack + frame.qh]
                    t1 = mem64[stack + frame.qt]
                end

                // 2. Build EvalGraph over all nodes & run Kahn topological sort (catches cycles!)
                a0 = g
                invoke eg.eg_init
                i = 0
                t1 = mem64[stack + frame.ncnt]
                while i <u t1 do
                    // Clear eval_flag on every node
                    np = i
                    np <<= 6
                    np += ng
                    t0 = 0
                    mem32[np + NodeGraph.nodes + GraphNode.eval_flag] = t0:32
                    a0 = g
                    a1 = i
                    a2 = eg.EG_DIRTY_NODE
                    invoke eg.eg_add_node
                    i += 1
                    t1 = mem64[stack + frame.ncnt]
                end

                i = 0
                t1 = mem64[stack + frame.ncnt]
                while i <u t1 do
                    np = i
                    np <<= 6
                    np += ng
                    np += NodeGraph.nodes

                    a1 = mem32[np + GraphNode.in0]
                    if a1 <u NG_MAX_NODES then
                        a0 = g
                        a2 = i
                        a3 = eg.EG_DIRTY_NODE
                        invoke eg.eg_add_edge
                    end
                    a1 = mem32[np + GraphNode.in1]
                    if a1 <u NG_MAX_NODES then
                        a0 = g
                        a2 = i
                        a3 = eg.EG_DIRTY_NODE
                        invoke eg.eg_add_edge
                    end
                    a1 = mem32[np + GraphNode.in2]
                    if a1 <u NG_MAX_NODES then
                        a0 = g
                        a2 = i
                        a3 = eg.EG_DIRTY_NODE
                        invoke eg.eg_add_edge
                    end
                    i += 1
                    t1 = mem64[stack + frame.ncnt]
                end

                a0 = g
                addr_stack @a1, frame.ord
                a2 = 0
                invoke eg.eg_schedule
                if r1 ~= abi0.REGI_OK then
                    r0 = 0
                else
                    // Compact ONLY reachable nodes into out_active_ord in Kahn topological order
                    t0 = 0
                    mem64[stack + frame.acnt] = t0
                    i = 0
                    t1 = mem64[stack + frame.ncnt]
                    while i <u t1 do
                        a0 = i
                        a0 <<= 2
                        addr_stack @a1, frame.ord
                        a2 = mem32[a1 + a0]
                        addr_stack @a0, frame.reach
                        t0 = mem8[a0 + a2]
                        if t0 ~= 0 then
                            t0 = mem64[stack + frame.acnt]
                            a0 = t0
                            a0 <<= 2
                            a1 = mem64[stack + frame.out_ord]
                            mem32[a1 + a0] = a2:32
                            t0 += 1
                            mem64[stack + frame.acnt] = t0
                        end
                        i += 1
                        t1 = mem64[stack + frame.ncnt]
                    end
                    r0 = mem64[stack + frame.acnt]
                    r1 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// _ng_exec_schedule(arg0=*NodeGraph, arg1=out_idx, arg2=ext_x, arg3=*u32 active_ord, arg4=active_count)
//   -> (ret0=val_f64, ret1=eval_count)
align 4
_ng_exec_schedule:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(out_i: u64, ext_x: u64, acnt: u64, va: u64, vb: u64, vc: u64), align 16
            let ng @ abi.s0, aord @ abi.s1, i @ abi.s2, np @ abi.s3
            ng = a0
            mem64[stack + frame.out_i] = a1
            mem64[stack + frame.ext_x] = a2
            aord = a3
            mem64[stack + frame.acnt] = a4

            i = 0
            t1 = mem64[stack + frame.acnt]
            while i <u t1 do
                a0 = i
                a0 <<= 2
                a2 = mem32[aord + a0]
                np = a2
                np <<= 6
                np += ng
                np += NodeGraph.nodes

                // Fetch in0, in1, in2 cached values (default 0.0)
                t0 = 0
                mem64[stack + frame.va] = t0
                mem64[stack + frame.vb] = t0
                mem64[stack + frame.vc] = t0
                a0 = mem32[np + GraphNode.in0]
                if a0 <u NG_MAX_NODES then
                    a0 <<= 6
                    a0 += ng
                    a0 = mem64[a0 + NodeGraph.nodes + GraphNode.out_val]
                    mem64[stack + frame.va] = a0
                end
                a0 = mem32[np + GraphNode.in1]
                if a0 <u NG_MAX_NODES then
                    a0 <<= 6
                    a0 += ng
                    a0 = mem64[a0 + NodeGraph.nodes + GraphNode.out_val]
                    mem64[stack + frame.vb] = a0
                end
                a0 = mem32[np + GraphNode.in2]
                if a0 <u NG_MAX_NODES then
                    a0 <<= 6
                    a0 += ng
                    a0 = mem64[a0 + NodeGraph.nodes + GraphNode.out_val]
                    mem64[stack + frame.vc] = a0
                end

                t0 = mem32[np + GraphNode.op]
                if t0 == GN_CONST then
                    r0 = mem64[np + GraphNode.p0]
                elseif t0 == GN_INPUT then
                    r0 = mem64[stack + frame.ext_x]
                elseif t0 == GN_ADD then
                    a0 = mem64[stack + frame.va]
                    a1 = mem64[stack + frame.vb]
                    invoke fm.f64_add
                elseif t0 == GN_SUB then
                    a0 = mem64[stack + frame.va]
                    a1 = mem64[stack + frame.vb]
                    invoke fm.f64_sub
                elseif t0 == GN_MUL then
                    a0 = mem64[stack + frame.va]
                    a1 = mem64[stack + frame.vb]
                    invoke fm.f64_mul
                elseif t0 == GN_DIV then
                    // Guard |in1| < 1e-12: clamp denominator magnitude to 1e-12 with preserved sign!
                    a0 = mem64[stack + frame.vb]
                    invoke fm.f64_abs
                    a0 = r0
                    movi @a1, NG_F64_DIV_EPS
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        a0 = mem64[stack + frame.vb]
                        a1 = 0
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            movi @t0, NG_F64_NDIV_EPS
                        else
                            movi @t0, NG_F64_DIV_EPS
                        end
                        mem64[stack + frame.vb] = t0
                    end
                    a0 = mem64[stack + frame.va]
                    a1 = mem64[stack + frame.vb]
                    invoke fm.f64_div
                elseif t0 == GN_MIN then
                    a0 = mem64[stack + frame.va]
                    a1 = mem64[stack + frame.vb]
                    invoke fm.f64_min
                elseif t0 == GN_MAX then
                    a0 = mem64[stack + frame.va]
                    a1 = mem64[stack + frame.vb]
                    invoke fm.f64_max
                elseif t0 == GN_SIN then
                    a0 = mem64[stack + frame.va]
                    invoke fm.f64_sin
                elseif t0 == GN_COS then
                    a0 = mem64[stack + frame.va]
                    invoke fm.f64_cos
                elseif t0 == GN_ABS then
                    a0 = mem64[stack + frame.va]
                    invoke fm.f64_abs
                elseif t0 == GN_CLAMP then
                    a0 = mem64[stack + frame.va]
                    a1 = mem64[np + GraphNode.p0]
                    invoke fm.f64_max
                    a0 = r0
                    a1 = mem64[np + GraphNode.p1]
                    invoke fm.f64_min
                elseif t0 == GN_MIX then
                    // va + vc * (vb - va)
                    a0 = mem64[stack + frame.vb]
                    a1 = mem64[stack + frame.va]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.vc]
                    invoke fm.f64_mul
                    a0 = r0
                    a1 = mem64[stack + frame.va]
                    invoke fm.f64_add
                else
                    r0 = mem64[stack + frame.va]
                end

                mem64[np + GraphNode.out_val] = r0
                t0 = 1
                mem32[np + GraphNode.eval_flag] = t0:32
                i += 1
                t1 = mem64[stack + frame.acnt]
            end

            t0 = mem64[stack + frame.out_i]
            t0 <<= 6
            t0 += ng
            r0 = mem64[t0 + NodeGraph.nodes + GraphNode.out_val]
            r1 = mem64[stack + frame.acnt]
        end
        ret
    end

// ng_eval_demand(arg0=*NodeGraph, arg1=out_idx, arg2=ext_in_f64, arg3=*eg.EvalGraph scratch) -> (ret0=val_f64, ret1=eval_count_or_err)
align 4
ng_eval_demand:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(aord: u32[64]), align 16
            let ng @ abi.s0, out_i @ abi.s1, ext_x @ abi.s2
            ng = a0
            out_i = a1
            ext_x = a2

            a0 = ng
            a1 = out_i
            a2 = a3
            addr_stack @a3, frame.aord
            invoke _ng_compile_demand
            if r1 == abi0.REGI_OK then
                a4 = r0
                a0 = ng
                a1 = out_i
                a2 = ext_x
                addr_stack @a3, frame.aord
                invoke _ng_exec_schedule
            end
        end
        ret
    end

// ng_eval_batch_f64(arg0=*NodeGraph, arg1=out_idx, arg2=*u64 in_arr, arg3=*u64 out_arr, arg4=count, arg5=*eg.EvalGraph scratch) -> ret0=REGI_OK|err
// Compiles backward BFS + Kahn topological schedule ONCE per batch, then executes it N times!
align 4
ng_eval_batch_f64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(aord: u32[64], ngp: u64, out_i: u64, g_p: u64, cnt: u64, acnt: u64), align 16
            let in_p @ abi.s0, out_p @ abi.s1, i @ abi.s2, err @ abi.s3
            mem64[stack + frame.ngp] = a0
            mem64[stack + frame.out_i] = a1
            in_p = a2
            out_p = a3
            mem64[stack + frame.cnt] = a4
            mem64[stack + frame.g_p] = a5
            err = abi0.REGI_OK

            t0 = mem64[stack + frame.cnt]
            if t0 >u 0 then
                // Hoisted ONCE per batch: backward BFS + EvalGraph Kahn topological sort!
                a0 = mem64[stack + frame.ngp]
                a1 = mem64[stack + frame.out_i]
                a2 = mem64[stack + frame.g_p]
                addr_stack @a3, frame.aord
                invoke _ng_compile_demand
                if r1 ~= abi0.REGI_OK then
                    err = r1
                else
                    mem64[stack + frame.acnt] = r0
                    i = 0
                    t0 = mem64[stack + frame.cnt]
                    while i <u t0 do
                        a0 = mem64[stack + frame.ngp]
                        a1 = mem64[stack + frame.out_i]
                        a2 = i
                        a2 <<= 3
                        a2 = mem64[in_p + a2]
                        addr_stack @a3, frame.aord
                        a4 = mem64[stack + frame.acnt]
                        invoke _ng_exec_schedule
                        t0 = i
                        t0 <<= 3
                        mem64[out_p + t0] = r0
                        i += 1
                        t0 = mem64[stack + frame.cnt]
                    end
                end
            end
            r0 = err
        end
        ret
    end

end
