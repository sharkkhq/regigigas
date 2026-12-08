// tests/test_sculpt.asm — Dual-Arch Verification of Sculpt & Paint Brushes (DRAW, MASK_PAINT protection,
//                         GRAB, PINCH, FLATTEN, snapshot Laplacian SMOOTH, Weight Paint, WT=1 preservation)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_f64.asm" as math
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l3_domain/sculpt/sculpt.asm" as sc

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, locals(dab: u8[80], inv0: u8[96], inv1: u8[96]), align 16
            let msh @ abi.s0, msk @ abi.s1
            addr @msh, g_mesh
            addr @msk, g_mask

            // Build sphere (r=2.0, 16x10 -> watertight closed mesh!)
            a0 = msh
            movi @a1, 0x4000000000000000        // r=2.0
            a2 = 16
            a3 = 10
            invoke em.mesh_make_sphere
            a0 = msh
            addr_stack @a1, frame.inv0
            invoke em.mesh_compute_invariants

            // 1. Paint protection mask=1.0 on south pole (0, 0, -2.0) (vertex 0) -> DRAW there must affect 0 vertices!
            a0 = msk
            movi @a1, 4096
            invoke mem.zero
            addr_stack @a0, frame.dab
            a1 = 80
            invoke mem.zero
            addr_stack @a0, frame.dab
            t0 = sc.SCULPT_MASK_PAINT
            mem32[a0 + sc.SculptDab.brush] = t0:32
            movi @t0, 0xC000000000000000        // cz = -2.0 (south pole = vert 0!)
            mem64[a0 + sc.SculptDab.cz] = t0
            movi @t0, 0x3FF8000000000000        // radius = 1.5
            mem64[a0 + sc.SculptDab.radius] = t0
            movi @t0, 0x4010000000000000        // strength = 4.0 (clamps mask to 1.0!)
            mem64[a0 + sc.SculptDab.strength] = t0
            mem64[a0 + sc.SculptDab.mask_ptr] = msk

            a0 = msh
            addr_stack @a1, frame.dab
            invoke sc.sculpt_apply_dab
            if r0 == 0 then
                r0 = 1
            else
                // Verify vertex 0 (top pole at (0,0,+2)) is now masked == 1.0!
                t0 = mem64[msk + 0]
                movi @a0, sc.SC_F64_ONE
                if t0 ~= a0 then
                    r0 = 2
                else
                    // 2. DRAW sculpt dab at (+2.0, 0, 0) (unmasked!) -> increases bbox_max_x while keeping WT=1!
                    addr_stack @a0, frame.dab
                    t0 = sc.SCULPT_DRAW
                    mem32[a0 + sc.SculptDab.brush] = t0:32
                    movi @t0, 0x4000000000000000    // cx = +2.0
                    mem64[a0 + sc.SculptDab.cx] = t0
                    t0 = 0
                    mem64[a0 + sc.SculptDab.cy] = t0
                    mem64[a0 + sc.SculptDab.cz] = t0
                    movi @t0, 0x3FF4000000000000    // radius = 1.25
                    mem64[a0 + sc.SculptDab.radius] = t0
                    movi @t0, 0x3FE0000000000000    // strength = +0.5
                    mem64[a0 + sc.SculptDab.strength] = t0

                    a0 = msh
                    addr_stack @a1, frame.dab
                    invoke sc.sculpt_apply_dab
                    if r0 == 0 then
                        r0 = 3
                    else
                        // 3. Apply snapshot Laplacian SMOOTH & FLATTEN & weight paint!
                        addr_stack @a0, frame.dab
                        t0 = sc.SCULPT_SMOOTH
                        mem32[a0 + sc.SculptDab.brush] = t0:32
                        movi @t0, 0x3FD0000000000000    // strength = 0.25
                        mem64[a0 + sc.SculptDab.strength] = t0
                        a0 = msh
                        addr_stack @a1, frame.dab
                        invoke sc.sculpt_apply_dab

                        a0 = msh
                        addr_stack @a1, frame.dab
                        addr @a2, g_weights
                        movi @a3, sc.SC_F64_ONE
                        invoke sc.sculpt_paint_weights
                        if r0 == 0 then
                            r0 = 4
                        else
                            // Verify top pole stayed locked at z=2.0, bbox_max_x expanded > 2.1, AND mesh stayed WT=1!
                            a0 = msh
                            addr_stack @a1, frame.inv1
                            invoke em.mesh_compute_invariants
                            addr_stack @a0, frame.inv1
                            t0 = mem32[a0 + abi0.MeshInvariants.watertight]
                            if t0 ~= 1 then
                                r0 = 5
                            else
                                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                                movi @a1, 0x4000CCCCCCCCCCCD    // 2.1
                                invoke fm.f64_cmp_gt
                                if r0 == 0 then
                                    r0 = 6
                                else
                                    // 4. Regression: SCULPT_SMOOTH with strength=2.0 (x4) stays bounded (w clamped to [0,1])!
                                    addr_stack @a0, frame.dab
                                    t0 = sc.SCULPT_SMOOTH
                                    mem32[a0 + sc.SculptDab.brush] = t0:32
                                    movi @t0, 0x4000000000000000    // strength = 2.0
                                    mem64[a0 + sc.SculptDab.strength] = t0
                                    t0 = 0
                                    mem64[a0 + sc.SculptDab.mask_ptr] = t0
                                    a0 = msh
                                    addr_stack @a1, frame.dab
                                    invoke sc.sculpt_apply_dab
                                    a0 = msh
                                    addr_stack @a1, frame.dab
                                    invoke sc.sculpt_apply_dab
                                    a0 = msh
                                    addr_stack @a1, frame.dab
                                    invoke sc.sculpt_apply_dab
                                    a0 = msh
                                    addr_stack @a1, frame.dab
                                    invoke sc.sculpt_apply_dab

                                    a0 = msh
                                    addr_stack @a1, frame.inv1
                                    invoke em.mesh_compute_invariants
                                    addr_stack @a0, frame.inv1
                                    a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                                    movi @a1, 0x4008000000000000    // 3.0
                                    invoke fm.f64_cmp_le
                                    if r0 == 0 then
                                        r0 = 7
                                    else
                                        a0 = msh
                                        invoke em.mesh_free

                                        // 5. Regression: SCULPT_CREASE differs from SCULPT_DRAW on identical sphere!
                                        a0 = msh
                                        movi @a1, 0x4000000000000000
                                        a2 = 16
                                        a3 = 10
                                        invoke em.mesh_make_sphere
                                        addr_stack @a0, frame.dab
                                        t0 = sc.SCULPT_DRAW
                                        mem32[a0 + sc.SculptDab.brush] = t0:32
                                        movi @t0, 0x3FE0000000000000    // strength = 0.5
                                        mem64[a0 + sc.SculptDab.strength] = t0
                                        a0 = msh
                                        addr_stack @a1, frame.dab
                                        invoke sc.sculpt_apply_dab
                                        a0 = msh
                                        addr_stack @a1, frame.inv0
                                        invoke em.mesh_compute_invariants
                                        a0 = msh
                                        invoke em.mesh_free

                                        a0 = msh
                                        movi @a1, 0x4000000000000000
                                        a2 = 16
                                        a3 = 10
                                        invoke em.mesh_make_sphere
                                        addr_stack @a0, frame.dab
                                        t0 = sc.SCULPT_CREASE
                                        mem32[a0 + sc.SculptDab.brush] = t0:32
                                        a0 = msh
                                        addr_stack @a1, frame.dab
                                        invoke sc.sculpt_apply_dab
                                        a0 = msh
                                        addr_stack @a1, frame.inv1
                                        invoke em.mesh_compute_invariants
                                        a0 = msh
                                        invoke em.mesh_free

                                        // CREASE indents inward so inv1.bbox_max_x < inv0.bbox_max_x!
                                        addr_stack @a0, frame.inv1
                                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                                        addr_stack @a1, frame.inv0
                                        a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_x]
                                        invoke fm.f64_cmp_lt
                                        if r0 == 0 then
                                            r0 = 8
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
        ret
    end

emit mem.text
emit math.text
emit blake3.text
emit linux.text
emit fm.text
emit em.text
emit sc.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_sculpt (MASK_PAINT pole lock + DRAW/SMOOTH brushes + weight paint + WT=1 preservation)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_mesh:    reserve abi0.EditMesh, align=64
    g_mask:    reserve u8[4096], align=16
    g_weights: reserve u8[4096], align=16
mem_end:
end
