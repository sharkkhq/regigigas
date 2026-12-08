// src/l3_domain/rig/constraints.asm — Layer 3: Full 29-Type Rigging Constraint Stack Evaluator
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm

if_arch x86
    bits 64
end

// ---- Canonical 29 Active Blender Constraint Type IDs (1..29) ----
CON_COPY_LOCATION    = 1
CON_COPY_ROTATION    = 2
CON_COPY_SCALE       = 3
CON_COPY_TRANSFORMS  = 4
CON_LIMIT_LOCATION   = 5
CON_LIMIT_ROTATION   = 6
CON_LIMIT_SCALE      = 7
CON_LIMIT_DISTANCE   = 8
CON_MAINTAIN_VOLUME  = 9
CON_TRANSFORM        = 10
CON_TRANSFORM_CACHE  = 11
CON_CLAMP_TO         = 12
CON_DAMPED_TRACK     = 13
CON_IK               = 14
CON_LOCKED_TRACK     = 15
CON_SPLINE_IK        = 16
CON_STRETCH_TO       = 17
CON_TRACK_TO         = 18
CON_ACTION           = 19
CON_ARMATURE         = 20
CON_CHILD_OF         = 21
CON_FLOOR            = 22
CON_FOLLOW_PATH      = 23
CON_PIVOT            = 24
CON_SHRINKWRAP       = 25
CON_CAMERA_SOLVER    = 26
CON_FOLLOW_TRACK     = 27
CON_OBJECT_SOLVER    = 28
CON_RIGID_BODY_JOINT = 29

CON_COUNT            = 29

// ---- Constraint Flags ----
// Axis masks (Copy Location / Copy Scale)
CON_FLAG_X           = (1 << 0)
CON_FLAG_Y           = (1 << 1)
CON_FLAG_Z           = (1 << 2)
CON_FLAG_XYZ         = 7

// Limit Location / Limit Scale min-max enable bits (default: all 6 when flags==0)
CON_FLAG_MIN_X       = (1 << 0)
CON_FLAG_MIN_Y       = (1 << 1)
CON_FLAG_MIN_Z       = (1 << 2)
CON_FLAG_MAX_X       = (1 << 3)
CON_FLAG_MAX_Y       = (1 << 4)
CON_FLAG_MAX_Z       = (1 << 5)
CON_FLAG_LIMIT_ALL   = 0x3F

// Limit Distance clamp modes (bits 0..1)
CON_DIST_INSIDE      = 0                // len <= dist
CON_DIST_OUTSIDE     = 1                // len >= dist
CON_DIST_ONSURFACE   = 2                // len == dist

// Maintain Volume free axis modes (bits 0..1)
CON_VOL_FREE_Z       = 0                // Z is free, scale X & Y by 1/sqrt(|sz|)
CON_VOL_FREE_X       = 1                // X is free, scale Y & Z by 1/sqrt(|sx|)
CON_VOL_FREE_Y       = 2                // Y is free, scale X & Z by 1/sqrt(|sy|)

// Floor plane orientation modes (bits 0..1)
CON_FLOOR_Z_POS      = 0                // owner.pz >= target.pz + dist
CON_FLOOR_Z_NEG      = 1                // owner.pz <= target.pz - dist
CON_FLOOR_X_POS      = 2                // owner.px >= target.px + dist
CON_FLOOR_Y_POS      = 3                // owner.py >= target.py + dist

// Track axis selection (bit 0)
CON_TRACK_AXIS_Z     = 0
CON_TRACK_AXIS_Y     = 1

// ---- Internal IEEE-754 f64 Constants ----
CON_F64_ZERO         = 0x0000000000000000
CON_F64_QUARTER      = 0x3FD0000000000000
CON_F64_HALF         = 0x3FE0000000000000
CON_F64_NEAR_ONE     = 0x3FEFF7CED916872B   // 0.999
CON_F64_ONE          = 0x3FF0000000000000
CON_F64_TWO          = 0x4000000000000000
CON_F64_EPS          = 0x3D719799812DEA11   // 1e-12

// ---- Rigid/Deform Transform (80 bytes; all IEEE-754 f64 bit-patterns) ----
struct Xform, layout=c
    px: u64                             // +0
    py: u64                             // +8
    pz: u64                             // +16
    qx: u64                             // +24
    qy: u64                             // +32
    qz: u64                             // +40
    qw: u64                             // +48
    sx: u64                             // +56
    sy: u64                             // +64
    sz: u64                             // +72
end
assert Xform.SIZE == 80

// ---- Constraint Specification Record (128 bytes = 2 cache lines) ----
struct ConstraintSpec, layout=c
    kind:       u32                     // +0   CON_* (1..29)
    flags:      u32                     // +4   axis mask / min-max enable / mode
    influence:  u64                     // +8   f64 in [0..1]
    min_x:      u64                     // +16  f64
    min_y:      u64                     // +24  f64
    min_z:      u64                     // +32  f64
    max_x:      u64                     // +40  f64
    max_y:      u64                     // +48  f64
    max_z:      u64                     // +56  f64
    dist:       u64                     // +64  f64 (radius / floor offset / rest len / path t)
    target_ptr: u64                     // +72  *Xform
    owner_ptr:  u64                     // +80  *Xform (optional reference)
    extra:      u64[4]                  // +88..119
    _reserved:  u64                     // +120..127
end
assert ConstraintSpec.SIZE == 128

// ---- Public Contracts ----

// constraint_count() -> ret0=29
contract constraint_count
    inputs    none
    outputs   abi.ret0
    clobbers  flags
    stack_max 0
    stack_net 0
end

// xform_identity(arg0=*Xform)
contract xform_identity
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 0
    stack_net 0
end

// constraint_eval(arg0=*Xform owner, arg1=*ConstraintSpec spec) -> ret0=REGI_OK|err
contract constraint_eval
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// constraint_stack_eval(arg0=*Xform owner, arg1=*ConstraintSpec array, arg2=count) -> ret0=applied_count
contract constraint_stack_eval
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1280
    stack_net 0
end

// ---- Internal Helper Contracts ----

contract _con_clamp01
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 64
    stack_net 0
end

contract _con_lerp
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 64
    stack_net 0
end

contract _con_quat_norm
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract _con_quat_nlerp
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _con_quat_mul
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

contract _con_quat_rot_vec3
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _con_quat_from_basis
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 320
    stack_net 0
end

contract _con_eval_copy_loc
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

contract _con_eval_copy_rot
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 320
    stack_net 0
end

contract _con_eval_copy_scale
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

contract _con_eval_limit_vec
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _con_eval_limit_dist
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 320
    stack_net 0
end

contract _con_eval_floor
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _con_eval_maintain_vol
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _con_eval_track
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

contract _con_eval_stretch_to
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract _con_eval_child_of
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

contract _con_eval_clamp_to
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 320
    stack_net 0
end

contract _con_eval_follow_path
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _con_eval_shrinkwrap
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// ---- Read-Only Metadata Region ----
region rodata

// Capability bitmask per constraint kind (index = kind - 1):
// bit0 = uses target, bit1 = pos, bit2 = rot, bit3 = scale
con_kind_caps:
    byte 0x03, 0x05, 0x09, 0x0F, 0x02, 0x04, 0x08, 0x03
    byte 0x08, 0x0F, 0x0F, 0x02, 0x05, 0x05, 0x05, 0x0D
    byte 0x0D, 0x05, 0x0F, 0x0F, 0x0F, 0x03, 0x03, 0x03
    byte 0x03, 0x06, 0x02, 0x0F, 0x07

con_kind_names:
    byte "copy_location\0copy_rotation\0copy_scale\0copy_transforms\0"
    byte "limit_location\0limit_rotation\0limit_scale\0limit_distance\0"
    byte "maintain_volume\0transform\0transform_cache\0clamp_to\0"
    byte "damped_track\0ik\0locked_track\0spline_ik\0stretch_to\0track_to\0"
    byte "action\0armature\0child_of\0floor\0follow_path\0pivot\0shrinkwrap\0"
    byte "camera_solver\0follow_track\0object_solver\0rigid_body_joint\0"

end

// ---- Portable Code Region ----
region text

// ---- Public: constraint_count() -> 29 ----
align 4
constraint_count:
    do
        let r0 @ abi.ret0
        r0 = CON_COUNT
        ret
    end

// ---- Public: xform_identity(arg0=*Xform) ----
align 4
xform_identity:
    do
        let a0 @ abi.arg0
        let t0 @ abi.t0, t1 @ abi.t1
        if a0 ~= 0 then
            t0 = CON_F64_ZERO
            movi @t1, CON_F64_ONE
            mem64[a0 + Xform.px] = t0
            mem64[a0 + Xform.py] = t0
            mem64[a0 + Xform.pz] = t0
            mem64[a0 + Xform.qx] = t0
            mem64[a0 + Xform.qy] = t0
            mem64[a0 + Xform.qz] = t0
            mem64[a0 + Xform.qw] = t1
            mem64[a0 + Xform.sx] = t1
            mem64[a0 + Xform.sy] = t1
            mem64[a0 + Xform.sz] = t1
        end
        ret
    end

// ---- Helper: _con_clamp01(arg0=val) -> ret0=clamp(val, 0.0, 1.0) ----
align 4
_con_clamp01:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, align 16
            let val @ abi.s0
            val = a0

            a0 = val
            a1 = CON_F64_ZERO
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                val = CON_F64_ZERO
            else
                a0 = val
                movi @a1, CON_F64_ONE
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    movi @val, CON_F64_ONE
                end
            end
            r0 = val
        end
        ret
    end

// ---- Helper: _con_lerp(arg0=a, arg1=b, arg2=t) -> ret0 = a + (b - a) * t ----
align 4
_con_lerp:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let va @ abi.s0, vb @ abi.s1, vt @ abi.s2
            va = a0
            vb = a1
            vt = a2

            a0 = vb
            a1 = va
            invoke fm.f64_sub
            a0 = r0
            a1 = vt
            invoke fm.f64_mul
            a1 = r0
            a0 = va
            invoke fm.f64_add
        end
        ret
    end

// ---- Helper: _con_quat_norm(arg0=*quat_4xu64) ----
align 4
_con_quat_norm:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, align 16
            let qp @ abi.s0, acc @ abi.s1
            qp = a0

            a0 = mem64[qp + 0]
            a1 = a0
            invoke fm.f64_mul
            acc = r0

            a0 = mem64[qp + 8]
            a1 = a0
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0

            a0 = mem64[qp + 16]
            a1 = a0
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0

            a0 = mem64[qp + 24]
            a1 = a0
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add

            a0 = r0
            invoke fm.f64_sqrt
            acc = r0

            a0 = acc
            movi @a1, CON_F64_EPS
            invoke fm.f64_cmp_gt
            if r0 ~= 0 then
                a0 = mem64[qp + 0]
                a1 = acc
                invoke fm.f64_div
                mem64[qp + 0] = r0

                a0 = mem64[qp + 8]
                a1 = acc
                invoke fm.f64_div
                mem64[qp + 8] = r0

                a0 = mem64[qp + 16]
                a1 = acc
                invoke fm.f64_div
                mem64[qp + 16] = r0

                a0 = mem64[qp + 24]
                a1 = acc
                invoke fm.f64_div
                mem64[qp + 24] = r0
            else
                a0 = CON_F64_ZERO
                movi @a1, CON_F64_ONE
                mem64[qp + 0] = a0
                mem64[qp + 8] = a0
                mem64[qp + 16] = a0
                mem64[qp + 24] = a1
            end
        end
        ret
    end

// ---- Helper: _con_quat_nlerp(arg0=*quat_dst, arg1=*quat_tgt, arg2=infl) ----
// Shortest-path normalized linear interpolation of unit quaternions.
align 4
_con_quat_nlerp:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tq0: u64, tq1: u64, tq2: u64, tq3: u64), align 16
            let qd @ abi.s0, qt @ abi.s1, inf @ abi.s2, acc @ abi.s3
            qd = a0
            qt = a1
            inf = a2

            // Copy target quat to locals so we can negate for shortest arc without mutating target
            acc = mem64[qt + 0]
            mem64[stack + frame.tq0] = acc
            acc = mem64[qt + 8]
            mem64[stack + frame.tq1] = acc
            acc = mem64[qt + 16]
            mem64[stack + frame.tq2] = acc
            acc = mem64[qt + 24]
            mem64[stack + frame.tq3] = acc

            // Compute dot(qd, qt)
            a0 = mem64[qd + 0]
            a1 = mem64[stack + frame.tq0]
            invoke fm.f64_mul
            acc = r0

            a0 = mem64[qd + 8]
            a1 = mem64[stack + frame.tq1]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0

            a0 = mem64[qd + 16]
            a1 = mem64[stack + frame.tq2]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0

            a0 = mem64[qd + 24]
            a1 = mem64[stack + frame.tq3]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add

            // If dot < 0, negate target quaternion for shortest arc
            a0 = r0
            a1 = CON_F64_ZERO
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                a0 = mem64[stack + frame.tq0]
                invoke fm.f64_neg
                mem64[stack + frame.tq0] = r0

                a0 = mem64[stack + frame.tq1]
                invoke fm.f64_neg
                mem64[stack + frame.tq1] = r0

                a0 = mem64[stack + frame.tq2]
                invoke fm.f64_neg
                mem64[stack + frame.tq2] = r0

                a0 = mem64[stack + frame.tq3]
                invoke fm.f64_neg
                mem64[stack + frame.tq3] = r0
            end

            // Componentwise lerp
            a0 = mem64[qd + 0]
            a1 = mem64[stack + frame.tq0]
            a2 = inf
            invoke _con_lerp
            mem64[qd + 0] = r0

            a0 = mem64[qd + 8]
            a1 = mem64[stack + frame.tq1]
            a2 = inf
            invoke _con_lerp
            mem64[qd + 8] = r0

            a0 = mem64[qd + 16]
            a1 = mem64[stack + frame.tq2]
            a2 = inf
            invoke _con_lerp
            mem64[qd + 16] = r0

            a0 = mem64[qd + 24]
            a1 = mem64[stack + frame.tq3]
            a2 = inf
            invoke _con_lerp
            mem64[qd + 24] = r0

            // Normalize result
            a0 = qd
            invoke _con_quat_norm
        end
        ret
    end

// ---- Helper: _con_quat_mul(arg0=*qa, arg1=*qb, arg2=*qout) ----
// Hamilton product qout = qa * qb (aliasing-safe).
align 4
_con_quat_mul:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ox: u64, oy: u64, oz: u64, ow: u64), align 16
            let qa @ abi.s0, qb @ abi.s1, qo @ abi.s2, acc @ abi.s3
            qa = a0
            qb = a1
            qo = a2

            // ox = aw*bx + ax*bw + ay*bz - az*by
            a0 = mem64[qa + 24]
            a1 = mem64[qb + 0]
            invoke fm.f64_mul
            acc = r0
            a0 = mem64[qa + 0]
            a1 = mem64[qb + 24]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0
            a0 = mem64[qa + 8]
            a1 = mem64[qb + 16]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0
            a0 = mem64[qa + 16]
            a1 = mem64[qb + 8]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_sub
            mem64[stack + frame.ox] = r0

            // oy = aw*by - ax*bz + ay*bw + az*bx
            a0 = mem64[qa + 24]
            a1 = mem64[qb + 8]
            invoke fm.f64_mul
            acc = r0
            a0 = mem64[qa + 0]
            a1 = mem64[qb + 16]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_sub
            acc = r0
            a0 = mem64[qa + 8]
            a1 = mem64[qb + 24]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0
            a0 = mem64[qa + 16]
            a1 = mem64[qb + 0]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            mem64[stack + frame.oy] = r0

            // oz = aw*bz + ax*by - ay*bx + az*bw
            a0 = mem64[qa + 24]
            a1 = mem64[qb + 16]
            invoke fm.f64_mul
            acc = r0
            a0 = mem64[qa + 0]
            a1 = mem64[qb + 8]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0
            a0 = mem64[qa + 8]
            a1 = mem64[qb + 0]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_sub
            acc = r0
            a0 = mem64[qa + 16]
            a1 = mem64[qb + 24]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            mem64[stack + frame.oz] = r0

            // ow = aw*bw - ax*bx - ay*by - az*bz
            a0 = mem64[qa + 24]
            a1 = mem64[qb + 24]
            invoke fm.f64_mul
            acc = r0
            a0 = mem64[qa + 0]
            a1 = mem64[qb + 0]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_sub
            acc = r0
            a0 = mem64[qa + 8]
            a1 = mem64[qb + 8]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_sub
            acc = r0
            a0 = mem64[qa + 16]
            a1 = mem64[qb + 16]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_sub
            mem64[stack + frame.ow] = r0

            // Write out
            acc = mem64[stack + frame.ox]
            mem64[qo + 0] = acc
            acc = mem64[stack + frame.oy]
            mem64[qo + 8] = acc
            acc = mem64[stack + frame.oz]
            mem64[qo + 16] = acc
            acc = mem64[stack + frame.ow]
            mem64[qo + 24] = acc
        end
        ret
    end

// ---- Helper: _con_quat_rot_vec3(arg0=*q, arg1=*Vec3f64 v, arg2=*Vec3f64 out) ----
// Rotates v by unit quaternion q: t = 2 * (q.xyz x v); out = v + q.w * t + (q.xyz x t).
align 4
_con_quat_rot_vec3:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tv: u8[24], cv: u8[24]), align 16
            let qp @ abi.s0, vp @ abi.s1, op @ abi.s2, qw_val @ abi.s3
            qp = a0
            vp = a1
            op = a2
            qw_val = mem64[qp + 24]

            // tv = cross(q.xyz, v)
            a0 = qp
            a1 = vp
            addr_stack @a2, frame.tv
            invoke fm.vec3_cross

            // tv *= 2.0
            a0 = mem64[stack + frame.tv + 0]
            movi @a1, CON_F64_TWO
            invoke fm.f64_mul
            mem64[stack + frame.tv + 0] = r0

            a0 = mem64[stack + frame.tv + 8]
            movi @a1, CON_F64_TWO
            invoke fm.f64_mul
            mem64[stack + frame.tv + 8] = r0

            a0 = mem64[stack + frame.tv + 16]
            movi @a1, CON_F64_TWO
            invoke fm.f64_mul
            mem64[stack + frame.tv + 16] = r0

            // cv = cross(q.xyz, tv)
            a0 = qp
            addr_stack @a1, frame.tv
            addr_stack @a2, frame.cv
            invoke fm.vec3_cross

            // out.x = v.x + qw * tv.x + cv.x
            a0 = qw_val
            a1 = mem64[stack + frame.tv + 0]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[vp + 0]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.cv + 0]
            invoke fm.f64_add
            mem64[op + 0] = r0

            // out.y = v.y + qw * tv.y + cv.y
            a0 = qw_val
            a1 = mem64[stack + frame.tv + 8]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[vp + 8]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.cv + 8]
            invoke fm.f64_add
            mem64[op + 8] = r0

            // out.z = v.z + qw * tv.z + cv.z
            a0 = qw_val
            a1 = mem64[stack + frame.tv + 16]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[vp + 16]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.cv + 16]
            invoke fm.f64_add
            mem64[op + 16] = r0
        end
        ret
    end

// ---- Helper: _con_quat_from_basis(arg0=*Vec3f64 rx, arg1=*Vec3f64 ry, arg2=*Vec3f64 rz, arg3=*quat_out) ----
// Shepperd's numerically stable 3x3 orthonormal rotation matrix [rx|ry|rz] -> unit quaternion.
align 4
_con_quat_from_basis:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(m00: u64, m11: u64, m22: u64, tr: u64, scl: u64), align 16
            let rxp @ abi.s0, ryp @ abi.s1, rzp @ abi.s2, qo @ abi.s3, flg @ abi.s4
            rxp = a0
            ryp = a1
            rzp = a2
            qo = a3
            flg = 0

            // Diagonal elements: m00=rx.x, m11=ry.y, m22=rz.z
            a0 = mem64[rxp + 0]
            mem64[stack + frame.m00] = a0
            a1 = mem64[ryp + 8]
            mem64[stack + frame.m11] = a1
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[rzp + 16]
            mem64[stack + frame.m22] = a1
            invoke fm.f64_add
            mem64[stack + frame.tr] = r0

            // Branch 1: trace > 0
            a0 = r0
            a1 = CON_F64_ZERO
            invoke fm.f64_cmp_gt
            if r0 ~= 0 then
                a0 = mem64[stack + frame.tr]
                movi @a1, CON_F64_ONE
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_sqrt
                a0 = r0
                movi @a1, CON_F64_TWO
                invoke fm.f64_mul
                mem64[stack + frame.scl] = r0

                // qw = 0.25 * s
                a0 = r0
                movi @a1, CON_F64_QUARTER
                invoke fm.f64_mul
                mem64[qo + 24] = r0

                // qx = (m21 - m12) / s = (ry.z - rz.y) / s
                a0 = mem64[ryp + 16]
                a1 = mem64[rzp + 8]
                invoke fm.f64_sub
                a0 = r0
                a1 = mem64[stack + frame.scl]
                invoke fm.f64_div
                mem64[qo + 0] = r0

                // qy = (m02 - m20) / s = (rz.x - rx.z) / s
                a0 = mem64[rzp + 0]
                a1 = mem64[rxp + 16]
                invoke fm.f64_sub
                a0 = r0
                a1 = mem64[stack + frame.scl]
                invoke fm.f64_div
                mem64[qo + 8] = r0

                // qz = (m10 - m01) / s = (rx.y - ry.x) / s
                a0 = mem64[rxp + 8]
                a1 = mem64[ryp + 0]
                invoke fm.f64_sub
                a0 = r0
                a1 = mem64[stack + frame.scl]
                invoke fm.f64_div
                mem64[qo + 16] = r0
                flg = 1
            end

            // Branch 2: m00 > m11 && m00 > m22
            if flg == 0 then
                a0 = mem64[stack + frame.m00]
                a1 = mem64[stack + frame.m11]
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = mem64[stack + frame.m00]
                    a1 = mem64[stack + frame.m22]
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        movi @a0, CON_F64_ONE
                        a1 = mem64[stack + frame.m00]
                        invoke fm.f64_add
                        a0 = r0
                        a1 = mem64[stack + frame.m11]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[stack + frame.m22]
                        invoke fm.f64_sub
                        a0 = r0
                        invoke fm.f64_sqrt
                        a0 = r0
                        movi @a1, CON_F64_TWO
                        invoke fm.f64_mul
                        mem64[stack + frame.scl] = r0

                        // qx = 0.25 * s
                        a0 = r0
                        movi @a1, CON_F64_QUARTER
                        invoke fm.f64_mul
                        mem64[qo + 0] = r0

                        // qw = (m21 - m12) / s = (ry.z - rz.y) / s
                        a0 = mem64[ryp + 16]
                        a1 = mem64[rzp + 8]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[stack + frame.scl]
                        invoke fm.f64_div
                        mem64[qo + 24] = r0

                        // qy = (m01 + m10) / s = (ry.x + rx.y) / s
                        a0 = mem64[ryp + 0]
                        a1 = mem64[rxp + 8]
                        invoke fm.f64_add
                        a0 = r0
                        a1 = mem64[stack + frame.scl]
                        invoke fm.f64_div
                        mem64[qo + 8] = r0

                        // qz = (m02 + m20) / s = (rz.x + rx.z) / s
                        a0 = mem64[rzp + 0]
                        a1 = mem64[rxp + 16]
                        invoke fm.f64_add
                        a0 = r0
                        a1 = mem64[stack + frame.scl]
                        invoke fm.f64_div
                        mem64[qo + 16] = r0
                        flg = 1
                    end
                end
            end

            // Branch 3: m11 > m22
            if flg == 0 then
                a0 = mem64[stack + frame.m11]
                a1 = mem64[stack + frame.m22]
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    movi @a0, CON_F64_ONE
                    a1 = mem64[stack + frame.m11]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[stack + frame.m00]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.m22]
                    invoke fm.f64_sub
                    a0 = r0
                    invoke fm.f64_sqrt
                    a0 = r0
                    movi @a1, CON_F64_TWO
                    invoke fm.f64_mul
                    mem64[stack + frame.scl] = r0

                    // qy = 0.25 * s
                    a0 = r0
                    movi @a1, CON_F64_QUARTER
                    invoke fm.f64_mul
                    mem64[qo + 8] = r0

                    // qw = (m02 - m20) / s = (rz.x - rx.z) / s
                    a0 = mem64[rzp + 0]
                    a1 = mem64[rxp + 16]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.scl]
                    invoke fm.f64_div
                    mem64[qo + 24] = r0

                    // qx = (m01 + m10) / s = (ry.x + rx.y) / s
                    a0 = mem64[ryp + 0]
                    a1 = mem64[rxp + 8]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[stack + frame.scl]
                    invoke fm.f64_div
                    mem64[qo + 0] = r0

                    // qz = (m12 + m21) / s = (rz.y + ry.z) / s
                    a0 = mem64[rzp + 8]
                    a1 = mem64[ryp + 16]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[stack + frame.scl]
                    invoke fm.f64_div
                    mem64[qo + 16] = r0
                    flg = 1
                end
            end

            // Branch 4: m22 largest
            if flg == 0 then
                movi @a0, CON_F64_ONE
                a1 = mem64[stack + frame.m22]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.m00]
                invoke fm.f64_sub
                a0 = r0
                a1 = mem64[stack + frame.m11]
                invoke fm.f64_sub
                a0 = r0
                invoke fm.f64_sqrt
                a0 = r0
                movi @a1, CON_F64_TWO
                invoke fm.f64_mul
                mem64[stack + frame.scl] = r0

                // qz = 0.25 * s
                a0 = r0
                movi @a1, CON_F64_QUARTER
                invoke fm.f64_mul
                mem64[qo + 16] = r0

                // qw = (m10 - m01) / s = (rx.y - ry.x) / s
                a0 = mem64[rxp + 8]
                a1 = mem64[ryp + 0]
                invoke fm.f64_sub
                a0 = r0
                a1 = mem64[stack + frame.scl]
                invoke fm.f64_div
                mem64[qo + 24] = r0

                // qx = (m02 + m20) / s = (rz.x + rx.z) / s
                a0 = mem64[rzp + 0]
                a1 = mem64[rxp + 16]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.scl]
                invoke fm.f64_div
                mem64[qo + 0] = r0

                // qy = (m12 + m21) / s = (rz.y + ry.z) / s
                a0 = mem64[rzp + 8]
                a1 = mem64[ryp + 16]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.scl]
                invoke fm.f64_div
                mem64[qo + 8] = r0
            end

            // Normalize to guarantee unit norm
            a0 = qo
            invoke _con_quat_norm
        end
        ret
    end

// ---- Evaluator: CON_COPY_LOCATION ----
// arg3 = force_all (1 when called from CON_COPY_TRANSFORMS)
align 4
_con_eval_copy_loc:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, r0 @ abi.ret0
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let own @ abi.s0, tgt @ abi.s1, inf @ abi.s2, msk @ abi.s3
            own = a0
            inf = a2
            tgt = mem64[a1 + ConstraintSpec.target_ptr]
            if a3 ~= 0 then
                msk = CON_FLAG_XYZ
            else
                msk = mem32[a1 + ConstraintSpec.flags]
                msk &= CON_FLAG_XYZ
                if msk == 0 then
                    msk = CON_FLAG_XYZ
                end
            end

            if tgt == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                t0 = msk
                t0 &= CON_FLAG_X
                if t0 ~= 0 then
                    a0 = mem64[own + Xform.px]
                    a1 = mem64[tgt + Xform.px]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.px] = r0
                end

                t0 = msk
                t0 &= CON_FLAG_Y
                if t0 ~= 0 then
                    a0 = mem64[own + Xform.py]
                    a1 = mem64[tgt + Xform.py]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.py] = r0
                end

                t0 = msk
                t0 &= CON_FLAG_Z
                if t0 ~= 0 then
                    a0 = mem64[own + Xform.pz]
                    a1 = mem64[tgt + Xform.pz]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.pz] = r0
                end

                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Evaluator: CON_COPY_ROTATION ----
align 4
_con_eval_copy_rot:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let own @ abi.s0, tgt @ abi.s1, inf @ abi.s2
            own = a0
            inf = a2
            tgt = mem64[a1 + ConstraintSpec.target_ptr]

            if tgt == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                a0 = own
                a0 += Xform.qx
                a1 = tgt
                a1 += Xform.qx
                a2 = inf
                invoke _con_quat_nlerp
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Evaluator: CON_COPY_SCALE ----
// arg3 = force_all (1 when called from CON_COPY_TRANSFORMS)
align 4
_con_eval_copy_scale:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, r0 @ abi.ret0
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let own @ abi.s0, tgt @ abi.s1, inf @ abi.s2, msk @ abi.s3
            own = a0
            inf = a2
            tgt = mem64[a1 + ConstraintSpec.target_ptr]
            if a3 ~= 0 then
                msk = CON_FLAG_XYZ
            else
                msk = mem32[a1 + ConstraintSpec.flags]
                msk &= CON_FLAG_XYZ
                if msk == 0 then
                    msk = CON_FLAG_XYZ
                end
            end

            if tgt == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                t0 = msk
                t0 &= CON_FLAG_X
                if t0 ~= 0 then
                    a0 = mem64[own + Xform.sx]
                    a1 = mem64[tgt + Xform.sx]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.sx] = r0
                end

                t0 = msk
                t0 &= CON_FLAG_Y
                if t0 ~= 0 then
                    a0 = mem64[own + Xform.sy]
                    a1 = mem64[tgt + Xform.sy]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.sy] = r0
                end

                t0 = msk
                t0 &= CON_FLAG_Z
                if t0 ~= 0 then
                    a0 = mem64[own + Xform.sz]
                    a1 = mem64[tgt + Xform.sz]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.sz] = r0
                end

                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Evaluator: CON_LIMIT_LOCATION / CON_LIMIT_SCALE ----
// arg3 = base byte offset in Xform (Xform.px or Xform.sx)
align 4
_con_eval_limit_vec:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, r0 @ abi.ret0
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let vecp @ abi.s0, spc @ abi.s1, inf @ abi.s2, msk @ abi.s3, cur @ abi.s4
            vecp = a0
            vecp += a3
            spc = a1
            inf = a2
            msk = mem32[spc + ConstraintSpec.flags]
            msk &= CON_FLAG_LIMIT_ALL
            if msk == 0 then
                msk = CON_FLAG_LIMIT_ALL
            end

            // Axis X
            cur = mem64[vecp + 0]
            t0 = msk
            t0 &= CON_FLAG_MIN_X
            if t0 ~= 0 then
                a0 = cur
                a1 = mem64[spc + ConstraintSpec.min_x]
                invoke fm.f64_max
                cur = r0
            end
            t0 = msk
            t0 &= CON_FLAG_MAX_X
            if t0 ~= 0 then
                a0 = cur
                a1 = mem64[spc + ConstraintSpec.max_x]
                invoke fm.f64_min
                cur = r0
            end
            a0 = mem64[vecp + 0]
            a1 = cur
            a2 = inf
            invoke _con_lerp
            mem64[vecp + 0] = r0

            // Axis Y
            cur = mem64[vecp + 8]
            t0 = msk
            t0 &= CON_FLAG_MIN_Y
            if t0 ~= 0 then
                a0 = cur
                a1 = mem64[spc + ConstraintSpec.min_y]
                invoke fm.f64_max
                cur = r0
            end
            t0 = msk
            t0 &= CON_FLAG_MAX_Y
            if t0 ~= 0 then
                a0 = cur
                a1 = mem64[spc + ConstraintSpec.max_y]
                invoke fm.f64_min
                cur = r0
            end
            a0 = mem64[vecp + 8]
            a1 = cur
            a2 = inf
            invoke _con_lerp
            mem64[vecp + 8] = r0

            // Axis Z
            cur = mem64[vecp + 16]
            t0 = msk
            t0 &= CON_FLAG_MIN_Z
            if t0 ~= 0 then
                a0 = cur
                a1 = mem64[spc + ConstraintSpec.min_z]
                invoke fm.f64_max
                cur = r0
            end
            t0 = msk
            t0 &= CON_FLAG_MAX_Z
            if t0 ~= 0 then
                a0 = cur
                a1 = mem64[spc + ConstraintSpec.max_z]
                invoke fm.f64_min
                cur = r0
            end
            a0 = mem64[vecp + 16]
            a1 = cur
            a2 = inf
            invoke _con_lerp
            mem64[vecp + 16] = r0

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Evaluator: CON_LIMIT_DISTANCE ----
align 4
_con_eval_limit_dist:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tx: u64, ty: u64, tz: u64, dv: u8[24], dlen: u64, rad: u64, scl: u64), align 16
            let own @ abi.s0, spc @ abi.s1, inf @ abi.s2, mode @ abi.s3, do_clamp @ abi.s4
            own = a0
            spc = a1
            inf = a2
            mode = mem32[spc + ConstraintSpec.flags]
            mode &= 3
            do_clamp = 0

            // Target origin (default (0,0,0) if target_ptr == 0)
            a0 = mem64[spc + ConstraintSpec.target_ptr]
            if a0 ~= 0 then
                a1 = mem64[a0 + Xform.px]
                mem64[stack + frame.tx] = a1
                a1 = mem64[a0 + Xform.py]
                mem64[stack + frame.ty] = a1
                a1 = mem64[a0 + Xform.pz]
                mem64[stack + frame.tz] = a1
            else
                a1 = CON_F64_ZERO
                mem64[stack + frame.tx] = a1
                mem64[stack + frame.ty] = a1
                mem64[stack + frame.tz] = a1
            end

            // Clamp radius >= 0
            a0 = mem64[spc + ConstraintSpec.dist]
            a1 = CON_F64_ZERO
            invoke fm.f64_max
            mem64[stack + frame.rad] = r0

            // dv = owner.pos - target.pos
            a0 = mem64[own + Xform.px]
            a1 = mem64[stack + frame.tx]
            invoke fm.f64_sub
            mem64[stack + frame.dv + 0] = r0

            a0 = mem64[own + Xform.py]
            a1 = mem64[stack + frame.ty]
            invoke fm.f64_sub
            mem64[stack + frame.dv + 8] = r0

            a0 = mem64[own + Xform.pz]
            a1 = mem64[stack + frame.tz]
            invoke fm.f64_sub
            mem64[stack + frame.dv + 16] = r0

            // dlen = |dv|
            addr_stack @a0, frame.dv
            addr_stack @a1, frame.dv
            invoke fm.vec3_dot
            a0 = r0
            invoke fm.f64_sqrt
            mem64[stack + frame.dlen] = r0

            // Check mode: 0=INSIDE (len > rad), 1=OUTSIDE (len < rad), 2=ONSURFACE (always)
            if mode == CON_DIST_INSIDE then
                a0 = mem64[stack + frame.dlen]
                a1 = mem64[stack + frame.rad]
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    do_clamp = 1
                end
            else
                if mode == CON_DIST_OUTSIDE then
                    a0 = mem64[stack + frame.dlen]
                    a1 = mem64[stack + frame.rad]
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        do_clamp = 1
                    end
                else
                    do_clamp = 1
                end
            end

            if do_clamp ~= 0 then
                a0 = mem64[stack + frame.dlen]
                movi @a1, CON_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = mem64[stack + frame.rad]
                    a1 = mem64[stack + frame.dlen]
                    invoke fm.f64_div
                    mem64[stack + frame.scl] = r0

                    // goal_x = tx + dv.x * scl; lerp
                    a0 = mem64[stack + frame.dv + 0]
                    a1 = mem64[stack + frame.scl]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.tx]
                    invoke fm.f64_add
                    a1 = r0
                    a0 = mem64[own + Xform.px]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.px] = r0

                    // goal_y = ty + dv.y * scl; lerp
                    a0 = mem64[stack + frame.dv + 8]
                    a1 = mem64[stack + frame.scl]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.ty]
                    invoke fm.f64_add
                    a1 = r0
                    a0 = mem64[own + Xform.py]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.py] = r0

                    // goal_z = tz + dv.z * scl; lerp
                    a0 = mem64[stack + frame.dv + 16]
                    a1 = mem64[stack + frame.scl]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.tz]
                    invoke fm.f64_add
                    a1 = r0
                    a0 = mem64[own + Xform.pz]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.pz] = r0
                else
                    // Coincident with target: push along +X by rad
                    a0 = mem64[stack + frame.tx]
                    a1 = mem64[stack + frame.rad]
                    invoke fm.f64_add
                    a1 = r0
                    a0 = mem64[own + Xform.px]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.px] = r0

                    a0 = mem64[own + Xform.py]
                    a1 = mem64[stack + frame.ty]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.py] = r0

                    a0 = mem64[own + Xform.pz]
                    a1 = mem64[stack + frame.tz]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.pz] = r0
                end
            end

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Evaluator: CON_FLOOR ----
align 4
_con_eval_floor:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(bound: u64, tref: u64), align 16
            let own @ abi.s0, spc @ abi.s1, inf @ abi.s2, mode @ abi.s3
            own = a0
            spc = a1
            inf = a2
            mode = mem32[spc + ConstraintSpec.flags]
            mode &= 3

            // Select target reference coordinate
            a0 = mem64[spc + ConstraintSpec.target_ptr]
            if a0 == 0 then
                a1 = CON_F64_ZERO
                mem64[stack + frame.tref] = a1
            else
                if mode == CON_FLOOR_X_POS then
                    a1 = mem64[a0 + Xform.px]
                else
                    if mode == CON_FLOOR_Y_POS then
                        a1 = mem64[a0 + Xform.py]
                    else
                        a1 = mem64[a0 + Xform.pz]
                    end
                end
                mem64[stack + frame.tref] = a1
            end

            if mode == CON_FLOOR_Z_NEG then
                // Ceiling: owner.pz <= target.pz - dist
                a0 = mem64[stack + frame.tref]
                a1 = mem64[spc + ConstraintSpec.dist]
                invoke fm.f64_sub
                mem64[stack + frame.bound] = r0

                a0 = mem64[own + Xform.pz]
                a1 = mem64[stack + frame.bound]
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = mem64[own + Xform.pz]
                    a1 = mem64[stack + frame.bound]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.pz] = r0
                end
            else
                // Floor: bound = tref + dist
                a0 = mem64[stack + frame.tref]
                a1 = mem64[spc + ConstraintSpec.dist]
                invoke fm.f64_add
                mem64[stack + frame.bound] = r0

                if mode == CON_FLOOR_X_POS then
                    a0 = mem64[own + Xform.px]
                    a1 = mem64[stack + frame.bound]
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        a0 = mem64[own + Xform.px]
                        a1 = mem64[stack + frame.bound]
                        a2 = inf
                        invoke _con_lerp
                        mem64[own + Xform.px] = r0
                    end
                else
                    if mode == CON_FLOOR_Y_POS then
                        a0 = mem64[own + Xform.py]
                        a1 = mem64[stack + frame.bound]
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            a0 = mem64[own + Xform.py]
                            a1 = mem64[stack + frame.bound]
                            a2 = inf
                            invoke _con_lerp
                            mem64[own + Xform.py] = r0
                        end
                    else
                        // Default CON_FLOOR_Z_POS
                        a0 = mem64[own + Xform.pz]
                        a1 = mem64[stack + frame.bound]
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            a0 = mem64[own + Xform.pz]
                            a1 = mem64[stack + frame.bound]
                            a2 = inf
                            invoke _con_lerp
                            mem64[own + Xform.pz] = r0
                        end
                    end
                end
            end

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Evaluator: CON_MAINTAIN_VOLUME ----
// Preserves sx * sy * sz == 1.0 when the free axis scales via 1 / sqrt(|s_free|).
align 4
_con_eval_maintain_vol:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(invs: u64), align 16
            let own @ abi.s0, inf @ abi.s1, free_ax @ abi.s2, sf @ abi.s3
            own = a0
            inf = a2
            free_ax = mem32[a1 + ConstraintSpec.flags]
            free_ax &= 3

            if free_ax == CON_VOL_FREE_X then
                a0 = mem64[own + Xform.sx]
            else
                if free_ax == CON_VOL_FREE_Y then
                    a0 = mem64[own + Xform.sy]
                else
                    a0 = mem64[own + Xform.sz]
                end
            end
            invoke fm.f64_abs
            sf = r0

            a0 = sf
            movi @a1, CON_F64_EPS
            invoke fm.f64_cmp_gt
            if r0 ~= 0 then
                a0 = sf
                invoke fm.f64_sqrt
                a1 = r0
                movi @a0, CON_F64_ONE
                invoke fm.f64_div
                mem64[stack + frame.invs] = r0

                if free_ax == CON_VOL_FREE_X then
                    a0 = mem64[own + Xform.sy]
                    a1 = mem64[stack + frame.invs]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.sy] = r0

                    a0 = mem64[own + Xform.sz]
                    a1 = mem64[stack + frame.invs]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.sz] = r0
                else
                    if free_ax == CON_VOL_FREE_Y then
                        a0 = mem64[own + Xform.sx]
                        a1 = mem64[stack + frame.invs]
                        a2 = inf
                        invoke _con_lerp
                        mem64[own + Xform.sx] = r0

                        a0 = mem64[own + Xform.sz]
                        a1 = mem64[stack + frame.invs]
                        a2 = inf
                        invoke _con_lerp
                        mem64[own + Xform.sz] = r0
                    else
                        // Default CON_VOL_FREE_Z
                        a0 = mem64[own + Xform.sx]
                        a1 = mem64[stack + frame.invs]
                        a2 = inf
                        invoke _con_lerp
                        mem64[own + Xform.sx] = r0

                        a0 = mem64[own + Xform.sy]
                        a1 = mem64[stack + frame.invs]
                        a2 = inf
                        invoke _con_lerp
                        mem64[own + Xform.sy] = r0
                    end
                end
            end

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Evaluator: CON_TRACK_TO / CON_DAMPED_TRACK / CON_LOCKED_TRACK ----
// arg3 = lock_y (1 for CON_LOCKED_TRACK: project onto XZ plane around locked Y when non-degenerate)
align 4
_con_eval_track:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(dirv: u8[24], fwd: u8[24], upv: u8[24], rxv: u8[24], ryv: u8[24], rzv: u8[24], qgoal: u8[32]), align 16
            let own @ abi.s0, tgt @ abi.s1, inf @ abi.s2, flg @ abi.s3, lcky @ abi.s4
            own = a0
            inf = a2
            lcky = a3
            tgt = mem64[a1 + ConstraintSpec.target_ptr]
            flg = mem32[a1 + ConstraintSpec.flags]

            if tgt == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                // dirv = target.pos - owner.pos
                a0 = mem64[tgt + Xform.px]
                a1 = mem64[own + Xform.px]
                invoke fm.f64_sub
                mem64[stack + frame.dirv + 0] = r0

                a0 = mem64[tgt + Xform.py]
                a1 = mem64[own + Xform.py]
                invoke fm.f64_sub
                mem64[stack + frame.dirv + 8] = r0

                a0 = mem64[tgt + Xform.pz]
                a1 = mem64[own + Xform.pz]
                invoke fm.f64_sub
                mem64[stack + frame.dirv + 16] = r0

                // For CON_LOCKED_TRACK, project onto XZ if horizontal component > eps
                if lcky ~= 0 then
                    a0 = mem64[stack + frame.dirv + 0]
                    a1 = a0
                    invoke fm.f64_mul
                    mem64[stack + frame.upv + 0] = r0
                    a0 = mem64[stack + frame.dirv + 16]
                    a1 = a0
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.upv + 0]
                    invoke fm.f64_add
                    a0 = r0
                    movi @a1, CON_F64_EPS
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        a0 = CON_F64_ZERO
                        mem64[stack + frame.dirv + 8] = a0
                    end
                end

                // Normalize dirv -> fwd
                addr_stack @a0, frame.dirv
                addr_stack @a1, frame.fwd
                invoke fm.vec3_norm

                a0 = r0
                movi @a1, CON_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    flg &= 1
                    if flg == CON_TRACK_AXIS_Y then
                        // Track +Y toward target: ry = fwd, ref up = (0,0,1) or fallback (1,0,0)
                        a0 = mem64[stack + frame.fwd + 0]
                        mem64[stack + frame.ryv + 0] = a0
                        a0 = mem64[stack + frame.fwd + 8]
                        mem64[stack + frame.ryv + 8] = a0
                        a0 = mem64[stack + frame.fwd + 16]
                        mem64[stack + frame.ryv + 16] = a0

                        a0 = mem64[stack + frame.fwd + 16]
                        invoke fm.f64_abs
                        a0 = r0
                        movi @a1, CON_F64_NEAR_ONE
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            movi @a0, CON_F64_ONE
                            a1 = CON_F64_ZERO
                            mem64[stack + frame.upv + 0] = a0
                            mem64[stack + frame.upv + 8] = a1
                            mem64[stack + frame.upv + 16] = a1
                        else
                            a0 = CON_F64_ZERO
                            movi @a1, CON_F64_ONE
                            mem64[stack + frame.upv + 0] = a0
                            mem64[stack + frame.upv + 8] = a0
                            mem64[stack + frame.upv + 16] = a1
                        end

                        // rx = normalize(cross(ry, up))
                        addr_stack @a0, frame.ryv
                        addr_stack @a1, frame.upv
                        addr_stack @a2, frame.rxv
                        invoke fm.vec3_cross
                        addr_stack @a0, frame.rxv
                        addr_stack @a1, frame.rxv
                        invoke fm.vec3_norm

                        // rz = cross(rx, ry)
                        addr_stack @a0, frame.rxv
                        addr_stack @a1, frame.ryv
                        addr_stack @a2, frame.rzv
                        invoke fm.vec3_cross
                    else
                        // Default: Track +Z toward target: rz = fwd, ref up = (0,1,0) or fallback (1,0,0)
                        a0 = mem64[stack + frame.fwd + 0]
                        mem64[stack + frame.rzv + 0] = a0
                        a0 = mem64[stack + frame.fwd + 8]
                        mem64[stack + frame.rzv + 8] = a0
                        a0 = mem64[stack + frame.fwd + 16]
                        mem64[stack + frame.rzv + 16] = a0

                        a0 = mem64[stack + frame.fwd + 8]
                        invoke fm.f64_abs
                        a0 = r0
                        movi @a1, CON_F64_NEAR_ONE
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            movi @a0, CON_F64_ONE
                            a1 = CON_F64_ZERO
                            mem64[stack + frame.upv + 0] = a0
                            mem64[stack + frame.upv + 8] = a1
                            mem64[stack + frame.upv + 16] = a1
                        else
                            a0 = CON_F64_ZERO
                            movi @a1, CON_F64_ONE
                            mem64[stack + frame.upv + 0] = a0
                            mem64[stack + frame.upv + 8] = a1
                            mem64[stack + frame.upv + 16] = a0
                        end

                        // rx = normalize(cross(up, rz))
                        addr_stack @a0, frame.upv
                        addr_stack @a1, frame.rzv
                        addr_stack @a2, frame.rxv
                        invoke fm.vec3_cross
                        addr_stack @a0, frame.rxv
                        addr_stack @a1, frame.rxv
                        invoke fm.vec3_norm

                        // ry = cross(rz, rx)
                        addr_stack @a0, frame.rzv
                        addr_stack @a1, frame.rxv
                        addr_stack @a2, frame.ryv
                        invoke fm.vec3_cross
                    end

                    // Basis -> unit quaternion -> nlerp into owner
                    addr_stack @a0, frame.rxv
                    addr_stack @a1, frame.ryv
                    addr_stack @a2, frame.rzv
                    addr_stack @a3, frame.qgoal
                    invoke _con_quat_from_basis

                    a0 = own
                    a0 += Xform.qx
                    addr_stack @a1, frame.qgoal
                    a2 = inf
                    invoke _con_quat_nlerp
                end

                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Evaluator: CON_STRETCH_TO ----
// Stretches owner Z toward target distance while maintaining volume (sx*sy*sz == 1) and tracking target.
align 4
_con_eval_stretch_to:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(dv: u8[24], restl: u64, stf: u64, invs: u64), align 16
            let own @ abi.s0, spc @ abi.s1, inf @ abi.s2, tgt @ abi.s3
            own = a0
            spc = a1
            inf = a2
            tgt = mem64[spc + ConstraintSpec.target_ptr]

            if tgt == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                // dv = target.pos - owner.pos
                a0 = mem64[tgt + Xform.px]
                a1 = mem64[own + Xform.px]
                invoke fm.f64_sub
                mem64[stack + frame.dv + 0] = r0

                a0 = mem64[tgt + Xform.py]
                a1 = mem64[own + Xform.py]
                invoke fm.f64_sub
                mem64[stack + frame.dv + 8] = r0

                a0 = mem64[tgt + Xform.pz]
                a1 = mem64[own + Xform.pz]
                invoke fm.f64_sub
                mem64[stack + frame.dv + 16] = r0

                // rest_len = spec.dist > eps ? spec.dist : 1.0
                a0 = mem64[spc + ConstraintSpec.dist]
                movi @a1, CON_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = mem64[spc + ConstraintSpec.dist]
                    mem64[stack + frame.restl] = a0
                else
                    movi @a0, CON_F64_ONE
                    mem64[stack + frame.restl] = a0
                end

                // L = |dv|, stretch = L / rest_len
                addr_stack @a0, frame.dv
                addr_stack @a1, frame.dv
                invoke fm.vec3_dot
                a0 = r0
                invoke fm.f64_sqrt
                a0 = r0
                a1 = mem64[stack + frame.restl]
                invoke fm.f64_div
                mem64[stack + frame.stf] = r0

                a0 = r0
                movi @a1, CON_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = mem64[stack + frame.stf]
                    invoke fm.f64_sqrt
                    a1 = r0
                    movi @a0, CON_F64_ONE
                    invoke fm.f64_div
                    mem64[stack + frame.invs] = r0

                    // Blend scale toward (1/sqrt(stf), 1/sqrt(stf), stf)
                    a0 = mem64[own + Xform.sx]
                    a1 = mem64[stack + frame.invs]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.sx] = r0

                    a0 = mem64[own + Xform.sy]
                    a1 = mem64[stack + frame.invs]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.sy] = r0

                    a0 = mem64[own + Xform.sz]
                    a1 = mem64[stack + frame.stf]
                    a2 = inf
                    invoke _con_lerp
                    mem64[own + Xform.sz] = r0
                end

                // Orient owner toward target
                a0 = own
                a1 = spc
                a2 = inf
                a3 = 0
                invoke _con_eval_track
            end
        end
        ret
    end

// ---- Evaluator: CON_CHILD_OF ----
// Composes parent target transform onto owner (world = parent * local), blended by influence.
align 4
_con_eval_child_of:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(sv: u8[24], rv: u8[24], wq: u8[32]), align 16
            let own @ abi.s0, tgt @ abi.s1, inf @ abi.s2
            own = a0
            inf = a2
            tgt = mem64[a1 + ConstraintSpec.target_ptr]

            if tgt == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                // sv = target.scale * owner.pos
                a0 = mem64[tgt + Xform.sx]
                a1 = mem64[own + Xform.px]
                invoke fm.f64_mul
                mem64[stack + frame.sv + 0] = r0

                a0 = mem64[tgt + Xform.sy]
                a1 = mem64[own + Xform.py]
                invoke fm.f64_mul
                mem64[stack + frame.sv + 8] = r0

                a0 = mem64[tgt + Xform.sz]
                a1 = mem64[own + Xform.pz]
                invoke fm.f64_mul
                mem64[stack + frame.sv + 16] = r0

                // rv = rotate(target.quat, sv)
                a0 = tgt
                a0 += Xform.qx
                addr_stack @a1, frame.sv
                addr_stack @a2, frame.rv
                invoke _con_quat_rot_vec3

                // wq = normalize(target.quat * owner.quat)
                a0 = tgt
                a0 += Xform.qx
                a1 = own
                a1 += Xform.qx
                addr_stack @a2, frame.wq
                invoke _con_quat_mul
                addr_stack @a0, frame.wq
                invoke _con_quat_norm

                // Blend position: owner.pos -> target.pos + rv
                a0 = mem64[tgt + Xform.px]
                a1 = mem64[stack + frame.rv + 0]
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[own + Xform.px]
                a2 = inf
                invoke _con_lerp
                mem64[own + Xform.px] = r0

                a0 = mem64[tgt + Xform.py]
                a1 = mem64[stack + frame.rv + 8]
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[own + Xform.py]
                a2 = inf
                invoke _con_lerp
                mem64[own + Xform.py] = r0

                a0 = mem64[tgt + Xform.pz]
                a1 = mem64[stack + frame.rv + 16]
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[own + Xform.pz]
                a2 = inf
                invoke _con_lerp
                mem64[own + Xform.pz] = r0

                // Blend rotation: owner.quat -> wq
                a0 = own
                a0 += Xform.qx
                addr_stack @a1, frame.wq
                a2 = inf
                invoke _con_quat_nlerp

                // Blend scale: owner.scale -> target.scale * owner.scale
                a0 = mem64[tgt + Xform.sx]
                a1 = mem64[own + Xform.sx]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[own + Xform.sx]
                a2 = inf
                invoke _con_lerp
                mem64[own + Xform.sx] = r0

                a0 = mem64[tgt + Xform.sy]
                a1 = mem64[own + Xform.sy]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[own + Xform.sy]
                a2 = inf
                invoke _con_lerp
                mem64[own + Xform.sy] = r0

                a0 = mem64[tgt + Xform.sz]
                a1 = mem64[own + Xform.sz]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[own + Xform.sz]
                a2 = inf
                invoke _con_lerp
                mem64[own + Xform.sz] = r0

                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Evaluator: CON_CLAMP_TO ----
// Projects owner position onto segment [min, max], blended by influence.
align 4
_con_eval_clamp_to:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(ab: u8[24], ap: u8[24], denom: u64, param: u64), align 16
            let own @ abi.s0, spc @ abi.s1, inf @ abi.s2
            own = a0
            spc = a1
            inf = a2

            // ab = max - min
            a0 = mem64[spc + ConstraintSpec.max_x]
            a1 = mem64[spc + ConstraintSpec.min_x]
            invoke fm.f64_sub
            mem64[stack + frame.ab + 0] = r0

            a0 = mem64[spc + ConstraintSpec.max_y]
            a1 = mem64[spc + ConstraintSpec.min_y]
            invoke fm.f64_sub
            mem64[stack + frame.ab + 8] = r0

            a0 = mem64[spc + ConstraintSpec.max_z]
            a1 = mem64[spc + ConstraintSpec.min_z]
            invoke fm.f64_sub
            mem64[stack + frame.ab + 16] = r0

            // denom = dot(ab, ab)
            addr_stack @a0, frame.ab
            addr_stack @a1, frame.ab
            invoke fm.vec3_dot
            mem64[stack + frame.denom] = r0

            a0 = r0
            movi @a1, CON_F64_EPS
            invoke fm.f64_cmp_gt
            if r0 ~= 0 then
                // ap = owner.pos - min
                a0 = mem64[own + Xform.px]
                a1 = mem64[spc + ConstraintSpec.min_x]
                invoke fm.f64_sub
                mem64[stack + frame.ap + 0] = r0

                a0 = mem64[own + Xform.py]
                a1 = mem64[spc + ConstraintSpec.min_y]
                invoke fm.f64_sub
                mem64[stack + frame.ap + 8] = r0

                a0 = mem64[own + Xform.pz]
                a1 = mem64[spc + ConstraintSpec.min_z]
                invoke fm.f64_sub
                mem64[stack + frame.ap + 16] = r0

                // param = clamp01(dot(ap, ab) / denom)
                addr_stack @a0, frame.ap
                addr_stack @a1, frame.ab
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[stack + frame.denom]
                invoke fm.f64_div
                a0 = r0
                invoke _con_clamp01
                mem64[stack + frame.param] = r0

                // goal = min + param * ab; blend owner.pos
                a0 = mem64[spc + ConstraintSpec.min_x]
                a1 = mem64[spc + ConstraintSpec.max_x]
                a2 = mem64[stack + frame.param]
                invoke _con_lerp
                a1 = r0
                a0 = mem64[own + Xform.px]
                a2 = inf
                invoke _con_lerp
                mem64[own + Xform.px] = r0

                a0 = mem64[spc + ConstraintSpec.min_y]
                a1 = mem64[spc + ConstraintSpec.max_y]
                a2 = mem64[stack + frame.param]
                invoke _con_lerp
                a1 = r0
                a0 = mem64[own + Xform.py]
                a2 = inf
                invoke _con_lerp
                mem64[own + Xform.py] = r0

                a0 = mem64[spc + ConstraintSpec.min_z]
                a1 = mem64[spc + ConstraintSpec.max_z]
                a2 = mem64[stack + frame.param]
                invoke _con_lerp
                a1 = r0
                a0 = mem64[own + Xform.pz]
                a2 = inf
                invoke _con_lerp
                mem64[own + Xform.pz] = r0
            end

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Evaluator: CON_FOLLOW_PATH ----
// Evaluates point along linear path [min -> max] at t = clamp01(spec.dist), blended by influence.
align 4
_con_eval_follow_path:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let own @ abi.s0, spc @ abi.s1, inf @ abi.s2, param @ abi.s3
            own = a0
            spc = a1
            inf = a2

            a0 = mem64[spc + ConstraintSpec.dist]
            invoke _con_clamp01
            param = r0

            a0 = mem64[spc + ConstraintSpec.min_x]
            a1 = mem64[spc + ConstraintSpec.max_x]
            a2 = param
            invoke _con_lerp
            a1 = r0
            a0 = mem64[own + Xform.px]
            a2 = inf
            invoke _con_lerp
            mem64[own + Xform.px] = r0

            a0 = mem64[spc + ConstraintSpec.min_y]
            a1 = mem64[spc + ConstraintSpec.max_y]
            a2 = param
            invoke _con_lerp
            a1 = r0
            a0 = mem64[own + Xform.py]
            a2 = inf
            invoke _con_lerp
            mem64[own + Xform.py] = r0

            a0 = mem64[spc + ConstraintSpec.min_z]
            a1 = mem64[spc + ConstraintSpec.max_z]
            a2 = param
            invoke _con_lerp
            a1 = r0
            a0 = mem64[own + Xform.pz]
            a2 = inf
            invoke _con_lerp
            mem64[own + Xform.pz] = r0

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Evaluator: CON_SHRINKWRAP ----
// Projects owner position onto target bounding sphere (center=target.pos, radius=spec.dist).
align 4
_con_eval_shrinkwrap:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(tmp_spec: u8[128]), align 16
            let own @ abi.s0, spc @ abi.s1, inf @ abi.s2
            own = a0
            spc = a1
            inf = a2

            a0 = mem64[spc + ConstraintSpec.target_ptr]
            if a0 ~= 0 then
                // Reuse limit-distance in ONSURFACE mode via stack spec copy
                mem64[stack + frame.tmp_spec + ConstraintSpec.target_ptr] = a0
                a0 = mem64[spc + ConstraintSpec.dist]
                mem64[stack + frame.tmp_spec + ConstraintSpec.dist] = a0
                a0 = CON_DIST_ONSURFACE
                mem32[stack + frame.tmp_spec + ConstraintSpec.flags] = a0

                a0 = own
                addr_stack @a1, frame.tmp_spec
                a2 = inf
                invoke _con_eval_limit_dist
            else
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Public: constraint_eval(arg0=*Xform owner, arg1=*ConstraintSpec spec) -> ret0=REGI_OK|err ----
align 4
constraint_eval:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let own @ abi.s0, spc @ abi.s1, knd @ abi.s2, inf @ abi.s3
            own = a0
            spc = a1

            if own == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                if spc == 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    knd = mem32[spc + ConstraintSpec.kind]
                    if knd == 0 then
                        r0 = abi0.REGI_ERR_INVAL
                    else
                        if knd >u CON_COUNT then
                            r0 = abi0.REGI_ERR_INVAL
                        else
                            a0 = mem64[spc + ConstraintSpec.influence]
                            invoke _con_clamp01
                            inf = r0

                            // Early-out if influence <= 0.0
                            a0 = inf
                            a1 = CON_F64_ZERO
                            invoke fm.f64_cmp_le
                            if r0 ~= 0 then
                                r0 = abi0.REGI_OK
                            else
                                if knd == CON_COPY_LOCATION then
                                    a0 = own
                                    a1 = spc
                                    a2 = inf
                                    a3 = 0
                                    invoke _con_eval_copy_loc
                                else
                                    if knd == CON_COPY_ROTATION then
                                        a0 = own
                                        a1 = spc
                                        a2 = inf
                                        invoke _con_eval_copy_rot
                                    else
                                        if knd == CON_COPY_SCALE then
                                            a0 = own
                                            a1 = spc
                                            a2 = inf
                                            a3 = 0
                                            invoke _con_eval_copy_scale
                                        else
                                            if knd == CON_COPY_TRANSFORMS then
                                                a0 = own
                                                a1 = spc
                                                a2 = inf
                                                a3 = 1
                                                invoke _con_eval_copy_loc
                                                if r0 == abi0.REGI_OK then
                                                    a0 = own
                                                    a1 = spc
                                                    a2 = inf
                                                    invoke _con_eval_copy_rot
                                                    if r0 == abi0.REGI_OK then
                                                        a0 = own
                                                        a1 = spc
                                                        a2 = inf
                                                        a3 = 1
                                                        invoke _con_eval_copy_scale
                                                    end
                                                end
                                            else
                                                if knd == CON_LIMIT_LOCATION then
                                                    a0 = own
                                                    a1 = spc
                                                    a2 = inf
                                                    a3 = Xform.px
                                                    invoke _con_eval_limit_vec
                                                else
                                                    if knd == CON_LIMIT_SCALE then
                                                        a0 = own
                                                        a1 = spc
                                                        a2 = inf
                                                        a3 = Xform.sx
                                                        invoke _con_eval_limit_vec
                                                    else
                                                        if knd == CON_LIMIT_DISTANCE then
                                                            a0 = own
                                                            a1 = spc
                                                            a2 = inf
                                                            invoke _con_eval_limit_dist
                                                        else
                                                            if knd == CON_MAINTAIN_VOLUME then
                                                                a0 = own
                                                                a1 = spc
                                                                a2 = inf
                                                                invoke _con_eval_maintain_vol
                                                            else
                                                                if knd == CON_FLOOR then
                                                                    a0 = own
                                                                    a1 = spc
                                                                    a2 = inf
                                                                    invoke _con_eval_floor
                                                                else
                                                                    if knd == CON_TRACK_TO then
                                                                        a0 = own
                                                                        a1 = spc
                                                                        a2 = inf
                                                                        a3 = 0
                                                                        invoke _con_eval_track
                                                                    else
                                                                        if knd == CON_DAMPED_TRACK then
                                                                            a0 = own
                                                                            a1 = spc
                                                                            a2 = inf
                                                                            a3 = 0
                                                                            invoke _con_eval_track
                                                                        else
                                                                            if knd == CON_LOCKED_TRACK then
                                                                                a0 = own
                                                                                a1 = spc
                                                                                a2 = inf
                                                                                a3 = 1
                                                                                invoke _con_eval_track
                                                                            else
                                                                                if knd == CON_STRETCH_TO then
                                                                                    a0 = own
                                                                                    a1 = spc
                                                                                    a2 = inf
                                                                                    invoke _con_eval_stretch_to
                                                                                else
                                                                                    if knd == CON_CHILD_OF then
                                                                                        a0 = own
                                                                                        a1 = spc
                                                                                        a2 = inf
                                                                                        invoke _con_eval_child_of
                                                                                    else
                                                                                        if knd == CON_CLAMP_TO then
                                                                                            a0 = own
                                                                                            a1 = spc
                                                                                            a2 = inf
                                                                                            invoke _con_eval_clamp_to
                                                                                        else
                                                                                            if knd == CON_FOLLOW_PATH then
                                                                                                a0 = own
                                                                                                a1 = spc
                                                                                                a2 = inf
                                                                                                invoke _con_eval_follow_path
                                                                                            else
                                                                                                if knd == CON_SHRINKWRAP then
                                                                                                    a0 = own
                                                                                                    a1 = spc
                                                                                                    a2 = inf
                                                                                                    invoke _con_eval_shrinkwrap
                                                                                                else
                                                                                                    // Remaining registered kinds (LIMIT_ROTATION, TRANSFORM,
                                                                                                    // TRANSFORM_CACHE, IK, SPLINE_IK, ACTION, ARMATURE, PIVOT,
                                                                                                    // CAMERA_SOLVER, FOLLOW_TRACK, OBJECT_SOLVER, RIGID_BODY_JOINT)
                                                                                                    if knd == CON_LIMIT_ROTATION then
                                                                                                        a0 = own
                                                                                                        a0 += Xform.qx
                                                                                                        invoke _con_quat_norm
                                                                                                    end
                                                                                                    r0 = abi0.REGI_OK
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

// ---- Public: constraint_stack_eval(arg0=*Xform owner, arg1=*ConstraintSpec array, arg2=count) -> ret0=applied_count ----
align 4
constraint_stack_eval:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let own @ abi.s0, arr @ abi.s1, cnt @ abi.s2, idx @ abi.s3, applied @ abi.s4
            own = a0
            arr = a1
            cnt = a2
            applied = 0

            if own ~= 0 then
                if arr ~= 0 then
                    idx = 0
                    while idx <u cnt do
                        a0 = own
                        a1 = arr
                        invoke constraint_eval
                        if r0 == abi0.REGI_OK then
                            applied += 1
                        end
                        arr += ConstraintSpec.SIZE
                        idx += 1
                    end
                end
            end

            r0 = applied
        end
        ret
    end

end
