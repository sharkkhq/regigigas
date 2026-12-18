// src/l4_render/path_trace/gpu_kernel.asm — Layer 4: Adreno-Safe (<=31 vreg, <=16 KiB LDS) Portable
//                                           Wavefront SDF Path-Trace Compute Kernel (adreno_a7xx + amd_rdna3 + spirv10)
// Dependencies: src/l0_abi/core.asm (zero runtime GPU lowering imports; lowered at assembly time!)
// Regions: rodata (assembly-time lowered GPU shaders), text (100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "std/gpu/cpu/abi.asm" as cabi

// Canonical Adreno-Safe Wavefront Kernel Budgets (docs/spec/05 §2.2)
GPU_WF_LOCAL_X       = 64
GPU_WF_LDS_BYTES     = 8192             // 8 KiB <= 16 KiB ceiling (32-deep BVH2/SDF stack)
GPU_WF_MAX_LDS_BYTES = 16384            // 16 KiB Adreno LDS hard ceiling
GPU_WF_MAX_VREGS     = 31               // Adreno A7xx ir3 hard limit (kernel uses v0..v21 = 22 vregs)
GPU_SPIRV_MAGIC      = 0x07230203       // Khronos SPIR-V 1.0 binary magic word

if_arch aarch64
	GPU_WF_CPU_ISA_ID = cabi.CPU_ISA_NEON
else
	// Sapphire's std/gpu/cpu/x64_sse2.asm does not yet lower SH_OP_ATOMIC_ADD_U32;
	// x86-64 executes wf_sdf_trace via portable SHADER_IR until x64_sse2 adds atomics.
	GPU_WF_CPU_ISA_ID = 0
end

assert GPU_WF_LDS_BYTES <= GPU_WF_MAX_LDS_BYTES

// Descriptor returned to host callers for the assembly-time lowered GPU + CPU shader binaries
struct GpuWfArtifacts
	adreno_ptr:      u64
	adreno_size:     u64
	adreno_fullregs: u64
	rdna3_ptr:       u64
	rdna3_size:      u64
	rdna3_fullregs:  u64
	spirv_ptr:       u64
	spirv_size:      u64
	ir_ptr:          u64
	ir_size:         u64
	cpu_ptr:         u64
	cpu_size:        u64
	cpu_isa_id:      u64
end

// ---- Declarative Portable Wavefront SDF Trace Compute Shader (0 bytes on declaration) ----
// Buffer Contract (docs/spec/05 §2.2):
//   buf0: scene/SDF parameters
//   buf1: camera/material/light block
//   buf2: wavefront ray queue (32 B/ray: ox, oy, oz, tmin, dx, dy, dz, tmax)
//   buf3: HDR RGBA32F output + atomic hit counter at byte offset 0
// Uniforms (u0..u5, strictly <= 8 for RDNA CS compatibility):
//   u0: ray_count (u32), u1: sphere_r (f32), u2: inv_lipschitz (f32),
//   u3..u5: key light unit dir (lx, ly, lz f32)
shader compute wf_sdf_trace, local=(64, 1, 1), shared=GPU_WF_LDS_BYTES
	buffer scene_buf @ 0
	buffer cam_buf   @ 1
	buffer ray_buf   @ 2
	buffer out_buf   @ 3

	uniform ray_count     @ 0
	uniform sphere_r      @ 1
	uniform inv_lipschitz @ 2
	uniform light_x       @ 3
	uniform light_y       @ 4
	uniform light_z       @ 5

	// Explicit virtual registers: v0..v21 (22 vregs <= 31 Adreno A7xx ir3 ceiling)
	let gid       @ v0
	let cnt       @ v1
	let roff      @ v2
	let ox        @ v3
	let oy        @ v4
	let oz        @ v5
	let dx        @ v6
	let dy        @ v7
	let dz        @ v8
	let off       @ v9
	let rad       @ v10
	let inv_l     @ v11
	let t         @ v12
	let step      @ v13
	let max_steps @ v14
	let tol       @ v15
	let px        @ v16
	let py        @ v17
	let pz        @ v18
	let dist2     @ v19
	let d         @ v20
	let zero      @ v21

	gid = global_id.x
	cnt = ray_count

	if u32 gid < cnt then
		// 32 B/ray in ray_buf: ox(+0), oy(+4), oz(+8), tmin(+12), dx(+16), dy(+20), dz(+24), tmax(+28)
		roff = gid << 5

		ox  = load32 ray_buf[roff]
		off = roff + 4
		oy  = load32 ray_buf[off]
		off = roff + 8
		oz  = load32 ray_buf[off]
		off = roff + 16
		dx  = load32 ray_buf[off]
		off = roff + 20
		dy  = load32 ray_buf[off]
		off = roff + 24
		dz  = load32 ray_buf[off]

		rad       = sphere_r
		inv_l     = inv_lipschitz
		t         = 0.001
		step      = 0
		max_steps = 64
		tol       = 0.0001
		zero      = 0.0

		while u32 step < max_steps do
			// p = o + t * d
			px = fma(dx, t, ox)
			py = fma(dy, t, oy)
			pz = fma(dz, t, oz)

			// Sphere SDF: d = sqrt(px*px + py*py + pz*pz) - R
			dist2 = fmul(px, px)
			dist2 = fma(py, py, dist2)
			dist2 = fma(pz, pz, dist2)
			d     = fsqrt(dist2)
			d     = fsub(d, rad)

			// Lipschitz-safe sphere-trace advance: t += max(d, 0.0) * inv_L
			d = fmax(d, zero)
			t = fma(d, inv_l, t)

			step = step + 1
		end

		// Store hit distance t into out_buf at byte offset (gid + 1) * 4
		off = gid + 1
		off = off << 2
		store32 out_buf[off], t

		// Atomic completed-ray counter in out_buf[0]
		zero  = 0
		dist2 = 1
		d     = atomic_add32 out_buf[zero], dist2
	end

	end_shader
end

// ---- Assembly-Time Multi-Backend Lowering & Compile-Time Proofs ----

region rodata
align 128
k_wf_adreno:
	emit wf_sdf_trace as adreno_a7xx
	assert k_wf_adreno.FULLREGS <= GPU_WF_MAX_VREGS
	assert k_wf_adreno.SIZE > 0
	assert k_wf_adreno.LOCAL_X == GPU_WF_LOCAL_X
	assert k_wf_adreno.NUM_BUFS == 4

	align 256
k_wf_rdna3:
	emit wf_sdf_trace as amd_rdna3
	assert k_wf_rdna3.SIZE > 0
	assert k_wf_rdna3.LOCAL_X == GPU_WF_LOCAL_X
	assert k_wf_rdna3.NUM_BUFS == 4

	align 4
k_wf_spirv:
	emit wf_sdf_trace as spirv10
	assert k_wf_spirv.SIZE > 0
	assert (k_wf_spirv.SIZE & 3) == 0
	assert k_wf_spirv.LOCAL_X == GPU_WF_LOCAL_X
	assert k_wf_spirv.NUM_BUFS == 4

	align 16
k_wf_ir:
	emit wf_sdf_trace as shader_ir
k_wf_ir_end:
	assert (k_wf_ir_end - k_wf_ir) >= 8
	assert ((k_wf_ir_end - k_wf_ir) & 7) == 0
end

// ---- Contracts ----

// gpu_wf_get_artifacts(arg0=*GpuWfArtifacts out) -> ret0=REGI_OK|REGI_ERR_INVAL
contract get_artifacts
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 0
	stack_net 0
end

// gpu_wf_verify_artifacts(arg0=*GpuWfArtifacts out_opt) -> ret0=REGI_OK|err
contract verify_artifacts
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 32
	stack_net 0
end

region text

// ---- AOT CPU SIMD Compute Kernel (NEON on AArch64; x64_sse2 lacks SH_OP_ATOMIC_ADD_U32) ----
align 16
k_wf_cpu_aot:
	if_arch aarch64
		emit wf_sdf_trace as cpu_a64_neon
	end
k_wf_cpu_aot_end:
	if_arch aarch64
		assert (k_wf_cpu_aot_end - k_wf_cpu_aot) > 0
	end

	// ---- Accessor: Populate GpuWfArtifacts with pointers, sizes, and register footprints ----
	align 4
get_artifacts:
	do
		let a0 @ abi.arg0
		let r0 @ abi.ret0
		let t0 @ abi.t0

		if a0 == 0 then
			r0 = abi0.REGI_ERR_INVAL
		else
			addr @t0, k_wf_adreno
			mem64[a0 + GpuWfArtifacts.adreno_ptr] = t0
			movi @t0, k_wf_adreno.SIZE
			mem64[a0 + GpuWfArtifacts.adreno_size] = t0
			movi @t0, k_wf_adreno.FULLREGS
			mem64[a0 + GpuWfArtifacts.adreno_fullregs] = t0

			addr @t0, k_wf_rdna3
			mem64[a0 + GpuWfArtifacts.rdna3_ptr] = t0
			movi @t0, k_wf_rdna3.SIZE
			mem64[a0 + GpuWfArtifacts.rdna3_size] = t0
			movi @t0, k_wf_rdna3.FULLREGS
			mem64[a0 + GpuWfArtifacts.rdna3_fullregs] = t0

			addr @t0, k_wf_spirv
			mem64[a0 + GpuWfArtifacts.spirv_ptr] = t0
			movi @t0, k_wf_spirv.SIZE
			mem64[a0 + GpuWfArtifacts.spirv_size] = t0

			addr @t0, k_wf_ir
			mem64[a0 + GpuWfArtifacts.ir_ptr] = t0
			movi @t0, k_wf_ir_end - k_wf_ir
			mem64[a0 + GpuWfArtifacts.ir_size] = t0

			movi @t0, k_wf_cpu_aot_end - k_wf_cpu_aot
			mem64[a0 + GpuWfArtifacts.cpu_size] = t0
			if t0 ~= 0 then
				addr @t0, k_wf_cpu_aot
			end
			mem64[a0 + GpuWfArtifacts.cpu_ptr] = t0
			movi @t0, GPU_WF_CPU_ISA_ID
			mem64[a0 + GpuWfArtifacts.cpu_isa_id] = t0

			r0 = abi0.REGI_OK
		end
		ret
	end

// ---- Runtime Verification of Embedded Adreno A7xx, AMD RDNA3, SPIR-V 1.0, SHADER_IR, and AOT CPU SIMD Binaries ----
align 4
verify_artifacts:
	do
		let a0 @ abi.arg0
		let r0 @ abi.ret0
		let t0 @ abi.t0
		let t1 @ abi.t1

		frame save abi.lr, abi.s0, align 16
			let out_p @ abi.s0
			out_p = a0

			// 1. Verify Adreno A7xx ir3 binary size > 0 and FULLREGS <= 31
			movi @t0, k_wf_adreno.SIZE
			movi @t1, k_wf_adreno.FULLREGS
			if t0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif t1 >u GPU_WF_MAX_VREGS then
				r0 = abi0.REGI_ERR_STRICT
			else
				// 2. Verify AMD RDNA3 Wave32 binary size > 0
				movi @t0, k_wf_rdna3.SIZE
				if t0 == 0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					// 3. Verify SPIR-V 1.0 size >= 20, word-aligned, and Khronos magic 0x07230203
					movi @t0, k_wf_spirv.SIZE
					t1 = t0
					t1 &= 3
					if t0 <u 20 then
						r0 = abi0.REGI_ERR_INVAL
					elseif t1 ~= 0 then
						r0 = abi0.REGI_ERR_INVAL
					else
						addr @t0, k_wf_spirv
						t0:32 = mem32[t0]
						movi @t1, GPU_SPIRV_MAGIC
						if t0 ~= t1 then
							r0 = abi0.REGI_ERR_INVAL
						else
							// 4. Verify SHADER_IR size >= 8 and 8-byte op aligned (+ AOT CPU SIMD size > 0 when enabled)
							movi @t0, k_wf_ir_end - k_wf_ir
							t1 = t0
							t1 &= 7
							if t0 <u 8 then
								r0 = abi0.REGI_ERR_INVAL
							elseif t1 ~= 0 then
								r0 = abi0.REGI_ERR_INVAL
							else
								movi @t0, GPU_WF_CPU_ISA_ID
								movi @t1, k_wf_cpu_aot_end - k_wf_cpu_aot
								if t0 ~= 0 then
									if t1 == 0 then
										r0 = abi0.REGI_ERR_INVAL
									elseif out_p ~= 0 then
										a0 = out_p
										invoke get_artifacts
									else
										r0 = abi0.REGI_OK
									end
								elseif out_p ~= 0 then
									a0 = out_p
									invoke get_artifacts
								else
									r0 = abi0.REGI_OK
								end
							end
						end
					end
				end
			end
		end
		ret
	end

end
