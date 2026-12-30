// tests/test_path_trace.asm — Dual-Arch Mixed-Scene Path Tracer Verification
//                             (Tri-Mesh Floor + Gold Cube + Analytic SDF Torus-Sphere Blend +
//                              Exit-Bounded Woodcock Scattering SDF + Sparse Voxel BrickTree ->
//                              5-Pass A-Trous Denoiser -> OCIO AgX PNG)

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/abi/linux.asm" as sys
import "std/mem.hydro" as mem
import "std/mem_simd.hydro" as smem
import "std/bifrost/drivers/cpu_pixel.hydro" as spix
import "std/algo.hydro" as algo
import "std/atomic.asm" as atom
import "std/alloc/slab.asm" as slab
import "std/math/f16.hydro" as f16
import "std/math/f64_bits.hydro" as fb
import "std/math/noise.hydro" as noise
import "std/scene/env_sky.hydro" as env_sky
import "std/math/math3d_f64.hydro" as m3d
import "std/fmt.hydro" as fmt
import "std/ds/bytebuf.asm" as bb
import "std/compress/deflate.hydro" as def
import "std/image/png.hydro" as png
import "std/crypto/blake3.hydro" as blake3
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/os/sync_linux.asm" as sync
import "std/os/thread_linux.asm" as thr
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "l4_render/core/render_core.asm" as rc
import "l4_render/path_trace/scene_bvh.asm" as bvh
import "l4_render/compositor/compositor.asm" as comp
import "l3_domain/sequencer/sequencer.asm" as seq
import "l4_render/path_trace/pt_shading.hydro" as pt_sh
import "l4_render/path_trace/integrator.asm" as pt
import "l4_render/path_trace/pt_fast.hydro" as pt_fast

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 13312
	stack_net 0
end

contract test_wave5b_pt
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 12288
	stack_net 0
end

contract test_track9a_overrides
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 11264
	stack_net 0
end

contract test_sky_and_hdr_post
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 12288
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cfg: u8[160], df1: u8[96], ops1: u8[192], df2: u8[96], ops2: u8[64], off: u8[24], png_len: u64, fd: i64), align 16
			let sc @ abi.s0, mats @ abi.s1, msh @ abi.s2, tree @ abi.s3
			addr @sc, g_scene
			addr @mats, g_mats
			addr @msh, g_floor
			addr @tree, g_tree

			a0 = sc
			invoke bvh.init

			// ---- Setup 5 PBR Materials ----
			// Mat 0: Matte warm studio floor (0.65, 0.63, 0.60, met=0, rough=0.8)
			a0 = mats
			a1 = 320
			invoke mem.zero
			movi @t0, 0x3FE4CCCCCCCCCCCD            // 0.65
			mem64[mats + rc.Material.albedo_r] = t0
			movi @t0, 0x3FE428F5C28F5C29            // 0.63
			mem64[mats + rc.Material.albedo_g] = t0
			movi @t0, 0x3FE3333333333333            // 0.60
			mem64[mats + rc.Material.albedo_b] = t0
			movi @t0, 0x3FE999999999999A            // 0.8
			mem64[mats + rc.Material.roughness] = t0

			// Mat 1: Metallic Gold (0.95, 0.76, 0.35, met=0.85, rough=0.2)
			a0 = mats
			a0 += 64
			movi @t0, 0x3FEE666666666666            // 0.95
			mem64[a0 + rc.Material.albedo_r] = t0
			movi @t0, 0x3FE851EB851EB852            // 0.76
			mem64[a0 + rc.Material.albedo_g] = t0
			movi @t0, 0x3FD6666666666666            // 0.35
			mem64[a0 + rc.Material.albedo_b] = t0
			movi @t0, 0x3FEB333333333333            // 0.85
			mem64[a0 + rc.Material.metallic] = t0
			movi @t0, 0x3FC999999999999A            // 0.2
			mem64[a0 + rc.Material.roughness] = t0

			// Mat 2: Glossy Copper SDF (0.88, 0.45, 0.28, met=0.2, rough=0.25)
			a0 = mats
			a0 += 128
			movi @t0, 0x3FEC28F5C28F5C29            // 0.88
			mem64[a0 + rc.Material.albedo_r] = t0
			movi @t0, 0x3FDCCCCCCCCCCCCD            // 0.45
			mem64[a0 + rc.Material.albedo_g] = t0
			movi @t0, 0x3FD1EB851EB851EC            // 0.28
			mem64[a0 + rc.Material.albedo_b] = t0
			movi @t0, 0x3FC999999999999A            // 0.2
			mem64[a0 + rc.Material.metallic] = t0
			movi @t0, 0x3FD0000000000000            // 0.25
			mem64[a0 + rc.Material.roughness] = t0

			// Mat 3: Translucent Teal Scattering Resin (0.28, 0.78, 0.88)
			a0 = mats
			a0 += 192
			movi @t0, 0x3FD1EB851EB851EC            // 0.28
			mem64[a0 + rc.Material.albedo_r] = t0
			movi @t0, 0x3FE8F5C28F5C28F6            // 0.78
			mem64[a0 + rc.Material.albedo_g] = t0
			movi @t0, 0x3FEC28F5C28F5C29            // 0.88
			mem64[a0 + rc.Material.albedo_b] = t0
			movi @t0, 0x3FD999999999999A            // 0.4
			mem64[a0 + rc.Material.roughness] = t0

			// Mat 4: Cobalt Blue Voxels (0.22, 0.48, 0.90)
			a0 = mats
			a0 += 256
			movi @t0, 0x3FCC28F5C28F5C29            // 0.22
			mem64[a0 + rc.Material.albedo_r] = t0
			movi @t0, 0x3FDEB851EB851EB8            // 0.48
			mem64[a0 + rc.Material.albedo_g] = t0
			movi @t0, 0x3FECCCCCCCCCCCCD            // 0.90
			mem64[a0 + rc.Material.albedo_b] = t0
			movi @t0, 0x3FE0000000000000            // 0.5
			mem64[a0 + rc.Material.roughness] = t0

			// ---- Instance 0: Tri-Mesh Floor (16 x 16 x 0.4 at z = -1.2) ----
			a0 = msh
			movi @a1, 0x4030000000000000            // 16.0
			movi @a2, 0x4030000000000000
			movi @a3, 0x3FD999999999999A            // 0.4
			invoke em.make_box
			a0 = msh
			a1 = 0
			a2 = 0
			movi @a3, 0xBFF3333333333333            // -1.2
			invoke em.move
			a0 = sc
			a1 = msh
			a2 = 0
			invoke bvh.add_mesh

			// ---- Instance 1: Tri-Mesh Gold Cube (1.4^3 at (-2.1, 0.2, -0.3)) ----
			addr @msh, g_cube
			a0 = msh
			movi @a1, 0x3FF6666666666666            // 1.4
			movi @a2, 0x3FF6666666666666
			movi @a3, 0x3FF6666666666666
			invoke em.make_box
			a0 = msh
			movi @a1, 0xC000CCCCCCCCCCCD            // -2.1
			movi @a2, 0x3FC999999999999A            // +0.2
			movi @a3, 0xBFD3333333333333            // -0.3
			invoke em.move
			a0 = sc
			a1 = msh
			a2 = 1
			invoke bvh.add_mesh

			// ---- Instance 2: Analytic SDF Smooth-Blended Copper Torus + Sphere at (0, 0, 0) ----
			addr_stack @a0, frame.df1
			a1 = 96
			invoke mem.zero
			addr_stack @a0, frame.ops1
			a1 = 192
			invoke mem.zero
			addr_stack @a0, frame.ops1
			t0 = tv.FieldOpKind.PRIM_TORUS
			mem16[a0 + 0 + tv.FieldOp.opcode] = t0
			movi @t0, 0x3F800000                    // R=1.0f
			mem32[a0 + 0 + tv.FieldOp.p + 0] = t0:32
			movi @t0, 0x3EB33333                    // r=0.35f
			mem32[a0 + 0 + tv.FieldOp.p + 4] = t0:32
			t0 = tv.FieldOpKind.PRIM_SPHERE
			mem16[a0 + 64 + tv.FieldOp.opcode] = t0
			movi @t0, 0x3F4CCCCD                    // r=0.8f
			mem32[a0 + 64 + tv.FieldOp.p + 0] = t0:32
			t0 = tv.FieldOpKind.BOOL_UNION
			mem16[a0 + 128 + tv.FieldOp.opcode] = t0
			t0 = tv.BlendKind.SMOOTH << 4
			mem16[a0 + 128 + tv.FieldOp.flags] = t0
			movi @t0, 0x3E99999A                    // k=0.3f
			mem32[a0 + 128 + tv.FieldOp.geo_blend_k] = t0:32

			addr_stack @a1, frame.df1
			mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
			t0 = 3
			mem32[a1 + tv.DistanceField.op_count] = t0:32
			movi @t0, 0xBFC00000                    // -1.5f
			mem32[a1 + tv.DistanceField.bbox_min + 0] = t0:32
			mem32[a1 + tv.DistanceField.bbox_min + 4] = t0:32
			mem32[a1 + tv.DistanceField.bbox_min + 8] = t0:32
			movi @t0, 0x3FC00000                    // +1.5f
			mem32[a1 + tv.DistanceField.bbox_max + 0] = t0:32
			mem32[a1 + tv.DistanceField.bbox_max + 4] = t0:32
			mem32[a1 + tv.DistanceField.bbox_max + 8] = t0:32
			movi @t0, 0x3F800000
			mem32[a1 + tv.DistanceField.lipschitz_global] = t0:32

			a0 = sc
			addr_stack @a1, frame.df1
			a2 = 2
			a3 = 0
			a4 = 0
			invoke bvh.add_sdf

			// ---- Instance 3: Translucent Teal Scattering SDF Sphere (r=0.85, sigma_t=1.2) at (+2.1, -0.2, -0.15) ----
			addr_stack @a0, frame.df2
			a1 = 96
			invoke mem.zero
			addr_stack @a0, frame.ops2
			a1 = 64
			invoke mem.zero
			addr_stack @a0, frame.ops2
			t0 = tv.FieldOpKind.PRIM_SPHERE
			mem16[a0 + tv.FieldOp.opcode] = t0
			movi @t0, 0x3F59999A                    // r=0.85f
			mem32[a0 + tv.FieldOp.p + 0] = t0:32
			addr_stack @a1, frame.df2
			mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
			t0 = 1
			mem32[a1 + tv.DistanceField.op_count] = t0:32
			movi @t0, 0xBF666666                    // -0.9f
			mem32[a1 + tv.DistanceField.bbox_min + 0] = t0:32
			mem32[a1 + tv.DistanceField.bbox_min + 4] = t0:32
			mem32[a1 + tv.DistanceField.bbox_min + 8] = t0:32
			movi @t0, 0x3F666666                    // +0.9f
			mem32[a1 + tv.DistanceField.bbox_max + 0] = t0:32
			mem32[a1 + tv.DistanceField.bbox_max + 4] = t0:32
			mem32[a1 + tv.DistanceField.bbox_max + 8] = t0:32
			movi @t0, 0x3F800000
			mem32[a1 + tv.DistanceField.lipschitz_global] = t0:32

			addr_stack @a0, frame.off
			movi @t0, 0x4000CCCCCCCCCCCD            // +2.1
			mem64[a0 + 0] = t0
			movi @t0, 0xBFC999999999999A            // -0.2
			mem64[a0 + 8] = t0
			movi @t0, 0xBFC3333333333333            // -0.15
			mem64[a0 + 16] = t0
			a0 = sc
			addr_stack @a1, frame.df2
			a2 = 3
			addr_stack @a3, frame.off
			movi @a4, 0x3F99999A                    // sigma_t = 1.2f (Exit-Bounded Woodcock!)
			invoke bvh.add_sdf

			// ---- Instance 4: Sparse Voxel BrickTree 3-step stair block at (-0.6, -2.0, -1.0) ----
			a0 = tree
			movi @a1, 0x3FD999999999999A            // pitch = 0.4
			movi @a2, 4096
			invoke bt.init
			a0 = tree
			a1 = 0
			a2 = 0
			a3 = 0
			a4 = 1
			invoke bt.set_voxel
			a0 = tree
			a1 = 1
			a2 = 0
			a3 = 0
			a4 = 1
			invoke bt.set_voxel
			a0 = tree
			a1 = 2
			a2 = 0
			a3 = 0
			a4 = 1
			invoke bt.set_voxel
			a0 = tree
			a1 = 1
			a2 = 0
			a3 = 1
			a4 = 1
			invoke bt.set_voxel
			a0 = tree
			a1 = 2
			a2 = 0
			a3 = 1
			a4 = 1
			invoke bt.set_voxel
			a0 = tree
			a1 = 2
			a2 = 0
			a3 = 2
			a4 = 1
			invoke bt.set_voxel

			addr_stack @a0, frame.off
			movi @t0, 0xBFE3333333333333            // -0.6
			mem64[a0 + 0] = t0
			movi @t0, 0xC000000000000000            // -2.0
			mem64[a0 + 8] = t0
			movi @t0, 0xBFF0000000000000            // -1.0
			mem64[a0 + 16] = t0
			a0 = sc
			a1 = tree
			a2 = 4
			addr_stack @a3, frame.off
			a4 = 4
			invoke bvh.add_voxel

			// ---- Configure 256x256 @ 8 spp, 3 bounces, 5-pass A-Trous Denoiser, AgX PNG ----
			addr_stack @a0, frame.cfg
			a1 = pt.PtConfig.SIZE
			invoke mem.zero
			addr_stack @a0, frame.cfg
			t0 = 256
			mem32[a0 + pt.PtConfig.width] = t0:32
			mem32[a0 + pt.PtConfig.height] = t0:32
			t0 = 8
			mem32[a0 + pt.PtConfig.spp] = t0:32
			t0 = 3
			mem32[a0 + pt.PtConfig.max_bounces] = t0:32
			t0 = 5
			mem32[a0 + pt.PtConfig.denoise_passes] = t0:32
			t0 = 5
			mem32[a0 + pt.PtConfig.mat_count] = t0:32
			mem64[a0 + pt.PtConfig.mats_ptr] = mats
			t0 = 2026
			mem64[a0 + pt.PtConfig.seed] = t0
			// Camera at (0.0, -6.5, 2.8) looking at (0.0, 0.0, -0.3)
			t0 = 0
			mem64[a0 + pt.PtConfig.cam_pos + 0] = t0
			movi @t0, 0xC01A000000000000            // -6.5
			mem64[a0 + pt.PtConfig.cam_pos + 8] = t0
			movi @t0, 0x4006666666666666            // +2.8
			mem64[a0 + pt.PtConfig.cam_pos + 16] = t0
			t0 = 0
			mem64[a0 + pt.PtConfig.cam_target + 0] = t0
			mem64[a0 + pt.PtConfig.cam_target + 8] = t0
			movi @t0, 0xBFD3333333333333            // -0.3
			mem64[a0 + pt.PtConfig.cam_target + 16] = t0
			movi @t0, 0x3FDC000000000000            // tan_half = 0.4375
			mem64[a0 + pt.PtConfig.cam_tan_half] = t0
			// Soft area key light at (3.5, -4.0, 6.0), radius=1.5, warm white (8.0, 7.5, 6.8)
			movi @t0, 0x400C000000000000            // 3.5
			mem64[a0 + pt.PtConfig.light_pos + 0] = t0
			movi @t0, 0xC010000000000000            // -4.0
			mem64[a0 + pt.PtConfig.light_pos + 8] = t0
			movi @t0, 0x4018000000000000            // 6.0
			mem64[a0 + pt.PtConfig.light_pos + 16] = t0
			movi @t0, 0x4020000000000000            // 8.0
			mem64[a0 + pt.PtConfig.light_rgb + 0] = t0
			movi @t0, 0x401E000000000000            // 7.5
			mem64[a0 + pt.PtConfig.light_rgb + 8] = t0
			movi @t0, 0x401B333333333333            // 6.8
			mem64[a0 + pt.PtConfig.light_rgb + 16] = t0
			movi @t0, 0x3FF8000000000000            // 1.5
			mem64[a0 + pt.PtConfig.light_radius] = t0

			a0 = sc
			invoke bvh.build_bvh

			a0 = sc
			addr_stack @a1, frame.cfg
			addr @a2, g_png_out
			movi @a3, 524288
			invoke pt.render_png
			if r1 ~= abi0.REGI_OK then
				r0 = 1
			else
				movi @t0, 5000
				if r0 <u t0 then
					r0 = 2
				else
					mem64[stack + frame.png_len] = r0
					// Save rendered PNG to /tmp/opencode/m4c_pathtrace.png for local Molmo3-8B visual verification!
					movi @a0, sys.AT_FDCWD
					addr @a1, s_out_path
					movi @a2, sys.O_WRONLY | sys.O_CREAT | sys.O_TRUNC
					movi @a3, 0x1A4                     // 0644
					invoke linux.openat
					if r0 >=s 0 then
						mem64[stack + frame.fd] = r0
						a0 := r0
						addr @a1, g_png_out
						a2 = mem64[stack + frame.png_len]
						invoke linux.write_all
						a0 = mem64[stack + frame.fd]
						invoke linux.close
					end

					a0 = sc
					invoke bvh.destroy
					addr @a0, g_floor
					invoke em.free
					addr @a0, g_cube
					invoke em.free
					a0 = tree
					invoke bt.destroy

					invoke test_wave5b_pt
					if r0 == 0 then
						invoke test_track9a_overrides
					end
					if r0 == 0 then
						invoke test_sky_and_hdr_post
					end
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
		ret
	end

// Wave 5B Path Tracer verification:
//   1. Glass dielectric transmission (transmission=0.95, ior=1.5) transmits light from emissive backdrop behind sphere!
//   2. Multi-light NEE illuminates diffuse wall directly from emissive scene mesh (bounce 0, key light = 0)!
//   3. Metallic smooth steel vs matte rough plastic specular contrast (GGX VNDF + EditMesh.mat_mr)!
//   4. Textured mesh barycentric UV sampling with MESH_FLAG_CORNER_UV (left=RED, right=BLUE)!
//   5. 500m large-scale ray trace without t_max=100 clipping!
//   6. Khronos PBR Neutral tonemap render_png + render_meshes_png with EditMesh.mat_mr!
align 4
test_wave5b_pt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cfg: u8[160], df: u8[96], op: u8[64], ray: u8[48], rng: u8[16], rad: u8[24], aov: u8[64], res: u64, acc_g: u64, acc_o: u64, si: u64, mptrs: u64[2]), align 16
			let sc @ abi.s0, mats @ abi.s1, msh @ abi.s2, ex @ abi.s3
			addr @sc, g_scene
			addr @mats, g_mats
			t0 = 0
			mem64[stack + frame.res] = t0

			// ---- Test 1: Glass Transmission (transmission=0.95, ior=1.5) vs Opaque Sphere ----
			a0 = sc
			invoke bvh.init
			a0 = mats
			a1 = 320
			invoke mem.zero

			// Mat 0: Bright red emissive backdrop (albedo=(1.0, 0.05, 0.05), emission=8.0)
			movi @t0, rc.F64_ONE
			mem64[mats + rc.Material.albedo_r] = t0
			movi @t0, 0x3FA999999999999A            // 0.05
			mem64[mats + rc.Material.albedo_g] = t0
			mem64[mats + rc.Material.albedo_b] = t0
			movi @t0, 0x4020000000000000            // emission = 8.0
			mem64[mats + rc.Material.emission] = t0

			// Mat 1: Clear Glass (albedo=(0.98, 0.98, 0.98), roughness=0.04, ior=1.5, transmission=0.95)
			a0 = mats
			a0 += 64
			movi @t0, 0x3FEF5C28F5C28F5C            // 0.98
			mem64[a0 + rc.Material.albedo_r] = t0
			mem64[a0 + rc.Material.albedo_g] = t0
			mem64[a0 + rc.Material.albedo_b] = t0
			movi @t0, 0x3FA47AE147AE147B            // 0.04
			mem64[a0 + rc.Material.roughness] = t0
			movi @t0, 0x3FF8000000000000            // ior = 1.5
			mem64[a0 + rc.Material.ior] = t0
			movi @t0, 0x3FEE666666666666            // transmission = 0.95
			mem64[a0 + rc.Material.transmission] = t0

			// Mat 2: Dark Opaque Sphere (albedo=(0.05, 0.05, 0.05), roughness=0.9, transmission=0.0)
			a0 = mats
			a0 += 128
			movi @t0, 0x3FA999999999999A            // 0.05
			mem64[a0 + rc.Material.albedo_r] = t0
			mem64[a0 + rc.Material.albedo_g] = t0
			mem64[a0 + rc.Material.albedo_b] = t0
			movi @t0, 0x3FECCCCCCCCCCCCD            // 0.9
			mem64[a0 + rc.Material.roughness] = t0

			// Backdrop box (6 x 0.5 x 6) at (0, +4.0, 0)
			addr @msh, g_floor
			a0 = msh
			movi @a1, 0x4018000000000000            // 6.0
			movi @a2, rc.F64_HALF                   // 0.5
			movi @a3, 0x4018000000000000            // 6.0
			invoke em.make_box
			a0 = msh
			a1 = 0
			movi @a2, 0x4010000000000000            // +4.0
			a3 = 0
			invoke em.move
			a0 = sc
			a1 = msh
			a2 = 0
			invoke bvh.add_mesh

			// Glass SDF sphere r=1.0 at (0, 0, 0)
			addr_stack @a0, frame.df
			a1 = 96
			invoke mem.zero
			addr_stack @a0, frame.op
			a1 = 64
			invoke mem.zero
			addr_stack @a0, frame.op
			t0 = tv.FieldOpKind.PRIM_SPHERE
			mem16[a0 + tv.FieldOp.opcode] = t0
			movi @t0, 0x3F800000                    // r=1.0f
			mem32[a0 + tv.FieldOp.p + 0] = t0:32
			addr_stack @a1, frame.df
			mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
			t0 = 1
			mem32[a1 + tv.DistanceField.op_count] = t0:32
			movi @t0, 0xBF800000                    // -1.0f
			mem32[a1 + tv.DistanceField.bbox_min + 0] = t0:32
			mem32[a1 + tv.DistanceField.bbox_min + 4] = t0:32
			mem32[a1 + tv.DistanceField.bbox_min + 8] = t0:32
			movi @t0, 0x3F800000                    // +1.0f
			mem32[a1 + tv.DistanceField.bbox_max + 0] = t0:32
			mem32[a1 + tv.DistanceField.bbox_max + 4] = t0:32
			mem32[a1 + tv.DistanceField.bbox_max + 8] = t0:32
			mem32[a1 + tv.DistanceField.lipschitz_global] = t0:32

			a0 = sc
			addr_stack @a1, frame.df
			a2 = 1                                  // Mat 1 = Glass
			a3 = 0
			a4 = 0
			invoke bvh.add_sdf
			a0 = sc
			invoke bvh.build_bvh

			addr_stack @a0, frame.cfg
			a1 = pt.PtConfig.SIZE
			invoke mem.zero
			addr_stack @a0, frame.cfg
			t0 = 5
			mem32[a0 + pt.PtConfig.max_bounces] = t0:32
			t0 = 3
			mem32[a0 + pt.PtConfig.mat_count] = t0:32
			mem64[a0 + pt.PtConfig.mats_ptr] = mats

			// Trace 16 samples from (0, -4, 0) along +Y through glass sphere
			addr_stack @a0, frame.ray
			t0 = 0
			mem64[a0 + bvh.PtRay.ox] = t0
			movi @t0, 0xC010000000000000            // -4.0
			mem64[a0 + bvh.PtRay.oy] = t0
			t0 = 0
			mem64[a0 + bvh.PtRay.oz] = t0
			mem64[a0 + bvh.PtRay.dx] = t0
			movi @t0, rc.F64_ONE
			mem64[a0 + bvh.PtRay.dy] = t0
			t0 = 0
			mem64[a0 + bvh.PtRay.dz] = t0

			addr_stack @a0, frame.rng
			a1 = 101
			a2 = 1
			invoke rc.rng_seed

			t0 = 0
			mem64[stack + frame.acc_g] = t0
			mem64[stack + frame.si] = t0
			while t0 <u 16 do
				a0 = sc
				addr_stack @a1, frame.cfg
				addr_stack @a2, frame.ray
				addr_stack @a3, frame.rng
				addr_stack @a4, frame.rad
				a5 = 0
				invoke pt._pt_trace_sample
				addr_stack @t0, frame.rad
				a0 = mem64[t0 + 0]
				a1 = mem64[stack + frame.acc_g]
				invoke fm.add
				mem64[stack + frame.acc_g] = r0
				t0 = mem64[stack + frame.si]
				t0 += 1
				mem64[stack + frame.si] = t0
			end

			// Switch sphere instance 1 to Mat 2 (Opaque) and trace 16 samples!
			a0 = sc
			a1 = 1
			invoke bvh.inst_ptr
			t0 = 2
			mem32[r0 + bvh.RayInstance.mat_id] = t0:32

			t0 = 0
			mem64[stack + frame.acc_o] = t0
			mem64[stack + frame.si] = t0
			while t0 <u 16 do
				a0 = sc
				addr_stack @a1, frame.cfg
				addr_stack @a2, frame.ray
				addr_stack @a3, frame.rng
				addr_stack @a4, frame.rad
				a5 = 0
				invoke pt._pt_trace_sample
				addr_stack @t0, frame.rad
				a0 = mem64[t0 + 0]
				a1 = mem64[stack + frame.acc_o]
				invoke fm.add
				mem64[stack + frame.acc_o] = r0
				t0 = mem64[stack + frame.si]
				t0 += 1
				mem64[stack + frame.si] = t0
			end

			// Glass total R over 16 samples must be > 40.0 (avg > 2.5) and >> opaque (< 5.0)!
			a0 = mem64[stack + frame.acc_g]
			movi @a1, 0x4044000000000000            // 40.0
			invoke fm.cmp_gt
			if r0 == 0 then
				t0 = 40
				mem64[stack + frame.res] = t0
			end
			a0 = mem64[stack + frame.acc_o]
			movi @a1, 0x4014000000000000            // 5.0
			invoke fm.cmp_lt
			if r0 == 0 then
				t0 = 41
				mem64[stack + frame.res] = t0
			end

			a0 = sc
			invoke bvh.destroy
			addr @a0, g_floor
			invoke em.free

			// ---- Test 2: Metallic Smooth vs Matte Rough Contrast (GGX VNDF + BRDF) ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = sc
				invoke bvh.init
				a0 = mats
				a1 = 128
				invoke mem.zero
				// Mat 0: Polished Steel (albedo=0.9, metallic=0.95, roughness=0.08)
				movi @t0, 0x3FECCCCCCCCCCCCD        // 0.9
				mem64[mats + rc.Material.albedo_r] = t0
				mem64[mats + rc.Material.albedo_g] = t0
				mem64[mats + rc.Material.albedo_b] = t0
				movi @t0, 0x3FEE666666666666        // 0.95
				mem64[mats + rc.Material.metallic] = t0
				movi @t0, 0x3FB47AE147AE147B        // 0.08
				mem64[mats + rc.Material.roughness] = t0
				// Mat 1: Matte Rough Plastic (albedo=0.2, metallic=0.0, roughness=0.95)
				a0 = mats
				a0 += 64
				movi @t0, 0x3FC999999999999A        // 0.2
				mem64[a0 + rc.Material.albedo_r] = t0
				mem64[a0 + rc.Material.albedo_g] = t0
				mem64[a0 + rc.Material.albedo_b] = t0
				movi @t0, 0x3FEE666666666666        // 0.95
				mem64[a0 + rc.Material.roughness] = t0

				// Flat slab at z = 0 (top face at z = 0.5)
				addr @msh, g_floor
				a0 = msh
				movi @a1, 0x4010000000000000        // 4.0
				movi @a2, 0x4010000000000000        // 4.0
				movi @a3, rc.F64_ONE                // 1.0
				invoke em.make_box
				a0 = sc
				a1 = msh
				a2 = 0                              // Mat 0 = Polished Steel
				invoke bvh.add_mesh
				a0 = sc
				invoke bvh.build_bvh

				addr_stack @a0, frame.cfg
				a1 = pt.PtConfig.SIZE
				invoke mem.zero
				addr_stack @a0, frame.cfg
				t0 = 2
				mem32[a0 + pt.PtConfig.max_bounces] = t0:32
				mem32[a0 + pt.PtConfig.mat_count] = t0:32
				mem64[a0 + pt.PtConfig.mats_ptr] = mats
				// Key light at specular mirror direction (+2.0, 0, +2.5), radius=0.0, RGB=(10,10,10)
				movi @t0, 0x4000000000000000        // +2.0
				mem64[a0 + pt.PtConfig.light_pos + 0] = t0
				t0 = 0
				mem64[a0 + pt.PtConfig.light_pos + 8] = t0
				movi @t0, 0x4004000000000000        // +2.5
				mem64[a0 + pt.PtConfig.light_pos + 16] = t0
				movi @t0, 0x4024000000000000        // 10.0
				mem64[a0 + pt.PtConfig.light_rgb + 0] = t0
				mem64[a0 + pt.PtConfig.light_rgb + 8] = t0
				mem64[a0 + pt.PtConfig.light_rgb + 16] = t0

				// Ray from (-2.0, 0, +2.5) toward (0, 0, 0.5) -> dir = (0.7071, 0, -0.7071)
				addr_stack @a0, frame.ray
				movi @t0, 0xC000000000000000        // -2.0
				mem64[a0 + bvh.PtRay.ox] = t0
				t0 = 0
				mem64[a0 + bvh.PtRay.oy] = t0
				movi @t0, 0x4004000000000000        // +2.5
				mem64[a0 + bvh.PtRay.oz] = t0
				movi @t0, 0x3FE6A09E667F3BCD        // +sqrt(0.5)
				mem64[a0 + bvh.PtRay.dx] = t0
				t0 = 0
				mem64[a0 + bvh.PtRay.dy] = t0
				movi @t0, 0xBFE6A09E667F3BCD        // -sqrt(0.5)
				mem64[a0 + bvh.PtRay.dz] = t0

				a0 = sc
				addr_stack @a1, frame.cfg
				addr_stack @a2, frame.ray
				addr_stack @a3, frame.rng
				addr_stack @a4, frame.rad
				a5 = 0
				invoke pt._pt_trace_sample
				addr_stack @t0, frame.rad
				t1 = mem64[t0 + 0]
				mem64[stack + frame.acc_g] = t1     // metal radiance

				// Switch to Mat 1 (Matte Rough)
				a0 = sc
				a1 = 0
				invoke bvh.inst_ptr
				t0 = 1
				mem32[r0 + bvh.RayInstance.mat_id] = t0:32
				a0 = sc
				addr_stack @a1, frame.cfg
				addr_stack @a2, frame.ray
				addr_stack @a3, frame.rng
				addr_stack @a4, frame.rad
				a5 = 0
				invoke pt._pt_trace_sample
				addr_stack @t0, frame.rad
				a0 = mem64[t0 + 0]
				movi @a1, 0x4008000000000000        // 3.0x
				invoke fm.mul
				a1 = r0
				a0 = mem64[stack + frame.acc_g]
				invoke fm.cmp_gt
				if r0 == 0 then
					t0 = 42
					mem64[stack + frame.res] = t0
				end

				a0 = sc
				invoke bvh.destroy
				addr @a0, g_floor
				invoke em.free
			end

			// ---- Test 3: Textured Mesh UV Sampling (MESH_FLAG_CORNER_UV: left=RED, right=BLUE) ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = sc
				invoke bvh.init
				a0 = mats
				a1 = 64
				invoke mem.zero
				movi @t0, rc.F64_ONE                // white base albedo (1, 1, 1) modulated by texture!
				mem64[mats + rc.Material.albedo_r] = t0
				mem64[mats + rc.Material.albedo_g] = t0
				mem64[mats + rc.Material.albedo_b] = t0
				movi @t0, rc.F64_HALF
				mem64[mats + rc.Material.roughness] = t0

				addr @msh, g_floor
				a0 = msh
				movi @a1, 0x4000000000000000        // 2x2x2 box (x in [-1..1])
				movi @a2, 0x4000000000000000
				movi @a3, 0x4000000000000000
				invoke em.make_box

				// Populate g_extra with MESH_FLAG_HAS_EXTRA | MESH_FLAG_CORNER_UV + 2x2 RED|BLUE texture!
				addr @ex, g_extra
				a0 = ex
				a1 = abi0.MeshExtra.SIZE
				invoke mem.zero
				addr @t0, g_uv_u
				mem64[ex + abi0.MeshExtra.uv_u] = t0
				addr @t0, g_uv_v
				mem64[ex + abi0.MeshExtra.uv_v] = t0
				addr @t0, g_tex
				mem64[ex + abi0.MeshExtra.tex_rgba] = t0
				t1 = 2
				mem32[ex + abi0.MeshExtra.tex_w] = t1:32
				mem32[ex + abi0.MeshExtra.tex_h] = t1:32
				// Texels: (0,0)=RED 0xFF0000FF, (1,0)=BLUE 0xFFFF0000, (0,1)=RED, (1,1)=BLUE
				movi @t1, 0xFF0000FF
				mem32[t0 + 0] = t1:32
				mem32[t0 + 8] = t1:32
				movi @t1, 0xFFFF0000
				mem32[t0 + 4] = t1:32
				mem32[t0 + 12] = t1:32

				// Fill 3*12 = 36 per-corner UVs: u = (v.x + 1.0) * 0.5, v = 0.25!
				t0 = 0
				mem64[stack + frame.si] = t0
				while t0 <u 12 do
					// Corner 3*t0 + 0 (tris_i0)
					t1 = t0
					t1 <<= 2
					a0 = mem64[msh + abi0.EditMesh.tris_i0]
					a0 = mem32[a0 + t1]
					a0 <<= 3
					a1 = mem64[msh + abi0.EditMesh.verts_x]
					a0 = mem64[a1 + a0]
					movi @a1, rc.F64_ONE
					invoke fm.add
					a0 := r0
					movi @a1, rc.F64_HALF
					invoke fm.mul
					a0 := r0
					invoke fm.to_f32
					t0 = mem64[stack + frame.si]
					a1 = t0
					a2 = 3
					a1 *= a2
					a1 <<= 2
					addr @a2, g_uv_u
					mem32[a2 + a1] = r0:32
					addr @a2, g_uv_v
					movi @a3, 0x3E800000            // 0.25f
					mem32[a2 + a1] = a3:32

					// Corner 3*t0 + 1 (tris_i1)
					t1 = t0
					t1 <<= 2
					a0 = mem64[msh + abi0.EditMesh.tris_i1]
					a0 = mem32[a0 + t1]
					a0 <<= 3
					a1 = mem64[msh + abi0.EditMesh.verts_x]
					a0 = mem64[a1 + a0]
					movi @a1, rc.F64_ONE
					invoke fm.add
					a0 := r0
					movi @a1, rc.F64_HALF
					invoke fm.mul
					a0 := r0
					invoke fm.to_f32
					t0 = mem64[stack + frame.si]
					a1 = t0
					a2 = 3
					a1 *= a2
					a1 += 1
					a1 <<= 2
					addr @a2, g_uv_u
					mem32[a2 + a1] = r0:32
					addr @a2, g_uv_v
					movi @a3, 0x3E800000
					mem32[a2 + a1] = a3:32

					// Corner 3*t0 + 2 (tris_i2)
					t1 = t0
					t1 <<= 2
					a0 = mem64[msh + abi0.EditMesh.tris_i2]
					a0 = mem32[a0 + t1]
					a0 <<= 3
					a1 = mem64[msh + abi0.EditMesh.verts_x]
					a0 = mem64[a1 + a0]
					movi @a1, rc.F64_ONE
					invoke fm.add
					a0 := r0
					movi @a1, rc.F64_HALF
					invoke fm.mul
					a0 := r0
					invoke fm.to_f32
					t0 = mem64[stack + frame.si]
					a1 = t0
					a2 = 3
					a1 *= a2
					a1 += 2
					a1 <<= 2
					addr @a2, g_uv_u
					mem32[a2 + a1] = r0:32
					addr @a2, g_uv_v
					movi @a3, 0x3E800000
					mem32[a2 + a1] = a3:32

					t0 = mem64[stack + frame.si]
					t0 += 1
					mem64[stack + frame.si] = t0
				end

				mem64[msh + abi0.EditMesh.name_off] = ex
				t0 = abi0.MESH_FLAG_HAS_EXTRA | abi0.MESH_FLAG_CORNER_UV
				mem32[msh + abi0.EditMesh.flags] = t0:32

				a0 = sc
				a1 = msh
				a2 = 0
				invoke bvh.add_mesh
				a0 = sc
				invoke bvh.build_bvh

				addr_stack @a0, frame.cfg
				a1 = pt.PtConfig.SIZE
				invoke mem.zero
				addr_stack @a0, frame.cfg
				t0 = 1
				mem32[a0 + pt.PtConfig.max_bounces] = t0:32
				mem32[a0 + pt.PtConfig.mat_count] = t0:32
				mem64[a0 + pt.PtConfig.mats_ptr] = mats

				// Left ray x=-0.6 -> hits RED (albedo_r > 0.8, albedo_b < 0.05)
				addr_stack @a0, frame.ray
				movi @t0, 0xBFE3333333333333        // -0.6
				mem64[a0 + bvh.PtRay.ox] = t0
				movi @t0, 0xC008000000000000        // -3.0
				mem64[a0 + bvh.PtRay.oy] = t0
				t0 = 0
				mem64[a0 + bvh.PtRay.oz] = t0
				mem64[a0 + bvh.PtRay.dx] = t0
				movi @t0, rc.F64_ONE
				mem64[a0 + bvh.PtRay.dy] = t0
				t0 = 0
				mem64[a0 + bvh.PtRay.dz] = t0

				a0 = sc
				addr_stack @a1, frame.cfg
				addr_stack @a2, frame.ray
				addr_stack @a3, frame.rng
				addr_stack @a4, frame.rad
				addr_stack @a5, frame.aov
				invoke pt._pt_trace_sample
				addr_stack @t0, frame.aov
				a0 = mem64[t0 + 0]
				movi @a1, 0x3FE999999999999A        // 0.8
				invoke fm.cmp_gt
				if r0 == 0 then
					t0 = 43
					mem64[stack + frame.res] = t0
				end
				addr_stack @t0, frame.aov
				a0 = mem64[t0 + 16]
				movi @a1, 0x3FA999999999999A        // 0.05
				invoke fm.cmp_lt
				if r0 == 0 then
					t0 = 44
					mem64[stack + frame.res] = t0
				end

				// Right ray x=+0.6 -> hits BLUE (albedo_b > 0.8, albedo_r < 0.05)
				addr_stack @a0, frame.ray
				movi @t0, 0x3FE3333333333333        // +0.6
				mem64[a0 + bvh.PtRay.ox] = t0
				a0 = sc
				addr_stack @a1, frame.cfg
				addr_stack @a2, frame.ray
				addr_stack @a3, frame.rng
				addr_stack @a4, frame.rad
				addr_stack @a5, frame.aov
				invoke pt._pt_trace_sample
				addr_stack @t0, frame.aov
				a0 = mem64[t0 + 16]
				movi @a1, 0x3FE999999999999A        // 0.8
				invoke fm.cmp_gt
				if r0 == 0 then
					t0 = 45
					mem64[stack + frame.res] = t0
				end
				addr_stack @t0, frame.aov
				a0 = mem64[t0 + 0]
				movi @a1, 0x3FA999999999999A        // 0.05
				invoke fm.cmp_lt
				if r0 == 0 then
					t0 = 46
					mem64[stack + frame.res] = t0
				end

				a0 = sc
				invoke bvh.destroy
				addr @a0, g_floor
				invoke em.free
			end

			// ---- Test 4: Large-Scale 500m Ray Trace Without t_max=100 Clipping ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = sc
				invoke bvh.init
				a0 = mats
				a1 = 64
				invoke mem.zero
				movi @t0, 0x3FB999999999999A        // 0.1
				mem64[mats + rc.Material.albedo_r] = t0
				movi @t0, rc.F64_ONE
				mem64[mats + rc.Material.albedo_g] = t0
				movi @t0, 0x3FB999999999999A
				mem64[mats + rc.Material.albedo_b] = t0
				movi @t0, 0x4014000000000000        // emission = 5.0
				mem64[mats + rc.Material.emission] = t0

				addr @msh, g_floor
				a0 = msh
				movi @a1, 0x4034000000000000        // 20m cube
				movi @a2, 0x4034000000000000
				movi @a3, 0x4034000000000000
				invoke em.make_box
				a0 = msh
				a1 = 0
				movi @a2, 0x407F400000000000        // y = +500.0m!
				a3 = 0
				invoke em.move
				a0 = sc
				a1 = msh
				a2 = 0
				invoke bvh.add_mesh
				a0 = sc
				invoke bvh.build_bvh

				addr_stack @a0, frame.cfg
				a1 = pt.PtConfig.SIZE
				invoke mem.zero
				addr_stack @a0, frame.cfg
				t0 = 1
				mem32[a0 + pt.PtConfig.max_bounces] = t0:32
				mem32[a0 + pt.PtConfig.mat_count] = t0:32
				mem64[a0 + pt.PtConfig.mats_ptr] = mats

				addr_stack @a0, frame.ray
				t0 = 0
				mem64[a0 + bvh.PtRay.ox] = t0
				mem64[a0 + bvh.PtRay.oy] = t0
				mem64[a0 + bvh.PtRay.oz] = t0
				mem64[a0 + bvh.PtRay.dx] = t0
				movi @t0, rc.F64_ONE
				mem64[a0 + bvh.PtRay.dy] = t0
				t0 = 0
				mem64[a0 + bvh.PtRay.dz] = t0

				a0 = sc
				addr_stack @a1, frame.cfg
				addr_stack @a2, frame.ray
				addr_stack @a3, frame.rng
				addr_stack @a4, frame.rad
				addr_stack @a5, frame.aov
				invoke pt._pt_trace_sample

				// Must hit at depth ~490m (> 480m) with green radiance > 3.0!
				addr_stack @t0, frame.aov
				a0 = mem64[t0 + 48]                 // depth
				movi @a1, 0x407E000000000000        // 480.0
				invoke fm.cmp_gt
				if r0 == 0 then
					t0 = 47
					mem64[stack + frame.res] = t0
				end
				addr_stack @t0, frame.rad
				a0 = mem64[t0 + 8]                  // G
				movi @a1, 0x4008000000000000        // 3.0
				invoke fm.cmp_gt
				if r0 == 0 then
					t0 = 48
					mem64[stack + frame.res] = t0
				end

				// ---- Test 5: Khronos PBR Neutral render_png + render_meshes_png with EditMesh.mat_mr ----
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @a0, frame.cfg
					t0 = 16
					mem32[a0 + pt.PtConfig.width] = t0:32
					mem32[a0 + pt.PtConfig.height] = t0:32
					t0 = 2
					mem32[a0 + pt.PtConfig.spp] = t0:32
					t0 = 0
					mem32[a0 + pt.PtConfig.denoise_passes] = t0:32
					t0 = rc.ToneMode.KHRONOS_PBR_NEUTRAL << pt.PT_TONE_SHIFT
					mem64[a0 + pt.PtConfig.comp_flags] = t0
					movi @t0, 0x407F400000000000    // target y = 500.0
					mem64[a0 + pt.PtConfig.cam_target + 8] = t0
					movi @t0, 0x3FDC000000000000
					mem64[a0 + pt.PtConfig.cam_tan_half] = t0
					a0 = sc
					addr_stack @a1, frame.cfg
					addr @a2, g_png_out
					movi @a3, 524288
					invoke pt.render_png
					if r1 ~= abi0.REGI_OK then
						t0 = 49
						mem64[stack + frame.res] = t0
					end
				end

				a0 = sc
				invoke bvh.destroy
				addr @a0, g_floor
				invoke em.free
			end

			// ---- Test 6: Multi-Light NEE (emissive mesh illuminates diffuse wall at bounce 0 with key light = 0) + render_meshes_png mat_mr ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = sc
				invoke bvh.init
				a0 = mats
				a1 = 128
				invoke mem.zero
				// Mat 0: Diffuse white wall (albedo=(0.9, 0.9, 0.9), roughness=0.8)
				movi @t0, 0x3FECCCCCCCCCCCCD        // 0.9
				mem64[mats + rc.Material.albedo_r] = t0
				mem64[mats + rc.Material.albedo_g] = t0
				mem64[mats + rc.Material.albedo_b] = t0
				movi @t0, 0x3FE999999999999A        // 0.8
				mem64[mats + rc.Material.roughness] = t0
				// Mat 1: Emissive red panel (albedo=(1.0, 0.0, 0.0), emission=12.0)
				a0 = mats
				a0 += 64
				movi @t0, rc.F64_ONE
				mem64[a0 + rc.Material.albedo_r] = t0
				movi @t0, 0x4028000000000000        // 12.0
				mem64[a0 + rc.Material.emission] = t0

				// Wall at y = +2.0, Emissive panel at y = -1.0 (facing wall!)
				addr @msh, g_floor
				a0 = msh
				movi @a1, 0x4010000000000000
				movi @a2, rc.F64_HALF
				movi @a3, 0x4010000000000000
				invoke em.make_box
				a0 = msh
				a1 = 0
				movi @a2, 0x4000000000000000        // y = +2.0
				a3 = 0
				invoke em.move
				movi @t0, 0x4000E666                // metallic=0.9, roughness=0.25
				mem32[msh + abi0.EditMesh.mat_mr] = t0:32
				a0 = sc
				a1 = msh
				a2 = 0
				invoke bvh.add_mesh

				addr @msh, g_cube
				a0 = msh
				movi @a1, 0x4000000000000000
				movi @a2, rc.F64_HALF
				movi @a3, 0x4000000000000000
				invoke em.make_box
				a0 = msh
				a1 = 0
				movi @a2, 0xBFF0000000000000        // y = -1.0
				movi @a3, 0x4000000000000000        // z = +2.0 (above camera ray)
				invoke em.move
				a0 = sc
				a1 = msh
				a2 = 1
				invoke bvh.add_mesh
				a0 = sc
				invoke bvh.build_bvh

				addr_stack @a0, frame.cfg
				a1 = pt.PtConfig.SIZE
				invoke mem.zero
				addr_stack @a0, frame.cfg
				t0 = 1                              // 1 bounce ONLY -> direct NEE must illuminate wall!
				mem32[a0 + pt.PtConfig.max_bounces] = t0:32
				t0 = 2
				mem32[a0 + pt.PtConfig.mat_count] = t0:32
				mem64[a0 + pt.PtConfig.mats_ptr] = mats

				addr_stack @a0, frame.ray
				t0 = 0
				mem64[a0 + bvh.PtRay.ox] = t0
				mem64[a0 + bvh.PtRay.oy] = t0
				mem64[a0 + bvh.PtRay.oz] = t0
				mem64[a0 + bvh.PtRay.dx] = t0
				movi @t0, rc.F64_ONE
				mem64[a0 + bvh.PtRay.dy] = t0
				t0 = 0
				mem64[a0 + bvh.PtRay.dz] = t0

				a0 = sc
				addr_stack @a1, frame.cfg
				addr_stack @a2, frame.ray
				addr_stack @a3, frame.rng
				addr_stack @a4, frame.rad
				a5 = 0
				invoke pt._pt_trace_sample
				addr_stack @t0, frame.rad
				a0 = mem64[t0 + 0]                  // direct emissive NEE red > 0.2!
				movi @a1, 0x3FC999999999999A        // 0.2
				invoke fm.cmp_gt
				if r0 == 0 then
					t0 = 50
					mem64[stack + frame.res] = t0
				end

				// Also exercise render_meshes_png with EditMesh.mat_mr brushed steel!
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr @t0, g_floor
					mem64[stack + frame.mptrs + 0] = t0
					addr @t0, g_cube
					mem64[stack + frame.mptrs + 8] = t0
					addr_stack @a0, frame.mptrs
					a1 = 2
					a2 = 1                          // Fast GI (4 spp)
					addr @a3, g_png_out
					movi @a4, 524288
					invoke pt.render_meshes_png
					if r1 ~= abi0.REGI_OK then
						t0 = 51
						mem64[stack + frame.res] = t0
					else
						movi @t0, 2000
						if r0 <u t0 then
							t0 = 52
							mem64[stack + frame.res] = t0
						end
					end
				end

				a0 = sc
				invoke bvh.destroy
				addr @a0, g_floor
				invoke em.free
				addr @a0, g_cube
				invoke em.free
			end

			r0 = mem64[stack + frame.res]
		end
		ret
	end

// Track 9A verification: PtSceneOverrides + render_meshes_png_ex
//   60: baseline render_meshes_png valid PNG
//   61: render_meshes_png_ex(ov=0) bit-exact identical to render_meshes_png
//   62: has_cam=1 close-up (fov=30 deg) produces valid PNG distinct from baseline
//   63: has_cam=1 default FOV (fov=0 -> 45 deg) produces valid PNG distinct from 30 deg
//   64: has_light=1 bright red key light (12.0, 0.5, 0.5), radius=0 (default 0.35) shifts image vs baseline
//   65: comp_op=EXPOSURE (+150 = +1.5 EV) produces valid PNG distinct from baseline
//   66: comp_op=SATURATION (0 = grayscale) produces valid PNG distinct from baseline and EXPOSURE
//   67: tone_mode=ACES_2_0 produces valid PNG distinct from baseline, EXPOSURE, and SATURATION
//   68: comp_op=MIX_ADD (binary op with src_b=0) propagates REGI_ERR_INVAL with png_len=0
//   69: comp_op=EXPOSURE (-150 = -1.5 EV, negative i32 sign-extend) produces valid PNG distinct from baseline and +1.5 EV
//   70: top-down camera (0,0,5)->(0,0,0) avoids gimbal lock and renders non-flat PNG distinct from sky-only & baseline
//   71: degenerate camera override (1,1,1)->(1,1,1) is ignored defensively and still renders valid non-flat PNG
align 4
test_track9a_overrides:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, locals(ov: u8[144], mptrs: u64[2], base_len: u64, h_base: u64, h_cam: u64, h_exp: u64, h_sat: u64, h_aces: u64, h_sky: u64, res: u64), align 16
			let msh @ abi.s0, ovp @ abi.s1
			t0 = 0
			mem64[stack + frame.res] = t0

			// Build 2-mesh chromatic scene (vivid orange box + vivid cyan box)
			addr @msh, g_floor
			a0 = msh
			movi @a1, 0x4008000000000000            // 3.0
			movi @a2, 0x4008000000000000            // 3.0
			movi @a3, 0x3FD999999999999A            // 0.4
			invoke em.make_box
			a0 = msh
			a1 = 0
			a2 = 0
			movi @a3, 0xBFE0000000000000            // -0.5
			invoke em.move
			movi @t0, 0xFF2878E8                    // vivid warm orange (R=232, G=120, B=40, A=255)
			mem32[msh + abi0.EditMesh.mat_rgba] = t0:32
			mem64[stack + frame.mptrs + 0] = msh

			addr @msh, g_cube
			a0 = msh
			movi @a1, 0x3FF3333333333333            // 1.2
			movi @a2, 0x3FF3333333333333
			movi @a3, 0x3FF3333333333333
			invoke em.make_box
			a0 = msh
			movi @a1, 0x3FD3333333333333            // +0.3
			movi @a2, 0x3FC999999999999A            // +0.2
			movi @a3, 0x3FD999999999999A            // +0.4
			invoke em.move
			movi @t0, 0xFFE89020                    // vivid cyan-blue (R=32, G=144, B=232, A=255)
			mem32[msh + abi0.EditMesh.mat_rgba] = t0:32
			mem64[stack + frame.mptrs + 8] = msh

			// ---- 1. Baseline via render_meshes_png (Fast GI preset=1) ----
			addr_stack @a0, frame.mptrs
			a1 = 2
			a2 = 1
			addr @a3, g_png_out
			movi @a4, 524288
			invoke pt.render_meshes_png
			if r1 ~= abi0.REGI_OK then
				t0 = 60
				mem64[stack + frame.res] = t0
			else
				movi @t0, 2000
				if r0 <u t0 then
					t0 = 60
					mem64[stack + frame.res] = t0
				else
					mem64[stack + frame.base_len] = r0
					a1 = r0
					addr @a0, g_png_out
					t0 = mem64[a0 + 0]
					movi @t1, 0x0A1A0A0D474E5089    // PNG magic signature
					if t0 ~= t1 then
						t0 = 60
						mem64[stack + frame.res] = t0
					else
						invoke algo.fnv1a_64
						mem64[stack + frame.h_base] = r0
					end
				end
			end

			// ---- 2. render_meshes_png_ex(overrides = 0) MUST be bit-exact identical! ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = 0
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 61
					mem64[stack + frame.res] = t0
				else
					t1 = mem64[stack + frame.base_len]
					if r0 ~= t1 then
						t0 = 61
						mem64[stack + frame.res] = t0
					else
						addr @a0, g_png_out
						addr @a1, g_png_out2
						a2 = t1
						invoke mem.eq
						if r0 == 0 then
							t0 = 61
							mem64[stack + frame.res] = t0
						end
					end
				end
			end

			addr_stack @ovp, frame.ov

			// ---- 3. Custom has_cam=1 close-up (cam_fov_deg = 30.0) ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = ovp
				a1 = pt.PtSceneOverrides.SIZE
				invoke mem.zero
				t0 = 1
				mem32[ovp + pt.PtSceneOverrides.has_cam] = t0:32
				t0 = 0
				mem64[ovp + pt.PtSceneOverrides.cam_pos + 0] = t0
				movi @t0, 0xC004000000000000        // -2.5
				mem64[ovp + pt.PtSceneOverrides.cam_pos + 8] = t0
				movi @t0, 0x3FE999999999999A        // +0.8
				mem64[ovp + pt.PtSceneOverrides.cam_pos + 16] = t0
				t0 = 0
				mem64[ovp + pt.PtSceneOverrides.cam_target + 0] = t0
				mem64[ovp + pt.PtSceneOverrides.cam_target + 8] = t0
				mem64[ovp + pt.PtSceneOverrides.cam_target + 16] = t0
				movi @t0, 0x403E000000000000        // 30.0 deg
				mem64[ovp + pt.PtSceneOverrides.cam_fov_deg] = t0

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 62
					mem64[stack + frame.res] = t0
				else
					movi @t0, 2000
					if r0 <u t0 then
						t0 = 62
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						t0 = mem64[a0 + 0]
						movi @t1, 0x0A1A0A0D474E5089
						if t0 ~= t1 then
							t0 = 62
							mem64[stack + frame.res] = t0
						else
							invoke algo.fnv1a_64
							mem64[stack + frame.h_cam] = r0
							t1 = mem64[stack + frame.h_base]
							if r0 == t1 then
								t0 = 62
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			// ---- 4. Custom has_cam=1 with cam_fov_deg=0 (<=0 -> default 45 deg) ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				t0 = 0
				mem64[ovp + pt.PtSceneOverrides.cam_fov_deg] = t0
				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 63
					mem64[stack + frame.res] = t0
				else
					movi @t0, 2000
					if r0 <u t0 then
						t0 = 63
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						invoke algo.fnv1a_64
						t1 = mem64[stack + frame.h_cam]
						if r0 == t1 then
							t0 = 63
							mem64[stack + frame.res] = t0
						end
					end
				end
			end

			// ---- 5. Custom has_light=1 bright red key light rgb=(12.0, 0.5, 0.5), radius=0 (default 0.35) ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = ovp
				a1 = pt.PtSceneOverrides.SIZE
				invoke mem.zero
				t0 = 1
				mem32[ovp + pt.PtSceneOverrides.has_light] = t0:32
				movi @t0, 0x4000000000000000        // +2.0
				mem64[ovp + pt.PtSceneOverrides.light_pos + 0] = t0
				movi @t0, 0xC008000000000000        // -3.0
				mem64[ovp + pt.PtSceneOverrides.light_pos + 8] = t0
				movi @t0, 0x4010000000000000        // +4.0
				mem64[ovp + pt.PtSceneOverrides.light_pos + 16] = t0
				movi @t0, 0x4028000000000000        // 12.0
				mem64[ovp + pt.PtSceneOverrides.light_rgb + 0] = t0
				movi @t0, 0x3FE0000000000000        // 0.5
				mem64[ovp + pt.PtSceneOverrides.light_rgb + 8] = t0
				mem64[ovp + pt.PtSceneOverrides.light_rgb + 16] = t0

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 64
					mem64[stack + frame.res] = t0
				else
					movi @t0, 2000
					if r0 <u t0 then
						t0 = 64
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						t0 = mem64[a0 + 0]
						movi @t1, 0x0A1A0A0D474E5089
						if t0 ~= t1 then
							t0 = 64
							mem64[stack + frame.res] = t0
						else
							invoke algo.fnv1a_64
							t1 = mem64[stack + frame.h_base]
							if r0 == t1 then
								t0 = 64
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			// ---- 6. Custom comp_op=EXPOSURE (comp_p0 = +150 = +1.5 EV) ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = ovp
				a1 = pt.PtSceneOverrides.SIZE
				invoke mem.zero
				t0 = comp.CompOp.EXPOSURE
				mem32[ovp + pt.PtSceneOverrides.comp_op] = t0:32
				t0 = 150
				mem32[ovp + pt.PtSceneOverrides.comp_p0] = t0:32

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 65
					mem64[stack + frame.res] = t0
				else
					movi @t0, 2000
					if r0 <u t0 then
						t0 = 65
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						t0 = mem64[a0 + 0]
						movi @t1, 0x0A1A0A0D474E5089
						if t0 ~= t1 then
							t0 = 65
							mem64[stack + frame.res] = t0
						else
							invoke algo.fnv1a_64
							mem64[stack + frame.h_exp] = r0
							t1 = mem64[stack + frame.h_base]
							if r0 == t1 then
								t0 = 65
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			// ---- 7. Custom comp_op=SATURATION (comp_p0 = 0 = grayscale) ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = ovp
				a1 = pt.PtSceneOverrides.SIZE
				invoke mem.zero
				t0 = comp.CompOp.SATURATION
				mem32[ovp + pt.PtSceneOverrides.comp_op] = t0:32

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 66
					mem64[stack + frame.res] = t0
				else
					movi @t0, 2000
					if r0 <u t0 then
						t0 = 66
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						t0 = mem64[a0 + 0]
						movi @t1, 0x0A1A0A0D474E5089
						if t0 ~= t1 then
							t0 = 66
							mem64[stack + frame.res] = t0
						else
							invoke algo.fnv1a_64
							mem64[stack + frame.h_sat] = r0
							t1 = mem64[stack + frame.h_base]
							if r0 == t1 then
								t0 = 66
								mem64[stack + frame.res] = t0
							end
							t1 = mem64[stack + frame.h_exp]
							if r0 == t1 then
								t0 = 66
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			// ---- 8. Custom tone_mode=rc.ToneMode.ACES_2_0 ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = ovp
				a1 = pt.PtSceneOverrides.SIZE
				invoke mem.zero
				t0 = rc.ToneMode.ACES_2_0
				mem32[ovp + pt.PtSceneOverrides.tone_mode] = t0:32

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 67
					mem64[stack + frame.res] = t0
				else
					movi @t0, 2000
					if r0 <u t0 then
						t0 = 67
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						t0 = mem64[a0 + 0]
						movi @t1, 0x0A1A0A0D474E5089
						if t0 ~= t1 then
							t0 = 67
							mem64[stack + frame.res] = t0
						else
							invoke algo.fnv1a_64
							mem64[stack + frame.h_aces] = r0
							t1 = mem64[stack + frame.h_base]
							if r0 == t1 then
								t0 = 67
								mem64[stack + frame.res] = t0
							end
							t1 = mem64[stack + frame.h_exp]
							if r0 == t1 then
								t0 = 67
								mem64[stack + frame.res] = t0
							end
							t1 = mem64[stack + frame.h_sat]
							if r0 == t1 then
								t0 = 67
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			// ---- 9. Binary comp_op=MIX_ADD (src_b=0) MUST propagate REGI_ERR_INVAL cleanly! ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = ovp
				a1 = pt.PtSceneOverrides.SIZE
				invoke mem.zero
				t0 = comp.CompOp.MIX_ADD
				mem32[ovp + pt.PtSceneOverrides.comp_op] = t0:32

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				movi @t0, abi0.REGI_ERR_INVAL
				if r1 ~= t0 then
					t0 = 68
					mem64[stack + frame.res] = t0
				elseif r0 ~= 0 then
					t0 = 68
					mem64[stack + frame.res] = t0
				end
			end

			// ---- 10. Negative i32 comp_p0 sign-extension: EXPOSURE (-150 = -1.5 EV) ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = ovp
				a1 = pt.PtSceneOverrides.SIZE
				invoke mem.zero
				t0 = comp.CompOp.EXPOSURE
				mem32[ovp + pt.PtSceneOverrides.comp_op] = t0:32
				movi @t0, -150
				mem32[ovp + pt.PtSceneOverrides.comp_p0] = t0:32

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 69
					mem64[stack + frame.res] = t0
				else
					movi @t0, 2000
					if r0 <u t0 then
						t0 = 69
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						invoke algo.fnv1a_64
						t1 = mem64[stack + frame.h_base]
						if r0 == t1 then
							t0 = 69
							mem64[stack + frame.res] = t0
						end
						t1 = mem64[stack + frame.h_exp]
						if r0 == t1 then
							t0 = 69
							mem64[stack + frame.res] = t0
						end
						t1 = mem64[stack + frame.h_aces]
						if r0 == t1 then
							t0 = 69
							mem64[stack + frame.res] = t0
						end
					end
				end
			end

			// ---- 11. Top-down camera (0,0,5)->(0,0,0) avoids gimbal lock & renders non-flat view distinct from sky-only ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				// First render upward sky-only view (0,0,5)->(0,0,10) for comparison
				a0 = ovp
				a1 = pt.PtSceneOverrides.SIZE
				invoke mem.zero
				t0 = 1
				mem32[ovp + pt.PtSceneOverrides.has_cam] = t0:32
				t0 = 0
				mem64[ovp + pt.PtSceneOverrides.cam_pos + 0] = t0
				mem64[ovp + pt.PtSceneOverrides.cam_pos + 8] = t0
				movi @t0, 0x4014000000000000        // +5.0
				mem64[ovp + pt.PtSceneOverrides.cam_pos + 16] = t0
				t0 = 0
				mem64[ovp + pt.PtSceneOverrides.cam_target + 0] = t0
				mem64[ovp + pt.PtSceneOverrides.cam_target + 8] = t0
				movi @t0, 0x4024000000000000        // +10.0 (looking straight up at sky)
				mem64[ovp + pt.PtSceneOverrides.cam_target + 16] = t0
				movi @t0, 0x4046800000000000        // 45.0 deg
				mem64[ovp + pt.PtSceneOverrides.cam_fov_deg] = t0

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 70
					mem64[stack + frame.res] = t0
				else
					a1 = r0
					addr @a0, g_png_out2
					invoke algo.fnv1a_64
					mem64[stack + frame.h_sky] = r0
				end
			end

			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				// Top-down camera (0,0,5)->(0,0,0) looking straight down at the 2-box scene
				t0 = 0
				mem64[ovp + pt.PtSceneOverrides.cam_target + 16] = t0
				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 70
					mem64[stack + frame.res] = t0
				else
					movi @t0, 2000
					if r0 <u t0 then
						t0 = 70
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						t0 = mem64[a0 + 0]
						movi @t1, 0x0A1A0A0D474E5089
						if t0 ~= t1 then
							t0 = 70
							mem64[stack + frame.res] = t0
						else
							invoke algo.fnv1a_64
							t1 = mem64[stack + frame.h_sky]
							if r0 == t1 then
								t0 = 70
								mem64[stack + frame.res] = t0
							end
							t1 = mem64[stack + frame.h_base]
							if r0 == t1 then
								t0 = 70
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			// ---- 12. Degenerate camera override (1,1,1)->(1,1,1) guarded defensively in _pt_apply_overrides ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = ovp
				a1 = pt.PtSceneOverrides.SIZE
				invoke mem.zero
				t0 = 1
				mem32[ovp + pt.PtSceneOverrides.has_cam] = t0:32
				movi @t0, rc.F64_ONE
				mem64[ovp + pt.PtSceneOverrides.cam_pos + 0] = t0
				mem64[ovp + pt.PtSceneOverrides.cam_pos + 8] = t0
				mem64[ovp + pt.PtSceneOverrides.cam_pos + 16] = t0
				mem64[ovp + pt.PtSceneOverrides.cam_target + 0] = t0
				mem64[ovp + pt.PtSceneOverrides.cam_target + 8] = t0
				mem64[ovp + pt.PtSceneOverrides.cam_target + 16] = t0
				movi @t0, 0x4046800000000000        // 45.0 deg
				mem64[ovp + pt.PtSceneOverrides.cam_fov_deg] = t0

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = ovp
				addr @a4, g_png_out2
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 71
					mem64[stack + frame.res] = t0
				else
					movi @t0, 2000
					if r0 <u t0 then
						t0 = 71
						mem64[stack + frame.res] = t0
					else
						addr @a0, g_png_out2
						t0 = mem64[a0 + 0]
						movi @t1, 0x0A1A0A0D474E5089
						if t0 ~= t1 then
							t0 = 71
							mem64[stack + frame.res] = t0
						end
					end
				end
			end

			addr @a0, g_floor
			invoke em.free
			addr @a0, g_cube
			invoke em.free

			r0 = mem64[stack + frame.res]
		end
		ret
	end

// Physical Sky (PT_FLAG_SKY: Rayleigh/Mie + Filter Glossy + MIS NEE) & HDR Optical Post
// (PT_FLAG_FIREFLY | PT_FLAG_BLOOM | PT_FLAG_LENS) End-to-End Verification:
//   80: baseline flat-gradient render_png valid PNG
//   81: PT_FLAG_SKY | PT_FLAG_FIREFLY | PT_FLAG_BLOOM | PT_FLAG_LENS valid PNG distinct from flat gradient
//   82: deterministic bit-exact MT output across two consecutive runs
//   83: denoise_passes=0 with PT_FLAG_BLOOM | PT_FLAG_LENS re-tonemaps cleanly and differs from unflagged
//   84: PT_FLAG_SKY + PT_FLAG_BLOOM produces finite, non-black HDR energy > flat gradient
//   85: PtSceneOverrides.post_flags via render_meshes_png_ex produces valid PNG distinct from ov=0
align 4
test_sky_and_hdr_post:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cfg: u8[160], acc: u8[80], ov: u8[144], mptrs: u64[2], h_flat: u64, h_full: u64, len_full: u64, h_noden: u64, sum_flat: u64, sum_sky: u64, pi: u64, res: u64), align 16
			let sc @ abi.s0, mats @ abi.s1, msh @ abi.s2, cfgp @ abi.s3
			addr @sc, g_scene
			addr @mats, g_mats
			t0 = 0
			mem64[stack + frame.res] = t0

			a0 = sc
			invoke bvh.init

			// Mat 0: Matte warm floor (0.65, 0.63, 0.60, rough=0.8)
			a0 = mats
			a1 = 128
			invoke mem.zero
			movi @t0, 0x3FE4CCCCCCCCCCCD            // 0.65
			mem64[mats + rc.Material.albedo_r] = t0
			movi @t0, 0x3FE428F5C28F5C29            // 0.63
			mem64[mats + rc.Material.albedo_g] = t0
			movi @t0, 0x3FE3333333333333            // 0.60
			mem64[mats + rc.Material.albedo_b] = t0
			movi @t0, 0x3FE999999999999A            // 0.8
			mem64[mats + rc.Material.roughness] = t0

			// Mat 1: Glossy Gold Cube (0.95, 0.76, 0.35, met=0.85, rough=0.15)
			a0 = mats
			a0 += 64
			movi @t0, 0x3FEE666666666666            // 0.95
			mem64[a0 + rc.Material.albedo_r] = t0
			movi @t0, 0x3FE851EB851EB852            // 0.76
			mem64[a0 + rc.Material.albedo_g] = t0
			movi @t0, 0x3FD6666666666666            // 0.35
			mem64[a0 + rc.Material.albedo_b] = t0
			movi @t0, 0x3FEB333333333333            // 0.85
			mem64[a0 + rc.Material.metallic] = t0
			movi @t0, 0x3FC3333333333333            // 0.15
			mem64[a0 + rc.Material.roughness] = t0

			// Floor box (12 x 12 x 0.4) at z = -1.0
			addr @msh, g_floor
			a0 = msh
			movi @a1, 0x4028000000000000            // 12.0
			movi @a2, 0x4028000000000000
			movi @a3, 0x3FD999999999999A            // 0.4
			invoke em.make_box
			a0 = msh
			a1 = 0
			a2 = 0
			movi @a3, 0xBFF0000000000000            // -1.0
			invoke em.move
			a0 = sc
			a1 = msh
			a2 = 0
			invoke bvh.add_mesh

			// Glossy Gold Cube (1.4^3) at (0, 0, -0.1)
			addr @msh, g_cube
			a0 = msh
			movi @a1, 0x3FF6666666666666            // 1.4
			movi @a2, 0x3FF6666666666666
			movi @a3, 0x3FF6666666666666
			invoke em.make_box
			a0 = msh
			a1 = 0
			a2 = 0
			movi @a3, 0xBFB999999999999A            // -0.1
			invoke em.move
			a0 = sc
			a1 = msh
			a2 = 1
			invoke bvh.add_mesh

			a0 = sc
			invoke bvh.build_bvh

			// Base 64x64 @ 4spp, 3 bounces, 2-pass A-Trous config looking across cube + open sky
			addr_stack @cfgp, frame.cfg
			a0 = cfgp
			a1 = pt.PtConfig.SIZE
			invoke mem.zero
			t0 = 64
			mem32[cfgp + pt.PtConfig.width] = t0:32
			mem32[cfgp + pt.PtConfig.height] = t0:32
			t0 = 4
			mem32[cfgp + pt.PtConfig.spp] = t0:32
			t0 = 3
			mem32[cfgp + pt.PtConfig.max_bounces] = t0:32
			t0 = 2
			mem32[cfgp + pt.PtConfig.denoise_passes] = t0:32
			mem32[cfgp + pt.PtConfig.mat_count] = t0:32
			mem64[cfgp + pt.PtConfig.mats_ptr] = mats
			t0 = 4242
			mem64[cfgp + pt.PtConfig.seed] = t0
			// Camera at (0.0, -5.0, 1.2) looking at (0.0, 0.0, 0.6) -> shows both floor/cube and bright daytime sky!
			movi @t0, 0xC014000000000000            // -5.0
			mem64[cfgp + pt.PtConfig.cam_pos + 8] = t0
			movi @t0, 0x3FF3333333333333            // +1.2
			mem64[cfgp + pt.PtConfig.cam_pos + 16] = t0
			movi @t0, 0x3FE3333333333333            // +0.6
			mem64[cfgp + pt.PtConfig.cam_target + 16] = t0
			movi @t0, 0x3FDC000000000000            // tan_half = 0.4375
			mem64[cfgp + pt.PtConfig.cam_tan_half] = t0
			// Key light / sun direction (3.5, -4.0, 6.0)
			movi @t0, 0x400C000000000000            // 3.5
			mem64[cfgp + pt.PtConfig.light_pos + 0] = t0
			movi @t0, 0xC010000000000000            // -4.0
			mem64[cfgp + pt.PtConfig.light_pos + 8] = t0
			movi @t0, 0x4018000000000000            // 6.0
			mem64[cfgp + pt.PtConfig.light_pos + 16] = t0
			movi @t0, 0x4020000000000000            // 8.0
			mem64[cfgp + pt.PtConfig.light_rgb + 0] = t0
			movi @t0, 0x401E000000000000            // 7.5
			mem64[cfgp + pt.PtConfig.light_rgb + 8] = t0
			movi @t0, 0x401B333333333333            // 6.8
			mem64[cfgp + pt.PtConfig.light_rgb + 16] = t0
			movi @t0, 0x3FF8000000000000            // 1.5
			mem64[cfgp + pt.PtConfig.light_radius] = t0

			// ---- 80: Flat-gradient baseline (comp_flags = 0) ----
			a0 = sc
			a1 = cfgp
			addr @a2, g_png_out
			movi @a3, 524288
			invoke pt.render_png
			if r1 ~= abi0.REGI_OK then
				t0 = 80
				mem64[stack + frame.res] = t0
			else
				movi @t0, 500
				if r0 <u t0 then
					t0 = 80
					mem64[stack + frame.res] = t0
				else
					a1 = r0
					addr @a0, g_png_out
					t0 = mem64[a0 + 0]
					movi @t1, 0x0A1A0A0D474E5089
					if t0 ~= t1 then
						t0 = 80
						mem64[stack + frame.res] = t0
					else
						invoke algo.fnv1a_64
						mem64[stack + frame.h_flat] = r0
					end
				end
			end

			// ---- 81: Full PT_FLAG_SKY | PT_FLAG_FIREFLY | PT_FLAG_BLOOM | PT_FLAG_LENS ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				t0 = pt.PT_FLAG_SKY | pt.PT_FLAG_FIREFLY | pt.PT_FLAG_BLOOM | pt.PT_FLAG_LENS
				mem64[cfgp + pt.PtConfig.comp_flags] = t0
				a0 = sc
				a1 = cfgp
				addr @a2, g_png_out
				movi @a3, 524288
				invoke pt.render_png
				if r1 ~= abi0.REGI_OK then
					t0 = 81
					mem64[stack + frame.res] = t0
				else
					movi @t0, 500
					if r0 <u t0 then
						t0 = 81
						mem64[stack + frame.res] = t0
					else
						mem64[stack + frame.len_full] = r0
						a1 = r0
						addr @a0, g_png_out
						t0 = mem64[a0 + 0]
						movi @t1, 0x0A1A0A0D474E5089
						if t0 ~= t1 then
							t0 = 81
							mem64[stack + frame.res] = t0
						else
							invoke algo.fnv1a_64
							mem64[stack + frame.h_full] = r0
							t1 = mem64[stack + frame.h_flat]
							if r0 == t1 then
								t0 = 81
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			// ---- 82: Deterministic bit-exact MT output across two consecutive runs ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = sc
				a1 = cfgp
				addr @a2, g_png_out2
				movi @a3, 524288
				invoke pt.render_png
				if r1 ~= abi0.REGI_OK then
					t0 = 82
					mem64[stack + frame.res] = t0
				else
					t1 = mem64[stack + frame.len_full]
					if r0 ~= t1 then
						t0 = 82
						mem64[stack + frame.res] = t0
					else
						addr @a0, g_png_out
						addr @a1, g_png_out2
						a2 = t1
						invoke mem.eq
						if r0 == 0 then
							t0 = 82
							mem64[stack + frame.res] = t0
						end
					end
				end
			end

			// ---- 83: denoise_passes=0 with PT_FLAG_BLOOM | PT_FLAG_LENS still re-tonemaps cleanly ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				t0 = 0
				mem32[cfgp + pt.PtConfig.denoise_passes] = t0:32
				mem64[cfgp + pt.PtConfig.comp_flags] = t0
				a0 = sc
				a1 = cfgp
				addr @a2, g_png_out
				movi @a3, 524288
				invoke pt.render_png
				if r1 ~= abi0.REGI_OK then
					t0 = 83
					mem64[stack + frame.res] = t0
				else
					a1 = r0
					addr @a0, g_png_out
					invoke algo.fnv1a_64
					mem64[stack + frame.h_noden] = r0

					t0 = pt.PT_FLAG_BLOOM | pt.PT_FLAG_LENS
					mem64[cfgp + pt.PtConfig.comp_flags] = t0
					a0 = sc
					a1 = cfgp
					addr @a2, g_png_out2
					movi @a3, 524288
					invoke pt.render_png
					if r1 ~= abi0.REGI_OK then
						t0 = 83
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						invoke algo.fnv1a_64
						t1 = mem64[stack + frame.h_noden]
						if r0 == t1 then
							t0 = 83
							mem64[stack + frame.res] = t0
						end
					end
				end
			end

			// ---- 84: PT_FLAG_SKY + PT_FLAG_BLOOM produces finite, non-black HDR energy > flat gradient ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				t0 = 32
				mem32[cfgp + pt.PtConfig.width] = t0:32
				mem32[cfgp + pt.PtConfig.height] = t0:32
				t0 = 2
				mem32[cfgp + pt.PtConfig.spp] = t0:32
				addr_stack @a0, frame.acc
				a1 = 32
				a2 = 32
				invoke pt.accum_init
				if r0 ~= abi0.REGI_OK then
					t0 = 84
					mem64[stack + frame.res] = t0
				else
					// Trace flat gradient into acc and sum RGB energy
					t0 = 0
					mem64[cfgp + pt.PtConfig.comp_flags] = t0
					a0 = sc
					a1 = cfgp
					addr_stack @a2, frame.acc
					a3 = 2
					invoke pt._pt_mt_trace_all

					t0 = 0
					mem64[stack + frame.sum_flat] = t0
					mem64[stack + frame.pi] = t0
					while t0 <u 3072 do
						addr_stack @t1, frame.acc
						t1 = mem64[t1 + pt.PtAccum.beauty_ptr]
						a0 = t0
						a0 <<= 2
						a0 = mem32[t1 + a0]
						r0 = f32_to_f64(a0)
						a0 := r0
						a1 = mem64[stack + frame.sum_flat]
						invoke fm.add
						mem64[stack + frame.sum_flat] = r0
						t0 = mem64[stack + frame.pi]
						t0 += 1
						mem64[stack + frame.pi] = t0
					end

					// Trace PT_FLAG_SKY + apply hdr_bloom_apply and verify finite + higher energy!
					addr_stack @a0, frame.acc
					invoke pt.accum_reset
					t0 = pt.PT_FLAG_SKY | pt.PT_FLAG_BLOOM
					mem64[cfgp + pt.PtConfig.comp_flags] = t0
					a0 = sc
					a1 = cfgp
					addr_stack @a2, frame.acc
					a3 = 2
					invoke pt._pt_mt_trace_all

					addr_stack @t1, frame.acc
					a0 = mem64[t1 + pt.PtAccum.beauty_ptr]
					a1 = 32
					a2 = 32
					movi @a3, 0x3FC70A3D70A3D70A    // 0.18
					movi @a4, rc.F64_ONE            // 1.0
					invoke pt_sh.hdr_bloom_apply

					t0 = 0
					mem64[stack + frame.sum_sky] = t0
					mem64[stack + frame.pi] = t0
					while t0 <u 3072 do
						addr_stack @t1, frame.acc
						t1 = mem64[t1 + pt.PtAccum.beauty_ptr]
						a0 = t0
						a0 <<= 2
						a0 = mem32[t1 + a0]
						// Check IEEE f32 finite: (bits & 0x7F800000) ~= 0x7F800000
						a1 = a0
						movi @t1, 0x7F800000
						a1 &= t1
						if a1 == t1 then
							t0 = 84
							mem64[stack + frame.res] = t0
							break
						end
						r0 = f32_to_f64(a0)
						a0 := r0
						a1 = mem64[stack + frame.sum_sky]
						invoke fm.add
						mem64[stack + frame.sum_sky] = r0
						t0 = mem64[stack + frame.pi]
						t0 += 1
						mem64[stack + frame.pi] = t0
					end

					addr_stack @a0, frame.acc
					invoke pt.accum_destroy

					t0 = mem64[stack + frame.res]
					if t0 == 0 then
						// sum_sky > sum_flat AND sum_sky > 100.0 (non-black!)
						a0 = mem64[stack + frame.sum_sky]
						a1 = mem64[stack + frame.sum_flat]
						invoke fm.cmp_gt
						if r0 == 0 then
							t0 = 84
							mem64[stack + frame.res] = t0
						else
							a0 = mem64[stack + frame.sum_sky]
							movi @a1, 0x4059000000000000    // 100.0
							invoke fm.cmp_gt
							if r0 == 0 then
								t0 = 84
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			// ---- 85: PtSceneOverrides.post_flags via render_meshes_png_ex ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr @t0, g_floor
				mem64[stack + frame.mptrs + 0] = t0
				addr @t0, g_cube
				mem64[stack + frame.mptrs + 8] = t0

				addr_stack @a0, frame.mptrs
				a1 = 2
				a2 = 1
				a3 = 0
				addr @a4, g_png_out
				movi @a5, 524288
				invoke pt.render_meshes_png_ex
				if r1 ~= abi0.REGI_OK then
					t0 = 85
					mem64[stack + frame.res] = t0
				else
					a1 = r0
					addr @a0, g_png_out
					invoke algo.fnv1a_64
					mem64[stack + frame.h_flat] = r0

					addr_stack @a0, frame.ov
					a1 = pt.PtSceneOverrides.SIZE
					invoke mem.zero
					addr_stack @a0, frame.ov
					t0 = pt.PT_FLAG_SKY | pt.PT_FLAG_FIREFLY | pt.PT_FLAG_BLOOM | pt.PT_FLAG_LENS
					mem64[a0 + pt.PtSceneOverrides.post_flags] = t0

					addr_stack @a0, frame.mptrs
					a1 = 2
					a2 = 1
					addr_stack @a3, frame.ov
					addr @a4, g_png_out2
					movi @a5, 524288
					invoke pt.render_meshes_png_ex
					if r1 ~= abi0.REGI_OK then
						t0 = 85
						mem64[stack + frame.res] = t0
					else
						a1 = r0
						addr @a0, g_png_out2
						t0 = mem64[a0 + 0]
						movi @t1, 0x0A1A0A0D474E5089
						if t0 ~= t1 then
							t0 = 85
							mem64[stack + frame.res] = t0
						else
							invoke algo.fnv1a_64
							t1 = mem64[stack + frame.h_flat]
							if r0 == t1 then
								t0 = 85
								mem64[stack + frame.res] = t0
							end
						end
					end
				end
			end

			a0 = sc
			invoke bvh.destroy
			addr @a0, g_floor
			invoke em.free
			addr @a0, g_cube
			invoke em.free

			r0 = mem64[stack + frame.res]
		end
		ret
	end

emit mem.text
emit smem.text
emit spix.text
emit algo.text
emit atom.text
emit slab.text
emit slab.linux
emit f16.text
emit fb.text
emit noise.text
emit env_sky.text
emit m3d.text
emit fmt.text
emit bb.text
emit def.text
emit png.text
emit blake3.text
emit linux.text
emit vm.text
emit fm.text
emit em.text
emit bt.text
emit tv.text
emit sdf.text
emit rc.text
emit bvh.text
emit comp.text
emit seq.text
emit sync.text
emit thr.text
emit thr.ext_text
emit pt_sh.text
emit pt.text
emit pt_fast.text

align 0x1000
rx_end:

ro_start:
s_out_path: byte "/tmp/opencode/m4c_pathtrace.png", 0
s_pass:     byte "PASS: test_path_trace (256x256 8spp mixed Tri-Mesh + Analytic SDF + Exit-Bounded Woodcock Scattering + Sparse Voxel DDA -> 5-pass A-Trous -> OCIO AgX PNG)\n"
s_pass_end:

emit spix.rodata
emit def.rodata
emit seq.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_scene:   reserve bvh.PtScene, align=64
g_mats:    reserve u8[320], align=64
g_floor:   reserve abi0.EditMesh, align=64
g_cube:    reserve abi0.EditMesh, align=64
g_tree:    reserve bt.BrickTree, align=64
g_extra:   reserve abi0.MeshExtra, align=64
g_uv_u:    reserve u8[256], align=16
g_uv_v:    reserve u8[256], align=16
g_tex:     reserve u8[16], align=16
g_png_out:  reserve u8[524288], align=16
g_png_out2: reserve u8[524288], align=16
mem_end:
end
