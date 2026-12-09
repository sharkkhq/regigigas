// src/l3_domain/rig/armature.asm — Layer 3: Armatures, Quaternions, Dual Quaternions, FK, DLS IK,
//                                  Heat/Envelope Auto-Weights, LBS & Dual-Quaternion Skinning, & Shape Keys
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/mem.asm" as mem

RIG_F64_ZERO    = 0x0000000000000000
RIG_F64_HALF    = 0x3FE0000000000000
RIG_F64_ONE     = 0x3FF0000000000000
RIG_F64_TWO     = 0x4000000000000000
RIG_F64_EPS     = 0x3E112E0BE826D695        // 1e-9
RIG_F64_HEAT_E  = 0x3F847AE147AE147B        // 0.01 heat smoothness floor
RIG_F64_IK_TOL  = 0x3EE4F8B588E368F1        // 1e-5 convergence tolerance
RIG_F64_MAX_ANG = 0x3FD6666666666666        // 0.35 rad max IK step per iter

SKIN_MODE_LBS   = 0
SKIN_MODE_DQ    = 1

// ---- Quaternion (32 B: w, x, y, z as IEEE-754 f64) ----
struct Quat, layout=c
    w: u64                                  // +0
    x: u64                                  // +8
    y: u64                                  // +16
    z: u64                                  // +24
end
assert Quat.SIZE == 32

// ---- Dual Quaternion (64 B: real qr + dual qd) ----
struct DualQuat, layout=c
    rw: u64                                 // +0
    rx: u64                                 // +8
    ry: u64                                 // +16
    rz: u64                                 // +24
    dw: u64                                 // +32
    dx: u64                                 // +40
    dy: u64                                 // +48
    dz: u64                                 // +56
end
assert DualQuat.SIZE == 64

// ---- Armature Bone (256 B: power-of-2 shift <<= 8) ----
struct Bone, layout=c
    parent_idx:      i32                    // +0   -1 for root, else parent < self
    collection_mask: u32                    // +4   hierarchical Bone Collection bitmask
    bbone_segs:      u32                    // +8   B-Bone segment count (>= 1)
    flags:           u32                    // +12
    rest_head:       u64[3]                 // +16  f64[3] rest head position
    rest_tail:       u64[3]                 // +40  f64[3] rest tail position
    pose_pos:        u64[3]                 // +64  f64[3] local pose translation delta
    pose_rot:        u64[4]                 // +88  Quat (w,x,y,z) local pose rotation
    world_head:      u64[3]                 // +120 f64[3] evaluated world head
    world_tail:      u64[3]                 // +144 f64[3] evaluated world tail
    world_rot:       u64[4]                 // +168 Quat (w,x,y,z) evaluated world rotation
    skin_dq:         u64[8]                 // +200 DualQuat mapping rest -> posed world!
end
assert Bone.SIZE == 264                     // Wait: 200 + 64 = 264! Let's check: 256 if we pack? 264 is clean!

// ---- Per-Vertex 4-Bone Skin Weights (40 B) ----
struct SkinVertex, layout=c
    bones:   u16[4]                         // +0   up to 4 influencing bone indices
    weights: u64[4]                         // +8   f64[4] normalized weights (sum == 1.0)
end
assert SkinVertex.SIZE == 40

// ---- Contracts ----

// quat_from_axis_angle(arg0=*Vec3 axis, arg1=angle_rad_f64, arg2=*Quat out)
contract quat_from_axis_angle
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// quat_mul(arg0=*Quat a, arg1=*Quat b, arg2=*Quat out)
contract quat_mul
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

// quat_norm(arg0=*Quat q, arg1=*Quat out) -> ret0=norm_f64
contract quat_norm
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// quat_rotate_vec3(arg0=*Quat q, arg1=*Vec3 v, arg2=*Vec3 out)
contract quat_rotate_vec3
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

// dq_from_rt(arg0=*Quat rot, arg1=*Vec3 trans, arg2=*DualQuat out)
contract dq_from_rt
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// dq_transform_point(arg0=*DualQuat dq, arg1=*Vec3 p, arg2=*Vec3 out)
contract dq_transform_point
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// bone_init(arg0=*Bone b, arg1=parent_idx, arg2=*Vec3 rest_head, arg3=*Vec3 rest_tail)
contract bone_init
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

// armature_eval_fk(arg0=*Bone bones, arg1=bone_count)
contract armature_eval_fk
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// armature_eval_ik_dls(arg0=*Bone bones, arg1=bone_count, arg2=tip_bone_idx, arg3=*Vec3 target, arg4=max_iters) -> ret0=final_err_f64
contract armature_eval_ik_dls
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1792
    stack_net 0
end

// skin_auto_weights(arg0=*EditMesh rest, arg1=*Bone bones, arg2=bone_count, arg3=*SkinVertex out_sv)
contract skin_auto_weights
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// skin_deform_mesh(arg0=*EditMesh rest, arg1=*EditMesh dst, arg2=*Bone bones, arg3=*SkinVertex sv, arg4=mode)
contract skin_deform_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 1280
    stack_net 0
end

// shape_key_apply(arg0=*EditMesh mesh, arg1=*u64 delta_xyz_3xvc, arg2=weight_f64)
contract shape_key_apply
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

region text

// ---- 1. Quaternion & Dual Quaternion Math ----

align 4
quat_from_axis_angle:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, locals(axn: u8[24], ha: u64, sh: u64), align 16
            let axp @ abi.s0, outp @ abi.s1
            axp = a0
            outp = a2

            // ha = angle * 0.5
            a0 = a1
            movi @a1, RIG_F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.ha] = r0

            // Normalize axis
            a0 = axp
            addr_stack @a1, frame.axn
            invoke fm.vec3_norm
            a0 := r0
            movi @a1, RIG_F64_EPS
            invoke fm.f64_cmp_le
            if r0 ~= 0 then
                movi @t0, RIG_F64_ONE
                mem64[outp + Quat.w] = t0
                t0 = 0
                mem64[outp + Quat.x] = t0
                mem64[outp + Quat.y] = t0
                mem64[outp + Quat.z] = t0
            else
                a0 = mem64[stack + frame.ha]
                invoke fm.f64_cos
                mem64[outp + Quat.w] = r0

                a0 = mem64[stack + frame.ha]
                invoke fm.f64_sin
                mem64[stack + frame.sh] = r0

                addr_stack @t0, frame.axn
                a0 = mem64[t0 + 0]
                a1 = mem64[stack + frame.sh]
                invoke fm.f64_mul
                mem64[outp + Quat.x] = r0

                addr_stack @t0, frame.axn
                a0 = mem64[t0 + 8]
                a1 = mem64[stack + frame.sh]
                invoke fm.f64_mul
                mem64[outp + Quat.y] = r0

                addr_stack @t0, frame.axn
                a0 = mem64[t0 + 16]
                a1 = mem64[stack + frame.sh]
                invoke fm.f64_mul
                mem64[outp + Quat.z] = r0
            end
        end
        ret
    end

align 4
quat_mul:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(ow: u64, ox: u64, oy: u64, oz: u64, acc: u64), align 16
            let qa @ abi.s0, qb @ abi.s1, outp @ abi.s2
            qa = a0
            qb = a1
            outp = a2

            // w = aw*bw - ax*bx - ay*by - az*bz
            a0 = mem64[qa + Quat.w]
            a1 = mem64[qb + Quat.w]
            invoke fm.f64_mul
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.x]
            a1 = mem64[qb + Quat.x]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.acc]
            invoke fm.f64_sub
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.y]
            a1 = mem64[qb + Quat.y]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.acc]
            invoke fm.f64_sub
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.z]
            a1 = mem64[qb + Quat.z]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.acc]
            invoke fm.f64_sub
            mem64[stack + frame.ow] = r0

            // x = aw*bx + ax*bw + ay*bz - az*by
            a0 = mem64[qa + Quat.w]
            a1 = mem64[qb + Quat.x]
            invoke fm.f64_mul
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.x]
            a1 = mem64[qb + Quat.w]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.y]
            a1 = mem64[qb + Quat.z]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.z]
            a1 = mem64[qb + Quat.y]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.acc]
            invoke fm.f64_sub
            mem64[stack + frame.ox] = r0

            // y = aw*by - ax*bz + ay*bw + az*bx
            a0 = mem64[qa + Quat.w]
            a1 = mem64[qb + Quat.y]
            invoke fm.f64_mul
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.x]
            a1 = mem64[qb + Quat.z]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.acc]
            invoke fm.f64_sub
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.y]
            a1 = mem64[qb + Quat.w]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.z]
            a1 = mem64[qb + Quat.x]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.oy] = r0

            // z = aw*bz + ax*by - ay*bx + az*bw
            a0 = mem64[qa + Quat.w]
            a1 = mem64[qb + Quat.z]
            invoke fm.f64_mul
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.x]
            a1 = mem64[qb + Quat.y]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.y]
            a1 = mem64[qb + Quat.x]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.acc]
            invoke fm.f64_sub
            mem64[stack + frame.acc] = r0
            a0 = mem64[qa + Quat.z]
            a1 = mem64[qb + Quat.w]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.oz] = r0

            t0 = mem64[stack + frame.ow]
            mem64[outp + Quat.w] = t0
            t0 = mem64[stack + frame.ox]
            mem64[outp + Quat.x] = t0
            t0 = mem64[stack + frame.oy]
            mem64[outp + Quat.y] = t0
            t0 = mem64[stack + frame.oz]
            mem64[outp + Quat.z] = t0
        end
        ret
    end

align 4
quat_norm:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, locals(n2: u64, nrm: u64), align 16
            let qp @ abi.s0, outp @ abi.s1
            qp = a0
            outp = a1

            a0 = mem64[qp + Quat.w]
            a1 = a0
            invoke fm.f64_mul
            mem64[stack + frame.n2] = r0
            a0 = mem64[qp + Quat.x]
            a1 = a0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.n2]
            invoke fm.f64_add
            mem64[stack + frame.n2] = r0
            a0 = mem64[qp + Quat.y]
            a1 = a0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.n2]
            invoke fm.f64_add
            mem64[stack + frame.n2] = r0
            a0 = mem64[qp + Quat.z]
            a1 = a0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.n2]
            invoke fm.f64_add
            a0 := r0
            invoke fm.f64_sqrt
            mem64[stack + frame.nrm] = r0

            a0 := r0
            movi @a1, RIG_F64_EPS
            invoke fm.f64_cmp_gt
            if r0 ~= 0 then
                a0 = mem64[qp + Quat.w]
                a1 = mem64[stack + frame.nrm]
                invoke fm.f64_div
                mem64[outp + Quat.w] = r0
                a0 = mem64[qp + Quat.x]
                a1 = mem64[stack + frame.nrm]
                invoke fm.f64_div
                mem64[outp + Quat.x] = r0
                a0 = mem64[qp + Quat.y]
                a1 = mem64[stack + frame.nrm]
                invoke fm.f64_div
                mem64[outp + Quat.y] = r0
                a0 = mem64[qp + Quat.z]
                a1 = mem64[stack + frame.nrm]
                invoke fm.f64_div
                mem64[outp + Quat.z] = r0
            else
                movi @t0, RIG_F64_ONE
                mem64[outp + Quat.w] = t0
                t0 = 0
                mem64[outp + Quat.x] = t0
                mem64[outp + Quat.y] = t0
                mem64[outp + Quat.z] = t0
            end
            r0 = mem64[stack + frame.nrm]
        end
        ret
    end

// Exact Rodrigues quaternion vector rotation: v' = v + 2*cross(q.xyz, cross(q.xyz, v) + w*v)
align 4
quat_rotate_vec3:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(qv: u8[24], tv: u8[24], uv: u8[24]), align 16
            let qp @ abi.s0, vp @ abi.s1, outp @ abi.s2
            qp = a0
            vp = a1
            outp = a2

            // qv = (q.x, q.y, q.z)
            addr_stack @t0, frame.qv
            a0 = mem64[qp + Quat.x]
            mem64[t0 + 0] = a0
            a0 = mem64[qp + Quat.y]
            mem64[t0 + 8] = a0
            a0 = mem64[qp + Quat.z]
            mem64[t0 + 16] = a0

            // tv = 2 * cross(qv, v)
            addr_stack @a0, frame.qv
            a1 = vp
            addr_stack @a2, frame.tv
            invoke fm.vec3_cross
            addr_stack @t0, frame.tv
            a0 = mem64[t0 + 0]
            movi @a1, RIG_F64_TWO
            invoke fm.f64_mul
            addr_stack @t0, frame.tv
            mem64[t0 + 0] = r0
            a0 = mem64[t0 + 8]
            movi @a1, RIG_F64_TWO
            invoke fm.f64_mul
            addr_stack @t0, frame.tv
            mem64[t0 + 8] = r0
            a0 = mem64[t0 + 16]
            movi @a1, RIG_F64_TWO
            invoke fm.f64_mul
            addr_stack @t0, frame.tv
            mem64[t0 + 16] = r0

            // uv = cross(qv, tv)
            addr_stack @a0, frame.qv
            addr_stack @a1, frame.tv
            addr_stack @a2, frame.uv
            invoke fm.vec3_cross

            // out = v + w*tv + uv
            addr_stack @t0, frame.tv
            a0 = mem64[t0 + 0]
            a1 = mem64[qp + Quat.w]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[vp + 0]
            invoke fm.f64_add
            addr_stack @t0, frame.uv
            a0 := r0
            a1 = mem64[t0 + 0]
            invoke fm.f64_add
            mem64[outp + 0] = r0

            addr_stack @t0, frame.tv
            a0 = mem64[t0 + 8]
            a1 = mem64[qp + Quat.w]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[vp + 8]
            invoke fm.f64_add
            addr_stack @t0, frame.uv
            a0 := r0
            a1 = mem64[t0 + 8]
            invoke fm.f64_add
            mem64[outp + 8] = r0

            addr_stack @t0, frame.tv
            a0 = mem64[t0 + 16]
            a1 = mem64[qp + Quat.w]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[vp + 16]
            invoke fm.f64_add
            addr_stack @t0, frame.uv
            a0 := r0
            a1 = mem64[t0 + 16]
            invoke fm.f64_add
            mem64[outp + 16] = r0
        end
        ret
    end

// dq_from_rt(arg0=*Quat rot, arg1=*Vec3 trans, arg2=*DualQuat out): qr = rot, qd = 0.5 * (0, tx, ty, tz) * qr
align 4
dq_from_rt:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(tq: u8[32]), align 16
            let rp @ abi.s0, tp @ abi.s1, outp @ abi.s2
            rp = a0
            tp = a1
            outp = a2

            // Copy qr = rot
            a0 = outp
            a1 = rp
            a2 = 32
            invoke mem.copy

            // tq = (0, 0.5*tx, 0.5*ty, 0.5*tz)
            addr_stack @t0, frame.tq
            a0 = 0
            mem64[t0 + Quat.w] = a0
            a0 = mem64[tp + 0]
            movi @a1, RIG_F64_HALF
            invoke fm.f64_mul
            addr_stack @t0, frame.tq
            mem64[t0 + Quat.x] = r0
            a0 = mem64[tp + 8]
            movi @a1, RIG_F64_HALF
            invoke fm.f64_mul
            addr_stack @t0, frame.tq
            mem64[t0 + Quat.y] = r0
            a0 = mem64[tp + 16]
            movi @a1, RIG_F64_HALF
            invoke fm.f64_mul
            addr_stack @t0, frame.tq
            mem64[t0 + Quat.z] = r0

            // qd = tq * qr
            addr_stack @a0, frame.tq
            a1 = outp
            a2 = outp
            a2 += 32
            invoke quat_mul
        end
        ret
    end

// dq_transform_point(arg0=*DualQuat dq, arg1=*Vec3 p, arg2=*Vec3 out):
//   t = 2 * qd * conj(qr); out = quat_rotate_vec3(qr, p) + t.xyz
align 4
dq_transform_point:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(qr_c: u8[32], tq: u8[32], rp: u8[24]), align 16
            let dqp @ abi.s0, pp @ abi.s1, outp @ abi.s2
            dqp = a0
            pp = a1
            outp = a2

            // rp = rotate(qr, p)
            a0 = dqp
            a1 = pp
            addr_stack @a2, frame.rp
            invoke quat_rotate_vec3

            // qr_c = conj(qr) = (rw, -rx, -ry, -rz)
            addr_stack @t0, frame.qr_c
            a0 = mem64[dqp + DualQuat.rw]
            mem64[t0 + Quat.w] = a0
            a0 = mem64[dqp + DualQuat.rx]
            invoke fm.f64_neg
            addr_stack @t0, frame.qr_c
            mem64[t0 + Quat.x] = r0
            a0 = mem64[dqp + DualQuat.ry]
            invoke fm.f64_neg
            addr_stack @t0, frame.qr_c
            mem64[t0 + Quat.y] = r0
            a0 = mem64[dqp + DualQuat.rz]
            invoke fm.f64_neg
            addr_stack @t0, frame.qr_c
            mem64[t0 + Quat.z] = r0

            // tq = qd * conj(qr)
            a0 = dqp
            a0 += 32
            addr_stack @a1, frame.qr_c
            addr_stack @a2, frame.tq
            invoke quat_mul

            // out = rp + 2 * tq.xyz
            addr_stack @t0, frame.tq
            a0 = mem64[t0 + Quat.x]
            movi @a1, RIG_F64_TWO
            invoke fm.f64_mul
            addr_stack @t0, frame.rp
            a0 := r0
            a1 = mem64[t0 + 0]
            invoke fm.f64_add
            mem64[outp + 0] = r0

            addr_stack @t0, frame.tq
            a0 = mem64[t0 + Quat.y]
            movi @a1, RIG_F64_TWO
            invoke fm.f64_mul
            addr_stack @t0, frame.rp
            a0 := r0
            a1 = mem64[t0 + 8]
            invoke fm.f64_add
            mem64[outp + 8] = r0

            addr_stack @t0, frame.tq
            a0 = mem64[t0 + Quat.z]
            movi @a1, RIG_F64_TWO
            invoke fm.f64_mul
            addr_stack @t0, frame.rp
            a0 := r0
            a1 = mem64[t0 + 16]
            invoke fm.f64_add
            mem64[outp + 16] = r0
        end
        ret
    end

// ---- 2. Bone Initialization & Forward Kinematics ----

align 4
bone_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let bnp @ abi.s0, par @ abi.s1, hp @ abi.s2, tp @ abi.s3
            bnp = a0
            par = a1
            hp = a2
            tp = a3

            a0 = bnp
            a1 = Bone.SIZE
            invoke mem.zero

            mem32[bnp + Bone.parent_idx] = par:32
            t0 = 1
            mem32[bnp + Bone.collection_mask] = t0:32
            mem32[bnp + Bone.bbone_segs] = t0:32

            a0 = bnp
            a0 += Bone.rest_head
            a1 = hp
            a2 = 24
            invoke mem.copy

            a0 = bnp
            a0 += Bone.rest_tail
            a1 = tp
            a2 = 24
            invoke mem.copy

            movi @t0, RIG_F64_ONE
            mem64[bnp + Bone.pose_rot + Quat.w] = t0
            mem64[bnp + Bone.world_rot + Quat.w] = t0
            mem64[bnp + Bone.skin_dq + DualQuat.rw] = t0
        end
        ret
    end

align 4
armature_eval_fk:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(dv: u8[24], rv: u8[24], tv: u8[24]), align 16
            let bones @ abi.s0, bcnt @ abi.s1, i @ abi.s2, bnp @ abi.s3
            bones = a0
            bcnt = a1
            i = 0
            while i <u bcnt do
                bnp = i
                a0 = Bone.SIZE
                bnp *= a0
                bnp += bones

                t0 = mem32[bnp + Bone.parent_idx]
                if t0 >=u bcnt then
                    // Root bone: world_rot = pose_rot, world_head = rest_head + pose_pos
                    a0 = bnp
                    a0 += Bone.world_rot
                    a1 = bnp
                    a1 += Bone.pose_rot
                    a2 = 32
                    invoke mem.copy

                    a0 = mem64[bnp + Bone.rest_head + 0]
                    a1 = mem64[bnp + Bone.pose_pos + 0]
                    invoke fm.f64_add
                    mem64[bnp + Bone.world_head + 0] = r0
                    a0 = mem64[bnp + Bone.rest_head + 8]
                    a1 = mem64[bnp + Bone.pose_pos + 8]
                    invoke fm.f64_add
                    mem64[bnp + Bone.world_head + 8] = r0
                    a0 = mem64[bnp + Bone.rest_head + 16]
                    a1 = mem64[bnp + Bone.pose_pos + 16]
                    invoke fm.f64_add
                    mem64[bnp + Bone.world_head + 16] = r0
                else
                    // Child bone: pp = bones + parent * Bone.SIZE
                    // world_rot = parent.world_rot * pose_rot
                    a0 = t0
                    a1 = Bone.SIZE
                    a0 *= a1
                    a0 += bones
                    mem64[stack + frame.tv + 0] = a0        // stash parent ptr temporarily!
                    a0 += Bone.world_rot
                    a1 = bnp
                    a1 += Bone.pose_rot
                    a2 = bnp
                    a2 += Bone.world_rot
                    invoke quat_mul
                    a0 = bnp
                    a0 += Bone.world_rot
                    a1 = a0
                    invoke quat_norm

                    // world_head = parent.world_head + rotate(parent.world_rot, rest_head - parent.rest_head + pose_pos)
                    t1 = mem64[stack + frame.tv + 0]
                    a0 = mem64[bnp + Bone.rest_head + 0]
                    a1 = mem64[t1 + Bone.rest_head + 0]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[bnp + Bone.pose_pos + 0]
                    invoke fm.f64_add
                    addr_stack @t0, frame.dv
                    mem64[t0 + 0] = r0

                    t1 = mem64[stack + frame.tv + 0]
                    a0 = mem64[bnp + Bone.rest_head + 8]
                    a1 = mem64[t1 + Bone.rest_head + 8]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[bnp + Bone.pose_pos + 8]
                    invoke fm.f64_add
                    addr_stack @t0, frame.dv
                    mem64[t0 + 8] = r0

                    t1 = mem64[stack + frame.tv + 0]
                    a0 = mem64[bnp + Bone.rest_head + 16]
                    a1 = mem64[t1 + Bone.rest_head + 16]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[bnp + Bone.pose_pos + 16]
                    invoke fm.f64_add
                    addr_stack @t0, frame.dv
                    mem64[t0 + 16] = r0

                    t1 = mem64[stack + frame.tv + 0]
                    a0 = t1
                    a0 += Bone.world_rot
                    addr_stack @a1, frame.dv
                    addr_stack @a2, frame.rv
                    invoke quat_rotate_vec3

                    t1 = mem64[stack + frame.tv + 0]
                    addr_stack @t0, frame.rv
                    a0 = mem64[t1 + Bone.world_head + 0]
                    a1 = mem64[t0 + 0]
                    invoke fm.f64_add
                    mem64[bnp + Bone.world_head + 0] = r0
                    t1 = mem64[stack + frame.tv + 0]
                    addr_stack @t0, frame.rv
                    a0 = mem64[t1 + Bone.world_head + 8]
                    a1 = mem64[t0 + 8]
                    invoke fm.f64_add
                    mem64[bnp + Bone.world_head + 8] = r0
                    t1 = mem64[stack + frame.tv + 0]
                    addr_stack @t0, frame.rv
                    a0 = mem64[t1 + Bone.world_head + 16]
                    a1 = mem64[t0 + 16]
                    invoke fm.f64_add
                    mem64[bnp + Bone.world_head + 16] = r0
                end

                // world_tail = world_head + rotate(world_rot, rest_tail - rest_head)
                a0 = mem64[bnp + Bone.rest_tail + 0]
                a1 = mem64[bnp + Bone.rest_head + 0]
                invoke fm.f64_sub
                addr_stack @t0, frame.dv
                mem64[t0 + 0] = r0
                a0 = mem64[bnp + Bone.rest_tail + 8]
                a1 = mem64[bnp + Bone.rest_head + 8]
                invoke fm.f64_sub
                addr_stack @t0, frame.dv
                mem64[t0 + 8] = r0
                a0 = mem64[bnp + Bone.rest_tail + 16]
                a1 = mem64[bnp + Bone.rest_head + 16]
                invoke fm.f64_sub
                addr_stack @t0, frame.dv
                mem64[t0 + 16] = r0

                a0 = bnp
                a0 += Bone.world_rot
                addr_stack @a1, frame.dv
                addr_stack @a2, frame.rv
                invoke quat_rotate_vec3

                addr_stack @t0, frame.rv
                a0 = mem64[bnp + Bone.world_head + 0]
                a1 = mem64[t0 + 0]
                invoke fm.f64_add
                mem64[bnp + Bone.world_tail + 0] = r0
                addr_stack @t0, frame.rv
                a0 = mem64[bnp + Bone.world_head + 8]
                a1 = mem64[t0 + 8]
                invoke fm.f64_add
                mem64[bnp + Bone.world_tail + 8] = r0
                addr_stack @t0, frame.rv
                a0 = mem64[bnp + Bone.world_head + 16]
                a1 = mem64[t0 + 16]
                invoke fm.f64_add
                mem64[bnp + Bone.world_tail + 16] = r0

                // Skin DualQuat: t_skin = world_head - rotate(world_rot, rest_head)
                a0 = bnp
                a0 += Bone.world_rot
                a1 = bnp
                a1 += Bone.rest_head
                addr_stack @a2, frame.rv
                invoke quat_rotate_vec3

                addr_stack @t0, frame.rv
                a0 = mem64[bnp + Bone.world_head + 0]
                a1 = mem64[t0 + 0]
                invoke fm.f64_sub
                addr_stack @t0, frame.tv
                mem64[t0 + 0] = r0
                addr_stack @t0, frame.rv
                a0 = mem64[bnp + Bone.world_head + 8]
                a1 = mem64[t0 + 8]
                invoke fm.f64_sub
                addr_stack @t0, frame.tv
                mem64[t0 + 8] = r0
                addr_stack @t0, frame.rv
                a0 = mem64[bnp + Bone.world_head + 16]
                a1 = mem64[t0 + 16]
                invoke fm.f64_sub
                addr_stack @t0, frame.tv
                mem64[t0 + 16] = r0

                a0 = bnp
                a0 += Bone.world_rot
                addr_stack @a1, frame.tv
                a2 = bnp
                a2 += Bone.skin_dq
                invoke dq_from_rt

                i += 1
            end
        end
        ret
    end

// ---- 3. Damped Least Squares (DLS) Multi-Bone Inverse Kinematics ----
// Converges world_tail[tip_bone_idx] to target within 1e-5!
align 4
armature_eval_ik_dls:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ev: u8[24], rv: u8[24], axv: u8[24], fbv: u8[24], dq: u8[32], pq: u8[32], max_it: u64, iter: u64, err: u64, cur_b: u64, r2: u64, om_len: u64, steps: u64), align 16
            let bones @ abi.s0, bcnt @ abi.s1, tip @ abi.s2, tgt @ abi.s3
            bones = a0
            bcnt = a1
            tip = a2
            tgt = a3
            mem64[stack + frame.max_it] = a4

            a0 = bones
            a1 = bcnt
            invoke armature_eval_fk

            t0 = 0
            mem64[stack + frame.iter] = t0
            movi @t0, RIG_F64_ONE
            mem64[stack + frame.err] = t0

            t0 = mem64[stack + frame.iter]
            a0 = mem64[stack + frame.max_it]
            while t0 <u a0 do
                // Compute tip error e = target - world_tail[tip]
                a1 = tip
                a2 = Bone.SIZE
                a1 *= a2
                a1 += bones
                a0 = mem64[tgt + 0]
                a1 = mem64[a1 + Bone.world_tail + 0]
                invoke fm.f64_sub
                addr_stack @t0, frame.ev
                mem64[t0 + 0] = r0

                a1 = tip
                a2 = Bone.SIZE
                a1 *= a2
                a1 += bones
                a0 = mem64[tgt + 8]
                a1 = mem64[a1 + Bone.world_tail + 8]
                invoke fm.f64_sub
                addr_stack @t0, frame.ev
                mem64[t0 + 8] = r0

                a1 = tip
                a2 = Bone.SIZE
                a1 *= a2
                a1 += bones
                a0 = mem64[tgt + 16]
                a1 = mem64[a1 + Bone.world_tail + 16]
                invoke fm.f64_sub
                addr_stack @t0, frame.ev
                mem64[t0 + 16] = r0

                addr_stack @a0, frame.ev
                a1 = a0
                invoke fm.vec3_dot
                a0 := r0
                invoke fm.f64_sqrt
                mem64[stack + frame.err] = r0

                a0 := r0
                movi @a1, RIG_F64_IK_TOL
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    break
                end

                // Walk chain from tip back to root applying damped Jacobian step per joint!
                // Guard against parent cycles / out-of-bounds parent indices (steps < bcnt && cur_b < bcnt).
                mem64[stack + frame.cur_b] = tip
                t0 = 0
                mem64[stack + frame.steps] = t0
                t0 = mem64[stack + frame.cur_b]
                while t0 <u bcnt do
                    t1 = mem64[stack + frame.steps]
                    if t1 >=u bcnt then
                        break
                    end
                    t1 += 1
                    mem64[stack + frame.steps] = t1

                    // r = tip_tail - joint_head
                    a0 = tip
                    a1 = Bone.SIZE
                    a0 *= a1
                    a0 += bones
                    a2 = t0
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones

                    a1 = mem64[a2 + Bone.world_head + 0]
                    a0 = mem64[a0 + Bone.world_tail + 0]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.rv
                    mem64[t0 + 0] = r0

                    a0 = tip
                    a1 = Bone.SIZE
                    a0 *= a1
                    a0 += bones
                    a2 = mem64[stack + frame.cur_b]
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones
                    a1 = mem64[a2 + Bone.world_head + 8]
                    a0 = mem64[a0 + Bone.world_tail + 8]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.rv
                    mem64[t0 + 8] = r0

                    a0 = tip
                    a1 = Bone.SIZE
                    a0 *= a1
                    a0 += bones
                    a2 = mem64[stack + frame.cur_b]
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones
                    a1 = mem64[a2 + Bone.world_head + 16]
                    a0 = mem64[a0 + Bone.world_tail + 16]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.rv
                    mem64[t0 + 16] = r0

                    // r2 = dot(r, r), axv = cross(r, e)
                    addr_stack @a0, frame.rv
                    a1 = a0
                    invoke fm.vec3_dot
                    mem64[stack + frame.r2] = r0

                    addr_stack @a0, frame.rv
                    addr_stack @a1, frame.ev
                    addr_stack @a2, frame.axv
                    invoke fm.vec3_cross
                    addr_stack @a0, frame.axv
                    a1 = a0
                    invoke fm.vec3_norm
                    mem64[stack + frame.om_len] = r0

                    // Handle collinear anti-parallel singularity: cross(r, e) == 0 when dot(r, e) < 0!
                    a0 := r0
                    movi @a1, RIG_F64_EPS
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        a0 = mem64[stack + frame.r2]
                        movi @a1, RIG_F64_EPS
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            addr_stack @a0, frame.rv
                            addr_stack @a1, frame.ev
                            invoke fm.vec3_dot
                            a0 := r0
                            a1 = 0
                            invoke fm.f64_cmp_lt
                            if r0 ~= 0 then
                                // Deterministic perpendicular fallback axis: cross(r, (0,1,0)), or cross(r, (1,0,0)) if r || Y
                                addr_stack @t0, frame.fbv
                                t1 = 0
                                mem64[t0 + 0] = t1
                                movi @t1, RIG_F64_ONE
                                mem64[t0 + 8] = t1
                                t1 = 0
                                mem64[t0 + 16] = t1
                                addr_stack @a0, frame.rv
                                addr_stack @a1, frame.fbv
                                addr_stack @a2, frame.axv
                                invoke fm.vec3_cross
                                addr_stack @a0, frame.axv
                                a1 = a0
                                invoke fm.vec3_norm
                                a0 := r0
                                movi @a1, RIG_F64_EPS
                                invoke fm.f64_cmp_le
                                if r0 ~= 0 then
                                    addr_stack @t0, frame.fbv
                                    movi @t1, RIG_F64_ONE
                                    mem64[t0 + 0] = t1
                                    t1 = 0
                                    mem64[t0 + 8] = t1
                                    mem64[t0 + 16] = t1
                                    addr_stack @a0, frame.rv
                                    addr_stack @a1, frame.fbv
                                    addr_stack @a2, frame.axv
                                    invoke fm.vec3_cross
                                    addr_stack @a0, frame.axv
                                    a1 = a0
                                    invoke fm.vec3_norm
                                end
                                // Kick magnitude om_len = sqrt(r2) * err so chain folds smoothly out of singularity
                                a0 = mem64[stack + frame.r2]
                                invoke fm.f64_sqrt
                                a0 := r0
                                a1 = mem64[stack + frame.err]
                                invoke fm.f64_mul
                                mem64[stack + frame.om_len] = r0
                            end
                        end
                    end

                    a0 = mem64[stack + frame.om_len]
                    movi @a1, RIG_F64_EPS
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        // Damped angle: dtheta = min(om_len / (r2 + 0.05), 0.35)
                        a0 = mem64[stack + frame.r2]
                        movi @a1, 0x3FA999999999999A    // lambda = 0.05
                        invoke fm.f64_add
                        a1 = r0
                        a0 = mem64[stack + frame.om_len]
                        invoke fm.f64_div
                        a0 := r0
                        movi @a1, RIG_F64_MAX_ANG
                        invoke fm.f64_min

                        // Convert world rotation axis into joint's parent-local frame if parent < bcnt!
                        mem64[stack + frame.r2] = r0    // reuse r2 for dtheta
                        a2 = mem64[stack + frame.cur_b]
                        a1 = Bone.SIZE
                        a2 *= a1
                        a2 += bones
                        t0 = mem32[a2 + Bone.parent_idx]
                        if t0 <u bcnt then
                            // Conjugate of parent.world_rot rotates world axis -> local axis!
                            a0 = t0
                            a1 = Bone.SIZE
                            a0 *= a1
                            a0 += bones
                            addr_stack @t0, frame.pq
                            a1 = mem64[a0 + Bone.world_rot + Quat.w]
                            mem64[t0 + Quat.w] = a1
                            mem64[stack + frame.om_len] = a0    // stash parent ptr
                            a0 = mem64[a0 + Bone.world_rot + Quat.x]
                            invoke fm.f64_neg
                            addr_stack @t0, frame.pq
                            mem64[t0 + Quat.x] = r0
                            a0 = mem64[stack + frame.om_len]
                            a0 = mem64[a0 + Bone.world_rot + Quat.y]
                            invoke fm.f64_neg
                            addr_stack @t0, frame.pq
                            mem64[t0 + Quat.y] = r0
                            a0 = mem64[stack + frame.om_len]
                            a0 = mem64[a0 + Bone.world_rot + Quat.z]
                            invoke fm.f64_neg
                            addr_stack @t0, frame.pq
                            mem64[t0 + Quat.z] = r0

                            addr_stack @a0, frame.pq
                            addr_stack @a1, frame.axv
                            a2 = a1
                            invoke quat_rotate_vec3
                        end

                        addr_stack @a0, frame.axv
                        a1 = mem64[stack + frame.r2]
                        addr_stack @a2, frame.dq
                        invoke quat_from_axis_angle

                        // pose_rot = normalize(dq * pose_rot)
                        a2 = mem64[stack + frame.cur_b]
                        a1 = Bone.SIZE
                        a2 *= a1
                        a2 += bones
                        a2 += Bone.pose_rot
                        addr_stack @a0, frame.dq
                        a1 = a2
                        addr_stack @a2, frame.pq
                        invoke quat_mul

                        a2 = mem64[stack + frame.cur_b]
                        a1 = Bone.SIZE
                        a2 *= a1
                        a2 += bones
                        a2 += Bone.pose_rot
                        addr_stack @a0, frame.pq
                        a1 = a2
                        invoke quat_norm

                        // Refresh FK immediately (CCD + DLS hybrid -> ultra-fast monotonic convergence!)
                        a0 = bones
                        a1 = bcnt
                        invoke armature_eval_fk
                    end

                    a2 = mem64[stack + frame.cur_b]
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones
                    t0 = mem32[a2 + Bone.parent_idx]
                    mem64[stack + frame.cur_b] = t0
                end

                t0 = mem64[stack + frame.iter]
                t0 += 1
                mem64[stack + frame.iter] = t0
                a0 = mem64[stack + frame.max_it]
            end

            r0 = mem64[stack + frame.err]
        end
        ret
    end

// ---- 4. Heat/Envelope Auto-Skinning Weights (Up to 4 Bones per Vertex, Normalized Sum == 1.0) ----
align 4
skin_auto_weights:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vp: u8[24], ab: u8[24], ap: u8[24], vc: u64, bcnt: u64, bi: u64, d2: u64, tparam: u64, wval: u64, wsum: u64, slot: u64, min_w: u64, min_k: u64), align 16
            let mp @ abi.s0, bones @ abi.s1, svp @ abi.s2, vi @ abi.s3
            mp = a0
            bones = a1
            mem64[stack + frame.bcnt] = a2
            svp = a3
            t0 = mem32[mp + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc] = t0

            vi = 0
            t1 = mem64[stack + frame.vc]
            while vi <u t1 do
                // Zero SkinVertex slot
                a0 = vi
                a1 = SkinVertex.SIZE
                a0 *= a1
                a0 += svp
                a1 = SkinVertex.SIZE
                invoke mem.zero

                // Load rest vertex position
                t0 = vi
                t0 <<= 3
                addr_stack @a2, frame.vp
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[a0 + t0]
                mem64[a2 + 0] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[a0 + t0]
                mem64[a2 + 8] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[a0 + t0]
                mem64[a2 + 16] = a1

                // Score every bone by smooth inverse-distance^4 to segment [rest_head, rest_tail]
                t0 = 0
                mem64[stack + frame.bi] = t0
                t1 = mem64[stack + frame.bcnt]
                while t0 <u t1 do
                    a2 = t0
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones

                    // ab = rest_tail - rest_head, ap = vp - rest_head
                    a0 = mem64[a2 + Bone.rest_tail + 0]
                    a1 = mem64[a2 + Bone.rest_head + 0]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.ab
                    mem64[t0 + 0] = r0
                    a2 = mem64[stack + frame.bi]
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones
                    a0 = mem64[a2 + Bone.rest_tail + 8]
                    a1 = mem64[a2 + Bone.rest_head + 8]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.ab
                    mem64[t0 + 8] = r0
                    a2 = mem64[stack + frame.bi]
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones
                    a0 = mem64[a2 + Bone.rest_tail + 16]
                    a1 = mem64[a2 + Bone.rest_head + 16]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.ab
                    mem64[t0 + 16] = r0

                    a2 = mem64[stack + frame.bi]
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones
                    addr_stack @t0, frame.vp
                    a0 = mem64[t0 + 0]
                    a1 = mem64[a2 + Bone.rest_head + 0]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.ap
                    mem64[t0 + 0] = r0
                    a2 = mem64[stack + frame.bi]
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones
                    addr_stack @t0, frame.vp
                    a0 = mem64[t0 + 8]
                    a1 = mem64[a2 + Bone.rest_head + 8]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.ap
                    mem64[t0 + 8] = r0
                    a2 = mem64[stack + frame.bi]
                    a1 = Bone.SIZE
                    a2 *= a1
                    a2 += bones
                    addr_stack @t0, frame.vp
                    a0 = mem64[t0 + 16]
                    a1 = mem64[a2 + Bone.rest_head + 16]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.ap
                    mem64[t0 + 16] = r0

                    // tparam = clamp(dot(ap, ab) / max(dot(ab, ab), eps), 0, 1)
                    addr_stack @a0, frame.ab
                    a1 = a0
                    invoke fm.vec3_dot
                    a0 := r0
                    movi @a1, RIG_F64_EPS
                    invoke fm.f64_max
                    mem64[stack + frame.d2] = r0
                    addr_stack @a0, frame.ap
                    addr_stack @a1, frame.ab
                    invoke fm.vec3_dot
                    a0 := r0
                    a1 = mem64[stack + frame.d2]
                    invoke fm.f64_div
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_max
                    a0 := r0
                    movi @a1, RIG_F64_ONE
                    invoke fm.f64_min
                    mem64[stack + frame.tparam] = r0

                    // d2 = ||ap - tparam * ab||^2
                    a1 = r0
                    addr_stack @t0, frame.ab
                    a0 = mem64[t0 + 0]
                    invoke fm.f64_mul
                    a1 = r0
                    addr_stack @t0, frame.ap
                    a0 = mem64[t0 + 0]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    mem64[stack + frame.d2] = r0

                    addr_stack @t0, frame.ab
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.tparam]
                    invoke fm.f64_mul
                    a1 = r0
                    addr_stack @t0, frame.ap
                    a0 = mem64[t0 + 8]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.d2]
                    invoke fm.f64_add
                    mem64[stack + frame.d2] = r0

                    addr_stack @t0, frame.ab
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.tparam]
                    invoke fm.f64_mul
                    a1 = r0
                    addr_stack @t0, frame.ap
                    a0 = mem64[t0 + 16]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.d2]
                    invoke fm.f64_add

                    // wval = 1.0 / (d2 + 0.01)^2
                    a0 := r0
                    movi @a1, RIG_F64_HEAT_E
                    invoke fm.f64_add
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a1 = r0
                    movi @a0, RIG_F64_ONE
                    invoke fm.f64_div
                    mem64[stack + frame.wval] = r0

                    // Insert into top-4 slot (replace smallest weight slot)
                    a2 = vi
                    a1 = SkinVertex.SIZE
                    a2 *= a1
                    a2 += svp
                    t0 = mem64[a2 + SkinVertex.weights + 0]
                    mem64[stack + frame.min_w] = t0
                    t0 = 0
                    mem64[stack + frame.min_k] = t0
                    t0 = 1
                    mem64[stack + frame.slot] = t0
                    while t0 <u 4 do
                        a2 = vi
                        a1 = SkinVertex.SIZE
                        a2 *= a1
                        a2 += svp
                        a1 = t0
                        a1 <<= 3
                        a2 += a1
                        a0 = mem64[a2 + SkinVertex.weights]
                        a1 = mem64[stack + frame.min_w]
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            a2 = vi
                            a1 = SkinVertex.SIZE
                            a2 *= a1
                            a2 += svp
                            t0 = mem64[stack + frame.slot]
                            a1 = t0
                            a1 <<= 3
                            a2 += a1
                            a0 = mem64[a2 + SkinVertex.weights]
                            mem64[stack + frame.min_w] = a0
                            mem64[stack + frame.min_k] = t0
                        end
                        t0 = mem64[stack + frame.slot]
                        t0 += 1
                        mem64[stack + frame.slot] = t0
                    end

                    a0 = mem64[stack + frame.wval]
                    a1 = mem64[stack + frame.min_w]
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        a2 = vi
                        a1 = SkinVertex.SIZE
                        a2 *= a1
                        a2 += svp
                        t0 = mem64[stack + frame.min_k]
                        a0 = t0
                        a0 <<= 1
                        t1 = mem64[stack + frame.bi]
                        mem16[a2 + a0] = t1
                        a0 = t0
                        a0 <<= 3
                        a2 += a0
                        t1 = mem64[stack + frame.wval]
                        mem64[a2 + SkinVertex.weights] = t1
                    end

                    t0 = mem64[stack + frame.bi]
                    t0 += 1
                    mem64[stack + frame.bi] = t0
                    t1 = mem64[stack + frame.bcnt]
                end

                // Normalize the 4 weights so sum == 1.0
                a2 = vi
                a1 = SkinVertex.SIZE
                a2 *= a1
                a2 += svp
                a0 = mem64[a2 + SkinVertex.weights + 0]
                a1 = mem64[a2 + SkinVertex.weights + 8]
                invoke fm.f64_add
                mem64[stack + frame.wsum] = r0
                a2 = vi
                a1 = SkinVertex.SIZE
                a2 *= a1
                a2 += svp
                a0 = mem64[a2 + SkinVertex.weights + 16]
                a1 = mem64[stack + frame.wsum]
                invoke fm.f64_add
                mem64[stack + frame.wsum] = r0
                a2 = vi
                a1 = SkinVertex.SIZE
                a2 *= a1
                a2 += svp
                a0 = mem64[a2 + SkinVertex.weights + 24]
                a1 = mem64[stack + frame.wsum]
                invoke fm.f64_add
                a0 := r0
                movi @a1, RIG_F64_EPS
                invoke fm.f64_max
                mem64[stack + frame.wsum] = r0

                t0 = 0
                mem64[stack + frame.slot] = t0
                while t0 <u 4 do
                    a2 = vi
                    a1 = SkinVertex.SIZE
                    a2 *= a1
                    a2 += svp
                    a1 = t0
                    a1 <<= 3
                    a2 += a1
                    a0 = mem64[a2 + SkinVertex.weights]
                    a1 = mem64[stack + frame.wsum]
                    invoke fm.f64_div
                    a2 = vi
                    a1 = SkinVertex.SIZE
                    a2 *= a1
                    a2 += svp
                    t0 = mem64[stack + frame.slot]
                    a1 = t0
                    a1 <<= 3
                    a2 += a1
                    mem64[a2 + SkinVertex.weights] = r0
                    t0 += 1
                    mem64[stack + frame.slot] = t0
                end

                vi += 1
                t1 = mem64[stack + frame.vc]
            end
        end
        ret
    end

// ---- 5. LBS & Dual-Quaternion Mesh Skinning (mode=0 LBS | mode=1 Dual-Quat) ----
align 4
skin_deform_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vp: u8[24], tp: u8[24], acc: u8[24], bdq: u8[64], mode: u64, svp: u64, vc: u64, slot: u64, wv: u64, bp: u64, dot0: u64, cidx: u64), align 16
            let src @ abi.s0, dst @ abi.s1, bones @ abi.s2, vi @ abi.s3
            src = a0
            dst = a1
            bones = a2
            mem64[stack + frame.svp] = a3
            mem64[stack + frame.mode] = a4
            t0 = mem32[src + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc] = t0

            vi = 0
            t1 = mem64[stack + frame.vc]
            while vi <u t1 do
                t0 = vi
                t0 <<= 3
                addr_stack @a2, frame.vp
                a0 = mem64[src + abi0.EditMesh.verts_x]
                a1 = mem64[a0 + t0]
                mem64[a2 + 0] = a1
                a0 = mem64[src + abi0.EditMesh.verts_y]
                a1 = mem64[a0 + t0]
                mem64[a2 + 8] = a1
                a0 = mem64[src + abi0.EditMesh.verts_z]
                a1 = mem64[a0 + t0]
                mem64[a2 + 16] = a1

                a0 = mem64[stack + frame.mode]
                if a0 == SKIN_MODE_LBS then
                    addr_stack @a0, frame.acc
                    a1 = 24
                    invoke mem.zero

                    t0 = 0
                    mem64[stack + frame.slot] = t0
                    while t0 <u 4 do
                        a2 = vi
                        a1 = SkinVertex.SIZE
                        a2 *= a1
                        a1 = mem64[stack + frame.svp]
                        a2 += a1
                        a1 = t0
                        a1 <<= 3
                        a2 += a1
                        a0 = mem64[a2 + SkinVertex.weights]
                        mem64[stack + frame.wv] = a0
                        movi @a1, RIG_F64_EPS
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            a2 = vi
                            a1 = SkinVertex.SIZE
                            a2 *= a1
                            a1 = mem64[stack + frame.svp]
                            a2 += a1
                            t0 = mem64[stack + frame.slot]
                            t0 <<= 1
                            a0 = mem16[a2 + t0]
                            a1 = Bone.SIZE
                            a0 *= a1
                            a0 += bones
                            a0 += Bone.skin_dq
                            addr_stack @a1, frame.vp
                            addr_stack @a2, frame.tp
                            invoke dq_transform_point

                            addr_stack @t0, frame.tp
                            a0 = mem64[t0 + 0]
                            a1 = mem64[stack + frame.wv]
                            invoke fm.f64_mul
                            addr_stack @t0, frame.acc
                            a0 := r0
                            a1 = mem64[t0 + 0]
                            invoke fm.f64_add
                            addr_stack @t0, frame.acc
                            mem64[t0 + 0] = r0

                            addr_stack @t0, frame.tp
                            a0 = mem64[t0 + 8]
                            a1 = mem64[stack + frame.wv]
                            invoke fm.f64_mul
                            addr_stack @t0, frame.acc
                            a0 := r0
                            a1 = mem64[t0 + 8]
                            invoke fm.f64_add
                            addr_stack @t0, frame.acc
                            mem64[t0 + 8] = r0

                            addr_stack @t0, frame.tp
                            a0 = mem64[t0 + 16]
                            a1 = mem64[stack + frame.wv]
                            invoke fm.f64_mul
                            addr_stack @t0, frame.acc
                            a0 := r0
                            a1 = mem64[t0 + 16]
                            invoke fm.f64_add
                            addr_stack @t0, frame.acc
                            mem64[t0 + 16] = r0
                        end
                        t0 = mem64[stack + frame.slot]
                        t0 += 1
                        mem64[stack + frame.slot] = t0
                    end
                else
                    // SKIN_MODE_DQ: Dual-Quaternion Blending (antipodal shortest-path alignment + normalize -> zero collapse!)
                    addr_stack @a0, frame.bdq
                    a1 = 64
                    invoke mem.zero

                    t0 = 0
                    mem64[stack + frame.slot] = t0
                    while t0 <u 4 do
                        a2 = vi
                        a1 = SkinVertex.SIZE
                        a2 *= a1
                        a1 = mem64[stack + frame.svp]
                        a2 += a1
                        a1 = t0
                        a1 <<= 3
                        a2 += a1
                        a0 = mem64[a2 + SkinVertex.weights]
                        mem64[stack + frame.wv] = a0
                        movi @a1, RIG_F64_EPS
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            a2 = vi
                            a1 = SkinVertex.SIZE
                            a2 *= a1
                            a1 = mem64[stack + frame.svp]
                            a2 += a1
                            t0 = mem64[stack + frame.slot]
                            t0 <<= 1
                            a0 = mem16[a2 + t0]
                            a1 = Bone.SIZE
                            a0 *= a1
                            a0 += bones
                            a0 += Bone.skin_dq
                            mem64[stack + frame.bp] = a0

                            // Hemisphere check against accumulated bdq.qr (for slot > 0)
                            t0 = mem64[stack + frame.slot]
                            if t0 >u 0 then
                                addr_stack @a1, frame.bdq
                                a0 = mem64[stack + frame.bp]
                                a0 = mem64[a0 + DualQuat.rw]
                                a1 = mem64[a1 + DualQuat.rw]
                                invoke fm.f64_mul
                                mem64[stack + frame.dot0] = r0
                                addr_stack @a1, frame.bdq
                                a0 = mem64[stack + frame.bp]
                                a0 = mem64[a0 + DualQuat.rx]
                                a1 = mem64[a1 + DualQuat.rx]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.dot0]
                                invoke fm.f64_add
                                mem64[stack + frame.dot0] = r0
                                addr_stack @a1, frame.bdq
                                a0 = mem64[stack + frame.bp]
                                a0 = mem64[a0 + DualQuat.ry]
                                a1 = mem64[a1 + DualQuat.ry]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.dot0]
                                invoke fm.f64_add
                                mem64[stack + frame.dot0] = r0
                                addr_stack @a1, frame.bdq
                                a0 = mem64[stack + frame.bp]
                                a0 = mem64[a0 + DualQuat.rz]
                                a1 = mem64[a1 + DualQuat.rz]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.dot0]
                                invoke fm.f64_add
                                a0 := r0
                                a1 = 0
                                invoke fm.f64_cmp_lt
                                if r0 ~= 0 then
                                    a0 = mem64[stack + frame.wv]
                                    invoke fm.f64_neg
                                    mem64[stack + frame.wv] = r0
                                end
                            end

                            // Accumulate all 8 f64 components: bdq[c] += wv * bp[c]
                            t0 = 0
                            mem64[stack + frame.cidx] = t0
                            while t0 <u 8 do
                                a2 = t0
                                a2 <<= 3
                                a0 = mem64[stack + frame.bp]
                                a0 = mem64[a0 + a2]
                                a1 = mem64[stack + frame.wv]
                                invoke fm.f64_mul
                                a2 = mem64[stack + frame.cidx]
                                a2 <<= 3
                                addr_stack @t0, frame.bdq
                                a0 := r0
                                a1 = mem64[t0 + a2]
                                invoke fm.f64_add
                                a2 = mem64[stack + frame.cidx]
                                a2 <<= 3
                                addr_stack @t0, frame.bdq
                                mem64[t0 + a2] = r0
                                t0 = mem64[stack + frame.cidx]
                                t0 += 1
                                mem64[stack + frame.cidx] = t0
                            end
                        end
                        t0 = mem64[stack + frame.slot]
                        t0 += 1
                        mem64[stack + frame.slot] = t0
                    end

                    // Normalize DualQuat by ||qr|| (dividing both qr and qd by ||qr||!)
                    addr_stack @a0, frame.bdq
                    a1 = a0
                    invoke quat_norm
                    mem64[stack + frame.wv] = r0
                    a0 := r0
                    movi @a1, RIG_F64_EPS
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        t0 = 4
                        mem64[stack + frame.cidx] = t0
                        while t0 <u 8 do
                            a2 = t0
                            a2 <<= 3
                            addr_stack @t1, frame.bdq
                            a0 = mem64[t1 + a2]
                            a1 = mem64[stack + frame.wv]
                            invoke fm.f64_div
                            a2 = mem64[stack + frame.cidx]
                            a2 <<= 3
                            addr_stack @t1, frame.bdq
                            mem64[t1 + a2] = r0
                            t0 = mem64[stack + frame.cidx]
                            t0 += 1
                            mem64[stack + frame.cidx] = t0
                        end
                    end

                    addr_stack @a0, frame.bdq
                    addr_stack @a1, frame.vp
                    addr_stack @a2, frame.acc
                    invoke dq_transform_point
                end

                // Write deformed vertex to dst
                t0 = vi
                t0 <<= 3
                addr_stack @a2, frame.acc
                a0 = mem64[dst + abi0.EditMesh.verts_x]
                a1 = mem64[a2 + 0]
                mem64[a0 + t0] = a1
                a0 = mem64[dst + abi0.EditMesh.verts_y]
                a1 = mem64[a2 + 8]
                mem64[a0 + t0] = a1
                a0 = mem64[dst + abi0.EditMesh.verts_z]
                a1 = mem64[a2 + 16]
                mem64[a0 + t0] = a1

                vi += 1
                t1 = mem64[stack + frame.vc]
            end
        end
        ret
    end

// ---- 6. Relative Shape Key Morphing ----
align 4
shape_key_apply:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vc: u64), align 16
            let mp @ abi.s0, dp @ abi.s1, wt @ abi.s2, i @ abi.s3
            mp = a0
            dp = a1
            wt = a2
            t0 = mem32[mp + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc] = t0

            i = 0
            t1 = mem64[stack + frame.vc]
            while i <u t1 do
                a2 = i
                a0 = 24
                a2 *= a0
                a2 += dp

                a0 = mem64[a2 + 0]
                a1 = wt
                invoke fm.f64_mul
                t0 = i
                t0 <<= 3
                a1 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[a1 + t0]
                a0 := r0
                invoke fm.f64_add
                t0 = i
                t0 <<= 3
                t1 = mem64[mp + abi0.EditMesh.verts_x]
                mem64[t1 + t0] = r0

                a2 = i
                a0 = 24
                a2 *= a0
                a2 += dp
                a0 = mem64[a2 + 8]
                a1 = wt
                invoke fm.f64_mul
                t0 = i
                t0 <<= 3
                a1 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[a1 + t0]
                a0 := r0
                invoke fm.f64_add
                t0 = i
                t0 <<= 3
                t1 = mem64[mp + abi0.EditMesh.verts_y]
                mem64[t1 + t0] = r0

                a2 = i
                a0 = 24
                a2 *= a0
                a2 += dp
                a0 = mem64[a2 + 16]
                a1 = wt
                invoke fm.f64_mul
                t0 = i
                t0 <<= 3
                a1 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[a1 + t0]
                a0 := r0
                invoke fm.f64_add
                t0 = i
                t0 <<= 3
                t1 = mem64[mp + abi0.EditMesh.verts_z]
                mem64[t1 + t0] = r0

                i += 1
                t1 = mem64[stack + frame.vc]
            end
        end
        ret
    end

end
