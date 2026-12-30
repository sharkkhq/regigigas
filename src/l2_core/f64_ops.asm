// src/l2_core/f64_ops.asm — Layer 2: Deterministic IEEE-754 f64 GP-Bit Math & Vec3 Facade
// Dependencies: std/math_f64_bits.asm, std/gfx/math3d_f64.asm (0 bytes emitted on import)
// Regions: text (callers emitting fm.text must also emit fb.text and m3d.text)
// Pure portable `do ... end` with zero-byte `alias` delegation — ZERO `if_arch`.

import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d

// ---- Canonical IEEE-754 f64 Bit Constants ----
F64_ZERO       = fb.ZERO
F64_NEG_ZERO   = 0x8000000000000000
F64_HALF       = fb.HALF
F64_ONE        = fb.ONE
F64_NEG_ONE    = fb.NEG_ONE
F64_TWO        = fb.TWO
F64_SIX        = 0x4018000000000000
F64_PI         = fb.PI
F64_TAU        = fb.TAU
F64_DEG_TO_RAD = 0x3F91DF46A2529D39
F64_EPS        = 0x3D719799812DEA11 // 1e-12
F64_POS_INF    = fb.POS_INF
F64_NEG_INF    = fb.NEG_INF
F64_SIGN_MASK  = fb.SIGN_BIT
F64_ABS_MASK   = fb.ABS_MASK

// ---- 3D Vector (24 bytes, layout-identical to m3d.Vec3) ----
struct Vec3f64, layout=c
	x: u64
	y: u64
	z: u64
end
assert Vec3f64.SIZE == m3d.Vec3.SIZE

// ---- Zero-Byte Aliases to std/math_f64_bits.asm & std/gfx/math3d_f64.asm ----
alias add         = fb.add
alias sub         = fb.sub
alias mul         = fb.mul
alias div         = fb.div
alias sqrt        = fb.sqrt
alias abs         = fb.abs
alias neg         = fb.neg
alias min         = fb.min
alias max         = fb.max
alias cmp_lt       = fb.cmp_lt
alias cmp_le       = fb.cmp_le
alias cmp_gt       = fb.cmp_gt
alias cmp_eq       = fb.cmp_eq
alias from_i64     = fb.from_i64
alias to_i64_trunc = fb.to_i64
alias to_f32       = fb.to_f32
alias from_f32     = fb.from_f32
alias lerp         = fb.lerp
alias sin          = fb.sin
alias cos          = fb.cos
alias exp          = fb.exp
alias log          = fb.log
alias floor        = fb.floor
alias atan2        = fb.atan2
alias hypot        = fb.hypot

alias vec3_add        = m3d.vec3_add
alias vec3_sub        = m3d.vec3_sub
alias vec3_scale      = m3d.vec3_scale
alias vec3_dot        = m3d.vec3_dot

// ---- Remaining Portable Helpers (3 routines not yet in std/) ----

contract canon_zero
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, flags
	stack_max 0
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
canon_zero:
	do
		let a @ abi.arg0, res @ abi.ret0, nz @ abi.t0
		movi @nz, F64_NEG_ZERO
		res := a
		if a == nz then
			res = 0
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
