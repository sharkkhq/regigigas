// src/l6_io/import_glb.asm — Layer 6: Native Pure-Kyogre glTF 2.0 (.glb) Mesh, UV, Skin & PNG Texture Loader
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, src/l6_io/io_util.asm,
//               std/{mem,json,gfx/png,os/vm}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Extracts POSITION (Y-up -> Z-up), INDICES (u8/u16/u32), TEXCOORD_0 (f32 UVs), JOINTS_0 (u8/u16 x4),
// WEIGHTS_0 (f32 x4), skins[0].inverseBindMatrices (f32 x16 x J), and jailed PNG textures via std/gfx/png.asm!

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/mem.hydro" as mem
import "std/json.hydro" as js
import "std/math/math3d_f64.hydro" as m3d
import "std/image/types.asm" as it
import "std/image/png.hydro" as png
import "std/image/texture.hydro" as texture
import "std/compress/lz4.hydro" as lz4
import "std/compress/zstd.hydro" as zstd
import "std/compress/corphish.hydro" as corphish
import "l6_io/codec_texture.hydro" as ctex
import "std/os/vm.asm" as vm
import "l6_io/io_util.asm" as iou

GLB_TOK_INIT_CAP    = 16384                 // Initial JSON token arena capacity (entries)
GLB_MAX_JOINTS      = 256

// glTF 2.0 alpha modes & default alpha cutoff (0.5f)
GLB_ALPHA_OPAQUE    = 0
GLB_ALPHA_MASK      = 1
GLB_ALPHA_BLEND     = 2
GLB_F32_HALF        = 0x3F000000

// IEEE-754 f64 constants for IEC 61966-2-1 Linear -> sRGB & PBR packing
F64_255             = 0x406FE00000000000    // 255.0
F64_65535           = 0x40EFFFE000000000    // 65535.0
F64_LIN_THRESH      = 0x3F69A5C37387B719    // 0.0031308
F64_SRGB_SLOPE      = 0x4029D70A3D70A3D7    // 12.92
F64_SRGB_A          = 0x3FAC28F5C28F5C29    // 0.055
F64_SRGB_A1         = 0x3FF0E147AE147AE1    // 1.055
F64_INV_GAMMA       = 0x3FDAAAAAAAAAAAAB    // 1.0 / 2.4

// Dynamic glTF scene node hierarchy & world transform table (96 bytes header + arrays in 1 mmap)
struct GlbNodeTable, layout=c
	node_count: u64                         // +0   total nodes in nodes[]
	inst_count: u64                         // +8   active scene nodes referencing a mesh
	map_size:   u64                         // +16  total mmap bytes
	parent_p:   u64                         // +24  *i32[N] (-1 = root)
	mesh_idx_p: u64                         // +32  *i32[N] (-1 = no mesh)
	active_p:   u64                         // +40  *u8[N]  (1 = reachable from active scene)
	has_skin_p: u64                         // +48  *u8[N]  (1 = node has "skin")
	wdone_p:    u64                         // +56  *u8[N]  (1 = world_m resolved)
	flip_p:     u64                         // +64  *u8[N]  (1 = det(world_m[3x3]) < 0)
	local_m_p:  u64                         // +72  *f64[N * 16] column-major 4x4
	world_m_p:  u64                         // +80  *f64[N * 16] column-major 4x4
	_pad:       u64                         // +88
end
assert GlbNodeTable.SIZE == 96

// Per-material metadata (32 bytes) stored in GlbMatTable.mats_ptr
struct GlbMatMeta, layout=c
	base_rgba8:       u32           // +0   packed sRGB RGBA8 baseColorFactor
	roughness_u16:    u16           // +4   roughnessFactor unorm16
	metallic_u16:     u16           // +6   metallicFactor unorm16
	alpha_mode:       u8            // +8   GLB_ALPHA_*
	double_sided:     u8            // +9   1 if doubleSided
	base_tex_coord:   u8            // +10  baseColorTexture.texCoord (0..15)
	norm_tex_coord:   u8            // +11  normalTexture.texCoord (0..15)
	alpha_cutoff_f32: u32           // +12  IEEE-754 f32 bits (default 0.5f = 0x3F000000)
	base_uri_off:     u32           // +16  byte offset into uri_buf; 0 if none
	base_uri_len:     u32           // +20
	norm_uri_off:     u32           // +24
	norm_uri_len:     u32           // +28
end
assert GlbMatMeta.SIZE == 32
assert GlbMatMeta.roughness_u16 == 4
assert GlbMatMeta.metallic_u16 == 6
assert GlbMatMeta.alpha_mode == 8
assert GlbMatMeta.double_sided == 9
assert GlbMatMeta.base_tex_coord == 10
assert GlbMatMeta.norm_tex_coord == 11
assert GlbMatMeta.alpha_cutoff_f32 == 12
assert GlbMatMeta.base_uri_off == 16
assert GlbMatMeta.base_uri_len == 20
assert GlbMatMeta.norm_uri_off == 24
assert GlbMatMeta.norm_uri_len == 28

// Owned multi-material metadata table (48 bytes) in one mmap
struct GlbMatTable, layout=c
	count:    u32                   // +0   number of materials
	_pad:     u32                   // +4
	mats_ptr: u64                   // +8   *GlbMatMeta[count]
	uri_buf:  u64                   // +16  contiguous NUL-separated UTF-8 image URIs
	uri_len:  u64                   // +24  used bytes in uri_buf
	map_base: u64                   // +32  single mmap base owned by table
	map_len:  u64                   // +40  mmap length
end
assert GlbMatTable.SIZE == 48
assert GlbMatTable.mats_ptr == 8
assert GlbMatTable.uri_buf == 16
assert GlbMatTable.uri_len == 24
assert GlbMatTable.map_base == 32
assert GlbMatTable.map_len == 40

// ---- Contracts ----

// Internal: _linear_to_srgb_u8(arg0=lin_f64_bits) -> ret0=u64(0..255)
contract _linear_to_srgb_u8
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// Internal: _f64_to_unorm(arg0=val_f64, arg1=scale_f64, arg2=max_u64) -> ret0=u64(0..max_u64)
contract _f64_to_unorm
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// Internal: _parse_base_color_factor(arg0=*JsonDoc, arg1=pbr_tok) -> ret0=RGBA8, ret1=found
contract _parse_base_color_factor
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// Internal: _parse_mr_factors(arg0=*JsonDoc, arg1=pbr_tok, arg2=*u64 packed) -> ret0=found
contract _parse_mr_factors
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// Internal: _parse_mat_meta(arg0=*JsonDoc, arg1=mat_tok, arg2=*GlbMatMeta meta)
contract _parse_mat_meta
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

// Internal: _tex_ref_coord(arg0=*JsonDoc, arg1=tex_ref_tok) -> ret0=texCoord(0..15)
contract _tex_ref_coord
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

// Internal: _material_base_texcoord(arg0=*JsonDoc, arg1=mats_tok, arg2=mat_idx) -> ret0=texCoord(0..15)
contract _material_base_texcoord
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// Internal: _texcoord_key(arg0=*u8 buf, arg1=n) -> ret0=buf (fills "TEXCOORD_<n>\\0")
contract _texcoord_key
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

// Internal: _lookup_texcoord_acc(arg0=*JsonDoc, arg1=attr_tok, arg2=accs_tok, arg3=ch_u64) -> ret0=acc_tok|-1
contract _lookup_texcoord_acc
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

// Internal: _tex_uri_tok(arg0=*JsonDoc, arg1=tex_ref_tok, arg2=textures_tok, arg3=images_tok) -> ret0=uri_tok|-1
contract _tex_uri_tok
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

// Internal: _uri_tok_weight(arg0=*JsonDoc, arg1=uri_tok) -> ret0=(raw_len+1) or 0
contract _uri_tok_weight
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 0
	stack_net 0
end

// Internal: _build_mat_table(arg0=*JsonDoc, arg1=mats_tok, arg2=*GlbMatTable tbl) -> ret0=REGI_OK|err
contract _build_mat_table
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// Internal: _parse_json_arena(arg0=*u8 json, arg1=len, arg2=*JsonDoc doc) -> ret0=1 ok / 0 fail
contract _parse_json_arena
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

// Internal: _parse_glb_material(arg0=*JsonDoc, arg1=mats_tok, arg2=mat_idx, arg3=*EditMesh)
contract _parse_glb_material
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

// Internal: _build_node_table(arg0=*JsonDoc, arg1=nodes_tok) -> ret0=*GlbNodeTable|0
contract _build_node_table
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

// glb_import_mesh(arg0=*u8 data, arg1=len, arg2=*EditMesh out_mesh) -> ret0=REGI_OK|err
contract import_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3584
	stack_net 0
end

// glb_import_mesh_ex(arg0=*u8 data, arg1=len, arg2=*EditMesh out_mesh, arg3=*GlbMatTable out_mats_or_0) -> ret0=REGI_OK|err
contract import_mesh_ex
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2304
	stack_net 0
end

// glb_mat_table_free(arg0=*GlbMatTable tbl)
contract mat_table_free
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

// glb_load_file_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh out_mesh) -> ret0=REGI_OK|err
contract load_file_jailed
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

// glb_load_png_tex_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh) -> ret0=REGI_OK|err
contract load_png_texture_jailed
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2176
	stack_net 0
end

// glb_load_png_tex_slot_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh, arg4=mat_slot_0_to_3) -> ret0=REGI_OK|err
contract load_png_texture_slot_jailed
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

region rodata
	emit_once corphish.rodata

s_k_meshes:        byte "meshes", 0
s_k_primitives:    byte "primitives", 0
s_k_attributes:    byte "attributes", 0
s_k_position:      byte "POSITION", 0
s_k_texcoord:      byte "TEXCOORD_", 0
s_k_texcoord0:     byte "TEXCOORD_0", 0
s_k_joints0:       byte "JOINTS_0", 0
s_k_weights0:      byte "WEIGHTS_0", 0
s_k_indices:       byte "indices", 0
s_k_skins:         byte "skins", 0
s_k_joints:        byte "joints", 0
s_k_nodes:         byte "nodes", 0
s_k_name:          byte "name", 0
s_k_ibms:          byte "inverseBindMatrices", 0
s_k_accessors:     byte "accessors", 0
s_k_bufferViews:   byte "bufferViews", 0
s_k_count:         byte "count", 0
s_k_type:          byte "type", 0
s_v_vec2:          byte "VEC2", 0
s_k_material:      byte "material", 0
s_k_scenes:        byte "scenes", 0
s_k_scene:         byte "scene", 0
s_k_mesh:          byte "mesh", 0
s_k_skin:          byte "skin", 0
s_k_children:      byte "children", 0
s_k_translation:   byte "translation", 0
s_k_rotation:      byte "rotation", 0
s_k_scale:         byte "scale", 0
s_k_matrix:        byte "matrix", 0
s_k_materials:     byte "materials", 0
s_k_pbr:           byte "pbrMetallicRoughness", 0
s_k_baseColor:     byte "baseColorFactor", 0
s_k_metallic:      byte "metallicFactor", 0
s_k_roughness:     byte "roughnessFactor", 0
s_k_textures:      byte "textures", 0
s_k_images:        byte "images", 0
s_k_index:         byte "index", 0
s_k_source:        byte "source", 0
s_k_uri:           byte "uri", 0
s_k_baseColorTex:  byte "baseColorTexture", 0
s_k_normalTexture: byte "normalTexture", 0
s_k_texCoord:      byte "texCoord", 0
s_k_alphaMode:     byte "alphaMode", 0
s_k_alphaCutoff:   byte "alphaCutoff", 0
s_k_doubleSided:   byte "doubleSided", 0
s_v_opaque:        byte "OPAQUE", 0
s_v_mask:          byte "MASK", 0
s_v_blend:         byte "BLEND", 0

end

region text
	emit_once lz4.text
	emit_once zstd.text
	emit_once corphish.text
	emit_once ctex.decode

// ---- 0. Internal Helpers: Linear -> sRGB, PBR Material & Scene Node Hierarchy ----

// _f64_to_unorm(arg0=val_f64, arg1=scale_f64, arg2=max_u64) -> ret0=u64(0..max_u64)
align 4
_f64_to_unorm:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, align 16
			let sc @ abi.s0, mx @ abi.s1
			sc = a1
			mx = a2

			// Clamp to [0.0, 1.0]
			a1 = fm.F64_ZERO
			invoke fm.max
			a0 := r0
			movi @a1, fm.F64_ONE
			invoke fm.min

			// round(v * scale) = trunc(v * scale + 0.5)
			a0 := r0
			a1 = sc
			invoke fm.mul
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.add
			a0 := r0
			invoke fm.to_i64_trunc
			if r0 <s 0 then
				r0 = 0
			elseif r0 >u mx then
				r0 = mx
			end
		end
		ret
	end

// _linear_to_srgb_u8(arg0=lin_f64_bits) -> ret0=u64(0..255)
align 4
_linear_to_srgb_u8:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let x @ abi.s0

			// Clamp to [0.0, 1.0]
			a1 = fm.F64_ZERO
			invoke fm.max
			a0 := r0
			movi @a1, fm.F64_ONE
			invoke fm.min
			x = r0

			a0 = x
			movi @a1, F64_LIN_THRESH
			invoke fm.cmp_le
			if r0 ~= 0 then
				a0 = x
				movi @a1, F64_SRGB_SLOPE
				invoke fm.mul
			else
				a0 = x
				invoke fm.log
				a0 := r0
				movi @a1, F64_INV_GAMMA
				invoke fm.mul
				a0 := r0
				invoke fm.exp
				a0 := r0
				movi @a1, F64_SRGB_A1
				invoke fm.mul
				a0 := r0
				movi @a1, F64_SRGB_A
				invoke fm.sub
			end

			a0 := r0
			movi @a1, F64_255
			a2 = 255
			invoke _f64_to_unorm
		end
		ret
	end

// _parse_base_color_factor(arg0=*JsonDoc, arg1=pbr_tok) -> ret0=RGBA8, ret1=found
align 4
_parse_base_color_factor:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(c0: u64, c1: u64, c2: u64, c3: u64, rgba: u64, found: u64), align 16
			let docp @ abi.s0, pbr_t @ abi.s1, bcf_t @ abi.s2
			docp = a0
			pbr_t = a1
			t0 = 0
			mem64[stack + frame.found] = t0
			mem64[stack + frame.rgba] = t0

			a0 = docp
			a1 = pbr_t
			addr @a2, s_k_baseColor
			invoke js.object_get
			if r0 >=s 0 then
				bcf_t = r0
				movi @t0, fm.F64_ONE
				mem64[stack + frame.c0] = t0
				mem64[stack + frame.c1] = t0
				mem64[stack + frame.c2] = t0
				mem64[stack + frame.c3] = t0

				a0 = docp
				a1 = bcf_t
				a2 = 0
				invoke js.array_get
				if r0 >=s 0 then
					a1 = r0
					a0 = docp
					invoke js.as_f64_bits
					if r1 ~= 0 then
						mem64[stack + frame.c0] = r0
					end
				end
				a0 = docp
				a1 = bcf_t
				a2 = 1
				invoke js.array_get
				if r0 >=s 0 then
					a1 = r0
					a0 = docp
					invoke js.as_f64_bits
					if r1 ~= 0 then
						mem64[stack + frame.c1] = r0
					end
				end
				a0 = docp
				a1 = bcf_t
				a2 = 2
				invoke js.array_get
				if r0 >=s 0 then
					a1 = r0
					a0 = docp
					invoke js.as_f64_bits
					if r1 ~= 0 then
						mem64[stack + frame.c2] = r0
					end
				end
				a0 = docp
				a1 = bcf_t
				a2 = 3
				invoke js.array_get
				if r0 >=s 0 then
					a1 = r0
					a0 = docp
					invoke js.as_f64_bits
					if r1 ~= 0 then
						mem64[stack + frame.c3] = r0
					end
				end

				a0 = mem64[stack + frame.c0]
				invoke _linear_to_srgb_u8
				mem64[stack + frame.rgba] = r0

				a0 = mem64[stack + frame.c1]
				invoke _linear_to_srgb_u8
				t0 = r0
				t0 <<= 8
				t1 = mem64[stack + frame.rgba]
				t1 |= t0
				mem64[stack + frame.rgba] = t1

				a0 = mem64[stack + frame.c2]
				invoke _linear_to_srgb_u8
				t0 = r0
				t0 <<= 16
				t1 = mem64[stack + frame.rgba]
				t1 |= t0
				mem64[stack + frame.rgba] = t1

				a0 = mem64[stack + frame.c3]
				movi @a1, F64_255
				a2 = 255
				invoke _f64_to_unorm
				t0 = r0
				t0 <<= 24
				t1 = mem64[stack + frame.rgba]
				t1 |= t0
				mem64[stack + frame.rgba] = t1
				t0 = 1
				mem64[stack + frame.found] = t0
			end
			t0 = mem64[stack + frame.found]
			r1 = t0
			if t0 ~= 0 then
				r0 = mem64[stack + frame.rgba]
			else
				r0 = 0
			end
		end
		ret
	end

// _parse_mr_factors(arg0=*JsonDoc, arg1=pbr_tok, arg2=*u64 packed) -> ret0=found (low=metallic, high=roughness)
align 4
_parse_mr_factors:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(mf: u64, rf: u64, got: u64, packed: u64), align 16
			let docp @ abi.s0, pbr_t @ abi.s1, outp @ abi.s2
			docp = a0
			pbr_t = a1
			outp = a2
			movi @t0, fm.F64_ONE
			mem64[stack + frame.mf] = t0
			mem64[stack + frame.rf] = t0
			t0 = 0
			mem64[stack + frame.got] = t0

			a0 = docp
			a1 = pbr_t
			addr @a2, s_k_metallic
			invoke js.object_get
			if r0 >=s 0 then
				a1 = r0
				a0 = docp
				invoke js.as_f64_bits
				if r1 ~= 0 then
					mem64[stack + frame.mf] = r0
					t0 = 1
					mem64[stack + frame.got] = t0
				end
			end

			a0 = docp
			a1 = pbr_t
			addr @a2, s_k_roughness
			invoke js.object_get
			if r0 >=s 0 then
				a1 = r0
				a0 = docp
				invoke js.as_f64_bits
				if r1 ~= 0 then
					mem64[stack + frame.rf] = r0
					t0 = 1
					mem64[stack + frame.got] = t0
				end
			end

			t0 = mem64[stack + frame.got]
			if t0 ~= 0 then
				a0 = mem64[stack + frame.mf]
				movi @a1, F64_65535
				movi @a2, 65535
				invoke _f64_to_unorm
				t0 = r0
				mem64[stack + frame.packed] = t0

				a0 = mem64[stack + frame.rf]
				movi @a1, F64_65535
				movi @a2, 65535
				invoke _f64_to_unorm
				t1 = r0
				t1 <<= 16
				t0 = mem64[stack + frame.packed]
				t0 |= t1
				mem64[stack + frame.packed] = t0
				if outp ~= 0 then
					mem64[outp] = t0
				end
			end
			r0 = mem64[stack + frame.got]
		end
		ret
	end

// _parse_glb_material(arg0=*JsonDoc, arg1=mats_tok, arg2=mat_idx, arg3=*EditMesh)
align 4
_parse_glb_material:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(packed: u64), align 16
			let docp @ abi.s0, mp @ abi.s1, mat_t @ abi.s2, pbr_t @ abi.s3
			docp = a0
			mp = a3

			// mat_tok = materials[mat_idx]
			a0 = docp
			invoke js.array_get
			if r0 >=s 0 then
				mat_t = r0
				a0 = docp
				a1 = mat_t
				addr @a2, s_k_pbr
				invoke js.object_get
				if r0 >=s 0 then
					pbr_t = r0
					// 1. baseColorFactor -> linear [r,g,b,a] -> sRGB RGBA8 in EditMesh.mat_rgba
					a0 = docp
					a1 = pbr_t
					invoke _parse_base_color_factor
					if r1 ~= 0 then
						t0 = r0
						mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
					end
					// 2. metallicFactor & roughnessFactor -> packed u16[2] in EditMesh.mat_mr
					a0 = docp
					a1 = pbr_t
					addr_stack @a2, frame.packed
					invoke _parse_mr_factors
					if r0 ~= 0 then
						t0 = mem64[stack + frame.packed]
						mem32[mp + abi0.EditMesh.mat_mr] = t0:32
					end
				end
			end
		end
		ret
	end

// _tex_ref_coord(arg0=*JsonDoc, arg1=tex_ref_tok) -> ret0=texCoord(0..15)
align 4
_tex_ref_coord:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let docp @ abi.s0, res @ abi.s1, tex_t @ abi.s2
			docp = a0
			tex_t = a1
			res = 0
			if tex_t >=s 0 then
				a0 = docp
				a1 = tex_t
				addr @a2, s_k_texCoord
				invoke js.object_get
				if r0 >=s 0 then
					a1 = r0
					a0 = docp
					invoke js.as_u32
					if r0 ~= 0 then
						if r1 <=u 15 then
							res = r1
						end
					end
				end
			end
			r0 = res
		end
		ret
	end

// _material_base_texcoord(arg0=*JsonDoc, arg1=mats_tok, arg2=mat_idx) -> ret0=texCoord(0..15)
align 4
_material_base_texcoord:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let docp @ abi.s0, res @ abi.s1, mat_p @ abi.s2, mat_idx @ abi.s3
			docp = a0
			res = 0
			mat_idx = a2
			if a1 >=s 0 then
				a0 = docp
				a2 = mat_idx
				invoke js.array_get
				if r0 >=s 0 then
					mat_p = r0
					a0 = docp
					a1 = mat_p
					addr @a2, s_k_pbr
					invoke js.object_get
					if r0 >=s 0 then
						mat_p = r0
						a0 = docp
						a1 = mat_p
						addr @a2, s_k_baseColorTex
						invoke js.object_get
						if r0 >=s 0 then
							a1 = r0
							a0 = docp
							invoke _tex_ref_coord
							res = r0
						end
					end
				end
			end
			r0 = res
		end
		ret
	end

// _texcoord_key(arg0=*u8 buf, arg1=n) -> ret0=buf ("TEXCOORD_<n>\0")
align 4
_texcoord_key:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, align 16
			let buf @ abi.s0, num @ abi.s1
			buf = a0
			num = a1
			if num >u 15 then
				num = 0
			end
			a0 = buf
			addr @a1, s_k_texcoord
			a2 = 9
			invoke mem.copy
			if num <u 10 then
				t0 = num
				t0 += 0x30
				mem8[buf + 9] = t0
				t0 = 0
				mem8[buf + 10] = t0
			else
				t0 = 0x31
				mem8[buf + 9] = t0
				t0 = num
				t0 -= 10
				t0 += 0x30
				mem8[buf + 10] = t0
				t0 = 0
				mem8[buf + 11] = t0
			end
			r0 = buf
		end
		ret
	end

// _lookup_texcoord_acc(arg0=*JsonDoc, arg1=attr_tok, arg2=accs_tok, arg3=ch_u64) -> ret0=acc_tok|-1
align 4
_lookup_texcoord_acc:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(kbuf: u8[16]), align 16
			let docp @ abi.s0, attr_t @ abi.s1, accs_t @ abi.s2
			docp = a0
			attr_t = a1
			accs_t = a2
			addr_stack @a0, frame.kbuf
			a1 = a3
			invoke _texcoord_key
			a0 = docp
			a1 = attr_t
			addr_stack @a2, frame.kbuf
			invoke js.object_get
			if r0 >=s 0 then
				a1 = r0
				a0 = docp
				invoke js.as_u32
				if r0 ~= 0 then
					a2 := r1
					a0 = docp
					a1 = accs_t
					invoke js.array_get
				else
					r0 = -1
				end
			else
				r0 = -1
			end
		end
		ret
	end

// _tex_uri_tok(arg0=*JsonDoc, arg1=tex_ref_tok, arg2=textures_tok, arg3=images_tok) -> ret0=uri_tok|-1
align 4
_tex_uri_tok:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let docp @ abi.s0, tex_t @ abi.s1, texs @ abi.s2, imgs @ abi.s3
			docp = a0
			tex_t = a1
			texs = a2
			imgs = a3
			r0 = -1
			if tex_t >=s 0 then
				if texs >=s 0 then
					if imgs >=s 0 then
						a0 = docp
						a1 = tex_t
						addr @a2, s_k_index
						invoke js.object_get
						if r0 >=s 0 then
							a1 = r0
							a0 = docp
							invoke js.as_u32
							if r0 ~= 0 then
								a2 := r1
								a0 = docp
								a1 = texs
								invoke js.array_get
								if r0 >=s 0 then
									a1 = r0
									a0 = docp
									addr @a2, s_k_source
									invoke js.object_get
									if r0 >=s 0 then
										a1 = r0
										a0 = docp
										invoke js.as_u32
										if r0 ~= 0 then
											a2 := r1
											a0 = docp
											a1 = imgs
											invoke js.array_get
											if r0 >=s 0 then
												a1 = r0
												a0 = docp
												addr @a2, s_k_uri
												invoke js.object_get
											else
												r0 = -1
											end
										else
											r0 = -1
										end
									else
										r0 = -1
									end
								else
									r0 = -1
								end
							else
								r0 = -1
							end
						else
							r0 = -1
						end
					end
				end
			end
		end
		ret
	end

// _uri_tok_weight(arg0=*JsonDoc, arg1=uri_tok) -> ret0=(raw_len+1) or 0
align 4
_uri_tok_weight:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		a4 = 0
		if a1 >=s 0 then
			t0 = mem32[a0 + js.JsonDoc.count]
			if a1 <u t0 then
				t0 = a1
				t1 = js.JsonToken.SIZE
				t0 *= t1
				t1 = mem64[a0 + js.JsonDoc.tokens]
				t0 += t1
				t1 = mem8[t0 + js.JsonToken.kind]
				a2 = js.JSON_STRING
				if t1 == a2 then
					a2 = mem32[t0 + js.JsonToken.start]
					a3 = mem32[t0 + js.JsonToken.end_off]
					if a3 >=u a2 then
						a3 -= a2
						a3 += 1
						a4 = a3
					end
				end
			end
		end
		r0 = a4
	end
	ret

// _parse_mat_meta(arg0=*JsonDoc, arg1=mat_tok, arg2=*GlbMatMeta meta)
align 4
_parse_mat_meta:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(packed: u64), align 16
			let docp @ abi.s0, meta @ abi.s1, mat_t @ abi.s2, pbr_t @ abi.s3, tok_l @ abi.s4
			docp = a0
			mat_t = a1
			meta = a2

			a0 = meta
			a1 = GlbMatMeta.SIZE
			invoke mem.zero
			movi @t0, 0xFFFFFFFF
			mem32[meta + GlbMatMeta.base_rgba8] = t0:32
			movi @t0, 0xFFFF
			mem16[meta + GlbMatMeta.roughness_u16] = t0
			mem16[meta + GlbMatMeta.metallic_u16] = t0
			movi @t0, GLB_F32_HALF
			mem32[meta + GlbMatMeta.alpha_cutoff_f32] = t0:32

			// pbrMetallicRoughness -> baseColorFactor, metallic/roughness, baseColorTexture.texCoord
			a0 = docp
			a1 = mat_t
			addr @a2, s_k_pbr
			invoke js.object_get
			if r0 >=s 0 then
				pbr_t = r0
				a0 = docp
				a1 = pbr_t
				invoke _parse_base_color_factor
				if r1 ~= 0 then
					t0 = r0
					mem32[meta + GlbMatMeta.base_rgba8] = t0:32
				end
				a0 = docp
				a1 = pbr_t
				addr_stack @a2, frame.packed
				invoke _parse_mr_factors
				if r0 ~= 0 then
					t0 = mem64[stack + frame.packed]
					t1 = t0
					t1 &= 0xFFFF
					mem16[meta + GlbMatMeta.metallic_u16] = t1
					t1 = t0
					t1 >>= 16
					t1 &= 0xFFFF
					mem16[meta + GlbMatMeta.roughness_u16] = t1
				end
				a0 = docp
				a1 = pbr_t
				addr @a2, s_k_baseColorTex
				invoke js.object_get
				if r0 >=s 0 then
					a1 = r0
					a0 = docp
					invoke _tex_ref_coord
					mem8[meta + GlbMatMeta.base_tex_coord] = r0
				end
			end

			// normalTexture.texCoord
			a0 = docp
			a1 = mat_t
			addr @a2, s_k_normalTexture
			invoke js.object_get
			if r0 >=s 0 then
				a1 = r0
				a0 = docp
				invoke _tex_ref_coord
				mem8[meta + GlbMatMeta.norm_tex_coord] = r0
			end

			// alphaMode ("OPAQUE" | "MASK" | "BLEND")
			a0 = docp
			a1 = mat_t
			addr @a2, s_k_alphaMode
			invoke js.object_get
			if r0 >=s 0 then
				tok_l = r0
				a0 = docp
				a1 = tok_l
				addr @a2, s_v_opaque
				invoke js.token_equals
				if r0 ~= 0 then
					t0 = GLB_ALPHA_OPAQUE
					mem8[meta + GlbMatMeta.alpha_mode] = t0
				else
					a0 = docp
					a1 = tok_l
					addr @a2, s_v_mask
					invoke js.token_equals
					if r0 ~= 0 then
						t0 = GLB_ALPHA_MASK
						mem8[meta + GlbMatMeta.alpha_mode] = t0
					else
						a0 = docp
						a1 = tok_l
						addr @a2, s_v_blend
						invoke js.token_equals
						if r0 ~= 0 then
							t0 = GLB_ALPHA_BLEND
							mem8[meta + GlbMatMeta.alpha_mode] = t0
						end
					end
				end
			end

			// alphaCutoff (f32 bits)
			a0 = docp
			a1 = mat_t
			addr @a2, s_k_alphaCutoff
			invoke js.object_get
			if r0 >=s 0 then
				a1 = r0
				a0 = docp
				invoke js.as_f32_bits
				if r1 ~= 0 then
					t0 = r0
					mem32[meta + GlbMatMeta.alpha_cutoff_f32] = t0:32
				end
			end

			// doubleSided
			a0 = docp
			a1 = mat_t
			addr @a2, s_k_doubleSided
			invoke js.object_get
			if r0 >=s 0 then
				a1 = r0
				a0 = docp
				invoke js.as_bool
				if r0 ~= 0 then
					if r1 ~= 0 then
						t0 = 1
						mem8[meta + GlbMatMeta.double_sided] = t0
					end
				end
			end
		end
		ret
	end

// _build_mat_table(arg0=*JsonDoc, arg1=mats_tok, arg2=*GlbMatTable tbl) -> ret0=REGI_OK|err
align 4
_build_mat_table:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(M: u64, upper: u64, mat_bytes: u64, map_sz: u64, map_base: u64, mat_tok: i64, idx: u64, uri_cur: u64, meta_p: u64, pbr_t: i64, tex_ref: i64, uri_tok: i64, err: i64), align 16
			let docp @ abi.s0, tbl @ abi.s1, texs @ abi.s2, imgs @ abi.s3, mats_t @ abi.s4
			docp = a0
			mats_t = a1
			tbl = a2
			texs = -1
			imgs = -1
			t0 = 0
			mem64[stack + frame.M] = t0
			mem64[stack + frame.upper] = t0
			mem64[stack + frame.mat_bytes] = t0
			mem64[stack + frame.map_sz] = t0
			mem64[stack + frame.map_base] = t0
			mem64[stack + frame.mat_tok] = t0
			mem64[stack + frame.idx] = t0
			mem64[stack + frame.uri_cur] = t0
			mem64[stack + frame.meta_p] = t0
			mem64[stack + frame.pbr_t] = t0
			mem64[stack + frame.tex_ref] = t0
			mem64[stack + frame.uri_tok] = t0
			mem64[stack + frame.err] = t0

			if tbl ~= 0 then
				a0 = tbl
				a1 = GlbMatTable.SIZE
				invoke mem.zero
			end
			if docp == 0 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.err] = t0
			end
			if tbl == 0 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.err] = t0
			end
			if mats_t <s 0 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.err] = t0
			end

			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				// Count materials from JsonToken[mats_tok].size
				t0 = mats_t
				t1 = js.JsonToken.SIZE
				t0 *= t1
				t1 = mem64[docp + js.JsonDoc.tokens]
				t0 += t1
				t1 = mem8[t0 + js.JsonToken.kind]
				a3 = js.JSON_ARRAY
				if t1 == a3 then
					t0 = mem32[t0 + js.JsonToken.size]
					mem64[stack + frame.M] = t0
				else
					t0 = abi0.REGI_ERR_INVAL
					mem64[stack + frame.err] = t0
				end
			end

			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				t0 = mem64[stack + frame.M]
				if t0 >u 0 then
					a0 = docp
					a1 = 0
					addr @a2, s_k_textures
					invoke js.object_get
					texs = r0
					a0 = docp
					a1 = 0
					addr @a2, s_k_images
					invoke js.object_get
					imgs = r0

					// Pass 1: measure upper bound of URI bytes (raw string lengths + NULs + sentinel)
					t0 = 1
					mem64[stack + frame.upper] = t0
					a0 = docp
					a1 = mats_t
					invoke js.first_child
					mem64[stack + frame.mat_tok] = r0
					t0 = 0
					mem64[stack + frame.idx] = t0
					t1 = mem64[stack + frame.M]
					while t0 <u t1 do
						t0 = mem64[stack + frame.mat_tok]
						if t0 <s 0 then
							break
						end
						// Base color texture URI
						a0 = docp
						a1 = mem64[stack + frame.mat_tok]
						addr @a2, s_k_pbr
						invoke js.object_get
						mem64[stack + frame.pbr_t] = r0
						t0 = mem64[stack + frame.pbr_t]
						if t0 >=s 0 then
							a0 = docp
							a1 = t0
							addr @a2, s_k_baseColorTex
							invoke js.object_get
							if r0 >=s 0 then
								a1 = r0
								a0 = docp
								a2 = texs
								a3 = imgs
								invoke _tex_uri_tok
								mem64[stack + frame.uri_tok] = r0
								t0 = mem64[stack + frame.uri_tok]
								if t0 >=s 0 then
									a0 = docp
									a1 = t0
									invoke _uri_tok_weight
									t1 = mem64[stack + frame.upper]
									t0 = t1
									t0 += r0
									if t0 <u t1 then
										t0 = abi0.REGI_ERR_CAP
										mem64[stack + frame.err] = t0
										break
									end
									movi @t1, 0xFFFFFFFF
									if t0 >u t1 then
										t0 = abi0.REGI_ERR_CAP
										mem64[stack + frame.err] = t0
										break
									end
									mem64[stack + frame.upper] = t0
								end
							end
						end
						// Normal texture URI
						a0 = docp
						a1 = mem64[stack + frame.mat_tok]
						addr @a2, s_k_normalTexture
						invoke js.object_get
						if r0 >=s 0 then
							a1 = r0
							a0 = docp
							a2 = texs
							a3 = imgs
							invoke _tex_uri_tok
							mem64[stack + frame.uri_tok] = r0
							t0 = mem64[stack + frame.uri_tok]
							if t0 >=s 0 then
								a0 = docp
								a1 = t0
								invoke _uri_tok_weight
								t1 = mem64[stack + frame.upper]
								t0 = t1
								t0 += r0
								if t0 <u t1 then
									t0 = abi0.REGI_ERR_CAP
									mem64[stack + frame.err] = t0
									break
								end
								movi @t1, 0xFFFFFFFF
								if t0 >u t1 then
									t0 = abi0.REGI_ERR_CAP
									mem64[stack + frame.err] = t0
									break
								end
								mem64[stack + frame.upper] = t0
							end
						end
						a0 = docp
						a1 = mem64[stack + frame.mat_tok]
						invoke js.next
						mem64[stack + frame.mat_tok] = r0
						t0 = mem64[stack + frame.idx]
						t0 += 1
						mem64[stack + frame.idx] = t0
						t1 = mem64[stack + frame.M]
					end

					t0 = mem64[stack + frame.err]
					if t0 == 0 then
						// Layout: align16(M * 32) + uri_upper bytes, page-aligned single mmap
						t0 = mem64[stack + frame.M]
						t0 <<= 5
						t0 += 15
						movi @t1, 0xFFFFFFFFFFFFFFF0
						t0 &= t1
						mem64[stack + frame.mat_bytes] = t0
						t1 = mem64[stack + frame.upper]
						a0 = t0
						a0 += t1
						if a0 <u t0 then
							t0 = abi0.REGI_ERR_CAP
							mem64[stack + frame.err] = t0
						else
							a0 += 4095
							movi @t1, 0xFFFFFFFFFFFFF000
							a0 &= t1
							if a0 == 0 then
								t0 = abi0.REGI_ERR_CAP
								mem64[stack + frame.err] = t0
							else
								mem64[stack + frame.map_sz] = a0
								invoke vm.alloc_rw
								if r0 == 0 then
									t0 = abi0.REGI_ERR_OOM
									mem64[stack + frame.err] = t0
								else
									mem64[stack + frame.map_base] = r0

									// Initialize GlbMatTable header
									t0 = mem64[stack + frame.M]
									mem32[tbl + GlbMatTable.count] = t0:32
									t0 = r0
									mem64[tbl + GlbMatTable.mats_ptr] = t0
									t1 = mem64[stack + frame.mat_bytes]
									t0 += t1
									mem64[tbl + GlbMatTable.uri_buf] = t0
									t0 = 0
									mem64[tbl + GlbMatTable.uri_len] = t0
									t0 = mem64[stack + frame.map_base]
									mem64[tbl + GlbMatTable.map_base] = t0
									t0 = mem64[stack + frame.map_sz]
									mem64[tbl + GlbMatTable.map_len] = t0

									// Pass 2: parse all M materials and unescape URIs into uri_buf (offset 0 is NUL sentinel)
									t0 = 1
									mem64[stack + frame.uri_cur] = t0
									a0 = docp
									a1 = mats_t
									invoke js.first_child
									mem64[stack + frame.mat_tok] = r0
									t0 = 0
									mem64[stack + frame.idx] = t0
									t1 = mem64[stack + frame.M]
									while t0 <u t1 do
										t0 = mem64[stack + frame.mat_tok]
										if t0 <s 0 then
											break
										end
										t0 = mem64[stack + frame.idx]
										t0 <<= 5
										t1 = mem64[tbl + GlbMatTable.mats_ptr]
										t0 += t1
										mem64[stack + frame.meta_p] = t0
										a0 = docp
										a1 = mem64[stack + frame.mat_tok]
										a2 = t0
										invoke _parse_mat_meta

										// Base color texture URI
										a0 = docp
										a1 = mem64[stack + frame.mat_tok]
										addr @a2, s_k_pbr
										invoke js.object_get
										mem64[stack + frame.pbr_t] = r0
										t0 = mem64[stack + frame.pbr_t]
										if t0 >=s 0 then
											a0 = docp
											a1 = t0
											addr @a2, s_k_baseColorTex
											invoke js.object_get
											mem64[stack + frame.tex_ref] = r0
											t0 = mem64[stack + frame.tex_ref]
											if t0 >=s 0 then
												a1 = t0
												a0 = docp
												a2 = texs
												a3 = imgs
												invoke _tex_uri_tok
												mem64[stack + frame.uri_tok] = r0
												t0 = mem64[stack + frame.uri_tok]
												if t0 >=s 0 then
													a3 = mem64[stack + frame.map_sz]
													t0 = mem64[stack + frame.mat_bytes]
													a3 -= t0
													t0 = mem64[stack + frame.uri_cur]
													a3 -= t0
													if a3 >u 0 then
														a3 -= 1
														a2 = mem64[tbl + GlbMatTable.uri_buf]
														a2 += t0
														a1 = mem64[stack + frame.uri_tok]
														a0 = docp
														invoke js.unescape
														if r0 >=s 0 then
															t1 = mem64[stack + frame.uri_cur]
															a1 = mem64[stack + frame.meta_p]
															mem32[a1 + GlbMatMeta.base_uri_off] = t1:32
															mem32[a1 + GlbMatMeta.base_uri_len] = r0:32
															a2 = mem64[tbl + GlbMatTable.uri_buf]
															a2 += t1
															t0 = 0
															mem8[a2 + r0] = t0
															t1 += r0
															t1 += 1
															mem64[stack + frame.uri_cur] = t1
														end
													end
												end
											end
										end

										// Normal texture URI
										a0 = docp
										a1 = mem64[stack + frame.mat_tok]
										addr @a2, s_k_normalTexture
										invoke js.object_get
										mem64[stack + frame.tex_ref] = r0
										t0 = mem64[stack + frame.tex_ref]
										if t0 >=s 0 then
											a1 = t0
											a0 = docp
											a2 = texs
											a3 = imgs
											invoke _tex_uri_tok
											mem64[stack + frame.uri_tok] = r0
											t0 = mem64[stack + frame.uri_tok]
											if t0 >=s 0 then
												a3 = mem64[stack + frame.map_sz]
												t0 = mem64[stack + frame.mat_bytes]
												a3 -= t0
												t0 = mem64[stack + frame.uri_cur]
												a3 -= t0
												if a3 >u 0 then
													a3 -= 1
													a2 = mem64[tbl + GlbMatTable.uri_buf]
													a2 += t0
													a1 = mem64[stack + frame.uri_tok]
													a0 = docp
													invoke js.unescape
													if r0 >=s 0 then
														t1 = mem64[stack + frame.uri_cur]
														a1 = mem64[stack + frame.meta_p]
														mem32[a1 + GlbMatMeta.norm_uri_off] = t1:32
														mem32[a1 + GlbMatMeta.norm_uri_len] = r0:32
														a2 = mem64[tbl + GlbMatTable.uri_buf]
														a2 += t1
														t0 = 0
														mem8[a2 + r0] = t0
														t1 += r0
														t1 += 1
														mem64[stack + frame.uri_cur] = t1
													end
												end
											end
										end

										a0 = docp
										a1 = mem64[stack + frame.mat_tok]
										invoke js.next
										mem64[stack + frame.mat_tok] = r0
										t0 = mem64[stack + frame.idx]
										t0 += 1
										mem64[stack + frame.idx] = t0
										t1 = mem64[stack + frame.M]
									end
									t0 = mem64[stack + frame.uri_cur]
									mem64[tbl + GlbMatTable.uri_len] = t0
								end
							end
						end
					end
				end
			end
			r0 = mem64[stack + frame.err]
		end
		ret
	end

// _build_node_table(arg0=*JsonDoc, arg1=nodes_tok) -> ret0=*GlbNodeTable|0
// Parses nodes[] (mesh, skin, children, translation/rotation/scale or matrix) and scenes[scene].nodes[],
// computes column-major 4x4 world matrices and 3x3 determinant sign (flip_winding when det < 0).
align 4
_build_node_table:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tv: u8[24], rq: u8[32], sv: u8[24], m3: u8[72], ncnt: u64, map_sz: u64, n_tok: i64, sub_t: i64, k: u64, pass: u64, all_done: u64, got_root: u64, scene_i: u64), align 16
			let docp @ abi.s0, nodes_t @ abi.s1, tbl @ abi.s2, idx @ abi.s3, cur @ abi.s4
			docp = a0
			nodes_t = a1
			tbl = 0

			// Read node_count from JsonToken[nodes_t].size
			t0 = nodes_t
			t1 = js.JsonToken.SIZE
			t0 *= t1
			t1 = mem64[docp + js.JsonDoc.tokens]
			t1 += t0
			t0 = mem32[t1 + js.JsonToken.size]
			mem64[stack + frame.ncnt] = t0

			if t0 >u 0 then
				// Allocate single mmap: 128 B header + align16(12 * N) + 256 * N (local_m + world_m)
				a0 = t0
				a1 = 12
				a0 *= a1
				a0 += 15
				movi @a1, 0xFFFFFFFFFFFFFFF0
				a0 &= a1
				a1 = t0
				a1 <<= 8                            // 256 * N
				a0 += a1
				a0 += 128
				a0 += 4095
				movi @a1, 0xFFFFFFFFFFFFF000
				a0 &= a1
				mem64[stack + frame.map_sz] = a0
				invoke vm.alloc_rw
				if r0 ~= 0 then
					tbl = r0
					t0 = mem64[stack + frame.ncnt]
					mem64[tbl + GlbNodeTable.node_count] = t0
					t1 = 0
					mem64[tbl + GlbNodeTable.inst_count] = t1
					t1 = mem64[stack + frame.map_sz]
					mem64[tbl + GlbNodeTable.map_size] = t1

					// Slice sub-arrays inside tbl
					cur = tbl
					cur += 128
					mem64[tbl + GlbNodeTable.parent_p] = cur
					t1 = t0
					t1 <<= 2
					cur += t1
					mem64[tbl + GlbNodeTable.mesh_idx_p] = cur
					cur += t1
					mem64[tbl + GlbNodeTable.active_p] = cur
					cur += t0
					mem64[tbl + GlbNodeTable.has_skin_p] = cur
					cur += t0
					mem64[tbl + GlbNodeTable.wdone_p] = cur
					cur += t0
					mem64[tbl + GlbNodeTable.flip_p] = cur
					cur += t0
					cur += 15
					movi @t1, 0xFFFFFFFFFFFFFFF0
					cur &= t1
					mem64[tbl + GlbNodeTable.local_m_p] = cur
					t1 = t0
					t1 <<= 7                        // 128 * N
					cur += t1
					mem64[tbl + GlbNodeTable.world_m_p] = cur

					// Initialize parent[] = -1, mesh_idx[] = -1
					a0 = mem64[tbl + GlbNodeTable.parent_p]
					a1 = 0xFF
					a2 = t0
					a2 <<= 3                        // parent + mesh_idx = 8 * N
					invoke mem.set

					// 1. Parse each node i = 0 .. N-1
					a0 = docp
					a1 = nodes_t
					invoke js.first_child
					mem64[stack + frame.n_tok] = r0
					idx = 0
					t1 = mem64[stack + frame.ncnt]
					while idx <u t1 do
						t0 = mem64[stack + frame.n_tok]
						if t0 <s 0 then
							break
						end

						// mesh
						a0 = docp
						a1 = t0
						addr @a2, s_k_mesh
						invoke js.object_get
						if r0 >=s 0 then
							a1 = r0
							a0 = docp
							invoke js.as_u32
							if r0 ~= 0 then
								t1 = r1
								t0 = idx
								t0 <<= 2
								a3 = mem64[tbl + GlbNodeTable.mesh_idx_p]
								mem32[a3 + t0] = t1:32
							end
						end

						// skin
						a0 = docp
						a1 = mem64[stack + frame.n_tok]
						addr @a2, s_k_skin
						invoke js.object_get
						if r0 >=s 0 then
							a2 = mem64[tbl + GlbNodeTable.has_skin_p]
							t0 = 1
							mem8[a2 + idx] = t0
						end

						// children -> parent[child] = idx
						a0 = docp
						a1 = mem64[stack + frame.n_tok]
						addr @a2, s_k_children
						invoke js.object_get
						if r0 >=s 0 then
							a1 = r0
							a0 = docp
							invoke js.first_child
							cur = r0
							while cur >=s 0 do
								a0 = docp
								a1 = cur
								invoke js.as_u32
								if r0 ~= 0 then
									t0 = mem64[stack + frame.ncnt]
									if r1 <u t0 then
										t1 = r1
										t1 <<= 2
										a2 = mem64[tbl + GlbNodeTable.parent_p]
										mem32[a2 + t1] = idx:32
									end
								end
								a0 = docp
								a1 = cur
								invoke js.next
								cur = r0
							end
						end

						// Local transform: matrix (16 column-major f64) OR TRS (translation, rotation, scale)
						a0 = docp
						a1 = mem64[stack + frame.n_tok]
						addr @a2, s_k_matrix
						invoke js.object_get
						mem64[stack + frame.sub_t] = r0
						if r0 >=s 0 then
							// Initialize local_m[idx] to identity first in case matrix has < 16 entries
							a0 = idx
							a0 <<= 7
							t0 = mem64[tbl + GlbNodeTable.local_m_p]
							a0 += t0
							invoke m3d.mat4_identity

							t0 = 0
							mem64[stack + frame.k] = t0
							while t0 <u 16 do
								a0 = docp
								a1 = mem64[stack + frame.sub_t]
								a2 = t0
								invoke js.array_get
								if r0 <s 0 then
									break
								end
								a1 = r0
								a0 = docp
								invoke js.as_f64_bits
								if r1 ~= 0 then
									a2 = idx
									a2 <<= 7
									t1 = mem64[tbl + GlbNodeTable.local_m_p]
									a2 += t1
									t0 = mem64[stack + frame.k]
									t0 <<= 3
									mem64[a2 + t0] = r0
								end
								t0 = mem64[stack + frame.k]
								t0 += 1
								mem64[stack + frame.k] = t0
							end
						else
							// Default T=(0,0,0), R=(0,0,0,1), S=(1,1,1)
							addr_stack @a0, frame.tv
							t0 = fm.F64_ZERO
							mem64[a0 + 0] = t0
							mem64[a0 + 8] = t0
							mem64[a0 + 16] = t0
							addr_stack @a0, frame.rq
							mem64[a0 + 0] = t0
							mem64[a0 + 8] = t0
							mem64[a0 + 16] = t0
							movi @t0, fm.F64_ONE
							mem64[a0 + 24] = t0
							addr_stack @a0, frame.sv
							mem64[a0 + 0] = t0
							mem64[a0 + 8] = t0
							mem64[a0 + 16] = t0

							// translation[0..2]
							a0 = docp
							a1 = mem64[stack + frame.n_tok]
							addr @a2, s_k_translation
							invoke js.object_get
							mem64[stack + frame.sub_t] = r0
							if r0 >=s 0 then
								t0 = 0
								mem64[stack + frame.k] = t0
								while t0 <u 3 do
									a0 = docp
									a1 = mem64[stack + frame.sub_t]
									a2 = t0
									invoke js.array_get
									if r0 >=s 0 then
										a1 = r0
										a0 = docp
										invoke js.as_f64_bits
										if r1 ~= 0 then
											t0 = mem64[stack + frame.k]
											t0 <<= 3
											addr_stack @a2, frame.tv
											mem64[a2 + t0] = r0
										end
									end
									t0 = mem64[stack + frame.k]
									t0 += 1
									mem64[stack + frame.k] = t0
								end
							end

							// rotation[0..3] (glTF xyzw)
							a0 = docp
							a1 = mem64[stack + frame.n_tok]
							addr @a2, s_k_rotation
							invoke js.object_get
							mem64[stack + frame.sub_t] = r0
							if r0 >=s 0 then
								t0 = 0
								mem64[stack + frame.k] = t0
								while t0 <u 4 do
									a0 = docp
									a1 = mem64[stack + frame.sub_t]
									a2 = t0
									invoke js.array_get
									if r0 >=s 0 then
										a1 = r0
										a0 = docp
										invoke js.as_f64_bits
										if r1 ~= 0 then
											t0 = mem64[stack + frame.k]
											t0 <<= 3
											addr_stack @a2, frame.rq
											mem64[a2 + t0] = r0
										end
									end
									t0 = mem64[stack + frame.k]
									t0 += 1
									mem64[stack + frame.k] = t0
								end
							end

							// scale[0..2]
							a0 = docp
							a1 = mem64[stack + frame.n_tok]
							addr @a2, s_k_scale
							invoke js.object_get
							mem64[stack + frame.sub_t] = r0
							if r0 >=s 0 then
								t0 = 0
								mem64[stack + frame.k] = t0
								while t0 <u 3 do
									a0 = docp
									a1 = mem64[stack + frame.sub_t]
									a2 = t0
									invoke js.array_get
									if r0 >=s 0 then
										a1 = r0
										a0 = docp
										invoke js.as_f64_bits
										if r1 ~= 0 then
											t0 = mem64[stack + frame.k]
											t0 <<= 3
											addr_stack @a2, frame.sv
											mem64[a2 + t0] = r0
										end
									end
									t0 = mem64[stack + frame.k]
									t0 += 1
									mem64[stack + frame.k] = t0
								end
							end

							a0 = idx
							a0 <<= 7
							t0 = mem64[tbl + GlbNodeTable.local_m_p]
							a0 += t0
							addr_stack @a1, frame.tv
							addr_stack @a2, frame.rq
							addr_stack @a3, frame.sv
							invoke m3d.mat4_from_trs
						end

						a0 = docp
						a1 = mem64[stack + frame.n_tok]
						invoke js.next
						mem64[stack + frame.n_tok] = r0
						idx += 1
						t1 = mem64[stack + frame.ncnt]
					end

					// 2. Mark active scene roots from scenes[scene].nodes[] (fallback: all root nodes)
					t0 = 0
					mem64[stack + frame.got_root] = t0
					mem64[stack + frame.scene_i] = t0

					a0 = docp
					a1 = 0
					addr @a2, s_k_scene
					invoke js.object_get
					if r0 >=s 0 then
						a1 = r0
						a0 = docp
						invoke js.as_u32
						if r0 ~= 0 then
							mem64[stack + frame.scene_i] = r1
						end
					end

					a0 = docp
					a1 = 0
					addr @a2, s_k_scenes
					invoke js.object_get
					if r0 >=s 0 then
						a1 = r0
						a0 = docp
						a2 = mem64[stack + frame.scene_i]
						invoke js.array_get
						if r0 >=s 0 then
							a1 = r0
							a0 = docp
							addr @a2, s_k_nodes
							invoke js.object_get
							if r0 >=s 0 then
								a1 = r0
								a0 = docp
								invoke js.first_child
								cur = r0
								while cur >=s 0 do
									a0 = docp
									a1 = cur
									invoke js.as_u32
									if r0 ~= 0 then
										t0 = mem64[stack + frame.ncnt]
										if r1 <u t0 then
											t0 = r1
											a3 = mem64[tbl + GlbNodeTable.active_p]
											t1 = 1
											mem8[a3 + t0] = t1
											mem64[stack + frame.got_root] = t1
										end
									end
									a0 = docp
									a1 = cur
									invoke js.next
									cur = r0
								end
							end
						end
					end

					t0 = mem64[stack + frame.got_root]
					if t0 == 0 then
						idx = 0
						t1 = mem64[stack + frame.ncnt]
						while idx <u t1 do
							t0 = idx
							t0 <<= 2
							a2 = mem64[tbl + GlbNodeTable.parent_p]
							a0 = mem32[a2 + t0]
							if a0 >=u t1 then
								a2 = mem64[tbl + GlbNodeTable.active_p]
								a1 = 1
								mem8[a2 + idx] = a1
							end
							idx += 1
						end
					end

					// 3. Iteratively resolve world_m[i] & propagate active flag (up to 64 hierarchy levels)
					t0 = 0
					mem64[stack + frame.pass] = t0
					while t0 <u 64 do
						t1 = 1
						mem64[stack + frame.all_done] = t1
						idx = 0
						cur = mem64[stack + frame.ncnt]
						while idx <u cur do
							a2 = mem64[tbl + GlbNodeTable.wdone_p]
							t1 = mem8[a2 + idx]
							if t1 == 0 then
								t0 = idx
								t0 <<= 2
								a2 = mem64[tbl + GlbNodeTable.parent_p]
								t1 = mem32[a2 + t0]
								if t1 >=u cur then
									// Root node: world_m[idx] = local_m[idx]
									t0 = idx
									t0 <<= 7
									a0 = mem64[tbl + GlbNodeTable.world_m_p]
									a0 += t0
									a1 = mem64[tbl + GlbNodeTable.local_m_p]
									a1 += t0
									a2 = 128
									invoke mem.copy
									a2 = mem64[tbl + GlbNodeTable.wdone_p]
									t0 = 1
									mem8[a2 + idx] = t0
								else
									a2 = mem64[tbl + GlbNodeTable.wdone_p]
									a0 = mem8[a2 + t1]
									if a0 ~= 0 then
										// world_m[idx] = world_m[parent] * local_m[idx]
										a2 = mem64[tbl + GlbNodeTable.active_p]
										a0 = mem8[a2 + t1]
										if a0 ~= 0 then
											mem8[a2 + idx] = a0
										end
										t0 = t1
										t0 <<= 7
										a1 = mem64[tbl + GlbNodeTable.world_m_p]
										a1 += t0
										t0 = idx
										t0 <<= 7
										a0 = mem64[tbl + GlbNodeTable.world_m_p]
										a0 += t0
										a2 = mem64[tbl + GlbNodeTable.local_m_p]
										a2 += t0
										invoke m3d.mat4_mul
										a2 = mem64[tbl + GlbNodeTable.wdone_p]
										t0 = 1
										mem8[a2 + idx] = t0
									else
										t0 = 0
										mem64[stack + frame.all_done] = t0
									end
								end
							end
							idx += 1
						end
						t0 = mem64[stack + frame.all_done]
						if t0 ~= 0 then
							break
						end
						t0 = mem64[stack + frame.pass]
						t0 += 1
						mem64[stack + frame.pass] = t0
					end

					// 4. Finalize per-node world_m (cycle fallback, skin identity per glTF §3.7.3.1),
					//    compute det(3x3) < 0 winding-flip flag, and count active mesh instances
					idx = 0
					cur = mem64[stack + frame.ncnt]
					while idx <u cur do
						a2 = mem64[tbl + GlbNodeTable.wdone_p]
						t0 = mem8[a2 + idx]
						if t0 == 0 then
							t0 = idx
							t0 <<= 7
							a0 = mem64[tbl + GlbNodeTable.world_m_p]
							a0 += t0
							a1 = mem64[tbl + GlbNodeTable.local_m_p]
							a1 += t0
							a2 = 128
							invoke mem.copy
						end

						a2 = mem64[tbl + GlbNodeTable.has_skin_p]
						t0 = mem8[a2 + idx]
						if t0 ~= 0 then
							// Skinned mesh node transform is ignored per glTF 2.0 spec §3.7.3.1
							t0 = idx
							t0 <<= 7
							a0 = mem64[tbl + GlbNodeTable.world_m_p]
							a0 += t0
							invoke m3d.mat4_identity
							a2 = mem64[tbl + GlbNodeTable.flip_p]
							t0 = 0
							mem8[a2 + idx] = t0
						else
							// Extract upper-left 3x3 of column-major world_m[idx] into m3 & check det < 0
							t0 = idx
							t0 <<= 7
							a1 = mem64[tbl + GlbNodeTable.world_m_p]
							a1 += t0
							addr_stack @a0, frame.m3
							t0 = mem64[a1 + 0]
							mem64[a0 + 0] = t0
							t0 = mem64[a1 + 8]
							mem64[a0 + 8] = t0
							t0 = mem64[a1 + 16]
							mem64[a0 + 16] = t0
							t0 = mem64[a1 + 32]
							mem64[a0 + 24] = t0
							t0 = mem64[a1 + 40]
							mem64[a0 + 32] = t0
							t0 = mem64[a1 + 48]
							mem64[a0 + 40] = t0
							t0 = mem64[a1 + 64]
							mem64[a0 + 48] = t0
							t0 = mem64[a1 + 72]
							mem64[a0 + 56] = t0
							t0 = mem64[a1 + 80]
							mem64[a0 + 64] = t0
							invoke m3d.mat3_det
							a0 := r0
							a1 = fm.F64_ZERO
							invoke fm.cmp_lt
							a2 = mem64[tbl + GlbNodeTable.flip_p]
							mem8[a2 + idx] = r0
						end

						// Count active mesh-bearing nodes
						a2 = mem64[tbl + GlbNodeTable.active_p]
						t0 = mem8[a2 + idx]
						if t0 ~= 0 then
							t0 = idx
							t0 <<= 2
							a2 = mem64[tbl + GlbNodeTable.mesh_idx_p]
							t1 = mem32[a2 + t0]
							movi @a0, 0xFFFFFFFF
							if t1 ~= a0 then
								t0 = mem64[tbl + GlbNodeTable.inst_count]
								t0 += 1
								mem64[tbl + GlbNodeTable.inst_count] = t0
							end
						end

						idx += 1
					end

					// If no active node references a mesh, free table and return 0 (fallback to meshes[])
					t0 = mem64[tbl + GlbNodeTable.inst_count]
					if t0 == 0 then
						a0 = tbl
						a1 = mem64[tbl + GlbNodeTable.map_size]
						invoke vm.free
						tbl = 0
					end
				end
			end

			r0 = tbl
		end
		ret
	end

// _parse_json_arena(arg0=*u8 json, arg1=len, arg2=*JsonDoc doc) -> ret0=1 ok / 0 fail
// Dynamically doubles the token arena on capacity exhaustion; frees failed arenas before retry.
align 4
_parse_json_arena:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(bytes: u64, p: u64, ok: u64), align 16
			let src @ abi.s0, jlen @ abi.s1, docp @ abi.s2, cap @ abi.s3
			src = a0
			jlen = a1
			docp = a2
			movi @t0, GLB_TOK_INIT_CAP
			cap = t0
			t0 = 0
			mem64[stack + frame.bytes] = t0
			mem64[stack + frame.p] = t0
			mem64[stack + frame.ok] = t0

			t0 = 1
			while t0 ~= 0 do
				t0 = cap
				t1 = js.JsonToken.SIZE
				t0 *= t1
				t0 += 4095
				movi @t1, 0xFFFFFFFFFFFFF000
				t0 &= t1
				mem64[stack + frame.bytes] = t0

				a0 = t0
				invoke vm.alloc_rw
				if r0 == 0 then
					t0 = 0
				else
					mem64[stack + frame.p] = r0
					a0 = src
					a1 = jlen
					a2 = mem64[stack + frame.p]
					a3 = cap
					a4 = docp
					invoke js.parse
					if r0 ~= 0 then
						t0 = 1
						mem64[stack + frame.ok] = t0
						t0 = 0
					else
						a0 = mem64[stack + frame.p]
						a1 = mem64[stack + frame.bytes]
						invoke vm.free
						// Distinguish syntax error from token-arena exhaustion before doubling
						t0 = 0
						if cap <u jlen then
							movi @t1, 0x3FFFFFFF
							if cap <=u t1 then
								a0 = src
								a1 = jlen
								invoke js.validate
								if r0 ~= 0 then
									cap <<= 1
									t0 = 1
								else
									t0 = 0
								end
							end
						end
					end
				end
			end
			r0 = mem64[stack + frame.ok]
		end
		ret
	end

// ---- 1. glTF 2.0 .glb Binary Mesh + Node Hierarchy + PBR Material + UV + Skin Importer ----
align 4
import_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		a3 = 0
		tail_invoke import_mesh_ex
	end

align 4
import_mesh_ex:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(doc: u8[32], chunks: u8[32], abuf: u64[4], p_in: u8[24], p_out: u8[24], d_p: u64, d_len: u64, j_p: u64, j_len: u64, bin_p: u64, bin_len: u64, tok_p: u64, tok_cap: u64, tok_bytes: u64, meshes_t: i64, accs_t: i64, bvs_t: i64, nodes_t: i64, mats_t: i64, sjoints_t: i64, ntbl_p: u64, ni: u64, cur_wm: u64, cur_flip: u64, cur_skin: u64, got_mat: u64, has_pmat: u64, m_tok: i64, pr_tok: i64, attr_t: i64, pos_acc: i64, uv_acc: i64, jnt_acc: i64, wgt_acc: i64, idx_acc: i64, vcnt: u64, icnt: u64, tot_v: u64, tot_t: u64, base_v: u64, vi: u64, i0: u64, i1: u64, i2: u64, vx: u64, vy: u64, vz: u64, ex_p: u64, jcnt: u64, ibm_acc: i64, prim_mat: u64, res: i64, mats_out: u64, tex_tc: u64, has_uv4: u64, uv_ch: u64, uv_key: u8[16]), align 16
			let mp @ abi.s0, docp @ abi.s1, cur @ abi.s2, pass @ abi.s3
			mem64[stack + frame.d_p] = a0
			mem64[stack + frame.d_len] = a1
			mp = a2
			mem64[stack + frame.mats_out] = a3
			t0 = 0
			mem64[stack + frame.tok_p] = t0
			mem64[stack + frame.tok_bytes] = t0
			mem64[stack + frame.tok_cap] = t0
			mem64[stack + frame.tex_tc] = t0
			mem64[stack + frame.has_uv4] = t0
			if a3 ~= 0 then
				a0 = a3
				a1 = GlbMatTable.SIZE
				invoke mem.zero
			end
			addr_stack @docp, frame.doc
			t0 = abi0.REGI_ERR_INVAL
			mem64[stack + frame.res] = t0
			t0 = 0
			mem64[stack + frame.ex_p] = t0
			mem64[stack + frame.jcnt] = t0
			mem64[stack + frame.ntbl_p] = t0
			mem64[stack + frame.got_mat] = t0
			t0 = -1
			mem64[stack + frame.ibm_acc] = t0
			mem64[stack + frame.nodes_t] = t0
			mem64[stack + frame.mats_t] = t0
			mem64[stack + frame.sjoints_t] = t0

			a0 = mem64[stack + frame.d_p]
			a1 = mem64[stack + frame.d_len]
			addr_stack @a2, frame.chunks
			invoke iou.parse_glb_chunks
			if r0 ~= 0 then
				addr_stack @t1, frame.chunks
				t0 = mem64[t1 + iou.GlbChunks.bin_ptr]
				if t0 ~= 0 then
					mem64[stack + frame.bin_p] = t0
					t0 = mem64[t1 + iou.GlbChunks.bin_len]
					mem64[stack + frame.bin_len] = t0
					t0 = mem64[t1 + iou.GlbChunks.json_ptr]
					mem64[stack + frame.j_p] = t0
					t0 = mem64[t1 + iou.GlbChunks.json_len]
					mem64[stack + frame.j_len] = t0

					// Dynamic JSON token arena: starts at 16,384 tokens, doubles on capacity exhaustion
					a0 = mem64[stack + frame.j_p]
					a1 = mem64[stack + frame.j_len]
					a2 = docp
					invoke _parse_json_arena
					if r0 ~= 0 then
						t0 = mem64[docp + js.JsonDoc.tokens]
						mem64[stack + frame.tok_p] = t0
						t0 = mem32[docp + js.JsonDoc.cap]
						mem64[stack + frame.tok_cap] = t0
						t1 = js.JsonToken.SIZE
						t0 *= t1
						t0 += 4095
						movi @t1, 0xFFFFFFFFFFFFF000
						t0 &= t1
						mem64[stack + frame.tok_bytes] = t0
						t0 = mem32[docp + js.JsonDoc.count]
						if t0 >u 0 then
							a0 = docp
							a1 = 0
							addr @a2, s_k_meshes
							invoke js.object_get
							mem64[stack + frame.meshes_t] = r0
							a0 = docp
							a1 = 0
							addr @a2, s_k_accessors
							invoke js.object_get
							mem64[stack + frame.accs_t] = r0
							a0 = docp
							a1 = 0
							addr @a2, s_k_bufferViews
							invoke js.object_get
							mem64[stack + frame.bvs_t] = r0

							// Optional nodes + materials + skins[0].joints & inverseBindMatrices
							a0 = docp
							a1 = 0
							addr @a2, s_k_nodes
							invoke js.object_get
							mem64[stack + frame.nodes_t] = r0

							a0 = docp
							a1 = 0
							addr @a2, s_k_materials
							invoke js.object_get
							mem64[stack + frame.mats_t] = r0

							// Optional multi-material metadata/URI table
							t0 = mem64[stack + frame.mats_out]
							if t0 ~= 0 then
								t1 = mem64[stack + frame.mats_t]
								if t1 >=s 0 then
									a0 = docp
									a1 = t1
									a2 = t0
									invoke _build_mat_table
									if r0 ~= 0 then
										mem64[stack + frame.res] = r0
										t0 = -1
										mem64[stack + frame.meshes_t] = t0
										mem64[stack + frame.nodes_t] = t0
									end
								end
							end

							a0 = docp
							a1 = 0
							addr @a2, s_k_skins
							invoke js.object_get
							if r0 >=s 0 then
								a1 = r0
								a0 = docp
								a2 = 0
								invoke js.array_get
								if r0 >=s 0 then
									mem64[stack + frame.m_tok] = r0
									a1 = r0
									a0 = docp
									addr @a2, s_k_joints
									invoke js.object_get
									mem64[stack + frame.sjoints_t] = r0

									a0 = docp
									a1 = mem64[stack + frame.m_tok]
									addr @a2, s_k_ibms
									invoke js.object_get
									if r0 >=s 0 then
										a1 = r0
										a0 = docp
										invoke js.as_u32
										if r0 ~= 0 then
											a2 := r1
											a0 = docp
											a1 = mem64[stack + frame.accs_t]
											invoke js.array_get
											mem64[stack + frame.ibm_acc] = r0
											a3 = r0
											a0 = docp
											a1 = -1
											a2 = mem64[stack + frame.bvs_t]
											a4 = 64
											addr_stack @a5, frame.abuf
											invoke iou.resolve_glb_accessor
											addr_stack @t0, frame.abuf
											r0 = mem64[t0 + iou.GlbAccessor.count]
											if r0 >u GLB_MAX_JOINTS then
												r0 = GLB_MAX_JOINTS
											end
											mem64[stack + frame.jcnt] = r0
										end
									end
								end
							end

							// Build world transform & winding-flip table from scene node hierarchy (if present)
							t0 = mem64[stack + frame.nodes_t]
							if t0 >=s 0 then
								a0 = docp
								a1 = t0
								invoke _build_node_table
								mem64[stack + frame.ntbl_p] = r0
							end

							t0 = mem64[stack + frame.meshes_t]
							if t0 >=s 0 then
								t0 = mem64[stack + frame.accs_t]
								if t0 >=s 0 then
									t0 = mem64[stack + frame.bvs_t]
									if t0 >=s 0 then
										t0 = 0
										mem64[stack + frame.tot_v] = t0
										mem64[stack + frame.tot_t] = t0

										pass = 0
										while pass <u 2 do
											if pass == 1 then
												a1 = mem64[stack + frame.tot_v]
												a2 = mem64[stack + frame.tot_t]
												if a1 == 0 then
													break
												end
												movi @t0, 2097152
												if a1 >u t0 then
													t0 = abi0.REGI_ERR_CAP
													mem64[stack + frame.res] = t0
													break
												end
												movi @t0, 4194304
												if a2 >u t0 then
													t0 = abi0.REGI_ERR_CAP
													mem64[stack + frame.res] = t0
													break
												end
												if a1 <u 64 then
													a1 = 64
												end
												if a2 <u 64 then
													a2 = 64
												end
												a0 = mp
												invoke em.init
												if r0 ~= 0 then
													mem64[stack + frame.res] = r0
													break
												end

												// Allocate single mmap for MeshExtra(288) + UVs + RestXYZ + Joints + Weights + IBMs(16K) + bone_names(8K) + world_mats(32K) + joint_map(1K) + optional UV4F(tot_v*32)!
												a0 = mem64[stack + frame.tot_v]
												t0 = mem64[stack + frame.has_uv4]
												if t0 ~= 0 then
													a1 = 80
												else
													a1 = 48
												end
												a0 *= a1
												movi @a1, 65536
												a0 += a1
												a0 += 4095
												movi @a1, 0xFFFFFFFFFFFFF000
												a0 &= a1
												mem64[stack + frame.i0] = a0
												invoke vm.alloc_rw
												if r0 ~= 0 then
													mem64[stack + frame.ex_p] = r0
													cur = r0
													mem64[cur + abi0.MeshExtra.skin_map_p] = cur
													t0 = mem64[stack + frame.i0]
													mem64[cur + abi0.MeshExtra.skin_map_size] = t0
													t0 = mem64[stack + frame.tot_v]
													mem32[cur + abi0.MeshExtra.vert_count] = t0:32
													t1 = mem64[stack + frame.jcnt]
													mem32[cur + abi0.MeshExtra.joint_count] = t1:32
													t1 = -1
													mem32[cur + abi0.MeshExtra.attach_bone_idx] = t1:32

													// Sub-slice pointers inside cur (MeshExtra is 272 B -> start arrays at +288!):
													a0 = cur
													a0 += 288
													mem64[cur + abi0.MeshExtra.uv_u] = a0
													t1 = t0
													t1 <<= 2
													a0 += t1
													mem64[cur + abi0.MeshExtra.uv_v] = a0
													a0 += t1
													mem64[cur + abi0.MeshExtra.rest_xyz] = a0
													a1 = t0
													a2 = 12
													a1 *= a2
													a0 += a1
													mem64[cur + abi0.MeshExtra.joints] = a0
													a1 = t0
													a1 <<= 3
													a0 += a1
													mem64[cur + abi0.MeshExtra.weights] = a0
													a1 = t0
													a1 <<= 4
													a0 += a1
													mem64[cur + abi0.MeshExtra.ibms] = a0
													movi @a1, 16384                 // 256 * 64 B IBMs
													a0 += a1
													mem64[cur + abi0.MeshExtra.bone_names] = a0
													movi @a1, 8192                  // 256 * 32 B bone names
													a0 += a1
													mem64[cur + abi0.MeshExtra.world_mats] = a0
													movi @a1, 32768                 // 256 * 128 B f64 world_mats
													a0 += a1
													mem64[cur + abi0.MeshExtra.joint_map] = a0
													t1 = mem64[stack + frame.has_uv4]
													if t1 ~= 0 then
														movi @a1, 1024              // 256 * 4 B joint_map
														a0 += a1
														mem64[cur + abi0.MeshExtra.uv4_ptr] = a0
													else
														t1 = 0
														mem64[cur + abi0.MeshExtra.uv4_ptr] = t1
													end

													// Attach MeshExtra to EditMesh!
													mem64[mp + abi0.EditMesh.name_off] = cur
													t0 = mem32[mp + abi0.EditMesh.flags]
													t0 |= abi0.MESH_FLAG_HAS_EXTRA
													mem32[mp + abi0.EditMesh.flags] = t0:32

													// Copy IBMs & extract glTF joint bone names from nodes[skins[0].joints[j]].name!
													t0 = mem64[stack + frame.jcnt]
													if t0 >u 0 then
														a0 = docp
														a1 = -1
														a2 = mem64[stack + frame.bvs_t]
														a3 = mem64[stack + frame.ibm_acc]
														a4 = 64
														addr_stack @a5, frame.abuf
														invoke iou.resolve_glb_accessor
														addr_stack @t0, frame.abuf
														a1 = mem64[t0 + 0]
														a2 = mem64[stack + frame.jcnt]
														a2 <<= 6
														t1 = a1
														t1 += a2
														a3 = mem64[stack + frame.bin_len]
														if t1 <=u a3 then
															a0 = mem64[cur + abi0.MeshExtra.ibms]
															t0 = mem64[stack + frame.bin_p]
															a1 += t0
															invoke mem.copy
														end

														// Extract null-terminated bone names (up to 31 chars each) & default joint_map[j] = j
														t0 = mem64[stack + frame.sjoints_t]
														t1 = mem64[stack + frame.nodes_t]
														if t0 >=s 0 then
															if t1 >=s 0 then
																a0 = 0
																mem64[stack + frame.vi] = a0
																a1 = mem64[stack + frame.jcnt]
																while a0 <u a1 do
																	// default joint_map[vi] = vi
																	t0 = a0
																	t0 <<= 2
																	a2 = mem64[cur + abi0.MeshExtra.joint_map]
																	mem32[a2 + t0] = a0:32

																	a2 = a0
																	a0 = docp
																	a1 = mem64[stack + frame.sjoints_t]
																	invoke js.array_get
																	if r0 >=s 0 then
																		a1 = r0
																		a0 = docp
																		invoke js.as_u32
																		if r0 ~= 0 then
																			a2 := r1
																			a0 = docp
																			a1 = mem64[stack + frame.nodes_t]
																			invoke js.array_get
																			if r0 >=s 0 then
																				a1 = r0
																				a0 = docp
																				addr @a2, s_k_name
																				invoke js.object_get
																				if r0 >=s 0 then
																					a1 = r0
																					a0 = docp
																					t0 = mem64[stack + frame.vi]
																					t0 <<= 5
																					a2 = mem64[cur + abi0.MeshExtra.bone_names]
																					a2 += t0
																					a3 = 31
																					invoke js.unescape
																					if r0 >=s 0 then
																						t0 = mem64[stack + frame.vi]
																						t0 <<= 5
																						a2 = mem64[cur + abi0.MeshExtra.bone_names]
																						a2 += t0
																						t1 = 0
																						mem8[a2 + r0] = t1
																					end
																				end
																			end
																		end
																	end

																	a0 = mem64[stack + frame.vi]
																	a0 += 1
																	mem64[stack + frame.vi] = a0
																	a1 = mem64[stack + frame.jcnt]
																end
															end
														end
													end
												end
											end

											// Iterate active mesh-bearing nodes (with world transforms & det<0 winding flip),
											// or fall back to raw meshes[] if no scene node references a mesh.
											t0 = mem64[stack + frame.ntbl_p]
											if t0 ~= 0 then
												t1 = 0
												mem64[stack + frame.ni] = t1
											else
												t1 = 0
												mem64[stack + frame.cur_wm] = t1
												mem64[stack + frame.cur_flip] = t1
												mem64[stack + frame.cur_skin] = t1
												a0 = docp
												a1 = mem64[stack + frame.meshes_t]
												invoke js.first_child
												mem64[stack + frame.m_tok] = r0
											end

											t0 = 1
											while t0 ~= 0 do
												t0 = mem64[stack + frame.ntbl_p]
												if t0 ~= 0 then
													// Advance ni until we find an active node with mesh_idx >= 0
													a0 = mem64[stack + frame.ni]
													a1 = mem64[t0 + GlbNodeTable.node_count]
													t1 = -1
													mem64[stack + frame.m_tok] = t1
													while a0 <u a1 do
														a2 = mem64[t0 + GlbNodeTable.active_p]
														a3 = mem8[a2 + a0]
														if a3 ~= 0 then
															a2 = a0
															a2 <<= 2
															a3 = mem64[t0 + GlbNodeTable.mesh_idx_p]
															a3 = mem32[a3 + a2]
															movi @t1, 0xFFFFFFFF
															if a3 ~= t1 then
																// Found active mesh node a0 -> mesh_idx a3
																mem64[stack + frame.ni] = a0
																a2 = a0
																a2 <<= 7
																a1 = mem64[t0 + GlbNodeTable.world_m_p]
																a1 += a2
																mem64[stack + frame.cur_wm] = a1
																a1 = mem64[t0 + GlbNodeTable.flip_p]
																a1 = mem8[a1 + a0]
																mem64[stack + frame.cur_flip] = a1
																a1 = mem64[t0 + GlbNodeTable.has_skin_p]
																a1 = mem8[a1 + a0]
																mem64[stack + frame.cur_skin] = a1

																a0 = docp
																a1 = mem64[stack + frame.meshes_t]
																a2 = a3
																invoke js.array_get
																mem64[stack + frame.m_tok] = r0
																a0 = mem64[stack + frame.ni]
																a0 += 1
																mem64[stack + frame.ni] = a0
																break
															end
														end
														a0 += 1
														mem64[stack + frame.ni] = a0
													end
												end

												t0 = mem64[stack + frame.m_tok]
												if t0 <s 0 then
													break
												end

												a0 = docp
												a1 = t0
												addr @a2, s_k_primitives
												invoke js.object_get
												if r0 >=s 0 then
													a1 = r0
													a0 = docp
													invoke js.first_child
													mem64[stack + frame.pr_tok] = r0

													t0 := r0
													while t0 >=s 0 do
														t1 = -1
														mem64[stack + frame.pos_acc] = t1
														mem64[stack + frame.uv_acc] = t1
														mem64[stack + frame.jnt_acc] = t1
														mem64[stack + frame.wgt_acc] = t1
														mem64[stack + frame.idx_acc] = t1

														a0 = docp
														a1 = t0
														addr @a2, s_k_attributes
														invoke js.object_get
														mem64[stack + frame.attr_t] = r0
														if r0 >=s 0 then
															// POSITION
															a1 = r0
															a0 = docp
															addr @a2, s_k_position
															invoke js.object_get
															if r0 >=s 0 then
																a1 = r0
																a0 = docp
																invoke js.as_u32
																if r0 ~= 0 then
																	a2 := r1
																	a0 = docp
																	a1 = mem64[stack + frame.accs_t]
																	invoke js.array_get
																	mem64[stack + frame.pos_acc] = r0
																end
															end
															// JOINTS_0
															a0 = docp
															a1 = mem64[stack + frame.attr_t]
															addr @a2, s_k_joints0
															invoke js.object_get
															if r0 >=s 0 then
																a1 = r0
																a0 = docp
																invoke js.as_u32
																if r0 ~= 0 then
																	a2 := r1
																	a0 = docp
																	a1 = mem64[stack + frame.accs_t]
																	invoke js.array_get
																	mem64[stack + frame.jnt_acc] = r0
																end
															end
															// WEIGHTS_0
															a0 = docp
															a1 = mem64[stack + frame.attr_t]
															addr @a2, s_k_weights0
															invoke js.object_get
															if r0 >=s 0 then
																a1 = r0
																a0 = docp
																invoke js.as_u32
																if r0 ~= 0 then
																	a2 := r1
																	a0 = docp
																	a1 = mem64[stack + frame.accs_t]
																	invoke js.array_get
																	mem64[stack + frame.wgt_acc] = r0
																end
															end
														end

														// material index (0..N-1, default 0) -> stored in EditMesh.tri_tags & parsed into mat_rgba/mat_mr
														t1 = 0
														mem64[stack + frame.prim_mat] = t1
														mem64[stack + frame.has_pmat] = t1
														a0 = docp
														a1 = mem64[stack + frame.pr_tok]
														addr @a2, s_k_material
														invoke js.object_get
														if r0 >=s 0 then
															a1 = r0
															a0 = docp
															invoke js.as_u32
															if r0 ~= 0 then
																mem64[stack + frame.prim_mat] = r1
																t1 = 1
																mem64[stack + frame.has_pmat] = t1
															end
														end

														// Select TEXCOORD_<n> from material baseColorTexture.texCoord, fallback TEXCOORD_0
														t0 = mem64[stack + frame.attr_t]
														if t0 >=s 0 then
															t1 = 0
															mem64[stack + frame.tex_tc] = t1
															t1 = mem64[stack + frame.has_pmat]
															if t1 ~= 0 then
																t1 = mem64[stack + frame.mats_t]
																if t1 >=s 0 then
																	a0 = docp
																	a1 = t1
																	a2 = mem64[stack + frame.prim_mat]
																	invoke _material_base_texcoord
																	mem64[stack + frame.tex_tc] = r0
																end
															end
															addr_stack @a0, frame.uv_key
															a1 = mem64[stack + frame.tex_tc]
															invoke _texcoord_key
															a0 = docp
															a1 = mem64[stack + frame.attr_t]
															addr_stack @a2, frame.uv_key
															invoke js.object_get
															if r0 >=s 0 then
																a1 = r0
																a0 = docp
																invoke js.as_u32
																if r0 ~= 0 then
																	a2 := r1
																	a0 = docp
																	a1 = mem64[stack + frame.accs_t]
																	invoke js.array_get
																	mem64[stack + frame.uv_acc] = r0
																end
															end
															t0 = mem64[stack + frame.uv_acc]
															if t0 <s 0 then
																t1 = mem64[stack + frame.tex_tc]
																if t1 ~= 0 then
																	a0 = docp
																	a1 = mem64[stack + frame.attr_t]
																	addr @a2, s_k_texcoord0
																	invoke js.object_get
																	if r0 >=s 0 then
																		a1 = r0
																		a0 = docp
																		invoke js.as_u32
																		if r0 ~= 0 then
																			a2 := r1
																			a0 = docp
																			a1 = mem64[stack + frame.accs_t]
																			invoke js.array_get
																			mem64[stack + frame.uv_acc] = r0
																		end
																	end
																end
															end
															// Pass 0: detect multi-UV meshes (TEXCOORD_1..3 present on any primitive)
															if pass == 0 then
																t0 = mem64[stack + frame.has_uv4]
																if t0 == 0 then
																	t1 = 1
																	mem64[stack + frame.uv_ch] = t1
																	while t1 <u 4 do
																		a0 = docp
																		a1 = mem64[stack + frame.attr_t]
																		a2 = mem64[stack + frame.accs_t]
																		a3 = t1
																		invoke _lookup_texcoord_acc
																		if r0 >=s 0 then
																			t0 = 1
																			mem64[stack + frame.has_uv4] = t0
																			break
																		end
																		t1 = mem64[stack + frame.uv_ch]
																		t1 += 1
																		mem64[stack + frame.uv_ch] = t1
																	end
																end
															end
														end

														// indices
														a0 = docp
														a1 = mem64[stack + frame.pr_tok]
														addr @a2, s_k_indices
														invoke js.object_get
														if r0 >=s 0 then
															a1 = r0
															a0 = docp
															invoke js.as_u32
															if r0 ~= 0 then
																a2 := r1
																a0 = docp
																a1 = mem64[stack + frame.accs_t]
																invoke js.array_get
																mem64[stack + frame.idx_acc] = r0
															end
														end

														t0 = mem64[stack + frame.pos_acc]
														if t0 >=s 0 then
															a0 = docp
															a1 = -1
															a2 = mem64[stack + frame.bvs_t]
															a3 = t0
															a4 = 12
															addr_stack @a5, frame.abuf
															invoke iou.resolve_glb_accessor
															addr_stack @t0, frame.abuf
															t0 = mem64[t0 + iou.GlbAccessor.count]
															mem64[stack + frame.vcnt] = t0

															t1 = mem64[stack + frame.idx_acc]
															if t1 >=s 0 then
																a0 = docp
																a1 = t1
																addr @a2, s_k_count
																invoke js.object_get
																if r0 >=s 0 then
																	a1 = r0
																	a0 = docp
																	invoke js.as_u32
																	mem64[stack + frame.icnt] = r1
																else
																	t0 = 0
																	mem64[stack + frame.icnt] = t0
																end
															else
																t0 = mem64[stack + frame.vcnt]
																mem64[stack + frame.icnt] = t0
															end

															if pass == 0 then
																t0 = mem64[stack + frame.tot_v]
																t1 = mem64[stack + frame.vcnt]
																t0 += t1
																mem64[stack + frame.tot_v] = t0
																t0 = mem64[stack + frame.tot_t]
																t1 = mem64[stack + frame.icnt]
																t0 += t1
																mem64[stack + frame.tot_t] = t0
															else
																// Parse PBR material from first primitive referencing a material
																t0 = mem64[stack + frame.got_mat]
																if t0 == 0 then
																	t0 = mem64[stack + frame.has_pmat]
																	if t0 ~= 0 then
																		t1 = mem64[stack + frame.mats_t]
																		if t1 >=s 0 then
																			a0 = docp
																			a1 = t1
																			a2 = mem64[stack + frame.prim_mat]
																			a3 = mp
																			invoke _parse_glb_material
																			t0 = 1
																			mem64[stack + frame.got_mat] = t0
																		end
																	end
																end

																t0 = mem32[mp + abi0.EditMesh.vert_count]
																mem64[stack + frame.base_v] = t0

																// 1. Read POSITION, apply node world matrix (Y-up), store rest_xyz & Z-up EditMesh verts
																a0 = docp
																a1 = -1
																a2 = mem64[stack + frame.bvs_t]
																a3 = mem64[stack + frame.pos_acc]
																a4 = 12
																addr_stack @a5, frame.abuf
																invoke iou.resolve_glb_accessor

																t0 = 0
																mem64[stack + frame.vi] = t0
																t1 = mem64[stack + frame.vcnt]
																while t0 <u t1 do
																	addr_stack @a2, frame.abuf
																	a0 = mem64[a2 + 8]          // stride
																	a0 *= t0
																	a1 = mem64[a2 + 0]          // off
																	a0 += a1
																	a2 = a0
																	a2 += 12
																	a3 = mem64[stack + frame.bin_len]
																	if a2 >u a3 then
																		break
																	end
																	cur = mem64[stack + frame.bin_p]
																	cur += a0

																	a1 = mem64[stack + frame.cur_wm]
																	a2 = mem64[stack + frame.cur_skin]
																	if a1 ~= 0 then
																		if a2 == 0 then
																			// Transform Y-up vertex by node world_m before Y-up -> Z-up conversion
																			a0 = mem32[cur + 0]
																			invoke fm.from_f32
																			addr_stack @a2, frame.p_in
																			mem64[a2 + 0] = r0
																			a0 = mem32[cur + 4]
																			invoke fm.from_f32
																			addr_stack @a2, frame.p_in
																			mem64[a2 + 8] = r0
																			a0 = mem32[cur + 8]
																			invoke fm.from_f32
																			addr_stack @a2, frame.p_in
																			mem64[a2 + 16] = r0

																			addr_stack @a0, frame.p_out
																			a1 = mem64[stack + frame.cur_wm]
																			addr_stack @a2, frame.p_in
																			invoke m3d.mat4_mul_vec3_point

																			// Store transformed Y-up f32 rest_xyz
																			a2 = mem64[stack + frame.ex_p]
																			if a2 ~= 0 then
																				addr_stack @a0, frame.p_out
																				a0 = mem64[a0 + 0]
																				invoke fm.to_f32
																				a3 = mem64[stack + frame.base_v]
																				t0 = mem64[stack + frame.vi]
																				a3 += t0
																				a1 = 12
																				a3 *= a1
																				a2 = mem64[stack + frame.ex_p]
																				a2 = mem64[a2 + abi0.MeshExtra.rest_xyz]
																				a2 += a3
																				mem32[a2 + 0] = r0:32

																				addr_stack @a0, frame.p_out
																				a0 = mem64[a0 + 8]
																				invoke fm.to_f32
																				a3 = mem64[stack + frame.base_v]
																				t0 = mem64[stack + frame.vi]
																				a3 += t0
																				a1 = 12
																				a3 *= a1
																				a2 = mem64[stack + frame.ex_p]
																				a2 = mem64[a2 + abi0.MeshExtra.rest_xyz]
																				a2 += a3
																				mem32[a2 + 4] = r0:32

																				addr_stack @a0, frame.p_out
																				a0 = mem64[a0 + 16]
																				invoke fm.to_f32
																				a3 = mem64[stack + frame.base_v]
																				t0 = mem64[stack + frame.vi]
																				a3 += t0
																				a1 = 12
																				a3 *= a1
																				a2 = mem64[stack + frame.ex_p]
																				a2 = mem64[a2 + abi0.MeshExtra.rest_xyz]
																				a2 += a3
																				mem32[a2 + 8] = r0:32
																			end

																			// Convert Y-up (gx, gy, gz) -> Z-up (gx, -gz, gy)
																			addr_stack @a2, frame.p_out
																			t0 = mem64[a2 + 0]
																			mem64[stack + frame.vx] = t0
																			a0 = mem64[a2 + 16]
																			invoke fm.neg
																			mem64[stack + frame.vy] = r0
																			addr_stack @a2, frame.p_out
																			t0 = mem64[a2 + 8]
																			mem64[stack + frame.vz] = t0
																		else
																			// Skinned node: raw rest_xyz + raw Y-up -> Z-up
																			a2 = mem64[stack + frame.ex_p]
																			if a2 ~= 0 then
																				a3 = mem64[stack + frame.base_v]
																				a3 += t0
																				a1 = 12
																				a3 *= a1
																				a2 = mem64[a2 + abi0.MeshExtra.rest_xyz]
																				a2 += a3
																				a0 = mem32[cur + 0]
																				mem32[a2 + 0] = a0:32
																				a0 = mem32[cur + 4]
																				mem32[a2 + 4] = a0:32
																				a0 = mem32[cur + 8]
																				mem32[a2 + 8] = a0:32
																			end
																			a0 = mem32[cur + 0]
																			invoke fm.from_f32
																			mem64[stack + frame.vx] = r0
																			a0 = mem32[cur + 8]
																			invoke fm.from_f32
																			a0 := r0
																			invoke fm.neg
																			mem64[stack + frame.vy] = r0
																			a0 = mem32[cur + 4]
																			invoke fm.from_f32
																			mem64[stack + frame.vz] = r0
																		end
																	else
																		// No node transform: raw rest_xyz + raw Y-up -> Z-up
																		a2 = mem64[stack + frame.ex_p]
																		if a2 ~= 0 then
																			a3 = mem64[stack + frame.base_v]
																			a3 += t0
																			a1 = 12
																			a3 *= a1
																			a2 = mem64[a2 + abi0.MeshExtra.rest_xyz]
																			a2 += a3
																			a0 = mem32[cur + 0]
																			mem32[a2 + 0] = a0:32
																			a0 = mem32[cur + 4]
																			mem32[a2 + 4] = a0:32
																			a0 = mem32[cur + 8]
																			mem32[a2 + 8] = a0:32
																		end
																		a0 = mem32[cur + 0]
																		invoke fm.from_f32
																		mem64[stack + frame.vx] = r0
																		a0 = mem32[cur + 8]
																		invoke fm.from_f32
																		a0 := r0
																		invoke fm.neg
																		mem64[stack + frame.vy] = r0
																		a0 = mem32[cur + 4]
																		invoke fm.from_f32
																		mem64[stack + frame.vz] = r0
																	end

																	a0 = mp
																	a1 = mem64[stack + frame.vx]
																	a2 = mem64[stack + frame.vy]
																	a3 = mem64[stack + frame.vz]
																	invoke em.add_vertex

																	t0 = mem64[stack + frame.vi]
																	t0 += 1
																	mem64[stack + frame.vi] = t0
																	t1 = mem64[stack + frame.vcnt]
																end

																// 2. Read TEXCOORD_0 (f32 u, v) into MeshExtra.uv_u / uv_v!
																cur = mem64[stack + frame.ex_p]
																if cur ~= 0 then
																	t0 = mem64[stack + frame.uv_acc]
																	if t0 >=s 0 then
																		a0 = docp
																		a1 = -1
																		a2 = mem64[stack + frame.bvs_t]
																		a3 = t0
																		a4 = 8
																		addr_stack @a5, frame.abuf
																		invoke iou.resolve_glb_accessor
																		t0 = 0
																		mem64[stack + frame.vi] = t0
																		t1 = mem64[stack + frame.vcnt]
																		while t0 <u t1 do
																			addr_stack @a2, frame.abuf
																			a0 = mem64[a2 + 8]
																			a0 *= t0
																			a1 = mem64[a2 + 0]
																			a0 += a1
																			a2 = a0
																			a2 += 8
																			a3 = mem64[stack + frame.bin_len]
																			if a2 >u a3 then
																				break
																			end
																			a1 = mem64[stack + frame.bin_p]
																			a1 += a0
																			a2 = mem64[stack + frame.base_v]
																			a2 += t0
																			a2 <<= 2
																			a0 = mem32[a1 + 0]
																			a3 = mem64[cur + abi0.MeshExtra.uv_u]
																			mem32[a3 + a2] = a0:32
																			a0 = mem32[a1 + 4]
																			a3 = mem64[cur + abi0.MeshExtra.uv_v]
																			mem32[a3 + a2] = a0:32
																			t0 += 1
																		end
																	end

																	// 2b. Multi-UV (TEXCOORD_0..3 -> MeshExtra.uv4_ptr: 8 x f32 / vert = 32 B)
																	a0 = mem64[cur + abi0.MeshExtra.uv4_ptr]
																	if a0 ~= 0 then
																		// Seed all 4 UV channels from uv_u/uv_v so missing channels fall back to UV0
																		t0 = 0
																		t1 = mem64[stack + frame.vcnt]
																		while t0 <u t1 do
																			a1 = mem64[stack + frame.base_v]
																			a1 += t0
																			a2 = a1
																			a2 <<= 2
																			a3 = mem64[cur + abi0.MeshExtra.uv_u]
																			a4 = mem32[a3 + a2]
																			a3 = mem64[cur + abi0.MeshExtra.uv_v]
																			a5 = mem32[a3 + a2]
																			a1 <<= 5
																			a3 = mem64[cur + abi0.MeshExtra.uv4_ptr]
																			a3 += a1
																			mem32[a3 + 0] = a4:32
																			mem32[a3 + 4] = a5:32
																			mem32[a3 + 8] = a4:32
																			mem32[a3 + 12] = a5:32
																			mem32[a3 + 16] = a4:32
																			mem32[a3 + 20] = a5:32
																			mem32[a3 + 24] = a4:32
																			mem32[a3 + 28] = a5:32
																			t0 += 1
																		end

																		// Overwrite channels 0..3 from explicit TEXCOORD_0..3 accessors
																		t0 = mem64[stack + frame.attr_t]
																		if t0 >=s 0 then
																			t1 = 0
																			mem64[stack + frame.uv_ch] = t1
																			while t1 <u 4 do
																				a0 = docp
																				a1 = mem64[stack + frame.attr_t]
																				a2 = mem64[stack + frame.accs_t]
																				a3 = t1
																				invoke _lookup_texcoord_acc
																				if r0 >=s 0 then
																					mem64[stack + frame.vi] = r0
																					// Verify accessor.type == "VEC2" (if present)
																					a1 = r0
																					a0 = docp
																					addr @a2, s_k_type
																					invoke js.object_get
																					if r0 >=s 0 then
																						a1 = r0
																						a0 = docp
																						addr @a2, s_v_vec2
																						invoke js.token_equals
																					else
																						r0 = 1
																					end
																					if r0 ~= 0 then
																						a0 = docp
																						a1 = -1
																						a2 = mem64[stack + frame.bvs_t]
																						a3 = mem64[stack + frame.vi]
																						a4 = 8
																						addr_stack @a5, frame.abuf
																						invoke iou.resolve_glb_accessor
																						if r0 ~= 0 then
																							addr_stack @a2, frame.abuf
																							a0 = mem64[a2 + 24]     // comp_type
																							a1 = mem64[a2 + 8]      // stride
																							movi @a3, 5126
																							if a0 == a3 then
																								if a1 >=u 8 then
																									t0 = 0
																									t1 = mem64[stack + frame.vcnt]
																									a0 = mem64[a2 + 16] // acc.count
																									if a0 <u t1 then
																										t1 = a0
																									end
																									while t0 <u t1 do
																										addr_stack @a2, frame.abuf
																										a0 = mem64[a2 + 8]
																										a0 *= t0
																										a1 = mem64[a2 + 0]
																										a0 += a1
																										if a0 <u a1 then
																											break
																										end
																										a2 = a0
																										a2 += 8
																										if a2 <u a0 then
																											break
																										end
																										a3 = mem64[stack + frame.bin_len]
																										if a2 >u a3 then
																											break
																										end
																										a1 = mem64[stack + frame.bin_p]
																										a1 += a0
																										a2 = mem64[stack + frame.base_v]
																										a2 += t0
																										a2 <<= 5
																										a3 = mem64[stack + frame.uv_ch]
																										a3 <<= 3
																										a2 += a3
																										a3 = mem64[cur + abi0.MeshExtra.uv4_ptr]
																										a3 += a2
																										a0 = mem32[a1 + 0]
																										mem32[a3 + 0] = a0:32
																										a0 = mem32[a1 + 4]
																										mem32[a3 + 4] = a0:32
																										t0 += 1
																									end
																								end
																							end
																						end
																					end
																				end
																				t1 = mem64[stack + frame.uv_ch]
																				t1 += 1
																				mem64[stack + frame.uv_ch] = t1
																			end
																		end
																	end

																	// 3. Read JOINTS_0 (u16[4] or u8[4]) into MeshExtra.joints!
																	t0 = mem64[stack + frame.jnt_acc]
																	if t0 >=s 0 then
																		a0 = docp
																		a1 = -1
																		a2 = mem64[stack + frame.bvs_t]
																		a3 = t0
																		a4 = 0
																		addr_stack @a5, frame.abuf
																		invoke iou.resolve_glb_accessor
																		addr_stack @a2, frame.abuf
																		a0 = mem64[a2 + iou.GlbAccessor.comp_type]
																		movi @a1, 5121              // UNSIGNED_BYTE
																		if a0 == a1 then
																			// u8[4] respecting byteStride (default 4)
																			a0 = mem64[a2 + 8]
																			if a0 <u 4 then
																				a0 = 4
																				mem64[a2 + 8] = a0
																			end
																			t0 = 0
																			t1 = mem64[stack + frame.vcnt]
																			while t0 <u t1 do
																				addr_stack @a2, frame.abuf
																				a0 = mem64[a2 + 8]
																				a0 *= t0
																				a1 = mem64[a2 + 0]
																				a0 += a1
																				a2 = a0
																				a2 += 4
																				a3 = mem64[stack + frame.bin_len]
																				if a2 >u a3 then
																					break
																				end
																				a1 = mem64[stack + frame.bin_p]
																				a1 += a0
																				a2 = mem64[stack + frame.base_v]
																				a2 += t0
																				a2 <<= 3
																				a3 = mem64[cur + abi0.MeshExtra.joints]
																				a3 += a2
																				a0 = mem8[a1 + 0]
																				mem16[a3 + 0] = a0
																				a0 = mem8[a1 + 1]
																				mem16[a3 + 2] = a0
																				a0 = mem8[a1 + 2]
																				mem16[a3 + 4] = a0
																				a0 = mem8[a1 + 3]
																				mem16[a3 + 6] = a0
																				t0 += 1
																			end
																		else
																			// u16[4] respecting byteStride (default 8)
																			a0 = mem64[a2 + 8]
																			if a0 <u 8 then
																				a0 = 8
																				mem64[a2 + 8] = a0
																			end
																			t0 = 0
																			t1 = mem64[stack + frame.vcnt]
																			while t0 <u t1 do
																				addr_stack @a2, frame.abuf
																				a0 = mem64[a2 + 8]
																				a0 *= t0
																				a1 = mem64[a2 + 0]
																				a0 += a1
																				a2 = a0
																				a2 += 8
																				a3 = mem64[stack + frame.bin_len]
																				if a2 >u a3 then
																					break
																				end
																				a1 = mem64[stack + frame.bin_p]
																				a1 += a0
																				a2 = mem64[stack + frame.base_v]
																				a2 += t0
																				a2 <<= 3
																				a3 = mem64[cur + abi0.MeshExtra.joints]
																				a0 = mem64[a1 + 0]
																				mem64[a3 + a2] = a0
																				t0 += 1
																			end
																		end
																	end

																	// 4. Read WEIGHTS_0 (f32[4]) into MeshExtra.weights!
																	t0 = mem64[stack + frame.wgt_acc]
																	if t0 >=s 0 then
																		a0 = docp
																		a1 = -1
																		a2 = mem64[stack + frame.bvs_t]
																		a3 = t0
																		a4 = 16
																		addr_stack @a5, frame.abuf
																		invoke iou.resolve_glb_accessor
																		t0 = 0
																		t1 = mem64[stack + frame.vcnt]
																		while t0 <u t1 do
																			addr_stack @a2, frame.abuf
																			a0 = mem64[a2 + 8]
																			a0 *= t0
																			a1 = mem64[a2 + 0]
																			a0 += a1
																			a2 = a0
																			a2 += 16
																			a3 = mem64[stack + frame.bin_len]
																			if a2 >u a3 then
																				break
																			end
																			a1 = mem64[stack + frame.bin_p]
																			a1 += a0
																			a2 = mem64[stack + frame.base_v]
																			a2 += t0
																			a2 <<= 4
																			a3 = mem64[cur + abi0.MeshExtra.weights]
																			a3 += a2
																			a0 = mem64[a1 + 0]
																			mem64[a3 + 0] = a0
																			a0 = mem64[a1 + 8]
																			mem64[a3 + 8] = a0
																			t0 += 1
																		end
																	end
																end

																// 5. Read indices (u16=5123, u32=5125, u8=5121) or non-indexed triangles!
																//    Flip triangle winding (swap i1, i2) when node det < 0!
																t0 = mem64[stack + frame.idx_acc]
																if t0 >=s 0 then
																	a0 = docp
																	a1 = -1
																	a2 = mem64[stack + frame.bvs_t]
																	a3 = t0
																	a4 = 2
																	addr_stack @a5, frame.abuf
																	invoke iou.resolve_glb_accessor

																	t0 = 0
																	mem64[stack + frame.vi] = t0
																	t1 = mem64[stack + frame.icnt]
																	while t0 <u t1 do
																		a0 = t0
																		a0 += 3
																		if a0 >u t1 then
																			break
																		end
																		addr_stack @a2, frame.abuf
																		a0 = mem64[a2 + iou.GlbAccessor.comp_type]
																		movi @a3, 5123
																		if a0 == a3 then
																			a0 = t0
																			a0 <<= 1
																			a1 = mem64[a2 + 0]
																			a0 += a1
																			a2 = a0
																			a2 += 6
																			a3 = mem64[stack + frame.bin_len]
																			if a2 >u a3 then
																				break
																			end
																			a1 = mem64[stack + frame.bin_p]
																			a1 += a0
																			a0 = mem16[a1 + 0]
																			mem64[stack + frame.i0] = a0
																			a0 = mem16[a1 + 2]
																			mem64[stack + frame.i1] = a0
																			a0 = mem16[a1 + 4]
																			mem64[stack + frame.i2] = a0
																		else
																			movi @a3, 5125
																			if a0 == a3 then
																				a0 = t0
																				a0 <<= 2
																				a1 = mem64[a2 + 0]
																				a0 += a1
																				a2 = a0
																				a2 += 12
																				a3 = mem64[stack + frame.bin_len]
																				if a2 >u a3 then
																					break
																				end
																				a1 = mem64[stack + frame.bin_p]
																				a1 += a0
																				a0 = mem32[a1 + 0]
																				mem64[stack + frame.i0] = a0
																				a0 = mem32[a1 + 4]
																				mem64[stack + frame.i1] = a0
																				a0 = mem32[a1 + 8]
																				mem64[stack + frame.i2] = a0
																			else
																				a0 = t0
																				a1 = mem64[a2 + 0]
																				a0 += a1
																				a2 = a0
																				a2 += 3
																				a3 = mem64[stack + frame.bin_len]
																				if a2 >u a3 then
																					break
																				end
																				a1 = mem64[stack + frame.bin_p]
																				a1 += a0
																				a0 = mem8[a1 + 0]
																				mem64[stack + frame.i0] = a0
																				a0 = mem8[a1 + 1]
																				mem64[stack + frame.i1] = a0
																				a0 = mem8[a1 + 2]
																				mem64[stack + frame.i2] = a0
																			end
																		end

																		t1 = mem64[stack + frame.vcnt]
																		a1 = mem64[stack + frame.i0]
																		a2 = mem64[stack + frame.i1]
																		a3 = mem64[stack + frame.i2]
																		if a1 <u t1 then
																			if a2 <u t1 then
																				if a3 <u t1 then
																					t0 = mem64[stack + frame.base_v]
																					a1 += t0
																					a2 += t0
																					a3 += t0
																					t0 = mem64[stack + frame.cur_flip]
																					if t0 ~= 0 then
																						t1 = a2
																						a2 = a3
																						a3 = t1
																					end
																					a0 = mp
																					a4 = mem64[stack + frame.prim_mat]
																					invoke em.add_triangle
																				end
																			end
																		end

																		t0 = mem64[stack + frame.vi]
																		t0 += 3
																		mem64[stack + frame.vi] = t0
																		t1 = mem64[stack + frame.icnt]
																	end
																else
																	t0 = 0
																	mem64[stack + frame.vi] = t0
																	t1 = mem64[stack + frame.vcnt]
																	while t0 <u t1 do
																		a0 = t0
																		a0 += 3
																		if a0 >u t1 then
																			break
																		end
																		a1 = mem64[stack + frame.base_v]
																		a1 += t0
																		a2 = a1
																		a2 += 1
																		a3 = a1
																		a3 += 2
																		t0 = mem64[stack + frame.cur_flip]
																		if t0 ~= 0 then
																			t1 = a2
																			a2 = a3
																			a3 = t1
																		end
																		a0 = mp
																		a4 = mem64[stack + frame.prim_mat]
																		invoke em.add_triangle
																		t0 = mem64[stack + frame.vi]
																		t0 += 3
																		mem64[stack + frame.vi] = t0
																		t1 = mem64[stack + frame.vcnt]
																	end
																end
															end
														end

														a0 = docp
														a1 = mem64[stack + frame.pr_tok]
														invoke js.next
														mem64[stack + frame.pr_tok] = r0
														t0 = r0
													end
												end

												// In raw-meshes fallback mode, advance m_tok via js.next
												t0 = mem64[stack + frame.ntbl_p]
												if t0 == 0 then
													a0 = docp
													a1 = mem64[stack + frame.m_tok]
													invoke js.next
													mem64[stack + frame.m_tok] = r0
												end
												t0 = 1
											end

											pass += 1
										end

										t0 = mem32[mp + abi0.EditMesh.tri_count]
										if t0 >u 0 then
											t0 = abi0.REGI_OK
											mem64[stack + frame.res] = t0
										else
											a0 = mem64[stack + frame.ex_p]
											if a0 ~= 0 then
												a1 = mem64[a0 + abi0.MeshExtra.skin_map_size]
												if a1 ~= 0 then
													invoke vm.free
												end
												t0 = 0
												mem64[stack + frame.ex_p] = t0
											end
											a0 = mp
											invoke em.free
										end
									end
								end
							end

							// Release node hierarchy table if allocated
							a0 = mem64[stack + frame.ntbl_p]
							if a0 ~= 0 then
								a1 = mem64[a0 + GlbNodeTable.map_size]
								invoke vm.free
							end
						end

						a0 = mem64[stack + frame.tok_p]
						a1 = mem64[stack + frame.tok_bytes]
						invoke vm.free
					end
				end
			end

			// Release any material table on import failure
			t0 = mem64[stack + frame.res]
			if t0 ~= 0 then
				a0 = mem64[stack + frame.mats_out]
				if a0 ~= 0 then
					invoke mat_table_free
				end
			end

			r0 = mem64[stack + frame.res]
		end
		ret
	end

// ---- 1b. Multi-Material Table Free ----
align 4
mat_table_free:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, align 16
			let tp @ abi.s0
			tp = a0
			if tp ~= 0 then
				a0 = mem64[tp + GlbMatTable.map_base]
				t0 = mem64[tp + GlbMatTable.map_len]
				if a0 ~= 0 then
					if t0 ~= 0 then
						a1 = t0
						invoke vm.free
					end
				end
				a0 = tp
				a1 = GlbMatTable.SIZE
				invoke mem.zero
			end
		end
		ret
	end

// ---- 2. Jailed Read-Only .glb Loader ----
align 4
load_file_jailed:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, locals(m_p: u64, m_sz: u64, nread: u64), align 16
			let mp @ abi.s0, res @ abi.s1
			mp = a3
			res = abi0.REGI_ERR_IO

			movi @a3, 16777216
			addr_stack @a4, frame.nread
			addr_stack @a5, frame.m_sz
			invoke iou.read_file_jailed
			if r0 ~= 0 then
				mem64[stack + frame.m_p] = r0
				a0 := r0
				a1 = mem64[stack + frame.nread]
				if a1 >=u 28 then
					a2 = mp
					invoke import_mesh
					res = r0
				end
				a0 = mem64[stack + frame.m_p]
				a1 = mem64[stack + frame.m_sz]
				invoke vm.free
			end
			r0 = res
		end
		ret
	end

// ---- 3. Jailed PNG / TEX1 texture loader (slots 0..3) ----
align 4
load_png_texture_jailed:
	do
		let a4 @ abi.arg4
		frame save abi.lr, align 16
			a4 = 0
			invoke load_png_texture_slot_jailed
		end
		ret
	end

align 4
load_png_texture_slot_jailed:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(pinfo: u8[64], dd: u8[80], m_p: u64, m_sz: u64, nread: u64, scr_p: u64, tex_p: u64, tex_sz: u64, slot: u64), align 16
			let rfd @ abi.s0, mp @ abi.s1, res @ abi.s2
			rfd = a0
			mp = a3
			mem64[stack + frame.slot] = a4
			res = abi0.REGI_ERR_IO

			// Ensure mesh has MeshExtra attached
			t0 = mem32[mp + abi0.EditMesh.flags]
			t0 &= abi0.MESH_FLAG_HAS_EXTRA
			if t0 ~= 0 then
				a0 = rfd
				movi @a3, 8388608       // Encoded texture budget
				addr_stack @a4, frame.nread
				addr_stack @a5, frame.m_sz
				invoke iou.read_file_jailed
				if r0 ~= 0 then
					mem64[stack + frame.m_p] = r0
					a0 = mem64[stack + frame.nread]
					t0 = mem64[stack + frame.m_p]
					t1 = 0
					if a0 >=u 4 then
						t1 = mem32[t0]
					end
					movi @a1, texture.MAGIC
					if t1 == a1 then
						a1 = a0
						a0 = t0
						a2 = mem64[mp + abi0.EditMesh.name_off]
						a3 = mem64[stack + frame.slot]
						invoke ctex.bind_texture_slot
						res = r0
					elseif a0 >=u 32 then
						t0 = 0
						mem64[stack + frame.tex_sz] = t0
						a1 = mem64[stack + frame.m_p]
						t0 = mem8[a1 + 16]
						t0 <<= 24
						a2 = mem8[a1 + 17]
						a2 <<= 16
						t0 |= a2
						a2 = mem8[a1 + 18]
						a2 <<= 8
						t0 |= a2
						a2 = mem8[a1 + 19]
						t0 |= a2                    // w
						t1 = mem8[a1 + 20]
						t1 <<= 24
						a2 = mem8[a1 + 21]
						a2 <<= 16
						t1 |= a2
						a2 = mem8[a1 + 22]
						a2 <<= 8
						t1 |= a2
						a2 = mem8[a1 + 23]
						t1 |= a2                    // h
						if t0 >u 0 then
							if t1 >u 0 then
								movi @a2, 4096
								if t0 <=u a2 then
									if t1 <=u a2 then
										t0 *= t1
										t0 <<= 2
										movi @a2, 16777216
										if t0 <=u a2 then
											t0 += 4095
											movi @a2, 0xFFFFFFFFFFFFF000
											t0 &= a2
											mem64[stack + frame.tex_sz] = t0
										end
									end
								end
							end
						end

						t0 = mem64[stack + frame.tex_sz]
						if t0 >u 0 then
							// Allocate 4 MiB PNG decode scratch + exact-sized RGBA texture buffer
							movi @a0, 4194304
							invoke vm.alloc_rw
							if r0 ~= 0 then
								mem64[stack + frame.scr_p] = r0
								a0 = mem64[stack + frame.tex_sz]
								invoke vm.alloc_rw
								if r0 ~= 0 then
									mem64[stack + frame.tex_p] = r0
									addr_stack @t0, frame.dd
									t1 = mem64[stack + frame.m_p]
									mem64[t0 + it.DecodeDesc.src] = t1
									t1 = mem64[stack + frame.nread]
									mem64[t0 + it.DecodeDesc.src_len] = t1
									t1 = mem64[stack + frame.tex_p]
									mem64[t0 + it.DecodeDesc.dst] = t1
									t1 = mem64[stack + frame.tex_sz]
									mem64[t0 + it.DecodeDesc.dst_capacity] = t1
									t1 = mem64[stack + frame.scr_p]
									mem64[t0 + it.DecodeDesc.scratch_ptr] = t1
									movi @t1, 4194304
									mem64[t0 + it.DecodeDesc.scratch_len] = t1
									addr_stack @t1, frame.pinfo
									mem64[t0 + it.DecodeDesc.info_out] = t1
									t1 = 0
									mem64[t0 + it.DecodeDesc.frame_out] = t1
									mem32[t0 + it.DecodeDesc.frame_index] = t1:32
									a1 = it.FMT_RGBA8
									mem32[t0 + it.DecodeDesc.desired_format] = a1:32
									mem32[t0 + it.DecodeDesc.mip_level] = t1:32
									mem32[t0 + it.DecodeDesc.flags] = t1:32
									a0 = t0
									invoke png.decode
									if r0 == it.OK then
										t0 = mem64[mp + abi0.EditMesh.name_off]
										a1 = mem64[stack + frame.slot]
										if a1 == 0 then
											a0 = mem64[t0 + abi0.MeshExtra.tex_rgba]
											a1 = mem64[t0 + abi0.MeshExtra.tex_map_size]
											if a0 ~= 0 then
												if a1 ~= 0 then
													invoke vm.free
												end
											end
											t0 = mem64[mp + abi0.EditMesh.name_off]
											t1 = mem64[stack + frame.tex_p]
											mem64[t0 + abi0.MeshExtra.tex_rgba] = t1
											addr_stack @a0, frame.pinfo
											t1 = mem32[a0 + it.ImageInfo.width]
											mem32[t0 + abi0.MeshExtra.tex_w] = t1:32
											t1 = mem32[a0 + it.ImageInfo.height]
											mem32[t0 + abi0.MeshExtra.tex_h] = t1:32
											t1 = mem64[stack + frame.tex_sz]
											mem64[t0 + abi0.MeshExtra.tex_map_size] = t1
											res = abi0.REGI_OK
										elseif a1 <=u 3 then
											a1 -= 1
											a2 = 24
											a1 *= a2
											t0 += abi0.MeshExtra.tex_extra
											t0 += a1
											a0 = mem64[t0 + 0]
											a1 = mem64[t0 + 16]
											if a0 ~= 0 then
												if a1 ~= 0 then
													invoke vm.free
												end
											end
											t0 = mem64[mp + abi0.EditMesh.name_off]
											a1 = mem64[stack + frame.slot]
											a1 -= 1
											a2 = 24
											a1 *= a2
											t0 += abi0.MeshExtra.tex_extra
											t0 += a1
											t1 = mem64[stack + frame.tex_p]
											mem64[t0 + 0] = t1
											addr_stack @a0, frame.pinfo
											t1 = mem32[a0 + it.ImageInfo.width]
											mem32[t0 + 8] = t1:32
											t1 = mem32[a0 + it.ImageInfo.height]
											mem32[t0 + 12] = t1:32
											t1 = mem64[stack + frame.tex_sz]
											mem64[t0 + 16] = t1
											res = abi0.REGI_OK
										else
											a0 = mem64[stack + frame.tex_p]
											a1 = mem64[stack + frame.tex_sz]
											invoke vm.free
										end
									else
										a0 = mem64[stack + frame.tex_p]
										a1 = mem64[stack + frame.tex_sz]
										invoke vm.free
									end
								end
								a0 = mem64[stack + frame.scr_p]
								movi @a1, 4194304
								invoke vm.free
							end
						end
					end

					a0 = mem64[stack + frame.m_p]
					a1 = mem64[stack + frame.m_sz]
					invoke vm.free
				end
			end
			r0 = res
		end
		ret
	end

end
