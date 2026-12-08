// src/l6_io/import_glb.asm — Layer 6: Native Pure-Kyogre glTF 2.0 (.glb) Binary Mesh Importer
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, std/{abi/linux,mem,json,os/linux}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Parses real-world glTF 2.0 .glb binary files (including multi-mesh, multi-primitive,
// u8/u16/u32 indices, non-indexed geometry, custom byteStride, and Y-up -> Z-up axis conversion)
// directly into an exact f64 EditMesh with zero libc and strict buffer bounds checks.

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/json.asm" as js
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs

if_arch x86
    bits 64
end

GLB_MAGIC           = 0x46546C67            // "glTF"
GLB_CHUNK_JSON      = 0x4E4F534A            // "JSON"
GLB_CHUNK_BIN       = 0x004E4942            // "BIN\0"
GLB_MAX_TOKS        = 16384                 // 512 KiB token arena (handles large skinned GLBs!)
GLB_TOKS_BYTES      = 524288

// ---- Contracts ----

// glb_import_mesh(arg0=*u8 data, arg1=len, arg2=*EditMesh out_mesh) -> ret0=REGI_OK|err
contract glb_import_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3072
    stack_net 0
end

// glb_load_file_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh out_mesh) -> ret0=REGI_OK|err
contract glb_load_file_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3840
    stack_net 0
end

region rodata

s_k_meshes:        byte "meshes", 0
s_k_primitives:    byte "primitives", 0
s_k_attributes:    byte "attributes", 0
s_k_position:      byte "POSITION", 0
s_k_indices:       byte "indices", 0
s_k_accessors:     byte "accessors", 0
s_k_bufferViews:   byte "bufferViews", 0
s_k_bufferView:    byte "bufferView", 0
s_k_byteOffset:    byte "byteOffset", 0
s_k_byteStride:    byte "byteStride", 0
s_k_count:         byte "count", 0
s_k_componentType: byte "componentType", 0

end

region text

// ---- 1. glTF 2.0 .glb Binary Mesh Importer ----
align 4
glb_import_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(doc: u8[32], d_p: u64, d_len: u64, j_p: u64, j_len: u64, bin_p: u64, bin_len: u64, tok_p: u64, meshes_t: i64, accs_t: i64, bvs_t: i64, m_tok: i64, p_tok: i64, pr_tok: i64, attr_t: i64, pos_acc: i64, idx_acc: i64, vcnt: u64, icnt: u64, tot_v: u64, tot_t: u64, base_v: u64, bv_off: u64, stride: u64, comp_t: u64, vi: u64, i0: u64, i1: u64, i2: u64, vx: u64, vy: u64, vz: u64, res: i64), align 16
            let mp @ abi.s0, docp @ abi.s1, cur @ abi.s2, pass @ abi.s3
            mem64[stack + frame.d_p] = a0
            mem64[stack + frame.d_len] = a1
            mp = a2
            addr_stack @docp, frame.doc
            t0 = abi0.REGI_ERR_INVAL
            mem64[stack + frame.res] = t0

            // 1. Validate 12B GLB header + JSON chunk + BIN chunk
            if a1 >=u 28 then
                t0 = mem32[a0 + 0]
                movi @t1, GLB_MAGIC
                if t0 == t1 then
                    t0 = mem32[a0 + 4]
                    if t0 == 2 then
                        t0 = mem32[a0 + 12]             // json_len
                        t1 = mem32[a0 + 16]             // json_type
                        movi @a3, GLB_CHUNK_JSON
                        if t1 == a3 then
                            a4 = 20
                            a4 += t0
                            if a4 <=u a1 then
                                mem64[stack + frame.j_len] = t0
                                t1 = a0
                                t1 += 20
                                mem64[stack + frame.j_p] = t1

                                // Parse BIN chunk at offset 20 + json_len
                                a3 = a4
                                a3 += 8
                                if a3 <=u a1 then
                                    t1 = a0
                                    t1 += a4
                                    a2 = mem32[t1 + 4]
                                    movi @cur, GLB_CHUNK_BIN
                                    if a2 == cur then
                                        t0 = mem32[t1 + 0]      // bin_len
                                        a2 = a3
                                        a2 += t0
                                        if a2 <=u a1 then
                                            mem64[stack + frame.bin_len] = t0
                                            t1 += 8
                                            mem64[stack + frame.bin_p] = t1

                                            // Allocate 512 KiB JSON token arena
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
                                                    // Lookup root "meshes", "accessors", "bufferViews"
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

                                                    t0 = mem64[stack + frame.meshes_t]
                                                    if t0 >=s 0 then
                                                    t0 = mem64[stack + frame.accs_t]
                                                    if t0 >=s 0 then
                                                    t0 = mem64[stack + frame.bvs_t]
                                                    if t0 >=s 0 then
                                                        t0 = 0
                                                        mem64[stack + frame.tot_v] = t0
                                                        mem64[stack + frame.tot_t] = t0

                                                        // 2-pass walk: pass=0 counts total verts/tris -> mesh_init; pass=1 populates EditMesh!
                                                        pass = 0
                                                        while pass <u 2 do
                                                            if pass == 1 then
                                                                a1 = mem64[stack + frame.tot_v]
                                                                a2 = mem64[stack + frame.tot_t]
                                                                if a1 == 0 then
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
                                                                        // attributes.POSITION
                                                                        a0 = docp
                                                                        a1 = t0
                                                                        addr @a2, s_k_attributes
                                                                        invoke js.json_obj_get
                                                                        if r0 >=s 0 then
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
                                                                                else
                                                                                    t0 = -1
                                                                                    mem64[stack + frame.pos_acc] = t0
                                                                                end
                                                                            else
                                                                                t0 = -1
                                                                                mem64[stack + frame.pos_acc] = t0
                                                                            end
                                                                        else
                                                                            t0 = -1
                                                                            mem64[stack + frame.pos_acc] = t0
                                                                        end

                                                                        // Optional indices accessor
                                                                        t0 = -1
                                                                        mem64[stack + frame.idx_acc] = t0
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

                                                                        // Process POSITION accessor
                                                                        t0 = mem64[stack + frame.pos_acc]
                                                                        if t0 >=s 0 then
                                                                            a0 = docp
                                                                            a1 = t0
                                                                            addr @a2, s_k_count
                                                                            invoke js.json_obj_get
                                                                            a1 = r0
                                                                            a0 = docp
                                                                            invoke js.json_as_u32
                                                                            mem64[stack + frame.vcnt] = r1

                                                                            // Count indices
                                                                            t1 = mem64[stack + frame.idx_acc]
                                                                            if t1 >=s 0 then
                                                                                a0 = docp
                                                                                a1 = t1
                                                                                addr @a2, s_k_count
                                                                                invoke js.json_obj_get
                                                                                a1 = r0
                                                                                a0 = docp
                                                                                invoke js.json_as_u32
                                                                                mem64[stack + frame.icnt] = r1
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
                                                                                t0 += t1            // upper bound >= icnt/3
                                                                                mem64[stack + frame.tot_t] = t0
                                                                            else
                                                                                // Pass 1: Read POSITION vertices & indices!
                                                                                t0 = mem32[mp + abi0.EditMesh.vert_count]
                                                                                mem64[stack + frame.base_v] = t0

                                                                                // Resolve POSITION bufferView + byteOffset + byteStride
                                                                                a0 = docp
                                                                                a1 = mem64[stack + frame.pos_acc]
                                                                                addr @a2, s_k_bufferView
                                                                                invoke js.json_obj_get
                                                                                a1 = r0
                                                                                a0 = docp
                                                                                invoke js.json_as_u32
                                                                                a2 = r1
                                                                                a0 = docp
                                                                                a1 = mem64[stack + frame.bvs_t]
                                                                                invoke js.json_arr_get
                                                                                cur = r0            // pos bufferView tok

                                                                                t0 = 0
                                                                                mem64[stack + frame.bv_off] = t0
                                                                                a0 = docp
                                                                                a1 = cur
                                                                                addr @a2, s_k_byteOffset
                                                                                invoke js.json_obj_get
                                                                                if r0 >=s 0 then
                                                                                    a1 = r0
                                                                                    a0 = docp
                                                                                    invoke js.json_as_u32
                                                                                    mem64[stack + frame.bv_off] = r1
                                                                                end
                                                                                a0 = docp
                                                                                a1 = mem64[stack + frame.pos_acc]
                                                                                addr @a2, s_k_byteOffset
                                                                                invoke js.json_obj_get
                                                                                if r0 >=s 0 then
                                                                                    a1 = r0
                                                                                    a0 = docp
                                                                                    invoke js.json_as_u32
                                                                                    t0 = mem64[stack + frame.bv_off]
                                                                                    t0 += r1
                                                                                    mem64[stack + frame.bv_off] = t0
                                                                                end

                                                                                t0 = 12
                                                                                mem64[stack + frame.stride] = t0
                                                                                a0 = docp
                                                                                a1 = cur
                                                                                addr @a2, s_k_byteStride
                                                                                invoke js.json_obj_get
                                                                                if r0 >=s 0 then
                                                                                    a1 = r0
                                                                                    a0 = docp
                                                                                    invoke js.json_as_u32
                                                                                    if r1 >=u 12 then
                                                                                        mem64[stack + frame.stride] = r1
                                                                                    end
                                                                                end

                                                                                // Read vcnt vertices: glTF Y-up (x, y, z) -> Regigigas Z-up (x, -z, y)!
                                                                                t0 = 0
                                                                                mem64[stack + frame.vi] = t0
                                                                                t1 = mem64[stack + frame.vcnt]
                                                                                while t0 <u t1 do
                                                                                    a0 = mem64[stack + frame.stride]
                                                                                    a0 *= t0
                                                                                    a1 = mem64[stack + frame.bv_off]
                                                                                    a0 += a1
                                                                                    a2 = a0
                                                                                    a2 += 12
                                                                                    a3 = mem64[stack + frame.bin_len]
                                                                                    if a2 >u a3 then
                                                                                        break
                                                                                    end
                                                                                    a1 = mem64[stack + frame.bin_p]
                                                                                    a1 += a0
                                                                                    cur = a1

                                                                                    a0 = mem32[cur + 0]
                                                                                    invoke fm.f32_to_f64_bits
                                                                                    mem64[stack + frame.vx] = r0

                                                                                    a0 = mem32[cur + 8]     // glTF z -> -y
                                                                                    invoke fm.f32_to_f64_bits
                                                                                    a0 = r0
                                                                                    invoke fm.f64_neg
                                                                                    mem64[stack + frame.vy] = r0

                                                                                    a0 = mem32[cur + 4]     // glTF y -> +z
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

                                                                                // Read indices (u16=5123, u32=5125, u8=5121) or non-indexed triangles!
                                                                                t0 = mem64[stack + frame.idx_acc]
                                                                                if t0 >=s 0 then
                                                                                    a0 = docp
                                                                                    a1 = t0
                                                                                    addr @a2, s_k_componentType
                                                                                    invoke js.json_obj_get
                                                                                    a1 = r0
                                                                                    a0 = docp
                                                                                    invoke js.json_as_u32
                                                                                    mem64[stack + frame.comp_t] = r1

                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.idx_acc]
                                                                                    addr @a2, s_k_bufferView
                                                                                    invoke js.json_obj_get
                                                                                    a1 = r0
                                                                                    a0 = docp
                                                                                    invoke js.json_as_u32
                                                                                    a2 = r1
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.bvs_t]
                                                                                    invoke js.json_arr_get
                                                                                    cur = r0

                                                                                    t0 = 0
                                                                                    mem64[stack + frame.bv_off] = t0
                                                                                    a0 = docp
                                                                                    a1 = cur
                                                                                    addr @a2, s_k_byteOffset
                                                                                    invoke js.json_obj_get
                                                                                    if r0 >=s 0 then
                                                                                        a1 = r0
                                                                                        a0 = docp
                                                                                        invoke js.json_as_u32
                                                                                        mem64[stack + frame.bv_off] = r1
                                                                                    end
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.idx_acc]
                                                                                    addr @a2, s_k_byteOffset
                                                                                    invoke js.json_obj_get
                                                                                    if r0 >=s 0 then
                                                                                        a1 = r0
                                                                                        a0 = docp
                                                                                        invoke js.json_as_u32
                                                                                        t0 = mem64[stack + frame.bv_off]
                                                                                        t0 += r1
                                                                                        mem64[stack + frame.bv_off] = t0
                                                                                    end

                                                                                    t0 = 0
                                                                                    mem64[stack + frame.vi] = t0
                                                                                    t1 = mem64[stack + frame.icnt]
                                                                                    while t0 <u t1 do
                                                                                        a0 = t0
                                                                                        a0 += 3
                                                                                        if a0 >u t1 then
                                                                                            break
                                                                                        end
                                                                                        a2 = mem64[stack + frame.comp_t]
                                                                                        movi @a3, 5123      // UNSIGNED_SHORT (u16)
                                                                                        if a2 == a3 then
                                                                                            a0 = t0
                                                                                            a0 <<= 1
                                                                                            a1 = mem64[stack + frame.bv_off]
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
                                                                                            movi @a3, 5125  // UNSIGNED_INT (u32)
                                                                                            if a2 == a3 then
                                                                                                a0 = t0
                                                                                                a0 <<= 2
                                                                                                a1 = mem64[stack + frame.bv_off]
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
                                                                                                // UNSIGNED_BYTE (u8 = 5121)
                                                                                                a0 = t0
                                                                                                a1 = mem64[stack + frame.bv_off]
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
                                                                                                    a4 = 1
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
                                                                                    // Non-indexed triangle soup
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
                                                                                        a4 = 1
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

// ---- 2. Jailed Read-Only .glb Loader (openat2 RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS) ----
// glb_load_file_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh out_mesh) -> ret0=REGI_OK|err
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
                    // Copy null-terminated relative path
                    mem64[stack + frame.fsz] = a2
                    addr_stack @a0, frame.path_z
                    invoke mem.copy
                    t0 = mem64[stack + frame.fsz]
                    addr_stack @a0, frame.path_z
                    t1 = 0
                    mem8[a0 + t0] = t1

                    // Open strictly read-only beneath root_fd with NO symlinks!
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
                            a0 = mem64[t0 + 48]         // st_size on Linux x86_64 & aarch64
                            if a0 >=u 28 then
                                movi @t1, 16777216      // 16 MiB cap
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

end
