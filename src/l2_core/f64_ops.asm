// src/l2_core/f64_ops.asm — Layer 2: Dual-Arch Deterministic IEEE-754 f64 GP-Bit Math Leaves
// Dependencies: std/math_f64.asm (for trig only; 0 bytes emitted on import)
// Regions: text
//
// Convention:
//   All routines pass IEEE-754 f64 values as u64 bit-patterns in abi.arg0..arg2 -> abi.ret0.
//   This allows 100% of higher Regigigas layers (EditMesh, transforms, MeshInvariants, Contacts,
//   Studio rasterizer, codecs, script eval) to live in portable `do ... end` with `clobbers abi.volatile, flags`.
//   Strictly non-fused IEEE-754 arithmetic for bit-exact determinism across sysv_x64 and aapcs64.

import "std/math_f64.asm" as math

if_arch x86
    bits 64
end

// ---- Canonical IEEE-754 f64 Bit Constants ----
F64_ZERO       = 0x0000000000000000
F64_NEG_ZERO   = 0x8000000000000000
F64_HALF       = 0x3FE0000000000000
F64_ONE        = 0x3FF0000000000000
F64_NEG_ONE    = 0xBFF0000000000000
F64_TWO        = 0x4000000000000000
F64_SIX        = 0x4018000000000000
F64_PI         = 0x400921FB54442D18
F64_TAU        = 0x401921FB54442D18
F64_DEG_TO_RAD = 0x3F91DF46A2529D39
F64_EPS        = 0x3D719799812DEA11     // 1e-12
F64_POS_INF    = 0x7FF0000000000000
F64_NEG_INF    = 0xFFF0000000000000
F64_SIGN_MASK  = 0x8000000000000000
F64_ABS_MASK   = 0x7FFFFFFFFFFFFFFF

// ---- 3D Vector (24 bytes, 3x f64 bit-patterns) ----
struct Vec3f64, layout=c
    x: u64                              // +0
    y: u64                              // +8
    z: u64                              // +16
end
assert Vec3f64.SIZE == 24

// ---- Portable Contracts ----
contract f64_add
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_sub
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_mul
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_div
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_sqrt
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_abs
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.t0, flags
    stack_max 0
    stack_net 0
end

contract f64_neg
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.t0, flags
    stack_max 0
    stack_net 0
end

contract f64_canon_zero
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.t0, flags
    stack_max 0
    stack_net 0
end

contract f64_min
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_max
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_cmp_lt
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_cmp_le
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_cmp_gt
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_cmp_eq
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract i64_to_f64
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_to_i64_trunc
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_to_f32_bits
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f32_to_f64_bits
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 0
    stack_net 0
end

contract f64_sin
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 32
    stack_net 0
end

contract f64_cos
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 32
    stack_net 0
end

contract f64_exp
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract f64_log
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract f64_floor
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract f64_atan2
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 160
    stack_net 0
end

contract f64_hypot
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 160
    stack_net 0
end

contract vec3_dot
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 64
    stack_net 0
end

contract vec3_cross
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 96
    stack_net 0
end

contract vec3_norm
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 112
    stack_net 0
end

contract f64_lerp
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 64
    stack_net 0
end

contract vec3_add
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 64
    stack_net 0
end

contract vec3_sub
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 64
    stack_net 0
end

contract vec3_scale
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 64
    stack_net 0
end

region text

// ---- Pure GP IEEE-754 Bit Helpers (100% Portable) ----

align 4
f64_abs:
    do
        let a @ abi.arg0, res @ abi.ret0, mask @ abi.t0
        movi @mask, F64_ABS_MASK
        res = a
        res &= mask
        ret
    end

align 4
f64_neg:
    do
        let a @ abi.arg0, res @ abi.ret0, mask @ abi.t0
        movi @mask, F64_SIGN_MASK
        res = a
        res ^= mask
        ret
    end

align 4
f64_canon_zero:
    do
        let a @ abi.arg0, res @ abi.ret0, nz @ abi.t0
        movi @nz, F64_NEG_ZERO
        res = a
        if a == nz then
            res = 0
        end
        ret
    end

// ---- Dual-Arch IEEE-754 Scalar Arithmetic Leaves ----
if_arch x86_64

align 16
f64_add:
    movq xmm0, rdi
    movq xmm1, rsi
    addsd xmm0, xmm1
    movq rax, xmm0
    ret

align 16
f64_sub:
    movq xmm0, rdi
    movq xmm1, rsi
    subsd xmm0, xmm1
    movq rax, xmm0
    ret

align 16
f64_mul:
    movq xmm0, rdi
    movq xmm1, rsi
    mulsd xmm0, xmm1
    movq rax, xmm0
    ret

align 16
f64_div:
    movq xmm0, rdi
    movq xmm1, rsi
    divsd xmm0, xmm1
    movq rax, xmm0
    ret

align 16
f64_sqrt:
    movq xmm0, rdi
    sqrtsd xmm0, xmm0
    movq rax, xmm0
    ret

align 16
f64_min:
    movq xmm0, rdi
    movq xmm1, rsi
    ucomisd xmm0, xmm1
    jp .ret_a
    jb .ret_a
    mov rax, rsi
    ret
.ret_a:
    mov rax, rdi
    ret

align 16
f64_max:
    movq xmm0, rdi
    movq xmm1, rsi
    ucomisd xmm0, xmm1
    jp .ret_a
    ja .ret_a
    mov rax, rsi
    ret
.ret_a:
    mov rax, rdi
    ret

align 16
f64_cmp_lt:
    movq xmm0, rdi
    movq xmm1, rsi
    xor eax, eax
    ucomisd xmm1, xmm0
    seta al
    ret

align 16
f64_cmp_le:
    movq xmm0, rdi
    movq xmm1, rsi
    xor eax, eax
    ucomisd xmm1, xmm0
    setae al
    ret

align 16
f64_cmp_gt:
    movq xmm0, rdi
    movq xmm1, rsi
    xor eax, eax
    ucomisd xmm0, xmm1
    seta al
    ret

align 16
f64_cmp_eq:
    movq xmm0, rdi
    movq xmm1, rsi
    xor eax, eax
    ucomisd xmm0, xmm1
    jp .ne
    sete al
.ne:
    ret

align 16
i64_to_f64:
    cvtsi2sd xmm0, rdi
    movq rax, xmm0
    ret

align 16
f64_to_i64_trunc:
    movq xmm0, rdi
    ucomisd xmm0, xmm0
    jp .nan
    cvttsd2si rax, xmm0
    ret
.nan:
    xor eax, eax
    ret

align 16
f64_to_f32_bits:
    movq xmm0, rdi
    cvtsd2ss xmm0, xmm0
    movd eax, xmm0
    ret

align 16
f32_to_f64_bits:
    movd xmm0, edi
    cvtss2sd xmm0, xmm0
    movq rax, xmm0
    ret

align 16
f64_sin:
    movq xmm0, rdi
    call math.sin_f64
    movq rax, xmm0
    ret

align 16
f64_cos:
    movq xmm0, rdi
    call math.cos_f64
    movq rax, xmm0
    ret

align 16
f64_exp:
    movq xmm0, rdi
    call math.exp_f64
    movq rax, xmm0
    ret

align 16
f64_log:
    movq xmm0, rdi
    call math.log_f64
    movq rax, xmm0
    ret

align 16
f64_floor:
    movq xmm0, rdi
    call math.floor_f64
    movq rax, xmm0
    ret

align 16
f64_atan2:
    movq xmm0, rdi
    movq xmm1, rsi
    call math.atan2_f64
    movq rax, xmm0
    ret

align 16
f64_hypot:
    movq xmm0, rdi
    movq xmm1, rsi
    call math.hypot_f64
    movq rax, xmm0
    ret

elseif_arch aarch64

align 4
f64_add:
    fmov d0, x0
    fmov d1, x1
    fadd d0, d0, d1
    fmov x0, d0
    ret

align 4
f64_sub:
    fmov d0, x0
    fmov d1, x1
    fsub d0, d0, d1
    fmov x0, d0
    ret

align 4
f64_mul:
    fmov d0, x0
    fmov d1, x1
    fmul d0, d0, d1
    fmov x0, d0
    ret

align 4
f64_div:
    fmov d0, x0
    fmov d1, x1
    fdiv d0, d0, d1
    fmov x0, d0
    ret

align 4
f64_sqrt:
    fmov d0, x0
    fsqrt d0, d0
    fmov x0, d0
    ret

align 4
f64_min:
    fmov d0, x0
    fmov d1, x1
    fcmp d0, d1
    b.mi .ret_a
    b.vs .ret_a
    mov x0, x1
.ret_a:
    ret

align 4
f64_max:
    fmov d0, x0
    fmov d1, x1
    fcmp d0, d1
    b.gt .ret_a
    b.vs .ret_a
    mov x0, x1
.ret_a:
    ret

align 4
f64_cmp_lt:
    fmov d0, x0
    fmov d1, x1
    fcmp d0, d1
    cset x0, mi
    ret

align 4
f64_cmp_le:
    fmov d0, x0
    fmov d1, x1
    fcmp d0, d1
    cset x0, ls
    ret

align 4
f64_cmp_gt:
    fmov d0, x0
    fmov d1, x1
    fcmp d0, d1
    cset x0, gt
    ret

align 4
f64_cmp_eq:
    fmov d0, x0
    fmov d1, x1
    fcmp d0, d1
    cset x0, eq
    ret

align 4
i64_to_f64:
    scvtf d0, x0
    fmov x0, d0
    ret

align 4
f64_to_i64_trunc:
    fmov d0, x0
    fcvtzs x0, d0
    ret

align 4
f64_to_f32_bits:
    fmov d0, x0
    fcvt s0, d0
    fmov w0, s0
    ret

align 4
f32_to_f64_bits:
    fmov s0, w0
    fcvt d0, s0
    fmov x0, d0
    ret

align 4
f64_sin:
    stp x29, x30, [sp, -16]!
    fmov d0, x0
    bl math.sin_f64
    fmov x0, d0
    ldp x29, x30, [sp], 16
    ret

align 4
f64_cos:
    stp x29, x30, [sp, -16]!
    fmov d0, x0
    bl math.cos_f64
    fmov x0, d0
    ldp x29, x30, [sp], 16
    ret

align 4
f64_exp:
    stp x29, x30, [sp, -16]!
    fmov d0, x0
    bl math.exp_f64
    fmov x0, d0
    ldp x29, x30, [sp], 16
    ret

align 4
f64_log:
    stp x29, x30, [sp, -16]!
    fmov d0, x0
    bl math.log_f64
    fmov x0, d0
    ldp x29, x30, [sp], 16
    ret

align 4
f64_floor:
    fmov d0, x0
    frintm d0, d0
    fmov x0, d0
    ret

align 4
f64_atan2:
    stp x29, x30, [sp, -16]!
    fmov d0, x0
    fmov d1, x1
    bl math.atan2_f64
    fmov x0, d0
    ldp x29, x30, [sp], 16
    ret

align 4
f64_hypot:
    stp x29, x30, [sp, -16]!
    fmov d0, x0
    fmov d1, x1
    bl math.hypot_f64
    fmov x0, d0
    ldp x29, x30, [sp], 16
    ret

end

// ---- 3D Vector Helpers (100% Portable `do ... end`) ----

// vec3_dot(arg0=*Vec3f64 a, arg1=*Vec3f64 b) -> ret0=f64 bits
align 4
vec3_dot:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let va @ abi.s0, vb @ abi.s1, acc @ abi.s2
            va = a0
            vb = a1

            a0 = mem64[va + Vec3f64.x]
            a1 = mem64[vb + Vec3f64.x]
            invoke f64_mul
            acc = r0

            a0 = mem64[va + Vec3f64.y]
            a1 = mem64[vb + Vec3f64.y]
            invoke f64_mul
            a1 = r0
            a0 = acc
            invoke f64_add
            acc = r0

            a0 = mem64[va + Vec3f64.z]
            a1 = mem64[vb + Vec3f64.z]
            invoke f64_mul
            a1 = r0
            a0 = acc
            invoke f64_add
        end
        ret
    end

// vec3_cross(arg0=*Vec3f64 a, arg1=*Vec3f64 b, arg2=*Vec3f64 out)
align 4
vec3_cross:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cx: u64, cy: u64, cz: u64), align 16
            let va @ abi.s0, vb @ abi.s1, vo @ abi.s2, tmp @ abi.s3
            va = a0
            vb = a1
            vo = a2

            // cx = ay*bz - az*by
            a0 = mem64[va + Vec3f64.y]
            a1 = mem64[vb + Vec3f64.z]
            invoke f64_mul
            tmp = r0
            a0 = mem64[va + Vec3f64.z]
            a1 = mem64[vb + Vec3f64.y]
            invoke f64_mul
            a1 = r0
            a0 = tmp
            invoke f64_sub
            mem64[stack + frame.cx] = r0

            // cy = az*bx - ax*bz
            a0 = mem64[va + Vec3f64.z]
            a1 = mem64[vb + Vec3f64.x]
            invoke f64_mul
            tmp = r0
            a0 = mem64[va + Vec3f64.x]
            a1 = mem64[vb + Vec3f64.z]
            invoke f64_mul
            a1 = r0
            a0 = tmp
            invoke f64_sub
            mem64[stack + frame.cy] = r0

            // cz = ax*by - ay*bx
            a0 = mem64[va + Vec3f64.x]
            a1 = mem64[vb + Vec3f64.y]
            invoke f64_mul
            tmp = r0
            a0 = mem64[va + Vec3f64.y]
            a1 = mem64[vb + Vec3f64.x]
            invoke f64_mul
            a1 = r0
            a0 = tmp
            invoke f64_sub
            mem64[stack + frame.cz] = r0

            // Store after computing all 3 (aliasing-safe if out == a or out == b)
            tmp = mem64[stack + frame.cx]
            mem64[vo + Vec3f64.x] = tmp
            tmp = mem64[stack + frame.cy]
            mem64[vo + Vec3f64.y] = tmp
            tmp = mem64[stack + frame.cz]
            mem64[vo + Vec3f64.z] = tmp
        end
        ret
    end

// vec3_norm(arg0=*Vec3f64 v, arg1=*Vec3f64 out) -> ret0=f64 length
align 4
vec3_norm:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let vv @ abi.s0, vo @ abi.s1, vlen @ abi.s2
            vv = a0
            vo = a1

            a0 = vv
            a1 = vv
            invoke vec3_dot
            a0 = r0
            invoke f64_sqrt
            vlen = r0

            a0 = vlen
            movi @a1, F64_EPS
            invoke f64_cmp_gt
            if r0 ~= 0 then
                a0 = mem64[vv + Vec3f64.x]
                a1 = vlen
                invoke f64_div
                mem64[vo + Vec3f64.x] = r0

                a0 = mem64[vv + Vec3f64.y]
                a1 = vlen
                invoke f64_div
                mem64[vo + Vec3f64.y] = r0

                a0 = mem64[vv + Vec3f64.z]
                a1 = vlen
                invoke f64_div
                mem64[vo + Vec3f64.z] = r0
            else
                a0 = 0
                mem64[vo + Vec3f64.x] = a0
                mem64[vo + Vec3f64.y] = a0
                mem64[vo + Vec3f64.z] = a0
            end
            r0 = vlen
        end
        ret
    end

// f64_lerp(arg0=a, arg1=b, arg2=t) -> ret0=a + (b - a) * t
align 4
f64_lerp:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, align 16
            let va @ abi.s0, vt @ abi.s1
            va = a0
            vt = a2

            a0 = a1
            a1 = va
            invoke f64_sub
            a0 = r0
            a1 = vt
            invoke f64_mul
            a1 = r0
            a0 = va
            invoke f64_add
        end
        ret
    end

// vec3_add(arg0=*Vec3f64 out, arg1=*Vec3f64 a, arg2=*Vec3f64 b)
align 4
vec3_add:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let vo @ abi.s0, va @ abi.s1, vb @ abi.s2
            vo = a0
            va = a1
            vb = a2

            a0 = mem64[va + Vec3f64.x]
            a1 = mem64[vb + Vec3f64.x]
            invoke f64_add
            mem64[vo + Vec3f64.x] = r0

            a0 = mem64[va + Vec3f64.y]
            a1 = mem64[vb + Vec3f64.y]
            invoke f64_add
            mem64[vo + Vec3f64.y] = r0

            a0 = mem64[va + Vec3f64.z]
            a1 = mem64[vb + Vec3f64.z]
            invoke f64_add
            mem64[vo + Vec3f64.z] = r0
        end
        ret
    end

// vec3_sub(arg0=*Vec3f64 out, arg1=*Vec3f64 a, arg2=*Vec3f64 b)
align 4
vec3_sub:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let vo @ abi.s0, va @ abi.s1, vb @ abi.s2
            vo = a0
            va = a1
            vb = a2

            a0 = mem64[va + Vec3f64.x]
            a1 = mem64[vb + Vec3f64.x]
            invoke f64_sub
            mem64[vo + Vec3f64.x] = r0

            a0 = mem64[va + Vec3f64.y]
            a1 = mem64[vb + Vec3f64.y]
            invoke f64_sub
            mem64[vo + Vec3f64.y] = r0

            a0 = mem64[va + Vec3f64.z]
            a1 = mem64[vb + Vec3f64.z]
            invoke f64_sub
            mem64[vo + Vec3f64.z] = r0
        end
        ret
    end

// vec3_scale(arg0=*Vec3f64 out, arg1=*Vec3f64 a, arg2=s_f64)
align 4
vec3_scale:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let vo @ abi.s0, va @ abi.s1, vs @ abi.s2
            vo = a0
            va = a1
            vs = a2

            a0 = mem64[va + Vec3f64.x]
            a1 = vs
            invoke f64_mul
            mem64[vo + Vec3f64.x] = r0

            a0 = mem64[va + Vec3f64.y]
            a1 = vs
            invoke f64_mul
            mem64[vo + Vec3f64.y] = r0

            a0 = mem64[va + Vec3f64.z]
            a1 = vs
            invoke f64_mul
            mem64[vo + Vec3f64.z] = r0
        end
        ret
    end

end
