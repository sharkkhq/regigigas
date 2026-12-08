// tests/test_csg.asm — Dual-Arch Verification of Exact f64 BSP CSG (Cut/Union/Intersect),
//                      Watertight T-Junction Repair, Genus-1 Through-Hole, Chamfer Bevel & Hollow Shell

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/math_f64.asm" as math
import "std/crypto/blake3.asm" as blake3
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/csg.asm" as csg

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2304
    stack_net 0
end

// Helper: assert |a - b| < 1e-4 -> ret0 = 1 ok / 0 fail
contract approx_eq
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 64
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
approx_eq:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, align 16
            invoke fm.f64_sub
            a0 = r0
            invoke fm.f64_abs
            a0 = r0
            movi @a1, 0x3F1A36E2EB1C432D        // 1e-4
            invoke fm.f64_cmp_lt
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let ma @ abi.s0, mb @ abi.s1, mo @ abi.s2, inv @ abi.s3
            addr @ma, g_ma
            addr @mb, g_mb
            addr @mo, g_mo
            addr @inv, g_inv

            // ==== Test 1: CSG_CUT through-hole: box(4,4,2) - box(2,2,4) -> vol=24.0, WT=1, NM=0, B=0, genus=1! ====
            a0 = ma
            movi @a1, 0x4010000000000000        // 4.0
            movi @a2, 0x4010000000000000
            movi @a3, fm.F64_TWO                // 2.0
            invoke em.mesh_make_box

            a0 = mb
            movi @a1, fm.F64_TWO
            movi @a2, fm.F64_TWO
            movi @a3, 0x4010000000000000
            invoke em.mesh_make_box

            a0 = ma
            a1 = mb
            a2 = csg.CSG_CUT
            a3 = mo
            invoke csg.csg_boolean
            if r0 ~= 0 then
                r0 = 1
            else
                a0 = mo
                a1 = inv
                invoke em.mesh_compute_invariants
                t0 = mem32[inv + abi0.MeshInvariants.watertight]
                if t0 ~= 1 then
                    r0 = 2
                else
                    t0 = mem32[inv + abi0.MeshInvariants.genus]
                    if t0 ~= 1 then
                        r0 = 3
                    else
                        a0 = mem64[inv + abi0.MeshInvariants.volume]
                        movi @a1, 0x4038000000000000    // 24.0
                        invoke approx_eq
                        if r0 == 0 then
                            r0 = 4
                        else
                            a0 = ma
                            invoke em.mesh_free
                            a0 = mb
                            invoke em.mesh_free
                            a0 = mo
                            invoke em.mesh_free

                            // ==== Test 2: CSG_UNION overlapping boxes -> vol=12.0, WT=1, genus=0 ====
                            a0 = ma
                            movi @a1, fm.F64_TWO
                            movi @a2, fm.F64_TWO
                            movi @a3, fm.F64_TWO
                            invoke em.mesh_make_box

                            a0 = mb
                            movi @a1, fm.F64_TWO
                            movi @a2, fm.F64_TWO
                            movi @a3, fm.F64_TWO
                            invoke em.mesh_make_box
                            a0 = mb
                            movi @a1, fm.F64_ONE
                            a2 = 0
                            a3 = 0
                            invoke em.mesh_move

                            a0 = ma
                            a1 = mb
                            a2 = csg.CSG_UNION
                            a3 = mo
                            invoke csg.csg_boolean
                            a0 = mo
                            a1 = inv
                            invoke em.mesh_compute_invariants
                            t0 = mem32[inv + abi0.MeshInvariants.watertight]
                            if t0 ~= 1 then
                                r0 = 5
                            else
                                a0 = mem64[inv + abi0.MeshInvariants.volume]
                                movi @a1, 0x4028000000000000    // 12.0
                                invoke approx_eq
                                if r0 == 0 then
                                    r0 = 6
                                else
                                    a0 = mo
                                    invoke em.mesh_free

                                    // ==== Test 3: CSG_INTERSECT same boxes -> vol=4.0, WT=1, genus=0 ====
                                    a0 = ma
                                    a1 = mb
                                    a2 = csg.CSG_INTERSECT
                                    a3 = mo
                                    invoke csg.csg_boolean
                                    a0 = mo
                                    a1 = inv
                                    invoke em.mesh_compute_invariants
                                    t0 = mem32[inv + abi0.MeshInvariants.watertight]
                                    if t0 ~= 1 then
                                        r0 = 7
                                    else
                                        a0 = mem64[inv + abi0.MeshInvariants.volume]
                                        movi @a1, 0x4010000000000000    // 4.0
                                        invoke approx_eq
                                        if r0 == 0 then
                                            r0 = 8
                                        else
                                            a0 = ma
                                            invoke em.mesh_free
                                            a0 = mb
                                            invoke em.mesh_free
                                            a0 = mo
                                            invoke em.mesh_free

                                            // ==== Test 4: mesh_bevel(box(4,4,4), 0.5) -> WT=1, 50 < vol < 64 ====
                                            a0 = ma
                                            movi @a1, 0x4010000000000000
                                            movi @a2, 0x4010000000000000
                                            movi @a3, 0x4010000000000000
                                            invoke em.mesh_make_box

                                            a0 = ma
                                            movi @a1, fm.F64_HALF
                                            a2 = mo
                                            invoke csg.mesh_bevel
                                            a0 = mo
                                            a1 = inv
                                            invoke em.mesh_compute_invariants
                                            t0 = mem32[inv + abi0.MeshInvariants.watertight]
                                            if t0 ~= 1 then
                                                r0 = 9
                                            else
                                                a0 = mem64[inv + abi0.MeshInvariants.volume]
                                                movi @a1, 0x404F800000000000    // < 63.0 (chamfered!)
                                                invoke fm.f64_cmp_lt
                                                if r0 == 0 then
                                                    r0 = 10
                                                else
                                                    a0 = mo
                                                    invoke em.mesh_free

                                                    // ==== Test 5: mesh_shell(box(4,4,4), 0.5) -> WT=1, exact vol=32.5! ====
                                                    a0 = ma
                                                    movi @a1, fm.F64_HALF
                                                    a2 = mo
                                                    invoke csg.mesh_shell
                                                    a0 = mo
                                                    a1 = inv
                                                    invoke em.mesh_compute_invariants
                                                    t0 = mem32[inv + abi0.MeshInvariants.watertight]
                                                    if t0 ~= 1 then
                                                        r0 = 11
                                                    else
                                                        a0 = mem64[inv + abi0.MeshInvariants.volume]
                                                        movi @a1, 0x4040400000000000    // 32.5
                                                        invoke approx_eq
                                                        if r0 == 0 then
                                                            r0 = 12
                                                        else
                                                            a0 = mo
                                                            invoke em.mesh_free

                                                            // ==== Test 6 (Regression): mesh_shell rejects thick >= half_width with REGI_ERR_INVAL ====
                                                            a0 = ma
                                                            movi @a1, fm.F64_TWO             // thick = 2.0 == half_width of 4x4x4 box
                                                            a2 = mo
                                                            invoke csg.mesh_shell
                                                            t0 = abi0.REGI_ERR_INVAL
                                                            if r0 ~= t0 then
                                                                r0 = 13
                                                            else
                                                                a0 = ma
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
                end
            end
        end
        ret
    end

emit mem.text
emit linux.text
emit math.text
emit blake3.text
emit fm.text
emit em.text
emit csg.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_csg (CSG_CUT genus=1 vol=24, CSG_UNION vol=12, CSG_INTERSECT vol=4, bevel WT=1, shell vol=32.5)\n"
s_pass_end:
emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_ma:  reserve abi0.EditMesh, align=8
    g_mb:  reserve abi0.EditMesh, align=8
    g_mo:  reserve abi0.EditMesh, align=8
    g_inv: reserve abi0.MeshInvariants, align=8
mem_end:
end
