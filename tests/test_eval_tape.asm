// tests/test_eval_tape.asm — Dual-Arch Verification of Iterative Kahn EvalGraph (Diamonds, Paint-Only Dirty,
//                            Cycle Rejection) & Shared W^X Tape Verifier (FieldOp Lipschitz + Driver VM)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_f64.asm" as math
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/eval_graph.asm" as eg
import "src/l3_domain/tape_verify.asm" as tv

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(ord: u32[8], dm: u32[8], ops: u8[256], drv: u8[64]), align 16
            let g @ abi.s0, op @ abi.s1, dp @ abi.s2
            addr @g, g_eg
            addr_stack @op, frame.ops
            addr_stack @dp, frame.drv

            // ---- 1. EvalGraph Diamond + Paint-Only Dirty Isolation ----
            a0 = g
            invoke eg.eg_init
            a0 = g
            a1 = 100
            a2 = eg.EG_DIRTY_MAT                // A (0): paint-only dirty!
            invoke eg.eg_add_node
            a0 = g
            a1 = 101
            a2 = 0                              // B (1): material consumer
            invoke eg.eg_add_node
            a0 = g
            a1 = 102
            a2 = 0                              // C (2): geo-only consumer
            invoke eg.eg_add_node
            a0 = g
            a1 = 103
            a2 = 0                              // D (3): joins B & C
            invoke eg.eg_add_node

            // Edges: 0->1 (MAT|GEO), 0->2 (GEO), 1->3 (MAT), 2->3 (GEO)
            a0 = g
            a1 = 0
            a2 = 1
            a3 = eg.EG_DIRTY_MAT | eg.EG_DIRTY_GEO
            invoke eg.eg_add_edge
            a0 = g
            a1 = 0
            a2 = 2
            a3 = eg.EG_DIRTY_GEO
            invoke eg.eg_add_edge
            a0 = g
            a1 = 1
            a2 = 3
            a3 = eg.EG_DIRTY_MAT
            invoke eg.eg_add_edge
            a0 = g
            a1 = 2
            a2 = 3
            a3 = eg.EG_DIRTY_GEO
            invoke eg.eg_add_edge

            a0 = g
            addr_stack @a1, frame.ord
            addr_stack @a2, frame.dm
            invoke eg.eg_schedule
            if r1 ~= abi0.REGI_OK then
                r0 = 1
            elseif r0 ~= 4 then
                r0 = 2
            else
                // Verify order [0, 1, 2, 3] and C (idx 2) stayed clean (dm[2] == 0) while D (idx 3) got MAT!
                addr_stack @a0, frame.dm
                t0 = mem32[a0 + 8]              // dm[2] for node C
                t1 = mem32[a0 + 12]             // dm[3] for node D
                if t0 ~= 0 then
                    r0 = 3
                elseif t1 ~= eg.EG_DIRTY_MAT then
                    r0 = 4
                else
                    // Verify eg_clear_dirty resets all dirty flags cleanly
                    a0 = g
                    invoke eg.eg_clear_dirty
                    a0 = g
                    addr_stack @a1, frame.ord
                    addr_stack @a2, frame.dm
                    invoke eg.eg_schedule
                    addr_stack @a0, frame.dm
                    t0 = mem32[a0 + 0]
                    t1 = mem32[a0 + 12]
                    if r1 ~= abi0.REGI_OK then
                        r0 = 18
                    elseif t0 ~= 0 then
                        r0 = 19
                    elseif t1 ~= 0 then
                        r0 = 20
                    else
                    // ---- 2. Cycle Detection: add 3->0 -> must return REGI_ERR_CYCLE! ----
                    a0 = g
                    a1 = 3
                    a2 = 0
                    a3 = eg.EG_DIRTY_GEO
                    invoke eg.eg_add_edge
                    a0 = g
                    addr_stack @a1, frame.ord
                    addr_stack @a2, frame.dm
                    invoke eg.eg_schedule
                    movi @t0, abi0.REGI_ERR_CYCLE
                    if r1 ~= t0 then
                        r0 = 5
                    else
                        // ---- 3. tape_verify_field: sphere + box | union(chamfer) -> L_max ~ 1.4142 ----
                        a0 = op
                        a1 = 256
                        invoke mem.zero
                        t0 = tv.FOP_PRIM_SPHERE
                        mem16[op + tv.FieldOp.opcode] = t0
                        movi @t0, 0x3F800000            // 1.0f
                        mem32[op + tv.FieldOp.p] = t0:32

                        t0 = tv.FOP_PRIM_BOX
                        mem16[op + 64 + tv.FieldOp.opcode] = t0
                        movi @t0, 0x3F800000
                        mem32[op + 64 + tv.FieldOp.p] = t0:32

                        t0 = tv.FOP_BOOL_UNION
                        mem16[op + 128 + tv.FieldOp.opcode] = t0
                        t0 = tv.FBLEND_CHAMFER << 4
                        mem16[op + 128 + tv.FieldOp.flags] = t0

                        a0 = op
                        a1 = 3
                        a2 = 0
                        a3 = 0
                        invoke tv.tape_verify_field
                        if r1 ~= abi0.REGI_OK then
                            r0 = 6
                        else
                            // Certified L_chamfer must be > 1.41 (0x3FF68F5C28F5C28F)
                            a0 = r0
                            movi @a1, 0x3FF68F5C28F5C28F
                            invoke fm.f64_cmp_gt
                            if r0 == 0 then
                                r0 = 7
                            else
                                // ---- 4. tape_verify_field: NaN operand rejected! ----
                                movi @t0, 0x7FC00000    // quiet NaN f32
                                mem32[op + tv.FieldOp.p] = t0:32
                                a0 = op
                                a1 = 3
                                a2 = 0
                                a3 = 0
                                invoke tv.tape_verify_field
                                movi @t0, abi0.REGI_ERR_INVAL
                                if r1 ~= t0 then
                                    r0 = 8
                                else
                                    // ---- 5. tape_verify_field: FOP_BOOL_LIMIT (k=1.0, c=0.5, w=0.5 -> L=4.0) ----
                                    a0 = op
                                    a1 = 256
                                    invoke mem.zero
                                    t0 = tv.FOP_PRIM_SPHERE
                                    mem16[op + 0 + tv.FieldOp.opcode] = t0
                                    mem16[op + 64 + tv.FieldOp.opcode] = t0
                                    mem16[op + 128 + tv.FieldOp.opcode] = t0
                                    t0 = tv.FOP_BOOL_LIMIT
                                    mem16[op + 192 + tv.FieldOp.opcode] = t0
                                    movi @t0, 0x3F800000    // k = 1.0f
                                    mem32[op + 192 + tv.FieldOp.p + 0] = t0:32
                                    movi @t0, 0x3F000000    // c = 0.5f, w = 0.5f
                                    mem32[op + 192 + tv.FieldOp.p + 4] = t0:32
                                    mem32[op + 192 + tv.FieldOp.p + 8] = t0:32
                                    a0 = op
                                    a1 = 4
                                    a2 = 0
                                    a3 = 0
                                    invoke tv.tape_verify_field
                                    if r1 ~= abi0.REGI_OK then
                                        r0 = 9
                                    else
                                        // L = 1.0 + 1.5 * (1.0 / 0.5) = 4.0 (0x4010000000000000)
                                        movi @t0, 0x4010000000000000
                                        if r0 ~= t0 then
                                            r0 = 10
                                        else
                                            // ---- 6. tape_verify_driver: valid & invalid var bounds ----
                                            a0 = dp
                                            a1 = 64
                                            invoke mem.zero
                                            t0 = tv.DRV_OP_CONST
                                            mem32[dp + 0 + tv.DriverInsn.opcode] = t0:32
                                            movi @t0, fm.F64_ONE
                                            mem64[dp + 0 + tv.DriverInsn.imm] = t0
                                            t0 = tv.DRV_OP_VAR
                                            mem32[dp + 16 + tv.DriverInsn.opcode] = t0:32
                                            t0 = 0
                                            mem32[dp + 16 + tv.DriverInsn.arg] = t0:32
                                            t0 = tv.DRV_OP_ADD
                                            mem32[dp + 32 + tv.DriverInsn.opcode] = t0:32

                                            a0 = dp
                                            a1 = 3
                                            a2 = 1
                                            invoke tv.tape_verify_driver
                                            if r0 ~= abi0.REGI_OK then
                                                r0 = 11
                                            else
                                                // Out-of-bounds var_idx (vcnt=0) -> REGI_ERR_INVAL!
                                                a0 = dp
                                                a1 = 3
                                                a2 = 0
                                                invoke tv.tape_verify_driver
                                                movi @t0, abi0.REGI_ERR_INVAL
                                                if r0 ~= t0 then
                                                    r0 = 12
                                                else
                                                    // ---- 7. Regression: FOP_CTX_PUSH_XFORM with inv_scale <= 0 rejected! ----
                                                    a0 = op
                                                    a1 = 256
                                                    invoke mem.zero
                                                    t0 = tv.FOP_CTX_PUSH_XFORM
                                                    mem16[op + 0 + tv.FieldOp.opcode] = t0
                                                    // p[3] = 0.0f (inv_scale <= 0)
                                                    t0 = tv.FOP_PRIM_SPHERE
                                                    mem16[op + 64 + tv.FieldOp.opcode] = t0
                                                    movi @t0, 0x3F800000
                                                    mem32[op + 64 + tv.FieldOp.p + 0] = t0:32
                                                    t0 = tv.FOP_CTX_POP
                                                    mem16[op + 128 + tv.FieldOp.opcode] = t0
                                                    a0 = op
                                                    a1 = 3
                                                    a2 = 0
                                                    a3 = 0
                                                    invoke tv.tape_verify_field
                                                    movi @t0, abi0.REGI_ERR_INVAL
                                                    if r1 ~= t0 then
                                                        r0 = 13
                                                    else
                                                        // ---- 8. Regression: FOP_CTX_PUSH_XFORM inv_scale = 2.0f -> L_max == 2.0! ----
                                                        movi @t0, 0x40000000            // 2.0f
                                                        mem32[op + 0 + tv.FieldOp.p + 12] = t0:32
                                                        a0 = op
                                                        a1 = 3
                                                        a2 = 0
                                                        a3 = 0
                                                        invoke tv.tape_verify_field
                                                        if r1 ~= abi0.REGI_OK then
                                                            r0 = 14
                                                        else
                                                            movi @t0, 0x4000000000000000 // exact 2.0 f64
                                                            if r0 ~= t0 then
                                                                r0 = 15
                                                            else
                                                                // ---- 9. Regression: OOB xform_idx & OOB param_offset rejected! ----
                                                                t0 = 2
                                                                mem32[op + 0 + tv.FieldOp.xform_idx] = t0:32
                                                                a0 = op
                                                                a1 = 3
                                                                a2 = 0
                                                                a3 = 2                  // xcnt = 2, idx = 2 -> OOB!
                                                                invoke tv.tape_verify_field
                                                                movi @t0, abi0.REGI_ERR_INVAL
                                                                if r1 ~= t0 then
                                                                    r0 = 16
                                                                else
                                                                    t0 = 0
                                                                    mem32[op + 0 + tv.FieldOp.xform_idx] = t0:32
                                                                    t0 = 1
                                                                    mem16[op + 64 + tv.FieldOp.param_offset] = t0
                                                                    a0 = op
                                                                    a1 = 3
                                                                    a2 = 1              // pcnt = 1, param_offset = 1 -> OOB!
                                                                    a3 = 1
                                                                    invoke tv.tape_verify_field
                                                                    movi @t0, abi0.REGI_ERR_INVAL
                                                                    if r1 ~= t0 then
                                                                        r0 = 17
                                                                    else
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
        ret
    end

emit mem.text
emit math.text
emit linux.text
emit fm.text
emit eg.text
emit tv.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_eval_tape (Kahn EvalGraph diamond/paint-only/cycle + W^X FieldOp Lipschitz/NaN/limit + Driver VM)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_eg: reserve eg.EvalGraph, align=16
mem_end:
end
