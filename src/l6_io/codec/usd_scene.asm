// src/l6_io/codec/usd_scene.asm — Layer 6: OpenUSD (.usda), Biovision (.bvh) Mocap,
//                                 Niantic SPZ v2 Gaussian Splatting Codec & Interchange Loss Disclosure
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l3_domain/rig/armature.asm,
//               std/fmt.asm, std/fmt_float.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l3_domain/rig/armature.asm" as rig
import "std/fmt.asm" as fmt
import "std/fmt_float.asm" as ff
import "std/ds/bytebuf.asm" as bb

if_arch x86
    bits 64
end

// ---- Interchange Format IDs for Loss Disclosure ----
FMT_BLEND           = 1
FMT_USDA            = 2
FMT_GLB             = 3
FMT_OBJ             = 4
FMT_STL             = 5
FMT_PLY             = 6
FMT_VOX             = 7
FMT_EXR             = 8
FMT_QOI             = 9
FMT_HDR             = 10
FMT_SPZ             = 11
FMT_BVH             = 12
FMT_OTIO            = 13
FMT_COUNT           = 13

// ---- Niantic SPZ v2 Constants ----
SPZ_MAGIC           = 0x5053474E        // "NGSP" little-endian
SPZ_VERSION         = 2
SPZ_HEADER_SIZE     = 16
SPZ_FRAC_BITS       = 12
SPZ_BYTES_PER_PT    = 14                // 9 (int24 xyz) + 1 (alpha) + 3 (rgb) + 1 (scale)

// ---- BVH Hierarchy Stack Limit ----
BVH_MAX_BONES       = 64

// ---- IEEE-754 f64 Constants ----
USD_F64_HALF        = 0x3FE0000000000000    // 0.5
USD_F64_TEN         = 0x4024000000000000    // 10.0
USD_F64_SIXTEEN     = 0x4030000000000000    // 16.0
USD_F64_255         = 0x406FE00000000000    // 255.0
USD_F64_4096        = 0x40B0000000000000    // 4096.0

// ---- Compact 64-byte Gaussian Splat (IEEE-754 f64) ----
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

// io_loss_report(arg0=fmt_id, arg1=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract io_loss_report
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

// ---- Private Helper Contracts ----

contract _usd_push_f64
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract _usd_push_u64
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract _usd_push_indent
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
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
s_usda_m0:      byte "    def Mesh \"Part_"
s_usda_m0_end:
s_usda_m1:      byte "\"\n    {\n        int[] faceVertexCounts = ["
s_usda_m1_end:
s_usda_idx:     byte "]\n        int[] faceVertexIndices = ["
s_usda_idx_end:
s_usda_pts:     byte "]\n        point3f[] points = ["
s_usda_pts_end:
s_usda_col:     byte "]\n        color3f[] primvars:displayColor = [("
s_usda_col_end:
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
s_bvh_z3:       byte " 0 0 0"
s_bvh_z3_end:
s_two_sp:       byte "  "

// ---- Interchange Loss Disclosure JSON Reports (FMT_BLEND=1 .. FMT_OTIO=13) ----
s_loss_1:   byte "{\"format\":\"blend\",\"id\":1,\"lossless\":false,\"preserved\":[\"meshes\",\"materials\",\"armatures\",\"keyframes\"],\"lost\":[\"procedural_sdf_nodes\",\"custom_kyogre_shaders\"]}\n"
s_loss_1_end:
s_loss_2:   byte "{\"format\":\"usda\",\"id\":2,\"lossless\":false,\"preserved\":[\"mesh_topology\",\"positions\",\"display_color\",\"z_up_hierarchy\"],\"lost\":[\"procedural_sdf\",\"rig_constraints\",\"physics_sim\"]}\n"
s_loss_2_end:
s_loss_3:   byte "{\"format\":\"glb\",\"id\":3,\"lossless\":false,\"preserved\":[\"tri_meshes\",\"normals\",\"pbr_base_color\",\"y_up_transform\"],\"lost\":[\"quad_topology\",\"f64_precision\",\"procedural_modifiers\"]}\n"
s_loss_3_end:
s_loss_4:   byte "{\"format\":\"obj\",\"id\":4,\"lossless\":false,\"preserved\":[\"positions\",\"tri_faces\",\"part_groups\"],\"lost\":[\"pbr_materials\",\"armatures\",\"animation\",\"hierarchy\"]}\n"
s_loss_4_end:
s_loss_5:   byte "{\"format\":\"stl\",\"id\":5,\"lossless\":false,\"preserved\":[\"tri_geometry\",\"face_normals\"],\"lost\":[\"vertex_sharing\",\"materials\",\"colors\",\"uvs\",\"hierarchy\",\"animation\"]}\n"
s_loss_5_end:
s_loss_6:   byte "{\"format\":\"ply\",\"id\":6,\"lossless\":false,\"preserved\":[\"vertices\",\"vertex_colors\",\"tri_faces\"],\"lost\":[\"pbr_materials\",\"hierarchy\",\"rigging\",\"animation\"]}\n"
s_loss_6_end:
s_loss_7:   byte "{\"format\":\"vox\",\"id\":7,\"lossless\":false,\"preserved\":[\"voxel_grid\",\"palette_colors\"],\"lost\":[\"smooth_surfaces\",\"f64_geometry\",\"uvs\",\"animation\"]}\n"
s_loss_7_end:
s_loss_8:   byte "{\"format\":\"exr\",\"id\":8,\"lossless\":false,\"preserved\":[\"hdr_linear_radiance\",\"multi_channel_aovs\"],\"lost\":[\"3d_scene_geometry\",\"camera_rig\",\"keyframes\"]}\n"
s_loss_8_end:
s_loss_9:   byte "{\"format\":\"qoi\",\"id\":9,\"lossless\":false,\"preserved\":[\"srgb_8bit_rgba_pixels\"],\"lost\":[\"hdr_dynamic_range\",\"depth_aovs\",\"3d_scene\"]}\n"
s_loss_9_end:
s_loss_10:  byte "{\"format\":\"hdr\",\"id\":10,\"lossless\":false,\"preserved\":[\"rgbe_hdr_radiance\"],\"lost\":[\"alpha_channel\",\"full_f32_precision\",\"3d_scene\"]}\n"
s_loss_10_end:
s_loss_11:  byte "{\"format\":\"spz\",\"id\":11,\"lossless\":false,\"preserved\":[\"gaussian_positions_q24\",\"alpha_u8\",\"rgb_u8\",\"scale_u8\"],\"lost\":[\"f64_precision\",\"higher_order_sh\",\"mesh_topology\"]}\n"
s_loss_11_end:
s_loss_12:  byte "{\"format\":\"bvh\",\"id\":12,\"lossless\":false,\"preserved\":[\"skeleton_hierarchy\",\"rest_offsets\",\"frame_motion_channels\"],\"lost\":[\"mesh_geometry\",\"skin_weights\",\"bbone_segments\",\"ik_constraints\"]}\n"
s_loss_12_end:
s_loss_13:  byte "{\"format\":\"otio\",\"id\":13,\"lossless\":false,\"preserved\":[\"timeline_tracks\",\"clips\",\"markers\",\"frame_rates\"],\"lost\":[\"rendered_pixels\",\"3d_scene_assets\",\"shader_graphs\"]}\n"
s_loss_13_end:
end

region text

// ============================================================================
// Private Helpers
// ============================================================================

// _usd_push_f64(arg0=*ByteBuf, arg1=f64_bits) -> ret0=1 ok / 0 fail
align 4
_usd_push_f64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, locals(fbuf: u8[48]), align 16
            let bbp @ abi.s0
            bbp = a0
            a0 = a1
            invoke fm.f64_canon_zero
            a0 = r0
            addr_stack @a1, frame.fbuf
            a2 = 44
            invoke ff.fmt_f64_shortest_bits
            if r1 == 0 then
                r0 = 0
            else
                a2 = r0
                a0 = bbp
                addr_stack @a1, frame.fbuf
                invoke bb.bb_push_bytes
            end
        end
        ret
    end

// _usd_push_u64(arg0=*ByteBuf, arg1=val_u64) -> ret0=1 ok / 0 fail
align 4
_usd_push_u64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, locals(dbuf: u8[32]), align 16
            let bbp @ abi.s0
            bbp = a0
            a2 = a1
            addr_stack @a0, frame.dbuf
            a1 = 30
            invoke fmt.u64_dec
            if r1 == 0 then
                r0 = 0
            else
                a2 = r0
                a0 = bbp
                addr_stack @a1, frame.dbuf
                invoke bb.bb_push_bytes
            end
        end
        ret
    end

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
                invoke bb.bb_push_bytes
                rem -= 1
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
                invoke fm.f64_add
            else
                invoke fm.f64_sub
            end
            a0 = r0
            invoke fm.f64_to_i64_trunc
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
            invoke fm.f64_mul
            a0 = r0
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
            invoke bb.bb_push_u8

            a0 = bbp
            a1 = qv
            a1 >>= 8
            a1 &= 0xFF
            invoke bb.bb_push_u8

            a0 = bbp
            a1 = qv
            a1 >>= 16
            a1 &= 0xFF
            invoke bb.bb_push_u8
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
            invoke fm.i64_to_f64
            a0 = r0
            movi @a1, USD_F64_4096
            invoke fm.f64_div
        end
        ret
    end

// ============================================================================
// 1. OpenUSD ASCII (.usda) Exporter
// ============================================================================

// export_usda(arg0=**EditMesh meshes, arg1=mcnt, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
export_usda:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(mi: u64, idx: u64), align 16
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
                invoke bb.bb_push_bytes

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
                        // "    def Mesh \"Part_<mi>\"\n    {\n        int[] faceVertexCounts = ["
                        a0 = outb
                        addr @a1, s_usda_m0
                        addr @a2, s_usda_m0_end
                        a2 -= a1
                        invoke bb.bb_push_bytes

                        a0 = outb
                        a1 = mem64[stack + frame.mi]
                        invoke _usd_push_u64

                        a0 = outb
                        addr @a1, s_usda_m1
                        addr @a2, s_usda_m1_end
                        a2 -= a1
                        invoke bb.bb_push_bytes

                        // faceVertexCounts = [3, 3, ...]
                        t0 = 0
                        mem64[stack + frame.idx] = t0
                        t1 = mem32[mp + abi0.EditMesh.tri_count]
                        while t0 <u t1 do
                            if t0 >u 0 then
                                a0 = outb
                                addr @a1, s_comma_sp
                                a2 = 2
                                invoke bb.bb_push_bytes
                            end
                            a0 = outb
                            a1 = '3'
                            invoke bb.bb_push_u8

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
                        invoke bb.bb_push_bytes

                        t0 = 0
                        mem64[stack + frame.idx] = t0
                        t1 = mem32[mp + abi0.EditMesh.tri_count]
                        while t0 <u t1 do
                            if t0 >u 0 then
                                a0 = outb
                                addr @a1, s_comma_sp
                                a2 = 2
                                invoke bb.bb_push_bytes
                            end

                            t1 = mem64[stack + frame.idx]
                            t1 <<= 2
                            a0 = mem64[mp + abi0.EditMesh.tris_i0]
                            a1 = mem32[a0 + t1]
                            a0 = outb
                            invoke _usd_push_u64

                            a0 = outb
                            addr @a1, s_comma_sp
                            a2 = 2
                            invoke bb.bb_push_bytes

                            t1 = mem64[stack + frame.idx]
                            t1 <<= 2
                            a0 = mem64[mp + abi0.EditMesh.tris_i1]
                            a1 = mem32[a0 + t1]
                            a0 = outb
                            invoke _usd_push_u64

                            a0 = outb
                            addr @a1, s_comma_sp
                            a2 = 2
                            invoke bb.bb_push_bytes

                            t1 = mem64[stack + frame.idx]
                            t1 <<= 2
                            a0 = mem64[mp + abi0.EditMesh.tris_i2]
                            a1 = mem32[a0 + t1]
                            a0 = outb
                            invoke _usd_push_u64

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
                        invoke bb.bb_push_bytes

                        t0 = 0
                        mem64[stack + frame.idx] = t0
                        t1 = mem32[mp + abi0.EditMesh.vert_count]
                        while t0 <u t1 do
                            if t0 >u 0 then
                                a0 = outb
                                addr @a1, s_comma_sp
                                a2 = 2
                                invoke bb.bb_push_bytes
                            end

                            a0 = outb
                            a1 = '('
                            invoke bb.bb_push_u8

                            t1 = mem64[stack + frame.idx]
                            t1 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                            a1 = mem64[a0 + t1]
                            a0 = outb
                            invoke _usd_push_f64

                            a0 = outb
                            addr @a1, s_comma_sp
                            a2 = 2
                            invoke bb.bb_push_bytes

                            t1 = mem64[stack + frame.idx]
                            t1 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                            a1 = mem64[a0 + t1]
                            a0 = outb
                            invoke _usd_push_f64

                            a0 = outb
                            addr @a1, s_comma_sp
                            a2 = 2
                            invoke bb.bb_push_bytes

                            t1 = mem64[stack + frame.idx]
                            t1 <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                            a1 = mem64[a0 + t1]
                            a0 = outb
                            invoke _usd_push_f64

                            a0 = outb
                            a1 = ')'
                            invoke bb.bb_push_u8

                            t0 = mem64[stack + frame.idx]
                            t0 += 1
                            mem64[stack + frame.idx] = t0
                            t1 = mem32[mp + abi0.EditMesh.vert_count]
                        end

                        // color3f[] primvars:displayColor = [(r, g, b)]
                        a0 = outb
                        addr @a1, s_usda_col
                        addr @a2, s_usda_col_end
                        a2 -= a1
                        invoke bb.bb_push_bytes

                        // R / 255.0
                        a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                        a0 &= 0xFF
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, USD_F64_255
                        invoke fm.f64_div
                        a1 = r0
                        a0 = outb
                        invoke _usd_push_f64

                        a0 = outb
                        addr @a1, s_comma_sp
                        a2 = 2
                        invoke bb.bb_push_bytes

                        // G / 255.0
                        a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                        a0 >>= 8
                        a0 &= 0xFF
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, USD_F64_255
                        invoke fm.f64_div
                        a1 = r0
                        a0 = outb
                        invoke _usd_push_f64

                        a0 = outb
                        addr @a1, s_comma_sp
                        a2 = 2
                        invoke bb.bb_push_bytes

                        // B / 255.0
                        a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                        a0 >>= 16
                        a0 &= 0xFF
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, USD_F64_255
                        invoke fm.f64_div
                        a1 = r0
                        a0 = outb
                        invoke _usd_push_f64

                        // Close Mesh
                        a0 = outb
                        addr @a1, s_usda_mend
                        addr @a2, s_usda_mend_end
                        a2 -= a1
                        invoke bb.bb_push_bytes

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
                    invoke bb.bb_push_bytes

                    a0 = outb
                    invoke bb.bb_err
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

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(stk_bone: u8[64], stk_next: u8[64], stk_child: u8[64], emit_ord: u8[64], ftime: u64, bcnt: u64, fcnt: u64, emit_cnt: u64, cur_ptr: u64, ch_ptr: u64, fi: u64, ei: u64), align 16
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
                invoke bb.bb_push_bytes

                // Emit ROOT Bone_0
                a0 = outb
                addr @a1, s_bvh_root
                addr @a2, s_bvh_root_end
                a2 -= a1
                invoke bb.bb_push_bytes

                a0 = outb
                a1 = 0
                invoke _usd_push_u64

                a0 = outb
                a1 = 10
                invoke bb.bb_push_u8

                a0 = outb
                addr @a1, s_bvh_open
                a2 = 2
                invoke bb.bb_push_bytes

                // "  OFFSET rx ry rz\n"
                a0 = outb
                a1 = 1
                invoke _usd_push_indent

                a0 = outb
                addr @a1, s_bvh_off
                addr @a2, s_bvh_off_end
                a2 -= a1
                invoke bb.bb_push_bytes

                a0 = outb
                a1 = mem64[bones + rig.Bone.rest_head + 0]
                invoke _usd_push_f64

                a0 = outb
                a1 = 32
                invoke bb.bb_push_u8

                a0 = outb
                a1 = mem64[bones + rig.Bone.rest_head + 8]
                invoke _usd_push_f64

                a0 = outb
                a1 = 32
                invoke bb.bb_push_u8

                a0 = outb
                a1 = mem64[bones + rig.Bone.rest_head + 16]
                invoke _usd_push_f64

                a0 = outb
                a1 = 10
                invoke bb.bb_push_u8

                // "  CHANNELS 6 ...\n"
                a0 = outb
                a1 = 1
                invoke _usd_push_indent

                a0 = outb
                addr @a1, s_bvh_ch6
                addr @a2, s_bvh_ch6_end
                a2 -= a1
                invoke bb.bb_push_bytes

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
                        invoke bb.bb_push_bytes

                        a0 = outb
                        a1 = scan
                        invoke _usd_push_u64

                        a0 = outb
                        a1 = 10
                        invoke bb.bb_push_u8

                        a0 = outb
                        a1 = depth
                        invoke _usd_push_indent

                        a0 = outb
                        addr @a1, s_bvh_open
                        a2 = 2
                        invoke bb.bb_push_bytes

                        // Local OFFSET = child.rest_head - cur.rest_head
                        a0 = outb
                        a1 = depth
                        a1 += 1
                        invoke _usd_push_indent

                        a0 = outb
                        addr @a1, s_bvh_off
                        addr @a2, s_bvh_off_end
                        a2 -= a1
                        invoke bb.bb_push_bytes

                        t0 = mem64[stack + frame.ch_ptr]
                        t1 = mem64[stack + frame.cur_ptr]
                        a0 = mem64[t0 + rig.Bone.rest_head + 0]
                        a1 = mem64[t1 + rig.Bone.rest_head + 0]
                        invoke fm.f64_sub
                        a1 = r0
                        a0 = outb
                        invoke _usd_push_f64

                        a0 = outb
                        a1 = 32
                        invoke bb.bb_push_u8

                        t0 = mem64[stack + frame.ch_ptr]
                        t1 = mem64[stack + frame.cur_ptr]
                        a0 = mem64[t0 + rig.Bone.rest_head + 8]
                        a1 = mem64[t1 + rig.Bone.rest_head + 8]
                        invoke fm.f64_sub
                        a1 = r0
                        a0 = outb
                        invoke _usd_push_f64

                        a0 = outb
                        a1 = 32
                        invoke bb.bb_push_u8

                        t0 = mem64[stack + frame.ch_ptr]
                        t1 = mem64[stack + frame.cur_ptr]
                        a0 = mem64[t0 + rig.Bone.rest_head + 16]
                        a1 = mem64[t1 + rig.Bone.rest_head + 16]
                        invoke fm.f64_sub
                        a1 = r0
                        a0 = outb
                        invoke _usd_push_f64

                        a0 = outb
                        a1 = 10
                        invoke bb.bb_push_u8

                        // CHANNELS 3 Zrotation Xrotation Yrotation
                        a0 = outb
                        a1 = depth
                        a1 += 1
                        invoke _usd_push_indent

                        a0 = outb
                        addr @a1, s_bvh_ch3
                        addr @a2, s_bvh_ch3_end
                        a2 -= a1
                        invoke bb.bb_push_bytes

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
                            invoke bb.bb_push_bytes

                            a0 = outb
                            a1 = depth
                            invoke _usd_push_indent

                            a0 = outb
                            addr @a1, s_bvh_open
                            a2 = 2
                            invoke bb.bb_push_bytes

                            a0 = outb
                            a1 = depth
                            a1 += 1
                            invoke _usd_push_indent

                            a0 = outb
                            addr @a1, s_bvh_off
                            addr @a2, s_bvh_off_end
                            a2 -= a1
                            invoke bb.bb_push_bytes

                            // End Site OFFSET = cur.rest_tail - cur.rest_head
                            t0 = mem64[stack + frame.cur_ptr]
                            a0 = mem64[t0 + rig.Bone.rest_tail + 0]
                            a1 = mem64[t0 + rig.Bone.rest_head + 0]
                            invoke fm.f64_sub
                            a1 = r0
                            a0 = outb
                            invoke _usd_push_f64

                            a0 = outb
                            a1 = 32
                            invoke bb.bb_push_u8

                            t0 = mem64[stack + frame.cur_ptr]
                            a0 = mem64[t0 + rig.Bone.rest_tail + 8]
                            a1 = mem64[t0 + rig.Bone.rest_head + 8]
                            invoke fm.f64_sub
                            a1 = r0
                            a0 = outb
                            invoke _usd_push_f64

                            a0 = outb
                            a1 = 32
                            invoke bb.bb_push_u8

                            t0 = mem64[stack + frame.cur_ptr]
                            a0 = mem64[t0 + rig.Bone.rest_tail + 16]
                            a1 = mem64[t0 + rig.Bone.rest_head + 16]
                            invoke fm.f64_sub
                            a1 = r0
                            a0 = outb
                            invoke _usd_push_f64

                            a0 = outb
                            a1 = 10
                            invoke bb.bb_push_u8

                            a0 = outb
                            a1 = depth
                            invoke _usd_push_indent

                            a0 = outb
                            addr @a1, s_bvh_close
                            a2 = 2
                            invoke bb.bb_push_bytes
                        end

                        // Pop and close current joint block
                        depth -= 1
                        a0 = outb
                        a1 = depth
                        invoke _usd_push_indent

                        a0 = outb
                        addr @a1, s_bvh_close
                        a2 = 2
                        invoke bb.bb_push_bytes
                    end
                end

                // Emit MOTION section
                a0 = outb
                addr @a1, s_bvh_mot
                addr @a2, s_bvh_mot_end
                a2 -= a1
                invoke bb.bb_push_bytes

                a0 = outb
                a1 = mem64[stack + frame.fcnt]
                invoke _usd_push_u64

                a0 = outb
                addr @a1, s_bvh_ft
                addr @a2, s_bvh_ft_end
                a2 -= a1
                invoke bb.bb_push_bytes

                a0 = outb
                a1 = mem64[stack + frame.ftime]
                invoke _usd_push_f64

                a0 = outb
                a1 = 10
                invoke bb.bb_push_u8

                // Emit frame_count rows of motion channel values
                t0 = 0
                mem64[stack + frame.fi] = t0
                t1 = mem64[stack + frame.fcnt]
                while t0 <u t1 do
                    // Root bone: 3 pose_pos channels + 3 rotation channels (0 0 0)
                    a0 = outb
                    a1 = mem64[bones + rig.Bone.pose_pos + 0]
                    invoke _usd_push_f64

                    a0 = outb
                    a1 = 32
                    invoke bb.bb_push_u8

                    a0 = outb
                    a1 = mem64[bones + rig.Bone.pose_pos + 8]
                    invoke _usd_push_f64

                    a0 = outb
                    a1 = 32
                    invoke bb.bb_push_u8

                    a0 = outb
                    a1 = mem64[bones + rig.Bone.pose_pos + 16]
                    invoke _usd_push_f64

                    a0 = outb
                    addr @a1, s_bvh_z3
                    addr @a2, s_bvh_z3_end
                    a2 -= a1
                    invoke bb.bb_push_bytes

                    // Remaining emitted joints: 3 rotation channels each
                    t0 = 1
                    mem64[stack + frame.ei] = t0
                    t1 = mem64[stack + frame.emit_cnt]
                    while t0 <u t1 do
                        a0 = outb
                        addr @a1, s_bvh_z3
                        addr @a2, s_bvh_z3_end
                        a2 -= a1
                        invoke bb.bb_push_bytes

                        t0 = mem64[stack + frame.ei]
                        t0 += 1
                        mem64[stack + frame.ei] = t0
                        t1 = mem64[stack + frame.emit_cnt]
                    end

                    a0 = outb
                    a1 = 10
                    invoke bb.bb_push_u8

                    t0 = mem64[stack + frame.fi]
                    t0 += 1
                    mem64[stack + frame.fi] = t0
                    t1 = mem64[stack + frame.fcnt]
                end

                a0 = outb
                invoke bb.bb_err
                if r0 ~= 0 then
                    errv = abi0.REGI_ERR_CAP
                end
            end

            r0 = errv
        end
        ret
    end

// ============================================================================
// 3. Niantic SPZ v2 Gaussian Splatting Binary Encoder
// ============================================================================

// spz_encode(arg0=*SpzSplat splats, arg1=count, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
spz_encode:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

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
                    invoke bb.bb_push_u32_le

                    a0 = outb
                    a1 = SPZ_VERSION
                    invoke bb.bb_push_u32_le

                    a0 = outb
                    a1 = scnt
                    invoke bb.bb_push_u32_le

                    a0 = outb
                    a1 = 0                  // shDegree = 0
                    invoke bb.bb_push_u8

                    a0 = outb
                    a1 = SPZ_FRAC_BITS      // fractionalBits = 12
                    invoke bb.bb_push_u8

                    a0 = outb
                    a1 = 0                  // flags = 0
                    invoke bb.bb_push_u8

                    a0 = outb
                    a1 = 0                  // reserved = 0
                    invoke bb.bb_push_u8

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
                        invoke fm.f64_mul
                        a0 = r0
                        invoke _usd_quant_u8
                        a1 = r0
                        a0 = outb
                        invoke bb.bb_push_u8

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
                        invoke fm.f64_mul
                        a0 = r0
                        invoke _usd_quant_u8
                        a1 = r0
                        a0 = outb
                        invoke bb.bb_push_u8

                        a0 = mem64[sptr + SpzSplat.g]
                        movi @a1, USD_F64_255
                        invoke fm.f64_mul
                        a0 = r0
                        invoke _usd_quant_u8
                        a1 = r0
                        a0 = outb
                        invoke bb.bb_push_u8

                        a0 = mem64[sptr + SpzSplat.b]
                        movi @a1, USD_F64_255
                        invoke fm.f64_mul
                        a0 = r0
                        invoke _usd_quant_u8
                        a1 = r0
                        a0 = outb
                        invoke bb.bb_push_u8

                        idx += 1
                    end

                    // Pass 4: numPoints * 1 B quantized scale clamp((scale + 10) * 16, 0, 255)
                    idx = 0
                    while idx <u scnt do
                        sptr = idx
                        sptr <<= 6
                        sptr += sarr

                        a0 = mem64[sptr + SpzSplat.scale]
                        movi @a1, USD_F64_TEN
                        invoke fm.f64_add
                        a0 = r0
                        movi @a1, USD_F64_SIXTEEN
                        invoke fm.f64_mul
                        a0 = r0
                        invoke _usd_quant_u8
                        a1 = r0
                        a0 = outb
                        invoke bb.bb_push_u8

                        idx += 1
                    end

                    a0 = outb
                    invoke bb.bb_err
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
                invoke bb.bb_push_u32_le

                a0 = outb
                a1 = SPZ_VERSION
                invoke bb.bb_push_u32_le

                a0 = outb
                a1 = 0
                invoke bb.bb_push_u32_le

                a0 = outb
                a1 = 0
                invoke bb.bb_push_u8

                a0 = outb
                a1 = SPZ_FRAC_BITS
                invoke bb.bb_push_u8

                a0 = outb
                a1 = 0
                invoke bb.bb_push_u8

                a0 = outb
                a1 = 0
                invoke bb.bb_push_u8

                a0 = outb
                invoke bb.bb_err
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
// 4. Niantic SPZ v2 Gaussian Splatting Binary Decoder
// ============================================================================

// spz_decode(arg0=*u8 data, arg1=len, arg2=*SpzSplat out_splats, arg3=cap) -> ret0=decoded_count_or_neg_err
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
                            // Exact payload length check: 16 + numPoints * 14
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
                                            invoke fm.i64_to_f64
                                            a0 = r0
                                            movi @a1, USD_F64_255
                                            invoke fm.f64_div
                                            mem64[sptr + SpzSplat.alpha] = r0

                                            // RGB (u8 / 255.0 each)
                                            t0 = idx
                                            t1 = 3
                                            t0 *= t1
                                            t1 = mem64[stack + frame.rgb_base]
                                            t0 += t1
                                            a0 = mem8[t0]
                                            invoke fm.i64_to_f64
                                            a0 = r0
                                            movi @a1, USD_F64_255
                                            invoke fm.f64_div
                                            mem64[sptr + SpzSplat.r] = r0

                                            t0 = idx
                                            t1 = 3
                                            t0 *= t1
                                            t1 = mem64[stack + frame.rgb_base]
                                            t0 += t1
                                            a0 = mem8[t0 + 1]
                                            invoke fm.i64_to_f64
                                            a0 = r0
                                            movi @a1, USD_F64_255
                                            invoke fm.f64_div
                                            mem64[sptr + SpzSplat.g] = r0

                                            t0 = idx
                                            t1 = 3
                                            t0 *= t1
                                            t1 = mem64[stack + frame.rgb_base]
                                            t0 += t1
                                            a0 = mem8[t0 + 2]
                                            invoke fm.i64_to_f64
                                            a0 = r0
                                            movi @a1, USD_F64_255
                                            invoke fm.f64_div
                                            mem64[sptr + SpzSplat.b] = r0

                                            // Scale (u8 / 16.0 - 10.0)
                                            t0 = mem64[stack + frame.scl_base]
                                            a0 = mem8[t0 + idx]
                                            invoke fm.i64_to_f64
                                            a0 = r0
                                            movi @a1, USD_F64_SIXTEEN
                                            invoke fm.f64_div
                                            a0 = r0
                                            movi @a1, USD_F64_TEN
                                            invoke fm.f64_sub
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
                if fid == FMT_BLEND then
                    addr @a1, s_loss_1
                    addr @a2, s_loss_1_end
                elseif fid == FMT_USDA then
                    addr @a1, s_loss_2
                    addr @a2, s_loss_2_end
                elseif fid == FMT_GLB then
                    addr @a1, s_loss_3
                    addr @a2, s_loss_3_end
                elseif fid == FMT_OBJ then
                    addr @a1, s_loss_4
                    addr @a2, s_loss_4_end
                elseif fid == FMT_STL then
                    addr @a1, s_loss_5
                    addr @a2, s_loss_5_end
                elseif fid == FMT_PLY then
                    addr @a1, s_loss_6
                    addr @a2, s_loss_6_end
                elseif fid == FMT_VOX then
                    addr @a1, s_loss_7
                    addr @a2, s_loss_7_end
                elseif fid == FMT_EXR then
                    addr @a1, s_loss_8
                    addr @a2, s_loss_8_end
                elseif fid == FMT_QOI then
                    addr @a1, s_loss_9
                    addr @a2, s_loss_9_end
                elseif fid == FMT_HDR then
                    addr @a1, s_loss_10
                    addr @a2, s_loss_10_end
                elseif fid == FMT_SPZ then
                    addr @a1, s_loss_11
                    addr @a2, s_loss_11_end
                elseif fid == FMT_BVH then
                    addr @a1, s_loss_12
                    addr @a2, s_loss_12_end
                else
                    addr @a1, s_loss_13
                    addr @a2, s_loss_13_end
                end
                a2 -= a1
                a0 = outb
                invoke bb.bb_push_bytes

                a0 = outb
                invoke bb.bb_err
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
