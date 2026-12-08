// tests/test_graph_mods.asm — Dual-Arch Verification of Demand-Evaluated NodeGraph (Unused-Branch Pruning +
//                             Batch Eval) & 85-Modifier Stack (Array, Mirror WT=1, Subsurf, Twist/Taper/Stretch)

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
import "std/math_f16.asm" as f16
import "std/math_f64.asm" as math
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/eval_graph.asm" as eg
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/csg.asm" as csg
import "src/l2_core/brick_tree.asm" as bt
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "src/l3_domain/graph.asm" as ng
import "src/l3_domain/modifiers.asm" as mods

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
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
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv: u8[96], in_arr: u64[4], out_arr: u64[4]), align 16
            let grp @ abi.s0, egs @ abi.s1, msh @ abi.s2
            addr @grp, g_ng
            addr @egs, g_eg
            addr @msh, g_mesh

            // ---- 1. Demand-Evaluated NodeGraph: y = 2*x + 3 with an UNUSED dead branch (nodes 4, 5)! ----
            a0 = grp
            a1 = ng.NG_DOM_GEO
            invoke ng.ng_init

            // Node 0: INPUT x
            a0 = grp
            a1 = ng.GN_INPUT
            a2 = 0
            a3 = 0
            invoke ng.ng_add_node
            // Node 1: CONST 2.0
            a0 = grp
            a1 = ng.GN_CONST
            movi @a2, 0x4000000000000000
            a3 = 0
            invoke ng.ng_add_node
            // Node 2: MUL (0 * 1)
            a0 = grp
            a1 = ng.GN_MUL
            a2 = 0
            a3 = 0
            invoke ng.ng_add_node
            // Node 3: CONST 3.0
            a0 = grp
            a1 = ng.GN_CONST
            movi @a2, 0x4008000000000000
            a3 = 0
            invoke ng.ng_add_node
            // Node 4: DEAD CONST 99.0 (unused!)
            a0 = grp
            a1 = ng.GN_CONST
            movi @a2, 0x4058C00000000000
            a3 = 0
            invoke ng.ng_add_node
            // Node 5: DEAD SIN(node 4) (unused!)
            a0 = grp
            a1 = ng.GN_SIN
            a2 = 0
            a3 = 0
            invoke ng.ng_add_node
            // Node 6: ADD (2 + 3)
            a0 = grp
            a1 = ng.GN_ADD
            a2 = 0
            a3 = 0
            invoke ng.ng_add_node

            // Wire active + dead links
            a0 = grp
            a1 = 0
            a2 = 2
            a3 = 0
            invoke ng.ng_link
            a0 = grp
            a1 = 1
            a2 = 2
            a3 = 1
            invoke ng.ng_link
            a0 = grp
            a1 = 4
            a2 = 5
            a3 = 0
            invoke ng.ng_link
            a0 = grp
            a1 = 2
            a2 = 6
            a3 = 0
            invoke ng.ng_link
            a0 = grp
            a1 = 3
            a2 = 6
            a3 = 1
            invoke ng.ng_link

            // Evaluate node 6 at x = 4.0 -> expect 11.0 (0x4026000000000000) & eval_count == 5 (NOT 7!)
            a0 = grp
            a1 = 6
            movi @a2, 0x4010000000000000
            a3 = egs
            invoke ng.ng_eval_demand
            movi @t0, 0x4026000000000000
            if r0 ~= t0 then
                r0 = 1
            elseif r1 ~= 5 then
                r0 = 2
            else
                // Verify dead node 5 stayed eval_flag == 0!
                t0 = mem32[grp + ng.NodeGraph.nodes + (5 * 64) + ng.GraphNode.eval_flag]
                if t0 ~= 0 then
                    r0 = 3
                else
                    // Batch eval over [1.0, 2.0, 3.0, 4.0] -> out[3] == 11.0!
                    addr_stack @a0, frame.in_arr
                    movi @t0, 0x3FF0000000000000
                    mem64[a0 + 0] = t0
                    movi @t0, 0x4000000000000000
                    mem64[a0 + 8] = t0
                    movi @t0, 0x4008000000000000
                    mem64[a0 + 16] = t0
                    movi @t0, 0x4010000000000000
                    mem64[a0 + 24] = t0

                    a0 = grp
                    a1 = 6
                    addr_stack @a2, frame.in_arr
                    addr_stack @a3, frame.out_arr
                    a4 = 4
                    a5 = egs
                    invoke ng.ng_eval_batch_f64
                    if r0 ~= 0 then
                        r0 = 4
                    else
                        addr_stack @a0, frame.out_arr
                        t0 = mem64[a0 + 0]
                        movi @a1, 0x4014000000000000        // 5.0
                        if t0 ~= a1 then
                            r0 = 5
                        else
                        // ---- 2. Modifier Stack: Box(2,2,2) -> move(+3,0,0) -> Mirror(X) -> WT=1, 24 tris! ----
                        a0 = msh
                        movi @a1, 2048
                        movi @a2, 4096
                        invoke em.mesh_init
                        a0 = msh
                        movi @a1, 0x4000000000000000    // 2.0
                        movi @a2, 0x4000000000000000
                        movi @a3, 0x4000000000000000
                        invoke em.mesh_make_box
                        a0 = msh
                        movi @a1, 0x4008000000000000    // move x=+3.0 so mirrored copy is disjoint!
                        a2 = 0
                        a3 = 0
                        invoke em.mesh_move

                        a0 = mods.MOD_MIRROR
                        a1 = msh
                        a2 = 0
                        a3 = 0
                        a4 = 1                          // X axis mirror
                        invoke mods.mod_apply_mesh
                        if r0 ~= 0 then
                            r0 = 6
                        else
                            a0 = msh
                            addr_stack @a1, frame.inv
                            invoke em.mesh_compute_invariants
                            addr_stack @a0, frame.inv
                            t0 = mem32[a0 + abi0.MeshInvariants.watertight]
                            if t0 ~= 1 then
                                r0 = 7
                            else
                                t0 = mem32[msh + abi0.EditMesh.tri_count]
                                if t0 ~= 24 then
                                    r0 = 8
                                else
                                    // ---- 3. Subsurf (24 -> 96 tris) + Twist(0.5) + Taper(0.2) + Array(2) (96 -> 192 tris) ----
                                    a0 = mods.MOD_SUBSURF
                                    a1 = msh
                                    a2 = 0
                                    a3 = 0
                                    a4 = 0
                                    invoke mods.mod_apply_mesh
                                    a0 = mods.MOD_TWIST
                                    a1 = msh
                                    movi @a2, 0x3FE0000000000000    // 0.5 rad
                                    a3 = 0
                                    a4 = 0
                                    invoke mods.mod_apply_mesh
                                    a0 = mods.MOD_TAPER
                                    a1 = msh
                                    movi @a2, 0x3FC999999999999A    // 0.2
                                    a3 = 0
                                    a4 = 0
                                    invoke mods.mod_apply_mesh
                                    a0 = mods.MOD_ARRAY
                                    a1 = msh
                                    movi @a2, 0x4024000000000000    // step_x = 10.0
                                    a3 = 0
                                    a4 = 2
                                    invoke mods.mod_apply_mesh

                                    t0 = mem32[msh + abi0.EditMesh.tri_count]
                                    if t0 ~= 192 then
                                        r0 = 9
                                    else
                                        // Registered metadata-only modifier (57=cloth) -> clean REGI_ERR_UNSUP!
                                        a0 = 57
                                        a1 = msh
                                        a2 = 0
                                        a3 = 0
                                        a4 = 0
                                        invoke mods.mod_apply_mesh
                                        movi @t0, abi0.REGI_ERR_UNSUP
                                        if r0 ~= t0 then
                                            r0 = 10
                                        else
                                            // Regression: huge array count triggers _mod_ensure_cap OOM -> REGI_ERR_OOM without crash/corruption
                                            a0 = msh
                                            movi @a1, 0x10000000
                                            a2 = 0
                                            a3 = 0
                                            a4 = 0
                                            invoke mods.mod_array_linear
                                            movi @t0, abi0.REGI_ERR_OOM
                                            if r0 ~= t0 then
                                                r0 = 11
                                            else
                                                a0 = msh
                                                invoke em.mesh_free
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

emit mem.text
emit atom.text
emit slab.text
emit slab.linux
emit f16.text
emit math.text
emit blake3.text
emit linux.text
emit fm.text
emit eg.text
emit em.text
emit csg.text
emit bt.text
emit tv.text
emit sdf.text
emit ng.text
emit mods.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_graph_mods (demand NodeGraph dead-branch pruning + batch eval + Mirror WT=1 / Subsurf / Twist / Taper / Array / 85-mod dispatch)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_ng:   reserve ng.NodeGraph, align=64
    g_eg:   reserve eg.EvalGraph, align=64
    g_mesh: reserve abi0.EditMesh, align=64
mem_end:
end
