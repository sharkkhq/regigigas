// tests/test_animation.asm — Dual-Arch Verification of M6c Animation System:
//   1. All 13 Interpolation Modes & 4 Easings (exact boundary/midpoint values + Cubic Bezier handles)
//   2. Extrapolation (EXTRAP_CONSTANT & EXTRAP_LINEAR)
//   3. All 8 F-Modifiers (CYCLES, LIMITS, STEPPED, GENERATOR, FNGENERATOR, ENVELOPE, NOISE, SMOOTH)
//   4. NLA Track Blending (REPLACE + ADD with influence=0.5, SUB, MUL, repeat_cnt)
//   5. W^X Verified Driver VM coupled to F-Curve output across a deterministic 240-frame loop

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_f64.asm" as math
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/anim/animation.asm" as anim

// ---- Test f64 Constants ----
T_F64_0          = 0x0000000000000000   // 0.0
T_F64_003125     = 0x3FA0000000000000   // 0.03125
T_F64_00625      = 0x3FB0000000000000   // 0.0625
T_F64_0125       = 0x3FC0000000000000   // 0.125
T_F64_025        = 0x3FD0000000000000   // 0.25
T_F64_05         = 0x3FE0000000000000   // 0.5
T_F64_075        = 0x3FE8000000000000   // 0.75
T_F64_1          = 0x3FF0000000000000   // 1.0
T_F64_2          = 0x4000000000000000   // 2.0
T_F64_3          = 0x4008000000000000   // 3.0
T_F64_5          = 0x4014000000000000   // 5.0
T_F64_8          = 0x4020000000000000   // 8.0
T_F64_10         = 0x4024000000000000   // 10.0
T_F64_15         = 0x402E000000000000   // 15.0
T_F64_20         = 0x4034000000000000   // 20.0
T_F64_25         = 0x4039000000000000   // 25.0
T_F64_40         = 0x4044000000000000   // 40.0
T_F64_50         = 0x4049000000000000   // 50.0
T_F64_60         = 0x404E000000000000   // 60.0
T_F64_65         = 0x4050400000000000   // 65.0
T_F64_80         = 0x4054000000000000   // 80.0
T_F64_87_5       = 0x4055E00000000000   // 87.5
T_F64_90         = 0x4056800000000000   // 90.0
T_F64_100        = 0x4059000000000000   // 100.0
T_F64_150        = 0x4062C00000000000   // 150.0
T_F64_SINE_05    = 0x3FD2BEC333018866   // 1 - cos(pi/4)
T_F64_CIRC_05    = 0x3FC126145E9ECD58   // 1 - sqrt(0.75)
T_F64_BACK_05    = 0x3FF167357E670E2C   // 1.0876975
T_F64_BOUNCE_05  = 0x3FE8800000000000   // 0.765625
T_F64_ELASTIC_05 = 0x3FF0400000000000   // 1.015625
T_F64_TOL        = 0x3EB0C6F7A0B5ED8D   // 1e-6
T_F64_SUM_240    = 0x40D62B0000000000   // 22700.0

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

// near_f64(arg0=got, arg1=want, arg2=tol) -> ret0=1 if |got - want| <= tol else 0
contract near_f64
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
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
near_f64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, align 16
            let tol @ abi.s0
            tol = a2
            invoke fm.f64_sub
            a0 = r0
            invoke fm.f64_abs
            a0 = r0
            a1 = tol
            invoke fm.f64_cmp_le
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(keys: u8[192], keys2: u8[128], fc: u8[48], fc2: u8[48], fmod: u8[48], strips: u8[128], drv: u8[128], vars: u64[2], acc: u64, tmp: u64), align 16
            let fail @ abi.s0, idx @ abi.s1, kp @ abi.s2, fcp @ abi.s3, mp @ abi.s4
            fail = 0

            // =========================================================================
            // TEST 1: All 13 Interpolation Modes (t=0 -> 0, t=1 -> 1) & Exact Midpoints
            // =========================================================================
            idx = 0
            while idx <=u anim.INTERP_ELASTIC do
                // t = 0.0 -> 0.0
                a0 = 0
                a1 = idx
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                if r0 ~= 0 then
                    fail = 1
                    break
                end

                // t = 1.0 -> 1.0
                movi @a0, T_F64_1
                a1 = idx
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                movi @t0, T_F64_1
                if r0 ~= t0 then
                    fail = 2
                    break
                end
                idx += 1
            end

            // CONSTANT(0.5) == 0.0
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_CONSTANT
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                if r0 ~= 0 then
                    fail = 3
                end
            end

            // LINEAR(0.5) == 0.5
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_LINEAR
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                movi @t0, T_F64_05
                if r0 ~= t0 then
                    fail = 4
                end
            end

            // BEZIER(0.5) == 0.5
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_BEZIER
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                movi @t0, T_F64_05
                if r0 ~= t0 then
                    fail = 5
                end
            end

            // QUAD(0.5, AUTO/IN) == 0.25, QUAD(0.5, OUT) == 0.75, QUAD(0.5, IN_OUT) == 0.5
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_QUAD
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                movi @t0, T_F64_025
                if r0 ~= t0 then
                    fail = 6
                end
            end
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_QUAD
                a2 = anim.EASE_OUT
                invoke anim.fcurve_ease
                movi @t0, T_F64_075
                if r0 ~= t0 then
                    fail = 7
                end
            end
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_QUAD
                a2 = anim.EASE_IN_OUT
                invoke anim.fcurve_ease
                movi @t0, T_F64_05
                if r0 ~= t0 then
                    fail = 8
                end
            end

            // CUBIC(0.5) == 0.125, QUART(0.5) == 0.0625, QUINT(0.5) == 0.03125
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_CUBIC
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                movi @t0, T_F64_0125
                if r0 ~= t0 then
                    fail = 9
                end
            end
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_QUART
                a2 = anim.EASE_IN
                invoke anim.fcurve_ease
                movi @t0, T_F64_00625
                if r0 ~= t0 then
                    fail = 10
                end
            end
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_QUINT
                a2 = anim.EASE_IN
                invoke anim.fcurve_ease
                movi @t0, T_F64_003125
                if r0 ~= t0 then
                    fail = 11
                end
            end

            // SINE(0.5) ~ 0.2928932
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_SINE
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                a0 = r0
                movi @a1, T_F64_SINE_05
                movi @a2, T_F64_TOL
                invoke near_f64
                if r0 == 0 then
                    fail = 12
                end
            end

            // EXPO(0.5) ~ 0.03125
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_EXPO
                a2 = anim.EASE_IN
                invoke anim.fcurve_ease
                a0 = r0
                movi @a1, T_F64_003125
                movi @a2, T_F64_TOL
                invoke near_f64
                if r0 == 0 then
                    fail = 13
                end
            end

            // CIRC(0.5) ~ 0.1339746
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_CIRC
                a2 = anim.EASE_IN
                invoke anim.fcurve_ease
                a0 = r0
                movi @a1, T_F64_CIRC_05
                movi @a2, T_F64_TOL
                invoke near_f64
                if r0 == 0 then
                    fail = 14
                end
            end

            // BACK(0.5, AUTO=OUT) ~ 1.0876975 (overshoot > 1.0)
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_BACK
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                a0 = r0
                movi @a1, T_F64_BACK_05
                movi @a2, T_F64_TOL
                invoke near_f64
                if r0 == 0 then
                    fail = 15
                end
            end

            // BOUNCE(0.5, AUTO=OUT) ~ 0.765625
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_BOUNCE
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                a0 = r0
                movi @a1, T_F64_BOUNCE_05
                movi @a2, T_F64_TOL
                invoke near_f64
                if r0 == 0 then
                    fail = 16
                end
            end

            // ELASTIC(0.5, AUTO=OUT) ~ 1.015625
            if fail == 0 then
                movi @a0, T_F64_05
                a1 = anim.INTERP_ELASTIC
                a2 = anim.EASE_AUTO
                invoke anim.fcurve_ease
                a0 = r0
                movi @a1, T_F64_ELASTIC_05
                movi @a2, T_F64_TOL
                invoke near_f64
                if r0 == 0 then
                    fail = 17
                end
            end

            // ---- FCurve LINEAR(frame=5 between 0->0 and 10->100) == 50.0 ----
            addr_stack @kp, frame.keys
            addr_stack @fcp, frame.fc
            addr_stack @mp, frame.fmod

            if fail == 0 then
                a0 = kp
                a1 = 128
                invoke mem.zero
                a0 = fcp
                a1 = 48
                invoke mem.zero

                // k0: (0.0, 0.0, LINEAR)
                t0 = anim.INTERP_LINEAR
                mem16[kp + anim.Keyframe.interp] = t0
                // k1: (10.0, 100.0, LINEAR)
                movi @t0, T_F64_10
                mem64[kp + 64 + anim.Keyframe.frame] = t0
                movi @t0, T_F64_100
                mem64[kp + 64 + anim.Keyframe.value] = t0
                t0 = anim.INTERP_LINEAR
                mem16[kp + 64 + anim.Keyframe.interp] = t0

                mem64[fcp + anim.FCurve.keys_ptr] = kp
                t0 = 2
                mem32[fcp + anim.FCurve.key_count] = t0:32
                t0 = anim.EXTRAP_CONSTANT
                mem32[fcp + anim.FCurve.extrap] = t0:32

                a0 = fcp
                movi @a1, T_F64_5
                invoke anim.fcurve_eval
                movi @t0, T_F64_50
                if r0 ~= t0 then
                    fail = 18
                end
            end

            // ---- FCurve BEZIER with handles: (0,0) hr=(0,100) -> (10,100) hl=(10,100), frame=5 -> 87.5 ----
            if fail == 0 then
                t0 = anim.INTERP_BEZIER
                mem16[kp + anim.Keyframe.interp] = t0
                mem16[kp + 64 + anim.Keyframe.interp] = t0
                a0 = 0
                mem64[kp + anim.Keyframe.hr_x] = a0
                movi @t0, T_F64_100
                mem64[kp + anim.Keyframe.hr_y] = t0
                movi @t0, T_F64_10
                mem64[kp + 64 + anim.Keyframe.hl_x] = t0
                movi @t0, T_F64_100
                mem64[kp + 64 + anim.Keyframe.hl_y] = t0

                a0 = fcp
                movi @a1, T_F64_5
                invoke anim.fcurve_eval
                a0 = r0
                movi @a1, T_F64_87_5
                movi @a2, T_F64_TOL
                invoke near_f64
                if r0 == 0 then
                    fail = 19
                end
            end

            // Restore LINEAR for Tests 2 & 3
            t0 = anim.INTERP_LINEAR
            mem16[kp + anim.Keyframe.interp] = t0
            mem16[kp + 64 + anim.Keyframe.interp] = t0

            // =========================================================================
            // TEST 2: Extrapolation (EXTRAP_CONSTANT -> 100.0, EXTRAP_LINEAR -> 150.0)
            // =========================================================================
            if fail == 0 then
                t0 = anim.EXTRAP_CONSTANT
                mem32[fcp + anim.FCurve.extrap] = t0:32
                a0 = fcp
                movi @a1, T_F64_15
                invoke anim.fcurve_eval
                movi @t0, T_F64_100
                if r0 ~= t0 then
                    fail = 20
                end
            end

            if fail == 0 then
                t0 = anim.EXTRAP_LINEAR
                mem32[fcp + anim.FCurve.extrap] = t0:32
                a0 = fcp
                movi @a1, T_F64_15
                invoke anim.fcurve_eval
                movi @t0, T_F64_150
                if r0 ~= t0 then
                    fail = 21
                end
            end

            // =========================================================================
            // TEST 3: F-Modifiers (CYCLES, LIMITS, STEPPED, GENERATOR, NOISE, SMOOTH)
            // =========================================================================
            // 3a. FMOD_CYCLES: wraps frame 25 into [0, 10] -> effective frame 5 -> 50.0
            if fail == 0 then
                a0 = mp
                a1 = 48
                invoke mem.zero
                t0 = anim.FMOD_CYCLES
                mem32[mp + anim.FMod.kind] = t0:32
                a0 = 0
                mem64[mp + anim.FMod.p0] = a0
                movi @t0, T_F64_10
                mem64[mp + anim.FMod.p1] = t0

                mem64[fcp + anim.FCurve.mods_ptr] = mp
                t0 = 1
                mem32[fcp + anim.FCurve.mod_count] = t0:32

                a0 = fcp
                movi @a1, T_F64_25
                invoke anim.fcurve_eval
                movi @t0, T_F64_50
                if r0 ~= t0 then
                    fail = 22
                end
            end

            // 3b. FMOD_LIMITS: clamps output at frame=8 (raw 80.0) to [0, 60] -> 60.0
            if fail == 0 then
                a0 = mp
                a1 = 48
                invoke mem.zero
                t0 = anim.FMOD_LIMITS
                mem32[mp + anim.FMod.kind] = t0:32
                a0 = 0
                mem64[mp + anim.FMod.p0] = a0
                movi @t0, T_F64_60
                mem64[mp + anim.FMod.p1] = t0

                a0 = fcp
                movi @a1, T_F64_8
                invoke anim.fcurve_eval
                movi @t0, T_F64_60
                if r0 ~= t0 then
                    fail = 23
                end
            end

            // 3c. FMOD_STEPPED: step=2.0 holds every 2 frames (frame 3 -> 2 -> 20.0, frame 5 -> 4 -> 40.0)
            if fail == 0 then
                a0 = mp
                a1 = 48
                invoke mem.zero
                t0 = anim.FMOD_STEPPED
                mem32[mp + anim.FMod.kind] = t0:32
                movi @t0, T_F64_2
                mem64[mp + anim.FMod.p0] = t0

                a0 = fcp
                movi @a1, T_F64_3
                invoke anim.fcurve_eval
                movi @t0, T_F64_20
                if r0 ~= t0 then
                    fail = 24
                end
            end
            if fail == 0 then
                a0 = fcp
                movi @a1, T_F64_5
                invoke anim.fcurve_eval
                movi @t0, T_F64_40
                if r0 ~= t0 then
                    fail = 25
                end
            end

            // 3d. FMOD_GENERATOR: adds poly 5 + 2*f + 1*f^2 at frame=5 -> 50 + (5+10+25) = 90.0
            if fail == 0 then
                a0 = mp
                a1 = 48
                invoke mem.zero
                t0 = anim.FMOD_GENERATOR
                mem32[mp + anim.FMod.kind] = t0:32
                movi @t0, T_F64_5
                mem64[mp + anim.FMod.p0] = t0
                movi @t0, T_F64_2
                mem64[mp + anim.FMod.p1] = t0
                movi @t0, T_F64_1
                mem64[mp + anim.FMod.p2] = t0

                a0 = fcp
                movi @a1, T_F64_5
                invoke anim.fcurve_eval
                movi @t0, T_F64_90
                if r0 ~= t0 then
                    fail = 26
                end
            end

            // 3e. FMOD_NOISE: deterministic & bounded within [40.0, 60.0] at frame=5 with strength=10.0
            if fail == 0 then
                a0 = mp
                a1 = 48
                invoke mem.zero
                t0 = anim.FMOD_NOISE
                mem32[mp + anim.FMod.kind] = t0:32
                movi @t0, T_F64_1
                mem64[mp + anim.FMod.p0] = t0
                movi @t0, T_F64_10
                mem64[mp + anim.FMod.p1] = t0

                a0 = fcp
                movi @a1, T_F64_5
                invoke anim.fcurve_eval
                mem64[stack + frame.tmp] = r0

                // Second call must be bit-identical!
                a0 = fcp
                movi @a1, T_F64_5
                invoke anim.fcurve_eval
                t0 = mem64[stack + frame.tmp]
                if r0 ~= t0 then
                    fail = 27
                else
                    // Bounded in [40, 60]
                    a0 = r0
                    movi @a1, T_F64_40
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        fail = 28
                    else
                        a0 = mem64[stack + frame.tmp]
                        movi @a1, T_F64_60
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            fail = 29
                        end
                    end
                end
            end

            // 3f. FMOD_FNGENERATOR: 10*sin(0*f + pi/2) + 5 = 15 added to 50.0 -> 65.0
            if fail == 0 then
                a0 = mp
                a1 = 48
                invoke mem.zero
                t0 = anim.FMOD_FNGENERATOR
                mem32[mp + anim.FMod.kind] = t0:32
                movi @t0, T_F64_10
                mem64[mp + anim.FMod.p0] = t0
                movi @t0, anim.ANIM_F64_HALF_PI
                mem64[mp + anim.FMod.p2] = t0
                movi @t0, T_F64_5
                mem64[mp + anim.FMod.p3] = t0

                a0 = fcp
                movi @a1, T_F64_5
                invoke anim.fcurve_eval
                a0 = r0
                movi @a1, T_F64_65
                movi @a2, T_F64_TOL
                invoke near_f64
                if r0 == 0 then
                    fail = 34
                end
            end

            // 3g. FMOD_ENVELOPE: ref=0, scale=2.0, clamp [0, 80] on 50.0 -> 80.0
            if fail == 0 then
                a0 = mp
                a1 = 48
                invoke mem.zero
                t0 = anim.FMOD_ENVELOPE
                mem32[mp + anim.FMod.kind] = t0:32
                movi @t0, T_F64_2
                mem64[mp + anim.FMod.p1] = t0
                movi @t0, T_F64_80
                mem64[mp + anim.FMod.p3] = t0

                a0 = fcp
                movi @a1, T_F64_5
                invoke anim.fcurve_eval
                movi @t0, T_F64_80
                if r0 ~= t0 then
                    fail = 35
                end
            end

            // 3h. FMOD_SMOOTH: triangle peak (0->0, 5->100, 10->0) at frame=5, radius=1, factor=1 -> 90.0
            if fail == 0 then
                a0 = kp
                a1 = 192
                invoke mem.zero
                t0 = anim.INTERP_LINEAR
                mem16[kp + 0 + anim.Keyframe.interp] = t0
                movi @t1, T_F64_5
                mem64[kp + 64 + anim.Keyframe.frame] = t1
                movi @t1, T_F64_100
                mem64[kp + 64 + anim.Keyframe.value] = t1
                mem16[kp + 64 + anim.Keyframe.interp] = t0
                movi @t1, T_F64_10
                mem64[kp + 128 + anim.Keyframe.frame] = t1
                mem16[kp + 128 + anim.Keyframe.interp] = t0
                t0 = 3
                mem32[fcp + anim.FCurve.key_count] = t0:32

                a0 = mp
                a1 = 48
                invoke mem.zero
                t0 = anim.FMOD_SMOOTH
                mem32[mp + anim.FMod.kind] = t0:32
                movi @t0, T_F64_1
                mem64[mp + anim.FMod.p0] = t0
                mem64[mp + anim.FMod.p1] = t0

                a0 = fcp
                movi @a1, T_F64_5
                invoke anim.fcurve_eval
                movi @t0, T_F64_90
                if r0 ~= t0 then
                    fail = 36
                end

                // Restore 2-key linear 0->0 .. 10->100 for Tests 4 & 5
                a0 = kp
                a1 = 192
                invoke mem.zero
                t0 = anim.INTERP_LINEAR
                mem16[kp + 0 + anim.Keyframe.interp] = t0
                movi @t1, T_F64_10
                mem64[kp + 64 + anim.Keyframe.frame] = t1
                movi @t1, T_F64_100
                mem64[kp + 64 + anim.Keyframe.value] = t1
                mem16[kp + 64 + anim.Keyframe.interp] = t0
                t0 = 2
                mem32[fcp + anim.FCurve.key_count] = t0:32
            end

            // Clear modifiers before Test 4
            t0 = 0
            mem64[fcp + anim.FCurve.mods_ptr] = t0
            mem32[fcp + anim.FCurve.mod_count] = t0:32

            // =========================================================================
            // TEST 4: NLA Track Blending (REPLACE base strip + ADD strip influence=0.5)
            // =========================================================================
            if fail == 0 then
                // Build second curve fc2: constant 20.0 across [0, 10]
                addr_stack @a0, frame.keys2
                a1 = 128
                invoke mem.zero
                addr_stack @a0, frame.fc2
                a1 = 48
                invoke mem.zero

                addr_stack @t0, frame.keys2
                movi @t1, T_F64_20
                mem64[t0 + anim.Keyframe.value] = t1
                a0 = anim.INTERP_LINEAR
                mem16[t0 + anim.Keyframe.interp] = a0
                movi @a1, T_F64_10
                mem64[t0 + 64 + anim.Keyframe.frame] = a1
                mem64[t0 + 64 + anim.Keyframe.value] = t1
                mem16[t0 + 64 + anim.Keyframe.interp] = a0

                addr_stack @a2, frame.fc2
                mem64[a2 + anim.FCurve.keys_ptr] = t0
                a0 = 2
                mem32[a2 + anim.FCurve.key_count] = a0:32

                // Build 2 NlaStrips: [0] REPLACE inf=1.0 on fc, [1] ADD inf=0.5 on fc2
                addr_stack @a0, frame.strips
                a1 = 128
                invoke mem.zero
                addr_stack @t0, frame.strips

                // Strip 0: REPLACE on fcp (at frame 5 -> 50.0)
                mem64[t0 + anim.NlaStrip.curve_ptr] = fcp
                movi @t1, T_F64_10
                mem64[t0 + anim.NlaStrip.frame_end] = t1
                movi @t1, T_F64_1
                mem64[t0 + anim.NlaStrip.scale] = t1
                mem64[t0 + anim.NlaStrip.influence] = t1
                t1 = anim.NLA_BLEND_REPLACE
                mem32[t0 + anim.NlaStrip.blend_mode] = t1:32

                // Strip 1: ADD on fc2 with influence=0.5 (adds 0.5 * 20.0 = 10.0 -> 60.0)
                addr_stack @a2, frame.fc2
                mem64[t0 + 64 + anim.NlaStrip.curve_ptr] = a2
                movi @t1, T_F64_10
                mem64[t0 + 64 + anim.NlaStrip.frame_end] = t1
                movi @t1, T_F64_1
                mem64[t0 + 64 + anim.NlaStrip.scale] = t1
                movi @t1, T_F64_05
                mem64[t0 + 64 + anim.NlaStrip.influence] = t1
                t1 = anim.NLA_BLEND_ADD
                mem32[t0 + 64 + anim.NlaStrip.blend_mode] = t1:32

                addr_stack @a0, frame.strips
                a1 = 2
                movi @a2, T_F64_5
                a3 = 0
                invoke anim.nla_eval_track
                movi @t0, T_F64_60
                if r0 ~= t0 then
                    fail = 30
                end
            end

            // 4b. NLA SUB, MUL & repeat_cnt=2
            if fail == 0 then
                // Change strip 1 to SUB -> 50.0 - 0.5*20.0 = 40.0
                addr_stack @t0, frame.strips
                t1 = anim.NLA_BLEND_SUB
                mem32[t0 + 64 + anim.NlaStrip.blend_mode] = t1:32
                addr_stack @a0, frame.strips
                a1 = 2
                movi @a2, T_F64_5
                a3 = 0
                invoke anim.nla_eval_track
                movi @t0, T_F64_40
                if r0 ~= t0 then
                    fail = 37
                end
            end
            if fail == 0 then
                // Strip 0: [0, 20], repeat_cnt=2 on fcp -> at frame 15 wraps to dt=5 -> 50.0
                // Strip 1: [0, 20], MUL with fc2=3.0, influence=0.5 -> 50 * (1 + 0.5*(3-1)) = 100.0
                addr_stack @t0, frame.keys2
                movi @t1, T_F64_3
                mem64[t0 + 0 + anim.Keyframe.value] = t1
                mem64[t0 + 64 + anim.Keyframe.value] = t1

                addr_stack @t0, frame.strips
                movi @t1, T_F64_20
                mem64[t0 + 0 + anim.NlaStrip.frame_end] = t1
                t1 = 2
                mem64[t0 + 0 + anim.NlaStrip.repeat_cnt] = t1
                movi @t1, T_F64_20
                mem64[t0 + 64 + anim.NlaStrip.frame_end] = t1
                t1 = anim.NLA_BLEND_MUL
                mem32[t0 + 64 + anim.NlaStrip.blend_mode] = t1:32

                addr_stack @a0, frame.strips
                a1 = 2
                movi @a2, T_F64_15
                a3 = 0
                invoke anim.nla_eval_track
                movi @t0, T_F64_100
                if r0 ~= t0 then
                    fail = 38
                end
            end

            // =========================================================================
            // TEST 5: W^X Driver VM coupled to F-Curve across 240-frame loop
            // =========================================================================
            if fail == 0 then
                // Attach FMOD_CYCLES [0, 10] back to fcp
                a0 = mp
                a1 = 48
                invoke mem.zero
                t0 = anim.FMOD_CYCLES
                mem32[mp + anim.FMod.kind] = t0:32
                movi @t0, T_F64_10
                mem64[mp + anim.FMod.p1] = t0
                mem64[fcp + anim.FCurve.mods_ptr] = mp
                t0 = 1
                mem32[fcp + anim.FCurve.mod_count] = t0:32

                // Build W^X Driver bytecode: clamp(var[0] * 2.0 + 10.0, 0.0, 150.0)
                addr_stack @a0, frame.drv
                a1 = 128
                invoke mem.zero
                addr_stack @t0, frame.drv

                // [0] VAR 0
                t1 = tv.DRV_OP_VAR
                mem32[t0 + 0 + tv.DriverInsn.opcode] = t1:32
                // [1] CONST 2.0
                t1 = tv.DRV_OP_CONST
                mem32[t0 + 16 + tv.DriverInsn.opcode] = t1:32
                movi @t1, T_F64_2
                mem64[t0 + 16 + tv.DriverInsn.imm] = t1
                // [2] MUL
                t1 = tv.DRV_OP_MUL
                mem32[t0 + 32 + tv.DriverInsn.opcode] = t1:32
                // [3] CONST 10.0
                t1 = tv.DRV_OP_CONST
                mem32[t0 + 48 + tv.DriverInsn.opcode] = t1:32
                movi @t1, T_F64_10
                mem64[t0 + 48 + tv.DriverInsn.imm] = t1
                // [4] ADD
                t1 = tv.DRV_OP_ADD
                mem32[t0 + 64 + tv.DriverInsn.opcode] = t1:32
                // [5] CONST 0.0
                t1 = tv.DRV_OP_CONST
                mem32[t0 + 80 + tv.DriverInsn.opcode] = t1:32
                // [6] CONST 150.0
                t1 = tv.DRV_OP_CONST
                mem32[t0 + 96 + tv.DriverInsn.opcode] = t1:32
                movi @t1, T_F64_150
                mem64[t0 + 96 + tv.DriverInsn.imm] = t1
                // [7] CLAMP
                t1 = tv.DRV_OP_CLAMP
                mem32[t0 + 112 + tv.DriverInsn.opcode] = t1:32

                // Verify W^X static rejection when var_count == 0 (var 0 out of bounds)
                addr_stack @a0, frame.drv
                a1 = 8
                addr_stack @a2, frame.vars
                a3 = 0
                invoke anim.driver_eval
                movi @t0, abi0.REGI_ERR_INVAL
                if r1 ~= t0 then
                    fail = 31
                end
            end

            // Run 240-frame coupled F-Curve -> Driver VM loop!
            if fail == 0 then
                t0 = 0
                mem64[stack + frame.acc] = t0
                idx = 0
                while idx <u 240 do
                    a0 = idx
                    invoke fm.i64_to_f64
                    a1 = r0
                    a0 = fcp
                    invoke anim.fcurve_eval
                    addr_stack @t0, frame.vars
                    mem64[t0] = r0

                    addr_stack @a0, frame.drv
                    a1 = 8
                    addr_stack @a2, frame.vars
                    a3 = 1
                    invoke anim.driver_eval
                    t0 = r0
                    t1 = r1
                    if t1 ~= abi0.REGI_OK then
                        fail = 32
                        break
                    end
                    a0 = mem64[stack + frame.acc]
                    a1 = t0
                    invoke fm.f64_add
                    mem64[stack + frame.acc] = r0

                    idx += 1
                end

                if fail == 0 then
                    a0 = mem64[stack + frame.acc]
                    movi @a1, T_F64_SUM_240
                    movi @a2, T_F64_TOL
                    invoke near_f64
                    if r0 == 0 then
                        fail = 33
                    end
                end
            end

            if fail == 0 then
                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            else
                r0 = fail
            end
        end
        ret
    end

emit mem.text
emit math.text
emit linux.text
emit fm.text
emit tv.text
emit anim.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_animation (13 interps + 4 easings + Bezier + extrap + 8 F-Modifiers + NLA track + 240-frame W^X Driver VM)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_pad: reserve u64, align=16
mem_end:
end
