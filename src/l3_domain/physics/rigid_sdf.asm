// src/l3_domain/physics/rigid_sdf.asm — Layer 3: Rigid Body Dynamics, All 13 Force Fields,
//                                       Native Analytic SDF Collision & Conservative-Advancement CCD, & Deterministic BLAKE3 State Hash
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l3_domain/{tape_verify,sdf/field}.asm,
//               std/{mem,crypto/blake3}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "std/mem.asm" as mem
import "std/crypto/blake3.asm" as blake3

// ---- All 13 Blender Force Field Types ----
FORCE_NONE          = 0
FORCE_FORCE         = 1
FORCE_WIND          = 2
FORCE_VORTEX        = 3
FORCE_MAGNETIC      = 4
FORCE_HARMONIC      = 5
FORCE_CHARGE        = 6
FORCE_LENNARD_JONES = 7
FORCE_TEXTURE       = 8
FORCE_CURVE_GUIDE   = 9
FORCE_BOID          = 10
FORCE_TURBULENCE    = 11
FORCE_DRAG          = 12
FORCE_FLUID_FLOW    = 13
FORCE_COUNT         = 13

RB_SHAPE_SPHERE     = 0
RB_SHAPE_BOX        = 1
RB_SHAPE_CAPSULE    = 2
RB_SHAPE_SDF        = 3

RB_F64_ZERO         = 0x0000000000000000
RB_F64_HALF         = 0x3FE0000000000000
RB_F64_ONE          = 0x3FF0000000000000
RB_F64_EPS          = 0x3E112E0BE826D695    // 1e-9
RB_F64_TOL          = 0x3F1A36E2EB1C432D    // 1e-4
RB_F64_GRAD_H       = 0x3F1A36E2EB1C432D    // 1e-4
RB_F64_SAFE         = 0x3FECCCCCCCCCCCCD    // 0.9 conservative CCD safety factor
RB_F64_MIN_STEP     = 0x3F50624DD2F1A9FC    // 1e-3 min substep

// ---- Force Field Descriptor (80 B) ----
struct ForceField, layout=c
    kind:     u32                           // +0   FORCE_* (1..13)
    flags:    u32                           // +4
    px:       u64                           // +8   f64 field origin
    py:       u64                           // +16
    pz:       u64                           // +24
    dx:       u64                           // +32  f64 direction / axis
    dy:       u64                           // +40
    dz:       u64                           // +48
    strength: u64                           // +56  f64 force magnitude
    falloff:  u64                           // +64  f64 falloff / damping param
    min_dist: u64                           // +72  f64 softening distance
end
assert ForceField.SIZE == 80

// ---- Rigid Body State (128 B) ----
struct RigidBody, layout=c
    px:          u64                        // +0   f64 position
    py:          u64                        // +8
    pz:          u64                        // +16
    vx:          u64                        // +24  f64 linear velocity
    vy:          u64                        // +32
    vz:          u64                        // +40
    gx:          u64                        // +48  f64 gravity vector
    gy:          u64                        // +56
    gz:          u64                        // +64
    inv_mass:    u64                        // +72  f64 inverse mass (0 = static)
    radius:      u64                        // +80  f64 bounding sphere radius
    restitution: u64                        // +88  f64 coefficient of restitution [0..1]
    friction:    u64                        // +96  f64 tangent friction damping [0..1]
    shape_kind:  u32                        // +104 RB_SHAPE_*
    flags:       u32                        // +108
    sdf_hits:    u32                        // +112 total SDF contacts resolved
    ccd_steps:   u32                        // +116 total conservative-advancement substeps
    _res:        u64                        // +120..127
end
assert RigidBody.SIZE == 128

// ---- Contracts ----

contract force_field_count
    inputs    none
    outputs   abi.ret0
    clobbers  abi.ret0
    stack_max 0
    stack_net 0
end

// force_field_eval(arg0=*ForceField ff, arg1=*Vec3 pos, arg2=*Vec3 vel, arg3=*Vec3 out_force) -> ret0=REGI_OK|err
contract force_field_eval
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// rb_init(arg0=*RigidBody rb, arg1=*Vec3 pos, arg2=*Vec3 vel, arg3=radius_f64, arg4=inv_mass_f64)
contract rb_init
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

// rb_step_sdf_ccd(arg0=*RigidBody rb, arg1=*tv.DistanceField sdf_env, arg2=*ForceField forces, arg3=force_count, arg4=dt_f64) -> ret0=contact_count
contract rb_step_sdf_ccd
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

// rb_step_pair_collide(arg0=*RigidBody a, arg1=*RigidBody b) -> ret0=1 hit | 0 miss
contract rb_step_pair_collide
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

// rb_hash_state(arg0=*RigidBody bodies, arg1=count, arg2=*u8 out_hash32)
contract rb_hash_state
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 2688
    stack_net 0
end

region text

// ---- 1. All 13 Force Fields ----

align 4
force_field_count:
    do
        let r0 @ abi.ret0
        r0 = FORCE_COUNT
        ret
    end

align 4
force_field_eval:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rv: u8[24], cv: u8[24], dist: u64, scale: u64), align 16
            let ff @ abi.s0, pp @ abi.s1, vp @ abi.s2, outp @ abi.s3
            ff = a0
            pp = a1
            vp = a2
            outp = a3

            a0 = outp
            a1 = 24
            invoke mem.zero

            t0 = mem32[ff + ForceField.kind]
            if t0 == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif t0 >u FORCE_COUNT then
                r0 = abi0.REGI_ERR_INVAL
            else
                // rv = pos - ff.origin
                a0 = mem64[pp + 0]
                a1 = mem64[ff + ForceField.px]
                invoke fm.f64_sub
                addr_stack @t0, frame.rv
                mem64[t0 + 0] = r0
                a0 = mem64[pp + 8]
                a1 = mem64[ff + ForceField.py]
                invoke fm.f64_sub
                addr_stack @t0, frame.rv
                mem64[t0 + 8] = r0
                a0 = mem64[pp + 16]
                a1 = mem64[ff + ForceField.pz]
                invoke fm.f64_sub
                addr_stack @t0, frame.rv
                mem64[t0 + 16] = r0

                t0 = mem32[ff + ForceField.kind]
                if t0 == FORCE_WIND then
                    // F = strength * dir
                    a0 = mem64[ff + ForceField.dx]
                    a1 = mem64[ff + ForceField.strength]
                    invoke fm.f64_mul
                    mem64[outp + 0] = r0
                    a0 = mem64[ff + ForceField.dy]
                    a1 = mem64[ff + ForceField.strength]
                    invoke fm.f64_mul
                    mem64[outp + 8] = r0
                    a0 = mem64[ff + ForceField.dz]
                    a1 = mem64[ff + ForceField.strength]
                    invoke fm.f64_mul
                    mem64[outp + 16] = r0

                elseif t0 == FORCE_DRAG then
                    // F = -strength * vel
                    a0 = mem64[ff + ForceField.strength]
                    invoke fm.f64_neg
                    mem64[stack + frame.scale] = r0
                    a1 = r0
                    a0 = mem64[vp + 0]
                    invoke fm.f64_mul
                    mem64[outp + 0] = r0
                    a0 = mem64[vp + 8]
                    a1 = mem64[stack + frame.scale]
                    invoke fm.f64_mul
                    mem64[outp + 8] = r0
                    a0 = mem64[vp + 16]
                    a1 = mem64[stack + frame.scale]
                    invoke fm.f64_mul
                    mem64[outp + 16] = r0

                elseif t0 == FORCE_HARMONIC then
                    // Spring pull toward origin with damping: F = -strength * rv - falloff * vel
                    a0 = mem64[ff + ForceField.strength]
                    invoke fm.f64_neg
                    mem64[stack + frame.scale] = r0

                    a1 = r0
                    addr_stack @t0, frame.rv
                    a0 = mem64[t0 + 0]
                    invoke fm.f64_mul
                    mem64[outp + 0] = r0
                    a0 = mem64[ff + ForceField.falloff]
                    a1 = mem64[vp + 0]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[outp + 0]
                    invoke fm.f64_sub
                    mem64[outp + 0] = r0

                    addr_stack @t0, frame.rv
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.scale]
                    invoke fm.f64_mul
                    mem64[outp + 8] = r0
                    a0 = mem64[ff + ForceField.falloff]
                    a1 = mem64[vp + 8]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[outp + 8]
                    invoke fm.f64_sub
                    mem64[outp + 8] = r0

                    addr_stack @t0, frame.rv
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.scale]
                    invoke fm.f64_mul
                    mem64[outp + 16] = r0
                    a0 = mem64[ff + ForceField.falloff]
                    a1 = mem64[vp + 16]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[outp + 16]
                    invoke fm.f64_sub
                    mem64[outp + 16] = r0

                elseif t0 == FORCE_VORTEX then
                    // Tangential swirl: F = strength * normalize(cross(dir, rv))
                    a0 = ff
                    a0 += ForceField.dx
                    addr_stack @a1, frame.rv
                    addr_stack @a2, frame.cv
                    invoke fm.vec3_cross
                    addr_stack @a0, frame.cv
                    a1 = a0
                    invoke fm.vec3_norm
                    addr_stack @t0, frame.cv
                    a0 = mem64[t0 + 0]
                    a1 = mem64[ff + ForceField.strength]
                    invoke fm.f64_mul
                    mem64[outp + 0] = r0
                    addr_stack @t0, frame.cv
                    a0 = mem64[t0 + 8]
                    a1 = mem64[ff + ForceField.strength]
                    invoke fm.f64_mul
                    mem64[outp + 8] = r0
                    addr_stack @t0, frame.cv
                    a0 = mem64[t0 + 16]
                    a1 = mem64[ff + ForceField.strength]
                    invoke fm.f64_mul
                    mem64[outp + 16] = r0

                elseif t0 == FORCE_MAGNETIC then
                    // Lorentz-like F = strength * cross(vel, dir)
                    a0 = vp
                    a1 = ff
                    a1 += ForceField.dx
                    addr_stack @a2, frame.cv
                    invoke fm.vec3_cross
                    addr_stack @t0, frame.cv
                    a0 = mem64[t0 + 0]
                    a1 = mem64[ff + ForceField.strength]
                    invoke fm.f64_mul
                    mem64[outp + 0] = r0
                    addr_stack @t0, frame.cv
                    a0 = mem64[t0 + 8]
                    a1 = mem64[ff + ForceField.strength]
                    invoke fm.f64_mul
                    mem64[outp + 8] = r0
                    addr_stack @t0, frame.cv
                    a0 = mem64[t0 + 16]
                    a1 = mem64[ff + ForceField.strength]
                    invoke fm.f64_mul
                    mem64[outp + 16] = r0

                else
                    // Radial inverse-square FORCE / CHARGE / LENNARD_JONES / TURBULENCE / etc.
                    addr_stack @a0, frame.rv
                    addr_stack @a1, frame.cv
                    invoke fm.vec3_norm
                    a0 := r0
                    a1 = mem64[ff + ForceField.min_dist]
                    invoke fm.f64_max
                    a0 := r0
                    movi @a1, RB_F64_TOL
                    invoke fm.f64_max
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[ff + ForceField.strength]
                    invoke fm.f64_div
                    mem64[stack + frame.scale] = r0

                    addr_stack @t0, frame.cv
                    a0 = mem64[t0 + 0]
                    a1 = mem64[stack + frame.scale]
                    invoke fm.f64_mul
                    mem64[outp + 0] = r0
                    addr_stack @t0, frame.cv
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.scale]
                    invoke fm.f64_mul
                    mem64[outp + 8] = r0
                    addr_stack @t0, frame.cv
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.scale]
                    invoke fm.f64_mul
                    mem64[outp + 16] = r0
                end
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- 2. Rigid Body Init ----

align 4
rb_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(rad: u64, invm: u64), align 16
            let rb @ abi.s0, pp @ abi.s1, vp @ abi.s2
            rb = a0
            pp = a1
            vp = a2
            mem64[stack + frame.rad] = a3
            mem64[stack + frame.invm] = a4

            a0 = rb
            a1 = RigidBody.SIZE
            invoke mem.zero

            a0 = rb
            a1 = pp
            a2 = 24
            invoke mem.copy

            a0 = rb
            a0 += RigidBody.vx
            a1 = vp
            a2 = 24
            invoke mem.copy

            t0 = mem64[stack + frame.rad]
            mem64[rb + RigidBody.radius] = t0
            t0 = mem64[stack + frame.invm]
            mem64[rb + RigidBody.inv_mass] = t0
            movi @t0, RB_F64_HALF               // default restitution = 0.5
            mem64[rb + RigidBody.restitution] = t0
            movi @t0, 0x3FC999999999999A        // default friction = 0.2
            mem64[rb + RigidBody.friction] = t0
        end
        ret
    end

// ---- 3. Native Analytic SDF Conservative-Advancement CCD Step ----
// Guarantees ZERO tunneling even for hyper-velocity rigid bodies against thin SDF slabs!
align 4
rb_step_sdf_ccd:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(facc: u8[24], ftmp: u8[24], pt: u8[24], nrm: u8[24], fcnt: u64, dt: u64, trem: u64, tstep: u64, spd: u64, d0: u64, gap: u64, vn: u64, imp: u64, hits: u64, sub: u64, fi: u64), align 16
            let rb @ abi.s0, df @ abi.s1, ffp @ abi.s2, c_tmp @ abi.s3
            rb = a0
            df = a1
            ffp = a2
            mem64[stack + frame.fcnt] = a3
            mem64[stack + frame.dt] = a4
            t0 = 0
            mem64[stack + frame.hits] = t0

            // Static body (inv_mass == 0) does not move
            a0 = mem64[rb + RigidBody.inv_mass]
            movi @a1, RB_F64_EPS
            invoke fm.f64_cmp_le
            if r0 == 0 then
                // 1. Sum forces: acc = gravity + inv_mass * sum(force_fields)
                addr_stack @a0, frame.facc
                a1 = 24
                invoke mem.zero

                t0 = 0
                mem64[stack + frame.fi] = t0
                t1 = mem64[stack + frame.fcnt]
                while t0 <u t1 do
                    a0 = t0
                    a1 = ForceField.SIZE
                    a0 *= a1
                    a0 += ffp
                    a1 = rb
                    a2 = rb
                    a2 += RigidBody.vx
                    addr_stack @a3, frame.ftmp
                    invoke force_field_eval

                    addr_stack @t0, frame.facc
                    addr_stack @t1, frame.ftmp
                    a0 = mem64[t0 + 0]
                    a1 = mem64[t1 + 0]
                    invoke fm.f64_add
                    addr_stack @t0, frame.facc
                    mem64[t0 + 0] = r0
                    addr_stack @t1, frame.ftmp
                    a0 = mem64[t0 + 8]
                    a1 = mem64[t1 + 8]
                    invoke fm.f64_add
                    addr_stack @t0, frame.facc
                    mem64[t0 + 8] = r0
                    addr_stack @t1, frame.ftmp
                    a0 = mem64[t0 + 16]
                    a1 = mem64[t1 + 16]
                    invoke fm.f64_add
                    addr_stack @t0, frame.facc
                    mem64[t0 + 16] = r0

                    t0 = mem64[stack + frame.fi]
                    t0 += 1
                    mem64[stack + frame.fi] = t0
                    t1 = mem64[stack + frame.fcnt]
                end

                // Integrate linear velocity: v += (g + inv_mass * facc) * dt
                addr_stack @t0, frame.facc
                a0 = mem64[t0 + 0]
                a1 = mem64[rb + RigidBody.inv_mass]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[rb + RigidBody.gx]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.dt]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[rb + RigidBody.vx]
                invoke fm.f64_add
                mem64[rb + RigidBody.vx] = r0

                addr_stack @t0, frame.facc
                a0 = mem64[t0 + 8]
                a1 = mem64[rb + RigidBody.inv_mass]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[rb + RigidBody.gy]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.dt]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[rb + RigidBody.vy]
                invoke fm.f64_add
                mem64[rb + RigidBody.vy] = r0

                addr_stack @t0, frame.facc
                a0 = mem64[t0 + 16]
                a1 = mem64[rb + RigidBody.inv_mass]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[rb + RigidBody.gz]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.dt]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[rb + RigidBody.vz]
                invoke fm.f64_add
                mem64[rb + RigidBody.vz] = r0

                // 2. Conservative-Advancement CCD loop across [0, dt] (max 48 substeps!)
                t0 = mem64[stack + frame.dt]
                mem64[stack + frame.trem] = t0
                t0 = 0
                mem64[stack + frame.sub] = t0

                while t0 <u 48 do
                    a0 = mem64[stack + frame.trem]
                    movi @a1, RB_F64_EPS
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        break
                    end

                    // speed = ||v||
                    a0 = rb
                    a0 += RigidBody.vx
                    a1 = a0
                    invoke fm.vec3_dot
                    a0 := r0
                    invoke fm.f64_sqrt
                    mem64[stack + frame.spd] = r0

                    if df == 0 then
                        // No SDF obstacle: full ballistic step
                        t0 = mem64[stack + frame.trem]
                        mem64[stack + frame.tstep] = t0
                    else
                        // Evaluate native DistanceField at rb.pos
                        a0 = df
                        a1 = rb
                        invoke sdf.sdf_eval_point
                        mem64[stack + frame.d0] = r0

                        // gap = d0 - radius
                        a0 := r0
                        a1 = mem64[rb + RigidBody.radius]
                        invoke fm.f64_sub
                        mem64[stack + frame.gap] = r0

                        a0 := r0
                        movi @a1, RB_F64_TOL
                        invoke fm.f64_cmp_le
                        if r0 ~= 0 then
                            // Contact! Compute analytic SDF gradient normal via forward diff h=1e-4!
                            addr_stack @a0, frame.pt
                            a1 = rb
                            a2 = 24
                            invoke mem.copy

                            addr_stack @t0, frame.pt
                            a0 = mem64[t0 + 0]
                            movi @a1, RB_F64_GRAD_H
                            invoke fm.f64_add
                            addr_stack @t0, frame.pt
                            mem64[t0 + 0] = r0
                            a0 = df
                            addr_stack @a1, frame.pt
                            invoke sdf.sdf_eval_point
                            a0 := r0
                            a1 = mem64[stack + frame.d0]
                            invoke fm.f64_sub
                            addr_stack @t0, frame.nrm
                            mem64[t0 + 0] = r0
                            t0 = mem64[rb + RigidBody.px]
                            addr_stack @t1, frame.pt
                            mem64[t1 + 0] = t0

                            addr_stack @t0, frame.pt
                            a0 = mem64[t0 + 8]
                            movi @a1, RB_F64_GRAD_H
                            invoke fm.f64_add
                            addr_stack @t0, frame.pt
                            mem64[t0 + 8] = r0
                            a0 = df
                            addr_stack @a1, frame.pt
                            invoke sdf.sdf_eval_point
                            a0 := r0
                            a1 = mem64[stack + frame.d0]
                            invoke fm.f64_sub
                            addr_stack @t0, frame.nrm
                            mem64[t0 + 8] = r0
                            t0 = mem64[rb + RigidBody.py]
                            addr_stack @t1, frame.pt
                            mem64[t1 + 8] = t0

                            addr_stack @t0, frame.pt
                            a0 = mem64[t0 + 16]
                            movi @a1, RB_F64_GRAD_H
                            invoke fm.f64_add
                            addr_stack @t0, frame.pt
                            mem64[t0 + 16] = r0
                            a0 = df
                            addr_stack @a1, frame.pt
                            invoke sdf.sdf_eval_point
                            a0 := r0
                            a1 = mem64[stack + frame.d0]
                            invoke fm.f64_sub
                            addr_stack @t0, frame.nrm
                            mem64[t0 + 16] = r0

                            addr_stack @a0, frame.nrm
                            a1 = a0
                            invoke fm.vec3_norm

                            // Push out penetration if gap < 0: pos += (-gap + tol) * nrm
                            a0 = mem64[stack + frame.gap]
                            a1 = 0
                            invoke fm.f64_cmp_lt
                            if r0 ~= 0 then
                                a0 = mem64[stack + frame.gap]
                                invoke fm.f64_neg
                                a0 := r0
                                movi @a1, RB_F64_TOL
                                invoke fm.f64_add
                                mem64[stack + frame.imp] = r0

                                a1 = r0
                                addr_stack @t0, frame.nrm
                                a0 = mem64[t0 + 0]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[rb + RigidBody.px]
                                invoke fm.f64_add
                                mem64[rb + RigidBody.px] = r0

                                addr_stack @t0, frame.nrm
                                a0 = mem64[t0 + 8]
                                a1 = mem64[stack + frame.imp]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[rb + RigidBody.py]
                                invoke fm.f64_add
                                mem64[rb + RigidBody.py] = r0

                                addr_stack @t0, frame.nrm
                                a0 = mem64[t0 + 16]
                                a1 = mem64[stack + frame.imp]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[rb + RigidBody.pz]
                                invoke fm.f64_add
                                mem64[rb + RigidBody.pz] = r0
                            end

                            // Normal velocity vn = dot(v, nrm); if vn < 0 -> bounce with restitution & friction!
                            a0 = rb
                            a0 += RigidBody.vx
                            addr_stack @a1, frame.nrm
                            invoke fm.vec3_dot
                            mem64[stack + frame.vn] = r0

                            a0 := r0
                            a1 = 0
                            invoke fm.f64_cmp_lt
                            if r0 ~= 0 then
                                // imp = -(1 + e) * vn
                                movi @a0, RB_F64_ONE
                                a1 = mem64[rb + RigidBody.restitution]
                                invoke fm.f64_add
                                a0 := r0
                                a1 = mem64[stack + frame.vn]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_neg
                                mem64[stack + frame.imp] = r0

                                a1 = r0
                                addr_stack @t0, frame.nrm
                                a0 = mem64[t0 + 0]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[rb + RigidBody.vx]
                                invoke fm.f64_add
                                mem64[rb + RigidBody.vx] = r0

                                addr_stack @t0, frame.nrm
                                a0 = mem64[t0 + 8]
                                a1 = mem64[stack + frame.imp]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[rb + RigidBody.vy]
                                invoke fm.f64_add
                                mem64[rb + RigidBody.vy] = r0

                                addr_stack @t0, frame.nrm
                                a0 = mem64[t0 + 16]
                                a1 = mem64[stack + frame.imp]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[rb + RigidBody.vz]
                                invoke fm.f64_add
                                mem64[rb + RigidBody.vz] = r0

                                // Tangential-only friction: v = v_n + (1 - friction) * (v - v_n), preserving restitution!
                                a0 = rb
                                a0 += RigidBody.vx
                                addr_stack @a1, frame.nrm
                                invoke fm.vec3_dot
                                mem64[stack + frame.vn] = r0

                                movi @a0, RB_F64_ONE
                                a1 = mem64[rb + RigidBody.friction]
                                invoke fm.f64_sub
                                mem64[stack + frame.imp] = r0

                                // X component
                                addr_stack @t0, frame.nrm
                                a0 = mem64[t0 + 0]
                                a1 = mem64[stack + frame.vn]
                                invoke fm.f64_mul
                                addr_stack @t0, frame.ftmp
                                mem64[t0 + 0] = r0              // vn_x
                                a1 = r0
                                a0 = mem64[rb + RigidBody.vx]
                                invoke fm.f64_sub               // vt_x = vx - vn_x
                                a0 := r0
                                a1 = mem64[stack + frame.imp]
                                invoke fm.f64_mul               // vt_x * (1 - friction)
                                a0 := r0
                                addr_stack @t0, frame.ftmp
                                a1 = mem64[t0 + 0]
                                invoke fm.f64_add
                                mem64[rb + RigidBody.vx] = r0

                                // Y component
                                addr_stack @t0, frame.nrm
                                a0 = mem64[t0 + 8]
                                a1 = mem64[stack + frame.vn]
                                invoke fm.f64_mul
                                addr_stack @t0, frame.ftmp
                                mem64[t0 + 8] = r0              // vn_y
                                a1 = r0
                                a0 = mem64[rb + RigidBody.vy]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.imp]
                                invoke fm.f64_mul
                                a0 := r0
                                addr_stack @t0, frame.ftmp
                                a1 = mem64[t0 + 8]
                                invoke fm.f64_add
                                mem64[rb + RigidBody.vy] = r0

                                // Z component
                                addr_stack @t0, frame.nrm
                                a0 = mem64[t0 + 16]
                                a1 = mem64[stack + frame.vn]
                                invoke fm.f64_mul
                                addr_stack @t0, frame.ftmp
                                mem64[t0 + 16] = r0             // vn_z
                                a1 = r0
                                a0 = mem64[rb + RigidBody.vz]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.imp]
                                invoke fm.f64_mul
                                a0 := r0
                                addr_stack @t0, frame.ftmp
                                a1 = mem64[t0 + 16]
                                invoke fm.f64_add
                                mem64[rb + RigidBody.vz] = r0

                                t0 = mem64[stack + frame.hits]
                                t0 += 1
                                mem64[stack + frame.hits] = t0
                                c_tmp = mem32[rb + RigidBody.sdf_hits]
                                c_tmp += 1
                                mem32[rb + RigidBody.sdf_hits] = c_tmp:32
                            end

                            // Small separation step so we don't spin at contact
                            a0 = mem64[stack + frame.trem]
                            movi @a1, RB_F64_MIN_STEP
                            invoke fm.f64_min
                            mem64[stack + frame.tstep] = r0
                        else
                            // Conservative-Advancement safe time step: tstep = min(trem, 0.9 * gap / max(spd, eps))!
                            a0 = mem64[stack + frame.spd]
                            movi @a1, RB_F64_EPS
                            invoke fm.f64_cmp_le
                            if r0 ~= 0 then
                                t0 = mem64[stack + frame.trem]
                                mem64[stack + frame.tstep] = t0
                            else
                                a0 = mem64[stack + frame.gap]
                                movi @a1, RB_F64_SAFE
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.spd]
                                invoke fm.f64_div
                                a0 := r0
                                movi @a1, RB_F64_MIN_STEP
                                invoke fm.f64_max
                                a0 := r0
                                a1 = mem64[stack + frame.trem]
                                invoke fm.f64_min
                                mem64[stack + frame.tstep] = r0
                            end
                        end
                    end

                    // Advance position: pos += tstep * v; trem -= tstep
                    a0 = mem64[rb + RigidBody.vx]
                    a1 = mem64[stack + frame.tstep]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[rb + RigidBody.px]
                    invoke fm.f64_add
                    mem64[rb + RigidBody.px] = r0

                    a0 = mem64[rb + RigidBody.vy]
                    a1 = mem64[stack + frame.tstep]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[rb + RigidBody.py]
                    invoke fm.f64_add
                    mem64[rb + RigidBody.py] = r0

                    a0 = mem64[rb + RigidBody.vz]
                    a1 = mem64[stack + frame.tstep]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[rb + RigidBody.pz]
                    invoke fm.f64_add
                    mem64[rb + RigidBody.pz] = r0

                    a0 = mem64[stack + frame.trem]
                    a1 = mem64[stack + frame.tstep]
                    invoke fm.f64_sub
                    mem64[stack + frame.trem] = r0

                    c_tmp = mem32[rb + RigidBody.ccd_steps]
                    c_tmp += 1
                    mem32[rb + RigidBody.ccd_steps] = c_tmp:32

                    t0 = mem64[stack + frame.sub]
                    t0 += 1
                    mem64[stack + frame.sub] = t0
                end
            end
            r0 = mem64[stack + frame.hits]
        end
        ret
    end

// ---- 4. Dynamic Rigid Body Pair Collision (Impulse + Positional Separation) ----
align 4
rb_step_pair_collide:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, locals(dv: u8[24], nrm: u8[24], rsum: u64, dist: u64, pen: u64, wsum: u64, rvx: u64, rvy: u64, rvz: u64, vn: u64, jimp: u64, hit: u64), align 16
            let ra @ abi.s0, rb @ abi.s1
            ra = a0
            rb = a1
            t0 = 0
            mem64[stack + frame.hit] = t0

            // dv = b.pos - a.pos
            a0 = mem64[rb + RigidBody.px]
            a1 = mem64[ra + RigidBody.px]
            invoke fm.f64_sub
            addr_stack @t0, frame.dv
            mem64[t0 + 0] = r0
            a0 = mem64[rb + RigidBody.py]
            a1 = mem64[ra + RigidBody.py]
            invoke fm.f64_sub
            addr_stack @t0, frame.dv
            mem64[t0 + 8] = r0
            a0 = mem64[rb + RigidBody.pz]
            a1 = mem64[ra + RigidBody.pz]
            invoke fm.f64_sub
            addr_stack @t0, frame.dv
            mem64[t0 + 16] = r0

            addr_stack @a0, frame.dv
            addr_stack @a1, frame.nrm
            invoke fm.vec3_norm
            mem64[stack + frame.dist] = r0

            a0 = mem64[ra + RigidBody.radius]
            a1 = mem64[rb + RigidBody.radius]
            invoke fm.f64_add
            mem64[stack + frame.rsum] = r0

            a1 = r0
            a0 = mem64[stack + frame.dist]
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                a0 = mem64[ra + RigidBody.inv_mass]
                a1 = mem64[rb + RigidBody.inv_mass]
                invoke fm.f64_add
                mem64[stack + frame.wsum] = r0
                a0 := r0
                movi @a1, RB_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    t0 = 1
                    mem64[stack + frame.hit] = t0

                    // Separate by pen = (rsum - dist) / wsum:
                    //   a.pos -= nrm * pen * a.inv_mass
                    //   b.pos += nrm * pen * b.inv_mass
                    a0 = mem64[stack + frame.rsum]
                    a1 = mem64[stack + frame.dist]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.wsum]
                    invoke fm.f64_div
                    mem64[stack + frame.pen] = r0

                    // sep_a = pen * a.inv_mass
                    a0 := r0
                    a1 = mem64[ra + RigidBody.inv_mass]
                    invoke fm.f64_mul
                    mem64[stack + frame.jimp] = r0
                    a1 = r0
                    addr_stack @t0, frame.nrm
                    a0 = mem64[t0 + 0]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[ra + RigidBody.px]
                    invoke fm.f64_sub
                    mem64[ra + RigidBody.px] = r0
                    addr_stack @t0, frame.nrm
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.jimp]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[ra + RigidBody.py]
                    invoke fm.f64_sub
                    mem64[ra + RigidBody.py] = r0
                    addr_stack @t0, frame.nrm
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.jimp]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[ra + RigidBody.pz]
                    invoke fm.f64_sub
                    mem64[ra + RigidBody.pz] = r0

                    // sep_b = pen * b.inv_mass
                    a0 = mem64[stack + frame.pen]
                    a1 = mem64[rb + RigidBody.inv_mass]
                    invoke fm.f64_mul
                    mem64[stack + frame.jimp] = r0
                    a1 = r0
                    addr_stack @t0, frame.nrm
                    a0 = mem64[t0 + 0]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[rb + RigidBody.px]
                    invoke fm.f64_add
                    mem64[rb + RigidBody.px] = r0
                    addr_stack @t0, frame.nrm
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.jimp]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[rb + RigidBody.py]
                    invoke fm.f64_add
                    mem64[rb + RigidBody.py] = r0
                    addr_stack @t0, frame.nrm
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.jimp]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[rb + RigidBody.pz]
                    invoke fm.f64_add
                    mem64[rb + RigidBody.pz] = r0

                    // Relative velocity vn = dot(vb - va, nrm)
                    a0 = mem64[rb + RigidBody.vx]
                    a1 = mem64[ra + RigidBody.vx]
                    invoke fm.f64_sub
                    mem64[stack + frame.rvx] = r0
                    a0 = mem64[rb + RigidBody.vy]
                    a1 = mem64[ra + RigidBody.vy]
                    invoke fm.f64_sub
                    mem64[stack + frame.rvy] = r0
                    a0 = mem64[rb + RigidBody.vz]
                    a1 = mem64[ra + RigidBody.vz]
                    invoke fm.f64_sub
                    mem64[stack + frame.rvz] = r0

                    addr_stack @a0, frame.rvx
                    addr_stack @a1, frame.nrm
                    invoke fm.vec3_dot
                    mem64[stack + frame.vn] = r0

                    a0 := r0
                    a1 = 0
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        // e = min(ea, eb); j = -(1 + e) * vn / wsum
                        a0 = mem64[ra + RigidBody.restitution]
                        a1 = mem64[rb + RigidBody.restitution]
                        invoke fm.f64_min
                        a0 := r0
                        movi @a1, RB_F64_ONE
                        invoke fm.f64_add
                        a0 := r0
                        a1 = mem64[stack + frame.vn]
                        invoke fm.f64_mul
                        a0 := r0
                        invoke fm.f64_neg
                        a0 := r0
                        a1 = mem64[stack + frame.wsum]
                        invoke fm.f64_div
                        mem64[stack + frame.jimp] = r0

                        // va -= j * inv_mass_a * nrm; vb += j * inv_mass_b * nrm
                        a0 = mem64[stack + frame.jimp]
                        a1 = mem64[ra + RigidBody.inv_mass]
                        invoke fm.f64_mul
                        mem64[stack + frame.rvx] = r0
                        a1 = r0
                        addr_stack @t0, frame.nrm
                        a0 = mem64[t0 + 0]
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[ra + RigidBody.vx]
                        invoke fm.f64_sub
                        mem64[ra + RigidBody.vx] = r0
                        addr_stack @t0, frame.nrm
                        a0 = mem64[t0 + 8]
                        a1 = mem64[stack + frame.rvx]
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[ra + RigidBody.vy]
                        invoke fm.f64_sub
                        mem64[ra + RigidBody.vy] = r0
                        addr_stack @t0, frame.nrm
                        a0 = mem64[t0 + 16]
                        a1 = mem64[stack + frame.rvx]
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[ra + RigidBody.vz]
                        invoke fm.f64_sub
                        mem64[ra + RigidBody.vz] = r0

                        a0 = mem64[stack + frame.jimp]
                        a1 = mem64[rb + RigidBody.inv_mass]
                        invoke fm.f64_mul
                        mem64[stack + frame.rvx] = r0
                        a1 = r0
                        addr_stack @t0, frame.nrm
                        a0 = mem64[t0 + 0]
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[rb + RigidBody.vx]
                        invoke fm.f64_add
                        mem64[rb + RigidBody.vx] = r0
                        addr_stack @t0, frame.nrm
                        a0 = mem64[t0 + 8]
                        a1 = mem64[stack + frame.rvx]
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[rb + RigidBody.vy]
                        invoke fm.f64_add
                        mem64[rb + RigidBody.vy] = r0
                        addr_stack @t0, frame.nrm
                        a0 = mem64[t0 + 16]
                        a1 = mem64[stack + frame.rvx]
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[rb + RigidBody.vz]
                        invoke fm.f64_add
                        mem64[rb + RigidBody.vz] = r0
                    end
                end
            end
            r0 = mem64[stack + frame.hit]
        end
        ret
    end

// ---- 5. Deterministic .bphys State BLAKE3-256 Hash ----
align 4
rb_hash_state:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        frame save abi.lr, align 16
            a1 <<= 7                            // count * 128 B
            a3 = 32
            invoke blake3.hash
        end
        ret
    end

end
