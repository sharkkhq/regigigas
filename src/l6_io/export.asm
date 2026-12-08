// src/l6_io/export.asm — Layer 6: Native Dual-Arch OBJ, Binary STL & glTF 2.0 GLB (Y-up PBR) Exporters
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/abi/linux.asm,
//               std/mem.asm, std/os/linux.asm, std/fmt.asm, std/fmt_float.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/fmt.asm" as fmt
import "std/fmt_float.asm" as ff
import "std/ds/bytebuf.asm" as bb

if_arch x86
    bits 64
end

// ---- GLB Constants ----
GLB_MAGIC           = 0x46546C67        // "glTF"
GLB_VERSION         = 2
GLB_CHUNK_JSON      = 0x4E4F534A        // "JSON"
GLB_CHUNK_BIN       = 0x004E4942        // "BIN\0"
GLB_MAX_PARTS       = 64

// Per-part GLB metadata recorded during BIN pass (80 bytes)
struct GlbPartMeta, layout=c
    pos_off:  u32                       // +0   byte offset of POSITION f32[3] in BIN
    pos_len:  u32                       // +4
    nrm_off:  u32                       // +8   byte offset of NORMAL f32[3] in BIN
    nrm_len:  u32                       // +12
    idx_off:  u32                       // +16  byte offset of INDICES u32 in BIN
    idx_len:  u32                       // +20
    v_count:  u32                       // +24  == tri_count * 3
    mat_rgba: u32                       // +28
    min_x:    u64                       // +32  f64 Y-up min
    min_y:    u64                       // +40
    min_z:    u64                       // +48
    max_x:    u64                       // +56  f64 Y-up max
    max_y:    u64                       // +64
    max_z:    u64                       // +72
end
assert GlbPartMeta.SIZE == 80

// ---- Contracts ----

contract export_obj
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract export_stl
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract export_glb
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// Internal helpers
contract _bb_push_f64_short
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract _bb_push_u64_dec
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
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

s_glb_open:     byte "{\"asset\":{\"version\":\"2.0\",\"generator\":\"regigigas\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}],\"nodes\":[{\"mesh\":0}],\"meshes\":[{\"primitives\":["
s_glb_open_end:
s_glb_prim0:    byte "{\"attributes\":{\"POSITION\":"
s_glb_prim0_end:
s_glb_prim1:    byte ",\"NORMAL\":"
s_glb_prim1_end:
s_glb_prim2:    byte "},\"indices\":"
s_glb_prim2_end:
s_glb_prim3:    byte ",\"material\":"
s_glb_prim3_end:
s_glb_mats:     byte "]}],\"materials\":["
s_glb_mats_end:
s_glb_mat0:     byte "{\"pbrMetallicRoughness\":{\"baseColorFactor\":["
s_glb_mat0_end:
s_glb_mat1:     byte ",1],\"metallicFactor\":0,\"roughnessFactor\":0.5}}"
s_glb_mat1_end:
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
s_glb_acc_idx1: byte ",\"componentType\":5125,\"count\":"
s_glb_acc_idx1_end:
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

// ---- Small ByteBuf Formatting Helpers ----

// _bb_push_f64_short(arg0=*ByteBuf, arg1=f64_bits) -> ret0=1 ok / 0 fail
align 4
_bb_push_f64_short:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, locals(fbuf: u8[48]), align 16
            let bbp @ abi.s0
            bbp = a0
            a0 = a1
            addr_stack @a1, frame.fbuf
            a2 = 44
            invoke ff.write_f64_shortest
            if r1 == 0 then
                r0 = 0
            else
                a2 = r0
                a0 = bbp
                addr_stack @a1, frame.fbuf
                invoke bb.push_bytes
            end
        end
        ret
    end

// _bb_push_u64_dec(arg0=*ByteBuf, arg1=val_u64) -> ret0=1 ok / 0 fail
align 4
_bb_push_u64_dec:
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
                invoke bb.push_bytes
            end
        end
        ret
    end

// ---- 1. Wavefront OBJ Exporter ----

// export_obj(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out) -> ret0=REGI_OK / error
align 4
export_obj:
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
                invoke _bb_push_u64_dec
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
                    invoke fm.f64_canon_zero
                    a1 = r0
                    a0 = outb
                    invoke _bb_push_f64_short
                    a0 = outb
                    a1 = 32
                    invoke bb.push_u8

                    t1 = mem64[stack + frame.i]
                    t1 <<= 3
                    a0 = mem64[mp + abi0.EditMesh.verts_y]
                    a0 = mem64[a0 + t1]
                    invoke fm.f64_canon_zero
                    a1 = r0
                    a0 = outb
                    invoke _bb_push_f64_short
                    a0 = outb
                    a1 = 32
                    invoke bb.push_u8

                    t1 = mem64[stack + frame.i]
                    t1 <<= 3
                    a0 = mem64[mp + abi0.EditMesh.verts_z]
                    a0 = mem64[a0 + t1]
                    invoke fm.f64_canon_zero
                    a1 = r0
                    a0 = outb
                    invoke _bb_push_f64_short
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
                    invoke _bb_push_u64_dec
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
                    invoke _bb_push_u64_dec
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
                    invoke _bb_push_u64_dec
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
export_stl:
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
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e1
                    mem64[t0 + fm.Vec3f64.x] = r0
                    addr_stack @a2, frame.v1
                    a0 = mem64[a2 + fm.Vec3f64.y]
                    a1 = mem64[k + fm.Vec3f64.y]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e1
                    mem64[t0 + fm.Vec3f64.y] = r0
                    addr_stack @a2, frame.v1
                    a0 = mem64[a2 + fm.Vec3f64.z]
                    a1 = mem64[k + fm.Vec3f64.z]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e1
                    mem64[t0 + fm.Vec3f64.z] = r0

                    addr_stack @a2, frame.v2
                    a0 = mem64[a2 + fm.Vec3f64.x]
                    a1 = mem64[k + fm.Vec3f64.x]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e2
                    mem64[t0 + fm.Vec3f64.x] = r0
                    addr_stack @a2, frame.v2
                    a0 = mem64[a2 + fm.Vec3f64.y]
                    a1 = mem64[k + fm.Vec3f64.y]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e2
                    mem64[t0 + fm.Vec3f64.y] = r0
                    addr_stack @a2, frame.v2
                    a0 = mem64[a2 + fm.Vec3f64.z]
                    a1 = mem64[k + fm.Vec3f64.z]
                    invoke fm.f64_sub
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
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le
                    a0 = mem64[k + fm.Vec3f64.y]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le
                    a0 = mem64[k + fm.Vec3f64.z]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le

                    addr_stack @k, frame.v0
                    a0 = mem64[k + fm.Vec3f64.x]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le
                    a0 = mem64[k + fm.Vec3f64.y]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le
                    a0 = mem64[k + fm.Vec3f64.z]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le

                    addr_stack @k, frame.v1
                    a0 = mem64[k + fm.Vec3f64.x]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le
                    a0 = mem64[k + fm.Vec3f64.y]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le
                    a0 = mem64[k + fm.Vec3f64.z]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le

                    addr_stack @k, frame.v2
                    a0 = mem64[k + fm.Vec3f64.x]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le
                    a0 = mem64[k + fm.Vec3f64.y]
                    invoke fm.f64_to_f32_bits
                    a1 = r0
                    a0 = outb
                    invoke bb.push_u32_le
                    a0 = mem64[k + fm.Vec3f64.z]
                    invoke fm.f64_to_f32_bits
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

// ---- 3. Native Binary glTF 2.0 (.glb) Y-Up PBR Exporter ----

// export_glb(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out) -> ret0=REGI_OK / error
// Converts Z-up -> glTF Y-up: (x, y, z) -> (x, z, -y), emits flat POSITION + NORMAL + INDICES + PBR materials.
align 4
export_glb:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], bin_bb: u8[32], json_bb: u8[32], scr_base: u64, meta_ptr: u64, mi: u64, ti: u64, vi: u64, px: u64, py: u64, pz: u64), align 16
            let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, k @ abi.s4
            arr = a0
            cnt = a1
            outb = a2

            if cnt == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif cnt >u GLB_MAX_PARTS then
                r0 = abi0.REGI_ERR_CAP
            else
                // Allocate single temporary 2 MiB scratch mmap:
                //   [0 .. 16 KiB):     GlbPartMeta[64] (5,120 B)
                //   [16 KiB .. 144 KiB): JSON chunk ByteBuf (128 KiB)
                //   [144 KiB .. 2 MiB):  BIN chunk ByteBuf (~1.85 MiB)
                movi @a0, 2097152
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    mem64[stack + frame.scr_base] = r0
                    mem64[stack + frame.meta_ptr] = r0

                    a1 = r0
                    addr_stack @a0, frame.json_bb
                    movi @t0, 16384
                    a1 += t0
                    movi @a2, 131072
                    invoke bb.init

                    addr_stack @a0, frame.bin_bb
                    a1 = mem64[stack + frame.scr_base]
                    movi @t0, 147456
                    a1 += t0
                    movi @a2, 1949696
                    invoke bb.init

                    // ==== Pass 1: Build BIN chunk (per part: POSITION f32[3], NORMAL f32[3], INDICES u32) ====
                    t0 = 0
                    mem64[stack + frame.mi] = t0
                    while t0 <u cnt do
                        t1 = t0
                        t1 <<= 3
                        mp = mem64[arr + t1]

                        // Meta pointer = meta_ptr + mi * 80 (80 = 64 + 16)
                        t1 = t0
                        t1 <<= 6
                        a0 = t0
                        a0 <<= 4
                        t1 += a0
                        a0 = mem64[stack + frame.meta_ptr]
                        t1 += a0
                        // Save meta ptr in k while setting defaults
                        k = t1
                        t0 = mem32[mp + abi0.EditMesh.mat_rgba]
                        mem32[k + GlbPartMeta.mat_rgba] = t0:32
                        t0 = mem32[mp + abi0.EditMesh.tri_count]
                        t1 = t0
                        t0 <<= 1
                        t0 += t1
                        mem32[k + GlbPartMeta.v_count] = t0:32
                        movi @t0, fm.F64_POS_INF
                        mem64[k + GlbPartMeta.min_x] = t0
                        mem64[k + GlbPartMeta.min_y] = t0
                        mem64[k + GlbPartMeta.min_z] = t0
                        movi @t0, fm.F64_NEG_INF
                        mem64[k + GlbPartMeta.max_x] = t0
                        mem64[k + GlbPartMeta.max_y] = t0
                        mem64[k + GlbPartMeta.max_z] = t0

                        // Record POSITION offset
                        addr_stack @a0, frame.bin_bb
                        invoke bb.len
                        mem32[k + GlbPartMeta.pos_off] = r0:32

                        // Push POSITION (Y-up: x_g = x, y_g = z, z_g = -y) for each triangle's 3 vertices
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

                                // x_g = x
                                a0 = mem64[mp + abi0.EditMesh.verts_x]
                                a0 = mem64[a0 + a2]
                                invoke fm.f64_canon_zero
                                mem64[stack + frame.px] = r0
                                // y_g = z
                                a0 = mem64[mp + abi0.EditMesh.verts_z]
                                a0 = mem64[a0 + a2]
                                invoke fm.f64_canon_zero
                                mem64[stack + frame.py] = r0
                                // z_g = -y
                                a0 = mem64[mp + abi0.EditMesh.verts_y]
                                a0 = mem64[a0 + a2]
                                invoke fm.f64_neg
                                a0 = r0
                                invoke fm.f64_canon_zero
                                mem64[stack + frame.pz] = r0

                                // Update exact Y-up f64 min/max (rounded via f32 round-trip so bounds match f32 buffer!)
                                a0 = mem64[stack + frame.px]
                                invoke fm.f64_to_f32_bits
                                a1 = r0
                                addr_stack @a0, frame.bin_bb
                                invoke bb.push_u32_le

                                a0 = mem64[stack + frame.py]
                                invoke fm.f64_to_f32_bits
                                a1 = r0
                                addr_stack @a0, frame.bin_bb
                                invoke bb.push_u32_le

                                a0 = mem64[stack + frame.pz]
                                invoke fm.f64_to_f32_bits
                                a1 = r0
                                addr_stack @a0, frame.bin_bb
                                invoke bb.push_u32_le

                                // Update min/max in k
                                a0 = mem64[k + GlbPartMeta.min_x]
                                a1 = mem64[stack + frame.px]
                                invoke fm.f64_min
                                mem64[k + GlbPartMeta.min_x] = r0
                                a0 = mem64[k + GlbPartMeta.max_x]
                                a1 = mem64[stack + frame.px]
                                invoke fm.f64_max
                                mem64[k + GlbPartMeta.max_x] = r0

                                a0 = mem64[k + GlbPartMeta.min_y]
                                a1 = mem64[stack + frame.py]
                                invoke fm.f64_min
                                mem64[k + GlbPartMeta.min_y] = r0
                                a0 = mem64[k + GlbPartMeta.max_y]
                                a1 = mem64[stack + frame.py]
                                invoke fm.f64_max
                                mem64[k + GlbPartMeta.max_y] = r0

                                a0 = mem64[k + GlbPartMeta.min_z]
                                a1 = mem64[stack + frame.pz]
                                invoke fm.f64_min
                                mem64[k + GlbPartMeta.min_z] = r0
                                a0 = mem64[k + GlbPartMeta.max_z]
                                a1 = mem64[stack + frame.pz]
                                invoke fm.f64_max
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

                        // Record NORMAL offset & push flat Y-up face normals (3 copies per tri)
                        addr_stack @a0, frame.bin_bb
                        invoke bb.len
                        mem32[k + GlbPartMeta.nrm_off] = r0:32

                        t0 = 0
                        mem64[stack + frame.ti] = t0
                        t1 = mem32[mp + abi0.EditMesh.tri_count]
                        while t0 <u t1 do
                            t1 = t0
                            t1 <<= 2
                            // Load v0, v1, v2 (Z-up), compute normal, then map normal (nx, nz, -ny)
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
                            invoke fm.f64_sub
                            addr_stack @t0, frame.e1
                            mem64[t0 + fm.Vec3f64.x] = r0
                            addr_stack @a2, frame.v0
                            addr_stack @t1, frame.v1
                            a0 = mem64[t1 + fm.Vec3f64.y]
                            a1 = mem64[a2 + fm.Vec3f64.y]
                            invoke fm.f64_sub
                            addr_stack @t0, frame.e1
                            mem64[t0 + fm.Vec3f64.y] = r0
                            addr_stack @a2, frame.v0
                            addr_stack @t1, frame.v1
                            a0 = mem64[t1 + fm.Vec3f64.z]
                            a1 = mem64[a2 + fm.Vec3f64.z]
                            invoke fm.f64_sub
                            addr_stack @t0, frame.e1
                            mem64[t0 + fm.Vec3f64.z] = r0

                            addr_stack @a2, frame.v0
                            addr_stack @t1, frame.v2
                            a0 = mem64[t1 + fm.Vec3f64.x]
                            a1 = mem64[a2 + fm.Vec3f64.x]
                            invoke fm.f64_sub
                            addr_stack @t0, frame.e2
                            mem64[t0 + fm.Vec3f64.x] = r0
                            addr_stack @a2, frame.v0
                            addr_stack @t1, frame.v2
                            a0 = mem64[t1 + fm.Vec3f64.y]
                            a1 = mem64[a2 + fm.Vec3f64.y]
                            invoke fm.f64_sub
                            addr_stack @t0, frame.e2
                            mem64[t0 + fm.Vec3f64.y] = r0
                            addr_stack @a2, frame.v0
                            addr_stack @t1, frame.v2
                            a0 = mem64[t1 + fm.Vec3f64.z]
                            a1 = mem64[a2 + fm.Vec3f64.z]
                            invoke fm.f64_sub
                            addr_stack @t0, frame.e2
                            mem64[t0 + fm.Vec3f64.z] = r0

                            addr_stack @a0, frame.e1
                            addr_stack @a1, frame.e2
                            addr_stack @a2, frame.nrm
                            invoke fm.vec3_cross
                            addr_stack @a0, frame.nrm
                            addr_stack @a1, frame.nrm
                            invoke fm.vec3_norm

                            // Convert Y-up normal (nx, nz, -ny) to 3 f32 bits in px, py, pz
                            addr_stack @t0, frame.nrm
                            a0 = mem64[t0 + fm.Vec3f64.x]
                            invoke fm.f64_to_f32_bits
                            mem64[stack + frame.px] = r0
                            addr_stack @t0, frame.nrm
                            a0 = mem64[t0 + fm.Vec3f64.z]
                            invoke fm.f64_to_f32_bits
                            mem64[stack + frame.py] = r0
                            addr_stack @t0, frame.nrm
                            a0 = mem64[t0 + fm.Vec3f64.y]
                            invoke fm.f64_neg
                            a0 = r0
                            invoke fm.f64_to_f32_bits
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

                        // Record INDICES offset & push sequential u32 indices 0..v_count-1
                        addr_stack @a0, frame.bin_bb
                        invoke bb.len
                        mem32[k + GlbPartMeta.idx_off] = r0:32

                        t0 = 0
                        mem64[stack + frame.vi] = t0
                        t1 = mem32[k + GlbPartMeta.v_count]
                        while t0 <u t1 do
                            addr_stack @a0, frame.bin_bb
                            a1 = t0
                            invoke bb.push_u32_le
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

                        t0 = mem64[stack + frame.mi]
                        t0 += 1
                        mem64[stack + frame.mi] = t0
                    end

                    // Pad BIN chunk to 4-byte boundary with 0x00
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

                    // ==== Pass 2: Build glTF 2.0 JSON chunk ====
                    addr_stack @a0, frame.json_bb
                    addr @a1, s_glb_open
                    addr @a2, s_glb_open_end
                    a2 -= a1
                    invoke bb.push_bytes

                    // meshes[0].primitives[]
                    t0 = 0
                    mem64[stack + frame.mi] = t0
                    while t0 <u cnt do
                        if t0 >u 0 then
                            addr_stack @a0, frame.json_bb
                            a1 = ','
                            invoke bb.push_u8
                        end
                        // Accessor indices for part m: POS=3*m, NRM=3*m+1, IDX=3*m+2
                        k = mem64[stack + frame.mi]
                        t1 = k
                        k <<= 1
                        k += t1

                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_prim0
                        addr @a2, s_glb_prim0_end
                        a2 -= a1
                        invoke bb.push_bytes
                        addr_stack @a0, frame.json_bb
                        a1 = k
                        invoke _bb_push_u64_dec

                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_prim1
                        addr @a2, s_glb_prim1_end
                        a2 -= a1
                        invoke bb.push_bytes
                        addr_stack @a0, frame.json_bb
                        a1 = k
                        a1 += 1
                        invoke _bb_push_u64_dec

                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_prim2
                        addr @a2, s_glb_prim2_end
                        a2 -= a1
                        invoke bb.push_bytes
                        addr_stack @a0, frame.json_bb
                        a1 = k
                        a1 += 2
                        invoke _bb_push_u64_dec

                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_prim3
                        addr @a2, s_glb_prim3_end
                        a2 -= a1
                        invoke bb.push_bytes
                        addr_stack @a0, frame.json_bb
                        a1 = mem64[stack + frame.mi]
                        invoke _bb_push_u64_dec

                        addr_stack @a0, frame.json_bb
                        a1 = '}'
                        invoke bb.push_u8

                        t0 = mem64[stack + frame.mi]
                        t0 += 1
                        mem64[stack + frame.mi] = t0
                    end

                    // materials[]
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
                        t0 = mem64[stack + frame.mi]
                        t1 = t0
                        t1 <<= 6
                        a0 = t0
                        a0 <<= 4
                        t1 += a0
                        a0 = mem64[stack + frame.meta_ptr]
                        k = t1
                        k += a0

                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_mat0
                        addr @a2, s_glb_mat0_end
                        a2 -= a1
                        invoke bb.push_bytes

                        // R/255, G/255, B/255
                        a0 = mem32[k + GlbPartMeta.mat_rgba]
                        a0 &= 0xFF
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, 0x406FE00000000000        // 255.0
                        invoke fm.f64_div
                        a1 = r0
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_f64_short
                        addr_stack @a0, frame.json_bb
                        a1 = ','
                        invoke bb.push_u8

                        a0 = mem32[k + GlbPartMeta.mat_rgba]
                        a0 >>= 8
                        a0 &= 0xFF
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, 0x406FE00000000000
                        invoke fm.f64_div
                        a1 = r0
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_f64_short
                        addr_stack @a0, frame.json_bb
                        a1 = ','
                        invoke bb.push_u8

                        a0 = mem32[k + GlbPartMeta.mat_rgba]
                        a0 >>= 16
                        a0 &= 0xFF
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, 0x406FE00000000000
                        invoke fm.f64_div
                        a1 = r0
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_f64_short

                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_mat1
                        addr @a2, s_glb_mat1_end
                        a2 -= a1
                        invoke bb.push_bytes

                        t0 = mem64[stack + frame.mi]
                        t0 += 1
                        mem64[stack + frame.mi] = t0
                    end

                    // accessors[] (3 per part: POSITION, NORMAL, INDICES)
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
                        t0 = mem64[stack + frame.mi]
                        t1 = t0
                        t1 <<= 6
                        a0 = t0
                        a0 <<= 4
                        t1 += a0
                        a0 = mem64[stack + frame.meta_ptr]
                        k = t1
                        k += a0

                        // POSITION accessor (bv = 3*mi)
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_pos0
                        addr @a2, s_glb_acc_pos0_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem64[stack + frame.mi]
                        t0 = a1
                        a1 <<= 1
                        a1 += t0
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_pos1
                        addr @a2, s_glb_acc_pos1_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem32[k + GlbPartMeta.v_count]
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_pos2
                        addr @a2, s_glb_acc_pos2_end
                        a2 -= a1
                        invoke bb.push_bytes
                        // min [x, y, z]
                        addr_stack @a0, frame.json_bb
                        a1 = mem64[k + GlbPartMeta.min_x]
                        invoke _bb_push_f64_short
                        addr_stack @a0, frame.json_bb
                        a1 = ','
                        invoke bb.push_u8
                        addr_stack @a0, frame.json_bb
                        a1 = mem64[k + GlbPartMeta.min_y]
                        invoke _bb_push_f64_short
                        addr_stack @a0, frame.json_bb
                        a1 = ','
                        invoke bb.push_u8
                        addr_stack @a0, frame.json_bb
                        a1 = mem64[k + GlbPartMeta.min_z]
                        invoke _bb_push_f64_short
                        // max [x, y, z]
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_pos3
                        addr @a2, s_glb_acc_pos3_end
                        a2 -= a1
                        invoke bb.push_bytes
                        addr_stack @a0, frame.json_bb
                        a1 = mem64[k + GlbPartMeta.max_x]
                        invoke _bb_push_f64_short
                        addr_stack @a0, frame.json_bb
                        a1 = ','
                        invoke bb.push_u8
                        addr_stack @a0, frame.json_bb
                        a1 = mem64[k + GlbPartMeta.max_y]
                        invoke _bb_push_f64_short
                        addr_stack @a0, frame.json_bb
                        a1 = ','
                        invoke bb.push_u8
                        addr_stack @a0, frame.json_bb
                        a1 = mem64[k + GlbPartMeta.max_z]
                        invoke _bb_push_f64_short
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_pos4
                        addr @a2, s_glb_acc_pos4_end
                        a2 -= a1
                        invoke bb.push_bytes

                        // NORMAL accessor (bv = 3*mi + 1)
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_pos0
                        addr @a2, s_glb_acc_pos0_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem64[stack + frame.mi]
                        t0 = a1
                        a1 <<= 1
                        a1 += t0
                        a1 += 1
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_pos1
                        addr @a2, s_glb_acc_pos1_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem32[k + GlbPartMeta.v_count]
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_nrm2
                        addr @a2, s_glb_acc_nrm2_end
                        a2 -= a1
                        invoke bb.push_bytes

                        // INDICES accessor (bv = 3*mi + 2)
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_pos0
                        addr @a2, s_glb_acc_pos0_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem64[stack + frame.mi]
                        t0 = a1
                        a1 <<= 1
                        a1 += t0
                        a1 += 2
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_idx1
                        addr @a2, s_glb_acc_idx1_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem32[k + GlbPartMeta.v_count]
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_acc_idx2
                        addr @a2, s_glb_acc_idx2_end
                        a2 -= a1
                        invoke bb.push_bytes

                        t0 = mem64[stack + frame.mi]
                        t0 += 1
                        mem64[stack + frame.mi] = t0
                    end

                    // bufferViews[] (3 per part)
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
                        t0 = mem64[stack + frame.mi]
                        t1 = t0
                        t1 <<= 6
                        a0 = t0
                        a0 <<= 4
                        t1 += a0
                        a0 = mem64[stack + frame.meta_ptr]
                        k = t1
                        k += a0

                        // POS bv
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_bv0
                        addr @a2, s_glb_bv0_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem32[k + GlbPartMeta.pos_off]
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_bv1
                        addr @a2, s_glb_bv1_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem32[k + GlbPartMeta.pos_len]
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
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
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_bv1
                        addr @a2, s_glb_bv1_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem32[k + GlbPartMeta.nrm_len]
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_bv_arr
                        addr @a2, s_glb_bv_arr_end
                        a2 -= a1
                        invoke bb.push_bytes

                        // IDX bv
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_bv0
                        addr @a2, s_glb_bv0_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem32[k + GlbPartMeta.idx_off]
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
                        addr_stack @a0, frame.json_bb
                        addr @a1, s_glb_bv1
                        addr @a2, s_glb_bv1_end
                        a2 -= a1
                        invoke bb.push_bytes
                        a1 = mem32[k + GlbPartMeta.idx_len]
                        addr_stack @a0, frame.json_bb
                        invoke _bb_push_u64_dec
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
                    invoke _bb_push_u64_dec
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

                    // Release scratch mmap
                    a0 = mem64[stack + frame.scr_base]
                    movi @a1, 2097152
                    invoke linux.munmap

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
