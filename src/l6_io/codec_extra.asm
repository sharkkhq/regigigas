// src/l6_io/codec_extra.asm — Layer 6: Native Dual-Arch PLY, 3MF (ZIP+CRC32+OPC XML) & SVG Drafting Exporters
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, src/l6_io/export.asm,
//               std/abi/linux.asm, std/os/linux.asm, std/compress/deflate.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l6_io/export.asm" as exp
import "std/abi/linux.asm" as sys
import "std/os/linux.asm" as linux
import "std/compress/deflate.asm" as def
import "std/ds/bytebuf.asm" as bb

if_arch x86
    bits 64
end

ZIP_SIG_LFH         = 0x04034B50        // PK\x03\x04
ZIP_SIG_CDH         = 0x02014B50        // PK\x01\x02
ZIP_SIG_EOCD        = 0x06054B50        // PK\x05\x06
F64_THOUSAND        = 0x408F400000000000 // 1000.0 (m -> mm for 3MF)

// ---- Contracts ----

contract export_ply
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract export_svg
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

contract export_3mf
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// Internal ZIP stored-entry helpers
contract _zip_write_local
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract _zip_write_cd
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

region rodata
// PLY Header strings
s_ply_h0:   byte "ply\nformat ascii 1.0\ncomment Regigigas PLY\nelement vertex "
s_ply_h0_end:
s_ply_h1:   byte "\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nelement face "
s_ply_h1_end:
s_ply_h2:   byte "\nproperty list uchar int vertex_indices\nend_header\n"
s_ply_h2_end:
s_ply_f3:   byte "3 "

// SVG Drafting Header & Footer
s_svg_open: byte "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"600\" height=\"600\" viewBox=\"0 0 600 600\">\n<rect width=\"600\" height=\"600\" fill=\"#1e2228\"/>\n<line x1=\"300\" y1=\"0\" x2=\"300\" y2=\"600\" stroke=\"#444c56\" stroke-dasharray=\"4,4\"/>\n<line x1=\"0\" y1=\"300\" x2=\"600\" y2=\"300\" stroke=\"#444c56\" stroke-dasharray=\"4,4\"/>\n<text x=\"12\" y=\"22\" fill=\"#9aa5b1\" font-family=\"monospace\" font-size=\"12\">ISO</text>\n<text x=\"312\" y=\"22\" fill=\"#9aa5b1\" font-family=\"monospace\" font-size=\"12\">FRONT</text>\n<text x=\"12\" y=\"322\" fill=\"#9aa5b1\" font-family=\"monospace\" font-size=\"12\">RIGHT</text>\n<text x=\"312\" y=\"322\" fill=\"#9aa5b1\" font-family=\"monospace\" font-size=\"12\">TOP</text>\n<g fill=\"#9ba4ae\" fill-opacity=\"0.28\" stroke=\"#d8dee9\" stroke-width=\"0.75\" stroke-linejoin=\"round\">\n"
s_svg_open_end:
s_svg_poly0: byte "<polygon points=\""
s_svg_poly0_end:
s_svg_poly1: byte "\"/>\n"
s_svg_poly1_end:
s_svg_close: byte "</g>\n</svg>\n"
s_svg_close_end:

// 3MF OPC Package Strings
s_3mf_fn0:  byte "[Content_Types].xml"
s_3mf_fn0_end:
s_3mf_ct:   byte "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"model\" ContentType=\"application/vnd.ms-package.3dmanufacturing-3dmodel+xml\"/></Types>\n"
s_3mf_ct_end:

s_3mf_fn1:  byte "_rels/.rels"
s_3mf_fn1_end:
s_3mf_rels: byte "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Target=\"/3D/3dmodel.model\" Id=\"rel0\" Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/></Relationships>\n"
s_3mf_rels_end:

s_3mf_fn2:  byte "3D/3dmodel.model"
s_3mf_fn2_end:
s_3mf_m0:   byte "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<model unit=\"millimeter\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\"><resources><object id=\"1\" type=\"model\"><mesh><vertices>"
s_3mf_m0_end:
s_3mf_v0:   byte "<vertex x=\""
s_3mf_v0_end:
s_3mf_v1:   byte "\" y=\""
s_3mf_v1_end:
s_3mf_v2:   byte "\" z=\""
s_3mf_v2_end:
s_3mf_v3:   byte "\"/>"
s_3mf_v3_end:
s_3mf_t_open: byte "</vertices><triangles>"
s_3mf_t_open_end:
s_3mf_t0:   byte "<triangle v1=\""
s_3mf_t0_end:
s_3mf_t1:   byte "\" v2=\""
s_3mf_t1_end:
s_3mf_t2:   byte "\" v3=\""
s_3mf_t2_end:
s_3mf_m1:   byte "</triangles></mesh></object></resources><build><item objectid=\"1\"/></build></model>\n"
s_3mf_m1_end:
end

region text

// ---- 1. Stanford PLY Exporter (ASCII 1.0 with Per-Vertex RGB) ----

// export_ply(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out) -> ret0=REGI_OK / error
align 4
export_ply:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tot_v: u64, tot_f: u64, mi: u64, i: u64, vbase: u64), align 16
            let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, col @ abi.s4
            arr = a0
            cnt = a1
            outb = a2

            // Count total vertices & faces
            t0 = 0
            mem64[stack + frame.tot_v] = t0
            mem64[stack + frame.tot_f] = t0
            while t0 <u cnt do
                t1 = t0
                t1 <<= 3
                mp = mem64[arr + t1]
                a0 = mem32[mp + abi0.EditMesh.vert_count]
                a1 = mem64[stack + frame.tot_v]
                a1 += a0
                mem64[stack + frame.tot_v] = a1
                a0 = mem32[mp + abi0.EditMesh.tri_count]
                a1 = mem64[stack + frame.tot_f]
                a1 += a0
                mem64[stack + frame.tot_f] = a1
                t0 += 1
            end

            // Emit PLY header
            a0 = outb
            addr @a1, s_ply_h0
            addr @a2, s_ply_h0_end
            a2 -= a1
            invoke bb.push_bytes
            a0 = outb
            a1 = mem64[stack + frame.tot_v]
            invoke exp._bb_push_u64_dec
            a0 = outb
            addr @a1, s_ply_h1
            addr @a2, s_ply_h1_end
            a2 -= a1
            invoke bb.push_bytes
            a0 = outb
            a1 = mem64[stack + frame.tot_f]
            invoke exp._bb_push_u64_dec
            a0 = outb
            addr @a1, s_ply_h2
            addr @a2, s_ply_h2_end
            a2 -= a1
            invoke bb.push_bytes

            // Emit all vertices: "x y z r g b\n"
            t0 = 0
            mem64[stack + frame.mi] = t0
            while t0 <u cnt do
                t1 = t0
                t1 <<= 3
                mp = mem64[arr + t1]
                col = mem32[mp + abi0.EditMesh.mat_rgba]

                t0 = 0
                mem64[stack + frame.i] = t0
                t1 = mem32[mp + abi0.EditMesh.vert_count]
                while t0 <u t1 do
                    t1 = t0
                    t1 <<= 3
                    a0 = mem64[mp + abi0.EditMesh.verts_x]
                    a0 = mem64[a0 + t1]
                    invoke fm.f64_canon_zero
                    a1 = r0
                    a0 = outb
                    invoke exp._bb_push_f64_short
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
                    invoke exp._bb_push_f64_short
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
                    invoke exp._bb_push_f64_short
                    a0 = outb
                    a1 = 32
                    invoke bb.push_u8

                    // R G B
                    a1 = col
                    a1 &= 0xFF
                    a0 = outb
                    invoke exp._bb_push_u64_dec
                    a0 = outb
                    a1 = 32
                    invoke bb.push_u8
                    a1 = col
                    a1 >>= 8
                    a1 &= 0xFF
                    a0 = outb
                    invoke exp._bb_push_u64_dec
                    a0 = outb
                    a1 = 32
                    invoke bb.push_u8
                    a1 = col
                    a1 >>= 16
                    a1 &= 0xFF
                    a0 = outb
                    invoke exp._bb_push_u64_dec
                    a0 = outb
                    a1 = 10
                    invoke bb.push_u8

                    t0 = mem64[stack + frame.i]
                    t0 += 1
                    mem64[stack + frame.i] = t0
                    t1 = mem32[mp + abi0.EditMesh.vert_count]
                end

                t0 = mem64[stack + frame.mi]
                t0 += 1
                mem64[stack + frame.mi] = t0
            end

            // Emit all faces: "3 i0 i1 i2\n" (0-based!)
            t0 = 0
            mem64[stack + frame.vbase] = t0
            mem64[stack + frame.mi] = t0
            while t0 <u cnt do
                t1 = t0
                t1 <<= 3
                mp = mem64[arr + t1]

                t0 = 0
                mem64[stack + frame.i] = t0
                t1 = mem32[mp + abi0.EditMesh.tri_count]
                while t0 <u t1 do
                    a0 = outb
                    addr @a1, s_ply_f3
                    a2 = 2
                    invoke bb.push_bytes

                    t1 = mem64[stack + frame.i]
                    t1 <<= 2
                    a0 = mem64[mp + abi0.EditMesh.tris_i0]
                    a1 = mem32[a0 + t1]
                    t0 = mem64[stack + frame.vbase]
                    a1 += t0
                    a0 = outb
                    invoke exp._bb_push_u64_dec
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
                    invoke exp._bb_push_u64_dec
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
                    invoke exp._bb_push_u64_dec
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

// ---- 2. Technical 4-View Vector SVG Drafter ----

// export_svg(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out) -> ret0=REGI_OK / error
// Projects all scene triangles into 4 orthographic/iso drafting quadrants (600x600 SVG).
align 4
export_svg:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scene_inv: u8[96], tmp_inv: u8[96], cx: u64, cy: u64, cz: u64, scale: u64, q: u64, mi: u64, ti: u64, vi: u64, vcx: u64, vcy: u64, dx: u64, dy: u64, dz: u64, px: u64, py: u64), align 16
            let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, k @ abi.s4
            arr = a0
            cnt = a1
            outb = a2

            a0 = outb
            addr @a1, s_svg_open
            addr @a2, s_svg_open_end
            a2 -= a1
            invoke bb.push_bytes

            // Compute combined scene AABB
            addr_stack @a0, frame.scene_inv
            movi @t0, fm.F64_POS_INF
            mem64[a0 + abi0.MeshInvariants.bbox_min_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_z] = t0
            movi @t0, fm.F64_NEG_INF
            mem64[a0 + abi0.MeshInvariants.bbox_max_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_z] = t0

            t0 = 0
            mem64[stack + frame.mi] = t0
            while t0 <u cnt do
                t1 = t0
                t1 <<= 3
                a0 = mem64[arr + t1]
                addr_stack @a1, frame.tmp_inv
                invoke em.mesh_compute_invariants

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_x] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_y] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_min
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_min_z] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_x] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_y] = r0

                addr_stack @a0, frame.scene_inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_max
                addr_stack @t0, frame.scene_inv
                mem64[t0 + abi0.MeshInvariants.bbox_max_z] = r0

                t0 = mem64[stack + frame.mi]
                t0 += 1
                mem64[stack + frame.mi] = t0
            end

            // Center & scale = 200.0 / max_extent
            addr_stack @k, frame.scene_inv
            a0 = mem64[k + abi0.MeshInvariants.bbox_min_x]
            a1 = mem64[k + abi0.MeshInvariants.bbox_max_x]
            invoke fm.f64_add
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.cx] = r0

            a0 = mem64[k + abi0.MeshInvariants.bbox_min_y]
            a1 = mem64[k + abi0.MeshInvariants.bbox_max_y]
            invoke fm.f64_add
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.cy] = r0

            a0 = mem64[k + abi0.MeshInvariants.bbox_min_z]
            a1 = mem64[k + abi0.MeshInvariants.bbox_max_z]
            invoke fm.f64_add
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.cz] = r0

            a0 = mem64[k + abi0.MeshInvariants.bbox_max_x]
            a1 = mem64[k + abi0.MeshInvariants.bbox_min_x]
            invoke fm.f64_sub
            mem64[stack + frame.dx] = r0
            a0 = mem64[k + abi0.MeshInvariants.bbox_max_y]
            a1 = mem64[k + abi0.MeshInvariants.bbox_min_y]
            invoke fm.f64_sub
            a1 = r0
            a0 = mem64[stack + frame.dx]
            invoke fm.f64_max
            mem64[stack + frame.dx] = r0
            a0 = mem64[k + abi0.MeshInvariants.bbox_max_z]
            a1 = mem64[k + abi0.MeshInvariants.bbox_min_z]
            invoke fm.f64_sub
            a1 = r0
            a0 = mem64[stack + frame.dx]
            invoke fm.f64_max
            a0 = r0
            movi @a1, 0x3F50624DD2F1A9FC
            invoke fm.f64_max
            a1 = r0
            movi @a0, 0x4069000000000000    // 200.0 px
            invoke fm.f64_div
            mem64[stack + frame.scale] = r0

            // Render 4 quadrants: q=0 (TL Iso @ 150,150), q=1 (TR Front @ 450,150), q=2 (BL Right @ 150,450), q=3 (BR Top @ 450,450)
            t0 = 0
            mem64[stack + frame.q] = t0
            while t0 <u 4 do
                t1 = t0
                t1 &= 1
                if t1 ~= 0 then
                    movi @a0, 0x407C200000000000    // 450.0
                else
                    movi @a0, 0x4062C00000000000    // 150.0
                end
                mem64[stack + frame.vcx] = a0
                t1 = t0
                t1 &= 2
                if t1 ~= 0 then
                    movi @a0, 0x407C200000000000    // 450.0
                else
                    movi @a0, 0x4062C00000000000    // 150.0
                end
                mem64[stack + frame.vcy] = a0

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
                        a0 = outb
                        addr @a1, s_svg_poly0
                        addr @a2, s_svg_poly0_end
                        a2 -= a1
                        invoke bb.push_bytes

                        t0 = 0
                        mem64[stack + frame.vi] = t0
                        while t0 <u 3 do
                            if t0 >u 0 then
                                a0 = outb
                                a1 = 32
                                invoke bb.push_u8
                            end
                            t0 = mem64[stack + frame.vi]
                            t1 = mem64[stack + frame.ti]
                            t1 <<= 2
                            if t0 == 0 then
                                a0 = mem64[mp + abi0.EditMesh.tris_i0]
                            elseif t0 == 1 then
                                a0 = mem64[mp + abi0.EditMesh.tris_i1]
                            else
                                a0 = mem64[mp + abi0.EditMesh.tris_i2]
                            end
                            k = mem32[a0 + t1]
                            k <<= 3

                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                            a0 = mem64[a0 + k]
                            a1 = mem64[stack + frame.cx]
                            invoke fm.f64_sub
                            mem64[stack + frame.dx] = r0
                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                            a0 = mem64[a0 + k]
                            a1 = mem64[stack + frame.cy]
                            invoke fm.f64_sub
                            mem64[stack + frame.dy] = r0
                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                            a0 = mem64[a0 + k]
                            a1 = mem64[stack + frame.cz]
                            invoke fm.f64_sub
                            mem64[stack + frame.dz] = r0

                            // Project (dx, dy, dz) -> (px, py) by quadrant q
                            t0 = mem64[stack + frame.q]
                            if t0 == 1 then
                                // Front: (dx, dz)
                                a0 = mem64[stack + frame.dx]
                                mem64[stack + frame.px] = a0
                                a0 = mem64[stack + frame.dz]
                                mem64[stack + frame.py] = a0
                            elseif t0 == 2 then
                                // Right: (dy, dz)
                                a0 = mem64[stack + frame.dy]
                                mem64[stack + frame.px] = a0
                                a0 = mem64[stack + frame.dz]
                                mem64[stack + frame.py] = a0
                            elseif t0 == 3 then
                                // Top: (dx, dy)
                                a0 = mem64[stack + frame.dx]
                                mem64[stack + frame.px] = a0
                                a0 = mem64[stack + frame.dy]
                                mem64[stack + frame.py] = a0
                            else
                                // Iso: px = 0.707*(dx+dy), py = 0.866*dz + 0.353*(dy-dx)
                                a0 = mem64[stack + frame.dx]
                                a1 = mem64[stack + frame.dy]
                                invoke fm.f64_add
                                a0 = r0
                                movi @a1, 0x3FE6A09E667F3BCD    // 0.7071
                                invoke fm.f64_mul
                                mem64[stack + frame.px] = r0

                                a0 = mem64[stack + frame.dy]
                                a1 = mem64[stack + frame.dx]
                                invoke fm.f64_sub
                                a0 = r0
                                movi @a1, 0x3FD6A09E667F3BCD    // 0.3535
                                invoke fm.f64_mul
                                mem64[stack + frame.py] = r0
                                a0 = mem64[stack + frame.dz]
                                movi @a1, 0x3FEBB67AE8584CAA    // 0.8660
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.py]
                                invoke fm.f64_add
                                mem64[stack + frame.py] = r0
                            end

                            // Screen coords: sx = vcx + px*scale, sy = vcy - py*scale
                            a0 = mem64[stack + frame.px]
                            a1 = mem64[stack + frame.scale]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.vcx]
                            invoke fm.f64_add
                            a0 = r0
                            invoke fm.f64_to_i64_trunc
                            if r0 <s 0 then
                                t0 = 0
                                t0 -= r0
                                mem64[stack + frame.px] = t0
                                a0 = outb
                                a1 = '-'
                                invoke bb.push_u8
                                a1 = mem64[stack + frame.px]
                            else
                                a1 = r0
                            end
                            a0 = outb
                            invoke exp._bb_push_u64_dec

                            a0 = outb
                            a1 = ','
                            invoke bb.push_u8

                            a0 = mem64[stack + frame.py]
                            a1 = mem64[stack + frame.scale]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[stack + frame.vcy]
                            invoke fm.f64_sub
                            a0 = r0
                            invoke fm.f64_to_i64_trunc
                            if r0 <s 0 then
                                t0 = 0
                                t0 -= r0
                                mem64[stack + frame.py] = t0
                                a0 = outb
                                a1 = '-'
                                invoke bb.push_u8
                                a1 = mem64[stack + frame.py]
                            else
                                a1 = r0
                            end
                            a0 = outb
                            invoke exp._bb_push_u64_dec

                            t0 = mem64[stack + frame.vi]
                            t0 += 1
                            mem64[stack + frame.vi] = t0
                        end

                        a0 = outb
                        addr @a1, s_svg_poly1
                        addr @a2, s_svg_poly1_end
                        a2 -= a1
                        invoke bb.push_bytes

                        t0 = mem64[stack + frame.ti]
                        t0 += 1
                        mem64[stack + frame.ti] = t0
                        t1 = mem32[mp + abi0.EditMesh.tri_count]
                    end

                    t0 = mem64[stack + frame.mi]
                    t0 += 1
                    mem64[stack + frame.mi] = t0
                end

                t0 = mem64[stack + frame.q]
                t0 += 1
                mem64[stack + frame.q] = t0
            end

            a0 = outb
            addr @a1, s_svg_close
            addr @a2, s_svg_close_end
            a2 -= a1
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

// ---- 3. 3MF (3D Manufacturing Format) ZIP Container Helpers & Exporter ----

// _zip_write_local(arg0=*ByteBuf out, arg1=name_ptr, arg2=name_len, arg3=data_ptr, arg4=data_len, arg5=crc32)
align 4
_zip_write_local:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(crc_v: u64), align 16
            let outb @ abi.s0, nptr @ abi.s1, nlen @ abi.s2, dptr @ abi.s3, dlen @ abi.s4
            outb = a0
            nptr = a1
            nlen = a2
            dptr = a3
            dlen = a4
            mem64[stack + frame.crc_v] = a5

            a0 = outb
            movi @a1, ZIP_SIG_LFH
            invoke bb.push_u32_le
            a0 = outb
            a1 = 20                     // version needed = 2.0
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // flags
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // method = 0 (STORE)
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // time + date
            invoke bb.push_u32_le
            a0 = outb
            a1 = mem64[stack + frame.crc_v]
            invoke bb.push_u32_le
            a0 = outb
            a1 = dlen                   // comp size
            invoke bb.push_u32_le
            a0 = outb
            a1 = dlen                   // uncomp size
            invoke bb.push_u32_le
            a0 = outb
            a1 = nlen
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // extra len
            invoke bb.push_u16_le
            a0 = outb
            a1 = nptr
            a2 = nlen
            invoke bb.push_bytes
            a0 = outb
            a1 = dptr
            a2 = dlen
            invoke bb.push_bytes
        end
        ret
    end

// _zip_write_cd(arg0=*ByteBuf out, arg1=name_ptr, arg2=name_len, arg3=data_len, arg4=crc32, arg5=local_off)
align 4
_zip_write_cd:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(loff: u64), align 16
            let outb @ abi.s0, nptr @ abi.s1, nlen @ abi.s2, dlen @ abi.s3, crcv @ abi.s4
            outb = a0
            nptr = a1
            nlen = a2
            dlen = a3
            crcv = a4
            mem64[stack + frame.loff] = a5

            a0 = outb
            movi @a1, ZIP_SIG_CDH
            invoke bb.push_u32_le
            a0 = outb
            a1 = 20                     // version made by
            invoke bb.push_u16_le
            a0 = outb
            a1 = 20                     // version needed
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // flags
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // method STORE
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // mod time+date
            invoke bb.push_u32_le
            a0 = outb
            a1 = crcv
            invoke bb.push_u32_le
            a0 = outb
            a1 = dlen
            invoke bb.push_u32_le
            a0 = outb
            a1 = dlen
            invoke bb.push_u32_le
            a0 = outb
            a1 = nlen
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // extra len
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // comment len
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // disk start
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // int attr
            invoke bb.push_u16_le
            a0 = outb
            a1 = 0                      // ext attr
            invoke bb.push_u32_le
            a0 = outb
            a1 = mem64[stack + frame.loff]
            invoke bb.push_u32_le
            a0 = outb
            a1 = nptr
            a2 = nlen
            invoke bb.push_bytes
        end
        ret
    end

// export_3mf(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out) -> ret0=REGI_OK / error
// Writes a valid 3MF Core 1.2 ZIP package containing [Content_Types].xml, _rels/.rels, and 3D/3dmodel.model!
align 4
export_3mf:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(xml_bb: u8[32], xml_buf: u64, xml_len: u64, mi: u64, i: u64, vbase: u64, crc0: u64, crc1: u64, crc2: u64, off0: u64, off1: u64, off2: u64, cd_off: u64, cd_len: u64), align 16
            let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, xbb @ abi.s4
            arr = a0
            cnt = a1
            outb = a2
            addr_stack @xbb, frame.xml_bb

            // Allocate 512 KiB temp buffer for 3D/3dmodel.model XML
            movi @a0, 524288
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[stack + frame.xml_buf] = r0
                a1 = r0
                a0 = xbb
                movi @a2, 524288
                invoke bb.init

                // Build 3D/3dmodel.model XML (in millimeters = meters * 1000.0)
                a0 = xbb
                addr @a1, s_3mf_m0
                addr @a2, s_3mf_m0_end
                a2 -= a1
                invoke bb.push_bytes

                t0 = 0
                mem64[stack + frame.mi] = t0
                while t0 <u cnt do
                    t1 = t0
                    t1 <<= 3
                    mp = mem64[arr + t1]
                    t0 = 0
                    mem64[stack + frame.i] = t0
                    t1 = mem32[mp + abi0.EditMesh.vert_count]
                    while t0 <u t1 do
                        a0 = xbb
                        addr @a1, s_3mf_v0
                        addr @a2, s_3mf_v0_end
                        a2 -= a1
                        invoke bb.push_bytes

                        t1 = mem64[stack + frame.i]
                        t1 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + t1]
                        movi @a1, F64_THOUSAND
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_canon_zero
                        a1 = r0
                        a0 = xbb
                        invoke exp._bb_push_f64_short

                        a0 = xbb
                        addr @a1, s_3mf_v1
                        addr @a2, s_3mf_v1_end
                        a2 -= a1
                        invoke bb.push_bytes

                        t1 = mem64[stack + frame.i]
                        t1 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + t1]
                        movi @a1, F64_THOUSAND
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_canon_zero
                        a1 = r0
                        a0 = xbb
                        invoke exp._bb_push_f64_short

                        a0 = xbb
                        addr @a1, s_3mf_v2
                        addr @a2, s_3mf_v2_end
                        a2 -= a1
                        invoke bb.push_bytes

                        t1 = mem64[stack + frame.i]
                        t1 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + t1]
                        movi @a1, F64_THOUSAND
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_canon_zero
                        a1 = r0
                        a0 = xbb
                        invoke exp._bb_push_f64_short

                        a0 = xbb
                        addr @a1, s_3mf_v3
                        addr @a2, s_3mf_v3_end
                        a2 -= a1
                        invoke bb.push_bytes

                        t0 = mem64[stack + frame.i]
                        t0 += 1
                        mem64[stack + frame.i] = t0
                        t1 = mem32[mp + abi0.EditMesh.vert_count]
                    end
                    t0 = mem64[stack + frame.mi]
                    t0 += 1
                    mem64[stack + frame.mi] = t0
                end

                a0 = xbb
                addr @a1, s_3mf_t_open
                addr @a2, s_3mf_t_open_end
                a2 -= a1
                invoke bb.push_bytes

                t0 = 0
                mem64[stack + frame.vbase] = t0
                mem64[stack + frame.mi] = t0
                while t0 <u cnt do
                    t1 = t0
                    t1 <<= 3
                    mp = mem64[arr + t1]
                    t0 = 0
                    mem64[stack + frame.i] = t0
                    t1 = mem32[mp + abi0.EditMesh.tri_count]
                    while t0 <u t1 do
                        a0 = xbb
                        addr @a1, s_3mf_t0
                        addr @a2, s_3mf_t0_end
                        a2 -= a1
                        invoke bb.push_bytes
                        t1 = mem64[stack + frame.i]
                        t1 <<= 2
                        a0 = mem64[mp + abi0.EditMesh.tris_i0]
                        a1 = mem32[a0 + t1]
                        t0 = mem64[stack + frame.vbase]
                        a1 += t0
                        a0 = xbb
                        invoke exp._bb_push_u64_dec

                        a0 = xbb
                        addr @a1, s_3mf_t1
                        addr @a2, s_3mf_t1_end
                        a2 -= a1
                        invoke bb.push_bytes
                        t1 = mem64[stack + frame.i]
                        t1 <<= 2
                        a0 = mem64[mp + abi0.EditMesh.tris_i1]
                        a1 = mem32[a0 + t1]
                        t0 = mem64[stack + frame.vbase]
                        a1 += t0
                        a0 = xbb
                        invoke exp._bb_push_u64_dec

                        a0 = xbb
                        addr @a1, s_3mf_t2
                        addr @a2, s_3mf_t2_end
                        a2 -= a1
                        invoke bb.push_bytes
                        t1 = mem64[stack + frame.i]
                        t1 <<= 2
                        a0 = mem64[mp + abi0.EditMesh.tris_i2]
                        a1 = mem32[a0 + t1]
                        t0 = mem64[stack + frame.vbase]
                        a1 += t0
                        a0 = xbb
                        invoke exp._bb_push_u64_dec

                        a0 = xbb
                        addr @a1, s_3mf_v3
                        addr @a2, s_3mf_v3_end
                        a2 -= a1
                        invoke bb.push_bytes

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

                a0 = xbb
                addr @a1, s_3mf_m1
                addr @a2, s_3mf_m1_end
                a2 -= a1
                invoke bb.push_bytes

                a0 = xbb
                invoke bb.len
                mem64[stack + frame.xml_len] = r0

                // Compute IEEE CRC-32 for all 3 ZIP entries via official std/compress/deflate.asm!
                a0 = 0
                addr @a1, s_3mf_ct
                addr @a2, s_3mf_ct_end
                a2 -= a1
                invoke def.crc32_ieee_update
                mem64[stack + frame.crc0] = r0

                a0 = 0
                addr @a1, s_3mf_rels
                addr @a2, s_3mf_rels_end
                a2 -= a1
                invoke def.crc32_ieee_update
                mem64[stack + frame.crc1] = r0

                a0 = 0
                a1 = mem64[stack + frame.xml_buf]
                a2 = mem64[stack + frame.xml_len]
                invoke def.crc32_ieee_update
                mem64[stack + frame.crc2] = r0

                // Write 3 Local File Headers + Payloads
                a0 = outb
                invoke bb.len
                mem64[stack + frame.off0] = r0
                a0 = outb
                addr @a1, s_3mf_fn0
                addr @a2, s_3mf_fn0_end
                a2 -= a1
                addr @a3, s_3mf_ct
                addr @a4, s_3mf_ct_end
                a4 -= a3
                a5 = mem64[stack + frame.crc0]
                invoke _zip_write_local

                a0 = outb
                invoke bb.len
                mem64[stack + frame.off1] = r0
                a0 = outb
                addr @a1, s_3mf_fn1
                addr @a2, s_3mf_fn1_end
                a2 -= a1
                addr @a3, s_3mf_rels
                addr @a4, s_3mf_rels_end
                a4 -= a3
                a5 = mem64[stack + frame.crc1]
                invoke _zip_write_local

                a0 = outb
                invoke bb.len
                mem64[stack + frame.off2] = r0
                a0 = outb
                addr @a1, s_3mf_fn2
                addr @a2, s_3mf_fn2_end
                a2 -= a1
                a3 = mem64[stack + frame.xml_buf]
                a4 = mem64[stack + frame.xml_len]
                a5 = mem64[stack + frame.crc2]
                invoke _zip_write_local

                // Write Central Directory (3 entries)
                a0 = outb
                invoke bb.len
                mem64[stack + frame.cd_off] = r0

                a0 = outb
                addr @a1, s_3mf_fn0
                addr @a2, s_3mf_fn0_end
                a2 -= a1
                addr @a3, s_3mf_ct_end
                addr @t0, s_3mf_ct
                a3 -= t0
                a4 = mem64[stack + frame.crc0]
                a5 = mem64[stack + frame.off0]
                invoke _zip_write_cd

                a0 = outb
                addr @a1, s_3mf_fn1
                addr @a2, s_3mf_fn1_end
                a2 -= a1
                addr @a3, s_3mf_rels_end
                addr @t0, s_3mf_rels
                a3 -= t0
                a4 = mem64[stack + frame.crc1]
                a5 = mem64[stack + frame.off1]
                invoke _zip_write_cd

                a0 = outb
                addr @a1, s_3mf_fn2
                addr @a2, s_3mf_fn2_end
                a2 -= a1
                a3 = mem64[stack + frame.xml_len]
                a4 = mem64[stack + frame.crc2]
                a5 = mem64[stack + frame.off2]
                invoke _zip_write_cd

                a0 = outb
                invoke bb.len
                t0 = mem64[stack + frame.cd_off]
                r0 -= t0
                mem64[stack + frame.cd_len] = r0

                // Write End of Central Directory (22 bytes)
                a0 = outb
                movi @a1, ZIP_SIG_EOCD
                invoke bb.push_u32_le
                a0 = outb
                a1 = 0                  // disk # + start disk
                invoke bb.push_u32_le
                a0 = outb
                a1 = 3                  // entries on disk
                invoke bb.push_u16_le
                a0 = outb
                a1 = 3                  // total entries
                invoke bb.push_u16_le
                a0 = outb
                a1 = mem64[stack + frame.cd_len]
                invoke bb.push_u32_le
                a0 = outb
                a1 = mem64[stack + frame.cd_off]
                invoke bb.push_u32_le
                a0 = outb
                a1 = 0                  // comment len
                invoke bb.push_u16_le

                // Check xbb for XML scratch overflow before releasing temp mmap
                a0 = xbb
                invoke bb.error
                mem64[stack + frame.cd_len] = r0

                // Release temp XML mmap
                a0 = mem64[stack + frame.xml_buf]
                movi @a1, 524288
                invoke linux.munmap

                a0 = outb
                invoke bb.error
                t0 = mem64[stack + frame.cd_len]
                t0 |= r0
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
