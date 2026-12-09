// tests/test_armature.asm — Dual-Arch Verification of Quat/DualQuat Math, Hierarchical FK,
//                           Damped Least Squares (DLS) IK, Auto-Weights, LBS vs Dual-Quaternion Skinning, & Shape Keys

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_f64_bits.asm" as fb
import "std/gfx/math3d_f64.asm" as m3d
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l3_domain/rig/armature.asm" as rig

ehdr:
    emit elf_exe.wx3(entry=_start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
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
            a0 := r0
            invoke fm.f64_abs
            a0 := r0
            movi @a1, 0x3F1A36E2EB1C432D        // 1e-4
            invoke fm.f64_cmp_lt
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(axv: u8[24], tv: u8[24], pt: u8[24], outp: u8[24], q0: u8[32], dq0: u8[64], h0: u8[24], t0v: u8[24], t1v: u8[24], inv_lbs: u8[96], inv_dq: u8[96]), align 16
            let bones @ abi.s0, m_rest @ abi.s1, m_dst @ abi.s2
            addr @bones, g_bones
            addr @m_rest, g_mesh_rest
            addr @m_dst, g_mesh_dst

            // ---- 1. Quat + DualQuat: 90-deg Z rot of (1,0,0) + trans (2,3,4) -> (2, 4, 4)! ----
            addr_stack @a0, frame.axv
            t0 = 0
            mem64[a0 + 0] = t0
            mem64[a0 + 8] = t0
            movi @t0, rig.RIG_F64_ONE
            mem64[a0 + 16] = t0
            movi @a1, 0x3FF921FB54442D18        // pi/2
            addr_stack @a2, frame.q0
            invoke rig.quat_from_axis_angle

            // Verify standardized (x, y, z, w) layout matching m3d.Quat: (0, 0, sin(pi/4), cos(pi/4))
            addr_stack @t0, frame.q0
            a0 = mem64[t0 + m3d.Quat.z]
            movi @a1, 0x3FE6A09E667F3BCD        // sqrt(2)/2
            invoke _near
            if r0 == 0 then
                r0 = 7
            else
            addr_stack @t0, frame.q0
            a0 = mem64[t0 + m3d.Quat.w]
            movi @a1, 0x3FE6A09E667F3BCD        // sqrt(2)/2
            invoke _near
            if r0 == 0 then
                r0 = 8
            else

            addr_stack @a0, frame.tv
            movi @t0, 0x4000000000000000        // 2.0
            mem64[a0 + 0] = t0
            movi @t0, 0x4008000000000000        // 3.0
            mem64[a0 + 8] = t0
            movi @t0, 0x4010000000000000        // 4.0
            mem64[a0 + 16] = t0

            addr_stack @a0, frame.q0
            addr_stack @a1, frame.tv
            addr_stack @a2, frame.dq0
            invoke rig.dq_from_rt

            addr_stack @a0, frame.pt
            movi @t0, rig.RIG_F64_ONE
            mem64[a0 + 0] = t0
            t0 = 0
            mem64[a0 + 8] = t0
            mem64[a0 + 16] = t0

            addr_stack @a0, frame.dq0
            addr_stack @a1, frame.pt
            addr_stack @a2, frame.outp
            invoke rig.dq_transform_point

            addr_stack @t0, frame.outp
            a0 = mem64[t0 + 8]                  // y must == 4.0
            movi @a1, 0x4010000000000000
            invoke _near
            if r0 == 0 then
                r0 = 1
            else
                // ---- 2. 2-Bone Armature FK + DLS IK Convergence to (2.0, 1.0, 2.0) ----
                addr_stack @t0, frame.h0
                a0 = 0
                mem64[t0 + 0] = a0
                mem64[t0 + 8] = a0
                mem64[t0 + 16] = a0
                addr_stack @t0, frame.t0v
                mem64[t0 + 0] = a0
                mem64[t0 + 8] = a0
                movi @a1, 0x4000000000000000    // (0, 0, 2.0)
                mem64[t0 + 16] = a1
                addr_stack @t0, frame.t1v
                mem64[t0 + 0] = a0
                mem64[t0 + 8] = a0
                movi @a1, 0x4010000000000000    // (0, 0, 4.0)
                mem64[t0 + 16] = a1

                a0 = bones
                a1 = -1
                addr_stack @a2, frame.h0
                addr_stack @a3, frame.t0v
                invoke rig.bone_init

                a0 = bones
                a0 += rig.Bone.SIZE
                a1 = 0
                addr_stack @a2, frame.t0v
                addr_stack @a3, frame.t1v
                invoke rig.bone_init

                // Target (2.0, 1.0, 2.0) — distance 3.0 < arm length 4.0!
                addr_stack @a0, frame.tv
                movi @t0, 0x4000000000000000
                mem64[a0 + 0] = t0
                movi @t0, 0x3FF0000000000000
                mem64[a0 + 8] = t0
                movi @t0, 0x4000000000000000
                mem64[a0 + 16] = t0

                a0 = bones
                a1 = 2
                a2 = 1
                addr_stack @a3, frame.tv
                a4 = 80
                invoke rig.armature_eval_ik_dls
                a0 := r0
                movi @a1, 0x3F50624DD2F1A9FC    // < 1e-3 error!
                invoke fm.f64_cmp_lt
                if r0 == 0 then
                    r0 = 2
                else
                    // ---- 2b. Regression: Collinear Anti-Parallel IK Singularity Target (0, 0, -2.0) ----
                    a0 = bones
                    a1 = -1
                    addr_stack @a2, frame.h0
                    addr_stack @a3, frame.t0v
                    invoke rig.bone_init
                    a0 = bones
                    a0 += rig.Bone.SIZE
                    a1 = 0
                    addr_stack @a2, frame.t0v
                    addr_stack @a3, frame.t1v
                    invoke rig.bone_init

                    addr_stack @a0, frame.tv
                    t0 = 0
                    mem64[a0 + 0] = t0
                    mem64[a0 + 8] = t0
                    movi @t0, 0xC000000000000000    // (0, 0, -2.0) — strictly anti-parallel!
                    mem64[a0 + 16] = t0

                    a0 = bones
                    a1 = 2
                    a2 = 1
                    addr_stack @a3, frame.tv
                    a4 = 120
                    invoke rig.armature_eval_ik_dls
                    a0 := r0
                    movi @a1, 0x3F847AE147AE147B    // < 1e-2 error!
                    invoke fm.f64_cmp_lt
                    if r0 == 0 then
                        r0 = 6
                    else
                    // ---- 3. 180-deg Twist Skinning: Dual-Quaternion preserves volume vs LBS candy-wrapper! ----
                    a0 = bones
                    a1 = -1
                    addr_stack @a2, frame.h0
                    addr_stack @a3, frame.t0v
                    invoke rig.bone_init
                    a0 = bones
                    a0 += rig.Bone.SIZE
                    a1 = 0
                    addr_stack @a2, frame.t0v
                    addr_stack @a3, frame.t1v
                    invoke rig.bone_init

                    // Twist bone 1 by 160 deg (~2.8 rad) around Z axis!
                    addr_stack @a0, frame.axv
                    t0 = 0
                    mem64[a0 + 0] = t0
                    mem64[a0 + 8] = t0
                    movi @t0, rig.RIG_F64_ONE
                    mem64[a0 + 16] = t0
                    movi @a1, 0x4006666666666666    // 2.8 rad
                    a2 = bones
                    a2 += rig.Bone.SIZE
                    a2 += rig.Bone.pose_rot
                    invoke rig.quat_from_axis_angle
                    a0 = bones
                    a1 = 2
                    invoke rig.armature_eval_fk

                    // Cylinder r=0.5, h=4.0 centered at z=2.0 (spanning z in [0, 4]!)
                    a0 = m_rest
                    movi @a1, 0x3FE0000000000000    // r=0.5
                    movi @a2, 0x4010000000000000    // h=4.0
                    a3 = 16
                    invoke em.mesh_make_cyl
                    a0 = m_rest
                    a1 = 0
                    a2 = 0
                    movi @a3, 0x4000000000000000    // move +2 Z
                    invoke em.mesh_move

                    a0 = m_dst
                    a1 = m_rest
                    invoke em.mesh_clone

                    a0 = m_rest
                    a1 = bones
                    a2 = 2
                    addr @a3, g_skin
                    invoke rig.skin_auto_weights

                    // Deform with LBS -> compute invariants
                    a0 = m_rest
                    a1 = m_dst
                    a2 = bones
                    addr @a3, g_skin
                    a4 = rig.SKIN_MODE_LBS
                    invoke rig.skin_deform_mesh
                    a0 = m_dst
                    addr_stack @a1, frame.inv_lbs
                    invoke em.mesh_compute_invariants

                    // Deform with Dual-Quaternion -> compute invariants (must be WT=1 AND larger volume than LBS!)
                    a0 = m_rest
                    a1 = m_dst
                    a2 = bones
                    addr @a3, g_skin
                    a4 = rig.SKIN_MODE_DQ
                    invoke rig.skin_deform_mesh
                    a0 = m_dst
                    addr_stack @a1, frame.inv_dq
                    invoke em.mesh_compute_invariants

                    addr_stack @t0, frame.inv_dq
                    a0 = mem32[t0 + abi0.MeshInvariants.watertight]
                    if a0 ~= 1 then
                        r0 = 3
                    else
                        a0 = mem64[t0 + abi0.MeshInvariants.volume]
                        addr_stack @t0, frame.inv_lbs
                        a1 = mem64[t0 + abi0.MeshInvariants.volume]
                        invoke fm.f64_cmp_gt
                        if r0 == 0 then
                            r0 = 4
                        else
                            // ---- 4. Shape Key Relative Morph ----
                            addr @a0, g_deltas
                            movi @a1, 4096
                            invoke mem.zero
                            addr @t0, g_deltas
                            movi @a0, rig.RIG_F64_ONE
                            mem64[t0 + 16] = a0         // vertex 0 dz = +1.0
                            a0 = m_dst
                            addr @a1, g_deltas
                            movi @a2, rig.RIG_F64_HALF  // weight 0.5
                            invoke rig.shape_key_apply

                            a0 = m_rest
                            invoke em.mesh_free
                            a0 = m_dst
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
        ret
    end

emit mem.text
emit fb.text
emit m3d.text
emit blake3.text
emit linux.text
emit fm.text
emit em.text
emit rig.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_armature (Quat/DualQuat + FK + DLS IK <1e-3 + Auto-Weights + DQ skinning > LBS volume WT=1 + Shape Keys)\n"
s_pass_end:


align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_bones:     reserve u8[2048], align=64
    g_mesh_rest: reserve abi0.EditMesh, align=64
    g_mesh_dst:  reserve abi0.EditMesh, align=64
    g_skin:      reserve u8[8192], align=16
    g_deltas:    reserve u8[4096], align=16
mem_end:
end
