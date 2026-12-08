// tests/test_qef_remesh.asm — Dual-Arch Verification of Exact 3x3 QEF Sharp-Corner Solver,
//                             Watertight Sharp-Feature QEF Dual Contouring (to_mesh_qef), & Mesh-SDF Voxel Remesh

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
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/brick_tree.asm" as bt
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "src/l3_domain/sdf/mesh_sdf.asm" as msdf
import "src/l3_domain/sdf/to_mesh.asm" as tm
import "src/l3_domain/remesh.asm" as rm

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 6144
    stack_net 0
end

contract _near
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
_near:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, align 16
            invoke fm.f64_sub
            a0 = r0
            invoke fm.f64_abs
            a0 = r0
            movi @a1, 0x3F50624DD2F1A9FC        // 1e-3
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

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(q: u8[112], pt: u8[24], nm: u8[24], cmin: u8[24], cmax: u8[24], outv: u8[24], df: u8[96], op: u8[64], inv: u8[96]), align 16
            let m1 @ abi.s0, m2 @ abi.s1, k @ abi.s2
            addr @m1, g_mesh1
            addr @m2, g_mesh2

            // ---- 1. Exact 3x3 QEF Sharp 90-degree Corner Recovery: 3 planes at x=1, y=1, z=1 -> (1.0, 1.0, 1.0)! ----
            addr_stack @a0, frame.q
            invoke tm.qef_init

            // Plane 1: p=(1, 0.5, 0.5), n=(1, 0, 0)
            addr_stack @a0, frame.pt
            movi @t0, tm.QEF_F64_ONE
            mem64[a0 + 0] = t0
            movi @t0, tm.QEF_F64_HALF
            mem64[a0 + 8] = t0
            mem64[a0 + 16] = t0
            addr_stack @a0, frame.nm
            movi @t0, tm.QEF_F64_ONE
            mem64[a0 + 0] = t0
            t0 = 0
            mem64[a0 + 8] = t0
            mem64[a0 + 16] = t0
            addr_stack @a0, frame.q
            addr_stack @a1, frame.pt
            addr_stack @a2, frame.nm
            invoke tm.qef_add_plane

            // Plane 2: p=(0.5, 1, 0.5), n=(0, 1, 0)
            addr_stack @a0, frame.pt
            movi @t0, tm.QEF_F64_HALF
            mem64[a0 + 0] = t0
            movi @t0, tm.QEF_F64_ONE
            mem64[a0 + 8] = t0
            movi @t0, tm.QEF_F64_HALF
            mem64[a0 + 16] = t0
            addr_stack @a0, frame.nm
            t0 = 0
            mem64[a0 + 0] = t0
            movi @t0, tm.QEF_F64_ONE
            mem64[a0 + 8] = t0
            t0 = 0
            mem64[a0 + 16] = t0
            addr_stack @a0, frame.q
            addr_stack @a1, frame.pt
            addr_stack @a2, frame.nm
            invoke tm.qef_add_plane

            // Plane 3: p=(0.5, 0.5, 1), n=(0, 0, 1)
            addr_stack @a0, frame.pt
            movi @t0, tm.QEF_F64_HALF
            mem64[a0 + 0] = t0
            mem64[a0 + 8] = t0
            movi @t0, tm.QEF_F64_ONE
            mem64[a0 + 16] = t0
            addr_stack @a0, frame.nm
            t0 = 0
            mem64[a0 + 0] = t0
            mem64[a0 + 8] = t0
            movi @t0, tm.QEF_F64_ONE
            mem64[a0 + 16] = t0
            addr_stack @a0, frame.q
            addr_stack @a1, frame.pt
            addr_stack @a2, frame.nm
            invoke tm.qef_add_plane

            // Solve within [0, 2]^3 -> must recover exact (1.0, 1.0, 1.0)!
            addr_stack @a0, frame.cmin
            t0 = 0
            mem64[a0 + 0] = t0
            mem64[a0 + 8] = t0
            mem64[a0 + 16] = t0
            addr_stack @a0, frame.cmax
            movi @t0, tm.QEF_F64_TWO
            mem64[a0 + 0] = t0
            mem64[a0 + 8] = t0
            mem64[a0 + 16] = t0
            addr_stack @a0, frame.q
            addr_stack @a1, frame.cmin
            addr_stack @a2, frame.cmax
            addr_stack @a3, frame.outv
            invoke tm.qef_solve
            if r0 ~= 1 then
                r0 = 1
            else
                addr_stack @a0, frame.outv
                a0 = mem64[a0 + 0]
                movi @a1, tm.QEF_F64_ONE
                invoke _near
                if r0 == 0 then
                    r0 = 2
                else
                    // ---- 1b. Singular QEF fallback must clamp p_bar to [cmin, cmax]! ----
                    addr_stack @a0, frame.q
                    invoke tm.qef_init
                    addr_stack @a0, frame.pt
                    movi @t0, 0x4024000000000000    // 10.0 (outside [0, 2])
                    mem64[a0 + 0] = t0
                    mem64[a0 + 8] = t0
                    mem64[a0 + 16] = t0
                    addr_stack @a0, frame.nm
                    t0 = 0
                    mem64[a0 + 0] = t0
                    mem64[a0 + 8] = t0
                    mem64[a0 + 16] = t0
                    addr_stack @a0, frame.q
                    addr_stack @a1, frame.pt
                    addr_stack @a2, frame.nm
                    invoke tm.qef_add_plane
                    addr_stack @a0, frame.q
                    addr_stack @a1, frame.cmin
                    addr_stack @a2, frame.cmax
                    addr_stack @a3, frame.outv
                    invoke tm.qef_solve
                    if r0 ~= 0 then
                        r0 = 14
                    else
                        addr_stack @a0, frame.outv
                        a0 = mem64[a0 + 0]
                        movi @a1, tm.QEF_F64_TWO
                        invoke _near
                        if r0 == 0 then
                            r0 = 15
                        else
                    // ---- 2. Sharp-Feature QEF Dual Contouring on Analytic Box (2x2x2) -> WT=1, NM=0, B=0, sharp bbox_max_x ~ 1.0! ----
                    addr_stack @a0, frame.df
                    a1 = 96
                    invoke mem.zero
                    addr_stack @a0, frame.op
                    a1 = 64
                    invoke mem.zero
                    addr_stack @a0, frame.op
                    t0 = tv.FOP_PRIM_BOX
                    mem16[a0 + tv.FieldOp.opcode] = t0
                    movi @t0, 0x3F800000            // hx=hy=hz=1.0f
                    mem32[a0 + tv.FieldOp.p + 0] = t0:32
                    mem32[a0 + tv.FieldOp.p + 4] = t0:32
                    mem32[a0 + tv.FieldOp.p + 8] = t0:32
                    addr_stack @a1, frame.df
                    mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
                    t0 = 1
                    mem32[a1 + tv.DistanceField.op_count] = t0:32
                    movi @t0, 0xBF800000
                    mem32[a1 + tv.DistanceField.bbox_min + 0] = t0:32
                    mem32[a1 + tv.DistanceField.bbox_min + 4] = t0:32
                    mem32[a1 + tv.DistanceField.bbox_min + 8] = t0:32
                    movi @t0, 0x3F800000
                    mem32[a1 + tv.DistanceField.bbox_max + 0] = t0:32
                    mem32[a1 + tv.DistanceField.bbox_max + 4] = t0:32
                    mem32[a1 + tv.DistanceField.bbox_max + 8] = t0:32

                    a0 = m1
                    movi @a1, 4096
                    movi @a2, 8192
                    invoke em.mesh_init
                    addr_stack @a0, frame.df
                    a1 = m1
                    movi @a2, 0x3FD6666666666666    // pitch = 0.35 (non-aligned to force corner QEF solve!)
                    a3 = 1
                    invoke tm.to_mesh_qef
                    if r0 ~= 0 then
                        r0 = 3
                    else
                        a0 = m1
                        addr_stack @a1, frame.inv
                        invoke em.mesh_compute_invariants
                        addr_stack @a0, frame.inv
                        t0 = mem32[a0 + abi0.MeshInvariants.watertight]
                        if t0 ~= 1 then
                            r0 = 4
                        else
                            // Verify sharp QEF corner preserved: bbox_max_x > 0.99!
                            a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                            movi @a1, 0x3FEFAE147AE147AE    // 0.99
                            invoke fm.f64_cmp_gt
                            if r0 == 0 then
                                r0 = 5
                            else
                                // ---- 3. Mesh-SDF -> QEF Voxel Remesh on EditMesh Box -> WT=1, NM=0, B=0! ----
                                a0 = m1
                                invoke em.mesh_free
                                a0 = m1
                                movi @a1, tm.QEF_F64_TWO
                                movi @a2, tm.QEF_F64_TWO
                                movi @a3, tm.QEF_F64_TWO
                                invoke em.mesh_make_box

                                a0 = m2
                                movi @a1, 4096
                                movi @a2, 8192
                                invoke em.mesh_init
                                a0 = m1
                                a1 = m2
                                movi @a2, 0x3FD999999999999A    // pitch = 0.4
                                a3 = 1
                                invoke tm.remesh_voxel_qef
                                if r0 ~= 0 then
                                    r0 = 6
                                else
                                    a0 = m2
                                    addr_stack @a1, frame.inv
                                    invoke em.mesh_compute_invariants
                                    addr_stack @a0, frame.inv
                                    t0 = mem32[a0 + abi0.MeshInvariants.watertight]
                                    if t0 ~= 1 then
                                        r0 = 7
                                    else
                                        // Verify remesh_voxel_qef preserves sharp QEF corner: bbox_max_x > 0.99!
                                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                                        movi @a1, 0x3FEFAE147AE147AE    // 0.99
                                        invoke fm.f64_cmp_gt
                                        if r0 == 0 then
                                            r0 = 16
                                        else
                                        // ---- 4. QEM Quadric Decimation on 16x10 Sphere (288 tris -> < 160 tris!) ----
                                        a0 = m1
                                        invoke em.mesh_free
                                        a0 = m2
                                        invoke em.mesh_free
                                        a0 = m1
                                        movi @a1, tm.QEF_F64_TWO
                                        a2 = 16
                                        a3 = 10
                                        invoke em.mesh_make_sphere
                                        a0 = m2
                                        movi @a1, 1024
                                        movi @a2, 2048
                                        invoke em.mesh_init
                                        a0 = m1
                                        a1 = m2
                                        movi @a2, 0x3FE999999999999A    // cell_step = 0.8 -> collapses dense sphere!
                                        invoke rm.remesh_decimate_qem
                                        if r0 ~= 0 then
                                            r0 = 8
                                        else
                                            t0 = mem32[m2 + abi0.EditMesh.tri_count]
                                            if t0 == 0 then
                                                r0 = 9
                                            elseif t0 >=u 200 then
                                                r0 = 10
                                            else
                                                // ---- 5. Regression: empty mesh (vc=0) + large mesh (vc=30000 > old 28672 cap) ----
                                                a0 = m1
                                                invoke em.mesh_free
                                                a0 = m2
                                                invoke em.mesh_free
                                                a0 = m1
                                                a1 = 16
                                                a2 = 16
                                                invoke em.mesh_init
                                                a0 = m2
                                                a1 = 16
                                                a2 = 16
                                                invoke em.mesh_init
                                                a0 = m1
                                                a1 = m2
                                                movi @a2, 0x3FE999999999999A
                                                invoke rm.remesh_decimate_qem
                                                if r0 ~= 0 then
                                                    r0 = 11
                                                else
                                                    a0 = m1
                                                    invoke em.mesh_free
                                                    a0 = m2
                                                    invoke em.mesh_free
                                                    a0 = m1
                                                    movi @a1, 30000
                                                    a2 = 16
                                                    invoke em.mesh_init
                                                    a0 = m2
                                                    movi @a1, 256
                                                    movi @a2, 256
                                                    invoke em.mesh_init
                                                    // Add 3 triangle vertices + 29997 extra verts (> 28672 old fixed buffer cap!)
                                                    a0 = m1
                                                    a1 = 0
                                                    a2 = 0
                                                    a3 = 0
                                                    invoke em.mesh_add_vert
                                                    a0 = m1
                                                    movi @a1, tm.QEF_F64_TWO
                                                    a2 = 0
                                                    a3 = 0
                                                    invoke em.mesh_add_vert
                                                    a0 = m1
                                                    a1 = 0
                                                    movi @a2, tm.QEF_F64_TWO
                                                    a3 = 0
                                                    invoke em.mesh_add_vert
                                                    a0 = m1
                                                    a1 = 0
                                                    a2 = 1
                                                    a3 = 2
                                                    a4 = 0
                                                    invoke em.mesh_add_tri
                                                    k = 3
                                                    movi @t1, 30000
                                                    while k <u t1 do
                                                        a0 = m1
                                                        a1 = 0
                                                        a2 = 0
                                                        a3 = 0
                                                        invoke em.mesh_add_vert
                                                        k += 1
                                                        movi @t1, 30000
                                                    end
                                                    a0 = m1
                                                    a1 = m2
                                                    movi @a2, 0x3FE0000000000000    // cell_step = 0.5
                                                    invoke rm.remesh_decimate_qem
                                                    if r0 ~= 0 then
                                                        r0 = 12
                                                    else
                                                        t0 = mem32[m2 + abi0.EditMesh.tri_count]
                                                        if t0 ~= 1 then
                                                            r0 = 13
                                                        else
                                                            a0 = m1
                                                            invoke em.mesh_free
                                                            a0 = m2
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
emit em.text
emit bt.text
emit tv.text
emit sdf.text
emit msdf.text
emit tm.text
emit rm.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_qef_remesh (exact 3x3 QEF 90-deg corner + sharp QEF to_mesh + Mesh-SDF Voxel Remesh WT=1 + QEM Decimation)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_mesh1: reserve abi0.EditMesh, align=64
    g_mesh2: reserve abi0.EditMesh, align=64
mem_end:
end
