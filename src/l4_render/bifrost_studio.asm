// src/l4_render/bifrost_studio.asm — Layer 4: Zero-Cap Bifrost 3D CAD Studio Renderer
// Dependencies: src/l0_abi/core.asm, std/mem.asm, std/os/vm.asm, std/gfx/png.asm,
//               std/bifrost/types.asm, std/bifrost/core.asm, std/bifrost/bifrost.asm,
//               std/bifrost/driver_cpu.asm
// Regions: rodata (SHADER_IR), text (AOT CPU SIMD + host renderer)
// 0 bytes emitted on import; 100% portable dual-arch (sysv_x64 & aapcs64), pin-safe.

import "l0_abi/core.asm" as abi0
import "std/mem.hydro" as mem
import "std/os/vm.asm" as vm
import "std/image/types.asm" as it
import "std/image/png.hydro" as png
import "std/bifrost/types.asm" as bt
import "std/bifrost/core.asm" as bcore
import "std/bifrost/bifrost.asm" as bf
import "std/bifrost/drivers/cpu.asm" as cpu_drv

// ---- Studio Flags & Palette Constants ----
STUDIO_FLAG_DETERMINISTIC = 1
STUDIO_FLAG_DRAW_EDGES    = 2
DEFAULT_BG_RGBA           = 0xFF2C2622 // cool drafting slate (R=34, G=38, B=44, A=255)
DEFAULT_MAT_RGBA          = 0xFFB8C0C8 // warm studio clay (R=200, G=192, B=184, A=255)

// Device arena size for Bifrost driver_cpu (256B DriverOps + 64KiB-256B device memory)
DEV_ARENA_BYTES           = 65536
DEV_OPS_BYTES             = 256

// IEEE-754 f64 constants
F64_ZERO                  = 0x0000000000000000 // 0.0
F64_HALF                  = 0x3FE0000000000000 // 0.5
F64_ONE                   = 0x3FF0000000000000 // 1.0
F64_NEG_ONE               = 0xBFF0000000000000 // -1.0
F64_FOUR                  = 0x4010000000000000 // 4.0
F64_1P15                  = 0x3FF2666666666666 // 1.15 (studio framing margin)
F64_255                   = 0x406FE00000000000 // 255.0
F64_EPS                   = 0x3EB0C6F7A0B5ED8D // 1e-6
F64_COS_22                = 0x3FEDAB7A5B5F586C // cos(22 deg) = 0.9271838545667874

// Isometric 3/4 orthonormal basis (Z-up, yaw=45 deg, pitch=35.264 deg)
F64_ISO_RX                = 0x3FE6A09E667F3BCD //  0.7071067811865476
F64_ISO_RY                = 0x3FE6A09E667F3BCD //  0.7071067811865476
F64_ISO_UX                = 0xBFDA209A84FBCFF8 // -0.4082482904638630
F64_ISO_UY                = 0x3FDA209A84FBCFF8 //  0.4082482904638630
F64_ISO_UZ                = 0x3FEA209A84FBCFF8 //  0.8164965809277260
F64_ISO_FX                = 0x3FE279A74590331C //  0.5773502691896257
F64_ISO_FY                = 0xBFE279A74590331C // -0.5773502691896257
F64_ISO_FZ                = 0x3FE279A74590331C //  0.5773502691896257

// IEEE-754 f32 constants
F32_ZERO                  = 0x00000000 //  0.0f
F32_ONE                   = 0x3F800000 //  1.0f
F32_BIAS_CLAY_CONST       = 0x3B03126F // +0.002f (push shaded tris slightly back for crisp edge overlay)
F32_BIAS_CLAY_SLOPE       = 0x3FC00000 // +1.5f

// Overflow-safe upper bounds matching Bifrost u32 Draw.count & texture limits
MAX_STUDIO_MESHES         = 0x0FFFFFFF // ensures mesh_count * 16 fits in u64
MAX_STUDIO_TRIS           = 0x55555555 // ensures tri_count * 3 fits in u32 bt.Draw.count and * 288 fits in u64
MAX_STUDIO_MESH_TRIS      = 0x15555555 // ensures next_pow2(max_mt * 6) * 16 fits in u64

if_arch aarch64
	HOST_AOT_ISA = bt.IsaId.CPU_NEON
else
	HOST_AOT_ISA = bt.IsaId.CPU_SSE2
end

// ---- Public Structs ----

struct BifrostStudioCfg, layout=c
	width:       u32 // +0
	height:      u32 // +4
	flags:       u32 // +8  bit0=deterministic, bit1=draw_edges
	max_workers: u32 // +12 0=auto, 1=inline single-thread
	bg_rgba:     u32 // +16 0=default DEFAULT_BG_RGBA
	_pad:        u32 // +20
end
assert BifrostStudioCfg.SIZE == 24
assert BifrostStudioCfg.flags == 8
assert BifrostStudioCfg.bg_rgba == 16

struct BifrostStudioOut, layout=c
	rgba_ptr:   u64 // +0  *u32[width * height] RGBA8
	pick_ptr:   u64 // +8  *u32[width * height] R32U (0=bg, 1..N=mesh pick ID)
	png_ptr:    u64 // +16 *u8[png_len] encoded RFC 2083 PNG
	png_len:    u64 // +24
	map_base:   u64 // +32 contiguous mmap base owned by out
	map_len:    u64 // +40
	width:      u32 // +48
	height:     u32 // +52
	tri_count:  u32 // +56
	edge_count: u32 // +60
end
assert BifrostStudioOut.SIZE == 64
assert BifrostStudioOut.png_ptr == 16
assert BifrostStudioOut.map_base == 32
assert BifrostStudioOut.tri_count == 56

// Internal per-mesh vertex range (16 bytes)
struct MeshRange, layout=c
	tri_v_start:  u32 // +0
	tri_v_count:  u32 // +4
	edge_v_start: u32 // +8
	edge_v_count: u32 // +12
end
assert MeshRange.SIZE == 16

// Internal O(T) edge hash slot (16 bytes)
struct EdgeSlot, layout=c
	key:     u64 // +0  ((min_v+1) << 32) | (max_v+1); 0 = empty
	tri_idx: u32 // +8  first triangle index
	count:   u32 // +12 incident triangle count
end
assert EdgeSlot.SIZE == 16

// ============================================================================
// Portable Shaders (0 bytes on declaration)
// ============================================================================

// 1. CAD Vertex Shader: transforms in_pos by 4x4 row-major MVP (u0..u15),
//    forwards face normal (in_col.xyz -> v8..v10) and base color (in_uv.xyz -> v11..v13).
shader vertex cad_vs
	uniform m00 @ 0
	uniform m01 @ 1
	uniform m02 @ 2
	uniform m03 @ 3
	uniform m10 @ 4
	uniform m11 @ 5
	uniform m12 @ 6
	uniform m13 @ 7
	uniform m20 @ 8
	uniform m21 @ 9
	uniform m22 @ 10
	uniform m23 @ 11
	uniform m30 @ 12
	uniform m31 @ 13
	uniform m32 @ 14
	uniform m33 @ 15

	let ox @ v4, oy @ v5, oz @ v6, ow @ v7
	let nx @ v8, ny @ v9, nz @ v10
	let cr @ v11, cg @ v12, cb @ v13
	let px @ v14, py @ v15, pz @ v16
	let acc @ v17, tmp @ v18, u @ v19

	px = in_pos.x
	py = in_pos.y
	pz = in_pos.z

	u = m00
	acc = fmul(u, px)
	u = m01
	tmp = fmul(u, py)
	acc = fadd(acc, tmp)
	u = m02
	tmp = fmul(u, pz)
	acc = fadd(acc, tmp)
	u = m03
	ox = fadd(acc, u)

	u = m10
	acc = fmul(u, px)
	u = m11
	tmp = fmul(u, py)
	acc = fadd(acc, tmp)
	u = m12
	tmp = fmul(u, pz)
	acc = fadd(acc, tmp)
	u = m13
	oy = fadd(acc, u)

	u = m20
	acc = fmul(u, px)
	u = m21
	tmp = fmul(u, py)
	acc = fadd(acc, tmp)
	u = m22
	tmp = fmul(u, pz)
	acc = fadd(acc, tmp)
	u = m23
	oz = fadd(acc, u)

	u = m30
	acc = fmul(u, px)
	u = m31
	tmp = fmul(u, py)
	acc = fadd(acc, tmp)
	u = m32
	tmp = fmul(u, pz)
	acc = fadd(acc, tmp)
	u = m33
	ow = fadd(acc, u)

	nx = in_col.x
	ny = in_col.y
	nz = in_col.z
	cr = in_uv.x
	cg = in_uv.y
	cb = in_uv.z
	end_shader
end

// 2. Dual-MRT Studio Clay Fragment Shader:
//    MRT0 (RGBA8): 3-point studio clay shading from interpolated normal + base color
//    MRT1 (R32U):  object pick ID from uniform u16
shader fragment cad_clay_fs
	uniform pick_id @ 16
	mrt 0, rgba
	mrt 1, r32u

	let nx @ v5, ny @ v6, nz @ v7
	let cr @ v8, cg @ v9, cb @ v10
	let d @ v11, t @ v12, lit @ v13, k @ v14, z0 @ v15

	nx = bary(0)
	ny = bary(1)
	nz = bary(2)
	cr = bary(3)
	cg = bary(4)
	cb = bary_last(5)

	z0 = 0.0
	lit = 0.22

	// Key light: L_key = (0.45, -0.60, 0.66), weight = 0.62
	k = 0.45
	d = fmul(nx, k)
	k = -0.60
	t = fmul(ny, k)
	d = fadd(d, t)
	k = 0.66
	t = fmul(nz, k)
	d = fadd(d, t)
	d = fmax(d, z0)
	k = 0.62
	t = fmul(d, k)
	lit = fadd(lit, t)

	// Fill light: L_fill = (-0.70, 0.35, 0.62), weight = 0.24
	k = -0.70
	d = fmul(nx, k)
	k = 0.35
	t = fmul(ny, k)
	d = fadd(d, t)
	k = 0.62
	t = fmul(nz, k)
	d = fadd(d, t)
	d = fmax(d, z0)
	k = 0.24
	t = fmul(d, k)
	lit = fadd(lit, t)

	// Rim light: L_rim = (-0.25, 0.85, 0.45), weight = 0.14
	k = -0.25
	d = fmul(nx, k)
	k = 0.85
	t = fmul(ny, k)
	d = fadd(d, t)
	k = 0.45
	t = fmul(nz, k)
	d = fadd(d, t)
	d = fmax(d, z0)
	k = 0.14
	t = fmul(d, k)
	lit = fadd(lit, t)

	k = 1.0
	lit = fmin(lit, k)

	v0 = fmul(cr, lit)
	v1 = fmul(cg, lit)
	v2 = fmul(cb, lit)
	v3 = 1.0
	v4 = pick_id
	end_shader
end

// 3. Dual-MRT Crisp Dihedral Edge Ink Fragment Shader:
//    MRT0 (RGBA8): dark charcoal ink (R=24, G=26, B=30, A=255 -> 0xFF1E1A18)
//    MRT1 (R32U):  preserves object pick ID from uniform u16
shader fragment cad_edge_fs
	uniform pick_id @ 16
	mrt 0, rgba
	mrt 1, r32u

	v0 = 0.09411765
	v1 = 0.10196079
	v2 = 0.11764706
	v3 = 1.0
	v4 = pick_id
	end_shader
end

// ============================================================================
// Portable SHADER_IR Payloads (region rodata)
// ============================================================================
region rodata, align=16
sh_cad_vs_ir:
	emit cad_vs as shader_ir
sh_cad_vs_ir_end:
	align 16
sh_cad_clay_fs_ir:
	emit cad_clay_fs as shader_ir
sh_cad_clay_fs_ir_end:
	align 16
sh_cad_edge_fs_ir:
	emit cad_edge_fs as shader_ir
sh_cad_edge_fs_ir_end:
	assert ((sh_cad_vs_ir_end - sh_cad_vs_ir) & 7) == 0
	assert ((sh_cad_clay_fs_ir_end - sh_cad_clay_fs_ir) & 7) == 0
	assert ((sh_cad_edge_fs_ir_end - sh_cad_edge_fs_ir) & 7) == 0
end

// ============================================================================
// Contracts
// ============================================================================

contract _set_bundle_entry
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _compute_scene_aabb_mvp
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract _emit_edge_pair
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

contract _pack_mesh_geom
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 448
	stack_net 0
end

contract render_meshes
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2688
	stack_net 0
end

contract out_free
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

// ============================================================================
// Implementation (region text)
// ============================================================================
region text, align=16

// ---- AOT CPU SIMD Shaders (NEON on AArch64, SSE2 on x86-64) ----
align 16
sh_cad_vs_aot:
	if_arch aarch64
		emit cad_vs as cpu_a64_neon
	elseif_arch x86
		emit cad_vs as cpu_x64_sse2
	end
sh_cad_vs_aot_end:

	align 16
sh_cad_clay_fs_aot:
	if_arch aarch64
		emit cad_clay_fs as cpu_a64_neon
	elseif_arch x86
		emit cad_clay_fs as cpu_x64_sse2
	end
sh_cad_clay_fs_aot_end:

	align 16
sh_cad_edge_fs_aot:
	if_arch aarch64
		emit cad_edge_fs as cpu_a64_neon
	elseif_arch x86
		emit cad_edge_fs as cpu_x64_sse2
	end
sh_cad_edge_fs_aot_end:

	// ---- _set_bundle_entry(e: arg0, isa: arg1, kind: arg2, code_ptr: arg3, code_bytes: arg4) ----
	align 4
_set_bundle_entry:
	do
		let e @ abi.arg0, isa @ abi.arg1, k @ abi.arg2, cp @ abi.arg3, cb @ abi.arg4
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = 0
		t1 = 0
		while t0 <u bt.ProgramEntry.SIZE do
			mem64[e + t0] = t1
			t0 += 8
		end
		mem32[e + bt.ProgramEntry.isa_id] = isa:32
		mem32[e + bt.ProgramEntry.prog + bt.Program.kind] = k:32
		mem32[e + bt.ProgramEntry.prog + bt.Program.isa_id] = isa:32
		mem64[e + bt.ProgramEntry.prog + bt.Program.code_ptr] = cp
		mem64[e + bt.ProgramEntry.prog + bt.Program.code_bytes] = cb
		t0 = 1
		mem32[e + bt.ProgramEntry.prog + bt.Program.local_x] = t0:32
		mem32[e + bt.ProgramEntry.prog + bt.Program.local_y] = t0:32
		mem32[e + bt.ProgramEntry.prog + bt.Program.local_z] = t0:32
		ret
	end

// ---- _compute_scene_aabb_mvp(meshes: arg0, count: arg1, w: arg2, h: arg3, out_mvp_f32: arg4) ----
// Returns (ret0 = total_tris, ret1 = max_mesh_tris)
align 4
_compute_scene_aabb_mvp:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		let mi @ abi.s0, vi @ abi.s1, mp @ abi.s2, tot_t @ abi.s3, max_t @ abi.s4
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(meshes: u64, mcnt: u64, wf: u64, hf: u64, out_p: u64, min_x: u64, min_y: u64, min_z: u64, max_x: u64, max_y: u64, max_z: u64, has_v: u64, cx: u64, cy: u64, cz: u64, sx: u64, sy: u64, sz: u64, vx_p: u64, vy_p: u64, vz_p: u64, vc: u64), align 16
			mem64[stack + frame.meshes] = a0
			mem64[stack + frame.mcnt] = a1
			t0 = i64_to_f64(a2)
			mem64[stack + frame.wf] = t0
			t0 = i64_to_f64(a3)
			mem64[stack + frame.hf] = t0
			mem64[stack + frame.out_p] = a4

			t0 = 0
			mem64[stack + frame.has_v] = t0
			tot_t = 0
			max_t = 0

			mi = 0
			.m_lp:
			t0 = mem64[stack + frame.mcnt]
			if mi >=u t0 then
				goto .m_done
			end
			t0 = mem64[stack + frame.meshes]
			mp = mem64[t0 + mi * 8]
			if mp ~= 0 then
				t0:32 = mem32[mp + abi0.EditMesh.tri_count]
				tot_t += t0
				if t0 >u max_t then
					max_t = t0
				end
				t0:32 = mem32[mp + abi0.EditMesh.vert_count]
				mem64[stack + frame.vc] = t0
				t1 = mem64[mp + abi0.EditMesh.verts_x]
				mem64[stack + frame.vx_p] = t1
				t0 = mem64[mp + abi0.EditMesh.verts_y]
				mem64[stack + frame.vy_p] = t0
				a3 = mem64[mp + abi0.EditMesh.verts_z]
				mem64[stack + frame.vz_p] = a3
				if t1 == 0 then
					goto .v_done
				end
				if t0 == 0 then
					goto .v_done
				end
				if a3 == 0 then
					goto .v_done
				end

				vi = 0
				.v_lp:
				t0 = mem64[stack + frame.vc]
				if vi >=u t0 then
					goto .v_done
				end
				t0 = mem64[stack + frame.vx_p]
				a0 = mem64[t0 + vi * 8]
				t0 = mem64[stack + frame.vy_p]
				a1 = mem64[t0 + vi * 8]
				t0 = mem64[stack + frame.vz_p]
				a2 = mem64[t0 + vi * 8]

				t0 = mem64[stack + frame.has_v]
				if t0 == 0 then
					mem64[stack + frame.min_x] = a0
					mem64[stack + frame.max_x] = a0
					mem64[stack + frame.min_y] = a1
					mem64[stack + frame.max_y] = a1
					mem64[stack + frame.min_z] = a2
					mem64[stack + frame.max_z] = a2
					t0 = 1
					mem64[stack + frame.has_v] = t0
				else
					t0 = mem64[stack + frame.min_x]
					t1 = f64_sub(a0, t0)
					if t1 <s 0 then
						mem64[stack + frame.min_x] = a0
					end
					t0 = mem64[stack + frame.max_x]
					t1 = f64_sub(t0, a0)
					if t1 <s 0 then
						mem64[stack + frame.max_x] = a0
					end
					t0 = mem64[stack + frame.min_y]
					t1 = f64_sub(a1, t0)
					if t1 <s 0 then
						mem64[stack + frame.min_y] = a1
					end
					t0 = mem64[stack + frame.max_y]
					t1 = f64_sub(t0, a1)
					if t1 <s 0 then
						mem64[stack + frame.max_y] = a1
					end
					t0 = mem64[stack + frame.min_z]
					t1 = f64_sub(a2, t0)
					if t1 <s 0 then
						mem64[stack + frame.min_z] = a2
					end
					t0 = mem64[stack + frame.max_z]
					t1 = f64_sub(t0, a2)
					if t1 <s 0 then
						mem64[stack + frame.max_z] = a2
					end
				end
				vi += 1
				goto .v_lp
				.v_done:
			end
			mi += 1
			goto .m_lp
			.m_done:

			t0 = mem64[stack + frame.has_v]
			if t0 == 0 then
				movi @t0, F64_NEG_ONE
				mem64[stack + frame.min_x] = t0
				mem64[stack + frame.min_y] = t0
				mem64[stack + frame.min_z] = t0
				movi @t0, F64_ONE
				mem64[stack + frame.max_x] = t0
				mem64[stack + frame.max_y] = t0
				mem64[stack + frame.max_z] = t0
			end

			// Center C = (min + max) * 0.5, half-extents H = (max - min) * 0.5
			movi @a3, F64_HALF
			t0 = mem64[stack + frame.min_x]
			t1 = mem64[stack + frame.max_x]
			a0 = f64_add(t0, t1)
			a0 = f64_mul(a0, a3)
			mem64[stack + frame.cx] = a0
			a0 = f64_sub(t1, t0)
			a0 = f64_mul(a0, a3)
			a0 = f64_mul(a0, a0) // hx^2

			t0 = mem64[stack + frame.min_y]
			t1 = mem64[stack + frame.max_y]
			a1 = f64_add(t0, t1)
			a1 = f64_mul(a1, a3)
			mem64[stack + frame.cy] = a1
			a1 = f64_sub(t1, t0)
			a1 = f64_mul(a1, a3)
			a1 = f64_mul(a1, a1) // hy^2
			a0 = f64_add(a0, a1)

			t0 = mem64[stack + frame.min_z]
			t1 = mem64[stack + frame.max_z]
			a2 = f64_add(t0, t1)
			a2 = f64_mul(a2, a3)
			mem64[stack + frame.cz] = a2
			a2 = f64_sub(t1, t0)
			a2 = f64_mul(a2, a3)
			a2 = f64_mul(a2, a2) // hz^2
			a0 = f64_add(a0, a2)

			// Radius R = max(sqrt(hx^2 + hy^2 + hz^2), 1.0 if < 1e-6)
			a0 = f64_sqrt(a0)
			movi @t0, F64_EPS
			t1 = f64_sub(a0, t0)
			if t1 <s 0 then
				movi @a0, F64_ONE
			end

			// Base scale s = 1.0 / (1.15 * R)
			movi @t0, F64_1P15
			t0 = f64_mul(t0, a0)
			movi @t1, F64_ONE
			a1 = f64_div(t1, t0) // s

			// Aspect ratio adjustment: if w > h: sx = s*(h/w), sy = s; else sx = s, sy = s*(w/h)
			t0 = mem64[stack + frame.wf]
			t1 = mem64[stack + frame.hf]
			a2 = f64_sub(t1, t0)
			if a2 <s 0 then
				a2 = f64_div(t1, t0)
				a2 = f64_mul(a1, a2)
				mem64[stack + frame.sx] = a2
				mem64[stack + frame.sy] = a1
			else
				a2 = f64_div(t0, t1)
				a2 = f64_mul(a1, a2)
				mem64[stack + frame.sx] = a1
				mem64[stack + frame.sy] = a2
			end

			// Depth scale sz = -1.0 / (4.0 * R)
			movi @t0, F64_FOUR
			t0 = f64_mul(t0, a0)
			movi @t1, F64_NEG_ONE
			t0 = f64_div(t1, t0)
			mem64[stack + frame.sz] = t0

			// Write 4x4 row-major orthographic MVP (f32[16]) into out_p
			mp = mem64[stack + frame.out_p]

			// Row 0: right * sx, -dot(C, right) * sx
			a0 = mem64[stack + frame.sx]
			movi @t0, F64_ISO_RX
			t1 = f64_mul(t0, a0)
			a1 = f64_to_f32(t1)
			mem32[mp + 0] = a1:32
			movi @t0, F64_ISO_RY
			t1 = f64_mul(t0, a0)
			a1 = f64_to_f32(t1)
			mem32[mp + 4] = a1:32
			t0:32 = F32_ZERO
			mem32[mp + 8] = t0:32
			// -dot(C, right) * sx = -(cx*rx + cy*ry) * sx
			t0 = mem64[stack + frame.cx]
			movi @t1, F64_ISO_RX
			a1 = f64_mul(t0, t1)
			t0 = mem64[stack + frame.cy]
			movi @t1, F64_ISO_RY
			t0 = f64_mul(t0, t1)
			a1 = f64_add(a1, t0)
			a1 = f64_mul(a1, a0)
			movi @t0, F64_ZERO
			a1 = f64_sub(t0, a1)
			a1 = f64_to_f32(a1)
			mem32[mp + 12] = a1:32

			// Row 1: up * sy, -dot(C, up) * sy
			a0 = mem64[stack + frame.sy]
			movi @t0, F64_ISO_UX
			t1 = f64_mul(t0, a0)
			a1 = f64_to_f32(t1)
			mem32[mp + 16] = a1:32
			movi @t0, F64_ISO_UY
			t1 = f64_mul(t0, a0)
			a1 = f64_to_f32(t1)
			mem32[mp + 20] = a1:32
			movi @t0, F64_ISO_UZ
			t1 = f64_mul(t0, a0)
			a1 = f64_to_f32(t1)
			mem32[mp + 24] = a1:32
			t0 = mem64[stack + frame.cx]
			movi @t1, F64_ISO_UX
			a1 = f64_mul(t0, t1)
			t0 = mem64[stack + frame.cy]
			movi @t1, F64_ISO_UY
			t0 = f64_mul(t0, t1)
			a1 = f64_add(a1, t0)
			t0 = mem64[stack + frame.cz]
			movi @t1, F64_ISO_UZ
			t0 = f64_mul(t0, t1)
			a1 = f64_add(a1, t0)
			a1 = f64_mul(a1, a0)
			movi @t0, F64_ZERO
			a1 = f64_sub(t0, a1)
			a1 = f64_to_f32(a1)
			mem32[mp + 28] = a1:32

			// Row 2: fwd * sz, 0.5 - dot(C, fwd) * sz
			a0 = mem64[stack + frame.sz]
			movi @t0, F64_ISO_FX
			t1 = f64_mul(t0, a0)
			a1 = f64_to_f32(t1)
			mem32[mp + 32] = a1:32
			movi @t0, F64_ISO_FY
			t1 = f64_mul(t0, a0)
			a1 = f64_to_f32(t1)
			mem32[mp + 36] = a1:32
			movi @t0, F64_ISO_FZ
			t1 = f64_mul(t0, a0)
			a1 = f64_to_f32(t1)
			mem32[mp + 40] = a1:32
			t0 = mem64[stack + frame.cx]
			movi @t1, F64_ISO_FX
			a1 = f64_mul(t0, t1)
			t0 = mem64[stack + frame.cy]
			movi @t1, F64_ISO_FY
			t0 = f64_mul(t0, t1)
			a1 = f64_add(a1, t0)
			t0 = mem64[stack + frame.cz]
			movi @t1, F64_ISO_FZ
			t0 = f64_mul(t0, t1)
			a1 = f64_add(a1, t0)
			a1 = f64_mul(a1, a0)
			movi @t0, F64_HALF
			a1 = f64_sub(t0, a1)
			a1 = f64_to_f32(a1)
			mem32[mp + 44] = a1:32

			// Row 3: (0, 0, 0, 1)
			t0:32 = F32_ZERO
			mem32[mp + 48] = t0:32
			mem32[mp + 52] = t0:32
			mem32[mp + 56] = t0:32
			movi @t0:32, F32_ONE
			mem32[mp + 60] = t0:32

			r0 := tot_t
			r1 := max_t
		end
		ret
	end

// ---- _emit_edge_pair(mp: arg0, dst_vb: arg1, idx_a: arg2, idx_b: arg3) ----
// Writes 2 vertices (96 bytes) for edge (idx_a, idx_b) to dst_vb.
align 4
_emit_edge_pair:
	do
		let mp @ abi.arg0, dst @ abi.arg1, ia @ abi.arg2, ib @ abi.arg3
		let t0 @ abi.t0, t1 @ abi.t1
		let vx @ abi.s0, vy @ abi.s1, vz @ abi.s2
		frame save abi.s0, abi.s1, abi.s2, align 16
			vx = mem64[mp + abi0.EditMesh.verts_x]
			vy = mem64[mp + abi0.EditMesh.verts_y]
			vz = mem64[mp + abi0.EditMesh.verts_z]

			// Zero 96 bytes (2 * 48B vertices)
			t0 = 0
			t1 = 0
			while t0 <u 96 do
				mem64[dst + t0] = t1
				t0 += 8
			end

			// Vertex A
			t0 = mem64[vx + ia * 8]
			t0 = f64_to_f32(t0)
			mem32[dst + 0] = t0:32
			t0 = mem64[vy + ia * 8]
			t0 = f64_to_f32(t0)
			mem32[dst + 4] = t0:32
			t0 = mem64[vz + ia * 8]
			t0 = f64_to_f32(t0)
			mem32[dst + 8] = t0:32
			movi @t0:32, F32_ONE
			mem32[dst + 12] = t0:32

			// Vertex B
			t0 = mem64[vx + ib * 8]
			t0 = f64_to_f32(t0)
			mem32[dst + 48] = t0:32
			t0 = mem64[vy + ib * 8]
			t0 = f64_to_f32(t0)
			mem32[dst + 52] = t0:32
			t0 = mem64[vz + ib * 8]
			t0 = f64_to_f32(t0)
			mem32[dst + 56] = t0:32
			movi @t0:32, F32_ONE
			mem32[dst + 60] = t0:32
		end
		ret
	end

// ---- _pack_mesh_geom(mp: arg0, tri_vb: arg1, edge_vb: arg2, norms: arg3, ht: arg4, ht_cap: arg5) ----
// Packs all triangles (3*48B each) and optionally sharp dihedral/boundary edges (2*48B each).
// Returns (ret0 = tri_verts_written, ret1 = edge_verts_written).
align 4
_pack_mesh_geom:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		let mp @ abi.s0, ti @ abi.s1, dst @ abi.s2, edge_cnt @ abi.s3, ht_mask @ abi.s4
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tri_vb: u64, edge_vb: u64, norms: u64, ht: u64, ht_cap: u64, tc: u64, vc: u64, tris_ok: u64, vx: u64, vy: u64, vz: u64, i0_p: u64, i1_p: u64, i2_p: u64, cr_f32: u32, cg_f32: u32, cb_f32: u32, _p0: u32, p0x: u64, p0y: u64, p0z: u64, p1x: u64, p1y: u64, p1z: u64, p2x: u64, p2y: u64, p2z: u64, e1x: u64, e1y: u64, e1z: u64, e2x: u64, e2y: u64, e2z: u64, nx: u64, ny: u64, nz: u64, ei: u64, va: u64, vb: u64), align 16
			mp := a0
			mem64[stack + frame.tri_vb] = a1
			mem64[stack + frame.edge_vb] = a2
			mem64[stack + frame.norms] = a3
			mem64[stack + frame.ht] = a4
			mem64[stack + frame.ht_cap] = a5
			edge_cnt = 0
			t0 = 0
			mem64[stack + frame.tris_ok] = t0

			t0:32 = mem32[mp + abi0.EditMesh.tri_count]
			mem64[stack + frame.tc] = t0
			if t0 == 0 then
				r0 = 0
				r1 = 0
				goto .done
			end
			t0:32 = mem32[mp + abi0.EditMesh.vert_count]
			mem64[stack + frame.vc] = t0
			if t0 == 0 then
				r0 = 0
				r1 = 0
				goto .done
			end

			t0 = mem64[mp + abi0.EditMesh.verts_x]
			mem64[stack + frame.vx] = t0
			if t0 == 0 then
				r0 = 0
				r1 = 0
				goto .done
			end
			t0 = mem64[mp + abi0.EditMesh.verts_y]
			mem64[stack + frame.vy] = t0
			if t0 == 0 then
				r0 = 0
				r1 = 0
				goto .done
			end
			t0 = mem64[mp + abi0.EditMesh.verts_z]
			mem64[stack + frame.vz] = t0
			if t0 == 0 then
				r0 = 0
				r1 = 0
				goto .done
			end
			t0 = mem64[mp + abi0.EditMesh.tris_i0]
			mem64[stack + frame.i0_p] = t0
			if t0 == 0 then
				r0 = 0
				r1 = 0
				goto .done
			end
			t0 = mem64[mp + abi0.EditMesh.tris_i1]
			mem64[stack + frame.i1_p] = t0
			if t0 == 0 then
				r0 = 0
				r1 = 0
				goto .done
			end
			t0 = mem64[mp + abi0.EditMesh.tris_i2]
			mem64[stack + frame.i2_p] = t0
			if t0 == 0 then
				r0 = 0
				r1 = 0
				goto .done
			end

			// Unpack mat_rgba (R=bits 0..7, G=8..15, B=16..23) -> f32 in [0, 1]
			t0:32 = mem32[mp + abi0.EditMesh.mat_rgba]
			if t0:32 == 0 then
				movi @t0:32, DEFAULT_MAT_RGBA
			end
			movi @a3, F64_255
			t1 = t0
			t1 &= 255
			t1 = i64_to_f64(t1)
			t1 = f64_div(t1, a3)
			t1 = f64_to_f32(t1)
			mem32[stack + frame.cr_f32] = t1:32
			t1 = t0
			t1 >>= 8
			t1 &= 255
			t1 = i64_to_f64(t1)
			t1 = f64_div(t1, a3)
			t1 = f64_to_f32(t1)
			mem32[stack + frame.cg_f32] = t1:32
			t1 = t0
			t1 >>= 16
			t1 &= 255
			t1 = i64_to_f64(t1)
			t1 = f64_div(t1, a3)
			t1 = f64_to_f32(t1)
			mem32[stack + frame.cb_f32] = t1:32

			// Zero edge hash table if edge extraction enabled
			a0 = mem64[stack + frame.edge_vb]
			a1 = mem64[stack + frame.ht_cap]
			if a0 ~= 0 then
				if a1 ~= 0 then
					a0 = mem64[stack + frame.ht]
					a1 <<= 4 // * EdgeSlot.SIZE (16)
					invoke mem.zero
				end
			end

			dst = mem64[stack + frame.tri_vb]
			ti = 0
			.tri_lp:
			t0 = mem64[stack + frame.tc]
			if ti >=u t0 then
				goto .tri_done
			end
			// Load 3 vertex indices and guard against OOB indices in malformed meshes
			t0 = mem64[stack + frame.i0_p]
			a0:32 = mem32[t0 + ti * 4]
			t0 = mem64[stack + frame.i1_p]
			a1:32 = mem32[t0 + ti * 4]
			t0 = mem64[stack + frame.i2_p]
			a2:32 = mem32[t0 + ti * 4]
			t1 = mem64[stack + frame.vc]
			if a0 >=u t1 then
				goto .tri_next
			end
			if a1 >=u t1 then
				goto .tri_next
			end
			if a2 >=u t1 then
				goto .tri_next
			end
			t0 = mem64[stack + frame.tris_ok]
			t0 += 1
			mem64[stack + frame.tris_ok] = t0

			// Load p0, p1, p2 (f64)
			t0 = mem64[stack + frame.vx]
			t1 = mem64[t0 + a0 * 8]
			mem64[stack + frame.p0x] = t1
			t1 = mem64[t0 + a1 * 8]
			mem64[stack + frame.p1x] = t1
			t1 = mem64[t0 + a2 * 8]
			mem64[stack + frame.p2x] = t1

			t0 = mem64[stack + frame.vy]
			t1 = mem64[t0 + a0 * 8]
			mem64[stack + frame.p0y] = t1
			t1 = mem64[t0 + a1 * 8]
			mem64[stack + frame.p1y] = t1
			t1 = mem64[t0 + a2 * 8]
			mem64[stack + frame.p2y] = t1

			t0 = mem64[stack + frame.vz]
			t1 = mem64[t0 + a0 * 8]
			mem64[stack + frame.p0z] = t1
			t1 = mem64[t0 + a1 * 8]
			mem64[stack + frame.p1z] = t1
			t1 = mem64[t0 + a2 * 8]
			mem64[stack + frame.p2z] = t1

			// e1 = p1 - p0, e2 = p2 - p0
			t0 = mem64[stack + frame.p1x]
			t1 = mem64[stack + frame.p0x]
			t0 = f64_sub(t0, t1)
			mem64[stack + frame.e1x] = t0
			t0 = mem64[stack + frame.p1y]
			t1 = mem64[stack + frame.p0y]
			t0 = f64_sub(t0, t1)
			mem64[stack + frame.e1y] = t0
			t0 = mem64[stack + frame.p1z]
			t1 = mem64[stack + frame.p0z]
			t0 = f64_sub(t0, t1)
			mem64[stack + frame.e1z] = t0

			t0 = mem64[stack + frame.p2x]
			t1 = mem64[stack + frame.p0x]
			t0 = f64_sub(t0, t1)
			mem64[stack + frame.e2x] = t0
			t0 = mem64[stack + frame.p2y]
			t1 = mem64[stack + frame.p0y]
			t0 = f64_sub(t0, t1)
			mem64[stack + frame.e2y] = t0
			t0 = mem64[stack + frame.p2z]
			t1 = mem64[stack + frame.p0z]
			t0 = f64_sub(t0, t1)
			mem64[stack + frame.e2z] = t0

			// N = e1 x e2
			t0 = mem64[stack + frame.e1y]
			t1 = mem64[stack + frame.e2z]
			a0 = f64_mul(t0, t1)
			t0 = mem64[stack + frame.e1z]
			t1 = mem64[stack + frame.e2y]
			t0 = f64_mul(t0, t1)
			a0 = f64_sub(a0, t0) // nx

			t0 = mem64[stack + frame.e1z]
			t1 = mem64[stack + frame.e2x]
			a1 = f64_mul(t0, t1)
			t0 = mem64[stack + frame.e1x]
			t1 = mem64[stack + frame.e2z]
			t0 = f64_mul(t0, t1)
			a1 = f64_sub(a1, t0) // ny

			t0 = mem64[stack + frame.e1x]
			t1 = mem64[stack + frame.e2y]
			a2 = f64_mul(t0, t1)
			t0 = mem64[stack + frame.e1y]
			t1 = mem64[stack + frame.e2x]
			t0 = f64_mul(t0, t1)
			a2 = f64_sub(a2, t0) // nz

			// Normalize N
			t0 = f64_mul(a0, a0)
			t1 = f64_mul(a1, a1)
			t0 = f64_add(t0, t1)
			t1 = f64_mul(a2, a2)
			t0 = f64_add(t0, t1)
			t0 = f64_sqrt(t0)
			movi @t1, F64_EPS
			a3 = f64_sub(t0, t1)
			if a3 <s 0 then
				movi @a0, F64_ZERO
				movi @a1, F64_ZERO
				movi @a2, F64_ONE
			else
				a0 = f64_div(a0, t0)
				a1 = f64_div(a1, t0)
				a2 = f64_div(a2, t0)
			end
			mem64[stack + frame.nx] = a0
			mem64[stack + frame.ny] = a1
			mem64[stack + frame.nz] = a2

			// Store unit normal into scratch_norms[ti * 24]
			t0 = mem64[stack + frame.norms]
			if t0 ~= 0 then
				t1 = ti
				a3 = 24
				t1 *= a3
				t0 += t1
				mem64[t0 + 0] = a0
				mem64[t0 + 8] = a1
				mem64[t0 + 16] = a2
			end

			// Pack f32 normal & color
			a0 = f64_to_f32(a0)
			a1 = f64_to_f32(a1)
			a2 = f64_to_f32(a2)
			movi @a3:32, F32_ONE

			// Vertex 0 (+0..47)
			t0 = mem64[stack + frame.p0x]
			t0 = f64_to_f32(t0)
			mem32[dst + 0] = t0:32
			t0 = mem64[stack + frame.p0y]
			t0 = f64_to_f32(t0)
			mem32[dst + 4] = t0:32
			t0 = mem64[stack + frame.p0z]
			t0 = f64_to_f32(t0)
			mem32[dst + 8] = t0:32
			mem32[dst + 12] = a3:32
			mem32[dst + 16] = a0:32
			mem32[dst + 20] = a1:32
			mem32[dst + 24] = a2:32
			mem32[dst + 28] = a3:32
			t0:32 = mem32[stack + frame.cr_f32]
			mem32[dst + 32] = t0:32
			t0:32 = mem32[stack + frame.cg_f32]
			mem32[dst + 36] = t0:32
			t0:32 = mem32[stack + frame.cb_f32]
			mem32[dst + 40] = t0:32
			mem32[dst + 44] = a3:32

			// Vertex 1 (+48..95)
			t0 = mem64[stack + frame.p1x]
			t0 = f64_to_f32(t0)
			mem32[dst + 48] = t0:32
			t0 = mem64[stack + frame.p1y]
			t0 = f64_to_f32(t0)
			mem32[dst + 52] = t0:32
			t0 = mem64[stack + frame.p1z]
			t0 = f64_to_f32(t0)
			mem32[dst + 56] = t0:32
			mem32[dst + 60] = a3:32
			mem32[dst + 64] = a0:32
			mem32[dst + 68] = a1:32
			mem32[dst + 72] = a2:32
			mem32[dst + 76] = a3:32
			t0:32 = mem32[stack + frame.cr_f32]
			mem32[dst + 80] = t0:32
			t0:32 = mem32[stack + frame.cg_f32]
			mem32[dst + 84] = t0:32
			t0:32 = mem32[stack + frame.cb_f32]
			mem32[dst + 88] = t0:32
			mem32[dst + 92] = a3:32

			// Vertex 2 (+96..143)
			t0 = mem64[stack + frame.p2x]
			t0 = f64_to_f32(t0)
			mem32[dst + 96] = t0:32
			t0 = mem64[stack + frame.p2y]
			t0 = f64_to_f32(t0)
			mem32[dst + 100] = t0:32
			t0 = mem64[stack + frame.p2z]
			t0 = f64_to_f32(t0)
			mem32[dst + 104] = t0:32
			mem32[dst + 108] = a3:32
			mem32[dst + 112] = a0:32
			mem32[dst + 116] = a1:32
			mem32[dst + 120] = a2:32
			mem32[dst + 124] = a3:32
			t0:32 = mem32[stack + frame.cr_f32]
			mem32[dst + 128] = t0:32
			t0:32 = mem32[stack + frame.cg_f32]
			mem32[dst + 132] = t0:32
			t0:32 = mem32[stack + frame.cb_f32]
			mem32[dst + 136] = t0:32
			mem32[dst + 140] = a3:32

			dst += 144

			// Insert 3 edges into hash table if edge extraction enabled
			t0 = mem64[stack + frame.edge_vb]
			if t0 ~= 0 then
				ht_mask = mem64[stack + frame.ht_cap]
				if ht_mask ~= 0 then
					ht_mask -= 1
					t0 = 0
					mem64[stack + frame.ei] = t0
					.ei_lp:
					t0 = mem64[stack + frame.ei]
					if t0 >=u 3 then
						goto .ei_done
					end
					if t0 == 0 then
						t1 = mem64[stack + frame.i0_p]
						a0:32 = mem32[t1 + ti * 4]
						t1 = mem64[stack + frame.i1_p]
						a1:32 = mem32[t1 + ti * 4]
					elseif t0 == 1 then
						t1 = mem64[stack + frame.i1_p]
						a0:32 = mem32[t1 + ti * 4]
						t1 = mem64[stack + frame.i2_p]
						a1:32 = mem32[t1 + ti * 4]
					else
						t1 = mem64[stack + frame.i2_p]
						a0:32 = mem32[t1 + ti * 4]
						t1 = mem64[stack + frame.i0_p]
						a1:32 = mem32[t1 + ti * 4]
					end
					if a0 >u a1 then
						t0 = a0
						a0 = a1
						a1 = t0
					end
					mem64[stack + frame.va] = a0
					mem64[stack + frame.vb] = a1

					// Canonical non-zero key = ((va+1) << 32) | (vb+1)
					a2 = a0
					a2 += 1
					a2 <<= 32
					t0 = a1
					t0 += 1
					a2 |= t0

					// Hash probe
					movi @t0, 0x9E3779B97F4A7C15
					a3 = a2
					a3 *= t0
					a3 >>= 32
					a3 &= ht_mask

					.probe:
					t0 = a3
					t0 <<= 4
					t1 = mem64[stack + frame.ht]
					t0 += t1
					t1 = mem64[t0 + EdgeSlot.key]
					if t1 == 0 then
						mem64[t0 + EdgeSlot.key] = a2
						mem32[t0 + EdgeSlot.tri_idx] = ti:32
						t1 = 1
						mem32[t0 + EdgeSlot.count] = t1:32
						goto .edge_next
					elseif t1 == a2 then
						t1:32 = mem32[t0 + EdgeSlot.count]
						if t1:32 >=u 4 then
							// Already emitted as sharp or non-manifold
							goto .edge_next
						end
						t1 += 1
						mem32[t0 + EdgeSlot.count] = t1:32
						if t1 == 2 then
							// Compare dihedral angle: dot(N[ti], N[slot.tri_idx]) < cos(22 deg)
							a0:32 = mem32[t0 + EdgeSlot.tri_idx]
							t0 = 24
							a0 *= t0
							a1 = mem64[stack + frame.norms]
							a0 += a1
							t0 = mem64[a0 + 0]
							t1 = mem64[stack + frame.nx]
							a1 = f64_mul(t0, t1)
							t0 = mem64[a0 + 8]
							t1 = mem64[stack + frame.ny]
							t0 = f64_mul(t0, t1)
							a1 = f64_add(a1, t0)
							t0 = mem64[a0 + 16]
							t1 = mem64[stack + frame.nz]
							t0 = f64_mul(t0, t1)
							a1 = f64_add(a1, t0)
							movi @t0, F64_COS_22
							t1 = f64_sub(a1, t0)
							if t1 <s 0 then
								// Mark count=4 (emitted) before calling _emit_edge_pair
								t0 = a3
								t0 <<= 4
								t1 = mem64[stack + frame.ht]
								t0 += t1
								t1 = 4
								mem32[t0 + EdgeSlot.count] = t1:32
								a0 := mp
								a1 = edge_cnt
								t0 = 96
								a1 *= t0
								t0 = mem64[stack + frame.edge_vb]
								a1 += t0
								a2 = mem64[stack + frame.va]
								a3 = mem64[stack + frame.vb]
								invoke _emit_edge_pair
								edge_cnt += 1
							end
						elseif t1 == 3 then
							// Smooth 2-face edge became non-manifold: mark emitted (4) & emit once
							t1 = 4
							mem32[t0 + EdgeSlot.count] = t1:32
							a0 := mp
							a1 = edge_cnt
							t0 = 96
							a1 *= t0
							t0 = mem64[stack + frame.edge_vb]
							a1 += t0
							a2 = mem64[stack + frame.va]
							a3 = mem64[stack + frame.vb]
							invoke _emit_edge_pair
							edge_cnt += 1
						end
						goto .edge_next
					end
					a3 += 1
					a3 &= ht_mask
					goto .probe

					.edge_next:
					t0 = mem64[stack + frame.ei]
					t0 += 1
					mem64[stack + frame.ei] = t0
					goto .ei_lp
					.ei_done:
				end
			end

			.tri_next:
			ti += 1
			goto .tri_lp
			.tri_done:

			// Emit boundary edges (slot.count == 1)
			t0 = mem64[stack + frame.edge_vb]
			if t0 ~= 0 then
				a3 = mem64[stack + frame.ht_cap]
				ti = 0
				while ti <u a3 do
					t0 = ti
					t0 <<= 4
					t1 = mem64[stack + frame.ht]
					t0 += t1
					t1 = mem64[t0 + EdgeSlot.key]
					if t1 ~= 0 then
						a0:32 = mem32[t0 + EdgeSlot.count]
						if a0:32 == 1 then
							// Decode va = (key >> 32) - 1, vb = (key & 0xFFFFFFFF) - 1
							a2 = t1
							a2 >>= 32
							a2 -= 1
							movi @a0, 0xFFFFFFFF
							t1 &= a0
							t1 -= 1
							a0 := mp
							a1 = edge_cnt
							t0 = 96
							a1 *= t0
							a3 = mem64[stack + frame.edge_vb]
							a1 += a3
							a3 := t1
							invoke _emit_edge_pair
							edge_cnt += 1
							a3 = mem64[stack + frame.ht_cap]
						end
					end
					ti += 1
				end
			end

			r0 = mem64[stack + frame.tris_ok]
			t0 = 3
			r0 *= t0
			r1 = edge_cnt
			r1 <<= 1
			.done:
		end
		ret
	end

// ---- render_meshes(meshes_arr: arg0, mesh_count: arg1, cfg: arg2, out: arg3) -> ret0=REGI_OK|-err ----
align 4
render_meshes:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		let dev @ abi.s0, out_p @ abi.s1, tmp_base @ abi.s2, mi @ abi.s3, err @ abi.s4
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(meshes: u64, mcnt: u64, cfg: u64, w: u64, h: u64, flags: u64, bg: u64, tot_tris: u64, max_mt: u64, tot_edges: u64, ht_cap: u64, tmp_len: u64, out_base: u64, out_len: u64, rgba_off: u64, pick_off: u64, scr_off: u64, scr_cap: u64, png_off: u64, png_cap: u64, ranges_p: u64, norms_p: u64, ht_p: u64, dev_open: u64, has_tri_buf: u64, has_edge_buf: u64, has_tex_c: u64, has_tex_p: u64, has_tex_d: u64, has_p_clay: u64, has_p_edge: u64, push_buf: u32[20], d: bt.Device, dd: bt.DeviceDesc, bd: bt.BufferDesc, td: bt.TextureDesc, gd: bt.GfxDesc, pass: bt.Pass, dr: bt.Draw, cmd: bt.Cmd, fence: bt.Fence, tri_buf: bt.Buffer, edge_buf: bt.Buffer, tex_c: bt.Texture, tex_p: bt.Texture, tex_d: bt.Texture, p_clay: bt.Handle, p_edge: bt.Handle, b_vs: bt.ProgramEntry[2], b_clay: bt.ProgramEntry[2], b_edge: bt.ProgramEntry[2], ed: u8[80], out_n: u64), align 16
			if a3 == 0 then
				r0 = abi0.REGI_ERR_INVAL
				goto .ret_direct
			end
			mem64[stack + frame.meshes] = a0
			mem64[stack + frame.mcnt] = a1
			mem64[stack + frame.cfg] = a2
			out_p := a3

			// Always zero caller output struct before any early error return
			a0 := out_p
			a1 = BifrostStudioOut.SIZE
			invoke mem.zero

			a2 = mem64[stack + frame.cfg]
			if a2 == 0 then
				r0 = abi0.REGI_ERR_INVAL
				goto .ret_direct
			end

			tmp_base = 0
			t0 = 0
			mem64[stack + frame.tmp_len] = t0
			mem64[stack + frame.out_base] = t0
			mem64[stack + frame.out_len] = t0
			mem64[stack + frame.dev_open] = t0
			mem64[stack + frame.has_tri_buf] = t0
			mem64[stack + frame.has_edge_buf] = t0
			mem64[stack + frame.has_tex_c] = t0
			mem64[stack + frame.has_tex_p] = t0
			mem64[stack + frame.has_tex_d] = t0
			mem64[stack + frame.has_p_clay] = t0
			mem64[stack + frame.has_p_edge] = t0
			mem64[stack + frame.tot_edges] = t0
			err = abi0.REGI_OK

			// Validate dimensions (1..cpu_drv.MAX_TEX_DIM prevents u64 overflow in output sizing)
			t0:32 = mem32[a2 + BifrostStudioCfg.width]
			t1:32 = mem32[a2 + BifrostStudioCfg.height]
			if t0 == 0 then
				err = abi0.REGI_ERR_INVAL
				goto .cleanup
			end
			if t1 == 0 then
				err = abi0.REGI_ERR_INVAL
				goto .cleanup
			end
			movi @a0, cpu_drv.MAX_TEX_DIM
			if t0 >u a0 then
				err = abi0.REGI_ERR_INVAL
				goto .cleanup
			end
			if t1 >u a0 then
				err = abi0.REGI_ERR_INVAL
				goto .cleanup
			end
			mem64[stack + frame.w] = t0
			mem64[stack + frame.h] = t1

			t0 = mem64[stack + frame.mcnt]
			movi @a0, MAX_STUDIO_MESHES
			if t0 >u a0 then
				err = abi0.REGI_ERR_INVAL
				goto .cleanup
			end
			if t0 ~= 0 then
				t1 = mem64[stack + frame.meshes]
				if t1 == 0 then
					err = abi0.REGI_ERR_INVAL
					goto .cleanup
				end
			end

			t0:32 = mem32[a2 + BifrostStudioCfg.flags]
			mem64[stack + frame.flags] = t0
			t0:32 = mem32[a2 + BifrostStudioCfg.bg_rgba]
			if t0:32 == 0 then
				movi @t0:32, DEFAULT_BG_RGBA
			end
			mem64[stack + frame.bg] = t0

			// Pass 1: Scene AABB + Isometric 3/4 Orthographic MVP into push_buf[0..15]
			a0 = mem64[stack + frame.meshes]
			a1 = mem64[stack + frame.mcnt]
			a2 = mem64[stack + frame.w]
			a3 = mem64[stack + frame.h]
			addr_stack @a4, frame.push_buf
			invoke _compute_scene_aabb_mvp
			mem64[stack + frame.tot_tris] = r0
			mem64[stack + frame.max_mt] = r1

			// Guard u32 Draw.count (tot_tris * 3) and u64 buffer/hash sizing against overflow
			movi @t0, MAX_STUDIO_TRIS
			if r0 >u t0 then
				err = abi0.REGI_ERR_INVAL
				goto .cleanup
			end
			movi @t0, MAX_STUDIO_MESH_TRIS
			if r1 >u t0 then
				err = abi0.REGI_ERR_INVAL
				goto .cleanup
			end

			// Compute power-of-2 hash table capacity >= max_mt * 6 (min 64)
			t0 = r1
			t1 = 6
			t0 *= t1
			t1 = 64
			while t1 <u t0 do
				t1 <<= 1
			end
			mem64[stack + frame.ht_cap] = t1

			// Allocate caller-owned output mmap: rgba + pick + png_scratch + png_out
			t0 = mem64[stack + frame.w]
			t1 = mem64[stack + frame.h]
			a0 = t0
			a0 *= t1
			a0 <<= 2 // w * h * 4
			a0 += 63
			a0 &= -64
			t0 = 0
			mem64[stack + frame.rgba_off] = t0
			mem64[stack + frame.pick_off] = a0
			a1 = a0
			a1 <<= 1
			mem64[stack + frame.scr_off] = a1

			// png_scratch = (w*4 + 1) * h + 65536
			t0 = mem64[stack + frame.w]
			t0 <<= 2
			t0 += 1
			t1 = mem64[stack + frame.h]
			t0 *= t1
			movi @t1, 65536
			t0 += t1
			t0 += 63
			t0 &= -64
			mem64[stack + frame.scr_cap] = t0
			a1 += t0
			mem64[stack + frame.png_off] = a1

			// png_cap = w*h*4 + h*16 + 65536
			t0 = mem64[stack + frame.h]
			t0 <<= 4
			a0 += t0
			movi @t1, 65536
			a0 += t1
			mem64[stack + frame.png_cap] = a0
			a1 += a0
			a1 += 4095
			a1 &= -4096
			mem64[stack + frame.out_len] = a1
			a0 := a1
			invoke vm.alloc_rw
			if r0 == 0 then
				err = abi0.REGI_ERR_OOM
				goto .cleanup
			end
			mem64[stack + frame.out_base] = r0

			// Allocate temporary workspace mmap: dev_arena(64K) + mesh_ranges + norms + edge_ht
			movi @a0, DEV_ARENA_BYTES
			t0 = mem64[stack + frame.mcnt]
			t0 <<= 4 // * MeshRange.SIZE (16)
			t0 += 63
			t0 &= -64
			a0 += t0
			t1 = mem64[stack + frame.max_mt]
			t0 = 24
			t1 *= t0
			t1 += 63
			t1 &= -64
			a0 += t1
			t1 = mem64[stack + frame.ht_cap]
			t1 <<= 4 // * EdgeSlot.SIZE (16)
			t1 += 63
			t1 &= -64
			a0 += t1
			a0 += 4095
			a0 &= -4096
			mem64[stack + frame.tmp_len] = a0
			invoke vm.alloc_rw
			if r0 == 0 then
				err = abi0.REGI_ERR_OOM
				goto .cleanup
			end
			tmp_base := r0

			// Carve temporary workspace pointers
			t0 := tmp_base
			movi @t1, DEV_ARENA_BYTES
			t0 += t1
			mem64[stack + frame.ranges_p] = t0
			t1 = mem64[stack + frame.mcnt]
			t1 <<= 4
			t1 += 63
			t1 &= -64
			t0 += t1
			mem64[stack + frame.norms_p] = t0
			t1 = mem64[stack + frame.max_mt]
			a0 = 24
			t1 *= a0
			t1 += 63
			t1 &= -64
			t0 += t1
			mem64[stack + frame.ht_p] = t0

			// Open Bifrost driver_cpu directly (zero hardware driver bloat)
			a0 := tmp_base
			invoke cpu_drv.get_ops

			addr_stack @a0, frame.dd
			a1 = bt.DeviceDesc.SIZE
			invoke bcore._zero
			addr_stack @a1, frame.dd
			t0:32 = bt.BackendKind.CPU
			mem32[a1 + bt.DeviceDesc.kind] = t0:32
			t0 := tmp_base
			t0 += DEV_OPS_BYTES
			mem64[a1 + bt.DeviceDesc.mem] = t0
			movi @t0, DEV_ARENA_BYTES - DEV_OPS_BYTES
			mem64[a1 + bt.DeviceDesc.mem_bytes] = t0
			t0:32 = bt.DeviceFlags.REQUIRE_GFX | bt.DeviceFlags.REQUIRE_MRT
			t1 = mem64[stack + frame.flags]
			t1 &= STUDIO_FLAG_DETERMINISTIC
			if t1 ~= 0 then
				t0:32 |= bt.DeviceFlags.DETERMINISTIC
			end
			mem32[a1 + bt.DeviceDesc.flags] = t0:32
			a2 = mem64[stack + frame.cfg]
			t0:32 = mem32[a2 + BifrostStudioCfg.max_workers]
			mem32[a1 + bt.DeviceDesc.max_workers] = t0:32

			addr_stack @a0, frame.d
			dev := a0
			a2 := tmp_base
			invoke bf.open_ops
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_IO
				goto .cleanup
			end
			t0 = 1
			mem64[stack + frame.dev_open] = t0

			// Allocate Bifrost vertex buffers (zero fixed cap) if tot_tris > 0
			t0 = mem64[stack + frame.tot_tris]
			if t0 ~= 0 then
				addr_stack @a0, frame.bd
				a1 = bt.BufferDesc.SIZE
				invoke bcore._zero
				t0 = mem64[stack + frame.tot_tris]
				t1 = 144 // 3 * 48B
				t0 *= t1
				mem64[stack + frame.bd + bt.BufferDesc.size] = t0
				t0:32 = bt.Mem.UPLOAD
				mem32[stack + frame.bd + bt.BufferDesc.mem] = t0:32
				t0:32 = 64
				mem32[stack + frame.bd + bt.BufferDesc.align] = t0:32
				a0 := dev
				addr_stack @a1, frame.bd
				addr_stack @a2, frame.tri_buf
				invoke bf.new_buffer
				if r0 ~= bt.Status.OK then
					err = abi0.REGI_ERR_OOM
					goto .cleanup
				end
				t0 = 1
				mem64[stack + frame.has_tri_buf] = t0

				t0 = mem64[stack + frame.flags]
				t0 &= STUDIO_FLAG_DRAW_EDGES
				if t0 ~= 0 then
					t0 = mem64[stack + frame.tot_tris]
					movi @t1, 288 // <= 3 edges * 2 verts * 48B
					t0 *= t1
					mem64[stack + frame.bd + bt.BufferDesc.size] = t0
					a0 := dev
					addr_stack @a1, frame.bd
					addr_stack @a2, frame.edge_buf
					invoke bf.new_buffer
					if r0 ~= bt.Status.OK then
						err = abi0.REGI_ERR_OOM
						goto .cleanup
					end
					t0 = 1
					mem64[stack + frame.has_edge_buf] = t0
				end
			end

			// Pack all meshes into tri_buf (and edge_buf if enabled), recording per-mesh ranges
			a4 = 0 // running tri_v_cursor
			a5 = 0 // running edge_v_cursor
			mi = 0
			.pack_lp:
			t0 = mem64[stack + frame.mcnt]
			if mi >=u t0 then
				goto .pack_done
			end
			// Save cursors into ranges[mi]
			t0 = mi
			t0 <<= 4
			t1 = mem64[stack + frame.ranges_p]
			t0 += t1
			mem32[t0 + MeshRange.tri_v_start] = a4:32
			mem32[t0 + MeshRange.edge_v_start] = a5:32
			t1 = 0
			mem32[t0 + MeshRange.tri_v_count] = t1:32
			mem32[t0 + MeshRange.edge_v_count] = t1:32

			t0 = mem64[stack + frame.meshes]
			a0 = mem64[t0 + mi * 8]
			if a0 ~= 0 then
				t1:32 = mem32[a0 + abi0.EditMesh.tri_count]
				if t1 ~= 0 then
					// tri_vb_dst = tri_buf.cpu_va + tri_v_start * 48
					a1 = a4
					t1 = 48
					a1 *= t1
					t0 = mem64[stack + frame.tri_buf + bt.Buffer.cpu_va]
					a1 += t0
					// edge_vb_dst = edge_buf.cpu_va + edge_v_start * 48 (or 0)
					t0 = mem64[stack + frame.has_edge_buf]
					if t0 ~= 0 then
						a2 = a5
						t1 = 48
						a2 *= t1
						t0 = mem64[stack + frame.edge_buf + bt.Buffer.cpu_va]
						a2 += t0
					else
						a2 = 0
					end
					a3 = mem64[stack + frame.norms_p]
					a4 = mem64[stack + frame.ht_p]
					a5 = mem64[stack + frame.ht_cap]
					invoke _pack_mesh_geom

					t0 = mi
					t0 <<= 4
					t1 = mem64[stack + frame.ranges_p]
					t0 += t1
					mem32[t0 + MeshRange.tri_v_count] = r0:32
					mem32[t0 + MeshRange.edge_v_count] = r1:32
					a4:32 = mem32[t0 + MeshRange.tri_v_start]
					a4 += r0
					a5:32 = mem32[t0 + MeshRange.edge_v_start]
					a5 += r1
				end
			end
			mi += 1
			goto .pack_lp
			.pack_done:
			t0 = a5
			t0 >>= 1
			mem64[stack + frame.tot_edges] = t0

			// Create render targets: RGBA8 color (MRT0), R32U pick (MRT1), D32F depth
			addr_stack @a0, frame.td
			a1 = bt.TextureDesc.SIZE
			invoke bcore._zero
			addr_stack @a1, frame.td
			t0 = mem64[stack + frame.w]
			mem32[a1 + bt.TextureDesc.width] = t0:32
			t0 = mem64[stack + frame.h]
			mem32[a1 + bt.TextureDesc.height] = t0:32
			t0:32 = 1
			mem32[a1 + bt.TextureDesc.mip_levels] = t0:32
			t0:32 = bt.Format.RGBA8
			mem32[a1 + bt.TextureDesc.format] = t0:32
			t0:32 = bt.Mem.UPLOAD | bt.Mem.READBACK
			mem32[a1 + bt.TextureDesc.mem] = t0:32
			a0 := dev
			addr_stack @a2, frame.tex_c
			invoke bf.new_texture
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_OOM
				goto .cleanup
			end
			t0 = 1
			mem64[stack + frame.has_tex_c] = t0

			addr_stack @a1, frame.td
			t0:32 = bt.Format.R32U
			mem32[a1 + bt.TextureDesc.format] = t0:32
			a0 := dev
			addr_stack @a2, frame.tex_p
			invoke bf.new_texture
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_OOM
				goto .cleanup
			end
			t0 = 1
			mem64[stack + frame.has_tex_p] = t0

			addr_stack @a1, frame.td
			t0:32 = bt.Format.D32F
			mem32[a1 + bt.TextureDesc.format] = t0:32
			a0 := dev
			addr_stack @a2, frame.tex_d
			invoke bf.new_texture
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_OOM
				goto .cleanup
			end
			t0 = 1
			mem64[stack + frame.has_tex_d] = t0

			// Populate ProgramKind.BUNDLE tables (AOT CPU SIMD + portable SHADER_IR)
			addr_stack @a0, frame.b_vs
			a1 = HOST_AOT_ISA
			a2 = bt.ProgramKind.NATIVE
			addr @a3, sh_cad_vs_aot
			movi @a4, sh_cad_vs_aot_end - sh_cad_vs_aot
			invoke _set_bundle_entry
			addr_stack @a0, frame.b_vs + bt.ProgramEntry.SIZE
			a1 = bt.IsaId.SHADER_IR
			a2 = bt.ProgramKind.SHADER_IR
			addr @a3, sh_cad_vs_ir
			movi @a4, sh_cad_vs_ir_end - sh_cad_vs_ir
			invoke _set_bundle_entry

			addr_stack @a0, frame.b_clay
			a1 = HOST_AOT_ISA
			a2 = bt.ProgramKind.NATIVE
			addr @a3, sh_cad_clay_fs_aot
			movi @a4, sh_cad_clay_fs_aot_end - sh_cad_clay_fs_aot
			invoke _set_bundle_entry
			addr_stack @a0, frame.b_clay + bt.ProgramEntry.SIZE
			a1 = bt.IsaId.SHADER_IR
			a2 = bt.ProgramKind.SHADER_IR
			addr @a3, sh_cad_clay_fs_ir
			movi @a4, sh_cad_clay_fs_ir_end - sh_cad_clay_fs_ir
			invoke _set_bundle_entry

			addr_stack @a0, frame.b_edge
			a1 = HOST_AOT_ISA
			a2 = bt.ProgramKind.NATIVE
			addr @a3, sh_cad_edge_fs_aot
			movi @a4, sh_cad_edge_fs_aot_end - sh_cad_edge_fs_aot
			invoke _set_bundle_entry
			addr_stack @a0, frame.b_edge + bt.ProgramEntry.SIZE
			a1 = bt.IsaId.SHADER_IR
			a2 = bt.ProgramKind.SHADER_IR
			addr @a3, sh_cad_edge_fs_ir
			movi @a4, sh_cad_edge_fs_ir_end - sh_cad_edge_fs_ir
			invoke _set_bundle_entry

			// Create shaded TRIANGLES pipeline (dual-MRT RGBA8 + R32U, D32F, polygon depth bias)
			addr_stack @a0, frame.gd
			a1 = bt.GfxDesc.SIZE
			invoke bcore._zero
			addr_stack @a1, frame.gd
			t0:32 = bt.ProgramKind.BUNDLE
			mem32[a1 + bt.GfxDesc.vs + bt.Program.kind] = t0:32
			addr_stack @t0, frame.b_vs
			mem64[a1 + bt.GfxDesc.vs + bt.Program.code_ptr] = t0
			t0 = 2
			mem64[a1 + bt.GfxDesc.vs + bt.Program.code_bytes] = t0
			t0:32 = bt.ProgramKind.BUNDLE
			mem32[a1 + bt.GfxDesc.fs + bt.Program.kind] = t0:32
			addr_stack @t0, frame.b_clay
			mem64[a1 + bt.GfxDesc.fs + bt.Program.code_ptr] = t0
			t0 = 2
			mem64[a1 + bt.GfxDesc.fs + bt.Program.code_bytes] = t0
			t0:32 = bt.Format.RGBA8
			mem32[a1 + bt.GfxDesc.color_fmt + 0] = t0:32
			t0:32 = bt.Format.R32U
			mem32[a1 + bt.GfxDesc.color_fmt + 4] = t0:32
			t0:32 = 2
			mem32[a1 + bt.GfxDesc.color_count] = t0:32
			t0:32 = bt.Format.D32F
			mem32[a1 + bt.GfxDesc.depth_fmt] = t0:32
			t0:32 = bt.Topology.TRIANGLES
			mem32[a1 + bt.GfxDesc.topology] = t0:32
			t0:32 = bt.Cull.NONE
			mem32[a1 + bt.GfxDesc.cull] = t0:32
			t0:32 = bt.Front.CCW
			mem32[a1 + bt.GfxDesc.front] = t0:32
			t0:32 = bt.Blend.OPAQUE
			mem32[a1 + bt.GfxDesc.blend] = t0:32
			t0:32 = bt.Compare.LESS
			mem32[a1 + bt.GfxDesc.depth_cmp] = t0:32
			t0:32 = bt.DepthWrite.ON
			mem32[a1 + bt.GfxDesc.depth_write] = t0:32
			t0:32 = 48
			mem32[a1 + bt.GfxDesc.vb_stride] = t0:32
			movi @t0:32, F32_BIAS_CLAY_CONST
			mem32[a1 + bt.GfxDesc.depth_bias_const] = t0:32
			movi @t0:32, F32_BIAS_CLAY_SLOPE
			mem32[a1 + bt.GfxDesc.depth_bias_slope] = t0:32

			a0 := dev
			addr_stack @a2, frame.p_clay
			invoke bf.new_gfx
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_IO
				goto .cleanup
			end
			t0 = 1
			mem64[stack + frame.has_p_clay] = t0

			// Create LINES edge overlay pipeline if draw_edges enabled
			t0 = mem64[stack + frame.flags]
			t0 &= STUDIO_FLAG_DRAW_EDGES
			if t0 ~= 0 then
				addr_stack @a1, frame.gd
				addr_stack @t0, frame.b_edge
				mem64[a1 + bt.GfxDesc.fs + bt.Program.code_ptr] = t0
				t0:32 = bt.Topology.LINES
				mem32[a1 + bt.GfxDesc.topology] = t0:32
				t0:32 = bt.Compare.LEQUAL
				mem32[a1 + bt.GfxDesc.depth_cmp] = t0:32
				t0:32 = bt.DepthWrite.OFF
				mem32[a1 + bt.GfxDesc.depth_write] = t0:32
				// Shaded TRIANGLES already apply positive depth bias; keep LINES unbiased (polygon offset is triangle-only).
				t0:32 = 0
				mem32[a1 + bt.GfxDesc.depth_bias_const] = t0:32
				mem32[a1 + bt.GfxDesc.depth_bias_slope] = t0:32
				a0 := dev
				addr_stack @a2, frame.p_edge
				invoke bf.new_gfx
				if r0 ~= bt.Status.OK then
					err = abi0.REGI_ERR_IO
					goto .cleanup
				end
				t0 = 1
				mem64[stack + frame.has_p_edge] = t0
			end

			// Setup dual-MRT + depth render pass
			addr_stack @a0, frame.pass
			a1 = bt.Pass.SIZE
			invoke bcore._zero
			addr_stack @a1, frame.pass

			// MRT0: RGBA8 clear from bg_rgba
			t0 = mem64[stack + frame.tex_c + bt.Texture.handle]
			mem64[a1 + bt.Pass.color + bt.Attach.tex] = t0
			t0:32 = bt.Load.CLEAR
			mem32[a1 + bt.Pass.color + bt.Attach.load] = t0:32
			t0:32 = bt.Store.KEEP
			mem32[a1 + bt.Pass.color + bt.Attach.store] = t0:32

			a2 = mem64[stack + frame.bg]
			movi @a3, F64_255
			t0 = a2
			t0 &= 255
			t0 = i64_to_f64(t0)
			t0 = f64_div(t0, a3)
			t0 = f64_to_f32(t0)
			mem32[a1 + bt.Pass.color + bt.Attach.clear_r] = t0:32
			t0 = a2
			t0 >>= 8
			t0 &= 255
			t0 = i64_to_f64(t0)
			t0 = f64_div(t0, a3)
			t0 = f64_to_f32(t0)
			mem32[a1 + bt.Pass.color + bt.Attach.clear_g] = t0:32
			t0 = a2
			t0 >>= 16
			t0 &= 255
			t0 = i64_to_f64(t0)
			t0 = f64_div(t0, a3)
			t0 = f64_to_f32(t0)
			mem32[a1 + bt.Pass.color + bt.Attach.clear_b] = t0:32
			movi @t0:32, F32_ONE
			mem32[a1 + bt.Pass.color + bt.Attach.clear_a] = t0:32

			// MRT1: R32U pick clear = 0
			t0 = mem64[stack + frame.tex_p + bt.Texture.handle]
			mem64[a1 + bt.Pass.color + bt.Attach.SIZE + bt.Attach.tex] = t0
			t0:32 = bt.Load.CLEAR
			mem32[a1 + bt.Pass.color + bt.Attach.SIZE + bt.Attach.load] = t0:32
			t0:32 = bt.Store.KEEP
			mem32[a1 + bt.Pass.color + bt.Attach.SIZE + bt.Attach.store] = t0:32

			// Depth: D32F clear = 1.0f
			t0 = mem64[stack + frame.tex_d + bt.Texture.handle]
			mem64[a1 + bt.Pass.depth_tex] = t0
			t0:32 = bt.Load.CLEAR
			mem32[a1 + bt.Pass.depth_load] = t0:32
			t0:32 = bt.Store.KEEP
			mem32[a1 + bt.Pass.depth_store] = t0:32
			movi @t0:32, F32_ONE
			mem32[a1 + bt.Pass.clear_depth] = t0:32

			t0:32 = 2
			mem32[a1 + bt.Pass.color_count] = t0:32
			t0 = mem64[stack + frame.w]
			mem32[a1 + bt.Pass.vp + bt.Viewport.w] = t0:32
			t0 = mem64[stack + frame.h]
			mem32[a1 + bt.Pass.vp + bt.Viewport.h] = t0:32

			// Begin command buffer & render pass
			a0 := dev
			addr_stack @a1, frame.cmd
			a2 = 0
			invoke bf.begin
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_IO
				goto .cleanup
			end
			addr_stack @a0, frame.cmd
			addr_stack @a1, frame.pass
			invoke bf.begin_pass
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_IO
				goto .cleanup
			end

			// Draw 1: Shaded triangles per mesh (pick_id = mi + 1)
			t0 = mem64[stack + frame.has_tri_buf]
			if t0 ~= 0 then
				mi = 0
				.draw_tri_lp:
				t0 = mem64[stack + frame.mcnt]
				if mi >=u t0 then
					goto .draw_tri_done
				end
				t0 = mi
				t0 <<= 4
				t1 = mem64[stack + frame.ranges_p]
				t0 += t1
				t1:32 = mem32[t0 + MeshRange.tri_v_count]
				if t1 ~= 0 then
					addr_stack @a0, frame.dr
					a1 = bt.Draw.SIZE
					invoke bcore._zero
					t0 = mi
					t0 <<= 4
					t1 = mem64[stack + frame.ranges_p]
					t0 += t1
					a2:32 = mem32[t0 + MeshRange.tri_v_start]
					a3:32 = mem32[t0 + MeshRange.tri_v_count]

					// Set pick_id = mi + 1 in push_buf[16]
					t0 = mi
					t0 += 1
					mem32[stack + frame.push_buf + 64] = t0:32

					addr_stack @a1, frame.dr
					t0 = mem64[stack + frame.p_clay]
					mem64[a1 + bt.Draw.pipeline] = t0
					t0 = a2
					t1 = 48
					t0 *= t1
					t1 = mem64[stack + frame.tri_buf + bt.Buffer.gpu_va]
					t0 += t1
					mem64[a1 + bt.Draw.vb_va] = t0
					mem32[a1 + bt.Draw.count] = a3:32
					t0:32 = 1
					mem32[a1 + bt.Draw.instances] = t0:32
					t0:32 = 48
					mem32[a1 + bt.Draw.vb_stride] = t0:32
					addr_stack @t0, frame.push_buf
					mem64[a1 + bt.Draw.push_ptr] = t0
					t0:32 = 68
					mem32[a1 + bt.Draw.push_bytes] = t0:32

					addr_stack @a0, frame.cmd
					invoke bf.draw
					if r0 ~= bt.Status.OK then
						err = abi0.REGI_ERR_IO
						goto .cleanup
					end
				end
				mi += 1
				goto .draw_tri_lp
				.draw_tri_done:
			end

			// Draw 2: Sharp dihedral edge LINES overlay per mesh (pick_id = mi + 1)
			t0 = mem64[stack + frame.has_p_edge]
			if t0 ~= 0 then
				t0 = mem64[stack + frame.has_edge_buf]
				if t0 ~= 0 then
					mi = 0
					.draw_edge_lp:
					t0 = mem64[stack + frame.mcnt]
					if mi >=u t0 then
						goto .draw_edge_done
					end
					t0 = mi
					t0 <<= 4
					t1 = mem64[stack + frame.ranges_p]
					t0 += t1
					t1:32 = mem32[t0 + MeshRange.edge_v_count]
					if t1 ~= 0 then
						addr_stack @a0, frame.dr
						a1 = bt.Draw.SIZE
						invoke bcore._zero
						t0 = mi
						t0 <<= 4
						t1 = mem64[stack + frame.ranges_p]
						t0 += t1
						a2:32 = mem32[t0 + MeshRange.edge_v_start]
						a3:32 = mem32[t0 + MeshRange.edge_v_count]

						t0 = mi
						t0 += 1
						mem32[stack + frame.push_buf + 64] = t0:32

						addr_stack @a1, frame.dr
						t0 = mem64[stack + frame.p_edge]
						mem64[a1 + bt.Draw.pipeline] = t0
						t0 = a2
						t1 = 48
						t0 *= t1
						t1 = mem64[stack + frame.edge_buf + bt.Buffer.gpu_va]
						t0 += t1
						mem64[a1 + bt.Draw.vb_va] = t0
						mem32[a1 + bt.Draw.count] = a3:32
						t0:32 = 1
						mem32[a1 + bt.Draw.instances] = t0:32
						t0:32 = 48
						mem32[a1 + bt.Draw.vb_stride] = t0:32
						addr_stack @t0, frame.push_buf
						mem64[a1 + bt.Draw.push_ptr] = t0
						t0:32 = 68
						mem32[a1 + bt.Draw.push_bytes] = t0:32

						addr_stack @a0, frame.cmd
						invoke bf.draw
						if r0 ~= bt.Status.OK then
							err = abi0.REGI_ERR_IO
							goto .cleanup
						end
					end
					mi += 1
					goto .draw_edge_lp
					.draw_edge_done:
				end
			end

			// End pass, finish, submit & wait
			addr_stack @a0, frame.cmd
			invoke bf.end_pass
			addr_stack @a0, frame.cmd
			invoke bf.finish
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_IO
				goto .cleanup
			end
			a0 := dev
			a1 = bt.Queue.GFX
			addr_stack @a2, frame.cmd
			addr_stack @a3, frame.fence
			invoke bf.submit
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_IO
				goto .cleanup
			end
			a0 := dev
			addr_stack @a1, frame.fence
			movi @a2, 0xFFFFFFFFFFFFFFFF
			invoke bf.wait
			if r0 ~= bt.Status.OK then
				err = abi0.REGI_ERR_IO
				goto .cleanup
			end

			// Copy RGBA8 and R32U pick textures row-by-row into caller output buffer
			mi = 0
			.copy_lp:
			t0 = mem64[stack + frame.h]
			if mi >=u t0 then
				goto .copy_done
			end
			// RGBA8 row
			a2 = mem64[stack + frame.w]
			a2 <<= 2
			a0 = mi
			a0 *= a2
			t0 = mem64[stack + frame.out_base]
			a0 += t0
			a1:32 = mem32[stack + frame.tex_c + bt.Texture.pitch]
			a1 *= mi
			t0 = mem64[stack + frame.tex_c + bt.Texture.cpu_va]
			a1 += t0
			invoke mem.copy

			// R32U pick row
			a2 = mem64[stack + frame.w]
			a2 <<= 2
			a0 = mi
			a0 *= a2
			t0 = mem64[stack + frame.out_base]
			t1 = mem64[stack + frame.pick_off]
			t0 += t1
			a0 += t0
			a1:32 = mem32[stack + frame.tex_p + bt.Texture.pitch]
			a1 *= mi
			t0 = mem64[stack + frame.tex_p + bt.Texture.cpu_va]
			a1 += t0
			invoke mem.copy

			mi += 1
			goto .copy_lp
			.copy_done:

			// Encode RFC 2083 PNG via std/image/png.asm
			addr_stack @a0, frame.ed
			t0 = mem64[stack + frame.out_base]
			mem64[a0 + it.EncodeDesc.src] = t0
			t1 = mem64[stack + frame.png_off]
			t1 += t0
			mem64[a0 + it.EncodeDesc.dst] = t1
			t1 = mem64[stack + frame.png_cap]
			mem64[a0 + it.EncodeDesc.dst_capacity] = t1
			t1 = mem64[stack + frame.scr_off]
			t1 += t0
			mem64[a0 + it.EncodeDesc.scratch_ptr] = t1
			t1 = mem64[stack + frame.scr_cap]
			mem64[a0 + it.EncodeDesc.scratch_len] = t1
			t0 = 0
			mem64[stack + frame.out_n] = t0
			addr_stack @t1, frame.out_n
			mem64[a0 + it.EncodeDesc.out_bytes] = t1
			t1 = mem64[stack + frame.w]
			mem32[a0 + it.EncodeDesc.width] = t1:32
			a1 = mem64[stack + frame.h]
			mem32[a0 + it.EncodeDesc.height] = a1:32
			t1 <<= 2
			mem32[a0 + it.EncodeDesc.stride_bytes] = t1:32
			t1 = it.FMT_RGBA8
			mem32[a0 + it.EncodeDesc.src_format] = t1:32
			mem32[a0 + it.EncodeDesc.quality] = t0:32
			mem32[a0 + it.EncodeDesc.flags] = t0:32
			mem64[a0 + it.EncodeDesc.color_space] = t0
			invoke png.encode
			if r0 ~= it.OK then
				err = abi0.REGI_ERR_IO
				goto .cleanup
			end
			r0 = mem64[stack + frame.out_n]

			// Populate BifrostStudioOut (ownership of out_base transfers to caller!)
			t0 = mem64[stack + frame.out_base]
			mem64[out_p + BifrostStudioOut.rgba_ptr] = t0
			t1 = mem64[stack + frame.pick_off]
			t1 += t0
			mem64[out_p + BifrostStudioOut.pick_ptr] = t1
			t1 = mem64[stack + frame.png_off]
			t1 += t0
			mem64[out_p + BifrostStudioOut.png_ptr] = t1
			mem64[out_p + BifrostStudioOut.png_len] = r0
			mem64[out_p + BifrostStudioOut.map_base] = t0
			t0 = mem64[stack + frame.out_len]
			mem64[out_p + BifrostStudioOut.map_len] = t0
			t0 = mem64[stack + frame.w]
			mem32[out_p + BifrostStudioOut.width] = t0:32
			t0 = mem64[stack + frame.h]
			mem32[out_p + BifrostStudioOut.height] = t0:32
			t0 = mem64[stack + frame.tot_tris]
			mem32[out_p + BifrostStudioOut.tri_count] = t0:32
			t0 = mem64[stack + frame.tot_edges]
			mem32[out_p + BifrostStudioOut.edge_count] = t0:32
			t0 = 0
			mem64[stack + frame.out_base] = t0 // prevent cleanup from freeing caller-owned out_base

			.cleanup:
			t0 = mem64[stack + frame.has_p_edge]
			if t0 ~= 0 then
				a0 := dev
				a1 = mem64[stack + frame.p_edge]
				invoke bf.free_pipeline
			end
			t0 = mem64[stack + frame.has_p_clay]
			if t0 ~= 0 then
				a0 := dev
				a1 = mem64[stack + frame.p_clay]
				invoke bf.free_pipeline
			end
			t0 = mem64[stack + frame.has_tex_d]
			if t0 ~= 0 then
				a0 := dev
				addr_stack @a1, frame.tex_d
				invoke bf.free_texture
			end
			t0 = mem64[stack + frame.has_tex_p]
			if t0 ~= 0 then
				a0 := dev
				addr_stack @a1, frame.tex_p
				invoke bf.free_texture
			end
			t0 = mem64[stack + frame.has_tex_c]
			if t0 ~= 0 then
				a0 := dev
				addr_stack @a1, frame.tex_c
				invoke bf.free_texture
			end
			t0 = mem64[stack + frame.has_edge_buf]
			if t0 ~= 0 then
				a0 := dev
				addr_stack @a1, frame.edge_buf
				invoke bf.free_buffer
			end
			t0 = mem64[stack + frame.has_tri_buf]
			if t0 ~= 0 then
				a0 := dev
				addr_stack @a1, frame.tri_buf
				invoke bf.free_buffer
			end
			t0 = mem64[stack + frame.dev_open]
			if t0 ~= 0 then
				a0 := dev
				invoke bf.close
			end
			if tmp_base ~= 0 then
				a0 := tmp_base
				a1 = mem64[stack + frame.tmp_len]
				invoke vm.free
			end
			a0 = mem64[stack + frame.out_base]
			if a0 ~= 0 then
				a1 = mem64[stack + frame.out_len]
				invoke vm.free
			end
			r0 := err
			.ret_direct:
		end
		ret
	end

// ---- out_free(out: arg0) ----
align 4
out_free:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let op @ abi.s0
		frame save abi.lr, abi.s0, align 16
			if a0 ~= 0 then
				op := a0
				a0 = mem64[op + BifrostStudioOut.map_base]
				a1 = mem64[op + BifrostStudioOut.map_len]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				a0 := op
				a1 = BifrostStudioOut.SIZE
				invoke mem.zero
			end
		end
		ret
	end

end
