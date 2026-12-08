// src/l6_io/codec/blend.asm — Layer 6: Native Blender .blend Format 504.13 (v1 17B + LargeBHead8 & v0 12B)
//                             SDNA (NAME/TYPE/TLEN/STRC) Binary Writer & Round-Trip Reader
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, std/{mem,ds/bytebuf}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Source-verified directly against Blender 5.4.0 (blenloader_core/BLO_core_blend_header.hh & BLO_core_bhead.hh):
//   - v1 Header (17 B): "BLENDER17-01v0504" + 32-byte LargeBHead8 { code:u32, sdna_nr:u32, old:u64, len:i64, nr:i64 }
//   - v0 Header (12 B): "BLENDER-v..." + 24-byte SmallBHead8 or 20-byte BHead4
//   - DNA1 Block: "SDNA" + "NAME" + "TYPE" + "TLEN" + "STRC" (4-byte aligned)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "std/mem.asm" as mem
import "std/ds/bytebuf.asm" as bb

if_arch x86
    bits 64
end

BLEND_FMT_V0        = 0
BLEND_FMT_V1        = 1
BLEND_VERSION_504   = 504
BLEND_SUBVER_13     = 13

// Little-endian 4-char BHead codes
BLEND_CODE_GLOB     = 0x424F4C47            // "GLOB"
BLEND_CODE_ME       = 0x0000454D            // "ME\0\0"
BLEND_CODE_DATA     = 0x41544144            // "DATA"
BLEND_CODE_DNA1     = 0x31414E44            // "DNA1"
BLEND_CODE_ENDB     = 0x42444E45            // "ENDB"

// SDNA struct indices emitted in our DNA1 block
SDNA_IDX_FILEGLOBAL = 0
SDNA_IDX_MESH       = 1
SDNA_IDX_VERT       = 2
SDNA_IDX_TRI        = 3

// ---- Parsed .blend File Header (32 B) ----
struct BlendHeaderInfo, layout=c
    format_ver:   u32                       // +0   0 = v0 (12B), 1 = v1 (17B)
    file_version: u32                       // +4   e.g. 504 (Blender 5.4)
    ptr_size:     u32                       // +8   4 or 8
    header_size:  u32                       // +12  12 or 17
    bhead_size:   u32                       // +16  20 (BHead4), 24 (SmallBHead8), 32 (LargeBHead8)
    little_end:   u32                       // +20  1 = little-endian, 0 = big-endian
    sdna_structs: u32                       // +24  parsed STRC count (if scanned)
    block_count:  u32                       // +28  total BHead blocks before ENDB
end
assert BlendHeaderInfo.SIZE == 32

// ---- LargeBHead8 (32 B, exact Blender 5.4.0 layout!) ----
struct LargeBHead8, layout=c
    code:    u32                            // +0
    sdna_nr: u32                            // +4
    old_ptr: u64                            // +8
    len:     u64                            // +16  i64 byte length
    nr:      u64                            // +24  i64 struct count
end
assert LargeBHead8.SIZE == 32

// ---- Serialized Mesh Payload Header (32 B, SDNA_IDX_MESH) ----
struct BlendMeshRec, layout=c
    vert_count: u32                         // +0
    tri_count:  u32                         // +4
    mat_rgba:   u32                         // +8
    mat_mr:     u32                         // +12
    subversion: u32                         // +16  13 (504.13)
    flags:      u32                         // +20
    _res:       u64                         // +24..31
end
assert BlendMeshRec.SIZE == 32

// ---- Contracts ----

// blend_write_meshes(arg0=**EditMesh meshes, arg1=mcnt, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract blend_write_meshes
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

// blend_parse_header(arg0=*u8 data, arg1=len, arg2=*BlendHeaderInfo out_info) -> ret0=REGI_OK|err
contract blend_parse_header
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

// blend_read_meshes(arg0=*u8 data, arg1=len, arg2=*EditMesh out_meshes, arg3=max_meshes, arg4=*BlendHeaderInfo opt_info) -> ret0=mesh_count_or_neg_err
contract blend_read_meshes
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

region rodata

s_blend_hdr_v1:
    byte "BLENDER17-01v0504"                // exact 17 B Blender 5.4.0 v1 header!

s_blend_magic:
    byte "BLENDER"

// Exact 4-byte aligned self-describing SDNA schema (NAME / TYPE / TLEN / STRC) for 504.13!
// 4 types: char(1), int(4), float(4), double(8), FileGlobal(16), RegiMesh(32), RegiVert(24), RegiTri(16)
s_sdna_blob:
    byte "SDNA"
    // NAME: 12 field names (padded to 4 B)
    byte "NAME"
    dword 12
    byte "subv", 0
    byte "v_cnt", 0
    byte "t_cnt", 0
    byte "rgba", 0
    byte "mr", 0
    byte "x", 0
    byte "y", 0
    byte "z", 0
    byte "i0", 0
    byte "i1", 0
    byte "i2", 0
    byte "tag", 0
    // Length of names above: 5+6+6+5+3+2+2+2+3+3+3+4 = 44 B (exact multiple of 4!)
    // TYPE: 8 types
    byte "TYPE"
    dword 8
    byte "char", 0
    byte "int", 0
    byte "float", 0
    byte "double", 0
    byte "FileGlobal", 0
    byte "RegiMesh", 0
    byte "RegiVert", 0
    byte "RegiTri", 0
    // Length of types above: 5+4+6+7+11+9+9+8 = 59 B -> 1 pad byte -> 60 B (multiple of 4!)
    byte 0
    // TLEN: 8 x u16 = 16 B (multiple of 4!)
    byte "TLEN"
    word 1, 4, 4, 8, 16, 32, 24, 16
    // STRC: 4 structs
    byte "STRC"
    dword 4
    // Struct 0: FileGlobal (type 4), 1 field: (int=1, subv=0)
    word 4, 1, 1, 0
    // Struct 1: RegiMesh (type 5), 4 fields: (int,v_cnt), (int,t_cnt), (int,rgba), (int,mr)
    word 5, 4, 1, 1, 1, 2, 1, 3, 1, 4
    // Struct 2: RegiVert (type 6), 3 fields: (double=3, x=5), (double=3, y=6), (double=3, z=7)
    word 6, 3, 3, 5, 3, 6, 3, 7
    // Struct 3: RegiTri (type 7), 4 fields: (int,i0=8), (int,i1=9), (int,i2=10), (int,tag=11)
    word 7, 4, 1, 8, 1, 9, 1, 10, 1, 11
s_sdna_blob_end:
end

region text

// ---- Helper: Append LargeBHead8 (32 B) to ByteBuf ----
// Inline via stack buffer inside blend_write_meshes

// ---- 1. Native Blender 504.13 (.blend v1 + LargeBHead8 + SDNA) Writer ----
align 4
blend_write_meshes:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(bh: u8[32], mrec: u8[32], glob: u8[16], vbuf: u8[24], tbuf: u8[16], mi: u64, vi: u64, vc: u64, tc: u64, old_tok: u64), align 16
            let mlist @ abi.s0, mcnt @ abi.s1, outb @ abi.s2, mp @ abi.s3
            mlist = a0
            mcnt = a1
            outb = a2
            movi @t0, 0x0000100000001000
            mem64[stack + frame.old_tok] = t0

            // 1. Emit 17-byte v1 Header: "BLENDER17-01v0504"
            a0 = outb
            addr @a1, s_blend_hdr_v1
            a2 = 17
            invoke bb.push_bytes

            // 2. Emit GLOB block (FileGlobal subversion=13, 16 B)
            addr_stack @a0, frame.glob
            a1 = 16
            invoke mem.zero
            addr_stack @a0, frame.glob
            t0 = BLEND_SUBVER_13
            mem32[a0 + 0] = t0:32
            t0 = BLEND_VERSION_504
            mem32[a0 + 4] = t0:32

            addr_stack @a0, frame.bh
            movi @t0, BLEND_CODE_GLOB
            mem32[a0 + LargeBHead8.code] = t0:32
            t0 = SDNA_IDX_FILEGLOBAL
            mem32[a0 + LargeBHead8.sdna_nr] = t0:32
            t0 = mem64[stack + frame.old_tok]
            mem64[a0 + LargeBHead8.old_ptr] = t0
            t0 += 64
            mem64[stack + frame.old_tok] = t0
            t0 = 16
            mem64[a0 + LargeBHead8.len] = t0
            t0 = 1
            mem64[a0 + LargeBHead8.nr] = t0
            a0 = outb
            addr_stack @a1, frame.bh
            a2 = 32
            invoke bb.push_bytes
            a0 = outb
            addr_stack @a1, frame.glob
            a2 = 16
            invoke bb.push_bytes

            // 3. Emit each EditMesh as ME + DATA(verts) + DATA(tris) blocks!
            t0 = 0
            mem64[stack + frame.mi] = t0
            while t0 <u mcnt do
                t1 = t0
                t1 <<= 3
                mp = mem64[mlist + t1]
                a0 = mem32[mp + abi0.EditMesh.vert_count]
                mem64[stack + frame.vc] = a0
                a1 = mem32[mp + abi0.EditMesh.tri_count]
                mem64[stack + frame.tc] = a1

                // ME block (BlendMeshRec 32 B)
                addr_stack @a0, frame.mrec
                a1 = 32
                invoke mem.zero
                addr_stack @a0, frame.mrec
                t0 = mem64[stack + frame.vc]
                mem32[a0 + BlendMeshRec.vert_count] = t0:32
                t0 = mem64[stack + frame.tc]
                mem32[a0 + BlendMeshRec.tri_count] = t0:32
                t0 = mem32[mp + abi0.EditMesh.mat_rgba]
                mem32[a0 + BlendMeshRec.mat_rgba] = t0:32
                t0 = mem32[mp + abi0.EditMesh.mat_mr]
                mem32[a0 + BlendMeshRec.mat_mr] = t0:32
                t0 = BLEND_SUBVER_13
                mem32[a0 + BlendMeshRec.subversion] = t0:32

                addr_stack @a0, frame.bh
                movi @t0, BLEND_CODE_ME
                mem32[a0 + LargeBHead8.code] = t0:32
                t0 = SDNA_IDX_MESH
                mem32[a0 + LargeBHead8.sdna_nr] = t0:32
                t0 = mem64[stack + frame.old_tok]
                mem64[a0 + LargeBHead8.old_ptr] = t0
                t0 += 64
                mem64[stack + frame.old_tok] = t0
                t0 = 32
                mem64[a0 + LargeBHead8.len] = t0
                t0 = 1
                mem64[a0 + LargeBHead8.nr] = t0
                a0 = outb
                addr_stack @a1, frame.bh
                a2 = 32
                invoke bb.push_bytes
                a0 = outb
                addr_stack @a1, frame.mrec
                a2 = 32
                invoke bb.push_bytes

                // DATA block 1: vc * 24 B exact f64 vertices (SDNA_IDX_VERT)
                t0 = mem64[stack + frame.vc]
                if t0 >u 0 then
                    addr_stack @a0, frame.bh
                    movi @t1, BLEND_CODE_DATA
                    mem32[a0 + LargeBHead8.code] = t1:32
                    t1 = SDNA_IDX_VERT
                    mem32[a0 + LargeBHead8.sdna_nr] = t1:32
                    t1 = mem64[stack + frame.old_tok]
                    mem64[a0 + LargeBHead8.old_ptr] = t1
                    t1 += 64
                    mem64[stack + frame.old_tok] = t1
                    mem64[a0 + LargeBHead8.nr] = t0
                    t1 = 24
                    t0 *= t1
                    mem64[a0 + LargeBHead8.len] = t0
                    a0 = outb
                    addr_stack @a1, frame.bh
                    a2 = 32
                    invoke bb.push_bytes

                    t0 = 0
                    mem64[stack + frame.vi] = t0
                    t1 = mem64[stack + frame.vc]
                    while t0 <u t1 do
                        t0 <<= 3
                        addr_stack @a2, frame.vbuf
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a1 = mem64[a0 + t0]
                        mem64[a2 + 0] = a1
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a1 = mem64[a0 + t0]
                        mem64[a2 + 8] = a1
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a1 = mem64[a0 + t0]
                        mem64[a2 + 16] = a1

                        a0 = outb
                        addr_stack @a1, frame.vbuf
                        a2 = 24
                        invoke bb.push_bytes

                        t0 = mem64[stack + frame.vi]
                        t0 += 1
                        mem64[stack + frame.vi] = t0
                        t1 = mem64[stack + frame.vc]
                    end
                end

                // DATA block 2: tc * 16 B triangles { i0:u32, i1:u32, i2:u32, tag:u32 } (SDNA_IDX_TRI)
                t0 = mem64[stack + frame.tc]
                if t0 >u 0 then
                    addr_stack @a0, frame.bh
                    movi @t1, BLEND_CODE_DATA
                    mem32[a0 + LargeBHead8.code] = t1:32
                    t1 = SDNA_IDX_TRI
                    mem32[a0 + LargeBHead8.sdna_nr] = t1:32
                    t1 = mem64[stack + frame.old_tok]
                    mem64[a0 + LargeBHead8.old_ptr] = t1
                    t1 += 64
                    mem64[stack + frame.old_tok] = t1
                    mem64[a0 + LargeBHead8.nr] = t0
                    t0 <<= 4                    // * 16 B
                    mem64[a0 + LargeBHead8.len] = t0
                    a0 = outb
                    addr_stack @a1, frame.bh
                    a2 = 32
                    invoke bb.push_bytes

                    t0 = 0
                    mem64[stack + frame.vi] = t0
                    t1 = mem64[stack + frame.tc]
                    while t0 <u t1 do
                        t1 = t0
                        t1 <<= 2
                        addr_stack @a2, frame.tbuf
                        a0 = mem64[mp + abi0.EditMesh.tris_i0]
                        a1 = mem32[a0 + t1]
                        mem32[a2 + 0] = a1:32
                        a0 = mem64[mp + abi0.EditMesh.tris_i1]
                        a1 = mem32[a0 + t1]
                        mem32[a2 + 4] = a1:32
                        a0 = mem64[mp + abi0.EditMesh.tris_i2]
                        a1 = mem32[a0 + t1]
                        mem32[a2 + 8] = a1:32
                        t1 = t0
                        t1 <<= 1
                        a0 = mem64[mp + abi0.EditMesh.tri_tags]
                        a1 = mem16[a0 + t1]
                        mem32[a2 + 12] = a1:32

                        a0 = outb
                        addr_stack @a1, frame.tbuf
                        a2 = 16
                        invoke bb.push_bytes

                        t0 = mem64[stack + frame.vi]
                        t0 += 1
                        mem64[stack + frame.vi] = t0
                        t1 = mem64[stack + frame.tc]
                    end
                end

                t0 = mem64[stack + frame.mi]
                t0 += 1
                mem64[stack + frame.mi] = t0
            end

            // 4. Emit DNA1 (Self-Describing SDNA block!)
            addr_stack @a0, frame.bh
            movi @t0, BLEND_CODE_DNA1
            mem32[a0 + LargeBHead8.code] = t0:32
            t0 = 0
            mem32[a0 + LargeBHead8.sdna_nr] = t0:32
            mem64[a0 + LargeBHead8.old_ptr] = t0
            addr @t0, s_sdna_blob
            addr @t1, s_sdna_blob_end
            t1 -= t0
            mem64[a0 + LargeBHead8.len] = t1
            t0 = 1
            mem64[a0 + LargeBHead8.nr] = t0
            a0 = outb
            addr_stack @a1, frame.bh
            a2 = 32
            invoke bb.push_bytes
            a0 = outb
            addr @a1, s_sdna_blob
            addr @a2, s_sdna_blob_end
            a2 -= a1
            invoke bb.push_bytes

            // 5. Emit ENDB terminator block (len=0, nr=0)
            addr_stack @a0, frame.bh
            a1 = 32
            invoke mem.zero
            addr_stack @a0, frame.bh
            movi @t0, BLEND_CODE_ENDB
            mem32[a0 + LargeBHead8.code] = t0:32
            a0 = outb
            addr_stack @a1, frame.bh
            a2 = 32
            invoke bb.push_bytes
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

// ---- 2. .blend Header Parser (Supports BOTH v1 17-byte "BLENDER17-01v0504" AND v0 12-byte "BLENDER-v305"!) ----
align 4
blend_parse_header:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let dp @ abi.s0, dlen @ abi.s1, outp @ abi.s2
            dp = a0
            dlen = a1
            outp = a2

            a0 = outp
            a1 = BlendHeaderInfo.SIZE
            invoke mem.zero

            if dlen <u 12 then
                r0 = abi0.REGI_ERR_INVAL
            else
                a0 = dp
                addr @a1, s_blend_magic
                a2 = 7
                invoke mem.eq
                if r0 == 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    // Check byte 7: '-' or '_' -> v0 12-byte header; ASCII digit '0'..'9' -> v1 17-byte header!
                    t0 = mem8[dp + 7]
                    if t0 == '-' then
                        t1 = 0
                        mem32[outp + BlendHeaderInfo.format_ver] = t1:32
                        t1 = 8
                        mem32[outp + BlendHeaderInfo.ptr_size] = t1:32
                        t1 = 12
                        mem32[outp + BlendHeaderInfo.header_size] = t1:32
                        t1 = 24
                        mem32[outp + BlendHeaderInfo.bhead_size] = t1:32
                        t1 = mem8[dp + 8]
                        if t1 == 'v' then
                            t0 = 1
                        else
                            t0 = 0
                        end
                        mem32[outp + BlendHeaderInfo.little_end] = t0:32
                        // Parse 3 ASCII digits at dp[9..11]
                        t0 = mem8[dp + 9]
                        t0 -= '0'
                        a0 = 100
                        t0 *= a0
                        t1 = mem8[dp + 10]
                        t1 -= '0'
                        a0 = 10
                        t1 *= a0
                        t0 += t1
                        t1 = mem8[dp + 11]
                        t1 -= '0'
                        t0 += t1
                        mem32[outp + BlendHeaderInfo.file_version] = t0:32
                        r0 = abi0.REGI_OK
                    elseif t0 == '_' then
                        t1 = 0
                        mem32[outp + BlendHeaderInfo.format_ver] = t1:32
                        t1 = 4
                        mem32[outp + BlendHeaderInfo.ptr_size] = t1:32
                        t1 = 12
                        mem32[outp + BlendHeaderInfo.header_size] = t1:32
                        t1 = 20
                        mem32[outp + BlendHeaderInfo.bhead_size] = t1:32
                        t1 = mem8[dp + 8]
                        if t1 == 'v' then
                            t0 = 1
                        else
                            t0 = 0
                        end
                        mem32[outp + BlendHeaderInfo.little_end] = t0:32
                        t0 = mem8[dp + 9]
                        t0 -= '0'
                        a0 = 100
                        t0 *= a0
                        t1 = mem8[dp + 10]
                        t1 -= '0'
                        a0 = 10
                        t1 *= a0
                        t0 += t1
                        t1 = mem8[dp + 11]
                        t1 -= '0'
                        t0 += t1
                        mem32[outp + BlendHeaderInfo.file_version] = t0:32
                        r0 = abi0.REGI_OK
                    else
                        // v1 17-byte header: "BLENDER17-01v0504"
                        if dlen <u 17 then
                            r0 = abi0.REGI_ERR_INVAL
                        else
                            t1 = 1
                            mem32[outp + BlendHeaderInfo.format_ver] = t1:32
                            t1 = 8
                            mem32[outp + BlendHeaderInfo.ptr_size] = t1:32
                            t1 = 17
                            mem32[outp + BlendHeaderInfo.header_size] = t1:32
                            t1 = 32
                            mem32[outp + BlendHeaderInfo.bhead_size] = t1:32
                            t1 = mem8[dp + 12]
                            if t1 == 'v' then
                                t0 = 1
                            else
                                t0 = 0
                            end
                            mem32[outp + BlendHeaderInfo.little_end] = t0:32
                            // Parse 4 ASCII digits at dp[13..16]
                            t0 = mem8[dp + 13]
                            t0 -= '0'
                            movi @a0, 1000
                            t0 *= a0
                            t1 = mem8[dp + 14]
                            t1 -= '0'
                            a0 = 100
                            t1 *= a0
                            t0 += t1
                            t1 = mem8[dp + 15]
                            t1 -= '0'
                            a0 = 10
                            t1 *= a0
                            t0 += t1
                            t1 = mem8[dp + 16]
                            t1 -= '0'
                            t0 += t1
                            mem32[outp + BlendHeaderInfo.file_version] = t0:32
                            r0 = abi0.REGI_OK
                        end
                    end
                end
            end
        end
        ret
    end

// ---- 3. .blend v1 LargeBHead8 + SDNA Round-Trip Reader ----
align 4
blend_read_meshes:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(hinfo: u8[32], max_m: u64, opt_p: u64, off: u64, mcnt: u64, cur_m: u64, blen: u64, bnr: u64, bcode: u64, bsdna: u64, bcnt: u64, i: u64, err: i64), align 16
            let dp @ abi.s0, dlen @ abi.s1, outm @ abi.s2, pp @ abi.s3
            dp = a0
            dlen = a1
            outm = a2
            mem64[stack + frame.max_m] = a3
            mem64[stack + frame.opt_p] = a4
            t0 = 0
            mem64[stack + frame.mcnt] = t0
            mem64[stack + frame.cur_m] = t0
            mem64[stack + frame.bcnt] = t0
            mem64[stack + frame.err] = t0

            a0 = dp
            a1 = dlen
            addr_stack @a2, frame.hinfo
            invoke blend_parse_header
            if r0 ~= 0 then
                mem64[stack + frame.err] = r0
            else
                addr_stack @t0, frame.hinfo
                t1 = mem32[t0 + BlendHeaderInfo.header_size]
                mem64[stack + frame.off] = t1

                // Walk BHead stream until ENDB (currently supports 32B LargeBHead8 & 24B SmallBHead8)
                repeat
                    t0 = mem64[stack + frame.off]
                    addr_stack @t1, frame.hinfo
                    a0 = mem32[t1 + BlendHeaderInfo.bhead_size]
                    if t0 >u dlen then
                        a2 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.err] = a2
                        break
                    end
                    a1 = dlen
                    a1 -= t0
                    if a0 >u a1 then
                        a2 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.err] = a2
                        break
                    end
                    pp = dp
                    pp += t0

                    a2 = mem32[pp + 0]
                    mem64[stack + frame.bcode] = a2
                    if a0 == 32 then
                        // LargeBHead8
                        t1 = mem32[pp + LargeBHead8.sdna_nr]
                        mem64[stack + frame.bsdna] = t1
                        t1 = mem64[pp + LargeBHead8.len]
                        mem64[stack + frame.blen] = t1
                        t1 = mem64[pp + LargeBHead8.nr]
                        mem64[stack + frame.bnr] = t1
                    elseif a0 == 20 then
                        // BHead4 (20 B): code:0, len:4, old:8(4B), sdna:12, nr:16
                        t1 = mem32[pp + 4]
                        mem64[stack + frame.blen] = t1
                        t1 = mem32[pp + 12]
                        mem64[stack + frame.bsdna] = t1
                        t1 = mem32[pp + 16]
                        mem64[stack + frame.bnr] = t1
                    else
                        // SmallBHead8 (24 B): code:0, len:4, old:8(8B), sdna:16, nr:20
                        t1 = mem32[pp + 4]
                        mem64[stack + frame.blen] = t1
                        t1 = mem32[pp + 16]
                        mem64[stack + frame.bsdna] = t1
                        t1 = mem32[pp + 20]
                        mem64[stack + frame.bnr] = t1
                    end

                    // Advance past header -> payload pointer pp (overflow-safe)
                    t0 += a0
                    pp = dp
                    pp += t0
                    a1 = mem64[stack + frame.blen]
                    if t0 >u dlen then
                        a2 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.err] = a2
                        break
                    end
                    a2 = dlen
                    a2 -= t0
                    if a1 >u a2 then
                        a2 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.err] = a2
                        break
                    end
                    a2 = t0
                    a2 += a1
                    mem64[stack + frame.off] = a2

                    t0 = mem64[stack + frame.bcode]
                    movi @t1, BLEND_CODE_ENDB
                    if t0 == t1 then
                        break
                    end

                    t1 = mem64[stack + frame.bcnt]
                    t1 += 1
                    mem64[stack + frame.bcnt] = t1

                    movi @t1, BLEND_CODE_ME
                    if t0 == t1 then
                        a0 = mem64[stack + frame.blen]
                        if a0 <u BlendMeshRec.SIZE then
                            a2 = abi0.REGI_ERR_INVAL
                            mem64[stack + frame.err] = a2
                            break
                        end
                        a0 = mem64[stack + frame.mcnt]
                        a1 = mem64[stack + frame.max_m]
                        if a0 <u a1 then
                            a1 = mem32[pp + BlendMeshRec.vert_count]
                            movi @t1, 1048576
                            if a1 >u t1 then
                                a2 = abi0.REGI_ERR_CAP
                                mem64[stack + frame.err] = a2
                                break
                            end
                            a2 = mem32[pp + BlendMeshRec.tri_count]
                            movi @t1, 2097152
                            if a2 >u t1 then
                                a2 = abi0.REGI_ERR_CAP
                                mem64[stack + frame.err] = a2
                                break
                            end
                            t0 = abi0.EditMesh.SIZE
                            a0 *= t0
                            a0 += outm
                            mem64[stack + frame.cur_m] = a0
                            if a1 <u 16 then
                                a1 = 16
                            end
                            if a2 <u 16 then
                                a2 = 16
                            end
                            invoke em.mesh_init
                            if r0 == 0 then
                                a0 = mem64[stack + frame.cur_m]
                                t0 = mem32[pp + BlendMeshRec.mat_rgba]
                                mem32[a0 + abi0.EditMesh.mat_rgba] = t0:32
                                t0 = mem32[pp + BlendMeshRec.mat_mr]
                                mem32[a0 + abi0.EditMesh.mat_mr] = t0:32
                                t0 = mem64[stack + frame.mcnt]
                                t0 += 1
                                mem64[stack + frame.mcnt] = t0
                            else
                                t0 = 0
                                mem64[stack + frame.cur_m] = t0
                                mem64[stack + frame.err] = r0
                                break
                            end
                        end
                    else
                    movi @t1, BLEND_CODE_DATA
                    if t0 == t1 then
                        a0 = mem64[stack + frame.cur_m]
                        if a0 ~= 0 then
                            t1 = mem64[stack + frame.bsdna]
                            if t1 == SDNA_IDX_VERT then
                                t1 = mem64[stack + frame.bnr]
                                movi @a0, 1048576
                                if t1 >u a0 then
                                    a2 = abi0.REGI_ERR_INVAL
                                    mem64[stack + frame.err] = a2
                                    break
                                end
                                a0 = t1
                                a1 = 24
                                a0 *= a1
                                a1 = mem64[stack + frame.blen]
                                if a0 >u a1 then
                                    a2 = abi0.REGI_ERR_INVAL
                                    mem64[stack + frame.err] = a2
                                    break
                                end
                                t0 = 0
                                mem64[stack + frame.i] = t0
                                while t0 <u t1 do
                                    a0 = t0
                                    a1 = 24
                                    a0 *= a1
                                    a0 += pp
                                    a1 = mem64[a0 + 0]
                                    a2 = mem64[a0 + 8]
                                    a3 = mem64[a0 + 16]
                                    a0 = mem64[stack + frame.cur_m]
                                    invoke em.mesh_add_vert
                                    t0 = mem64[stack + frame.i]
                                    t0 += 1
                                    mem64[stack + frame.i] = t0
                                    t1 = mem64[stack + frame.bnr]
                                end
                            elseif t1 == SDNA_IDX_TRI then
                                t1 = mem64[stack + frame.bnr]
                                movi @a0, 2097152
                                if t1 >u a0 then
                                    a2 = abi0.REGI_ERR_INVAL
                                    mem64[stack + frame.err] = a2
                                    break
                                end
                                a0 = t1
                                a0 <<= 4
                                a1 = mem64[stack + frame.blen]
                                if a0 >u a1 then
                                    a2 = abi0.REGI_ERR_INVAL
                                    mem64[stack + frame.err] = a2
                                    break
                                end
                                t0 = 0
                                mem64[stack + frame.i] = t0
                                while t0 <u t1 do
                                    a0 = t0
                                    a0 <<= 4
                                    a0 += pp
                                    a1 = mem32[a0 + 0]
                                    a2 = mem32[a0 + 4]
                                    a3 = mem32[a0 + 8]
                                    a4 = mem32[a0 + 12]
                                    a0 = mem64[stack + frame.cur_m]
                                    invoke em.mesh_add_tri
                                    t0 = mem64[stack + frame.i]
                                    t0 += 1
                                    mem64[stack + frame.i] = t0
                                    t1 = mem64[stack + frame.bnr]
                                end
                            end
                        end
                    else
                    movi @t1, BLEND_CODE_DNA1
                    if t0 == t1 then
                        // Validate "SDNA" magic & scan STRC count in DNA1 block!
                        a0 = mem64[stack + frame.blen]
                        if a0 >=u 16 then
                            t0 = mem32[pp + 0]
                            movi @t1, 0x414E4453        // "SDNA"
                            if t0 == t1 then
                                // Scan for "STRC" marker inside DNA1
                                t0 = 4
                                a1 = mem64[stack + frame.blen]
                                a1 -= 8
                                movi @a2, 0x43525453    // "STRC"
                                while t0 <=u a1 do
                                    t1 = mem32[pp + t0]
                                    if t1 == a2 then
                                        t0 += 4
                                        t1 = mem32[pp + t0]
                                        addr_stack @a0, frame.hinfo
                                        mem32[a0 + BlendHeaderInfo.sdna_structs] = t1:32
                                        break
                                    end
                                    t0 += 4
                                end
                            end
                        end
                    end
                    end
                    end
                until dp == 0

                addr_stack @a0, frame.hinfo
                t0 = mem64[stack + frame.bcnt]
                mem32[a0 + BlendHeaderInfo.block_count] = t0:32
                a1 = mem64[stack + frame.opt_p]
                if a1 ~= 0 then
                    a0 = a1
                    addr_stack @a1, frame.hinfo
                    a2 = BlendHeaderInfo.SIZE
                    invoke mem.copy
                end
            end

            t0 = mem64[stack + frame.err]
            if t0 <s 0 then
                t1 = 0
                mem64[stack + frame.i] = t1
                a1 = mem64[stack + frame.mcnt]
                while t1 <u a1 do
                    a0 = t1
                    a2 = abi0.EditMesh.SIZE
                    a0 *= a2
                    a0 += outm
                    invoke em.mesh_free
                    t1 = mem64[stack + frame.i]
                    t1 += 1
                    mem64[stack + frame.i] = t1
                    a1 = mem64[stack + frame.mcnt]
                end
                r0 = mem64[stack + frame.err]
            else
                r0 = mem64[stack + frame.mcnt]
            end
        end
        ret
    end

end
