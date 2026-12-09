// src/l2_core/f64_ops.asm — Layer 2: Deterministic IEEE-754 f64 GP-Bit Math & Vec3 Facade
// Dependencies: std/math_f64_bits.asm, std/gfx/math3d_f64.asm (0 bytes emitted on import)
// Regions: text (callers emitting fm.text must also emit fb.text and m3d.text)
// Pure portable `do ... end` with zero-byte `alias` delegation — ZERO `if_arch`.

import "std/math_f64_bits.asm" as fb
import "std/gfx/math3d_f64.asm" as m3d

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
F64_EPS        = 0x3D719799812DEA11 // 1e-12
F64_POS_INF    = 0x7FF0000000000000
F64_NEG_INF    = 0xFFF0000000000000
F64_SIGN_MASK  = 0x8000000000000000
F64_ABS_MASK   = 0x7FFFFFFFFFFFFFFF

// ---- 3D Vector (24 bytes, layout-identical to m3d.Vec3) ----
struct Vec3f64, layout=c
	x: u64
	y: u64
	z: u64
end
assert Vec3f64.SIZE == m3d.Vec3.SIZE

// ---- Zero-Byte Aliases to std/math_f64_bits.asm & std/gfx/math3d_f64.asm ----
alias f64_add         = fb.add
alias f64_sub         = fb.sub
alias f64_mul         = fb.mul
alias f64_div         = fb.div
alias f64_sqrt        = fb.sqrt
alias f64_abs         = fb.abs
alias f64_neg         = fb.neg
alias f64_min         = fb.min
alias f64_max         = fb.max
alias f64_cmp_lt      = fb.cmp_lt
alias f64_cmp_le      = fb.cmp_le
alias f64_cmp_eq      = fb.cmp_eq
alias i64_to_f64      = fb.from_i64
alias f64_to_f32_bits = fb.to_f32
alias f32_to_f64_bits = fb.from_f32
alias f64_sin         = fb.sin
alias f64_cos         = fb.cos
alias f64_exp         = fb.exp
alias f64_log         = fb.log
alias f64_floor       = fb.floor
alias f64_atan2       = fb.atan2
alias f64_hypot       = fb.hypot

alias vec3_add        = m3d.vec3_add
alias vec3_sub        = m3d.vec3_sub
alias vec3_scale      = m3d.vec3_scale
alias vec3_dot        = m3d.vec3_dot

// ---- Remaining Portable Helpers (6 routines not yet in std/) ----

contract f64_canon_zero
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, flags
	stack_max 0
	stack_net 0
end

contract f64_cmp_gt
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.arg0, abi.arg1, abi.t0, abi.farg0, abi.farg1, flags
	stack_max 0
	stack_net 0
end

contract f64_to_i64_trunc
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, abi.farg0, flags
	stack_max 0
	stack_net 0
end

contract f64_lerp
	inputs    abi.arg0, abi.arg1, abi.arg2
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

region text

align 4
f64_canon_zero:
	do
		let a @ abi.arg0, res @ abi.ret0, nz @ abi.t0
		movi @nz, F64_NEG_ZERO
		res := a
		if a == nz then
			res = 0
		end
		ret
	end

// f64_cmp_gt(a, b) = fb.cmp_lt(b, a)
align 4
f64_cmp_gt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, t0 @ abi.t0
		t0 = a0
		a0 = a1
		a1 = t0
		tail_invoke fb.cmp_lt
	end

// f64_to_i64_trunc(x): NaN -> 0 deterministically across sysv_x64 & aapcs64
align 4
f64_to_i64_trunc:
	do
		let x @ abi.arg0, r @ abi.ret0, sh @ abi.t0, inf_sh1 @ abi.t1
		sh = x
		sh <<= 1
		inf_sh1 = 0x7ff
		inf_sh1 <<= 53
		if sh >u inf_sh1 then
			r = 0
			ret
		end
		tail_invoke fb.to_i64
	end

// f64_lerp(a, b, t) -> a + (b - a) * t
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
			invoke fb.sub
			a0 := r0
			a1 = vt
			invoke fb.mul
			a1 = r0
			a0 = va
			invoke fb.add
		end
		ret
	end

// vec3_cross(arg0=*a, arg1=*b, arg2=*out) -> m3d.vec3_cross(out, a, b)
align 4
vec3_cross:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, t0 @ abi.t0
		t0 = a2
		a2 = a1
		a1 = a0
		a0 = t0
		tail_invoke m3d.vec3_cross
	end

// vec3_norm(arg0=*v, arg1=*out) -> ret0=length
align 4
vec3_norm:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let vv @ abi.s0, vo @ abi.s1, vlen @ abi.s2
			vv = a0
			vo = a1

			invoke m3d.vec3_len
			vlen = r0

			a0 = vlen
			movi @a1, F64_EPS
			invoke fb.cmp_lt
			if r0 == 0 then
				a0 = mem64[vv + Vec3f64.x]
				a1 = vlen
				invoke fb.div
				mem64[vo + Vec3f64.x] = r0

				a0 = mem64[vv + Vec3f64.y]
				a1 = vlen
				invoke fb.div
				mem64[vo + Vec3f64.y] = r0

				a0 = mem64[vv + Vec3f64.z]
				a1 = vlen
				invoke fb.div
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

end
