// src/l6_io/codec/usd_scene.asm — Layer 6: OpenUSD (.usda), Biovision (.bvh) Mocap,
//                                 Niantic SPZ v2 Gaussian Splatting Codec & Interchange Loss Disclosure
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l3_domain/rig/armature.asm,
//               std/fmt.asm, std/fmt_float.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l3_domain/rig/armature.asm" as rig
import "l6_io/io_util.asm" as iou
import "std/ds/bytebuf.asm" as bb

// ---- Interchange Format IDs for Loss Disclosure ----
enum FormatId
	BLEND = 1
	USDA
	GLB
	OBJ
	STL
	PLY
	VOX
	EXR
	QOI
	HDR
	SPZ
	BVH
	OTIO
end
FMT_COUNT           = 13

// ---- Niantic SPZ v2 Constants ----
SPZ_MAGIC           = 0x5053474E        // "NGSP" little-endian
SPZ_VERSION         = 2
SPZ_HEADER_SIZE     = 16
SPZ_FRAC_BITS       = 12
SPZ_BYTES_PER_PT    = 19                // 9 (int24 xyz) + 1 (alpha) + 3 (rgb) + 3 (scale xyz) + 3 (rot xyz)

// ---- BVH Hierarchy Stack Limit ----
BVH_MAX_BONES       = 64

// ---- IEEE-754 f64 Constants ----
USD_F64_HALF        = 0x3FE0000000000000    // 0.5
USD_F64_TEN         = 0x4024000000000000    // 10.0
USD_F64_SIXTEEN     = 0x4030000000000000    // 16.0
USD_F64_127_5       = 0x405FE00000000000    // 127.5
USD_F64_255         = 0x406FE00000000000    // 255.0
USD_F64_4096        = 0x40B0000000000000    // 4096.0
USD_F64_65535       = 0x40EFFFE000000000    // 65535.0
USD_F64_RAD_TO_DEG  = 0x404CA5DC1A63C1F8    // 180.0 / pi
USD_F64_GIMBAL      = 0x3FEFFFFE76C8B439    // 0.999999
USD_F64_SRGB_THRESH = 0x3FA4B5DCC63F1412    // 0.04045
USD_F64_SRGB_SLOPE  = 0x4029D70A3D70A3D7    // 12.92
USD_F64_SRGB_A      = 0x3FAC28F5C28F5C29    // 0.055
USD_F64_SRGB_A1     = 0x3FF0E147AE147AE1    // 1.055
USD_F64_SRGB_GAMMA  = 0x4003333333333333    // 2.4

// ---- Compact 64-byte Gaussian Splat (IEEE-754 f64; isotropic ABI-compatible with mcp.asm) ----
struct SpzSplat, layout=c
	x:      u64                         // +0   position X (f64)
	y:      u64                         // +8   position Y (f64)
	z:      u64                         // +16  position Z (f64)
	r:      u64                         // +24  color R [0, 1] (f64)
	g:      u64                         // +32  color G [0, 1] (f64)
	b:      u64                         // +40  color B [0, 1] (f64)
	alpha:  u64                         // +48  opacity [0, 1] (f64)
	scale:  u64                         // +56  isotropic log-scale (f64)
end
assert SpzSplat.SIZE == 64

// ---- Full 112-byte Anisotropic Gaussian Splat with Unit Quaternion Rotation ----
struct SpzSplatFull, layout=c
	x:       u64                        // +0   position X (f64)
	y:       u64                        // +8   position Y (f64)
	z:       u64                        // +16  position Z (f64)
	r:       u64                        // +24  color R [0, 1] (f64)
	g:       u64                        // +32  color G [0, 1] (f64)
	b:       u64                        // +40  color B [0, 1] (f64)
	alpha:   u64                        // +48  opacity [0, 1] (f64)
	scale_x: u64                        // +56  anisotropic log-scale X (f64)
	scale_y: u64                        // +64  anisotropic log-scale Y (f64)
	scale_z: u64                        // +72  anisotropic log-scale Z (f64)
	rot_x:   u64                        // +80  unit quaternion X (f64)
	rot_y:   u64                        // +88  unit quaternion Y (f64)
	rot_z:   u64                        // +96  unit quaternion Z (f64)
	rot_w:   u64                        // +104 unit quaternion W (f64)
end
assert SpzSplatFull.SIZE == 112

// ---- Public Contracts ----

// export_usda(arg0=**EditMesh meshes, arg1=mcnt, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract export_usda
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

// export_bvh(arg0=*rig.Bone bones, arg1=bone_count, arg2=frame_count, arg3=frame_time_f64, arg4=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract export_bvh
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// spz_encode(arg0=*SpzSplat splats, arg1=count, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract spz_encode
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// spz_decode(arg0=*u8 data, arg1=len, arg2=*SpzSplat out_splats, arg3=cap) -> ret0=decoded_count_or_neg_err
contract spz_decode
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// spz_encode_full(arg0=*SpzSplatFull splats, arg1=count, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract spz_encode_full
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// spz_decode_full(arg0=*u8 data, arg1=len, arg2=*SpzSplatFull out_splats, arg3=cap) -> ret0=decoded_count_or_neg_err
contract spz_decode_full
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// io_loss_report(arg0=fmt_id, arg1=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract io_loss_report
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

// ---- Private Helper Contracts ----

contract _usd_push_indent
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _usd_srgb_u8_to_linear
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _usd_tri_normal
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract _usd_quat_to_bvh_zxy_deg
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract _usd_f64_round_i64
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

contract _usd_quant_u8
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _usd_quant_scale
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract _usd_unquant_scale
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

contract _usd_push_spz_rot
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract _usd_read_spz_rot
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract _usd_push_i24_coord
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _usd_read_i24_coord
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

region rodata
// ---- OpenUSD (.usda) Strings ----
s_usda_hdr:     byte "#usda 1.0\n(\n    metersPerUnit = 1\n    upAxis = \"Z\"\n)\n\ndef Xform \"World\"\n{\n"
s_usda_hdr_end:
s_usda_mat0:    byte "    def Material \"Mat_"
s_usda_mat0_end:
s_usda_mat1:    byte "\"\n    {\n        token outputs:surface.connect = </World/Mat_"
s_usda_mat1_end:
s_usda_mat2:    byte "/PreviewSurface.outputs:surface>\n\n        def Shader \"PreviewSurface\"\n        {\n            uniform token info:id = \"UsdPreviewSurface\"\n            color3f inputs:diffuseColor = ("
s_usda_mat2_end:
s_usda_mat3:    byte ")\n            float inputs:metallic = "
s_usda_mat3_end:
s_usda_mat4:    byte "\n            float inputs:roughness = "
s_usda_mat4_end:
s_usda_mat5:    byte "\n            float inputs:opacity = "
s_usda_mat5_end:
s_usda_mat6:    byte "\n            token outputs:surface\n        }\n    }\n"
s_usda_mat6_end:
s_usda_m0:      byte "    def Mesh \"Part_"
s_usda_m0_end:
s_usda_m1:      byte "\"\n    {\n        rel material:binding = </World/Mat_"
s_usda_m1_end:
s_usda_m2:      byte ">\n        int[] faceVertexCounts = ["
s_usda_m2_end:
s_usda_idx:     byte "]\n        int[] faceVertexIndices = ["
s_usda_idx_end:
s_usda_pts:     byte "]\n        point3f[] points = ["
s_usda_pts_end:
s_usda_nrm:     byte "]\n        normal3f[] normals = ["
s_usda_nrm_end:
s_usda_nrm_end2: byte "] (\n            interpolation = \"uniform\"\n        )\n        color3f[] primvars:displayColor = [("
s_usda_nrm_end2_end:
s_usda_st0:     byte ")]\n        texCoord2f[] primvars:st = ["
s_usda_st0_end:
s_usda_st1:     byte "] (\n            interpolation = \"vertex\"\n        )\n    }\n"
s_usda_st1_end:
s_usda_st1_fv:  byte "] (\n            interpolation = \"faceVarying\"\n        )\n    }\n"
s_usda_st1_fv_end:
s_usda_mend:    byte ")]\n    }\n"
s_usda_mend_end:
s_usda_end:     byte "}\n"
s_usda_end_end:
s_comma_sp:     byte ", "

// ---- Biovision (.bvh) Strings ----
s_bvh_hier:     byte "HIERARCHY\n"
s_bvh_hier_end:
s_bvh_root:     byte "ROOT Bone_"
s_bvh_root_end:
s_bvh_joint:    byte "JOINT Bone_"
s_bvh_joint_end:
s_bvh_open:     byte "{\n"
s_bvh_close:    byte "}\n"
s_bvh_off:      byte "OFFSET "
s_bvh_off_end:
s_bvh_ch6:      byte "CHANNELS 6 Xposition Yposition Zposition Zrotation Xrotation Yrotation\n"
s_bvh_ch6_end:
s_bvh_ch3:      byte "CHANNELS 3 Zrotation Xrotation Yrotation\n"
s_bvh_ch3_end:
s_bvh_endsite:  byte "End Site\n"
s_bvh_endsite_end:
s_bvh_mot:      byte "MOTION\nFrames: "
s_bvh_mot_end:
s_bvh_ft:       byte "\nFrame Time: "
s_bvh_ft_end:
s_two_sp:       byte "  "

// ---- Interchange Loss Disclosure JSON Reports (FMT_BLEND=1 .. FMT_OTIO=13; 100% Honest) ----
s_loss_1:   byte "{\"format\":\"blend\",\"id\":1,\"lossless\":false,\"preserved\":[\"regigigas_sdna_meshes\",\"f64_vertices\",\"tri_tags\",\"mat_rgba_mr\"],\"lost\":[\"blender_native_scene_objects\",\"uvs\",\"textures\",\"armatures\",\"keyframes\",\"procedural_sdf_nodes\"]}\n"
s_loss_1_end:
s_loss_2:   byte "{\"format\":\"usda\",\"id\":2,\"lossless\":false,\"preserved\":[\"meshes\",\"normals\",\"uvs\",\"UsdPreviewSurface\",\"display_color\",\"z_up_hierarchy\"],\"lost\":[\"textures\",\"armatures\",\"keyframes\",\"procedural_sdf\",\"physics_sim\"]}\n"
s_loss_2_end:
s_loss_3:   byte "{\"format\":\"glb\",\"id\":3,\"lossless\":false,\"preserved\":[\"tri_meshes\",\"normals\",\"uvs\",\"pbr_metallic_roughness\",\"y_up_hierarchy\"],\"lost\":[\"f64_precision\",\"quad_topology\",\"embedded_textures\",\"armatures\",\"animation\",\"procedural_modifiers\"]}\n"
s_loss_3_end:
s_loss_4:   byte "{\"format\":\"obj\",\"id\":4,\"lossless\":false,\"preserved\":[\"positions\",\"tri_faces\",\"part_groups\"],\"lost\":[\"normals\",\"uvs\",\"pbr_materials\",\"armatures\",\"animation\",\"hierarchy\"]}\n"
s_loss_4_end:
s_loss_5:   byte "{\"format\":\"stl\",\"id\":5,\"lossless\":false,\"preserved\":[\"tri_geometry\",\"face_normals\"],\"lost\":[\"vertex_sharing\",\"f64_precision\",\"materials\",\"colors\",\"uvs\",\"hierarchy\",\"animation\"]}\n"
s_loss_5_end:
s_loss_6:   byte "{\"format\":\"ply\",\"id\":6,\"lossless\":false,\"preserved\":[\"vertices\",\"vertex_colors\",\"tri_faces\"],\"lost\":[\"normals\",\"uvs\",\"pbr_materials\",\"hierarchy\",\"rigging\",\"animation\"]}\n"
s_loss_6_end:
s_loss_7:   byte "{\"format\":\"vox\",\"id\":7,\"lossless\":false,\"preserved\":[\"voxel_grid\",\"palette_colors\"],\"lost\":[\"smooth_surfaces\",\"f64_geometry\",\"uvs\",\"pbr_materials\",\"animation\"]}\n"
s_loss_7_end:
s_loss_8:   byte "{\"format\":\"exr\",\"id\":8,\"lossless\":false,\"preserved\":[\"linear_hdr_radiance\",\"half_f16_rgba_scanlines\"],\"lost\":[\"full_f32_precision\",\"multi_layer_aovs\",\"3d_scene_geometry\",\"camera_rig\",\"keyframes\"]}\n"
s_loss_8_end:
s_loss_9:   byte "{\"format\":\"qoi\",\"id\":9,\"lossless\":false,\"preserved\":[\"lossless_srgb_8bit_rgba_pixels\"],\"lost\":[\"hdr_dynamic_range\",\"linear_radiance\",\"depth_aovs\",\"3d_scene\"]}\n"
s_loss_9_end:
s_loss_10:  byte "{\"format\":\"hdr\",\"id\":10,\"lossless\":false,\"preserved\":[\"linear_hdr_radiance\",\"rgbe_shared_exponent\"],\"lost\":[\"alpha_channel\",\"full_f32_precision\",\"3d_scene\"]}\n"
s_loss_10_end:
s_loss_11:  byte "{\"format\":\"spz\",\"id\":11,\"lossless\":false,\"preserved\":[\"gaussian_positions_q24\",\"alpha_u8\",\"rgb_u8\",\"anisotropic_scale_u24\",\"quaternion_rot_u24\"],\"lost\":[\"f64_precision\",\"higher_order_sh\",\"gzip_compression\",\"mesh_topology\"]}\n"
s_loss_11_end:
s_loss_12:  byte "{\"format\":\"bvh\",\"id\":12,\"lossless\":false,\"preserved\":[\"skeleton_hierarchy\",\"rest_offsets\",\"root_pose_pos\",\"joint_zxy_rotations\"],\"lost\":[\"per_frame_keyframe_curves\",\"mesh_geometry\",\"skin_weights\",\"bbone_segments\",\"ik_constraints\"]}\n"
s_loss_12_end:
s_loss_13:  byte "{\"format\":\"otio\",\"id\":13,\"lossless\":false,\"preserved\":[\"timeline_tracks\",\"clips\",\"markers\",\"frame_rates\"],\"lost\":[\"rendered_pixels\",\"3d_scene_assets\",\"shader_graphs\"]}\n"
s_loss_13_end:
end

region text

// ============================================================================
// Private Helpers
// ============================================================================

// _usd_push_indent(arg0=*ByteBuf, arg1=depth)
align 4
_usd_push_indent:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2

		frame save abi.lr, abi.s0, abi.s1, align 16
			let bbp @ abi.s0, rem @ abi.s1
			bbp = a0
			rem = a1
			while rem >u 0 do
				a0 = bbp
				addr @a1, s_two_sp
				a2 = 2
				invoke bb.push_bytes
				rem -= 1
			end
		end
		ret
	end

// _usd_srgb_u8_to_linear(arg0=u8_val) -> ret0=linear_f64_bits (IEC 61966-2-1, exact 0->0.0, 255->1.0)
align 4
_usd_srgb_u8_to_linear:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, align 16
			let c @ abi.s0
			a0 &= 0xFF
			if a0 == 0 then
				r0 = 0
			elseif a0 == 255 then
				movi @r0, fm.F64_ONE
			else
				invoke fm.from_i64
				a0 := r0
				movi @a1, USD_F64_255
				invoke fm.div
				c = r0

				a0 = c
				movi @a1, USD_F64_SRGB_THRESH
				invoke fm.cmp_le
				if r0 ~= 0 then
					a0 = c
					movi @a1, USD_F64_SRGB_SLOPE
					invoke fm.div
				else
					a0 = c
					movi @a1, USD_F64_SRGB_A
					invoke fm.add
					a0 := r0
					movi @a1, USD_F64_SRGB_A1
					invoke fm.div
					a0 := r0
					invoke fm.log
					a0 := r0
					movi @a1, USD_F64_SRGB_GAMMA
					invoke fm.mul
					a0 := r0
					invoke fm.exp
				end
			end
		end
		ret
	end

// _usd_tri_normal(arg0=*EditMesh mp, arg1=tri_idx, arg2=*Vec3 out_nrm)
// Computes outward unit face normal normalize((v1 - v0) x (v2 - v0)), fallback (0, 0, 1).
align 4
_usd_tri_normal:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24]), align 16
			let mp @ abi.s0, ti @ abi.s1, outp @ abi.s2
			mp = a0
			ti = a1
			outp = a2

			// Default fallback normal (0, 0, 1)
			t0 = 0
			mem64[outp + 0] = t0
			mem64[outp + 8] = t0
			movi @t0, fm.F64_ONE
			mem64[outp + 16] = t0

			t0 = mem32[mp + abi0.EditMesh.vert_count]
			t1 = ti
			t1 <<= 2
			a0 = mem64[mp + abi0.EditMesh.tris_i0]
			a0 = mem32[a0 + t1]
			a1 = mem64[mp + abi0.EditMesh.tris_i1]
			a1 = mem32[a1 + t1]
			a2 = mem64[mp + abi0.EditMesh.tris_i2]
			a2 = mem32[a2 + t1]

			if a0 <u t0 then
				if a1 <u t0 then
					if a2 <u t0 then
						// Load v0, v1, v2
						a0 <<= 3
						addr_stack @t1, frame.v0
						t0 = mem64[mp + abi0.EditMesh.verts_x]
						t0 = mem64[t0 + a0]
						mem64[t1 + 0] = t0
						t0 = mem64[mp + abi0.EditMesh.verts_y]
						t0 = mem64[t0 + a0]
						mem64[t1 + 8] = t0
						t0 = mem64[mp + abi0.EditMesh.verts_z]
						t0 = mem64[t0 + a0]
						mem64[t1 + 16] = t0

						a1 <<= 3
						addr_stack @t1, frame.v1
						t0 = mem64[mp + abi0.EditMesh.verts_x]
						t0 = mem64[t0 + a1]
						mem64[t1 + 0] = t0
						t0 = mem64[mp + abi0.EditMesh.verts_y]
						t0 = mem64[t0 + a1]
						mem64[t1 + 8] = t0
						t0 = mem64[mp + abi0.EditMesh.verts_z]
						t0 = mem64[t0 + a1]
						mem64[t1 + 16] = t0

						a2 <<= 3
						addr_stack @t1, frame.v2
						t0 = mem64[mp + abi0.EditMesh.verts_x]
						t0 = mem64[t0 + a2]
						mem64[t1 + 0] = t0
						t0 = mem64[mp + abi0.EditMesh.verts_y]
						t0 = mem64[t0 + a2]
						mem64[t1 + 8] = t0
						t0 = mem64[mp + abi0.EditMesh.verts_z]
						t0 = mem64[t0 + a2]
						mem64[t1 + 16] = t0

						// e1 = v1 - v0, e2 = v2 - v0
						addr_stack @a0, frame.e1
						addr_stack @a1, frame.v1
						addr_stack @a2, frame.v0
						invoke fm.vec3_sub

						addr_stack @a0, frame.e2
						addr_stack @a1, frame.v2
						addr_stack @a2, frame.v0
						invoke fm.vec3_sub

						// nrm = cross(e1, e2), normalize
						addr_stack @a0, frame.e1
						addr_stack @a1, frame.e2
						addr_stack @a2, frame.nrm
						invoke fm.vec3_cross

						addr_stack @a0, frame.nrm
						a1 = a0
						invoke fm.vec3_norm
						a0 := r0
						movi @a1, fm.F64_EPS
						invoke fm.cmp_gt
						if r0 ~= 0 then
							addr_stack @t1, frame.nrm
							t0 = mem64[t1 + 0]
							mem64[outp + 0] = t0
							t0 = mem64[t1 + 8]
							mem64[outp + 8] = t0
							t0 = mem64[t1 + 16]
							mem64[outp + 16] = t0
						end
					end
				end
			end
		end
		ret
	end

// _usd_quat_to_bvh_zxy_deg(arg0=*Quat q_xyzw, arg1=*Vec3 out_zxy_deg)
// Converts unit quaternion (x,y,z,w) -> intrinsic ZXY Euler angles (Zrot, Xrot, Yrot) in degrees.
// Zero-initialized quaternion (||q||^2 < eps) cleanly yields (0, 0, 0).
align 4
_usd_quat_to_bvh_zxy_deg:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(qx: u64, qy: u64, qz: u64, qw: u64, sinx: u64, rz: u64, rx: u64, ry: u64, tmp0: u64, tmp1: u64), align 16
			let qp @ abi.s0, outp @ abi.s1, acc @ abi.s2, invn @ abi.s3
			qp = a0
			outp = a1

			// Default (0, 0, 0)
			t0 = 0
			mem64[outp + 0] = t0
			mem64[outp + 8] = t0
			mem64[outp + 16] = t0

			// Compute norm^2 = qx^2 + qy^2 + qz^2 + qw^2
			a0 = mem64[qp + 0]
			a1 = a0
			invoke fm.mul
			acc = r0

			a0 = mem64[qp + 8]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = acc
			invoke fm.add
			acc = r0

			a0 = mem64[qp + 16]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = acc
			invoke fm.add
			acc = r0

			a0 = mem64[qp + 24]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = acc
			invoke fm.add
			acc = r0

			a0 = acc
			movi @a1, fm.F64_EPS
			invoke fm.cmp_gt
			if r0 ~= 0 then
				// Normalize quaternion
				a0 = acc
				invoke fm.sqrt
				a1 = r0
				movi @a0, fm.F64_ONE
				invoke fm.div
				invn = r0

				a0 = mem64[qp + 0]
				a1 = invn
				invoke fm.mul
				mem64[stack + frame.qx] = r0

				a0 = mem64[qp + 8]
				a1 = invn
				invoke fm.mul
				mem64[stack + frame.qy] = r0

				a0 = mem64[qp + 16]
				a1 = invn
				invoke fm.mul
				mem64[stack + frame.qz] = r0

				a0 = mem64[qp + 24]
				a1 = invn
				invoke fm.mul
				mem64[stack + frame.qw] = r0

				// sinx = clamp(2 * (qy*qz + qw*qx), -1.0, 1.0)
				a0 = mem64[stack + frame.qy]
				a1 = mem64[stack + frame.qz]
				invoke fm.mul
				mem64[stack + frame.tmp0] = r0
				a0 = mem64[stack + frame.qw]
				a1 = mem64[stack + frame.qx]
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.tmp0]
				invoke fm.add
				a0 := r0
				movi @a1, fm.F64_TWO
				invoke fm.mul
				a0 := r0
				movi @a1, fm.F64_NEG_ONE
				invoke fm.max
				a0 := r0
				movi @a1, fm.F64_ONE
				invoke fm.min
				mem64[stack + frame.sinx] = r0

				// rx = atan2(sinx, sqrt(max(0, 1 - sinx^2)))
				a0 := r0
				a1 = r0
				invoke fm.mul
				a1 = r0
				movi @a0, fm.F64_ONE
				invoke fm.sub
				a0 := r0
				a1 = 0
				invoke fm.max
				a0 := r0
				invoke fm.sqrt
				a1 = r0
				a0 = mem64[stack + frame.sinx]
				invoke fm.atan2
				mem64[stack + frame.rx] = r0

				// Check gimbal lock: |sinx| < 0.999999
				a0 = mem64[stack + frame.sinx]
				invoke fm.abs
				a0 := r0
				movi @a1, USD_F64_GIMBAL
				invoke fm.cmp_lt
				if r0 ~= 0 then
					// rz = atan2(2*(qw*qz - qx*qy), 1 - 2*(qx^2 + qz^2))
					a0 = mem64[stack + frame.qw]
					a1 = mem64[stack + frame.qz]
					invoke fm.mul
					mem64[stack + frame.tmp0] = r0
					a0 = mem64[stack + frame.qx]
					a1 = mem64[stack + frame.qy]
					invoke fm.mul
					a1 = r0
					a0 = mem64[stack + frame.tmp0]
					invoke fm.sub
					a0 := r0
					movi @a1, fm.F64_TWO
					invoke fm.mul
					mem64[stack + frame.tmp0] = r0

					a0 = mem64[stack + frame.qx]
					a1 = a0
					invoke fm.mul
					mem64[stack + frame.tmp1] = r0
					a0 = mem64[stack + frame.qz]
					a1 = a0
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.tmp1]
					invoke fm.add
					a0 := r0
					movi @a1, fm.F64_TWO
					invoke fm.mul
					a1 = r0
					movi @a0, fm.F64_ONE
					invoke fm.sub
					a1 = r0
					a0 = mem64[stack + frame.tmp0]
					invoke fm.atan2
					mem64[stack + frame.rz] = r0

					// ry = atan2(2*(qw*qy - qx*qz), 1 - 2*(qx^2 + qy^2))
					a0 = mem64[stack + frame.qw]
					a1 = mem64[stack + frame.qy]
					invoke fm.mul
					mem64[stack + frame.tmp0] = r0
					a0 = mem64[stack + frame.qx]
					a1 = mem64[stack + frame.qz]
					invoke fm.mul
					a1 = r0
					a0 = mem64[stack + frame.tmp0]
					invoke fm.sub
					a0 := r0
					movi @a1, fm.F64_TWO
					invoke fm.mul
					mem64[stack + frame.tmp0] = r0

					a0 = mem64[stack + frame.qx]
					a1 = a0
					invoke fm.mul
					mem64[stack + frame.tmp1] = r0
					a0 = mem64[stack + frame.qy]
					a1 = a0
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.tmp1]
					invoke fm.add
					a0 := r0
					movi @a1, fm.F64_TWO
					invoke fm.mul
					a1 = r0
					movi @a0, fm.F64_ONE
					invoke fm.sub
					a1 = r0
					a0 = mem64[stack + frame.tmp0]
					invoke fm.atan2
					mem64[stack + frame.ry] = r0
				else
					// Gimbal lock: ry = 0, rz = atan2(2*(qx*qy + qw*qz), 1 - 2*(qy^2 + qz^2))
					t0 = 0
					mem64[stack + frame.ry] = t0

					a0 = mem64[stack + frame.qx]
					a1 = mem64[stack + frame.qy]
					invoke fm.mul
					mem64[stack + frame.tmp0] = r0
					a0 = mem64[stack + frame.qw]
					a1 = mem64[stack + frame.qz]
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.tmp0]
					invoke fm.add
					a0 := r0
					movi @a1, fm.F64_TWO
					invoke fm.mul
					mem64[stack + frame.tmp0] = r0

					a0 = mem64[stack + frame.qy]
					a1 = a0
					invoke fm.mul
					mem64[stack + frame.tmp1] = r0
					a0 = mem64[stack + frame.qz]
					a1 = a0
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.tmp1]
					invoke fm.add
					a0 := r0
					movi @a1, fm.F64_TWO
					invoke fm.mul
					a1 = r0
					movi @a0, fm.F64_ONE
					invoke fm.sub
					a1 = r0
					a0 = mem64[stack + frame.tmp0]
					invoke fm.atan2
					mem64[stack + frame.rz] = r0
				end

				// Convert radians -> degrees into outp[0..2] = (Zrot, Xrot, Yrot)
				a0 = mem64[stack + frame.rz]
				movi @a1, USD_F64_RAD_TO_DEG
				invoke fm.mul
				mem64[outp + 0] = r0

				a0 = mem64[stack + frame.rx]
				movi @a1, USD_F64_RAD_TO_DEG
				invoke fm.mul
				mem64[outp + 8] = r0

				a0 = mem64[stack + frame.ry]
				movi @a1, USD_F64_RAD_TO_DEG
				invoke fm.mul
				mem64[outp + 16] = r0
			end
		end
		ret
	end

// _usd_f64_round_i64(arg0=f64_bits) -> ret0=i64 (round half away from zero)
align 4
_usd_f64_round_i64:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, align 16
			t0 = a0
			t0 >>= 63
			movi @a1, USD_F64_HALF
			if t0 == 0 then
				invoke fm.add
			else
				invoke fm.sub
			end
			a0 := r0
			invoke fm.to_i64_trunc
		end
		ret
	end

// _usd_quant_u8(arg0=f64_bits) -> ret0=u8 clamped [0, 255]
align 4
_usd_quant_u8:
	do
		let a0 @ abi.arg0
		let r0 @ abi.ret0

		frame save abi.lr, align 16
			invoke _usd_f64_round_i64
			if r0 <s 0 then
				r0 = 0
			elseif r0 >s 255 then
				r0 = 255
			end
		end
		ret
	end

// _usd_quant_scale(arg0=scale_f64) -> ret0=u8 clamp(round((scale + 10) * 16), 0, 255)
align 4
_usd_quant_scale:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, align 16
			movi @a1, USD_F64_TEN
			invoke fm.add
			a0 := r0
			movi @a1, USD_F64_SIXTEEN
			invoke fm.mul
			a0 := r0
			invoke _usd_quant_u8
		end
		ret
	end

// _usd_unquant_scale(arg0=u8_val) -> ret0=scale_f64 (u8 / 16.0 - 10.0)
align 4
_usd_unquant_scale:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, align 16
			a0 &= 0xFF
			invoke fm.from_i64
			a0 := r0
			movi @a1, USD_F64_SIXTEEN
			invoke fm.div
			a0 := r0
			movi @a1, USD_F64_TEN
			invoke fm.sub
		end
		ret
	end

// _usd_push_spz_rot(arg0=*ByteBuf out_bb, arg1=*f64 q_xyzw)
// Normalizes unit quaternion (x,y,z,w), enforces canonical qw >= 0 hemisphere,
// and emits 3 u8 bytes clamp(round(q_i * 127.5 + 127.5), 0, 255).
align 4
_usd_push_spz_rot:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ci: u64), align 16
			let bbp @ abi.s0, qp @ abi.s1, acc @ abi.s2, sgn_inv @ abi.s3
			bbp = a0
			qp = a1

			// Compute norm^2 = x^2 + y^2 + z^2 + w^2
			a0 = mem64[qp + 0]
			a1 = a0
			invoke fm.mul
			acc = r0

			a0 = mem64[qp + 8]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = acc
			invoke fm.add
			acc = r0

			a0 = mem64[qp + 16]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = acc
			invoke fm.add
			acc = r0

			a0 = mem64[qp + 24]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = acc
			invoke fm.add
			acc = r0

			a0 = acc
			movi @a1, fm.F64_EPS
			invoke fm.cmp_gt
			if r0 == 0 then
				// Zero quaternion -> identity (0, 0, 0, 1) -> 3 * 128
				a0 = bbp
				a1 = 128
				invoke bb.push_u8
				a0 = bbp
				a1 = 128
				invoke bb.push_u8
				a0 = bbp
				a1 = 128
				invoke bb.push_u8
			else
				a0 = acc
				invoke fm.sqrt
				a1 = r0
				movi @a0, USD_F64_127_5
				invoke fm.div
				sgn_inv = r0

				// Canonical hemisphere: if qw < 0, negate scale factor so qw >= 0
				a0 = mem64[qp + 24]
				a1 = 0
				invoke fm.cmp_lt
				if r0 ~= 0 then
					a0 = sgn_inv
					invoke fm.neg
					sgn_inv = r0
				end

				// Emit quantized qx, qy, qz
				a0 = 0
				mem64[stack + frame.ci] = a0
				while a0 <u 3 do
					a0 <<= 3
					a0 = mem64[qp + a0]
					a1 = sgn_inv
					invoke fm.mul
					a0 := r0
					movi @a1, USD_F64_127_5
					invoke fm.add
					a0 := r0
					invoke _usd_quant_u8
					a1 = r0
					a0 = bbp
					invoke bb.push_u8

					a0 = mem64[stack + frame.ci]
					a0 += 1
					mem64[stack + frame.ci] = a0
				end
			end
		end
		ret
	end

// _usd_read_spz_rot(arg0=*u8 rot3, arg1=*f64 out_xyzw)
// Decodes q_i = u8 / 127.5 - 1.0 for i=0..2 and reconstructs qw = sqrt(max(0, 1 - sum(q_i^2))).
align 4
_usd_read_spz_rot:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let rp @ abi.s0, outp @ abi.s1, ci @ abi.s2, sum2 @ abi.s3
			rp = a0
			outp = a1
			sum2 = 0
			ci = 0
			while ci <u 3 do
				a0 = mem8[rp + ci]
				invoke fm.from_i64
				a0 := r0
				movi @a1, USD_F64_127_5
				invoke fm.div
				a0 := r0
				movi @a1, fm.F64_ONE
				invoke fm.sub
				t0 = ci
				t0 <<= 3
				mem64[outp + t0] = r0

				a0 := r0
				a1 = r0
				invoke fm.mul
				a0 := r0
				a1 = sum2
				invoke fm.add
				sum2 = r0

				ci += 1
			end

			movi @a0, fm.F64_ONE
			a1 = sum2
			invoke fm.sub
			a0 := r0
			a1 = 0
			invoke fm.max
			a0 := r0
			invoke fm.sqrt
			mem64[outp + 24] = r0
		end
		ret
	end

// _usd_push_i24_coord(arg0=*ByteBuf, arg1=coord_f64)
// Quantizes coord * 4096 -> signed int24 clamped [-8388608, 8388607], writes 3 LE bytes
align 4
_usd_push_i24_coord:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, align 16
			let bbp @ abi.s0, qv @ abi.s1
			bbp = a0
			a0 = a1
			movi @a1, USD_F64_4096
			invoke fm.mul
			a0 := r0
			invoke _usd_f64_round_i64
			qv = r0

			movi @t0, -8388608
			if qv <s t0 then
				qv = t0
			end
			movi @t0, 8388607
			if qv >s t0 then
				qv = t0
			end

			a0 = bbp
			a1 = qv
			a1 &= 0xFF
			invoke bb.push_u8

			a0 = bbp
			a1 = qv
			a1 >>= 8
			a1 &= 0xFF
			invoke bb.push_u8

			a0 = bbp
			a1 = qv
			a1 >>= 16
			a1 &= 0xFF
			invoke bb.push_u8
		end
		ret
	end

// _usd_read_i24_coord(arg0=*u8 ptr) -> ret0=f64_bits (int24 / 4096.0)
align 4
_usd_read_i24_coord:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, align 16
			t0 = mem8[a0]
			t1 = mem8[a0 + 1]
			t1 <<= 8
			t0 |= t1
			t1 = mem8[a0 + 2]
			t1 <<= 16
			t0 |= t1

			// Sign-extend 24-bit two's complement to 64-bit signed
			movi @t1, 0x800000
			if t0 >=u t1 then
				movi @t1, 0x1000000
				t0 -= t1
			end

			a0 = t0
			invoke fm.from_i64
			a0 := r0
			movi @a1, USD_F64_4096
			invoke fm.div
		end
		ret
	end

// ============================================================================
// 1. OpenUSD ASCII (.usda) Exporter (UsdPreviewSurface + Normals + Optional UVs)
// ============================================================================

// export_usda(arg0=**EditMesh meshes, arg1=mcnt, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
export_usda:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(nrm: u8[24], mi: u64, idx: u64, lin_r: u64, lin_g: u64, lin_b: u64, met_f: u64, rgh_f: u64, opa_f: u64, uv_u: u64, uv_v: u64), align 16
			let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, errv @ abi.s4
			arr = a0
			cnt = a1
			outb = a2
			errv = abi0.REGI_OK

			if outb == 0 then
				errv = abi0.REGI_ERR_INVAL
			elseif cnt >u 0 then
				if arr == 0 then
					errv = abi0.REGI_ERR_INVAL
				end
			end

			if errv == abi0.REGI_OK then
				// Emit #usda 1.0 header + World Xform open
				a0 = outb
				addr @a1, s_usda_hdr
				addr @a2, s_usda_hdr_end
				a2 -= a1
				invoke bb.push_bytes

				t0 = 0
				mem64[stack + frame.mi] = t0
				while t0 <u cnt do
					t1 = t0
					t1 <<= 3
					mp = mem64[arr + t1]
					if mp == 0 then
						errv = abi0.REGI_ERR_INVAL
						t0 = cnt
					else
						// Unpack linear diffuse RGB, opacity, metallic & roughness from mat_rgba & mat_mr
						a0 = mem32[mp + abi0.EditMesh.mat_rgba]
						invoke _usd_srgb_u8_to_linear
						mem64[stack + frame.lin_r] = r0

						a0 = mem32[mp + abi0.EditMesh.mat_rgba]
						a0 >>= 8
						invoke _usd_srgb_u8_to_linear
						mem64[stack + frame.lin_g] = r0

						a0 = mem32[mp + abi0.EditMesh.mat_rgba]
						a0 >>= 16
						invoke _usd_srgb_u8_to_linear
						mem64[stack + frame.lin_b] = r0

						a0 = mem32[mp + abi0.EditMesh.mat_rgba]
						a0 >>= 24
						a0 &= 0xFF
						if a0 == 255 then
							movi @r0, fm.F64_ONE
						elseif a0 == 0 then
							r0 = 0
						else
							invoke fm.from_i64
							a0 := r0
							movi @a1, USD_F64_255
							invoke fm.div
						end
						mem64[stack + frame.opa_f] = r0

						t0 = mem32[mp + abi0.EditMesh.mat_mr]
						if t0 == 0 then
							t1 = 0
							mem64[stack + frame.met_f] = t1
							movi @t1, USD_F64_HALF
							mem64[stack + frame.rgh_f] = t1
						else
							a0 = t0
							a0 &= 0xFFFF
							invoke fm.from_i64
							a0 := r0
							movi @a1, USD_F64_65535
							invoke fm.div
							mem64[stack + frame.met_f] = r0

							a0 = mem32[mp + abi0.EditMesh.mat_mr]
							a0 >>= 16
							a0 &= 0xFFFF
							invoke fm.from_i64
							a0 := r0
							movi @a1, USD_F64_65535
							invoke fm.div
							mem64[stack + frame.rgh_f] = r0
						end

						// Emit def Material "Mat_<mi>" with UsdPreviewSurface
						a0 = outb
						addr @a1, s_usda_mat0
						addr @a2, s_usda_mat0_end
						a2 -= a1
						invoke bb.push_bytes

						a0 = outb
						a1 = mem64[stack + frame.mi]
						invoke bb.push_u64_dec

						a0 = outb
						addr @a1, s_usda_mat1
						addr @a2, s_usda_mat1_end
						a2 -= a1
						invoke bb.push_bytes

						a0 = outb
						a1 = mem64[stack + frame.mi]
						invoke bb.push_u64_dec

						a0 = outb
						addr @a1, s_usda_mat2
						addr @a2, s_usda_mat2_end
						a2 -= a1
						invoke bb.push_bytes

						a0 = outb
						a1 = mem64[stack + frame.lin_r]
						invoke iou.push_f64_short
						a0 = outb
						addr @a1, s_comma_sp
						a2 = 2
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.lin_g]
						invoke iou.push_f64_short
						a0 = outb
						addr @a1, s_comma_sp
						a2 = 2
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.lin_b]
						invoke iou.push_f64_short

						a0 = outb
						addr @a1, s_usda_mat3
						addr @a2, s_usda_mat3_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.met_f]
						invoke iou.push_f64_short

						a0 = outb
						addr @a1, s_usda_mat4
						addr @a2, s_usda_mat4_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.rgh_f]
						invoke iou.push_f64_short

						a0 = outb
						addr @a1, s_usda_mat5
						addr @a2, s_usda_mat5_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.opa_f]
						invoke iou.push_f64_short

						a0 = outb
						addr @a1, s_usda_mat6
						addr @a2, s_usda_mat6_end
						a2 -= a1
						invoke bb.push_bytes

						// Emit def Mesh "Part_<mi>" + rel material:binding = </World/Mat_<mi>>
						a0 = outb
						addr @a1, s_usda_m0
						addr @a2, s_usda_m0_end
						a2 -= a1
						invoke bb.push_bytes

						a0 = outb
						a1 = mem64[stack + frame.mi]
						invoke bb.push_u64_dec

						a0 = outb
						addr @a1, s_usda_m1
						addr @a2, s_usda_m1_end
						a2 -= a1
						invoke bb.push_bytes

						a0 = outb
						a1 = mem64[stack + frame.mi]
						invoke bb.push_u64_dec

						a0 = outb
						addr @a1, s_usda_m2
						addr @a2, s_usda_m2_end
						a2 -= a1
						invoke bb.push_bytes

						// faceVertexCounts = [3, 3, ...]
						t0 = 0
						mem64[stack + frame.idx] = t0
						t1 = mem32[mp + abi0.EditMesh.tri_count]
						while t0 <u t1 do
							if t0 >u 0 then
								a0 = outb
								addr @a1, s_comma_sp
								a2 = 2
								invoke bb.push_bytes
							end
							a0 = outb
							a1 = '3'
							invoke bb.push_u8

							t0 = mem64[stack + frame.idx]
							t0 += 1
							mem64[stack + frame.idx] = t0
							t1 = mem32[mp + abi0.EditMesh.tri_count]
						end

						// faceVertexIndices = [i0, i1, i2, ...]
						a0 = outb
						addr @a1, s_usda_idx
						addr @a2, s_usda_idx_end
						a2 -= a1
						invoke bb.push_bytes

						t0 = 0
						mem64[stack + frame.idx] = t0
						t1 = mem32[mp + abi0.EditMesh.tri_count]
						while t0 <u t1 do
							if t0 >u 0 then
								a0 = outb
								addr @a1, s_comma_sp
								a2 = 2
								invoke bb.push_bytes
							end

							t1 = mem64[stack + frame.idx]
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a1 = mem32[a0 + t1]
							a0 = outb
							invoke bb.push_u64_dec

							a0 = outb
							addr @a1, s_comma_sp
							a2 = 2
							invoke bb.push_bytes

							t1 = mem64[stack + frame.idx]
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a1 = mem32[a0 + t1]
							a0 = outb
							invoke bb.push_u64_dec

							a0 = outb
							addr @a1, s_comma_sp
							a2 = 2
							invoke bb.push_bytes

							t1 = mem64[stack + frame.idx]
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a1 = mem32[a0 + t1]
							a0 = outb
							invoke bb.push_u64_dec

							t0 = mem64[stack + frame.idx]
							t0 += 1
							mem64[stack + frame.idx] = t0
							t1 = mem32[mp + abi0.EditMesh.tri_count]
						end

						// point3f[] points = [(x, y, z), ...]
						a0 = outb
						addr @a1, s_usda_pts
						addr @a2, s_usda_pts_end
						a2 -= a1
						invoke bb.push_bytes

						t0 = 0
						mem64[stack + frame.idx] = t0
						t1 = mem32[mp + abi0.EditMesh.vert_count]
						while t0 <u t1 do
							if t0 >u 0 then
								a0 = outb
								addr @a1, s_comma_sp
								a2 = 2
								invoke bb.push_bytes
							end

							a0 = outb
							a1 = '('
							invoke bb.push_u8

							t1 = mem64[stack + frame.idx]
							t1 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a1 = mem64[a0 + t1]
							a0 = outb
							invoke iou.push_f64_short

							a0 = outb
							addr @a1, s_comma_sp
							a2 = 2
							invoke bb.push_bytes

							t1 = mem64[stack + frame.idx]
							t1 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a1 = mem64[a0 + t1]
							a0 = outb
							invoke iou.push_f64_short

							a0 = outb
							addr @a1, s_comma_sp
							a2 = 2
							invoke bb.push_bytes

							t1 = mem64[stack + frame.idx]
							t1 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a1 = mem64[a0 + t1]
							a0 = outb
							invoke iou.push_f64_short

							a0 = outb
							a1 = ')'
							invoke bb.push_u8

							t0 = mem64[stack + frame.idx]
							t0 += 1
							mem64[stack + frame.idx] = t0
							t1 = mem32[mp + abi0.EditMesh.vert_count]
						end

						// normal3f[] normals = [(nx, ny, nz), ...] (interpolation = "uniform")
						a0 = outb
						addr @a1, s_usda_nrm
						addr @a2, s_usda_nrm_end
						a2 -= a1
						invoke bb.push_bytes

						t0 = 0
						mem64[stack + frame.idx] = t0
						t1 = mem32[mp + abi0.EditMesh.tri_count]
						while t0 <u t1 do
							if t0 >u 0 then
								a0 = outb
								addr @a1, s_comma_sp
								a2 = 2
								invoke bb.push_bytes
							end

							a0 = mp
							a1 = mem64[stack + frame.idx]
							addr_stack @a2, frame.nrm
							invoke _usd_tri_normal

							a0 = outb
							a1 = '('
							invoke bb.push_u8

							addr_stack @t1, frame.nrm
							a1 = mem64[t1 + 0]
							a0 = outb
							invoke iou.push_f64_short

							a0 = outb
							addr @a1, s_comma_sp
							a2 = 2
							invoke bb.push_bytes

							addr_stack @t1, frame.nrm
							a1 = mem64[t1 + 8]
							a0 = outb
							invoke iou.push_f64_short

							a0 = outb
							addr @a1, s_comma_sp
							a2 = 2
							invoke bb.push_bytes

							addr_stack @t1, frame.nrm
							a1 = mem64[t1 + 16]
							a0 = outb
							invoke iou.push_f64_short

							a0 = outb
							a1 = ')'
							invoke bb.push_u8

							t0 = mem64[stack + frame.idx]
							t0 += 1
							mem64[stack + frame.idx] = t0
							t1 = mem32[mp + abi0.EditMesh.tri_count]
						end

						// Close normals + emit linear color3f[] primvars:displayColor = [(lr, lg, lb)]
						a0 = outb
						addr @a1, s_usda_nrm_end2
						addr @a2, s_usda_nrm_end2_end
						a2 -= a1
						invoke bb.push_bytes

						a0 = outb
						a1 = mem64[stack + frame.lin_r]
						invoke iou.push_f64_short

						a0 = outb
						addr @a1, s_comma_sp
						a2 = 2
						invoke bb.push_bytes

						a0 = outb
						a1 = mem64[stack + frame.lin_g]
						invoke iou.push_f64_short

						a0 = outb
						addr @a1, s_comma_sp
						a2 = 2
						invoke bb.push_bytes

						a0 = outb
						a1 = mem64[stack + frame.lin_b]
						invoke iou.push_f64_short

						// Optional texCoord2f[] primvars:st (interpolation = "vertex") if MeshExtra has uv_u/uv_v
						t0 = 0
						mem64[stack + frame.uv_u] = t0
						mem64[stack + frame.uv_v] = t0
						t1 = mem32[mp + abi0.EditMesh.flags]
						t1 &= abi0.MESH_FLAG_HAS_EXTRA
						if t1 ~= 0 then
							t1 = mem64[mp + abi0.EditMesh.name_off]
							if t1 ~= 0 then
								a0 = mem64[t1 + abi0.MeshExtra.uv_u]
								a1 = mem64[t1 + abi0.MeshExtra.uv_v]
								if a0 ~= 0 then
									if a1 ~= 0 then
										mem64[stack + frame.uv_u] = a0
										mem64[stack + frame.uv_v] = a1
									end
								end
							end
						end

						t0 = mem64[stack + frame.uv_u]
						if t0 ~= 0 then
							a0 = outb
							addr @a1, s_usda_st0
							addr @a2, s_usda_st0_end
							a2 -= a1
							invoke bb.push_bytes

							t0 = 0
							mem64[stack + frame.idx] = t0
							t1 = mem32[mp + abi0.EditMesh.flags]
							t1 &= abi0.MESH_FLAG_CORNER_UV
							if t1 ~= 0 then
								t1 = mem32[mp + abi0.EditMesh.tri_count]
								a0 = 3
								t1 *= a0
							else
								t1 = mem32[mp + abi0.EditMesh.vert_count]
							end
							while t0 <u t1 do
								if t0 >u 0 then
									a0 = outb
									addr @a1, s_comma_sp
									a2 = 2
									invoke bb.push_bytes
								end

								a0 = outb
								a1 = '('
								invoke bb.push_u8

								t1 = mem64[stack + frame.idx]
								t1 <<= 2
								a0 = mem64[stack + frame.uv_u]
								a0 = mem32[a0 + t1]
								invoke fm.from_f32
								a1 = r0
								a0 = outb
								invoke iou.push_f64_short

								a0 = outb
								addr @a1, s_comma_sp
								a2 = 2
								invoke bb.push_bytes

								t1 = mem64[stack + frame.idx]
								t1 <<= 2
								a0 = mem64[stack + frame.uv_v]
								a0 = mem32[a0 + t1]
								invoke fm.from_f32
								a1 = r0
								a0 = outb
								invoke iou.push_f64_short

								a0 = outb
								a1 = ')'
								invoke bb.push_u8

								t0 = mem64[stack + frame.idx]
								t0 += 1
								mem64[stack + frame.idx] = t0
								t1 = mem32[mp + abi0.EditMesh.flags]
								t1 &= abi0.MESH_FLAG_CORNER_UV
								if t1 ~= 0 then
									t1 = mem32[mp + abi0.EditMesh.tri_count]
									a0 = 3
									t1 *= a0
								else
									t1 = mem32[mp + abi0.EditMesh.vert_count]
								end
							end

							a0 = outb
							t1 = mem32[mp + abi0.EditMesh.flags]
							t1 &= abi0.MESH_FLAG_CORNER_UV
							if t1 ~= 0 then
								addr @a1, s_usda_st1_fv
								addr @a2, s_usda_st1_fv_end
							else
								addr @a1, s_usda_st1
								addr @a2, s_usda_st1_end
							end
							a2 -= a1
							invoke bb.push_bytes
						else
							// Close Mesh without primvars:st
							a0 = outb
							addr @a1, s_usda_mend
							addr @a2, s_usda_mend_end
							a2 -= a1
							invoke bb.push_bytes
						end

						t0 = mem64[stack + frame.mi]
						t0 += 1
						mem64[stack + frame.mi] = t0
					end
				end

				if errv == abi0.REGI_OK then
					// Close World Xform
					a0 = outb
					addr @a1, s_usda_end
					addr @a2, s_usda_end_end
					a2 -= a1
					invoke bb.push_bytes

					a0 = outb
					invoke bb.error
					if r0 ~= 0 then
						errv = abi0.REGI_ERR_CAP
					end
				end
			end

			r0 = errv
		end
		ret
	end

// ============================================================================
// 2. Biovision (.bvh) Mocap Exporter
// ============================================================================

// export_bvh(arg0=*rig.Bone bones, arg1=bone_count, arg2=frame_count, arg3=frame_time_f64, arg4=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
export_bvh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(stk_bone: u8[64], stk_next: u8[64], stk_child: u8[64], emit_ord: u8[64], rot_deg: u8[24], ftime: u64, bcnt: u64, fcnt: u64, emit_cnt: u64, cur_ptr: u64, ch_ptr: u64, fi: u64, ei: u64), align 16
			let bones @ abi.s0, outb @ abi.s1, depth @ abi.s2, cur @ abi.s3, scan @ abi.s4, errv @ abi.s5
			bones = a0
			mem64[stack + frame.bcnt] = a1
			mem64[stack + frame.fcnt] = a2
			mem64[stack + frame.ftime] = a3
			outb = a4
			errv = abi0.REGI_OK

			t0 = mem64[stack + frame.bcnt]
			if bones == 0 then
				errv = abi0.REGI_ERR_INVAL
			elseif outb == 0 then
				errv = abi0.REGI_ERR_INVAL
			elseif t0 == 0 then
				errv = abi0.REGI_ERR_INVAL
			elseif t0 >u BVH_MAX_BONES then
				errv = abi0.REGI_ERR_CAP
			end

			if errv == abi0.REGI_OK then
				// Emit "HIERARCHY\n"
				a0 = outb
				addr @a1, s_bvh_hier
				addr @a2, s_bvh_hier_end
				a2 -= a1
				invoke bb.push_bytes

				// Emit ROOT Bone_0
				a0 = outb
				addr @a1, s_bvh_root
				addr @a2, s_bvh_root_end
				a2 -= a1
				invoke bb.push_bytes

				a0 = outb
				a1 = 0
				invoke bb.push_u64_dec

				a0 = outb
				a1 = 10
				invoke bb.push_u8

				a0 = outb
				addr @a1, s_bvh_open
				a2 = 2
				invoke bb.push_bytes

				// "  OFFSET rx ry rz\n"
				a0 = outb
				a1 = 1
				invoke _usd_push_indent

				a0 = outb
				addr @a1, s_bvh_off
				addr @a2, s_bvh_off_end
				a2 -= a1
				invoke bb.push_bytes

				a0 = outb
				a1 = mem64[bones + rig.Bone.rest_head + 0]
				invoke iou.push_f64_short

				a0 = outb
				a1 = 32
				invoke bb.push_u8

				a0 = outb
				a1 = mem64[bones + rig.Bone.rest_head + 8]
				invoke iou.push_f64_short

				a0 = outb
				a1 = 32
				invoke bb.push_u8

				a0 = outb
				a1 = mem64[bones + rig.Bone.rest_head + 16]
				invoke iou.push_f64_short

				a0 = outb
				a1 = 10
				invoke bb.push_u8

				// "  CHANNELS 6 ...\n"
				a0 = outb
				a1 = 1
				invoke _usd_push_indent

				a0 = outb
				addr @a1, s_bvh_ch6
				addr @a2, s_bvh_ch6_end
				a2 -= a1
				invoke bb.push_bytes

				// Push root (0) onto iterative DFS stack
				addr_stack @t0, frame.stk_bone
				t1 = 0
				mem8[t0] = t1
				addr_stack @t0, frame.stk_next
				t1 = 1
				mem8[t0] = t1
				addr_stack @t0, frame.stk_child
				t1 = 0
				mem8[t0] = t1
				addr_stack @t0, frame.emit_ord
				t1 = 0
				mem8[t0] = t1
				t1 = 1
				mem64[stack + frame.emit_cnt] = t1
				depth = 1

				// Iterative DFS to emit nested JOINTs and leaf End Sites
				while depth >u 0 do
					t0 = depth
					t0 -= 1
					addr_stack @t1, frame.stk_bone
					cur = mem8[t1 + t0]
					addr_stack @t1, frame.stk_next
					scan = mem8[t1 + t0]

					// Search for next child bone j >= scan with parent_idx == cur
					t0 = mem64[stack + frame.bcnt]
					a3 = 0                  // found flag
					while scan <u t0 do
						a0 = scan
						a1 = rig.Bone.SIZE
						a0 *= a1
						a0 += bones
						a1 = mem32[a0 + rig.Bone.parent_idx]
						if a1 == cur then
							a3 = 1
							mem64[stack + frame.ch_ptr] = a0
							t0 = scan       // break loop
						else
							scan += 1
							t0 = mem64[stack + frame.bcnt]
						end
					end

					if a3 ~= 0 then
						// Update parent's next_scan = scan + 1 and has_child = 1
						t0 = depth
						t0 -= 1
						addr_stack @t1, frame.stk_next
						a0 = scan
						a0 += 1
						mem8[t1 + t0] = a0
						addr_stack @t1, frame.stk_child
						a0 = 1
						mem8[t1 + t0] = a0

						// Compute cur_ptr = bones + cur * Bone.SIZE
						a0 = cur
						a1 = rig.Bone.SIZE
						a0 *= a1
						a0 += bones
						mem64[stack + frame.cur_ptr] = a0

						// Emit indent + "JOINT Bone_<scan>\n" + indent + "{\n"
						a0 = outb
						a1 = depth
						invoke _usd_push_indent

						a0 = outb
						addr @a1, s_bvh_joint
						addr @a2, s_bvh_joint_end
						a2 -= a1
						invoke bb.push_bytes

						a0 = outb
						a1 = scan
						invoke bb.push_u64_dec

						a0 = outb
						a1 = 10
						invoke bb.push_u8

						a0 = outb
						a1 = depth
						invoke _usd_push_indent

						a0 = outb
						addr @a1, s_bvh_open
						a2 = 2
						invoke bb.push_bytes

						// Local OFFSET = child.rest_head - cur.rest_head
						a0 = outb
						a1 = depth
						a1 += 1
						invoke _usd_push_indent

						a0 = outb
						addr @a1, s_bvh_off
						addr @a2, s_bvh_off_end
						a2 -= a1
						invoke bb.push_bytes

						t0 = mem64[stack + frame.ch_ptr]
						t1 = mem64[stack + frame.cur_ptr]
						a0 = mem64[t0 + rig.Bone.rest_head + 0]
						a1 = mem64[t1 + rig.Bone.rest_head + 0]
						invoke fm.sub
						a1 = r0
						a0 = outb
						invoke iou.push_f64_short

						a0 = outb
						a1 = 32
						invoke bb.push_u8

						t0 = mem64[stack + frame.ch_ptr]
						t1 = mem64[stack + frame.cur_ptr]
						a0 = mem64[t0 + rig.Bone.rest_head + 8]
						a1 = mem64[t1 + rig.Bone.rest_head + 8]
						invoke fm.sub
						a1 = r0
						a0 = outb
						invoke iou.push_f64_short

						a0 = outb
						a1 = 32
						invoke bb.push_u8

						t0 = mem64[stack + frame.ch_ptr]
						t1 = mem64[stack + frame.cur_ptr]
						a0 = mem64[t0 + rig.Bone.rest_head + 16]
						a1 = mem64[t1 + rig.Bone.rest_head + 16]
						invoke fm.sub
						a1 = r0
						a0 = outb
						invoke iou.push_f64_short

						a0 = outb
						a1 = 10
						invoke bb.push_u8

						// CHANNELS 3 Zrotation Xrotation Yrotation
						a0 = outb
						a1 = depth
						a1 += 1
						invoke _usd_push_indent

						a0 = outb
						addr @a1, s_bvh_ch3
						addr @a2, s_bvh_ch3_end
						a2 -= a1
						invoke bb.push_bytes

						// Record in pre-order emit_ord and push child onto DFS stack
						t0 = mem64[stack + frame.emit_cnt]
						addr_stack @t1, frame.emit_ord
						mem8[t1 + t0] = scan
						t0 += 1
						mem64[stack + frame.emit_cnt] = t0

						addr_stack @t1, frame.stk_bone
						mem8[t1 + depth] = scan
						addr_stack @t1, frame.stk_next
						a0 = scan
						a0 += 1
						mem8[t1 + depth] = a0
						addr_stack @t1, frame.stk_child
						a0 = 0
						mem8[t1 + depth] = a0
						depth += 1
					else
						// No more children for cur: if leaf, emit End Site
						t0 = depth
						t0 -= 1
						addr_stack @t1, frame.stk_child
						a0 = mem8[t1 + t0]
						if a0 == 0 then
							a0 = cur
							a1 = rig.Bone.SIZE
							a0 *= a1
							a0 += bones
							mem64[stack + frame.cur_ptr] = a0

							a0 = outb
							a1 = depth
							invoke _usd_push_indent

							a0 = outb
							addr @a1, s_bvh_endsite
							addr @a2, s_bvh_endsite_end
							a2 -= a1
							invoke bb.push_bytes

							a0 = outb
							a1 = depth
							invoke _usd_push_indent

							a0 = outb
							addr @a1, s_bvh_open
							a2 = 2
							invoke bb.push_bytes

							a0 = outb
							a1 = depth
							a1 += 1
							invoke _usd_push_indent

							a0 = outb
							addr @a1, s_bvh_off
							addr @a2, s_bvh_off_end
							a2 -= a1
							invoke bb.push_bytes

							// End Site OFFSET = cur.rest_tail - cur.rest_head
							t0 = mem64[stack + frame.cur_ptr]
							a0 = mem64[t0 + rig.Bone.rest_tail + 0]
							a1 = mem64[t0 + rig.Bone.rest_head + 0]
							invoke fm.sub
							a1 = r0
							a0 = outb
							invoke iou.push_f64_short

							a0 = outb
							a1 = 32
							invoke bb.push_u8

							t0 = mem64[stack + frame.cur_ptr]
							a0 = mem64[t0 + rig.Bone.rest_tail + 8]
							a1 = mem64[t0 + rig.Bone.rest_head + 8]
							invoke fm.sub
							a1 = r0
							a0 = outb
							invoke iou.push_f64_short

							a0 = outb
							a1 = 32
							invoke bb.push_u8

							t0 = mem64[stack + frame.cur_ptr]
							a0 = mem64[t0 + rig.Bone.rest_tail + 16]
							a1 = mem64[t0 + rig.Bone.rest_head + 16]
							invoke fm.sub
							a1 = r0
							a0 = outb
							invoke iou.push_f64_short

							a0 = outb
							a1 = 10
							invoke bb.push_u8

							a0 = outb
							a1 = depth
							invoke _usd_push_indent

							a0 = outb
							addr @a1, s_bvh_close
							a2 = 2
							invoke bb.push_bytes
						end

						// Pop and close current joint block
						depth -= 1
						a0 = outb
						a1 = depth
						invoke _usd_push_indent

						a0 = outb
						addr @a1, s_bvh_close
						a2 = 2
						invoke bb.push_bytes
					end
				end

				// Emit MOTION section
				a0 = outb
				addr @a1, s_bvh_mot
				addr @a2, s_bvh_mot_end
				a2 -= a1
				invoke bb.push_bytes

				a0 = outb
				a1 = mem64[stack + frame.fcnt]
				invoke bb.push_u64_dec

				a0 = outb
				addr @a1, s_bvh_ft
				addr @a2, s_bvh_ft_end
				a2 -= a1
				invoke bb.push_bytes

				a0 = outb
				a1 = mem64[stack + frame.ftime]
				invoke iou.push_f64_short

				a0 = outb
				a1 = 10
				invoke bb.push_u8

				// Emit frame_count rows of motion channel values (root pose_pos + per-joint ZXY Euler degrees from pose_rot)
				t0 = 0
				mem64[stack + frame.fi] = t0
				t1 = mem64[stack + frame.fcnt]
				while t0 <u t1 do
					// Root bone: 3 pose_pos channels (Xposition Yposition Zposition)
					a0 = outb
					a1 = mem64[bones + rig.Bone.pose_pos + 0]
					invoke iou.push_f64_short

					a0 = outb
					a1 = 32
					invoke bb.push_u8

					a0 = outb
					a1 = mem64[bones + rig.Bone.pose_pos + 8]
					invoke iou.push_f64_short

					a0 = outb
					a1 = 32
					invoke bb.push_u8

					a0 = outb
					a1 = mem64[bones + rig.Bone.pose_pos + 16]
					invoke iou.push_f64_short

					// All emitted joints in DFS pre-order (including root at ei=0): 3 rotation channels (Zrot Xrot Yrot) in degrees
					t0 = 0
					mem64[stack + frame.ei] = t0
					t1 = mem64[stack + frame.emit_cnt]
					while t0 <u t1 do
						addr_stack @t1, frame.emit_ord
						a0 = mem8[t1 + t0]
						a1 = rig.Bone.SIZE
						a0 *= a1
						a0 += bones
						a0 += rig.Bone.pose_rot
						addr_stack @a1, frame.rot_deg
						invoke _usd_quat_to_bvh_zxy_deg

						a0 = outb
						a1 = 32
						invoke bb.push_u8
						addr_stack @t1, frame.rot_deg
						a1 = mem64[t1 + 0]
						a0 = outb
						invoke iou.push_f64_short

						a0 = outb
						a1 = 32
						invoke bb.push_u8
						addr_stack @t1, frame.rot_deg
						a1 = mem64[t1 + 8]
						a0 = outb
						invoke iou.push_f64_short

						a0 = outb
						a1 = 32
						invoke bb.push_u8
						addr_stack @t1, frame.rot_deg
						a1 = mem64[t1 + 16]
						a0 = outb
						invoke iou.push_f64_short

						t0 = mem64[stack + frame.ei]
						t0 += 1
						mem64[stack + frame.ei] = t0
						t1 = mem64[stack + frame.emit_cnt]
					end

					a0 = outb
					a1 = 10
					invoke bb.push_u8

					t0 = mem64[stack + frame.fi]
					t0 += 1
					mem64[stack + frame.fi] = t0
					t1 = mem64[stack + frame.fcnt]
				end

				a0 = outb
				invoke bb.error
				if r0 ~= 0 then
					errv = abi0.REGI_ERR_CAP
				end
			end

			r0 = errv
		end
		ret
	end

// ============================================================================
// 3. Niantic SPZ v2 Gaussian Splatting Binary Encoders (19 B/splat: pos9 + alpha1 + rgb3 + scale3 + rot3)
// ============================================================================

// spz_encode(arg0=*SpzSplat splats, arg1=count, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
// Encodes 64B isotropic SpzSplat array into canonical 19 B/splat SPZ v2 wire format (ABI-compatible with mcp.asm).
align 4
spz_encode:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(qs: u64), align 16
			let sarr @ abi.s0, scnt @ abi.s1, outb @ abi.s2, idx @ abi.s3, sptr @ abi.s4
			sarr = a0
			scnt = a1
			outb = a2

			movi @t0, 0xFFFFFFFF
			if outb == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif scnt >u t0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif scnt >u 0 then
				if sarr == 0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					// Emit 16-byte SPZ v2 header
					a0 = outb
					movi @a1, SPZ_MAGIC
					invoke bb.push_u32_le

					a0 = outb
					a1 = SPZ_VERSION
					invoke bb.push_u32_le

					a0 = outb
					a1 = scnt
					invoke bb.push_u32_le

					a0 = outb
					a1 = 0                  // shDegree = 0
					invoke bb.push_u8

					a0 = outb
					a1 = SPZ_FRAC_BITS      // fractionalBits = 12
					invoke bb.push_u8

					a0 = outb
					a1 = 0                  // flags = 0
					invoke bb.push_u8

					a0 = outb
					a1 = 0                  // reserved = 0
					invoke bb.push_u8

					// Pass 1: numPoints * 9 B signed int24 LE XYZ positions
					idx = 0
					while idx <u scnt do
						sptr = idx
						sptr <<= 6
						sptr += sarr

						a0 = outb
						a1 = mem64[sptr + SpzSplat.x]
						invoke _usd_push_i24_coord

						a0 = outb
						a1 = mem64[sptr + SpzSplat.y]
						invoke _usd_push_i24_coord

						a0 = outb
						a1 = mem64[sptr + SpzSplat.z]
						invoke _usd_push_i24_coord

						idx += 1
					end

					// Pass 2: numPoints * 1 B alpha
					idx = 0
					while idx <u scnt do
						sptr = idx
						sptr <<= 6
						sptr += sarr

						a0 = mem64[sptr + SpzSplat.alpha]
						movi @a1, USD_F64_255
						invoke fm.mul
						a0 := r0
						invoke _usd_quant_u8
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						idx += 1
					end

					// Pass 3: numPoints * 3 B RGB color
					idx = 0
					while idx <u scnt do
						sptr = idx
						sptr <<= 6
						sptr += sarr

						a0 = mem64[sptr + SpzSplat.r]
						movi @a1, USD_F64_255
						invoke fm.mul
						a0 := r0
						invoke _usd_quant_u8
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						a0 = mem64[sptr + SpzSplat.g]
						movi @a1, USD_F64_255
						invoke fm.mul
						a0 := r0
						invoke _usd_quant_u8
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						a0 = mem64[sptr + SpzSplat.b]
						movi @a1, USD_F64_255
						invoke fm.mul
						a0 := r0
						invoke _usd_quant_u8
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						idx += 1
					end

					// Pass 4: numPoints * 3 B quantized scale (sx, sy, sz) = (scale, scale, scale)
					idx = 0
					while idx <u scnt do
						sptr = idx
						sptr <<= 6
						sptr += sarr

						a0 = mem64[sptr + SpzSplat.scale]
						invoke _usd_quant_scale
						mem64[stack + frame.qs] = r0

						a1 = r0
						a0 = outb
						invoke bb.push_u8
						a0 = outb
						a1 = mem64[stack + frame.qs]
						invoke bb.push_u8
						a0 = outb
						a1 = mem64[stack + frame.qs]
						invoke bb.push_u8

						idx += 1
					end

					// Pass 5: numPoints * 3 B compressed unit quaternion rotation (identity (0,0,0,1) -> 128,128,128)
					idx = 0
					while idx <u scnt do
						a0 = outb
						a1 = 128
						invoke bb.push_u8
						a0 = outb
						a1 = 128
						invoke bb.push_u8
						a0 = outb
						a1 = 128
						invoke bb.push_u8
						idx += 1
					end

					a0 = outb
					invoke bb.error
					if r0 ~= 0 then
						r0 = abi0.REGI_ERR_CAP
					else
						r0 = abi0.REGI_OK
					end
				end
			else
				// count == 0: valid empty SPZ v2 header (16 B)
				a0 = outb
				movi @a1, SPZ_MAGIC
				invoke bb.push_u32_le

				a0 = outb
				a1 = SPZ_VERSION
				invoke bb.push_u32_le

				a0 = outb
				a1 = 0
				invoke bb.push_u32_le

				a0 = outb
				a1 = 0
				invoke bb.push_u8

				a0 = outb
				a1 = SPZ_FRAC_BITS
				invoke bb.push_u8

				a0 = outb
				a1 = 0
				invoke bb.push_u8

				a0 = outb
				a1 = 0
				invoke bb.push_u8

				a0 = outb
				invoke bb.error
				if r0 ~= 0 then
					r0 = abi0.REGI_ERR_CAP
				else
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// spz_encode_full(arg0=*SpzSplatFull splats, arg1=count, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
// Encodes full 112B anisotropic + quaternion SpzSplatFull array into canonical 19 B/splat SPZ v2 format.
align 4
spz_encode_full:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let sarr @ abi.s0, scnt @ abi.s1, outb @ abi.s2, idx @ abi.s3, sptr @ abi.s4
			sarr = a0
			scnt = a1
			outb = a2

			movi @t0, 0xFFFFFFFF
			if outb == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif scnt >u t0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif scnt >u 0 then
				if sarr == 0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					// Emit 16-byte SPZ v2 header
					a0 = outb
					movi @a1, SPZ_MAGIC
					invoke bb.push_u32_le

					a0 = outb
					a1 = SPZ_VERSION
					invoke bb.push_u32_le

					a0 = outb
					a1 = scnt
					invoke bb.push_u32_le

					a0 = outb
					a1 = 0
					invoke bb.push_u8

					a0 = outb
					a1 = SPZ_FRAC_BITS
					invoke bb.push_u8

					a0 = outb
					a1 = 0
					invoke bb.push_u8

					a0 = outb
					a1 = 0
					invoke bb.push_u8

					// Pass 1: numPoints * 9 B signed int24 LE XYZ positions
					idx = 0
					while idx <u scnt do
						sptr = idx
						t1 = SpzSplatFull.SIZE
						sptr *= t1
						sptr += sarr

						a0 = outb
						a1 = mem64[sptr + SpzSplatFull.x]
						invoke _usd_push_i24_coord

						a0 = outb
						a1 = mem64[sptr + SpzSplatFull.y]
						invoke _usd_push_i24_coord

						a0 = outb
						a1 = mem64[sptr + SpzSplatFull.z]
						invoke _usd_push_i24_coord

						idx += 1
					end

					// Pass 2: numPoints * 1 B alpha
					idx = 0
					while idx <u scnt do
						sptr = idx
						t1 = SpzSplatFull.SIZE
						sptr *= t1
						sptr += sarr

						a0 = mem64[sptr + SpzSplatFull.alpha]
						movi @a1, USD_F64_255
						invoke fm.mul
						a0 := r0
						invoke _usd_quant_u8
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						idx += 1
					end

					// Pass 3: numPoints * 3 B RGB color
					idx = 0
					while idx <u scnt do
						sptr = idx
						t1 = SpzSplatFull.SIZE
						sptr *= t1
						sptr += sarr

						a0 = mem64[sptr + SpzSplatFull.r]
						movi @a1, USD_F64_255
						invoke fm.mul
						a0 := r0
						invoke _usd_quant_u8
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						a0 = mem64[sptr + SpzSplatFull.g]
						movi @a1, USD_F64_255
						invoke fm.mul
						a0 := r0
						invoke _usd_quant_u8
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						a0 = mem64[sptr + SpzSplatFull.b]
						movi @a1, USD_F64_255
						invoke fm.mul
						a0 := r0
						invoke _usd_quant_u8
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						idx += 1
					end

					// Pass 4: numPoints * 3 B anisotropic log-scale (sx, sy, sz)
					idx = 0
					while idx <u scnt do
						sptr = idx
						t1 = SpzSplatFull.SIZE
						sptr *= t1
						sptr += sarr

						a0 = mem64[sptr + SpzSplatFull.scale_x]
						invoke _usd_quant_scale
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						a0 = mem64[sptr + SpzSplatFull.scale_y]
						invoke _usd_quant_scale
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						a0 = mem64[sptr + SpzSplatFull.scale_z]
						invoke _usd_quant_scale
						a1 = r0
						a0 = outb
						invoke bb.push_u8

						idx += 1
					end

					// Pass 5: numPoints * 3 B compressed unit quaternion rotation (qx, qy, qz)
					idx = 0
					while idx <u scnt do
						sptr = idx
						t1 = SpzSplatFull.SIZE
						sptr *= t1
						sptr += sarr

						a0 = outb
						a1 = sptr
						a1 += SpzSplatFull.rot_x
						invoke _usd_push_spz_rot

						idx += 1
					end

					a0 = outb
					invoke bb.error
					if r0 ~= 0 then
						r0 = abi0.REGI_ERR_CAP
					else
						r0 = abi0.REGI_OK
					end
				end
			else
				// count == 0: valid empty SPZ v2 header (16 B)
				a0 = outb
				movi @a1, SPZ_MAGIC
				invoke bb.push_u32_le

				a0 = outb
				a1 = SPZ_VERSION
				invoke bb.push_u32_le

				a0 = outb
				a1 = 0
				invoke bb.push_u32_le

				a0 = outb
				a1 = 0
				invoke bb.push_u8

				a0 = outb
				a1 = SPZ_FRAC_BITS
				invoke bb.push_u8

				a0 = outb
				a1 = 0
				invoke bb.push_u8

				a0 = outb
				a1 = 0
				invoke bb.push_u8

				a0 = outb
				invoke bb.error
				if r0 ~= 0 then
					r0 = abi0.REGI_ERR_CAP
				else
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ============================================================================
// 4. Niantic SPZ v2 Gaussian Splatting Binary Decoders (19 B/splat)
// ============================================================================

// spz_decode(arg0=*u8 data, arg1=len, arg2=*SpzSplat out_splats, arg3=cap) -> ret0=decoded_count_or_neg_err
// Decodes canonical 19 B/splat SPZ v2 into 64B SpzSplat array (ABI-compatible with test_fuzz_cert.asm).
align 4
spz_decode:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pos_base: u64, alp_base: u64, rgb_base: u64, scl_base: u64, dlen: u64, ocap: u64), align 16
			let dp @ abi.s0, outp @ abi.s1, npts @ abi.s2, idx @ abi.s3, sptr @ abi.s4
			dp = a0
			mem64[stack + frame.dlen] = a1
			outp = a2
			mem64[stack + frame.ocap] = a3

			t0 = mem64[stack + frame.dlen]
			if dp == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif t0 <u SPZ_HEADER_SIZE then
				r0 = abi0.REGI_ERR_INVAL
			else
				// Validate header: magic == "NGSP", version == 2, shDegree == 0, fractionalBits == 12
				t0 = mem32[dp + 0]
				movi @t1, SPZ_MAGIC
				if t0 ~= t1 then
					r0 = abi0.REGI_ERR_INVAL
				else
					t0 = mem32[dp + 4]
					if t0 ~= SPZ_VERSION then
						r0 = abi0.REGI_ERR_INVAL
					else
						npts = mem32[dp + 8]
						t0 = mem8[dp + 12]      // shDegree
						t1 = mem8[dp + 13]      // fractionalBits
						if t0 ~= 0 then
							r0 = abi0.REGI_ERR_INVAL
						elseif t1 ~= SPZ_FRAC_BITS then
							r0 = abi0.REGI_ERR_INVAL
						else
							// Exact payload length check: 16 + numPoints * 19
							t0 = npts
							t1 = SPZ_BYTES_PER_PT
							t0 *= t1
							t0 += SPZ_HEADER_SIZE
							t1 = mem64[stack + frame.dlen]
							if t1 ~= t0 then
								r0 = abi0.REGI_ERR_INVAL
							else
								t0 = mem64[stack + frame.ocap]
								if npts >u t0 then
									r0 = abi0.REGI_ERR_CAP
								elseif npts >u 0 then
									if outp == 0 then
										r0 = abi0.REGI_ERR_INVAL
									else
										// Compute planar section pointers
										t0 = dp
										t0 += SPZ_HEADER_SIZE
										mem64[stack + frame.pos_base] = t0

										t1 = npts
										a0 = 9
										t1 *= a0
										t0 += t1
										mem64[stack + frame.alp_base] = t0

										t0 += npts
										mem64[stack + frame.rgb_base] = t0

										t1 = npts
										a0 = 3
										t1 *= a0
										t0 += t1
										mem64[stack + frame.scl_base] = t0

										// Decode all npts splats
										idx = 0
										while idx <u npts do
											sptr = idx
											sptr <<= 6
											sptr += outp

											// Position XYZ (int24 / 4096.0)
											t0 = idx
											t1 = 9
											t0 *= t1
											t1 = mem64[stack + frame.pos_base]
											a0 = t1
											a0 += t0
											invoke _usd_read_i24_coord
											mem64[sptr + SpzSplat.x] = r0

											t0 = idx
											t1 = 9
											t0 *= t1
											t0 += 3
											t1 = mem64[stack + frame.pos_base]
											a0 = t1
											a0 += t0
											invoke _usd_read_i24_coord
											mem64[sptr + SpzSplat.y] = r0

											t0 = idx
											t1 = 9
											t0 *= t1
											t0 += 6
											t1 = mem64[stack + frame.pos_base]
											a0 = t1
											a0 += t0
											invoke _usd_read_i24_coord
											mem64[sptr + SpzSplat.z] = r0

											// Alpha (u8 / 255.0)
											t0 = mem64[stack + frame.alp_base]
											a0 = mem8[t0 + idx]
											invoke fm.from_i64
											a0 := r0
											movi @a1, USD_F64_255
											invoke fm.div
											mem64[sptr + SpzSplat.alpha] = r0

											// RGB (u8 / 255.0 each)
											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.rgb_base]
											t0 += t1
											a0 = mem8[t0]
											invoke fm.from_i64
											a0 := r0
											movi @a1, USD_F64_255
											invoke fm.div
											mem64[sptr + SpzSplat.r] = r0

											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.rgb_base]
											t0 += t1
											a0 = mem8[t0 + 1]
											invoke fm.from_i64
											a0 := r0
											movi @a1, USD_F64_255
											invoke fm.div
											mem64[sptr + SpzSplat.g] = r0

											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.rgb_base]
											t0 += t1
											a0 = mem8[t0 + 2]
											invoke fm.from_i64
											a0 := r0
											movi @a1, USD_F64_255
											invoke fm.div
											mem64[sptr + SpzSplat.b] = r0

											// Scale (first axis sx: u8 / 16.0 - 10.0)
											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.scl_base]
											t0 += t1
											a0 = mem8[t0]
											invoke _usd_unquant_scale
											mem64[sptr + SpzSplat.scale] = r0

											idx += 1
										end

										r0 = npts
									end
								else
									r0 = 0
								end
							end
						end
					end
				end
			end
		end
		ret
	end

// spz_decode_full(arg0=*u8 data, arg1=len, arg2=*SpzSplatFull out_splats, arg3=cap) -> ret0=decoded_count_or_neg_err
// Decodes canonical 19 B/splat SPZ v2 into 112B SpzSplatFull with 3-axis anisotropic scales & unit quaternion.
align 4
spz_decode_full:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pos_base: u64, alp_base: u64, rgb_base: u64, scl_base: u64, rot_base: u64, dlen: u64, ocap: u64), align 16
			let dp @ abi.s0, outp @ abi.s1, npts @ abi.s2, idx @ abi.s3, sptr @ abi.s4
			dp = a0
			mem64[stack + frame.dlen] = a1
			outp = a2
			mem64[stack + frame.ocap] = a3

			t0 = mem64[stack + frame.dlen]
			if dp == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif t0 <u SPZ_HEADER_SIZE then
				r0 = abi0.REGI_ERR_INVAL
			else
				t0 = mem32[dp + 0]
				movi @t1, SPZ_MAGIC
				if t0 ~= t1 then
					r0 = abi0.REGI_ERR_INVAL
				else
					t0 = mem32[dp + 4]
					if t0 ~= SPZ_VERSION then
						r0 = abi0.REGI_ERR_INVAL
					else
						npts = mem32[dp + 8]
						t0 = mem8[dp + 12]
						t1 = mem8[dp + 13]
						if t0 ~= 0 then
							r0 = abi0.REGI_ERR_INVAL
						elseif t1 ~= SPZ_FRAC_BITS then
							r0 = abi0.REGI_ERR_INVAL
						else
							t0 = npts
							t1 = SPZ_BYTES_PER_PT
							t0 *= t1
							t0 += SPZ_HEADER_SIZE
							t1 = mem64[stack + frame.dlen]
							if t1 ~= t0 then
								r0 = abi0.REGI_ERR_INVAL
							else
								t0 = mem64[stack + frame.ocap]
								if npts >u t0 then
									r0 = abi0.REGI_ERR_CAP
								elseif npts >u 0 then
									if outp == 0 then
										r0 = abi0.REGI_ERR_INVAL
									else
										// Compute planar section pointers (pos, alpha, rgb, scale3, rot3)
										t0 = dp
										t0 += SPZ_HEADER_SIZE
										mem64[stack + frame.pos_base] = t0

										t1 = npts
										a0 = 9
										t1 *= a0
										t0 += t1
										mem64[stack + frame.alp_base] = t0

										t0 += npts
										mem64[stack + frame.rgb_base] = t0

										t1 = npts
										a0 = 3
										t1 *= a0
										t0 += t1
										mem64[stack + frame.scl_base] = t0

										t1 = npts
										a0 = 3
										t1 *= a0
										t0 += t1
										mem64[stack + frame.rot_base] = t0

										// Decode all npts full splats
										idx = 0
										while idx <u npts do
											sptr = idx
											t1 = SpzSplatFull.SIZE
											sptr *= t1
											sptr += outp

											// Position XYZ
											t0 = idx
											t1 = 9
											t0 *= t1
											t1 = mem64[stack + frame.pos_base]
											a0 = t1
											a0 += t0
											invoke _usd_read_i24_coord
											mem64[sptr + SpzSplatFull.x] = r0

											t0 = idx
											t1 = 9
											t0 *= t1
											t0 += 3
											t1 = mem64[stack + frame.pos_base]
											a0 = t1
											a0 += t0
											invoke _usd_read_i24_coord
											mem64[sptr + SpzSplatFull.y] = r0

											t0 = idx
											t1 = 9
											t0 *= t1
											t0 += 6
											t1 = mem64[stack + frame.pos_base]
											a0 = t1
											a0 += t0
											invoke _usd_read_i24_coord
											mem64[sptr + SpzSplatFull.z] = r0

											// Alpha
											t0 = mem64[stack + frame.alp_base]
											a0 = mem8[t0 + idx]
											invoke fm.from_i64
											a0 := r0
											movi @a1, USD_F64_255
											invoke fm.div
											mem64[sptr + SpzSplatFull.alpha] = r0

											// RGB
											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.rgb_base]
											t0 += t1
											a0 = mem8[t0]
											invoke fm.from_i64
											a0 := r0
											movi @a1, USD_F64_255
											invoke fm.div
											mem64[sptr + SpzSplatFull.r] = r0

											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.rgb_base]
											t0 += t1
											a0 = mem8[t0 + 1]
											invoke fm.from_i64
											a0 := r0
											movi @a1, USD_F64_255
											invoke fm.div
											mem64[sptr + SpzSplatFull.g] = r0

											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.rgb_base]
											t0 += t1
											a0 = mem8[t0 + 2]
											invoke fm.from_i64
											a0 := r0
											movi @a1, USD_F64_255
											invoke fm.div
											mem64[sptr + SpzSplatFull.b] = r0

											// Anisotropic 3-axis scales (sx, sy, sz)
											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.scl_base]
											t0 += t1
											a0 = mem8[t0]
											invoke _usd_unquant_scale
											mem64[sptr + SpzSplatFull.scale_x] = r0

											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.scl_base]
											t0 += t1
											a0 = mem8[t0 + 1]
											invoke _usd_unquant_scale
											mem64[sptr + SpzSplatFull.scale_y] = r0

											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.scl_base]
											t0 += t1
											a0 = mem8[t0 + 2]
											invoke _usd_unquant_scale
											mem64[sptr + SpzSplatFull.scale_z] = r0

											// Compressed unit quaternion rotation (qx, qy, qz) -> (qx, qy, qz, qw)
											t0 = idx
											t1 = 3
											t0 *= t1
											t1 = mem64[stack + frame.rot_base]
											a0 = t1
											a0 += t0
											a1 = sptr
											a1 += SpzSplatFull.rot_x
											invoke _usd_read_spz_rot

											idx += 1
										end

										r0 = npts
									end
								else
									r0 = 0
								end
							end
						end
					end
				end
			end
		end
		ret
	end

// ============================================================================
// 5. Interchange Loss Disclosure Report
// ============================================================================

// io_loss_report(arg0=fmt_id, arg1=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
io_loss_report:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, align 16
			let fid @ abi.s0, outb @ abi.s1
			fid = a0
			outb = a1

			if outb == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif fid == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif fid >u FMT_COUNT then
				r0 = abi0.REGI_ERR_INVAL
			else
				if fid == FormatId.BLEND then
					addr @a1, s_loss_1
					addr @a2, s_loss_1_end
				elseif fid == FormatId.USDA then
					addr @a1, s_loss_2
					addr @a2, s_loss_2_end
				elseif fid == FormatId.GLB then
					addr @a1, s_loss_3
					addr @a2, s_loss_3_end
				elseif fid == FormatId.OBJ then
					addr @a1, s_loss_4
					addr @a2, s_loss_4_end
				elseif fid == FormatId.STL then
					addr @a1, s_loss_5
					addr @a2, s_loss_5_end
				elseif fid == FormatId.PLY then
					addr @a1, s_loss_6
					addr @a2, s_loss_6_end
				elseif fid == FormatId.VOX then
					addr @a1, s_loss_7
					addr @a2, s_loss_7_end
				elseif fid == FormatId.EXR then
					addr @a1, s_loss_8
					addr @a2, s_loss_8_end
				elseif fid == FormatId.QOI then
					addr @a1, s_loss_9
					addr @a2, s_loss_9_end
				elseif fid == FormatId.HDR then
					addr @a1, s_loss_10
					addr @a2, s_loss_10_end
				elseif fid == FormatId.SPZ then
					addr @a1, s_loss_11
					addr @a2, s_loss_11_end
				elseif fid == FormatId.BVH then
					addr @a1, s_loss_12
					addr @a2, s_loss_12_end
				else
					addr @a1, s_loss_13
					addr @a2, s_loss_13_end
				end
				a2 -= a1
				a0 = outb
				invoke bb.push_bytes

				a0 = outb
				invoke bb.error
				t0 = r0
				if t0 ~= 0 then
					r0 = abi0.REGI_ERR_CAP
				else
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end
end
