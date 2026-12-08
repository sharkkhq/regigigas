// tests/test_brick_vox.asm — Dual-Arch Verification of Unified 2-Level Sparse BrickTree (Voxels + f16 SDF),
//                            Mesh <-> Voxel Coexistence & MagicaVoxel (.vox v150) Round-Trip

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
import "std/ds/bytebuf.asm" as bb
import "std/math_f16.asm" as f16
import "std/math_f64.asm" as math
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/brick_tree.asm" as bt
import "src/l6_io/codec_vox.asm" as vox

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1792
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

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let tr1 @ abi.s0, tr2 @ abi.s1, mp @ abi.s2, bbp @ abi.s3
            addr @tr1, g_tree1
            addr @tr2, g_tree2
            addr @mp, g_mesh
            addr @bbp, g_vox_bb

            // 1. Init BrickTree & test sparse negative/positive tiles + f16 DistanceBrick!
            a0 = tr1
            movi @a1, 0x3FD0000000000000        // 0.25 m voxel size
            a2 = 4096
            invoke bt.brick_tree_init
            if r0 ~= 0 then
                r0 = 1
            else
                // Sparse voxel at (-5, 3, -10) -> tile (-1, 0, -1)
                a0 = tr1
                a1 = -5
                a2 = 3
                a3 = -10
                a4 = 2
                invoke bt.brick_set_voxel
                a0 = tr1
                a1 = -5
                a2 = 3
                a3 = -10
                invoke bt.brick_get_voxel
                if r0 ~= 2 then
                    r0 = 2
                else
                    // Sparse f16 SDF at (40, -12, 7) -> 1.5f (0x3FC00000) round-trip!
                    a0 = tr1
                    a1 = 40
                    a2 = -12
                    a3 = 7
                    movi @a4, 0x3FC00000
                    invoke bt.brick_set_sdf_f32
                    a0 = tr1
                    a1 = 40
                    a2 = -12
                    a3 = 7
                    invoke bt.brick_get_sdf_f32
                    if r1 ~= 1 then
                        r0 = 3
                    else
                        movi @t0, 0x3FC00000
                        if r0 ~= t0 then
                            r0 = 4
                        else
                            // Regression: writing SDF to a voxel slot and voxel to an SDF slot must return REGI_ERR_INVAL without corrupting data
                            a0 = tr1
                            a1 = -5
                            a2 = 3
                            a3 = -10
                            movi @a4, 0x3FC00000
                            invoke bt.brick_set_sdf_f32
                            t0 = abi0.REGI_ERR_INVAL
                            if r0 ~= t0 then
                                r0 = 20
                            else
                                a0 = tr1
                                a1 = -5
                                a2 = 3
                                a3 = -10
                                invoke bt.brick_get_voxel
                                if r0 ~= 2 then
                                    r0 = 21
                                else
                                    a0 = tr1
                                    a1 = 40
                                    a2 = -12
                                    a3 = 7
                                    a4 = 5
                                    invoke bt.brick_set_voxel
                                    t0 = abi0.REGI_ERR_INVAL
                                    if r0 ~= t0 then
                                        r0 = 22
                                    else
                                        a0 = tr1
                                        a1 = 40
                                        a2 = -12
                                        a3 = 7
                                        invoke bt.brick_get_sdf_f32
                                        movi @t0, 0x3FC00000
                                        if r1 ~= 1 then
                                            r0 = 23
                                        elseif r0 ~= t0 then
                                            r0 = 24
                                        else
                                            a0 = tr1
                                            invoke bt.brick_tree_destroy

                            // 2. Mesh -> BrickTree (8x8x8 box = 512 voxels!) -> .vox -> BrickTree -> Watertight EditMesh!
                            a0 = tr1
                            movi @a1, 0x3FD0000000000000
                            a2 = 4096
                            invoke bt.brick_tree_init

                            a0 = mp
                            movi @a1, fm.F64_TWO
                            movi @a2, fm.F64_TWO
                            movi @a3, fm.F64_TWO
                            invoke em.mesh_make_box

                            a0 = mp
                            a1 = tr1
                            a2 = 8
                            a3 = 2
                            invoke bt.brick_voxelize_mesh
                            t0 = mem32[tr1 + bt.BrickTree.voxel_count]
                            if t0 ~= 512 then
                                r0 = 5
                            else
                                a0 = mp
                                invoke em.mesh_free

                                // Encode MagicaVoxel 150 .vox (exact 20 + 24 + 16 + 4*512 + 1036 = 3144 bytes!)
                                a0 = bbp
                                addr @a1, g_vox_buf
                                movi @a2, 65536
                                invoke bb.init
                                a0 = tr1
                                a1 = bbp
                                invoke vox.export_vox_tree
                                if r0 ~= 0 then
                                    r0 = 6
                                else
                                    a0 = bbp
                                    invoke bb.len
                                    movi @t0, 3144
                                    if r0 ~= t0 then
                                        r0 = 7
                                    else
                                        // Decode .vox back into tr2 and verify 512 voxels!
                                        a0 = tr2
                                        movi @a1, 0x3FD0000000000000
                                        a2 = 4096
                                        invoke bt.brick_tree_init

                                        addr @a0, g_vox_buf
                                        movi @a1, 3144
                                        a2 = tr2
                                        invoke vox.import_vox
                                        if r0 ~= 0 then
                                            r0 = 8
                                        else
                                            t0 = mem32[tr2 + bt.BrickTree.voxel_count]
                                            if t0 ~= 512 then
                                                r0 = 9
                                            else
                                                // Convert tr2 voxels -> exposed-face-culled watertight EditMesh!
                                                // 8x8x8 cube has 6 * 64 = 384 exposed quads = 768 triangles (interior faces culled!)
                                                a0 = tr2
                                                a1 = mp
                                                invoke bt.brick_voxels_to_mesh
                                                if r0 ~= 0 then
                                                    r0 = 10
                                                else
                                                    a0 = mp
                                                    addr @a1, g_inv
                                                    invoke em.mesh_compute_invariants
                                                    addr @a0, g_inv
                                                    t0 = mem32[a0 + abi0.MeshInvariants.watertight]
                                                    if t0 ~= 1 then
                                                        r0 = 11
                                                    else
                                                        t0 = mem32[a0 + abi0.MeshInvariants.f_count]
                                                        movi @t1, 768
                                                        if t0 ~= t1 then
                                                            r0 = 12
                                                        else
                                                            a0 = mp
                                                            invoke em.mesh_free
                                                            a0 = tr2
                                                            invoke bt.brick_tree_destroy
                                                            a0 = tr1
                                                            invoke bt.brick_tree_destroy

                                                            // 3. Regression: 2 sparse voxels at (0,0,0) and (1000,1000,1000) -> zero OOM, 24 tris, WT=1!
                                                            a0 = tr1
                                                            movi @a1, fm.F64_ONE
                                                            a2 = 4096
                                                            invoke bt.brick_tree_init
                                                            if r0 ~= 0 then
                                                                r0 = 25
                                                            else
                                                                a0 = tr1
                                                                a1 = 0
                                                                a2 = 0
                                                                a3 = 0
                                                                a4 = 1
                                                                invoke bt.brick_set_voxel
                                                                a0 = tr1
                                                                movi @a1, 1000
                                                                movi @a2, 1000
                                                                movi @a3, 1000
                                                                a4 = 2
                                                                invoke bt.brick_set_voxel
                                                                a0 = tr1
                                                                a1 = mp
                                                                invoke bt.brick_voxels_to_mesh
                                                                if r0 ~= 0 then
                                                                    r0 = 26
                                                                else
                                                                    a0 = mp
                                                                    addr @a1, g_inv
                                                                    invoke em.mesh_compute_invariants
                                                                    addr @a0, g_inv
                                                                    t0 = mem32[a0 + abi0.MeshInvariants.f_count]
                                                                    t1 = mem32[a0 + abi0.MeshInvariants.watertight]
                                                                    if t0 ~= 24 then
                                                                        r0 = 27
                                                                    elseif t1 ~= 1 then
                                                                        r0 = 28
                                                                    else
                                                                        a0 = mp
                                                                        invoke em.mesh_free
                                                                        a0 = tr1
                                                                        invoke bt.brick_tree_destroy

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
        ret
    end

emit mem.text
emit atom.text
emit linux.text
emit slab.text
emit slab.linux
emit bb.text
emit f16.text
emit math.text
emit blake3.text
emit fm.text
emit em.text
emit bt.text
emit vox.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_brick_vox (2-level sparse BrickTree, f16 SDF, Mesh->512 voxels->.vox 3144B->BrickTree->WT=ok 768-tri mesh)\n"
s_pass_end:
emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_tree1:   reserve bt.BrickTree, align=8
    g_tree2:   reserve bt.BrickTree, align=8
    g_mesh:    reserve abi0.EditMesh, align=8
    g_inv:     reserve abi0.MeshInvariants, align=8
    g_vox_bb:  reserve bb.ByteBuf, align=8
    g_vox_buf: reserve u8[65536], align=16
mem_end:
end
