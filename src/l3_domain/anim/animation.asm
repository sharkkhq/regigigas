// src/l3_domain/anim/animation.asm — Layer 3: Animation F-Curves (13 Interps, 4 Easings, 8 F-Modifiers),
//                                     NLA Track Blending & W^X Verified Driver VM Evaluator
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l3_domain/tape_verify.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l3_domain/tape_verify.asm" as tv

if_arch x86
    bits 64
end

// ---- Interpolation Modes (all 13) ----
INTERP_CONSTANT    = 0
INTERP_LINEAR      = 1
INTERP_BEZIER      = 2
INTERP_SINE        = 3
INTERP_QUAD        = 4
INTERP_CUBIC       = 5
INTERP_QUART       = 6
INTERP_QUINT       = 7
INTERP_EXPO        = 8
INTERP_CIRC        = 9
INTERP_BACK        = 10
INTERP_BOUNCE      = 11
INTERP_ELASTIC     = 12

// ---- Easing Modes ----
EASE_AUTO          = 0
EASE_IN            = 1
EASE_OUT           = 2
EASE_IN_OUT        = 3

// ---- Extrapolation Modes ----
EXTRAP_CONSTANT    = 0
EXTRAP_LINEAR      = 1

// ---- F-Modifiers (all 8 + NONE) ----
// FMOD_GENERATOR:   poly = p0 + p1*f + p2*f^2; adds to val (or replaces if flags & 1)
// FMOD_FNGENERATOR: fn = p0*sin(p1*f + p2) + p3; adds to val (or replaces if flags & 1)
// FMOD_ENVELOPE:    out = p0 + (val - p0)*scale (p1, default 1.0), clamped to [p2, p3] if p3 > p2
// FMOD_CYCLES:      wraps frame into [p0, p1] (or [keys[0].frame, keys[n-1].frame] if p1 <= p0)
// FMOD_NOISE:       deterministic 1D smooth hash noise; p0=scale(def 1), p1=strength(def 1), p2=phase, p3=seed
// FMOD_LIMITS:      clamps val to [p0, p1] (flags: 0=both, 1=min only, 2=max only)
// FMOD_STEPPED:     quantizes frame = floor((frame - p1)/p0)*p0 + p1 (p0=step > 0, p1=offset)
// FMOD_SMOOTH:      3-tap temporal smoothing on raw curve; p0=radius(def 1.0), p1=factor(def 0.5)
FMOD_NONE          = 0
FMOD_GENERATOR     = 1
FMOD_FNGENERATOR   = 2
FMOD_ENVELOPE      = 3
FMOD_CYCLES        = 4
FMOD_NOISE         = 5
FMOD_LIMITS        = 6
FMOD_STEPPED       = 7
FMOD_SMOOTH        = 8

FMOD_FLAG_REPLACE  = 1

// ---- NLA Blend Modes ----
NLA_BLEND_REPLACE  = 0
NLA_BLEND_ADD      = 1
NLA_BLEND_SUB      = 2
NLA_BLEND_MUL      = 3

NLA_FLAG_MUTED     = 1

// ---- Canonical IEEE-754 f64 Constants ----
ANIM_F64_ZERO      = 0x0000000000000000  // 0.0
ANIM_F64_QUARTER   = 0x3FD0000000000000  // 0.25
ANIM_F64_HALF      = 0x3FE0000000000000  // 0.5
ANIM_F64_ONE       = 0x3FF0000000000000  // 1.0
ANIM_F64_TWO       = 0x4000000000000000  // 2.0
ANIM_F64_THREE     = 0x4008000000000000  // 3.0
ANIM_F64_SIX       = 0x4018000000000000  // 6.0
ANIM_F64_HALF_PI   = 0x3FF921FB54442D18  // pi / 2
ANIM_F64_TEN_LN2   = 0x401BB9D3BEB8C86B  // 10 * ln(2)
ANIM_F64_BACK_S    = 0x3FFB39ABF3387161  // 1.70158
ANIM_F64_BACK_S1   = 0x40059CD5F99C38B0  // 2.70158
ANIM_F64_BOUNCE_N1 = 0x401E400000000000  // 7.5625
ANIM_F64_BOUNCE_T1 = 0x3FD745D1745D1746  // 1.0 / 2.75
ANIM_F64_BOUNCE_T2 = 0x3FE745D1745D1746  // 2.0 / 2.75
ANIM_F64_BOUNCE_T3 = 0x3FED1745D1745D17  // 2.5 / 2.75
ANIM_F64_BOUNCE_O1 = 0x3FE1745D1745D174  // 1.5 / 2.75
ANIM_F64_BOUNCE_O2 = 0x3FEA2E8BA2E8BA2F  // 2.25 / 2.75
ANIM_F64_BOUNCE_O3 = 0x3FEE8BA2E8BA2E8C  // 2.625 / 2.75
ANIM_F64_BOUNCE_C1 = 0x3FE8000000000000  // 0.75
ANIM_F64_BOUNCE_C2 = 0x3FEE000000000000  // 0.9375
ANIM_F64_BOUNCE_C3 = 0x3FEF800000000000  // 0.984375
ANIM_F64_ELAS_SHF  = 0x3FF1333333333333  // 1.075
ANIM_F64_ELAS_FRQ  = 0x4034F1A6C638D03F  // 2*pi / 0.3
ANIM_F64_INV_2P53  = 0x3CA0000000000000  // 2^-53
ANIM_F64_EPS       = 0x3D719799812DEA11  // 1e-12

// ---- Canonical Animation Structs ----

struct Keyframe, layout=c
    frame:   u64                        // +0   f64
    value:   u64                        // +8   f64
    hl_x:    u64                        // +16  f64 left Bezier handle X
    hl_y:    u64                        // +24  f64 left Bezier handle Y
    hr_x:    u64                        // +32  f64 right Bezier handle X
    hr_y:    u64                        // +40  f64 right Bezier handle Y
    interp:  u16                        // +48  INTERP_*
    easing:  u16                        // +50  EASE_*
    _pad:    u32                        // +52
    _res:    u64                        // +56
end
assert Keyframe.SIZE == 64

struct FMod, layout=c
    kind:    u32                        // +0   FMOD_*
    flags:   u32                        // +4
    p0:      u64                        // +8   f64 param 0
    p1:      u64                        // +16  f64 param 1
    p2:      u64                        // +24  f64 param 2
    p3:      u64                        // +32  f64 param 3
    p4:      u64                        // +40  f64 param 4
end
assert FMod.SIZE == 48

struct FCurve, layout=c
    keys_ptr:    u64                    // +0   *Keyframe[key_count]
    key_count:   u32                    // +8
    extrap:      u32                    // +12  EXTRAP_*
    mods_ptr:    u64                    // +16  *FMod[mod_count]
    mod_count:   u32                    // +24
    channel_id:  u32                    // +28
    default_val: u64                    // +32  f64
    _pad:        u64                    // +40
end
assert FCurve.SIZE == 48

struct NlaStrip, layout=c
    curve_ptr:   u64                    // +0   *FCurve
    frame_start: u64                    // +8   f64
    frame_end:   u64                    // +16  f64
    scale:       u64                    // +24  f64 time scale (default 1.0)
    influence:   u64                    // +32  f64 blend weight [0, 1]
    offset:      u64                    // +40  f64 local frame offset
    blend_mode:  u32                    // +48  0=REPLACE, 1=ADD, 2=SUB, 3=MUL
    flags:       u32                    // +52  bit0=MUTED
    repeat_cnt:  u64                    // +56  integer repeat count (<=1 = 1)
end
assert NlaStrip.SIZE == 64

// ---- Portable Contracts ----

contract _bounce_out
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract _ease_in_base
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

// fcurve_ease(arg0=t_f64, arg1=interp, arg2=easing) -> ret0=eased_t_f64
contract fcurve_ease
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract _bezier_eval_1d
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _bezier_deriv_1d
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _eval_cubic_bezier
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract _hash_i64_to_f64
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract _noise_1d
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

contract _fcurve_eval_raw
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

// fcurve_eval(arg0=*FCurve, arg1=frame_f64) -> ret0=val_f64
contract fcurve_eval
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1280
    stack_net 0
end

// nla_eval_track(arg0=*NlaStrip strips, arg1=strip_count, arg2=frame_f64, arg3=base_val_f64) -> ret0=val_f64
contract nla_eval_track
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1600
    stack_net 0
end

// driver_eval(arg0=*tv.DriverInsn, arg1=insn_count, arg2=*u64 vars_f64, arg3=var_count)
//   -> (ret0=val_f64, ret1=REGI_OK | REGI_ERR_*)
contract driver_eval
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

region text

// ---- 1. Robert Penner Bounce-Out Helper ----
// _bounce_out(arg0=t_f64 in [0, 1]) -> ret0=f64
align 4
_bounce_out:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, align 16
            let tv0 @ abi.s0
            tv0 = a0

            a0 = tv0
            movi @a1, ANIM_F64_BOUNCE_T1
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                // n1 * t * t
                a0 = tv0
                a1 = tv0
                invoke fm.f64_mul
                a0 = r0
                movi @a1, ANIM_F64_BOUNCE_N1
                invoke fm.f64_mul
            else
                a0 = tv0
                movi @a1, ANIM_F64_BOUNCE_T2
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    a0 = tv0
                    movi @a1, ANIM_F64_BOUNCE_O1
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 = r0
                    movi @a1, ANIM_F64_BOUNCE_N1
                    invoke fm.f64_mul
                    a0 = r0
                    movi @a1, ANIM_F64_BOUNCE_C1
                    invoke fm.f64_add
                else
                    a0 = tv0
                    movi @a1, ANIM_F64_BOUNCE_T3
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        a0 = tv0
                        movi @a1, ANIM_F64_BOUNCE_O2
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = r0
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, ANIM_F64_BOUNCE_N1
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, ANIM_F64_BOUNCE_C2
                        invoke fm.f64_add
                    else
                        a0 = tv0
                        movi @a1, ANIM_F64_BOUNCE_O3
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = r0
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, ANIM_F64_BOUNCE_N1
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, ANIM_F64_BOUNCE_C3
                        invoke fm.f64_add
                    end
                end
            end
        end
        ret
    end

// ---- 2. Base Ease-In for INTERP_SINE..INTERP_ELASTIC on t in (0, 1) ----
// _ease_in_base(arg0=t_f64, arg1=interp) -> ret0=f64
align 4
_ease_in_base:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let tv0 @ abi.s0, itp @ abi.s1, tmp @ abi.s2
            tv0 = a0
            itp = a1

            if itp == INTERP_SINE then
                // 1 - cos((pi/2) * t)
                a0 = tv0
                movi @a1, ANIM_F64_HALF_PI
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_cos
                a1 = r0
                movi @a0, ANIM_F64_ONE
                invoke fm.f64_sub
            elseif itp == INTERP_QUAD then
                // t^2
                a0 = tv0
                a1 = tv0
                invoke fm.f64_mul
            elseif itp == INTERP_CUBIC then
                // t^3
                a0 = tv0
                a1 = tv0
                invoke fm.f64_mul
                a0 = r0
                a1 = tv0
                invoke fm.f64_mul
            elseif itp == INTERP_QUART then
                // t^4 = (t^2)^2
                a0 = tv0
                a1 = tv0
                invoke fm.f64_mul
                a0 = r0
                a1 = r0
                invoke fm.f64_mul
            elseif itp == INTERP_QUINT then
                // t^5 = (t^2)^2 * t
                a0 = tv0
                a1 = tv0
                invoke fm.f64_mul
                a0 = r0
                a1 = r0
                invoke fm.f64_mul
                a0 = r0
                a1 = tv0
                invoke fm.f64_mul
            elseif itp == INTERP_EXPO then
                // 2^(10*(t - 1)) = exp(10*ln(2)*(t - 1))
                a0 = tv0
                movi @a1, ANIM_F64_ONE
                invoke fm.f64_sub
                a0 = r0
                movi @a1, ANIM_F64_TEN_LN2
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_exp
            elseif itp == INTERP_CIRC then
                // 1 - sqrt(max(0, 1 - t^2))
                a0 = tv0
                a1 = tv0
                invoke fm.f64_mul
                a1 = r0
                movi @a0, ANIM_F64_ONE
                invoke fm.f64_sub
                a0 = r0
                a1 = 0
                invoke fm.f64_max
                a0 = r0
                invoke fm.f64_sqrt
                a1 = r0
                movi @a0, ANIM_F64_ONE
                invoke fm.f64_sub
            elseif itp == INTERP_BACK then
                // t^2 * ((s + 1) * t - s)
                a0 = tv0
                movi @a1, ANIM_F64_BACK_S1
                invoke fm.f64_mul
                a0 = r0
                movi @a1, ANIM_F64_BACK_S
                invoke fm.f64_sub
                tmp = r0
                a0 = tv0
                a1 = tv0
                invoke fm.f64_mul
                a0 = r0
                a1 = tmp
                invoke fm.f64_mul
            elseif itp == INTERP_BOUNCE then
                // 1 - _bounce_out(1 - t)
                movi @a0, ANIM_F64_ONE
                a1 = tv0
                invoke fm.f64_sub
                a0 = r0
                invoke _bounce_out
                a1 = r0
                movi @a0, ANIM_F64_ONE
                invoke fm.f64_sub
            elseif itp == INTERP_ELASTIC then
                // -exp(10*ln(2)*(t - 1)) * sin((t - 1.075) * (2*pi/0.3))
                a0 = tv0
                movi @a1, ANIM_F64_ONE
                invoke fm.f64_sub
                a0 = r0
                movi @a1, ANIM_F64_TEN_LN2
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_exp
                tmp = r0
                a0 = tv0
                movi @a1, ANIM_F64_ELAS_SHF
                invoke fm.f64_sub
                a0 = r0
                movi @a1, ANIM_F64_ELAS_FRQ
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_sin
                a0 = r0
                a1 = tmp
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_neg
            else
                r0 = tv0
            end
        end
        ret
    end

// ---- 3. Public Easing Dispatcher (all 13 interpolation modes x 4 easing modes) ----
// fcurve_ease(arg0=t_f64, arg1=interp, arg2=easing) -> ret0=eased_t_f64
align 4
fcurve_ease:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let tv0 @ abi.s0, itp @ abi.s1, eas @ abi.s2
            tv0 = a0
            itp = a1
            eas = a2

            // Exact endpoint clamping & CONSTANT special case
            if itp == INTERP_CONSTANT then
                a0 = tv0
                movi @a1, ANIM_F64_ONE
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    r0 = 0
                else
                    movi @r0, ANIM_F64_ONE
                end
            else
                a0 = tv0
                a1 = 0
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    r0 = 0
                else
                    a0 = tv0
                    movi @a1, ANIM_F64_ONE
                    invoke fm.f64_cmp_lt
                    if r0 == 0 then
                        movi @r0, ANIM_F64_ONE
                    elseif itp == INTERP_LINEAR then
                        r0 = tv0
                    elseif itp == INTERP_BEZIER then
                        // Standard smooth cubic Hermite S-curve: t*t*(3 - 2*t)
                        a0 = tv0
                        movi @a1, ANIM_F64_TWO
                        invoke fm.f64_mul
                        a1 = r0
                        movi @a0, ANIM_F64_THREE
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = tv0
                        invoke fm.f64_mul
                        a0 = r0
                        a1 = tv0
                        invoke fm.f64_mul
                    else
                        // Resolve EASE_AUTO (Blender convention: OUT for BACK/BOUNCE/ELASTIC, IN for SINE..CIRC)
                        if eas == EASE_AUTO then
                            if itp >=u INTERP_BACK then
                                eas = EASE_OUT
                            else
                                eas = EASE_IN
                            end
                        end

                        if eas == EASE_IN then
                            a0 = tv0
                            a1 = itp
                            invoke _ease_in_base
                        elseif eas == EASE_OUT then
                            // 1 - f_in(1 - t)
                            movi @a0, ANIM_F64_ONE
                            a1 = tv0
                            invoke fm.f64_sub
                            a0 = r0
                            a1 = itp
                            invoke _ease_in_base
                            a1 = r0
                            movi @a0, ANIM_F64_ONE
                            invoke fm.f64_sub
                        else
                            // EASE_IN_OUT
                            a0 = tv0
                            movi @a1, ANIM_F64_HALF
                            invoke fm.f64_cmp_lt
                            if r0 ~= 0 then
                                // 0.5 * f_in(2 * t)
                                a0 = tv0
                                movi @a1, ANIM_F64_TWO
                                invoke fm.f64_mul
                                a0 = r0
                                a1 = itp
                                invoke _ease_in_base
                                a0 = r0
                                movi @a1, ANIM_F64_HALF
                                invoke fm.f64_mul
                            else
                                // 1 - 0.5 * f_in(2 - 2 * t)
                                a0 = tv0
                                movi @a1, ANIM_F64_TWO
                                invoke fm.f64_mul
                                a1 = r0
                                movi @a0, ANIM_F64_TWO
                                invoke fm.f64_sub
                                a0 = r0
                                a1 = itp
                                invoke _ease_in_base
                                a0 = r0
                                movi @a1, ANIM_F64_HALF
                                invoke fm.f64_mul
                                a1 = r0
                                movi @a0, ANIM_F64_ONE
                                invoke fm.f64_sub
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// ---- 4. Exact Cubic Bezier 1D Evaluation, Derivative & Safeguarded Newton-Bisection ----

// _bezier_eval_1d(arg0=u, arg1=p0, arg2=p1, arg3=p2, arg4=p3) -> ret0=B(u)
align 4
_bezier_eval_1d:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(p0: u64, p1: u64, p2: u64, p3: u64, acc: u64), align 16
            let uv @ abi.s0, om @ abi.s1, u2 @ abi.s2, om2 @ abi.s3
            uv = a0
            mem64[stack + frame.p0] = a1
            mem64[stack + frame.p1] = a2
            mem64[stack + frame.p2] = a3
            mem64[stack + frame.p3] = a4

            movi @a0, ANIM_F64_ONE
            a1 = uv
            invoke fm.f64_sub
            om = r0

            a0 = uv
            a1 = uv
            invoke fm.f64_mul
            u2 = r0

            a0 = om
            a1 = om
            invoke fm.f64_mul
            om2 = r0

            // term0 = om^3 * p0
            a0 = om2
            a1 = om
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.p0]
            invoke fm.f64_mul
            mem64[stack + frame.acc] = r0

            // term1 = 3 * om^2 * u * p1
            a0 = om2
            a1 = uv
            invoke fm.f64_mul
            a0 = r0
            movi @a1, ANIM_F64_THREE
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.p1]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0

            // term2 = 3 * om * u^2 * p2
            a0 = om
            a1 = u2
            invoke fm.f64_mul
            a0 = r0
            movi @a1, ANIM_F64_THREE
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.p2]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0

            // term3 = u^3 * p3
            a0 = u2
            a1 = uv
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.p3]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
        end
        ret
    end

// _bezier_deriv_1d(arg0=u, arg1=p0, arg2=p1, arg3=p2, arg4=p3) -> ret0=B'(u)
align 4
_bezier_deriv_1d:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(p0: u64, p1: u64, p2: u64, p3: u64, acc: u64), align 16
            let uv @ abi.s0, om @ abi.s1, tmp @ abi.s2
            uv = a0
            mem64[stack + frame.p0] = a1
            mem64[stack + frame.p1] = a2
            mem64[stack + frame.p2] = a3
            mem64[stack + frame.p3] = a4

            movi @a0, ANIM_F64_ONE
            a1 = uv
            invoke fm.f64_sub
            om = r0

            // 3 * om^2 * (p1 - p0)
            a0 = mem64[stack + frame.p1]
            a1 = mem64[stack + frame.p0]
            invoke fm.f64_sub
            tmp = r0
            a0 = om
            a1 = om
            invoke fm.f64_mul
            a0 = r0
            movi @a1, ANIM_F64_THREE
            invoke fm.f64_mul
            a0 = r0
            a1 = tmp
            invoke fm.f64_mul
            mem64[stack + frame.acc] = r0

            // + 6 * om * u * (p2 - p1)
            a0 = mem64[stack + frame.p2]
            a1 = mem64[stack + frame.p1]
            invoke fm.f64_sub
            tmp = r0
            a0 = om
            a1 = uv
            invoke fm.f64_mul
            a0 = r0
            movi @a1, ANIM_F64_SIX
            invoke fm.f64_mul
            a0 = r0
            a1 = tmp
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0

            // + 3 * u^2 * (p3 - p2)
            a0 = mem64[stack + frame.p3]
            a1 = mem64[stack + frame.p2]
            invoke fm.f64_sub
            tmp = r0
            a0 = uv
            a1 = uv
            invoke fm.f64_mul
            a0 = r0
            movi @a1, ANIM_F64_THREE
            invoke fm.f64_mul
            a0 = r0
            a1 = tmp
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
        end
        ret
    end

// _eval_cubic_bezier(arg0=frame_f64, arg1=*Keyframe k0, arg2=*Keyframe k1) -> ret0=val_f64
align 4
_eval_cubic_bezier:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(x0: u64, x1: u64, x2: u64, x3: u64, lo: u64, hi: u64, errv: u64, unew: u64), align 16
            let frm @ abi.s0, kf0 @ abi.s1, kf1 @ abi.s2, uv @ abi.s3, iter @ abi.s4
            frm = a0
            kf0 = a1
            kf1 = a2

            a0 = mem64[kf0 + Keyframe.frame]
            mem64[stack + frame.x0] = a0
            a1 = mem64[kf1 + Keyframe.frame]
            mem64[stack + frame.x3] = a1

            // Clamp handles x1, x2 to [x0, x3] to guarantee monotonic X(u)
            a0 = mem64[kf0 + Keyframe.hr_x]
            a1 = mem64[stack + frame.x0]
            invoke fm.f64_max
            a0 = r0
            a1 = mem64[stack + frame.x3]
            invoke fm.f64_min
            mem64[stack + frame.x1] = r0

            a0 = mem64[kf1 + Keyframe.hl_x]
            a1 = mem64[stack + frame.x0]
            invoke fm.f64_max
            a0 = r0
            a1 = mem64[stack + frame.x3]
            invoke fm.f64_min
            mem64[stack + frame.x2] = r0

            // Initial guess u = (frm - x0) / (x3 - x0), bracket [0, 1]
            a0 = 0
            mem64[stack + frame.lo] = a0
            movi @a0, ANIM_F64_ONE
            mem64[stack + frame.hi] = a0

            a0 = frm
            a1 = mem64[stack + frame.x0]
            invoke fm.f64_sub
            uv = r0
            a0 = mem64[stack + frame.x3]
            a1 = mem64[stack + frame.x0]
            invoke fm.f64_sub
            a1 = r0
            a0 = uv
            invoke fm.f64_div
            uv = r0

            iter = 0
            while iter <u 24 do
                a0 = uv
                a1 = mem64[stack + frame.x0]
                a2 = mem64[stack + frame.x1]
                a3 = mem64[stack + frame.x2]
                a4 = mem64[stack + frame.x3]
                invoke _bezier_eval_1d
                a0 = r0
                a1 = frm
                invoke fm.f64_sub
                mem64[stack + frame.errv] = r0

                a0 = r0
                invoke fm.f64_abs
                a0 = r0
                movi @a1, ANIM_F64_EPS
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    break
                end

                // Update bracket [lo, hi]
                a0 = mem64[stack + frame.errv]
                a1 = 0
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    mem64[stack + frame.lo] = uv
                else
                    mem64[stack + frame.hi] = uv
                end

                // Compute derivative dx = B'(u)
                a0 = uv
                a1 = mem64[stack + frame.x0]
                a2 = mem64[stack + frame.x1]
                a3 = mem64[stack + frame.x2]
                a4 = mem64[stack + frame.x3]
                invoke _bezier_deriv_1d
                mem64[stack + frame.unew] = r0
                a0 = r0
                movi @a1, ANIM_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = mem64[stack + frame.errv]
                    a1 = mem64[stack + frame.unew]
                    invoke fm.f64_div
                    a1 = r0
                    a0 = uv
                    invoke fm.f64_sub
                    mem64[stack + frame.unew] = r0

                    // Accept Newton step only if strictly inside (lo, hi)
                    a0 = r0
                    a1 = mem64[stack + frame.lo]
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        a0 = mem64[stack + frame.unew]
                        a1 = mem64[stack + frame.hi]
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            uv = mem64[stack + frame.unew]
                        else
                            a0 = mem64[stack + frame.lo]
                            a1 = mem64[stack + frame.hi]
                            invoke fm.f64_add
                            a0 = r0
                            movi @a1, ANIM_F64_HALF
                            invoke fm.f64_mul
                            uv = r0
                        end
                    else
                        a0 = mem64[stack + frame.lo]
                        a1 = mem64[stack + frame.hi]
                        invoke fm.f64_add
                        a0 = r0
                        movi @a1, ANIM_F64_HALF
                        invoke fm.f64_mul
                        uv = r0
                    end
                else
                    a0 = mem64[stack + frame.lo]
                    a1 = mem64[stack + frame.hi]
                    invoke fm.f64_add
                    a0 = r0
                    movi @a1, ANIM_F64_HALF
                    invoke fm.f64_mul
                    uv = r0
                end

                iter += 1
            end

            // Evaluate Y(u)
            a0 = uv
            a1 = mem64[kf0 + Keyframe.value]
            a2 = mem64[kf0 + Keyframe.hr_y]
            a3 = mem64[kf1 + Keyframe.hl_y]
            a4 = mem64[kf1 + Keyframe.value]
            invoke _bezier_eval_1d
        end
        ret
    end

// ---- 5. Deterministic SplitMix64 1D Value Noise ----

// _hash_i64_to_f64(arg0=i64) -> ret0=f64 in [-1.0, 1.0)
align 4
_hash_i64_to_f64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        frame save abi.lr, align 16
            t0 = a0
            movi @t1, 0x9E3779B97F4A7C15
            t0 += t1

            t1 = t0
            t1 >>= 30
            t0 ^= t1
            movi @t1, 0xBF58476D1CE4E5B9
            t0 *= t1

            t1 = t0
            t1 >>= 27
            t0 ^= t1
            movi @t1, 0x94D049BB133111EB
            t0 *= t1

            t1 = t0
            t1 >>= 31
            t0 ^= t1

            // Top 53 bits -> non-negative i64 -> f64 in [0, 1) -> [-1, 1)
            t0 >>= 11
            a0 = t0
            invoke fm.i64_to_f64
            a0 = r0
            movi @a1, ANIM_F64_INV_2P53
            invoke fm.f64_mul
            a0 = r0
            movi @a1, ANIM_F64_TWO
            invoke fm.f64_mul
            a0 = r0
            movi @a1, ANIM_F64_ONE
            invoke fm.f64_sub
        end
        ret
    end

// _noise_1d(arg0=x_f64, arg1=seed_f64) -> ret0=f64 in [-1, 1]
align 4
_noise_1d:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(h0: u64, h1: u64), align 16
            let xv @ abi.s0, sdi @ abi.s1, ix @ abi.s2, frac @ abi.s3
            xv = a0
            a0 = a1
            invoke fm.f64_to_i64_trunc
            sdi = r0

            a0 = xv
            invoke fm.f64_floor
            frac = r0                           // temporarily holds floor(x)
            a0 = frac
            invoke fm.f64_to_i64_trunc
            ix = r0

            a0 = xv
            a1 = frac
            invoke fm.f64_sub
            frac = r0                           // frac = x - floor(x) in [0, 1)

            // h0 = hash(ix + seed), h1 = hash(ix + 1 + seed)
            a0 = ix
            a0 += sdi
            invoke _hash_i64_to_f64
            mem64[stack + frame.h0] = r0

            a0 = ix
            a0 += 1
            a0 += sdi
            invoke _hash_i64_to_f64
            mem64[stack + frame.h1] = r0

            // Smoothstep u = frac * frac * (3 - 2*frac)
            a0 = frac
            movi @a1, ANIM_F64_TWO
            invoke fm.f64_mul
            a1 = r0
            movi @a0, ANIM_F64_THREE
            invoke fm.f64_sub
            a0 = r0
            a1 = frac
            invoke fm.f64_mul
            a0 = r0
            a1 = frac
            invoke fm.f64_mul
            frac = r0

            // h0 + (h1 - h0) * u
            a0 = mem64[stack + frame.h1]
            a1 = mem64[stack + frame.h0]
            invoke fm.f64_sub
            a0 = r0
            a1 = frac
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.h0]
            invoke fm.f64_add
        end
        ret
    end

// ---- 6. Core Raw F-Curve Evaluation (Bracketing, Extrapolation, Bezier & All 13 Interps) ----
// _fcurve_eval_raw(arg0=*FCurve, arg1=frame_f64) -> ret0=val_f64
align 4
_fcurve_eval_raw:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(lo: u64, hi: u64, k0p: u64, k1p: u64, dx: u64, dy: u64), align 16
            let fc @ abi.s0, frm @ abi.s1, keys @ abi.s2, kcnt @ abi.s3, extr @ abi.s4
            fc = a0
            frm = a1

            if fc == 0 then
                r0 = 0
            else
                keys = mem64[fc + FCurve.keys_ptr]
                kcnt = mem32[fc + FCurve.key_count]
                extr = mem32[fc + FCurve.extrap]

                if kcnt == 0 then
                    r0 = mem64[fc + FCurve.default_val]
                elseif keys == 0 then
                    r0 = mem64[fc + FCurve.default_val]
                elseif kcnt == 1 then
                    r0 = mem64[keys + Keyframe.value]
                else
                    // Check before/at first keyframe
                    a0 = frm
                    a1 = mem64[keys + Keyframe.frame]
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        a0 = frm
                        a1 = mem64[keys + Keyframe.frame]
                        invoke fm.f64_cmp_lt
                        if r0 == 0 then
                            r0 = mem64[keys + Keyframe.value]
                        elseif extr == EXTRAP_LINEAR then
                            // Left linear extrapolation using handle if valid, else keys[1] - keys[0]
                            a0 = mem64[keys + Keyframe.frame]
                            a1 = mem64[keys + Keyframe.hl_x]
                            invoke fm.f64_sub
                            mem64[stack + frame.dx] = r0
                            t0 = mem16[keys + Keyframe.interp]
                            if t0 == INTERP_BEZIER then
                                a0 = r0
                                movi @a1, ANIM_F64_EPS
                                invoke fm.f64_cmp_gt
                            else
                                r0 = 0
                            end
                            if r0 ~= 0 then
                                a0 = mem64[keys + Keyframe.value]
                                a1 = mem64[keys + Keyframe.hl_y]
                                invoke fm.f64_sub
                                a0 = r0
                                a1 = mem64[stack + frame.dx]
                                invoke fm.f64_div
                                mem64[stack + frame.dy] = r0    // slope
                            else
                                a0 = mem64[keys + 64 + Keyframe.frame]
                                a1 = mem64[keys + Keyframe.frame]
                                invoke fm.f64_sub
                                mem64[stack + frame.dx] = r0
                                a0 = r0
                                movi @a1, ANIM_F64_EPS
                                invoke fm.f64_cmp_gt
                                if r0 ~= 0 then
                                    a0 = mem64[keys + 64 + Keyframe.value]
                                    a1 = mem64[keys + Keyframe.value]
                                    invoke fm.f64_sub
                                    a0 = r0
                                    a1 = mem64[stack + frame.dx]
                                    invoke fm.f64_div
                                    mem64[stack + frame.dy] = r0
                                else
                                    a0 = 0
                                    mem64[stack + frame.dy] = a0
                                end
                            end
                            // first.value + slope * (frm - first.frame)
                            a0 = frm
                            a1 = mem64[keys + Keyframe.frame]
                            invoke fm.f64_sub
                            a0 = r0
                            a1 = mem64[stack + frame.dy]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[keys + Keyframe.value]
                            invoke fm.f64_add
                        else
                            r0 = mem64[keys + Keyframe.value]
                        end
                    else
                        // Compute pointer to last keyframe: keys + (kcnt - 1) * 64
                        t0 = kcnt
                        t0 -= 1
                        t0 <<= 6
                        t0 += keys
                        mem64[stack + frame.k1p] = t0

                        // Check at/after last keyframe
                        a0 = frm
                        a1 = mem64[t0 + Keyframe.frame]
                        invoke fm.f64_cmp_lt
                        if r0 == 0 then
                            t0 = mem64[stack + frame.k1p]
                            a0 = frm
                            a1 = mem64[t0 + Keyframe.frame]
                            invoke fm.f64_cmp_gt
                            if r0 == 0 then
                                t0 = mem64[stack + frame.k1p]
                                r0 = mem64[t0 + Keyframe.value]
                            elseif extr == EXTRAP_LINEAR then
                                t0 = mem64[stack + frame.k1p]
                                a0 = mem64[t0 + Keyframe.hr_x]
                                a1 = mem64[t0 + Keyframe.frame]
                                invoke fm.f64_sub
                                mem64[stack + frame.dx] = r0
                                t0 = mem64[stack + frame.k1p]
                                t1 = mem16[t0 + Keyframe.interp]
                                if t1 == INTERP_BEZIER then
                                    a0 = r0
                                    movi @a1, ANIM_F64_EPS
                                    invoke fm.f64_cmp_gt
                                else
                                    r0 = 0
                                end
                                if r0 ~= 0 then
                                    t0 = mem64[stack + frame.k1p]
                                    a0 = mem64[t0 + Keyframe.hr_y]
                                    a1 = mem64[t0 + Keyframe.value]
                                    invoke fm.f64_sub
                                    a0 = r0
                                    a1 = mem64[stack + frame.dx]
                                    invoke fm.f64_div
                                    mem64[stack + frame.dy] = r0
                                else
                                    t0 = mem64[stack + frame.k1p]
                                    t1 = t0
                                    t1 -= 64                    // keys[kcnt - 2]
                                    mem64[stack + frame.k0p] = t1
                                    a0 = mem64[t0 + Keyframe.frame]
                                    a1 = mem64[t1 + Keyframe.frame]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.dx] = r0
                                    a0 = r0
                                    movi @a1, ANIM_F64_EPS
                                    invoke fm.f64_cmp_gt
                                    if r0 ~= 0 then
                                        t0 = mem64[stack + frame.k1p]
                                        t1 = mem64[stack + frame.k0p]
                                        a0 = mem64[t0 + Keyframe.value]
                                        a1 = mem64[t1 + Keyframe.value]
                                        invoke fm.f64_sub
                                        a0 = r0
                                        a1 = mem64[stack + frame.dx]
                                        invoke fm.f64_div
                                        mem64[stack + frame.dy] = r0
                                    else
                                        a0 = 0
                                        mem64[stack + frame.dy] = a0
                                    end
                                end
                                // last.value + slope * (frm - last.frame)
                                t0 = mem64[stack + frame.k1p]
                                a0 = frm
                                a1 = mem64[t0 + Keyframe.frame]
                                invoke fm.f64_sub
                                a0 = r0
                                a1 = mem64[stack + frame.dy]
                                invoke fm.f64_mul
                                t0 = mem64[stack + frame.k1p]
                                a0 = r0
                                a1 = mem64[t0 + Keyframe.value]
                                invoke fm.f64_add
                            else
                                t0 = mem64[stack + frame.k1p]
                                r0 = mem64[t0 + Keyframe.value]
                            end
                        else
                            // Binary search for bracketing segment [lo, lo + 1]:
                            // invariant: keys[lo].frame <= frm < keys[hi].frame
                            t0 = 0
                            mem64[stack + frame.lo] = t0
                            t0 = kcnt
                            t0 -= 1
                            mem64[stack + frame.hi] = t0
                            a0 = 1
                            t1 = mem64[stack + frame.hi]
                            while a0 <u t1 do
                                t0 = mem64[stack + frame.lo]
                                // mid = (lo + hi) >> 1
                                a0 = t0
                                a0 += t1
                                a0 >>= 1
                                mem64[stack + frame.k0p] = a0   // temp stash mid
                                a0 <<= 6
                                a0 += keys
                                a1 = mem64[a0 + Keyframe.frame]
                                a0 = frm
                                invoke fm.f64_cmp_lt
                                t0 = mem64[stack + frame.k0p]
                                if r0 ~= 0 then
                                    mem64[stack + frame.hi] = t0
                                else
                                    mem64[stack + frame.lo] = t0
                                end
                                a0 = mem64[stack + frame.lo]
                                a0 += 1
                                t1 = mem64[stack + frame.hi]
                            end

                            t0 = mem64[stack + frame.lo]
                            t0 <<= 6
                            t0 += keys
                            mem64[stack + frame.k0p] = t0
                            t1 = t0
                            t1 += 64
                            mem64[stack + frame.k1p] = t1

                            // Exact keyframe hit check
                            a0 = frm
                            a1 = mem64[t0 + Keyframe.frame]
                            invoke fm.f64_cmp_eq
                            if r0 ~= 0 then
                                t0 = mem64[stack + frame.k0p]
                                r0 = mem64[t0 + Keyframe.value]
                            else
                                t0 = mem64[stack + frame.k0p]
                                t1 = mem64[stack + frame.k1p]
                                a0 = mem64[t1 + Keyframe.frame]
                                a1 = mem64[t0 + Keyframe.frame]
                                invoke fm.f64_sub
                                mem64[stack + frame.dx] = r0

                                a0 = r0
                                movi @a1, ANIM_F64_EPS
                                invoke fm.f64_cmp_le
                                if r0 ~= 0 then
                                    t0 = mem64[stack + frame.k0p]
                                    r0 = mem64[t0 + Keyframe.value]
                                else
                                    t0 = mem64[stack + frame.k0p]
                                    t1 = mem16[t0 + Keyframe.interp]
                                    if t1 == INTERP_CONSTANT then
                                        r0 = mem64[t0 + Keyframe.value]
                                    elseif t1 == INTERP_BEZIER then
                                        a0 = frm
                                        a1 = t0
                                        a2 = mem64[stack + frame.k1p]
                                        invoke _eval_cubic_bezier
                                    else
                                        // t = (frm - k0.frame) / dx
                                        a0 = frm
                                        a1 = mem64[t0 + Keyframe.frame]
                                        invoke fm.f64_sub
                                        a0 = r0
                                        a1 = mem64[stack + frame.dx]
                                        invoke fm.f64_div
                                        a0 = r0
                                        t0 = mem64[stack + frame.k0p]
                                        a1 = mem16[t0 + Keyframe.interp]
                                        a2 = mem16[t0 + Keyframe.easing]
                                        invoke fcurve_ease
                                        mem64[stack + frame.dx] = r0    // reuse dx slot for eased_t

                                        t0 = mem64[stack + frame.k0p]
                                        t1 = mem64[stack + frame.k1p]
                                        a0 = mem64[t1 + Keyframe.value]
                                        a1 = mem64[t0 + Keyframe.value]
                                        invoke fm.f64_sub
                                        a0 = r0
                                        a1 = mem64[stack + frame.dx]
                                        invoke fm.f64_mul
                                        t0 = mem64[stack + frame.k0p]
                                        a0 = r0
                                        a1 = mem64[t0 + Keyframe.value]
                                        invoke fm.f64_add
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

// ---- 7. Public F-Curve Evaluator with Pre-Time & Post-Value F-Modifiers ----
// fcurve_eval(arg0=*FCurve, arg1=frame_f64) -> ret0=val_f64
align 4
fcurve_eval:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(mods: u64, mcnt: u64, val: u64, mp: u64, tmp0: u64, tmp1: u64, tmp2: u64), align 16
            let fc @ abi.s0, frm @ abi.s1, i @ abi.s2, kind @ abi.s3, flg @ abi.s4
            fc = a0
            frm = a1

            if fc == 0 then
                r0 = 0
            else
                t0 = mem64[fc + FCurve.mods_ptr]
                mem64[stack + frame.mods] = t0
                t1 = mem32[fc + FCurve.mod_count]
                mem64[stack + frame.mcnt] = t1

                // Pass 1: Pre-Time F-Modifiers (FMOD_STEPPED, FMOD_CYCLES)
                if t0 ~= 0 then
                    i = 0
                    t1 = mem64[stack + frame.mcnt]
                    while i <u t1 do
                        // mp = mods + i * 48 (i*16 + i*32)
                        t0 = i
                        t0 <<= 4
                        t1 = i
                        t1 <<= 5
                        t0 += t1
                        t1 = mem64[stack + frame.mods]
                        t0 += t1
                        mem64[stack + frame.mp] = t0

                        kind = mem32[t0 + FMod.kind]
                        if kind == FMOD_STEPPED then
                            // frame = floor((frame - off) / step) * step + off
                            a0 = mem64[t0 + FMod.p0]            // step
                            a1 = 0
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                t0 = mem64[stack + frame.mp]
                                a0 = frm
                                a1 = mem64[t0 + FMod.p1]        // offset
                                invoke fm.f64_sub
                                t0 = mem64[stack + frame.mp]
                                a0 = r0
                                a1 = mem64[t0 + FMod.p0]        // step
                                invoke fm.f64_div
                                a0 = r0
                                invoke fm.f64_floor
                                t0 = mem64[stack + frame.mp]
                                a0 = r0
                                a1 = mem64[t0 + FMod.p0]
                                invoke fm.f64_mul
                                t0 = mem64[stack + frame.mp]
                                a0 = r0
                                a1 = mem64[t0 + FMod.p1]
                                invoke fm.f64_add
                                frm = r0
                            end
                        elseif kind == FMOD_CYCLES then
                            // Wrap frame into [t_start, t_end]
                            a0 = mem64[t0 + FMod.p0]
                            a1 = mem64[t0 + FMod.p1]
                            mem64[stack + frame.tmp0] = a0
                            mem64[stack + frame.tmp1] = a1

                            // If p1 <= p0, derive [keys[0].frame, keys[n-1].frame]
                            a0 = mem64[stack + frame.tmp1]
                            a1 = mem64[stack + frame.tmp0]
                            invoke fm.f64_cmp_le
                            if r0 ~= 0 then
                                t0 = mem64[fc + FCurve.keys_ptr]
                                t1 = mem32[fc + FCurve.key_count]
                                if t0 ~= 0 then
                                    if t1 >=u 2 then
                                        a0 = mem64[t0 + Keyframe.frame]
                                        mem64[stack + frame.tmp0] = a0
                                        t1 -= 1
                                        t1 <<= 6
                                        t1 += t0
                                        a1 = mem64[t1 + Keyframe.frame]
                                        mem64[stack + frame.tmp1] = a1
                                    end
                                end
                            end

                            // span = t_end - t_start
                            a0 = mem64[stack + frame.tmp1]
                            a1 = mem64[stack + frame.tmp0]
                            invoke fm.f64_sub
                            mem64[stack + frame.tmp2] = r0
                            a0 = r0
                            movi @a1, ANIM_F64_EPS
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                // Wrap if frm < t_start or frm > t_end
                                a0 = frm
                                a1 = mem64[stack + frame.tmp0]
                                invoke fm.f64_cmp_lt
                                if r0 == 0 then
                                    a0 = frm
                                    a1 = mem64[stack + frame.tmp1]
                                    invoke fm.f64_cmp_gt
                                end
                                if r0 ~= 0 then
                                    a0 = frm
                                    a1 = mem64[stack + frame.tmp0]
                                    invoke fm.f64_sub
                                    a0 = r0
                                    a1 = mem64[stack + frame.tmp2]
                                    invoke fm.f64_div
                                    a0 = r0
                                    invoke fm.f64_floor
                                    a0 = r0
                                    a1 = mem64[stack + frame.tmp2]
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = frm
                                    invoke fm.f64_sub
                                    frm = r0
                                end
                            end
                        end

                        i += 1
                        t1 = mem64[stack + frame.mcnt]
                    end
                end

                // Core curve evaluation at effective frame
                a0 = fc
                a1 = frm
                invoke _fcurve_eval_raw
                mem64[stack + frame.val] = r0

                // Pass 2: Post-Value F-Modifiers
                t0 = mem64[stack + frame.mods]
                if t0 ~= 0 then
                    i = 0
                    t1 = mem64[stack + frame.mcnt]
                    while i <u t1 do
                        t0 = i
                        t0 <<= 4
                        t1 = i
                        t1 <<= 5
                        t0 += t1
                        t1 = mem64[stack + frame.mods]
                        t0 += t1
                        mem64[stack + frame.mp] = t0

                        kind = mem32[t0 + FMod.kind]
                        flg = mem32[t0 + FMod.flags]

                        if kind == FMOD_GENERATOR then
                            // poly = p0 + p1*frm + p2*frm^2
                            a0 = frm
                            a1 = frm
                            invoke fm.f64_mul
                            t0 = mem64[stack + frame.mp]
                            a0 = r0
                            a1 = mem64[t0 + FMod.p2]
                            invoke fm.f64_mul
                            mem64[stack + frame.tmp0] = r0

                            t0 = mem64[stack + frame.mp]
                            a0 = frm
                            a1 = mem64[t0 + FMod.p1]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.tmp0]
                            invoke fm.f64_add
                            t0 = mem64[stack + frame.mp]
                            a0 = r0
                            a1 = mem64[t0 + FMod.p0]
                            invoke fm.f64_add

                            t1 = flg
                            t1 &= FMOD_FLAG_REPLACE
                            if t1 ~= 0 then
                                mem64[stack + frame.val] = r0
                            else
                                a0 = r0
                                a1 = mem64[stack + frame.val]
                                invoke fm.f64_add
                                mem64[stack + frame.val] = r0
                            end
                        elseif kind == FMOD_FNGENERATOR then
                            // fn = p0 * sin(p1 * frm + p2) + p3
                            a0 = frm
                            a1 = mem64[t0 + FMod.p1]
                            invoke fm.f64_mul
                            t0 = mem64[stack + frame.mp]
                            a0 = r0
                            a1 = mem64[t0 + FMod.p2]
                            invoke fm.f64_add
                            a0 = r0
                            invoke fm.f64_sin
                            t0 = mem64[stack + frame.mp]
                            a0 = r0
                            a1 = mem64[t0 + FMod.p0]
                            invoke fm.f64_mul
                            t0 = mem64[stack + frame.mp]
                            a0 = r0
                            a1 = mem64[t0 + FMod.p3]
                            invoke fm.f64_add

                            t1 = flg
                            t1 &= FMOD_FLAG_REPLACE
                            if t1 ~= 0 then
                                mem64[stack + frame.val] = r0
                            else
                                a0 = r0
                                a1 = mem64[stack + frame.val]
                                invoke fm.f64_add
                                mem64[stack + frame.val] = r0
                            end
                        elseif kind == FMOD_ENVELOPE then
                            // out = p0 + (val - p0) * scale (p1, default 1.0), clamped to [p2, p3] if p3 > p2
                            a0 = mem64[t0 + FMod.p1]
                            mem64[stack + frame.tmp0] = a0
                            a1 = 0
                            invoke fm.f64_cmp_eq
                            if r0 ~= 0 then
                                movi @a0, ANIM_F64_ONE
                                mem64[stack + frame.tmp0] = a0
                            end
                            t0 = mem64[stack + frame.mp]
                            a0 = mem64[stack + frame.val]
                            a1 = mem64[t0 + FMod.p0]
                            invoke fm.f64_sub
                            a0 = r0
                            a1 = mem64[stack + frame.tmp0]
                            invoke fm.f64_mul
                            t0 = mem64[stack + frame.mp]
                            a0 = r0
                            a1 = mem64[t0 + FMod.p0]
                            invoke fm.f64_add
                            mem64[stack + frame.val] = r0

                            t0 = mem64[stack + frame.mp]
                            a0 = mem64[t0 + FMod.p3]
                            a1 = mem64[t0 + FMod.p2]
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                t0 = mem64[stack + frame.mp]
                                a0 = mem64[stack + frame.val]
                                a1 = mem64[t0 + FMod.p2]
                                invoke fm.f64_max
                                t0 = mem64[stack + frame.mp]
                                a0 = r0
                                a1 = mem64[t0 + FMod.p3]
                                invoke fm.f64_min
                                mem64[stack + frame.val] = r0
                            end
                        elseif kind == FMOD_NOISE then
                            // val += strength * _noise_1d(frm * scale + phase, seed)
                            a0 = mem64[t0 + FMod.p0]            // scale
                            mem64[stack + frame.tmp0] = a0
                            a1 = 0
                            invoke fm.f64_cmp_eq
                            if r0 ~= 0 then
                                movi @a0, ANIM_F64_ONE
                                mem64[stack + frame.tmp0] = a0
                            end
                            t0 = mem64[stack + frame.mp]
                            a0 = mem64[t0 + FMod.p1]            // strength
                            mem64[stack + frame.tmp1] = a0
                            a1 = 0
                            invoke fm.f64_cmp_eq
                            if r0 ~= 0 then
                                movi @a0, ANIM_F64_ONE
                                mem64[stack + frame.tmp1] = a0
                            end
                            a0 = frm
                            a1 = mem64[stack + frame.tmp0]
                            invoke fm.f64_mul
                            t0 = mem64[stack + frame.mp]
                            a0 = r0
                            a1 = mem64[t0 + FMod.p2]            // phase
                            invoke fm.f64_add
                            t0 = mem64[stack + frame.mp]
                            a0 = r0
                            a1 = mem64[t0 + FMod.p3]            // seed
                            invoke _noise_1d
                            a0 = r0
                            a1 = mem64[stack + frame.tmp1]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.val]
                            invoke fm.f64_add
                            mem64[stack + frame.val] = r0
                        elseif kind == FMOD_LIMITS then
                            // clamp val to [p0, p1] (flags: 0=both, 1=min only, 2=max only)
                            if flg == 1 then
                                a0 = mem64[stack + frame.val]
                                a1 = mem64[t0 + FMod.p0]
                                invoke fm.f64_max
                                mem64[stack + frame.val] = r0
                            elseif flg == 2 then
                                a0 = mem64[stack + frame.val]
                                a1 = mem64[t0 + FMod.p1]
                                invoke fm.f64_min
                                mem64[stack + frame.val] = r0
                            else
                                a0 = mem64[stack + frame.val]
                                a1 = mem64[t0 + FMod.p0]
                                invoke fm.f64_max
                                t0 = mem64[stack + frame.mp]
                                a0 = r0
                                a1 = mem64[t0 + FMod.p1]
                                invoke fm.f64_min
                                mem64[stack + frame.val] = r0
                            end
                        elseif kind == FMOD_SMOOTH then
                            // 3-tap temporal smoothing: avg = 0.25*raw(f-r) + 0.5*val + 0.25*raw(f+r)
                            a0 = mem64[t0 + FMod.p0]            // radius
                            mem64[stack + frame.tmp0] = a0
                            a1 = 0
                            invoke fm.f64_cmp_le
                            if r0 ~= 0 then
                                movi @a0, ANIM_F64_ONE
                                mem64[stack + frame.tmp0] = a0
                            end
                            t0 = mem64[stack + frame.mp]
                            a0 = mem64[t0 + FMod.p1]            // factor
                            mem64[stack + frame.tmp1] = a0
                            a1 = 0
                            invoke fm.f64_cmp_le
                            if r0 ~= 0 then
                                movi @a0, ANIM_F64_HALF
                                mem64[stack + frame.tmp1] = a0
                            end

                            // v_prev = raw(frm - radius)
                            a0 = frm
                            a1 = mem64[stack + frame.tmp0]
                            invoke fm.f64_sub
                            a1 = r0
                            a0 = fc
                            invoke _fcurve_eval_raw
                            mem64[stack + frame.tmp2] = r0

                            // v_next = raw(frm + radius)
                            a0 = frm
                            a1 = mem64[stack + frame.tmp0]
                            invoke fm.f64_add
                            a1 = r0
                            a0 = fc
                            invoke _fcurve_eval_raw
                            a0 = r0
                            a1 = mem64[stack + frame.tmp2]
                            invoke fm.f64_add
                            a0 = r0
                            movi @a1, ANIM_F64_QUARTER
                            invoke fm.f64_mul
                            mem64[stack + frame.tmp2] = r0      // 0.25 * (v_prev + v_next)

                            a0 = mem64[stack + frame.val]
                            movi @a1, ANIM_F64_HALF
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.tmp2]
                            invoke fm.f64_add                   // avg
                            a0 = r0
                            a1 = mem64[stack + frame.val]
                            invoke fm.f64_sub                   // avg - val
                            a0 = r0
                            a1 = mem64[stack + frame.tmp1]      // factor
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.val]
                            invoke fm.f64_add
                            mem64[stack + frame.val] = r0
                        end

                        i += 1
                        t1 = mem64[stack + frame.mcnt]
                    end
                end

                r0 = mem64[stack + frame.val]
            end
        end
        ret
    end

// ---- 8. NLA Track Evaluator (Time Scaling, Repeat Wrap & REPLACE/ADD/SUB/MUL Blending) ----
// Note on strip.scale (Blender NLA convention): local_frame = offset + dt / scale (default scale = 1.0).
// nla_eval_track(arg0=*NlaStrip strips, arg1=strip_count, arg2=frame_f64, arg3=base_val_f64) -> ret0=val_f64
align 4
nla_eval_track:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(stp: u64, dt: u64, dur: u64, cyc: u64, sc: u64, sval: u64), align 16
            let strips @ abi.s0, scnt @ abi.s1, frm @ abi.s2, acc @ abi.s3, i @ abi.s4
            strips = a0
            scnt = a1
            frm = a2
            acc = a3

            if strips ~= 0 then
                i = 0
                while i <u scnt do
                    t0 = i
                    t0 <<= 6                            // * 64 B (NlaStrip.SIZE)
                    t0 += strips
                    mem64[stack + frame.stp] = t0

                    t1 = mem32[t0 + NlaStrip.flags]
                    t1 &= NLA_FLAG_MUTED
                    a0 = mem64[t0 + NlaStrip.curve_ptr]
                    if t1 == 0 then
                        if a0 ~= 0 then
                            // Active window check: frame_start <= frm <= frame_end
                            a0 = frm
                            a1 = mem64[t0 + NlaStrip.frame_start]
                            invoke fm.f64_cmp_lt
                            if r0 == 0 then
                                t0 = mem64[stack + frame.stp]
                                a0 = frm
                                a1 = mem64[t0 + NlaStrip.frame_end]
                                invoke fm.f64_cmp_le
                                if r0 ~= 0 then
                                    // dt = frm - frame_start
                                    t0 = mem64[stack + frame.stp]
                                    a0 = frm
                                    a1 = mem64[t0 + NlaStrip.frame_start]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.dt] = r0

                                    // Repeat wrap if repeat_cnt > 1
                                    t0 = mem64[stack + frame.stp]
                                    t1 = mem64[t0 + NlaStrip.repeat_cnt]
                                    if t1 >u 1 then
                                        a0 = mem64[t0 + NlaStrip.frame_end]
                                        a1 = mem64[t0 + NlaStrip.frame_start]
                                        invoke fm.f64_sub
                                        mem64[stack + frame.dur] = r0
                                        a0 = r0
                                        movi @a1, ANIM_F64_EPS
                                        invoke fm.f64_cmp_gt
                                        if r0 ~= 0 then
                                            t0 = mem64[stack + frame.stp]
                                            a0 = mem64[t0 + NlaStrip.repeat_cnt]
                                            invoke fm.i64_to_f64
                                            a1 = r0
                                            a0 = mem64[stack + frame.dur]
                                            invoke fm.f64_div
                                            mem64[stack + frame.cyc] = r0       // cycle_dur = dur / repeat_cnt

                                            a1 = r0
                                            a0 = mem64[stack + frame.dt]
                                            invoke fm.f64_cmp_lt
                                            if r0 == 0 then
                                                a0 = mem64[stack + frame.dt]
                                                a1 = mem64[stack + frame.cyc]
                                                invoke fm.f64_div
                                                a0 = r0
                                                invoke fm.f64_floor
                                                a0 = r0
                                                a1 = mem64[stack + frame.cyc]
                                                invoke fm.f64_mul
                                                a1 = r0
                                                a0 = mem64[stack + frame.dt]
                                                invoke fm.f64_sub
                                                mem64[stack + frame.dt] = r0
                                            end
                                        end
                                    end

                                    // Time scaling: local_frame = offset + dt / scale (default scale = 1.0)
                                    t0 = mem64[stack + frame.stp]
                                    a0 = mem64[t0 + NlaStrip.scale]
                                    mem64[stack + frame.sc] = a0
                                    a1 = 0
                                    invoke fm.f64_cmp_le
                                    if r0 ~= 0 then
                                        movi @a0, ANIM_F64_ONE
                                        mem64[stack + frame.sc] = a0
                                    end
                                    a0 = mem64[stack + frame.dt]
                                    a1 = mem64[stack + frame.sc]
                                    invoke fm.f64_div
                                    t0 = mem64[stack + frame.stp]
                                    a0 = r0
                                    a1 = mem64[t0 + NlaStrip.offset]
                                    invoke fm.f64_add

                                    // Evaluate strip F-Curve
                                    a1 = r0
                                    t0 = mem64[stack + frame.stp]
                                    a0 = mem64[t0 + NlaStrip.curve_ptr]
                                    invoke fcurve_eval
                                    mem64[stack + frame.sval] = r0

                                    // Blend into acc by influence & blend_mode
                                    t0 = mem64[stack + frame.stp]
                                    t1 = mem32[t0 + NlaStrip.blend_mode]
                                    if t1 == NLA_BLEND_REPLACE then
                                        // acc = acc + influence * (sval - acc)
                                        a0 = mem64[stack + frame.sval]
                                        a1 = acc
                                        invoke fm.f64_sub
                                        t0 = mem64[stack + frame.stp]
                                        a0 = r0
                                        a1 = mem64[t0 + NlaStrip.influence]
                                        invoke fm.f64_mul
                                        a0 = r0
                                        a1 = acc
                                        invoke fm.f64_add
                                        acc = r0
                                    elseif t1 == NLA_BLEND_ADD then
                                        // acc = acc + influence * sval
                                        a0 = mem64[stack + frame.sval]
                                        a1 = mem64[t0 + NlaStrip.influence]
                                        invoke fm.f64_mul
                                        a0 = r0
                                        a1 = acc
                                        invoke fm.f64_add
                                        acc = r0
                                    elseif t1 == NLA_BLEND_SUB then
                                        // acc = acc - influence * sval
                                        a0 = mem64[stack + frame.sval]
                                        a1 = mem64[t0 + NlaStrip.influence]
                                        invoke fm.f64_mul
                                        a1 = r0
                                        a0 = acc
                                        invoke fm.f64_sub
                                        acc = r0
                                    elseif t1 == NLA_BLEND_MUL then
                                        // acc = acc * (1.0 + influence * (sval - 1.0))
                                        a0 = mem64[stack + frame.sval]
                                        movi @a1, ANIM_F64_ONE
                                        invoke fm.f64_sub
                                        t0 = mem64[stack + frame.stp]
                                        a0 = r0
                                        a1 = mem64[t0 + NlaStrip.influence]
                                        invoke fm.f64_mul
                                        a0 = r0
                                        movi @a1, ANIM_F64_ONE
                                        invoke fm.f64_add
                                        a1 = r0
                                        a0 = acc
                                        invoke fm.f64_mul
                                        acc = r0
                                    end
                                end
                            end
                        end
                    end

                    i += 1
                end
            end

            r0 = acc
        end
        ret
    end

// ---- 9. W^X Verified Driver VM Evaluator ----
// Statically verifies bytecode via tv.tape_verify_driver before executing all 12 tv.DRV_OP_* opcodes.
// driver_eval(arg0=*tv.DriverInsn, arg1=insn_count, arg2=*u64 vars_f64, arg3=var_count)
//   -> (ret0=val_f64, ret1=REGI_OK | REGI_ERR_*)
align 4
driver_eval:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(estack: u64[16], vcnt: u64, ip: u64, op_lo: u64, op_hi: u64), align 16
            let insns @ abi.s0, n @ abi.s1, vars @ abi.s2, depth @ abi.s3, i @ abi.s4
            insns = a0
            n = a1
            vars = a2
            mem64[stack + frame.vcnt] = a3

            // Static W^X bytecode verification BEFORE execution
            a0 = insns
            a1 = n
            a2 = a3
            invoke tv.tape_verify_driver
            if r0 ~= abi0.REGI_OK then
                t0 = r0
                r0 = 0
                r1 = t0
            else
                t0 = 0
                t1 = mem64[stack + frame.vcnt]
                if t1 ~= 0 then
                    if vars == 0 then
                        t0 = 1
                    end
                end

                if t0 ~= 0 then
                    r0 = 0
                    r1 = abi0.REGI_ERR_INVAL
                else
                    depth = 0
                    i = 0
                    while i <u n do
                        t0 = i
                        t0 <<= 4                        // * 16 B (tv.DriverInsn.SIZE)
                        t0 += insns
                        mem64[stack + frame.ip] = t0
                        t1 = mem32[t0 + tv.DriverInsn.opcode]

                        if t1 == tv.DRV_OP_CONST then
                            a0 = mem64[t0 + tv.DriverInsn.imm]
                            a1 = depth
                            a1 <<= 3
                            addr_stack @a2, frame.estack
                            mem64[a2 + a1] = a0
                            depth += 1
                        elseif t1 == tv.DRV_OP_VAR then
                            a0 = mem32[t0 + tv.DriverInsn.arg]
                            a0 <<= 3
                            a0 += vars
                            a0 = mem64[a0]
                            a1 = depth
                            a1 <<= 3
                            addr_stack @a2, frame.estack
                            mem64[a2 + a1] = a0
                            depth += 1
                        elseif t1 <=u tv.DRV_OP_MAX then
                            // Binary ops: pop b (depth-1), pop a (depth-2), push result at depth-2
                            depth -= 2
                            a2 = depth
                            a2 <<= 3
                            addr_stack @a3, frame.estack
                            a3 += a2
                            a0 = mem64[a3]
                            a1 = mem64[a3 + 8]
                            if t1 == tv.DRV_OP_ADD then
                                invoke fm.f64_add
                            elseif t1 == tv.DRV_OP_SUB then
                                invoke fm.f64_sub
                            elseif t1 == tv.DRV_OP_MUL then
                                invoke fm.f64_mul
                            elseif t1 == tv.DRV_OP_DIV then
                                // Deterministic zero-division guard -> 0.0
                                t0 = a1
                                movi @a2, fm.F64_ABS_MASK
                                t0 &= a2
                                if t0 == 0 then
                                    r0 = 0
                                else
                                    invoke fm.f64_div
                                end
                            elseif t1 == tv.DRV_OP_MIN then
                                invoke fm.f64_min
                            else
                                invoke fm.f64_max
                            end
                            t0 = r0
                            a1 = depth
                            a1 <<= 3
                            addr_stack @a2, frame.estack
                            mem64[a2 + a1] = t0
                            depth += 1
                        elseif t1 <=u tv.DRV_OP_ABS then
                            // Unary ops: replace top (depth-1)
                            depth -= 1
                            a2 = depth
                            a2 <<= 3
                            addr_stack @a3, frame.estack
                            a0 = mem64[a3 + a2]
                            if t1 == tv.DRV_OP_SIN then
                                invoke fm.f64_sin
                            elseif t1 == tv.DRV_OP_COS then
                                invoke fm.f64_cos
                            else
                                invoke fm.f64_abs
                            end
                            t0 = r0
                            a1 = depth
                            a1 <<= 3
                            addr_stack @a2, frame.estack
                            mem64[a2 + a1] = t0
                            depth += 1
                        else
                            // DRV_OP_CLAMP: pop hi (depth-1), lo (depth-2), x (depth-3)
                            depth -= 3
                            a2 = depth
                            a2 <<= 3
                            addr_stack @a3, frame.estack
                            a3 += a2
                            a0 = mem64[a3]              // x
                            a1 = mem64[a3 + 8]          // lo
                            t0 = mem64[a3 + 16]         // hi
                            mem64[stack + frame.op_hi] = t0
                            invoke fm.f64_max
                            a0 = r0
                            a1 = mem64[stack + frame.op_hi]
                            invoke fm.f64_min
                            t0 = r0
                            a1 = depth
                            a1 <<= 3
                            addr_stack @a2, frame.estack
                            mem64[a2 + a1] = t0
                            depth += 1
                        end

                        i += 1
                    end

                    addr_stack @a2, frame.estack
                    r0 = mem64[a2]
                    r1 = abi0.REGI_OK
                end
            end
        end
        ret
    end

end
