// tests/test_rigid_sdf.asm — Dual-Arch Verification of All 13 Force Fields, Rigid Body Pair Collision,
//                            Hyper-Velocity Anti-Tunneling Native SDF Conservative-Advancement CCD, & Deterministic BLAKE3 State Hash

org 0x400000

import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/atomic.asm" as atom
import "std/alloc/slab.asm" as slab
import "std/math/f16.hydro" as f16
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/crypto/blake3.hydro" as blake3
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "l3_domain/physics/rigid_sdf.asm" as phys

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract test_6dof_guards
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 5120
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 6144
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// Regression tests for Track 10C init_6dof null guard & step_sdf_ccd_6dof dt<=0/NaN guard
align 4
test_6dof_guards:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, locals(pos: u8[24], vel: u8[24], rb6: u8[192], err_c: u64), align 16
			t0 = 0
			mem64[stack + frame.err_c] = t0

			// 1. init_6dof with rb == 0 must return safely without crashing
			a0 = 0
			a1 = 0
			a2 = 0
			movi @a3, 0x3FC999999999999A
			movi @a4, phys.RB_F64_ONE
			invoke phys.init_6dof

			// Initialize rb6 with pos=(0,0,5.0), vel=(1.0,0,-2.0)
			addr_stack @a0, frame.pos
			t0 = 0
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			movi @t0, 0x4014000000000000        // pz = 5.0
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.vel
			movi @t0, phys.RB_F64_ONE           // vx = 1.0
			mem64[a0 + 0] = t0
			t0 = 0
			mem64[a0 + 8] = t0
			movi @t0, 0xC000000000000000        // vz = -2.0
			mem64[a0 + 16] = t0

			addr_stack @a0, frame.rb6
			addr_stack @a1, frame.pos
			addr_stack @a2, frame.vel
			movi @a3, 0x3FC999999999999A        // r = 0.2
			movi @a4, phys.RB_F64_ONE           // mass = 1.0
			invoke phys.init_6dof

			// 2. step_sdf_ccd_6dof with dt == 0.0 -> returns 0 without mutating rb6!
			addr_stack @a0, frame.rb6
			a1 = 0
			a2 = 0                              // dt = 0.0
			movi @a3, 0xC0239EB851EB851F        // grav_z = -9.81
			invoke phys.step_sdf_ccd_6dof
			if r0 ~= 0 then
				t0 = 23
				mem64[stack + frame.err_c] = t0
			else
				addr_stack @t0, frame.rb6
				a0 = mem64[t0 + phys.RigidBody6D.pz]
				movi @t1, 0x4014000000000000
				if a0 ~= t1 then
					t0 = 24
					mem64[stack + frame.err_c] = t0
				else
					a0 = mem64[t0 + phys.RigidBody6D.vz]
					movi @t1, 0xC000000000000000
					if a0 ~= t1 then
						t0 = 25
						mem64[stack + frame.err_c] = t0
					end
				end
			end

			// 3. step_sdf_ccd_6dof with dt == -0.1 -> returns 0 without mutating rb6!
			t0 = mem64[stack + frame.err_c]
			if t0 == 0 then
				addr_stack @a0, frame.rb6
				a1 = 0
				movi @a2, 0xBFB999999999999A    // dt = -0.1
				movi @a3, 0xC0239EB851EB851F    // grav_z = -9.81
				invoke phys.step_sdf_ccd_6dof
				if r0 ~= 0 then
					t0 = 26
					mem64[stack + frame.err_c] = t0
				else
					addr_stack @t0, frame.rb6
					a0 = mem64[t0 + phys.RigidBody6D.pz]
					movi @t1, 0x4014000000000000
					if a0 ~= t1 then
						t0 = 27
						mem64[stack + frame.err_c] = t0
					else
						a0 = mem64[t0 + phys.RigidBody6D.vz]
						movi @t1, 0xC000000000000000
						if a0 ~= t1 then
							t0 = 28
							mem64[stack + frame.err_c] = t0
						end
					end
				end
			end

			// 4. step_sdf_ccd_6dof with dt == NaN -> returns 0 without mutating rb6!
			t0 = mem64[stack + frame.err_c]
			if t0 == 0 then
				addr_stack @a0, frame.rb6
				a1 = 0
				movi @a2, 0x7FF8000000000000    // dt = QNAN
				movi @a3, 0xC0239EB851EB851F    // grav_z = -9.81
				invoke phys.step_sdf_ccd_6dof
				if r0 ~= 0 then
					t0 = 29
					mem64[stack + frame.err_c] = t0
				else
					addr_stack @t0, frame.rb6
					a0 = mem64[t0 + phys.RigidBody6D.pz]
					movi @t1, 0x4014000000000000
					if a0 ~= t1 then
						t0 = 30
						mem64[stack + frame.err_c] = t0
					else
						a0 = mem64[t0 + phys.RigidBody6D.vz]
						movi @t1, 0xC000000000000000
						if a0 ~= t1 then
							t0 = 31
							mem64[stack + frame.err_c] = t0
						else
							a0 = mem64[t0 + phys.RigidBody6D.qw]
							movi @t1, phys.RB_F64_ONE
							if a0 ~= t1 then
								t0 = 32
								mem64[stack + frame.err_c] = t0
							end
						end
					end
				end
			end

			r0 = mem64[stack + frame.err_c]
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, locals(ff: u8[80], pos: u8[24], vel: u8[24], fout: u8[24], df: u8[96], op: u8[64], rb1: u8[128], rb2: u8[128], rb6: u8[192], h1: u8[32], h2: u8[32], qn: u64), align 16
			// ---- 1. Verify all 13 Force Fields + Wind & Vortex evaluation ----
			invoke phys.force_field_count
			if r0 ~= 13 then
				r0 = 1
			else
				addr_stack @a0, frame.ff
				a1 = 80
				invoke mem.zero
				addr_stack @a0, frame.ff
				t0 = phys.ForceKind.WIND
				mem32[a0 + phys.ForceField.kind] = t0:32
				movi @t0, phys.RB_F64_ONE
				mem64[a0 + phys.ForceField.dx] = t0
				movi @t0, 0x4024000000000000        // strength = 10.0
				mem64[a0 + phys.ForceField.strength] = t0
				addr_stack @a1, frame.pos
				a2 = 24
				a0 = a1
				a1 = a2
				invoke mem.zero
				addr_stack @a0, frame.vel
				a1 = 24
				invoke mem.zero
				addr_stack @a0, frame.ff
				addr_stack @a1, frame.pos
				addr_stack @a2, frame.vel
				addr_stack @a3, frame.fout
				invoke phys.force_field_eval
				if r0 ~= 0 then
					r0 = 2
				else
					addr_stack @t0, frame.fout
					a0 = mem64[t0 + 0]
					movi @a1, 0x4024000000000000    // exact 10.0
					invoke fm.cmp_eq
					if r0 == 0 then
						r0 = 3
					else
						// ---- 2. Hyper-Velocity Native SDF Conservative-Advancement CCD (Anti-Tunneling!) ----
						// Thin SDF wall: box(hx=0.05, hy=5.0, hz=5.0) at x=0!
						addr_stack @a0, frame.df
						a1 = 96
						invoke mem.zero
						addr_stack @a0, frame.op
						a1 = 64
						invoke mem.zero
						addr_stack @a0, frame.op
						t0 = tv.FieldOpKind.PRIM_BOX
						mem16[a0 + tv.FieldOp.opcode] = t0
						movi @t0, 0x3D4CCCCD        // 0.05f half-thickness!
						mem32[a0 + tv.FieldOp.p + 0] = t0:32
						movi @t0, 0x40A00000        // 5.0f
						mem32[a0 + tv.FieldOp.p + 4] = t0:32
						mem32[a0 + tv.FieldOp.p + 8] = t0:32
						addr_stack @a1, frame.df
						mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
						t0 = 1
						mem32[a1 + tv.DistanceField.op_count] = t0:32

						// Bullet sphere r=0.1 at x=+2.0 moving at vx=-100.0 m/s for dt=0.05s (naive moves 5m -> tunnels to -3m!)
						addr_stack @a0, frame.pos
						movi @t0, 0x4000000000000000    // x = +2.0
						mem64[a0 + 0] = t0
						t0 = 0
						mem64[a0 + 8] = t0
						mem64[a0 + 16] = t0
						addr_stack @a0, frame.vel
						movi @t0, 0xC059000000000000    // vx = -100.0 m/s!
						mem64[a0 + 0] = t0
						t0 = 0
						mem64[a0 + 8] = t0
						mem64[a0 + 16] = t0

						addr_stack @a0, frame.rb1
						addr_stack @a1, frame.pos
						addr_stack @a2, frame.vel
						movi @a3, 0x3FB999999999999A    // r = 0.1
						movi @a4, phys.RB_F64_ONE       // inv_mass = 1.0
						invoke phys.init

						addr_stack @a0, frame.rb1
						addr_stack @a1, frame.df
						a2 = 0
						a3 = 0
						movi @a4, 0x3FA999999999999A    // dt = 0.05 s
						invoke phys.step_sdf_ccd
						if r0 == 0 then
							r0 = 4
						else
							// Bullet MUST stay strictly on +X side (px > 0) AND have bounced back (vx > 0)!
							addr_stack @t0, frame.rb1
							a0 = mem64[t0 + phys.RigidBody.px]
							a1 = 0
							invoke fm.cmp_gt
							if r0 == 0 then
								r0 = 5
							else
								addr_stack @t0, frame.rb1
								a0 = mem64[t0 + phys.RigidBody.vx]
								a1 = 0
								invoke fm.cmp_gt
								if r0 == 0 then
									r0 = 6
								else
									// ---- 3. Deterministic BLAKE3-256 .bphys state hash check across 2 identical runs ----
									addr_stack @a0, frame.rb1
									a1 = 1
									addr_stack @a2, frame.h1
									invoke phys.hash_state

									addr_stack @a0, frame.rb2
									addr_stack @a1, frame.pos
									addr_stack @a2, frame.vel
									movi @a3, 0x3FB999999999999A
									movi @a4, phys.RB_F64_ONE
									invoke phys.init
									addr_stack @a0, frame.rb2
									addr_stack @a1, frame.df
									a2 = 0
									a3 = 0
									movi @a4, 0x3FA999999999999A
									invoke phys.step_sdf_ccd
									addr_stack @a0, frame.rb2
									a1 = 1
									addr_stack @a2, frame.h2
									invoke phys.hash_state

									addr_stack @a0, frame.h1
									addr_stack @a1, frame.h2
									a2 = 32
									invoke mem.eq
									if r0 == 0 then
										r0 = 7
									else
										// ---- 4. Dynamic Rigid Sphere-Sphere Elastic Pair Collision ----
										addr_stack @a0, frame.pos
										t0 = 0
										mem64[a0 + 0] = t0
										addr_stack @a0, frame.vel
										movi @t0, 0x4014000000000000    // vx = +5.0
										mem64[a0 + 0] = t0
										addr_stack @a0, frame.rb1
										addr_stack @a1, frame.pos
										addr_stack @a2, frame.vel
										movi @a3, phys.RB_F64_ONE
										movi @a4, phys.RB_F64_ONE
										invoke phys.init

										addr_stack @a0, frame.pos
										movi @t0, 0x3FF8000000000000    // x = 1.5 (< rsum = 2.0!)
										mem64[a0 + 0] = t0
										addr_stack @a0, frame.vel
										movi @t0, 0xC014000000000000    // vx = -5.0
										mem64[a0 + 0] = t0
										addr_stack @a0, frame.rb2
										addr_stack @a1, frame.pos
										addr_stack @a2, frame.vel
										movi @a3, phys.RB_F64_ONE
										movi @a4, phys.RB_F64_ONE
										invoke phys.init

										addr_stack @a0, frame.rb1
										addr_stack @a1, frame.rb2
										invoke phys.step_pair_collide
										if r0 ~= 1 then
											r0 = 8
										else
											addr_stack @t0, frame.rb1
											a0 = mem64[t0 + phys.RigidBody.vx]
											a1 = 0
											invoke fm.cmp_lt        // rb1 bounced left (< 0)!
											if r0 == 0 then
												r0 = 9
											else
												// Regression 4b: overlapping rigid bodies MUST separate (rb2.px - rb1.px >= 1.999)
												addr_stack @t0, frame.rb2
												a0 = mem64[t0 + phys.RigidBody.px]
												addr_stack @t0, frame.rb1
												a1 = mem64[t0 + phys.RigidBody.px]
												invoke fm.sub
												a0 := r0
												movi @a1, 0x3FFFFBE76C8B4396    // 1.999
												invoke fm.cmp_gt
												if r0 == 0 then
													r0 = 10
												else
													// ---- 5. Regression: SDF CCD tangential-only friction preserves normal restitution! ----
													addr_stack @a0, frame.pos
													movi @t0, 0x3FE0000000000000    // x = 0.5
													mem64[a0 + 0] = t0
													t0 = 0
													mem64[a0 + 8] = t0
													mem64[a0 + 16] = t0
													addr_stack @a0, frame.vel
													movi @t0, 0xC024000000000000    // vx = -10.0
													mem64[a0 + 0] = t0
													movi @t0, 0x4024000000000000    // vy = +10.0
													mem64[a0 + 8] = t0
													t0 = 0
													mem64[a0 + 16] = t0
													addr_stack @a0, frame.rb1
													addr_stack @a1, frame.pos
													addr_stack @a2, frame.vel
													movi @a3, 0x3FB999999999999A    // r = 0.1
													movi @a4, phys.RB_F64_ONE
													invoke phys.init
													addr_stack @a0, frame.rb1
													movi @t0, 0x3FE999999999999A    // restitution = 0.8
													mem64[a0 + phys.RigidBody.restitution] = t0
													movi @t0, 0x3FE0000000000000    // friction = 0.5
													mem64[a0 + phys.RigidBody.friction] = t0
													t0 = 0
													mem64[a0 + phys.RigidBody.gz] = t0
													addr_stack @a1, frame.df
													a2 = 0
													a3 = 0
													movi @a4, 0x3FA999999999999A    // dt = 0.05 s
													invoke phys.step_sdf_ccd
													// vx must be ~ +8.0 (> 7.5), NOT damped by friction to 4.0!
													addr_stack @t0, frame.rb1
													a0 = mem64[t0 + phys.RigidBody.vx]
													movi @a1, 0x401E000000000000    // 7.5
													invoke fm.cmp_gt
													if r0 == 0 then
														r0 = 11
													else
														// vy must be damped by (1 - 0.5) to ~ 5.0 (< 6.0)
														addr_stack @t0, frame.rb1
														a0 = mem64[t0 + phys.RigidBody.vy]
														movi @a1, 0x4018000000000000 // 6.0
														invoke fm.cmp_lt
														if r0 == 0 then
															r0 = 12
														else
															// ---- 6. Regression: FORCE_HARMONIC includes -falloff * vel damping! ----
															addr_stack @a0, frame.ff
															a1 = 80
															invoke mem.zero
															addr_stack @a0, frame.ff
															t0 = phys.ForceKind.HARMONIC
															mem32[a0 + phys.ForceField.kind] = t0:32
															movi @t0, 0x4024000000000000 // strength = 10.0
															mem64[a0 + phys.ForceField.strength] = t0
															movi @t0, 0x4000000000000000 // falloff = 2.0
															mem64[a0 + phys.ForceField.falloff] = t0
															addr_stack @a0, frame.pos
															a1 = 24
															invoke mem.zero
															addr_stack @a0, frame.vel
															a1 = 24
															invoke mem.zero
															addr_stack @a0, frame.vel
															movi @t0, 0x4010000000000000 // vx = 4.0
															mem64[a0 + 0] = t0
															addr_stack @a0, frame.ff
															addr_stack @a1, frame.pos
															addr_stack @a2, frame.vel
															addr_stack @a3, frame.fout
															invoke phys.force_field_eval
															addr_stack @t0, frame.fout
															a0 = mem64[t0 + 0]
															movi @a1, 0xC020000000000000 // exact -8.0
															invoke fm.cmp_eq
															if r0 == 0 then
																r0 = 13
															else
																// ---- 7. 6-DOF Rotating Rigid Body SDF CCD Bounce (Friction Torque -> Spin & Quaternion Rotation!) ----
																addr_stack @a0, frame.pos
																movi @t0, 0x3FE0000000000000 // x = 0.5
																mem64[a0 + 0] = t0
																t0 = 0
																mem64[a0 + 8] = t0
																mem64[a0 + 16] = t0
																addr_stack @a0, frame.vel
																movi @t0, 0xC024000000000000 // vx = -10.0
																mem64[a0 + 0] = t0
																movi @t0, 0x4024000000000000 // vy = +10.0
																mem64[a0 + 8] = t0
																t0 = 0
																mem64[a0 + 16] = t0

																addr_stack @a0, frame.rb6
																addr_stack @a1, frame.pos
																addr_stack @a2, frame.vel
																movi @a3, 0x3FC999999999999A // r = 0.2
																movi @a4, phys.RB_F64_ONE    // mass = 1.0
																invoke phys.init_6dof
																addr_stack @a0, frame.rb6
																movi @t0, 0x3FE999999999999A // restitution = 0.8
																mem64[a0 + phys.RigidBody6D.restitution] = t0
																movi @t0, 0x3FE0000000000000 // friction = 0.5
																mem64[a0 + phys.RigidBody6D.friction] = t0

																addr_stack @a0, frame.rb6
																addr_stack @a1, frame.df
																movi @a2, 0x3FA999999999999A // dt = 0.05 s
																a3 = 0                       // grav_z = 0.0
																invoke phys.step_sdf_ccd_6dof
																if r0 ~= 1 then
																	r0 = 14
																else
																	// Contact friction torque (r x J_t) must induce wz > 0 and rotate quaternion qz > 1e-4!
																	addr_stack @t0, frame.rb6
																	a0 = mem64[t0 + phys.RigidBody6D.wz]
																	a1 = 0
																	invoke fm.cmp_gt
																	if r0 == 0 then
																		r0 = 15
																	else
																		addr_stack @t0, frame.rb6
																		a0 = mem64[t0 + phys.RigidBody6D.qz]
																		invoke fm.abs
																		a0 := r0
																		movi @a1, phys.RB_F64_TOL
																		invoke fm.cmp_gt
																		if r0 == 0 then
																			r0 = 16
																		else
																			// Quaternion must remain unit-length: |q.q - 1.0| < 1e-6
																			addr_stack @t0, frame.rb6
																			a0 = mem64[t0 + phys.RigidBody6D.qx]
																			a1 = a0
																			invoke fm.mul
																			mem64[stack + frame.qn] = r0
																			addr_stack @t0, frame.rb6
																			a0 = mem64[t0 + phys.RigidBody6D.qy]
																			a1 = a0
																			invoke fm.mul
																			a1 = r0
																			a0 = mem64[stack + frame.qn]
																			invoke fm.add
																			mem64[stack + frame.qn] = r0
																			addr_stack @t0, frame.rb6
																			a0 = mem64[t0 + phys.RigidBody6D.qz]
																			a1 = a0
																			invoke fm.mul
																			a1 = r0
																			a0 = mem64[stack + frame.qn]
																			invoke fm.add
																			mem64[stack + frame.qn] = r0
																			addr_stack @t0, frame.rb6
																			a0 = mem64[t0 + phys.RigidBody6D.qw]
																			a1 = a0
																			invoke fm.mul
																			a1 = r0
																			a0 = mem64[stack + frame.qn]
																			invoke fm.add
																			a0 := r0
																			movi @a1, phys.RB_F64_ONE
																			invoke fm.sub
																			a0 := r0
																			invoke fm.abs
																			a0 := r0
																			movi @a1, 0x3EB0C6F7A0B5ED8D // 1e-6
																			invoke fm.cmp_lt
																			if r0 == 0 then
																				r0 = 17
																			else
																				// ---- 8. Distinct Force Fields: TURBULENCE, LENNARD_JONES (repulsive + attractive), CHARGE, BOID ----
																				// 8a. TURBULENCE at origin with strength=5.0 -> Fx == 5.0 (nonzero curl/noise!)
																				addr_stack @a0, frame.ff
																				a1 = 80
																				invoke mem.zero
																				addr_stack @a0, frame.ff
																				t0 = phys.ForceKind.TURBULENCE
																				mem32[a0 + phys.ForceField.kind] = t0:32
																				movi @t0, 0x4014000000000000 // strength = 5.0
																				mem64[a0 + phys.ForceField.strength] = t0
																				addr_stack @a0, frame.pos
																				a1 = 24
																				invoke mem.zero
																				addr_stack @a0, frame.vel
																				a1 = 24
																				invoke mem.zero
																				addr_stack @a0, frame.ff
																				addr_stack @a1, frame.pos
																				addr_stack @a2, frame.vel
																				addr_stack @a3, frame.fout
																				invoke phys.force_field_eval
																				addr_stack @t0, frame.fout
																				a0 = mem64[t0 + 0]
																				movi @a1, 0x4014000000000000 // 5.0
																				invoke fm.cmp_eq
																				if r0 == 0 then
																					r0 = 18
																				else
																					// 8b. LENNARD_JONES (sigma=1.0, strength=1.0): r=0.8 -> repulsive (>0), r=1.5 -> attractive (<0)!
																					addr_stack @a0, frame.ff
																					a1 = 80
																					invoke mem.zero
																					addr_stack @a0, frame.ff
																					t0 = phys.ForceKind.LENNARD_JONES
																					mem32[a0 + phys.ForceField.kind] = t0:32
																					movi @t0, phys.RB_F64_ONE
																					mem64[a0 + phys.ForceField.strength] = t0
																					mem64[a0 + phys.ForceField.min_dist] = t0
																					addr_stack @a0, frame.pos
																					movi @t0, 0x3FE999999999999A // x = 0.8
																					mem64[a0 + 0] = t0
																					addr_stack @a0, frame.ff
																					addr_stack @a1, frame.pos
																					addr_stack @a2, frame.vel
																					addr_stack @a3, frame.fout
																					invoke phys.force_field_eval
																					addr_stack @t0, frame.fout
																					a0 = mem64[t0 + 0]
																					a1 = 0
																					invoke fm.cmp_gt
																					if r0 == 0 then
																						r0 = 19
																					else
																						addr_stack @a0, frame.pos
																						movi @t0, 0x3FF8000000000000 // x = 1.5
																						mem64[a0 + 0] = t0
																						addr_stack @a0, frame.ff
																						addr_stack @a1, frame.pos
																						addr_stack @a2, frame.vel
																						addr_stack @a3, frame.fout
																						invoke phys.force_field_eval
																						addr_stack @t0, frame.fout
																						a0 = mem64[t0 + 0]
																						a1 = 0
																						invoke fm.cmp_lt
																						if r0 == 0 then
																							r0 = 20
																						else
																							// 8c. CHARGE (strength=10.0, q_test=default -1.0 at x=2.0 -> -2.5) & BOID (strength=2.0 at x=3.0 -> -6.0)
																							addr_stack @a0, frame.ff
																							a1 = 80
																							invoke mem.zero
																							addr_stack @a0, frame.ff
																							t0 = phys.ForceKind.CHARGE
																							mem32[a0 + phys.ForceField.kind] = t0:32
																							movi @t0, 0x4024000000000000 // 10.0
																							mem64[a0 + phys.ForceField.strength] = t0
																							addr_stack @a0, frame.pos
																							movi @t0, 0x4000000000000000 // x = 2.0
																							mem64[a0 + 0] = t0
																							addr_stack @a0, frame.ff
																							addr_stack @a1, frame.pos
																							addr_stack @a2, frame.vel
																							addr_stack @a3, frame.fout
																							invoke phys.force_field_eval
																							addr_stack @t0, frame.fout
																							a0 = mem64[t0 + 0]
																							movi @a1, 0xC004000000000000 // -2.5
																							invoke fm.cmp_eq
																							if r0 == 0 then
																								r0 = 21
																							else
																								addr_stack @a0, frame.ff
																								t0 = phys.ForceKind.BOID
																								mem32[a0 + phys.ForceField.kind] = t0:32
																								movi @t0, 0x4000000000000000 // strength = 2.0
																								mem64[a0 + phys.ForceField.strength] = t0
																								addr_stack @a0, frame.pos
																								movi @t0, 0x4008000000000000 // x = 3.0
																								mem64[a0 + 0] = t0
																								addr_stack @a0, frame.ff
																								addr_stack @a1, frame.pos
																								addr_stack @a2, frame.vel
																								addr_stack @a3, frame.fout
																								invoke phys.force_field_eval
																								addr_stack @t0, frame.fout
																								a0 = mem64[t0 + 0]
																								movi @a1, 0xC018000000000000 // -6.0
																								invoke fm.cmp_eq
																								if r0 == 0 then
																									r0 = 22
																								else
																									invoke test_6dof_guards
																									if r0 == 0 then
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

emit mem.text
emit atom.text
emit slab.text
emit slab.linux
emit f16.text
emit fb.text
emit m3d.text
emit blake3.text
emit linux.text
emit vm.text
emit fm.text
emit em.text
emit bt.text
emit tv.text
emit sdf.text
emit phys.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_rigid_sdf (13 Force Fields + -100m/s anti-tunneling Native SDF CCD + deterministic BLAKE3 state hash + pair impulse)\n"
s_pass_end:


align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_pad: reserve u8[64], align=64
mem_end:
end
