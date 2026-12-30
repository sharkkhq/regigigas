// src/l6_io/export.asm — Layer 6: Native Dual-Arch OBJ, Binary STL & glTF 2.0 GLB (Y-up PBR) Exporters
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm,
//               std/mem.asm, std/os/vm.asm, std/fmt.asm, std/fmt_float.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/mem.hydro" as mem
import "std/os/vm.asm" as vm
import "l6_io/io_util.asm" as iou
import "std/ds/bytebuf.asm" as bb

// ---- GLB Constants ----
GLB_MAGIC           = 0x46546C67        // "glTF"
GLB_VERSION         = 2
GLB_CHUNK_JSON      = 0x4E4F534A        // "JSON"
GLB_CHUNK_BIN       = 0x004E4942        // "BIN\0"

// IEEE-754 f64 constants for IEC 61966-2-1 sRGB -> Linear & PBR unpacking
F64_255             = 0x406FE00000000000    // 255.0
F64_65535           = 0x40EFFFE000000000    // 65535.0
F64_SRGB_THRESH     = 0x3FA4B5DCC63F1412    // 0.04045
F64_SRGB_SLOPE      = 0x4029D70A3D70A3D7    // 12.92
F64_SRGB_A          = 0x3FAC28F5C28F5C29    // 0.055
F64_SRGB_A1         = 0x3FF0E147AE147AE1    // 1.055
F64_SRGB_GAMMA      = 0x4003333333333333    // 2.4

// Per-part GLB metadata recorded during BIN pass (128 bytes -> mi << 7)
struct GlbPartMeta, layout=c
	pos_off:  u32                       // +0   byte offset of POSITION f32[3] in BIN
	pos_len:  u32                       // +4
	nrm_off:  u32                       // +8   byte offset of NORMAL f32[3] in BIN
	nrm_len:  u32                       // +12
	uv_off:   u32                       // +16  byte offset of TEXCOORD_0 f32[2] in BIN (if has_uv)
	uv_len:   u32                       // +20
	idx_off:  u32                       // +24  byte offset of INDICES (u16 or u32) in BIN
	idx_len:  u32                       // +28
	v_count:  u32                       // +32  == tri_count * 3
	mat_rgba: u32                       // +36
	mat_mr:   u32                       // +40  [15:0]=metallic_u16, [31:16]=roughness_u16
	has_uv:   u32                       // +44  1 if TEXCOORD_0 emitted, 0 otherwise
	idx_is16: u32                       // +48  1 if u16 (5123), 0 if u32 (5125)
	acc_base: u32                       // +52  first accessor / bufferView index for this part
	_pad0:    u64                       // +56
	min_x:    u64                       // +64  f64 Y-up min (f32-rounded)
	min_y:    u64                       // +72
	min_z:    u64                       // +80
	max_x:    u64                       // +88  f64 Y-up max (f32-rounded)
	max_y:    u64                       // +96
	max_z:    u64                       // +104
	_pad1:    u64                       // +112
	_pad2:    u64                       // +120
end
assert GlbPartMeta.SIZE == 128

// ---- Contracts ----

// Internal: _srgb_u8_to_linear(arg0=u8_val) -> ret0=linear_f64_bits
contract _srgb_u8_to_linear
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract obj
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract stl
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract glb
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

region rodata
s_obj_hdr:      byte "# Regigigas Wavefront OBJ\n"
s_obj_hdr_end:
s_obj_o:        byte "o part_"
s_obj_o_end:
s_obj_v:        byte "v "
s_obj_f:        byte "f "
s_stl_hdr:      byte "Regigigas binary STL"
s_stl_hdr_end:

s_glb_open:     byte "{\"asset\":{\"version\":\"2.0\",\"generator\":\"regigigas\"},\"scene\":0,\"scenes\":[{\"nodes\":["
s_glb_open_end:
s_glb_nodes:    byte "]}],\"nodes\":["
s_glb_nodes_end:
s_glb_node0:    byte "{\"name\":\"part_"
s_glb_node0_end:
s_glb_node1:    byte "\",\"mesh\":"
s_glb_node1_end:
s_glb_meshes:   byte "],\"meshes\":["
s_glb_meshes_end:
s_glb_mesh1:    byte "\",\"primitives\":[{\"attributes\":{\"POSITION\":"
s_glb_mesh1_end:
s_glb_prim1:    byte ",\"NORMAL\":"
s_glb_prim1_end:
s_glb_prim_uv:  byte ",\"TEXCOORD_0\":"
s_glb_prim_uv_end:
s_glb_prim2:    byte "},\"indices\":"
s_glb_prim2_end:
s_glb_prim3:    byte ",\"material\":"
s_glb_prim3_end:
s_glb_mesh_end: byte "}]}"
s_glb_mesh_end_end:
s_glb_mats:     byte "],\"materials\":["
s_glb_mats_end:
s_glb_mat0:     byte "{\"pbrMetallicRoughness\":{\"baseColorFactor\":["
s_glb_mat0_end:
s_glb_mat1:     byte "],\"metallicFactor\":"
s_glb_mat1_end:
s_glb_mat2:     byte ",\"roughnessFactor\":"
s_glb_mat2_end:
s_glb_mat_end:  byte "}}"
s_glb_mat_end_end:
s_glb_mat_bld:  byte "},\"alphaMode\":\"BLEND\"}"
s_glb_mat_bld_end:
s_glb_accs:     byte "],\"accessors\":["
s_glb_accs_end:
s_glb_acc_pos0: byte "{\"bufferView\":"
s_glb_acc_pos0_end:
s_glb_acc_pos1: byte ",\"componentType\":5126,\"count\":"
s_glb_acc_pos1_end:
s_glb_acc_pos2: byte ",\"type\":\"VEC3\",\"min\":["
s_glb_acc_pos2_end:
s_glb_acc_pos3: byte "],\"max\":["
s_glb_acc_pos3_end:
s_glb_acc_pos4: byte "]},"
s_glb_acc_pos4_end:
s_glb_acc_nrm2: byte ",\"type\":\"VEC3\"},"
s_glb_acc_nrm2_end:
s_glb_acc_uv2:  byte ",\"type\":\"VEC2\"},"
s_glb_acc_uv2_end:
s_glb_acc_i16:  byte ",\"componentType\":5123,\"count\":"
s_glb_acc_i16_end:
s_glb_acc_i32:  byte ",\"componentType\":5125,\"count\":"
s_glb_acc_i32_end:
s_glb_acc_idx2: byte ",\"type\":\"SCALAR\"}"
s_glb_acc_idx2_end:
s_glb_bvs:      byte "],\"bufferViews\":["
s_glb_bvs_end:
s_glb_bv0:      byte "{\"buffer\":0,\"byteOffset\":"
s_glb_bv0_end:
s_glb_bv1:      byte ",\"byteLength\":"
s_glb_bv1_end:
s_glb_bv_arr:   byte ",\"target\":34962},"
s_glb_bv_arr_end:
s_glb_bv_el:    byte ",\"target\":34963}"
s_glb_bv_el_end:
s_glb_buf0:     byte "],\"buffers\":[{\"byteLength\":"
s_glb_buf0_end:
s_glb_buf1:     byte "}]}"
s_glb_buf1_end:
end

region text

// ---- 1. Wavefront OBJ Exporter ----

// export_obj(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out) -> ret0=REGI_OK / error
align 4
obj:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(mi: u64, vbase: u64, i: u64), align 16
			let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, ok @ abi.s4
			arr = a0
			cnt = a1
			outb = a2
			ok = 1

			a0 = outb
			addr @a1, s_obj_hdr
			addr @a2, s_obj_hdr_end
			a2 -= a1
			invoke bb.push_bytes

			t0 = 1
			mem64[stack + frame.vbase] = t0
			t0 = 0
			mem64[stack + frame.mi] = t0

			while t0 <u cnt do
				t1 = t0
				t1 <<= 3
				mp = mem64[arr + t1]

				// "o part_<mi>\n"
				a0 = outb
				addr @a1, s_obj_o
				addr @a2, s_obj_o_end
				a2 -= a1
				invoke bb.push_bytes
				a0 = outb
				a1 = mem64[stack + frame.mi]
				invoke bb.push_u64_dec
				a0 = outb
				a1 = 10
				invoke bb.push_u8

				// Emit vertices: "v x y z\n"
				t0 = 0
				mem64[stack + frame.i] = t0
				t1 = mem32[mp + abi0.EditMesh.vert_count]
				while t0 <u t1 do
					a0 = outb
					addr @a1, s_obj_v
					a2 = 2
					invoke bb.push_bytes

					t1 = mem64[stack + frame.i]
					t1 <<= 3
					a0 = mem64[mp + abi0.EditMesh.verts_x]
					a0 = mem64[a0 + t1]
					invoke fm.canon_zero
					a1 = r0
					a0 = outb
					invoke iou.push_f64_short
					a0 = outb
					a1 = 32
					invoke bb.push_u8

					t1 = mem64[stack + frame.i]
					t1 <<= 3
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					a0 = mem64[a0 + t1]
					invoke fm.canon_zero
					a1 = r0
					a0 = outb
					invoke iou.push_f64_short
					a0 = outb
					a1 = 32
					invoke bb.push_u8

					t1 = mem64[stack + frame.i]
					t1 <<= 3
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					a0 = mem64[a0 + t1]
					invoke fm.canon_zero
					a1 = r0
					a0 = outb
					invoke iou.push_f64_short
					a0 = outb
					a1 = 10
					invoke bb.push_u8

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
					t1 = mem32[mp + abi0.EditMesh.vert_count]
				end

				// Emit faces: "f i0 i1 i2\n" (1-based)
				t0 = 0
				mem64[stack + frame.i] = t0
				t1 = mem32[mp + abi0.EditMesh.tri_count]
				while t0 <u t1 do
					a0 = outb
					addr @a1, s_obj_f
					a2 = 2
					invoke bb.push_bytes

					t1 = mem64[stack + frame.i]
					t1 <<= 2
					a0 = mem64[mp + abi0.EditMesh.tris_i0]
					a1 = mem32[a0 + t1]
					t0 = mem64[stack + frame.vbase]
					a1 += t0
					a0 = outb
					invoke bb.push_u64_dec
					a0 = outb
					a1 = 32
					invoke bb.push_u8

					t1 = mem64[stack + frame.i]
					t1 <<= 2
					a0 = mem64[mp + abi0.EditMesh.tris_i1]
					a1 = mem32[a0 + t1]
					t0 = mem64[stack + frame.vbase]
					a1 += t0
					a0 = outb
					invoke bb.push_u64_dec
					a0 = outb
					a1 = 32
					invoke bb.push_u8

					t1 = mem64[stack + frame.i]
					t1 <<= 2
					a0 = mem64[mp + abi0.EditMesh.tris_i2]
					a1 = mem32[a0 + t1]
					t0 = mem64[stack + frame.vbase]
					a1 += t0
					a0 = outb
					invoke bb.push_u64_dec
					a0 = outb
					a1 = 10
					invoke bb.push_u8

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
					t1 = mem32[mp + abi0.EditMesh.tri_count]
				end

				t0 = mem64[stack + frame.vbase]
				t1 = mem32[mp + abi0.EditMesh.vert_count]
				t0 += t1
				mem64[stack + frame.vbase] = t0

				t0 = mem64[stack + frame.mi]
				t0 += 1
				mem64[stack + frame.mi] = t0
			end

			a0 = outb
			invoke bb.error
			if r0 ~= 0 then
				r0 = abi0.REGI_ERR_CAP
			else
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// ---- 2. Binary STL Exporter (exact 84 + 50 * total_tris bytes) ----

// export_stl(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out) -> ret0=REGI_OK / error
align 4
stl:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(hdr: u8[80], v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], mi: u64, ti: u64, tot_tris: u64), align 16
			let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, k @ abi.s4
			arr = a0
			cnt = a1
			outb = a2

			// Count total triangles across all meshes
			t0 = 0
			mem64[stack + frame.tot_tris] = t0
			mem64[stack + frame.mi] = t0
			while t0 <u cnt do
				t1 = t0
				t1 <<= 3
				mp = mem64[arr + t1]
				t1 = mem32[mp + abi0.EditMesh.tri_count]
				a0 = mem64[stack + frame.tot_tris]
				a0 += t1
				mem64[stack + frame.tot_tris] = a0
				t0 += 1
			end

			// Write 80-byte STL header + u32_le(tot_tris)
			addr_stack @a0, frame.hdr
			a1 = 80
			invoke mem.zero
			addr_stack @a0, frame.hdr
			addr @a1, s_stl_hdr
			addr @a2, s_stl_hdr_end
			a2 -= a1
			invoke mem.copy

			a0 = outb
			addr_stack @a1, frame.hdr
			a2 = 80
			invoke bb.push_bytes

			a0 = outb
			a1 = mem64[stack + frame.tot_tris]
			invoke bb.push_u32_le

			// Emit 50 bytes per triangle: normal(3xf32) + v0(3xf32) + v1(3xf32) + v2(3xf32) + attr(u16=0)
			t0 = 0
			mem64[stack + frame.mi] = t0
			while t0 <u cnt do
				t1 = t0
				t1 <<= 3
				mp = mem64[arr + t1]

				t0 = 0
				mem64[stack + frame.ti] = t0
				t1 = mem32[mp + abi0.EditMesh.tri_count]
				while t0 <u t1 do
					t1 = t0
					t1 <<= 2

					// Load v0, v1, v2
					a0 = mem64[mp + abi0.EditMesh.tris_i0]
					k = mem32[a0 + t1]
					k <<= 3
					addr_stack @a2, frame.v0
					a0 = mem64[mp + abi0.EditMesh.verts_x]
					a1 = mem64[a0 + k]
					mem64[a2 + fm.Vec3f64.x] = a1
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					a1 = mem64[a0 + k]
					mem64[a2 + fm.Vec3f64.y] = a1
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					a1 = mem64[a0 + k]
					mem64[a2 + fm.Vec3f64.z] = a1

					a0 = mem64[mp + abi0.EditMesh.tris_i1]
					k = mem32[a0 + t1]
					k <<= 3
					addr_stack @a2, frame.v1
					a0 = mem64[mp + abi0.EditMesh.verts_x]
					a1 = mem64[a0 + k]
					mem64[a2 + fm.Vec3f64.x] = a1
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					a1 = mem64[a0 + k]
					mem64[a2 + fm.Vec3f64.y] = a1
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					a1 = mem64[a0 + k]
					mem64[a2 + fm.Vec3f64.z] = a1

					a0 = mem64[mp + abi0.EditMesh.tris_i2]
					k = mem32[a0 + t1]
					k <<= 3
					addr_stack @a2, frame.v2
					a0 = mem64[mp + abi0.EditMesh.verts_x]
					a1 = mem64[a0 + k]
					mem64[a2 + fm.Vec3f64.x] = a1
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					a1 = mem64[a0 + k]
					mem64[a2 + fm.Vec3f64.y] = a1
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					a1 = mem64[a0 + k]
					mem64[a2 + fm.Vec3f64.z] = a1

					// Compute unit outward normal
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

					// Push nrm, v0, v1, v2 as f32_le (12 x 4 = 48 B) + u16_le(0) = 50 B
					addr_stack @k, frame.nrm
					a0 = mem64[k + fm.Vec3f64.x]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le
					a0 = mem64[k + fm.Vec3f64.y]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le
					a0 = mem64[k + fm.Vec3f64.z]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le

					addr_stack @k, frame.v0
					a0 = mem64[k + fm.Vec3f64.x]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le
					a0 = mem64[k + fm.Vec3f64.y]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le
					a0 = mem64[k + fm.Vec3f64.z]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le

					addr_stack @k, frame.v1
					a0 = mem64[k + fm.Vec3f64.x]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le
					a0 = mem64[k + fm.Vec3f64.y]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le
					a0 = mem64[k + fm.Vec3f64.z]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le

					addr_stack @k, frame.v2
					a0 = mem64[k + fm.Vec3f64.x]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le
					a0 = mem64[k + fm.Vec3f64.y]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le
					a0 = mem64[k + fm.Vec3f64.z]
					r0 = f64_to_f32(a0)
					a1 = r0
					a0 = outb
					invoke bb.push_u32_le

					a0 = outb
					a1 = 0
					invoke bb.push_u16_le

					t0 = mem64[stack + frame.ti]
					t0 += 1
					mem64[stack + frame.ti] = t0
					t1 = mem32[mp + abi0.EditMesh.tri_count]
				end

				t0 = mem64[stack + frame.mi]
				t0 += 1
				mem64[stack + frame.mi] = t0
			end

			a0 = outb
			invoke bb.error
			if r0 ~= 0 then
				r0 = abi0.REGI_ERR_CAP
			else
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// ---- 3. Native Binary glTF 2.0 (.glb) Spec-Compliant Linear-PBR Y-Up Exporter ----

// Internal: IEC 61966-2-1 sRGB u8 [0..255] -> linear IEEE-754 f64
align 4
_srgb_u8_to_linear:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let c @ abi.s0
			a0 &= 0xFF
			r0 = i64_to_f64(a0)
			a0 := r0
			movi @a1, F64_255
			r0 = f64_div(a0, a1)
			c = r0

			a0 = c
			movi @a1, F64_SRGB_THRESH
			r0 = f64_cmp_le(a0, a1)
			if r0 ~= 0 then
				a0 = c
				movi @a1, F64_SRGB_SLOPE
				r0 = f64_div(a0, a1)
			else
				a0 = c
				movi @a1, F64_SRGB_A
				r0 = f64_add(a0, a1)
				a0 := r0
				movi @a1, F64_SRGB_A1
				r0 = f64_div(a0, a1)
				a0 := r0
				invoke fm.log
				a0 := r0
				movi @a1, F64_SRGB_GAMMA
				r0 = f64_mul(a0, a1)
				a0 := r0
				invoke fm.exp
			end
		end
		ret
	end

// export_glb(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out) -> ret0=REGI_OK / error
// Converts Z-up -> glTF Y-up: (x, y, z) -> (x, z, -y), emits multi-node scene, linear PBR materials,
// optional TEXCOORD_0 (V-flipped 1-v), compact u16/u32 indices, and dynamically sized buffers.
align 4
glb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], bin_bb: u8[32], json_bb: u8[32], scr_base: u64, scr_sz: u64, meta_ptr: u64, meta_sz: u64, json_cap: u64, bin_cap: u64, acc_cur: u64, mi: u64, ti: u64, vi: u64, px: u64, py: u64, pz: u64), align 16
			let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, k @ abi.s4
			arr = a0
			cnt = a1
			outb = a2

			if cnt == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				// ==== Pass 0: Compute exact dynamic scratch size (meta + JSON + BIN) ====
				t0 = cnt
				t0 <<= 7                            // cnt * GlbPartMeta.SIZE (128)
				mem64[stack + frame.meta_sz] = t0

				t0 = cnt
				movi @t1, 1280
				t0 *= t1
				movi @t1, 1024
				t0 += t1
				mem64[stack + frame.json_cap] = t0

				t0 = 64                             // slack + final 4-byte alignment
				mem64[stack + frame.bin_cap] = t0

				t0 = 0
				mem64[stack + frame.mi] = t0
				while t0 <u cnt do
					t1 = t0
					t1 <<= 3
					mp = mem64[arr + t1]

					// vc = tri_count * 3
					a0 = mem32[mp + abi0.EditMesh.tri_count]
					a1 = a0
					a0 <<= 1
					a0 += a1                        // vc

					// POS (12B) + NRM (12B) = vc * 24
					a1 = a0
					a1 <<= 4
					a2 = a0
					a2 <<= 3
					a1 += a2                        // vc * 24

					// Optional TEXCOORD_0 (vc * 8)
					t1 = mem32[mp + abi0.EditMesh.flags]
					t1 &= abi0.MESH_FLAG_HAS_EXTRA
					if t1 ~= 0 then
						t1 = mem64[mp + abi0.EditMesh.name_off]
						if t1 ~= 0 then
							a2 = mem64[t1 + abi0.MeshExtra.uv_u]
							if a2 ~= 0 then
								a2 = mem64[t1 + abi0.MeshExtra.uv_v]
								if a2 ~= 0 then
									a2 = a0
									a2 <<= 3
									a1 += a2
								end
							end
						end
					end

					// INDICES: u16 (aligned to 4B) if vc <= 65535 else u32
					movi @t1, 65535
					if a0 <=u t1 then
						a2 = a0
						a2 <<= 1
						a2 += 3
						movi @t1, 0xFFFFFFFFFFFFFFFC
						a2 &= t1
					else
						a2 = a0
						a2 <<= 2
					end
					a1 += a2

					t1 = mem64[stack + frame.bin_cap]
					t1 += a1
					mem64[stack + frame.bin_cap] = t1

					t0 = mem64[stack + frame.mi]
					t0 += 1
					mem64[stack + frame.mi] = t0
				end

				// Page-aligned total scratch mmap = meta_sz + json_cap + bin_cap
				a0 = mem64[stack + frame.meta_sz]
				t0 = mem64[stack + frame.json_cap]
				a0 += t0
				t0 = mem64[stack + frame.bin_cap]
				a0 += t0
				a0 += 4095
				movi @t0, 0xFFFFFFFFFFFFF000
				a0 &= t0
				mem64[stack + frame.scr_sz] = a0
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					mem64[stack + frame.scr_base] = r0
					mem64[stack + frame.meta_ptr] = r0

					a1 = r0
					t0 = mem64[stack + frame.meta_sz]
					a1 += t0
					a2 = mem64[stack + frame.json_cap]
					addr_stack @a0, frame.json_bb
					invoke bb.init

					a1 = mem64[stack + frame.scr_base]
					t0 = mem64[stack + frame.meta_sz]
					a1 += t0
					t0 = mem64[stack + frame.json_cap]
					a1 += t0
					a2 = mem64[stack + frame.bin_cap]
					addr_stack @a0, frame.bin_bb
					invoke bb.init

					// ==== Pass 1: Build BIN chunk (POSITION, NORMAL, optional TEXCOORD_0, u16/u32 INDICES) ====
					t0 = 0
					mem64[stack + frame.acc_cur] = t0
					mem64[stack + frame.mi] = t0
					while t0 <u cnt do
						t1 = t0
						t1 <<= 3
						mp = mem64[arr + t1]

						// Meta pointer k = meta_ptr + mi * 128
						k = t0
						k <<= 7
						a0 = mem64[stack + frame.meta_ptr]
						k += a0

						t0 = mem32[mp + abi0.EditMesh.mat_rgba]
						mem32[k + GlbPartMeta.mat_rgba] = t0:32
						t0 = mem32[mp + abi0.EditMesh.mat_mr]
						mem32[k + GlbPartMeta.mat_mr] = t0:32

						t0 = mem32[mp + abi0.EditMesh.tri_count]
						t1 = t0
						t0 <<= 1
						t0 += t1
						mem32[k + GlbPartMeta.v_count] = t0:32

						// Detect valid UV arrays on MeshExtra
						a0 = 0
						t1 = mem32[mp + abi0.EditMesh.flags]
						t1 &= abi0.MESH_FLAG_HAS_EXTRA
						if t1 ~= 0 then
							t1 = mem64[mp + abi0.EditMesh.name_off]
							if t1 ~= 0 then
								a1 = mem64[t1 + abi0.MeshExtra.uv_u]
								if a1 ~= 0 then
									a1 = mem64[t1 + abi0.MeshExtra.uv_v]
									if a1 ~= 0 then
										a0 = 1
									end
								end
							end
						end
						mem32[k + GlbPartMeta.has_uv] = a0:32

						// Select compact u16 indices when v_count <= 65535, else u32
						t0 = mem32[k + GlbPartMeta.v_count]
						movi @t1, 65535
						if t0 <=u t1 then
							a1 = 1
						else
							a1 = 0
						end
						mem32[k + GlbPartMeta.idx_is16] = a1:32

						// Record acc_base and advance acc_cur by (3 + has_uv)
						t1 = mem64[stack + frame.acc_cur]
						mem32[k + GlbPartMeta.acc_base] = t1:32
						t1 += 3
						t1 += a0
						mem64[stack + frame.acc_cur] = t1

						// Initialize min/max bounds (0 if empty, else +-INF)
						if t0 == 0 then
							t1 = 0
							mem64[k + GlbPartMeta.min_x] = t1
							mem64[k + GlbPartMeta.min_y] = t1
							mem64[k + GlbPartMeta.min_z] = t1
							mem64[k + GlbPartMeta.max_x] = t1
							mem64[k + GlbPartMeta.max_y] = t1
							mem64[k + GlbPartMeta.max_z] = t1
						else
							movi @t1, fm.F64_POS_INF
							mem64[k + GlbPartMeta.min_x] = t1
							mem64[k + GlbPartMeta.min_y] = t1
							mem64[k + GlbPartMeta.min_z] = t1
							movi @t1, fm.F64_NEG_INF
							mem64[k + GlbPartMeta.max_x] = t1
							mem64[k + GlbPartMeta.max_y] = t1
							mem64[k + GlbPartMeta.max_z] = t1
						end

						// 1a. POSITION (Y-up: x_g = x, y_g = z, z_g = -y)
						addr_stack @a0, frame.bin_bb
						invoke bb.len
						mem32[k + GlbPartMeta.pos_off] = r0:32

						t0 = 0
						mem64[stack + frame.ti] = t0
						t1 = mem32[mp + abi0.EditMesh.tri_count]
						while t0 <u t1 do
							t1 = 0
							mem64[stack + frame.vi] = t1
							while t1 <u 3 do
								a0 = mem64[stack + frame.ti]
								a0 <<= 2
								if t1 == 0 then
									a1 = mem64[mp + abi0.EditMesh.tris_i0]
								elseif t1 == 1 then
									a1 = mem64[mp + abi0.EditMesh.tris_i1]
								else
									a1 = mem64[mp + abi0.EditMesh.tris_i2]
								end
								a2 = mem32[a1 + a0]
								a2 <<= 3

								// x_g = x -> round via f32 so min/max match f32 buffer exactly
								a0 = mem64[mp + abi0.EditMesh.verts_x]
								a0 = mem64[a0 + a2]
								invoke fm.canon_zero
								a0 := r0
								r0 = f64_to_f32(a0)
								mem64[stack + frame.px] = r0
								a1 = r0
								addr_stack @a0, frame.bin_bb
								invoke bb.push_u32_le
								a0 = mem64[stack + frame.px]
								r0 = f32_to_f64(a0)
								mem64[stack + frame.px] = r0

								// y_g = z
								a0 = mem64[stack + frame.ti]
								a0 <<= 2
								t1 = mem64[stack + frame.vi]
								if t1 == 0 then
									a1 = mem64[mp + abi0.EditMesh.tris_i0]
								elseif t1 == 1 then
									a1 = mem64[mp + abi0.EditMesh.tris_i1]
								else
									a1 = mem64[mp + abi0.EditMesh.tris_i2]
								end
								a2 = mem32[a1 + a0]
								a2 <<= 3
								a0 = mem64[mp + abi0.EditMesh.verts_z]
								a0 = mem64[a0 + a2]
								invoke fm.canon_zero
								a0 := r0
								r0 = f64_to_f32(a0)
								mem64[stack + frame.py] = r0
								a1 = r0
								addr_stack @a0, frame.bin_bb
								invoke bb.push_u32_le
								a0 = mem64[stack + frame.py]
								r0 = f32_to_f64(a0)
								mem64[stack + frame.py] = r0

								// z_g = -y
								a0 = mem64[stack + frame.ti]
								a0 <<= 2
								t1 = mem64[stack + frame.vi]
								if t1 == 0 then
									a1 = mem64[mp + abi0.EditMesh.tris_i0]
								elseif t1 == 1 then
									a1 = mem64[mp + abi0.EditMesh.tris_i1]
								else
									a1 = mem64[mp + abi0.EditMesh.tris_i2]
								end
								a2 = mem32[a1 + a0]
								a2 <<= 3
								a0 = mem64[mp + abi0.EditMesh.verts_y]
								a0 = mem64[a0 + a2]
								invoke fm.neg
								a0 := r0
								invoke fm.canon_zero
								a0 := r0
								r0 = f64_to_f32(a0)
								mem64[stack + frame.pz] = r0
								a1 = r0
								addr_stack @a0, frame.bin_bb
								invoke bb.push_u32_le
								a0 = mem64[stack + frame.pz]
								r0 = f32_to_f64(a0)
								mem64[stack + frame.pz] = r0

								// Update min/max in k
								a0 = mem64[k + GlbPartMeta.min_x]
								a1 = mem64[stack + frame.px]
								r0 = f64_min(a0, a1)
								mem64[k + GlbPartMeta.min_x] = r0
								a0 = mem64[k + GlbPartMeta.max_x]
								a1 = mem64[stack + frame.px]
								r0 = f64_max(a0, a1)
								mem64[k + GlbPartMeta.max_x] = r0

								a0 = mem64[k + GlbPartMeta.min_y]
								a1 = mem64[stack + frame.py]
								r0 = f64_min(a0, a1)
								mem64[k + GlbPartMeta.min_y] = r0
								a0 = mem64[k + GlbPartMeta.max_y]
								a1 = mem64[stack + frame.py]
								r0 = f64_max(a0, a1)
								mem64[k + GlbPartMeta.max_y] = r0

								a0 = mem64[k + GlbPartMeta.min_z]
								a1 = mem64[stack + frame.pz]
								r0 = f64_min(a0, a1)
								mem64[k + GlbPartMeta.min_z] = r0
								a0 = mem64[k + GlbPartMeta.max_z]
								a1 = mem64[stack + frame.pz]
								r0 = f64_max(a0, a1)
								mem64[k + GlbPartMeta.max_z] = r0

								t1 = mem64[stack + frame.vi]
								t1 += 1
								mem64[stack + frame.vi] = t1
							end
							t0 = mem64[stack + frame.ti]
							t0 += 1
							mem64[stack + frame.ti] = t0
							t1 = mem32[mp + abi0.EditMesh.tri_count]
						end

						addr_stack @a0, frame.bin_bb
						invoke bb.len
						t0 = mem32[k + GlbPartMeta.pos_off]
						r0 -= t0
						mem32[k + GlbPartMeta.pos_len] = r0:32

						// 1b. NORMAL (crisp flat Y-up face normals, 3 copies per tri)
						addr_stack @a0, frame.bin_bb
						invoke bb.len
						mem32[k + GlbPartMeta.nrm_off] = r0:32

						t0 = 0
						mem64[stack + frame.ti] = t0
						t1 = mem32[mp + abi0.EditMesh.tri_count]
						while t0 <u t1 do
							t1 = t0
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a2 = mem32[a0 + t1]
							a2 <<= 3
							addr_stack @t0, frame.v0
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a1 = mem64[a0 + a2]
							mem64[t0 + fm.Vec3f64.x] = a1
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a1 = mem64[a0 + a2]
							mem64[t0 + fm.Vec3f64.y] = a1
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a1 = mem64[a0 + a2]
							mem64[t0 + fm.Vec3f64.z] = a1

							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a2 = mem32[a0 + t1]
							a2 <<= 3
							addr_stack @t0, frame.v1
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a1 = mem64[a0 + a2]
							mem64[t0 + fm.Vec3f64.x] = a1
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a1 = mem64[a0 + a2]
							mem64[t0 + fm.Vec3f64.y] = a1
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a1 = mem64[a0 + a2]
							mem64[t0 + fm.Vec3f64.z] = a1

							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a2 = mem32[a0 + t1]
							a2 <<= 3
							addr_stack @t0, frame.v2
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a1 = mem64[a0 + a2]
							mem64[t0 + fm.Vec3f64.x] = a1
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a1 = mem64[a0 + a2]
							mem64[t0 + fm.Vec3f64.y] = a1
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a1 = mem64[a0 + a2]
							mem64[t0 + fm.Vec3f64.z] = a1

							addr_stack @a2, frame.v0
							addr_stack @t1, frame.v1
							a0 = mem64[t1 + fm.Vec3f64.x]
							a1 = mem64[a2 + fm.Vec3f64.x]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.e1
							mem64[t0 + fm.Vec3f64.x] = r0
							addr_stack @a2, frame.v0
							addr_stack @t1, frame.v1
							a0 = mem64[t1 + fm.Vec3f64.y]
							a1 = mem64[a2 + fm.Vec3f64.y]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.e1
							mem64[t0 + fm.Vec3f64.y] = r0
							addr_stack @a2, frame.v0
							addr_stack @t1, frame.v1
							a0 = mem64[t1 + fm.Vec3f64.z]
							a1 = mem64[a2 + fm.Vec3f64.z]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.e1
							mem64[t0 + fm.Vec3f64.z] = r0

							addr_stack @a2, frame.v0
							addr_stack @t1, frame.v2
							a0 = mem64[t1 + fm.Vec3f64.x]
							a1 = mem64[a2 + fm.Vec3f64.x]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.e2
							mem64[t0 + fm.Vec3f64.x] = r0
							addr_stack @a2, frame.v0
							addr_stack @t1, frame.v2
							a0 = mem64[t1 + fm.Vec3f64.y]
							a1 = mem64[a2 + fm.Vec3f64.y]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.e2
							mem64[t0 + fm.Vec3f64.y] = r0
							addr_stack @a2, frame.v0
							addr_stack @t1, frame.v2
							a0 = mem64[t1 + fm.Vec3f64.z]
							a1 = mem64[a2 + fm.Vec3f64.z]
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

							addr_stack @t0, frame.nrm
							a0 = mem64[t0 + fm.Vec3f64.x]
							r0 = f64_to_f32(a0)
							mem64[stack + frame.px] = r0
							addr_stack @t0, frame.nrm
							a0 = mem64[t0 + fm.Vec3f64.z]
							r0 = f64_to_f32(a0)
							mem64[stack + frame.py] = r0
							addr_stack @t0, frame.nrm
							a0 = mem64[t0 + fm.Vec3f64.y]
							invoke fm.neg
							a0 := r0
							r0 = f64_to_f32(a0)
							mem64[stack + frame.pz] = r0

							t1 = 0
							mem64[stack + frame.vi] = t1
							while t1 <u 3 do
								addr_stack @a0, frame.bin_bb
								a1 = mem64[stack + frame.px]
								invoke bb.push_u32_le
								addr_stack @a0, frame.bin_bb
								a1 = mem64[stack + frame.py]
								invoke bb.push_u32_le
								addr_stack @a0, frame.bin_bb
								a1 = mem64[stack + frame.pz]
								invoke bb.push_u32_le
								t1 = mem64[stack + frame.vi]
								t1 += 1
								mem64[stack + frame.vi] = t1
							end

							t0 = mem64[stack + frame.ti]
							t0 += 1
							mem64[stack + frame.ti] = t0
							t1 = mem32[mp + abi0.EditMesh.tri_count]
						end

						addr_stack @a0, frame.bin_bb
						invoke bb.len
						t0 = mem32[k + GlbPartMeta.nrm_off]
						r0 -= t0
						mem32[k + GlbPartMeta.nrm_len] = r0:32

						// 1c. Optional TEXCOORD_0 (f32[2]: u, 1.0 - v)
						t0 = mem32[k + GlbPartMeta.has_uv]
						if t0 ~= 0 then
							addr_stack @a0, frame.bin_bb
							invoke bb.len
							mem32[k + GlbPartMeta.uv_off] = r0:32

							t0 = 0
							mem64[stack + frame.ti] = t0
							t1 = mem32[mp + abi0.EditMesh.tri_count]
							while t0 <u t1 do
								t1 = 0
								mem64[stack + frame.vi] = t1
								while t1 <u 3 do
									a0 = mem64[stack + frame.ti]
									a0 <<= 2
									t0 = mem32[mp + abi0.EditMesh.flags]
									t0 &= abi0.MESH_FLAG_CORNER_UV
									if t0 ~= 0 then
										// Per-corner UVs indexed by ti * 3 + vi (watertight + seam-clean!)
										a2 = mem64[stack + frame.ti]
										a1 = 3
										a2 *= a1
										a2 += t1
									else
										if t1 == 0 then
											a1 = mem64[mp + abi0.EditMesh.tris_i0]
										elseif t1 == 1 then
											a1 = mem64[mp + abi0.EditMesh.tris_i1]
										else
											a1 = mem64[mp + abi0.EditMesh.tris_i2]
										end
										a2 = mem32[a1 + a0]             // vid
									end

									t0 = mem64[mp + abi0.EditMesh.name_off]
									t1 = mem32[t0 + abi0.MeshExtra.vert_count]
									if t1 == 0 then
										t1 = mem32[mp + abi0.EditMesh.vert_count]
									end
									if a2 <u t1 then
										a2 <<= 2
										a0 = mem64[t0 + abi0.MeshExtra.uv_u]
										a1 = mem32[a0 + a2]
										mem64[stack + frame.px] = a1
										a0 = mem64[t0 + abi0.MeshExtra.uv_v]
										a0 = mem32[a0 + a2]
										r0 = f32_to_f64(a0)
										a1 = r0
										movi @a0, fm.F64_ONE
										r0 = f64_sub(a0, a1)
										a0 := r0
										r0 = f64_to_f32(a0)
										mem64[stack + frame.py] = r0
									else
										a0 = 0
										mem64[stack + frame.px] = a0
										movi @a0, 0x3F800000        // 1.0f
										mem64[stack + frame.py] = a0
									end

									addr_stack @a0, frame.bin_bb
									a1 = mem64[stack + frame.px]
									invoke bb.push_u32_le
									addr_stack @a0, frame.bin_bb
									a1 = mem64[stack + frame.py]
									invoke bb.push_u32_le

									t1 = mem64[stack + frame.vi]
									t1 += 1
									mem64[stack + frame.vi] = t1
								end
								t0 = mem64[stack + frame.ti]
								t0 += 1
								mem64[stack + frame.ti] = t0
								t1 = mem32[mp + abi0.EditMesh.tri_count]
							end

							addr_stack @a0, frame.bin_bb
							invoke bb.len
							t0 = mem32[k + GlbPartMeta.uv_off]
							r0 -= t0
							mem32[k + GlbPartMeta.uv_len] = r0:32
						else
							t0 = 0
							mem32[k + GlbPartMeta.uv_off] = t0:32
							mem32[k + GlbPartMeta.uv_len] = t0:32
						end

						// 1d. INDICES (u16 when v_count <= 65535, else u32)
						addr_stack @a0, frame.bin_bb
						invoke bb.len
						mem32[k + GlbPartMeta.idx_off] = r0:32

						t0 = 0
						mem64[stack + frame.vi] = t0
						t1 = mem32[k + GlbPartMeta.v_count]
						while t0 <u t1 do
							a0 = mem32[k + GlbPartMeta.idx_is16]
							if a0 ~= 0 then
								addr_stack @a0, frame.bin_bb
								a1 = t0
								invoke bb.push_u16_le
							else
								addr_stack @a0, frame.bin_bb
								a1 = t0
								invoke bb.push_u32_le
							end
							t0 = mem64[stack + frame.vi]
							t0 += 1
							mem64[stack + frame.vi] = t0
							t1 = mem32[k + GlbPartMeta.v_count]
						end

						addr_stack @a0, frame.bin_bb
						invoke bb.len
						t0 = mem32[k + GlbPartMeta.idx_off]
						r0 -= t0
						mem32[k + GlbPartMeta.idx_len] = r0:32

						// Pad BIN to 4-byte boundary so next part's POSITION bufferView is 4-byte aligned
						addr_stack @a0, frame.bin_bb
						invoke bb.len
						t0 = r0
						t0 &= 3
						while t0 ~= 0 do
							addr_stack @a0, frame.bin_bb
							a1 = 0
							invoke bb.push_u8
							addr_stack @a0, frame.bin_bb
							invoke bb.len
							t0 = r0
							t0 &= 3
						end

						t0 = mem64[stack + frame.mi]
						t0 += 1
						mem64[stack + frame.mi] = t0
					end

					// ==== Pass 2: Build glTF 2.0 JSON chunk ====
					addr_stack @a0, frame.json_bb
					addr @a1, s_glb_open
					addr @a2, s_glb_open_end
					a2 -= a1
					invoke bb.push_bytes

					// scenes[0].nodes = [0, 1, ..., cnt-1]
					t0 = 0
					mem64[stack + frame.mi] = t0
					while t0 <u cnt do
						if t0 >u 0 then
							addr_stack @a0, frame.json_bb
							a1 = ','
							invoke bb.push_u8
						end
						addr_stack @a0, frame.json_bb
						a1 = mem64[stack + frame.mi]
						invoke bb.push_u64_dec
						t0 = mem64[stack + frame.mi]
						t0 += 1
						mem64[stack + frame.mi] = t0
					end

					// nodes[] = [{"name":"part_0","mesh":0}, ...]
					addr_stack @a0, frame.json_bb
					addr @a1, s_glb_nodes
					addr @a2, s_glb_nodes_end
					a2 -= a1
					invoke bb.push_bytes

					t0 = 0
					mem64[stack + frame.mi] = t0
					while t0 <u cnt do
						if t0 >u 0 then
							addr_stack @a0, frame.json_bb
							a1 = ','
							invoke bb.push_u8
						end
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_node0
						addr @a2, s_glb_node0_end
						a2 -= a1
						invoke bb.push_bytes
						addr_stack @a0, frame.json_bb
						a1 = mem64[stack + frame.mi]
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_node1
						addr @a2, s_glb_node1_end
						a2 -= a1
						invoke bb.push_bytes
						addr_stack @a0, frame.json_bb
						a1 = mem64[stack + frame.mi]
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						a1 = '}'
						invoke bb.push_u8

						t0 = mem64[stack + frame.mi]
						t0 += 1
						mem64[stack + frame.mi] = t0
					end

					// meshes[] = [{"name":"part_0","primitives":[...]}, ...]
					addr_stack @a0, frame.json_bb
					addr @a1, s_glb_meshes
					addr @a2, s_glb_meshes_end
					a2 -= a1
					invoke bb.push_bytes

					t0 = 0
					mem64[stack + frame.mi] = t0
					while t0 <u cnt do
						if t0 >u 0 then
							addr_stack @a0, frame.json_bb
							a1 = ','
							invoke bb.push_u8
						end
						k = mem64[stack + frame.mi]
						k <<= 7
						a0 = mem64[stack + frame.meta_ptr]
						k += a0

						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_node0
						addr @a2, s_glb_node0_end
						a2 -= a1
						invoke bb.push_bytes
						addr_stack @a0, frame.json_bb
						a1 = mem64[stack + frame.mi]
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_mesh1
						addr @a2, s_glb_mesh1_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.acc_base]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec

						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_prim1
						addr @a2, s_glb_prim1_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.acc_base]
						a1 += 1
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec

						t0 = mem32[k + GlbPartMeta.has_uv]
						if t0 ~= 0 then
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_prim_uv
							addr @a2, s_glb_prim_uv_end
							a2 -= a1
							invoke bb.push_bytes
							a1 = mem32[k + GlbPartMeta.acc_base]
							a1 += 2
							addr_stack @a0, frame.json_bb
							invoke bb.push_u64_dec
						end

						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_prim2
						addr @a2, s_glb_prim2_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.acc_base]
						a1 += 2
						t0 = mem32[k + GlbPartMeta.has_uv]
						a1 += t0
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec

						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_prim3
						addr @a2, s_glb_prim3_end
						a2 -= a1
						invoke bb.push_bytes
						addr_stack @a0, frame.json_bb
						a1 = mem64[stack + frame.mi]
						invoke bb.push_u64_dec

						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_mesh_end
						addr @a2, s_glb_mesh_end_end
						a2 -= a1
						invoke bb.push_bytes

						t0 = mem64[stack + frame.mi]
						t0 += 1
						mem64[stack + frame.mi] = t0
					end

					// materials[] (IEC 61966-2-1 linear RGB, real alpha, real mat_mr, alphaMode BLEND when a < 255)
					addr_stack @a0, frame.json_bb
					addr @a1, s_glb_mats
					addr @a2, s_glb_mats_end
					a2 -= a1
					invoke bb.push_bytes

					t0 = 0
					mem64[stack + frame.mi] = t0
					while t0 <u cnt do
						if t0 >u 0 then
							addr_stack @a0, frame.json_bb
							a1 = ','
							invoke bb.push_u8
						end
						k = mem64[stack + frame.mi]
						k <<= 7
						a0 = mem64[stack + frame.meta_ptr]
						k += a0

						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_mat0
						addr @a2, s_glb_mat0_end
						a2 -= a1
						invoke bb.push_bytes

						// Linear R, G, B
						a0 = mem32[k + GlbPartMeta.mat_rgba]
						invoke _srgb_u8_to_linear
						a1 = r0
						addr_stack @a0, frame.json_bb
						invoke iou.push_f64_short
						addr_stack @a0, frame.json_bb
						a1 = ','
						invoke bb.push_u8

						a0 = mem32[k + GlbPartMeta.mat_rgba]
						a0 >>= 8
						invoke _srgb_u8_to_linear
						a1 = r0
						addr_stack @a0, frame.json_bb
						invoke iou.push_f64_short
						addr_stack @a0, frame.json_bb
						a1 = ','
						invoke bb.push_u8

						a0 = mem32[k + GlbPartMeta.mat_rgba]
						a0 >>= 16
						invoke _srgb_u8_to_linear
						a1 = r0
						addr_stack @a0, frame.json_bb
						invoke iou.push_f64_short
						addr_stack @a0, frame.json_bb
						a1 = ','
						invoke bb.push_u8

						// Linear Alpha = a / 255.0
						a0 = mem32[k + GlbPartMeta.mat_rgba]
						a0 >>= 24
						a0 &= 0xFF
						mem64[stack + frame.px] = a0        // save alpha u8 for alphaMode check
						r0 = i64_to_f64(a0)
						a0 := r0
						movi @a1, F64_255
						r0 = f64_div(a0, a1)
						a1 = r0
						addr_stack @a0, frame.json_bb
						invoke iou.push_f64_short

						// metallicFactor & roughnessFactor from mat_mr (fallback 0.0, 0.5 only if mat_mr == 0)
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_mat1
						addr @a2, s_glb_mat1_end
						a2 -= a1
						invoke bb.push_bytes

						t0 = mem32[k + GlbPartMeta.mat_mr]
						if t0 == 0 then
							t1 = fm.F64_ZERO
							mem64[stack + frame.py] = t1
							movi @t1, fm.F64_HALF
							mem64[stack + frame.pz] = t1
						else
							a0 = t0
							a0 &= 0xFFFF
							r0 = i64_to_f64(a0)
							a0 := r0
							movi @a1, F64_65535
							r0 = f64_div(a0, a1)
							mem64[stack + frame.py] = r0

							a0 = mem32[k + GlbPartMeta.mat_mr]
							a0 >>= 16
							a0 &= 0xFFFF
							r0 = i64_to_f64(a0)
							a0 := r0
							movi @a1, F64_65535
							r0 = f64_div(a0, a1)
							mem64[stack + frame.pz] = r0
						end

						addr_stack @a0, frame.json_bb
						a1 = mem64[stack + frame.py]
						invoke iou.push_f64_short

						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_mat2
						addr @a2, s_glb_mat2_end
						a2 -= a1
						invoke bb.push_bytes

						addr_stack @a0, frame.json_bb
						a1 = mem64[stack + frame.pz]
						invoke iou.push_f64_short

						t0 = mem64[stack + frame.px]
						if t0 <u 255 then
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_mat_bld
							addr @a2, s_glb_mat_bld_end
							a2 -= a1
							invoke bb.push_bytes
						else
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_mat_end
							addr @a2, s_glb_mat_end_end
							a2 -= a1
							invoke bb.push_bytes
						end

						t0 = mem64[stack + frame.mi]
						t0 += 1
						mem64[stack + frame.mi] = t0
					end

					// accessors[] (3 or 4 per part: POSITION, NORMAL, [TEXCOORD_0], INDICES)
					addr_stack @a0, frame.json_bb
					addr @a1, s_glb_accs
					addr @a2, s_glb_accs_end
					a2 -= a1
					invoke bb.push_bytes

					t0 = 0
					mem64[stack + frame.mi] = t0
					while t0 <u cnt do
						if t0 >u 0 then
							addr_stack @a0, frame.json_bb
							a1 = ','
							invoke bb.push_u8
						end
						k = mem64[stack + frame.mi]
						k <<= 7
						a0 = mem64[stack + frame.meta_ptr]
						k += a0

						// POSITION accessor (bv = acc_base)
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_pos0
						addr @a2, s_glb_acc_pos0_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.acc_base]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_pos1
						addr @a2, s_glb_acc_pos1_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.v_count]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_pos2
						addr @a2, s_glb_acc_pos2_end
						a2 -= a1
						invoke bb.push_bytes
						addr_stack @a0, frame.json_bb
						a1 = mem64[k + GlbPartMeta.min_x]
						invoke iou.push_f64_short
						addr_stack @a0, frame.json_bb
						a1 = ','
						invoke bb.push_u8
						addr_stack @a0, frame.json_bb
						a1 = mem64[k + GlbPartMeta.min_y]
						invoke iou.push_f64_short
						addr_stack @a0, frame.json_bb
						a1 = ','
						invoke bb.push_u8
						addr_stack @a0, frame.json_bb
						a1 = mem64[k + GlbPartMeta.min_z]
						invoke iou.push_f64_short
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_pos3
						addr @a2, s_glb_acc_pos3_end
						a2 -= a1
						invoke bb.push_bytes
						addr_stack @a0, frame.json_bb
						a1 = mem64[k + GlbPartMeta.max_x]
						invoke iou.push_f64_short
						addr_stack @a0, frame.json_bb
						a1 = ','
						invoke bb.push_u8
						addr_stack @a0, frame.json_bb
						a1 = mem64[k + GlbPartMeta.max_y]
						invoke iou.push_f64_short
						addr_stack @a0, frame.json_bb
						a1 = ','
						invoke bb.push_u8
						addr_stack @a0, frame.json_bb
						a1 = mem64[k + GlbPartMeta.max_z]
						invoke iou.push_f64_short
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_pos4
						addr @a2, s_glb_acc_pos4_end
						a2 -= a1
						invoke bb.push_bytes

						// NORMAL accessor (bv = acc_base + 1)
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_pos0
						addr @a2, s_glb_acc_pos0_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.acc_base]
						a1 += 1
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_pos1
						addr @a2, s_glb_acc_pos1_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.v_count]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_nrm2
						addr @a2, s_glb_acc_nrm2_end
						a2 -= a1
						invoke bb.push_bytes

						// Optional TEXCOORD_0 accessor (bv = acc_base + 2)
						t0 = mem32[k + GlbPartMeta.has_uv]
						if t0 ~= 0 then
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_acc_pos0
							addr @a2, s_glb_acc_pos0_end
							a2 -= a1
							invoke bb.push_bytes
							a1 = mem32[k + GlbPartMeta.acc_base]
							a1 += 2
							addr_stack @a0, frame.json_bb
							invoke bb.push_u64_dec
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_acc_pos1
							addr @a2, s_glb_acc_pos1_end
							a2 -= a1
							invoke bb.push_bytes
							a1 = mem32[k + GlbPartMeta.v_count]
							addr_stack @a0, frame.json_bb
							invoke bb.push_u64_dec
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_acc_uv2
							addr @a2, s_glb_acc_uv2_end
							a2 -= a1
							invoke bb.push_bytes
						end

						// INDICES accessor (bv = acc_base + 2 + has_uv)
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_pos0
						addr @a2, s_glb_acc_pos0_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.acc_base]
						a1 += 2
						t0 = mem32[k + GlbPartMeta.has_uv]
						a1 += t0
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						t0 = mem32[k + GlbPartMeta.idx_is16]
						if t0 ~= 0 then
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_acc_i16
							addr @a2, s_glb_acc_i16_end
							a2 -= a1
							invoke bb.push_bytes
						else
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_acc_i32
							addr @a2, s_glb_acc_i32_end
							a2 -= a1
							invoke bb.push_bytes
						end
						a1 = mem32[k + GlbPartMeta.v_count]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_acc_idx2
						addr @a2, s_glb_acc_idx2_end
						a2 -= a1
						invoke bb.push_bytes

						t0 = mem64[stack + frame.mi]
						t0 += 1
						mem64[stack + frame.mi] = t0
					end

					// bufferViews[] (3 or 4 per part)
					addr_stack @a0, frame.json_bb
					addr @a1, s_glb_bvs
					addr @a2, s_glb_bvs_end
					a2 -= a1
					invoke bb.push_bytes

					t0 = 0
					mem64[stack + frame.mi] = t0
					while t0 <u cnt do
						if t0 >u 0 then
							addr_stack @a0, frame.json_bb
							a1 = ','
							invoke bb.push_u8
						end
						k = mem64[stack + frame.mi]
						k <<= 7
						a0 = mem64[stack + frame.meta_ptr]
						k += a0

						// POS bv
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_bv0
						addr @a2, s_glb_bv0_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.pos_off]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_bv1
						addr @a2, s_glb_bv1_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.pos_len]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_bv_arr
						addr @a2, s_glb_bv_arr_end
						a2 -= a1
						invoke bb.push_bytes

						// NRM bv
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_bv0
						addr @a2, s_glb_bv0_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.nrm_off]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_bv1
						addr @a2, s_glb_bv1_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.nrm_len]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_bv_arr
						addr @a2, s_glb_bv_arr_end
						a2 -= a1
						invoke bb.push_bytes

						// Optional UV bv
						t0 = mem32[k + GlbPartMeta.has_uv]
						if t0 ~= 0 then
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_bv0
							addr @a2, s_glb_bv0_end
							a2 -= a1
							invoke bb.push_bytes
							a1 = mem32[k + GlbPartMeta.uv_off]
							addr_stack @a0, frame.json_bb
							invoke bb.push_u64_dec
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_bv1
							addr @a2, s_glb_bv1_end
							a2 -= a1
							invoke bb.push_bytes
							a1 = mem32[k + GlbPartMeta.uv_len]
							addr_stack @a0, frame.json_bb
							invoke bb.push_u64_dec
							addr_stack @a0, frame.json_bb
							addr @a1, s_glb_bv_arr
							addr @a2, s_glb_bv_arr_end
							a2 -= a1
							invoke bb.push_bytes
						end

						// IDX bv
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_bv0
						addr @a2, s_glb_bv0_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.idx_off]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_bv1
						addr @a2, s_glb_bv1_end
						a2 -= a1
						invoke bb.push_bytes
						a1 = mem32[k + GlbPartMeta.idx_len]
						addr_stack @a0, frame.json_bb
						invoke bb.push_u64_dec
						addr_stack @a0, frame.json_bb
						addr @a1, s_glb_bv_el
						addr @a2, s_glb_bv_el_end
						a2 -= a1
						invoke bb.push_bytes

						t0 = mem64[stack + frame.mi]
						t0 += 1
						mem64[stack + frame.mi] = t0
					end

					// buffers[0].byteLength
					addr_stack @a0, frame.json_bb
					addr @a1, s_glb_buf0
					addr @a2, s_glb_buf0_end
					a2 -= a1
					invoke bb.push_bytes
					addr_stack @a0, frame.bin_bb
					invoke bb.len
					a1 = r0
					addr_stack @a0, frame.json_bb
					invoke bb.push_u64_dec
					addr_stack @a0, frame.json_bb
					addr @a1, s_glb_buf1
					addr @a2, s_glb_buf1_end
					a2 -= a1
					invoke bb.push_bytes

					// Pad JSON chunk to 4-byte boundary with 0x20 space
					addr_stack @a0, frame.json_bb
					invoke bb.len
					t0 = r0
					t0 &= 3
					while t0 ~= 0 do
						addr_stack @a0, frame.json_bb
						a1 = 32
						invoke bb.push_u8
						addr_stack @a0, frame.json_bb
						invoke bb.len
						t0 = r0
						t0 &= 3
					end

					// ==== Pass 3: Assemble GLB Container into outb ====
					addr_stack @a0, frame.json_bb
					invoke bb.len
					mem64[stack + frame.px] = r0            // json_len
					addr_stack @a0, frame.bin_bb
					invoke bb.len
					mem64[stack + frame.py] = r0            // bin_len

					// GLB 12-byte header: magic, version=2, total_len = 28 + json_len + bin_len
					a0 = outb
					movi @a1, GLB_MAGIC
					invoke bb.push_u32_le
					a0 = outb
					a1 = GLB_VERSION
					invoke bb.push_u32_le
					a1 = 28
					t0 = mem64[stack + frame.px]
					a1 += t0
					t0 = mem64[stack + frame.py]
					a1 += t0
					a0 = outb
					invoke bb.push_u32_le

					// JSON chunk
					a0 = outb
					a1 = mem64[stack + frame.px]
					invoke bb.push_u32_le
					a0 = outb
					movi @a1, GLB_CHUNK_JSON
					invoke bb.push_u32_le
					addr_stack @a0, frame.json_bb
					invoke bb.data
					a1 = r0
					a0 = outb
					a2 = mem64[stack + frame.px]
					invoke bb.push_bytes

					// BIN chunk
					a0 = outb
					a1 = mem64[stack + frame.py]
					invoke bb.push_u32_le
					a0 = outb
					movi @a1, GLB_CHUNK_BIN
					invoke bb.push_u32_le
					addr_stack @a0, frame.bin_bb
					invoke bb.data
					a1 = r0
					a0 = outb
					a2 = mem64[stack + frame.py]
					invoke bb.push_bytes

					// Check bin_bb and json_bb for scratch overflow before releasing scratch mmap
					addr_stack @a0, frame.bin_bb
					invoke bb.error
					mem64[stack + frame.px] = r0
					addr_stack @a0, frame.json_bb
					invoke bb.error
					t0 = mem64[stack + frame.px]
					t0 |= r0
					mem64[stack + frame.px] = t0

					// Release dynamically-sized scratch buffer
					a0 = mem64[stack + frame.scr_base]
					a1 = mem64[stack + frame.scr_sz]
					invoke vm.free

					a0 = outb
					invoke bb.error
					t0 = mem64[stack + frame.px]
					t0 |= r0
					if t0 ~= 0 then
						r0 = abi0.REGI_ERR_CAP
					else
						r0 = abi0.REGI_OK
					end
				end
			end
		end
		ret
	end

end
