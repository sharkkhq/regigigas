// tests/test_anim_glb.asm — Dual-Arch Verification of Native glTF 2.0 Skeletal Animation Evaluator & 4-Bone LBS Skinner
// Tests:
//   1. Rejects EditMesh without MESH_FLAG_HAS_EXTRA (returns REGI_ERR_INVAL)
//   2. Synthetic non-topological 2-bone animation GLB:
//      - Node 0 is child of Node 1 (non-topological order!)
//      - Node 1 default TRS parsed from JSON including negative & scientific notation (2.220446049250313e-16)
//      - Shortest-arc quaternion nlerp across negative dot product (dot < 0)
//      - Time wrapping modulo t_last (t=2.5 mod 1.0 == 0.5)
//      - 2-bone LBS blend (w0=0.75, w1=0.25) + glTF Y-up -> Regigigas Z-up conversion
//      - Exact output check against analytical reference within 1e-4
//   3. Real EQ2 character animation (when /tmp/opencode/eq2_showcase exists):
//      - Loads humanfemale.glb (23,024 verts, 151 joints) via iglb.glb_load_file_jailed
//      - Applies 2hs_idle-humanfemale_l0.glb via aglb.glb_apply_anim_jailed at t=0.0 and t=2.5,
//        verifying vertex 0 matches Python reference within 1e-4 on all 3 axes!
//      - Applies peaceful_idle_short-humanfemale_l0.glb (16,512 JSON tokens!) at t=1.0,
//        verifying REGI_OK and valid human Z-up height!

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "std/math_f64.asm" as math
import "std/parse.asm" as prs
import "std/json.asm" as js
import "std/compress/deflate.asm" as def
import "std/gfx/png.asm" as png
import "std/crypto/blake3.asm" as blake3
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l6_io/import_glb.asm" as iglb
import "src/l6_io/anim_glb.asm" as aglb

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract check_close
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 6144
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

// check_close(arg0=a_f64, arg1=b_f64, arg2=tol_f64) -> ret0=1 if |a-b| <= tol else 0
align 4
check_close:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, align 16
            let tol @ abi.s0
            tol = a2
            invoke fm.f64_sub
            t0 = r0
            a0 = t0
            invoke fm.f64_abs
            t0 = r0
            a0 = t0
            a1 = tol
            invoke fm.f64_cmp_le
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rc: i64, rfd: i64), align 16
            let mp @ abi.s0, xp @ abi.s1, p @ abi.s2, tol @ abi.s3
            t0 = 1
            mem64[stack + frame.rc] = t0
            movi @tol, 0x3D719799812DEA11           // 1e-12 near-bit-exact f64 tolerance

            // ---- Test 1: Reject EditMesh without MESH_FLAG_HAS_EXTRA ----
            addr @mp, g_syn_mesh
            a0 = mp
            a1 = 64
            a2 = 64
            invoke em.mesh_init
            t0 = r0
            if t0 == 0 then
                a0 = mp
                movi @a1, fm.F64_ONE
                a2 = fm.F64_ZERO
                a3 = fm.F64_ZERO
                invoke em.mesh_add_vert

                addr @a0, s_syn_glb
                addr @a1, s_syn_glb_end
                a1 -= a0
                movi @a2, 0x4004000000000000        // 2.5
                a3 = mp
                invoke aglb.glb_apply_anim_buf
                t0 = r0
                t1 = abi0.REGI_ERR_INVAL
                if t0 ~= t1 then
                    t0 = 10
                    mem64[stack + frame.rc] = t0
                else
                    // ---- Test 2: Synthetic 2-bone non-topological shortest-arc + wrap test ----
                    addr @xp, g_syn_extra
                    a0 = xp
                    a1 = abi0.MeshExtra.SIZE
                    invoke mem.zero

                    // rest_xyz[0] = (1.0f, 0.0f, 0.0f)
                    addr @p, g_syn_rest
                    movi @t0, 0x3F800000
                    mem32[p + 0] = t0:32
                    t0 = 0
                    mem32[p + 4] = t0:32
                    mem32[p + 8] = t0:32
                    mem64[xp + abi0.MeshExtra.rest_xyz] = p

                    // joints[0] = [0, 1, 0, 0]
                    addr @p, g_syn_joints
                    t0 = 0
                    mem16[p + 0] = t0
                    t0 = 1
                    mem16[p + 2] = t0
                    t0 = 0
                    mem16[p + 4] = t0
                    mem16[p + 6] = t0
                    mem64[xp + abi0.MeshExtra.joints] = p

                    // weights[0] = [0.75f, 0.25f, 0.0f, 0.0f]
                    addr @p, g_syn_weights
                    movi @t0, 0x3F400000            // 0.75f
                    mem32[p + 0] = t0:32
                    movi @t0, 0x3E800000            // 0.25f
                    mem32[p + 4] = t0:32
                    t0 = 0
                    mem32[p + 8] = t0:32
                    mem32[p + 12] = t0:32
                    mem64[xp + abi0.MeshExtra.weights] = p

                    // ibms[0..1] = two 4x4 Identity matrices (f32)
                    addr @a0, g_syn_ibms
                    a1 = 128
                    invoke mem.zero
                    addr @p, g_syn_ibms
                    movi @t0, 0x3F800000            // 1.0f
                    mem32[p + 0] = t0:32
                    mem32[p + 20] = t0:32
                    mem32[p + 40] = t0:32
                    mem32[p + 60] = t0:32
                    mem32[p + 64] = t0:32
                    mem32[p + 84] = t0:32
                    mem32[p + 104] = t0:32
                    mem32[p + 124] = t0:32
                    mem64[xp + abi0.MeshExtra.ibms] = p

                    t0 = 2
                    mem32[xp + abi0.MeshExtra.joint_count] = t0:32
                    t0 = 1
                    mem32[xp + abi0.MeshExtra.vert_count] = t0:32

                    // Attach MeshExtra to EditMesh
                    t0 = abi0.MESH_FLAG_HAS_EXTRA
                    mem32[mp + abi0.EditMesh.flags] = t0:32
                    mem64[mp + abi0.EditMesh.name_off] = xp

                    // Evaluate at t = 2.5 (wraps mod 1.0 -> 0.5)
                    addr @a0, s_syn_glb
                    addr @a1, s_syn_glb_end
                    a1 -= a0
                    movi @a2, 0x4004000000000000    // 2.5
                    a3 = mp
                    invoke aglb.glb_apply_anim_buf
                    t0 = r0
                    if t0 ~= 0 then
                        t0 = 20
                        mem64[stack + frame.rc] = t0
                    else
                        // Expected Z-up (with scale=2.0 on X): vx=3.06066017929880, vy=3.0, vz=3.06066016426084
                        p = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[p + 0]
                        movi @a1, 0x40087C3B67721015
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 21
                            mem64[stack + frame.rc] = t0
                        else
                            p = mem64[mp + abi0.EditMesh.verts_y]
                            a0 = mem64[p + 0]
                            movi @a1, 0x4008000000000000
                            a2 = tol
                            invoke check_close
                            t0 = r0
                            if t0 == 0 then
                                t0 = 22
                                mem64[stack + frame.rc] = t0
                            else
                                p = mem64[mp + abi0.EditMesh.verts_z]
                                a0 = mem64[p + 0]
                                movi @a1, 0x40087C3B656D5CC5
                                a2 = tol
                                invoke check_close
                                t0 = r0
                                if t0 == 0 then
                                    t0 = 23
                                    mem64[stack + frame.rc] = t0
                                else
                                    // Synthetic test PASSED!
                                    t0 = 0
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                        end
                    end
                end
                // Clear flags before mesh_free so it does not try to munmap static g_syn_extra
                t0 = 0
                mem32[mp + abi0.EditMesh.flags] = t0:32
                mem64[mp + abi0.EditMesh.name_off] = t0
                a0 = mp
                invoke em.mesh_free
            end

            // ---- Test 3: Real EverQuest 2 GLB Character + 2 Real Animations ----
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                movi @a0, sys.AT_FDCWD
                addr @a1, s_eq2_dir
                movi @a2, sys.O_RDONLY | sys.O_DIRECTORY
                a3 = 0
                invoke linux.openat
                t0 = r0
                if t0 >=s 0 then
                    mem64[stack + frame.rfd] = t0
                    addr @mp, g_hf_mesh

                    a0 = t0
                    addr @a1, s_hf_glb
                    addr @a2, s_hf_glb_end
                    a2 -= a1
                    a3 = mp
                    invoke iglb.glb_load_file_jailed
                    t0 = r0
                    if t0 ~= 0 then
                        t0 = 30
                        mem64[stack + frame.rc] = t0
                    else
                        // Apply 2hs_idle-humanfemale_l0.glb at t = 0.0
                        a0 = mem64[stack + frame.rfd]
                        addr @a1, s_anim_2hs
                        addr @a2, s_anim_2hs_end
                        a2 -= a1
                        a3 = fm.F64_ZERO
                        a4 = mp
                        invoke aglb.glb_apply_anim_jailed
                        t0 = r0
                        if t0 ~= 0 then
                            t0 = 31
                            mem64[stack + frame.rc] = t0
                        else
                            // Check v[0] at t=0.0 against normalized Python reference (1e-12!)
                            p = mem64[mp + abi0.EditMesh.verts_x]
                            a0 = mem64[p + 0]
                            movi @a1, 0xBFC0DFEE9D815065
                            a2 = tol
                            invoke check_close
                            t0 = r0
                            if t0 == 0 then
                                t0 = 32
                                mem64[stack + frame.rc] = t0
                            else
                                p = mem64[mp + abi0.EditMesh.verts_y]
                                a0 = mem64[p + 0]
                                movi @a1, 0x3FC74814E66125B0
                                a2 = tol
                                invoke check_close
                                t0 = r0
                                if t0 == 0 then
                                    t0 = 33
                                    mem64[stack + frame.rc] = t0
                                else
                                    p = mem64[mp + abi0.EditMesh.verts_z]
                                    a0 = mem64[p + 0]
                                    movi @a1, 0x3FF5A68B8BDE821F
                                    a2 = tol
                                    invoke check_close
                                    t0 = r0
                                    if t0 == 0 then
                                        t0 = 34
                                        mem64[stack + frame.rc] = t0
                                    else
                                        // Apply 2hs_idle-humanfemale_l0.glb at t = 2.5
                                        a0 = mem64[stack + frame.rfd]
                                        addr @a1, s_anim_2hs
                                        addr @a2, s_anim_2hs_end
                                        a2 -= a1
                                        movi @a3, 0x4004000000000000    // 2.5
                                        a4 = mp
                                        invoke aglb.glb_apply_anim_jailed
                                        t0 = r0
                                        if t0 ~= 0 then
                                            t0 = 35
                                            mem64[stack + frame.rc] = t0
                                        else
                                            // Check v[0] at t=2.5 against normalized Python reference (1e-12!)
                                            p = mem64[mp + abi0.EditMesh.verts_x]
                                            a0 = mem64[p + 0]
                                            movi @a1, 0xBFB85F1FDC16FD4D
                                            a2 = tol
                                            invoke check_close
                                            t0 = r0
                                            if t0 == 0 then
                                                t0 = 36
                                                mem64[stack + frame.rc] = t0
                                            else
                                                p = mem64[mp + abi0.EditMesh.verts_y]
                                                a0 = mem64[p + 0]
                                                movi @a1, 0x3FC75352E798AEE7
                                                a2 = tol
                                                invoke check_close
                                                t0 = r0
                                                if t0 == 0 then
                                                    t0 = 37
                                                    mem64[stack + frame.rc] = t0
                                                else
                                                    p = mem64[mp + abi0.EditMesh.verts_z]
                                                    a0 = mem64[p + 0]
                                                    movi @a1, 0x3FF578995DBD9485
                                                    a2 = tol
                                                    invoke check_close
                                                    t0 = r0
                                                    if t0 == 0 then
                                                        t0 = 38
                                                        mem64[stack + frame.rc] = t0
                                                    else
                                                        // Apply peaceful_idle_short-humanfemale_l0.glb (16,512 JSON tokens!) at t = 1.0
                                                        a0 = mem64[stack + frame.rfd]
                                                        addr @a1, s_anim_peace
                                                        addr @a2, s_anim_peace_end
                                                        a2 -= a1
                                                        movi @a3, 0x3FF0000000000000    // 1.0
                                                        a4 = mp
                                                        invoke aglb.glb_apply_anim_jailed
                                                        t0 = r0
                                                        if t0 ~= 0 then
                                                            t0 = 39
                                                            mem64[stack + frame.rc] = t0
                                                        else
                                                            // Check peaceful_idle_short v[0] & v[12345] at t=1.0 within 1e-12!
                                                            p = mem64[mp + abi0.EditMesh.verts_x]
                                                            a0 = mem64[p + 0]
                                                            movi @a1, 0xBFD300D1D671E20B
                                                            a2 = tol
                                                            invoke check_close
                                                            t0 = r0
                                                            if t0 == 0 then
                                                                t0 = 40
                                                                mem64[stack + frame.rc] = t0
                                                            else
                                                                p = mem64[mp + abi0.EditMesh.verts_y]
                                                                a0 = mem64[p + 0]
                                                                movi @a1, 0x3F9849991D190E7A
                                                                a2 = tol
                                                                invoke check_close
                                                                t0 = r0
                                                                if t0 == 0 then
                                                                    t0 = 41
                                                                    mem64[stack + frame.rc] = t0
                                                                else
                                                                    p = mem64[mp + abi0.EditMesh.verts_z]
                                                                    a0 = mem64[p + 0]
                                                                    movi @a1, 0x3FF17E7D0E933ECA
                                                                    a2 = tol
                                                                    invoke check_close
                                                                    t0 = r0
                                                                    if t0 == 0 then
                                                                        t0 = 42
                                                                        mem64[stack + frame.rc] = t0
                                                                    else
                                                                        // v[12345] (byte offset 12345 * 8 = 98760)
                                                                        movi @t1, 98760
                                                                        p = mem64[mp + abi0.EditMesh.verts_x]
                                                                        a0 = mem64[p + t1]
                                                                        movi @a1, 0x3FD278E2CDEF6076
                                                                        a2 = tol
                                                                        invoke check_close
                                                                        t0 = r0
                                                                        if t0 == 0 then
                                                                            t0 = 43
                                                                            mem64[stack + frame.rc] = t0
                                                                        else
                                                                            movi @t1, 98760
                                                                            p = mem64[mp + abi0.EditMesh.verts_y]
                                                                            a0 = mem64[p + t1]
                                                                            movi @a1, 0xBFA6624667028BB8
                                                                            a2 = tol
                                                                            invoke check_close
                                                                            t0 = r0
                                                                            if t0 == 0 then
                                                                                t0 = 44
                                                                                mem64[stack + frame.rc] = t0
                                                                            else
                                                                                movi @t1, 98760
                                                                                p = mem64[mp + abi0.EditMesh.verts_z]
                                                                                a0 = mem64[p + t1]
                                                                                movi @a1, 0x3FF026AC24ABC83E
                                                                                a2 = tol
                                                                                invoke check_close
                                                                                t0 = r0
                                                                                if t0 == 0 then
                                                                                    t0 = 45
                                                                                    mem64[stack + frame.rc] = t0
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

                        a0 = mp
                        invoke em.mesh_free
                    end

                    a0 = mem64[stack + frame.rfd]
                    invoke linux.close
                end
            end

            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
            end

            r0 = mem64[stack + frame.rc]
        end
        ret
    end

emit mem.text
emit linux.text
emit linux_fs.text
emit math.text
emit prs.text
emit js.text
emit def.text
emit png.text
emit blake3.text
emit fm.text
emit em.text
emit iglb.text
emit aglb.text

align 0x1000
rx_end:

ro_start:

// Synthetic 2-node animation GLB (1072 bytes total: 12B hdr + 8B + 956B JSON + 8B + 88B BIN)
align 4
s_syn_glb:
    dword 0x46546C67, 2, 1072
    dword 956, 0x4E4F534A
    byte "{\"asset\":{\"version\":\"2.0\"},\"nodes\":[{\"name\":\"child\"},{\"name\":\"root\",\"children\":[0],\"translation\":[1.0,2.0,-3.0],\"rotation\":[0,0,2.220446049250313e-16,1]}],\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":8},{\"buffer\":0,\"byteOffset\":8,\"byteLength\":24},{\"buffer\":0,\"byteOffset\":32,\"byteLength\":32},{\"buffer\":0,\"byteOffset\":64,\"byteLength\":24}],\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":2,\"type\":\"SCALAR\"},{\"bufferView\":1,\"componentType\":5126,\"count\":2,\"type\":\"VEC3\"},{\"bufferView\":2,\"componentType\":5126,\"count\":2,\"type\":\"VEC4\"},{\"bufferView\":3,\"componentType\":5126,\"count\":2,\"type\":\"VEC3\"}],\"animations\":[{\"samplers\":[{\"input\":0,\"output\":1,\"interpolation\":\"LINEAR\"},{\"input\":0,\"output\":2,\"interpolation\":\"LINEAR\"},{\"input\":0,\"output\":3,\"interpolation\":\"LINEAR\"}],\"channels\":[{\"sampler\":0,\"target\":{\"node\":0,\"path\":\"translation\"}},{\"sampler\":1,\"target\":{\"node\":0,\"path\":\"rotation\"}},{\"sampler\":2,\"target\":{\"node\":0,\"path\":\"scale\"}}]}]} "
    dword 88, 0x004E4942
    dword 0x00000000, 0x3F800000
    dword 0x00000000, 0x00000000, 0x00000000, 0x40000000, 0x00000000, 0x00000000
    dword 0x00000000, 0x00000000, 0x00000000, 0x3F800000, 0x00000000, 0x00000000, 0xBF3504F3, 0xBF3504F3
    dword 0x3F800000, 0x3F800000, 0x3F800000, 0x40400000, 0x3F800000, 0x3F800000
s_syn_glb_end:

s_eq2_dir:      byte "/tmp/opencode/eq2_showcase", 0
s_hf_glb:       byte "humanfemale.glb"
s_hf_glb_end:
s_anim_2hs:     byte "2hs_idle-humanfemale_l0.glb"
s_anim_2hs_end:
s_anim_peace:   byte "peaceful_idle_short-humanfemale_l0.glb"
s_anim_peace_end:

s_pass: byte "PASS: test_anim_glb (synthetic non-topo+nlerp+wrap+2-bone LBS + EQ2 humanfemale 2hs_idle & peaceful_idle_short)\n"
s_pass_end:

emit math.rodata
emit def.rodata
emit png.rodata
emit iglb.rodata
emit aglb.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_syn_mesh:    reserve abi0.EditMesh, align=64
    g_syn_extra:   reserve abi0.MeshExtra, align=64
    g_syn_rest:    reserve u8[16], align=16
    g_syn_joints:  reserve u8[16], align=16
    g_syn_weights: reserve u8[16], align=16
    g_syn_ibms:    reserve u8[128], align=16
    g_hf_mesh:     reserve abi0.EditMesh, align=64
mem_end:
end
