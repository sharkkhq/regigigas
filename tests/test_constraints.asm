// tests/test_constraints.asm — Dual-Arch Verification of Full 29-Type Rigging Constraint Stack Evaluator
// Verifies: 29 registered kinds, invalid kind rejection, Copy Location, Limit Location,
//           Limit Distance, Floor, Maintain Volume, Track To (unit quat), Stretch To, Child Of,
//           and multi-constraint stack evaluation.

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l3_domain/rig/constraints.asm" as con

// ---- IEEE-754 f64 Test Constants ----
T_F64_ZERO    = 0x0000000000000000      // 0.0
T_F64_HALF    = 0x3FE0000000000000      // 0.5
T_F64_ONE     = 0x3FF0000000000000      // 1.0
T_F64_TWO     = 0x4000000000000000      // 2.0
T_F64_THREE   = 0x4008000000000000      // 3.0
T_F64_FOUR    = 0x4010000000000000      // 4.0
T_F64_FIVE    = 0x4014000000000000      // 5.0
T_F64_NEG5    = 0xC014000000000000      // -5.0
T_F64_SIX     = 0x4018000000000000      // 6.0
T_F64_TEN     = 0x4024000000000000      // 10.0
T_F64_NEG10   = 0xC024000000000000      // -10.0
T_F64_TWELVE  = 0x4028000000000000      // 12.0
T_F64_FIFTEEN = 0x402E000000000000      // 15.0
T_F64_TWENTY  = 0x4034000000000000      // 20.0
T_F64_THIRTY  = 0x403E000000000000      // 30.0
T_F64_NEG50   = 0xC049000000000000      // -50.0
T_F64_HUNDRED     = 0x4059000000000000      // 100.0
T_F64_150         = 0x4062C00000000000      // 150.0
T_F64_200         = 0x4069000000000000      // 200.0
T_F64_250         = 0x406F400000000000      // 250.0
T_F64_SQRT1_2     = 0x3FE6A09E667F3BCD      // sqrt(2)/2
T_F64_NEG_SQRT1_2 = 0xBFE6A09E667F3BCD      // -sqrt(2)/2
T_F64_PI_6        = 0x3FE0C152382D7365      // pi/6 (30 deg)
T_F64_NEG_PI_6    = 0xBFE0C152382D7365      // -pi/6 (-30 deg)
T_F64_SIN_15      = 0x3FD0907DC1930690      // sin(15 deg)
T_F64_NEG_SIN_15  = 0xBFD0907DC1930690      // -sin(15 deg)
T_F64_COS_15      = 0x3FEEE8DD4748BF15      // cos(15 deg)
T_F64_TOL         = 0x3E112E0BE826D695      // 1e-9
T_F64_PI          = 0x400921FB54442D18      // +pi
T_F64_NEG_PI      = 0xC00921FB54442D18      // -pi
T_F64_DOT_TOL     = 0x3FEFFFFDE7210BE9      // 0.999999
// Ry(+pi/2) * Rx(1.0)
T_QP_X            = 0x3FD5B2423C1C4DD9
T_QP_Y            = 0x3FE3DB804EE76702
T_QP_Z            = 0xBFD5B2423C1C4DD8
T_QP_W            = 0x3FE3DB804EE76703
// Ry(-pi/2) * Rx(1.0)
T_QN_X            = 0x3FD5B2423C1C4DD9
T_QN_Y            = 0xBFE3DB804EE76702
T_QN_Z            = 0x3FD5B2423C1C4DD8
T_QN_W            = 0x3FE3DB804EE76703

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract test_near
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

contract clear_spec
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract check_quat_unit
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// test_near(arg0=a, arg1=b) -> 1 if |a - b| <= 1e-9 else 0
align 4
test_near:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, align 16
			invoke fm.sub
			a0 := r0
			invoke fm.abs
			a0 := r0
			movi @a1, T_F64_TOL
			invoke fm.cmp_le
		end
		ret
	end

// clear_spec(arg0=*ConstraintSpec)
align 4
clear_spec:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, align 16
			a1 = con.ConstraintSpec.SIZE
			invoke mem.zero
		end
		ret
	end

// check_quat_unit(arg0=*Xform) -> 1 if |qx^2+qy^2+qz^2+qw^2 - 1.0| <= 1e-9 else 0
align 4
check_quat_unit:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, align 16
			let xfp @ abi.s0, acc @ abi.s1
			xfp = a0

			a0 = mem64[xfp + con.Xform.qx]
			a1 = a0
			invoke fm.mul
			acc = r0

			a0 = mem64[xfp + con.Xform.qy]
			a1 = a0
			invoke fm.mul
			a1 = r0
			a0 = acc
			invoke fm.add
			acc = r0

			a0 = mem64[xfp + con.Xform.qz]
			a1 = a0
			invoke fm.mul
			a1 = r0
			a0 = acc
			invoke fm.add
			acc = r0

			a0 = mem64[xfp + con.Xform.qw]
			a1 = a0
			invoke fm.mul
			a1 = r0
			a0 = acc
			invoke fm.add

			a0 := r0
			movi @a1, T_F64_ONE
			invoke test_near
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(kind_i: u64, qacc: u64), align 16
			let own @ abi.s0, tgt @ abi.s1, spc @ abi.s2, stk @ abi.s3, fail @ abi.s4
			addr @own, g_owner
			addr @tgt, g_target
			addr @spc, g_spec
			addr @stk, g_stack
			fail = 0

			// ---- Test 1: constraint_count() == 29 & invalid kind 0 / 30 -> REGI_ERR_INVAL ----
			invoke con.count
			if r0 ~= 29 then
				fail = 1
			end

			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				a0 = tgt
				invoke con.xform_identity
				a0 = spc
				invoke clear_spec

				t0 = 0
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt
				a0 = own
				a1 = spc
				invoke con.eval
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 2
				end
			end

			if fail == 0 then
				t0 = 30
				mem32[spc + con.ConstraintSpec.kind] = t0
				a0 = own
				a1 = spc
				invoke con.eval
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 3
				end
			end

			// Verify all 29 registered kinds (1..29): 20 implemented return REGI_OK,
			// 9 unimplemented solver-only kinds honestly return REGI_ERR_UNSUP!
			if fail == 0 then
				t0 = 1
				mem64[stack + frame.kind_i] = t0
				while fail == 0 do
					t0 = mem64[stack + frame.kind_i]
					if t0 >u 29 then
						break
					end
					a0 = own
					invoke con.xform_identity
					a0 = tgt
					invoke con.xform_identity
					movi @t1, T_F64_FIVE
					mem64[tgt + con.Xform.pz] = t1
					a0 = spc
					invoke clear_spec
					t0 = mem64[stack + frame.kind_i]
					mem32[spc + con.ConstraintSpec.kind] = t0
					movi @t1, T_F64_ONE
					mem64[spc + con.ConstraintSpec.influence] = t1
					mem64[spc + con.ConstraintSpec.target_ptr] = tgt
					a0 = own
					a1 = spc
					invoke con.eval
					t0 = mem64[stack + frame.kind_i]
					match t0
						when con.ConstraintKind.TRANSFORM_CACHE then
							t1 = abi0.REGI_ERR_UNSUP
							if r0 ~= t1 then
								fail = 5
							end
						when con.ConstraintKind.IK then
							t1 = abi0.REGI_ERR_UNSUP
							if r0 ~= t1 then
								fail = 5
							end
						when con.ConstraintKind.SPLINE_IK then
							t1 = abi0.REGI_ERR_UNSUP
							if r0 ~= t1 then
								fail = 5
							end
						when con.ConstraintKind.ACTION then
							t1 = abi0.REGI_ERR_UNSUP
							if r0 ~= t1 then
								fail = 5
							end
						when con.ConstraintKind.ARMATURE then
							t1 = abi0.REGI_ERR_UNSUP
							if r0 ~= t1 then
								fail = 5
							end
						when con.ConstraintKind.CAMERA_SOLVER then
							t1 = abi0.REGI_ERR_UNSUP
							if r0 ~= t1 then
								fail = 5
							end
						when con.ConstraintKind.FOLLOW_TRACK then
							t1 = abi0.REGI_ERR_UNSUP
							if r0 ~= t1 then
								fail = 5
							end
						when con.ConstraintKind.OBJECT_SOLVER then
							t1 = abi0.REGI_ERR_UNSUP
							if r0 ~= t1 then
								fail = 5
							end
						when con.ConstraintKind.RIGID_BODY_JOINT then
							t1 = abi0.REGI_ERR_UNSUP
							if r0 ~= t1 then
								fail = 5
							end
						else
							if r0 ~= abi0.REGI_OK then
								fail = 4
							end
					end
					t0 = mem64[stack + frame.kind_i]
					t0 += 1
					mem64[stack + frame.kind_i] = t0
				end
			end

			// ---- Test 2: CON_COPY_LOCATION (influence=0.5) moves (0,0,0) -> (5,10,15) toward (10,20,30) ----
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				a0 = tgt
				invoke con.xform_identity
				movi @t0, T_F64_TEN
				mem64[tgt + con.Xform.px] = t0
				movi @t0, T_F64_TWENTY
				mem64[tgt + con.Xform.py] = t0
				movi @t0, T_F64_THIRTY
				mem64[tgt + con.Xform.pz] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.COPY_LOCATION
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_HALF
				mem64[spc + con.ConstraintSpec.influence] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 10
				else
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_FIVE
					invoke fm.cmp_eq
					if r0 == 0 then
						fail = 11
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.py]
						movi @a1, T_F64_TEN
						invoke fm.cmp_eq
						if r0 == 0 then
							fail = 12
						end
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.pz]
						movi @a1, T_F64_FIFTEEN
						invoke fm.cmp_eq
						if r0 == 0 then
							fail = 13
						end
					end
				end
			end

			// ---- Test 3: CON_LIMIT_LOCATION clamps (100, -50, 5) into [-10, 10] -> (10, -10, 5) ----
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_HUNDRED
				mem64[own + con.Xform.px] = t0
				movi @t0, T_F64_NEG50
				mem64[own + con.Xform.py] = t0
				movi @t0, T_F64_FIVE
				mem64[own + con.Xform.pz] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.LIMIT_LOCATION
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				movi @t0, T_F64_NEG10
				mem64[spc + con.ConstraintSpec.min_x] = t0
				mem64[spc + con.ConstraintSpec.min_y] = t0
				mem64[spc + con.ConstraintSpec.min_z] = t0
				movi @t0, T_F64_TEN
				mem64[spc + con.ConstraintSpec.max_x] = t0
				mem64[spc + con.ConstraintSpec.max_y] = t0
				mem64[spc + con.ConstraintSpec.max_z] = t0

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 20
				else
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_TEN
					invoke fm.cmp_eq
					if r0 == 0 then
						fail = 21
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.py]
						movi @a1, T_F64_NEG10
						invoke fm.cmp_eq
						if r0 == 0 then
							fail = 22
						end
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.pz]
						movi @a1, T_F64_FIVE
						invoke fm.cmp_eq
						if r0 == 0 then
							fail = 23
						end
					end
				end
			end

			// ---- Test 4: CON_LIMIT_DISTANCE pulls (10, 0, 0) onto sphere radius 3.0 -> (3.0, 0, 0) ----
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_TEN
				mem64[own + con.Xform.px] = t0
				a0 = tgt
				invoke con.xform_identity

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.LIMIT_DISTANCE
				mem32[spc + con.ConstraintSpec.kind] = t0
				t0 = con.DistMode.INSIDE
				mem32[spc + con.ConstraintSpec.flags] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				movi @t0, T_F64_THREE
				mem64[spc + con.ConstraintSpec.dist] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 30
				else
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_THREE
					invoke test_near
					if r0 == 0 then
						fail = 31
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.py]
						a1 = T_F64_ZERO
						invoke test_near
						if r0 == 0 then
							fail = 32
						end
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.pz]
						a1 = T_F64_ZERO
						invoke test_near
						if r0 == 0 then
							fail = 33
						end
					end
				end
			end

			// ---- Test 5: CON_FLOOR prevents (0, 0, -5) from dropping below target floor z=2.0 ----
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_NEG5
				mem64[own + con.Xform.pz] = t0
				a0 = tgt
				invoke con.xform_identity
				movi @t0, T_F64_TWO
				mem64[tgt + con.Xform.pz] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.FLOOR
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 40
				else
					a0 = mem64[own + con.Xform.pz]
					movi @a1, T_F64_TWO
					invoke fm.cmp_eq
					if r0 == 0 then
						fail = 41
					end
				end
			end

			// ---- Test 6: CON_MAINTAIN_VOLUME with sz=4.0 yields sx=0.5, sy=0.5 (sx*sy*sz == 1.0) ----
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_FOUR
				mem64[own + con.Xform.sz] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.MAINTAIN_VOLUME
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 50
				else
					a0 = mem64[own + con.Xform.sx]
					movi @a1, T_F64_HALF
					invoke fm.cmp_eq
					if r0 == 0 then
						fail = 51
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.sy]
						movi @a1, T_F64_HALF
						invoke fm.cmp_eq
						if r0 == 0 then
							fail = 52
						end
					end
					if fail == 0 then
						// Verify volume sx * sy * sz == 1.0
						a0 = mem64[own + con.Xform.sx]
						a1 = mem64[own + con.Xform.sy]
						invoke fm.mul
						a0 := r0
						a1 = mem64[own + con.Xform.sz]
						invoke fm.mul
						a0 := r0
						movi @a1, T_F64_ONE
						invoke fm.cmp_eq
						if r0 == 0 then
							fail = 53
						end
					end
				end
			end

			// ---- Test 7: CON_TRACK_TO produces a valid unit quaternion (qx^2+qy^2+qz^2+qw^2 ~ 1.0) ----
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				a0 = tgt
				invoke con.xform_identity
				movi @t0, T_F64_TEN
				mem64[tgt + con.Xform.px] = t0
				movi @t0, T_F64_FIVE
				mem64[tgt + con.Xform.py] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.TRACK_TO
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 60
				else
					a0 = own
					invoke check_quat_unit
					if r0 == 0 then
						fail = 61
					end

					// Ensure rotation actually moved away from identity (|qw| != 1.0)
					if fail == 0 then
						a0 = mem64[own + con.Xform.qw]
						invoke fm.abs
						a0 := r0
						movi @a1, T_F64_ONE
						invoke test_near
						if r0 ~= 0 then
							fail = 62
						end
					end

					// Also exercise 180-deg -Z flip and +Y pole fallback branches
					if fail == 0 then
						a0 = own
						invoke con.xform_identity
						a0 = tgt
						invoke con.xform_identity
						movi @t0, T_F64_NEG10
						mem64[tgt + con.Xform.pz] = t0
						a0 = own
						a1 = spc
						invoke con.eval
						a0 = own
						invoke check_quat_unit
						if r0 == 0 then
							fail = 63
						end
					end
					if fail == 0 then
						a0 = own
						invoke con.xform_identity
						a0 = tgt
						invoke con.xform_identity
						movi @t0, T_F64_TEN
						mem64[tgt + con.Xform.py] = t0
						a0 = own
						a1 = spc
						invoke con.eval
						a0 = own
						invoke check_quat_unit
						if r0 == 0 then
							fail = 64
						end
					end
				end
			end

			// ---- Test 8: constraint_stack_eval executes a 4-constraint stack cleanly ----
			// Stack: [0] COPY_LOCATION (infl=0.5 toward (10,20,-10) -> (5,10,-5))
			//        [1] FLOOR (target z=2.0 -> (5,10,2))
			//        [2] MAINTAIN_VOLUME (sz=4.0 -> sx=0.5, sy=0.5)
			//        [3] TRACK_TO (toward target -> valid unit quat)
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_FOUR
				mem64[own + con.Xform.sz] = t0

				a0 = tgt
				invoke con.xform_identity
				movi @t0, T_F64_TEN
				mem64[tgt + con.Xform.px] = t0
				movi @t0, T_F64_TWENTY
				mem64[tgt + con.Xform.py] = t0
				movi @t0, T_F64_NEG10
				mem64[tgt + con.Xform.pz] = t0

				addr @t1, g_floor_tgt
				a0 = t1
				invoke con.xform_identity
				addr @t1, g_floor_tgt
				movi @t0, T_F64_TWO
				mem64[t1 + con.Xform.pz] = t0

				// Clear 4 specs (4 * 128 = 512 bytes)
				a0 = stk
				a1 = 512
				invoke mem.zero

				// Spec 0: COPY_LOCATION (0.5 toward tgt -> (5, 10, -5))
				t0 = con.ConstraintKind.COPY_LOCATION
				mem32[stk + 0 + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_HALF
				mem64[stk + 0 + con.ConstraintSpec.influence] = t0
				mem64[stk + 0 + con.ConstraintSpec.target_ptr] = tgt

				// Spec 1: FLOOR (floor at z=2.0 -> (5, 10, 2))
				t0 = con.ConstraintKind.FLOOR
				mem32[stk + 128 + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[stk + 128 + con.ConstraintSpec.influence] = t0
				addr @t0, g_floor_tgt
				mem64[stk + 128 + con.ConstraintSpec.target_ptr] = t0

				// Spec 2: MAINTAIN_VOLUME (sz=4 -> sx=0.5, sy=0.5)
				t0 = con.ConstraintKind.MAINTAIN_VOLUME
				mem32[stk + 256 + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[stk + 256 + con.ConstraintSpec.influence] = t0

				// Spec 3: TRACK_TO (orient toward tgt)
				t0 = con.ConstraintKind.TRACK_TO
				mem32[stk + 384 + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[stk + 384 + con.ConstraintSpec.influence] = t0
				mem64[stk + 384 + con.ConstraintSpec.target_ptr] = tgt

				a0 = own
				a1 = stk
				a2 = 4
				invoke con.stack_eval
				if r0 ~= 4 then
					fail = 70
				else
					// Check resulting position (5, 10, 2) and scale (0.5, 0.5, 4)
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_FIVE
					invoke fm.cmp_eq
					if r0 == 0 then
						fail = 71
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.pz]
						movi @a1, T_F64_TWO
						invoke fm.cmp_eq
						if r0 == 0 then
							fail = 72
						end
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.sx]
						movi @a1, T_F64_HALF
						invoke fm.cmp_eq
						if r0 == 0 then
							fail = 73
						end
					end
					if fail == 0 then
						a0 = own
						invoke check_quat_unit
						if r0 == 0 then
							fail = 74
						end
					end
				end
			end

			// ---- Bonus verification: CON_CHILD_OF & CON_STRETCH_TO ----
			if fail == 0 then
				// Child Of: parent pos=(10,0,0), scale=(2,2,2), child pos=(1,2,3) -> world (12,4,6), scale (2,2,2)
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_ONE
				mem64[own + con.Xform.px] = t0
				movi @t0, T_F64_TWO
				mem64[own + con.Xform.py] = t0
				movi @t0, T_F64_THREE
				mem64[own + con.Xform.pz] = t0

				a0 = tgt
				invoke con.xform_identity
				movi @t0, T_F64_TEN
				mem64[tgt + con.Xform.px] = t0
				movi @t0, T_F64_TWO
				mem64[tgt + con.Xform.sx] = t0
				mem64[tgt + con.Xform.sy] = t0
				mem64[tgt + con.Xform.sz] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.CHILD_OF
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 80
				else
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_TWELVE
					invoke test_near
					if r0 == 0 then
						fail = 81
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.py]
						movi @a1, T_F64_FOUR
						invoke test_near
						if r0 == 0 then
							fail = 82
						end
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.pz]
						movi @a1, T_F64_SIX
						invoke test_near
						if r0 == 0 then
							fail = 83
						end
					end
				end
			end

			// Child Of with non-identity 90-deg Z parent rotation: parent pos=(10,0,0), child pos=(1,0,0) -> world (10,1,0)
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_ONE
				mem64[own + con.Xform.px] = t0

				a0 = tgt
				invoke con.xform_identity
				movi @t0, T_F64_TEN
				mem64[tgt + con.Xform.px] = t0
				movi @t0, T_F64_SQRT1_2
				mem64[tgt + con.Xform.qz] = t0
				mem64[tgt + con.Xform.qw] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.CHILD_OF
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 84
				else
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_TEN
					invoke test_near
					if r0 == 0 then
						fail = 85
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.py]
						movi @a1, T_F64_ONE
						invoke test_near
						if r0 == 0 then
							fail = 86
						end
					end
					if fail == 0 then
						a0 = own
						invoke check_quat_unit
						if r0 == 0 then
							fail = 87
						end
					end
				end
			end

			if fail == 0 then
				// Stretch To: owner at origin, target at (0, 0, 4.0), rest_len=1.0 -> sz=4.0, sx=0.5, sy=0.5
				a0 = own
				invoke con.xform_identity
				a0 = tgt
				invoke con.xform_identity
				movi @t0, T_F64_FOUR
				mem64[tgt + con.Xform.pz] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.STRETCH_TO
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.dist] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 90
				else
					a0 = mem64[own + con.Xform.sz]
					movi @a1, T_F64_FOUR
					invoke test_near
					if r0 == 0 then
						fail = 91
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.sx]
						movi @a1, T_F64_HALF
						invoke test_near
						if r0 == 0 then
							fail = 92
						end
					end
				end
			end

			// ---- Test 9: CON_LIMIT_ROTATION clamps 90-deg Z rotation to 30 deg (and -90 deg to -30 deg) ----
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_SQRT1_2
				mem64[own + con.Xform.qz] = t0
				mem64[own + con.Xform.qw] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.LIMIT_ROTATION
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				movi @t0, T_F64_NEG_PI_6
				mem64[spc + con.ConstraintSpec.min_x] = t0
				mem64[spc + con.ConstraintSpec.min_y] = t0
				mem64[spc + con.ConstraintSpec.min_z] = t0
				movi @t0, T_F64_PI_6
				mem64[spc + con.ConstraintSpec.max_x] = t0
				mem64[spc + con.ConstraintSpec.max_y] = t0
				mem64[spc + con.ConstraintSpec.max_z] = t0

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 100
				else
					a0 = own
					invoke check_quat_unit
					if r0 == 0 then
						fail = 101
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.qx]
						a1 = T_F64_ZERO
						invoke test_near
						if r0 == 0 then
							fail = 102
						end
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.qy]
						a1 = T_F64_ZERO
						invoke test_near
						if r0 == 0 then
							fail = 103
						end
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.qz]
						movi @a1, T_F64_SIN_15
						invoke test_near
						if r0 == 0 then
							fail = 104
						end
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.qw]
						movi @a1, T_F64_COS_15
						invoke test_near
						if r0 == 0 then
							fail = 105
						end
					end
				end
			end

			// Negative clamp check: -90 deg Z -> -30 deg Z (qz == -sin(15 deg), qw == cos(15 deg))
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_NEG_SQRT1_2
				mem64[own + con.Xform.qz] = t0
				movi @t0, T_F64_SQRT1_2
				mem64[own + con.Xform.qw] = t0

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 106
				else
					a0 = mem64[own + con.Xform.qz]
					movi @a1, T_F64_NEG_SIN_15
					invoke test_near
					if r0 == 0 then
						fail = 107
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.qw]
						movi @a1, T_F64_COS_15
						invoke test_near
						if r0 == 0 then
							fail = 108
						end
					end
				end
			end

			// ---- Test 10: CON_TRANSFORM linearly maps source range [0..10, 0..4] -> dest [100..200] ----
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_THREE
				mem64[own + con.Xform.pz] = t0

				a0 = tgt
				invoke con.xform_identity
				movi @t0, T_F64_FIVE
				mem64[tgt + con.Xform.px] = t0
				movi @t0, T_F64_TWO
				mem64[tgt + con.Xform.py] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.TRANSFORM
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				movi @t0, T_F64_TEN
				mem64[spc + con.ConstraintSpec.max_x] = t0
				movi @t0, T_F64_FOUR
				mem64[spc + con.ConstraintSpec.max_y] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt
				movi @t0, T_F64_HUNDRED
				mem64[spc + con.ConstraintSpec.extra + 0] = t0
				movi @t0, T_F64_200
				mem64[spc + con.ConstraintSpec.extra + 8] = t0

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 110
				else
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_150
					invoke test_near
					if r0 == 0 then
						fail = 111
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.py]
						movi @a1, T_F64_150
						invoke test_near
						if r0 == 0 then
							fail = 112
						end
					end
					if fail == 0 then
						// Z span == 0, so owner.pz remains untouched at 3.0
						a0 = mem64[own + con.Xform.pz]
						movi @a1, T_F64_THREE
						invoke test_near
						if r0 == 0 then
							fail = 113
						end
					end
				end

				// Clamping vs FLAG_EXTRAPOLATE when target.px = 15.0 (t = 1.5)
				if fail == 0 then
					movi @t0, T_F64_FIFTEEN
					mem64[tgt + con.Xform.px] = t0
					a0 = own
					a1 = spc
					invoke con.eval
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_200
					invoke test_near
					if r0 == 0 then
						fail = 114
					end
				end
				if fail == 0 then
					t0 = con.FLAG_EXTRAPOLATE
					mem32[spc + con.ConstraintSpec.flags] = t0
					a0 = own
					a1 = spc
					invoke con.eval
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_250
					invoke test_near
					if r0 == 0 then
						fail = 115
					end
				end
			end

			// ---- Test 11: CON_PIVOT rotates offset (2,0,0)-(1,0,0)=(1,0,0) by 90 deg Z -> (1,1,0) ----
			if fail == 0 then
				a0 = own
				invoke con.xform_identity
				movi @t0, T_F64_TWO
				mem64[own + con.Xform.px] = t0
				movi @t0, T_F64_SQRT1_2
				mem64[own + con.Xform.qz] = t0
				mem64[own + con.Xform.qw] = t0

				a0 = tgt
				invoke con.xform_identity
				movi @t0, T_F64_ONE
				mem64[tgt + con.Xform.px] = t0

				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.PIVOT
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				mem64[spc + con.ConstraintSpec.target_ptr] = tgt

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 120
				else
					a0 = mem64[own + con.Xform.px]
					movi @a1, T_F64_ONE
					invoke test_near
					if r0 == 0 then
						fail = 121
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.py]
						movi @a1, T_F64_ONE
						invoke test_near
						if r0 == 0 then
							fail = 122
						end
					end
					if fail == 0 then
						a0 = mem64[own + con.Xform.pz]
						a1 = T_F64_ZERO
						invoke test_near
						if r0 == 0 then
							fail = 123
						end
					end
					if fail == 0 then
						a0 = own
						invoke check_quat_unit
						if r0 == 0 then
							fail = 124
						end
					end
				end
			end

			// ---- Test 12: CON_LIMIT_ROTATION gimbal lock at Ry(+pi/2)*Rx(1.0) and Ry(-pi/2)*Rx(1.0) ----
			// Wide unclamped limits [-pi, +pi] must preserve rotation with |dot(q_in, q_out)| > 0.999999!
			if fail == 0 then
				a0 = spc
				invoke clear_spec
				t0 = con.ConstraintKind.LIMIT_ROTATION
				mem32[spc + con.ConstraintSpec.kind] = t0
				movi @t0, T_F64_ONE
				mem64[spc + con.ConstraintSpec.influence] = t0
				movi @t0, T_F64_NEG_PI
				mem64[spc + con.ConstraintSpec.min_x] = t0
				mem64[spc + con.ConstraintSpec.min_y] = t0
				mem64[spc + con.ConstraintSpec.min_z] = t0
				movi @t0, T_F64_PI
				mem64[spc + con.ConstraintSpec.max_x] = t0
				mem64[spc + con.ConstraintSpec.max_y] = t0
				mem64[spc + con.ConstraintSpec.max_z] = t0

				// 12a. +pi/2 gimbal pole: Ry(+pi/2) * Rx(1.0)
				a0 = own
				invoke con.xform_identity
				movi @t0, T_QP_X
				mem64[own + con.Xform.qx] = t0
				movi @t0, T_QP_Y
				mem64[own + con.Xform.qy] = t0
				movi @t0, T_QP_Z
				mem64[own + con.Xform.qz] = t0
				movi @t0, T_QP_W
				mem64[own + con.Xform.qw] = t0

				a0 = own
				a1 = spc
				invoke con.eval
				if r0 ~= abi0.REGI_OK then
					fail = 130
				else
					a0 = mem64[own + con.Xform.qx]
					movi @a1, T_QP_X
					invoke fm.mul
					mem64[stack + frame.qacc] = r0
					a0 = mem64[own + con.Xform.qy]
					movi @a1, T_QP_Y
					invoke fm.mul
					a1 = r0
					a0 = mem64[stack + frame.qacc]
					invoke fm.add
					mem64[stack + frame.qacc] = r0
					a0 = mem64[own + con.Xform.qz]
					movi @a1, T_QP_Z
					invoke fm.mul
					a1 = r0
					a0 = mem64[stack + frame.qacc]
					invoke fm.add
					mem64[stack + frame.qacc] = r0
					a0 = mem64[own + con.Xform.qw]
					movi @a1, T_QP_W
					invoke fm.mul
					a1 = r0
					a0 = mem64[stack + frame.qacc]
					invoke fm.add
					a0 := r0
					invoke fm.abs
					a0 := r0
					movi @a1, T_F64_DOT_TOL
					invoke fm.cmp_gt
					if r0 == 0 then
						fail = 131
					end
				end

				// 12b. -pi/2 gimbal pole: Ry(-pi/2) * Rx(1.0)
				if fail == 0 then
					a0 = own
					invoke con.xform_identity
					movi @t0, T_QN_X
					mem64[own + con.Xform.qx] = t0
					movi @t0, T_QN_Y
					mem64[own + con.Xform.qy] = t0
					movi @t0, T_QN_Z
					mem64[own + con.Xform.qz] = t0
					movi @t0, T_QN_W
					mem64[own + con.Xform.qw] = t0

					a0 = own
					a1 = spc
					invoke con.eval
					if r0 ~= abi0.REGI_OK then
						fail = 132
					else
						a0 = mem64[own + con.Xform.qx]
						movi @a1, T_QN_X
						invoke fm.mul
						mem64[stack + frame.qacc] = r0
						a0 = mem64[own + con.Xform.qy]
						movi @a1, T_QN_Y
						invoke fm.mul
						a1 = r0
						a0 = mem64[stack + frame.qacc]
						invoke fm.add
						mem64[stack + frame.qacc] = r0
						a0 = mem64[own + con.Xform.qz]
						movi @a1, T_QN_Z
						invoke fm.mul
						a1 = r0
						a0 = mem64[stack + frame.qacc]
						invoke fm.add
						mem64[stack + frame.qacc] = r0
						a0 = mem64[own + con.Xform.qw]
						movi @a1, T_QN_W
						invoke fm.mul
						a1 = r0
						a0 = mem64[stack + frame.qacc]
						invoke fm.add
						a0 := r0
						invoke fm.abs
						a0 := r0
						movi @a1, T_F64_DOT_TOL
						invoke fm.cmp_gt
						if r0 == 0 then
							fail = 133
						end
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
emit fb.text
emit m3d.text
emit linux.text
emit vm.text
emit fm.text
emit con.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_constraints (29 kinds: 20 real incl limit_rot/transform/pivot + 9 REGI_ERR_UNSUP, multi-constraint stack)\n"
s_pass_end:

emit con.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_owner:     reserve con.Xform, align=16
g_target:    reserve con.Xform, align=16
g_floor_tgt: reserve con.Xform, align=16
g_spec:      reserve con.ConstraintSpec, align=64
g_stack:     reserve u8[512], align=64
mem_end:
end
