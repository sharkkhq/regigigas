// tests/test_warp_cage.asm — Dual-Arch Verification of Certified Piecewise-Affine Tetrahedral WarpCage
//                            (6-Tet Conforming Kuhn Box + Non-Uniform Stretch Certification + Exact 1-Step Pullback +
//                             Lipschitz-Safe Deformed Mesh-SDF + SurfaceRef Preservation + Folded Cage Rejection)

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
import "src/l3_domain/sdf/mesh_sdf.asm" as msdf
import "src/l3_domain/sdf/warp_cage.asm" as wc

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

contract _near_1e5
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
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
_near_1e5:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, align 16
            invoke fm.f64_sub
            a0 = r0
            invoke fm.f64_abs
            a0 = r0
            movi @a1, 0x3EE4F8B588E368F1        // 1e-5
            invoke fm.f64_cmp_lt
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(wpt: u64[3], rpt: u64[3], lip: u64, hit: u8[64], status: u64), align 16
            let msh @ abi.s0, cage @ abi.s1, defp @ abi.s2, idx @ abi.s3
            addr @msh, g_mesh
            addr @cage, g_cage
            addr @defp, g_def_xyz

            t0 = 0
            mem64[stack + frame.status] = t0

            // 1. Build 2x2x2 EditMesh cube ([-1, +1]^3) and 6-tet conforming box cage [-2, +2]^3
            a0 = msh
            movi @a1, 0x4000000000000000        // 2.0
            movi @a2, 0x4000000000000000        // 2.0
            movi @a3, 0x4000000000000000        // 2.0
            invoke em.mesh_make_box

            a0 = cage
            addr @a1, g_rest_xyz
            a2 = defp
            addr @a3, g_tets
            movi @a4, 0x4000000000000000        // half_ext = 2.0
            invoke wc.warp_cage_build_box6

            // 2. Apply non-uniform stretch deformation: x' = 2*x, y' = y, z' = z
            idx = 0
            while idx <u 8 do
                t0 = idx
                t0 <<= 4
                t1 = idx
                t1 <<= 3
                t0 += t1
                a0 = defp
                a0 += t0
                a0 = mem64[a0 + 0]
                movi @a1, 0x4000000000000000    // 2.0
                invoke fm.f64_mul
                t0 = idx
                t0 <<= 4
                t1 = idx
                t1 <<= 3
                t0 += t1
                a1 = defp
                a1 += t0
                mem64[a1 + 0] = r0
                idx += 1
            end

            // Certify stretched cage -> REGI_OK, certified == 1, l_max > 0
            a0 = cage
            invoke wc.warp_cage_certify
            if r0 ~= abi0.REGI_OK then
                t0 = 1
                mem64[stack + frame.status] = t0
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                t1 = mem32[cage + wc.WarpCage.certified]
                if t1 ~= 1 then
                    t0 = 2
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                a0 = mem64[cage + wc.WarpCage.l_max]
                a1 = 0
                invoke fm.f64_cmp_gt
                if r0 == 0 then
                    t0 = 3
                    mem64[stack + frame.status] = t0
                end
            end

            // Verify tightened spectral Lipschitz bound: j_inv = diag(0.5, 1, 1) -> sigma_max = 1.0 * 1.01 = 1.01
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                a0 = mem64[cage + wc.WarpCage.l_max]
                movi @a1, 0x3FF028F5C28F5C29    // 1.01
                invoke _near_1e5
                if r0 == 0 then
                    t0 = 14
                    mem64[stack + frame.status] = t0
                end
            end

            // 3. Query world point (2.0, 0.25, 0.25) on stretched X=+2 face:
            //    pullback must recover exact rest point (1.0, 0.25, 0.25) within 1e-5
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @a0, frame.wpt
                movi @t1, 0x4000000000000000    // 2.0
                mem64[a0 + 0] = t1
                movi @t1, 0x3FD0000000000000    // 0.25
                mem64[a0 + 8] = t1
                mem64[a0 + 16] = t1

                a0 = cage
                addr_stack @a1, frame.wpt
                addr_stack @a2, frame.rpt
                addr_stack @a3, frame.lip
                invoke wc.warp_cage_pullback
                if r0 <s 0 then
                    t0 = 4
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @t1, frame.rpt
                a0 = mem64[t1 + 0]
                movi @a1, 0x3FF0000000000000    // 1.0
                invoke _near_1e5
                if r0 == 0 then
                    t0 = 5
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @t1, frame.rpt
                a0 = mem64[t1 + 8]
                movi @a1, 0x3FD0000000000000    // 0.25
                invoke _near_1e5
                if r0 == 0 then
                    t0 = 6
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @t1, frame.rpt
                a0 = mem64[t1 + 16]
                movi @a1, 0x3FD0000000000000    // 0.25
                invoke _near_1e5
                if r0 == 0 then
                    t0 = 7
                    mem64[stack + frame.status] = t0
                end
            end

            // Evaluate deformed Mesh-SDF at (2.0, 0.25, 0.25) -> ~0.0 with valid SurfaceRef (nearest_tri_id < 12)
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                a0 = cage
                a1 = msh
                addr_stack @a2, frame.wpt
                addr_stack @a3, frame.hit
                invoke wc.warp_cage_eval_mesh_sdf
                a0 = r0
                a1 = 0
                invoke _near_1e5
                if r0 == 0 then
                    t0 = 8
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @a0, frame.hit
                t1 = mem32[a0 + msdf.MeshSdfHit.ref + msdf.SurfaceRef.nearest_tri_id]
                if t1 >=u 12 then
                    t0 = 9
                    mem64[stack + frame.status] = t0
                end
            end

            // 4. Query world interior (0, 0, 0) -> negative safe signed distance (< 0 and ~ -1/1.5 = -2/3)
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @a0, frame.wpt
                t1 = 0
                mem64[a0 + 0] = t1
                mem64[a0 + 8] = t1
                mem64[a0 + 16] = t1

                a0 = cage
                a1 = msh
                addr_stack @a2, frame.wpt
                addr_stack @a3, frame.hit
                invoke wc.warp_cage_eval_mesh_sdf
                mem64[stack + frame.lip] = r0
                a0 = r0
                a1 = 0
                invoke fm.f64_cmp_lt
                if r0 == 0 then
                    t0 = 10
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                a0 = mem64[stack + frame.lip]
                movi @a1, 0xBFEFAEE41E6A7498    // -1.0 / 1.01
                invoke _near_1e5
                if r0 == 0 then
                    t0 = 15
                    mem64[stack + frame.status] = t0
                end
            end

            // 4a. Second Kuhn tet check: world (-1.0, 1.0, 0.5) -> rest (-0.5, 1.0, 0.5) on +Y face (d_safe ~ 0)
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @a0, frame.wpt
                movi @t1, 0xBFF0000000000000    // -1.0
                mem64[a0 + 0] = t1
                movi @t1, 0x3FF0000000000000    // +1.0
                mem64[a0 + 8] = t1
                movi @t1, 0x3FE0000000000000    // +0.5
                mem64[a0 + 16] = t1

                a0 = cage
                addr_stack @a1, frame.wpt
                addr_stack @a2, frame.rpt
                addr_stack @a3, frame.lip
                invoke wc.warp_cage_pullback
                if r0 <s 0 then
                    t0 = 16
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @t1, frame.rpt
                a0 = mem64[t1 + 0]
                movi @a1, 0xBFE0000000000000    // -0.5
                invoke _near_1e5
                if r0 == 0 then
                    t0 = 17
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                a0 = cage
                a1 = msh
                addr_stack @a2, frame.wpt
                addr_stack @a3, frame.hit
                invoke wc.warp_cage_eval_mesh_sdf
                a0 = r0
                a1 = 0
                invoke _near_1e5
                if r0 == 0 then
                    t0 = 18
                    mem64[stack + frame.status] = t0
                end
            end

            // 4b. Outside cage query (10.0, 0, 0) -> pullback returns -1
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @a0, frame.wpt
                movi @t1, 0x4024000000000000    // 10.0
                mem64[a0 + 0] = t1
                t1 = 0
                mem64[a0 + 8] = t1
                mem64[a0 + 16] = t1

                a0 = cage
                addr_stack @a1, frame.wpt
                addr_stack @a2, frame.rpt
                addr_stack @a3, frame.lip
                invoke wc.warp_cage_pullback
                t1 = -1
                if r0 ~= t1 then
                    t0 = 11
                    mem64[stack + frame.status] = t0
                end
            end

            // 5. Invert/fold cage: swap -X corner v0 and +X corner v1 in def_xyz -> SDF_WARP_UNCERTIFIED (-19)
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                t1 = mem64[defp + 0]            // v0.x (-4.0)
                a0 = mem64[defp + 24]           // v1.x (+4.0)
                mem64[defp + 0] = a0
                mem64[defp + 24] = t1

                a0 = cage
                invoke wc.warp_cage_certify
                t1 = wc.SDF_WARP_UNCERTIFIED
                if r0 ~= t1 then
                    t0 = 12
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                t1 = mem32[cage + wc.WarpCage.certified]
                if t1 ~= 0 then
                    t0 = 13
                    mem64[stack + frame.status] = t0
                end
            end

            // Pullback on uncertified cage must return -1
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                addr_stack @a0, frame.wpt
                t1 = 0
                mem64[a0 + 0] = t1
                mem64[a0 + 8] = t1
                mem64[a0 + 16] = t1

                a0 = cage
                addr_stack @a1, frame.wpt
                addr_stack @a2, frame.rpt
                addr_stack @a3, frame.lip
                invoke wc.warp_cage_pullback
                t1 = -1
                if r0 ~= t1 then
                    t0 = 19
                    mem64[stack + frame.status] = t0
                end
            end

            // 6. Regression: millimeter-scale cage (half_ext = 0.001) certifies cleanly with l_max ~ 1.01!
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                a0 = cage
                addr @a1, g_rest_xyz
                a2 = defp
                addr @a3, g_tets
                movi @a4, 0x3F50624DD2F1A9FC    // half_ext = 0.001 (1 mm)
                invoke wc.warp_cage_build_box6

                a0 = cage
                invoke wc.warp_cage_certify
                if r0 ~= abi0.REGI_OK then
                    t0 = 20
                    mem64[stack + frame.status] = t0
                end
            end

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                a0 = mem64[cage + wc.WarpCage.l_max]
                movi @a1, 0x3FF028F5C28F5C29    // 1.01
                invoke _near_1e5
                if r0 == 0 then
                    t0 = 21
                    mem64[stack + frame.status] = t0
                end
            end

            // 7. Regression: +Inf coordinate in def_xyz rejected with REGI_ERR_INVAL
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                movi @t1, 0x7FF0000000000000    // +Inf
                mem64[defp + 0] = t1
                a0 = cage
                invoke wc.warp_cage_certify
                movi @t1, abi0.REGI_ERR_INVAL
                if r0 ~= t1 then
                    t0 = 22
                    mem64[stack + frame.status] = t0
                end
            end

            // 8. Regression: out-of-bounds TetCell index rejected with REGI_ERR_INVAL
            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                a0 = cage
                addr @a1, g_rest_xyz
                a2 = defp
                addr @a3, g_tets
                movi @a4, 0x3FF0000000000000    // rebuild valid cage
                invoke wc.warp_cage_build_box6

                addr @a0, g_tets
                t1 = 99                         // >= vert_count (8)
                mem32[a0 + wc.TetCell.i2] = t1:32
                a0 = cage
                invoke wc.warp_cage_certify
                movi @t1, abi0.REGI_ERR_INVAL
                if r0 ~= t1 then
                    t0 = 23
                    mem64[stack + frame.status] = t0
                end
            end

            // Cleanup mesh
            a0 = msh
            invoke em.mesh_free

            t0 = mem64[stack + frame.status]
            if t0 == 0 then
                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            else
                r0 = t0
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
emit msdf.text
emit wc.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_warp_cage (6-tet Kuhn box + 2x X-stretch certify + exact rest pullback (1,0.25,0.25) + safe Mesh-SDF 0/<0 + SurfaceRef + folded cage SDF_WARP_UNCERTIFIED)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_mesh:     reserve abi0.EditMesh, align=64
    g_cage:     reserve wc.WarpCage, align=64
    g_rest_xyz: reserve u64[24], align=64
    g_def_xyz:  reserve u64[24], align=64
    g_tets:     reserve wc.TetCell[6], align=64
mem_end:
end
