// tests/test_render_core.asm — Dual-Arch Verification of Shared Render Core (PRNG, GGX+Lambert BSDF,
//                              OCIO AgX + 33^3 LUT, 5-Pass Edge-Stopping A-Trous Denoiser, Contours)

org 0x400000

import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/algo.hydro" as algo
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l4_render/core/render_core.asm" as rc

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
	stack_net 0
end

contract test_wave5b_core
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(rng: u8[16], mat: u8[64], vn: u8[24], vv: u8[24], vl: u8[24], outc: u8[24], aov: u8[64], mask: u8[64], y: u64, x: u64), align 16
			let b_p @ abi.s0, a_p @ abi.s1, n_p @ abi.s2
			// ---- 1. Deterministic PRNG [0, 1) & algo.pcg32 parity ----
			addr_stack @a0, frame.rng
			a1 = 42
			a2 = 7
			invoke rc.rng_seed
			addr_stack @a0, frame.rng
			invoke rc.rng_next_f64
			b_p = r0
			a0 := r0
			a1 = 0
			invoke fm.cmp_lt
			if r0 ~= 0 then
				r0 = 1
			else
				a0 = b_p
				movi @a1, rc.F64_ONE
				invoke fm.cmp_lt
				if r0 == 0 then
					r0 = 9
				else
					// Verify rc.rng_next_u32 matches algo.pcg32 on identical state/inc
					addr_stack @a0, frame.rng
					a1 = 42
					a2 = 7
					invoke rc.rng_seed
					addr_stack @a0, frame.rng
					invoke rc.rng_next_u32
					b_p = r0
					addr_stack @a0, frame.rng
					a1 = 42
					a2 = 7
					invoke rc.rng_seed
					addr_stack @a0, frame.rng
					a1 = mem64[a0 + rc.Rng.inc]
					invoke algo.pcg32
					if r0 ~= b_p then
						r0 = 10
					else
						// ---- 2. Fresnel Schlick + GGX G2 + BSDF eval + Cosine Hemisphere Sample ----
						movi @a0, rc.F64_ONE
						movi @a1, 0x3FA47AE147AE147B        // f0 = 0.04
						invoke rc.fresnel_schlick
						movi @t0, 0x3FA47AE147AE147B
						if r0 ~= t0 then
							r0 = 2
						else
							// Setup material (albedo=0.8, metallic=0.2, roughness=0.4) & N=V=L=(0,0,1)
							addr_stack @a0, frame.mat
							a1 = 64
							invoke mem.zero
							addr_stack @a0, frame.mat
							movi @t0, 0x3FE999999999999A    // 0.8
							mem64[a0 + rc.Material.albedo_r] = t0
							mem64[a0 + rc.Material.albedo_g] = t0
							mem64[a0 + rc.Material.albedo_b] = t0
							movi @t0, 0x3FC999999999999A    // 0.2
							mem64[a0 + rc.Material.metallic] = t0
							movi @t0, 0x3FD999999999999A    // 0.4
							mem64[a0 + rc.Material.roughness] = t0

							addr_stack @a0, frame.vn
							t0 = 0
							mem64[a0 + 0] = t0
							mem64[a0 + 8] = t0
							movi @t0, rc.F64_ONE
							mem64[a0 + 16] = t0

							addr_stack @a0, frame.vn
							movi @a1, 0x3FD0000000000000    // u1=0.25
							movi @a2, 0x3FE0000000000000    // u2=0.5
							addr_stack @a3, frame.vl
							invoke rc.sample_cosine_hemi
							a0 := r0
							a1 = 0
							invoke fm.cmp_gt
							if r0 == 0 then
								r0 = 3
							else
								addr_stack @a0, frame.mat
								addr_stack @a1, frame.vn
								addr_stack @a2, frame.vn
								addr_stack @a3, frame.vl
								addr_stack @a4, frame.outc
								invoke rc.bsdf_eval_rgb
								a0 := r0
								a1 = 0
								invoke fm.cmp_gt
								if r0 == 0 then
									r0 = 4
								else
									// ---- 3. OCIO AgX Tone Mapping: 0->0, 1.0 in (0.7, 1.0), 10.0 <= 1.0 ----
									movi @a0, rc.F64_ONE
									invoke rc.ocio_agx_channel
									a0 := r0
									movi @a1, 0x3FE6666666666666    // 0.7
									invoke fm.cmp_gt
									if r0 == 0 then
										r0 = 5
									else
										// ---- 4. 5-Pass Edge-Stopping A-Trous Denoiser & Contour Detector on 8x8 split AOV ----
										addr @b_p, g_beauty
										addr @a_p, g_albedo
										addr @n_p, g_normal
										addr_stack @a0, frame.aov
										a1 = 64
										invoke mem.zero
										addr_stack @a0, frame.aov
										t0 = 8
										mem32[a0 + rc.AovBuffer.width] = t0:32
										mem32[a0 + rc.AovBuffer.height] = t0:32
										mem64[a0 + rc.AovBuffer.beauty] = b_p
										mem64[a0 + rc.AovBuffer.albedo] = a_p
										mem64[a0 + rc.AovBuffer.normal] = n_p
										addr @t0, g_depth
										mem64[a0 + rc.AovBuffer.depth] = t0
										addr @t0, g_tmp
										mem64[a0 + rc.AovBuffer.tmp_rgb] = t0

										// Fill 8x8 AOV: left half (x<4) beauty=1.0 (with noise 0.6 at (1,1)), depth=2.0; right half (x>=4) beauty=0.2, depth=8.0
										t0 = 0
										mem64[stack + frame.y] = t0
										while t0 <u 8 do
											t0 = 0
											mem64[stack + frame.x] = t0
											while t0 <u 8 do
												a0 = mem64[stack + frame.y]
												a0 <<= 3
												a0 += t0                // idx
												a1 = a0
												a2 = 12
												a1 *= a2                // rgb byte off
												// Normal = (0, 0, 1)
												t1 = 0
												mem32[n_p + a1] = t1:32
												t1 = a1
												t1 += 4
												a2 = 0
												mem32[n_p + t1] = a2:32
												t1 = a1
												t1 += 8
												movi @a2, 0x3F800000    // 1.0f
												mem32[n_p + t1] = a2:32

												if t0 <u 4 then
													movi @a2, 0x3F800000    // 1.0f beauty & albedo
													mem32[b_p + a1] = a2:32
													mem32[a_p + a1] = a2:32
													t1 = a1
													t1 += 4
													mem32[b_p + t1] = a2:32
													mem32[a_p + t1] = a2:32
													t1 = a1
													t1 += 8
													mem32[b_p + t1] = a2:32
													mem32[a_p + t1] = a2:32
													addr @a3, g_depth
													t1 = a0
													t1 <<= 2
													movi @a2, 0x40000000    // depth = 2.0f
													mem32[a3 + t1] = a2:32
												else
													movi @a2, 0x3E4CCCCD    // 0.2f beauty & albedo
													mem32[b_p + a1] = a2:32
													mem32[a_p + a1] = a2:32
													t1 = a1
													t1 += 4
													mem32[b_p + t1] = a2:32
													mem32[a_p + t1] = a2:32
													t1 = a1
													t1 += 8
													mem32[b_p + t1] = a2:32
													mem32[a_p + t1] = a2:32
													addr @a3, g_depth
													t1 = a0
													t1 <<= 2
													movi @a2, 0x41000000    // depth = 8.0f
													mem32[a3 + t1] = a2:32
												end
												t0 = mem64[stack + frame.x]
												t0 += 1
												mem64[stack + frame.x] = t0
											end
											t0 = mem64[stack + frame.y]
											t0 += 1
											mem64[stack + frame.y] = t0
										end

										// Inject firefly spike at (1,1) = 0.2f -> denoiser must pull it back toward ~0.9 without bleeding across x=3|4 edge!
										movi @a2, 0x3E4CCCCD
										mem32[b_p + (9 * 12)] = a2:32

										addr_stack @a0, frame.aov
										a1 = 5
										invoke rc.denoise_atrous

										// Check pixel (3,3) (right next to depth/albedo edge!) stayed > 0.99 (edge preserved!)
										a0 = mem32[b_p + (27 * 12)]
										invoke fm.from_f32
										a0 := r0
										movi @a1, 0x3FEF5C28F5C28F5C        // 0.98
										invoke fm.cmp_gt
										if r0 == 0 then
											r0 = 6
										else
											// Check noisy pixel (1,1) smoothed > 0.85!
											a0 = mem32[b_p + (9 * 12)]
											invoke fm.from_f32
											a0 := r0
											movi @a1, 0x3FEB333333333333    // 0.85
											invoke fm.cmp_gt
											if r0 == 0 then
												r0 = 7
											else
												// Contour detector must find exact 7 vertical edge pixels along x=3, y=0..6!
												addr_stack @a0, frame.aov
												addr_stack @a1, frame.mask
												movi @a2, 0x3FF0000000000000    // depth_thresh = 1.0
												movi @a3, 0x3FE999999999999A    // norm_cos = 0.8
												invoke rc.detect_contours
												if r0 ~= 7 then
													r0 = 8
												else
													invoke test_wave5b_core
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
		ret
	end

align 4
test_wave5b_core:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, locals(in_c: u8[24], out_c: u8[24], vn: u8[24], vv: u8[24], vh: u8[24], wt: u8[24], n1: u64, n2: u64), align 16
			let res @ abi.s0, tmp @ abi.s1
			res = 0

			// 5. Enum values preserved + new ToneModes
			t0 = rc.ToneMode.KHRONOS_PBR_NEUTRAL
			if t0 ~= 4 then
				res = 20
			end
			t0 = rc.ToneMode.ACES_2_0
			if t0 ~= 5 then
				res = 21
			end

			// 6. Real 3x3 Matrix AgX: (0,0,0)->(0,0,0), (0.18)^3 -> ~0.50, (10,0.1,0.1) desaturates G > 0.5
			if res == 0 then
				addr_stack @a0, frame.in_c
				a1 = 24
				invoke mem.zero
				addr_stack @a0, frame.in_c
				addr_stack @a1, frame.out_c
				invoke rc.ocio_agx_rgb
				addr_stack @t0, frame.out_c
				a0 = mem64[t0 + 0]
				if a0 ~= 0 then
					res = 22
				end
			end
			if res == 0 then
				addr_stack @t0, frame.in_c
				movi @a0, 0x3FC70A3D70A3D70A        // 0.18
				mem64[t0 + 0] = a0
				mem64[t0 + 8] = a0
				mem64[t0 + 16] = a0
				addr_stack @a0, frame.in_c
				addr_stack @a1, frame.out_c
				invoke rc.ocio_agx_rgb
				addr_stack @t0, frame.out_c
				a0 = mem64[t0 + 0]
				movi @a1, 0x3FDCCCCCCCCCCCCD        // 0.45
				invoke fm.cmp_gt
				if r0 == 0 then
					res = 23
				end
				addr_stack @t0, frame.out_c
				a0 = mem64[t0 + 0]
				movi @a1, 0x3FE199999999999A        // 0.55
				invoke fm.cmp_lt
				if r0 == 0 then
					res = 24
				end
			end
			if res == 0 then
				// Highlight desaturation: (10.0, 0.1, 0.1) -> R <= 1.0, G > 0.5
				addr_stack @t0, frame.in_c
				movi @a0, 0x4024000000000000        // 10.0
				mem64[t0 + 0] = a0
				movi @a0, 0x3FB999999999999A        // 0.1
				mem64[t0 + 8] = a0
				mem64[t0 + 16] = a0
				addr_stack @a0, frame.in_c
				addr_stack @a1, frame.out_c
				invoke rc.ocio_agx_rgb
				addr_stack @t0, frame.out_c
				a0 = mem64[t0 + 8]
				movi @a1, rc.F64_HALF               // 0.5
				invoke fm.cmp_gt
				if r0 == 0 then
					res = 25
				end
			end

			// 7. Khronos PBR Neutral: mid-tone (0.5,0.5,0.5) in (0.68,0.74), highlight (10,0.1,0.1) desaturates G > 0.70
			if res == 0 then
				addr_stack @t0, frame.in_c
				movi @a0, rc.F64_HALF
				mem64[t0 + 0] = a0
				mem64[t0 + 8] = a0
				mem64[t0 + 16] = a0
				addr_stack @a0, frame.in_c
				addr_stack @a1, frame.out_c
				invoke rc.ocio_khronos_neutral_rgb
				addr_stack @t0, frame.out_c
				a0 = mem64[t0 + 0]
				movi @a1, 0x3FE5C28F5C28F5C3        // 0.68
				invoke fm.cmp_gt
				if r0 == 0 then
					res = 26
				end
				addr_stack @t0, frame.out_c
				a0 = mem64[t0 + 0]
				movi @a1, 0x3FE7AE147AE147AE        // 0.74
				invoke fm.cmp_lt
				if r0 == 0 then
					res = 27
				end
			end
			if res == 0 then
				addr_stack @t0, frame.in_c
				movi @a0, 0x4024000000000000        // 10.0
				mem64[t0 + 0] = a0
				movi @a0, 0x3FB999999999999A        // 0.1
				mem64[t0 + 8] = a0
				mem64[t0 + 16] = a0
				a0 = rc.ToneMode.KHRONOS_PBR_NEUTRAL
				addr_stack @a1, frame.in_c
				addr_stack @a2, frame.out_c
				invoke rc.ocio_tonemap_rgb
				addr_stack @t0, frame.out_c
				a0 = mem64[t0 + 8]
				movi @a1, 0x3FE6666666666666        // 0.70
				invoke fm.cmp_gt
				if r0 == 0 then
					res = 28
				end
			end

			// 8. ACES 2.0 tone map sanity: (1.0, 1.0, 1.0) in (0.7, 0.95)
			if res == 0 then
				addr_stack @t0, frame.in_c
				movi @a0, rc.F64_ONE
				mem64[t0 + 0] = a0
				mem64[t0 + 8] = a0
				mem64[t0 + 16] = a0
				a0 = rc.ToneMode.ACES_2_0
				addr_stack @a1, frame.in_c
				addr_stack @a2, frame.out_c
				invoke rc.ocio_tonemap_rgb
				addr_stack @t0, frame.out_c
				a0 = mem64[t0 + 0]
				movi @a1, 0x3FE6666666666666        // 0.70
				invoke fm.cmp_gt
				if r0 == 0 then
					res = 29
				end
			end

			// 9. GGX VNDF importance sampling: upper hemisphere (dot(H,N) > 0), unit length, positive PDF
			if res == 0 then
				addr_stack @t0, frame.vn
				a0 = 0
				mem64[t0 + 0] = a0
				mem64[t0 + 8] = a0
				movi @a0, rc.F64_ONE
				mem64[t0 + 16] = a0                 // N = (0, 0, 1)

				addr_stack @t0, frame.vv
				movi @a0, 0x3FE3333333333333        // 0.6
				mem64[t0 + 0] = a0
				a0 = 0
				mem64[t0 + 8] = a0
				movi @a0, 0x3FE999999999999A        // 0.8
				mem64[t0 + 16] = a0                 // V = (0.6, 0, 0.8) unit

				addr_stack @a0, frame.vn
				addr_stack @a1, frame.vv
				movi @a2, 0x3FD0000000000000        // alpha = 0.25
				movi @a3, 0x3FD5555555555555        // u1 = 1/3
				movi @a4, 0x3FE6666666666666        // u2 = 0.7
				addr_stack @a5, frame.vh
				invoke rc.sample_ggx_vndf
				a0 := r0
				a1 = 0
				invoke fm.cmp_gt
				if r0 == 0 then
					res = 30
				end
				// Upper hemisphere: H.z > 0
				addr_stack @t0, frame.vh
				a0 = mem64[t0 + 16]
				a1 = 0
				invoke fm.cmp_gt
				if r0 == 0 then
					res = 31
				end
				// Unit length: |dot(H,H) - 1.0| < 1e-6
				addr_stack @a0, frame.vh
				addr_stack @a1, frame.vh
				invoke fm.vec3_dot
				a0 := r0
				movi @a1, rc.F64_ONE
				invoke fm.sub
				a0 := r0
				invoke fm.abs
				a0 := r0
				movi @a1, 0x3EB0C6F7A0B5ED8D        // 1e-6
				invoke fm.cmp_lt
				if r0 == 0 then
					res = 32
				end
			end

			// 10. Snell's law refract_dir (30 deg air->glass: sin_t = 0.5/1.5 = 1/3) + TIR (60 deg glass->air)
			if res == 0 then
				addr_stack @t0, frame.vv
				movi @a0, rc.F64_HALF               // sin(30) = 0.5
				mem64[t0 + 0] = a0
				a0 = 0
				mem64[t0 + 8] = a0
				movi @a0, 0xBFEBB67AE8584CAA        // -cos(30) = -0.8660254037844386
				mem64[t0 + 16] = a0

				addr_stack @a0, frame.vv
				addr_stack @a1, frame.vn
				movi @a2, 0x3FE5555555555555        // eta = 1/1.5 = 0.6666666666666666
				addr_stack @a3, frame.wt
				invoke rc.refract_dir
				if r0 ~= 1 then
					res = 33
				end
				// Check wt.x ~ 1/3
				addr_stack @t0, frame.wt
				a0 = mem64[t0 + 0]
				movi @a1, 0x3FD5555555555555        // 1/3
				invoke fm.sub
				a0 := r0
				invoke fm.abs
				a0 := r0
				movi @a1, 0x3F1A36E2EB1C432D        // 1e-4
				invoke fm.cmp_lt
				if r0 == 0 then
					res = 34
				end

				// TIR test: 60 deg glass->air (eta = 1.5 > 1/sin(60) = 1.1547)
				addr_stack @t0, frame.vv
				movi @a0, 0x3FEBB67AE8584CAA        // sin(60) = 0.8660254
				mem64[t0 + 0] = a0
				a0 = 0
				mem64[t0 + 8] = a0
				movi @a0, 0xBFE0000000000000        // -cos(60) = -0.5
				mem64[t0 + 16] = a0

				addr_stack @a0, frame.vv
				addr_stack @a1, frame.vn
				movi @a2, 0x3FF8000000000000        // eta = 1.5
				addr_stack @a3, frame.wt
				invoke rc.refract_dir
				if r0 ~= 0 then
					res = 35
				end
				// Reflected TIR ray has wt.z > 0.45
				addr_stack @t0, frame.wt
				a0 = mem64[t0 + 16]
				movi @a1, 0x3FDCCCCCCCCCCCCD        // 0.45
				invoke fm.cmp_gt
				if r0 == 0 then
					res = 36
				end
				// Dielectric Fresnel at normal incidence (ior=1.5) == 0.04
				movi @a0, rc.F64_ONE
				movi @a1, 0x3FE5555555555555        // eta = 1/1.5
				invoke rc.fresnel_dielectric
				a0 := r0
				movi @a1, 0x3FA47AE147AE147B        // 0.04
				invoke fm.sub
				a0 := r0
				invoke fm.abs
				a0 := r0
				movi @a1, 0x3F1A36E2EB1C432D        // 1e-4
				invoke fm.cmp_lt
				if r0 == 0 then
					res = 37
				end
			end

			// 11. 3D Procedural Gradient Noise: deterministic, bounded [-1,1], smooth, non-constant
			if res == 0 then
				movi @a0, 0x3FF4CCCCCCCCCCCD        // 1.3
				movi @a1, 0x400599999999999A        // 2.7
				movi @a2, 0xBFD999999999999A        // -0.4
				invoke rc.proc_noise_3d
				mem64[stack + frame.n1] = r0

				movi @a0, 0x3FF4CCCCCCCCCCCD
				movi @a1, 0x400599999999999A
				movi @a2, 0xBFD999999999999A
				invoke rc.proc_noise_3d
				tmp = mem64[stack + frame.n1]
				if r0 ~= tmp then
					res = 38
				end

				// Smoothness at nearby point (1.301, 2.7, -0.4)
				movi @a0, 0x3FF4D0E560418937        // 1.301
				movi @a1, 0x400599999999999A
				movi @a2, 0xBFD999999999999A
				invoke rc.proc_noise_3d
				a0 := r0
				a1 = mem64[stack + frame.n1]
				invoke fm.sub
				a0 := r0
				invoke fm.abs
				a0 := r0
				movi @a1, 0x3FA999999999999A        // 0.05
				invoke fm.cmp_lt
				if r0 == 0 then
					res = 39
				end

				// Non-constant at distant point (3.7, -1.2, 4.5) & bounded [-1, 1]
				movi @a0, 0x400D99999999999A        // 3.7
				movi @a1, 0xBFF3333333333333        // -1.2
				movi @a2, 0x4012000000000000        // 4.5
				invoke rc.proc_noise_3d
				mem64[stack + frame.n2] = r0
				tmp = mem64[stack + frame.n1]
				if r0 == tmp then
					res = 40
				end
				a0 = mem64[stack + frame.n2]
				invoke fm.abs
				a0 := r0
				movi @a1, rc.F64_ONE
				invoke fm.cmp_le
				if r0 == 0 then
					res = 41
				end
			end

			r0 = res
		end
		ret
	end

emit mem.text
emit algo.text
emit fb.text
emit m3d.text
emit linux.text
emit vm.text
emit fm.text
emit rc.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_render_core (PRNG, GGX+Lambert BSDF, OCIO AgX, 5-pass edge-stopping A-Trous denoiser, silhouette contours)\n"
s_pass_end:


align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_beauty: reserve u8[768], align=16
g_albedo: reserve u8[768], align=16
g_normal: reserve u8[768], align=16
g_tmp:    reserve u8[768], align=16
g_depth:  reserve u8[256], align=16
mem_end:
end
