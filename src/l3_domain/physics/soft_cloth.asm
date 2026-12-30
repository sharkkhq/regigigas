// src/l3_domain/physics/soft_cloth.asm — Layer 3: XPBD Cloth & Soft Body, FTL Hair Strands & Dynamic Paint
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Provides:
//   - particle_init:      Initialize an IEEE-754 f64 Particle (inv_mass == 0.0 => pinned)
//   - xpbd_step_cloth:    Substepped XPBD cloth/soft-body solver with distance constraints,
//                         wind, floor plane collision, and optional sphere collider
//   - hair_step_strand:   Inextensible Follow-The-Leader (FTL) hair strand solver pinned at root
//   - dynpaint_stamp:     Smooth quartic falloff Dynamic Paint wetness stamp [0..1] onto EditMesh
//   - cloth_sync_to_mesh: Copy Particle positions back into EditMesh SoA vertex arrays
//   - drape_mesh:         Arbitrary-EditMesh XPBD cloth simulation with dynamic particle/edge allocation

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/math/f64_bits.hydro" as fb
import "std/mem.hydro" as mem
import "std/os/vm.asm" as vm

// ---- Local IEEE-754 f64 Constants ----
SC_F64_ZERO  = 0x0000000000000000
SC_F64_ONE   = 0x3FF0000000000000
SC_F64_EPS   = 0x3D719799812DEA11       // 1e-12
SC_HAIR_DAMP = 0x3FEFAE147AE147AE       // 0.99
SC_F64_DT_60 = 0x3F91111111111111       // 1/60
SC_F64_GRAVZ = 0xC0239EB851EB851F       // -9.81
SC_F64_DAMP  = 0x3FEFD70A3D70A3D7       // 0.995
SC_F64_NO_FL = 0xC1CDCD6500000000       // -1e9 (free-fall default floor when no sphere collider)
DRAPE_MAX_ST = 2000

// ---- 1. Simulation Particle (80 bytes; all IEEE-754 f64 bit-patterns) ----
// inv_mass == 0.0 means pinned (infinite mass).
struct Particle, layout=c
	px:       u64                       // +0   current position X
	py:       u64                       // +8   current position Y
	pz:       u64                       // +16  current position Z
	prev_x:   u64                       // +24  previous substep position X
	prev_y:   u64                       // +32  previous substep position Y
	prev_z:   u64                       // +40  previous substep position Z
	vx:       u64                       // +48  velocity X
	vy:       u64                       // +56  velocity Y
	vz:       u64                       // +64  velocity Z
	inv_mass: u64                       // +72  1/m (0.0 => pinned)
end
assert Particle.SIZE == 80

// ---- 2. XPBD Distance Constraint (32 bytes) ----
struct DistConstraint, layout=c
	i0:         u32                     // +0   particle index 0
	i1:         u32                     // +4   particle index 1
	rest_len:   u64                     // +8   f64 rest length
	compliance: u64                     // +16  f64 XPBD compliance alpha_tilde (>= 0.0)
	_pad:       u64                     // +24
end
assert DistConstraint.SIZE == 32

// ---- 3. Cloth Simulation Parameters (96 bytes) ----
struct ClothParams, layout=c
	dt:         u64                     // +0   f64 frame timestep
	gx:         u64                     // +8   f64 gravity X
	gy:         u64                     // +16  f64 gravity Y
	gz:         u64                     // +24  f64 gravity Z
	damping:    u64                     // +32  f64 velocity damping per substep
	floor_z:    u64                     // +40  f64 horizontal floor height
	sph_cx:     u64                     // +48  f64 sphere collider center X
	sph_cy:     u64                     // +56  f64 sphere collider center Y
	sph_cz:     u64                     // +64  f64 sphere collider center Z
	sph_r:      u64                     // +72  f64 sphere collider radius
	wind_x:     u64                     // +80  f64 wind acceleration X
	substeps:   u32                     // +88  XPBD substep count (>= 1)
	use_sphere: u32                     // +92  nonzero => enable sphere collider
end
assert ClothParams.SIZE == 96

// ---- Contracts ----

// particle_init(arg0=*Particle, arg1=x, arg2=y, arg3=z, arg4=inv_mass)
contract particle_init
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.t0, flags
	stack_max 0
	stack_net 0
end

// xpbd_step_cloth(arg0=*Particle parts, arg1=part_count, arg2=*DistConstraint cons, arg3=con_count, arg4=*ClothParams params)
contract xpbd_step_cloth
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// hair_step_strand(arg0=*Particle strand_pts, arg1=pt_count, arg2=seg_len_f64, arg3=dt_f64, arg4=gz_f64)
contract hair_step_strand
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

// dynpaint_stamp(arg0=*EditMesh canvas, arg1=*u64 paint_f64_arr, arg2=*Vec3f64 brush_pos, arg3=brush_r_f64, arg4=strength_f64) -> ret0=painted_vert_count
contract dynpaint_stamp
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

// cloth_sync_to_mesh(arg0=*Particle parts, arg1=*EditMesh mesh)
contract sync_to_mesh
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 0
	stack_net 0
end

// Internal helpers for unique edge extraction in drape_mesh
contract _sift_down_u64
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.arg1, abi.arg3, abi.arg4, abi.arg5, abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _heapsort_u64
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 96
	stack_net 0
end

contract _push_edge_key
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.arg3, abi.arg4, abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

// drape_mesh(arg0=*EditMesh mesh, arg1=pin_z_f64, arg2=sph_r_f64, arg3=wind_x_f64, arg4=steps_u64) -> ret0=REGI_OK|err
contract drape_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

region text

// ---- 1. particle_init(arg0=*Particle, arg1=x, arg2=y, arg3=z, arg4=inv_mass) ----
align 4
particle_init:
	do
		let pt @ abi.arg0, px_v @ abi.arg1, py_v @ abi.arg2, pz_v @ abi.arg3, im_v @ abi.arg4
		let z0 @ abi.t0

		mem64[pt + Particle.px] = px_v
		mem64[pt + Particle.py] = py_v
		mem64[pt + Particle.pz] = pz_v
		mem64[pt + Particle.prev_x] = px_v
		mem64[pt + Particle.prev_y] = py_v
		mem64[pt + Particle.prev_z] = pz_v
		z0 = 0
		mem64[pt + Particle.vx] = z0
		mem64[pt + Particle.vy] = z0
		mem64[pt + Particle.vz] = z0
		mem64[pt + Particle.inv_mass] = im_v
		ret
	end

// ---- 2. xpbd_step_cloth(arg0=*Particle, arg1=part_count, arg2=*DistConstraint, arg3=con_count, arg4=*ClothParams) ----
align 4
xpbd_step_cloth:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cons_p: u64, con_n: u64, n_sub: u64, step_k: u64, sub_dt: u64, sub_dt2: u64, dv_x: u64, dv_y: u64, dv_z: u64, cptr: u64, idx_c: u64, w_0: u64, w_1: u64, w_sum: u64, d_x: u64, d_y: u64, d_z: u64, cur_len: u64, lol: u64, s_val: u64, tmp_v: u64), align 16
			let parts @ abi.s0, p_cnt @ abi.s1, prm @ abi.s2, pptr @ abi.s3, idx_i @ abi.s4
			parts = a0
			p_cnt = a1
			mem64[stack + frame.cons_p] = a2
			mem64[stack + frame.con_n] = a3
			prm = a4

			if p_cnt >u 0 then
				// Substep count (clamp 0 -> 1)
				t0 = mem32[prm + ClothParams.substeps]
				if t0 == 0 then
					t0 = 1
				end
				mem64[stack + frame.n_sub] = t0

				// sub_dt = dt / substeps
				a0 = t0
				invoke fm.from_i64
				a1 = r0
				a0 = mem64[prm + ClothParams.dt]
				invoke fm.div
				mem64[stack + frame.sub_dt] = r0

				// Guard sub_dt > EPS
				a0 := r0
				movi @a1, SC_F64_EPS
				invoke fm.cmp_gt
				if r0 ~= 0 then
					// sub_dt2 = sub_dt * sub_dt
					t0 = mem64[stack + frame.sub_dt]
					a0 = t0
					a1 = t0
					invoke fm.mul
					mem64[stack + frame.sub_dt2] = r0

					// dv_x = sub_dt * (gx + wind_x), dv_y = sub_dt * gy, dv_z = sub_dt * gz
					a0 = mem64[prm + ClothParams.gx]
					a1 = mem64[prm + ClothParams.wind_x]
					invoke fm.add
					a0 := r0
					a1 = mem64[stack + frame.sub_dt]
					invoke fm.mul
					mem64[stack + frame.dv_x] = r0

					a0 = mem64[prm + ClothParams.gy]
					a1 = mem64[stack + frame.sub_dt]
					invoke fm.mul
					mem64[stack + frame.dv_y] = r0

					a0 = mem64[prm + ClothParams.gz]
					a1 = mem64[stack + frame.sub_dt]
					invoke fm.mul
					mem64[stack + frame.dv_z] = r0

					// Main substep loop
					t0 = 0
					mem64[stack + frame.step_k] = t0
					t1 = mem64[stack + frame.n_sub]
					while t0 <u t1 do
						// ---- Pass 1: Predict positions for unpinned particles ----
						pptr = parts
						idx_i = 0
						while idx_i <u p_cnt do
							a0 = mem64[pptr + Particle.inv_mass]
							a1 = 0
							invoke fm.cmp_gt
							if r0 ~= 0 then
								// prev = pos
								t0 = mem64[pptr + Particle.px]
								mem64[pptr + Particle.prev_x] = t0
								t0 = mem64[pptr + Particle.py]
								mem64[pptr + Particle.prev_y] = t0
								t0 = mem64[pptr + Particle.pz]
								mem64[pptr + Particle.prev_z] = t0

								// vx = (vx + dv_x) * damping; px += sub_dt * vx
								a0 = mem64[pptr + Particle.vx]
								a1 = mem64[stack + frame.dv_x]
								invoke fm.add
								a0 := r0
								a1 = mem64[prm + ClothParams.damping]
								invoke fm.mul
								mem64[pptr + Particle.vx] = r0
								a0 := r0
								a1 = mem64[stack + frame.sub_dt]
								invoke fm.mul
								a1 = r0
								a0 = mem64[pptr + Particle.px]
								invoke fm.add
								mem64[pptr + Particle.px] = r0

								// vy = (vy + dv_y) * damping; py += sub_dt * vy
								a0 = mem64[pptr + Particle.vy]
								a1 = mem64[stack + frame.dv_y]
								invoke fm.add
								a0 := r0
								a1 = mem64[prm + ClothParams.damping]
								invoke fm.mul
								mem64[pptr + Particle.vy] = r0
								a0 := r0
								a1 = mem64[stack + frame.sub_dt]
								invoke fm.mul
								a1 = r0
								a0 = mem64[pptr + Particle.py]
								invoke fm.add
								mem64[pptr + Particle.py] = r0

								// vz = (vz + dv_z) * damping; pz += sub_dt * vz
								a0 = mem64[pptr + Particle.vz]
								a1 = mem64[stack + frame.dv_z]
								invoke fm.add
								a0 := r0
								a1 = mem64[prm + ClothParams.damping]
								invoke fm.mul
								mem64[pptr + Particle.vz] = r0
								a0 := r0
								a1 = mem64[stack + frame.sub_dt]
								invoke fm.mul
								a1 = r0
								a0 = mem64[pptr + Particle.pz]
								invoke fm.add
								mem64[pptr + Particle.pz] = r0
							end
							pptr += Particle.SIZE
							idx_i += 1
						end

						// ---- Pass 2: Solve XPBD distance constraints ----
						// Note: inside this loop pptr holds p0 ptr, idx_i holds p1 ptr.
						t0 = 0
						mem64[stack + frame.idx_c] = t0
						t1 = mem64[stack + frame.con_n]
						while t0 <u t1 do
							t0 <<= 5                    // idx_c * 32 (DistConstraint.SIZE)
							a0 = mem64[stack + frame.cons_p]
							a0 += t0
							mem64[stack + frame.cptr] = a0

							t0 = mem32[a0 + DistConstraint.i0]
							t1 = mem32[a0 + DistConstraint.i1]
							if t0 <u p_cnt then
								if t1 <u p_cnt then
									// p0 = parts + i0 * 80; p1 = parts + i1 * 80
									pptr = t0
									pptr <<= 6
									t0 <<= 4
									pptr += t0
									pptr += parts

									idx_i = t1
									idx_i <<= 6
									t1 <<= 4
									idx_i += t1
									idx_i += parts

									t0 = mem64[pptr + Particle.inv_mass]
									mem64[stack + frame.w_0] = t0
									t1 = mem64[idx_i + Particle.inv_mass]
									mem64[stack + frame.w_1] = t1

									a0 = t0
									a1 = t1
									invoke fm.add
									mem64[stack + frame.w_sum] = r0

									a0 := r0
									movi @a1, SC_F64_EPS
									invoke fm.cmp_gt
									if r0 ~= 0 then
										// d = p1 - p0
										a0 = mem64[idx_i + Particle.px]
										a1 = mem64[pptr + Particle.px]
										invoke fm.sub
										mem64[stack + frame.d_x] = r0
										t0 = r0
										a0 = t0
										a1 = t0
										invoke fm.mul
										mem64[stack + frame.tmp_v] = r0

										a0 = mem64[idx_i + Particle.py]
										a1 = mem64[pptr + Particle.py]
										invoke fm.sub
										mem64[stack + frame.d_y] = r0
										t0 = r0
										a0 = t0
										a1 = t0
										invoke fm.mul
										a1 = r0
										a0 = mem64[stack + frame.tmp_v]
										invoke fm.add
										mem64[stack + frame.tmp_v] = r0

										a0 = mem64[idx_i + Particle.pz]
										a1 = mem64[pptr + Particle.pz]
										invoke fm.sub
										mem64[stack + frame.d_z] = r0
										t0 = r0
										a0 = t0
										a1 = t0
										invoke fm.mul
										a1 = r0
										a0 = mem64[stack + frame.tmp_v]
										invoke fm.add
										a0 := r0
										invoke fm.sqrt
										mem64[stack + frame.cur_len] = r0

										a0 := r0
										movi @a1, SC_F64_EPS
										invoke fm.cmp_gt
										if r0 ~= 0 then
											// alpha = compliance / sub_dt2
											t0 = mem64[stack + frame.cptr]
											a0 = mem64[t0 + DistConstraint.compliance]
											a1 = mem64[stack + frame.sub_dt2]
											invoke fm.div
											// denom = w0 + w1 + alpha
											a0 := r0
											a1 = mem64[stack + frame.w_sum]
											invoke fm.add
											mem64[stack + frame.tmp_v] = r0

											a0 := r0
											movi @a1, SC_F64_EPS
											invoke fm.cmp_gt
											if r0 ~= 0 then
												// C = cur_len - rest_len; lambda = -C / denom; lol = lambda / cur_len
												t0 = mem64[stack + frame.cptr]
												a0 = mem64[stack + frame.cur_len]
												a1 = mem64[t0 + DistConstraint.rest_len]
												invoke fm.sub
												a0 := r0
												invoke fm.neg
												a0 := r0
												a1 = mem64[stack + frame.tmp_v]
												invoke fm.div
												a0 := r0
												a1 = mem64[stack + frame.cur_len]
												invoke fm.div
												mem64[stack + frame.lol] = r0

												// Update p0 if unpinned: p0 -= (w0 * lol) * d
												a0 = mem64[stack + frame.w_0]
												a1 = 0
												invoke fm.cmp_gt
												if r0 ~= 0 then
													a0 = mem64[stack + frame.w_0]
													a1 = mem64[stack + frame.lol]
													invoke fm.mul
													mem64[stack + frame.s_val] = r0

													a0 := r0
													a1 = mem64[stack + frame.d_x]
													invoke fm.mul
													a1 = r0
													a0 = mem64[pptr + Particle.px]
													invoke fm.sub
													mem64[pptr + Particle.px] = r0

													a0 = mem64[stack + frame.s_val]
													a1 = mem64[stack + frame.d_y]
													invoke fm.mul
													a1 = r0
													a0 = mem64[pptr + Particle.py]
													invoke fm.sub
													mem64[pptr + Particle.py] = r0

													a0 = mem64[stack + frame.s_val]
													a1 = mem64[stack + frame.d_z]
													invoke fm.mul
													a1 = r0
													a0 = mem64[pptr + Particle.pz]
													invoke fm.sub
													mem64[pptr + Particle.pz] = r0
												end

												// Update p1 if unpinned: p1 += (w1 * lol) * d
												a0 = mem64[stack + frame.w_1]
												a1 = 0
												invoke fm.cmp_gt
												if r0 ~= 0 then
													a0 = mem64[stack + frame.w_1]
													a1 = mem64[stack + frame.lol]
													invoke fm.mul
													mem64[stack + frame.s_val] = r0

													a0 := r0
													a1 = mem64[stack + frame.d_x]
													invoke fm.mul
													a1 = r0
													a0 = mem64[idx_i + Particle.px]
													invoke fm.add
													mem64[idx_i + Particle.px] = r0

													a0 = mem64[stack + frame.s_val]
													a1 = mem64[stack + frame.d_y]
													invoke fm.mul
													a1 = r0
													a0 = mem64[idx_i + Particle.py]
													invoke fm.add
													mem64[idx_i + Particle.py] = r0

													a0 = mem64[stack + frame.s_val]
													a1 = mem64[stack + frame.d_z]
													invoke fm.mul
													a1 = r0
													a0 = mem64[idx_i + Particle.pz]
													invoke fm.add
													mem64[idx_i + Particle.pz] = r0
												end
											end
										end
									end
								end
							end

							t0 = mem64[stack + frame.idx_c]
							t0 += 1
							mem64[stack + frame.idx_c] = t0
							t1 = mem64[stack + frame.con_n]
						end

						// ---- Pass 3: Floor & optional sphere collision ----
						pptr = parts
						idx_i = 0
						while idx_i <u p_cnt do
							a0 = mem64[pptr + Particle.inv_mass]
							a1 = 0
							invoke fm.cmp_gt
							if r0 ~= 0 then
								// Floor collision: pz < floor_z -> pz = floor_z
								a0 = mem64[pptr + Particle.pz]
								a1 = mem64[prm + ClothParams.floor_z]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[prm + ClothParams.floor_z]
									mem64[pptr + Particle.pz] = t0
								end

								// Optional sphere collider
								t0 = mem32[prm + ClothParams.use_sphere]
								if t0 ~= 0 then
									a0 = mem64[pptr + Particle.px]
									a1 = mem64[prm + ClothParams.sph_cx]
									invoke fm.sub
									mem64[stack + frame.d_x] = r0
									t0 = r0
									a0 = t0
									a1 = t0
									invoke fm.mul
									mem64[stack + frame.tmp_v] = r0

									a0 = mem64[pptr + Particle.py]
									a1 = mem64[prm + ClothParams.sph_cy]
									invoke fm.sub
									mem64[stack + frame.d_y] = r0
									t0 = r0
									a0 = t0
									a1 = t0
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.tmp_v]
									invoke fm.add
									mem64[stack + frame.tmp_v] = r0

									a0 = mem64[pptr + Particle.pz]
									a1 = mem64[prm + ClothParams.sph_cz]
									invoke fm.sub
									mem64[stack + frame.d_z] = r0
									t0 = r0
									a0 = t0
									a1 = t0
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.tmp_v]
									invoke fm.add
									a0 := r0
									invoke fm.sqrt
									mem64[stack + frame.cur_len] = r0

									a0 := r0
									a1 = mem64[prm + ClothParams.sph_r]
									invoke fm.cmp_lt
									if r0 ~= 0 then
										a0 = mem64[stack + frame.cur_len]
										movi @a1, SC_F64_EPS
										invoke fm.cmp_gt
										if r0 ~= 0 then
											// scale = sph_r / dist
											a0 = mem64[prm + ClothParams.sph_r]
											a1 = mem64[stack + frame.cur_len]
											invoke fm.div
											mem64[stack + frame.s_val] = r0

											a0 := r0
											a1 = mem64[stack + frame.d_x]
											invoke fm.mul
											a1 = r0
											a0 = mem64[prm + ClothParams.sph_cx]
											invoke fm.add
											mem64[pptr + Particle.px] = r0

											a0 = mem64[stack + frame.s_val]
											a1 = mem64[stack + frame.d_y]
											invoke fm.mul
											a1 = r0
											a0 = mem64[prm + ClothParams.sph_cy]
											invoke fm.add
											mem64[pptr + Particle.py] = r0

											a0 = mem64[stack + frame.s_val]
											a1 = mem64[stack + frame.d_z]
											invoke fm.mul
											a1 = r0
											a0 = mem64[prm + ClothParams.sph_cz]
											invoke fm.add
											mem64[pptr + Particle.pz] = r0
										else
											// Degenerate center: push to top of sphere
											t0 = mem64[prm + ClothParams.sph_cx]
											mem64[pptr + Particle.px] = t0
											t0 = mem64[prm + ClothParams.sph_cy]
											mem64[pptr + Particle.py] = t0
											a0 = mem64[prm + ClothParams.sph_cz]
											a1 = mem64[prm + ClothParams.sph_r]
											invoke fm.add
											mem64[pptr + Particle.pz] = r0
										end
									end
								end
							end
							pptr += Particle.SIZE
							idx_i += 1
						end

						// ---- Pass 4: Velocity update vel = (pos - prev) / sub_dt ----
						pptr = parts
						idx_i = 0
						while idx_i <u p_cnt do
							a0 = mem64[pptr + Particle.inv_mass]
							a1 = 0
							invoke fm.cmp_gt
							if r0 ~= 0 then
								a0 = mem64[pptr + Particle.px]
								a1 = mem64[pptr + Particle.prev_x]
								invoke fm.sub
								a0 := r0
								a1 = mem64[stack + frame.sub_dt]
								invoke fm.div
								mem64[pptr + Particle.vx] = r0

								a0 = mem64[pptr + Particle.py]
								a1 = mem64[pptr + Particle.prev_y]
								invoke fm.sub
								a0 := r0
								a1 = mem64[stack + frame.sub_dt]
								invoke fm.div
								mem64[pptr + Particle.vy] = r0

								a0 = mem64[pptr + Particle.pz]
								a1 = mem64[pptr + Particle.prev_z]
								invoke fm.sub
								a0 := r0
								a1 = mem64[stack + frame.sub_dt]
								invoke fm.div
								mem64[pptr + Particle.vz] = r0
							end
							pptr += Particle.SIZE
							idx_i += 1
						end

						t0 = mem64[stack + frame.step_k]
						t0 += 1
						mem64[stack + frame.step_k] = t0
						t1 = mem64[stack + frame.n_sub]
					end
				end
			end
		end
		ret
	end

// ---- 3. hair_step_strand(arg0=*Particle strand_pts, arg1=pt_count, arg2=seg_len_f64, arg3=dt_f64, arg4=gz_f64) ----
// Follow-The-Leader (FTL) inextensible hair strand simulation pinned at root (inv_mass == 0.0).
align 4
hair_step_strand:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(gz_v: u64, dv_z: u64, pptr: u64, p_prev: u64, d_x: u64, d_y: u64, d_z: u64, s_val: u64, tmp_v: u64), align 16
			let pts @ abi.s0, pt_n @ abi.s1, segl @ abi.s2, dt_v @ abi.s3, idx_i @ abi.s4
			pts = a0
			pt_n = a1
			segl = a2
			dt_v = a3
			mem64[stack + frame.gz_v] = a4

			if pt_n >=u 2 then
				a0 = dt_v
				movi @a1, SC_F64_EPS
				invoke fm.cmp_gt
				if r0 ~= 0 then
					// dv_z = dt * gz
					a0 = dt_v
					a1 = mem64[stack + frame.gz_v]
					invoke fm.mul
					mem64[stack + frame.dv_z] = r0

					// Pass 1: Integrate unpinned points under gravity + gentle damping
					mem64[stack + frame.pptr] = pts
					idx_i = 0
					while idx_i <u pt_n do
						t0 = mem64[stack + frame.pptr]
						a0 = mem64[t0 + Particle.inv_mass]
						a1 = 0
						invoke fm.cmp_gt
						if r0 ~= 0 then
							t0 = mem64[stack + frame.pptr]
							a0 = mem64[t0 + Particle.px]
							mem64[t0 + Particle.prev_x] = a0
							a0 = mem64[t0 + Particle.py]
							mem64[t0 + Particle.prev_y] = a0
							a0 = mem64[t0 + Particle.pz]
							mem64[t0 + Particle.prev_z] = a0

							// vx *= damp; px += dt * vx
							a0 = mem64[t0 + Particle.vx]
							movi @a1, SC_HAIR_DAMP
							invoke fm.mul
							t0 = mem64[stack + frame.pptr]
							mem64[t0 + Particle.vx] = r0
							a0 := r0
							a1 = dt_v
							invoke fm.mul
							a1 = r0
							t0 = mem64[stack + frame.pptr]
							a0 = mem64[t0 + Particle.px]
							invoke fm.add
							t0 = mem64[stack + frame.pptr]
							mem64[t0 + Particle.px] = r0

							// vy *= damp; py += dt * vy
							a0 = mem64[t0 + Particle.vy]
							movi @a1, SC_HAIR_DAMP
							invoke fm.mul
							t0 = mem64[stack + frame.pptr]
							mem64[t0 + Particle.vy] = r0
							a0 := r0
							a1 = dt_v
							invoke fm.mul
							a1 = r0
							t0 = mem64[stack + frame.pptr]
							a0 = mem64[t0 + Particle.py]
							invoke fm.add
							t0 = mem64[stack + frame.pptr]
							mem64[t0 + Particle.py] = r0

							// vz = (vz + dv_z) * damp; pz += dt * vz
							a0 = mem64[t0 + Particle.vz]
							a1 = mem64[stack + frame.dv_z]
							invoke fm.add
							a0 := r0
							movi @a1, SC_HAIR_DAMP
							invoke fm.mul
							t0 = mem64[stack + frame.pptr]
							mem64[t0 + Particle.vz] = r0
							a0 := r0
							a1 = dt_v
							invoke fm.mul
							a1 = r0
							t0 = mem64[stack + frame.pptr]
							a0 = mem64[t0 + Particle.pz]
							invoke fm.add
							t0 = mem64[stack + frame.pptr]
							mem64[t0 + Particle.pz] = r0
						end

						t0 = mem64[stack + frame.pptr]
						t0 += Particle.SIZE
						mem64[stack + frame.pptr] = t0
						idx_i += 1
					end

					// Pass 2: Follow-The-Leader chain projection (i = 1 .. pt_n - 1)
					mem64[stack + frame.p_prev] = pts
					t0 = pts
					t0 += Particle.SIZE
					mem64[stack + frame.pptr] = t0
					idx_i = 1
					while idx_i <u pt_n do
						t0 = mem64[stack + frame.pptr]
						a0 = mem64[t0 + Particle.inv_mass]
						a1 = 0
						invoke fm.cmp_gt
						if r0 ~= 0 then
							// d = curr - prev_pt
							a0 = mem64[stack + frame.pptr]
							a1 = mem64[stack + frame.p_prev]
							a0 = mem64[a0 + Particle.px]
							a1 = mem64[a1 + Particle.px]
							invoke fm.sub
							mem64[stack + frame.d_x] = r0
							t0 = r0
							a0 = t0
							a1 = t0
							invoke fm.mul
							mem64[stack + frame.tmp_v] = r0

							a0 = mem64[stack + frame.pptr]
							a1 = mem64[stack + frame.p_prev]
							a0 = mem64[a0 + Particle.py]
							a1 = mem64[a1 + Particle.py]
							invoke fm.sub
							mem64[stack + frame.d_y] = r0
							t0 = r0
							a0 = t0
							a1 = t0
							invoke fm.mul
							a1 = r0
							a0 = mem64[stack + frame.tmp_v]
							invoke fm.add
							mem64[stack + frame.tmp_v] = r0

							a0 = mem64[stack + frame.pptr]
							a1 = mem64[stack + frame.p_prev]
							a0 = mem64[a0 + Particle.pz]
							a1 = mem64[a1 + Particle.pz]
							invoke fm.sub
							mem64[stack + frame.d_z] = r0
							t0 = r0
							a0 = t0
							a1 = t0
							invoke fm.mul
							a1 = r0
							a0 = mem64[stack + frame.tmp_v]
							invoke fm.add
							a0 := r0
							invoke fm.sqrt
							mem64[stack + frame.tmp_v] = r0

							a0 := r0
							movi @a1, SC_F64_EPS
							invoke fm.cmp_gt
							if r0 ~= 0 then
								// scale = seg_len / len
								a0 = segl
								a1 = mem64[stack + frame.tmp_v]
								invoke fm.div
								mem64[stack + frame.s_val] = r0

								a0 := r0
								a1 = mem64[stack + frame.d_x]
								invoke fm.mul
								a1 = r0
								t0 = mem64[stack + frame.p_prev]
								a0 = mem64[t0 + Particle.px]
								invoke fm.add
								t0 = mem64[stack + frame.pptr]
								mem64[t0 + Particle.px] = r0

								a0 = mem64[stack + frame.s_val]
								a1 = mem64[stack + frame.d_y]
								invoke fm.mul
								a1 = r0
								t0 = mem64[stack + frame.p_prev]
								a0 = mem64[t0 + Particle.py]
								invoke fm.add
								t0 = mem64[stack + frame.pptr]
								mem64[t0 + Particle.py] = r0

								a0 = mem64[stack + frame.s_val]
								a1 = mem64[stack + frame.d_z]
								invoke fm.mul
								a1 = r0
								t0 = mem64[stack + frame.p_prev]
								a0 = mem64[t0 + Particle.pz]
								invoke fm.add
								t0 = mem64[stack + frame.pptr]
								mem64[t0 + Particle.pz] = r0
							else
								// Coincident fallback: hang straight down by seg_len
								a0 = mem64[stack + frame.p_prev]
								a1 = mem64[stack + frame.pptr]
								t0 = mem64[a0 + Particle.px]
								mem64[a1 + Particle.px] = t0
								t0 = mem64[a0 + Particle.py]
								mem64[a1 + Particle.py] = t0
								a0 = mem64[a0 + Particle.pz]
								a1 = segl
								invoke fm.sub
								t0 = mem64[stack + frame.pptr]
								mem64[t0 + Particle.pz] = r0
							end
						end

						t0 = mem64[stack + frame.p_prev]
						t0 += Particle.SIZE
						mem64[stack + frame.p_prev] = t0
						t0 = mem64[stack + frame.pptr]
						t0 += Particle.SIZE
						mem64[stack + frame.pptr] = t0
						idx_i += 1
					end

					// Pass 3: Velocity update vel = (pos - prev) / dt
					mem64[stack + frame.pptr] = pts
					idx_i = 0
					while idx_i <u pt_n do
						t0 = mem64[stack + frame.pptr]
						a0 = mem64[t0 + Particle.inv_mass]
						a1 = 0
						invoke fm.cmp_gt
						if r0 ~= 0 then
							t0 = mem64[stack + frame.pptr]
							a0 = mem64[t0 + Particle.px]
							a1 = mem64[t0 + Particle.prev_x]
							invoke fm.sub
							a0 := r0
							a1 = dt_v
							invoke fm.div
							t0 = mem64[stack + frame.pptr]
							mem64[t0 + Particle.vx] = r0

							a0 = mem64[t0 + Particle.py]
							a1 = mem64[t0 + Particle.prev_y]
							invoke fm.sub
							a0 := r0
							a1 = dt_v
							invoke fm.div
							t0 = mem64[stack + frame.pptr]
							mem64[t0 + Particle.vy] = r0

							a0 = mem64[t0 + Particle.pz]
							a1 = mem64[t0 + Particle.prev_z]
							invoke fm.sub
							a0 := r0
							a1 = dt_v
							invoke fm.div
							t0 = mem64[stack + frame.pptr]
							mem64[t0 + Particle.vz] = r0
						end

						t0 = mem64[stack + frame.pptr]
						t0 += Particle.SIZE
						mem64[stack + frame.pptr] = t0
						idx_i += 1
					end
				end
			end
		end
		ret
	end

// ---- 4. dynpaint_stamp(arg0=*EditMesh, arg1=*u64 paint_f64, arg2=*Vec3f64 brush_pos, arg3=brush_r, arg4=strength) -> ret0=painted_count ----
align 4
dynpaint_stamp:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(br_r2: u64, str_v: u64, v_cnt: u64, d_sq: u64, off_8: u64), align 16
			let msh @ abi.s0, parr @ abi.s1, bpos @ abi.s2, idx_i @ abi.s3, cnt @ abi.s4
			msh = a0
			parr = a1
			bpos = a2
			mem64[stack + frame.str_v] = a4
			cnt = 0

			t0 = mem32[msh + abi0.EditMesh.vert_count]
			mem64[stack + frame.v_cnt] = t0
			if t0 >u 0 then
				// Validate brush_r > EPS and compute br_r2 = brush_r^2
				mem64[stack + frame.br_r2] = a3
				a0 = a3
				movi @a1, SC_F64_EPS
				invoke fm.cmp_gt
				if r0 ~= 0 then
					t0 = mem64[stack + frame.br_r2]
					a0 = t0
					a1 = t0
					invoke fm.mul
					mem64[stack + frame.br_r2] = r0

					idx_i = 0
					t1 = mem64[stack + frame.v_cnt]
					while idx_i <u t1 do
						t0 = idx_i
						t0 <<= 3
						mem64[stack + frame.off_8] = t0

						// d_sq = ||v[i] - brush_pos||^2
						a0 = mem64[msh + abi0.EditMesh.verts_x]
						a0 = mem64[a0 + t0]
						a1 = mem64[bpos + fm.Vec3f64.x]
						invoke fm.sub
						t0 = r0
						a0 = t0
						a1 = t0
						invoke fm.mul
						mem64[stack + frame.d_sq] = r0

						t0 = mem64[stack + frame.off_8]
						a0 = mem64[msh + abi0.EditMesh.verts_y]
						a0 = mem64[a0 + t0]
						a1 = mem64[bpos + fm.Vec3f64.y]
						invoke fm.sub
						t0 = r0
						a0 = t0
						a1 = t0
						invoke fm.mul
						a1 = r0
						a0 = mem64[stack + frame.d_sq]
						invoke fm.add
						mem64[stack + frame.d_sq] = r0

						t0 = mem64[stack + frame.off_8]
						a0 = mem64[msh + abi0.EditMesh.verts_z]
						a0 = mem64[a0 + t0]
						a1 = mem64[bpos + fm.Vec3f64.z]
						invoke fm.sub
						t0 = r0
						a0 = t0
						a1 = t0
						invoke fm.mul
						a1 = r0
						a0 = mem64[stack + frame.d_sq]
						invoke fm.add
						mem64[stack + frame.d_sq] = r0

						// Inside brush sphere? d_sq < br_r2
						a0 := r0
						a1 = mem64[stack + frame.br_r2]
						invoke fm.cmp_lt
						if r0 ~= 0 then
							// Smooth quartic falloff: (1 - d_sq / br_r2)^2
							a0 = mem64[stack + frame.d_sq]
							a1 = mem64[stack + frame.br_r2]
							invoke fm.div
							a1 = r0
							movi @a0, SC_F64_ONE
							invoke fm.sub
							t0 = r0
							a0 = t0
							a1 = t0
							invoke fm.mul
							a0 := r0
							a1 = mem64[stack + frame.str_v]
							invoke fm.mul

							// Clamp paint[i] + delta into [0.0, 1.0]
							a1 = r0
							t0 = mem64[stack + frame.off_8]
							a0 = mem64[parr + t0]
							invoke fm.add
							a0 := r0
							movi @a1, SC_F64_ONE
							invoke fm.min
							a0 := r0
							a1 = 0
							invoke fm.max

							t0 = mem64[stack + frame.off_8]
							mem64[parr + t0] = r0
							cnt += 1
						end

						idx_i += 1
						t1 = mem64[stack + frame.v_cnt]
					end
				end
			end

			r0 = cnt
		end
		ret
	end

// ---- 5. cloth_sync_to_mesh(arg0=*Particle parts, arg1=*EditMesh mesh) ----
align 4
sync_to_mesh:
	do
		let pptr @ abi.arg0, msh @ abi.arg1
		let vx_p @ abi.arg2, vy_p @ abi.arg3, vz_p @ abi.arg4, end_off @ abi.arg5
		let off @ abi.t0, val @ abi.t1

		end_off = mem32[msh + abi0.EditMesh.vert_count]
		end_off <<= 3
		vx_p = mem64[msh + abi0.EditMesh.verts_x]
		vy_p = mem64[msh + abi0.EditMesh.verts_y]
		vz_p = mem64[msh + abi0.EditMesh.verts_z]
		off = 0
		while off <u end_off do
			val = mem64[pptr + Particle.px]
			mem64[vx_p + off] = val
			val = mem64[pptr + Particle.py]
			mem64[vy_p + off] = val
			val = mem64[pptr + Particle.pz]
			mem64[vz_p + off] = val
			pptr += Particle.SIZE
			off += 8
		end
		ret
	end

// ---- Internal: _sift_down_u64(arg0=*u64 arr, arg1=root, arg2=lim) ----
align 4
_sift_down_u64:
	do
		let arr @ abi.arg0, root @ abi.arg1, lim @ abi.arg2
		let child @ abi.arg3, right @ abi.arg4, v_root @ abi.arg5
		let t0 @ abi.t0, t1 @ abi.t1

		while root <u lim do
			child = root
			child <<= 1
			child += 1
			if child >=u lim then
				break
			end
			right = child
			right += 1
			if right <u lim then
				t0 = child
				t0 <<= 3
				t0 = mem64[arr + t0]
				t1 = right
				t1 <<= 3
				t1 = mem64[arr + t1]
				if t1 >u t0 then
					child = right
				end
			end
			t0 = root
			t0 <<= 3
			v_root = mem64[arr + t0]
			t1 = child
			t1 <<= 3
			t1 = mem64[arr + t1]
			if v_root <u t1 then
				mem64[arr + t0] = t1
				t0 = child
				t0 <<= 3
				mem64[arr + t0] = v_root
				root = child
			else
				break
			end
		end
		ret
	end

// ---- Internal: _heapsort_u64(arg0=*u64 arr, arg1=count) ----
align 4
_heapsort_u64:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let arr @ abi.s0, cnt @ abi.s1, idx @ abi.s2
			arr = a0
			cnt = a1

			if cnt >u 1 then
				// Phase 1: bottom-up heapify
				idx = cnt
				idx >>= 1
				while idx >u 0 do
					idx -= 1
					a0 = arr
					a1 = idx
					a2 = cnt
					invoke _sift_down_u64
				end

				// Phase 2: extract max to end
				idx = cnt
				idx -= 1
				while idx >u 0 do
					t0 = mem64[arr + 0]
					a0 = idx
					a0 <<= 3
					t1 = mem64[arr + a0]
					mem64[arr + 0] = t1
					mem64[arr + a0] = t0

					a0 = arr
					a1 = 0
					a2 = idx
					invoke _sift_down_u64
					idx -= 1
				end
			end
		end
		ret
	end

// ---- Internal: _push_edge_key(arg0=*u64 keys, arg1=raw_e, arg2=v_cnt, arg3=va, arg4=vb) -> ret0=new_raw_e ----
align 4
_push_edge_key:
	do
		let keys @ abi.arg0, raw_e @ abi.arg1, v_cnt @ abi.arg2, va @ abi.arg3, vb @ abi.arg4
		let res @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		t0 = raw_e
		if va ~= vb then
			if va <u v_cnt then
				if vb <u v_cnt then
					if va >u vb then
						t1 = va
						va = vb
						vb = t1
					end
					va <<= 32
					va |= vb
					t1 = raw_e
					t1 <<= 3
					mem64[keys + t1] = va
					t0 += 1
				end
			end
		end
		res := t0
		ret
	end

// ---- 6. drape_mesh(arg0=*EditMesh mesh, arg1=pin_z_f64, arg2=sph_r_f64, arg3=wind_x_f64, arg4=steps_u64) -> ret0=REGI_OK|err ----
// Arbitrary-mesh XPBD cloth drape: dynamically allocates particles and unique edge distance
// constraints via vm.alloc_rw, pins vertices with z >= pin_z (when finite), runs steps frames
// of substepped XPBD with gravity, wind_x, optional sphere collider at origin, and floor plane,
// syncs positions back into mesh, and frees temporary buffers.
align 4
drape_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pin_z: u64, sph_r: u64, wind_x: u64, steps: u64, v_cnt: u64, t_cnt: u64, has_pin: u64, slab: u64, slab_sz: u64, cons: u64, keys: u64, raw_e: u64, u_cnt: u64, prev_k: u64, vi0: u64, vi1: u64, vi2: u64, acc: u64, prm: u8[96]), align 16
			let msh @ abi.s0, parts @ abi.s1, idx @ abi.s2, pptr @ abi.s3, tmp @ abi.s4
			msh = a0
			mem64[stack + frame.pin_z] = a1
			mem64[stack + frame.sph_r] = a2
			mem64[stack + frame.wind_x] = a3
			mem64[stack + frame.steps] = a4

			a0 = a4
			movi @t1, DRAPE_MAX_ST
			if msh == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif a0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif a0 >u t1 then
				r0 = abi0.REGI_ERR_INVAL
			else
				t0 = mem32[msh + abi0.EditMesh.vert_count]
				mem64[stack + frame.v_cnt] = t0
				t1 = mem32[msh + abi0.EditMesh.tri_count]
				mem64[stack + frame.t_cnt] = t1

				if t0 == 0 then
					r0 = abi0.REGI_OK
				else
					// Layout in single page-aligned vm.alloc_rw slab:
					//   [0 .. parts_bytes): Particle[v_cnt] (80 bytes each)
					//   [parts_bytes .. cons_end): DistConstraint[max_edges] (32 bytes each, max_edges = 3 * t_cnt)
					//   [cons_end .. keys_end): u64[max_edges] (8 bytes each)
					t0 = mem64[stack + frame.v_cnt]
					a0 = t0
					a0 <<= 6
					t0 <<= 4
					a0 += t0                            // parts_bytes = v_cnt * 80

					t1 = mem64[stack + frame.t_cnt]
					tmp = t1
					t1 <<= 1
					t1 += tmp                           // max_edges = 3 * t_cnt

					a1 = t1
					a1 <<= 5                            // cons_bytes = max_edges * 32
					a2 = t1
					a2 <<= 3                            // keys_bytes = max_edges * 8

					t0 = a0
					t0 += a1                            // keys_off
					t1 = t0
					t1 += a2                            // raw total
					t1 += 4095
					movi @tmp, 0xFFFFFFFFFFFFF000
					t1 &= tmp
					if t1 == 0 then
						t1 = 4096
					end
					mem64[stack + frame.slab_sz] = t1
					mem64[stack + frame.cons] = a0      // temporarily hold cons_off
					mem64[stack + frame.keys] = t0      // temporarily hold keys_off

					a0 = t1
					invoke vm.alloc_rw
					if r0 == 0 then
						r0 = abi0.REGI_ERR_OOM
					else
						mem64[stack + frame.slab] = r0
						parts = r0
						t0 = mem64[stack + frame.cons]
						t0 += r0
						mem64[stack + frame.cons] = t0
						t0 = mem64[stack + frame.keys]
						t0 += r0
						mem64[stack + frame.keys] = t0

						// Check whether pin_z is finite
						a0 = mem64[stack + frame.pin_z]
						invoke fb.is_finite
						mem64[stack + frame.has_pin] = r0

						// Initialize particles from EditMesh vertices
						pptr = parts
						idx = 0
						tmp = mem64[stack + frame.v_cnt]
						while idx <u tmp do
							t0 = idx
							t0 <<= 3
							a0 = mem64[msh + abi0.EditMesh.verts_z]
							t1 = mem64[a0 + t0]         // vz

							a0 = mem64[stack + frame.has_pin]
							if a0 ~= 0 then
								a0 = t1
								a1 = mem64[stack + frame.pin_z]
								invoke fb.cmp_ge
								if r0 ~= 0 then
									a4 = SC_F64_ZERO
								else
									movi @a4, SC_F64_ONE
								end
							else
								movi @a4, SC_F64_ONE
							end

							t0 = idx
							t0 <<= 3
							a0 = mem64[msh + abi0.EditMesh.verts_x]
							a1 = mem64[a0 + t0]
							a0 = mem64[msh + abi0.EditMesh.verts_y]
							a2 = mem64[a0 + t0]
							a0 = mem64[msh + abi0.EditMesh.verts_z]
							a3 = mem64[a0 + t0]
							a0 = pptr
							invoke particle_init

							pptr += Particle.SIZE
							idx += 1
						end

						// Collect undirected edges from all mesh triangles
						t0 = 0
						mem64[stack + frame.raw_e] = t0
						mem64[stack + frame.u_cnt] = t0
						idx = 0
						tmp = mem64[stack + frame.t_cnt]
						while idx <u tmp do
							t0 = idx
							t0 <<= 2
							a0 = mem64[msh + abi0.EditMesh.tris_i0]
							t1 = mem32[a0 + t0]
							mem64[stack + frame.vi0] = t1
							a0 = mem64[msh + abi0.EditMesh.tris_i1]
							t1 = mem32[a0 + t0]
							mem64[stack + frame.vi1] = t1
							a0 = mem64[msh + abi0.EditMesh.tris_i2]
							t1 = mem32[a0 + t0]
							mem64[stack + frame.vi2] = t1

							a0 = mem64[stack + frame.keys]
							a1 = mem64[stack + frame.raw_e]
							a2 = mem64[stack + frame.v_cnt]
							a3 = mem64[stack + frame.vi0]
							a4 = mem64[stack + frame.vi1]
							invoke _push_edge_key
							mem64[stack + frame.raw_e] = r0

							a1 = r0
							a0 = mem64[stack + frame.keys]
							a2 = mem64[stack + frame.v_cnt]
							a3 = mem64[stack + frame.vi1]
							a4 = mem64[stack + frame.vi2]
							invoke _push_edge_key
							mem64[stack + frame.raw_e] = r0

							a1 = r0
							a0 = mem64[stack + frame.keys]
							a2 = mem64[stack + frame.v_cnt]
							a3 = mem64[stack + frame.vi2]
							a4 = mem64[stack + frame.vi0]
							invoke _push_edge_key
							mem64[stack + frame.raw_e] = r0

							idx += 1
						end

						// Sort and deduplicate edge keys into DistConstraint array
						tmp = mem64[stack + frame.raw_e]
						if tmp >u 0 then
							a0 = mem64[stack + frame.keys]
							a1 = tmp
							invoke _heapsort_u64

							movi @t0, 0xFFFFFFFFFFFFFFFF
							mem64[stack + frame.prev_k] = t0
							pptr = mem64[stack + frame.cons]
							idx = 0
							while idx <u tmp do
								t0 = idx
								t0 <<= 3
								a0 = mem64[stack + frame.keys]
								t0 = mem64[a0 + t0]
								t1 = mem64[stack + frame.prev_k]
								if t0 ~= t1 then
									mem64[stack + frame.prev_k] = t0
									a1 = t0
									a1 >>= 32                   // i0
									movi @a2, 0xFFFFFFFF
									a2 &= t0                    // i1
									mem64[stack + frame.vi0] = a1
									mem64[stack + frame.vi1] = a2

									// Compute rest_len = ||v[i1] - v[i0]||
									t0 = a1
									t0 <<= 3
									t1 = a2
									t1 <<= 3
									a0 = mem64[msh + abi0.EditMesh.verts_x]
									a1 = mem64[a0 + t0]
									a0 = mem64[a0 + t1]
									invoke fm.sub
									t0 = r0
									a0 = t0
									a1 = t0
									invoke fm.mul
									mem64[stack + frame.acc] = r0

									t0 = mem64[stack + frame.vi0]
									t0 <<= 3
									t1 = mem64[stack + frame.vi1]
									t1 <<= 3
									a0 = mem64[msh + abi0.EditMesh.verts_y]
									a1 = mem64[a0 + t0]
									a0 = mem64[a0 + t1]
									invoke fm.sub
									t0 = r0
									a0 = t0
									a1 = t0
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.acc]
									invoke fm.add
									mem64[stack + frame.acc] = r0

									t0 = mem64[stack + frame.vi0]
									t0 <<= 3
									t1 = mem64[stack + frame.vi1]
									t1 <<= 3
									a0 = mem64[msh + abi0.EditMesh.verts_z]
									a1 = mem64[a0 + t0]
									a0 = mem64[a0 + t1]
									invoke fm.sub
									t0 = r0
									a0 = t0
									a1 = t0
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.acc]
									invoke fm.add
									a0 := r0
									invoke fm.sqrt

									t0 = mem64[stack + frame.vi0]
									t1 = mem64[stack + frame.vi1]
									mem32[pptr + DistConstraint.i0] = t0:32
									mem32[pptr + DistConstraint.i1] = t1:32
									mem64[pptr + DistConstraint.rest_len] = r0
									t0 = 0
									mem64[pptr + DistConstraint.compliance] = t0
									mem64[pptr + DistConstraint._pad] = t0

									pptr += DistConstraint.SIZE
									t0 = mem64[stack + frame.u_cnt]
									t0 += 1
									mem64[stack + frame.u_cnt] = t0
								end
								idx += 1
							end
						end

						// Configure ClothParams
						addr_stack @a0, frame.prm
						a1 = ClothParams.SIZE
						invoke mem.zero

						addr_stack @pptr, frame.prm
						movi @t0, SC_F64_DT_60
						mem64[pptr + ClothParams.dt] = t0
						movi @t0, SC_F64_GRAVZ
						mem64[pptr + ClothParams.gz] = t0
						movi @t0, SC_F64_DAMP
						mem64[pptr + ClothParams.damping] = t0
						movi @t0, SC_F64_NO_FL
						mem64[pptr + ClothParams.floor_z] = t0
						t0 = 8
						mem32[pptr + ClothParams.substeps] = t0:32

						// Optional finite wind_x
						a0 = mem64[stack + frame.wind_x]
						invoke fb.is_finite
						if r0 ~= 0 then
							t0 = mem64[stack + frame.wind_x]
							mem64[pptr + ClothParams.wind_x] = t0
						end

						// Optional sphere collider at origin (enable when finite & sph_r > 0)
						a0 = mem64[stack + frame.sph_r]
						invoke fb.is_finite
						if r0 ~= 0 then
							a0 = mem64[stack + frame.sph_r]
							a1 = SC_F64_ZERO
							invoke fm.cmp_gt
							if r0 ~= 0 then
								t0 = mem64[stack + frame.sph_r]
								mem64[pptr + ClothParams.sph_r] = t0
								a0 = t0
								invoke fm.neg
								mem64[pptr + ClothParams.floor_z] = r0
								t0 = 1
								mem32[pptr + ClothParams.use_sphere] = t0:32
							end
						end

						// Run steps iterations of XPBD cloth solver
						idx = 0
						tmp = mem64[stack + frame.steps]
						while idx <u tmp do
							a0 = parts
							a1 = mem64[stack + frame.v_cnt]
							a2 = mem64[stack + frame.cons]
							a3 = mem64[stack + frame.u_cnt]
							addr_stack @a4, frame.prm
							invoke xpbd_step_cloth
							idx += 1
						end

						// Sync simulated positions back into EditMesh and release temp buffers
						a0 = parts
						a1 = msh
						invoke sync_to_mesh

						a0 = mem64[stack + frame.slab]
						a1 = mem64[stack + frame.slab_sz]
						invoke vm.free
						r0 = abi0.REGI_OK
					end
				end
			end
		end
		ret
	end

end
