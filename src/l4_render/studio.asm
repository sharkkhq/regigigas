// src/l4_render/studio.asm — Layer 4: Zero-GPU CPU Studio Rasterizer (Single & Four-View 512x512 PNG)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/edit_mesh.asm,
//               std/mem.asm, std/simd/mem.asm, std/os/vm.asm, std/gfx/png.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Features:
//   - Caller/mmap-owned StudioFb workspace (RGBA8 + u32 depth buffer + PngScratch + PNG out)
//   - Auto-framed orthographic camera from scene AABB (isometric and all six axis presets)
//   - Exact f64 per-triangle projection & 3-point studio clay lighting + pure-integer inner scanloop
//   - Depth-discontinuity silhouette & SSAO-lite crease pass + RFC 2083 PNG encoding via std/gfx/png.asm

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l3_domain/sdf/grid_sdf.asm" as gsdf
import "std/mem.hydro" as mem
import "std/mem_simd.hydro" as smem
import "std/math/ops.hydro" as mops
import "std/os/vm.asm" as vm
import "std/image/types.asm" as it
import "std/image/png.hydro" as png

// ---- Studio Camera View Presets ----
enum ViewPreset
	ISO
	FRONT
	RIGHT
	TOP
	BACK
	LEFT
	BOTTOM
end

VIEW_ISO = ViewPreset.ISO
VIEW_FRONT = ViewPreset.FRONT
VIEW_RIGHT = ViewPreset.RIGHT
VIEW_TOP = ViewPreset.TOP
VIEW_BACK = ViewPreset.BACK
VIEW_LEFT = ViewPreset.LEFT
VIEW_BOTTOM = ViewPreset.BOTTOM

enum PreviewMode
	SOLID
	WIREFRAME
	SECTION
	ORTHO
end
PREVIEW_MODE_SOLID = PreviewMode.SOLID
PREVIEW_MODE_WIREFRAME = PreviewMode.WIREFRAME
PREVIEW_MODE_SECTION = PreviewMode.SECTION
PREVIEW_MODE_ORTHO = PreviewMode.ORTHO
PREVIEW_FLAG_SCALE_REF = 16

// ---- Per-Quadrant Workspace Modes (mirrors l7_runtime WS_* without upward dependency!) ----
enum Workspace
	STUDIO_CLAY
	WIREFRAME
	NORMALS_AOV
	SDF_VOLUME
	SDF_SLICE
	PATHTRACE
	UV_ATLAS
	NODE_GRAPH
	TIMELINE
	COMPOSITOR
	DIAGNOSTICS
end

// Studio palette (RGBA8 little-endian: 0xAABBGGRR)
BG_RGBA        = 0xFF2C2622      // cool drafting slate (R=34, G=38, B=44)
DIV_RGBA       = 0xFF48423C      // 1px quadrant divider
FOCUS_RGBA     = 0xFFE8A838      // crisp cyan-blue focused quadrant border
GRID_BG_RGBA   = 0xFF221D1A      // dark engineering grid background
GRID_LINE_RGBA = 0xFF342E2A      // subtle grid line
WIRE_RGBA      = 0xFFF0D858      // crisp cyan wireframe edges
PANEL_BG_RGBA  = 0xFF241F1C      // dark 2D workspace panel background
HDR_BG_RGBA    = 0xFF3C332C      // workspace header bar
ACCENT_GREEN   = 0xFF58D068      // ok / active
ACCENT_AMBER   = 0xFF48B0F0      // diff / highlight / paused
ACCENT_RED     = 0xFF4848E8      // playhead / error
ACCENT_CYAN       = 0xFFE8C848      // metric / node accent
FEATURE_EDGE_RGBA = 0xFF1E1A18      // crisp dark charcoal sharp dihedral edge ink
LABEL_BG_RGBA     = 0xFF1C1815      // dark badge pill behind quadrant label
LABEL_FG_RGBA     = 0xFFF0F4F8      // crisp off-white 5x7 quadrant label text
Z_FAR             = 0x7FFFFFFF
SIL_DEPTH_THR     = 650000          // silhouette depth-jump threshold (24-bit Z)
AO_DEPTH_MIN      = 48000           // minimum depth step to filter coplanar jitter & gentle slopes
AO_DEPTH_BAND     = 3500000         // cavity SSAO-lite local occlusion band (24-bit Z)
EDGE_Z_BIAS       = 120000          // sharp feature-edge Z-bias toward camera
COS_22_Q28        = 248889021       // cos(22 deg) * 16384^2 in Q28 fixed-point

// ---- Studio Framebuffer Workspace (96 bytes, backed by 1 contiguous mmap) ----
struct Framebuffer, layout=c
	rgba:        u64                    // +0   *u32[w * h]
	zbuf:        u64                    // +8   *u32[w * h]
	png_scratch: u8[16]                 // +16  png.PngScratch { buf, cap }
	png_out:     u64                    // +32  *u8[png_cap]
	png_cap:     u64                    // +40
	map_base:    u64                    // +48  raw mmap base for clean munmap
	map_len:     u64                    // +56
	width:       u32                    // +64
	height:      u32                    // +68
	_pad0:       u64                    // +72
	_reserved:   u8[16]                 // +80..95
end
assert Framebuffer.SIZE == 96

// ---- Studio Ortho Camera Basis (112 bytes) ----
struct StudioCam, layout=c
	cx:       u64                       // +0   scene center (f64)
	cy:       u64                       // +8
	cz:       u64                       // +16
	rx:       u64                       // +24  right basis vector (f64)
	ry:       u64                       // +32
	rz:       u64                       // +40
	ux:       u64                       // +48  up basis vector (f64)
	uy:       u64                       // +56
	uz:       u64                       // +64
	fx:       u64                       // +72  forward (view-to-eye) vector (f64)
	fy:       u64                       // +80
	fz:       u64                       // +88
	scale:    u64                       // +96  pixels per world unit (f64)
	inv_span: u64                       // +104 1 / (4 * radius) for depth normalization
end
assert StudioCam.SIZE == 112

// ---- Contracts ----

contract fb_init
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract fb_destroy
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract clear
	inputs    abi.arg0
	outputs   none
	clobbers  abi.t0, abi.t1, abi.arg1, abi.arg2, flags
	stack_max 0
	stack_net 0
end

contract cam_setup
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract draw_mesh_viewport
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract edge_pass
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 320
	stack_net 0
end

contract render_single_png
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 1408
	stack_net 0
end

contract render_single_mode_png
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract _studio_preview_grid
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract _studio_preview_scale
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract _studio_preview_section
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract render_quad_png
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 1408
	stack_net 0
end

// Per-quadrant independent free-camera state (64 bytes)
struct QuadCam, layout=c
	yaw:    u64                         // +0   f64 azimuth radians
	pitch:  u64                         // +8   f64 elevation radians [-1.55..+1.55]
	pan_x:  u64                         // +16  f64 world-space target pan offset
	pan_y:  u64                         // +24
	pan_z:  u64                         // +32
	zoom:   u64                         // +40  f64 zoom multiplier (default 1.0)
	flags:  u32                         // +48
	_pad:   u32                         // +52
	_res:   u64                         // +56..63
end
assert QuadCam.SIZE == 64

contract encode_png_rgba8
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile_gp, flags
	stack_max 1024
	stack_net 0
end

contract quad_cams_init
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract cam_from_quad
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract render_quad_free
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 3584
	stack_net 0
end

// Parallel 4-Quadrant + Multi-Band SDF Render Job Descriptor (640 bytes, backwards-compatible!)
struct QuadJob, layout=c
	fb:          u64                    // +0   *StudioFb
	arr:         u64                    // +8   **EditMesh
	mcnt:        u64                    // +16
	qcams:       u64                    // +24  *QuadCam[4]
	sdf_g:       u64                    // +32  *gsdf.SdfGrid (or 0 for triangle Q3)
	hw:          u64                    // +40  split X pixel (default width/2)
	hh:          u64                    // +48  split Y pixel (default height/2)
	sdf_dirty:   u32                    // +56  1 = rebuild 256^3 SDF across 8 Z-slabs this frame
	ws_flags:    u32                    // +60  bit 0 = per-quadrant workspace config active
	scene_inv:   u8[96]                 // +64  combined scene MeshInvariants
	cams:        u8[448]                // +160 precomputed StudioCam[4] (4 * 112B)
	ws_modes:    u8[4]                  // +608 STUDIO_WS_* per quadrant [0..3]
	dirty_mask:  u8                     // +612 bitmask of dirty quadrants (bits 0..3)
	focus_q:     i8                     // +613 focused quadrant 0..3 (-1 = none)
	solo_q:      i8                     // +614 solo quadrant 0..3 (-1 = 2x2 quad)
	sdf_step:    u8                     // +615 coarse-to-fine SDF step (0/1 = 1x1, 2 = 2x2)
	split_x_q16: u32                    // +616 split X in Q16 (0 -> 32768 = 50%)
	split_y_q16: u32                    // +620 split Y in Q16 (0 -> 32768 = 50%)
	rev_arr4:    u64                    // +624 optional *u64[4] per-quad **EditMesh overrides
	rev_cnt4:    u64                    // +632 optional *u64[4] per-quad mesh count overrides
end
assert QuadJob.SIZE == 640

// Per-Quadrant Workspace Configuration Descriptor (48 bytes)
struct QuadWsConfig, layout=c
	ws_modes:    u8[4]                  // +0   STUDIO_WS_* per quadrant [0..3]
	dirty_mask:  u8                     // +4   bitmask of dirty quadrants (bits 0..3)
	focus_q:     i8                     // +5   focused quadrant 0..3 (-1 = none)
	solo_q:      i8                     // +6   solo quadrant 0..3 (-1 = 2x2 quad)
	_pad0:       u8                     // +7
	split_x_q16: u32                    // +8   split X in Q16 (0 -> 32768)
	split_y_q16: u32                    // +12  split Y in Q16 (0 -> 32768)
	rev_arr4:    u64                    // +16  optional *u64[4] per-quad **EditMesh
	rev_cnt4:    u64                    // +24  optional *u64[4] per-quad mesh counts
	param0:      u64                    // +32  optional workspace param0
	param1:      u64                    // +40  optional workspace param1
end
assert QuadWsConfig.SIZE == 48

// Unified Single-Pane Workspace Render Descriptor (80 bytes)
struct StudioPaneDesc, layout=c
	fb:        u64                      // +0   *StudioFb
	vp:        u64                      // +8   *StudioVp
	cam:       u64                      // +16  *StudioCam
	arr:       u64                      // +24  **EditMesh
	cnt:       u64                      // +32  mesh count
	sdf_g:     u64                      // +40  *gsdf.SdfGrid (or 0)
	param0:    u64                      // +48  slice_z_q16 / rev_id / anim_t_ms
	param1:    u64                      // +56  flags_packed / duration_ms
	ws_kind:   u32                      // +64  STUDIO_WS_* (0..10)
	diff_mask: u32                      // +68  bitmask of highlighted meshes (bit i)
	tint_rgba: u32                      // +72  optional tint RGBA8 (default amber if 0)
	_pad0:     u32                      // +76
end
assert StudioPaneDesc.SIZE == 80

contract _studio_compute_scene_aabb
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract clear_viewport
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract edge_pass_viewport
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract fill_rect_viewport
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 160
	stack_net 0
end

contract draw_line_viewport
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract draw_mesh_viewport_mode
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 960
	stack_net 0
end

contract render_sdf_slice_viewport
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract render_uv_atlas_viewport
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract render_diag_viewport
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract render_graph_viewport
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract render_timeline_viewport
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract render_pane_workspace
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

contract quad_set_workspaces
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _studio_quad_vp
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract quad_prepare
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 3584
	stack_net 0
end

contract quad_run_slice
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 3584
	stack_net 0
end

contract quad_finish
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract _studio_cam_fit_2d
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract _studio_draw_line_z_vp
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 160
	stack_net 0
end

contract _studio_build_edge_table
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 320
	stack_net 0
end

contract _studio_draw_sharp_edges
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 320
	stack_net 0
end

contract _studio_draw_quad_label
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 160
	stack_net 0
end

// Open-addressed dihedral edge hash slot (16 bytes)
struct EdgeSlot, layout=c
	key:   u64                          // +0  (min_v << 32) | max_v; 0 = empty
	nx:    u16                          // +8  i16 Q14 face normal X
	ny:    u16                          // +10 i16 Q14 face normal Y
	nz:    u16                          // +12 i16 Q14 face normal Z
	state: u16                          // +14 1=boundary, 2=sharp (>22 deg), 3=smooth
end
assert EdgeSlot.SIZE == 16

// Viewport rect helper struct (16 bytes)
struct StudioVp, layout=c
	x: u32                              // +0
	y: u32                              // +4
	w: u32                              // +8
	h: u32                              // +12
end
assert StudioVp.SIZE == 16

region text

// ---- Framebuffer Lifecycle ----

// studio_fb_init(arg0=*StudioFb, arg1=width, arg2=height) -> ret0=REGI_OK / error
// Allocates one flat mmap covering rgba + zbuf + PngScratch + png_out.
align 4
fb_init:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rgba_sz: u64, scr_sz: u64, png_sz: u64, tot_sz: u64), align 16
			let fb @ abi.s0, w @ abi.s1, h @ abi.s2, base @ abi.s3
			fb = a0
			w = a1
			h = a2

			a0 = fb
			a1 = Framebuffer.SIZE
			invoke mem.zero

			// rgba_sz = w * h * 4 (aligned up to 64)
			t0 = w
			t0 *= h
			t0 <<= 2
			t0 += 63
			movi @t1, 0xFFFFFFFFFFFFFFC0
			t0 &= t1
			mem64[stack + frame.rgba_sz] = t0

			// scr_sz = 16384 + (w*4 + 1) * h (generous PngScratch >= 9216 + scanlines)
			t0 = w
			t0 <<= 2
			t0 += 1
			t0 *= h
			movi @t1, 16384
			t0 += t1
			t0 += 63
			movi @t1, 0xFFFFFFFFFFFFFFC0
			t0 &= t1
			mem64[stack + frame.scr_sz] = t0

			// png_sz = rgba_sz + 65536 (worst-case stored deflate PNG)
			t0 = mem64[stack + frame.rgba_sz]
			movi @t1, 65536
			t0 += t1
			mem64[stack + frame.png_sz] = t0

			// total = rgba_sz*2 + scr_sz + png_sz rounded up to 4096
			t0 = mem64[stack + frame.rgba_sz]
			t0 <<= 1
			t1 = mem64[stack + frame.scr_sz]
			t0 += t1
			t1 = mem64[stack + frame.png_sz]
			t0 += t1
			t0 += 4095
			movi @t1, 0xFFFFFFFFFFFFF000
			t0 &= t1
			mem64[stack + frame.tot_sz] = t0

			a0 = t0
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				base = r0
				mem64[fb + Framebuffer.map_base] = base
				t0 = mem64[stack + frame.tot_sz]
				mem64[fb + Framebuffer.map_len] = t0
				mem32[fb + Framebuffer.width] = w:32
				mem32[fb + Framebuffer.height] = h:32

				mem64[fb + Framebuffer.rgba] = base
				t0 = mem64[stack + frame.rgba_sz]
				base += t0
				mem64[fb + Framebuffer.zbuf] = base
				base += t0
				mem64[fb + Framebuffer.png_scratch + it.ScratchSlice.data] = base
				t0 = mem64[stack + frame.scr_sz]
				mem64[fb + Framebuffer.png_scratch + it.ScratchSlice.length] = t0
				base += t0
				mem64[fb + Framebuffer.png_out] = base
				t0 = mem64[stack + frame.png_sz]
				mem64[fb + Framebuffer.png_cap] = t0

				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// studio_fb_destroy(arg0=*StudioFb)
align 4
fb_destroy:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, abi.s0, align 16
			let fb @ abi.s0
			fb = a0
			a0 = mem64[fb + Framebuffer.map_base]
			if a0 ~= 0 then
				a1 = mem64[fb + Framebuffer.map_len]
				invoke vm.free
			end
			a0 = fb
			a1 = Framebuffer.SIZE
			invoke mem.zero
		end
		ret
	end

// studio_clear(arg0=*StudioFb)
align 4
clear:
	do
		let fb @ abi.arg0, p @ abi.arg1, z @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1

		t0 = mem32[fb + Framebuffer.width]
		t1 = mem32[fb + Framebuffer.height]
		t0 *= t1
		p = mem64[fb + Framebuffer.rgba]
		z = mem64[fb + Framebuffer.zbuf]
		movi @t1, BG_RGBA
		while t0 >u 0 do
			mem32[p] = t1:32
			p += 4
			t0 -= 1
		end

		t0 = mem32[fb + Framebuffer.width]
		t1 = mem32[fb + Framebuffer.height]
		t0 *= t1
		movi @t1, Z_FAR
		while t0 >u 0 do
			mem32[z] = t1:32
			z += 4
			t0 -= 1
		end
		ret
	end

// ---- Shared Fast O(V) Scene AABB Helper ----
// _studio_compute_scene_aabb(arg0=**EditMesh arr, arg1=cnt, arg2=*MeshInvariants out_inv)
align 4
_studio_compute_scene_aabb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tmp_inv: u8[96]), align 16
			let arr @ abi.s0, cnt @ abi.s1, out @ abi.s2, i @ abi.s3
			arr = a0
			cnt = a1
			out = a2

			if cnt == 0 then
				movi @t0, fm.F64_NEG_ONE
				mem64[out + abi0.MeshInvariants.bbox_min_x] = t0
				mem64[out + abi0.MeshInvariants.bbox_min_y] = t0
				mem64[out + abi0.MeshInvariants.bbox_min_z] = t0
				movi @t0, fm.F64_ONE
				mem64[out + abi0.MeshInvariants.bbox_max_x] = t0
				mem64[out + abi0.MeshInvariants.bbox_max_y] = t0
				mem64[out + abi0.MeshInvariants.bbox_max_z] = t0
			elseif arr == 0 then
				movi @t0, fm.F64_NEG_ONE
				mem64[out + abi0.MeshInvariants.bbox_min_x] = t0
				mem64[out + abi0.MeshInvariants.bbox_min_y] = t0
				mem64[out + abi0.MeshInvariants.bbox_min_z] = t0
				movi @t0, fm.F64_ONE
				mem64[out + abi0.MeshInvariants.bbox_max_x] = t0
				mem64[out + abi0.MeshInvariants.bbox_max_y] = t0
				mem64[out + abi0.MeshInvariants.bbox_max_z] = t0
			else
				movi @t0, fm.F64_POS_INF
				mem64[out + abi0.MeshInvariants.bbox_min_x] = t0
				mem64[out + abi0.MeshInvariants.bbox_min_y] = t0
				mem64[out + abi0.MeshInvariants.bbox_min_z] = t0
				movi @t0, fm.F64_NEG_INF
				mem64[out + abi0.MeshInvariants.bbox_max_x] = t0
				mem64[out + abi0.MeshInvariants.bbox_max_y] = t0
				mem64[out + abi0.MeshInvariants.bbox_max_z] = t0

				i = 0
				while i <u cnt do
					t0 = i
					t0 <<= 3
					a0 = mem64[arr + t0]
					if a0 ~= 0 then
						addr_stack @a1, frame.tmp_inv
						invoke em.compute_aabb

						a0 = mem64[out + abi0.MeshInvariants.bbox_min_x]
						addr_stack @a1, frame.tmp_inv
						a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
						r0 = f64_min(a0, a1)
						mem64[out + abi0.MeshInvariants.bbox_min_x] = r0

						a0 = mem64[out + abi0.MeshInvariants.bbox_min_y]
						addr_stack @a1, frame.tmp_inv
						a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
						r0 = f64_min(a0, a1)
						mem64[out + abi0.MeshInvariants.bbox_min_y] = r0

						a0 = mem64[out + abi0.MeshInvariants.bbox_min_z]
						addr_stack @a1, frame.tmp_inv
						a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
						r0 = f64_min(a0, a1)
						mem64[out + abi0.MeshInvariants.bbox_min_z] = r0

						a0 = mem64[out + abi0.MeshInvariants.bbox_max_x]
						addr_stack @a1, frame.tmp_inv
						a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_x]
						r0 = f64_max(a0, a1)
						mem64[out + abi0.MeshInvariants.bbox_max_x] = r0

						a0 = mem64[out + abi0.MeshInvariants.bbox_max_y]
						addr_stack @a1, frame.tmp_inv
						a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_y]
						r0 = f64_max(a0, a1)
						mem64[out + abi0.MeshInvariants.bbox_max_y] = r0

						a0 = mem64[out + abi0.MeshInvariants.bbox_max_z]
						addr_stack @a1, frame.tmp_inv
						a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_z]
						r0 = f64_max(a0, a1)
						mem64[out + abi0.MeshInvariants.bbox_max_z] = r0
					end
					i += 1
				end
			end
		end
		ret
	end

// ---- Viewport-Scoped Clear & Clipped 2D Primitives ----

// studio_clear_vp(arg0=*StudioFb fb, arg1=*StudioVp vp, arg2=bg_rgba32)
// Clears ONLY [vp.x .. vp.x+vp.w-1] x [vp.y .. vp.y+vp.h-1] in fb.rgba (bg or STUDIO_BG_RGBA)
// and resets fb.zbuf in that rect to 0xFFFFFFFF.
align 4
clear_viewport:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(x0: u64, x1: u64, y1: u64, fb_w: u64, bg: u64), align 16
			let fb @ abi.s0, rgba @ abi.s1, zbuf @ abi.s2, y @ abi.s3, row_off @ abi.s4
			fb = a0
			if a2 == 0 then
				movi @a2, BG_RGBA
			end
			mem64[stack + frame.bg] = a2

			t0 = mem32[fb + Framebuffer.width]
			mem64[stack + frame.fb_w] = t0
			t1 = mem32[fb + Framebuffer.height]

			a0 = mem32[a1 + StudioVp.x]
			if a0 <u t0 then
				mem64[stack + frame.x0] = a0
				a2 = mem32[a1 + StudioVp.w]
				a0 += a2
				if a0 >u t0 then
					a0 = t0
				end
				mem64[stack + frame.x1] = a0

				y = mem32[a1 + StudioVp.y]
				if y <u t1 then
					a2 = mem32[a1 + StudioVp.h]
					a0 = y
					a0 += a2
					if a0 >u t1 then
						a0 = t1
					end
					mem64[stack + frame.y1] = a0

					rgba = mem64[fb + Framebuffer.rgba]
					zbuf = mem64[fb + Framebuffer.zbuf]

					a2 = mem64[stack + frame.y1]
					while y <u a2 do
						row_off = y
						t1 = mem64[stack + frame.fb_w]
						row_off *= t1
						a0 = mem64[stack + frame.x0]
						row_off += a0
						row_off <<= 2

						// SIMD fill zbuf row with 0xFFFFFFFF (all 0xFF bytes)
						a0 = zbuf
						a0 += row_off
						a1 = mem64[stack + frame.x1]
						t1 = mem64[stack + frame.x0]
						a1 -= t1
						a1 <<= 2
						a2 = a1
						a1 = 0xFF
						invoke smem.set

						// Fill rgba row with bg_rgba32
						a0 = mem64[stack + frame.x0]
						a1 = mem64[stack + frame.x1]
						t1 = mem64[stack + frame.bg]
						while a0 <u a1 do
							mem32[rgba + row_off] = t1:32
							row_off += 4
							a0 += 1
						end
						y += 1
						a2 = mem64[stack + frame.y1]
					end
				end
			end
		end
		ret
	end

// studio_fill_rect_vp(arg0=*StudioFb fb, arg1=*StudioVp vp, arg2=xy_packed(i32 x | i32 y<<32), arg3=wh_packed(u32 w | u32 h<<32), arg4=rgba32)
align 4
fill_rect_viewport:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(x0: i64, y0: i64, x1: i64, y1: i64, fb_w: u64, col: u64), align 16
			let fb @ abi.s0, vp @ abi.s1, rgba @ abi.s2, y @ abi.s3, col @ abi.s4
			fb = a0
			vp = a1
			col = a4
			mem64[stack + frame.col] = col

			// Unpack signed x0, y0
			t0 = a2
			movi @t1, 0xFFFFFFFF
			t0 &= t1
			movi @t1, 0x80000000
			if t0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				t0 |= t1
			end
			mem64[stack + frame.x0] = t0

			t0 = a2
			t0 >>= 32
			movi @t1, 0x80000000
			if t0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				t0 |= t1
			end
			mem64[stack + frame.y0] = t0

			// Unpack w, h
			a0 = a3
			movi @t1, 0xFFFFFFFF
			a0 &= t1
			a1 = a3
			a1 >>= 32
			if a0 >u 0 then
				if a1 >u 0 then
					t0 = mem64[stack + frame.x0]
					t0 += a0
					mem64[stack + frame.x1] = t0
					t0 = mem64[stack + frame.y0]
					t0 += a1
					mem64[stack + frame.y1] = t0

					// Clip against vp intersected with fb
					t0 = mem32[fb + Framebuffer.width]
					mem64[stack + frame.fb_w] = t0
					a0 = mem32[vp + StudioVp.x]
					a1 = a0
					t1 = mem32[vp + StudioVp.w]
					a1 += t1
					if a1 >u t0 then
						a1 = t0
					end
					t0 = mem64[stack + frame.x0]
					if t0 <s a0 then
						mem64[stack + frame.x0] = a0
					end
					t0 = mem64[stack + frame.x1]
					if t0 >s a1 then
						mem64[stack + frame.x1] = a1
					end

					t0 = mem32[fb + Framebuffer.height]
					a0 = mem32[vp + StudioVp.y]
					a1 = a0
					t1 = mem32[vp + StudioVp.h]
					a1 += t1
					if a1 >u t0 then
						a1 = t0
					end
					t0 = mem64[stack + frame.y0]
					if t0 <s a0 then
						mem64[stack + frame.y0] = a0
					end
					t0 = mem64[stack + frame.y1]
					if t0 >s a1 then
						mem64[stack + frame.y1] = a1
					end

					t0 = mem64[stack + frame.x0]
					t1 = mem64[stack + frame.x1]
					if t0 <s t1 then
						y = mem64[stack + frame.y0]
						a2 = mem64[stack + frame.y1]
						if y <s a2 then
							rgba = mem64[fb + Framebuffer.rgba]
							while y <s a2 do
								t0 = y
								t1 = mem64[stack + frame.fb_w]
								t0 *= t1
								a0 = mem64[stack + frame.x0]
								t0 += a0
								t0 <<= 2
								a1 = mem64[stack + frame.x1]
								while a0 <s a1 do
									mem32[rgba + t0] = col:32
									t0 += 4
									a0 += 1
								end
								y += 1
								a2 = mem64[stack + frame.y1]
							end
						end
					end
				end
			end
		end
		ret
	end

// studio_draw_line_vp(arg0=*StudioFb fb, arg1=*StudioVp vp, arg2=p0_xy_packed, arg3=p1_xy_packed, arg4=rgba32)
// Fast clipped integer Bresenham line drawer in fb.rgba.
align 4
draw_line_viewport:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cx0: i64, cy0: i64, cx1: i64, cy1: i64, x1: i64, y1: i64, dx: i64, dy: i64, sx: i64, sy: i64, fb_w: u64, col: u64, steps: u64), align 16
			let rgba @ abi.s0, lx0 @ abi.s1, ly0 @ abi.s2, err @ abi.s3, col @ abi.s4
			rgba = mem64[a0 + Framebuffer.rgba]
			col = a4
			mem64[stack + frame.col] = col

			// Clip rect = vp intersected with fb
			t0 = mem32[a0 + Framebuffer.width]
			mem64[stack + frame.fb_w] = t0
			t1 = mem32[a1 + StudioVp.x]
			mem64[stack + frame.cx0] = t1
			a4 = mem32[a1 + StudioVp.w]
			t1 += a4
			if t1 >u t0 then
				t1 = t0
			end
			mem64[stack + frame.cx1] = t1

			t0 = mem32[a0 + Framebuffer.height]
			t1 = mem32[a1 + StudioVp.y]
			mem64[stack + frame.cy0] = t1
			a4 = mem32[a1 + StudioVp.h]
			t1 += a4
			if t1 >u t0 then
				t1 = t0
			end
			mem64[stack + frame.cy1] = t1

			// Unpack signed lx0, ly0, x1, y1
			lx0 = a2
			movi @t1, 0xFFFFFFFF
			lx0 &= t1
			movi @t1, 0x80000000
			if lx0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				lx0 |= t1
			end

			ly0 = a2
			ly0 >>= 32
			movi @t1, 0x80000000
			if ly0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				ly0 |= t1
			end

			t0 = a3
			movi @t1, 0xFFFFFFFF
			t0 &= t1
			movi @t1, 0x80000000
			if t0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				t0 |= t1
			end
			mem64[stack + frame.x1] = t0

			t0 = a3
			t0 >>= 32
			movi @t1, 0x80000000
			if t0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				t0 |= t1
			end
			mem64[stack + frame.y1] = t0

			// Trivial off-side reject
			a0 = 0
			t0 = mem64[stack + frame.cx0]
			t1 = mem64[stack + frame.x1]
			if lx0 <s t0 then
				if t1 <s t0 then
					a0 = 1
				end
			end
			t0 = mem64[stack + frame.cx1]
			if lx0 >=s t0 then
				if t1 >=s t0 then
					a0 = 1
				end
			end
			t0 = mem64[stack + frame.cy0]
			t1 = mem64[stack + frame.y1]
			if ly0 <s t0 then
				if t1 <s t0 then
					a0 = 1
				end
			end
			t0 = mem64[stack + frame.cy1]
			if ly0 >=s t0 then
				if t1 >=s t0 then
					a0 = 1
				end
			end

			if a0 == 0 then
				// dx = abs(x1 - lx0), sx = (lx0 < x1) ? 1 : -1
				t0 = mem64[stack + frame.x1]
				t0 -= lx0
				if t0 <s 0 then
					t0 = -t0
					t1 = -1
				else
					t1 = 1
				end
				mem64[stack + frame.dx] = t0
				mem64[stack + frame.sx] = t1

				// dy = -abs(y1 - ly0), sy = (ly0 < y1) ? 1 : -1
				t0 = mem64[stack + frame.y1]
				t0 -= ly0
				if t0 <s 0 then
					t1 = -1
				else
					t0 = -t0
					t1 = 1
				end
				mem64[stack + frame.dy] = t0
				mem64[stack + frame.sy] = t1

				err = mem64[stack + frame.dx]
				err += t0

				// Bound max steps so degenerate far-off-screen lines can never stall
				t1 = mem64[stack + frame.dx]
				t1 -= t0
				t1 += 1
				movi @a0, 8192
				if t1 >u a0 then
					t1 = a0
				end
				mem64[stack + frame.steps] = t1

				while t1 >u 0 do
					t0 = mem64[stack + frame.cx0]
					if lx0 >=s t0 then
						t0 = mem64[stack + frame.cx1]
						if lx0 <s t0 then
							t0 = mem64[stack + frame.cy0]
							if ly0 >=s t0 then
								t0 = mem64[stack + frame.cy1]
								if ly0 <s t0 then
									t0 = ly0
									a0 = mem64[stack + frame.fb_w]
									t0 *= a0
									t0 += lx0
									t0 <<= 2
									mem32[rgba + t0] = col:32
								end
							end
						end
					end

					a0 = mem64[stack + frame.x1]
					if lx0 == a0 then
						a1 = mem64[stack + frame.y1]
						if ly0 == a1 then
							t1 = 0
						end
					end

					if t1 >u 0 then
						a0 = err
						a0 += err                   // e2 = 2 * err
						a1 = mem64[stack + frame.dy]
						if a0 >=s a1 then
							err += a1
							a1 = mem64[stack + frame.sx]
							lx0 += a1
						end
						a1 = mem64[stack + frame.dx]
						if a0 <=s a1 then
							err += a1
							a1 = mem64[stack + frame.sy]
							ly0 += a1
						end
						t1 -= 1
					end
				end
			end
		end
		ret
	end

// ---- Auto-Framed Orthographic Camera Setup ----

// studio_cam_setup(arg0=*StudioCam, arg1=*MeshInvariants scene_bbox, arg2=vp_dim_u64, arg3=view_preset)
align 4
cam_setup:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ext_x: u64, ext_y: u64, ext_z: u64, radius: u64), align 16
			let cam @ abi.s0, inv @ abi.s1, vpdim @ abi.s2, preset @ abi.s3
			cam = a0
			inv = a1
			vpdim = a2
			preset = a3

			// Scene center = (min + max) * 0.5
			a0 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
			a1 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
			r0 = f64_add(a0, a1)
			a0 := r0
			movi @a1, fm.F64_HALF
			r0 = f64_mul(a0, a1)
			mem64[cam + StudioCam.cx] = r0

			a0 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
			a1 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
			r0 = f64_add(a0, a1)
			a0 := r0
			movi @a1, fm.F64_HALF
			r0 = f64_mul(a0, a1)
			mem64[cam + StudioCam.cy] = r0

			a0 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
			a1 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
			r0 = f64_add(a0, a1)
			a0 := r0
			movi @a1, fm.F64_HALF
			r0 = f64_mul(a0, a1)
			mem64[cam + StudioCam.cz] = r0

			// Bounding sphere radius = 0.5 * sqrt(dx^2 + dy^2 + dz^2) (clamped >= 1e-3)
			a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
			a1 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = r0
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.ext_x] = r0

			a0 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
			a1 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = r0
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.ext_y] = r0

			a0 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
			a1 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = r0
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.ext_z] = r0

			a0 = mem64[stack + frame.ext_x]
			a1 = mem64[stack + frame.ext_y]
			r0 = f64_add(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.ext_z]
			r0 = f64_add(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)
			a0 := r0
			movi @a1, fm.F64_HALF
			r0 = f64_mul(a0, a1)
			a0 := r0
			movi @a1, 0x3F50624DD2F1A9FC        // 0.001
			r0 = f64_max(a0, a1)
			mem64[stack + frame.radius] = r0

			// scale = (vpdim * 0.42) / radius
			a0 = vpdim
			r0 = i64_to_f64(a0)
			a0 := r0
			movi @a1, 0x3FDAE147AE147AE1        // 0.42
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.radius]
			r0 = f64_div(a0, a1)
			mem64[cam + StudioCam.scale] = r0

			// inv_span = 1.0 / (4.0 * radius)
			a0 = mem64[stack + frame.radius]
			movi @a1, 0x4010000000000000        // 4.0
			r0 = f64_mul(a0, a1)
			a1 = r0
			movi @a0, fm.F64_ONE
			r0 = f64_div(a0, a1)
			mem64[cam + StudioCam.inv_span] = r0

			// Basis vectors for the seven presets (right-handed: right x up = forward toward eye)
			t1 = 0
			match preset
				when ViewPreset.FRONT then
					// Eye at -Y: right=(+1,0,0), up=(0,0,+1), fwd=(0,-1,0)
					movi @t0, fm.F64_ONE
					mem64[cam + StudioCam.rx] = t0
					mem64[cam + StudioCam.ry] = t1
					mem64[cam + StudioCam.rz] = t1
					mem64[cam + StudioCam.ux] = t1
					mem64[cam + StudioCam.uy] = t1
					mem64[cam + StudioCam.uz] = t0
					movi @t0, fm.F64_NEG_ONE
					mem64[cam + StudioCam.fx] = t1
					mem64[cam + StudioCam.fy] = t0
					mem64[cam + StudioCam.fz] = t1
				when ViewPreset.RIGHT then
					// Eye at +X: right=(0,+1,0), up=(0,0,+1), fwd=(+1,0,0)
					movi @t0, fm.F64_ONE
					mem64[cam + StudioCam.rx] = t1
					mem64[cam + StudioCam.ry] = t0
					mem64[cam + StudioCam.rz] = t1
					mem64[cam + StudioCam.ux] = t1
					mem64[cam + StudioCam.uy] = t1
					mem64[cam + StudioCam.uz] = t0
					mem64[cam + StudioCam.fx] = t0
					mem64[cam + StudioCam.fy] = t1
					mem64[cam + StudioCam.fz] = t1
				when ViewPreset.TOP then
					// Eye at +Z: right=(+1,0,0), up=(0,+1,0), fwd=(0,0,+1)
					movi @t0, fm.F64_ONE
					mem64[cam + StudioCam.rx] = t0
					mem64[cam + StudioCam.ry] = t1
					mem64[cam + StudioCam.rz] = t1
					mem64[cam + StudioCam.ux] = t1
					mem64[cam + StudioCam.uy] = t0
					mem64[cam + StudioCam.uz] = t1
					mem64[cam + StudioCam.fx] = t1
					mem64[cam + StudioCam.fy] = t1
					mem64[cam + StudioCam.fz] = t0
				when ViewPreset.BACK then
					// Eye at +Y (-Y view): right=(-1,0,0), up=(0,0,+1), fwd=(0,+1,0)
					movi @t0, fm.F64_NEG_ONE
					mem64[cam + StudioCam.rx] = t0
					mem64[cam + StudioCam.ry] = t1
					mem64[cam + StudioCam.rz] = t1
					movi @t0, fm.F64_ONE
					mem64[cam + StudioCam.ux] = t1
					mem64[cam + StudioCam.uy] = t1
					mem64[cam + StudioCam.uz] = t0
					mem64[cam + StudioCam.fx] = t1
					mem64[cam + StudioCam.fy] = t0
					mem64[cam + StudioCam.fz] = t1
				when ViewPreset.LEFT then
					// Eye at -X (+X view from -X side): right=(0,-1,0), up=(0,0,+1), fwd=(-1,0,0)
					movi @t0, fm.F64_NEG_ONE
					mem64[cam + StudioCam.rx] = t1
					mem64[cam + StudioCam.ry] = t0
					mem64[cam + StudioCam.rz] = t1
					movi @t0, fm.F64_ONE
					mem64[cam + StudioCam.ux] = t1
					mem64[cam + StudioCam.uy] = t1
					mem64[cam + StudioCam.uz] = t0
					movi @t0, fm.F64_NEG_ONE
					mem64[cam + StudioCam.fx] = t0
					mem64[cam + StudioCam.fy] = t1
					mem64[cam + StudioCam.fz] = t1
				when ViewPreset.BOTTOM then
					// Eye at -Z: right=(+1,0,0), up=(0,-1,0), fwd=(0,0,-1)
					movi @t0, fm.F64_ONE
					mem64[cam + StudioCam.rx] = t0
					mem64[cam + StudioCam.ry] = t1
					mem64[cam + StudioCam.rz] = t1
					mem64[cam + StudioCam.ux] = t1
					mem64[cam + StudioCam.uz] = t1
					mem64[cam + StudioCam.fx] = t1
					mem64[cam + StudioCam.fy] = t1
					movi @t0, fm.F64_NEG_ONE
					mem64[cam + StudioCam.uy] = t0
					mem64[cam + StudioCam.fz] = t0
				else
					// STUDIO_VIEW_ISO: eye toward (+0.612372, -0.612372, +0.500000)
					// right = (+0.707107, +0.707107, 0)
					// up    = (-0.353553, +0.353553, +0.866025)
					movi @t0, 0x3FE6A09E667F3BCD    // +0.70710678
					mem64[cam + StudioCam.rx] = t0
					mem64[cam + StudioCam.ry] = t0
					mem64[cam + StudioCam.rz] = t1

					movi @t0, 0xBFD6A09E667F3BCD    // -0.35355339
					mem64[cam + StudioCam.ux] = t0
					movi @t0, 0x3FD6A09E667F3BCD    // +0.35355339
					mem64[cam + StudioCam.uy] = t0
					movi @t0, 0x3FEBB67AE8584CAA    // +0.86602540
					mem64[cam + StudioCam.uz] = t0

					movi @t0, 0x3FE3988E1409212E    // +0.61237244
					mem64[cam + StudioCam.fx] = t0
					movi @t0, 0xBFE3988E1409212E    // -0.61237244
					mem64[cam + StudioCam.fy] = t0
					movi @t0, fm.F64_HALF           // +0.5
					mem64[cam + StudioCam.fz] = t0
			end
		end
		ret
	end

// _studio_cam_fit_2d(arg0=*StudioCam cam, arg1=**EditMesh arr, arg2=cnt, arg3=vp_w, arg4=vp_h)
// Projects all mesh vertices onto cam's (right, up, fwd) basis to compute exact 2D (u, v) bounds,
// centers cam at the 2D+depth midpoint, and sets cam.scale so the scene fills ~86% of the viewport.
align 4
_studio_cam_fit_2d:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vp_w: u64, vp_h: u64, u_min: u64, u_max: u64, v_min: u64, v_max: u64, f_min: u64, f_max: u64, vi: u64, has_v: u64, pt: u8[24], tmp0: u64, tmp1: u64), align 16
			let cam @ abi.s0, arr @ abi.s1, cnt @ abi.s2, mi @ abi.s3, mp @ abi.s4
			cam = a0
			arr = a1
			cnt = a2
			mem64[stack + frame.vp_w] = a3
			mem64[stack + frame.vp_h] = a4

			if arr ~= 0 then
				if cnt >u 0 then
					movi @t0, fm.F64_POS_INF
					mem64[stack + frame.u_min] = t0
					mem64[stack + frame.v_min] = t0
					mem64[stack + frame.f_min] = t0
					movi @t0, fm.F64_NEG_INF
					mem64[stack + frame.u_max] = t0
					mem64[stack + frame.v_max] = t0
					mem64[stack + frame.f_max] = t0
					t0 = 0
					mem64[stack + frame.has_v] = t0

					mi = 0
					while mi <u cnt do
						t0 = mi
						t0 <<= 3
						mp = mem64[arr + t0]
						if mp ~= 0 then
							t0 = 0
							mem64[stack + frame.vi] = t0
							t1 = mem32[mp + abi0.EditMesh.vert_count]
							while t0 <u t1 do
								t1 = t0
								t1 <<= 3
								addr_stack @a2, frame.pt
								a0 = mem64[mp + abi0.EditMesh.verts_x]
								a0 = mem64[a0 + t1]
								mem64[a2 + fm.Vec3f64.x] = a0
								a0 = mem64[mp + abi0.EditMesh.verts_y]
								a0 = mem64[a0 + t1]
								mem64[a2 + fm.Vec3f64.y] = a0
								a0 = mem64[mp + abi0.EditMesh.verts_z]
								a0 = mem64[a0 + t1]
								mem64[a2 + fm.Vec3f64.z] = a0

								// pu = dot(pt, cam.right)
								addr_stack @a0, frame.pt
								a1 = cam
								a1 += StudioCam.rx
								invoke fm.vec3_dot
								mem64[stack + frame.tmp0] = r0
								a1 = r0
								a0 = mem64[stack + frame.u_min]
								r0 = f64_min(a0, a1)
								mem64[stack + frame.u_min] = r0
								a0 = mem64[stack + frame.u_max]
								a1 = mem64[stack + frame.tmp0]
								r0 = f64_max(a0, a1)
								mem64[stack + frame.u_max] = r0

								// pv = dot(pt, cam.up)
								addr_stack @a0, frame.pt
								a1 = cam
								a1 += StudioCam.ux
								invoke fm.vec3_dot
								mem64[stack + frame.tmp0] = r0
								a1 = r0
								a0 = mem64[stack + frame.v_min]
								r0 = f64_min(a0, a1)
								mem64[stack + frame.v_min] = r0
								a0 = mem64[stack + frame.v_max]
								a1 = mem64[stack + frame.tmp0]
								r0 = f64_max(a0, a1)
								mem64[stack + frame.v_max] = r0

								// pf = dot(pt, cam.fwd)
								addr_stack @a0, frame.pt
								a1 = cam
								a1 += StudioCam.fx
								invoke fm.vec3_dot
								mem64[stack + frame.tmp0] = r0
								a1 = r0
								a0 = mem64[stack + frame.f_min]
								r0 = f64_min(a0, a1)
								mem64[stack + frame.f_min] = r0
								a0 = mem64[stack + frame.f_max]
								a1 = mem64[stack + frame.tmp0]
								r0 = f64_max(a0, a1)
								mem64[stack + frame.f_max] = r0

								t0 = 1
								mem64[stack + frame.has_v] = t0

								t0 = mem64[stack + frame.vi]
								t0 += 1
								mem64[stack + frame.vi] = t0
								t1 = mem32[mp + abi0.EditMesh.vert_count]
							end
						end
						mi += 1
					end

					t0 = mem64[stack + frame.has_v]
					if t0 ~= 0 then
						// du = max(u_max - u_min, 0.001), dv = max(v_max - v_min, 0.001)
						a0 = mem64[stack + frame.u_max]
						a1 = mem64[stack + frame.u_min]
						r0 = f64_sub(a0, a1)
						a0 := r0
						movi @a1, 0x3F50624DD2F1A9FC    // 0.001
						r0 = f64_max(a0, a1)
						mem64[stack + frame.tmp0] = r0

						a0 = mem64[stack + frame.v_max]
						a1 = mem64[stack + frame.v_min]
						r0 = f64_sub(a0, a1)
						a0 := r0
						movi @a1, 0x3F50624DD2F1A9FC    // 0.001
						r0 = f64_max(a0, a1)
						mem64[stack + frame.tmp1] = r0

						// scale = min((vp_w * 0.86) / du, (vp_h * 0.86) / dv)
						a0 = mem64[stack + frame.vp_w]
						r0 = i64_to_f64(a0)
						a0 := r0
						movi @a1, 0x3FEB851EB851EB85    // 0.86
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.tmp0]
						r0 = f64_div(a0, a1)
						mem64[stack + frame.tmp0] = r0

						a0 = mem64[stack + frame.vp_h]
						r0 = i64_to_f64(a0)
						a0 := r0
						movi @a1, 0x3FEB851EB851EB85    // 0.86
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.tmp1]
						r0 = f64_div(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.tmp0]
						r0 = f64_min(a0, a1)
						mem64[cam + StudioCam.scale] = r0

						// Midpoints u_mid, v_mid, f_mid (stored back in u_min, v_min, f_min)
						a0 = mem64[stack + frame.u_min]
						a1 = mem64[stack + frame.u_max]
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, fm.F64_HALF
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.u_min] = r0

						a0 = mem64[stack + frame.v_min]
						a1 = mem64[stack + frame.v_max]
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, fm.F64_HALF
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.v_min] = r0

						a0 = mem64[stack + frame.f_min]
						a1 = mem64[stack + frame.f_max]
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, fm.F64_HALF
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.f_min] = r0

						// cam.cx = u_mid*rx + v_mid*ux + f_mid*fx
						a0 = mem64[stack + frame.u_min]
						a1 = mem64[cam + StudioCam.rx]
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.tmp0] = r0
						a0 = mem64[stack + frame.v_min]
						a1 = mem64[cam + StudioCam.ux]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.tmp0]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.tmp0] = r0
						a0 = mem64[stack + frame.f_min]
						a1 = mem64[cam + StudioCam.fx]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.tmp0]
						r0 = f64_add(a0, a1)
						mem64[cam + StudioCam.cx] = r0

						// cam.cy = u_mid*ry + v_mid*uy + f_mid*fy
						a0 = mem64[stack + frame.u_min]
						a1 = mem64[cam + StudioCam.ry]
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.tmp0] = r0
						a0 = mem64[stack + frame.v_min]
						a1 = mem64[cam + StudioCam.uy]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.tmp0]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.tmp0] = r0
						a0 = mem64[stack + frame.f_min]
						a1 = mem64[cam + StudioCam.fy]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.tmp0]
						r0 = f64_add(a0, a1)
						mem64[cam + StudioCam.cy] = r0

						// cam.cz = u_mid*rz + v_mid*uz + f_mid*fz
						a0 = mem64[stack + frame.u_min]
						a1 = mem64[cam + StudioCam.rz]
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.tmp0] = r0
						a0 = mem64[stack + frame.v_min]
						a1 = mem64[cam + StudioCam.uz]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.tmp0]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.tmp0] = r0
						a0 = mem64[stack + frame.f_min]
						a1 = mem64[cam + StudioCam.fz]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.tmp0]
						r0 = f64_add(a0, a1)
						mem64[cam + StudioCam.cz] = r0
					end
				end
			end
		end
		ret
	end

// ---- Sharp Dihedral Feature-Edge Overlay Helpers (O(T) Open-Addressed Hash + Z-Tested Lines) ----

// _studio_draw_line_z_vp(arg0=*StudioFb, arg1=*StudioVp, arg2=p0_xy, arg3=p1_xy, arg4=z0_z1_packed, arg5=rgba32)
// Fast clipped integer Bresenham line drawer with linear Z interpolation and EDGE_Z_BIAS toward camera.
// Reads fb.zbuf without overwriting it so edge_pass_viewport depth remains uncorrupted.
align 4
_studio_draw_line_z_vp:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cx0: i64, cy0: i64, cx1: i64, cy1: i64, x1: i64, y1: i64, dx: i64, dy: i64, sx: i64, sy: i64, fb_w: u64, col: u64, zbuf: u64, dz_fp: i64), align 16
			let rgba @ abi.s0, lx0 @ abi.s1, ly0 @ abi.s2, err @ abi.s3, z_fp @ abi.s4
			rgba = mem64[a0 + Framebuffer.rgba]
			t0 = mem64[a0 + Framebuffer.zbuf]
			mem64[stack + frame.zbuf] = t0
			mem64[stack + frame.col] = a5

			// Clip rect = vp intersected with fb
			t0 = mem32[a0 + Framebuffer.width]
			mem64[stack + frame.fb_w] = t0
			t1 = mem32[a1 + StudioVp.x]
			mem64[stack + frame.cx0] = t1
			a5 = mem32[a1 + StudioVp.w]
			t1 += a5
			if t1 >u t0 then
				t1 = t0
			end
			mem64[stack + frame.cx1] = t1

			t0 = mem32[a0 + Framebuffer.height]
			t1 = mem32[a1 + StudioVp.y]
			mem64[stack + frame.cy0] = t1
			a5 = mem32[a1 + StudioVp.h]
			t1 += a5
			if t1 >u t0 then
				t1 = t0
			end
			mem64[stack + frame.cy1] = t1

			// Unpack signed lx0, ly0, x1, y1
			lx0 = a2
			movi @t1, 0xFFFFFFFF
			lx0 &= t1
			movi @t1, 0x80000000
			if lx0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				lx0 |= t1
			end

			ly0 = a2
			ly0 >>= 32
			movi @t1, 0x80000000
			if ly0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				ly0 |= t1
			end

			t0 = a3
			movi @t1, 0xFFFFFFFF
			t0 &= t1
			movi @t1, 0x80000000
			if t0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				t0 |= t1
			end
			mem64[stack + frame.x1] = t0

			t0 = a3
			t0 >>= 32
			movi @t1, 0x80000000
			if t0 >=u t1 then
				movi @t1, 0xFFFFFFFF00000000
				t0 |= t1
			end
			mem64[stack + frame.y1] = t0

			// Unpack z0 (low32) and z1 (high32)
			z_fp = a4
			movi @t1, 0xFFFFFFFF
			z_fp &= t1
			a3 = a4
			a3 >>= 32                           // a3 = z1

			// Trivial off-side reject
			a0 = 0
			t0 = mem64[stack + frame.cx0]
			t1 = mem64[stack + frame.x1]
			if lx0 <s t0 then
				if t1 <s t0 then
					a0 = 1
				end
			end
			t0 = mem64[stack + frame.cx1]
			if lx0 >=s t0 then
				if t1 >=s t0 then
					a0 = 1
				end
			end
			t0 = mem64[stack + frame.cy0]
			t1 = mem64[stack + frame.y1]
			if ly0 <s t0 then
				if t1 <s t0 then
					a0 = 1
				end
			end
			t0 = mem64[stack + frame.cy1]
			if ly0 >=s t0 then
				if t1 >=s t0 then
					a0 = 1
				end
			end

			if a0 == 0 then
				// dx = abs(x1 - lx0), sx = (lx0 < x1) ? 1 : -1
				t0 = mem64[stack + frame.x1]
				t0 -= lx0
				if t0 <s 0 then
					t0 = -t0
					t1 = -1
				else
					t1 = 1
				end
				mem64[stack + frame.dx] = t0
				mem64[stack + frame.sx] = t1

				// dy = -abs(y1 - ly0), sy = (ly0 < y1) ? 1 : -1
				t0 = mem64[stack + frame.y1]
				t0 -= ly0
				if t0 <s 0 then
					t1 = -1
				else
					t0 = -t0
					t1 = 1
				end
				mem64[stack + frame.dy] = t0
				mem64[stack + frame.sy] = t1

				err = mem64[stack + frame.dx]
				err += t0

				// major_steps = max(dx, -dy)
				a1 = mem64[stack + frame.dx]
				t1 = t0
				t1 = -t1
				if t1 >u a1 then
					a1 = t1
				end

				// Linear depth step dz_fp = ((z1 - z0) << 16) / major_steps
				if a1 >u 0 then
					a0 = a3
					a0 -= z_fp
					a0 <<= 16
					invoke mops.div_s64_checked
					mem64[stack + frame.dz_fp] = r0
				else
					t0 = 0
					mem64[stack + frame.dz_fp] = t0
				end
				z_fp <<= 16

				// a5 = steps_remaining (capped at 8192)
				a5 = mem64[stack + frame.dx]
				t1 = mem64[stack + frame.dy]
				t1 = -t1
				if t1 >u a5 then
					a5 = t1
				end
				a5 += 1
				movi @t0, 8192
				if a5 >u t0 then
					a5 = t0
				end

				while a5 >u 0 do
					t0 = mem64[stack + frame.cx0]
					if lx0 >=s t0 then
						t0 = mem64[stack + frame.cx1]
						if lx0 <s t0 then
							t0 = mem64[stack + frame.cy0]
							if ly0 >=s t0 then
								t0 = mem64[stack + frame.cy1]
								if ly0 <s t0 then
									t0 = ly0
									a0 = mem64[stack + frame.fb_w]
									t0 *= a0
									t0 += lx0
									t0 <<= 2

									// Z-test with camera-facing bias (without overwriting zbuf!)
									a1 = z_fp
									a1 >>= 16
									movi @a2, EDGE_Z_BIAS
									if a1 >u a2 then
										a1 -= a2
									else
										a1 = 0
									end
									a3 = mem64[stack + frame.zbuf]
									a4 = mem32[a3 + t0]
									if a1 <=u a4 then
										a2 = mem64[stack + frame.col]
										mem32[rgba + t0] = a2:32
									end
								end
							end
						end
					end

					a0 = mem64[stack + frame.x1]
					if lx0 == a0 then
						a1 = mem64[stack + frame.y1]
						if ly0 == a1 then
							a5 = 0
						end
					end

					if a5 >u 0 then
						a0 = err
						a0 += err
						a1 = mem64[stack + frame.dy]
						if a0 >=s a1 then
							err += a1
							a1 = mem64[stack + frame.sx]
							lx0 += a1
						end
						a1 = mem64[stack + frame.dx]
						if a0 <=s a1 then
							err += a1
							a1 = mem64[stack + frame.sy]
							ly0 += a1
						end
						a1 = mem64[stack + frame.dz_fp]
						z_fp += a1
						a5 -= 1
					end
				end
			end
		end
		ret
	end

// _studio_build_edge_table(arg0=*EditMesh mp, arg1=*u64 out_meta3)
// Builds an O(T) open-addressed edge hash table sized to next_pow2(tri_count * 6) via vm.alloc_rw.
// Writes out_meta3 = [tab_ptr, cap_slots, alloc_bytes] (zeros on empty or OOM).
align 4
_studio_build_edge_table:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], vi0: u64, vi1: u64, vi2: u64, nx_q: i64, ny_q: i64, nz_q: i64), align 16
			let mp @ abi.s0, out @ abi.s1, tab @ abi.s2, mask @ abi.s3, tri_i @ abi.s4
			mp = a0
			out = a1

			t0 = 0
			mem64[out + 0] = t0
			mem64[out + 8] = t0
			mem64[out + 16] = t0

			t1 = mem32[mp + abi0.EditMesh.tri_count]
			if t1 >u 0 then
				// cap = next_pow2(tri_count * 6), minimum 16 slots
				t0 = t1
				a0 = 6
				t0 *= a0
				a0 = 16
				while a0 <u t0 do
					a0 <<= 1
				end
				mem64[out + 8] = a0
				mask = a0
				mask -= 1

				// alloc_sz = page_align(cap * 16)
				a0 <<= 4
				a0 += 4095
				movi @t0, 0xFFFFFFFFFFFFF000
				a0 &= t0
				mem64[out + 16] = a0
				invoke vm.alloc_rw
				if r0 ~= 0 then
					tab = r0
					mem64[out + 0] = tab

					tri_i = 0
					t1 = mem32[mp + abi0.EditMesh.tri_count]
					while tri_i <u t1 do
						t0 = tri_i
						t0 <<= 2

						// Load vi0, vi1, vi2
						a0 = mem64[mp + abi0.EditMesh.tris_i0]
						a1 = mem32[a0 + t0]
						mem64[stack + frame.vi0] = a1
						a0 = mem64[mp + abi0.EditMesh.tris_i1]
						a2 = mem32[a0 + t0]
						mem64[stack + frame.vi1] = a2
						a0 = mem64[mp + abi0.EditMesh.tris_i2]
						a3 = mem32[a0 + t0]
						mem64[stack + frame.vi2] = a3

						// Load v0 into frame.v0
						a1 <<= 3
						addr_stack @t0, frame.v0
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						a4 = mem64[a0 + a1]
						mem64[t0 + fm.Vec3f64.x] = a4
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						a4 = mem64[a0 + a1]
						mem64[t0 + fm.Vec3f64.y] = a4
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a4 = mem64[a0 + a1]
						mem64[t0 + fm.Vec3f64.z] = a4

						// e1 = v1 - v0
						a2 = mem64[stack + frame.vi1]
						a2 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						a0 = mem64[a0 + a2]
						addr_stack @t0, frame.v0
						a1 = mem64[t0 + fm.Vec3f64.x]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.e1
						mem64[t0 + fm.Vec3f64.x] = r0

						a2 = mem64[stack + frame.vi1]
						a2 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						a0 = mem64[a0 + a2]
						addr_stack @t0, frame.v0
						a1 = mem64[t0 + fm.Vec3f64.y]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.e1
						mem64[t0 + fm.Vec3f64.y] = r0

						a2 = mem64[stack + frame.vi1]
						a2 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a0 = mem64[a0 + a2]
						addr_stack @t0, frame.v0
						a1 = mem64[t0 + fm.Vec3f64.z]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.e1
						mem64[t0 + fm.Vec3f64.z] = r0

						// e2 = v2 - v0
						a2 = mem64[stack + frame.vi2]
						a2 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						a0 = mem64[a0 + a2]
						addr_stack @t0, frame.v0
						a1 = mem64[t0 + fm.Vec3f64.x]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.e2
						mem64[t0 + fm.Vec3f64.x] = r0

						a2 = mem64[stack + frame.vi2]
						a2 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						a0 = mem64[a0 + a2]
						addr_stack @t0, frame.v0
						a1 = mem64[t0 + fm.Vec3f64.y]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.e2
						mem64[t0 + fm.Vec3f64.y] = r0

						a2 = mem64[stack + frame.vi2]
						a2 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a0 = mem64[a0 + a2]
						addr_stack @t0, frame.v0
						a1 = mem64[t0 + fm.Vec3f64.z]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.e2
						mem64[t0 + fm.Vec3f64.z] = r0

						addr_stack @a0, frame.e1
						addr_stack @a1, frame.e2
						addr_stack @a2, frame.nrm
						invoke fm.vec3_cross
						addr_stack @a0, frame.nrm
						addr_stack @a1, frame.nrm
						invoke fm.vec3_norm

						if r0 ~= 0 then
							// Quantize unit normal to Q14 i16 [-16384..+16384]
							addr_stack @t0, frame.nrm
							a0 = mem64[t0 + fm.Vec3f64.x]
							movi @a1, 0x40D0000000000000    // 16384.0
							r0 = f64_mul(a0, a1)
							a0 := r0
							r0 = f64_to_i64(a0)
							mem64[stack + frame.nx_q] = r0

							addr_stack @t0, frame.nrm
							a0 = mem64[t0 + fm.Vec3f64.y]
							movi @a1, 0x40D0000000000000
							r0 = f64_mul(a0, a1)
							a0 := r0
							r0 = f64_to_i64(a0)
							mem64[stack + frame.ny_q] = r0

							addr_stack @t0, frame.nrm
							a0 = mem64[t0 + fm.Vec3f64.z]
							movi @a1, 0x40D0000000000000
							r0 = f64_mul(a0, a1)
							a0 := r0
							r0 = f64_to_i64(a0)
							mem64[stack + frame.nz_q] = r0

							// Insert the 3 undirected triangle edges into the hash table (pure integer loop)
							a5 = 0
							while a5 <u 3 do
								if a5 == 0 then
									a0 = mem64[stack + frame.vi0]
									a1 = mem64[stack + frame.vi1]
								elseif a5 == 1 then
									a0 = mem64[stack + frame.vi1]
									a1 = mem64[stack + frame.vi2]
								else
									a0 = mem64[stack + frame.vi2]
									a1 = mem64[stack + frame.vi0]
								end
								if a0 ~= a1 then
									if a0 >u a1 then
										t0 = a0
										a0 = a1
										a1 = t0
									end
									a0 <<= 32
									a0 |= a1                // a0 = canonical edge key != 0

									// SplitMix hash -> slot index a1
									a1 = a0
									t0 = a1
									t0 >>= 33
									a1 ^= t0
									movi @t0, 0xFF51AFD7ED558CCD
									a1 *= t0
									t0 = a1
									t0 >>= 33
									a1 ^= t0
									a1 &= mask

									a4 = 1                  // probing flag
									while a4 ~= 0 do
										a2 = a1
										a2 <<= 4
										a2 += tab           // a2 = *EdgeSlot
										t0 = mem64[a2 + EdgeSlot.key]
										if t0 == 0 then
											mem64[a2 + EdgeSlot.key] = a0
											t1 = mem64[stack + frame.nx_q]
											mem16[a2 + EdgeSlot.nx] = t1
											t1 = mem64[stack + frame.ny_q]
											mem16[a2 + EdgeSlot.ny] = t1
											t1 = mem64[stack + frame.nz_q]
											mem16[a2 + EdgeSlot.nz] = t1
											t1 = 1
											mem16[a2 + EdgeSlot.state] = t1
											a4 = 0
										elseif t0 == a0 then
											t1 = mem16[a2 + EdgeSlot.state]
											if t1 == 1 then
												// Compute Q28 dot(n1, n2) = snx*nx_q + sny*ny_q + snz*nz_q
												a3 = mem16[a2 + EdgeSlot.nx]
												movi @t0, 32768
												if a3 >=u t0 then
													movi @t0, 0xFFFFFFFFFFFF0000
													a3 |= t0
												end
												t0 = mem64[stack + frame.nx_q]
												a3 *= t0

												t1 = mem16[a2 + EdgeSlot.ny]
												movi @t0, 32768
												if t1 >=u t0 then
													movi @t0, 0xFFFFFFFFFFFF0000
													t1 |= t0
												end
												t0 = mem64[stack + frame.ny_q]
												t1 *= t0
												a3 += t1

												t1 = mem16[a2 + EdgeSlot.nz]
												movi @t0, 32768
												if t1 >=u t0 then
													movi @t0, 0xFFFFFFFFFFFF0000
													t1 |= t0
												end
												t0 = mem64[stack + frame.nz_q]
												t1 *= t0
												a3 += t1

												movi @t0, COS_22_Q28
												if a3 <s t0 then
													t1 = 2          // sharp dihedral (> 22 deg)
												else
													t1 = 3          // smooth
												end
												mem16[a2 + EdgeSlot.state] = t1
											elseif t1 == 3 then
												t1 = 2              // non-manifold (3+ tris) -> sharp
												mem16[a2 + EdgeSlot.state] = t1
											end
											a4 = 0
										else
											a1 += 1
											a1 &= mask
										end
									end
								end
								a5 += 1
							end
						end

						tri_i += 1
						t1 = mem32[mp + abi0.EditMesh.tri_count]
					end
				end
			end
		end
		ret
	end

// _studio_draw_sharp_edges(arg0=*StudioFb, arg1=*EditMesh, arg2=*StudioCam, arg3=*StudioVp, arg4=tab, arg5=cap)
// Projects and draws all sharp dihedral (state==2) and boundary (state==1) edges with Z-testing + camera bias.
align 4
_studio_draw_sharp_edges:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v: u8[24], vp_cx: u64, vp_cy: u64, sx0: i64, sy0: i64, sz0: i64, sx1: i64, sy1: i64, sz1: i64, tab: u64, cap: u64), align 16
			let fb @ abi.s0, mp @ abi.s1, cam @ abi.s2, vp @ abi.s3, slot_i @ abi.s4
			fb = a0
			mp = a1
			cam = a2
			vp = a3
			mem64[stack + frame.tab] = a4
			mem64[stack + frame.cap] = a5

			// Precompute f64 viewport center (vp_cx, vp_cy)
			t1 = mem32[vp + StudioVp.w]
			t1 >>= 1
			t0 = mem32[vp + StudioVp.x]
			t0 += t1
			a0 = t0
			r0 = i64_to_f64(a0)
			mem64[stack + frame.vp_cx] = r0

			t1 = mem32[vp + StudioVp.h]
			t1 >>= 1
			t0 = mem32[vp + StudioVp.y]
			t0 += t1
			a0 = t0
			r0 = i64_to_f64(a0)
			mem64[stack + frame.vp_cy] = r0

			slot_i = 0
			t1 = mem64[stack + frame.cap]
			while slot_i <u t1 do
				t0 = slot_i
				t0 <<= 4
				a0 = mem64[stack + frame.tab]
				a0 += t0
				a1 = mem64[a0 + EdgeSlot.key]
				if a1 ~= 0 then
					a2 = mem16[a0 + EdgeSlot.state]
					if a2 <=u 2 then
						// Endpoint 0: vi0 = key >> 32
						a3 = a1
						a3 >>= 32
						a3 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						a0 = mem64[a0 + a3]
						a1 = mem64[cam + StudioCam.cx]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.v
						mem64[t0 + fm.Vec3f64.x] = r0

						t0 = slot_i
						t0 <<= 4
						a0 = mem64[stack + frame.tab]
						a0 += t0
						a3 = mem64[a0 + EdgeSlot.key]
						a3 >>= 32
						a3 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						a0 = mem64[a0 + a3]
						a1 = mem64[cam + StudioCam.cy]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.v
						mem64[t0 + fm.Vec3f64.y] = r0

						t0 = slot_i
						t0 <<= 4
						a0 = mem64[stack + frame.tab]
						a0 += t0
						a3 = mem64[a0 + EdgeSlot.key]
						a3 >>= 32
						a3 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a0 = mem64[a0 + a3]
						a1 = mem64[cam + StudioCam.cz]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.v
						mem64[t0 + fm.Vec3f64.z] = r0

						addr_stack @a0, frame.v
						a1 = cam
						a1 += StudioCam.rx
						invoke fm.vec3_dot
						a0 := r0
						a1 = mem64[cam + StudioCam.scale]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.vp_cx]
						r0 = f64_add(a0, a1)
						a0 := r0
						r0 = f64_to_i64(a0)
						mem64[stack + frame.sx0] = r0

						addr_stack @a0, frame.v
						a1 = cam
						a1 += StudioCam.ux
						invoke fm.vec3_dot
						a0 := r0
						a1 = mem64[cam + StudioCam.scale]
						r0 = f64_mul(a0, a1)
						a1 = r0
						a0 = mem64[stack + frame.vp_cy]
						r0 = f64_sub(a0, a1)
						a0 := r0
						r0 = f64_to_i64(a0)
						mem64[stack + frame.sy0] = r0

						addr_stack @a0, frame.v
						a1 = cam
						a1 += StudioCam.fx
						invoke fm.vec3_dot
						a0 := r0
						a1 = mem64[cam + StudioCam.inv_span]
						r0 = f64_mul(a0, a1)
						a1 = r0
						movi @a0, fm.F64_HALF
						r0 = f64_sub(a0, a1)
						a0 := r0
						movi @a1, 0x416FFFFFE0000000
						r0 = f64_mul(a0, a1)
						a0 := r0
						r0 = f64_to_i64(a0)
						if r0 <s 0 then
							r0 = 0
						end
						movi @t0, 0x00FFFFFF
						if r0 >s t0 then
							r0 = t0
						end
						mem64[stack + frame.sz0] = r0

						// Endpoint 1: vi1 = key & 0xFFFFFFFF
						t0 = slot_i
						t0 <<= 4
						a0 = mem64[stack + frame.tab]
						a0 += t0
						a3 = mem64[a0 + EdgeSlot.key]
						movi @t1, 0xFFFFFFFF
						a3 &= t1
						a3 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						a0 = mem64[a0 + a3]
						a1 = mem64[cam + StudioCam.cx]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.v
						mem64[t0 + fm.Vec3f64.x] = r0

						t0 = slot_i
						t0 <<= 4
						a0 = mem64[stack + frame.tab]
						a0 += t0
						a3 = mem64[a0 + EdgeSlot.key]
						movi @t1, 0xFFFFFFFF
						a3 &= t1
						a3 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						a0 = mem64[a0 + a3]
						a1 = mem64[cam + StudioCam.cy]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.v
						mem64[t0 + fm.Vec3f64.y] = r0

						t0 = slot_i
						t0 <<= 4
						a0 = mem64[stack + frame.tab]
						a0 += t0
						a3 = mem64[a0 + EdgeSlot.key]
						movi @t1, 0xFFFFFFFF
						a3 &= t1
						a3 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a0 = mem64[a0 + a3]
						a1 = mem64[cam + StudioCam.cz]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.v
						mem64[t0 + fm.Vec3f64.z] = r0

						addr_stack @a0, frame.v
						a1 = cam
						a1 += StudioCam.rx
						invoke fm.vec3_dot
						a0 := r0
						a1 = mem64[cam + StudioCam.scale]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.vp_cx]
						r0 = f64_add(a0, a1)
						a0 := r0
						r0 = f64_to_i64(a0)
						mem64[stack + frame.sx1] = r0

						addr_stack @a0, frame.v
						a1 = cam
						a1 += StudioCam.ux
						invoke fm.vec3_dot
						a0 := r0
						a1 = mem64[cam + StudioCam.scale]
						r0 = f64_mul(a0, a1)
						a1 = r0
						a0 = mem64[stack + frame.vp_cy]
						r0 = f64_sub(a0, a1)
						a0 := r0
						r0 = f64_to_i64(a0)
						mem64[stack + frame.sy1] = r0

						addr_stack @a0, frame.v
						a1 = cam
						a1 += StudioCam.fx
						invoke fm.vec3_dot
						a0 := r0
						a1 = mem64[cam + StudioCam.inv_span]
						r0 = f64_mul(a0, a1)
						a1 = r0
						movi @a0, fm.F64_HALF
						r0 = f64_sub(a0, a1)
						a0 := r0
						movi @a1, 0x416FFFFFE0000000
						r0 = f64_mul(a0, a1)
						a0 := r0
						r0 = f64_to_i64(a0)
						if r0 <s 0 then
							r0 = 0
						end
						movi @t0, 0x00FFFFFF
						if r0 >s t0 then
							r0 = t0
						end
						mem64[stack + frame.sz1] = r0

						// Draw Z-tested biased sharp edge line
						movi @t1, 0xFFFFFFFF
						a0 = fb
						a1 = vp
						a2 = mem64[stack + frame.sx0]
						a2 &= t1
						t0 = mem64[stack + frame.sy0]
						t0 <<= 32
						a2 |= t0
						a3 = mem64[stack + frame.sx1]
						a3 &= t1
						t0 = mem64[stack + frame.sy1]
						t0 <<= 32
						a3 |= t0
						a4 = mem64[stack + frame.sz0]
						a4 &= t1
						t0 = mem64[stack + frame.sz1]
						t0 <<= 32
						a4 |= t0
						movi @a5, FEATURE_EDGE_RGBA
						invoke _studio_draw_line_z_vp
					end
				end
				slot_i += 1
				t1 = mem64[stack + frame.cap]
			end
		end
		ret
	end

// ---- Single-Viewport Triangle Rasterizer (f64 projection + 3-point clay lighting + integer scanloop) ----

// studio_draw_mesh_vp(arg0=*StudioFb, arg1=*EditMesh, arg2=*StudioCam, arg3=*StudioVp)
align 4
draw_mesh_viewport:
	do
		let a4 @ abi.arg4, a5 @ abi.arg5
		frame save abi.lr, align 16
			a4 = Workspace.STUDIO_CLAY
			a5 = 0
			invoke draw_mesh_viewport_mode
		end
		ret
	end

// studio_draw_mesh_vp_mode(arg0=*StudioFb, arg1=*EditMesh, arg2=*StudioCam, arg3=*StudioVp, arg4=ws_mode, arg5=tint_rgba)
align 4
draw_mesh_viewport_mode:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], sx0: i64, sy0: i64, sz0: i64, sx1: i64, sy1: i64, sz1: i64, sx2: i64, sy2: i64, sz2: i64, minx: i64, maxx: i64, miny: i64, maxy: i64, area: i64, inv_area: i64, shade_rgba: u64, shade_fp: u64, vp_cx: u64, vp_cy: u64, vpx0: i64, vpy0: i64, vpx1: i64, vpy1: i64, px: i64, py: i64, tri_i: u64, tmp_v: u64, w0: i64, w1: i64, w2: i64, ex_p: u64, cur_slot: i64, tex_p: u64, tex_w: u64, tex_h: u64, uv_u_p: u64, uv_v_p: u64, ftw: u64, fth: u64, u0: i64, u1: i64, u2: i64, tv0: i64, tv1: i64, tv2: i64, vi0: u64, vi1: u64, vi2: u64, ws_mode: u64, tint_rgba: u64, pix_off: u64, tx_tmp: u64, mesh_alpha: u64), align 16
			let fb @ abi.s0, mp @ abi.s1, cam @ abi.s2, vp @ abi.s3, k @ abi.s4
			fb = a0
			mp = a1
			cam = a2
			vp = a3
			mem64[stack + frame.ws_mode] = a4
			mem64[stack + frame.tint_rgba] = a5

			// Extract mesh material alpha (0..255); force opaque for Normals AOV
			t0 = 255
			if a4 ~= Workspace.NORMALS_AOV then
				t0 = mem32[mp + abi0.EditMesh.mat_rgba]
				t0 >>= 24
				t0 &= 0xFF
			end
			mem64[stack + frame.mesh_alpha] = t0

			// Check if mesh has UV + decoded RGBA8 textures (slots 0..3) attached via MeshExtra!
			// Disable textures for Normals AOV and Wireframe modes.
			t0 = 0
			mem64[stack + frame.tex_p] = t0
			mem64[stack + frame.ex_p] = t0
			t0 = -1
			mem64[stack + frame.cur_slot] = t0
			a4 = mem64[stack + frame.ws_mode]
			if a4 ~= Workspace.NORMALS_AOV then
				if a4 ~= Workspace.WIREFRAME then
					t0 = mem32[mp + abi0.EditMesh.flags]
					t0 &= abi0.MESH_FLAG_HAS_EXTRA
					if t0 ~= 0 then
						t1 = mem64[mp + abi0.EditMesh.name_off]
						if t1 ~= 0 then
							mem64[stack + frame.ex_p] = t1
							a0 = mem64[t1 + abi0.MeshExtra.uv_u]
							mem64[stack + frame.uv_u_p] = a0
							a0 = mem64[t1 + abi0.MeshExtra.uv_v]
							mem64[stack + frame.uv_v_p] = a0
							a0 = mem64[t1 + abi0.MeshExtra.tex_rgba]
							if a0 ~= 0 then
								mem64[stack + frame.tex_p] = a0
								t0 = 0
								mem64[stack + frame.cur_slot] = t0
								a0 = mem32[t1 + abi0.MeshExtra.tex_w]
								mem64[stack + frame.tex_w] = a0
								a0 = mem32[t1 + abi0.MeshExtra.tex_h]
								mem64[stack + frame.tex_h] = a0
								a0 = mem64[stack + frame.tex_w]
								a0 <<= 8
								r0 = i64_to_f64(a0)
								mem64[stack + frame.ftw] = r0
								a0 = mem64[stack + frame.tex_h]
								a0 <<= 8
								r0 = i64_to_f64(a0)
								mem64[stack + frame.fth] = r0
							end
						end
					end
				end
			end

			// Viewport clip bounds [vpx0, vpx1) x [vpy0, vpy1) and f64 centers
			t0 = mem32[vp + StudioVp.x]
			mem64[stack + frame.vpx0] = t0
			t1 = mem32[vp + StudioVp.w]
			t0 += t1
			mem64[stack + frame.vpx1] = t0
			t1 >>= 1
			t0 = mem32[vp + StudioVp.x]
			t0 += t1
			a0 = t0
			r0 = i64_to_f64(a0)
			mem64[stack + frame.vp_cx] = r0

			t0 = mem32[vp + StudioVp.y]
			mem64[stack + frame.vpy0] = t0
			t1 = mem32[vp + StudioVp.h]
			t0 += t1
			mem64[stack + frame.vpy1] = t0
			t1 >>= 1
			t0 = mem32[vp + StudioVp.y]
			t0 += t1
			a0 = t0
			r0 = i64_to_f64(a0)
			mem64[stack + frame.vp_cy] = r0

			// Iterate over all triangles in EditMesh
			t0 = 0
			mem64[stack + frame.tri_i] = t0
			t1 = mem32[mp + abi0.EditMesh.tri_count]
			while t0 <u t1 do
				t1 = t0
				t1 <<= 2

				// Load v0, v1, v2 relative to camera center
				a0 = mem64[mp + abi0.EditMesh.tris_i0]
				k = mem32[a0 + t1]
				mem64[stack + frame.vi0] = k
				k <<= 3
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + k]
				a1 = mem64[cam + StudioCam.cx]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.v0
				mem64[t0 + fm.Vec3f64.x] = r0
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + k]
				a1 = mem64[cam + StudioCam.cy]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.v0
				mem64[t0 + fm.Vec3f64.y] = r0
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + k]
				a1 = mem64[cam + StudioCam.cz]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.v0
				mem64[t0 + fm.Vec3f64.z] = r0

				t1 = mem64[stack + frame.tri_i]
				t1 <<= 2
				a0 = mem64[mp + abi0.EditMesh.tris_i1]
				k = mem32[a0 + t1]
				mem64[stack + frame.vi1] = k
				k <<= 3
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + k]
				a1 = mem64[cam + StudioCam.cx]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.v1
				mem64[t0 + fm.Vec3f64.x] = r0
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + k]
				a1 = mem64[cam + StudioCam.cy]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.v1
				mem64[t0 + fm.Vec3f64.y] = r0
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + k]
				a1 = mem64[cam + StudioCam.cz]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.v1
				mem64[t0 + fm.Vec3f64.z] = r0

				t1 = mem64[stack + frame.tri_i]
				t1 <<= 2
				a0 = mem64[mp + abi0.EditMesh.tris_i2]
				k = mem32[a0 + t1]
				mem64[stack + frame.vi2] = k
				k <<= 3
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + k]
				a1 = mem64[cam + StudioCam.cx]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.v2
				mem64[t0 + fm.Vec3f64.x] = r0
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + k]
				a1 = mem64[cam + StudioCam.cy]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.v2
				mem64[t0 + fm.Vec3f64.y] = r0
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + k]
				a1 = mem64[cam + StudioCam.cz]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.v2
				mem64[t0 + fm.Vec3f64.z] = r0

				// Compute unit face normal nrm = normalize((v1-v0) x (v2-v0))
				addr_stack @k, frame.v0
				addr_stack @a2, frame.v1
				a0 = mem64[a2 + fm.Vec3f64.x]
				a1 = mem64[k + fm.Vec3f64.x]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.e1
				mem64[t0 + fm.Vec3f64.x] = r0
				addr_stack @a2, frame.v1
				a0 = mem64[a2 + fm.Vec3f64.y]
				a1 = mem64[k + fm.Vec3f64.y]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.e1
				mem64[t0 + fm.Vec3f64.y] = r0
				addr_stack @a2, frame.v1
				a0 = mem64[a2 + fm.Vec3f64.z]
				a1 = mem64[k + fm.Vec3f64.z]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.e1
				mem64[t0 + fm.Vec3f64.z] = r0

				addr_stack @a2, frame.v2
				a0 = mem64[a2 + fm.Vec3f64.x]
				a1 = mem64[k + fm.Vec3f64.x]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.e2
				mem64[t0 + fm.Vec3f64.x] = r0
				addr_stack @a2, frame.v2
				a0 = mem64[a2 + fm.Vec3f64.y]
				a1 = mem64[k + fm.Vec3f64.y]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.e2
				mem64[t0 + fm.Vec3f64.y] = r0
				addr_stack @a2, frame.v2
				a0 = mem64[a2 + fm.Vec3f64.z]
				a1 = mem64[k + fm.Vec3f64.z]
				r0 = f64_sub(a0, a1)
				addr_stack @t0, frame.e2
				mem64[t0 + fm.Vec3f64.z] = r0

				addr_stack @a0, frame.e1
				addr_stack @a1, frame.e2
				addr_stack @a2, frame.nrm
				invoke fm.vec3_cross
				addr_stack @a0, frame.nrm
				addr_stack @a1, frame.nrm
				invoke fm.vec3_norm

				// Compute 3-point clay lighting intensity in [0.22, 1.0]:
				//   ndf = |dot(nrm, cam.fwd)| (camera-facing key) + hemisphere Z-up fill
				addr_stack @a0, frame.nrm
				a1 = cam
				a1 += StudioCam.fx
				invoke fm.vec3_dot
				a0 := r0
				invoke fm.abs
				a0 := r0
				movi @a1, 0x3FE199999999999A    // 0.55 key weight
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.tmp_v] = r0

				// Top hemisphere fill: 0.22 * (nrm.z * 0.5 + 0.5)
				addr_stack @t0, frame.nrm
				a0 = mem64[t0 + fm.Vec3f64.z]
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, fm.F64_HALF
				r0 = f64_add(a0, a1)
				a0 := r0
				movi @a1, 0x3FCC28F5C28F5C29    // 0.22
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.tmp_v]
				r0 = f64_add(a0, a1)
				a0 := r0
				movi @a1, 0x3FCC28F5C28F5C29    // +0.22 ambient floor
				r0 = f64_add(a0, a1)
				a0 := r0
				movi @a1, fm.F64_ONE
				r0 = f64_min(a0, a1)
				a0 := r0
				movi @a1, 0x4070000000000000    // * 256.0 -> fixed-point [0..256]
				r0 = f64_mul(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				k = r0                          // shade_fp in [0..256]
				mem64[stack + frame.shade_fp] = k

				// Switch active material texture slot if triangle's mat_id (tri_tags[tri_i]) changed!
				t0 = mem64[stack + frame.ex_p]
				if t0 ~= 0 then
					a0 = mem64[mp + abi0.EditMesh.tri_tags]
					if a0 ~= 0 then
						t1 = mem64[stack + frame.tri_i]
						t1 <<= 1
						a1 = mem16[a0 + t1]                 // mat_id (0..3)
						if a1 >u 3 then
							a1 = 0
						end
						a2 = mem64[stack + frame.cur_slot]
						if a1 ~= a2 then
							mem64[stack + frame.cur_slot] = a1
							a3 = 0                          // candidate rgba
							if a1 >=u 1 then
								a2 = a1
								a2 -= 1
								k = 24
								a2 *= k
								k = t0
								k += abi0.MeshExtra.tex_extra
								k += a2
								a3 = mem64[k + 0]
								if a3 ~= 0 then
									mem64[stack + frame.tex_p] = a3
									a0 = mem32[k + 8]
									mem64[stack + frame.tex_w] = a0
									a0 = mem32[k + 12]
									mem64[stack + frame.tex_h] = a0
								end
							end
							if a3 == 0 then
								a3 = mem64[t0 + abi0.MeshExtra.tex_rgba]
								mem64[stack + frame.tex_p] = a3
								a0 = mem32[t0 + abi0.MeshExtra.tex_w]
								mem64[stack + frame.tex_w] = a0
								a0 = mem32[t0 + abi0.MeshExtra.tex_h]
								mem64[stack + frame.tex_h] = a0
							end
							if a3 ~= 0 then
								a0 = mem64[stack + frame.tex_w]
								a0 <<= 8
								r0 = i64_to_f64(a0)
								mem64[stack + frame.ftw] = r0
								a0 = mem64[stack + frame.tex_h]
								a0 <<= 8
								r0 = i64_to_f64(a0)
								mem64[stack + frame.fth] = r0
							end
						end
					end
				end

				// If textured, precompute per-vertex fixed-point texel coords (u * tex_w * 256, v * tex_h * 256)
				t0 = mem64[stack + frame.tex_p]
				if t0 ~= 0 then
					t1 = mem64[stack + frame.vi0]
					t1 <<= 2
					a0 = mem64[stack + frame.uv_u_p]
					a0 = mem32[a0 + t1]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.ftw]
					r0 = f64_mul(a0, a1)
					a0 := r0
					r0 = f64_to_i64(a0)
					mem64[stack + frame.u0] = r0

					t1 = mem64[stack + frame.vi0]
					t1 <<= 2
					a0 = mem64[stack + frame.uv_v_p]
					a0 = mem32[a0 + t1]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.fth]
					r0 = f64_mul(a0, a1)
					a0 := r0
					r0 = f64_to_i64(a0)
					mem64[stack + frame.tv0] = r0

					t1 = mem64[stack + frame.vi1]
					t1 <<= 2
					a0 = mem64[stack + frame.uv_u_p]
					a0 = mem32[a0 + t1]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.ftw]
					r0 = f64_mul(a0, a1)
					a0 := r0
					r0 = f64_to_i64(a0)
					mem64[stack + frame.u1] = r0

					t1 = mem64[stack + frame.vi1]
					t1 <<= 2
					a0 = mem64[stack + frame.uv_v_p]
					a0 = mem32[a0 + t1]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.fth]
					r0 = f64_mul(a0, a1)
					a0 := r0
					r0 = f64_to_i64(a0)
					mem64[stack + frame.tv1] = r0

					t1 = mem64[stack + frame.vi2]
					t1 <<= 2
					a0 = mem64[stack + frame.uv_u_p]
					a0 = mem32[a0 + t1]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.ftw]
					r0 = f64_mul(a0, a1)
					a0 := r0
					r0 = f64_to_i64(a0)
					mem64[stack + frame.u2] = r0

					t1 = mem64[stack + frame.vi2]
					t1 <<= 2
					a0 = mem64[stack + frame.uv_v_p]
					a0 = mem32[a0 + t1]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.fth]
					r0 = f64_mul(a0, a1)
					a0 := r0
					r0 = f64_to_i64(a0)
					mem64[stack + frame.tv2] = r0
				end
				k = mem64[stack + frame.shade_fp]

				// Compute per-triangle shaded RGBA8 based on workspace mode
				t0 = mem64[stack + frame.ws_mode]
				if t0 == Workspace.NORMALS_AOV then
					// World-space face normal -> RGB: (nrm * 0.5 + 0.5) * 255
					addr_stack @a0, frame.nrm
					a0 = mem64[a0 + fm.Vec3f64.x]
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, fm.F64_HALF
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, 0x406FE00000000000    // 255.0
					r0 = f64_mul(a0, a1)
					a0 := r0
					r0 = f64_to_i64(a0)
					if r0 <s 0 then
						r0 = 0
					end
					if r0 >s 255 then
						r0 = 255
					end
					mem64[stack + frame.shade_rgba] = r0

					addr_stack @a0, frame.nrm
					a0 = mem64[a0 + fm.Vec3f64.y]
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, fm.F64_HALF
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, 0x406FE00000000000
					r0 = f64_mul(a0, a1)
					a0 := r0
					r0 = f64_to_i64(a0)
					if r0 <s 0 then
						r0 = 0
					end
					if r0 >s 255 then
						r0 = 255
					end
					r0 <<= 8
					t0 = mem64[stack + frame.shade_rgba]
					t0 |= r0
					mem64[stack + frame.shade_rgba] = t0

					addr_stack @a0, frame.nrm
					a0 = mem64[a0 + fm.Vec3f64.z]
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, fm.F64_HALF
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, 0x406FE00000000000
					r0 = f64_mul(a0, a1)
					a0 := r0
					r0 = f64_to_i64(a0)
					if r0 <s 0 then
						r0 = 0
					end
					if r0 >s 255 then
						r0 = 255
					end
					r0 <<= 16
					t0 = mem64[stack + frame.shade_rgba]
					t0 |= r0
					movi @t1, 0xFF000000
					t0 |= t1
					mem64[stack + frame.shade_rgba] = t0
				else
					// Optional glossy specular sheen for STUDIO_WS_PATHTRACE preview
					if t0 == Workspace.PATHTRACE then
						if k >u 190 then
							a0 = k
							a0 -= 190
							a0 *= a0
							a0 >>= 5
							k += a0
							if k >u 256 then
								k = 256
							end
							mem64[stack + frame.shade_fp] = k
						end
					end

					// Modulate mesh.mat_rgba by shade_fp >> 8
					t0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 = t0
					a0 &= 0xFF
					a0 *= k
					a0 >>= 8                        // R
					a1 = t0
					a1 >>= 8
					a1 &= 0xFF
					a1 *= k
					a1 >>= 8                        // G
					a1 <<= 8
					a0 |= a1
					a1 = t0
					a1 >>= 16
					a1 &= 0xFF
					a1 *= k
					a1 >>= 8                        // B
					a1 <<= 16
					a0 |= a1

					// 30% tint blend if tint_rgba != 0 (diff/selection highlight!)
					t1 = mem64[stack + frame.tint_rgba]
					if t1 ~= 0 then
						// R = (r*179 + tr*77) >> 8
						a1 = a0
						a1 &= 0xFF
						a2 = 179
						a1 *= a2
						a2 = t1
						a2 &= 0xFF
						a3 = 77
						a2 *= a3
						a1 += a2
						a1 >>= 8
						k = a1

						// G
						a1 = a0
						a1 >>= 8
						a1 &= 0xFF
						a2 = 179
						a1 *= a2
						a2 = t1
						a2 >>= 8
						a2 &= 0xFF
						a3 = 77
						a2 *= a3
						a1 += a2
						a1 >>= 8
						a1 <<= 8
						k |= a1

						// B
						a1 = a0
						a1 >>= 16
						a1 &= 0xFF
						a2 = 179
						a1 *= a2
						a2 = t1
						a2 >>= 16
						a2 &= 0xFF
						a3 = 77
						a2 *= a3
						a1 += a2
						a1 >>= 8
						a1 <<= 16
						k |= a1
						a0 = k
					end

					movi @t1, 0xFF000000
					a0 |= t1
					mem64[stack + frame.shade_rgba] = a0
				end

				// Project v0, v1, v2 to integer screen coords (sx, sy) and quantized depth sz in [0..0x00FFFFFF]
				// Vertex 0:
				addr_stack @a0, frame.v0
				a1 = cam
				a1 += StudioCam.rx
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[cam + StudioCam.scale]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.vp_cx]
				r0 = f64_add(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.sx0] = r0

				addr_stack @a0, frame.v0
				a1 = cam
				a1 += StudioCam.ux
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[cam + StudioCam.scale]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.vp_cy]
				r0 = f64_sub(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.sy0] = r0

				addr_stack @a0, frame.v0
				a1 = cam
				a1 += StudioCam.fx
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[cam + StudioCam.inv_span]
				r0 = f64_mul(a0, a1)
				a1 = r0
				movi @a0, fm.F64_HALF
				r0 = f64_sub(a0, a1)
				a0 := r0
				movi @a1, 0x416FFFFFE0000000    // 16777215.0 (smaller = closer to eye!)
				r0 = f64_mul(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.sz0] = r0

				// Vertex 1:
				addr_stack @a0, frame.v1
				a1 = cam
				a1 += StudioCam.rx
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[cam + StudioCam.scale]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.vp_cx]
				r0 = f64_add(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.sx1] = r0

				addr_stack @a0, frame.v1
				a1 = cam
				a1 += StudioCam.ux
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[cam + StudioCam.scale]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.vp_cy]
				r0 = f64_sub(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.sy1] = r0

				addr_stack @a0, frame.v1
				a1 = cam
				a1 += StudioCam.fx
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[cam + StudioCam.inv_span]
				r0 = f64_mul(a0, a1)
				a1 = r0
				movi @a0, fm.F64_HALF
				r0 = f64_sub(a0, a1)
				a0 := r0
				movi @a1, 0x416FFFFFE0000000
				r0 = f64_mul(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.sz1] = r0

				// Vertex 2:
				addr_stack @a0, frame.v2
				a1 = cam
				a1 += StudioCam.rx
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[cam + StudioCam.scale]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.vp_cx]
				r0 = f64_add(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.sx2] = r0

				addr_stack @a0, frame.v2
				a1 = cam
				a1 += StudioCam.ux
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[cam + StudioCam.scale]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.vp_cy]
				r0 = f64_sub(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.sy2] = r0

				addr_stack @a0, frame.v2
				a1 = cam
				a1 += StudioCam.fx
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[cam + StudioCam.inv_span]
				r0 = f64_mul(a0, a1)
				a1 = r0
				movi @a0, fm.F64_HALF
				r0 = f64_sub(a0, a1)
				a0 := r0
				movi @a1, 0x416FFFFFE0000000
				r0 = f64_mul(a0, a1)
				a0 := r0
				r0 = f64_to_i64(a0)
				mem64[stack + frame.sz2] = r0

				t0 = mem64[stack + frame.ws_mode]
				if t0 == Workspace.WIREFRAME then
					// Wireframe mode: draw 3 projected triangle edges directly with studio_draw_line_vp!
					a4 = mem64[stack + frame.tint_rgba]
					if a4 == 0 then
						movi @a4, WIRE_RGBA
					end
					movi @t1, 0xFFFFFFFF

					// Edge v0 -> v1
					a0 = fb
					a1 = vp
					a2 = mem64[stack + frame.sx0]
					a2 &= t1
					t0 = mem64[stack + frame.sy0]
					t0 <<= 32
					a2 |= t0
					a3 = mem64[stack + frame.sx1]
					a3 &= t1
					t0 = mem64[stack + frame.sy1]
					t0 <<= 32
					a3 |= t0
					invoke draw_line_viewport

					// Edge v1 -> v2
					a4 = mem64[stack + frame.tint_rgba]
					if a4 == 0 then
						movi @a4, WIRE_RGBA
					end
					movi @t1, 0xFFFFFFFF
					a0 = fb
					a1 = vp
					a2 = mem64[stack + frame.sx1]
					a2 &= t1
					t0 = mem64[stack + frame.sy1]
					t0 <<= 32
					a2 |= t0
					a3 = mem64[stack + frame.sx2]
					a3 &= t1
					t0 = mem64[stack + frame.sy2]
					t0 <<= 32
					a3 |= t0
					invoke draw_line_viewport

					// Edge v2 -> v0
					a4 = mem64[stack + frame.tint_rgba]
					if a4 == 0 then
						movi @a4, WIRE_RGBA
					end
					movi @t1, 0xFFFFFFFF
					a0 = fb
					a1 = vp
					a2 = mem64[stack + frame.sx2]
					a2 &= t1
					t0 = mem64[stack + frame.sy2]
					t0 <<= 32
					a2 |= t0
					a3 = mem64[stack + frame.sx0]
					a3 &= t1
					t0 = mem64[stack + frame.sy0]
					t0 <<= 32
					a3 |= t0
					invoke draw_line_viewport
				else

					// Signed 2D triangle area = (sx1-sx0)*(sy2-sy0) - (sy1-sy0)*(sx2-sx0)
					t0 = mem64[stack + frame.sx1]
					t1 = mem64[stack + frame.sx0]
					t0 -= t1
					a0 = mem64[stack + frame.sy2]
					a1 = mem64[stack + frame.sy0]
					a0 -= a1
					t0 *= a0

					t1 = mem64[stack + frame.sy1]
					a0 = mem64[stack + frame.sy0]
					t1 -= a0
					a0 = mem64[stack + frame.sx2]
					a1 = mem64[stack + frame.sx0]
					a0 -= a1
					t1 *= a0
					t0 -= t1
					// Render both orientations cleanly (swap v1<->v2 if area < 0 so edge functions are >= 0!)
					if t0 <s 0 then
						t1 = 0
						t1 -= t0
						t0 = t1
						a0 = mem64[stack + frame.sx1]
						a1 = mem64[stack + frame.sx2]
						mem64[stack + frame.sx1] = a1
						mem64[stack + frame.sx2] = a0
						a0 = mem64[stack + frame.sy1]
						a1 = mem64[stack + frame.sy2]
						mem64[stack + frame.sy1] = a1
						mem64[stack + frame.sy2] = a0
						a0 = mem64[stack + frame.sz1]
						a1 = mem64[stack + frame.sz2]
						mem64[stack + frame.sz1] = a1
						mem64[stack + frame.sz2] = a0
						a0 = mem64[stack + frame.u1]
						a1 = mem64[stack + frame.u2]
						mem64[stack + frame.u1] = a1
						mem64[stack + frame.u2] = a0
						a0 = mem64[stack + frame.tv1]
						a1 = mem64[stack + frame.tv2]
						mem64[stack + frame.tv1] = a1
						mem64[stack + frame.tv2] = a0
					end
					mem64[stack + frame.area] = t0

					if t0 >s 0 then
						// Precompute fixed-point reciprocal inv_area = floor(16777216.0 / area) ONCE per triangle!
						a0 = t0
						r0 = i64_to_f64(a0)
						a1 = r0
						movi @a0, 0x4170000000000000        // 16777216.0 (2^24)
						r0 = f64_div(a0, a1)
						a0 := r0
						r0 = f64_to_i64(a0)
						mem64[stack + frame.inv_area] = r0

						// Screen-space bounding box clipped to viewport [vpx0..vpx1-1] x [vpy0..vpy1-1]
						t0 = mem64[stack + frame.sx0]
						t1 = mem64[stack + frame.sx1]
						if t1 <s t0 then
							t0 = t1
						end
						t1 = mem64[stack + frame.sx2]
						if t1 <s t0 then
							t0 = t1
						end
						t1 = mem64[stack + frame.vpx0]
						if t0 <s t1 then
							t0 = t1
						end
						mem64[stack + frame.minx] = t0

						t0 = mem64[stack + frame.sx0]
						t1 = mem64[stack + frame.sx1]
						if t1 >s t0 then
							t0 = t1
						end
						t1 = mem64[stack + frame.sx2]
						if t1 >s t0 then
							t0 = t1
						end
						t1 = mem64[stack + frame.vpx1]
						t1 -= 1
						if t0 >s t1 then
							t0 = t1
						end
						mem64[stack + frame.maxx] = t0

						t0 = mem64[stack + frame.sy0]
						t1 = mem64[stack + frame.sy1]
						if t1 <s t0 then
							t0 = t1
						end
						t1 = mem64[stack + frame.sy2]
						if t1 <s t0 then
							t0 = t1
						end
						t1 = mem64[stack + frame.vpy0]
						if t0 <s t1 then
							t0 = t1
						end
						mem64[stack + frame.miny] = t0

						t0 = mem64[stack + frame.sy0]
						t1 = mem64[stack + frame.sy1]
						if t1 >s t0 then
							t0 = t1
						end
						t1 = mem64[stack + frame.sy2]
						if t1 >s t0 then
							t0 = t1
						end
						t1 = mem64[stack + frame.vpy1]
						t1 -= 1
						if t0 >s t1 then
							t0 = t1
						end
						mem64[stack + frame.maxy] = t0

						// Pure-integer half-space rasterization loop!
						t0 = mem64[stack + frame.miny]
						mem64[stack + frame.py] = t0
						t1 = mem64[stack + frame.maxy]
						while t0 <=s t1 do
							a0 = mem64[stack + frame.minx]
							mem64[stack + frame.px] = a0
							a1 = mem64[stack + frame.maxx]
							while a0 <=s a1 do
								// w0 = (sx2-sx1)*(py-sy1) - (sy2-sy1)*(px-sx1)
								t0 = mem64[stack + frame.sx2]
								t1 = mem64[stack + frame.sx1]
								t0 -= t1
								k = mem64[stack + frame.py]
								t1 = mem64[stack + frame.sy1]
								k -= t1
								t0 *= k
								t1 = mem64[stack + frame.sy2]
								k = mem64[stack + frame.sy1]
								t1 -= k
								k = a0
								a2 = mem64[stack + frame.sx1]
								k -= a2
								t1 *= k
								t0 -= t1
								if t0 >=s 0 then
									mem64[stack + frame.w0] = t0
									// w1 = (sx0-sx2)*(py-sy2) - (sy0-sy2)*(px-sx2)
									t0 = mem64[stack + frame.sx0]
									t1 = mem64[stack + frame.sx2]
									t0 -= t1
									k = mem64[stack + frame.py]
									t1 = mem64[stack + frame.sy2]
									k -= t1
									t0 *= k
									t1 = mem64[stack + frame.sy0]
									k = mem64[stack + frame.sy2]
									t1 -= k
									k = a0
									a2 = mem64[stack + frame.sx2]
									k -= a2
									t1 *= k
									t0 -= t1
									if t0 >=s 0 then
										mem64[stack + frame.w1] = t0
										// w2 = area - w0 - w1
										t1 = mem64[stack + frame.area]
										k = mem64[stack + frame.w0]
										t1 -= k
										t1 -= t0
										if t1 >=s 0 then
											mem64[stack + frame.w2] = t1
											// Interpolate depth z = (w0*sz0 + w1*sz1 + w2*sz2) / area
											k = mem64[stack + frame.w0]
											a2 = mem64[stack + frame.sz0]
											k *= a2
											a2 = mem64[stack + frame.w1]
											a3 = mem64[stack + frame.sz1]
											a2 *= a3
											k += a2
											a2 = mem64[stack + frame.sz2]
											t1 *= a2
											k += t1
											// Non-negative fixed-point depth multiply: (k >> 8) * inv_area >> 16
											if k <s 0 then
												k = 0
											end
											k >>= 8
											a2 = mem64[stack + frame.inv_area]
											k *= a2
											k >>= 16

											// Pixel index = (py * fb.width + px) * 4
											t0 = mem64[stack + frame.py]
											t1 = mem32[fb + Framebuffer.width]
											t0 *= t1
											t0 += a0
											t0 <<= 2

											a2 = mem64[fb + Framebuffer.zbuf]
											t1 = mem32[a2 + t0]
											if k <u t1 then
												a3 = mem64[stack + frame.tex_p]
												if a3 == 0 then
													a3 = mem64[stack + frame.mesh_alpha]
													if a3 == 255 then
														mem32[a2 + t0] = k:32
														a2 = mem64[fb + Framebuffer.rgba]
														t1 = mem64[stack + frame.shade_rgba]
														mem32[a2 + t0] = t1:32
													else
														// Translucent blend: dst = (src * alpha + dst * (255 - alpha)) >> 8 (no Z write)
														a2 = mem64[fb + Framebuffer.rgba]
														t1 = mem32[a2 + t0]             // dst
														k = mem64[stack + frame.shade_rgba] // src
														a4 = 255
														a4 -= a3                        // inv_alpha

														a0 = k
														a0 &= 0xFF
														a0 *= a3
														a1 = t1
														a1 &= 0xFF
														a1 *= a4
														a0 += a1
														a0 >>= 8
														a5 = a0

														a0 = k
														a0 >>= 8
														a0 &= 0xFF
														a0 *= a3
														a1 = t1
														a1 >>= 8
														a1 &= 0xFF
														a1 *= a4
														a0 += a1
														a0 >>= 8
														a0 <<= 8
														a5 |= a0

														a0 = k
														a0 >>= 16
														a0 &= 0xFF
														a0 *= a3
														a1 = t1
														a1 >>= 16
														a1 &= 0xFF
														a1 *= a4
														a0 += a1
														a0 >>= 8
														a0 <<= 16
														a5 |= a0

														movi @a0, 0xFF000000
														a5 |= a0
														mem32[a2 + t0] = a5:32
													end
												else
													// Barycentric UV sample + 3-point lighting modulation + alpha cutout!
													mem64[stack + frame.tmp_v] = k      // save z
													// ux = (w0*u0 + w1*u1 + w2*u2) * inv_area >> 32 (signed-safe!)
													k = mem64[stack + frame.w0]
													a2 = mem64[stack + frame.u0]
													k *= a2
													a2 = mem64[stack + frame.w1]
													t1 = mem64[stack + frame.u1]
													a2 *= t1
													k += a2
													a2 = mem64[stack + frame.w2]
													t1 = mem64[stack + frame.u2]
													a2 *= t1
													k += a2
													if k <s 0 then
														k = -k
														k >>= 8
														a2 = mem64[stack + frame.inv_area]
														k *= a2
														k >>= 24
														k = -k
													else
														k >>= 8
														a2 = mem64[stack + frame.inv_area]
														k *= a2
														k >>= 24
													end
													a2 = mem64[stack + frame.tex_w]
													a3 = a2
													a3 -= 1
													t1 = a2
													t1 &= a3
													if t1 == 0 then
														k &= a3                         // fast POT wrap
													else
														// Safe O(1) NPOT modulo wrap [0..tex_w-1]
														mem64[stack + frame.pix_off] = t0
														a0 = k
														a1 = a2
														invoke mops.mod_s64_checked
														k = r0
														if k <s 0 then
															a2 = mem64[stack + frame.tex_w]
															k += a2
														end
														t0 = mem64[stack + frame.pix_off]
													end
													mem64[stack + frame.tx_tmp] = k     // save tx

													// ty = (w0*tv0 + w1*tv1 + w2*tv2) * inv_area >> 32
													k = mem64[stack + frame.w0]
													a2 = mem64[stack + frame.tv0]
													k *= a2
													a2 = mem64[stack + frame.w1]
													t1 = mem64[stack + frame.tv1]
													a2 *= t1
													k += a2
													a2 = mem64[stack + frame.w2]
													t1 = mem64[stack + frame.tv2]
													a2 *= t1
													k += a2
													if k <s 0 then
														k = -k
														k >>= 8
														a2 = mem64[stack + frame.inv_area]
														k *= a2
														k >>= 24
														k = -k
													else
														k >>= 8
														a2 = mem64[stack + frame.inv_area]
														k *= a2
														k >>= 24
													end
													a2 = mem64[stack + frame.tex_h]
													a3 = a2
													a3 -= 1
													t1 = a2
													t1 &= a3
													if t1 == 0 then
														k &= a3                         // fast POT wrap
													else
														// Safe O(1) NPOT modulo wrap [0..tex_h-1]
														mem64[stack + frame.pix_off] = t0
														a0 = k
														a1 = a2
														invoke mops.mod_s64_checked
														k = r0
														if k <s 0 then
															a2 = mem64[stack + frame.tex_h]
															k += a2
														end
														t0 = mem64[stack + frame.pix_off]
													end

													// Sample texel at (ty * tex_w + tx) * 4
													a2 = mem64[stack + frame.tex_w]
													k *= a2
													a3 = mem64[stack + frame.tx_tmp]
													k += a3
													k <<= 2
													a2 = mem64[stack + frame.tex_p]
													t1 = mem32[a2 + k]                  // [R, G, B, A]

													// Opaque PBR albedo modulated by studio shading (EQ2 alpha stores specular gloss!)
													k = mem64[stack + frame.shade_fp]
													k += 96
													if k >u 256 then
														k = 256
													end
													a2 = t1
													a2 &= 0xFF
													a2 *= k
													a2 >>= 8                        // R
													a3 = t1
													a3 >>= 8
													a3 &= 0xFF
													a3 *= k
													a3 >>= 8                        // G
													a3 <<= 8
													a2 |= a3
													a3 = t1
													a3 >>= 16
													a3 &= 0xFF
													a3 *= k
													a3 >>= 8                        // B
													a3 <<= 16
													a2 |= a3
													movi @a3, 0xFF000000
													a2 |= a3

													a3 = mem64[stack + frame.mesh_alpha]
													if a3 == 255 then
														a3 = mem64[fb + Framebuffer.zbuf]
														k = mem64[stack + frame.tmp_v]
														mem32[a3 + t0] = k:32
														a3 = mem64[fb + Framebuffer.rgba]
														mem32[a3 + t0] = a2:32
													else
														// Translucent textured blend without overwriting Z-buffer
														k = a2                          // src
														a2 = mem64[fb + Framebuffer.rgba]
														t1 = mem32[a2 + t0]             // dst
														a4 = 255
														a4 -= a3                        // inv_alpha

														a0 = k
														a0 &= 0xFF
														a0 *= a3
														a1 = t1
														a1 &= 0xFF
														a1 *= a4
														a0 += a1
														a0 >>= 8
														a5 = a0

														a0 = k
														a0 >>= 8
														a0 &= 0xFF
														a0 *= a3
														a1 = t1
														a1 >>= 8
														a1 &= 0xFF
														a1 *= a4
														a0 += a1
														a0 >>= 8
														a0 <<= 8
														a5 |= a0

														a0 = k
														a0 >>= 16
														a0 &= 0xFF
														a0 *= a3
														a1 = t1
														a1 >>= 16
														a1 &= 0xFF
														a1 *= a4
														a0 += a1
														a0 >>= 8
														a0 <<= 16
														a5 |= a0

														movi @a0, 0xFF000000
														a5 |= a0
														mem32[a2 + t0] = a5:32
													end
												end
											end
										end
									end
								end
								a0 = mem64[stack + frame.px]
								a0 += 1
								mem64[stack + frame.px] = a0
								a1 = mem64[stack + frame.maxx]
							end
							t0 = mem64[stack + frame.py]
							t0 += 1
							mem64[stack + frame.py] = t0
							t1 = mem64[stack + frame.maxy]
						end
					end
				end

				t0 = mem64[stack + frame.tri_i]
				t0 += 1
				mem64[stack + frame.tri_i] = t0
				t1 = mem32[mp + abi0.EditMesh.tri_count]
			end

			// Sharp dihedral feature-edge overlay (> 22 deg or boundary) for opaque STUDIO_CLAY meshes
			t0 = mem64[stack + frame.ws_mode]
			if t0 == Workspace.STUDIO_CLAY then
				t1 = mem64[stack + frame.mesh_alpha]
				if t1 == 255 then
					a0 = mp
					addr_stack @a1, frame.v0
					invoke _studio_build_edge_table
					addr_stack @t0, frame.v0
					a4 = mem64[t0 + 0]
					if a4 ~= 0 then
						a0 = fb
						a1 = mp
						a2 = cam
						a3 = vp
						a5 = mem64[t0 + 8]
						invoke _studio_draw_sharp_edges
						addr_stack @t0, frame.v0
						a0 = mem64[t0 + 0]
						a1 = mem64[t0 + 16]
						invoke vm.free
					end
				end
			end
		end
		ret
	end

// ---- Depth-Discontinuity 8-Neighbor Silhouette & Cavity SSAO-Lite Post-Pass ----

// studio_edge_pass_vp(arg0=*StudioFb fb, arg1=*StudioVp vp)
// Inspects all 8 neighbors strictly inside [vp.x+1 .. vp.x+vp.w-2] x [vp.y+1 .. vp.y+vp.h-2]:
//   - Symmetric silhouette darkening (50% RGB) when max(neighbor_z - center_z) > SIL_DEPTH_THR
//   - Cavity SSAO-lite darkening (factor = 1.0 - 0.35 * occ/8) for closer neighbors within AO_DEPTH_BAND
align 4
edge_pass_viewport:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(fb_w: u64, x0: u64, x1: u64, y0: u64, y1: u64, y: u64, x: u64), align 16
			let rgba @ abi.s0, zbuf @ abi.s1, stride @ abi.s2, sil_thr @ abi.s3, ao_band @ abi.s4
			rgba = mem64[a0 + Framebuffer.rgba]
			zbuf = mem64[a0 + Framebuffer.zbuf]

			t0 = mem32[a0 + Framebuffer.width]
			mem64[stack + frame.fb_w] = t0
			stride = t0
			stride <<= 2

			// Clip [x0..x1) and [y0..y1) against fb
			a2 = mem32[a1 + StudioVp.x]
			mem64[stack + frame.x0] = a2
			a3 = mem32[a1 + StudioVp.w]
			a2 += a3
			if a2 >u t0 then
				a2 = t0
			end
			mem64[stack + frame.x1] = a2

			t0 = mem32[a0 + Framebuffer.height]
			a2 = mem32[a1 + StudioVp.y]
			mem64[stack + frame.y0] = a2
			a3 = mem32[a1 + StudioVp.h]
			a2 += a3
			if a2 >u t0 then
				a2 = t0
			end
			mem64[stack + frame.y1] = a2

			movi @sil_thr, SIL_DEPTH_THR
			movi @ao_band, AO_DEPTH_BAND

			t0 = mem64[stack + frame.x0]
			t0 += 2
			t1 = mem64[stack + frame.x1]
			if t0 <=u t1 then
				t0 = mem64[stack + frame.y0]
				t0 += 2
				t1 = mem64[stack + frame.y1]
				if t0 <=u t1 then
					t0 = mem64[stack + frame.y0]
					t0 += 1
					mem64[stack + frame.y] = t0
					t1 = mem64[stack + frame.y1]
					t1 -= 1
					while t0 <u t1 do
						a1 = mem64[stack + frame.x0]
						a1 += 1
						mem64[stack + frame.x] = a1
						a2 = mem64[stack + frame.x1]
						a2 -= 1
						while a1 <u a2 do
							// Byte offset = (y * fb_w + x) * 4
							t0 = mem64[stack + frame.y]
							t1 = mem64[stack + frame.fb_w]
							t0 *= t1
							t0 += a1
							t0 <<= 2

							a0 = mem32[zbuf + t0]
							movi @t1, Z_FAR
							if a0 <u t1 then
								a4 = 0              // silhouette flag
								a5 = 0              // occluded closer-neighbor count (0..8)

								// Top row: TL, T, TR
								a1 = t0
								a1 -= stride
								a2 = a1
								a2 -= 4
								a3 = mem32[zbuf + a2]
								if a3 >u a0 then
									a3 -= a0
									if a3 >u sil_thr then
										a4 = 1
									end
								elseif a3 <u a0 then
									t1 = a0
									t1 -= a3
									movi @a3, AO_DEPTH_MIN
									if t1 >u a3 then
										if t1 <u ao_band then
											a5 += 1
										end
									end
								end

								a3 = mem32[zbuf + a1]
								if a3 >u a0 then
									a3 -= a0
									if a3 >u sil_thr then
										a4 = 1
									end
								elseif a3 <u a0 then
									t1 = a0
									t1 -= a3
									movi @a3, AO_DEPTH_MIN
									if t1 >u a3 then
										if t1 <u ao_band then
											a5 += 1
										end
									end
								end

								a2 = a1
								a2 += 4
								a3 = mem32[zbuf + a2]
								if a3 >u a0 then
									a3 -= a0
									if a3 >u sil_thr then
										a4 = 1
									end
								elseif a3 <u a0 then
									t1 = a0
									t1 -= a3
									movi @a3, AO_DEPTH_MIN
									if t1 >u a3 then
										if t1 <u ao_band then
											a5 += 1
										end
									end
								end

								// Middle row: L, R
								a2 = t0
								a2 -= 4
								a3 = mem32[zbuf + a2]
								if a3 >u a0 then
									a3 -= a0
									if a3 >u sil_thr then
										a4 = 1
									end
								elseif a3 <u a0 then
									t1 = a0
									t1 -= a3
									movi @a3, AO_DEPTH_MIN
									if t1 >u a3 then
										if t1 <u ao_band then
											a5 += 1
										end
									end
								end

								a2 = t0
								a2 += 4
								a3 = mem32[zbuf + a2]
								if a3 >u a0 then
									a3 -= a0
									if a3 >u sil_thr then
										a4 = 1
									end
								elseif a3 <u a0 then
									t1 = a0
									t1 -= a3
									movi @a3, AO_DEPTH_MIN
									if t1 >u a3 then
										if t1 <u ao_band then
											a5 += 1
										end
									end
								end

								// Bottom row: BL, B, BR
								a1 = t0
								a1 += stride
								a2 = a1
								a2 -= 4
								a3 = mem32[zbuf + a2]
								if a3 >u a0 then
									a3 -= a0
									if a3 >u sil_thr then
										a4 = 1
									end
								elseif a3 <u a0 then
									t1 = a0
									t1 -= a3
									movi @a3, AO_DEPTH_MIN
									if t1 >u a3 then
										if t1 <u ao_band then
											a5 += 1
										end
									end
								end

								a3 = mem32[zbuf + a1]
								if a3 >u a0 then
									a3 -= a0
									if a3 >u sil_thr then
										a4 = 1
									end
								elseif a3 <u a0 then
									t1 = a0
									t1 -= a3
									movi @a3, AO_DEPTH_MIN
									if t1 >u a3 then
										if t1 <u ao_band then
											a5 += 1
										end
									end
								end

								a2 = a1
								a2 += 4
								a3 = mem32[zbuf + a2]
								if a3 >u a0 then
									a3 -= a0
									if a3 >u sil_thr then
										a4 = 1
									end
								elseif a3 <u a0 then
									t1 = a0
									t1 -= a3
									movi @a3, AO_DEPTH_MIN
									if t1 >u a3 then
										if t1 <u ao_band then
											a5 += 1
										end
									end
								end

								if a4 ~= 0 then
									// Crisp symmetric dark silhouette outline (50% RGB)
									a3 = mem32[rgba + t0]
									t1 = a3
									t1 &= 0xFF
									t1 >>= 1
									a1 = a3
									a1 >>= 8
									a1 &= 0xFF
									a1 >>= 1
									a1 <<= 8
									t1 |= a1
									a1 = a3
									a1 >>= 16
									a1 &= 0xFF
									a1 >>= 1
									a1 <<= 16
									t1 |= a1
									movi @a1, 0xFF000000
									t1 |= a1
									mem32[rgba + t0] = t1:32
								elseif a5 >u 0 then
									// Cavity SSAO-lite darkening: factor = (256 - occ * 11) / 256 (~1.0 - 0.35 * occ/8)
									a2 = 11
									a5 *= a2
									a2 = 256
									a2 -= a5
									a3 = mem32[rgba + t0]
									t1 = a3
									t1 &= 0xFF
									t1 *= a2
									t1 >>= 8
									a1 = a3
									a1 >>= 8
									a1 &= 0xFF
									a1 *= a2
									a1 >>= 8
									a1 <<= 8
									t1 |= a1
									a1 = a3
									a1 >>= 16
									a1 &= 0xFF
									a1 *= a2
									a1 >>= 8
									a1 <<= 16
									t1 |= a1
									movi @a1, 0xFF000000
									t1 |= a1
									mem32[rgba + t0] = t1:32
								end
							end

							a1 = mem64[stack + frame.x]
							a1 += 1
							mem64[stack + frame.x] = a1
							a2 = mem64[stack + frame.x1]
							a2 -= 1
						end
						t0 = mem64[stack + frame.y]
						t0 += 1
						mem64[stack + frame.y] = t0
						t1 = mem64[stack + frame.y1]
						t1 -= 1
					end
				end
			end
		end
		ret
	end

// studio_edge_pass(arg0=*StudioFb)
align 4
edge_pass:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let t0 @ abi.t0
		frame save abi.lr, locals(vp: u8[16]), align 16
			addr_stack @a1, frame.vp
			t0 = 0
			mem32[a1 + StudioVp.x] = t0:32
			mem32[a1 + StudioVp.y] = t0:32
			t0 = mem32[a0 + Framebuffer.width]
			mem32[a1 + StudioVp.w] = t0:32
			t0 = mem32[a0 + Framebuffer.height]
			mem32[a1 + StudioVp.h] = t0:32
			invoke edge_pass_viewport
		end
		ret
	end

// _studio_draw_quad_label(arg0=*StudioFb fb, arg1=ox, arg2=oy, arg3=preset_0_to_3)
// Draws a crisp dark badge pill + 5x7 ASCII label (ISO / FRONT / RIGHT / TOP) at (ox, oy)
// using the exact 5x7 glyph bitmaps from std/gfx/font5x7.asm.
align 4
_studio_draw_quad_label:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(fb_w: u64, fb_h: u64, ox: u64, oy: u64, nch: u64, bw: u64, ci: u64, str_pack: u64), align 16
			let rgba @ abi.s0, row @ abi.s1, col @ abi.s2, glyph @ abi.s3, px @ abi.s4
			rgba = mem64[a0 + Framebuffer.rgba]
			t0 = mem32[a0 + Framebuffer.width]
			mem64[stack + frame.fb_w] = t0
			t0 = mem32[a0 + Framebuffer.height]
			mem64[stack + frame.fb_h] = t0
			mem64[stack + frame.ox] = a1
			mem64[stack + frame.oy] = a2

			// Pack up to 5 ASCII chars into str_pack (char 0 in LSB)
			match a3
				when ViewPreset.FRONT then
					// "FRONT" = 0x46, 0x52, 0x4F, 0x4E, 0x54
					movi @t0, 0x000000544E4F5246
					t1 = 5
				when ViewPreset.RIGHT then
					// "RIGHT" = 0x52, 0x49, 0x47, 0x48, 0x54
					movi @t0, 0x0000005448474952
					t1 = 5
				when ViewPreset.TOP then
					// "TOP" = 0x54, 0x4F, 0x50
					movi @t0, 0x0000000000504F54
					t1 = 3
				else
					// "ISO" = 0x49, 0x53, 0x4F
					movi @t0, 0x00000000004F5349
					t1 = 3
			end
			mem64[stack + frame.str_pack] = t0
			mem64[stack + frame.nch] = t1
			t0 = t1
			a0 = 6
			t0 *= a0
			t0 += 4
			mem64[stack + frame.bw] = t0

			// 1. Dark badge pill [ox .. ox+bw-1] x [oy .. oy+10]
			row = 0
			while row <u 11 do
				a4 = mem64[stack + frame.oy]
				a4 += row
				t0 = mem64[stack + frame.fb_h]
				if a4 <u t0 then
					col = 0
					t1 = mem64[stack + frame.bw]
					while col <u t1 do
						px = mem64[stack + frame.ox]
						px += col
						a5 = mem64[stack + frame.fb_w]
						if px <u a5 then
							a0 = a4
							a0 *= a5
							a0 += px
							a0 <<= 2
							movi @a1, LABEL_BG_RGBA
							mem32[rgba + a0] = a1:32
						end
						col += 1
						t1 = mem64[stack + frame.bw]
					end
				end
				row += 1
			end

			// 2. Render each 5x7 character glyph at (ox + 2 + ci*6, oy + 2)
			t0 = 0
			mem64[stack + frame.ci] = t0
			t1 = mem64[stack + frame.nch]
			while t0 <u t1 do
				a0 = mem64[stack + frame.str_pack]
				a1 = a0
				a1 &= 0xFF
				a0 >>= 8
				mem64[stack + frame.str_pack] = a0

				// Exact 5x7 glyph rows from std/gfx/font5x7.asm (row 0 in byte 0 .. row 6 in byte 6)
				glyph = 0
				match a1
					when 0x46 then
						movi @glyph, 0x001010101E10101F // 'F'
					when 0x47 then
						movi @glyph, 0x000F11111710110E // 'G'
					when 0x48 then
						movi @glyph, 0x001111111F111111 // 'H'
					when 0x49 then
						movi @glyph, 0x000E04040404040E // 'I'
					when 0x4E then
						movi @glyph, 0x0011111113151911 // 'N'
					when 0x4F then
						movi @glyph, 0x000E11111111110E // 'O'
					when 0x50 then
						movi @glyph, 0x001010101E11111E // 'P'
					when 0x52 then
						movi @glyph, 0x001112141E11111E // 'R'
					when 0x53 then
						movi @glyph, 0x001E01010E10100F // 'S'
					when 0x54 then
						movi @glyph, 0x000404040404041F // 'T'
				end

				row = 0
				while row <u 7 do
					a2 = glyph
					a2 &= 0x1F                      // 5-bit row mask (bit 4 = leftmost col 0)
					glyph >>= 8
					if a2 ~= 0 then
						a4 = mem64[stack + frame.oy]
						a4 += 2
						a4 += row
						a5 = mem64[stack + frame.fb_h]
						if a4 <u a5 then
							col = 0
							a3 = 16                 // bit mask 0x10 -> 0x01
							while col <u 5 do
								a1 = a2
								a1 &= a3
								if a1 ~= 0 then
									px = mem64[stack + frame.ci]
									a0 = 6
									px *= a0
									px += 2
									px += col
									a0 = mem64[stack + frame.ox]
									px += a0
									a0 = mem64[stack + frame.fb_w]
									if px <u a0 then
										a1 = a4
										a1 *= a0
										a1 += px
										a1 <<= 2
										movi @a0, LABEL_FG_RGBA
										mem32[rgba + a1] = a0:32
									end
								end
								a3 >>= 1
								col += 1
							end
						end
					end
					row += 1
				end

				t0 = mem64[stack + frame.ci]
				t0 += 1
				mem64[stack + frame.ci] = t0
				t1 = mem64[stack + frame.nch]
			end
		end
		ret
	end

// ---- Selectable Preview Helpers ----

// Engineering grid: eight divisions in each direction, clipped to the viewport.
align 4
_studio_preview_grid:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let fb @ abi.s0, vp @ abi.s1, i @ abi.s2
			fb = a0
			vp = a1
			movi @a2, GRID_BG_RGBA
			invoke clear_viewport
			i = 1
			t0 = mem32[vp + StudioVp.w]
			if t0 == 0 then
				i = 8
			end
			t0 = mem32[vp + StudioVp.h]
			if t0 == 0 then
				i = 8
			end
			while i <u 8 do
				a0 = mem32[vp + StudioVp.w]
				a0 *= i
				a0 >>= 3
				t0 = mem32[vp + StudioVp.x]
				a0 += t0
				a2 = mem32[vp + StudioVp.y]
				a3 = a2
				t0 = mem32[vp + StudioVp.h]
				a3 += t0
				a3 -= 1
				a2 <<= 32
				a2 |= a0
				a3 <<= 32
				a3 |= a0
				a0 = fb
				a1 = vp
				movi @a4, GRID_LINE_RGBA
				invoke draw_line_viewport

				a0 = mem32[vp + StudioVp.h]
				a0 *= i
				a0 >>= 3
				t0 = mem32[vp + StudioVp.y]
				a0 += t0
				a0 <<= 32
				a2 = mem32[vp + StudioVp.x]
				a3 = a2
				t0 = mem32[vp + StudioVp.w]
				a3 += t0
				a3 -= 1
				a2 |= a0
				a3 |= a0
				a0 = fb
				a1 = vp
				movi @a4, GRID_LINE_RGBA
				invoke draw_line_viewport
				i += 1
			end
		end
		ret
	end

// Scale reference: choose the largest 1, 2 or 5 decade that fits a quarter viewport.
align 4
_studio_preview_scale:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(unit: u64, pixels: u64, target: u64, len: u64, tick: u64), align 16
			let fb @ abi.s0, vp @ abi.s1, cam @ abi.s2, x @ abi.s3, y @ abi.s4
			fb = a0
			vp = a1
			cam = a2
			t0 = mem32[vp + StudioVp.w]
			t1 = mem32[vp + StudioVp.h]
			if t0 >=u 8 then
				if t1 >=u 8 then
					x = t0
					x >>= 4
					if x >u 16 then
						x = 16
					end
					if x == 0 then
						x = 1
					end
					y = t1
					y >>= 3
					if y >u 16 then
						y = 16
					end
					t0 = mem32[vp + StudioVp.h]
					t0 -= y
					t0 -= 1
					t1 = mem32[vp + StudioVp.y]
					t0 += t1
					y = t0
					t0 = mem32[vp + StudioVp.x]
					x += t0
					t0 = mem32[vp + StudioVp.w]
					t0 >>= 2
					mem64[stack + frame.target] = t0
					movi @t0, fm.F64_ONE
					mem64[stack + frame.unit] = t0
					a0 = mem64[cam + StudioCam.scale]
					movi @a1, fm.F64_ZERO
					r0 = f64_cmp_lt(a1, a0)
					if r0 ~= 0 then
						a0 = mem64[stack + frame.target]
						r0 = i64_to_f64(a0)
						mem64[stack + frame.pixels] = r0
						a0 = mem64[cam + StudioCam.scale]
						a1 = mem64[stack + frame.pixels]
						r0 = f64_cmp_lt(a1, a0)
						while r0 ~= 0 do
							a0 = mem64[stack + frame.unit]
							movi @a1, 0x4024000000000000
							r0 = f64_div(a0, a1)
							mem64[stack + frame.unit] = r0
							t0 = r0
							a0 = mem64[cam + StudioCam.scale]
							a1 = t0
							r0 = f64_mul(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.pixels]
							r0 = f64_cmp_lt(a1, a0)
						end
						a0 = mem64[stack + frame.unit]
						movi @a1, 0x4024000000000000
						r0 = f64_mul(a0, a1)
						t0 = r0
						a0 = mem64[cam + StudioCam.scale]
						a1 = t0
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.pixels]
						r0 = f64_cmp_le(a0, a1)
						while r0 ~= 0 do
							a0 = mem64[stack + frame.unit]
							movi @a1, 0x4024000000000000
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.unit] = r0
							movi @a1, 0x4024000000000000
							a0 = r0
							r0 = f64_mul(a0, a1)
							t0 = r0
							a0 = mem64[cam + StudioCam.scale]
							a1 = t0
							r0 = f64_mul(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.pixels]
							r0 = f64_cmp_le(a0, a1)
						end
						a0 = mem64[stack + frame.unit]
						movi @a1, 0x4014000000000000
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.pixels] = r0
						t0 = r0
						a0 = mem64[cam + StudioCam.scale]
						a1 = t0
						r0 = f64_mul(a0, a1)
						a0 := r0
						t0 = a0
						a1 = mem64[stack + frame.target]
						r0 = i64_to_f64(a1)
						a1 = r0
						a0 = t0
						r0 = f64_cmp_le(a0, a1)
						if r0 ~= 0 then
							t0 = mem64[stack + frame.pixels]
							mem64[stack + frame.unit] = t0
						else
							a0 = mem64[stack + frame.unit]
							movi @a1, fm.F64_TWO
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.pixels] = r0
							t0 = r0
							a0 = mem64[cam + StudioCam.scale]
							a1 = t0
							r0 = f64_mul(a0, a1)
							a0 := r0
							t0 = a0
							a1 = mem64[stack + frame.target]
							r0 = i64_to_f64(a1)
							a1 = r0
							a0 = t0
							r0 = f64_cmp_le(a0, a1)
							if r0 ~= 0 then
								t0 = mem64[stack + frame.pixels]
								mem64[stack + frame.unit] = t0
							end
						end
						a0 = mem64[stack + frame.unit]
						a1 = mem64[cam + StudioCam.scale]
						r0 = f64_mul(a0, a1)
						a0 := r0
						r0 = f64_to_i64(a0)
						if r0 <s 1 then
							r0 = 1
						end
						t0 = mem64[stack + frame.target]
						if r0 >u t0 then
							r0 = t0
						end
						mem64[stack + frame.len] = r0
						if r0 >u 0 then
							// Horizontal bar and end caps; midpoint is taller than quarter ticks.
							a0 = fb
							a1 = vp
							a2 = y
							a2 <<= 32
							a2 |= x
							a3 = x
							t0 = mem64[stack + frame.len]
							a3 += t0
							t0 = y
							t0 <<= 32
							a3 |= t0
							movi @a4, LABEL_FG_RGBA
							invoke draw_line_viewport
							t0 = 0
							mem64[stack + frame.tick] = t0
							while t0 <=u 4 do
								a0 = mem64[stack + frame.len]
								a0 *= t0
								a0 >>= 2
								a0 += x
								a1 = y
								t1 = mem64[stack + frame.tick]
								t1 &= 1
								if t1 ~= 0 then
									if y >=u 2 then
										a1 -= 2
									end
								else
									if y >=u 4 then
										a1 -= 4
									end
								end
								a2 = y
								a2 <<= 32
								a2 |= a0
								a3 = a1
								a3 <<= 32
								a3 |= a0
								a0 = fb
								a1 = vp
								movi @a4, LABEL_FG_RGBA
								invoke draw_line_viewport
								t0 = mem64[stack + frame.tick]
								t0 += 1
								mem64[stack + frame.tick] = t0
							end
						end
					end
				end
			end
		end
		ret
	end

// Top-down horizontal contour. Each vertex on the plane is collected once; strict
// crossings are interpolated, and coplanar triangles contribute all three edges.
align 4
_studio_preview_section:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(arr: u64, cnt: u64, plane: u64, tri: u64, edge: u64, n: u64, z0: u64, z1: u64, side: u64, p0: u64, p1: u64, out: u64, t: u64, v0: u8[24], v1: u8[24], v2: u8[24], points: u8[48], screen: u8[24]), align 16
			let fb @ abi.s0, cam @ abi.s1, vp @ abi.s2, mp @ abi.s3, mi @ abi.s4
			fb = a0
			cam = a1
			vp = a2
			mem64[stack + frame.arr] = a3
			mem64[stack + frame.cnt] = a4
			let a5 @ abi.arg5
			mem64[stack + frame.plane] = a5
			if a3 ~= 0 then
				mi = 0
				t1 = mem64[stack + frame.cnt]
				while mi <u t1 do
					t0 = mi
					t0 <<= 3
					a0 = mem64[stack + frame.arr]
					mp = mem64[a0 + t0]
					if mp ~= 0 then
						t0 = 0
						mem64[stack + frame.tri] = t0
						t1 = mem32[mp + abi0.EditMesh.tri_count]
						while t0 <u t1 do
							t0 = 0
							mem64[stack + frame.edge] = t0
							while t0 <u 3 do
								t1 = mem64[stack + frame.tri]
								t1 <<= 2
								if t0 == 0 then
									a0 = mem64[mp + abi0.EditMesh.tris_i0]
								elseif t0 == 1 then
									a0 = mem64[mp + abi0.EditMesh.tris_i1]
								else
									a0 = mem64[mp + abi0.EditMesh.tris_i2]
								end
								t1 = mem32[a0 + t1]
								t1 <<= 3
								addr_stack @a2, frame.v0
								a0 = 24
								t0 *= a0
								a2 += t0
								a0 = mem64[mp + abi0.EditMesh.verts_x]
								a0 = mem64[a0 + t1]
								mem64[a2 + fm.Vec3f64.x] = a0
								a0 = mem64[mp + abi0.EditMesh.verts_y]
								a0 = mem64[a0 + t1]
								mem64[a2 + fm.Vec3f64.y] = a0
								a0 = mem64[mp + abi0.EditMesh.verts_z]
								a0 = mem64[a0 + t1]
								mem64[a2 + fm.Vec3f64.z] = a0
								t0 = mem64[stack + frame.edge]
								t0 += 1
								mem64[stack + frame.edge] = t0
							end

							t0 = 0
							mem64[stack + frame.n] = t0
							mem64[stack + frame.edge] = t0
							while t0 <u 3 do
								if t0 == 0 then
									addr_stack @a0, frame.v0
									addr_stack @a1, frame.v1
								elseif t0 == 1 then
									addr_stack @a0, frame.v1
									addr_stack @a1, frame.v2
								else
									addr_stack @a0, frame.v2
									addr_stack @a1, frame.v0
								end
								mem64[stack + frame.p0] = a0
								mem64[stack + frame.p1] = a1
								t0 = mem64[a0 + fm.Vec3f64.z]
								mem64[stack + frame.z0] = t0
								t0 = mem64[a1 + fm.Vec3f64.z]
								mem64[stack + frame.z1] = t0
								a0 = mem64[stack + frame.z0]
								a1 = mem64[stack + frame.plane]
								r0 = f64_cmp_eq(a0, a1)
								if r0 ~= 0 then
									addr_stack @a0, frame.points
									t0 = mem64[stack + frame.n]
									t0 <<= 4
									a0 += t0
									a1 = mem64[stack + frame.p0]
									t0 = mem64[a1 + fm.Vec3f64.x]
									mem64[a0 + 0] = t0
									t0 = mem64[a1 + fm.Vec3f64.y]
									mem64[a0 + 8] = t0
									t0 = mem64[stack + frame.n]
									t0 += 1
									mem64[stack + frame.n] = t0
								else
									a0 = mem64[stack + frame.z0]
									a1 = mem64[stack + frame.plane]
									r0 = f64_cmp_lt(a0, a1)
									mem64[stack + frame.side] = r0
									a0 = mem64[stack + frame.z1]
									a1 = mem64[stack + frame.plane]
									r0 = f64_cmp_lt(a0, a1)
									t0 = mem64[stack + frame.side]
									if r0 ~= t0 then
										a0 = mem64[stack + frame.z1]
										a1 = mem64[stack + frame.plane]
										r0 = f64_cmp_eq(a0, a1)
										if r0 == 0 then
											a0 = mem64[stack + frame.plane]
											a1 = mem64[stack + frame.z0]
											r0 = f64_sub(a0, a1)
											mem64[stack + frame.t] = r0
											a0 = mem64[stack + frame.z1]
											a1 = mem64[stack + frame.z0]
											r0 = f64_sub(a0, a1)
											a1 = r0
											a0 = mem64[stack + frame.t]
											r0 = f64_div(a0, a1)
											mem64[stack + frame.t] = r0
											addr_stack @a0, frame.points
											t0 = mem64[stack + frame.n]
											t0 <<= 4
											a0 += t0
											mem64[stack + frame.out] = a0
											a1 = mem64[stack + frame.p0]
											a2 = mem64[stack + frame.p1]
											t0 = mem64[a2 + fm.Vec3f64.x]
											t1 = mem64[a1 + fm.Vec3f64.x]
											a3 = t1
											r0 = f64_sub(t0, t1)
											t0 = r0
											t1 = mem64[stack + frame.t]
											r0 = f64_mul(t0, t1)
											t0 = r0
											r0 = f64_add(a3, t0)
											t1 = mem64[stack + frame.out]
											mem64[t1 + 0] = r0
											t0 = mem64[a2 + fm.Vec3f64.y]
											t1 = mem64[a1 + fm.Vec3f64.y]
											a3 = t1
											r0 = f64_sub(t0, t1)
											t0 = r0
											t1 = mem64[stack + frame.t]
											r0 = f64_mul(t0, t1)
											t0 = r0
											r0 = f64_add(a3, t0)
											t1 = mem64[stack + frame.out]
											mem64[t1 + 8] = r0
											t0 = mem64[stack + frame.n]
											t0 += 1
											mem64[stack + frame.n] = t0
										end
									end
								end
								t0 = mem64[stack + frame.edge]
								t0 += 1
								mem64[stack + frame.edge] = t0
							end

							// Project the world-space section points in top view.
							t0 = 0
							mem64[stack + frame.edge] = t0
							t1 = mem64[stack + frame.n]
							while t0 <u t1 do
								t0 <<= 4
								addr_stack @a0, frame.points
								a0 += t0
								a1 = mem64[cam + StudioCam.cx]
								a2 = mem64[a0 + 0]
								r0 = f64_sub(a2, a1)
								a0 := r0
								a1 = mem64[cam + StudioCam.scale]
								r0 = f64_mul(a0, a1)
								t1 = r0
								t0 = mem32[vp + StudioVp.w]
								t0 >>= 1
								a0 = t0
								t0 = mem32[vp + StudioVp.x]
								a0 += t0
								t0 = t1
								r0 = i64_to_f64(a0)
								a0 = r0
								a1 = t0
								r0 = f64_add(a0, a1)
								a0 := r0
								r0 = f64_to_i64(a0)
								mem64[stack + frame.t] = r0

								t0 = mem64[stack + frame.edge]
								t0 <<= 4
								addr_stack @a0, frame.points
								a0 += t0
								a1 = mem64[cam + StudioCam.cy]
								a2 = mem64[a0 + 8]
								r0 = f64_sub(a2, a1)
								a0 := r0
								a1 = mem64[cam + StudioCam.scale]
								r0 = f64_mul(a0, a1)
								t1 = r0
								t0 = mem32[vp + StudioVp.h]
								t0 >>= 1
								a0 = t0
								t0 = mem32[vp + StudioVp.y]
								a0 += t0
								t0 = t1
								r0 = i64_to_f64(a0)
								a0 = r0
								a1 = t0
								r0 = f64_sub(a0, a1)
								a0 := r0
								r0 = f64_to_i64(a0)
								r0 <<= 32
								t0 = mem64[stack + frame.t]
								movi @t1, 0xFFFFFFFF
								t0 &= t1
								r0 |= t0
								t0 = mem64[stack + frame.edge]
								t0 <<= 3
								t1 = r0
								addr_stack @a0, frame.screen
								mem64[a0 + t0] = t1
								t0 = mem64[stack + frame.edge]
								t0 += 1
								mem64[stack + frame.edge] = t0
								t1 = mem64[stack + frame.n]
							end

							t0 = mem64[stack + frame.n]
							if t0 >u 0 then
								if t0 >u 3 then
									t0 = 3
								end
								mem64[stack + frame.edge] = t0
								if t0 == 1 then
									t0 = 0
								else
									t0 = 1
								end
								addr_stack @a0, frame.screen
								t0 <<= 3
								a3 = mem64[a0 + t0]
								a2 = mem64[a0 + 0]
								a0 = fb
								a1 = vp
								movi @a4, WIRE_RGBA
								invoke draw_line_viewport
								t0 = mem64[stack + frame.edge]
								if t0 == 3 then
									addr_stack @a0, frame.screen
									a2 = mem64[a0 + 8]
									a3 = mem64[a0 + 16]
									a0 = fb
									a1 = vp
									movi @a4, WIRE_RGBA
									invoke draw_line_viewport
									addr_stack @a0, frame.screen
									a2 = mem64[a0 + 16]
									a3 = mem64[a0 + 0]
									a0 = fb
									a1 = vp
									movi @a4, WIRE_RGBA
									invoke draw_line_viewport
								end
							end
							t0 = mem64[stack + frame.tri]
							t0 += 1
							mem64[stack + frame.tri] = t0
							t1 = mem32[mp + abi0.EditMesh.tri_count]
						end
					end
					mi += 1
					t1 = mem64[stack + frame.cnt]
				end
			end
		end
		ret
	end

// ---- High-Level Scene Renderers (Single View & Four-View / Quad PNG) ----

// studio_render_single_png(arg0=*StudioFb, arg1=**EditMesh array, arg2=mesh_count, arg3=view_preset)
//   -> (ret0=png_bytes, ret1=status)
align 4
render_single_png:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scene_inv: u8[96], cam: u8[112], vp: u8[16]), align 16
			let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, preset @ abi.s3, i @ abi.s4
			fb = a0
			arr = a1
			cnt = a2
			preset = a3

			// Clear framebuffer
			a0 = fb
			invoke clear

			// Fast O(V) zero-allocation combined scene AABB
			a0 = arr
			a1 = cnt
			addr_stack @a2, frame.scene_inv
			invoke _studio_compute_scene_aabb

			// Setup orthographic camera basis + tight 2D projected (u, v) AABB framing (~86% fill)
			addr_stack @a0, frame.cam
			addr_stack @a1, frame.scene_inv
			a2 = mem32[fb + Framebuffer.width]
			t0 = mem32[fb + Framebuffer.height]
			if t0 <u a2 then
				a2 = t0
			end
			a3 = preset
			invoke cam_setup

			addr_stack @a0, frame.cam
			a1 = arr
			a2 = cnt
			a3 = mem32[fb + Framebuffer.width]
			a4 = mem32[fb + Framebuffer.height]
			invoke _studio_cam_fit_2d

			addr_stack @t0, frame.vp
			t1 = 0
			mem32[t0 + StudioVp.x] = t1:32
			mem32[t0 + StudioVp.y] = t1:32
			t1 = mem32[fb + Framebuffer.width]
			mem32[t0 + StudioVp.w] = t1:32
			t1 = mem32[fb + Framebuffer.height]
			mem32[t0 + StudioVp.h] = t1:32

			// Pass 0: opaque meshes (alpha == 255, writing Z-buffer)
			i = 0
			while i <u cnt do
				t0 = i
				t0 <<= 3
				a1 = mem64[arr + t0]
				if a1 ~= 0 then
					t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
					t1 >>= 24
					t1 &= 0xFF
					if t1 == 255 then
						a0 = fb
						addr_stack @a2, frame.cam
						addr_stack @a3, frame.vp
						invoke draw_mesh_viewport
					end
				end
				i += 1
			end

			// Pass 1: translucent meshes (alpha < 255, alpha-blended without overwriting Z-buffer)
			i = 0
			while i <u cnt do
				t0 = i
				t0 <<= 3
				a1 = mem64[arr + t0]
				if a1 ~= 0 then
					t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
					t1 >>= 24
					t1 &= 0xFF
					if t1 <u 255 then
						a0 = fb
						addr_stack @a2, frame.cam
						addr_stack @a3, frame.vp
						invoke draw_mesh_viewport
					end
				end
				i += 1
			end

			// 8-neighbor silhouette & cavity SSAO-lite edge pass
			a0 = fb
			invoke edge_pass

			// Encode RFC 2083 PNG via official std/gfx/png.asm (skip if png_cap == 0 for live native preview!)
			a4 = mem64[fb + Framebuffer.png_cap]
			if a4 == 0 then
				r0 = 0
				r1 = abi0.REGI_OK
			else
				a0 = mem64[fb + Framebuffer.rgba]
				a1 = mem32[fb + Framebuffer.width]
				a2 = mem32[fb + Framebuffer.height]
				a3 = mem64[fb + Framebuffer.png_out]
				a5 = fb
				a5 += Framebuffer.png_scratch
				invoke encode_png_rgba8
				if r1 == 0 then
					r0 = 0
					r1 = abi0.REGI_ERR_IO
				else
					r1 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// render_single_mode_png(arg0=*StudioFb, arg1=**EditMesh, arg2=mesh_count, arg3=view_preset, arg4=mode_flags, arg5=section_z_f64) -> (ret0=png_len, ret1=status)
align 4
render_single_mode_png:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		if a1 == 0 then
			a2 = 0
		end
		t0 = a4
		t0 &= 15
		if t0 == PREVIEW_MODE_SOLID then
			t0 = a4
			t0 &= PREVIEW_FLAG_SCALE_REF
			if t0 == 0 then
				tail_invoke render_single_png
			end
		end
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scene_inv: u8[96], cam: u8[112], vp: u8[16], mode: u64, scale_ref: u64, plane: u64), align 16
			let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, preset @ abi.s3, i @ abi.s4
			fb = a0
			arr = a1
			cnt = a2
			preset = a3
			t0 = a4
			t0 &= 15
			if t0 >u PREVIEW_MODE_ORTHO then
				t0 = PREVIEW_MODE_SOLID
			end
			mem64[stack + frame.mode] = t0
			t0 = a4
			t0 &= PREVIEW_FLAG_SCALE_REF
			mem64[stack + frame.scale_ref] = t0
			mem64[stack + frame.plane] = a5

			t0 = mem64[stack + frame.mode]
			if t0 == PREVIEW_MODE_SOLID then
				a0 = fb
				a1 = arr
				a2 = cnt
				a3 = preset
				invoke render_single_png
			end

			a0 = arr
			a1 = cnt
			addr_stack @a2, frame.scene_inv
			invoke _studio_compute_scene_aabb
			addr_stack @a0, frame.cam
			addr_stack @a1, frame.scene_inv
			a2 = mem32[fb + Framebuffer.width]
			t0 = mem32[fb + Framebuffer.height]
			if t0 <u a2 then
				a2 = t0
			end
			a3 = preset
			t0 = mem64[stack + frame.mode]
			if t0 == PREVIEW_MODE_SECTION then
				a3 = VIEW_TOP
			end
			invoke cam_setup
			addr_stack @a0, frame.cam
			a1 = arr
			a2 = cnt
			a3 = mem32[fb + Framebuffer.width]
			a4 = mem32[fb + Framebuffer.height]
			invoke _studio_cam_fit_2d

			addr_stack @t0, frame.vp
			t1 = 0
			mem32[t0 + StudioVp.x] = t1:32
			mem32[t0 + StudioVp.y] = t1:32
			t1 = mem32[fb + Framebuffer.width]
			mem32[t0 + StudioVp.w] = t1:32
			t1 = mem32[fb + Framebuffer.height]
			mem32[t0 + StudioVp.h] = t1:32

			t0 = mem64[stack + frame.mode]
			if t0 ~= PREVIEW_MODE_SOLID then
				a0 = fb
				addr_stack @a1, frame.vp
				invoke _studio_preview_grid
				if arr ~= 0 then
					i = 0
					while i <u cnt do
						t0 = i
						t0 <<= 3
						a1 = mem64[arr + t0]
						if a1 ~= 0 then
							a0 = fb
							addr_stack @a2, frame.cam
							addr_stack @a3, frame.vp
							t0 = mem64[stack + frame.mode]
							if t0 == PREVIEW_MODE_ORTHO then
								invoke draw_mesh_viewport
							else
								a4 = Workspace.WIREFRAME
								a5 = 0
								if t0 == PREVIEW_MODE_SECTION then
									movi @a5, 0xFF4A4540
								end
								invoke draw_mesh_viewport_mode
							end
						end
						i += 1
					end
				end
				t0 = mem64[stack + frame.mode]
				if t0 == PREVIEW_MODE_ORTHO then
					a0 = fb
					invoke edge_pass
				elseif t0 == PREVIEW_MODE_SECTION then
					a0 = fb
					addr_stack @a1, frame.cam
					addr_stack @a2, frame.vp
					a3 = arr
					a4 = cnt
					a5 = mem64[stack + frame.plane]
					invoke _studio_preview_section
				end
			end

			t0 = mem64[stack + frame.scale_ref]
			if t0 ~= 0 then
				a0 = fb
				addr_stack @a1, frame.vp
				addr_stack @a2, frame.cam
				invoke _studio_preview_scale
			end
			a4 = mem64[fb + Framebuffer.png_cap]
			if a4 == 0 then
				r0 = 0
				r1 = abi0.REGI_OK
			else
				a0 = mem64[fb + Framebuffer.rgba]
				a1 = mem32[fb + Framebuffer.width]
				a2 = mem32[fb + Framebuffer.height]
				a3 = mem64[fb + Framebuffer.png_out]
				a5 = fb
				a5 += Framebuffer.png_scratch
				invoke encode_png_rgba8
				if r1 == 0 then
					r0 = 0
					r1 = abi0.REGI_ERR_IO
				else
					r1 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// studio_render_quad_png(arg0=*StudioFb, arg1=**EditMesh array, arg2=mesh_count)
//   -> (ret0=png_bytes, ret1=status)
// Renders 4-view orthographic/isometric sheet (TL=Iso, TR=Front, BL=Right, BR=Top) into one PNG!
align 4
render_quad_png:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scene_inv: u8[96], cam: u8[112], vp: u8[16], hw: u64, hh: u64), align 16
			let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, q @ abi.s3, i @ abi.s4
			fb = a0
			arr = a1
			cnt = a2

			a0 = fb
			invoke clear

			t0 = mem32[fb + Framebuffer.width]
			t0 >>= 1
			mem64[stack + frame.hw] = t0
			t0 = mem32[fb + Framebuffer.height]
			t0 >>= 1
			mem64[stack + frame.hh] = t0

			// Fast O(V) zero-allocation combined scene AABB
			a0 = arr
			a1 = cnt
			addr_stack @a2, frame.scene_inv
			invoke _studio_compute_scene_aabb

			// Render 4 quadrants: q=0 (TL Iso), q=1 (TR Front), q=2 (BL Right), q=3 (BR Top)
			q = 0
			while q <u 4 do
				addr_stack @a0, frame.cam
				addr_stack @a1, frame.scene_inv
				a2 = mem64[stack + frame.hw]
				t0 = mem64[stack + frame.hh]
				if t0 <u a2 then
					a2 = t0
				end
				a3 = q
				invoke cam_setup

				// Tight per-view 2D projected (u, v) framing (~86% fill)
				addr_stack @a0, frame.cam
				a1 = arr
				a2 = cnt
				a3 = mem64[stack + frame.hw]
				a4 = mem64[stack + frame.hh]
				invoke _studio_cam_fit_2d

				addr_stack @t0, frame.vp
				t1 = q
				t1 &= 1
				if t1 ~= 0 then
					t1 = mem64[stack + frame.hw]
				end
				mem32[t0 + StudioVp.x] = t1:32

				t1 = q
				t1 &= 2
				if t1 ~= 0 then
					t1 = mem64[stack + frame.hh]
				end
				mem32[t0 + StudioVp.y] = t1:32

				t1 = mem64[stack + frame.hw]
				mem32[t0 + StudioVp.w] = t1:32
				t1 = mem64[stack + frame.hh]
				mem32[t0 + StudioVp.h] = t1:32

				// Pass 0: opaque meshes (alpha == 255)
				i = 0
				while i <u cnt do
					t0 = i
					t0 <<= 3
					a1 = mem64[arr + t0]
					if a1 ~= 0 then
						t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
						t1 >>= 24
						t1 &= 0xFF
						if t1 == 255 then
							a0 = fb
							addr_stack @a2, frame.cam
							addr_stack @a3, frame.vp
							invoke draw_mesh_viewport
						end
					end
					i += 1
				end

				// Pass 1: translucent meshes (alpha < 255)
				i = 0
				while i <u cnt do
					t0 = i
					t0 <<= 3
					a1 = mem64[arr + t0]
					if a1 ~= 0 then
						t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
						t1 >>= 24
						t1 &= 0xFF
						if t1 <u 255 then
							a0 = fb
							addr_stack @a2, frame.cam
							addr_stack @a3, frame.vp
							invoke draw_mesh_viewport
						end
					end
					i += 1
				end

				// Viewport-scoped 8-neighbor silhouette & cavity SSAO-lite pass (never bleeds across seams)
				a0 = fb
				addr_stack @a1, frame.vp
				invoke edge_pass_viewport
				q += 1
			end

			// Draw clean 1px quadrant divider crosshair
			i = 0
			t0 = mem32[fb + Framebuffer.width]
			a1 = mem64[fb + Framebuffer.rgba]
			movi @a2, DIV_RGBA
			while i <u t0 do
				t1 = mem64[stack + frame.hh]
				t1 *= t0
				t1 += i
				t1 <<= 2
				mem32[a1 + t1] = a2:32
				i += 1
			end
			i = 0
			t0 = mem32[fb + Framebuffer.height]
			a0 = mem32[fb + Framebuffer.width]
			while i <u t0 do
				t1 = i
				t1 *= a0
				a3 = mem64[stack + frame.hw]
				t1 += a3
				t1 <<= 2
				mem32[a1 + t1] = a2:32
				i += 1
			end

			// Draw crisp quadrant labels (ISO, FRONT, RIGHT, TOP) in top-left corner of each quadrant
			a0 = fb
			a1 = 4
			a2 = 4
			a3 = ViewPreset.ISO
			invoke _studio_draw_quad_label

			a0 = fb
			a1 = mem64[stack + frame.hw]
			a1 += 4
			a2 = 4
			a3 = ViewPreset.FRONT
			invoke _studio_draw_quad_label

			a0 = fb
			a1 = 4
			a2 = mem64[stack + frame.hh]
			a2 += 4
			a3 = ViewPreset.RIGHT
			invoke _studio_draw_quad_label

			a0 = fb
			a1 = mem64[stack + frame.hw]
			a1 += 4
			a2 = mem64[stack + frame.hh]
			a2 += 4
			a3 = ViewPreset.TOP
			invoke _studio_draw_quad_label

			// Encode RFC 2083 PNG (skip if png_cap == 0 for native live preview!)
			a4 = mem64[fb + Framebuffer.png_cap]
			if a4 == 0 then
				r0 = 0
				r1 = abi0.REGI_OK
			else
				a0 = mem64[fb + Framebuffer.rgba]
				a1 = mem32[fb + Framebuffer.width]
				a2 = mem32[fb + Framebuffer.height]
				a3 = mem64[fb + Framebuffer.png_out]
				a5 = fb
				a5 += Framebuffer.png_scratch
				invoke encode_png_rgba8
				if r1 == 0 then
					r0 = 0
					r1 = abi0.REGI_ERR_IO
				else
					r1 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// encode_png_rgba8(arg0=*u8 rgba, arg1=w, arg2=h, arg3=*u8 dst, arg4=dst_cap, arg5=*it.ScratchSlice)
//   -> (ret0=out_bytes, ret1=1 ok | 0 err)
align 4
encode_png_rgba8:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, locals(ed: u8[80], out_n: u64), align 16
			addr_stack @t0, frame.ed
			mem64[t0 + it.EncodeDesc.src] = a0
			mem64[t0 + it.EncodeDesc.dst] = a3
			mem64[t0 + it.EncodeDesc.dst_capacity] = a4
			t1 = mem64[a5 + it.ScratchSlice.data]
			mem64[t0 + it.EncodeDesc.scratch_ptr] = t1
			t1 = mem64[a5 + it.ScratchSlice.length]
			mem64[t0 + it.EncodeDesc.scratch_len] = t1
			addr_stack @t1, frame.out_n
			a0 = 0
			mem64[t1] = a0
			mem64[t0 + it.EncodeDesc.out_bytes] = t1
			mem32[t0 + it.EncodeDesc.width] = a1:32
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
			if r0 == it.OK then
				r0 = mem64[stack + frame.out_n]
				r1 = 1
			else
				r0 = 0
				r1 = 0
			end
		end
		ret
	end

// ---- General-Purpose Independent Per-Quadrant Free Camera (QuadCam[4]) ----

// studio_quad_cams_init(arg0=*QuadCam cams_4)
align 4
quad_cams_init:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, align 16
			let cp @ abi.s0
			cp = a0
			a1 = QuadCam.SIZE * 4
			invoke mem.zero

			// Q0 (TL): Iso 3/4 (yaw = -0.785398, pitch = 0.52, zoom = 1.0)
			movi @t0, 0xBFE921FB54442D18        // -pi/4
			mem64[cp + 0 + QuadCam.yaw] = t0
			movi @t0, 0x3FE0A3D70A3D70A4        // +0.52 rad (~30 deg)
			mem64[cp + 0 + QuadCam.pitch] = t0
			movi @t0, fm.F64_ONE
			mem64[cp + 0 + QuadCam.zoom] = t0

			// Q1 (TR): Front (yaw = 0.0, pitch = 0.0, zoom = 1.0)
			movi @t0, fm.F64_ONE
			mem64[cp + 64 + QuadCam.zoom] = t0

			// Q2 (BL): Right (yaw = +pi/2, pitch = 0.0, zoom = 1.0)
			movi @t0, 0x3FF921FB54442D18        // +pi/2
			mem64[cp + 128 + QuadCam.yaw] = t0
			movi @t0, fm.F64_ONE
			mem64[cp + 128 + QuadCam.zoom] = t0

			// Q3 (BR): 3/4 Front-Right Hero Angle for Live MagicaCSG SDF Volume (yaw=-0.55, pitch=+0.26, zoom=1.15)
			movi @t0, 0xBFE199999999999A        // -0.55 rad
			mem64[cp + 192 + QuadCam.yaw] = t0
			movi @t0, 0x3FD0A3D70A3D70A4        // +0.26 rad
			mem64[cp + 192 + QuadCam.pitch] = t0
			movi @t0, 0x3FF2666666666666        // 1.15 zoom
			mem64[cp + 192 + QuadCam.zoom] = t0
		end
		ret
	end

// studio_cam_from_quad(arg0=*StudioCam out, arg1=*MeshInvariants scene_inv, arg2=vp_dim_u64, arg3=*QuadCam qcam)
align 4
cam_from_quad:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(cy: u64, sy: u64, cp: u64, sp: u64, vp_d: u64), align 16
			let cam @ abi.s0, inv @ abi.s1, qc @ abi.s2
			cam = a0
			inv = a1
			mem64[stack + frame.vp_d] = a2
			qc = a3

			// Start from studio_cam_setup(cam, inv, vp_dim, 0) to get exact scene center, radius, scale & inv_span!
			a0 = cam
			a1 = inv
			a2 = mem64[stack + frame.vp_d]
			a3 = 0
			invoke cam_setup

			// Apply per-quadrant pan offset & zoom multiplier
			a0 = mem64[cam + StudioCam.cx]
			a1 = mem64[qc + QuadCam.pan_x]
			r0 = f64_add(a0, a1)
			mem64[cam + StudioCam.cx] = r0

			a0 = mem64[cam + StudioCam.cy]
			a1 = mem64[qc + QuadCam.pan_y]
			r0 = f64_add(a0, a1)
			mem64[cam + StudioCam.cy] = r0

			a0 = mem64[cam + StudioCam.cz]
			a1 = mem64[qc + QuadCam.pan_z]
			r0 = f64_add(a0, a1)
			mem64[cam + StudioCam.cz] = r0

			a0 = mem64[cam + StudioCam.scale]
			a1 = mem64[qc + QuadCam.zoom]
			r0 = f64_mul(a0, a1)
			mem64[cam + StudioCam.scale] = r0

			// Spherical orthonormal basis from (yaw, pitch):
			//   fwd = (cos(p)*sin(y), -cos(p)*cos(y), sin(p))  (points toward eye!)
			//   right = (cos(y), sin(y), 0)
			//   up = cross(fwd, right) = (-sin(p)*sin(y), sin(p)*cos(y), cos(p))
			a0 = mem64[qc + QuadCam.yaw]
			invoke fm.cos
			mem64[stack + frame.cy] = r0
			a0 = mem64[qc + QuadCam.yaw]
			invoke fm.sin
			mem64[stack + frame.sy] = r0
			a0 = mem64[qc + QuadCam.pitch]
			invoke fm.cos
			mem64[stack + frame.cp] = r0
			a0 = mem64[qc + QuadCam.pitch]
			invoke fm.sin
			mem64[stack + frame.sp] = r0

			// right = (cy, sy, 0)
			t0 = mem64[stack + frame.cy]
			mem64[cam + StudioCam.rx] = t0
			t0 = mem64[stack + frame.sy]
			mem64[cam + StudioCam.ry] = t0
			t0 = 0
			mem64[cam + StudioCam.rz] = t0

			// fwd = (cp*sy, -cp*cy, sp)
			a0 = mem64[stack + frame.cp]
			a1 = mem64[stack + frame.sy]
			r0 = f64_mul(a0, a1)
			mem64[cam + StudioCam.fx] = r0
			a0 = mem64[stack + frame.cp]
			a1 = mem64[stack + frame.cy]
			r0 = f64_mul(a0, a1)
			a0 := r0
			invoke fm.neg
			mem64[cam + StudioCam.fy] = r0
			t0 = mem64[stack + frame.sp]
			mem64[cam + StudioCam.fz] = t0

			// up = (-sp*sy, sp*cy, cp)
			a0 = mem64[stack + frame.sp]
			a1 = mem64[stack + frame.sy]
			r0 = f64_mul(a0, a1)
			a0 := r0
			invoke fm.neg
			mem64[cam + StudioCam.ux] = r0
			a0 = mem64[stack + frame.sp]
			a1 = mem64[stack + frame.cy]
			r0 = f64_mul(a0, a1)
			mem64[cam + StudioCam.uy] = r0
			t0 = mem64[stack + frame.cp]
			mem64[cam + StudioCam.uz] = t0
		end
		ret
	end

// studio_render_quad_free(arg0=*StudioFb, arg1=**EditMesh arr, arg2=mcnt, arg3=*QuadCam cams_4, arg4=*gsdf.SdfGrid opt_sdf)
align 4
render_quad_free:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scene_inv: u8[96], cam: u8[112], vp: u8[16], rt: u8[64], hw: u64, hh: u64, qcams: u64, sdf_g: u64), align 16
			let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, q @ abi.s3, i @ abi.s4
			fb = a0
			arr = a1
			cnt = a2
			mem64[stack + frame.qcams] = a3
			mem64[stack + frame.sdf_g] = a4

			a0 = fb
			invoke clear

			t0 = mem32[fb + Framebuffer.width]
			t0 >>= 1
			mem64[stack + frame.hw] = t0
			t0 = mem32[fb + Framebuffer.height]
			t0 >>= 1
			mem64[stack + frame.hh] = t0

			// Fast O(V) zero-allocation combined scene AABB
			a0 = arr
			a1 = cnt
			addr_stack @a2, frame.scene_inv
			invoke _studio_compute_scene_aabb

			// Render all 4 quadrants independently using QuadCam[q]!
			q = 0
			while q <u 4 do
				addr_stack @a0, frame.cam
				addr_stack @a1, frame.scene_inv
				a2 = mem64[stack + frame.hw]
				t0 = mem64[stack + frame.hh]
				if t0 <u a2 then
					a2 = t0
				end
				a3 = q
				a3 <<= 6                        // * 64 B (QuadCam.SIZE)
				t0 = mem64[stack + frame.qcams]
				a3 += t0
				invoke cam_from_quad

				addr_stack @t0, frame.vp
				t1 = q
				t1 &= 1
				if t1 ~= 0 then
					t1 = mem64[stack + frame.hw]
				end
				mem32[t0 + StudioVp.x] = t1:32

				t1 = q
				t1 &= 2
				if t1 ~= 0 then
					t1 = mem64[stack + frame.hh]
				end
				mem32[t0 + StudioVp.y] = t1:32

				t1 = mem64[stack + frame.hw]
				mem32[t0 + StudioVp.w] = t1:32
				t1 = mem64[stack + frame.hh]
				mem32[t0 + StudioVp.h] = t1:32

				t0 = mem64[stack + frame.sdf_g]
				if q == 3 then
					if t0 ~= 0 then
						if cnt >u 0 then
							// Live Triangle -> MagicaCSG 64^3 SDF Volume conversion & sphere-traced clay render!
							a0 = t0
							a1 = arr
							a2 = cnt
							addr_stack @a3, frame.scene_inv
							invoke gsdf.build_from_meshes

							addr_stack @a1, frame.rt
							t1 = mem64[fb + Framebuffer.rgba]
							mem64[a1 + gsdf.SdfRenderTarget.rgba] = t1
							t1 = mem64[fb + Framebuffer.zbuf]
							mem64[a1 + gsdf.SdfRenderTarget.zbuf] = t1
							t1 = mem32[fb + Framebuffer.width]
							mem32[a1 + gsdf.SdfRenderTarget.fb_w] = t1:32
							t1 = mem32[fb + Framebuffer.height]
							mem32[a1 + gsdf.SdfRenderTarget.fb_h] = t1:32
							addr_stack @a2, frame.vp
							t1 = mem32[a2 + StudioVp.x]
							mem32[a1 + gsdf.SdfRenderTarget.vp_x] = t1:32
							t1 = mem32[a2 + StudioVp.y]
							mem32[a1 + gsdf.SdfRenderTarget.vp_y] = t1:32
							t1 = mem32[a2 + StudioVp.w]
							mem32[a1 + gsdf.SdfRenderTarget.vp_w] = t1:32
							t1 = mem32[a2 + StudioVp.h]
							mem32[a1 + gsdf.SdfRenderTarget.vp_h] = t1:32
							t1 = 1
							mem32[a1 + gsdf.SdfRenderTarget.step] = t1:32
							t1 = 0
							mem32[a1 + gsdf.SdfRenderTarget.y_start] = t1:32
							mem32[a1 + gsdf.SdfRenderTarget.y_end] = t1:32
							addr_stack @t1, frame.cam
							mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t1

							a0 = mem64[stack + frame.sdf_g]
							invoke gsdf.render_viewport
						end
					else
						// Pass 0: opaque meshes (alpha == 255)
						i = 0
						while i <u cnt do
							t0 = i
							t0 <<= 3
							a1 = mem64[arr + t0]
							if a1 ~= 0 then
								t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
								t1 >>= 24
								t1 &= 0xFF
								if t1 == 255 then
									a0 = fb
									addr_stack @a2, frame.cam
									addr_stack @a3, frame.vp
									invoke draw_mesh_viewport
								end
							end
							i += 1
						end
						// Pass 1: translucent meshes (alpha < 255)
						i = 0
						while i <u cnt do
							t0 = i
							t0 <<= 3
							a1 = mem64[arr + t0]
							if a1 ~= 0 then
								t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
								t1 >>= 24
								t1 &= 0xFF
								if t1 <u 255 then
									a0 = fb
									addr_stack @a2, frame.cam
									addr_stack @a3, frame.vp
									invoke draw_mesh_viewport
								end
							end
							i += 1
						end
					end
				else
					// Pass 0: opaque meshes (alpha == 255)
					i = 0
					while i <u cnt do
						t0 = i
						t0 <<= 3
						a1 = mem64[arr + t0]
						if a1 ~= 0 then
							t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
							t1 >>= 24
							t1 &= 0xFF
							if t1 == 255 then
								a0 = fb
								addr_stack @a2, frame.cam
								addr_stack @a3, frame.vp
								invoke draw_mesh_viewport
							end
						end
						i += 1
					end
					// Pass 1: translucent meshes (alpha < 255)
					i = 0
					while i <u cnt do
						t0 = i
						t0 <<= 3
						a1 = mem64[arr + t0]
						if a1 ~= 0 then
							t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
							t1 >>= 24
							t1 &= 0xFF
							if t1 <u 255 then
								a0 = fb
								addr_stack @a2, frame.cam
								addr_stack @a3, frame.vp
								invoke draw_mesh_viewport
							end
						end
						i += 1
					end
				end
				q += 1
			end

			a0 = fb
			invoke edge_pass

			// Crisp 1px quadrant divider crosshair across full window
			i = 0
			t0 = mem32[fb + Framebuffer.width]
			a1 = mem64[fb + Framebuffer.rgba]
			movi @a2, DIV_RGBA
			while i <u t0 do
				t1 = mem64[stack + frame.hh]
				t1 *= t0
				t1 += i
				t1 <<= 2
				mem32[a1 + t1] = a2:32
				i += 1
			end
			i = 0
			t0 = mem32[fb + Framebuffer.height]
			a0 = mem32[fb + Framebuffer.width]
			while i <u t0 do
				t1 = i
				t1 *= a0
				a3 = mem64[stack + frame.hw]
				t1 += a3
				t1 <<= 2
				mem32[a1 + t1] = a2:32
				i += 1
			end
		end
		ret
	end

// ---- Per-Quadrant Workspace Renderers (all cleanly clipped to StudioVp) ----

// studio_render_sdf_slice_vp(arg0=*StudioFb fb, arg1=*gsdf.SdfGrid sdf_g, arg2=slice_z_q16, arg3=*StudioVp vp)
// Samples gsdf.sdf_grid_sample across a 2D XY slice at Z = slice_z_q16 (0..65535) and maps
// signed distance to a crisp isoline heatmap (deep blue interior, bright white zero-contour, teal/amber exterior).
align 4
render_sdf_slice_viewport:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(x0: u64, y0: u64, w: u64, h: u64, fb_w: u64, dx: u64, dy: u64, gz: u64, py: u64, px: u64, gy: u64, gx: u64), align 16
			let fb @ abi.s0, sdf_g @ abi.s1, vp @ abi.s2, rgba @ abi.s3, i @ abi.s4
			fb = a0
			sdf_g = a1
			t0 = a2
			movi @t1, 0xFFFF
			t0 &= t1
			mem64[stack + frame.gz] = t0
			vp = a3

			// Check if SDF is valid; if not, draw clean engineering grid fallback
			t0 = 0
			if sdf_g ~= 0 then
				t0 = mem32[sdf_g + gsdf.SdfGrid.valid]
			end
			if t0 == 0 then
				a0 = fb
				a1 = vp
				movi @a2, GRID_BG_RGBA
				invoke clear_viewport
				t0 = mem32[vp + StudioVp.w]
				t1 = mem32[vp + StudioVp.h]
				if t0 >u 16 then
					if t1 >u 16 then
						// Draw 8x8 fallback grid
						i = 1
						while i <u 8 do
							a0 = mem32[vp + StudioVp.w]
							a0 *= i
							a0 >>= 3
							a1 = mem32[vp + StudioVp.x]
							a0 += a1
							movi @t1, 0xFFFFFFFF
							a0 &= t1
							a2 = mem32[vp + StudioVp.y]
							a3 = a2
							t0 = mem32[vp + StudioVp.h]
							a3 += t0
							a2 <<= 32
							a2 |= a0
							a3 <<= 32
							a3 |= a0
							a0 = fb
							a1 = vp
							movi @a4, GRID_LINE_RGBA
							invoke draw_line_viewport

							a0 = mem32[vp + StudioVp.h]
							a0 *= i
							a0 >>= 3
							a1 = mem32[vp + StudioVp.y]
							a0 += a1
							a0 <<= 32
							a2 = mem32[vp + StudioVp.x]
							a3 = a2
							t0 = mem32[vp + StudioVp.w]
							a3 += t0
							movi @t1, 0xFFFFFFFF
							a2 &= t1
							a3 &= t1
							a2 |= a0
							a3 |= a0
							a0 = fb
							a1 = vp
							movi @a4, GRID_LINE_RGBA
							invoke draw_line_viewport
							i += 1
						end
					end
				end
			else
				// Valid SDF: clip vp to fb and sample isoline heatmap
				t0 = mem32[fb + Framebuffer.width]
				mem64[stack + frame.fb_w] = t0
				a0 = mem32[vp + StudioVp.x]
				mem64[stack + frame.x0] = a0
				a1 = mem32[vp + StudioVp.w]
				a2 = a0
				a2 += a1
				if a2 >u t0 then
					a1 = t0
					a1 -= a0
				end
				mem64[stack + frame.w] = a1

				t0 = mem32[fb + Framebuffer.height]
				a0 = mem32[vp + StudioVp.y]
				mem64[stack + frame.y0] = a0
				a2 = mem32[vp + StudioVp.h]
				a3 = a0
				a3 += a2
				if a3 >u t0 then
					a2 = t0
					a2 -= a0
				end
				mem64[stack + frame.h] = a2

				if a1 >u 0 then
					if a2 >u 0 then
						// dx = 65536 / w, dy = 65536 / h
						movi @a0, 65536
						invoke mops.div_u64_checked
						mem64[stack + frame.dx] = r0
						movi @a0, 65536
						a1 = mem64[stack + frame.h]
						invoke mops.div_u64_checked
						mem64[stack + frame.dy] = r0

						rgba = mem64[fb + Framebuffer.rgba]
						t0 = 0
						mem64[stack + frame.py] = t0
						mem64[stack + frame.gy] = t0
						t1 = mem64[stack + frame.h]
						while t0 <u t1 do
							a0 = 0
							mem64[stack + frame.px] = a0
							mem64[stack + frame.gx] = a0
							a1 = mem64[stack + frame.w]
							while a0 <u a1 do
								a0 = sdf_g
								a1 = mem64[stack + frame.gx]
								a2 = mem64[stack + frame.gy]
								a3 = mem64[stack + frame.gz]
								invoke gsdf.sample
								// Map signed Q8.8 distance r0 -> RGBA8 heatmap
								t0 = r0
								if t0 <s 0 then
									t1 = t0
									t1 = -t1
								else
									t1 = t0
								end
								if t1 <u 96 then
									// Crisp white zero-contour band
									movi @a2, 0xFFFFFFFF
								elseif t0 <s 0 then
									// Interior: deep navy + bright cyan isolines every 512 Q8.8
									a0 = t1
									a0 &= 511
									if a0 <u 48 then
										movi @a2, 0xFFF0B860
									else
										a0 = t1
										a0 >>= 4
										if a0 >u 80 then
											a0 = 80
										end
										a0 += 56        // G
										a1 = t1
										a1 >>= 3
										if a1 >u 110 then
											a1 = 110
										end
										a1 += 130       // B
										a2 = 24         // R
										a0 <<= 8
										a2 |= a0
										a1 <<= 16
										a2 |= a1
										movi @t1, 0xFF000000
										a2 |= t1
									end
								else
									// Exterior: teal base + crisp amber isolines every 512 Q8.8
									a0 = t1
									a0 &= 511
									if a0 <u 48 then
										movi @a2, 0xFF40B8F0
									else
										a0 = t1
										a0 >>= 5
										if a0 >u 60 then
											a0 = 60
										end
										a1 = a0
										a0 += 28        // R
										a1 += 68        // G
										a2 = a0
										a1 <<= 8
										a2 |= a1
										movi @t1, 0xFF4E0000    // B=78, A=255
										a2 |= t1
									end
								end

								// Write pixel at (y0+py, x0+px)
								t0 = mem64[stack + frame.y0]
								t1 = mem64[stack + frame.py]
								t0 += t1
								t1 = mem64[stack + frame.fb_w]
								t0 *= t1
								t1 = mem64[stack + frame.x0]
								t0 += t1
								t1 = mem64[stack + frame.px]
								t0 += t1
								t0 <<= 2
								mem32[rgba + t0] = a2:32

								a0 = mem64[stack + frame.px]
								a0 += 1
								mem64[stack + frame.px] = a0
								t0 = mem64[stack + frame.gx]
								t1 = mem64[stack + frame.dx]
								t0 += t1
								mem64[stack + frame.gx] = t0
								a1 = mem64[stack + frame.w]
							end
							t0 = mem64[stack + frame.py]
							t0 += 1
							mem64[stack + frame.py] = t0
							a0 = mem64[stack + frame.gy]
							a1 = mem64[stack + frame.dy]
							a0 += a1
							mem64[stack + frame.gy] = a0
							t1 = mem64[stack + frame.h]
						end
					end
				end
			end
		end
		ret
	end

// studio_render_uv_atlas_vp(arg0=*StudioFb fb, arg1=**EditMesh arr, arg2=cnt, arg3=*StudioVp vp)
// Draws a [0,1]^2 UV tile background grid inside vp and plots all mesh triangle UVs (or normalized XY fallback).
align 4
render_uv_atlas_viewport:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ox: u64, oy: u64, side: u64, fside: u64, mi: u64, ti: u64, vi: u64, mp: u64, uv_u: u64, uv_v: u64, inv: u8[96], inv_dx: u64, inv_dy: u64, px0: i64, py0: i64, px1: i64, py1: i64, px2: i64, py2: i64, pcol: u64), align 16
			let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, vp @ abi.s3, i @ abi.s4
			fb = a0
			arr = a1
			cnt = a2
			vp = a3

			a0 = fb
			a1 = vp
			movi @a2, GRID_BG_RGBA
			invoke clear_viewport

			// Square UV tile centered in vp with 12px margin
			t0 = mem32[vp + StudioVp.w]
			t1 = mem32[vp + StudioVp.h]
			if t1 <u t0 then
				t0 = t1
			end
			if t0 >u 32 then
				t0 -= 24
				mem64[stack + frame.side] = t0
				a0 = t0
				r0 = i64_to_f64(a0)
				mem64[stack + frame.fside] = r0

				t0 = mem64[stack + frame.side]
				t1 = mem32[vp + StudioVp.w]
				t1 -= t0
				t1 >>= 1
				a0 = mem32[vp + StudioVp.x]
				t1 += a0
				mem64[stack + frame.ox] = t1

				t1 = mem32[vp + StudioVp.h]
				t1 -= t0
				t1 >>= 1
				a0 = mem32[vp + StudioVp.y]
				t1 += a0
				mem64[stack + frame.oy] = t1

				// Draw 8x8 UV tile grid
				i = 0
				while i <=u 8 do
					t0 = mem64[stack + frame.side]
					t0 *= i
					t0 >>= 3
					a0 = mem64[stack + frame.ox]
					a0 += t0
					movi @t1, 0xFFFFFFFF
					a0 &= t1
					a2 = mem64[stack + frame.oy]
					a3 = a2
					t1 = mem64[stack + frame.side]
					a3 += t1
					a2 <<= 32
					a2 |= a0
					a3 <<= 32
					a3 |= a0
					a0 = fb
					a1 = vp
					if i == 0 then
						movi @a4, DIV_RGBA
					elseif i == 8 then
						movi @a4, DIV_RGBA
					else
						movi @a4, GRID_LINE_RGBA
					end
					invoke draw_line_viewport

					t0 = mem64[stack + frame.side]
					t0 *= i
					t0 >>= 3
					a0 = mem64[stack + frame.oy]
					a0 += t0
					a0 <<= 32
					a2 = mem64[stack + frame.ox]
					a3 = a2
					t1 = mem64[stack + frame.side]
					a3 += t1
					movi @t1, 0xFFFFFFFF
					a2 &= t1
					a3 &= t1
					a2 |= a0
					a3 |= a0
					a0 = fb
					a1 = vp
					if i == 0 then
						movi @a4, DIV_RGBA
					elseif i == 8 then
						movi @a4, DIV_RGBA
					else
						movi @a4, GRID_LINE_RGBA
					end
					invoke draw_line_viewport
					i += 1
				end

				// Plot all mesh triangle UVs
				if arr ~= 0 then
					t0 = 0
					mem64[stack + frame.mi] = t0
					while t0 <u cnt do
						t1 = t0
						t1 <<= 3
						a0 = mem64[arr + t1]
						mem64[stack + frame.mp] = a0
						if a0 ~= 0 then
							// Color UVs with cyan (or mesh mat_rgba blended bright)
							movi @t1, WIRE_RGBA
							mem64[stack + frame.pcol] = t1

							t1 = 0
							mem64[stack + frame.uv_u] = t1
							mem64[stack + frame.uv_v] = t1
							t1 = mem32[a0 + abi0.EditMesh.flags]
							t1 &= abi0.MESH_FLAG_HAS_EXTRA
							if t1 ~= 0 then
								t1 = mem64[a0 + abi0.EditMesh.name_off]
								if t1 ~= 0 then
									a1 = mem64[t1 + abi0.MeshExtra.uv_u]
									mem64[stack + frame.uv_u] = a1
									a1 = mem64[t1 + abi0.MeshExtra.uv_v]
									mem64[stack + frame.uv_v] = a1
								end
							end

							// If no UV arrays, compute AABB for normalized XY fallback projection
							t1 = mem64[stack + frame.uv_u]
							if t1 == 0 then
								a0 = mem64[stack + frame.mp]
								addr_stack @a1, frame.inv
								invoke em.compute_aabb
								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
								a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
								r0 = f64_sub(a0, a1)
								a0 := r0
								movi @a1, 0x3F50624DD2F1A9FC
								r0 = f64_max(a0, a1)
								a1 = r0
								movi @a0, fm.F64_ONE
								r0 = f64_div(a0, a1)
								mem64[stack + frame.inv_dx] = r0

								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
								a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
								r0 = f64_sub(a0, a1)
								a0 := r0
								movi @a1, 0x3F50624DD2F1A9FC
								r0 = f64_max(a0, a1)
								a1 = r0
								movi @a0, fm.F64_ONE
								r0 = f64_div(a0, a1)
								mem64[stack + frame.inv_dy] = r0
							end

							// Iterate triangles (cap at 4096 for interactive speed)
							t0 = 0
							mem64[stack + frame.ti] = t0
							a0 = mem64[stack + frame.mp]
							t1 = mem32[a0 + abi0.EditMesh.tri_count]
							movi @a1, 4096
							if t1 >u a1 then
								t1 = a1
							end
							while t0 <u t1 do
								// Compute screen (px, py) for each of the 3 triangle vertices
								i = 0
								while i <u 3 do
									a0 = mem64[stack + frame.mp]
									t1 = mem64[stack + frame.ti]
									t1 <<= 2
									if i == 0 then
										a1 = mem64[a0 + abi0.EditMesh.tris_i0]
									elseif i == 1 then
										a1 = mem64[a0 + abi0.EditMesh.tris_i1]
									else
										a1 = mem64[a0 + abi0.EditMesh.tris_i2]
									end
									a2 = mem32[a1 + t1]                 // vertex index
									mem64[stack + frame.vi] = a2

									t1 = mem64[stack + frame.uv_u]
									if t1 ~= 0 then
										a3 = a2
										a3 <<= 2
										a0 = mem32[t1 + a3]
										r0 = f32_to_f64(a0)
										a0 := r0
										a1 = mem64[stack + frame.fside]
										r0 = f64_mul(a0, a1)
										a0 := r0
										r0 = f64_to_i64(a0)
										t0 = mem64[stack + frame.ox]
										r0 += t0
										if i == 0 then
											mem64[stack + frame.px0] = r0
										elseif i == 1 then
											mem64[stack + frame.px1] = r0
										else
											mem64[stack + frame.px2] = r0
										end

										t1 = mem64[stack + frame.uv_v]
										a3 = mem64[stack + frame.vi]
										a3 <<= 2
										a0 = mem32[t1 + a3]
										r0 = f32_to_f64(a0)
										a1 = r0
										movi @a0, fm.F64_ONE
										r0 = f64_sub(a0, a1)
										a0 := r0
										a1 = mem64[stack + frame.fside]
										r0 = f64_mul(a0, a1)
										a0 := r0
										r0 = f64_to_i64(a0)
										t0 = mem64[stack + frame.oy]
										r0 += t0
										if i == 0 then
											mem64[stack + frame.py0] = r0
										elseif i == 1 then
											mem64[stack + frame.py1] = r0
										else
											mem64[stack + frame.py2] = r0
										end
									else
										// Fallback: normalized XY projection into [0,1]^2
										a3 = a2
										a3 <<= 3
										a0 = mem64[stack + frame.mp]
										a1 = mem64[a0 + abi0.EditMesh.verts_x]
										a0 = mem64[a1 + a3]
										addr_stack @t1, frame.inv
										a1 = mem64[t1 + abi0.MeshInvariants.bbox_min_x]
										r0 = f64_sub(a0, a1)
										a0 := r0
										a1 = mem64[stack + frame.inv_dx]
										r0 = f64_mul(a0, a1)
										a0 := r0
										a1 = mem64[stack + frame.fside]
										r0 = f64_mul(a0, a1)
										a0 := r0
										r0 = f64_to_i64(a0)
										t0 = mem64[stack + frame.ox]
										r0 += t0
										if i == 0 then
											mem64[stack + frame.px0] = r0
										elseif i == 1 then
											mem64[stack + frame.px1] = r0
										else
											mem64[stack + frame.px2] = r0
										end

										a3 = mem64[stack + frame.vi]
										a3 <<= 3
										a0 = mem64[stack + frame.mp]
										a1 = mem64[a0 + abi0.EditMesh.verts_y]
										a0 = mem64[a1 + a3]
										addr_stack @t1, frame.inv
										a1 = mem64[t1 + abi0.MeshInvariants.bbox_min_y]
										r0 = f64_sub(a0, a1)
										a0 := r0
										a1 = mem64[stack + frame.inv_dy]
										r0 = f64_mul(a0, a1)
										a1 = r0
										movi @a0, fm.F64_ONE
										r0 = f64_sub(a0, a1)
										a0 := r0
										a1 = mem64[stack + frame.fside]
										r0 = f64_mul(a0, a1)
										a0 := r0
										r0 = f64_to_i64(a0)
										t0 = mem64[stack + frame.oy]
										r0 += t0
										if i == 0 then
											mem64[stack + frame.py0] = r0
										elseif i == 1 then
											mem64[stack + frame.py1] = r0
										else
											mem64[stack + frame.py2] = r0
										end
									end
									i += 1
								end

								// Draw 3 UV edges
								movi @t1, 0xFFFFFFFF
								a0 = fb
								a1 = vp
								a2 = mem64[stack + frame.px0]
								a2 &= t1
								t0 = mem64[stack + frame.py0]
								t0 <<= 32
								a2 |= t0
								a3 = mem64[stack + frame.px1]
								a3 &= t1
								t0 = mem64[stack + frame.py1]
								t0 <<= 32
								a3 |= t0
								a4 = mem64[stack + frame.pcol]
								invoke draw_line_viewport

								movi @t1, 0xFFFFFFFF
								a0 = fb
								a1 = vp
								a2 = mem64[stack + frame.px1]
								a2 &= t1
								t0 = mem64[stack + frame.py1]
								t0 <<= 32
								a2 |= t0
								a3 = mem64[stack + frame.px2]
								a3 &= t1
								t0 = mem64[stack + frame.py2]
								t0 <<= 32
								a3 |= t0
								a4 = mem64[stack + frame.pcol]
								invoke draw_line_viewport

								movi @t1, 0xFFFFFFFF
								a0 = fb
								a1 = vp
								a2 = mem64[stack + frame.px2]
								a2 &= t1
								t0 = mem64[stack + frame.py2]
								t0 <<= 32
								a2 |= t0
								a3 = mem64[stack + frame.px0]
								a3 &= t1
								t0 = mem64[stack + frame.py0]
								t0 <<= 32
								a3 |= t0
								a4 = mem64[stack + frame.pcol]
								invoke draw_line_viewport

								t0 = mem64[stack + frame.ti]
								t0 += 1
								mem64[stack + frame.ti] = t0
								a0 = mem64[stack + frame.mp]
								t1 = mem32[a0 + abi0.EditMesh.tri_count]
								movi @a1, 4096
								if t1 >u a1 then
									t1 = a1
								end
							end
						end
						t0 = mem64[stack + frame.mi]
						t0 += 1
						mem64[stack + frame.mi] = t0
					end
				end
			end
		end
		ret
	end

// studio_render_diag_vp(arg0=*StudioFb fb, arg1=*StudioVp vp, arg2=rev_id, arg3=part_cnt, arg4=tri_cnt, arg5=flags_packed)
// Draws a crisp 2D diagnostics card (header + status pill + 4 color-coded metric bars) clipped to vp.
align 4
render_diag_viewport:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rev: u64, parts: u64, tris: u64, flg: u64, bx: u64, bw: u64, row_y: u64), align 16
			let fb @ abi.s0, vp @ abi.s1, vpx @ abi.s2, vpy @ abi.s3, vpw @ abi.s4
			fb = a0
			vp = a1
			mem64[stack + frame.rev] = a2
			mem64[stack + frame.parts] = a3
			mem64[stack + frame.tris] = a4
			mem64[stack + frame.flg] = a5

			// Panel background
			a0 = fb
			a1 = vp
			movi @a2, PANEL_BG_RGBA
			invoke clear_viewport

			vpx = mem32[vp + StudioVp.x]
			vpy = mem32[vp + StudioVp.y]
			vpw = mem32[vp + StudioVp.w]
			t0 = mem32[vp + StudioVp.h]
			if vpw >u 32 then
				if t0 >u 48 then
					// Header bar (height 22px)
					a0 = fb
					a1 = vp
					a2 = vpy
					a2 <<= 32
					a2 |= vpx
					a3 = 22
					a3 <<= 32
					a3 |= vpw
					movi @a4, HDR_BG_RGBA
					invoke fill_rect_viewport

					// Status indicator pill in top-right of header (14x10)
					a0 = fb
					a1 = vp
					t0 = vpx
					t0 += vpw
					t0 -= 22
					t1 = vpy
					t1 += 6
					a2 = t1
					a2 <<= 32
					a2 |= t0
					a3 = 10
					a3 <<= 32
					a3 |= 14
					t0 = mem64[stack + frame.flg]
					t1 = t0
					t1 &= 2
					if t1 ~= 0 then
						movi @a4, ACCENT_RED
					else
						t1 = t0
						t1 &= 1
						if t1 ~= 0 then
							movi @a4, ACCENT_AMBER
						else
							movi @a4, ACCENT_GREEN
						end
					end
					invoke fill_rect_viewport

					// Metric bar track geometry: bx = vpx + 14, bw = vpw - 28
					t0 = vpx
					t0 += 14
					mem64[stack + frame.bx] = t0
					t0 = vpw
					t0 -= 28
					mem64[stack + frame.bw] = t0

					// Row 0: Revision metric bar (cyan)
					t0 = vpy
					t0 += 36
					mem64[stack + frame.row_y] = t0
					// Track bg
					a0 = fb
					a1 = vp
					a2 = t0
					a2 <<= 32
					t1 = mem64[stack + frame.bx]
					a2 |= t1
					a3 = 14
					a3 <<= 32
					t1 = mem64[stack + frame.bw]
					a3 |= t1
					movi @a4, GRID_LINE_RGBA
					invoke fill_rect_viewport
					// Fill bar: min(rev, 64) * bw / 64 (min 8px if rev > 0)
					t0 = mem64[stack + frame.rev]
					if t0 >u 64 then
						t0 = 64
					end
					t1 = mem64[stack + frame.bw]
					t0 *= t1
					t0 >>= 6
					if t0 <u 8 then
						t0 = 8
					end
					a0 = fb
					a1 = vp
					a2 = mem64[stack + frame.row_y]
					a2 <<= 32
					t1 = mem64[stack + frame.bx]
					a2 |= t1
					a3 = 14
					a3 <<= 32
					a3 |= t0
					movi @a4, ACCENT_CYAN
					invoke fill_rect_viewport

					// Row 1: Part count metric bar (green)
					t0 = mem64[stack + frame.row_y]
					t0 += 26
					mem64[stack + frame.row_y] = t0
					a0 = fb
					a1 = vp
					a2 = t0
					a2 <<= 32
					t1 = mem64[stack + frame.bx]
					a2 |= t1
					a3 = 14
					a3 <<= 32
					t1 = mem64[stack + frame.bw]
					a3 |= t1
					movi @a4, GRID_LINE_RGBA
					invoke fill_rect_viewport
					t0 = mem64[stack + frame.parts]
					if t0 >u 16 then
						t0 = 16
					end
					t1 = mem64[stack + frame.bw]
					t0 *= t1
					t0 >>= 4
					if t0 <u 6 then
						t0 = 6
					end
					a0 = fb
					a1 = vp
					a2 = mem64[stack + frame.row_y]
					a2 <<= 32
					t1 = mem64[stack + frame.bx]
					a2 |= t1
					a3 = 14
					a3 <<= 32
					a3 |= t0
					movi @a4, ACCENT_GREEN
					invoke fill_rect_viewport

					// Row 2: Triangle count metric bar (amber)
					t0 = mem64[stack + frame.row_y]
					t0 += 26
					mem64[stack + frame.row_y] = t0
					a0 = fb
					a1 = vp
					a2 = t0
					a2 <<= 32
					t1 = mem64[stack + frame.bx]
					a2 |= t1
					a3 = 14
					a3 <<= 32
					t1 = mem64[stack + frame.bw]
					a3 |= t1
					movi @a4, GRID_LINE_RGBA
					invoke fill_rect_viewport
					t0 = mem64[stack + frame.tris]
					t0 >>= 4
					if t0 >u 64 then
						t0 = 64
					end
					t1 = mem64[stack + frame.bw]
					t0 *= t1
					t0 >>= 6
					if t0 <u 6 then
						t0 = 6
					end
					a0 = fb
					a1 = vp
					a2 = mem64[stack + frame.row_y]
					a2 <<= 32
					t1 = mem64[stack + frame.bx]
					a2 |= t1
					a3 = 14
					a3 <<= 32
					a3 |= t0
					movi @a4, ACCENT_AMBER
					invoke fill_rect_viewport

					// Row 3: Lint / Op-In-Flight status bar
					t0 = mem64[stack + frame.row_y]
					t0 += 26
					mem64[stack + frame.row_y] = t0
					a0 = fb
					a1 = vp
					a2 = t0
					a2 <<= 32
					t1 = mem64[stack + frame.bx]
					a2 |= t1
					a3 = 14
					a3 <<= 32
					t1 = mem64[stack + frame.bw]
					a3 |= t1
					t0 = mem64[stack + frame.flg]
					if t0 == 0 then
						movi @a4, ACCENT_GREEN
					else
						t1 = t0
						t1 &= 2
						if t1 ~= 0 then
							movi @a4, ACCENT_RED
						else
							movi @a4, ACCENT_AMBER
						end
					end
					invoke fill_rect_viewport
				end
			end
		end
		ret
	end

// studio_render_graph_vp(arg0=*StudioFb fb, arg1=**EditMesh arr, arg2=cnt, arg3=*StudioVp vp)
// Draws a clean 2D procedural/scene DAG diagram (part nodes -> root Scene node) clipped to vp.
align 4
render_graph_viewport:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vpx: u64, vpy: u64, vpw: u64, vph: u64, rx: u64, ry: u64, nshow: u64, step: u64, nx: u64, ny: u64), align 16
			let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, vp @ abi.s3, i @ abi.s4
			fb = a0
			arr = a1
			cnt = a2
			vp = a3

			a0 = fb
			a1 = vp
			movi @a2, GRID_BG_RGBA
			invoke clear_viewport

			t0 = mem32[vp + StudioVp.x]
			mem64[stack + frame.vpx] = t0
			t0 = mem32[vp + StudioVp.y]
			mem64[stack + frame.vpy] = t0
			t0 = mem32[vp + StudioVp.w]
			mem64[stack + frame.vpw] = t0
			t1 = mem32[vp + StudioVp.h]
			mem64[stack + frame.vph] = t1

			if t0 >u 48 then
				if t1 >u 48 then
					// Root "Scene" node centered near bottom (rx = vpx + vpw/2, ry = vpy + vph*3/4)
					t0 = mem64[stack + frame.vpw]
					t0 >>= 1
					t1 = mem64[stack + frame.vpx]
					t0 += t1
					mem64[stack + frame.rx] = t0

					t0 = mem64[stack + frame.vph]
					t1 = t0
					t1 >>= 2
					t0 -= t1
					t1 = mem64[stack + frame.vpy]
					t0 += t1
					mem64[stack + frame.ry] = t0

					// Draw up to 8 part nodes across top tier and connect edges to root
					t0 = cnt
					if t0 >u 8 then
						t0 = 8
					end
					mem64[stack + frame.nshow] = t0

					if t0 >u 0 then
						a0 = mem64[stack + frame.vpw]
						a1 = t0
						a1 += 1
						invoke mops.div_u64_checked
						mem64[stack + frame.step] = r0

						t0 = mem64[stack + frame.vph]
						t0 >>= 2
						t1 = mem64[stack + frame.vpy]
						t0 += t1
						mem64[stack + frame.ny] = t0

						i = 0
						t1 = mem64[stack + frame.nshow]
						while i <u t1 do
							t0 = i
							t0 += 1
							a0 = mem64[stack + frame.step]
							t0 *= a0
							a1 = mem64[stack + frame.vpx]
							t0 += a1
							mem64[stack + frame.nx] = t0

							// Connecting DAG edge from part node (nx, ny+10) -> root (rx, ry-12)
							movi @t1, 0xFFFFFFFF
							a0 = fb
							a1 = vp
							a2 = mem64[stack + frame.nx]
							a2 &= t1
							t0 = mem64[stack + frame.ny]
							t0 += 10
							t0 <<= 32
							a2 |= t0
							a3 = mem64[stack + frame.rx]
							a3 &= t1
							t0 = mem64[stack + frame.ry]
							t0 -= 12
							t0 <<= 32
							a3 |= t0
							movi @a4, ACCENT_CYAN
							invoke draw_line_viewport

							// Part node card (28x20)
							a0 = fb
							a1 = vp
							t0 = mem64[stack + frame.nx]
							t0 -= 14
							movi @t1, 0xFFFFFFFF
							t0 &= t1
							a2 = mem64[stack + frame.ny]
							a2 -= 10
							a2 <<= 32
							a2 |= t0
							a3 = 20
							a3 <<= 32
							a3 |= 28
							movi @a4, HDR_BG_RGBA
							invoke fill_rect_viewport

							// Top accent strip using mesh.mat_rgba (if available)
							movi @a4, ACCENT_GREEN
							if arr ~= 0 then
								t0 = i
								t0 <<= 3
								t1 = mem64[arr + t0]
								if t1 ~= 0 then
									a4 = mem32[t1 + abi0.EditMesh.mat_rgba]
								end
							end
							a0 = fb
							a1 = vp
							t0 = mem64[stack + frame.nx]
							t0 -= 14
							movi @t1, 0xFFFFFFFF
							t0 &= t1
							a2 = mem64[stack + frame.ny]
							a2 -= 10
							a2 <<= 32
							a2 |= t0
							a3 = 5
							a3 <<= 32
							a3 |= 28
							invoke fill_rect_viewport

							i += 1
							t1 = mem64[stack + frame.nshow]
						end
					end

					// Root Scene node box (56x24) + cyan top accent
					a0 = fb
					a1 = vp
					t0 = mem64[stack + frame.rx]
					t0 -= 28
					movi @t1, 0xFFFFFFFF
					t0 &= t1
					a2 = mem64[stack + frame.ry]
					a2 -= 12
					a2 <<= 32
					a2 |= t0
					a3 = 24
					a3 <<= 32
					a3 |= 56
					movi @a4, HDR_BG_RGBA
					invoke fill_rect_viewport

					a0 = fb
					a1 = vp
					t0 = mem64[stack + frame.rx]
					t0 -= 28
					movi @t1, 0xFFFFFFFF
					t0 &= t1
					a2 = mem64[stack + frame.ry]
					a2 -= 12
					a2 <<= 32
					a2 |= t0
					a3 = 4
					a3 <<= 32
					a3 |= 56
					movi @a4, ACCENT_CYAN
					invoke fill_rect_viewport
				end
			end
		end
		ret
	end

// studio_render_timeline_vp(arg0=*StudioFb fb, arg1=*StudioVp vp, arg2=anim_t_ms, arg3=duration_ms, arg4=has_anim, arg5=paused)
// Draws a 2D track/playhead timeline bar with keyframe ticks and live red playhead scrub bar.
align 4
render_timeline_viewport:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(t_ms: u64, dur: u64, has_a: u64, paused: u64, tx: u64, ty: u64, tw: u64, px: u64), align 16
			let fb @ abi.s0, vp @ abi.s1, vpx @ abi.s2, vpy @ abi.s3, i @ abi.s4
			fb = a0
			vp = a1
			mem64[stack + frame.t_ms] = a2
			mem64[stack + frame.dur] = a3
			mem64[stack + frame.has_a] = a4
			mem64[stack + frame.paused] = a5

			a0 = fb
			a1 = vp
			movi @a2, PANEL_BG_RGBA
			invoke clear_viewport

			vpx = mem32[vp + StudioVp.x]
			vpy = mem32[vp + StudioVp.y]
			t0 = mem32[vp + StudioVp.w]
			t1 = mem32[vp + StudioVp.h]
			if t0 >u 40 then
				if t1 >u 48 then
					// Transport header bar
					a0 = fb
					a1 = vp
					a2 = vpy
					a2 <<= 32
					a2 |= vpx
					a3 = 20
					a3 <<= 32
					a3 |= t0
					movi @a4, HDR_BG_RGBA
					invoke fill_rect_viewport

					// Play/Pause/Idle status indicator box
					a0 = fb
					a1 = vp
					t0 = vpx
					t0 += 8
					t1 = vpy
					t1 += 5
					a2 = t1
					a2 <<= 32
					a2 |= t0
					a3 = 10
					a3 <<= 32
					a3 += 10
					t0 = mem64[stack + frame.has_a]
					if t0 == 0 then
						movi @a4, DIV_RGBA
					else
						t1 = mem64[stack + frame.paused]
						if t1 ~= 0 then
							movi @a4, ACCENT_AMBER
						else
							movi @a4, ACCENT_GREEN
						end
					end
					invoke fill_rect_viewport

					// Track lane centered vertically
					t0 = vpx
					t0 += 14
					mem64[stack + frame.tx] = t0
					t0 = mem32[vp + StudioVp.w]
					t0 -= 28
					mem64[stack + frame.tw] = t0
					t0 = mem32[vp + StudioVp.h]
					t0 >>= 1
					t0 += vpy
					mem64[stack + frame.ty] = t0

					// Track background rect (height 18px)
					a0 = fb
					a1 = vp
					a2 = t0
					a2 <<= 32
					t1 = mem64[stack + frame.tx]
					a2 |= t1
					a3 = 18
					a3 <<= 32
					t1 = mem64[stack + frame.tw]
					a3 |= t1
					movi @a4, GRID_LINE_RGBA
					invoke fill_rect_viewport

					// Compute playhead X: tx + ((t_ms % dur) * tw) / dur
					t0 = mem64[stack + frame.tx]
					mem64[stack + frame.px] = t0
					a1 = mem64[stack + frame.dur]
					if a1 >u 0 then
						a0 = mem64[stack + frame.t_ms]
						invoke mops.mod_u64_checked
						a0 := r0
						t0 = mem64[stack + frame.tw]
						a0 *= t0
						a1 = mem64[stack + frame.dur]
						invoke mops.div_u64_checked
						t0 = mem64[stack + frame.tx]
						r0 += t0
						mem64[stack + frame.px] = r0
					end

					// Progress fill up to playhead
					t0 = mem64[stack + frame.px]
					t1 = mem64[stack + frame.tx]
					if t0 >u t1 then
						t0 -= t1
						a0 = fb
						a1 = vp
						a2 = mem64[stack + frame.ty]
						a2 <<= 32
						a2 |= t1
						a3 = 18
						a3 <<= 32
						a3 |= t0
						movi @a4, ACCENT_CYAN
						invoke fill_rect_viewport
					end

					// 10 evenly spaced keyframe ticks along the track
					i = 0
					while i <=u 10 do
						a0 = mem64[stack + frame.tw]
						a0 *= i
						a1 = 10
						invoke mops.div_u64_checked
						t0 = mem64[stack + frame.tx]
						t0 += r0
						movi @t1, 0xFFFFFFFF
						t0 &= t1
						a2 = mem64[stack + frame.ty]
						a2 -= 6
						a3 = mem64[stack + frame.ty]
						a3 += 24
						a2 <<= 32
						a2 |= t0
						a3 <<= 32
						a3 |= t0
						a0 = fb
						a1 = vp
						movi @a4, DIV_RGBA
						invoke draw_line_viewport
						i += 1
					end

					// Crisp 2px bright red playhead scrub bar
					a0 = fb
					a1 = vp
					t0 = mem64[stack + frame.px]
					t1 = mem64[stack + frame.ty]
					t1 -= 10
					a2 = t1
					a2 <<= 32
					a2 |= t0
					a3 = 38
					a3 <<= 32
					a3 |= 2
					movi @a4, ACCENT_RED
					invoke fill_rect_viewport
				end
			end
		end
		ret
	end

// studio_render_pane_ws(arg0=*StudioPaneDesc desc)
// Unified clean dispatcher for rendering any single quadrant workspace mode (0..10).
align 4
render_pane_workspace:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rt: u8[64], tri_tot: u64, x0: u64, y0: u64, x1: u64, y1: u64, fb_w: u64, py: u64, px: u64), align 16
			let desc @ abi.s0, fb @ abi.s1, vp @ abi.s2, ws @ abi.s3, i @ abi.s4
			desc = a0
			fb = mem64[desc + StudioPaneDesc.fb]
			vp = mem64[desc + StudioPaneDesc.vp]
			ws = mem32[desc + StudioPaneDesc.ws_kind]

			if ws == Workspace.SDF_VOLUME then
				a0 = mem64[desc + StudioPaneDesc.sdf_g]
				t0 = mem64[desc + StudioPaneDesc.cnt]
				if a0 ~= 0 then
					if t0 >u 0 then
						addr_stack @a1, frame.rt
						t1 = mem64[fb + Framebuffer.rgba]
						mem64[a1 + gsdf.SdfRenderTarget.rgba] = t1
						t1 = mem64[fb + Framebuffer.zbuf]
						mem64[a1 + gsdf.SdfRenderTarget.zbuf] = t1
						t1 = mem32[fb + Framebuffer.width]
						mem32[a1 + gsdf.SdfRenderTarget.fb_w] = t1:32
						t1 = mem32[fb + Framebuffer.height]
						mem32[a1 + gsdf.SdfRenderTarget.fb_h] = t1:32
						t1 = mem32[vp + StudioVp.x]
						mem32[a1 + gsdf.SdfRenderTarget.vp_x] = t1:32
						t1 = mem32[vp + StudioVp.y]
						mem32[a1 + gsdf.SdfRenderTarget.vp_y] = t1:32
						t1 = mem32[vp + StudioVp.w]
						mem32[a1 + gsdf.SdfRenderTarget.vp_w] = t1:32
						t1 = mem32[vp + StudioVp.h]
						mem32[a1 + gsdf.SdfRenderTarget.vp_h] = t1:32
						t1 = 1
						mem32[a1 + gsdf.SdfRenderTarget.step] = t1:32
						t1 = 0
						mem32[a1 + gsdf.SdfRenderTarget.y_start] = t1:32
						mem32[a1 + gsdf.SdfRenderTarget.y_end] = t1:32
						t1 = mem64[desc + StudioPaneDesc.cam]
						mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t1
						invoke gsdf.render_viewport
					end
				else
					// Fallback to studio clay when no SDF volume attached
					ws = Workspace.STUDIO_CLAY
				end
			end

			match ws
				when Workspace.SDF_SLICE then
					a0 = fb
					a1 = mem64[desc + StudioPaneDesc.sdf_g]
					a2 = mem64[desc + StudioPaneDesc.param0]
					a3 = vp
					invoke render_sdf_slice_viewport
				when Workspace.UV_ATLAS then
					a0 = fb
					a1 = mem64[desc + StudioPaneDesc.arr]
					a2 = mem64[desc + StudioPaneDesc.cnt]
					a3 = vp
					invoke render_uv_atlas_viewport
				when Workspace.NODE_GRAPH then
					a0 = fb
					a1 = mem64[desc + StudioPaneDesc.arr]
					a2 = mem64[desc + StudioPaneDesc.cnt]
					a3 = vp
					invoke render_graph_viewport
				when Workspace.TIMELINE then
					a0 = fb
					a1 = vp
					a2 = mem64[desc + StudioPaneDesc.param0]
					a3 = mem64[desc + StudioPaneDesc.param1]
					a4 = 0
					if a3 >u 0 then
						a4 = 1
					end
					a5 = mem32[desc + StudioPaneDesc.diff_mask]
					a5 &= 1
					invoke render_timeline_viewport
				when Workspace.DIAGNOSTICS then
					// Sum total triangles across all meshes
					t0 = 0
					mem64[stack + frame.tri_tot] = t0
					a0 = mem64[desc + StudioPaneDesc.arr]
					t1 = mem64[desc + StudioPaneDesc.cnt]
					if a0 ~= 0 then
						i = 0
						while i <u t1 do
							a1 = i
							a1 <<= 3
							a2 = mem64[a0 + a1]
							if a2 ~= 0 then
								a3 = mem32[a2 + abi0.EditMesh.tri_count]
								t0 = mem64[stack + frame.tri_tot]
								t0 += a3
								mem64[stack + frame.tri_tot] = t0
							end
							i += 1
						end
					end
					a0 = fb
					a1 = vp
					a2 = mem64[desc + StudioPaneDesc.param0]
					a3 = mem64[desc + StudioPaneDesc.cnt]
					a4 = mem64[stack + frame.tri_tot]
					a5 = mem64[desc + StudioPaneDesc.param1]
					invoke render_diag_viewport
				when Workspace.SDF_VOLUME then
					// Handled by sparse SDF volume raymarcher
				else
					// Mesh-based 3D workspaces: CLAY (0), WIREFRAME (1), NORMALS_AOV (2), PATHTRACE (5), COMPOSITOR (9)
					if ws == Workspace.WIREFRAME then
						a0 = fb
						a1 = vp
						movi @a2, GRID_BG_RGBA
						invoke clear_viewport
						// Subtle engineering grid behind wireframe
						i = 1
						while i <u 8 do
							a0 = mem32[vp + StudioVp.w]
							a0 *= i
							a0 >>= 3
							a1 = mem32[vp + StudioVp.x]
							a0 += a1
							movi @t1, 0xFFFFFFFF
							a0 &= t1
							a2 = mem32[vp + StudioVp.y]
							a3 = a2
							t0 = mem32[vp + StudioVp.h]
							a3 += t0
							a2 <<= 32
							a2 |= a0
							a3 <<= 32
							a3 |= a0
							a0 = fb
							a1 = vp
							movi @a4, GRID_LINE_RGBA
							invoke draw_line_viewport

							a0 = mem32[vp + StudioVp.h]
							a0 *= i
							a0 >>= 3
							a1 = mem32[vp + StudioVp.y]
							a0 += a1
							a0 <<= 32
							a2 = mem32[vp + StudioVp.x]
							a3 = a2
							t0 = mem32[vp + StudioVp.w]
							a3 += t0
							movi @t1, 0xFFFFFFFF
							a2 &= t1
							a3 &= t1
							a2 |= a0
							a3 |= a0
							a0 = fb
							a1 = vp
							movi @a4, GRID_LINE_RGBA
							invoke draw_line_viewport
							i += 1
						end
					end

					// Rasterize all meshes in arr[0..cnt-1]: Pass 0 = opaque (alpha==255), Pass 1 = translucent (alpha<255)
					t0 = mem64[desc + StudioPaneDesc.arr]
					if t0 ~= 0 then
						t0 = 0
						mem64[stack + frame.py] = t0
						while t0 <u 2 do
							i = 0
							t0 = mem64[desc + StudioPaneDesc.arr]
							t1 = mem64[desc + StudioPaneDesc.cnt]
							while i <u t1 do
								a1 = i
								a1 <<= 3
								a1 = mem64[t0 + a1]
								if a1 ~= 0 then
									a2 = mem32[a1 + abi0.EditMesh.mat_rgba]
									a2 >>= 24
									a2 &= 0xFF
									a3 = mem64[stack + frame.py]
									a4 = 0
									if a3 == 0 then
										if a2 == 255 then
											a4 = 1
										end
									else
										if a2 <u 255 then
											a4 = 1
										end
									end
									if a4 ~= 0 then
										a0 = fb
										a2 = mem64[desc + StudioPaneDesc.cam]
										a3 = vp
										a4 = ws
										if a4 == Workspace.COMPOSITOR then
											a4 = Workspace.STUDIO_CLAY
										end
										// Per-object diff/selection tint via diff_mask bit i
										a5 = 0
										if i <u 32 then
											t0 = mem32[desc + StudioPaneDesc.diff_mask]
											a5 = 1
											// Shift check via bit mask: test bit i
											t1 = i
											while t1 >u 0 do
												a5 <<= 1
												t1 -= 1
											end
											t0 &= a5
											if t0 ~= 0 then
												a5 = mem32[desc + StudioPaneDesc.tint_rgba]
												if a5 == 0 then
													movi @a5, ACCENT_AMBER
												end
											else
												a5 = 0
											end
										end
										invoke draw_mesh_viewport_mode
									end
								end
								i += 1
								t0 = mem64[desc + StudioPaneDesc.arr]
								t1 = mem64[desc + StudioPaneDesc.cnt]
							end
							t0 = mem64[stack + frame.py]
							t0 += 1
							mem64[stack + frame.py] = t0
						end
					end

					// Compositor post-pass: warm grade + subtle edge vignette strictly inside vp!
					if ws == Workspace.COMPOSITOR then
						t0 = mem32[fb + Framebuffer.width]
						mem64[stack + frame.fb_w] = t0
						a0 = mem32[vp + StudioVp.x]
						mem64[stack + frame.x0] = a0
						a1 = mem32[vp + StudioVp.w]
						a0 += a1
						if a0 >u t0 then
							a0 = t0
						end
						mem64[stack + frame.x1] = a0

						t0 = mem32[fb + Framebuffer.height]
						a0 = mem32[vp + StudioVp.y]
						mem64[stack + frame.y0] = a0
						a1 = mem32[vp + StudioVp.h]
						a0 += a1
						if a0 >u t0 then
							a0 = t0
						end
						mem64[stack + frame.y1] = a0

						t0 = mem64[stack + frame.y0]
						mem64[stack + frame.py] = t0
						t1 = mem64[stack + frame.y1]
						while t0 <u t1 do
							a0 = mem64[stack + frame.x0]
							mem64[stack + frame.px] = a0
							a1 = mem64[stack + frame.x1]
							while a0 <u a1 do
								t0 = mem64[stack + frame.py]
								t1 = mem64[stack + frame.fb_w]
								t0 *= t1
								t0 += a0
								t0 <<= 2
								a2 = mem64[fb + Framebuffer.rgba]
								a3 = mem32[a2 + t0]
								// Subtle warm filmic lift: R + 12 (clamped 255), G + 4, B - 6 (clamped 0)
								a4 = a3
								a4 &= 0xFF
								a4 += 12
								if a4 >u 255 then
									a4 = 255
								end
								a5 = a3
								a5 >>= 8
								a5 &= 0xFF
								a5 += 4
								if a5 >u 255 then
									a5 = 255
								end
								a5 <<= 8
								a4 |= a5
								a5 = a3
								a5 >>= 16
								a5 &= 0xFF
								if a5 >u 6 then
									a5 -= 6
								else
									a5 = 0
								end
								a5 <<= 16
								a4 |= a5
								movi @t1, 0xFF000000
								a4 |= t1
								mem32[a2 + t0] = a4:32

								a0 = mem64[stack + frame.px]
								a0 += 1
								mem64[stack + frame.px] = a0
								a1 = mem64[stack + frame.x1]
							end
							t0 = mem64[stack + frame.py]
							t0 += 1
							mem64[stack + frame.py] = t0
							t1 = mem64[stack + frame.y1]
						end
					end
			end
		end
		ret
	end

// ---- Parallel 8-Worker 4-Quadrant + 256^3 Sparse SDF Render Pipeline ----

// studio_quad_set_workspaces(arg0=*QuadJob qjob, arg1=*QuadWsConfig cfg)
// Configures per-quadrant workspace modes, dirty mask, focus/solo pane, split ratios, and per-quad mesh overrides.
align 4
quad_set_workspaces:
	do
		let job @ abi.arg0, cfg @ abi.arg1
		let t0 @ abi.t0, t1 @ abi.t1

		t0 = mem32[cfg + QuadWsConfig.ws_modes]
		mem32[job + QuadJob.ws_modes] = t0:32
		t0 = mem32[cfg + QuadWsConfig.dirty_mask]
		mem32[job + QuadJob.dirty_mask] = t0:32
		t0 = mem32[cfg + QuadWsConfig.split_x_q16]
		mem32[job + QuadJob.split_x_q16] = t0:32
		t0 = mem32[cfg + QuadWsConfig.split_y_q16]
		mem32[job + QuadJob.split_y_q16] = t0:32
		t0 = mem64[cfg + QuadWsConfig.rev_arr4]
		mem64[job + QuadJob.rev_arr4] = t0
		t0 = mem64[cfg + QuadWsConfig.rev_cnt4]
		mem64[job + QuadJob.rev_cnt4] = t0
		t0 = mem64[cfg + QuadWsConfig.param0]
		if t0 == 0 then
			t0 = 1
		elseif t0 >u 4 then
			t0 = 4
		end
		mem8[job + QuadJob.sdf_step] = t0
		t0 = 1
		mem32[job + QuadJob.ws_flags] = t0:32
		ret
	end

// _studio_quad_vp(arg0=*QuadJob job, arg1=q_0_to_3, arg2=*StudioVp out_vp)
align 4
_studio_quad_vp:
	do
		let job @ abi.arg0, q @ abi.arg1, vp @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1

		// X & W
		t0 = q
		t0 &= 1
		if t0 == 0 then
			t0 = 0
			mem32[vp + StudioVp.x] = t0:32
			t0 = mem64[job + QuadJob.hw]
			mem32[vp + StudioVp.w] = t0:32
		else
			t0 = mem64[job + QuadJob.hw]
			mem32[vp + StudioVp.x] = t0:32
			t1 = mem64[job + QuadJob.fb]
			t1 = mem32[t1 + Framebuffer.width]
			t1 -= t0
			mem32[vp + StudioVp.w] = t1:32
		end

		// Y & H
		t0 = q
		t0 &= 2
		if t0 == 0 then
			t0 = 0
			mem32[vp + StudioVp.y] = t0:32
			t0 = mem64[job + QuadJob.hh]
			mem32[vp + StudioVp.h] = t0:32
		else
			t0 = mem64[job + QuadJob.hh]
			mem32[vp + StudioVp.y] = t0:32
			t1 = mem64[job + QuadJob.fb]
			t1 = mem32[t1 + Framebuffer.height]
			t1 -= t0
			mem32[vp + StudioVp.h] = t1:32
		end
		ret
	end

// studio_quad_prepare(arg0=*QuadJob)
align 4
quad_prepare:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vp: u8[16], q_inv: u8[104], vpd: u64), align 16
			let job @ abi.s0, fb @ abi.s1, i @ abi.s2, cnt @ abi.s3
			job = a0
			fb = mem64[job + QuadJob.fb]
			cnt = mem64[job + QuadJob.mcnt]

			// Compute split X/Y (respecting split_x_q16/split_y_q16 when ws_flags != 0)
			t0 = mem32[fb + Framebuffer.width]
			t1 = mem32[job + QuadJob.ws_flags]
			if t1 ~= 0 then
				a0 = mem32[job + QuadJob.split_x_q16]
				if a0 ~= 0 then
					a0 *= t0
					a0 >>= 16
					if a0 <u 16 then
						a0 = 16
					end
					t1 = t0
					t1 -= 16
					if a0 >u t1 then
						a0 = t1
					end
					mem64[job + QuadJob.hw] = a0
				else
					t0 >>= 1
					mem64[job + QuadJob.hw] = t0
				end
			else
				t0 >>= 1
				mem64[job + QuadJob.hw] = t0
			end

			t0 = mem32[fb + Framebuffer.height]
			t1 = mem32[job + QuadJob.ws_flags]
			if t1 ~= 0 then
				a0 = mem32[job + QuadJob.split_y_q16]
				if a0 ~= 0 then
					a0 *= t0
					a0 >>= 16
					if a0 <u 16 then
						a0 = 16
					end
					t1 = t0
					t1 -= 16
					if a0 >u t1 then
						a0 = t1
					end
					mem64[job + QuadJob.hh] = a0
				else
					t0 >>= 1
					mem64[job + QuadJob.hh] = t0
				end
			else
				t0 >>= 1
				mem64[job + QuadJob.hh] = t0
			end

			// Viewport-scoped clear: only clear dirty quadrants when ws_flags != 0 & not solo!
			t0 = mem32[job + QuadJob.ws_flags]
			if t0 == 0 then
				a0 = fb
				invoke clear
			else
				t1 = mem8[job + QuadJob.solo_q]
				if t1 <u 4 then
					a0 = fb
					invoke clear
				else
					t0 = mem8[job + QuadJob.dirty_mask]
					t0 &= 0x0F
					if t0 == 0x0F then
						a0 = fb
						invoke clear
					else
						i = 0
						while i <u 4 do
							t0 = mem8[job + QuadJob.dirty_mask]
							t1 = 1
							a0 = i
							while a0 >u 0 do
								t1 <<= 1
								a0 -= 1
							end
							t0 &= t1
							if t0 ~= 0 then
								a0 = job
								a1 = i
								addr_stack @a2, frame.vp
								invoke _studio_quad_vp
								a0 = fb
								addr_stack @a1, frame.vp
								a2 = 0
								invoke clear_viewport
							end
							i += 1
						end
					end
				end
			end

			// Fast O(V) zero-allocation combined scene AABB
			a0 = mem64[job + QuadJob.arr]
			a1 = cnt
			a2 = job
			a2 += QuadJob.scene_inv
			invoke _studio_compute_scene_aabb

			// Precompute all 4 StudioCam[0..3] using each quadrant's exact viewport dim
			i = 0
			while i <u 4 do
				t0 = mem32[job + QuadJob.ws_flags]
				t1 = 0xFF
				if t0 ~= 0 then
					t1 = mem8[job + QuadJob.solo_q]
				end
				if t1 == i then
					a2 = mem32[fb + Framebuffer.width]
					t0 = mem32[fb + Framebuffer.height]
					if t0 <u a2 then
						a2 = t0
					end
				else
					a0 = job
					a1 = i
					addr_stack @a2, frame.vp
					invoke _studio_quad_vp
					addr_stack @t1, frame.vp
					a2 = mem32[t1 + StudioVp.w]
					t0 = mem32[t1 + StudioVp.h]
					if t0 <u a2 then
						a2 = t0
					end
				end

				mem64[stack + frame.vpd] = a2

				// Compute per-quadrant AABB when this quadrant displays a different revision/mesh array!
				a1 = job
				a1 += QuadJob.scene_inv
				t0 = mem32[job + QuadJob.ws_flags]
				if t0 ~= 0 then
					t0 = mem64[job + QuadJob.rev_arr4]
					if t0 ~= 0 then
						a0 = i
						a0 <<= 3
						t1 = mem64[t0 + a0]
						a3 = mem64[job + QuadJob.arr]
						if t1 ~= 0 then
							if t1 ~= a3 then
								a0 = t1
								t0 = mem64[job + QuadJob.rev_cnt4]
								a1 = cnt
								if t0 ~= 0 then
									a3 = i
									a3 <<= 3
									a1 = mem64[t0 + a3]
								end
								addr_stack @a2, frame.q_inv
								invoke _studio_compute_scene_aabb
								addr_stack @a1, frame.q_inv
							end
						end
					end
				end

				a0 = i
				t0 = 112
				a0 *= t0
				a0 += job
				a0 += QuadJob.cams
				a2 = mem64[stack + frame.vpd]
				a3 = i
				a3 <<= 6
				t0 = mem64[job + QuadJob.qcams]
				a3 += t0
				invoke cam_from_quad
				i += 1
			end

			// Begin sparse 256^3 brick SDF build ONLY if sdf_dirty != 0 (0 ms when orbiting paused scene!)
			a0 = mem64[job + QuadJob.sdf_g]
			if a0 ~= 0 then
				if cnt >u 0 then
					t0 = mem32[job + QuadJob.sdf_dirty]
					if t0 ~= 0 then
						a1 = job
						a1 += QuadJob.scene_inv
						invoke gsdf.begin_build
					end
				end
			end
		end
		ret
	end

// studio_quad_run_slice(arg0=*QuadJob, arg1=worker_id_0_to_7)
// Lock-free 8-way parallel work split:
//   - Legacy mode (ws_flags==0): W0..W2 draw Q0..Q2 clay; W0 + W3..W7 draw Q3 SDF in 6 bands (or W3 Q3 clay).
//   - Workspace mode (ws_flags!=0):
//       * Solo mode (solo_q in 0..3): W0..W7 render 8-band full-screen SDF, or W0 renders solo workspace pane.
//       * Quad mode: W0..W3 render dirty Q0..Q3 independent workspaces (+ per-quad rev_arr4/rev_cnt4);
//                    if Q3 is dirty SDF_VOLUME, W3..W7 split Q3 SDF into 5 parallel scanline bands!
align 4
quad_run_slice:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(s: u8[80], vp: u8[16], desc: u8[80]), align 16
			let job @ abi.s0, wid @ abi.s1, i @ abi.s2, cnt @ abi.s3
			job = a0
			wid = a1
			cnt = mem64[job + QuadJob.mcnt]

			t0 = mem32[job + QuadJob.ws_flags]
			if t0 ~= 0 then
				// ---- Per-Quadrant Workspace Mode ----
				t1 = mem8[job + QuadJob.solo_q]
				if t1 <u 4 then
					// Solo maximized quadrant [0, 0, fb.w, fb.h]
					a0 = job
					a0 += QuadJob.ws_modes
					a0 += t1
					a1 = mem8[a0]                       // solo ws_kind
					a2 = mem64[job + QuadJob.sdf_g]
					if a1 == Workspace.SDF_VOLUME then
						if a2 ~= 0 then
							if cnt >u 0 then
								if wid <u 8 then
									// All 8 workers split full-screen SDF into 8 horizontal bands!
									a3 = mem64[job + QuadJob.fb]
									t0 = mem32[a3 + Framebuffer.height]
									a0 = t0
									a0 *= wid
									a0 >>= 3            // y0
									i = wid
									i += 1
									if i >=u 8 then
										i = t0          // y1 exact
									else
										i *= t0
										i >>= 3
									end
									addr_stack @a1, frame.s
									t0 = mem64[a3 + Framebuffer.rgba]
									mem64[a1 + gsdf.SdfRenderTarget.rgba] = t0
									t0 = mem64[a3 + Framebuffer.zbuf]
									mem64[a1 + gsdf.SdfRenderTarget.zbuf] = t0
									t0 = mem32[a3 + Framebuffer.width]
									mem32[a1 + gsdf.SdfRenderTarget.fb_w] = t0:32
									mem32[a1 + gsdf.SdfRenderTarget.vp_w] = t0:32
									t0 = mem32[a3 + Framebuffer.height]
									mem32[a1 + gsdf.SdfRenderTarget.fb_h] = t0:32
									mem32[a1 + gsdf.SdfRenderTarget.vp_h] = t0:32
									t0 = 0
									mem32[a1 + gsdf.SdfRenderTarget.vp_x] = t0:32
									mem32[a1 + gsdf.SdfRenderTarget.vp_y] = t0:32
									t0 = mem8[job + QuadJob.sdf_step]
									if t0 == 0 then
										t0 = 1
									end
									mem32[a1 + gsdf.SdfRenderTarget.step] = t0:32
									mem32[a1 + gsdf.SdfRenderTarget.y_start] = a0:32
									mem32[a1 + gsdf.SdfRenderTarget.y_end] = i:32
									t0 = t1
									a0 = 112
									t0 *= a0
									t0 += job
									t0 += QuadJob.cams
									mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t0
									a0 = a2
									invoke gsdf.render_viewport
								end
							end
						end
					elseif wid == 0 then
						addr_stack @a0, frame.vp
						t0 = 0
						mem32[a0 + StudioVp.x] = t0:32
						mem32[a0 + StudioVp.y] = t0:32
						a3 = mem64[job + QuadJob.fb]
						t0 = mem32[a3 + Framebuffer.width]
						mem32[a0 + StudioVp.w] = t0:32
						t0 = mem32[a3 + Framebuffer.height]
						mem32[a0 + StudioVp.h] = t0:32

						addr_stack @a2, frame.desc
						mem64[a2 + StudioPaneDesc.fb] = a3
						mem64[a2 + StudioPaneDesc.vp] = a0
						t0 = t1
						a3 = 112
						t0 *= a3
						t0 += job
						t0 += QuadJob.cams
						mem64[a2 + StudioPaneDesc.cam] = t0
						a3 = mem64[job + QuadJob.arr]
						i = cnt
						t0 = mem64[job + QuadJob.rev_arr4]
						if t0 ~= 0 then
							a0 = t1
							a0 <<= 3
							t0 = mem64[t0 + a0]
							if t0 ~= 0 then
								a3 = t0
								t0 = mem64[job + QuadJob.rev_cnt4]
								if t0 ~= 0 then
									i = mem64[t0 + a0]
								end
							end
						end
						mem64[a2 + StudioPaneDesc.arr] = a3
						mem64[a2 + StudioPaneDesc.cnt] = i
						t0 = mem64[job + QuadJob.sdf_g]
						mem64[a2 + StudioPaneDesc.sdf_g] = t0
						t0 = 32768
						mem64[a2 + StudioPaneDesc.param0] = t0
						t0 = 0
						mem64[a2 + StudioPaneDesc.param1] = t0
						mem32[a2 + StudioPaneDesc.ws_kind] = a1:32
						mem32[a2 + StudioPaneDesc.diff_mask] = t0:32
						mem32[a2 + StudioPaneDesc.tint_rgba] = t0:32
						a0 = a2
						invoke render_pane_workspace
					end
				else
					// 2x2 Per-Quadrant Workspace Dispatch
					if wid <u 4 then
						// Check if quadrant wid is dirty
						t0 = mem8[job + QuadJob.dirty_mask]
						t1 = 1
						a0 = wid
						while a0 >u 0 do
							t1 <<= 1
							a0 -= 1
						end
						t0 &= t1
						if t0 ~= 0 then
							a0 = job
							a1 = wid
							addr_stack @a2, frame.vp
							invoke _studio_quad_vp

							a0 = job
							a0 += QuadJob.ws_modes
							a0 += wid
							a1 = mem8[a0]               // ws_kind for quadrant wid

							t0 = 0
							if wid == 3 then
								if a1 == Workspace.SDF_VOLUME then
									a2 = mem64[job + QuadJob.sdf_g]
									if a2 ~= 0 then
										if cnt >u 0 then
											t0 = 1      // Q3 SDF band 0 of 5 handled below
										end
									end
								end
							end

							if t0 == 0 then
								addr_stack @a2, frame.desc
								t0 = mem64[job + QuadJob.fb]
								mem64[a2 + StudioPaneDesc.fb] = t0
								addr_stack @t0, frame.vp
								mem64[a2 + StudioPaneDesc.vp] = t0
								t0 = wid
								t1 = 112
								t0 *= t1
								t0 += job
								t0 += QuadJob.cams
								mem64[a2 + StudioPaneDesc.cam] = t0
								a3 = mem64[job + QuadJob.arr]
								i = cnt
								t0 = mem64[job + QuadJob.rev_arr4]
								if t0 ~= 0 then
									a0 = wid
									a0 <<= 3
									t0 = mem64[t0 + a0]
									if t0 ~= 0 then
										a3 = t0
										t0 = mem64[job + QuadJob.rev_cnt4]
										if t0 ~= 0 then
											i = mem64[t0 + a0]
										end
									end
								end
								mem64[a2 + StudioPaneDesc.arr] = a3
								mem64[a2 + StudioPaneDesc.cnt] = i
								t0 = mem64[job + QuadJob.sdf_g]
								mem64[a2 + StudioPaneDesc.sdf_g] = t0
								t0 = 32768
								mem64[a2 + StudioPaneDesc.param0] = t0
								t0 = 0
								mem64[a2 + StudioPaneDesc.param1] = t0
								mem32[a2 + StudioPaneDesc.ws_kind] = a1:32
								mem32[a2 + StudioPaneDesc.diff_mask] = t0:32
								mem32[a2 + StudioPaneDesc.tint_rgba] = t0:32
								a0 = a2
								invoke render_pane_workspace
							end
						end
					end

					// Workers 3..7 split Q3 SDF_VOLUME into 5 parallel scanline bands when Q3 is dirty!
					if wid >=u 3 then
						if wid <u 8 then
							t0 = mem8[job + QuadJob.dirty_mask]
							t0 &= 8
							if t0 ~= 0 then
								t0 = mem8[job + QuadJob.ws_modes + 3]
								if t0 == Workspace.SDF_VOLUME then
									a0 = mem64[job + QuadJob.sdf_g]
									if a0 ~= 0 then
										if cnt >u 0 then
											a0 = job
											a1 = 3
											addr_stack @a2, frame.vp
											invoke _studio_quad_vp

											i = wid
											i -= 3      // band_idx 0..4
											addr_stack @a2, frame.vp
											t0 = mem32[a2 + StudioVp.h]
											a0 = t0
											a0 *= i
											a1 = 5
											invoke mops.div_u64_checked
											addr_stack @a1, frame.s
											mem32[a1 + gsdf.SdfRenderTarget.y_start] = r0:32

											addr_stack @a2, frame.vp
											t0 = mem32[a2 + StudioVp.h]
											a0 = i
											a0 += 1
											if a0 >=u 5 then
												a3 = t0
											else
												a0 *= t0
												a1 = 5
												invoke mops.div_u64_checked
												a3 = r0 // y1
											end

											addr_stack @a1, frame.s
											a2 = mem64[job + QuadJob.fb]
											t0 = mem64[a2 + Framebuffer.rgba]
											mem64[a1 + gsdf.SdfRenderTarget.rgba] = t0
											t0 = mem64[a2 + Framebuffer.zbuf]
											mem64[a1 + gsdf.SdfRenderTarget.zbuf] = t0
											t0 = mem32[a2 + Framebuffer.width]
											mem32[a1 + gsdf.SdfRenderTarget.fb_w] = t0:32
											t0 = mem32[a2 + Framebuffer.height]
											mem32[a1 + gsdf.SdfRenderTarget.fb_h] = t0:32
											addr_stack @a2, frame.vp
											t0 = mem32[a2 + StudioVp.x]
											mem32[a1 + gsdf.SdfRenderTarget.vp_x] = t0:32
											t0 = mem32[a2 + StudioVp.y]
											mem32[a1 + gsdf.SdfRenderTarget.vp_y] = t0:32
											t0 = mem32[a2 + StudioVp.w]
											mem32[a1 + gsdf.SdfRenderTarget.vp_w] = t0:32
											t0 = mem32[a2 + StudioVp.h]
											mem32[a1 + gsdf.SdfRenderTarget.vp_h] = t0:32
											t0 = mem8[job + QuadJob.sdf_step]
											if t0 == 0 then
												t0 = 1
											end
											mem32[a1 + gsdf.SdfRenderTarget.step] = t0:32
											mem32[a1 + gsdf.SdfRenderTarget.y_end] = a3:32
											t0 = job
											t0 += QuadJob.cams
											t0 += 336
											mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t0
											a0 = mem64[job + QuadJob.sdf_g]
											invoke gsdf.render_viewport
										end
									end
								end
							end
						end
					end
				end
			else
				// ---- Legacy Backwards-Compatible 8-Worker Mode (ws_flags == 0) ----
				// 1. Workers 0, 1, 2 rasterize Quadrants 0, 1, 2 (disjoint viewport rects!)
				if wid <u 3 then
					a0 = job
					a1 = wid
					addr_stack @a2, frame.s
					invoke _studio_quad_vp

					// Pass 0: opaque meshes (alpha == 255)
					i = 0
					while i <u cnt do
						t0 = i
						t0 <<= 3
						a1 = mem64[job + QuadJob.arr]
						a1 = mem64[a1 + t0]
						if a1 ~= 0 then
							t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
							t1 >>= 24
							t1 &= 0xFF
							if t1 == 255 then
								a0 = mem64[job + QuadJob.fb]
								a2 = wid
								t0 = 112
								a2 *= t0
								a2 += job
								a2 += QuadJob.cams
								addr_stack @a3, frame.s
								invoke draw_mesh_viewport
							end
						end
						i += 1
					end

					// Pass 1: translucent meshes (alpha < 255)
					i = 0
					while i <u cnt do
						t0 = i
						t0 <<= 3
						a1 = mem64[job + QuadJob.arr]
						a1 = mem64[a1 + t0]
						if a1 ~= 0 then
							t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
							t1 >>= 24
							t1 &= 0xFF
							if t1 <u 255 then
								a0 = mem64[job + QuadJob.fb]
								a2 = wid
								t0 = 112
								a2 *= t0
								a2 += job
								a2 += QuadJob.cams
								addr_stack @a3, frame.s
								invoke draw_mesh_viewport
							end
						end
						i += 1
					end
				end

				// 2. Worker 0 (Band 0) + Workers 3..7 (Bands 1..5) render Quadrant 3 IN PARALLEL!
				t0 = 0
				if wid == 0 then
					t0 = 1
				elseif wid >=u 3 then
					if wid <u 8 then
						t0 = 1
					end
				end

				if t0 ~= 0 then
					a0 = mem64[job + QuadJob.sdf_g]
					if a0 ~= 0 then
						if cnt >u 0 then
							if wid == 0 then
								i = 0
							else
								i = wid
								i -= 2
							end
							t0 = mem64[job + QuadJob.hh]
							t1 = t0
							t1 *= i
							movi @a2, 10923
							t1 *= a2
							t1 >>= 16

							a3 = i
							a3 += 1
							if a3 >=u 6 then
								a3 = t0
							else
								a3 *= t0
								a3 *= a2
								a3 >>= 16
							end

							addr_stack @a1, frame.s
							a2 = mem64[job + QuadJob.fb]
							t0 = mem64[a2 + Framebuffer.rgba]
							mem64[a1 + gsdf.SdfRenderTarget.rgba] = t0
							t0 = mem64[a2 + Framebuffer.zbuf]
							mem64[a1 + gsdf.SdfRenderTarget.zbuf] = t0
							t0 = mem32[a2 + Framebuffer.width]
							mem32[a1 + gsdf.SdfRenderTarget.fb_w] = t0:32
							t0 = mem32[a2 + Framebuffer.height]
							mem32[a1 + gsdf.SdfRenderTarget.fb_h] = t0:32
							t0 = mem64[job + QuadJob.hw]
							mem32[a1 + gsdf.SdfRenderTarget.vp_x] = t0:32
							mem32[a1 + gsdf.SdfRenderTarget.vp_w] = t0:32
							t0 = mem64[job + QuadJob.hh]
							mem32[a1 + gsdf.SdfRenderTarget.vp_y] = t0:32
							mem32[a1 + gsdf.SdfRenderTarget.vp_h] = t0:32
							t0 = 1
							mem32[a1 + gsdf.SdfRenderTarget.step] = t0:32
							mem32[a1 + gsdf.SdfRenderTarget.y_start] = t1:32
							mem32[a1 + gsdf.SdfRenderTarget.y_end] = a3:32
							t0 = job
							t0 += QuadJob.cams
							t0 += 336
							mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t0

							a0 = mem64[job + QuadJob.sdf_g]
							invoke gsdf.render_viewport
						end
					elseif wid == 3 then
						a0 = job
						a1 = 3
						addr_stack @a2, frame.s
						invoke _studio_quad_vp
						// Pass 0: opaque meshes (alpha == 255)
						i = 0
						while i <u cnt do
							t0 = i
							t0 <<= 3
							a1 = mem64[job + QuadJob.arr]
							a1 = mem64[a1 + t0]
							if a1 ~= 0 then
								t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
								t1 >>= 24
								t1 &= 0xFF
								if t1 == 255 then
									a0 = mem64[job + QuadJob.fb]
									a2 = job
									a2 += QuadJob.cams
									a2 += 336
									addr_stack @a3, frame.s
									invoke draw_mesh_viewport
								end
							end
							i += 1
						end
						// Pass 1: translucent meshes (alpha < 255)
						i = 0
						while i <u cnt do
							t0 = i
							t0 <<= 3
							a1 = mem64[job + QuadJob.arr]
							a1 = mem64[a1 + t0]
							if a1 ~= 0 then
								t1 = mem32[a1 + abi0.EditMesh.mat_rgba]
								t1 >>= 24
								t1 &= 0xFF
								if t1 <u 255 then
									a0 = mem64[job + QuadJob.fb]
									a2 = job
									a2 += QuadJob.cams
									a2 += 336
									addr_stack @a3, frame.s
									invoke draw_mesh_viewport
								end
							end
							i += 1
						end
					end
				end
			end
		end
		ret
	end

// studio_quad_finish(arg0=*QuadJob)
// Runs viewport-scoped edge pass strictly on dirty 3D quadrants, draws divider crosshair, and highlights focus_q!
align 4
quad_finish:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(vp: u8[16]), align 16
			let job @ abi.s0, fb @ abi.s1, q @ abi.s2
			job = a0
			fb = mem64[job + QuadJob.fb]

			t0 = mem32[job + QuadJob.ws_flags]
			t1 = 0xFF
			if t0 ~= 0 then
				t1 = mem8[job + QuadJob.solo_q]
			end

			if t1 <u 4 then
				// Solo mode: edge pass only if 3D depth workspace
				a0 = job
				a0 += QuadJob.ws_modes
				a0 += t1
				a1 = mem8[a0]
				t0 = 0
				match a1
					when Workspace.STUDIO_CLAY, Workspace.NORMALS_AOV, Workspace.PATHTRACE, Workspace.COMPOSITOR then
						t0 = 1
				end
				if t0 ~= 0 then
					a0 = fb
					invoke edge_pass
				end
			else
				// 2x2 Quad mode: viewport-scoped edge pass strictly inside each dirty 3D quadrant!
				q = 0
				while q <u 4 do
					t0 = 1
					a1 = mem32[job + QuadJob.ws_flags]
					if a1 ~= 0 then
						t0 = mem8[job + QuadJob.dirty_mask]
						t1 = 1
						a0 = q
						while a0 >u 0 do
							t1 <<= 1
							a0 -= 1
						end
						t0 &= t1
						if t0 ~= 0 then
							a0 = job
							a0 += QuadJob.ws_modes
							a0 += q
							a1 = mem8[a0]
							t0 = 0
							match a1
								when Workspace.STUDIO_CLAY, Workspace.NORMALS_AOV, Workspace.PATHTRACE, Workspace.COMPOSITOR then
									t0 = 1
							end
						end
					end
					if t0 ~= 0 then
						a0 = job
						a1 = q
						addr_stack @a2, frame.vp
						invoke _studio_quad_vp
						a0 = fb
						addr_stack @a1, frame.vp
						invoke edge_pass_viewport
					end
					q += 1
				end

				// Crisp 1px quadrant divider crosshair at (hw, hh)
				a0 = 0
				t0 = mem32[fb + Framebuffer.width]
				a1 = mem64[fb + Framebuffer.rgba]
				movi @a2, DIV_RGBA
				while a0 <u t0 do
					t1 = mem64[job + QuadJob.hh]
					t1 *= t0
					t1 += a0
					t1 <<= 2
					mem32[a1 + t1] = a2:32
					a0 += 1
				end
				a0 = 0
				t0 = mem32[fb + Framebuffer.height]
				a3 = mem32[fb + Framebuffer.width]
				while a0 <u t0 do
					t1 = a0
					t1 *= a3
					a2 = mem64[job + QuadJob.hw]
					t1 += a2
					t1 <<= 2
					movi @a2, DIV_RGBA
					mem32[a1 + t1] = a2:32
					a0 += 1
				end

				// Highlight focused quadrant with crisp 2px accent border!
				t0 = mem32[job + QuadJob.ws_flags]
				if t0 ~= 0 then
					q = mem8[job + QuadJob.focus_q]
					if q <u 4 then
						a0 = job
						a1 = q
						addr_stack @a2, frame.vp
						invoke _studio_quad_vp
						addr_stack @a1, frame.vp

						// Top 2px bar
						a0 = fb
						t0 = mem32[a1 + StudioVp.x]
						t1 = mem32[a1 + StudioVp.y]
						a2 = t1
						a2 <<= 32
						a2 |= t0
						t0 = mem32[a1 + StudioVp.w]
						a3 = 2
						a3 <<= 32
						a3 |= t0
						movi @a4, FOCUS_RGBA
						invoke fill_rect_viewport

						// Bottom 2px bar
						addr_stack @a1, frame.vp
						a0 = fb
						t0 = mem32[a1 + StudioVp.x]
						t1 = mem32[a1 + StudioVp.y]
						a3 = mem32[a1 + StudioVp.h]
						t1 += a3
						if t1 >=u 2 then
							t1 -= 2
						end
						a2 = t1
						a2 <<= 32
						a2 |= t0
						t0 = mem32[a1 + StudioVp.w]
						a3 = 2
						a3 <<= 32
						a3 |= t0
						movi @a4, FOCUS_RGBA
						invoke fill_rect_viewport

						// Left 2px bar
						addr_stack @a1, frame.vp
						a0 = fb
						t0 = mem32[a1 + StudioVp.x]
						t1 = mem32[a1 + StudioVp.y]
						a2 = t1
						a2 <<= 32
						a2 |= t0
						t0 = mem32[a1 + StudioVp.h]
						a3 = t0
						a3 <<= 32
						a3 |= 2
						movi @a4, FOCUS_RGBA
						invoke fill_rect_viewport

						// Right 2px bar
						addr_stack @a1, frame.vp
						a0 = fb
						t0 = mem32[a1 + StudioVp.x]
						a3 = mem32[a1 + StudioVp.w]
						t0 += a3
						if t0 >=u 2 then
							t0 -= 2
						end
						t1 = mem32[a1 + StudioVp.y]
						a2 = t1
						a2 <<= 32
						a2 |= t0
						t0 = mem32[a1 + StudioVp.h]
						a3 = t0
						a3 <<= 32
						a3 |= 2
						movi @a4, FOCUS_RGBA
						invoke fill_rect_viewport
					end
				end
			end
		end
		ret
	end

end
