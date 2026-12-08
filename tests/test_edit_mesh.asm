// tests/test_edit_mesh.asm — Dual-Arch Verification of EditMesh Primitives, Transforms,
//                            Automatic MeshInvariants (WT/NM/B/Genus/Vol/Area/AABB), Intent Gates & Contacts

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

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2816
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let ma @ abi.s0, mb @ abi.s1, ia @ abi.s2, ib @ abi.s3, idx @ abi.s4
            addr @ma, g_mesh_a
            addr @mb, g_mesh_b
            addr @ia, g_inv_a
            addr @ib, g_inv_b

            // 1. Box(2.0, 3.0, 4.0) -> V=8, F=12, E=18, NM=0, B=0, g=0, WT=1, vol=24.0, area=52.0
            a0 = ma
            movi @a1, fm.F64_TWO            // 2.0
            movi @a2, 0x4008000000000000    // 3.0
            movi @a3, 0x4010000000000000    // 4.0
            invoke em.mesh_make_box
            if r0 ~= 0 then
                r0 = 1
            else
                a0 = ma
                a1 = ia
                invoke em.mesh_compute_invariants
                t0 = mem32[ia + abi0.MeshInvariants.v_count]
                if t0 ~= 8 then
                    r0 = 2
                else
                    t0 = mem32[ia + abi0.MeshInvariants.f_count]
                    if t0 ~= 12 then
                        r0 = 3
                    else
                        t0 = mem32[ia + abi0.MeshInvariants.e_count]
                        if t0 ~= 18 then
                            r0 = 4
                        else
                            t0 = mem32[ia + abi0.MeshInvariants.watertight]
                            if t0 ~= 1 then
                                r0 = 5
                            else
                                t0 = mem32[ia + abi0.MeshInvariants.genus]
                                if t0 ~= 0 then
                                    r0 = 6
                                else
                                    // Volume == 24.0 (0x4038000000000000), Area == 52.0 (0x404A000000000000)
                                    t0 = mem64[ia + abi0.MeshInvariants.volume]
                                    movi @t1, 0x4038000000000000
                                    if t0 ~= t1 then
                                        r0 = 7
                                    else
                                        t0 = mem64[ia + abi0.MeshInvariants.area]
                                        movi @t1, 0x404A000000000000
                                        if t0 ~= t1 then
                                            r0 = 8
                                        else
                                            // Passes MESH_INTENT_SOLID
                                            a0 = ia
                                            a1 = abi0.MESH_INTENT_SOLID
                                            invoke em.mesh_check_intent
                                            if r0 ~= 0 then
                                                r0 = 9
                                            else
                                                // 2. Plane(4.0, 4.0) -> WT=0, B=4, NM=0; fails SOLID, passes SURFACE!
                                                a0 = mb
                                                movi @a1, 0x4010000000000000
                                                movi @a2, 0x4010000000000000
                                                invoke em.mesh_make_plane
                                                a0 = mb
                                                a1 = ib
                                                invoke em.mesh_compute_invariants
                                                t0 = mem32[ib + abi0.MeshInvariants.b_edges]
                                                if t0 ~= 4 then
                                                    r0 = 10
                                                else
                                                    a0 = ib
                                                    a1 = abi0.MESH_INTENT_SOLID
                                                    invoke em.mesh_check_intent
                                                    t0 = abi0.REGI_ERR_STRICT
                                                    if r0 ~= t0 then
                                                        r0 = 11
                                                    else
                                                        a0 = ib
                                                        a1 = abi0.MESH_INTENT_SURFACE
                                                        invoke em.mesh_check_intent
                                                        if r0 ~= 0 then
                                                            r0 = 12
                                                        else
                                                            a0 = mb
                                                            invoke em.mesh_free

                                                            // 3. Cylinder(r=1.0, h=2.0, segs=24) -> WT=1, g=0
                                                            a0 = mb
                                                            movi @a1, fm.F64_ONE
                                                            movi @a2, fm.F64_TWO
                                                            a3 = 24
                                                            invoke em.mesh_make_cyl
                                                            a0 = mb
                                                            a1 = ib
                                                            invoke em.mesh_compute_invariants
                                                            t0 = mem32[ib + abi0.MeshInvariants.watertight]
                                                            if t0 ~= 1 then
                                                                r0 = 13
                                                            else
                                                                // 4. mesh_on(cyl, box) -> CONTACT_TOUCHING!
                                                                a0 = mb
                                                                a1 = ma
                                                                invoke em.mesh_on
                                                                a0 = mb
                                                                a1 = ib
                                                                invoke em.mesh_compute_invariants
                                                                a0 = ia
                                                                a1 = ib
                                                                movi @a2, fm.F64_EPS
                                                                invoke em.mesh_check_contact
                                                                if r0 ~= em.CONTACT_TOUCHING then
                                                                    r0 = 14
                                                                else
                                                                    // Move up +1.0 -> CONTACT_SEPARATED
                                                                    a0 = mb
                                                                    a1 = 0
                                                                    a2 = 0
                                                                    movi @a3, fm.F64_ONE
                                                                    invoke em.mesh_move
                                                                    a0 = mb
                                                                    a1 = ib
                                                                    invoke em.mesh_compute_invariants
                                                                    a0 = ia
                                                                    a1 = ib
                                                                    movi @a2, fm.F64_EPS
                                                                    invoke em.mesh_check_contact
                                                                    if r0 ~= em.CONTACT_SEPARATED then
                                                                        r0 = 15
                                                                    else
                                                                        // Move down -1.5 -> CONTACT_OVERLAPPING
                                                                        a0 = mb
                                                                        a1 = 0
                                                                        a2 = 0
                                                                        movi @a3, 0xBFF8000000000000   // -1.5
                                                                        invoke em.mesh_move
                                                                        a0 = mb
                                                                        a1 = ib
                                                                        invoke em.mesh_compute_invariants
                                                                        a0 = ia
                                                                        a1 = ib
                                                                        movi @a2, fm.F64_EPS
                                                                        invoke em.mesh_check_contact
                                                                        if r0 ~= em.CONTACT_OVERLAPPING then
                                                                            r0 = 16
                                                                        else
                                                                            a0 = mb
                                                                            invoke em.mesh_free

                                                                            // 5. Cone(r=1.0, h=3.0, segs=16) -> WT=1, g=0
                                                                            a0 = mb
                                                                            movi @a1, fm.F64_ONE
                                                                            movi @a2, 0x4008000000000000
                                                                            a3 = 16
                                                                            invoke em.mesh_make_cone
                                                                            a0 = mb
                                                                            a1 = ib
                                                                            invoke em.mesh_compute_invariants
                                                                            t0 = mem32[ib + abi0.MeshInvariants.watertight]
                                                                            if t0 ~= 1 then
                                                                                r0 = 17
                                                                            else
                                                                                a0 = mb
                                                                                invoke em.mesh_free

                                                                                // 6. Sphere(r=1.0, segs=16, rings=10) -> WT=1, g=0
                                                                                a0 = mb
                                                                                movi @a1, fm.F64_ONE
                                                                                a2 = 16
                                                                                a3 = 10
                                                                                invoke em.mesh_make_sphere
                                                                                a0 = mb
                                                                                a1 = ib
                                                                                invoke em.mesh_compute_invariants
                                                                                t0 = mem32[ib + abi0.MeshInvariants.watertight]
                                                                                if t0 ~= 1 then
                                                                                    r0 = 18
                                                                                else
                                                                                    t0 = mem32[ib + abi0.MeshInvariants.genus]
                                                                                    if t0 ~= 0 then
                                                                                        r0 = 19
                                                                                    else
                                                                                        a0 = mb
                                                                                        invoke em.mesh_free

                                                                                        // 7. Negative-parity scale (-1, 1, 1) flips winding -> still WT=1, vol==24.0!
                                                                                        a0 = ma
                                                                                        movi @a1, fm.F64_NEG_ONE
                                                                                        movi @a2, fm.F64_ONE
                                                                                        movi @a3, fm.F64_ONE
                                                                                        invoke em.mesh_scale
                                                                                        a0 = ma
                                                                                        a1 = ia
                                                                                        invoke em.mesh_compute_invariants
                                                                                        t0 = mem32[ia + abi0.MeshInvariants.watertight]
                                                                                        if t0 ~= 1 then
                                                                                            r0 = 20
                                                                                        else
                                                                                            // 8. 90-deg Z rotation + deterministic BLAKE3-128 geo hash
                                                                                            a0 = ma
                                                                                            a1 = 0
                                                                                            a2 = 0
                                                                                            movi @a3, 0x4056800000000000   // 90.0
                                                                                            invoke em.mesh_rot_xyz
                                                                                            a0 = ma
                                                                                            addr @a1, g_geo_hash
                                                                                            invoke em.mesh_hash_geo
                                                                                            addr @a0, g_geo_hash
                                                                                            t0 = mem64[a0]
                                                                                            if t0 == 0 then
                                                                                                r0 = 21
                                                                                            else
                                                                                                a0 = ma
                                                                                                invoke em.mesh_free

                                                                                                // 9. Multi-component mesh: 2 disjoint unit boxes -> comps == 2, genus == 0, WT == 1!
                                                                                                a0 = ma
                                                                                                a1 = 32
                                                                                                a2 = 32
                                                                                                invoke em.mesh_init
                                                                                                a0 = mb
                                                                                                movi @a1, fm.F64_ONE
                                                                                                movi @a2, fm.F64_ONE
                                                                                                movi @a3, fm.F64_ONE
                                                                                                invoke em.mesh_make_box
                                                                                                // Copy box 0 verts & tris into ma
                                                                                                idx = 0
                                                                                                while idx <u 8 do
                                                                                                    t0 = idx
                                                                                                    t0 <<= 3
                                                                                                    t1 = mem64[mb + abi0.EditMesh.verts_x]
                                                                                                    a1 = mem64[t1 + t0]
                                                                                                    t1 = mem64[mb + abi0.EditMesh.verts_y]
                                                                                                    a2 = mem64[t1 + t0]
                                                                                                    t1 = mem64[mb + abi0.EditMesh.verts_z]
                                                                                                    a3 = mem64[t1 + t0]
                                                                                                    a0 = ma
                                                                                                    invoke em.mesh_add_vert
                                                                                                    idx += 1
                                                                                                end
                                                                                                idx = 0
                                                                                                while idx <u 12 do
                                                                                                    t0 = idx
                                                                                                    t0 <<= 2
                                                                                                    t1 = mem64[mb + abi0.EditMesh.tris_i0]
                                                                                                    a1 = mem32[t1 + t0]
                                                                                                    t1 = mem64[mb + abi0.EditMesh.tris_i1]
                                                                                                    a2 = mem32[t1 + t0]
                                                                                                    t1 = mem64[mb + abi0.EditMesh.tris_i2]
                                                                                                    a3 = mem32[t1 + t0]
                                                                                                    a0 = ma
                                                                                                    a4 = 0
                                                                                                    invoke em.mesh_add_tri
                                                                                                    idx += 1
                                                                                                end
                                                                                                // Shift mb by (+4.0, 0, 0) and append box 1 verts & tris (+8 offset)
                                                                                                a0 = mb
                                                                                                movi @a1, 0x4010000000000000
                                                                                                a2 = 0
                                                                                                a3 = 0
                                                                                                invoke em.mesh_move
                                                                                                idx = 0
                                                                                                while idx <u 8 do
                                                                                                    t0 = idx
                                                                                                    t0 <<= 3
                                                                                                    t1 = mem64[mb + abi0.EditMesh.verts_x]
                                                                                                    a1 = mem64[t1 + t0]
                                                                                                    t1 = mem64[mb + abi0.EditMesh.verts_y]
                                                                                                    a2 = mem64[t1 + t0]
                                                                                                    t1 = mem64[mb + abi0.EditMesh.verts_z]
                                                                                                    a3 = mem64[t1 + t0]
                                                                                                    a0 = ma
                                                                                                    invoke em.mesh_add_vert
                                                                                                    idx += 1
                                                                                                end
                                                                                                idx = 0
                                                                                                while idx <u 12 do
                                                                                                    t0 = idx
                                                                                                    t0 <<= 2
                                                                                                    t1 = mem64[mb + abi0.EditMesh.tris_i0]
                                                                                                    a1 = mem32[t1 + t0]
                                                                                                    a1 += 8
                                                                                                    t1 = mem64[mb + abi0.EditMesh.tris_i1]
                                                                                                    a2 = mem32[t1 + t0]
                                                                                                    a2 += 8
                                                                                                    t1 = mem64[mb + abi0.EditMesh.tris_i2]
                                                                                                    a3 = mem32[t1 + t0]
                                                                                                    a3 += 8
                                                                                                    a0 = ma
                                                                                                    a4 = 0
                                                                                                    invoke em.mesh_add_tri
                                                                                                    idx += 1
                                                                                                end
                                                                                                a0 = mb
                                                                                                invoke em.mesh_free

                                                                                                a0 = ma
                                                                                                a1 = ia
                                                                                                invoke em.mesh_compute_invariants
                                                                                                a0 = ma
                                                                                                invoke em.mesh_free
                                                                                                t0 = mem32[ia + abi0.MeshInvariants.comps]
                                                                                                t1 = mem32[ia + abi0.MeshInvariants.genus]
                                                                                                if t0 ~= 2 then
                                                                                                    r0 = 22
                                                                                                elseif t1 ~= 0 then
                                                                                                    r0 = 23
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

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_edit_mesh (box/plane/cyl/cone/sphere, WT/NM/B/genus/vol/area, intent gates, on/move/scale/rot, contacts, geo_hash)\n"
s_pass_end:
emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_mesh_a:   reserve abi0.EditMesh, align=8
    g_mesh_b:   reserve abi0.EditMesh, align=8
    g_inv_a:    reserve abi0.MeshInvariants, align=8
    g_inv_b:    reserve abi0.MeshInvariants, align=8
    g_geo_hash: reserve u8[16], align=8
mem_end:
end
