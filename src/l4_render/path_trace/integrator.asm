// src/l4_render/path_trace/integrator.asm — Layer 4: Certified f64 Mixed-Scene CPU Path Tracer
//                                           (Tri + SDF + Voxel + NEE Soft Shadows + Exit-Bounded Woodcock Scattering +
//                                            AOVs + 5-Pass A-Trous Denoiser + OCIO AgX PNG)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l4_render/core/render_core.asm,
//               src/l4_render/path_trace/scene_bvh.asm, std/{simd/mem,os/vm,gfx/png}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l4_render/core/render_core.asm" as rc
import "l4_render/path_trace/scene_bvh.asm" as bvh
import "l4_render/compositor/compositor.asm" as comp
import "l3_domain/sequencer/sequencer.asm" as seq
import "std/mem_simd.asm" as smem
import "std/atomic.asm" as atom
import "std/os/vm.asm" as vm
import "std/os/thread_linux.asm" as thr
import "std/image/types.asm" as it
import "std/image/png.asm" as png
import "std/scene/env_sky.asm" as env_sky
import "l4_render/path_trace/pt_shading.asm" as pt_sh
import "l4_render/path_trace/pt_fast.asm" as pt_fast

// ---- PtConfig.comp_flags Bits ----
PT_FLAG_COMP        = 1                 // bit 0: M8 Compositor + Sequencer pipeline
PT_FLAG_STUDIO_FILL = 2                 // bit 1: secondary cool studio fill/rim light
PT_FLAG_FIREFLY     = 4                 // bit 2: HDR 3x3 firefly clamp before denoise/tonemap
PT_FLAG_BLOOM       = 8                 // bit 3: energy-conserving HDR bloom before tonemap
PT_FLAG_LENS        = 16                // bit 4: HDR optical lens (vignette + CA + grain) before tonemap
PT_FLAG_SKY         = 32                // bit 5: physical Rayleigh/Mie sky + Filter Glossy + MIS NEE
PT_TONE_SHIFT       = 8                 // bits [15:8]: rc.ToneMode (0 = default AGX)

// ---- Internal NEE Light Sample Descriptor (64 B, stack-local) ----
struct PtLightSample, layout=c
	pos:     u64[3]                     // +0..23  jittered world light point f64[3]
	rgb:     u64[3]                     // +24..47 light radiance f64[3]
	radius:  u64                        // +48     area radius f64
	inst_id: i64                        // +56     -1 = analytic light, >=0 = emissive scene instance
end
assert PtLightSample.SIZE == 64

// ---- Path Tracer Config (160 B, caller-owned) ----
struct PtConfig, layout=c
	width:          u32                 // +0
	height:         u32                 // +4
	spp:            u32                 // +8   samples per pixel (e.g. 4..32)
	max_bounces:    u32                 // +12  2 = Fast GI, 4+ = full Path Trace
	denoise_passes: u32                 // +16  0..5 (A-Trous passes)
	mat_count:      u32                 // +20
	mats_ptr:       u64                 // +24  *rc.RcMat[mat_count]
	seed:           u64                 // +32
	cam_pos:        u64[3]              // +40..63   f64[3]
	cam_target:     u64[3]              // +64..87   f64[3]
	cam_tan_half:   u64                 // +88       tan(fov/2) f64 (e.g. 0.45)
	light_pos:      u64[3]              // +96..119  f64[3] key area light center
	light_rgb:      u64[3]              // +120..143 f64[3] light radiance
	light_radius:   u64                 // +144      f64 soft shadow disk radius
	comp_flags:     u64                 // +152..159 bit0: M8 Compositor + Sequencer pipeline
end
assert PtConfig.SIZE == 160

// ---- Scriptable Scene Overrides (144 B, caller-owned) ----
struct PtSceneOverrides, layout=c
	has_cam:      u32                       // +0   1 if cam_pos/cam_target/cam_fov_deg override active
	has_light:    u32                       // +4   1 if light_pos/light_rgb/light_radius override active
	comp_op:      u32                       // +8   0 = none, else comp.CompOp.* (1..17)
	comp_p0:      i32                       // +12  first compositor param (e.g. EV centi-stops, gamma*100, sat%, radius)
	comp_p1:      i32                       // +16  second compositor param (e.g. contrast, amount)
	tone_mode:    u32                       // +20  0 = default AGX, else rc.ToneMode (SRGB=1, AGX=2, FILMIC=3, KHRONOS_PBR_NEUTRAL=4, ACES_2_0=5)
	cam_pos:      u64[3]                    // +24..47  f64[3] camera position (meters)
	cam_target:   u64[3]                    // +48..71  f64[3] look-at target (meters)
	cam_fov_deg:  u64                       // +72      f64 vertical FOV in degrees (<=0 -> default 45 deg)
	light_pos:    u64[3]                    // +80..103 f64[3] key area light position (meters)
	light_rgb:    u64[3]                    // +104..127 f64[3] linear key light radiance
	light_radius: u64                       // +128     f64 area light disk radius (meters)
	post_flags:   u64                       // +136..143 optional PT_FLAG_* bits OR'd into cfg.comp_flags
end
assert PtSceneOverrides.SIZE == 144
assert PtSceneOverrides.cam_pos == 24
assert PtSceneOverrides.light_pos == 80
assert PtSceneOverrides.light_radius == 128
assert PtSceneOverrides.post_flags == 136

// ---- Persistent Progressive Accumulation Buffer (80 B, caller-owned) ----
struct PtAccum, layout=c
	width:        u32                   // +0
	height:       u32                   // +4
	sample_count: u32                   // +8
	_pad0:        u32                   // +12
	beauty_ptr:   u64                   // +16  *f32[w*h*3] HDR running-average beauty
	albedo_ptr:   u64                   // +24  *f32[w*h*3]
	normal_ptr:   u64                   // +32  *f32[w*h*3]
	depth_ptr:    u64                   // +40  *f32[w*h]
	rgba_ptr:     u64                   // +48  *u8[w*h*4]  tonemapped RGBA8 preview
	tmp_ptr:      u64                   // +56  *f32[w*h*3] denoiser / scratch
	buf_base:     u64                   // +64  single mmap_anon base
	buf_sz:       u64                   // +72  mmap size
end
assert PtAccum.SIZE == 80

// ---- Multi-Threaded Row-Stealing Job Descriptor (64 B = 1 cache line) ----
PT_MT_STRIP_H   = 4
PT_MT_STACK_SZ  = 65536

struct PtMtJob, layout=c
	sc:         u64                     // +0   *bvh.PtScene (read-only)
	cfg:        u64                     // +8   *PtConfig (read-only)
	acc:        u64                     // +16  *PtAccum (disjoint rows per worker)
	w:          u32                     // +24
	h:          u32                     // +28
	spp:        u32                     // +32
	next_row:   u32                     // +36  atomic row cursor (fetch_add PT_MT_STRIP_H)
	strip_h:    u32                     // +40  rows per claimed strip
	_pad0:      u32                     // +44
	cancel_ptr: u64                     // +48  optional *u32 cancel flag (0 = none)
	_pad1:      u64                     // +56
end
assert PtMtJob.SIZE == 64

// ---- Multi-Threaded Row-Job Descriptor for Denoiser & Tonemapper (120 B) ----
PT_ROWS_STRIP_H   = 16
PT_DEN_MAX_PASSES = 5

struct PtRowsJob, layout=c
	kind:       u32                     // +0   0 = A-Trous denoise passes, 1 = tonemap rows
	passes:     u32                     // +4   denoise pass count (1..5)
	w:          u32                     // +8
	h:          u32                     // +12
	tone_mode:  u32                     // +16  rc.ToneMode for tonemap
	_pad0:      u32                     // +20
	aov:        u64                     // +24  *AovBuffer (denoise)
	src_a:      u64                     // +32  beauty (denoise) / beauty (tonemap)
	src_b:      u64                     // +40  tmp_rgb (denoise) / rgba8 (tonemap)
	go:         u32                     // +48  release gate after worker spawn
	_pad1:      u32                     // +52
	next_row:   u32[5]                  // +56..75 atomic 16-row strip cursors per pass
	_pad2:      u32                     // +76
	barrier:    u8[16]                  // +80..95 thr.Barrier (target/arrived/epoch/pad)
	slab_p:     u64                     // +96  worker stack/ctid slab
	slab_sz:    u64                     // +104
	spawned:    u64                     // +112
end
assert PtRowsJob.SIZE == 120
assert PtRowsJob.aov == 24
assert PtRowsJob.next_row == 56
assert PtRowsJob.barrier == 80
assert PtRowsJob.slab_p == 96
assert PtRowsJob.spawned == 112

// ---- Contracts ----

// _pt_mt_worker(arg0=*PtMtJob)
contract _pt_mt_worker
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

// _pt_mt_trace_all(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*PtAccum, arg3=spp)
contract _pt_mt_trace_all
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 8704
	stack_net 0
end

// _pt_rows_worker(arg0=*PtRowsJob)
contract _pt_rows_worker
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// _pt_rows_dispatch(arg0=*PtRowsJob)
contract _pt_rows_dispatch
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// _pt_mt_denoise(arg0=*AovBuffer, arg1=passes)
contract _pt_mt_denoise
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

// _pt_mt_tonemap(arg0=*f32 beauty, arg1=*u8 rgba, arg2=w, arg3=h, arg4=tone_mode)
contract _pt_mt_tonemap
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

// pt_accum_init(arg0=*PtAccum, arg1=width, arg2=height) -> ret0=REGI_OK|err
contract accum_init
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// pt_accum_reset(arg0=*PtAccum)
contract accum_reset
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

// pt_accum_destroy(arg0=*PtAccum)
contract accum_destroy
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// pt_trace_tile_pass(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*PtAccum, arg3=sample_idx, arg4=x0|(y0<<32), arg5=x1|(y1<<32))
contract trace_tile_pass
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 7680
	stack_net 0
end

// pt_render_png(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*u8 out_png, arg3=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
contract render_png
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 9824
	stack_net 0
end

// _pt_render_png_core(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*PtSceneOverrides|0, arg3=*u8 out_png, arg4=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
contract _pt_render_png_core
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 9728
	stack_net 0
end

// pt_render_meshes_png(arg0=**EditMesh meshes, arg1=mcnt, arg2=fast_gi, arg3=*u8 out_png, arg4=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
contract render_meshes_png
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 10752
	stack_net 0
end

// pt_render_meshes_png_ex(arg0=**EditMesh meshes, arg1=mcnt, arg2=preset_mode, arg3=*PtSceneOverrides|0, arg4=*u8 out_png, arg5=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
contract render_meshes_png_ex
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 10752
	stack_net 0
end

// _pt_apply_overrides(arg0=*PtConfig cfg, arg1=*PtSceneOverrides ov)
contract _pt_apply_overrides
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// _pt_trace_sample(arg0=*PtScene, arg1=*PtConfig, arg2=*PtRay, arg3=*RcRng, arg4=*Vec3 out_rgb, arg5=*u64 out_aov_pack)
contract _pt_trace_sample
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 7168
	stack_net 0
end

// _pt_compute_tmax(arg0=*PtScene, arg1=*Vec3 ray_origin) -> ret0=t_max_f64
contract _pt_compute_tmax
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// _pt_sample_hit_tex(arg0=*EditMesh mp, arg1=*bvh.PtHit hit, arg2=*rc.Material sh_mat)
contract _pt_sample_hit_tex
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// _pt_eval_nee_light(arg0=*PtScene, arg1=*rc.Material sh_mat, arg2=*bvh.PtHit hit, arg3=*Vec3 v_view, arg4=*PtLightSample ldesc, arg5=*Vec3 out_contrib)
contract _pt_eval_nee_light
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 6016
	stack_net 0
end

// _pt_sample_bounce(arg0=*rc.Material sh_mat, arg1=*bvh.PtHit hit, arg2=*bvh.PtRay ray, arg3=*rc.Rng rng, arg4=*Vec3 thru, arg5=front_face) -> ret0=1 continue / 0 absorb
contract _pt_sample_bounce
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1280
	stack_net 0
end

// _pt_tonemap_rgba8(arg0=*PtConfig cfg, arg1=*Vec3 lin_rgb, arg2=*u8 out_rgba4)
contract _pt_tonemap_rgba8
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 896
	stack_net 0
end

region text

// ---- 0. Wave 5B Helpers: Adaptive t_max, UV/Corner-UV Texture Sampler, Multi-Light NEE, GGX VNDF + Transmission Bounce, Tonemap ----

// _pt_compute_tmax(arg0=*PtScene, arg1=*Vec3 ray_origin) -> ret0=max(100.0, max(scene_diag, cam_dist + scene_diag) * 50.0)
align 4
_pt_compute_tmax:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, locals(bmin: u8[24], bmax: u8[24], diag: u64, acc: u64), align 16
			let sc @ abi.s0, orgp @ abi.s1
			sc = a0
			orgp = a1

			a0 = sc
			addr_stack @a1, frame.bmin
			addr_stack @a2, frame.bmax
			invoke bvh.scene_bounds
			mem64[stack + frame.diag] = r0

			// Compute distance from ray_origin to scene AABB center
			addr_stack @a0, frame.bmin
			a0 = mem64[a0 + 0]
			addr_stack @a1, frame.bmax
			a1 = mem64[a1 + 0]
			r0 = f64_add(a0, a1)
			a0 := r0
			movi @a1, rc.F64_HALF
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[orgp + 0]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = r0
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.acc] = r0

			addr_stack @a0, frame.bmin
			a0 = mem64[a0 + 8]
			addr_stack @a1, frame.bmax
			a1 = mem64[a1 + 8]
			r0 = f64_add(a0, a1)
			a0 := r0
			movi @a1, rc.F64_HALF
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[orgp + 8]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = r0
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.acc]
			r0 = f64_add(a0, a1)
			mem64[stack + frame.acc] = r0

			addr_stack @a0, frame.bmin
			a0 = mem64[a0 + 16]
			addr_stack @a1, frame.bmax
			a1 = mem64[a1 + 16]
			r0 = f64_add(a0, a1)
			a0 := r0
			movi @a1, rc.F64_HALF
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[orgp + 16]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = r0
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.acc]
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)

			// span = cam_dist + scene_diag; t_max = max(100.0, span * 50.0)
			a0 := r0
			a1 = mem64[stack + frame.diag]
			r0 = f64_add(a0, a1)
			a0 := r0
			movi @a1, 0x4049000000000000            // 50.0
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x4059000000000000            // 100.0
			r0 = f64_max(a0, a1)
		end
		ret
	end

// _pt_sample_hit_tex(arg0=*EditMesh mp, arg1=*bvh.PtHit hit, arg2=*rc.Material sh_mat)
// Interpolates barycentric (u, v) honoring MESH_FLAG_CORNER_UV, linearizes sRGB->linear, modulates sh_mat.albedo!
align 4
_pt_sample_hit_tex:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ex: u64, tex_p: u64, tex_w: u64, tex_h: u64, c0: u64, c1: u64, c2: u64, bw: u64, uu: u64, vv: u64, pix: u64), align 16
			let mp @ abi.s0, hit @ abi.s1, mat @ abi.s2, tmp @ abi.s3
			mp = a0
			hit = a1
			mat = a2

			if mp ~= 0 then
				t0 = mem32[mp + abi0.EditMesh.flags]
				t0 &= abi0.MESH_FLAG_HAS_EXTRA
				if t0 ~= 0 then
					t1 = mem64[mp + abi0.EditMesh.name_off]
					if t1 ~= 0 then
						mem64[stack + frame.ex] = t1
						a0 = mem64[t1 + abi0.MeshExtra.uv_u]
						a1 = mem64[t1 + abi0.MeshExtra.uv_v]
						if a0 ~= 0 then
							if a1 ~= 0 then
								// Select texture slot (tri_tags[hit_tri] in 1..3 -> tex_extra, else slot 0 tex_rgba)
								tmp = 0
								a2 = mem64[mp + abi0.EditMesh.tri_tags]
								if a2 ~= 0 then
									t0 = mem32[hit + bvh.PtHit.hit_tri]
									t0 <<= 1
									a0 = mem16[a2 + t0]
									if a0 >=u 1 then
										if a0 <=u 3 then
											a0 -= 1
											a1 = 24
											a0 *= a1
											a0 += t1
											a0 += abi0.MeshExtra.tex_extra
											tmp = mem64[a0 + 0]
											if tmp ~= 0 then
												mem64[stack + frame.tex_p] = tmp
												t0 = mem32[a0 + 8]
												mem64[stack + frame.tex_w] = t0
												t0 = mem32[a0 + 12]
												mem64[stack + frame.tex_h] = t0
											end
										end
									end
								end
								if tmp == 0 then
									t1 = mem64[stack + frame.ex]
									tmp = mem64[t1 + abi0.MeshExtra.tex_rgba]
									mem64[stack + frame.tex_p] = tmp
									t0 = mem32[t1 + abi0.MeshExtra.tex_w]
									mem64[stack + frame.tex_w] = t0
									t0 = mem32[t1 + abi0.MeshExtra.tex_h]
									mem64[stack + frame.tex_h] = t0
								end

								t0 = mem64[stack + frame.tex_p]
								if t0 ~= 0 then
									a0 = mem64[stack + frame.tex_w]
									a1 = mem64[stack + frame.tex_h]
									if a0 >u 0 then
										if a1 >u 0 then
											// Corner indices: MESH_FLAG_CORNER_UV -> 3*tri + {0,1,2}, else tris_i{0,1,2}[tri]
											t0 = mem32[mp + abi0.EditMesh.flags]
											t0 &= abi0.MESH_FLAG_CORNER_UV
											t1 = mem32[hit + bvh.PtHit.hit_tri]
											if t0 ~= 0 then
												a0 = t1
												a1 = 3
												a0 *= a1
												mem64[stack + frame.c0] = a0
												a0 += 1
												mem64[stack + frame.c1] = a0
												a0 += 1
												mem64[stack + frame.c2] = a0
											else
												t1 <<= 2
												a0 = mem64[mp + abi0.EditMesh.tris_i0]
												a0 = mem32[a0 + t1]
												mem64[stack + frame.c0] = a0
												a0 = mem64[mp + abi0.EditMesh.tris_i1]
												a0 = mem32[a0 + t1]
												mem64[stack + frame.c1] = a0
												a0 = mem64[mp + abi0.EditMesh.tris_i2]
												a0 = mem32[a0 + t1]
												mem64[stack + frame.c2] = a0
											end

											// bw = max(0, 1 - bary_u - bary_v)
											movi @a0, rc.F64_ONE
											a1 = mem64[hit + bvh.PtHit.bary_u]
											r0 = f64_sub(a0, a1)
											a0 := r0
											a1 = mem64[hit + bvh.PtHit.bary_v]
											r0 = f64_sub(a0, a1)
											a0 := r0
											a1 = 0
											r0 = f64_max(a0, a1)
											mem64[stack + frame.bw] = r0

											// Interpolate u
											t1 = mem64[stack + frame.ex]
											tmp = mem64[t1 + abi0.MeshExtra.uv_u]
											t0 = mem64[stack + frame.c0]
											t0 <<= 2
											a0 = mem32[tmp + t0]
											r0 = f32_to_f64(a0)
											a0 := r0
											a1 = mem64[stack + frame.bw]
											r0 = f64_mul(a0, a1)
											mem64[stack + frame.uu] = r0

											t0 = mem64[stack + frame.c1]
											t0 <<= 2
											a0 = mem32[tmp + t0]
											r0 = f32_to_f64(a0)
											a0 := r0
											a1 = mem64[hit + bvh.PtHit.bary_u]
											r0 = f64_mul(a0, a1)
											a0 := r0
											a1 = mem64[stack + frame.uu]
											r0 = f64_add(a0, a1)
											mem64[stack + frame.uu] = r0

											t0 = mem64[stack + frame.c2]
											t0 <<= 2
											a0 = mem32[tmp + t0]
											r0 = f32_to_f64(a0)
											a0 := r0
											a1 = mem64[hit + bvh.PtHit.bary_v]
											r0 = f64_mul(a0, a1)
											a0 := r0
											a1 = mem64[stack + frame.uu]
											r0 = f64_add(a0, a1)
											mem64[stack + frame.uu] = r0

											// Interpolate v
											t1 = mem64[stack + frame.ex]
											tmp = mem64[t1 + abi0.MeshExtra.uv_v]
											t0 = mem64[stack + frame.c0]
											t0 <<= 2
											a0 = mem32[tmp + t0]
											r0 = f32_to_f64(a0)
											a0 := r0
											a1 = mem64[stack + frame.bw]
											r0 = f64_mul(a0, a1)
											mem64[stack + frame.vv] = r0

											t0 = mem64[stack + frame.c1]
											t0 <<= 2
											a0 = mem32[tmp + t0]
											r0 = f32_to_f64(a0)
											a0 := r0
											a1 = mem64[hit + bvh.PtHit.bary_u]
											r0 = f64_mul(a0, a1)
											a0 := r0
											a1 = mem64[stack + frame.vv]
											r0 = f64_add(a0, a1)
											mem64[stack + frame.vv] = r0

											t0 = mem64[stack + frame.c2]
											t0 <<= 2
											a0 = mem32[tmp + t0]
											r0 = f32_to_f64(a0)
											a0 := r0
											a1 = mem64[hit + bvh.PtHit.bary_v]
											r0 = f64_mul(a0, a1)
											a0 := r0
											a1 = mem64[stack + frame.vv]
											r0 = f64_add(a0, a1)
											mem64[stack + frame.vv] = r0

											// Wrap u, v to [0, 1) -> texel (tx, ty)
											a0 = mem64[stack + frame.uu]
											invoke fm.floor
											a1 = r0
											a0 = mem64[stack + frame.uu]
											r0 = f64_sub(a0, a1)
											mem64[stack + frame.uu] = r0
											a0 = mem64[stack + frame.tex_w]
											r0 = i64_to_f64(a0)
											a0 := r0
											a1 = mem64[stack + frame.uu]
											r0 = f64_mul(a0, a1)
											a0 := r0
											r0 = f64_to_i64(a0)
											if r0 <s 0 then
												r0 = 0
											end
											t0 = mem64[stack + frame.tex_w]
											if r0 >=u t0 then
												r0 = t0
												r0 -= 1
											end
											mem64[stack + frame.c0] = r0        // tx

											a0 = mem64[stack + frame.vv]
											invoke fm.floor
											a1 = r0
											a0 = mem64[stack + frame.vv]
											r0 = f64_sub(a0, a1)
											mem64[stack + frame.vv] = r0
											a0 = mem64[stack + frame.tex_h]
											r0 = i64_to_f64(a0)
											a0 := r0
											a1 = mem64[stack + frame.vv]
											r0 = f64_mul(a0, a1)
											a0 := r0
											r0 = f64_to_i64(a0)
											if r0 <s 0 then
												r0 = 0
											end
											t0 = mem64[stack + frame.tex_h]
											if r0 >=u t0 then
												r0 = t0
												r0 -= 1
											end

											// Fetch RGBA8888 texel at (ty * tex_w + tx)
											t0 = mem64[stack + frame.tex_w]
											r0 *= t0
											t1 = mem64[stack + frame.c0]
											r0 += t1
											r0 <<= 2
											t0 = mem64[stack + frame.tex_p]
											a0 = mem32[t0 + r0]
											mem64[stack + frame.pix] = a0

											// Modulate sh_mat.albedo_{r,g,b} by IEC sRGB->linear texel RGB!
											a0 &= 0xFF
											r0 = i64_to_f64(a0)
											a0 := r0
											movi @a1, rc.F64_255
											r0 = f64_div(a0, a1)
											a0 := r0
											invoke rc.srgb_to_linear_ch
											a0 := r0
											a1 = mem64[mat + rc.Material.albedo_r]
											r0 = f64_mul(a0, a1)
											mem64[mat + rc.Material.albedo_r] = r0

											a0 = mem64[stack + frame.pix]
											a0 >>= 8
											a0 &= 0xFF
											r0 = i64_to_f64(a0)
											a0 := r0
											movi @a1, rc.F64_255
											r0 = f64_div(a0, a1)
											a0 := r0
											invoke rc.srgb_to_linear_ch
											a0 := r0
											a1 = mem64[mat + rc.Material.albedo_g]
											r0 = f64_mul(a0, a1)
											mem64[mat + rc.Material.albedo_g] = r0

											a0 = mem64[stack + frame.pix]
											a0 >>= 16
											a0 &= 0xFF
											r0 = i64_to_f64(a0)
											a0 := r0
											movi @a1, rc.F64_255
											r0 = f64_div(a0, a1)
											a0 := r0
											invoke rc.srgb_to_linear_ch
											a0 := r0
											a1 = mem64[mat + rc.Material.albedo_b]
											r0 = f64_mul(a0, a1)
											mem64[mat + rc.Material.albedo_b] = r0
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

// _pt_eval_nee_light(arg0=*PtScene, arg1=*rc.Material sh_mat, arg2=*bvh.PtHit hit, arg3=*Vec3 v_view, arg4=*PtLightSample ldesc, arg5=*Vec3 out_contrib)
align 4
_pt_eval_nee_light:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(sray: u8[48], shit: u8[96], v_l: u8[24], brdf: u8[24], vh: u8[24], vvp: u64, outp: u64, ldist: u64, ndotl: u64, atten: u64, pdf_l: u64, pdf_b: u64, a2v: u64, ndoth: u64, vdoth: u64), align 16
			let sc @ abi.s0, mat @ abi.s1, hit @ abi.s2, ldp @ abi.s3
			sc = a0
			mat = a1
			hit = a2
			mem64[stack + frame.vvp] = a3
			ldp = a4
			mem64[stack + frame.outp] = a5

			t0 = 0
			mem64[a5 + 0] = t0
			mem64[a5 + 8] = t0
			mem64[a5 + 16] = t0

			// v_l = normalize(ldesc.pos - hit.P)
			a0 = mem64[ldp + PtLightSample.pos + 0]
			a1 = mem64[hit + bvh.PtHit.px]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.v_l
			mem64[t0 + 0] = r0

			a0 = mem64[ldp + PtLightSample.pos + 8]
			a1 = mem64[hit + bvh.PtHit.py]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.v_l
			mem64[t0 + 8] = r0

			a0 = mem64[ldp + PtLightSample.pos + 16]
			a1 = mem64[hit + bvh.PtHit.pz]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.v_l
			mem64[t0 + 16] = r0

			addr_stack @a0, frame.v_l
			addr_stack @a1, frame.v_l
			invoke fm.vec3_norm
			mem64[stack + frame.ldist] = r0

			a0 = hit
			a0 += bvh.PtHit.nx
			addr_stack @a1, frame.v_l
			invoke fm.vec3_dot
			mem64[stack + frame.ndotl] = r0
			a0 := r0
			a1 = 0
			r0 = f64_cmp_lt(a1, a0)
			if r0 ~= 0 then
				// Shadow ray from P + 1e-3*N toward light_pt
				a0 = mem64[hit + bvh.PtHit.nx]
				movi @a1, 0x3F50624DD2F1A9FC            // 1e-3
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[hit + bvh.PtHit.px]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.sray
				mem64[t0 + bvh.PtRay.ox] = r0

				a0 = mem64[hit + bvh.PtHit.ny]
				movi @a1, 0x3F50624DD2F1A9FC
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[hit + bvh.PtHit.py]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.sray
				mem64[t0 + bvh.PtRay.oy] = r0

				a0 = mem64[hit + bvh.PtHit.nz]
				movi @a1, 0x3F50624DD2F1A9FC
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[hit + bvh.PtHit.pz]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.sray
				mem64[t0 + bvh.PtRay.oz] = r0

				addr_stack @a0, frame.v_l
				addr_stack @a1, frame.sray
				t0 = mem64[a0 + 0]
				mem64[a1 + bvh.PtRay.dx] = t0
				t0 = mem64[a0 + 8]
				mem64[a1 + bvh.PtRay.dy] = t0
				t0 = mem64[a0 + 16]
				mem64[a1 + bvh.PtRay.dz] = t0

				a0 = mem64[stack + frame.ldist]
				movi @a1, 0x3F60624DD2F1A9FC            // 0.002
				r0 = f64_sub(a0, a1)
				a3 = r0
				a0 = sc
				addr_stack @a1, frame.sray
				movi @a2, 0x3F1A36E2EB1C432D            // 1e-4
				addr_stack @a4, frame.shit
				invoke bvh.trace_closest

				// Visible if miss (r0 == 0) OR hit the target emissive instance itself!
				t0 = 0
				if r0 == 0 then
					t0 = 1
				else
					a0 = mem64[ldp + PtLightSample.inst_id]
					if a0 >=s 0 then
						addr_stack @a1, frame.shit
						a1 = mem32[a1 + bvh.PtHit.inst_idx]
						if a1 == a0 then
							t0 = 1
						end
					end
				end

				if t0 ~= 0 then
					a0 = mat
					a1 = hit
					a1 += bvh.PtHit.nx
					a2 = mem64[stack + frame.vvp]
					addr_stack @a3, frame.v_l
					addr_stack @a4, frame.brdf
					invoke rc.bsdf_eval_rgb

					a0 = mem64[stack + frame.ldist]
					a1 = a0
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, 0x3FA47AE147AE147B        // 0.04 falloff
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, rc.F64_ONE
					r0 = f64_add(a0, a1)
					a1 = r0
					a0 = mem64[stack + frame.ndotl]
					r0 = f64_div(a0, a1)
					mem64[stack + frame.atten] = r0

					// Optional MIS Power Heuristic (active when ldesc.radius > 0, i.e. PT_FLAG_SKY)
					a0 = mem64[ldp + PtLightSample.radius]
					if a0 ~= 0 then
						a1 = 0
						r0 = f64_cmp_lt(a1, a0)
						if r0 ~= 0 then
							// pdf_light = ldist^2 / max(pi * radius^2, 1e-4)
							a0 = mem64[ldp + PtLightSample.radius]
							a1 = a0
							r0 = f64_mul(a0, a1)
							a0 := r0
							movi @a1, env_sky.PI
							r0 = f64_mul(a0, a1)
							a0 := r0
							movi @a1, 0x3F1A36E2EB1C432D        // 1e-4
							r0 = f64_max(a0, a1)
							mem64[stack + frame.pdf_l] = r0
							a0 = mem64[stack + frame.ldist]
							a1 = a0
							r0 = f64_mul(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.pdf_l]
							r0 = f64_div(a0, a1)
							mem64[stack + frame.pdf_l] = r0

							// pdf_diff = ndotl / pi
							a0 = mem64[stack + frame.ndotl]
							movi @a1, env_sky.PI
							r0 = f64_div(a0, a1)
							mem64[stack + frame.pdf_b] = r0

							// Half-vector H = normalize(V + L) for GGX specular PDF
							t0 = mem64[stack + frame.vvp]
							a0 = mem64[t0 + 0]
							addr_stack @a1, frame.v_l
							a1 = mem64[a1 + 0]
							r0 = f64_add(a0, a1)
							addr_stack @t0, frame.vh
							mem64[t0 + 0] = r0

							t0 = mem64[stack + frame.vvp]
							a0 = mem64[t0 + 8]
							addr_stack @a1, frame.v_l
							a1 = mem64[a1 + 8]
							r0 = f64_add(a0, a1)
							addr_stack @t0, frame.vh
							mem64[t0 + 8] = r0

							t0 = mem64[stack + frame.vvp]
							a0 = mem64[t0 + 16]
							addr_stack @a1, frame.v_l
							a1 = mem64[a1 + 16]
							r0 = f64_add(a0, a1)
							addr_stack @t0, frame.vh
							mem64[t0 + 16] = r0

							addr_stack @a0, frame.vh
							addr_stack @a1, frame.vh
							invoke fm.vec3_norm

							// ndoth = max(dot(N, H), 0.0), vdoth = max(dot(V, H), 1e-4)
							a0 = hit
							a0 += bvh.PtHit.nx
							addr_stack @a1, frame.vh
							invoke fm.vec3_dot
							a0 := r0
							a1 = 0
							r0 = f64_max(a0, a1)
							mem64[stack + frame.ndoth] = r0

							a0 = mem64[stack + frame.vvp]
							addr_stack @a1, frame.vh
							invoke fm.vec3_dot
							a0 := r0
							movi @a1, 0x3F1A36E2EB1C432D        // 1e-4
							r0 = f64_max(a0, a1)
							mem64[stack + frame.vdoth] = r0

							// alpha = max(rough^2, 0.002), a2 = alpha^2
							a0 = mem64[mat + rc.Material.roughness]
							a1 = a0
							r0 = f64_mul(a0, a1)
							a0 := r0
							movi @a1, 0x3F60624DD2F1A9FC        // 0.002
							r0 = f64_max(a0, a1)
							a0 := r0
							a1 = r0
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.a2v] = r0

							// D = a2 / max(pi * (ndoth^2 * (a2 - 1) + 1)^2, 1e-12)
							a0 := r0
							movi @a1, rc.F64_ONE
							r0 = f64_sub(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.ndoth]
							r0 = f64_mul(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.ndoth]
							r0 = f64_mul(a0, a1)
							a0 := r0
							movi @a1, rc.F64_ONE
							r0 = f64_add(a0, a1)
							a0 := r0
							a1 = r0
							r0 = f64_mul(a0, a1)
							a0 := r0
							movi @a1, env_sky.PI
							r0 = f64_mul(a0, a1)
							a0 := r0
							movi @a1, 0x3D719799812DEA11        // 1e-12
							r0 = f64_max(a0, a1)
							a1 = r0
							a0 = mem64[stack + frame.a2v]
							r0 = f64_div(a0, a1)

							// pdf_spec = (D * ndoth) / (4.0 * vdoth)
							a0 := r0
							a1 = mem64[stack + frame.ndoth]
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.a2v] = r0
							a0 = mem64[stack + frame.vdoth]
							movi @a1, 0x4010000000000000        // 4.0
							r0 = f64_mul(a0, a1)
							a1 = r0
							a0 = mem64[stack + frame.a2v]
							r0 = f64_div(a0, a1)
							mem64[stack + frame.a2v] = r0       // pdf_spec

							// pdf_bsdf = lerp(pdf_diff, pdf_spec, max(metallic, 0.04))
							a0 = mem64[mat + rc.Material.metallic]
							movi @a1, 0x3FA47AE147AE147B        // 0.04
							r0 = f64_max(a0, a1)
							a2 = r0
							a0 = mem64[stack + frame.pdf_b]
							a1 = mem64[stack + frame.a2v]
							invoke fm.lerp

							// w_mis = pt_sh.power_heuristic(pdf_light, pdf_bsdf); atten *= w_mis
							a1 = r0
							a0 = mem64[stack + frame.pdf_l]
							invoke pt_sh.power_heuristic
							a0 := r0
							a1 = mem64[stack + frame.atten]
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.atten] = r0
						end
					end

					// out_contrib = brdf * ldesc.rgb * atten
					addr_stack @t0, frame.brdf
					a0 = mem64[t0 + 0]
					a1 = mem64[ldp + PtLightSample.rgb + 0]
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.atten]
					r0 = f64_mul(a0, a1)
					t0 = mem64[stack + frame.outp]
					mem64[t0 + 0] = r0

					addr_stack @t0, frame.brdf
					a0 = mem64[t0 + 8]
					a1 = mem64[ldp + PtLightSample.rgb + 8]
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.atten]
					r0 = f64_mul(a0, a1)
					t0 = mem64[stack + frame.outp]
					mem64[t0 + 8] = r0

					addr_stack @t0, frame.brdf
					a0 = mem64[t0 + 16]
					a1 = mem64[ldp + PtLightSample.rgb + 16]
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.atten]
					r0 = f64_mul(a0, a1)
					t0 = mem64[stack + frame.outp]
					mem64[t0 + 16] = r0
				end
			end
		end
		ret
	end

// _pt_sample_bounce(arg0=*rc.Material sh_mat, arg1=*bvh.PtHit hit, arg2=*bvh.PtRay ray, arg3=*rc.Rng rng, arg4=*Vec3 thru, arg5=front_face) -> ret0=1 continue / 0 absorb
// Physically-based lobe selection:
//   - transmission > 0: exact dielectric Fresnel reflection vs Snell refraction (refract_dir) with mat.ior!
//   - opaque: Fresnel-weighted Heitz 2018 GGX VNDF specular reflection vs Lambertian cosine diffuse bounce!
align 4
_pt_sample_bounce:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vv: u8[24], vh: u8[24], ndir: u8[24], thru_p: u64, fface: u64, alpha: u64, ior: u64, eta: u64, fr: u64, ptrans: u64, ulobe: u64, u1: u64, f0d: u64, pspec: u64, vdoth: u64, g1invp: u64, nsign: u64, cont: u64), align 16
			let mat @ abi.s0, hit @ abi.s1, ray @ abi.s2, rng @ abi.s3
			mat = a0
			hit = a1
			ray = a2
			rng = a3
			mem64[stack + frame.thru_p] = a4
			mem64[stack + frame.fface] = a5
			t0 = 1
			mem64[stack + frame.cont] = t0
			movi @t0, 0x3F50624DD2F1A9FC            // +1e-3 normal offset (flipped to -1e-3 on refraction!)
			mem64[stack + frame.nsign] = t0

			// View vector V = -ray.D
			a0 = mem64[ray + bvh.PtRay.dx]
			invoke fm.neg
			addr_stack @t0, frame.vv
			mem64[t0 + 0] = r0
			a0 = mem64[ray + bvh.PtRay.dy]
			invoke fm.neg
			addr_stack @t0, frame.vv
			mem64[t0 + 8] = r0
			a0 = mem64[ray + bvh.PtRay.dz]
			invoke fm.neg
			addr_stack @t0, frame.vv
			mem64[t0 + 16] = r0

			// alpha = max(roughness^2, 0.002)
			a0 = mem64[mat + rc.Material.roughness]
			a1 = a0
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3F60624DD2F1A9FC            // 0.002
			r0 = f64_max(a0, a1)
			mem64[stack + frame.alpha] = r0

			// Check transmission > 0
			a0 = mem64[mat + rc.Material.transmission]
			a1 = 0
			r0 = f64_cmp_lt(a1, a0)
			if r0 ~= 0 then
				// ---- Dielectric Transmission / Refraction + Fresnel Reflection ----
				a0 = mem64[mat + rc.Material.ior]
				movi @a1, 0x3F847AE147AE147B        // 0.01
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					t0 = mem64[mat + rc.Material.ior]
				else
					movi @t0, 0x3FF7333333333333    // default IOR 1.45
				end
				mem64[stack + frame.ior] = t0

				// eta = front_face ? (1.0 / ior) : ior
				t0 = mem64[stack + frame.fface]
				if t0 ~= 0 then
					movi @a0, rc.F64_ONE
					a1 = mem64[stack + frame.ior]
					r0 = f64_div(a0, a1)
					mem64[stack + frame.eta] = r0
				else
					t0 = mem64[stack + frame.ior]
					mem64[stack + frame.eta] = t0
				end

				// Microfacet normal H: GGX VNDF when alpha > 0.01, else exact shading normal N
				a0 = mem64[stack + frame.alpha]
				movi @a1, 0x3F847AE147AE147B        // 0.01
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					a0 = rng
					invoke rc.rng_next_f64
					mem64[stack + frame.u1] = r0
					a0 = rng
					invoke rc.rng_next_f64
					a4 = r0
					a0 = hit
					a0 += bvh.PtHit.nx
					addr_stack @a1, frame.vv
					a2 = mem64[stack + frame.alpha]
					a3 = mem64[stack + frame.u1]
					addr_stack @a5, frame.vh
					invoke rc.sample_ggx_vndf
				else
					addr_stack @t0, frame.vh
					a0 = mem64[hit + bvh.PtHit.nx]
					mem64[t0 + 0] = a0
					a0 = mem64[hit + bvh.PtHit.ny]
					mem64[t0 + 8] = a0
					a0 = mem64[hit + bvh.PtHit.nz]
					mem64[t0 + 16] = a0
				end

				// cos_ih = clamp(dot(V, H), 0, 1); Fr = fresnel_dielectric(cos_ih, eta)
				addr_stack @a0, frame.vv
				addr_stack @a1, frame.vh
				invoke fm.vec3_dot
				a0 := r0
				a1 = 0
				r0 = f64_max(a0, a1)
				a0 := r0
				movi @a1, rc.F64_ONE
				r0 = f64_min(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.eta]
				invoke rc.fresnel_dielectric
				mem64[stack + frame.fr] = r0

				// p_trans = transmission * (1 - Fr)
				a1 = r0
				movi @a0, rc.F64_ONE
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[mat + rc.Material.transmission]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.ptrans] = r0

				a0 = rng
				invoke rc.rng_next_f64
				mem64[stack + frame.ulobe] = r0
				a0 := r0
				a1 = mem64[stack + frame.ptrans]
				r0 = f64_cmp_lt(a0, a1)
				if r0 ~= 0 then
					// Refract via Snell's law!
					a0 = ray
					a0 += bvh.PtRay.dx
					addr_stack @a1, frame.vh
					a2 = mem64[stack + frame.eta]
					addr_stack @a3, frame.ndir
					invoke rc.refract_dir
					if r0 ~= 0 then
						// Transmitted cleanly across boundary -> offset along -N and tint by albedo!
						movi @t0, 0xBF50624DD2F1A9FC // -1e-3
						mem64[stack + frame.nsign] = t0
						t0 = mem64[stack + frame.thru_p]
						a0 = mem64[t0 + 0]
						a1 = mem64[mat + rc.Material.albedo_r]
						r0 = f64_mul(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						mem64[t0 + 0] = r0
						a0 = mem64[t0 + 8]
						a1 = mem64[mat + rc.Material.albedo_g]
						r0 = f64_mul(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						mem64[t0 + 8] = r0
						a0 = mem64[t0 + 16]
						a1 = mem64[mat + rc.Material.albedo_b]
						r0 = f64_mul(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						mem64[t0 + 16] = r0
					end
					// On TIR (r0 == 0), refract_dir already wrote reflected direction into ndir and nsign stays +1e-3!
				else
					// Check Fresnel reflection vs remaining diffuse
					a0 = mem64[stack + frame.fr]
					a1 = mem64[stack + frame.ptrans]
					r0 = f64_add(a0, a1)
					a1 = r0
					a0 = mem64[stack + frame.ulobe]
					r0 = f64_cmp_lt(a0, a1)
					if r0 ~= 0 then
						// Dielectric Fresnel specular reflection: R = 2*dot(V, H)*H - V
						addr_stack @a0, frame.vv
						addr_stack @a1, frame.vh
						invoke fm.vec3_dot
						a0 := r0
						movi @a1, rc.F64_TWO
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.vdoth] = r0

						addr_stack @t0, frame.vh
						a0 = mem64[t0 + 0]
						a1 = mem64[stack + frame.vdoth]
						r0 = f64_mul(a0, a1)
						a0 := r0
						addr_stack @t0, frame.vv
						a1 = mem64[t0 + 0]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.ndir
						mem64[t0 + 0] = r0

						addr_stack @t0, frame.vh
						a0 = mem64[t0 + 8]
						a1 = mem64[stack + frame.vdoth]
						r0 = f64_mul(a0, a1)
						a0 := r0
						addr_stack @t0, frame.vv
						a1 = mem64[t0 + 8]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.ndir
						mem64[t0 + 8] = r0

						addr_stack @t0, frame.vh
						a0 = mem64[t0 + 16]
						a1 = mem64[stack + frame.vdoth]
						r0 = f64_mul(a0, a1)
						a0 := r0
						addr_stack @t0, frame.vv
						a1 = mem64[t0 + 16]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.ndir
						mem64[t0 + 16] = r0

						addr_stack @a0, frame.ndir
						addr_stack @a1, frame.ndir
						invoke fm.vec3_norm
					else
						// Remaining Lambertian diffuse lobe (for partial transmission < 1)
						a0 = rng
						invoke rc.rng_next_f64
						mem64[stack + frame.u1] = r0
						a0 = rng
						invoke rc.rng_next_f64
						a2 = r0
						a0 = hit
						a0 += bvh.PtHit.nx
						a1 = mem64[stack + frame.u1]
						addr_stack @a3, frame.ndir
						invoke rc.sample_cosine_hemi

						t0 = mem64[stack + frame.thru_p]
						a0 = mem64[t0 + 0]
						a1 = mem64[mat + rc.Material.albedo_r]
						r0 = f64_mul(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						mem64[t0 + 0] = r0
						a0 = mem64[t0 + 8]
						a1 = mem64[mat + rc.Material.albedo_g]
						r0 = f64_mul(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						mem64[t0 + 8] = r0
						a0 = mem64[t0 + 16]
						a1 = mem64[mat + rc.Material.albedo_b]
						r0 = f64_mul(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						mem64[t0 + 16] = r0
					end
				end
			else
				// ---- Opaque PBR Surface: Fresnel-Weighted GGX VNDF Specular vs Lambertian Diffuse ----
				// Dielectric F0 = 0.04 (or ((ior-1)/(ior+1))^2 if ior > 1.01)
				a0 = mem64[mat + rc.Material.ior]
				movi @a1, 0x3FF028F5C28F5C29        // 1.01
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					a0 = mem64[mat + rc.Material.ior]
					movi @a1, rc.F64_ONE
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.u1] = r0
					a0 = mem64[mat + rc.Material.ior]
					movi @a1, rc.F64_ONE
					r0 = f64_add(a0, a1)
					a1 = r0
					a0 = mem64[stack + frame.u1]
					r0 = f64_div(a0, a1)
					a0 := r0
					a1 = r0
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.f0d] = r0
				else
					movi @t0, 0x3FA47AE147AE147B    // 0.04
					mem64[stack + frame.f0d] = t0
				end

				// ndotv = clamp(dot(N, V), 1e-4, 1.0); f_die = fresnel_schlick(ndotv, f0d)
				a0 = hit
				a0 += bvh.PtHit.nx
				addr_stack @a1, frame.vv
				invoke fm.vec3_dot
				a0 := r0
				movi @a1, 0x3F1A36E2EB1C432D        // 1e-4
				r0 = f64_max(a0, a1)
				a0 := r0
				movi @a1, rc.F64_ONE
				r0 = f64_min(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.f0d]
				invoke rc.fresnel_schlick

				// p_spec = lerp(f_die, 1.0, metallic) -> exact diffuse cancellation (1-met)*(1-f_die)/(1-p_spec) = 1.0!
				a0 := r0
				movi @a1, rc.F64_ONE
				a2 = mem64[mat + rc.Material.metallic]
				invoke fm.lerp
				mem64[stack + frame.pspec] = r0

				a0 = rng
				invoke rc.rng_next_f64
				a0 := r0
				a1 = mem64[stack + frame.pspec]
				r0 = f64_cmp_lt(a0, a1)
				if r0 ~= 0 then
					// GGX VNDF Specular Reflection Bounce!
					a0 = rng
					invoke rc.rng_next_f64
					mem64[stack + frame.u1] = r0
					a0 = rng
					invoke rc.rng_next_f64
					a4 = r0
					a0 = hit
					a0 += bvh.PtHit.nx
					addr_stack @a1, frame.vv
					a2 = mem64[stack + frame.alpha]
					a3 = mem64[stack + frame.u1]
					addr_stack @a5, frame.vh
					invoke rc.sample_ggx_vndf

					// L = normalize(2*dot(V, H)*H - V)
					addr_stack @a0, frame.vv
					addr_stack @a1, frame.vh
					invoke fm.vec3_dot
					a0 := r0
					a1 = 0
					r0 = f64_max(a0, a1)
					mem64[stack + frame.vdoth] = r0
					a0 := r0
					movi @a1, rc.F64_TWO
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.u1] = r0

					addr_stack @t0, frame.vh
					a0 = mem64[t0 + 0]
					a1 = mem64[stack + frame.u1]
					r0 = f64_mul(a0, a1)
					a0 := r0
					addr_stack @t0, frame.vv
					a1 = mem64[t0 + 0]
					r0 = f64_sub(a0, a1)
					addr_stack @t0, frame.ndir
					mem64[t0 + 0] = r0

					addr_stack @t0, frame.vh
					a0 = mem64[t0 + 8]
					a1 = mem64[stack + frame.u1]
					r0 = f64_mul(a0, a1)
					a0 := r0
					addr_stack @t0, frame.vv
					a1 = mem64[t0 + 8]
					r0 = f64_sub(a0, a1)
					addr_stack @t0, frame.ndir
					mem64[t0 + 8] = r0

					addr_stack @t0, frame.vh
					a0 = mem64[t0 + 16]
					a1 = mem64[stack + frame.u1]
					r0 = f64_mul(a0, a1)
					a0 := r0
					addr_stack @t0, frame.vv
					a1 = mem64[t0 + 16]
					r0 = f64_sub(a0, a1)
					addr_stack @t0, frame.ndir
					mem64[t0 + 16] = r0

					addr_stack @a0, frame.ndir
					addr_stack @a1, frame.ndir
					invoke fm.vec3_norm

					// Check ndotl > 1e-6; if below horizon, absorbed by microfacet shadow-masking
					a0 = hit
					a0 += bvh.PtHit.nx
					addr_stack @a1, frame.ndir
					invoke fm.vec3_dot
					mem64[stack + frame.u1] = r0
					a0 := r0
					movi @a1, 0x3EB0C6F7A0B5ED8D    // 1e-6
					r0 = f64_cmp_lt(a1, a0)
					if r0 == 0 then
						t0 = 0
						mem64[stack + frame.cont] = t0
					else
						// Exact Heitz 2018 VNDF weight: thru_c *= min(F(vdoth, F0_c) * G1(L) / p_spec, 4.0)
						a0 = mem64[stack + frame.u1]
						a1 = mem64[stack + frame.alpha]
						invoke rc.ggx_smith_g1
						mem64[stack + frame.g1invp] = r0
						a0 = mem64[stack + frame.pspec]
						movi @a1, 0x3F1A36E2EB1C432D // 1e-4
						r0 = f64_max(a0, a1)
						a1 = r0
						a0 = mem64[stack + frame.g1invp]
						r0 = f64_div(a0, a1)
						mem64[stack + frame.g1invp] = r0

						// R
						a0 = mem64[stack + frame.f0d]
						a1 = mem64[mat + rc.Material.albedo_r]
						a2 = mem64[mat + rc.Material.metallic]
						invoke fm.lerp
						a1 = r0
						a0 = mem64[stack + frame.vdoth]
						invoke rc.fresnel_schlick
						a0 := r0
						a1 = mem64[stack + frame.g1invp]
						r0 = f64_mul(a0, a1)
						a0 := r0
						movi @a1, 0x4010000000000000 // clamp 4.0 firefly guard
						r0 = f64_min(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						a0 := r0
						a1 = mem64[t0 + 0]
						r0 = f64_mul(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						mem64[t0 + 0] = r0

						// G
						a0 = mem64[stack + frame.f0d]
						a1 = mem64[mat + rc.Material.albedo_g]
						a2 = mem64[mat + rc.Material.metallic]
						invoke fm.lerp
						a1 = r0
						a0 = mem64[stack + frame.vdoth]
						invoke rc.fresnel_schlick
						a0 := r0
						a1 = mem64[stack + frame.g1invp]
						r0 = f64_mul(a0, a1)
						a0 := r0
						movi @a1, 0x4010000000000000
						r0 = f64_min(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						a0 := r0
						a1 = mem64[t0 + 8]
						r0 = f64_mul(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						mem64[t0 + 8] = r0

						// B
						a0 = mem64[stack + frame.f0d]
						a1 = mem64[mat + rc.Material.albedo_b]
						a2 = mem64[mat + rc.Material.metallic]
						invoke fm.lerp
						a1 = r0
						a0 = mem64[stack + frame.vdoth]
						invoke rc.fresnel_schlick
						a0 := r0
						a1 = mem64[stack + frame.g1invp]
						r0 = f64_mul(a0, a1)
						a0 := r0
						movi @a1, 0x4010000000000000
						r0 = f64_min(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						a0 := r0
						a1 = mem64[t0 + 16]
						r0 = f64_mul(a0, a1)
						t0 = mem64[stack + frame.thru_p]
						mem64[t0 + 16] = r0
					end
				else
					// Lambertian Cosine-Weighted Diffuse Bounce!
					a0 = rng
					invoke rc.rng_next_f64
					mem64[stack + frame.u1] = r0
					a0 = rng
					invoke rc.rng_next_f64
					a2 = r0
					a0 = hit
					a0 += bvh.PtHit.nx
					a1 = mem64[stack + frame.u1]
					addr_stack @a3, frame.ndir
					invoke rc.sample_cosine_hemi

					t0 = mem64[stack + frame.thru_p]
					a0 = mem64[t0 + 0]
					a1 = mem64[mat + rc.Material.albedo_r]
					r0 = f64_mul(a0, a1)
					t0 = mem64[stack + frame.thru_p]
					mem64[t0 + 0] = r0
					a0 = mem64[t0 + 8]
					a1 = mem64[mat + rc.Material.albedo_g]
					r0 = f64_mul(a0, a1)
					t0 = mem64[stack + frame.thru_p]
					mem64[t0 + 8] = r0
					a0 = mem64[t0 + 16]
					a1 = mem64[mat + rc.Material.albedo_b]
					r0 = f64_mul(a0, a1)
					t0 = mem64[stack + frame.thru_p]
					mem64[t0 + 16] = r0
				end
			end

			t0 = mem64[stack + frame.cont]
			if t0 ~= 0 then
				// Update next ray origin = P + nsign*N, dir = ndir
				a0 = mem64[hit + bvh.PtHit.nx]
				a1 = mem64[stack + frame.nsign]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[hit + bvh.PtHit.px]
				r0 = f64_add(a0, a1)
				mem64[ray + bvh.PtRay.ox] = r0

				a0 = mem64[hit + bvh.PtHit.ny]
				a1 = mem64[stack + frame.nsign]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[hit + bvh.PtHit.py]
				r0 = f64_add(a0, a1)
				mem64[ray + bvh.PtRay.oy] = r0

				a0 = mem64[hit + bvh.PtHit.nz]
				a1 = mem64[stack + frame.nsign]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[hit + bvh.PtHit.pz]
				r0 = f64_add(a0, a1)
				mem64[ray + bvh.PtRay.oz] = r0

				addr_stack @a0, frame.ndir
				t0 = mem64[a0 + 0]
				mem64[ray + bvh.PtRay.dx] = t0
				t0 = mem64[a0 + 8]
				mem64[ray + bvh.PtRay.dy] = t0
				t0 = mem64[a0 + 16]
				mem64[ray + bvh.PtRay.dz] = t0
			end

			r0 = mem64[stack + frame.cont]
		end
		ret
	end

// _pt_tonemap_rgba8(arg0=*PtConfig cfg, arg1=*Vec3 lin_rgb, arg2=*u8 out_rgba4)
// Uses real 3x3 matrix Blender 5.4 AgX (default) or Khronos PBR Neutral / ACES 2.0 when selected in cfg.comp_flags[15:8]!
align 4
_pt_tonemap_rgba8:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, locals(srgb: u8[24]), align 16
			let outp @ abi.s0
			outp = a2

			t0 = mem64[a0 + PtConfig.comp_flags]
			t0 >>= PT_TONE_SHIFT
			t0 &= 0xFF
			if t0 == 0 then
				t0 = rc.ToneMode.AGX
			end
			a0 = t0
			addr_stack @a2, frame.srgb
			invoke rc.ocio_tonemap_rgb

			// R
			addr_stack @t0, frame.srgb
			a0 = mem64[t0 + 0]
			movi @a1, rc.F64_255
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, rc.F64_HALF
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_to_i64(a0)
			if r0 <s 0 then
				r0 = 0
			elseif r0 >u 255 then
				r0 = 255
			end
			mem8[outp + 0] = r0

			// G
			addr_stack @t0, frame.srgb
			a0 = mem64[t0 + 8]
			movi @a1, rc.F64_255
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, rc.F64_HALF
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_to_i64(a0)
			if r0 <s 0 then
				r0 = 0
			elseif r0 >u 255 then
				r0 = 255
			end
			mem8[outp + 1] = r0

			// B
			addr_stack @t0, frame.srgb
			a0 = mem64[t0 + 16]
			movi @a1, rc.F64_255
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, rc.F64_HALF
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_to_i64(a0)
			if r0 <s 0 then
				r0 = 0
			elseif r0 >u 255 then
				r0 = 255
			end
			mem8[outp + 2] = r0

			t0 = 255
			mem8[outp + 3] = t0
		end
		ret
	end

// ---- Single Path Sample (Multi-Bounce + Multi-Light NEE + GGX VNDF + Dielectric Transmission + UV Tex + Woodcock SDF) ----
// out_aov_pack (64 B): [0..23]=albedo(f64x3), [24..47]=normal(f64x3), [48..55]=depth(f64)
align 4
_pt_trace_sample:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ray: u8[48], sray: u8[48], hit: u8[96], rad: u8[24], thru: u8[24], v_view: u8[24], sh_mat: u8[64], ldesc: u8[64], contrib: u8[24], sky: u8[216], skyrgb: u8[24], outp: u64, aovp: u64, bounce: u64, max_b: u64, t_max: u64, atten: u64, pdf: u64, inst_p: u64, t_exit: u64, s_ff: u64, fface: u64, em_cnt: u64, em_pick: u64, em_i: u64, seen_diff: u64), align 16
			let sc @ abi.s0, cfg @ abi.s1, rng @ abi.s2, mat @ abi.s3
			sc = a0
			cfg = a1
			rng = a3
			mem64[stack + frame.outp] = a4
			mem64[stack + frame.aovp] = a5

			// Copy initial ray onto local stack
			addr_stack @a0, frame.ray
			a1 = a2
			a2 = bvh.PtRay.SIZE
			invoke smem.copy

			// Adaptive t_max = max(100.0, (cam_dist + scene_diag) * 50.0) so km-scale scenes never clip!
			a0 = sc
			addr_stack @a1, frame.ray
			invoke _pt_compute_tmax
			mem64[stack + frame.t_max] = r0

			// rad = (0,0,0), thru = (1,1,1)
			addr_stack @a0, frame.rad
			a1 = 24
			invoke smem.zero
			addr_stack @a0, frame.thru
			movi @t0, rc.F64_ONE
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0

			// Default primary AOVs (miss = sky albedo, normal=(0,0,1), depth=t_max)
			a0 = mem64[stack + frame.aovp]
			if a0 ~= 0 then
				t0 = 0
				mem64[a0 + 0] = t0
				mem64[a0 + 8] = t0
				mem64[a0 + 16] = t0
				mem64[a0 + 24] = t0
				mem64[a0 + 32] = t0
				movi @t0, rc.F64_ONE
				mem64[a0 + 40] = t0
				t0 = mem64[stack + frame.t_max]
				mem64[a0 + 48] = t0
			end

			t0 = mem32[cfg + PtConfig.max_bounces]
			if t0 == 0 then
				t0 = 2
			end
			mem64[stack + frame.max_b] = t0

			t0 = 0
			mem64[stack + frame.bounce] = t0
			mem64[stack + frame.seen_diff] = t0
			t1 = mem64[stack + frame.max_b]
			while t0 <u t1 do
				a0 = sc
				addr_stack @a1, frame.ray
				movi @a2, 0x3F1A36E2EB1C432D        // t_min = 1e-4
				a3 = mem64[stack + frame.t_max]     // adaptive t_max
				addr_stack @a4, frame.hit
				invoke bvh.trace_closest

				if r0 == 0 then
					t0 = mem64[cfg + PtConfig.comp_flags]
					t0 &= PT_FLAG_SKY
					if t0 ~= 0 then
						// ---- Physical Rayleigh + Henyey-Greenstein Mie Atmospheric Sky (PT_FLAG_SKY) ----
						addr_stack @a0, frame.sky
						a1 = env_sky.SkyParams.SIZE
						invoke smem.zero
						addr_stack @a0, frame.sky
						t0 = mem64[cfg + PtConfig.light_pos + 0]
						mem64[a0 + env_sky.SkyParams.sun_dir + 0] = t0
						t0 = mem64[cfg + PtConfig.light_pos + 8]
						mem64[a0 + env_sky.SkyParams.sun_dir + 8] = t0
						t0 = mem64[cfg + PtConfig.light_pos + 16]
						mem64[a0 + env_sky.SkyParams.sun_dir + 16] = t0
						movi @t0, rc.F64_ONE
						mem64[a0 + env_sky.SkyParams.sun_color + 0] = t0
						mem64[a0 + env_sky.SkyParams.strength] = t0
						movi @t0, 0x3FEEB851EB851EB8        // 0.96
						mem64[a0 + env_sky.SkyParams.sun_color + 8] = t0
						movi @t0, 0x3FECCCCCCCCCCCCD        // 0.90
						mem64[a0 + env_sky.SkyParams.sun_color + 16] = t0
						movi @t0, 0x4020000000000000        // sun_strength = 8.0
						mem64[a0 + env_sky.SkyParams.sun_strength] = t0
						movi @t0, 0x4004000000000000        // physical_haze / turbidity = 2.5
						mem64[a0 + env_sky.SkyParams.physical_haze] = t0
						movi @t0, 0x3FC999999999999A        // ground albedo = (0.2, 0.2, 0.2)
						mem64[a0 + env_sky.SkyParams.bottom + 0] = t0
						mem64[a0 + env_sky.SkyParams.bottom + 8] = t0
						mem64[a0 + env_sky.SkyParams.bottom + 16] = t0

						addr_stack @a1, frame.ray
						a1 += bvh.PtRay.dx
						addr_stack @a2, frame.skyrgb
						invoke env_sky.eval_sky

						addr_stack @t0, frame.skyrgb
						a0 = mem64[t0 + 0]
						addr_stack @t1, frame.thru
						a1 = mem64[t1 + 0]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.rad
						a0 := r0
						a1 = mem64[t0 + 0]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.rad
						mem64[t0 + 0] = r0

						addr_stack @t0, frame.skyrgb
						a0 = mem64[t0 + 8]
						addr_stack @t1, frame.thru
						a1 = mem64[t1 + 8]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.rad
						a0 := r0
						a1 = mem64[t0 + 8]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.rad
						mem64[t0 + 8] = r0

						addr_stack @t0, frame.skyrgb
						a0 = mem64[t0 + 16]
						addr_stack @t1, frame.thru
						a1 = mem64[t1 + 16]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.rad
						a0 := r0
						a1 = mem64[t0 + 16]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.rad
						mem64[t0 + 16] = r0
						break
					end

					// ---- Environment Sky Gradient: horizon warm-gray (0.28,0.32,0.38) -> zenith (0.14,0.22,0.36) ----
					addr_stack @a0, frame.ray
					a0 = mem64[a0 + bvh.PtRay.dz]
					movi @a1, rc.F64_HALF
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, rc.F64_HALF
					r0 = f64_add(a0, a1)
					a0 := r0
					a1 = 0
					r0 = f64_max(a0, a1)
					a0 := r0
					movi @a1, rc.F64_ONE
					r0 = f64_min(a0, a1)
					mem64[stack + frame.atten] = r0     // t_sky in [0, 1]

					// sky_r = 0.28 + 0.14 * t_sky, sky_g = 0.30 + 0.20 * t_sky, sky_b = 0.35 + 0.28 * t_sky
					a0 := r0
					movi @a1, 0x3FC1EB851EB851EC        // 0.14
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, 0x3FD1EB851EB851EC        // 0.28
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.thru
					a0 := r0
					a1 = mem64[t0 + 0]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.rad
					a0 := r0
					a1 = mem64[t0 + 0]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.rad
					mem64[t0 + 0] = r0

					a0 = mem64[stack + frame.atten]
					movi @a1, 0x3FC999999999999A        // 0.20
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, 0x3FD3333333333333        // 0.30
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.thru
					a0 := r0
					a1 = mem64[t0 + 8]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.rad
					a0 := r0
					a1 = mem64[t0 + 8]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.rad
					mem64[t0 + 8] = r0

					a0 = mem64[stack + frame.atten]
					movi @a1, 0x3FD1EB851EB851EC        // 0.28
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, 0x3FD6666666666666        // 0.35
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.thru
					a0 := r0
					a1 = mem64[t0 + 16]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.rad
					a0 := r0
					a1 = mem64[t0 + 16]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.rad
					mem64[t0 + 16] = r0
					break
				end

				// Look up hit material into local shading copy sh_mat (so UV textures modulate cleanly!)
				addr_stack @a0, frame.hit
				t0 = mem32[a0 + bvh.PtHit.mat_id]
				t1 = mem32[cfg + PtConfig.mat_count]
				if t0 >=u t1 then
					t0 = 0
				end
				t0 <<= 6                                // * 64 B (rc.Material.SIZE)
				a1 = mem64[cfg + PtConfig.mats_ptr]
				a1 += t0
				addr_stack @a0, frame.sh_mat
				a2 = rc.Material.SIZE
				invoke smem.copy
				addr_stack @mat, frame.sh_mat

				// Fetch hit *RayInstance via bvh.inst_ptr (supports >64 dynamic instances!)
				addr_stack @a0, frame.hit
				a1 = mem32[a0 + bvh.PtHit.inst_idx]
				a0 = sc
				invoke bvh.inst_ptr
				mem64[stack + frame.inst_p] = r0

				// Sample MeshExtra UV / Corner-UV texture if hit is a textured TRI_MESH!
				addr_stack @a0, frame.hit
				t0 = mem32[a0 + bvh.PtHit.kind]
				if t0 == bvh.RAY_INST_TRI_MESH then
					t1 = mem64[stack + frame.inst_p]
					a0 = mem64[t1 + bvh.RayInstance.body_ptr]
					addr_stack @a1, frame.hit
					a2 = mat
					invoke _pt_sample_hit_tex
				end

				// Filter Glossy roughness regularization after diffuse ancestor (when PT_FLAG_SKY is set)
				t0 = mem64[cfg + PtConfig.comp_flags]
				t0 &= PT_FLAG_SKY
				if t0 ~= 0 then
					a1 = mem64[stack + frame.seen_diff]
					if a1 ~= 0 then
						a0 = mem64[mat + rc.Material.roughness]
						movi @a2, 0x3FD6666666666666        // min_blur = 0.35
						invoke pt_sh.regularize_roughness
						mem64[mat + rc.Material.roughness] = r0
					end
				end

				// Record front_face before flipping normal to face incoming ray!
				addr_stack @a0, frame.hit
				a0 += bvh.PtHit.nx
				addr_stack @a1, frame.ray
				a1 += bvh.PtRay.dx
				invoke fm.vec3_dot
				a0 := r0
				a1 = 0
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.fface] = t0
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + bvh.PtHit.nx]
					invoke fm.neg
					addr_stack @t0, frame.hit
					mem64[t0 + bvh.PtHit.nx] = r0
					a0 = mem64[t0 + bvh.PtHit.ny]
					invoke fm.neg
					addr_stack @t0, frame.hit
					mem64[t0 + bvh.PtHit.ny] = r0
					a0 = mem64[t0 + bvh.PtHit.nz]
					invoke fm.neg
					addr_stack @t0, frame.hit
					mem64[t0 + bvh.PtHit.nz] = r0
				else
					t0 = 1
					mem64[stack + frame.fface] = t0
				end

				// Record primary-hit AOVs on bounce == 0!
				t0 = mem64[stack + frame.bounce]
				if t0 == 0 then
					a0 = mem64[stack + frame.aovp]
					if a0 ~= 0 then
						t1 = mem64[mat + rc.Material.albedo_r]
						mem64[a0 + 0] = t1
						t1 = mem64[mat + rc.Material.albedo_g]
						mem64[a0 + 8] = t1
						t1 = mem64[mat + rc.Material.albedo_b]
						mem64[a0 + 16] = t1
						addr_stack @a1, frame.hit
						t1 = mem64[a1 + bvh.PtHit.nx]
						mem64[a0 + 24] = t1
						t1 = mem64[a1 + bvh.PtHit.ny]
						mem64[a0 + 32] = t1
						t1 = mem64[a1 + bvh.PtHit.nz]
						mem64[a0 + 40] = t1
						t1 = mem64[a1 + bvh.PtHit.t]
						mem64[a0 + 48] = t1
					end
				end

				// Add self-emission if mat.emission > 0
				a0 = mem64[mat + rc.Material.emission]
				a1 = 0
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					a0 = mem64[mat + rc.Material.emission]
					a1 = mem64[mat + rc.Material.albedo_r]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.thru
					a0 := r0
					a1 = mem64[t0 + 0]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.rad
					a0 := r0
					a1 = mem64[t0 + 0]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.rad
					mem64[t0 + 0] = r0

					a0 = mem64[mat + rc.Material.emission]
					a1 = mem64[mat + rc.Material.albedo_g]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.thru
					a0 := r0
					a1 = mem64[t0 + 8]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.rad
					a0 := r0
					a1 = mem64[t0 + 8]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.rad
					mem64[t0 + 8] = r0

					a0 = mem64[mat + rc.Material.emission]
					a1 = mem64[mat + rc.Material.albedo_b]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.thru
					a0 := r0
					a1 = mem64[t0 + 16]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.rad
					a0 := r0
					a1 = mem64[t0 + 16]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.rad
					mem64[t0 + 16] = r0
					break
				end

				// ---- Check Exit-Bounded Woodcock Scattering inside Negative-SDF Medium (SDF-23!) ----
				t0 = mem64[stack + frame.inst_p]
				t1 = mem32[t0 + bvh.RayInstance.flags]
				t1 &= 1
				if t1 ~= 0 then
					// Ray entered scattering SDF! Step slightly inside along ray.D & trace certified exact first exit t_exit!
					addr_stack @a0, frame.hit
					a0 = mem64[a0 + bvh.PtHit.px]
					addr_stack @a1, frame.ray
					a1 = mem64[a1 + bvh.PtRay.dx]
					mem64[stack + frame.atten] = a0
					a0 = a1
					movi @a1, 0x3F60624DD2F1A9FC        // 0.002 step into medium
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.atten]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.sray
					mem64[t0 + bvh.PtRay.ox] = r0

					addr_stack @a0, frame.hit
					a0 = mem64[a0 + bvh.PtHit.py]
					addr_stack @a1, frame.ray
					a1 = mem64[a1 + bvh.PtRay.dy]
					mem64[stack + frame.atten] = a0
					a0 = a1
					movi @a1, 0x3F60624DD2F1A9FC
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.atten]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.sray
					mem64[t0 + bvh.PtRay.oy] = r0

					addr_stack @a0, frame.hit
					a0 = mem64[a0 + bvh.PtHit.pz]
					addr_stack @a1, frame.ray
					a1 = mem64[a1 + bvh.PtRay.dz]
					mem64[stack + frame.atten] = a0
					a0 = a1
					movi @a1, 0x3F60624DD2F1A9FC
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.atten]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.sray
					mem64[t0 + bvh.PtRay.oz] = r0

					addr_stack @a0, frame.ray
					addr_stack @a1, frame.sray
					t0 = mem64[a0 + bvh.PtRay.dx]
					mem64[a1 + bvh.PtRay.dx] = t0
					t0 = mem64[a0 + bvh.PtRay.dy]
					mem64[a1 + bvh.PtRay.dy] = t0
					t0 = mem64[a0 + bvh.PtRay.dz]
					mem64[a1 + bvh.PtRay.dz] = t0

					addr_stack @a0, frame.sray
					a1 = mem64[stack + frame.inst_p]
					movi @a2, 0x4034000000000000        // max 20.0
					invoke bvh.sdf_trace_exit
					mem64[stack + frame.t_exit] = r0

					// Sample free-flight s = -log(max(1 - u, 1e-6)) / sigma_t
					a0 = rng
					invoke rc.rng_next_f64
					a1 = r0
					movi @a0, rc.F64_ONE
					r0 = f64_sub(a0, a1)
					a0 := r0
					movi @a1, 0x3EB0C6F7A0B5ED8D        // 1e-6
					r0 = f64_max(a0, a1)
					a0 := r0
					invoke fm.log
					a0 := r0
					invoke fm.neg
					mem64[stack + frame.s_ff] = r0

					a0 = mem64[stack + frame.inst_p]
					a0 = mem32[a0 + bvh.RayInstance.sigma_t]
					r0 = f32_to_f64(a0)
					a1 = r0
					a0 = mem64[stack + frame.s_ff]
					r0 = f64_div(a0, a1)
					mem64[stack + frame.s_ff] = r0

					// If s_ff < t_exit -> scatter inside medium! Else transmit straight out at t_exit + 0.002!
					a0 := r0
					a1 = mem64[stack + frame.t_exit]
					r0 = f64_cmp_lt(a0, a1)
					if r0 ~= 0 then
						// In-medium isotropic scatter at sray.O + s_ff * sray.D!
						addr_stack @a0, frame.sray
						a0 = mem64[a0 + bvh.PtRay.dx]
						a1 = mem64[stack + frame.s_ff]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.sray
						a0 := r0
						a1 = mem64[t0 + bvh.PtRay.ox]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.ray
						mem64[t0 + bvh.PtRay.ox] = r0

						addr_stack @a0, frame.sray
						a0 = mem64[a0 + bvh.PtRay.dy]
						a1 = mem64[stack + frame.s_ff]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.sray
						a0 := r0
						a1 = mem64[t0 + bvh.PtRay.oy]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.ray
						mem64[t0 + bvh.PtRay.oy] = r0

						addr_stack @a0, frame.sray
						a0 = mem64[a0 + bvh.PtRay.dz]
						a1 = mem64[stack + frame.s_ff]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.sray
						a0 := r0
						a1 = mem64[t0 + bvh.PtRay.oz]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.ray
						mem64[t0 + bvh.PtRay.oz] = r0

						// Tint throughput by medium albedo & scatter toward hemisphere
						addr_stack @t0, frame.thru
						a0 = mem64[t0 + 0]
						a1 = mem64[mat + rc.Material.albedo_r]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.thru
						mem64[t0 + 0] = r0
						a0 = mem64[t0 + 8]
						a1 = mem64[mat + rc.Material.albedo_g]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.thru
						mem64[t0 + 8] = r0
						a0 = mem64[t0 + 16]
						a1 = mem64[mat + rc.Material.albedo_b]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.thru
						mem64[t0 + 16] = r0

						// Isotropic random sphere scatter: cz = 1 - 2*u1, sz = sqrt(max(0, 1 - cz^2)), phi = 2*pi*u2
						a0 = rng
						invoke rc.rng_next_f64
						a0 := r0
						movi @a1, rc.F64_TWO
						r0 = f64_mul(a0, a1)
						a1 = r0
						movi @a0, rc.F64_ONE
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.ray
						mem64[t0 + bvh.PtRay.dz] = r0

						a0 := r0
						a1 = r0
						r0 = f64_mul(a0, a1)
						a1 = r0
						movi @a0, rc.F64_ONE
						r0 = f64_sub(a0, a1)
						a0 := r0
						a1 = 0
						r0 = f64_max(a0, a1)
						a0 := r0
						r0 = f64_sqrt(a0)
						mem64[stack + frame.atten] = r0     // sz

						a0 = rng
						invoke rc.rng_next_f64
						a0 := r0
						movi @a1, rc.F64_TAU
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.pdf] = r0       // phi

						a0 := r0
						invoke fm.cos
						a0 := r0
						a1 = mem64[stack + frame.atten]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ray
						mem64[t0 + bvh.PtRay.dx] = r0

						a0 = mem64[stack + frame.pdf]
						invoke fm.sin
						a0 := r0
						a1 = mem64[stack + frame.atten]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ray
						mem64[t0 + bvh.PtRay.dy] = r0
					else
						// Apply Beer-Lambert transmittance T = exp(-sigma_t * t_exit) to throughput!
						a0 = mem64[stack + frame.inst_p]
						a0 = mem32[a0 + bvh.RayInstance.sigma_t]
						r0 = f32_to_f64(a0)
						a0 := r0
						a1 = mem64[stack + frame.t_exit]
						r0 = f64_mul(a0, a1)
						a0 := r0
						invoke fm.neg
						a0 := r0
						invoke fm.exp
						mem64[stack + frame.atten] = r0

						addr_stack @t0, frame.thru
						a0 = mem64[t0 + 0]
						a1 = mem64[stack + frame.atten]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.thru
						mem64[t0 + 0] = r0
						a0 = mem64[t0 + 8]
						a1 = mem64[stack + frame.atten]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.thru
						mem64[t0 + 8] = r0
						a0 = mem64[t0 + 16]
						a1 = mem64[stack + frame.atten]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.thru
						mem64[t0 + 16] = r0

						// Exit cleanly at sray.O + (t_exit + 0.002) * sray.D!
						a0 = mem64[stack + frame.t_exit]
						movi @a1, 0x3F60624DD2F1A9FC
						r0 = f64_add(a0, a1)
						mem64[stack + frame.t_exit] = r0

						addr_stack @a0, frame.sray
						a0 = mem64[a0 + bvh.PtRay.dx]
						a1 = mem64[stack + frame.t_exit]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.sray
						a0 := r0
						a1 = mem64[t0 + bvh.PtRay.ox]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.ray
						mem64[t0 + bvh.PtRay.ox] = r0

						addr_stack @a0, frame.sray
						a0 = mem64[a0 + bvh.PtRay.dy]
						a1 = mem64[stack + frame.t_exit]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.sray
						a0 := r0
						a1 = mem64[t0 + bvh.PtRay.oy]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.ray
						mem64[t0 + bvh.PtRay.oy] = r0

						addr_stack @a0, frame.sray
						a0 = mem64[a0 + bvh.PtRay.dz]
						a1 = mem64[stack + frame.t_exit]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.sray
						a0 := r0
						a1 = mem64[t0 + bvh.PtRay.oz]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.ray
						mem64[t0 + bvh.PtRay.oz] = r0
					end
					t0 = mem64[stack + frame.bounce]
					t0 += 1
					mem64[stack + frame.bounce] = t0
					t1 = mem64[stack + frame.max_b]
				else
					// ---- Physically-Based Surface: Multi-Light NEE + GGX VNDF / Transmission / Diffuse Bounce ----
					// View vector V = -ray.D
					addr_stack @a0, frame.ray
					a0 = mem64[a0 + bvh.PtRay.dx]
					invoke fm.neg
					addr_stack @t0, frame.v_view
					mem64[t0 + 0] = r0
					addr_stack @a0, frame.ray
					a0 = mem64[a0 + bvh.PtRay.dy]
					invoke fm.neg
					addr_stack @t0, frame.v_view
					mem64[t0 + 8] = r0
					addr_stack @a0, frame.ray
					a0 = mem64[a0 + bvh.PtRay.dz]
					invoke fm.neg
					addr_stack @t0, frame.v_view
					mem64[t0 + 16] = r0

					// 1a. Multi-Light NEE Light 0: Primary Key Area Light
					a0 = rng
					invoke rc.rng_next_f64
					a0 := r0
					movi @a1, rc.F64_HALF
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[cfg + PtConfig.light_radius]
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[cfg + PtConfig.light_pos + 0]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.ldesc
					mem64[t0 + PtLightSample.pos + 0] = r0

					a0 = rng
					invoke rc.rng_next_f64
					a0 := r0
					movi @a1, rc.F64_HALF
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[cfg + PtConfig.light_radius]
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[cfg + PtConfig.light_pos + 8]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.ldesc
					mem64[t0 + PtLightSample.pos + 8] = r0

					t1 = mem64[cfg + PtConfig.light_pos + 16]
					mem64[t0 + PtLightSample.pos + 16] = t1
					t1 = mem64[cfg + PtConfig.light_rgb + 0]
					mem64[t0 + PtLightSample.rgb + 0] = t1
					t1 = mem64[cfg + PtConfig.light_rgb + 8]
					mem64[t0 + PtLightSample.rgb + 8] = t1
					t1 = mem64[cfg + PtConfig.light_rgb + 16]
					mem64[t0 + PtLightSample.rgb + 16] = t1
					t1 = -1
					mem64[t0 + PtLightSample.inst_id] = t1
					t1 = mem64[cfg + PtConfig.comp_flags]
					t1 &= PT_FLAG_SKY
					if t1 ~= 0 then
						a0 = mem64[cfg + PtConfig.light_radius]
						movi @a1, 0x3FD0000000000000        // min 0.25 m for MIS solid-angle PDF
						r0 = f64_max(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.radius] = r0
					else
						t1 = 0
						mem64[t0 + PtLightSample.radius] = t1
					end

					a0 = sc
					a1 = mat
					addr_stack @a2, frame.hit
					addr_stack @a3, frame.v_view
					addr_stack @a4, frame.ldesc
					addr_stack @a5, frame.contrib
					invoke _pt_eval_nee_light

					// rad += thru * contrib
					addr_stack @t0, frame.contrib
					a0 = mem64[t0 + 0]
					addr_stack @t1, frame.thru
					a1 = mem64[t1 + 0]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.rad
					a0 := r0
					a1 = mem64[t0 + 0]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.rad
					mem64[t0 + 0] = r0

					addr_stack @t0, frame.contrib
					a0 = mem64[t0 + 8]
					addr_stack @t1, frame.thru
					a1 = mem64[t1 + 8]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.rad
					a0 := r0
					a1 = mem64[t0 + 8]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.rad
					mem64[t0 + 8] = r0

					addr_stack @t0, frame.contrib
					a0 = mem64[t0 + 16]
					addr_stack @t1, frame.thru
					a1 = mem64[t1 + 16]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.rad
					a0 := r0
					a1 = mem64[t0 + 16]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.rad
					mem64[t0 + 16] = r0

					// 1b. Multi-Light NEE Light 1: Optional Cool Studio Fill/Rim Light (when PT_FLAG_STUDIO_FILL is set)
					t0 = mem64[cfg + PtConfig.comp_flags]
					t0 &= PT_FLAG_STUDIO_FILL
					if t0 ~= 0 then
						a0 = mem64[cfg + PtConfig.light_pos + 0]
						movi @a1, 0xBFE999999999999A        // -0.8
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.pos + 0] = r0

						a0 = mem64[cfg + PtConfig.light_pos + 8]
						movi @a1, rc.F64_HALF               // 0.5
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.pos + 8] = r0

						a0 = mem64[cfg + PtConfig.light_pos + 16]
						movi @a1, 0x3FE4CCCCCCCCCCCD        // 0.65
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.pos + 16] = r0

						a0 = mem64[cfg + PtConfig.light_rgb + 0]
						movi @a1, 0x3FCC28F5C28F5C29        // 0.22
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.rgb + 0] = r0

						a0 = mem64[cfg + PtConfig.light_rgb + 8]
						movi @a1, 0x3FD0000000000000        // 0.25
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.rgb + 8] = r0

						a0 = mem64[cfg + PtConfig.light_rgb + 16]
						movi @a1, 0x3FD3333333333333        // 0.30
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.rgb + 16] = r0

						t1 = -1
						mem64[t0 + PtLightSample.inst_id] = t1
						t1 = mem64[cfg + PtConfig.comp_flags]
						t1 &= PT_FLAG_SKY
						if t1 ~= 0 then
							a0 = mem64[cfg + PtConfig.light_radius]
							movi @a1, 0x3FD0000000000000    // min 0.25 m for MIS solid-angle PDF
							r0 = f64_max(a0, a1)
							addr_stack @t0, frame.ldesc
							mem64[t0 + PtLightSample.radius] = r0
						else
							t1 = 0
							mem64[t0 + PtLightSample.radius] = t1
						end

						a0 = sc
						a1 = mat
						addr_stack @a2, frame.hit
						addr_stack @a3, frame.v_view
						addr_stack @a4, frame.ldesc
						addr_stack @a5, frame.contrib
						invoke _pt_eval_nee_light

						addr_stack @t0, frame.contrib
						a0 = mem64[t0 + 0]
						addr_stack @t1, frame.thru
						a1 = mem64[t1 + 0]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.rad
						a0 := r0
						a1 = mem64[t0 + 0]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.rad
						mem64[t0 + 0] = r0

						addr_stack @t0, frame.contrib
						a0 = mem64[t0 + 8]
						addr_stack @t1, frame.thru
						a1 = mem64[t1 + 8]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.rad
						a0 := r0
						a1 = mem64[t0 + 8]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.rad
						mem64[t0 + 8] = r0

						addr_stack @t0, frame.contrib
						a0 = mem64[t0 + 16]
						addr_stack @t1, frame.thru
						a1 = mem64[t1 + 16]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.rad
						a0 := r0
						a1 = mem64[t0 + 16]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.rad
						mem64[t0 + 16] = r0
					end

					// 1c. Multi-Light NEE Light 2: Uniform Reservoir Selection Over Emissive Scene Instances!
					t0 = 0
					mem64[stack + frame.em_cnt] = t0
					mem64[stack + frame.em_i] = t0
					t1 = mem32[sc + bvh.PtScene.inst_count]
					while t0 <u t1 do
						a0 = sc
						a1 = t0
						invoke bvh.inst_ptr
						a0 = mem32[r0 + bvh.RayInstance.mat_id]
						a1 = mem32[cfg + PtConfig.mat_count]
						if a0 >=u a1 then
							a0 = 0
						end
						a0 <<= 6
						a1 = mem64[cfg + PtConfig.mats_ptr]
						a0 += a1
						a0 = mem64[a0 + rc.Material.emission]
						if a0 ~= 0 then
							a1 = 0
							r0 = f64_cmp_lt(a1, a0)
							if r0 ~= 0 then
								t0 = mem64[stack + frame.em_cnt]
								t0 += 1
								mem64[stack + frame.em_cnt] = t0
								if t0 == 1 then
									t0 = mem64[stack + frame.em_i]
									mem64[stack + frame.em_pick] = t0
								else
									// Reservoir sampling: accept with probability 1 / em_cnt
									a0 = t0
									r0 = i64_to_f64(a0)
									mem64[stack + frame.atten] = r0
									a0 = rng
									invoke rc.rng_next_f64
									a0 := r0
									a1 = mem64[stack + frame.atten]
									r0 = f64_mul(a0, a1)
									a0 := r0
									movi @a1, rc.F64_ONE
									r0 = f64_cmp_lt(a0, a1)
									if r0 ~= 0 then
										t0 = mem64[stack + frame.em_i]
										mem64[stack + frame.em_pick] = t0
									end
								end
							end
						end
						t0 = mem64[stack + frame.em_i]
						t0 += 1
						mem64[stack + frame.em_i] = t0
						t1 = mem32[sc + bvh.PtScene.inst_count]
					end

					t0 = mem64[stack + frame.em_cnt]
					if t0 >u 0 then
						// Sample random point inside picked emissive instance's world AABB!
						a0 = sc
						a1 = mem64[stack + frame.em_pick]
						invoke bvh.inst_ptr
						mem64[stack + frame.em_i] = r0      // stash emissive *RayInstance

						a0 = rng
						invoke rc.rng_next_f64
						mem64[stack + frame.atten] = r0
						t0 = mem64[stack + frame.em_i]
						a0 = mem32[t0 + bvh.RayInstance.bmin_x]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.pdf] = r0
						t0 = mem64[stack + frame.em_i]
						a0 = mem32[t0 + bvh.RayInstance.bmax_x]
						r0 = f32_to_f64(a0)
						a1 = r0
						a0 = mem64[stack + frame.pdf]
						a2 = mem64[stack + frame.atten]
						invoke fm.lerp
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.pos + 0] = r0

						a0 = rng
						invoke rc.rng_next_f64
						mem64[stack + frame.atten] = r0
						t0 = mem64[stack + frame.em_i]
						a0 = mem32[t0 + bvh.RayInstance.bmin_y]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.pdf] = r0
						t0 = mem64[stack + frame.em_i]
						a0 = mem32[t0 + bvh.RayInstance.bmax_y]
						r0 = f32_to_f64(a0)
						a1 = r0
						a0 = mem64[stack + frame.pdf]
						a2 = mem64[stack + frame.atten]
						invoke fm.lerp
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.pos + 8] = r0

						a0 = rng
						invoke rc.rng_next_f64
						mem64[stack + frame.atten] = r0
						t0 = mem64[stack + frame.em_i]
						a0 = mem32[t0 + bvh.RayInstance.bmin_z]
						r0 = f32_to_f64(a0)
						mem64[stack + frame.pdf] = r0
						t0 = mem64[stack + frame.em_i]
						a0 = mem32[t0 + bvh.RayInstance.bmax_z]
						r0 = f32_to_f64(a0)
						a1 = r0
						a0 = mem64[stack + frame.pdf]
						a2 = mem64[stack + frame.atten]
						invoke fm.lerp
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.pos + 16] = r0

						// Light RGB = em_mat.emission * em_mat.albedo * em_cnt
						a0 = mem64[stack + frame.em_cnt]
						r0 = i64_to_f64(a0)
						mem64[stack + frame.atten] = r0

						t0 = mem64[stack + frame.em_i]
						a0 = mem32[t0 + bvh.RayInstance.mat_id]
						a1 = mem32[cfg + PtConfig.mat_count]
						if a0 >=u a1 then
							a0 = 0
						end
						a0 <<= 6
						a1 = mem64[cfg + PtConfig.mats_ptr]
						a0 += a1
						mem64[stack + frame.em_i] = a0      // emissive *rc.Material

						a0 = mem64[a0 + rc.Material.emission]
						a1 = mem64[stack + frame.atten]
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.atten] = r0     // emission * em_cnt

						t1 = mem64[stack + frame.em_i]
						a0 = mem64[t1 + rc.Material.albedo_r]
						a1 = mem64[stack + frame.atten]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.rgb + 0] = r0

						t1 = mem64[stack + frame.em_i]
						a0 = mem64[t1 + rc.Material.albedo_g]
						a1 = mem64[stack + frame.atten]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.rgb + 8] = r0

						t1 = mem64[stack + frame.em_i]
						a0 = mem64[t1 + rc.Material.albedo_b]
						a1 = mem64[stack + frame.atten]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.ldesc
						mem64[t0 + PtLightSample.rgb + 16] = r0

						t1 = mem64[stack + frame.em_pick]
						mem64[t0 + PtLightSample.inst_id] = t1
						t1 = mem64[cfg + PtConfig.comp_flags]
						t1 &= PT_FLAG_SKY
						if t1 ~= 0 then
							movi @t1, rc.F64_HALF           // 0.5 m effective radius for MIS
						else
							t1 = 0
						end
						mem64[t0 + PtLightSample.radius] = t1

						a0 = sc
						a1 = mat
						addr_stack @a2, frame.hit
						addr_stack @a3, frame.v_view
						addr_stack @a4, frame.ldesc
						addr_stack @a5, frame.contrib
						invoke _pt_eval_nee_light

						addr_stack @t0, frame.contrib
						a0 = mem64[t0 + 0]
						addr_stack @t1, frame.thru
						a1 = mem64[t1 + 0]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.rad
						a0 := r0
						a1 = mem64[t0 + 0]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.rad
						mem64[t0 + 0] = r0

						addr_stack @t0, frame.contrib
						a0 = mem64[t0 + 8]
						addr_stack @t1, frame.thru
						a1 = mem64[t1 + 8]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.rad
						a0 := r0
						a1 = mem64[t0 + 8]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.rad
						mem64[t0 + 8] = r0

						addr_stack @t0, frame.contrib
						a0 = mem64[t0 + 16]
						addr_stack @t1, frame.thru
						a1 = mem64[t1 + 16]
						r0 = f64_mul(a0, a1)
						addr_stack @t0, frame.rad
						a0 := r0
						a1 = mem64[t0 + 16]
						r0 = f64_add(a0, a1)
						addr_stack @t0, frame.rad
						mem64[t0 + 16] = r0
					end

					// 2. Indirect Bounce: Physically-Based GGX VNDF Specular / Dielectric Transmission / Lambertian Diffuse!
					a0 = mat
					addr_stack @a1, frame.hit
					addr_stack @a2, frame.ray
					a3 = rng
					addr_stack @a4, frame.thru
					a5 = mem64[stack + frame.fface]
					invoke _pt_sample_bounce
					if r0 == 0 then
						break
					end

					// Mark seen_diff = 1 after any diffuse/rough bounce for Filter Glossy regularization
					t0 = mem64[cfg + PtConfig.comp_flags]
					t0 &= PT_FLAG_SKY
					if t0 ~= 0 then
						t1 = mem64[stack + frame.seen_diff]
						if t1 == 0 then
							a0 = mem64[mat + rc.Material.transmission]
							a1 = 0
							r0 = f64_cmp_lt(a1, a0)
							if r0 == 0 then
								a0 = mem64[mat + rc.Material.metallic]
								movi @a1, rc.F64_HALF
								r0 = f64_cmp_lt(a0, a1)
								if r0 ~= 0 then
									t0 = 1
									mem64[stack + frame.seen_diff] = t0
								else
									a0 = mem64[mat + rc.Material.roughness]
									movi @a1, 0x3FD3333333333333    // 0.30
									r0 = f64_cmp_lt(a1, a0)
									if r0 ~= 0 then
										t0 = 1
										mem64[stack + frame.seen_diff] = t0
									end
								end
							end
						end
					end

					// Russian Roulette termination after bounce >= 2: p = clamp(max(thr_r, thr_g, thr_b), 0.1, 0.95)
					t0 = mem64[stack + frame.bounce]
					if t0 >=u 2 then
						addr_stack @t0, frame.thru
						a0 = mem64[t0 + 0]
						a1 = mem64[t0 + 8]
						r0 = f64_max(a0, a1)
						addr_stack @t0, frame.thru
						a0 := r0
						a1 = mem64[t0 + 16]
						r0 = f64_max(a0, a1)
						a0 := r0
						movi @a1, 0x3FB999999999999A        // 0.1
						r0 = f64_max(a0, a1)
						a0 := r0
						movi @a1, 0x3FEE666666666666        // 0.95
						r0 = f64_min(a0, a1)
						mem64[stack + frame.atten] = r0     // survival prob p

						a0 = rng
						invoke rc.rng_next_f64
						a0 := r0
						a1 = mem64[stack + frame.atten]
						r0 = f64_cmp_lt(a1, a0)
						if r0 ~= 0 then
							break
						end

						// Rescale surviving path throughput by 1/p
						addr_stack @t0, frame.thru
						a0 = mem64[t0 + 0]
						a1 = mem64[stack + frame.atten]
						r0 = f64_div(a0, a1)
						addr_stack @t0, frame.thru
						mem64[t0 + 0] = r0
						a0 = mem64[t0 + 8]
						a1 = mem64[stack + frame.atten]
						r0 = f64_div(a0, a1)
						addr_stack @t0, frame.thru
						mem64[t0 + 8] = r0
						a0 = mem64[t0 + 16]
						a1 = mem64[stack + frame.atten]
						r0 = f64_div(a0, a1)
						addr_stack @t0, frame.thru
						mem64[t0 + 16] = r0
					end

					t0 = mem64[stack + frame.bounce]
					t0 += 1
					mem64[stack + frame.bounce] = t0
					t1 = mem64[stack + frame.max_b]
				end
			end

			// Write accumulated radiance to out_rgb
			a0 = mem64[stack + frame.outp]
			addr_stack @a1, frame.rad
			t0 = mem64[a1 + 0]
			mem64[a0 + 0] = t0
			t0 = mem64[a1 + 8]
			mem64[a0 + 8] = t0
			t0 = mem64[a1 + 16]
			mem64[a0 + 16] = t0
		end
		ret
	end

// ---- Progressive Tile-Based Path Tracing Accumulation Buffer ----

// pt_accum_init(arg0=*PtAccum, arg1=width, arg2=height) -> ret0=REGI_OK|err
align 4
accum_init:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(sz: u64), align 16
			let acc @ abi.s0, w @ abi.s1, h @ abi.s2
			acc = a0
			w = a1
			h = a2

			a0 = acc
			a1 = PtAccum.SIZE
			invoke smem.zero

			mem32[acc + PtAccum.width] = w:32
			mem32[acc + PtAccum.height] = h:32

			// Guard against zero dimensions or w*h*56 u64 overflow before mmap allocation
			if w == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif h == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				a0 = w
				a0 *= h
				movi @t0, 0x0249249249249249
				if a0 >u t0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					// Single mmap for beauty(12) + albedo(12) + normal(12) + tmp(12) + depth(4) + rgba(4) = 56 B/pix
					a1 = 56
					a0 *= a1
					a0 += 4095
					movi @t0, 0xFFFFFFFFFFFFF000
					a0 &= t0
					if a0 == 0 then
						a0 = 4096
					end
					mem64[stack + frame.sz] = a0
					invoke vm.alloc_rw
					if r0 == 0 then
						r0 = abi0.REGI_ERR_OOM
					else
						mem64[acc + PtAccum.buf_base] = r0
						a2 = r0
						t0 = mem64[stack + frame.sz]
						mem64[acc + PtAccum.buf_sz] = t0

						a0 = w
						a0 *= h
						t0 = a0
						a1 = 12
						t0 *= a1                    // rgb_bytes = npix * 12

						mem64[acc + PtAccum.beauty_ptr] = a2
						a2 += t0
						mem64[acc + PtAccum.albedo_ptr] = a2
						a2 += t0
						mem64[acc + PtAccum.normal_ptr] = a2
						a2 += t0
						mem64[acc + PtAccum.tmp_ptr] = a2
						a2 += t0
						mem64[acc + PtAccum.depth_ptr] = a2
						t1 = a0
						t1 <<= 2
						a2 += t1
						mem64[acc + PtAccum.rgba_ptr] = a2
						r0 = abi0.REGI_OK
					end
				end
			end
		end
		ret
	end

// pt_accum_reset(arg0=*PtAccum)
align 4
accum_reset:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, align 16
			let acc @ abi.s0
			acc = a0
			t0 = 0
			mem32[acc + PtAccum.sample_count] = t0:32
			a0 = mem64[acc + PtAccum.buf_base]
			a1 = mem64[acc + PtAccum.buf_sz]
			if a0 ~= 0 then
				if a1 ~= 0 then
					invoke smem.zero
				end
			end
		end
		ret
	end

// pt_accum_destroy(arg0=*PtAccum)
align 4
accum_destroy:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, abi.s0, align 16
			let acc @ abi.s0
			acc = a0
			a0 = mem64[acc + PtAccum.buf_base]
			a1 = mem64[acc + PtAccum.buf_sz]
			if a0 ~= 0 then
				if a1 ~= 0 then
					invoke vm.free
				end
			end
			a0 = acc
			a1 = PtAccum.SIZE
			invoke smem.zero
		end
		ret
	end

// pt_trace_tile_pass(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*PtAccum, arg3=sample_idx, arg4=x0|(y0<<32), arg5=x1|(y1<<32))
// Traces 1 sample (sample_idx) across tile [x0..x1) x [y0..y1), incrementally updates running-average HDR beauty
// (writing primary AOVs on sample_idx == 0), and immediately tonemaps [x0..x1) x [y0..y1) into accum.rgba_ptr!
align 4
trace_tile_pass:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rng: u8[16], ray: u8[48], fwd: u8[24], right: u8[24], up: u8[24], srgb: u8[24], aov_s: u8[64], sidx: u64, x0: u64, y0: u64, x1: u64, y1: u64, w: u64, h: u64, fw: u64, fh: u64, aspect: u64, w_new: u64, y: u64, x: u64, ndc_x: u64, ndc_y: u64, idx: u64, br: u64, bg: u64, bb: u64), align 16
			let sc @ abi.s0, cfg @ abi.s1, acc @ abi.s2, k @ abi.s3
			sc = a0
			cfg = a1
			acc = a2
			mem64[stack + frame.sidx] = a3

			t0 = mem32[acc + PtAccum.width]
			mem64[stack + frame.w] = t0
			t1 = mem32[acc + PtAccum.height]
			mem64[stack + frame.h] = t1

			// Unpack x0, y0, x1, y1 and clamp to [0..w], [0..h]
			t0 = a4
			movi @t1, 0xFFFFFFFF
			t0 &= t1
			mem64[stack + frame.x0] = t0
			t0 = a4
			t0 >>= 32
			mem64[stack + frame.y0] = t0

			t0 = a5
			t0 &= t1
			a0 = mem64[stack + frame.w]
			if t0 == 0 then
				t0 = a0
			elseif t0 >u a0 then
				t0 = a0
			end
			mem64[stack + frame.x1] = t0

			t0 = a5
			t0 >>= 32
			a0 = mem64[stack + frame.h]
			if t0 == 0 then
				t0 = a0
			elseif t0 >u a0 then
				t0 = a0
			end
			mem64[stack + frame.y1] = t0

			// Precompute camera orthonormal basis (fwd, right, up)
			a0 = mem64[cfg + PtConfig.cam_target + 0]
			a1 = mem64[cfg + PtConfig.cam_pos + 0]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.fwd
			mem64[t0 + 0] = r0
			a0 = mem64[cfg + PtConfig.cam_target + 8]
			a1 = mem64[cfg + PtConfig.cam_pos + 8]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.fwd
			mem64[t0 + 8] = r0
			a0 = mem64[cfg + PtConfig.cam_target + 16]
			a1 = mem64[cfg + PtConfig.cam_pos + 16]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.fwd
			mem64[t0 + 16] = r0
			addr_stack @a0, frame.fwd
			addr_stack @a1, frame.fwd
			invoke fm.vec3_norm

			// Avoid gimbal lock for near-vertical cameras (|fwd.z| > 0.999 -> use world +Y as up)
			addr_stack @t0, frame.fwd
			a0 = mem64[t0 + 16]
			invoke fm.abs
			a0 := r0
			movi @a1, 0x3FEFF7CED916872B            // 0.999
			r0 = f64_cmp_lt(a1, a0)
			addr_stack @t0, frame.up
			if r0 ~= 0 then
				a0 = 0
				mem64[t0 + 0] = a0
				movi @a1, rc.F64_ONE
				mem64[t0 + 8] = a1
				mem64[t0 + 16] = a0
			else
				a0 = 0
				mem64[t0 + 0] = a0
				mem64[t0 + 8] = a0
				movi @a0, rc.F64_ONE
				mem64[t0 + 16] = a0
			end
			addr_stack @a0, frame.fwd
			addr_stack @a1, frame.up
			addr_stack @a2, frame.right
			invoke fm.vec3_cross
			addr_stack @a0, frame.right
			addr_stack @a1, frame.right
			invoke fm.vec3_norm
			addr_stack @a0, frame.right
			addr_stack @a1, frame.fwd
			addr_stack @a2, frame.up
			invoke fm.vec3_cross

			a0 = mem64[stack + frame.w]
			r0 = i64_to_f64(a0)
			mem64[stack + frame.fw] = r0
			a0 = mem64[stack + frame.h]
			r0 = i64_to_f64(a0)
			mem64[stack + frame.fh] = r0
			a1 = r0
			a0 = mem64[stack + frame.fw]
			r0 = f64_div(a0, a1)
			mem64[stack + frame.aspect] = r0

			// Running-average weight w_new = 1.0 / (sample_idx + 1)
			a0 = mem64[stack + frame.sidx]
			a0 += 1
			r0 = i64_to_f64(a0)
			a1 = r0
			movi @a0, rc.F64_ONE
			r0 = f64_div(a0, a1)
			mem64[stack + frame.w_new] = r0

			// Tile loop: y in [y0..y1), x in [x0..x1)
			t0 = mem64[stack + frame.y0]
			mem64[stack + frame.y] = t0
			t1 = mem64[stack + frame.y1]
			while t0 <u t1 do
				t0 = mem64[stack + frame.x0]
				mem64[stack + frame.x] = t0
				t1 = mem64[stack + frame.x1]
				while t0 <u t1 do
					a0 = mem64[stack + frame.y]
					a1 = mem64[stack + frame.w]
					a0 *= a1
					a1 = mem64[stack + frame.x]
					a0 += a1
					mem64[stack + frame.idx] = a0

					// Seed deterministic per-(pixel, sample_idx) PRNG
					a1 = a0
					a2 = mem64[stack + frame.sidx]
					movi @t0, 0x9E3779B9
					a2 *= t0
					a1 ^= a2
					a2 = mem64[cfg + PtConfig.seed]
					a2 += 1337
					t0 = mem64[stack + frame.sidx]
					a2 += t0
					addr_stack @a0, frame.rng
					invoke rc.rng_seed

					// Jittered primary ray
					addr_stack @a0, frame.rng
					invoke rc.rng_next_f64
					mem64[stack + frame.ndc_x] = r0
					a0 = mem64[stack + frame.x]
					r0 = i64_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.ndc_x]
					r0 = f64_add(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.fw]
					r0 = f64_div(a0, a1)
					a0 := r0
					movi @a1, rc.F64_TWO
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, rc.F64_ONE
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.aspect]
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[cfg + PtConfig.cam_tan_half]
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.ndc_x] = r0

					addr_stack @a0, frame.rng
					invoke rc.rng_next_f64
					mem64[stack + frame.ndc_y] = r0
					a0 = mem64[stack + frame.y]
					r0 = i64_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.ndc_y]
					r0 = f64_add(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.fh]
					r0 = f64_div(a0, a1)
					a0 := r0
					movi @a1, rc.F64_TWO
					r0 = f64_mul(a0, a1)
					a1 = r0
					movi @a0, rc.F64_ONE
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[cfg + PtConfig.cam_tan_half]
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.ndc_y] = r0

					addr_stack @a0, frame.ray
					t0 = mem64[cfg + PtConfig.cam_pos + 0]
					mem64[a0 + bvh.PtRay.ox] = t0
					t0 = mem64[cfg + PtConfig.cam_pos + 8]
					mem64[a0 + bvh.PtRay.oy] = t0
					t0 = mem64[cfg + PtConfig.cam_pos + 16]
					mem64[a0 + bvh.PtRay.oz] = t0

					// dx, dy, dz
					addr_stack @t0, frame.right
					a0 = mem64[t0 + 0]
					a1 = mem64[stack + frame.ndc_x]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.fwd
					a0 := r0
					a1 = mem64[t0 + 0]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.ray
					mem64[t0 + bvh.PtRay.dx] = r0
					addr_stack @t0, frame.up
					a0 = mem64[t0 + 0]
					a1 = mem64[stack + frame.ndc_y]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.ray
					a0 := r0
					a1 = mem64[t0 + bvh.PtRay.dx]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.ray
					mem64[t0 + bvh.PtRay.dx] = r0

					addr_stack @t0, frame.right
					a0 = mem64[t0 + 8]
					a1 = mem64[stack + frame.ndc_x]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.fwd
					a0 := r0
					a1 = mem64[t0 + 8]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.ray
					mem64[t0 + bvh.PtRay.dy] = r0
					addr_stack @t0, frame.up
					a0 = mem64[t0 + 8]
					a1 = mem64[stack + frame.ndc_y]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.ray
					a0 := r0
					a1 = mem64[t0 + bvh.PtRay.dy]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.ray
					mem64[t0 + bvh.PtRay.dy] = r0

					addr_stack @t0, frame.right
					a0 = mem64[t0 + 16]
					a1 = mem64[stack + frame.ndc_x]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.fwd
					a0 := r0
					a1 = mem64[t0 + 16]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.ray
					mem64[t0 + bvh.PtRay.dz] = r0
					addr_stack @t0, frame.up
					a0 = mem64[t0 + 16]
					a1 = mem64[stack + frame.ndc_y]
					r0 = f64_mul(a0, a1)
					addr_stack @t0, frame.ray
					a0 := r0
					a1 = mem64[t0 + bvh.PtRay.dz]
					r0 = f64_add(a0, a1)
					addr_stack @t0, frame.ray
					mem64[t0 + bvh.PtRay.dz] = r0

					addr_stack @a0, frame.ray
					a0 += bvh.PtRay.dx
					a1 = a0
					invoke fm.vec3_norm

					// Trace 1 sample (write AOVs when sample_idx == 0)
					a0 = sc
					a1 = cfg
					addr_stack @a2, frame.ray
					addr_stack @a3, frame.rng
					addr_stack @a4, frame.srgb
					t0 = mem64[stack + frame.sidx]
					if t0 == 0 then
						addr_stack @a5, frame.aov_s
					else
						a5 = 0
					end
					invoke _pt_trace_sample

					// Running-average update of accum.beauty_ptr[idx]
					k = mem64[stack + frame.idx]
					a0 = 12
					k *= a0

					t0 = mem64[stack + frame.sidx]
					if t0 == 0 then
						addr_stack @t0, frame.srgb
						a0 = mem64[t0 + 0]
						mem64[stack + frame.br] = a0
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.beauty_ptr]
						mem32[t1 + k] = r0:32

						addr_stack @t0, frame.srgb
						a0 = mem64[t0 + 8]
						mem64[stack + frame.bg] = a0
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.beauty_ptr]
						a1 = k
						a1 += 4
						mem32[t1 + a1] = r0:32

						addr_stack @t0, frame.srgb
						a0 = mem64[t0 + 16]
						mem64[stack + frame.bb] = a0
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.beauty_ptr]
						a1 = k
						a1 += 8
						mem32[t1 + a1] = r0:32

						// Store primary AOVs (albedo, normal, depth)
						addr_stack @a0, frame.aov_s
						a0 = mem64[a0 + 0]
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.albedo_ptr]
						mem32[t1 + k] = r0:32
						addr_stack @a0, frame.aov_s
						a0 = mem64[a0 + 8]
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.albedo_ptr]
						a1 = k
						a1 += 4
						mem32[t1 + a1] = r0:32
						addr_stack @a0, frame.aov_s
						a0 = mem64[a0 + 16]
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.albedo_ptr]
						a1 = k
						a1 += 8
						mem32[t1 + a1] = r0:32

						addr_stack @a0, frame.aov_s
						a0 = mem64[a0 + 24]
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.normal_ptr]
						mem32[t1 + k] = r0:32
						addr_stack @a0, frame.aov_s
						a0 = mem64[a0 + 32]
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.normal_ptr]
						a1 = k
						a1 += 4
						mem32[t1 + a1] = r0:32
						addr_stack @a0, frame.aov_s
						a0 = mem64[a0 + 40]
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.normal_ptr]
						a1 = k
						a1 += 8
						mem32[t1 + a1] = r0:32

						addr_stack @a0, frame.aov_s
						a0 = mem64[a0 + 48]
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.depth_ptr]
						a1 = mem64[stack + frame.idx]
						a1 <<= 2
						mem32[t1 + a1] = r0:32
					else
						// Incremental Welford running average: new = lerp(old, srgb, w_new)
						t1 = mem64[acc + PtAccum.beauty_ptr]
						a0 = mem32[t1 + k]
						r0 = f32_to_f64(a0)
						a0 := r0
						addr_stack @t0, frame.srgb
						a1 = mem64[t0 + 0]
						a2 = mem64[stack + frame.w_new]
						invoke fm.lerp
						mem64[stack + frame.br] = r0
						a0 := r0
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.beauty_ptr]
						mem32[t1 + k] = r0:32

						t1 = mem64[acc + PtAccum.beauty_ptr]
						a1 = k
						a1 += 4
						a0 = mem32[t1 + a1]
						r0 = f32_to_f64(a0)
						a0 := r0
						addr_stack @t0, frame.srgb
						a1 = mem64[t0 + 8]
						a2 = mem64[stack + frame.w_new]
						invoke fm.lerp
						mem64[stack + frame.bg] = r0
						a0 := r0
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.beauty_ptr]
						a1 = k
						a1 += 4
						mem32[t1 + a1] = r0:32

						t1 = mem64[acc + PtAccum.beauty_ptr]
						a1 = k
						a1 += 8
						a0 = mem32[t1 + a1]
						r0 = f32_to_f64(a0)
						a0 := r0
						addr_stack @t0, frame.srgb
						a1 = mem64[t0 + 16]
						a2 = mem64[stack + frame.w_new]
						invoke fm.lerp
						mem64[stack + frame.bb] = r0
						a0 := r0
						r0 = f64_to_f32(a0)
						t1 = mem64[acc + PtAccum.beauty_ptr]
						a1 = k
						a1 += 8
						mem32[t1 + a1] = r0:32
					end

					t0 = mem64[stack + frame.x]
					t0 += 1
					mem64[stack + frame.x] = t0
					t1 = mem64[stack + frame.x1]
				end
				t0 = mem64[stack + frame.y]
				t0 += 1
				mem64[stack + frame.y] = t0
				t1 = mem64[stack + frame.y1]
			end

			// Fast row-range tonemap of this tile only on the final sample, and only when the
			// final rgba_ptr will not be regenerated by denoise/HDR-post re-tonemapping.
			t0 = mem64[stack + frame.sidx]
			t0 += 1
			t1 = mem32[cfg + PtConfig.spp]
			if t1 == 0 then
				t1 = 4
			end
			if t0 >=u t1 then
				t1 = mem32[cfg + PtConfig.denoise_passes]
				if t1 == 0 then
					t1 = mem64[cfg + PtConfig.comp_flags]
					t1 &= (PT_FLAG_FIREFLY | PT_FLAG_BLOOM | PT_FLAG_LENS)
					if t1 == 0 then
						t1 = mem64[cfg + PtConfig.comp_flags]
						t1 >>= PT_TONE_SHIFT
						t1 &= 0xFF
						a0 = mem64[acc + PtAccum.beauty_ptr]
						a1 = mem64[acc + PtAccum.rgba_ptr]
						a2 = mem32[acc + PtAccum.width]
						a3 = mem64[stack + frame.y0]
						a4 = mem64[stack + frame.y1]
						a5 = t1
						invoke pt_fast.pt_fast_tonemap_rows
					end
				end
			end

			// Lock-free atomic max-update of acc.sample_count (safe across concurrent strip workers)
			t0 = mem64[stack + frame.sidx]
			t0 += 1
			mem64[stack + frame.x] = t0
			t1 = 1
			while t1 ~= 0 do
				a0 = acc
				a0 += PtAccum.sample_count
				invoke atom.load_acquire_u32
				t0 = mem64[stack + frame.x]
				if r0 >=u t0 then
					break
				end
				a1 = r0
				a0 = acc
				a0 += PtAccum.sample_count
				a2 = t0
				invoke atom.compare_exchange_u32
				if r1 ~= 0 then
					break
				end
				t1 = 1
			end
		end
		ret
	end

// ---- Multi-Threaded Dynamic Row-Stealing Path Tracer Workers ----
// _pt_mt_worker(arg0=*PtMtJob)
align 4
_pt_mt_worker:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(y0: u64, y1: u64, s: u64), align 16
			let job @ abi.s0, w_v @ abi.s1, h_v @ abi.s2, spp_v @ abi.s3
			job = a0
			w_v = mem32[job + PtMtJob.w]
			h_v = mem32[job + PtMtJob.h]
			spp_v = mem32[job + PtMtJob.spp]

			t1 = 1
			while t1 ~= 0 do
				a0 = mem64[job + PtMtJob.cancel_ptr]
				if a0 ~= 0 then
					invoke atom.load_acquire_u32
					if r0 ~= 0 then
						break
					end
				end

				a0 = job
				a0 += PtMtJob.next_row
				a1 = mem32[job + PtMtJob.strip_h]
				invoke atom.fetch_add_u32
				if r0 >=u h_v then
					break
				end
				mem64[stack + frame.y0] = r0
				t0 = mem32[job + PtMtJob.strip_h]
				r0 += t0
				if r0 >u h_v then
					r0 = h_v
				end
				mem64[stack + frame.y1] = r0

				// Fast pure-tri-mesh inlined register-allocated strip path tracer (0 invokes per ray/bounce!)
				a0 = mem64[job + PtMtJob.sc]
				a1 = mem64[job + PtMtJob.cfg]
				a2 = mem64[job + PtMtJob.acc]
				a3 = mem64[stack + frame.y0]
				a4 = mem64[stack + frame.y1]
				a5 = spp_v
				invoke pt_fast.pt_fast_trace_strip
				if r0 == 1 then
					// Fast strip already accumulated beauty, wrote AOVs, and traces ALL spp samples; update sample_count atomically
					t1 = 1
					while t1 ~= 0 do
						a0 = mem64[job + PtMtJob.acc]
						a0 += PtAccum.sample_count
						invoke atom.load_acquire_u32
						if r0 >=u spp_v then
							break
						end
						a1 = r0
						a0 = mem64[job + PtMtJob.acc]
						a0 += PtAccum.sample_count
						a2 = spp_v
						invoke atom.compare_exchange_u32
						if r1 ~= 0 then
							break
						end
						t1 = 1
					end
					// Single-pass tonemap when denoise_passes == 0 and no HDR post flags (matching trace_tile_pass final sample)
					a0 = mem64[job + PtMtJob.cfg]
					t0 = mem32[a0 + PtConfig.denoise_passes]
					if t0 == 0 then
						t1 = mem64[a0 + PtConfig.comp_flags]
						t1 &= (PT_FLAG_FIREFLY | PT_FLAG_BLOOM | PT_FLAG_LENS)
						if t1 == 0 then
							t1 = mem64[a0 + PtConfig.comp_flags]
							t1 >>= PT_TONE_SHIFT
							t1 &= 0xFF
							t0 = mem64[job + PtMtJob.acc]
							a0 = mem64[t0 + PtAccum.beauty_ptr]
							a1 = mem64[t0 + PtAccum.rgba_ptr]
							a2 = mem32[t0 + PtAccum.width]
							a3 = mem64[stack + frame.y0]
							a4 = mem64[stack + frame.y1]
							a5 = t1
							invoke pt_fast.pt_fast_tonemap_rows
						end
					end
				else
					t0 = 0
					mem64[stack + frame.s] = t0
					while t0 <u spp_v do
						a0 = mem64[job + PtMtJob.sc]
						a1 = mem64[job + PtMtJob.cfg]
						a2 = mem64[job + PtMtJob.acc]
						a3 = t0
						a4 = mem64[stack + frame.y0]
						a4 <<= 32
						a5 = mem64[stack + frame.y1]
						a5 <<= 32
						a5 |= w_v
						invoke trace_tile_pass

						t0 = mem64[stack + frame.s]
						t0 += 1
						mem64[stack + frame.s] = t0
					end
				end
				t1 = 1
			end
		end
		ret
	end

// _pt_mt_trace_all(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*PtAccum, arg3=spp)
// Dispatches dynamic row-stealing strips across all online CPU cores (zero artificial thread cap;
// bit-exact identical output to single-threaded because every (pixel, sample) PRNG is deterministic!).
align 4
_pt_mt_trace_all:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(job: u8[64], n_extra: u64, spawned: u64, ctid_sz: u64, slab_p: u64, slab_sz: u64, wi: u64), align 16
			let jobp @ abi.s0, sc @ abi.s1, cfg @ abi.s2, acc @ abi.s3
			sc = a0
			cfg = a1
			acc = a2
			addr_stack @jobp, frame.job

			mem64[jobp + PtMtJob.sc] = sc
			mem64[jobp + PtMtJob.cfg] = cfg
			mem64[jobp + PtMtJob.acc] = acc
			t0 = mem32[acc + PtAccum.width]
			mem32[jobp + PtMtJob.w] = t0:32
			t1 = mem32[acc + PtAccum.height]
			mem32[jobp + PtMtJob.h] = t1:32
			mem32[jobp + PtMtJob.spp] = a3:32
			t0 = 0
			mem32[jobp + PtMtJob.next_row] = t0:32
			t0 = PT_MT_STRIP_H
			mem32[jobp + PtMtJob.strip_h] = t0:32
			t0 = 0
			mem64[jobp + PtMtJob.cancel_ptr] = t0
			mem64[stack + frame.n_extra] = t0
			mem64[stack + frame.spawned] = t0
			mem64[stack + frame.slab_p] = t0
			mem64[stack + frame.slab_sz] = t0

			// Determine worker count = min(pt_effective_cpus(cpu_count()), ceil(h / PT_MT_STRIP_H))
			invoke thr.cpu_count
			a0 := r0
			invoke pt_fast.pt_effective_cpus
			if r0 >u 1 then
				t0 = mem32[jobp + PtMtJob.h]
				t0 += 3
				t0 >>= 2                            // n_strips = ceil(h / 4)
				if r0 >u t0 then
					r0 = t0
				end
				if r0 >u 1 then
					r0 -= 1                         // n_extra = n_workers - 1 (main thread also runs!)
					mem64[stack + frame.n_extra] = r0

					// ctid_sz = align_up(n_extra * 64, 4096) (one 64B cache line per ctid)
					t0 = r0
					t0 <<= 6
					t0 += 4095
					movi @t1, 0xFFFFFFFFFFFFF000
					t0 &= t1
					mem64[stack + frame.ctid_sz] = t0

					// slab_sz = ctid_sz + n_extra * PT_MT_STACK_SZ
					t1 = r0
					t1 <<= 16                       // * 65536
					t0 += t1
					mem64[stack + frame.slab_sz] = t0

					a0 = t0
					invoke vm.alloc_rw
					if r0 ~= 0 then
						mem64[stack + frame.slab_p] = r0
						t0 = 0
						mem64[stack + frame.wi] = t0
						t1 = mem64[stack + frame.n_extra]
						while t0 <u t1 do
							// ctid_i = slab_p + wi * 64
							a3 = t0
							a3 <<= 6
							a2 = mem64[stack + frame.slab_p]
							a3 += a2
							// stack_top_i = slab_p + ctid_sz + (wi + 1) * 65536
							a2 = mem64[stack + frame.slab_p]
							a1 = mem64[stack + frame.ctid_sz]
							a2 += a1
							a1 = t0
							a1 += 1
							a1 <<= 16
							a2 += a1
							addr @a0, _pt_mt_worker
							a1 = jobp
							invoke thr.spawn
							if r0 <=s 0 then
								break
							end
							t0 = mem64[stack + frame.wi]
							t0 += 1
							mem64[stack + frame.wi] = t0
							mem64[stack + frame.spawned] = t0
							t1 = mem64[stack + frame.n_extra]
						end
					end
				end
			end

			// Main thread immediately participates in row stealing (0 idle cores!)
			a0 = jobp
			invoke _pt_mt_worker

			// Join all spawned workers & free worker slab
			t0 = 0
			mem64[stack + frame.wi] = t0
			t1 = mem64[stack + frame.spawned]
			while t0 <u t1 do
				a0 = t0
				a0 <<= 6
				a1 = mem64[stack + frame.slab_p]
				a0 += a1
				invoke thr.join
				t0 = mem64[stack + frame.wi]
				t0 += 1
				mem64[stack + frame.wi] = t0
				t1 = mem64[stack + frame.spawned]
			end

			a0 = mem64[stack + frame.slab_p]
			if a0 ~= 0 then
				a1 = mem64[stack + frame.slab_sz]
				invoke vm.free
			end
		end
		ret
	end

// ---- Multi-Threaded Row Workers (A-Trous Denoise Passes + Tonemap) ----
// _pt_rows_worker(arg0=*PtRowsJob)
align 4
_pt_rows_worker:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(y0: u64, y1: u64, p: u64, step: u64, kind: u64), align 16
			let job @ abi.s0, w_v @ abi.s1, h_v @ abi.s2, passes_v @ abi.s3
			job = a0
			w_v = mem32[job + PtRowsJob.w]
			h_v = mem32[job + PtRowsJob.h]
			passes_v = mem32[job + PtRowsJob.passes]

			// Wait for release gate (workers are spawned before barrier_init completes)
			t0 = 0
			while t0 == 0 do
				a0 = job
				a0 += PtRowsJob.go
				invoke atom.load_acquire_u32
				t0 = r0
				if t0 == 0 then
					invoke atom.spin_hint
				end
			end

			t0 = mem32[job + PtRowsJob.kind]
			mem64[stack + frame.kind] = t0
			if t0 == 0 then
				// ---- A-Trous denoise passes (ping-pong src_a <-> src_b) ----
				t0 = 1
				mem64[stack + frame.step] = t0
				t0 = 0
				mem64[stack + frame.p] = t0
				t1 = passes_v
				while t0 <u t1 do
					t1 = 1
					while t1 ~= 0 do
						a0 = job
						a0 += PtRowsJob.next_row
						t0 = mem64[stack + frame.p]
						t0 <<= 2
						a0 += t0
						a1 = PT_ROWS_STRIP_H
						invoke atom.fetch_add_u32
						if r0 >=u h_v then
							break
						end
						mem64[stack + frame.y0] = r0
						r0 += PT_ROWS_STRIP_H
						if r0 >u h_v then
							r0 = h_v
						end
						mem64[stack + frame.y1] = r0

						t0 = mem64[stack + frame.p]
						t0 &= 1
						if t0 == 0 then
							a1 = mem64[job + PtRowsJob.src_a]
							a2 = mem64[job + PtRowsJob.src_b]
						else
							a1 = mem64[job + PtRowsJob.src_b]
							a2 = mem64[job + PtRowsJob.src_a]
						end
						a0 = mem64[job + PtRowsJob.aov]
						a3 = mem64[stack + frame.step]
						a4 = mem64[stack + frame.y0]
						a5 = mem64[stack + frame.y1]
						invoke pt_fast.pt_fast_denoise_rows
						t1 = 1
					end

					// All rows for this pass complete before next pass reads ping-pong output
					a0 = job
					a0 += PtRowsJob.barrier
					invoke thr.barrier_wait
					t0 = mem64[stack + frame.p]
					t0 += 1
					mem64[stack + frame.p] = t0
					t1 = mem64[stack + frame.step]
					t1 <<= 1
					mem64[stack + frame.step] = t1
					t1 = passes_v
					t0 = mem64[stack + frame.p]
				end
			else
				// ---- Tonemap rows ----
				t1 = 1
				while t1 ~= 0 do
					a0 = job
					a0 += PtRowsJob.next_row
					a1 = PT_ROWS_STRIP_H
					invoke atom.fetch_add_u32
					if r0 >=u h_v then
						break
					end
					mem64[stack + frame.y0] = r0
					r0 += PT_ROWS_STRIP_H
					if r0 >u h_v then
						r0 = h_v
					end
					mem64[stack + frame.y1] = r0

					a0 = mem64[job + PtRowsJob.src_a]
					a1 = mem64[job + PtRowsJob.src_b]
					a2 = w_v
					a3 = mem64[stack + frame.y0]
					a4 = mem64[stack + frame.y1]
					a5 = mem32[job + PtRowsJob.tone_mode]
					invoke pt_fast.pt_fast_tonemap_rows
					t1 = 1
				end
			end
		end
		ret
	end

// _pt_rows_dispatch(arg0=*PtRowsJob) — spawns worker threads, runs main worker, joins/frees slab
align 4
_pt_rows_dispatch:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(n_extra: u64, ctid_sz: u64, slab_p: u64, slab_sz: u64, wi: u64), align 16
			let job @ abi.s0, spawned @ abi.s1
			job = a0
			spawned = 0
			t0 = 0
			mem64[job + PtRowsJob.slab_p] = t0
			mem64[job + PtRowsJob.slab_sz] = t0
			mem64[job + PtRowsJob.spawned] = t0
			mem32[job + PtRowsJob.go] = t0:32
			// Zero atomic row cursors for all passes
			t1 = 0
			while t1 <u PT_DEN_MAX_PASSES do
				t0 = t1
				t0 <<= 2
				a0 = job
				a0 += PtRowsJob.next_row
				a0 += t0
				t0 = 0
				mem32[a0] = t0:32
				t1 += 1
			end
			mem64[stack + frame.n_extra] = t0
			mem64[stack + frame.ctid_sz] = t0
			mem64[stack + frame.slab_p] = t0
			mem64[stack + frame.slab_sz] = t0
			mem64[stack + frame.wi] = t0

			// Workers = min(pt_effective_cpus(thr.cpu_count()), ceil(h / 16))
			invoke thr.cpu_count
			a0 := r0
			invoke pt_fast.pt_effective_cpus
			t1 = mem32[job + PtRowsJob.h]
			t1 += 15
			t1 >>= 4
			if r0 >u t1 then
				r0 = t1
			end
			if r0 >u 1 then
				r0 -= 1
				mem64[stack + frame.n_extra] = r0

				t1 = r0
				t1 <<= 6
				t1 += 4095
				movi @t0, 0xFFFFFFFFFFFFF000
				t1 &= t0
				mem64[stack + frame.ctid_sz] = t1
				t0 = r0
				t0 <<= 16
				t1 += t0
				mem64[stack + frame.slab_sz] = t1
				a0 = t1
				invoke vm.alloc_rw
				if r0 ~= 0 then
					mem64[stack + frame.slab_p] = r0
					mem64[job + PtRowsJob.slab_p] = r0
					t1 = mem64[stack + frame.slab_sz]
					mem64[job + PtRowsJob.slab_sz] = t1
					t0 = 0
					mem64[stack + frame.wi] = t0
					t1 = mem64[stack + frame.n_extra]
					while t0 <u t1 do
						a3 = t0
						a3 <<= 6
						a2 = mem64[stack + frame.slab_p]
						a3 += a2
						a2 = mem64[stack + frame.slab_p]
						a1 = mem64[stack + frame.ctid_sz]
						a2 += a1
						a1 = t0
						a1 += 1
						a1 <<= 16
						a2 += a1
						addr @a0, _pt_rows_worker
						a1 = job
						invoke thr.spawn
						if r0 <=s 0 then
							break
						end
						t0 = mem64[stack + frame.wi]
						t0 += 1
						mem64[stack + frame.wi] = t0
						spawned = t0
						t1 = mem64[stack + frame.n_extra]
					end
				end
			end

			// Barrier target = actual spawned workers + main thread
			mem64[job + PtRowsJob.spawned] = spawned
			a0 = job
			a0 += PtRowsJob.barrier
			a1 = spawned
			a1 += 1
			invoke thr.barrier_init
			// Release all workers
			a0 = job
			a0 += PtRowsJob.go
			a1 = 1
			invoke atom.store_release_u32

			// Main thread participates in row stealing
			a0 = job
			invoke _pt_rows_worker

			// Join all spawned workers & free worker slab
			t0 = 0
			mem64[stack + frame.wi] = t0
			t1 = spawned
			while t0 <u t1 do
				a0 = t0
				a0 <<= 6
				a1 = mem64[stack + frame.slab_p]
				a0 += a1
				invoke thr.join
				t0 = mem64[stack + frame.wi]
				t0 += 1
				mem64[stack + frame.wi] = t0
				t1 = spawned
			end
			a0 = mem64[stack + frame.slab_p]
			if a0 ~= 0 then
				a1 = mem64[stack + frame.slab_sz]
				invoke vm.free
			end
		end
		ret
	end

// _pt_mt_denoise(arg0=*AovBuffer, arg1=passes) — multi-threaded 5-pass A-Trous denoise
align 4
_pt_mt_denoise:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, locals(job: u8[120]), align 16
			let aov @ abi.s0, passes @ abi.s1
			aov = a0
			passes = a1
			if passes >u PT_DEN_MAX_PASSES then
				passes = PT_DEN_MAX_PASSES
			end
			if aov ~= 0 then
				if passes ~= 0 then
					t0 = mem32[aov + rc.AovBuffer.width]
					t1 = mem32[aov + rc.AovBuffer.height]
					if t0 ~= 0 then
						if t1 ~= 0 then
							addr_stack @t0, frame.job
							a0 = t0
							a1 = PtRowsJob.SIZE
							invoke smem.zero
							addr_stack @t0, frame.job
							a1 = 0
							mem32[t0 + PtRowsJob.kind] = a1:32
							a1 = passes
							mem32[t0 + PtRowsJob.passes] = a1:32
							a0 = mem32[aov + rc.AovBuffer.width]
							mem32[t0 + PtRowsJob.w] = a0:32
							a0 = mem32[aov + rc.AovBuffer.height]
							mem32[t0 + PtRowsJob.h] = a0:32
							a0 = aov
							mem64[t0 + PtRowsJob.aov] = a0
							a0 = mem64[aov + rc.AovBuffer.beauty]
							mem64[t0 + PtRowsJob.src_a] = a0
							a0 = mem64[aov + rc.AovBuffer.tmp_rgb]
							mem64[t0 + PtRowsJob.src_b] = a0

							addr_stack @a0, frame.job
							invoke _pt_rows_dispatch

							// Odd pass count leaves result in tmp_rgb -> copy back to beauty
							t0 = passes
							t0 &= 1
							if t0 ~= 0 then
								a0 = mem64[aov + rc.AovBuffer.beauty]
								a1 = mem64[aov + rc.AovBuffer.tmp_rgb]
								t0 = mem32[aov + rc.AovBuffer.width]
								t1 = mem32[aov + rc.AovBuffer.height]
								t0 *= t1
								t1 = 12
								t0 *= t1
								a2 = t0
								invoke smem.copy
							end
						end
					end
				end
			end
		end
		ret
	end

// _pt_mt_tonemap(arg0=*f32 beauty, arg1=*u8 rgba, arg2=w, arg3=h, arg4=tone_mode)
align 4
_pt_mt_tonemap:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(job: u8[120]), align 16
			let beauty @ abi.s0, rgba @ abi.s1, w_v @ abi.s2, h_v @ abi.s3, mode_v @ abi.s4
			beauty = a0
			rgba = a1
			w_v = a2
			h_v = a3
			mode_v = a4
			if beauty ~= 0 then
				if rgba ~= 0 then
					if w_v ~= 0 then
						if h_v ~= 0 then
							addr_stack @t0, frame.job
							a0 = t0
							a1 = PtRowsJob.SIZE
							invoke smem.zero
							addr_stack @t0, frame.job
							t1 = 1
							mem32[t0 + PtRowsJob.kind] = t1:32
							mem32[t0 + PtRowsJob.w] = w_v:32
							mem32[t0 + PtRowsJob.h] = h_v:32
							mem32[t0 + PtRowsJob.tone_mode] = mode_v:32
							mem64[t0 + PtRowsJob.src_a] = beauty
							mem64[t0 + PtRowsJob.src_b] = rgba
							addr_stack @a0, frame.job
							invoke _pt_rows_dispatch
						end
					end
				end
			end
		end
		ret
	end

// ---- Scriptable Scene Overrides Application Helper ----
// _pt_apply_overrides(arg0=*PtConfig cfg, arg1=*PtSceneOverrides ov)
align 4
_pt_apply_overrides:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, locals(rad_ang: u64, sval: u64), align 16
			let cfg @ abi.s0, ov @ abi.s1
			cfg = a0
			ov = a1

			if ov ~= 0 then
				// 1. Optional camera override (pos, target, vertical FOV -> cam_tan_half)
				t0 = mem32[ov + PtSceneOverrides.has_cam]
				if t0 ~= 0 then
					// Guard against degenerate camera (||cam_target - cam_pos||^2 <= 1e-12 or NaN)
					a0 = mem64[ov + PtSceneOverrides.cam_target + 0]
					a1 = mem64[ov + PtSceneOverrides.cam_pos + 0]
					r0 = f64_sub(a0, a1)
					a1 = r0
					a0 := r0
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.sval] = r0
					a0 = mem64[ov + PtSceneOverrides.cam_target + 8]
					a1 = mem64[ov + PtSceneOverrides.cam_pos + 8]
					r0 = f64_sub(a0, a1)
					a1 = r0
					a0 := r0
					r0 = f64_mul(a0, a1)
					a1 = r0
					a0 = mem64[stack + frame.sval]
					r0 = f64_add(a0, a1)
					mem64[stack + frame.sval] = r0
					a0 = mem64[ov + PtSceneOverrides.cam_target + 16]
					a1 = mem64[ov + PtSceneOverrides.cam_pos + 16]
					r0 = f64_sub(a0, a1)
					a1 = r0
					a0 := r0
					r0 = f64_mul(a0, a1)
					a1 = r0
					a0 = mem64[stack + frame.sval]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, 0x3D719799812DEA11        // 1e-12
					r0 = f64_cmp_lt(a1, a0)
					if r0 ~= 0 then
						t0 = mem64[ov + PtSceneOverrides.cam_pos + 0]
						mem64[cfg + PtConfig.cam_pos + 0] = t0
						t0 = mem64[ov + PtSceneOverrides.cam_pos + 8]
						mem64[cfg + PtConfig.cam_pos + 8] = t0
						t0 = mem64[ov + PtSceneOverrides.cam_pos + 16]
						mem64[cfg + PtConfig.cam_pos + 16] = t0

						t0 = mem64[ov + PtSceneOverrides.cam_target + 0]
						mem64[cfg + PtConfig.cam_target + 0] = t0
						t0 = mem64[ov + PtSceneOverrides.cam_target + 8]
						mem64[cfg + PtConfig.cam_target + 8] = t0
						t0 = mem64[ov + PtSceneOverrides.cam_target + 16]
						mem64[cfg + PtConfig.cam_target + 16] = t0
					end

					a0 = mem64[ov + PtSceneOverrides.cam_fov_deg]
					a1 = 0
					r0 = f64_cmp_lt(a1, a0)
					if r0 ~= 0 then
						// tan(clamp(cam_fov_deg, 5.0, 150.0) * (pi / 360.0))
						a0 = mem64[ov + PtSceneOverrides.cam_fov_deg]
						movi @a1, 0x4014000000000000        // 5.0
						r0 = f64_max(a0, a1)
						a0 := r0
						movi @a1, 0x4062C00000000000        // 150.0
						r0 = f64_min(a0, a1)
						a0 := r0
						movi @a1, 0x3F81DF46A2529D39        // pi / 360.0
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.rad_ang] = r0
						a0 := r0
						invoke fm.sin
						mem64[stack + frame.sval] = r0
						a0 = mem64[stack + frame.rad_ang]
						invoke fm.cos
						a1 = r0
						a0 = mem64[stack + frame.sval]
						r0 = f64_div(a0, a1)
						mem64[cfg + PtConfig.cam_tan_half] = r0
					else
						movi @t0, 0x3FDA827999FCEF32        // tan(22.5 deg) = 0.41421356237309503
						mem64[cfg + PtConfig.cam_tan_half] = t0
					end
				end

				// 2. Optional key area light override (pos, rgb, radius)
				t0 = mem32[ov + PtSceneOverrides.has_light]
				if t0 ~= 0 then
					t0 = mem64[ov + PtSceneOverrides.light_pos + 0]
					mem64[cfg + PtConfig.light_pos + 0] = t0
					t0 = mem64[ov + PtSceneOverrides.light_pos + 8]
					mem64[cfg + PtConfig.light_pos + 8] = t0
					t0 = mem64[ov + PtSceneOverrides.light_pos + 16]
					mem64[cfg + PtConfig.light_pos + 16] = t0

					t0 = mem64[ov + PtSceneOverrides.light_rgb + 0]
					mem64[cfg + PtConfig.light_rgb + 0] = t0
					t0 = mem64[ov + PtSceneOverrides.light_rgb + 8]
					mem64[cfg + PtConfig.light_rgb + 8] = t0
					t0 = mem64[ov + PtSceneOverrides.light_rgb + 16]
					mem64[cfg + PtConfig.light_rgb + 16] = t0

					a0 = mem64[ov + PtSceneOverrides.light_radius]
					a1 = 0
					r0 = f64_cmp_lt(a1, a0)
					if r0 ~= 0 then
						t0 = mem64[ov + PtSceneOverrides.light_radius]
					else
						movi @t0, 0x3FD6666666666666        // default 0.35 m
					end
					mem64[cfg + PtConfig.light_radius] = t0
				end

				// 3. Optional tonemap override in cfg.comp_flags[15:8]
				t0 = mem32[ov + PtSceneOverrides.tone_mode]
				if t0 ~= 0 then
					t0 &= 0xFF
					t0 <<= PT_TONE_SHIFT
					t1 = mem64[cfg + PtConfig.comp_flags]
					movi @a0, 0xFFFFFFFFFFFF00FF
					t1 &= a0
					t1 |= t0
					mem64[cfg + PtConfig.comp_flags] = t1
				end

				// 4. Optional post_flags OR'd into cfg.comp_flags (PT_FLAG_FIREFLY | PT_FLAG_BLOOM | PT_FLAG_LENS | PT_FLAG_SKY)
				t0 = mem64[ov + PtSceneOverrides.post_flags]
				if t0 ~= 0 then
					t1 = mem64[cfg + PtConfig.comp_flags]
					t1 |= t0
					mem64[cfg + PtConfig.comp_flags] = t1
				end
			end
		end
		ret
	end

// ---- Full Image Renderer: Multi-SPP Progressive Passes -> 5-Pass A-Trous Denoiser -> OCIO AgX -> PNG ----

// pt_render_png(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*u8 out_png, arg3=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
align 4
render_png:
	do
		let a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		a4 = a3
		a3 = a2
		a2 = 0
		tail_invoke _pt_render_png_core
	end

// _pt_render_png_core(arg0=*bvh.PtScene, arg1=*PtConfig, arg2=*PtSceneOverrides|0, arg3=*u8 out_png, arg4=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
align 4
_pt_render_png_core:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(acc: u8[80], aov: u8[64], ed: u8[80], cimg: u8[32], stl: u8[48], strips: u8[192], lcfg: u8[24], ov_p: u64, out_p: u64, out_c: u64, w: u64, h: u64, spp: u64, rgba_p: u64, y: u64, x: u64, s: u64, idx: u64, cerr: u64, re_tm: u64), align 16
			let sc @ abi.s0, cfg @ abi.s1, wbase @ abi.s2, k @ abi.s3
			sc = a0
			cfg = a1
			mem64[stack + frame.ov_p] = a2
			mem64[stack + frame.out_p] = a3
			mem64[stack + frame.out_c] = a4
			t0 = abi0.REGI_OK
			mem64[stack + frame.cerr] = t0

			t0 = mem32[cfg + PtConfig.width]
			mem64[stack + frame.w] = t0
			t0 = mem32[cfg + PtConfig.height]
			mem64[stack + frame.h] = t0
			t0 = mem32[cfg + PtConfig.spp]
			if t0 == 0 then
				t0 = 4
			end
			mem64[stack + frame.spp] = t0

			addr_stack @a0, frame.acc
			a1 = mem64[stack + frame.w]
			a2 = mem64[stack + frame.h]
			invoke accum_init
			if r0 ~= 0 then
				r0 = 0
				r1 = abi0.REGI_ERR_OOM
			else
				addr_stack @t0, frame.acc
				wbase = mem64[t0 + PtAccum.buf_base]
				t1 = mem64[t0 + PtAccum.rgba_ptr]
				mem64[stack + frame.rgba_p] = t1

				// Multi-threaded dynamic row-stealing across all CPU cores (bit-exact deterministic!)
				a0 = sc
				a1 = cfg
				addr_stack @a2, frame.acc
				a3 = mem64[stack + frame.spp]
				invoke _pt_mt_trace_all

				t0 = 0
				mem64[stack + frame.re_tm] = t0

				// ---- Optional HDR 3x3 Firefly Clamp (PT_FLAG_FIREFLY) before denoise/tonemap ----
				t0 = mem64[cfg + PtConfig.comp_flags]
				t0 &= PT_FLAG_FIREFLY
				if t0 ~= 0 then
					addr_stack @t1, frame.acc
					a0 = mem64[t1 + PtAccum.beauty_ptr]
					a1 = 0
					a2 = mem64[stack + frame.w]
					a3 = mem64[stack + frame.h]
					invoke pt_sh.hdr_firefly_clamp
					t0 = 1
					mem64[stack + frame.re_tm] = t0
				end

				// ---- Optional 5-Pass Edge-Stopping A-Trous Wavelet Denoiser ----
				a1 = mem32[cfg + PtConfig.denoise_passes]
				if a1 >u 0 then
					addr_stack @t0, frame.aov
					addr_stack @t1, frame.acc
					a0 = mem32[t1 + PtAccum.width]
					mem32[t0 + rc.AovBuffer.width] = a0:32
					a0 = mem32[t1 + PtAccum.height]
					mem32[t0 + rc.AovBuffer.height] = a0:32
					a0 = mem64[t1 + PtAccum.beauty_ptr]
					mem64[t0 + rc.AovBuffer.beauty] = a0
					a0 = mem64[t1 + PtAccum.albedo_ptr]
					mem64[t0 + rc.AovBuffer.albedo] = a0
					a0 = mem64[t1 + PtAccum.normal_ptr]
					mem64[t0 + rc.AovBuffer.normal] = a0
					a0 = mem64[t1 + PtAccum.tmp_ptr]
					mem64[t0 + rc.AovBuffer.tmp_rgb] = a0
					a0 = mem64[t1 + PtAccum.depth_ptr]
					mem64[t0 + rc.AovBuffer.depth] = a0

					a1 = mem32[cfg + PtConfig.denoise_passes]
					addr_stack @a0, frame.aov
					invoke _pt_mt_denoise
					t0 = 1
					mem64[stack + frame.re_tm] = t0
				end

				// ---- Optional Energy-Conserving HDR Bloom + Optical Lens before tonemap ----
				t0 = mem64[cfg + PtConfig.comp_flags]
				t0 &= (PT_FLAG_BLOOM | PT_FLAG_LENS)
				if t0 ~= 0 then
					t1 = t0
					t1 &= PT_FLAG_BLOOM
					t0 &= PT_FLAG_LENS
					if t1 ~= 0 then
						if t0 ~= 0 then
							// Combined single-team bloom+lens pass (saves one spawn/join)
							addr_stack @t0, frame.lcfg
							movi @t1, 0x3FD0000000000000        // lens strength = 0.25
							mem64[t0 + 0] = t1
							t1 = mem64[cfg + PtConfig.cam_tan_half]
							mem64[t0 + 8] = t1
							t1 = mem64[cfg + PtConfig.seed]
							mem64[t0 + 16] = t1
							addr_stack @t1, frame.acc
							a0 = mem64[t1 + PtAccum.beauty_ptr]
							a1 = mem64[stack + frame.w]
							a2 = mem64[stack + frame.h]
							movi @a3, 0x3FC70A3D70A3D70A        // bloom strength = 0.18
							movi @a4, rc.F64_ONE                // bloom threshold = 1.0
							addr_stack @a5, frame.lcfg
							invoke pt_sh.hdr_bloom_lens_apply
							if r0 ~= 0 then
								movi @t0, -1
								if r0 == t0 then
									t0 = abi0.REGI_ERR_OOM
								else
									t0 = abi0.REGI_ERR_INVAL
								end
								mem64[stack + frame.cerr] = t0
							else
								t0 = 1
								mem64[stack + frame.re_tm] = t0
							end
						else
							addr_stack @t1, frame.acc
							a0 = mem64[t1 + PtAccum.beauty_ptr]
							a1 = mem64[stack + frame.w]
							a2 = mem64[stack + frame.h]
							movi @a3, 0x3FC70A3D70A3D70A        // strength = 0.18
							movi @a4, rc.F64_ONE                // threshold = 1.0
							invoke pt_sh.hdr_bloom_apply
							if r0 ~= 0 then
								movi @t0, -1
								if r0 == t0 then
									t0 = abi0.REGI_ERR_OOM
								else
									t0 = abi0.REGI_ERR_INVAL
								end
								mem64[stack + frame.cerr] = t0
							else
								t0 = 1
								mem64[stack + frame.re_tm] = t0
							end
						end
					else
						addr_stack @t1, frame.acc
						a0 = mem64[t1 + PtAccum.beauty_ptr]
						a1 = mem64[stack + frame.w]
						a2 = mem64[stack + frame.h]
						movi @a3, 0x3FD0000000000000        // strength = 0.25
						a4 = mem64[cfg + PtConfig.cam_tan_half]
						a5 = mem64[cfg + PtConfig.seed]
						invoke pt_sh.hdr_lens_apply
						if r0 ~= 0 then
							movi @t0, -1
							if r0 == t0 then
								t0 = abi0.REGI_ERR_OOM
							else
								t0 = abi0.REGI_ERR_INVAL
							end
							mem64[stack + frame.cerr] = t0
						else
							t0 = 1
							mem64[stack + frame.re_tm] = t0
						end
					end
				end

				// ---- Re-tonemap HDR beauty -> rgba_p whenever denoised or HDR post-processed! ----
				t0 = mem64[stack + frame.cerr]
				if t0 == abi0.REGI_OK then
					t0 = mem64[stack + frame.re_tm]
				else
					t0 = 0
				end
				if t0 ~= 0 then
					t1 = mem64[cfg + PtConfig.comp_flags]
					t1 >>= PT_TONE_SHIFT
					t1 &= 0xFF
					addr_stack @t0, frame.acc
					a0 = mem64[t0 + PtAccum.beauty_ptr]
					a1 = mem64[stack + frame.rgba_p]
					a2 = mem32[t0 + PtAccum.width]
					a3 = mem32[t0 + PtAccum.height]
					a4 = t1
					invoke _pt_mt_tonemap
				end

				// ---- Optional M8 End-to-End Recipe: 87-Node Compositor (Bloom + Vignette) -> 128-Ch Sequencer ----
				t0 = mem64[cfg + PtConfig.comp_flags]
				t0 &= PT_FLAG_COMP
				if t0 ~= 0 then
					addr_stack @a0, frame.cimg
					a1 = mem64[stack + frame.rgba_p]
					mem64[a0 + comp.CompImage.rgba8] = a1
					t0 = mem64[stack + frame.w]
					mem32[a0 + comp.CompImage.width] = t0:32
					t0 = mem64[stack + frame.h]
					mem32[a0 + comp.CompImage.height] = t0:32

					// 1. Compositor Fog-Glow / Bloom Glare (thresh=190, radius=3)
					addr_stack @a0, frame.cimg
					a1 = 0
					a2 = comp.NodeKind.GLARE_BLOOM
					a3 = 190
					a4 = 3
					invoke comp.apply_node

					// 2. Compositor Radial Cinematic Vignette (32% edge darkening)
					addr_stack @a0, frame.cimg
					a1 = 0
					a2 = comp.NodeKind.VIGNETTE
					a3 = 32
					a4 = 0
					invoke comp.apply_node

					// 3. 128-Ch Sequence Timeline evaluation (Ch1: Rendered+Composited Image, Ch2: Warm Cinema Grade)
					addr_stack @a0, frame.strips
					a1 = 192
					invoke smem.zero
					addr_stack @a0, frame.strips
					t0 = 1
					mem32[a0 + seq.SeqStrip.channel] = t0:32
					t0 = seq.StripKind.IMAGE
					mem32[a0 + seq.SeqStrip.kind] = t0:32
					t0 = 0
					mem32[a0 + seq.SeqStrip.start_frame] = t0:32
					t0 = 48
					mem32[a0 + seq.SeqStrip.end_frame] = t0:32
					t0 = seq.TransKind.ALPHA_OVER
					mem32[a0 + seq.SeqStrip.trans_kind] = t0:32
					t0 = mem64[stack + frame.w]
					mem32[a0 + seq.SeqStrip.width] = t0:32
					t0 = mem64[stack + frame.h]
					mem32[a0 + seq.SeqStrip.height] = t0:32
					movi @t0, 0x3FF0000000000000        // opacity = 1.0
					mem64[a0 + seq.SeqStrip.opacity] = t0
					t0 = mem64[stack + frame.rgba_p]
					mem64[a0 + seq.SeqStrip.img_ptr] = t0

					// Strip 2 (Channel 2): subtle warm highlight lift via SEQ_TRANS_ADD
					a0 += seq.SeqStrip.SIZE
					t0 = 2
					mem32[a0 + seq.SeqStrip.channel] = t0:32
					t0 = seq.StripKind.COLOR
					mem32[a0 + seq.SeqStrip.kind] = t0:32
					t0 = 0
					mem32[a0 + seq.SeqStrip.start_frame] = t0:32
					t0 = 48
					mem32[a0 + seq.SeqStrip.end_frame] = t0:32
					t0 = seq.TransKind.ADD
					mem32[a0 + seq.SeqStrip.trans_kind] = t0:32
					movi @t0, 0xFF060A10                // subtle warm grade (+16 R, +10 G, +6 B)
					mem32[a0 + seq.SeqStrip.color_rgba] = t0:32
					movi @t0, 0x3FE0000000000000        // opacity = 0.5
					mem64[a0 + seq.SeqStrip.opacity] = t0

					addr_stack @a0, frame.stl
					a1 = seq.SeqTimeline.SIZE
					invoke smem.zero
					addr_stack @a0, frame.stl
					addr_stack @t0, frame.strips
					mem64[a0 + seq.SeqTimeline.strips_ptr] = t0
					t0 = 2
					mem32[a0 + seq.SeqTimeline.strip_count] = t0:32
					t0 = 24
					mem32[a0 + seq.SeqTimeline.fps] = t0:32
					t0 = mem64[stack + frame.w]
					mem32[a0 + seq.SeqTimeline.width] = t0:32
					t0 = mem64[stack + frame.h]
					mem32[a0 + seq.SeqTimeline.height] = t0:32
					t0 = 48
					mem32[a0 + seq.SeqTimeline.total_frames] = t0:32

					// Render sequence frame 12 into scratch wbase, then copy back to rgba_p!
					addr_stack @a0, frame.stl
					a1 = 12
					a2 = wbase
					invoke seq.eval_frame_rgba8

					a0 = mem64[stack + frame.rgba_p]
					a1 = wbase
					a2 = mem64[stack + frame.w]
					t0 = mem64[stack + frame.h]
					a2 *= t0
					a2 <<= 2
					invoke smem.copy
				end

				// ---- Optional User-Scripted Compositor Post-Op (PtSceneOverrides.comp_op) ----
				t0 = mem64[stack + frame.ov_p]
				if t0 ~= 0 then
					t1 = mem32[t0 + PtSceneOverrides.comp_op]
					if t1 ~= 0 then
						addr_stack @a0, frame.cimg
						a1 = mem64[stack + frame.rgba_p]
						mem64[a0 + comp.CompImage.rgba8] = a1
						a1 = mem64[stack + frame.w]
						mem32[a0 + comp.CompImage.width] = a1:32
						a1 = mem64[stack + frame.h]
						mem32[a0 + comp.CompImage.height] = a1:32
						a1 = 0
						mem32[a0 + comp.CompImage.flags] = a1:32

						// Sign-extend i32 comp_p0 and comp_p1 to i64
						a3 = mem32[t0 + PtSceneOverrides.comp_p0]
						a3 <<= 32
						if a3 <s 0 then
							a3 = -a3
							a3 >>= 32
							a3 = -a3
						else
							a3 >>= 32
						end
						a4 = mem32[t0 + PtSceneOverrides.comp_p1]
						a4 <<= 32
						if a4 <s 0 then
							a4 = -a4
							a4 >>= 32
							a4 = -a4
						else
							a4 >>= 32
						end

						a2 = t1
						a1 = 0
						invoke comp.apply_node
						mem64[stack + frame.cerr] = r0
					end
				end

				t0 = mem64[stack + frame.cerr]
				if t0 ~= abi0.REGI_OK then
					// Free accumulation buffer cleanly before propagating compositor error!
					addr_stack @a0, frame.acc
					invoke accum_destroy
					r0 = 0
					r1 = mem64[stack + frame.cerr]
				else
					// ---- Encode PNG via std/image/png.asm (reuse wbase[0 .. rgba_p - wbase) as scratch!) ----
					addr_stack @t0, frame.ed
					t1 = mem64[stack + frame.rgba_p]
					mem64[t0 + it.EncodeDesc.src] = t1
					a0 = mem64[stack + frame.out_p]
					mem64[t0 + it.EncodeDesc.dst] = a0
					a0 = mem64[stack + frame.out_c]
					mem64[t0 + it.EncodeDesc.dst_capacity] = a0
					mem64[t0 + it.EncodeDesc.scratch_ptr] = wbase
					t1 -= wbase
					mem64[t0 + it.EncodeDesc.scratch_len] = t1
					a0 = 0
					mem64[stack + frame.idx] = a0
					addr_stack @a1, frame.idx
					mem64[t0 + it.EncodeDesc.out_bytes] = a1
					a1 = mem64[stack + frame.w]
					mem32[t0 + it.EncodeDesc.width] = a1:32
					a2 = mem64[stack + frame.h]
					mem32[t0 + it.EncodeDesc.height] = a2:32
					a1 <<= 2
					mem32[t0 + it.EncodeDesc.stride_bytes] = a1:32
					a1 = it.FMT_RGBA8
					mem32[t0 + it.EncodeDesc.src_format] = a1:32
					mem32[t0 + it.EncodeDesc.quality] = a0:32
					mem32[t0 + it.EncodeDesc.flags] = a0:32
					mem64[t0 + it.EncodeDesc.color_space] = a0
					a0 = t0
					invoke png.encode
					t1 = 0
					if r0 == it.OK then
						t1 = 1
					end
					mem64[stack + frame.s] = t1

					// Free accumulation buffer cleanly via pt_accum_destroy!
					addr_stack @a0, frame.acc
					invoke accum_destroy

					t0 = mem64[stack + frame.s]
					if t0 ~= 0 then
						r0 = mem64[stack + frame.idx]
						r1 = abi0.REGI_OK
					else
						r0 = 0
						r1 = abi0.REGI_ERR_IO
					end
				end
			end
		end
		ret
	end

// ---- High-Level Revision Mesh Auto-Framed Path Trace Helper (CLI & MCP engine:"path_trace" / "fast_gi") ----
// pt_render_meshes_png(arg0=**EditMesh meshes, arg1=mcnt, arg2=fast_gi, arg3=*u8 out_png, arg4=out_cap) -> (ret0=png_len, ret1=err)
align 4
render_meshes_png:
	do
		let a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		a5 = a4
		a4 = a3
		a3 = 0
		tail_invoke render_meshes_png_ex
	end

// pt_render_meshes_png_ex(arg0=**EditMesh meshes, arg1=mcnt, arg2=preset_mode, arg3=*PtSceneOverrides|0, arg4=*u8 out_png, arg5=out_cap) -> (ret0=png_len, ret1=REGI_OK|err)
align 4
render_meshes_png_ex:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cfg: u8[160], bmin: u64[3], bmax: u64[3], cx: u64, cy: u64, cz: u64, rad: u64, mcnt: u64, fgi: u64, ov_p: u64, out_p: u64, out_c: u64, mbase: u64, sbase: u64, ssz: u64), align 16
			let marr @ abi.s0, i @ abi.s1, mp @ abi.s2, mat @ abi.s3
			marr = a0
			mem64[stack + frame.mcnt] = a1
			mem64[stack + frame.fgi] = a2
			mem64[stack + frame.ov_p] = a3
			mem64[stack + frame.out_p] = a4
			mem64[stack + frame.out_c] = a5

			// Allocate dynamic temporary PtScene (4160 B) + mcnt*64 B material table via vm.alloc_rw (NO 32-mesh cap!)
			a0 = a1
			if a0 == 0 then
				a0 = 1
			end
			a0 <<= 6                                // mats_cnt * 64
			movi @t0, 4160
			a0 += t0
			a0 += 4095
			movi @t0, 0xFFFFFFFFFFFFF000
			a0 &= t0
			mem64[stack + frame.ssz] = a0
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = 0
				r1 = abi0.REGI_ERR_OOM
			else
				mem64[stack + frame.sbase] = r0
				a0 := r0
				movi @t0, 4160
				a0 += t0
				mem64[stack + frame.mbase] = a0

				a0 = mem64[stack + frame.sbase]
				invoke bvh.init

				// Initialize union AABB
				movi @t0, bvh.PT_F64_INF
				mem64[stack + frame.bmin + 0] = t0
				mem64[stack + frame.bmin + 8] = t0
				mem64[stack + frame.bmin + 16] = t0
				a0 = t0
				invoke fm.neg
				mem64[stack + frame.bmax + 0] = r0
				mem64[stack + frame.bmax + 8] = r0
				mem64[stack + frame.bmax + 16] = r0

				// Add ALL scene meshes & extract real PBR material from EditMesh.mat_rgba (IEC sRGB->lin) + mat_mr!
				i = 0
				t1 = mem64[stack + frame.mcnt]
				while i <u t1 do
					t0 = i
					t0 <<= 3
					mp = mem64[marr + t0]
					a0 = mem64[stack + frame.sbase]
					a1 = mp
					a2 = i
					invoke bvh.add_mesh

					// Accumulate world AABB from newly added RayInstance[i] via bvh.inst_ptr (supports >64 meshes!)
					a0 = mem64[stack + frame.sbase]
					a1 = i
					invoke bvh.inst_ptr
					mem64[stack + frame.cx] = r0
					a0 = mem32[r0 + bvh.RayInstance.bmin_x]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.bmin + 0]
					r0 = f64_min(a0, a1)
					mem64[stack + frame.bmin + 0] = r0
					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmin_y]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.bmin + 8]
					r0 = f64_min(a0, a1)
					mem64[stack + frame.bmin + 8] = r0
					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmin_z]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.bmin + 16]
					r0 = f64_min(a0, a1)
					mem64[stack + frame.bmin + 16] = r0

					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmax_x]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.bmax + 0]
					r0 = f64_max(a0, a1)
					mem64[stack + frame.bmax + 0] = r0
					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmax_y]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.bmax + 8]
					r0 = f64_max(a0, a1)
					mem64[stack + frame.bmax + 8] = r0
					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmax_z]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.bmax + 16]
					r0 = f64_max(a0, a1)
					mem64[stack + frame.bmax + 16] = r0

					// Extract exact IEC 61966-2-1 sRGB->linear albedo, alpha->transmission/IOR, and real mat_mr into mats[i]
					mat = i
					mat <<= 6
					t0 = mem64[stack + frame.mbase]
					mat += t0

					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 &= 0xFF
					r0 = i64_to_f64(a0)
					a0 := r0
					movi @a1, rc.F64_255
					r0 = f64_div(a0, a1)
					a0 := r0
					invoke rc.srgb_to_linear_ch
					mem64[mat + rc.Material.albedo_r] = r0

					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 >>= 8
					a0 &= 0xFF
					r0 = i64_to_f64(a0)
					a0 := r0
					movi @a1, rc.F64_255
					r0 = f64_div(a0, a1)
					a0 := r0
					invoke rc.srgb_to_linear_ch
					mem64[mat + rc.Material.albedo_g] = r0

					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 >>= 16
					a0 &= 0xFF
					r0 = i64_to_f64(a0)
					a0 := r0
					movi @a1, rc.F64_255
					r0 = f64_div(a0, a1)
					a0 := r0
					invoke rc.srgb_to_linear_ch
					mem64[mat + rc.Material.albedo_b] = r0

					// Alpha < 255 -> glass/acrylic dielectric transmission!
					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 >>= 24
					a0 &= 0xFF
					if a0 <u 255 then
						t0 = 255
						t0 -= a0
						a0 = t0
						r0 = i64_to_f64(a0)
						a0 := r0
						movi @a1, rc.F64_255
						r0 = f64_div(a0, a1)
						mem64[mat + rc.Material.transmission] = r0
						movi @t0, 0x3FF8000000000000        // ior = 1.5
						mem64[mat + rc.Material.ior] = t0
					else
						t0 = 0
						mem64[mat + rc.Material.transmission] = t0
						movi @t0, 0x3FF7333333333333        // ior = 1.45
						mem64[mat + rc.Material.ior] = t0
					end

					// Wire EditMesh.mat_mr: [15:0]=metallic_u16/65535, [31:16]=max(0.04, roughness_u16/65535) (fallback 0.0, 0.5 if mat_mr==0)
					t0 = mem32[mp + abi0.EditMesh.mat_mr]
					if t0 == 0 then
						a0 = 0
						mem64[mat + rc.Material.metallic] = a0
						movi @a0, rc.F64_HALF
						mem64[mat + rc.Material.roughness] = a0
					else
						a0 = t0
						a0 &= 0xFFFF
						r0 = i64_to_f64(a0)
						a0 := r0
						movi @a1, 0x40EFFFE000000000        // 65535.0
						r0 = f64_div(a0, a1)
						mem64[mat + rc.Material.metallic] = r0

						a0 = mem32[mp + abi0.EditMesh.mat_mr]
						a0 >>= 16
						a0 &= 0xFFFF
						r0 = i64_to_f64(a0)
						a0 := r0
						movi @a1, 0x40EFFFE000000000        // 65535.0
						r0 = f64_div(a0, a1)
						a0 := r0
						movi @a1, 0x3FA47AE147AE147B        // 0.04 min roughness
						r0 = f64_max(a0, a1)
						mem64[mat + rc.Material.roughness] = r0
					end

					i += 1
					t1 = mem64[stack + frame.mcnt]
				end

				// Compute scene center (cx, cy, cz) and bounding radius
				t0 = mem64[stack + frame.mcnt]
				if t0 == 0 then
					t0 = 0
					mem64[stack + frame.cx] = t0
					mem64[stack + frame.cy] = t0
					mem64[stack + frame.cz] = t0
					movi @t0, rc.F64_ONE
					mem64[stack + frame.rad] = t0
				else
					a0 = mem64[stack + frame.bmin + 0]
					a1 = mem64[stack + frame.bmax + 0]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, rc.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.cx] = r0

					a0 = mem64[stack + frame.bmin + 8]
					a1 = mem64[stack + frame.bmax + 8]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, rc.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.cy] = r0

					a0 = mem64[stack + frame.bmin + 16]
					a1 = mem64[stack + frame.bmax + 16]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, rc.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.cz] = r0

					a0 = mem64[stack + frame.bmax + 0]
					a1 = mem64[stack + frame.bmin + 0]
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.rad] = r0
					a0 = mem64[stack + frame.bmax + 8]
					a1 = mem64[stack + frame.bmin + 8]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.rad]
					r0 = f64_max(a0, a1)
					mem64[stack + frame.rad] = r0
					a0 = mem64[stack + frame.bmax + 16]
					a1 = mem64[stack + frame.bmin + 16]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.rad]
					r0 = f64_max(a0, a1)
					a0 := r0
					movi @a1, 0x3F50624DD2F1A9FC            // >= 1e-3
					r0 = f64_max(a0, a1)
					mem64[stack + frame.rad] = r0
				end

				// Setup auto-framed PtConfig (256x256, 4spp Fast GI or 8spp Path Trace, 5-pass A-Trous, AgX)
				addr_stack @a0, frame.cfg
				a1 = PtConfig.SIZE
				invoke smem.zero
				addr_stack @a0, frame.cfg
				t0 = 256
				mem32[a0 + PtConfig.width] = t0:32
				mem32[a0 + PtConfig.height] = t0:32
				t1 = mem64[stack + frame.fgi]
				if t1 == 2 then
					t0 = 4
					mem32[a0 + PtConfig.spp] = t0:32
					t0 = 2
					mem32[a0 + PtConfig.max_bounces] = t0:32
					t0 = PT_FLAG_COMP | PT_FLAG_STUDIO_FILL
					mem64[a0 + PtConfig.comp_flags] = t0
				elseif t1 ~= 0 then
					t0 = 4
					mem32[a0 + PtConfig.spp] = t0:32
					t0 = 2
					mem32[a0 + PtConfig.max_bounces] = t0:32
					t0 = PT_FLAG_STUDIO_FILL
					mem64[a0 + PtConfig.comp_flags] = t0
				else
					t0 = 8
					mem32[a0 + PtConfig.spp] = t0:32
					t0 = 3
					mem32[a0 + PtConfig.max_bounces] = t0:32
					t0 = PT_FLAG_STUDIO_FILL
					mem64[a0 + PtConfig.comp_flags] = t0
				end
				t0 = 5
				mem32[a0 + PtConfig.denoise_passes] = t0:32
				t0 = mem64[stack + frame.mcnt]
				if t0 == 0 then
					t0 = 1
				end
				mem32[a0 + PtConfig.mat_count] = t0:32
				t0 = mem64[stack + frame.mbase]
				mem64[a0 + PtConfig.mats_ptr] = t0
				t0 = 42
				mem64[a0 + PtConfig.seed] = t0

				// Target = center; Camera = center + (1.45*rad, -1.65*rad, 1.15*rad)
				t0 = mem64[stack + frame.cx]
				mem64[a0 + PtConfig.cam_target + 0] = t0
				t0 = mem64[stack + frame.cy]
				mem64[a0 + PtConfig.cam_target + 8] = t0
				t0 = mem64[stack + frame.cz]
				mem64[a0 + PtConfig.cam_target + 16] = t0
				movi @t0, 0x3FDC000000000000                // tan_half = 0.4375
				mem64[a0 + PtConfig.cam_tan_half] = t0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0x3FF7333333333333                // 1.45
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.cx]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.cfg
				mem64[t0 + PtConfig.cam_pos + 0] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0xBFFA666666666666                // -1.65
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.cy]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.cfg
				mem64[t0 + PtConfig.cam_pos + 8] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0x3FF2666666666666                // +1.15
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.cz]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.cfg
				mem64[t0 + PtConfig.cam_pos + 16] = r0

				// Soft key area light at center + (2.0*rad, -1.8*rad, 2.8*rad), radius = 0.4*rad, warm white (5.0, 4.7, 4.3)
				a0 = mem64[stack + frame.rad]
				movi @a1, rc.F64_TWO
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.cx]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.cfg
				mem64[t0 + PtConfig.light_pos + 0] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0xBFFCCCCCCCCCCCCD                // -1.8
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.cy]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.cfg
				mem64[t0 + PtConfig.light_pos + 8] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0x4006666666666666                // +2.8
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.cz]
				r0 = f64_add(a0, a1)
				addr_stack @t0, frame.cfg
				mem64[t0 + PtConfig.light_pos + 16] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0x3FD999999999999A                // 0.4
				r0 = f64_mul(a0, a1)
				addr_stack @t0, frame.cfg
				mem64[t0 + PtConfig.light_radius] = r0
				movi @a0, 0x400199999999999A                // 2.2 (balanced AgX exposure across mm & m!)
				mem64[t0 + PtConfig.light_rgb + 0] = a0
				movi @a0, 0x4000666666666666                // 2.05
				mem64[t0 + PtConfig.light_rgb + 8] = a0
				movi @a0, 0x3FFE666666666666                // 1.9
				mem64[t0 + PtConfig.light_rgb + 16] = a0

				// Apply optional PtSceneOverrides (camera, light, tonemap) onto PtConfig!
				a1 = mem64[stack + frame.ov_p]
				if a1 ~= 0 then
					addr_stack @a0, frame.cfg
					invoke _pt_apply_overrides
				end

				// Build 2-level BVH2 (TLAS + per-mesh BLAS) before tracing!
				a0 = mem64[stack + frame.sbase]
				invoke bvh.build_bvh

				a0 = mem64[stack + frame.sbase]
				addr_stack @a1, frame.cfg
				a2 = mem64[stack + frame.ov_p]
				a3 = mem64[stack + frame.out_p]
				a4 = mem64[stack + frame.out_c]
				invoke _pt_render_png_core
				mem64[stack + frame.cx] = r0
				mem64[stack + frame.cy] = r1

				a0 = mem64[stack + frame.sbase]
				invoke bvh.destroy

				a0 = mem64[stack + frame.sbase]
				a1 = mem64[stack + frame.ssz]
				invoke vm.free

				r0 = mem64[stack + frame.cx]
				r1 = mem64[stack + frame.cy]
			end
		end
		ret
	end

end
