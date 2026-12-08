// src/l6_io/import_glb.asm — Layer 6: Native Pure-Kyogre glTF 2.0 (.glb) Mesh, UV, Skin & PNG Texture Loader
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm,
//               std/{abi/linux,mem,json,gfx/png,os/linux,os/linux_fs}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Extracts POSITION (Y-up -> Z-up), INDICES (u8/u16/u32), TEXCOORD_0 (f32 UVs), JOINTS_0 (u8/u16 x4),
// WEIGHTS_0 (f32 x4), skins[0].inverseBindMatrices (f32 x16 x J), and jailed PNG textures via std/gfx/png.asm!

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/json.asm" as js
import "std/gfx/png.asm" as png
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs

if_arch x86
    bits 64
end

GLB_MAGIC           = 0x46546C67            // "glTF"
GLB_CHUNK_JSON      = 0x4E4F534A            // "JSON"
GLB_CHUNK_BIN       = 0x004E4942            // "BIN\0"
GLB_MAX_TOKS        = 16384                 // 512 KiB token arena
GLB_TOKS_BYTES      = 524288
GLB_MAX_JOINTS      = 256

// ---- Contracts ----

// glb_import_mesh(arg0=*u8 data, arg1=len, arg2=*EditMesh out_mesh) -> ret0=REGI_OK|err
contract glb_import_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3584
    stack_net 0
end

// glb_load_file_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh out_mesh) -> ret0=REGI_OK|err
contract glb_load_file_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

// glb_load_png_tex_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh) -> ret0=REGI_OK|err
contract glb_load_png_tex_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2176
    stack_net 0
end

// glb_load_png_tex_slot_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh, arg4=mat_slot_0_to_3) -> ret0=REGI_OK|err
contract glb_load_png_tex_slot_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

// Internal helper: _glb_acc_buf(arg0=*JsonDoc, arg1=bvs_t, arg2=acc_tok, arg3=def_stride, arg4=*u64 out_off_stride_comp_3) -> ret0=count|0
contract _glb_acc_buf
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

region rodata

s_k_meshes:        byte "meshes", 0
s_k_primitives:    byte "primitives", 0
s_k_attributes:    byte "attributes", 0
s_k_position:      byte "POSITION", 0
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
s_k_bufferView:    byte "bufferView", 0
s_k_byteOffset:    byte "byteOffset", 0
s_k_byteStride:    byte "byteStride", 0
s_k_count:         byte "count", 0
s_k_componentType: byte "componentType", 0
s_k_material:      byte "material", 0

end

region text

// ---- Helper: Resolve Accessor -> (byte_offset, byte_stride, component_type) & return count ----
align 4
_glb_acc_buf:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(outp: u64, def_s: u64, cnt: u64, off: u64, strd: u64, cmp_t: u64), align 16
            let docp @ abi.s0, bvs_t @ abi.s1, acc_t @ abi.s2, bv_t @ abi.s3
            docp = a0
            bvs_t = a1
            acc_t = a2
            mem64[stack + frame.def_s] = a3
            mem64[stack + frame.outp] = a4
            t0 = 0
            mem64[stack + frame.cnt] = t0
            mem64[stack + frame.off] = t0
            mem64[stack + frame.cmp_t] = t0
            mem64[stack + frame.strd] = a3

            if acc_t >=s 0 then
                a0 = docp
                a1 = acc_t
                addr @a2, s_k_count
                invoke js.json_obj_get
                if r0 >=s 0 then
                    a1 = r0
                    a0 = docp
                    invoke js.json_as_u32
                    if r0 ~= 0 then
                        mem64[stack + frame.cnt] = r1
                    end
                end

                a0 = docp
                a1 = acc_t
                addr @a2, s_k_componentType
                invoke js.json_obj_get
                if r0 >=s 0 then
                    a1 = r0
                    a0 = docp
                    invoke js.json_as_u32
                    if r0 ~= 0 then
                        mem64[stack + frame.cmp_t] = r1
                    end
                end

                a0 = docp
                a1 = acc_t
                addr @a2, s_k_bufferView
                invoke js.json_obj_get
                if r0 >=s 0 then
                    a1 = r0
                    a0 = docp
                    invoke js.json_as_u32
                    if r0 ~= 0 then
                        a2 = r1
                        a0 = docp
                        a1 = bvs_t
                        invoke js.json_arr_get
                        bv_t = r0

                        if bv_t >=s 0 then
                            a0 = docp
                            a1 = bv_t
                            addr @a2, s_k_byteOffset
                            invoke js.json_obj_get
                            if r0 >=s 0 then
                                a1 = r0
                                a0 = docp
                                invoke js.json_as_u32
                                if r0 ~= 0 then
                                    mem64[stack + frame.off] = r1
                                end
                            end

                            a0 = docp
                            a1 = bv_t
                            addr @a2, s_k_byteStride
                            invoke js.json_obj_get
                            if r0 >=s 0 then
                                a1 = r0
                                a0 = docp
                                invoke js.json_as_u32
                                if r0 ~= 0 then
                                    t0 = mem64[stack + frame.def_s]
                                    if r1 >=u t0 then
                                        mem64[stack + frame.strd] = r1
                                    end
                                end
                            end
                        end
                    end
                end

                a0 = docp
                a1 = acc_t
                addr @a2, s_k_byteOffset
                invoke js.json_obj_get
                if r0 >=s 0 then
                    a1 = r0
                    a0 = docp
                    invoke js.json_as_u32
                    if r0 ~= 0 then
                        t0 = mem64[stack + frame.off]
                        t0 += r1
                        mem64[stack + frame.off] = t0
                    end
                end
            end

            a0 = mem64[stack + frame.outp]
            t0 = mem64[stack + frame.off]
            mem64[a0 + 0] = t0
            t0 = mem64[stack + frame.strd]
            mem64[a0 + 8] = t0
            t0 = mem64[stack + frame.cmp_t]
            mem64[a0 + 16] = t0
            r0 = mem64[stack + frame.cnt]
        end
        ret
    end

// ---- 1. glTF 2.0 .glb Binary Mesh + UV + Skin Importer ----
align 4
glb_import_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(doc: u8[32], abuf: u64[3], d_p: u64, d_len: u64, j_p: u64, j_len: u64, bin_p: u64, bin_len: u64, tok_p: u64, meshes_t: i64, accs_t: i64, bvs_t: i64, nodes_t: i64, sjoints_t: i64, m_tok: i64, pr_tok: i64, attr_t: i64, pos_acc: i64, uv_acc: i64, jnt_acc: i64, wgt_acc: i64, idx_acc: i64, vcnt: u64, icnt: u64, tot_v: u64, tot_t: u64, base_v: u64, vi: u64, i0: u64, i1: u64, i2: u64, vx: u64, vy: u64, vz: u64, ex_p: u64, jcnt: u64, ibm_acc: i64, prim_mat: u64, res: i64), align 16
            let mp @ abi.s0, docp @ abi.s1, cur @ abi.s2, pass @ abi.s3
            mem64[stack + frame.d_p] = a0
            mem64[stack + frame.d_len] = a1
            mp = a2
            addr_stack @docp, frame.doc
            t0 = abi0.REGI_ERR_INVAL
            mem64[stack + frame.res] = t0
            t0 = 0
            mem64[stack + frame.ex_p] = t0
            mem64[stack + frame.jcnt] = t0
            t0 = -1
            mem64[stack + frame.ibm_acc] = t0
            mem64[stack + frame.nodes_t] = t0
            mem64[stack + frame.sjoints_t] = t0

            if a1 >=u 28 then
                t0 = mem32[a0 + 0]
                movi @t1, GLB_MAGIC
                if t0 == t1 then
                    t0 = mem32[a0 + 4]
                    if t0 == 2 then
                        t0 = mem32[a0 + 12]
                        t1 = mem32[a0 + 16]
                        movi @a3, GLB_CHUNK_JSON
                        if t1 == a3 then
                            a4 = 20
                            a4 += t0
                            if a4 <=u a1 then
                                mem64[stack + frame.j_len] = t0
                                t1 = a0
                                t1 += 20
                                mem64[stack + frame.j_p] = t1

                                a3 = a4
                                a3 += 8
                                if a3 <=u a1 then
                                    t1 = a0
                                    t1 += a4
                                    a2 = mem32[t1 + 4]
                                    movi @cur, GLB_CHUNK_BIN
                                    if a2 == cur then
                                        t0 = mem32[t1 + 0]
                                        a2 = a3
                                        a2 += t0
                                        if a2 <=u a1 then
                                            mem64[stack + frame.bin_len] = t0
                                            t1 += 8
                                            mem64[stack + frame.bin_p] = t1

                                            movi @a0, GLB_TOKS_BYTES
                                            a1 = sys.PROT_READ | sys.PROT_WRITE
                                            invoke linux.mmap_anon
                                            if r0 >=s 0 then
                                                mem64[stack + frame.tok_p] = r0

                                                a2 = r0
                                                a0 = mem64[stack + frame.j_p]
                                                a1 = mem64[stack + frame.j_len]
                                                movi @a3, GLB_MAX_TOKS
                                                a4 = docp
                                                invoke js.json_parse
                                                if r0 ~= 0 then
                                                    a0 = docp
                                                    a1 = 0
                                                    addr @a2, s_k_meshes
                                                    invoke js.json_obj_get
                                                    mem64[stack + frame.meshes_t] = r0
                                                    a0 = docp
                                                    a1 = 0
                                                    addr @a2, s_k_accessors
                                                    invoke js.json_obj_get
                                                    mem64[stack + frame.accs_t] = r0
                                                    a0 = docp
                                                    a1 = 0
                                                    addr @a2, s_k_bufferViews
                                                    invoke js.json_obj_get
                                                    mem64[stack + frame.bvs_t] = r0

                                                    // Optional nodes + skins[0].joints & inverseBindMatrices
                                                    a0 = docp
                                                    a1 = 0
                                                    addr @a2, s_k_nodes
                                                    invoke js.json_obj_get
                                                    mem64[stack + frame.nodes_t] = r0

                                                    a0 = docp
                                                    a1 = 0
                                                    addr @a2, s_k_skins
                                                    invoke js.json_obj_get
                                                    if r0 >=s 0 then
                                                        a1 = r0
                                                        a0 = docp
                                                        a2 = 0
                                                        invoke js.json_arr_get
                                                        if r0 >=s 0 then
                                                            mem64[stack + frame.m_tok] = r0
                                                            a1 = r0
                                                            a0 = docp
                                                            addr @a2, s_k_joints
                                                            invoke js.json_obj_get
                                                            mem64[stack + frame.sjoints_t] = r0

                                                            a0 = docp
                                                            a1 = mem64[stack + frame.m_tok]
                                                            addr @a2, s_k_ibms
                                                            invoke js.json_obj_get
                                                            if r0 >=s 0 then
                                                                a1 = r0
                                                                a0 = docp
                                                                invoke js.json_as_u32
                                                                if r0 ~= 0 then
                                                                    a2 = r1
                                                                    a0 = docp
                                                                    a1 = mem64[stack + frame.accs_t]
                                                                    invoke js.json_arr_get
                                                                    mem64[stack + frame.ibm_acc] = r0
                                                                    a2 = r0
                                                                    a0 = docp
                                                                    a1 = mem64[stack + frame.bvs_t]
                                                                    a3 = 64
                                                                    addr_stack @a4, frame.abuf
                                                                    invoke _glb_acc_buf
                                                                    if r0 >u GLB_MAX_JOINTS then
                                                                        r0 = GLB_MAX_JOINTS
                                                                    end
                                                                    mem64[stack + frame.jcnt] = r0
                                                                end
                                                            end
                                                        end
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
                                                                invoke em.mesh_init
                                                                if r0 ~= 0 then
                                                                    mem64[stack + frame.res] = r0
                                                                    break
                                                                end

                                                                // Allocate single mmap for MeshExtra(256) + UVs + RestXYZ + Joints + Weights + IBMs(16K) + bone_names(8K) + world_mats(32K) + joint_map(1K)!
                                                                a0 = mem64[stack + frame.tot_v]
                                                                a1 = 48
                                                                a0 *= a1
                                                                movi @a1, 65536
                                                                a0 += a1
                                                                a0 += 4095
                                                                movi @a1, 0xFFFFFFFFFFFFF000
                                                                a0 &= a1
                                                                mem64[stack + frame.i0] = a0
                                                                a1 = sys.PROT_READ | sys.PROT_WRITE
                                                                invoke linux.mmap_anon
                                                                if r0 >=s 0 then
                                                                    mem64[stack + frame.ex_p] = r0
                                                                    cur = r0
                                                                    mem64[cur + abi0.MeshExtra.skin_map_p] = cur
                                                                    t0 = mem64[stack + frame.i0]
                                                                    mem64[cur + abi0.MeshExtra.skin_map_sz] = t0
                                                                    t0 = mem64[stack + frame.tot_v]
                                                                    mem32[cur + abi0.MeshExtra.vert_count] = t0:32
                                                                    t1 = mem64[stack + frame.jcnt]
                                                                    mem32[cur + abi0.MeshExtra.joint_count] = t1:32
                                                                    t1 = -1
                                                                    mem32[cur + abi0.MeshExtra.attach_bone_idx] = t1:32

                                                                    // Sub-slice pointers inside cur (MeshExtra is 192 B -> start arrays at +256!):
                                                                    a0 = cur
                                                                    a0 += 256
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

                                                                    // Attach MeshExtra to EditMesh!
                                                                    mem64[mp + abi0.EditMesh.name_off] = cur
                                                                    t0 = mem32[mp + abi0.EditMesh.flags]
                                                                    t0 |= abi0.MESH_FLAG_HAS_EXTRA
                                                                    mem32[mp + abi0.EditMesh.flags] = t0:32

                                                                    // Copy IBMs & extract glTF joint bone names from nodes[skins[0].joints[j]].name!
                                                                    t0 = mem64[stack + frame.jcnt]
                                                                    if t0 >u 0 then
                                                                        a0 = docp
                                                                        a1 = mem64[stack + frame.bvs_t]
                                                                        a2 = mem64[stack + frame.ibm_acc]
                                                                        a3 = 64
                                                                        addr_stack @a4, frame.abuf
                                                                        invoke _glb_acc_buf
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
                                                                                    invoke js.json_arr_get
                                                                                    if r0 >=s 0 then
                                                                                        a1 = r0
                                                                                        a0 = docp
                                                                                        invoke js.json_as_u32
                                                                                        if r0 ~= 0 then
                                                                                            a2 = r1
                                                                                            a0 = docp
                                                                                            a1 = mem64[stack + frame.nodes_t]
                                                                                            invoke js.json_arr_get
                                                                                            if r0 >=s 0 then
                                                                                                a1 = r0
                                                                                                a0 = docp
                                                                                                addr @a2, s_k_name
                                                                                                invoke js.json_obj_get
                                                                                                if r0 >=s 0 then
                                                                                                    a1 = r0
                                                                                                    a0 = docp
                                                                                                    t0 = mem64[stack + frame.vi]
                                                                                                    t0 <<= 5
                                                                                                    a2 = mem64[cur + abi0.MeshExtra.bone_names]
                                                                                                    a2 += t0
                                                                                                    a3 = 31
                                                                                                    invoke js.json_unescape_str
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

                                                            a0 = docp
                                                            a1 = mem64[stack + frame.meshes_t]
                                                            invoke js.json_first_child
                                                            mem64[stack + frame.m_tok] = r0

                                                            t0 = mem64[stack + frame.m_tok]
                                                            while t0 >=s 0 do
                                                                a0 = docp
                                                                a1 = t0
                                                                addr @a2, s_k_primitives
                                                                invoke js.json_obj_get
                                                                if r0 >=s 0 then
                                                                    a1 = r0
                                                                    a0 = docp
                                                                    invoke js.json_first_child
                                                                    mem64[stack + frame.pr_tok] = r0

                                                                    t0 = mem64[stack + frame.pr_tok]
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
                                                                        invoke js.json_obj_get
                                                                        mem64[stack + frame.attr_t] = r0
                                                                        if r0 >=s 0 then
                                                                            // POSITION
                                                                            a1 = r0
                                                                            a0 = docp
                                                                            addr @a2, s_k_position
                                                                            invoke js.json_obj_get
                                                                            if r0 >=s 0 then
                                                                                a1 = r0
                                                                                a0 = docp
                                                                                invoke js.json_as_u32
                                                                                if r0 ~= 0 then
                                                                                    a2 = r1
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.accs_t]
                                                                                    invoke js.json_arr_get
                                                                                    mem64[stack + frame.pos_acc] = r0
                                                                                end
                                                                            end
                                                                            // TEXCOORD_0
                                                                            a0 = docp
                                                                            a1 = mem64[stack + frame.attr_t]
                                                                            addr @a2, s_k_texcoord0
                                                                            invoke js.json_obj_get
                                                                            if r0 >=s 0 then
                                                                                a1 = r0
                                                                                a0 = docp
                                                                                invoke js.json_as_u32
                                                                                if r0 ~= 0 then
                                                                                    a2 = r1
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.accs_t]
                                                                                    invoke js.json_arr_get
                                                                                    mem64[stack + frame.uv_acc] = r0
                                                                                end
                                                                            end
                                                                            // JOINTS_0
                                                                            a0 = docp
                                                                            a1 = mem64[stack + frame.attr_t]
                                                                            addr @a2, s_k_joints0
                                                                            invoke js.json_obj_get
                                                                            if r0 >=s 0 then
                                                                                a1 = r0
                                                                                a0 = docp
                                                                                invoke js.json_as_u32
                                                                                if r0 ~= 0 then
                                                                                    a2 = r1
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.accs_t]
                                                                                    invoke js.json_arr_get
                                                                                    mem64[stack + frame.jnt_acc] = r0
                                                                                end
                                                                            end
                                                                            // WEIGHTS_0
                                                                            a0 = docp
                                                                            a1 = mem64[stack + frame.attr_t]
                                                                            addr @a2, s_k_weights0
                                                                            invoke js.json_obj_get
                                                                            if r0 >=s 0 then
                                                                                a1 = r0
                                                                                a0 = docp
                                                                                invoke js.json_as_u32
                                                                                if r0 ~= 0 then
                                                                                    a2 = r1
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.accs_t]
                                                                                    invoke js.json_arr_get
                                                                                    mem64[stack + frame.wgt_acc] = r0
                                                                                end
                                                                            end
                                                                        end

                                                                        // material index (0..N-1, default 0) -> stored in EditMesh.tri_tags
                                                                        t1 = 0
                                                                        mem64[stack + frame.prim_mat] = t1
                                                                        a0 = docp
                                                                        a1 = mem64[stack + frame.pr_tok]
                                                                        addr @a2, s_k_material
                                                                        invoke js.json_obj_get
                                                                        if r0 >=s 0 then
                                                                            a1 = r0
                                                                            a0 = docp
                                                                            invoke js.json_as_u32
                                                                            if r0 ~= 0 then
                                                                                mem64[stack + frame.prim_mat] = r1
                                                                            end
                                                                        end

                                                                        // indices
                                                                        a0 = docp
                                                                        a1 = mem64[stack + frame.pr_tok]
                                                                        addr @a2, s_k_indices
                                                                        invoke js.json_obj_get
                                                                        if r0 >=s 0 then
                                                                            a1 = r0
                                                                            a0 = docp
                                                                            invoke js.json_as_u32
                                                                            if r0 ~= 0 then
                                                                                a2 = r1
                                                                                a0 = docp
                                                                                a1 = mem64[stack + frame.accs_t]
                                                                                invoke js.json_arr_get
                                                                                mem64[stack + frame.idx_acc] = r0
                                                                            end
                                                                        end

                                                                        t0 = mem64[stack + frame.pos_acc]
                                                                        if t0 >=s 0 then
                                                                            a0 = docp
                                                                            a1 = mem64[stack + frame.bvs_t]
                                                                            a2 = t0
                                                                            a3 = 12
                                                                            addr_stack @a4, frame.abuf
                                                                            invoke _glb_acc_buf
                                                                            mem64[stack + frame.vcnt] = r0

                                                                            t1 = mem64[stack + frame.idx_acc]
                                                                            if t1 >=s 0 then
                                                                                a0 = docp
                                                                                a1 = t1
                                                                                addr @a2, s_k_count
                                                                                invoke js.json_obj_get
                                                                                if r0 >=s 0 then
                                                                                    a1 = r0
                                                                                    a0 = docp
                                                                                    invoke js.json_as_u32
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
                                                                                t0 = mem32[mp + abi0.EditMesh.vert_count]
                                                                                mem64[stack + frame.base_v] = t0

                                                                                // 1. Read POSITION + store rest_xyz (glTF Y-up) & EditMesh verts (Z-up)
                                                                                a0 = docp
                                                                                a1 = mem64[stack + frame.bvs_t]
                                                                                a2 = mem64[stack + frame.pos_acc]
                                                                                a3 = 12
                                                                                addr_stack @a4, frame.abuf
                                                                                invoke _glb_acc_buf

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

                                                                                    // Save raw f32[3] rest_xyz for skeletal animation!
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
                                                                                    invoke fm.f32_to_f64_bits
                                                                                    mem64[stack + frame.vx] = r0
                                                                                    a0 = mem32[cur + 8]
                                                                                    invoke fm.f32_to_f64_bits
                                                                                    a0 = r0
                                                                                    invoke fm.f64_neg
                                                                                    mem64[stack + frame.vy] = r0
                                                                                    a0 = mem32[cur + 4]
                                                                                    invoke fm.f32_to_f64_bits
                                                                                    mem64[stack + frame.vz] = r0

                                                                                    a0 = mp
                                                                                    a1 = mem64[stack + frame.vx]
                                                                                    a2 = mem64[stack + frame.vy]
                                                                                    a3 = mem64[stack + frame.vz]
                                                                                    invoke em.mesh_add_vert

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
                                                                                        a1 = mem64[stack + frame.bvs_t]
                                                                                        a2 = t0
                                                                                        a3 = 8
                                                                                        addr_stack @a4, frame.abuf
                                                                                        invoke _glb_acc_buf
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

                                                                                    // 3. Read JOINTS_0 (u16[4] or u8[4]) into MeshExtra.joints!
                                                                                    t0 = mem64[stack + frame.jnt_acc]
                                                                                    if t0 >=s 0 then
                                                                                        a0 = docp
                                                                                        a1 = mem64[stack + frame.bvs_t]
                                                                                        a2 = t0
                                                                                        a3 = 0
                                                                                        addr_stack @a4, frame.abuf
                                                                                        invoke _glb_acc_buf
                                                                                        addr_stack @a2, frame.abuf
                                                                                        a0 = mem64[a2 + 16]         // comp_t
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
                                                                                        a1 = mem64[stack + frame.bvs_t]
                                                                                        a2 = t0
                                                                                        a3 = 16
                                                                                        addr_stack @a4, frame.abuf
                                                                                        invoke _glb_acc_buf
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
                                                                                t0 = mem64[stack + frame.idx_acc]
                                                                                if t0 >=s 0 then
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.bvs_t]
                                                                                    a2 = t0
                                                                                    a3 = 2
                                                                                    addr_stack @a4, frame.abuf
                                                                                    invoke _glb_acc_buf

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
                                                                                        a0 = mem64[a2 + 16]         // comp_t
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
                                                                                                    a0 = mp
                                                                                                    a4 = mem64[stack + frame.prim_mat]
                                                                                                    invoke em.mesh_add_tri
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
                                                                                        a0 = mp
                                                                                        a4 = mem64[stack + frame.prim_mat]
                                                                                        invoke em.mesh_add_tri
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
                                                                        invoke js.json_next
                                                                        mem64[stack + frame.pr_tok] = r0
                                                                        t0 = r0
                                                                    end
                                                                end

                                                                a0 = docp
                                                                a1 = mem64[stack + frame.m_tok]
                                                                invoke js.json_next
                                                                mem64[stack + frame.m_tok] = r0
                                                                t0 = r0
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
                                                                a1 = mem64[a0 + abi0.MeshExtra.skin_map_sz]
                                                                if a1 ~= 0 then
                                                                    invoke linux.munmap
                                                                end
                                                                t0 = 0
                                                                mem64[stack + frame.ex_p] = t0
                                                            end
                                                            a0 = mp
                                                            invoke em.mesh_free
                                                        end
                                                    end
                                                    end
                                                    end
                                                end

                                                a0 = mem64[stack + frame.tok_p]
                                                movi @a1, GLB_TOKS_BYTES
                                                invoke linux.munmap
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end

            r0 = mem64[stack + frame.res]
        end
        ret
    end

// ---- 2. Jailed Read-Only .glb Loader ----
align 4
glb_load_file_jailed:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(path_z: u8[264], oh: u8[24], st: u8[144], fd: i64, fsz: u64, m_p: u64, m_sz: u64, nread: u64), align 16
            let rfd @ abi.s0, mp @ abi.s1, res @ abi.s2
            rfd = a0
            mp = a3
            res = abi0.REGI_ERR_IO

            if a2 >u 0 then
                if a2 <u 255 then
                    mem64[stack + frame.fsz] = a2
                    addr_stack @a0, frame.path_z
                    invoke mem.copy
                    t0 = mem64[stack + frame.fsz]
                    addr_stack @a0, frame.path_z
                    t1 = 0
                    mem8[a0 + t0] = t1

                    addr_stack @a0, frame.oh
                    a1 = 24
                    invoke mem.zero
                    addr_stack @a0, frame.oh
                    t0 = sys.O_RDONLY
                    mem64[a0 + sys.OpenHow.flags] = t0
                    t0 = sys.RESOLVE_BENEATH | sys.RESOLVE_NO_MAGICLINKS | sys.RESOLVE_NO_SYMLINKS
                    mem64[a0 + sys.OpenHow.resolve] = t0

                    a0 = rfd
                    addr_stack @a1, frame.path_z
                    addr_stack @a2, frame.oh
                    a3 = 24
                    invoke linux_fs.openat2
                    if r0 >=s 0 then
                        mem64[stack + frame.fd] = r0
                        a0 = r0
                        addr_stack @a1, frame.st
                        invoke linux.fstat
                        if r0 == 0 then
                            addr_stack @t0, frame.st
                            a0 = mem64[t0 + 48]
                            if a0 >=u 28 then
                                movi @t1, 16777216
                                if a0 <=u t1 then
                                    mem64[stack + frame.fsz] = a0
                                    a0 += 4095
                                    movi @t1, 0xFFFFFFFFFFFFF000
                                    a0 &= t1
                                    mem64[stack + frame.m_sz] = a0
                                    a1 = sys.PROT_READ | sys.PROT_WRITE
                                    invoke linux.mmap_anon
                                    if r0 >=s 0 then
                                        mem64[stack + frame.m_p] = r0
                                        t0 = 0
                                        mem64[stack + frame.nread] = t0
                                        t1 = mem64[stack + frame.fsz]
                                        while t0 <u t1 do
                                            a0 = mem64[stack + frame.fd]
                                            a1 = mem64[stack + frame.m_p]
                                            a1 += t0
                                            a2 = t1
                                            a2 -= t0
                                            invoke linux.read
                                            if r0 <=s 0 then
                                                break
                                            end
                                            t0 = mem64[stack + frame.nread]
                                            t0 += r0
                                            mem64[stack + frame.nread] = t0
                                            t1 = mem64[stack + frame.fsz]
                                        end

                                        a0 = mem64[stack + frame.m_p]
                                        a1 = mem64[stack + frame.nread]
                                        a2 = mp
                                        invoke glb_import_mesh
                                        res = r0

                                        a0 = mem64[stack + frame.m_p]
                                        a1 = mem64[stack + frame.m_sz]
                                        invoke linux.munmap
                                    end
                                end
                            end
                        end
                        a0 = mem64[stack + frame.fd]
                        invoke linux.close
                    end
                end
            end
            r0 = res
        end
        ret
    end

// ---- 3. Jailed Read-Only Multi-Material PNG Texture Loader (Slots 0..3) via std/gfx/png.asm! ----
align 4
glb_load_png_tex_jailed:
    do
        let a4 @ abi.arg4
        frame save abi.lr, align 16
            a4 = 0
            invoke glb_load_png_tex_slot_jailed
        end
        ret
    end

align 4
glb_load_png_tex_slot_jailed:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(path_z: u8[264], oh: u8[24], st: u8[144], pinfo: u8[16], pscr: u8[16], fd: i64, fsz: u64, m_p: u64, m_sz: u64, nread: u64, scr_p: u64, tex_p: u64, tex_sz: u64, slot: u64), align 16
            let rfd @ abi.s0, mp @ abi.s1, res @ abi.s2
            rfd = a0
            mp = a3
            mem64[stack + frame.slot] = a4
            res = abi0.REGI_ERR_IO

            // Ensure mesh has MeshExtra attached
            t0 = mem32[mp + abi0.EditMesh.flags]
            t0 &= abi0.MESH_FLAG_HAS_EXTRA
            if t0 ~= 0 then
                if a2 >u 0 then
                    if a2 <u 255 then
                        mem64[stack + frame.fsz] = a2
                        addr_stack @a0, frame.path_z
                        invoke mem.copy
                        t0 = mem64[stack + frame.fsz]
                        addr_stack @a0, frame.path_z
                        t1 = 0
                        mem8[a0 + t0] = t1

                        addr_stack @a0, frame.oh
                        a1 = 24
                        invoke mem.zero
                        addr_stack @a0, frame.oh
                        t0 = sys.O_RDONLY
                        mem64[a0 + sys.OpenHow.flags] = t0
                        t0 = sys.RESOLVE_BENEATH | sys.RESOLVE_NO_MAGICLINKS | sys.RESOLVE_NO_SYMLINKS
                        mem64[a0 + sys.OpenHow.resolve] = t0

                        a0 = rfd
                        addr_stack @a1, frame.path_z
                        addr_stack @a2, frame.oh
                        a3 = 24
                        invoke linux_fs.openat2
                        if r0 >=s 0 then
                            mem64[stack + frame.fd] = r0
                            a0 = r0
                            addr_stack @a1, frame.st
                            invoke linux.fstat
                            if r0 == 0 then
                                addr_stack @t0, frame.st
                                a0 = mem64[t0 + 48]
                                if a0 >=u 32 then
                                    movi @t1, 8388608       // 8 MiB PNG cap
                                    if a0 <=u t1 then
                                        mem64[stack + frame.fsz] = a0
                                        a0 += 4095
                                        movi @t1, 0xFFFFFFFFFFFFF000
                                        a0 &= t1
                                        mem64[stack + frame.m_sz] = a0
                                        a1 = sys.PROT_READ | sys.PROT_WRITE
                                        invoke linux.mmap_anon
                                        if r0 >=s 0 then
                                            mem64[stack + frame.m_p] = r0
                                            t0 = 0
                                            mem64[stack + frame.nread] = t0
                                            t1 = mem64[stack + frame.fsz]
                                            while t0 <u t1 do
                                                a0 = mem64[stack + frame.fd]
                                                a1 = mem64[stack + frame.m_p]
                                                a1 += t0
                                                a2 = t1
                                                a2 -= t0
                                                invoke linux.read
                                                if r0 <=s 0 then
                                                    break
                                                end
                                                t0 = mem64[stack + frame.nread]
                                                t0 += r0
                                                mem64[stack + frame.nread] = t0
                                                t1 = mem64[stack + frame.fsz]
                                            end

                                            // Compute exact page-aligned RGBA buffer size from PNG IHDR (w, h at +16..23), capped at 16 MiB
                                            t0 = 0
                                            mem64[stack + frame.tex_sz] = t0
                                            a0 = mem64[stack + frame.nread]
                                            if a0 >=u 24 then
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
                                            end

                                            t0 = mem64[stack + frame.tex_sz]
                                            if t0 >u 0 then
                                            // Allocate 4 MiB PNG decode scratch + exact-sized RGBA texture buffer
                                            movi @a0, 4194304
                                            a1 = sys.PROT_READ | sys.PROT_WRITE
                                            invoke linux.mmap_anon
                                            if r0 >=s 0 then
                                                mem64[stack + frame.scr_p] = r0
                                                a0 = mem64[stack + frame.tex_sz]
                                                a1 = sys.PROT_READ | sys.PROT_WRITE
                                                invoke linux.mmap_anon
                                                if r0 >=s 0 then
                                                    mem64[stack + frame.tex_p] = r0
                                                    addr_stack @t0, frame.pscr
                                                    t1 = mem64[stack + frame.scr_p]
                                                    mem64[t0 + png.PngScratch.buf] = t1
                                                    movi @t1, 4194304
                                                    mem64[t0 + png.PngScratch.cap] = t1

                                                    a0 = mem64[stack + frame.m_p]
                                                    a1 = mem64[stack + frame.nread]
                                                    a2 = mem64[stack + frame.tex_p]
                                                    a3 = mem64[stack + frame.tex_sz]
                                                    addr_stack @a4, frame.pinfo
                                                    addr_stack @a5, frame.pscr
                                                    invoke png.decode
                                                    if r0 ~= 0 then
                                                        t0 = mem64[mp + abi0.EditMesh.name_off]
                                                        a1 = mem64[stack + frame.slot]
                                                        if a1 == 0 then
                                                            a0 = mem64[t0 + abi0.MeshExtra.tex_rgba]
                                                            a1 = mem64[t0 + abi0.MeshExtra.tex_map_sz]
                                                            if a0 ~= 0 then
                                                                if a1 ~= 0 then
                                                                    invoke linux.munmap
                                                                end
                                                            end
                                                            t0 = mem64[mp + abi0.EditMesh.name_off]
                                                            t1 = mem64[stack + frame.tex_p]
                                                            mem64[t0 + abi0.MeshExtra.tex_rgba] = t1
                                                            addr_stack @a0, frame.pinfo
                                                            t1 = mem32[a0 + png.PngInfo.width]
                                                            mem32[t0 + abi0.MeshExtra.tex_w] = t1:32
                                                            t1 = mem32[a0 + png.PngInfo.height]
                                                            mem32[t0 + abi0.MeshExtra.tex_h] = t1:32
                                                            t1 = mem64[stack + frame.tex_sz]
                                                            mem64[t0 + abi0.MeshExtra.tex_map_sz] = t1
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
                                                                    invoke linux.munmap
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
                                                            t1 = mem32[a0 + png.PngInfo.width]
                                                            mem32[t0 + 8] = t1:32
                                                            t1 = mem32[a0 + png.PngInfo.height]
                                                            mem32[t0 + 12] = t1:32
                                                            t1 = mem64[stack + frame.tex_sz]
                                                            mem64[t0 + 16] = t1
                                                            res = abi0.REGI_OK
                                                        else
                                                            a0 = mem64[stack + frame.tex_p]
                                                            a1 = mem64[stack + frame.tex_sz]
                                                            invoke linux.munmap
                                                        end
                                                    else
                                                        a0 = mem64[stack + frame.tex_p]
                                                        a1 = mem64[stack + frame.tex_sz]
                                                        invoke linux.munmap
                                                    end
                                                end
                                                a0 = mem64[stack + frame.scr_p]
                                                movi @a1, 4194304
                                                invoke linux.munmap
                                            end
                                            end

                                            a0 = mem64[stack + frame.m_p]
                                            a1 = mem64[stack + frame.m_sz]
                                            invoke linux.munmap
                                        end
                                    end
                                end
                            end
                            a0 = mem64[stack + frame.fd]
                            invoke linux.close
                        end
                    end
                end
            end
            r0 = res
        end
        ret
    end

end
