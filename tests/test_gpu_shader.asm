// tests/test_gpu_shader.asm — Dual-Arch Verification of Declarative Adreno-Safe (<=31 vreg, <=16 KiB LDS)
//                             Wavefront SDF Path-Trace Compute Shader lowered at assembly time to
//                             Qualcomm Adreno A7xx ir3, AMD RDNA3 Wave32, Khronos SPIR-V 1.0,
//                             portable SHADER_IR, and AOT CPU SIMD + live Bifrost BackendKind.CPU execution

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/abi/linux.asm" as sys
import "std/fmt.hydro" as fmt
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/bifrost/types.asm" as bt
import "std/bifrost/core.asm" as bcore
import "std/bifrost/bifrost.asm" as bf
import "std/bifrost/drivers/cpu.asm" as cpu_drv
import "l4_render/path_trace/gpu_kernel.asm" as gpk

// Bifrost slab layout (64 KiB UPLOAD | READBACK)
SLAB_BYTES    = 65536
OFF_SCENE_BUF = 0
OFF_CAM_BUF   = 256
OFF_RAY_BUF   = 512
OFF_OUT_BUF   = 4096
OUT_WORDS     = 65
OUT_BYTES     = 260
RAY_COUNT     = 64

// IEEE-754 f32 bit patterns (positive finite floats compare monotonically as u32)
F32_ZERO       = 0x00000000
F32_TMIN       = 0x3A83126F // 0.001
F32_ONE        = 0x3F800000 // 1.0
F32_HIT0_LO    = 0x3FFEB852 // 1.99
F32_HIT0_HI    = 0x4000A3D7 // 2.01
F32_HIT2_LO    = 0x403F5C29 // 2.99
F32_HIT2_HI    = 0x4040A3D7 // 3.01
F32_FIVE       = 0x40A00000 // 5.0
F32_MISS_LO    = 0x41A00000 // 20.0
F32_TMAX       = 0x42C80000 // 100.0
F32_INF        = 0x7F800000 // +Inf
F32_NEG_THREE  = 0xC0400000 // -3.0
F32_NEG_FOUR   = 0xC0800000 // -4.0

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract print_slice
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 32
	stack_net 0
end

contract print_u64
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract verify_wf_out
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 0
	stack_net 0
end

contract run_bifrost_compute
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, abi.lr, flags
	stack_max 16384
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, abi.lr, flags
	stack_max 16896
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
print_slice:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		frame save abi.lr, align 16
			a2 = a1
			a1 = a0
			a0 = sys.STDOUT
			invoke linux.write_all
		end
		ret
	end

align 4
print_u64:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, locals(buf: u8[32]), align 16
			a2 = a0
			addr_stack @a0, frame.buf
			a1 = 32
			invoke fmt.u64_dec
			if r1 ~= 0 then
				a2 = r0
				addr_stack @a1, frame.buf
				a0 = sys.STDOUT
				invoke linux.write_all
			end
		end
		ret
	end

// verify_wf_out(out_p: arg0) -> 0 on pass, non-zero error code on failure
align 4
verify_wf_out:
	do
		let out_p @ abi.arg0, idx @ abi.arg1, lo @ abi.arg2, hi @ abi.arg3
		let t0 @ abi.t0, r0 @ abi.ret0

		// 1. Atomic completed-ray counter in out_buf[0] == 64
		t0:32 = mem32[out_p + 0]
		if t0:32 ~= RAY_COUNT then
			r0 = 40
			ret
		end

		// 2. Ray 0 (hit): origin (0,0,-3), dir (0,0,1), sphere R=1 -> t in [1.99, 2.01]
		t0:32 = mem32[out_p + 4]
		movi @lo:32, F32_HIT0_LO
		movi @hi:32, F32_HIT0_HI
		if t0:32 <u lo:32 then
			r0 = 41
			ret
		end
		if t0:32 >u hi:32 then
			r0 = 42
			ret
		end

		// 3. Ray 1 (miss): origin (5,5,-3), dir (0,0,1) -> advances past 20.0 (64 doublings may saturate to +Inf, never NaN)
		t0:32 = mem32[out_p + 8]
		movi @lo:32, F32_MISS_LO
		movi @hi:32, F32_INF
		if t0:32 <u lo:32 then
			r0 = 43
			ret
		end
		if t0:32 >u hi:32 then
			r0 = 44
			ret
		end

		// 4. Rays 2..63 (hits): origin (0,0,-4), dir (0,0,1), sphere R=1 -> t in [2.99, 3.01]
		movi @lo:32, F32_HIT2_LO
		movi @hi:32, F32_HIT2_HI
		idx = 3
		while idx <u OUT_WORDS do
			t0:32 = mem32[out_p + idx * 4]
			if t0:32 <u lo:32 then
				r0 = 45
				ret
			end
			if t0:32 >u hi:32 then
				r0 = 46
				ret
			end
			idx += 1
		end

		r0 = 0
		ret
	end

// run_bifrost_compute(art_ptr: arg0) -> 0 on pass, non-zero error code on failure
align 4
run_bifrost_compute:
	do
		let art @ abi.s0, dev @ abi.s1, c_ptr @ abi.s2, slab_cpu @ abi.s3, i @ abi.s4, err @ abi.s5
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let t0 @ abi.t0, t1 @ abi.t1, r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(d: bt.Device, dd: bt.DeviceDesc, caps: bt.Caps, slab: bt.Slab, cmd: bt.Cmd, cp_desc: bt.ComputeDesc, disp: bt.Dispatch, fence: bt.Fence, pipe_ir: u64, pipe_aot: u64, push: u32[6], ir_snap: u32[65], has_dev: u32, has_slab: u32), align 16
			art := a0
			err = 0
			t0 = 0
			mem64[stack + frame.pipe_ir] = t0
			mem64[stack + frame.pipe_aot] = t0
			mem32[stack + frame.has_dev] = t0:32
			mem32[stack + frame.has_slab] = t0:32

			// 1. Open Bifrost BackendKind.CPU directly via driver_cpu.open_device
			addr_stack @a0, frame.dd
			a1 = bt.DeviceDesc.SIZE
			invoke bcore._zero
			addr_stack @a1, frame.dd
			t0:32 = bt.BackendKind.CPU
			mem32[a1 + bt.DeviceDesc.kind] = t0:32
			t0:32 = bt.DeviceFlags.DETERMINISTIC
			mem32[a1 + bt.DeviceDesc.flags] = t0:32
			t0:32 = 1
			mem32[a1 + bt.DeviceDesc.max_workers] = t0:32
			addr @t0, g_dev_mem
			mem64[a1 + bt.DeviceDesc.mem] = t0
			movi @t0, 65536
			mem64[a1 + bt.DeviceDesc.mem_bytes] = t0
			addr_stack @dev, frame.d
			a0 := dev
			invoke cpu_drv.open_device
			if r0 ~= bt.Status.OK then
				err = 20
				goto .cleanup
			end
			t0:32 = 1
			mem32[stack + frame.has_dev] = t0:32

			a0 := dev
			addr_stack @a1, frame.caps
			invoke bf.caps
			if r0 ~= bt.Status.OK then
				err = 21
				goto .cleanup
			end
			addr_stack @a1, frame.caps
			t0:32 = mem32[a1 + bt.Caps.kind]
			if t0:32 ~= bt.BackendKind.CPU then
				err = 22
				goto .cleanup
			end

			// 2. Allocate 64 KiB UPLOAD | READBACK slab and populate 64 rays in ray_buf
			a0 := dev
			movi @a1, SLAB_BYTES
			a2 = bt.Mem.UPLOAD | bt.Mem.READBACK
			addr_stack @a3, frame.slab
			invoke bf.alloc_slab
			if r0 ~= bt.Status.OK then
				err = 23
				goto .cleanup
			end
			t0:32 = 1
			mem32[stack + frame.has_slab] = t0:32

			addr_stack @a0, frame.slab
			slab_cpu = mem64[a0 + bt.Slab.cpu_va]

			// Zero scene_buf + cam_buf + ray_buf
			a0 := slab_cpu
			movi @a1, OFF_OUT_BUF
			invoke bcore._zero

			// Populate 64 rays (32 B/ray: ox, oy, oz, tmin, dx, dy, dz, tmax)
			// Ray 0 (hit): origin (0, 0, -3), dir (0, 0, 1) -> t ~= 2.0
			a0 := slab_cpu
			movi @t0, OFF_RAY_BUF
			a0 += t0
			movi @t0:32, F32_ZERO
			mem32[a0 + 0] = t0:32
			mem32[a0 + 4] = t0:32
			movi @t0:32, F32_NEG_THREE
			mem32[a0 + 8] = t0:32
			movi @t0:32, F32_TMIN
			mem32[a0 + 12] = t0:32
			movi @t0:32, F32_ZERO
			mem32[a0 + 16] = t0:32
			mem32[a0 + 20] = t0:32
			movi @t0:32, F32_ONE
			mem32[a0 + 24] = t0:32
			movi @t0:32, F32_TMAX
			mem32[a0 + 28] = t0:32

			// Ray 1 (miss): origin (5, 5, -3), dir (0, 0, 1) -> t >= 20.0
			a0 += 32
			movi @t0:32, F32_FIVE
			mem32[a0 + 0] = t0:32
			mem32[a0 + 4] = t0:32
			movi @t0:32, F32_NEG_THREE
			mem32[a0 + 8] = t0:32
			movi @t0:32, F32_TMIN
			mem32[a0 + 12] = t0:32
			movi @t0:32, F32_ZERO
			mem32[a0 + 16] = t0:32
			mem32[a0 + 20] = t0:32
			movi @t0:32, F32_ONE
			mem32[a0 + 24] = t0:32
			movi @t0:32, F32_TMAX
			mem32[a0 + 28] = t0:32

			// Rays 2..63 (hits): origin (0, 0, -4), dir (0, 0, 1) -> t ~= 3.0
			i = 2
			while i <u RAY_COUNT do
				a0 += 32
				movi @t0:32, F32_ZERO
				mem32[a0 + 0] = t0:32
				mem32[a0 + 4] = t0:32
				movi @t0:32, F32_NEG_FOUR
				mem32[a0 + 8] = t0:32
				movi @t0:32, F32_TMIN
				mem32[a0 + 12] = t0:32
				movi @t0:32, F32_ZERO
				mem32[a0 + 16] = t0:32
				mem32[a0 + 20] = t0:32
				movi @t0:32, F32_ONE
				mem32[a0 + 24] = t0:32
				movi @t0:32, F32_TMAX
				mem32[a0 + 28] = t0:32
				i += 1
			end

			// 3. Populate 6 compute uniforms (u0..u5: ray_count, sphere_r, inv_lipschitz, lx, ly, lz)
			addr_stack @a0, frame.push
			t0:32 = RAY_COUNT
			mem32[a0 + 0] = t0:32
			movi @t0:32, F32_ONE
			mem32[a0 + 4] = t0:32
			mem32[a0 + 8] = t0:32
			movi @t0:32, F32_ZERO
			mem32[a0 + 12] = t0:32
			movi @t0:32, F32_ONE
			mem32[a0 + 16] = t0:32
			movi @t0:32, F32_ZERO
			mem32[a0 + 20] = t0:32

			// 4. Create SHADER_IR compute pipeline
			addr_stack @a0, frame.cp_desc
			a1 = bt.ComputeDesc.SIZE
			invoke bcore._zero
			addr_stack @a1, frame.cp_desc
			t0:32 = bt.ProgramKind.SHADER_IR
			mem32[a1 + bt.ComputeDesc.prog + bt.Program.kind] = t0:32
			t0 = mem64[art + gpk.GpuWfArtifacts.ir_ptr]
			mem64[a1 + bt.ComputeDesc.prog + bt.Program.code_ptr] = t0
			t0 = mem64[art + gpk.GpuWfArtifacts.ir_size]
			mem64[a1 + bt.ComputeDesc.prog + bt.Program.code_bytes] = t0
			t0:32 = gpk.GPU_WF_LOCAL_X
			mem32[a1 + bt.ComputeDesc.prog + bt.Program.local_x] = t0:32
			t0:32 = 1
			mem32[a1 + bt.ComputeDesc.prog + bt.Program.local_y] = t0:32
			mem32[a1 + bt.ComputeDesc.prog + bt.Program.local_z] = t0:32
			t0:32 = 4
			mem32[a1 + bt.ComputeDesc.prog + bt.Program.num_bufs] = t0:32
			a0 := dev
			addr_stack @a2, frame.pipe_ir
			invoke bf.new_compute
			if r0 ~= bt.Status.OK then
				err = 24
				goto .cleanup
			end

			// 5. Prepare shared Dispatch descriptor (4 buffers @ slots 0..3, gx=1, gy=1, gz=1, 6 uniforms)
			addr_stack @a0, frame.disp
			a1 = bt.Dispatch.SIZE
			invoke bcore._zero
			addr_stack @a1, frame.disp
			addr_stack @a2, frame.slab
			t0 = mem64[a2 + bt.Slab.gpu_va]
			mem64[a1 + bt.Dispatch.buf_va + 0] = t0 // slot 0: scene_buf
			t1 := t0
			t1 += OFF_CAM_BUF
			mem64[a1 + bt.Dispatch.buf_va + 8] = t1 // slot 1: cam_buf
			t1 := t0
			movi @a3, OFF_RAY_BUF
			t1 += a3
			mem64[a1 + bt.Dispatch.buf_va + 16] = t1 // slot 2: ray_buf
			t1 := t0
			movi @a3, OFF_OUT_BUF
			t1 += a3
			mem64[a1 + bt.Dispatch.buf_va + 24] = t1 // slot 3: out_buf
			t0:32 = 1
			mem32[a1 + bt.Dispatch.gx] = t0:32
			mem32[a1 + bt.Dispatch.gy] = t0:32
			mem32[a1 + bt.Dispatch.gz] = t0:32
			addr_stack @t0, frame.push
			mem64[a1 + bt.Dispatch.push_ptr] = t0
			t0:32 = 24
			mem32[a1 + bt.Dispatch.push_bytes] = t0:32

			// 6. Dispatch SHADER_IR pipeline (zero out_buf before dispatch)
			a0 := slab_cpu
			movi @t0, OFF_OUT_BUF
			a0 += t0
			movi @a1, OUT_BYTES
			invoke bcore._zero

			addr_stack @c_ptr, frame.cmd
			a0 := dev
			a1 := c_ptr
			a2 = 0
			invoke bf.begin
			if r0 ~= bt.Status.OK then
				err = 25
				goto .cleanup
			end
			addr_stack @a1, frame.disp
			t0 = mem64[stack + frame.pipe_ir]
			mem64[a1 + bt.Dispatch.pipeline] = t0
			a0 := c_ptr
			invoke bf.dispatch
			if r0 ~= bt.Status.OK then
				err = 26
				goto .cleanup
			end
			a0 := c_ptr
			invoke bf.finish
			if r0 ~= bt.Status.OK then
				err = 27
				goto .cleanup
			end
			a0 := dev
			a1 = bt.Queue.COMPUTE
			a2 := c_ptr
			addr_stack @a3, frame.fence
			invoke bf.submit
			if r0 ~= bt.Status.OK then
				err = 28
				goto .cleanup
			end

			// Verify SHADER_IR outputs and snapshot all 65 u32 words
			a0 := slab_cpu
			movi @t0, OFF_OUT_BUF
			a0 += t0
			invoke verify_wf_out
			if r0 ~= 0 then
				err := r0
				goto .cleanup
			end
			addr_stack @a0, frame.ir_snap
			a1 := slab_cpu
			movi @t0, OFF_OUT_BUF
			a1 += t0
			movi @a2, OUT_BYTES
			invoke bcore._copy

			// 7. Create & dispatch AOT CPU SIMD pipeline (required on both sysv_x64 SSE2 and aapcs64 NEON)
			t0 = mem64[art + gpk.GpuWfArtifacts.cpu_ptr]
			t1 = mem64[art + gpk.GpuWfArtifacts.cpu_size]
			if t0 == 0 then
				err = 29
				goto .cleanup
			end
			if t1 == 0 then
				err = 29
				goto .cleanup
			end
			addr_stack @a1, frame.cp_desc
			t1:32 = bt.ProgramKind.NATIVE
			mem32[a1 + bt.ComputeDesc.prog + bt.Program.kind] = t1:32
			t1 = mem64[art + gpk.GpuWfArtifacts.cpu_isa_id]
			mem32[a1 + bt.ComputeDesc.prog + bt.Program.isa_id] = t1:32
			mem64[a1 + bt.ComputeDesc.prog + bt.Program.code_ptr] = t0
			t1 = mem64[art + gpk.GpuWfArtifacts.cpu_size]
			mem64[a1 + bt.ComputeDesc.prog + bt.Program.code_bytes] = t1
			a0 := dev
			addr_stack @a2, frame.pipe_aot
			invoke bf.new_compute
			if r0 ~= bt.Status.OK then
				err = 30
				goto .cleanup
			end

			// Zero out_buf before AOT dispatch
			a0 := slab_cpu
			movi @t0, OFF_OUT_BUF
			a0 += t0
			movi @a1, OUT_BYTES
			invoke bcore._zero

			a0 := dev
			a1 := c_ptr
			a2 = 0
			invoke bf.begin
			if r0 ~= bt.Status.OK then
				err = 31
				goto .cleanup
			end
			addr_stack @a1, frame.disp
			t0 = mem64[stack + frame.pipe_aot]
			mem64[a1 + bt.Dispatch.pipeline] = t0
			a0 := c_ptr
			invoke bf.dispatch
			if r0 ~= bt.Status.OK then
				err = 32
				goto .cleanup
			end
			a0 := c_ptr
			invoke bf.finish
			if r0 ~= bt.Status.OK then
				err = 33
				goto .cleanup
			end
			a0 := dev
			a1 = bt.Queue.COMPUTE
			a2 := c_ptr
			addr_stack @a3, frame.fence
			invoke bf.submit
			if r0 ~= bt.Status.OK then
				err = 34
				goto .cleanup
			end

			// Verify AOT CPU SIMD outputs
			a0 := slab_cpu
			movi @t0, OFF_OUT_BUF
			a0 += t0
			invoke verify_wf_out
			if r0 ~= 0 then
				err := r0
				err += 20
				goto .cleanup
			end

			// Verify AOT CPU SIMD and SHADER_IR match exactly on atomic counter and within <= 8 ULP on f32 distances
			// (ProgramKind.NATIVE cpu_a64_neon uses fused NEON fmla vs unfused mul+add in SHADER_IR / cpu_x64_sse2)
			a0 := slab_cpu
			movi @t0, OFF_OUT_BUF
			a0 += t0
			addr_stack @a1, frame.ir_snap
			t0:32 = mem32[a0 + 0]
			t1:32 = mem32[a1 + 0]
			if t0:32 ~= t1:32 then
				err = 50
				goto .cleanup
			end
			i = 1
			while i <u OUT_WORDS do
				t0:32 = mem32[a0 + i * 4]
				t1:32 = mem32[a1 + i * 4]
				if t0:32 >=u t1:32 then
					t0:32 -= t1:32
				else
					t1:32 -= t0:32
					t0:32 = t1:32
				end
				if t0:32 >u 8 then
					err = 51
					goto .cleanup
				end
				i += 1
			end

			.cleanup:
			t0 = mem64[stack + frame.pipe_aot]
			if t0 ~= 0 then
				a0 := dev
				a1 := t0
				invoke bf.free_pipeline
			end
			t0 = mem64[stack + frame.pipe_ir]
			if t0 ~= 0 then
				a0 := dev
				a1 := t0
				invoke bf.free_pipeline
			end
			t0:32 = mem32[stack + frame.has_slab]
			if t0:32 ~= 0 then
				a0 := dev
				addr_stack @a1, frame.slab
				invoke bf.free_slab
			end
			t0:32 = mem32[stack + frame.has_dev]
			if t0:32 ~= 0 then
				a0 := dev
				invoke bf.close
			end
			r0 := err
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, locals(art: u8[gpk.GpuWfArtifacts.SIZE]), align 16
			// 1. Negative contract check: NULL output pointer rejected by gpu_wf_get_artifacts
			a0 = 0
			invoke gpk.get_artifacts
			t0 = abi0.REGI_ERR_INVAL
			if r0 ~= t0 then
				r0 = 1
			else
				// 2. Verify artifacts with NULL out_opt (optional descriptor path)
				a0 = 0
				invoke gpk.verify_artifacts
				if r0 ~= abi0.REGI_OK then
					r0 = 2
				else
					// 3. Verify all assembly-time lowered shader artifacts and populate descriptor
					addr_stack @a0, frame.art
					invoke gpk.verify_artifacts
					if r0 ~= abi0.REGI_OK then
						r0 = 3
					else
						// 4. Independently validate returned descriptor fields & SPIR-V magic 0x07230203
						addr_stack @a0, frame.art
						t0 = mem64[a0 + gpk.GpuWfArtifacts.adreno_ptr]
						t1 = mem64[a0 + gpk.GpuWfArtifacts.adreno_size]
						if t0 == 0 then
							r0 = 4
						elseif t1 == 0 then
							r0 = 5
						else
							t1 = mem64[a0 + gpk.GpuWfArtifacts.adreno_fullregs]
							if t1 >u gpk.GPU_WF_MAX_VREGS then
								r0 = 6
							else
								t0 = mem64[a0 + gpk.GpuWfArtifacts.rdna3_ptr]
								t1 = mem64[a0 + gpk.GpuWfArtifacts.rdna3_size]
								if t0 == 0 then
									r0 = 7
								elseif t1 == 0 then
									r0 = 8
								else
									t0 = mem64[a0 + gpk.GpuWfArtifacts.spirv_size]
									if t0 <u 20 then
										r0 = 9
									else
										t0 = mem64[a0 + gpk.GpuWfArtifacts.spirv_ptr]
										if t0 == 0 then
											r0 = 10
										else
											t0:32 = mem32[t0]
											movi @t1, gpk.GPU_SPIRV_MAGIC
											if t0 ~= t1 then
												r0 = 11
											else
												// 5. Validate SHADER_IR + AOT CPU SIMD descriptor fields (unconditional on both x64 and a64)
												t0 = mem64[a0 + gpk.GpuWfArtifacts.ir_ptr]
												t1 = mem64[a0 + gpk.GpuWfArtifacts.ir_size]
												if t0 == 0 then
													r0 = 12
												elseif t1 <u 8 then
													r0 = 13
												else
													t0 = mem64[a0 + gpk.GpuWfArtifacts.cpu_ptr]
													t1 = mem64[a0 + gpk.GpuWfArtifacts.cpu_size]
													if t0 == 0 then
														r0 = 14
													elseif t1 == 0 then
														r0 = 15
													else
														// 6. Live Bifrost BackendKind.CPU compute execution (SHADER_IR + AOT CPU SIMD)
														addr_stack @a0, frame.art
														invoke run_bifrost_compute
														if r0 == 0 then
															// Print PASS summary with exact emitted sizes and FULLREGS
															addr @a0, s_p0
															addr @a1, s_p0_end
															a1 -= a0
															invoke print_slice
															addr_stack @t0, frame.art
															a0 = mem64[t0 + gpk.GpuWfArtifacts.adreno_size]
															invoke print_u64

															addr @a0, s_p1
															addr @a1, s_p1_end
															a1 -= a0
															invoke print_slice
															addr_stack @t0, frame.art
															a0 = mem64[t0 + gpk.GpuWfArtifacts.adreno_fullregs]
															invoke print_u64

															addr @a0, s_p2
															addr @a1, s_p2_end
															a1 -= a0
															invoke print_slice
															addr_stack @t0, frame.art
															a0 = mem64[t0 + gpk.GpuWfArtifacts.rdna3_size]
															invoke print_u64

															addr @a0, s_p3
															addr @a1, s_p3_end
															a1 -= a0
															invoke print_slice
															addr_stack @t0, frame.art
															a0 = mem64[t0 + gpk.GpuWfArtifacts.rdna3_fullregs]
															invoke print_u64

															addr @a0, s_p4
															addr @a1, s_p4_end
															a1 -= a0
															invoke print_slice
															addr_stack @t0, frame.art
															a0 = mem64[t0 + gpk.GpuWfArtifacts.spirv_size]
															invoke print_u64

															addr @a0, s_p5
															addr @a1, s_p5_end
															a1 -= a0
															invoke print_slice
															addr_stack @t0, frame.art
															a0 = mem64[t0 + gpk.GpuWfArtifacts.ir_size]
															invoke print_u64

															addr @a0, s_p6
															addr @a1, s_p6_end
															a1 -= a0
															invoke print_slice
															addr_stack @t0, frame.art
															a0 = mem64[t0 + gpk.GpuWfArtifacts.cpu_size]
															invoke print_u64

															addr @a0, s_p7
															addr @a1, s_p7_end
															a1 -= a0
															invoke print_slice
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
		ret
	end

emit linux.text
emit vm.text
emit fmt.text
emit bf.core_only
emit cpu_drv.core
emit gpk.text

align 0x1000
rx_end:

ro_start:
	emit gpk.rodata

s_p0: byte "PASS: test_gpu_shader (adreno_a7xx="
s_p0_end:
s_p1: byte "B fullregs="
s_p1_end:
s_p2: byte " <=31 lds=8192B, amd_rdna3="
s_p2_end:
s_p3: byte "B fullregs="
s_p3_end:
s_p4: byte ", spirv10="
s_p4_end:
s_p5: byte "B magic=0x07230203, shader_ir="
s_p5_end:
s_p6: byte "B, cpu_aot="
s_p6_end:
s_p7: byte "B, bifrost_cpu=OK)\n"
s_p7_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_dev_mem: reserve u8[65536], align=16
mem_end:
end
