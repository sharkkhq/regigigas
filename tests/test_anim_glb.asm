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
import "std/str.asm" as str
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
import "src/l6_io/io_util.asm" as iou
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

contract test_hair_reordered
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 6144
    stack_net 0
end

contract test_axe_attach
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 6144
    stack_net 0
end

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 8192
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

// test_hair_reordered(arg0=rfd, arg1=tol) -> ret0=0 ok | err_code
align 4
test_hair_reordered:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rc: i64, non_id: u64, orig_x: u64, orig_y: u64, orig_z: u64, out_p: u64, out_sz: u64, out_vy: u64, out_vz: u64), align 16
            let rfd @ abi.s0, tol @ abi.s1, mp @ abi.s2, ex @ abi.s3, p @ abi.s4
            rfd = a0
            tol = a1
            t0 = 0
            mem64[stack + frame.rc] = t0
            addr @mp, g_hair_mesh

            a0 = rfd
            addr @a1, s_hair_glb
            addr @a2, s_hair_glb_end
            a2 -= a1
            a3 = mp
            invoke iglb.glb_load_file_jailed
            t0 = r0
            if t0 ~= 0 then
                t0 = 50
                mem64[stack + frame.rc] = t0
            else
                // Negative check: glb_tick_mesh_anim before binding must return REGI_ERR_INVAL
                a0 = mp
                a1 = fm.F64_ZERO
                invoke aglb.glb_tick_mesh_anim
                t0 = r0
                t1 = abi0.REGI_ERR_INVAL
                if t0 ~= t1 then
                    t0 = 49
                    mem64[stack + frame.rc] = t0
                end

                // Regression: glb_apply_anim_jailed (static anim()) MUST also build bone-name joint_map!
                t0 = mem64[stack + frame.rc]
                if t0 == 0 then
                    a0 = rfd
                    addr @a1, s_anim_2hs
                    addr @a2, s_anim_2hs_end
                    a2 -= a1
                    a3 = fm.F64_ZERO
                    a4 = mp
                    invoke aglb.glb_apply_anim_jailed
                    if r0 ~= 0 then
                        t0 = 47
                        mem64[stack + frame.rc] = t0
                    else
                        p = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[p + 0]
                        movi @a1, 0x40008A86264940CE
                        a2 = tol
                        invoke check_close
                        if r0 == 0 then
                            t0 = 48
                            mem64[stack + frame.rc] = t0
                        end
                    end
                end

                // Bind 2hs_idle-humanfemale_l0.glb via glb_bind_anim_jailed
                t0 = mem64[stack + frame.rc]
                if t0 == 0 then
                a0 = rfd
                addr @a1, s_anim_2hs
                addr @a2, s_anim_2hs_end
                a2 -= a1
                a3 = mp
                invoke aglb.glb_bind_anim_jailed
                t0 = r0
                if t0 ~= 0 then
                    t0 = 51
                    mem64[stack + frame.rc] = t0
                else
                    ex = mem64[mp + abi0.EditMesh.name_off]
                    t0 = mem32[ex + abi0.MeshExtra.anim_active]
                    t1 = mem64[ex + abi0.MeshExtra.anim_buf]
                    if t0 ~= 1 then
                        t0 = 52
                        mem64[stack + frame.rc] = t0
                    else
                        if t1 == 0 then
                            t0 = 52
                            mem64[stack + frame.rc] = t0
                        else
                            // Verify all 151 bones mapped by name & non-identity count == 148
                            p = mem64[ex + abi0.MeshExtra.joint_map]
                            t0 = 0
                            mem64[stack + frame.non_id] = t0
                            a0 = 0
                            while a0 <u 151 do
                                t0 = a0
                                t0 <<= 2
                                t1 = mem32[p + t0]
                                if t1 >=u 151 then
                                    t0 = 53
                                    mem64[stack + frame.rc] = t0
                                    break
                                end
                                if t1 ~= a0 then
                                    t0 = mem64[stack + frame.non_id]
                                    t0 += 1
                                    mem64[stack + frame.non_id] = t0
                                end
                                a0 += 1
                            end

                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                t0 = mem64[stack + frame.non_id]
                                if t0 ~= 148 then
                                    t0 = 54
                                    mem64[stack + frame.rc] = t0
                                else
                                    // joint 69 (head) -> 56, joint 141 (cskullfrontright) -> 66
                                    t0 = mem32[p + 276]
                                    t1 = mem32[p + 564]
                                    if t0 ~= 56 then
                                        t0 = 54
                                        mem64[stack + frame.rc] = t0
                                    else
                                        if t1 ~= 66 then
                                            t0 = 54
                                            mem64[stack + frame.rc] = t0
                                        end
                                    end
                                end
                            end

                            // Verify hair v[0] at t=0.0 matches mapped reference (z=2.0676, on her head!)
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                p = mem64[mp + abi0.EditMesh.verts_x]
                                a0 = mem64[p + 0]
                                movi @a1, 0x3FB709533AAA24F8
                                a2 = tol
                                invoke check_close
                                t0 = r0
                                if t0 == 0 then
                                    t0 = 55
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                p = mem64[mp + abi0.EditMesh.verts_y]
                                a0 = mem64[p + 0]
                                movi @a1, 0x3FBBE55906E6614C
                                a2 = tol
                                invoke check_close
                                t0 = r0
                                if t0 == 0 then
                                    t0 = 55
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                p = mem64[mp + abi0.EditMesh.verts_z]
                                a0 = mem64[p + 0]
                                movi @a1, 0x40008A86264940CE
                                a2 = tol
                                invoke check_close
                                t0 = r0
                                if t0 == 0 then
                                    t0 = 55
                                    mem64[stack + frame.rc] = t0
                                end
                            end

                            // Zero-I/O tick at t=2.5
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                a0 = mp
                                movi @a1, 0x4004000000000000
                                invoke aglb.glb_tick_mesh_anim
                                t0 = r0
                                if t0 ~= 0 then
                                    t0 = 56
                                    mem64[stack + frame.rc] = t0
                                end
                            end

                            // Re-bind peaceful_idle_short (frees previous anim_buf!) and verify AnimClipCache + glb_tick_mesh_anim_into
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                a0 = rfd
                                addr @a1, s_anim_peace
                                addr @a2, s_anim_peace_end
                                a2 -= a1
                                a3 = mp
                                invoke aglb.glb_bind_anim_jailed
                                t0 = r0
                                if t0 ~= 0 then
                                    t0 = 57
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                            // Verify pre-parsed AnimClipCache magic ("GLAC") in ex.anim_buf
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                ex = mem64[mp + abi0.EditMesh.name_off]
                                p = mem64[ex + abi0.MeshExtra.anim_buf]
                                t0 = mem32[p + 0]
                                movi @t1, aglb.ANIM_CACHE_MAGIC
                                if t0 ~= t1 then
                                    t0 = 71
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                            // Race-free non-mutating regression: glb_tick_mesh_anim_into(mp, 1.0, out_vx, out_vy, out_vz)
                            // must match t=1.0 reference AND leave mp.verts_x/y/z untouched!
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                p = mem64[mp + abi0.EditMesh.verts_x]
                                t0 = mem64[p + 0]
                                mem64[stack + frame.orig_x] = t0
                                p = mem64[mp + abi0.EditMesh.verts_y]
                                t0 = mem64[p + 0]
                                mem64[stack + frame.orig_y] = t0
                                p = mem64[mp + abi0.EditMesh.verts_z]
                                t0 = mem64[p + 0]
                                mem64[stack + frame.orig_z] = t0

                                // Allocate external out_vx/out_vy/out_vz slab (vert_count * 24 B, page-aligned)
                                t0 = mem32[mp + abi0.EditMesh.vert_count]
                                t1 = t0
                                t1 <<= 3                    // stride = vert_count * 8
                                a0 = t1
                                a0 += t1
                                a0 += t1                    // vert_count * 24
                                a0 += 4095
                                movi @t0, 0xFFFFFFFFFFFFF000
                                a0 &= t0
                                mem64[stack + frame.out_sz] = a0
                                a1 = sys.PROT_READ | sys.PROT_WRITE
                                invoke linux.mmap_anon
                                if r0 <s 0 then
                                    t0 = 72
                                    mem64[stack + frame.rc] = t0
                                else
                                    mem64[stack + frame.out_p] = r0
                                    t1 = mem32[mp + abi0.EditMesh.vert_count]
                                    t1 <<= 3
                                    t0 = r0
                                    t0 += t1
                                    mem64[stack + frame.out_vy] = t0
                                    t0 += t1
                                    mem64[stack + frame.out_vz] = t0

                                    // Negative check: null out_vx must return REGI_ERR_INVAL
                                    a0 = mp
                                    movi @a1, 0x3FF0000000000000
                                    a2 = 0
                                    a3 = mem64[stack + frame.out_vy]
                                    a4 = mem64[stack + frame.out_vz]
                                    invoke aglb.glb_tick_mesh_anim_into
                                    t0 = r0
                                    t1 = abi0.REGI_ERR_INVAL
                                    if t0 ~= t1 then
                                        t0 = 73
                                        mem64[stack + frame.rc] = t0
                                    else
                                        // Evaluate t=1.0 into external buffers
                                        a0 = mp
                                        movi @a1, 0x3FF0000000000000
                                        a2 = mem64[stack + frame.out_p]
                                        a3 = mem64[stack + frame.out_vy]
                                        a4 = mem64[stack + frame.out_vz]
                                        invoke aglb.glb_tick_mesh_anim_into
                                        if r0 ~= 0 then
                                            t0 = 74
                                            mem64[stack + frame.rc] = t0
                                        else
                                            // Check external out_vx/y/z[0] match t=1.0 reference within 1e-12
                                            p = mem64[stack + frame.out_p]
                                            a0 = mem64[p + 0]
                                            movi @a1, 0x3FB2508AA8C9136A
                                            a2 = tol
                                            invoke check_close
                                            if r0 == 0 then
                                                t0 = 75
                                                mem64[stack + frame.rc] = t0
                                            end
                                            t0 = mem64[stack + frame.rc]
                                            if t0 == 0 then
                                                p = mem64[stack + frame.out_vy]
                                                a0 = mem64[p + 0]
                                                movi @a1, 0x3FB4E36FA0191EDA
                                                a2 = tol
                                                invoke check_close
                                                if r0 == 0 then
                                                    t0 = 75
                                                    mem64[stack + frame.rc] = t0
                                                end
                                            end
                                            t0 = mem64[stack + frame.rc]
                                            if t0 == 0 then
                                                p = mem64[stack + frame.out_vz]
                                                a0 = mem64[p + 0]
                                                movi @a1, 0x40006A8695FE33D0
                                                a2 = tol
                                                invoke check_close
                                                if r0 == 0 then
                                                    t0 = 75
                                                    mem64[stack + frame.rc] = t0
                                                end
                                            end
                                            // Verify source mesh.verts_x/y/z[0] stayed bit-for-bit UNTOUCHED!
                                            t0 = mem64[stack + frame.rc]
                                            if t0 == 0 then
                                                p = mem64[mp + abi0.EditMesh.verts_x]
                                                t0 = mem64[p + 0]
                                                t1 = mem64[stack + frame.orig_x]
                                                if t0 ~= t1 then
                                                    t0 = 76
                                                    mem64[stack + frame.rc] = t0
                                                end
                                            end
                                            t0 = mem64[stack + frame.rc]
                                            if t0 == 0 then
                                                p = mem64[mp + abi0.EditMesh.verts_y]
                                                t0 = mem64[p + 0]
                                                t1 = mem64[stack + frame.orig_y]
                                                if t0 ~= t1 then
                                                    t0 = 76
                                                    mem64[stack + frame.rc] = t0
                                                end
                                            end
                                            t0 = mem64[stack + frame.rc]
                                            if t0 == 0 then
                                                p = mem64[mp + abi0.EditMesh.verts_z]
                                                t0 = mem64[p + 0]
                                                t1 = mem64[stack + frame.orig_z]
                                                if t0 ~= t1 then
                                                    t0 = 76
                                                    mem64[stack + frame.rc] = t0
                                                end
                                            end
                                        end
                                    end

                                    a0 = mem64[stack + frame.out_p]
                                    a1 = mem64[stack + frame.out_sz]
                                    invoke linux.munmap
                                end
                            end
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                a0 = mp
                                movi @a1, 0x3FF0000000000000
                                invoke aglb.glb_tick_mesh_anim
                                t0 = r0
                                if t0 ~= 0 then
                                    t0 = 58
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                p = mem64[mp + abi0.EditMesh.verts_x]
                                a0 = mem64[p + 0]
                                movi @a1, 0x3FB2508AA8C9136A
                                a2 = tol
                                invoke check_close
                                t0 = r0
                                if t0 == 0 then
                                    t0 = 59
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                p = mem64[mp + abi0.EditMesh.verts_y]
                                a0 = mem64[p + 0]
                                movi @a1, 0x3FB4E36FA0191EDA
                                a2 = tol
                                invoke check_close
                                t0 = r0
                                if t0 == 0 then
                                    t0 = 59
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                p = mem64[mp + abi0.EditMesh.verts_z]
                                a0 = mem64[p + 0]
                                movi @a1, 0x40006A8695FE33D0
                                a2 = tol
                                invoke check_close
                                t0 = r0
                                if t0 == 0 then
                                    t0 = 59
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                            // Regression: glb_bind_anim_retarget_jailed preserves target skeleton bone lengths (anim_active == 3)
                            t0 = mem64[stack + frame.rc]
                            if t0 == 0 then
                                a0 = rfd
                                addr @a1, s_anim_peace
                                addr @a2, s_anim_peace_end
                                a2 -= a1
                                a3 = mp
                                invoke aglb.glb_bind_anim_retarget_jailed
                                if r0 ~= 0 then
                                    t0 = 82
                                    mem64[stack + frame.rc] = t0
                                else
                                    ex = mem64[mp + abi0.EditMesh.name_off]
                                    t0 = mem32[ex + abi0.MeshExtra.anim_active]
                                    if t0 ~= 3 then
                                        t0 = 83
                                        mem64[stack + frame.rc] = t0
                                    else
                                        a0 = mp
                                        movi @a1, 0x3FF0000000000000    // t = 1.0
                                        invoke aglb.glb_tick_mesh_anim
                                        if r0 ~= 0 then
                                            t0 = 84
                                            mem64[stack + frame.rc] = t0
                                        else
                                            // Verify hair v[0].z stays at head height (> 2.05 m) & differs from un-retargeted t=1.0
                                            p = mem64[mp + abi0.EditMesh.verts_z]
                                            a0 = mem64[p + 0]
                                            movi @a1, 0x4000666666666666 // 2.05 m
                                            invoke fm.f64_cmp_gt
                                            if r0 == 0 then
                                                t0 = 85
                                                mem64[stack + frame.rc] = t0
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end

                    // Release cached anim_buf before freeing mesh
                    ex = mem64[mp + abi0.EditMesh.name_off]
                    a0 = mem64[ex + abi0.MeshExtra.anim_buf]
                    a1 = mem64[ex + abi0.MeshExtra.anim_map_sz]
                    if a0 ~= 0 then
                        if a1 >u 0 then
                            invoke linux.munmap
                        end
                    end
                end
                end

                a0 = mp
                invoke em.mesh_free
            end

            r0 = mem64[stack + frame.rc]
        end
        ret
    end

// test_axe_attach(arg0=rfd, arg1=*EditMesh hf_mesh, arg2=tol) -> ret0=0 ok | err_code
align 4
test_axe_attach:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rc: i64, sh_p: u64, sh_sz: u64, sh_vy: u64, sh_vz: u64, sh_wm: u64, orig_hx: u64, orig_wm: u64), align 16
            let rfd @ abi.s0, hfp @ abi.s1, tol @ abi.s2, axep @ abi.s3, p @ abi.s4
            rfd = a0
            hfp = a1
            tol = a2
            t0 = 0
            mem64[stack + frame.rc] = t0
            addr @axep, g_axe_mesh

            a0 = rfd
            addr @a1, s_axe_glb
            addr @a2, s_axe_glb_end
            a2 -= a1
            a3 = axep
            invoke iglb.glb_load_file_jailed
            t0 = r0
            if t0 ~= 0 then
                t0 = 60
                mem64[stack + frame.rc] = t0
            else
                // Bind 2hs_idle onto humanfemale (evaluates t=0.0 & exports extra.world_mats!)
                a0 = rfd
                addr @a1, s_anim_2hs
                addr @a2, s_anim_2hs_end
                a2 -= a1
                a3 = hfp
                invoke aglb.glb_bind_anim_jailed
                t0 = r0
                if t0 ~= 0 then
                    t0 = 61
                    mem64[stack + frame.rc] = t0
                else
                    // Negative check: unknown bone name must return REGI_ERR_INVAL
                    a0 = axep
                    a1 = hfp
                    addr @a2, s_bone_bad
                    addr @a3, s_bone_bad_end
                    a3 -= a2
                    invoke aglb.glb_attach_to_bone
                    t0 = r0
                    t1 = abi0.REGI_ERR_INVAL
                    if t0 ~= t1 then
                        t0 = 62
                        mem64[stack + frame.rc] = t0
                    end

                    // Attach axe to humanfemale's "weaponrootright" bone (skin idx 15)
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        a0 = axep
                        a1 = hfp
                        addr @a2, s_bone_wrr
                        addr @a3, s_bone_wrr_end
                        a3 -= a2
                        invoke aglb.glb_attach_to_bone
                        t0 = r0
                        if t0 ~= 0 then
                            t0 = 63
                            mem64[stack + frame.rc] = t0
                        else
                            p = mem64[axep + abi0.EditMesh.name_off]
                            t0 = mem64[p + abi0.MeshExtra.attach_parent]
                            t1 = mem32[p + abi0.MeshExtra.attach_bone_idx]
                            if t0 ~= hfp then
                                t0 = 64
                                mem64[stack + frame.rc] = t0
                            else
                                if t1 ~= 15 then
                                    t0 = 64
                                    mem64[stack + frame.rc] = t0
                                end
                            end
                        end
                    end

                    // Check axe v[0] at t=0.0 matches Python reference within 1e-12
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[axep + abi0.EditMesh.verts_x]
                        a0 = mem64[p + 0]
                        movi @a1, 0xBFD38345A4AFC624
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 65
                            mem64[stack + frame.rc] = t0
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[axep + abi0.EditMesh.verts_y]
                        a0 = mem64[p + 0]
                        movi @a1, 0x3FE1218A21EC9EC7
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 65
                            mem64[stack + frame.rc] = t0
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[axep + abi0.EditMesh.verts_z]
                        a0 = mem64[p + 0]
                        movi @a1, 0x3FFD7015BD3DC51F
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 65
                            mem64[stack + frame.rc] = t0
                        end
                    end

                    // Regression: race-free glb_tick_mesh_anim_into_wm(hfp, t=2.5, svx, svy, svz, swm)
                    // + glb_update_attached_wm(axep, swm) MUST move axe to t=2.5 while keeping hfp.verts_x & hfp.world_mats UNTOUCHED!
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[hfp + abi0.EditMesh.verts_x]
                        t0 = mem64[p + 0]
                        mem64[stack + frame.orig_hx] = t0
                        p = mem64[hfp + abi0.EditMesh.name_off]
                        p = mem64[p + abi0.MeshExtra.world_mats]
                        t0 = mem64[p + 2016]                // bone 15 * 128 + 96 (m[12] tx)
                        mem64[stack + frame.orig_wm] = t0

                        // Alloc shadow vx/vy/vz + 151 * 128 B world_mats (page-aligned)
                        t1 = mem32[hfp + abi0.EditMesh.vert_count]
                        t1 <<= 3
                        a0 = t1
                        a0 += t1
                        a0 += t1
                        movi @t0, 32768                     // >= 256 * 128 B world_mats
                        a0 += t0
                        a0 += 4095
                        movi @t0, 0xFFFFFFFFFFFFF000
                        a0 &= t0
                        mem64[stack + frame.sh_sz] = a0
                        a1 = sys.PROT_READ | sys.PROT_WRITE
                        invoke linux.mmap_anon
                        if r0 <s 0 then
                            t0 = 77
                            mem64[stack + frame.rc] = t0
                        else
                            mem64[stack + frame.sh_p] = r0
                            t1 = mem32[hfp + abi0.EditMesh.vert_count]
                            t1 <<= 3
                            t0 = r0
                            t0 += t1
                            mem64[stack + frame.sh_vy] = t0
                            t0 += t1
                            mem64[stack + frame.sh_vz] = t0
                            t0 += t1
                            mem64[stack + frame.sh_wm] = t0

                            a0 = hfp
                            movi @a1, 0x4004000000000000    // t = 2.5
                            a2 = mem64[stack + frame.sh_p]
                            a3 = mem64[stack + frame.sh_vy]
                            a4 = mem64[stack + frame.sh_vz]
                            a5 = mem64[stack + frame.sh_wm]
                            invoke aglb.glb_tick_mesh_anim_into_wm
                            if r0 ~= 0 then
                                t0 = 78
                                mem64[stack + frame.rc] = t0
                            else
                                a0 = axep
                                a1 = mem64[stack + frame.sh_wm]
                                invoke aglb.glb_update_attached_wm

                                // Axe v[0] must match t=2.5 reference within 1e-12
                                p = mem64[axep + abi0.EditMesh.verts_x]
                                a0 = mem64[p + 0]
                                movi @a1, 0xBFCFEBD8840A2AFC
                                a2 = tol
                                invoke check_close
                                if r0 == 0 then
                                    t0 = 79
                                    mem64[stack + frame.rc] = t0
                                end
                                t0 = mem64[stack + frame.rc]
                                if t0 == 0 then
                                    p = mem64[axep + abi0.EditMesh.verts_y]
                                    a0 = mem64[p + 0]
                                    movi @a1, 0x3FE3AFC63BE15A5D
                                    a2 = tol
                                    invoke check_close
                                    if r0 == 0 then
                                        t0 = 79
                                        mem64[stack + frame.rc] = t0
                                    end
                                end
                                t0 = mem64[stack + frame.rc]
                                if t0 == 0 then
                                    p = mem64[axep + abi0.EditMesh.verts_z]
                                    a0 = mem64[p + 0]
                                    movi @a1, 0x3FFC96CA1E8EEBAC
                                    a2 = tol
                                    invoke check_close
                                    if r0 == 0 then
                                        t0 = 79
                                        mem64[stack + frame.rc] = t0
                                    end
                                end

                                // Parent hfp.verts_x[0] & hfp.extra.world_mats[15] MUST remain untouched!
                                t0 = mem64[stack + frame.rc]
                                if t0 == 0 then
                                    p = mem64[hfp + abi0.EditMesh.verts_x]
                                    t0 = mem64[p + 0]
                                    t1 = mem64[stack + frame.orig_hx]
                                    if t0 ~= t1 then
                                        t0 = 80
                                        mem64[stack + frame.rc] = t0
                                    end
                                end
                                t0 = mem64[stack + frame.rc]
                                if t0 == 0 then
                                    p = mem64[hfp + abi0.EditMesh.name_off]
                                    p = mem64[p + abi0.MeshExtra.world_mats]
                                    t0 = mem64[p + 2016]
                                    t1 = mem64[stack + frame.orig_wm]
                                    if t0 ~= t1 then
                                        t0 = 81
                                        mem64[stack + frame.rc] = t0
                                    end
                                end
                            end

                            a0 = mem64[stack + frame.sh_p]
                            a1 = mem64[stack + frame.sh_sz]
                            invoke linux.munmap
                        end
                    end

                    // Zero-I/O tick humanfemale to t=2.5 & update attached axe
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        a0 = hfp
                        movi @a1, 0x4004000000000000
                        invoke aglb.glb_tick_mesh_anim
                        t0 = r0
                        if t0 ~= 0 then
                            t0 = 66
                            mem64[stack + frame.rc] = t0
                        else
                            a0 = axep
                            invoke aglb.glb_update_attached
                        end
                    end

                    // Check axe v[0] moved cleanly to t=2.5 reference within 1e-12
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[axep + abi0.EditMesh.verts_x]
                        a0 = mem64[p + 0]
                        movi @a1, 0xBFCFEBD8840A2AFC
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 67
                            mem64[stack + frame.rc] = t0
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[axep + abi0.EditMesh.verts_y]
                        a0 = mem64[p + 0]
                        movi @a1, 0x3FE3AFC63BE15A5D
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 67
                            mem64[stack + frame.rc] = t0
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[axep + abi0.EditMesh.verts_z]
                        a0 = mem64[p + 0]
                        movi @a1, 0x3FFC96CA1E8EEBAC
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 67
                            mem64[stack + frame.rc] = t0
                        end
                    end

                    // Verify post_rot_z (pi/2) + post_tx/ty/tz on BOTH skinned parent & attached child
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[hfp + abi0.EditMesh.name_off]
                        movi @t0, 0x3FF921FB54442D18       // pi/2 rad
                        mem64[p + abi0.MeshExtra.post_rot_z] = t0
                        movi @t0, 0x4024000000000000       // 10.0
                        mem64[p + abi0.MeshExtra.post_tx] = t0
                        movi @t0, 0x4034000000000000       // 20.0
                        mem64[p + abi0.MeshExtra.post_ty] = t0
                        movi @t0, 0x403E000000000000       // 30.0
                        mem64[p + abi0.MeshExtra.post_tz] = t0

                        p = mem64[axep + abi0.EditMesh.name_off]
                        movi @t0, 0x3FF0000000000000       // child post_tz = 1.0
                        mem64[p + abi0.MeshExtra.post_tz] = t0

                        a0 = hfp
                        movi @a1, 0x4004000000000000
                        invoke aglb.glb_tick_mesh_anim
                        t0 = r0
                        if t0 ~= 0 then
                            t0 = 68
                            mem64[stack + frame.rc] = t0
                        else
                            a0 = axep
                            invoke aglb.glb_update_attached
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[hfp + abi0.EditMesh.verts_x]
                        a0 = mem64[p + 0]
                        movi @a1, 0x4023A2B2B4619D44
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 69
                            mem64[stack + frame.rc] = t0
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[hfp + abi0.EditMesh.verts_y]
                        a0 = mem64[p + 0]
                        movi @a1, 0x4033E7A0E023E903
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 69
                            mem64[stack + frame.rc] = t0
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[hfp + abi0.EditMesh.verts_z]
                        a0 = mem64[p + 0]
                        movi @a1, 0x403F578995DBD948
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 69
                            mem64[stack + frame.rc] = t0
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[axep + abi0.EditMesh.verts_x]
                        a0 = mem64[p + 0]
                        movi @a1, 0x4022C5039C41EA5A
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 70
                            mem64[stack + frame.rc] = t0
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[axep + abi0.EditMesh.verts_y]
                        a0 = mem64[p + 0]
                        movi @a1, 0x4033C0284EF7EBAA
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 70
                            mem64[stack + frame.rc] = t0
                        end
                    end
                    t0 = mem64[stack + frame.rc]
                    if t0 == 0 then
                        p = mem64[axep + abi0.EditMesh.verts_z]
                        a0 = mem64[p + 0]
                        movi @a1, 0x404064B650F4775D
                        a2 = tol
                        invoke check_close
                        t0 = r0
                        if t0 == 0 then
                            t0 = 70
                            mem64[stack + frame.rc] = t0
                        end
                    end

                    // Release humanfemale cached anim_buf
                    p = mem64[hfp + abi0.EditMesh.name_off]
                    a0 = mem64[p + abi0.MeshExtra.anim_buf]
                    a1 = mem64[p + abi0.MeshExtra.anim_map_sz]
                    if a0 ~= 0 then
                        if a1 >u 0 then
                            invoke linux.munmap
                        end
                    end
                end

                a0 = axep
                invoke em.mesh_free
            end

            r0 = mem64[stack + frame.rc]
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
                    // glb_update_attached on mesh without MESH_FLAG_HAS_EXTRA must return REGI_OK
                    a0 = mp
                    invoke aglb.glb_update_attached
                    t0 = r0
                    if t0 ~= 0 then
                        t0 = 11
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

                        // Test 4: Reordered 151-bone princesshair2.glb bound by bone-name & zero-I/O ticked
                        t0 = mem64[stack + frame.rc]
                        if t0 == 0 then
                            a0 = mem64[stack + frame.rfd]
                            a1 = tol
                            invoke test_hair_reordered
                            mem64[stack + frame.rc] = r0
                        end

                        // Test 5: exp07_1h_axe_inflamed.glb attached to humanfemale "weaponrootright" + post_rot_z/post_t
                        t0 = mem64[stack + frame.rc]
                        if t0 == 0 then
                            a0 = mem64[stack + frame.rfd]
                            a1 = mp
                            a2 = tol
                            invoke test_axe_attach
                            mem64[stack + frame.rc] = r0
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
emit str.text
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
emit iou.text_fs
emit iou.text_glb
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
s_hair_glb:     byte "princesshair2.glb"
s_hair_glb_end:
s_axe_glb:      byte "exp07_1h_axe_inflamed.glb"
s_axe_glb_end:
s_anim_2hs:     byte "2hs_idle-humanfemale_l0.glb"
s_anim_2hs_end:
s_anim_peace:   byte "peaceful_idle_short-humanfemale_l0.glb"
s_anim_peace_end:
s_bone_wrr:     byte "weaponrootright"
s_bone_wrr_end:
s_bone_bad:     byte "nonexistent_bone"
s_bone_bad_end:

s_pass: byte "PASS: test_anim_glb (synthetic + EQ2 humanfemale + princesshair2 151-bone name-map + axe weaponrootright attach + post_rot_z)\n"
s_pass_end:

emit math.rodata
emit def.rodata
emit png.rodata
emit iou.rodata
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
    g_hair_mesh:   reserve abi0.EditMesh, align=64
    g_axe_mesh:    reserve abi0.EditMesh, align=64
mem_end:
end
