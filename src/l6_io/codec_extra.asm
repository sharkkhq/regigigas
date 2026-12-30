// src/l6_io/codec_extra.asm — Layer 6: Native Dual-Arch PLY, Multi-Object Dynamic 3MF & 4-View Engineering SVG Blueprint Exporters
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, src/l6_io/io_util.asm,
//               std/os/vm.asm, std/compress/deflate.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64, pin-safe)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l6_io/io_util.asm" as iou
import "std/os/vm.asm" as vm
import "std/compress/deflate.hydro" as def
import "std/ds/bytebuf.asm" as bb

ZIP_SIG_LFH         = 0x04034B50        // PK\x03\x04
ZIP_SIG_CDH         = 0x02014B50        // PK\x01\x02
ZIP_SIG_EOCD        = 0x06054B50        // PK\x05\x06
F64_THOUSAND        = 0x408F400000000000 // 1000.0 (m -> mm for 3MF)

// Engineering SVG constants
F64_SVG_COS22       = 0x3FEDAB7D7997CB58 // cos(22 deg) = 0.9271838545667874
F64_SVG_INV_SQRT2   = 0x3FE6A09E667F3BCC // 1/sqrt(2)
F64_SVG_INV_SQRT6   = 0x3FDA20BD700C2C3F // 1/sqrt(6)
F64_SVG_SQRT_2_3    = 0x3FEA20BD700C2C3E // sqrt(2/3)
F64_SVG_INV_SQRT3   = 0x3FE279A74590331D // 1/sqrt(3)
F64_SVG_NEG_INV_S3  = 0xBFE279A74590331D // -1/sqrt(3)
F64_SVG_SCALE_SPAN  = 0x406B800000000000 // 220.0 px
F64_SVG_CX_LEFT     = 0x4073400000000000 // 308.0 px
F64_SVG_CX_RIGHT    = 0x408BE00000000000 // 892.0 px
F64_SVG_CY_TOP      = 0x406C200000000000 // 225.0 px
F64_SVG_CY_FRONT    = 0x4084A00000000000 // 660.0 px
F64_SVG_CY_RIGHT    = 0x4083100000000000 // 610.0 px
F64_SVG_MIN_EXT     = 0x3F50624DD2F1A9FC // 1e-3
SVG_EDGE_BOUNDARY   = 0xFFFFFFFF
SVG_EDGE_NONMANI    = 0xFFFFFFFE
SVG_HASH_K0         = 0x9E3779B97F4A7C15
SVG_HASH_K1         = 0xBF58476D1CE4E5B9

// Undirected edge adjacency slot for SVG sharp + silhouette extraction (16 bytes)
struct SvgEdgeSlot, layout=c
	v0_plus1: u32                   // +0  0 = empty, else lo + 1
	v1:       u32                   // +4  hi
	tri_a:    u32                   // +8
	tri_b:    u32                   // +12 SVG_EDGE_BOUNDARY or SVG_EDGE_NONMANI or second tri
end
assert SvgEdgeSlot.SIZE == 16

// Shared projection & scene extent context for SVG blueprint helpers (64 bytes)
struct SvgProjCtx, layout=c
	cx:    u64                      // +0
	cy:    u64                      // +8
	cz:    u64                      // +16
	scale: u64                      // +24
	ext_x: u64                      // +32 W
	ext_y: u64                      // +40 D
	ext_z: u64                      // +48 H
	outb:  u64                      // +56 *ByteBuf
end
assert SvgProjCtx.SIZE == 64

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

// Internal SVG helpers
contract _svg_project_pt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract _svg_emit_line
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _svg_emit_mesh
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

contract _svg_dim_h
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 608
	stack_net 0
end

contract _svg_dim_v
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 608
	stack_net 0
end

contract _svg_emit_dims
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 704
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

// Engineering 4-View Technical SVG Blueprint Header & Templates (1200x900 light sheet)
s_svg_open:
	byte "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1200\" height=\"900\" viewBox=\"0 0 1200 900\">\n"
	byte "<rect width=\"1200\" height=\"900\" fill=\"#f8fafc\"/>\n"
	byte "<rect x=\"16\" y=\"16\" width=\"1168\" height=\"868\" fill=\"#ffffff\" stroke=\"#1e293b\" stroke-width=\"2\"/>\n"
	byte "<line x1=\"600\" y1=\"16\" x2=\"600\" y2=\"884\" stroke=\"#cbd5e1\" stroke-width=\"1\" stroke-dasharray=\"6,4\"/>\n"
	byte "<line x1=\"16\" y1=\"450\" x2=\"1184\" y2=\"450\" stroke=\"#cbd5e1\" stroke-width=\"1\" stroke-dasharray=\"6,4\"/>\n"
	byte "<text x=\"32\" y=\"42\" fill=\"#334155\" font-family=\"monospace\" font-size=\"14\" font-weight=\"bold\">TOP</text>\n"
	byte "<text x=\"616\" y=\"42\" fill=\"#334155\" font-family=\"monospace\" font-size=\"14\" font-weight=\"bold\">ISO</text>\n"
	byte "<text x=\"32\" y=\"476\" fill=\"#334155\" font-family=\"monospace\" font-size=\"14\" font-weight=\"bold\">FRONT</text>\n"
	byte "<text x=\"616\" y=\"476\" fill=\"#334155\" font-family=\"monospace\" font-size=\"14\" font-weight=\"bold\">RIGHT</text>\n"
	byte "<g stroke=\"#0f172a\" stroke-width=\"1.35\" stroke-linecap=\"round\">\n"
s_svg_open_end:

s_svg_l0:     byte "<line x1=\""
s_svg_l0_end:
s_svg_l1:     byte "\" y1=\""
s_svg_l1_end:
s_svg_l2:     byte "\" x2=\""
s_svg_l2_end:
s_svg_l3:     byte "\" y2=\""
s_svg_l3_end:
s_svg_l4:     byte "\"/>\n"
s_svg_l4_end:

s_svg_dim_open:  byte "</g>\n<g stroke=\"#2563eb\" stroke-width=\"0.9\" fill=\"#2563eb\" font-family=\"monospace\" font-size=\"11\">\n"
s_svg_dim_open_end:
s_svg_arr0:      byte "<polygon points=\""
s_svg_arr0_end:
s_svg_arr1:      byte "\" stroke=\"none\"/>\n"
s_svg_arr1_end:
s_svg_txt0:      byte "<text x=\""
s_svg_txt0_end:
s_svg_txt1:      byte "\" y=\""
s_svg_txt1_end:
s_svg_txt2:      byte "\" stroke=\"none\" text-anchor=\"middle\">"
s_svg_txt2_end:
s_svg_txt2l:     byte "\" stroke=\"none\" text-anchor=\"start\">"
s_svg_txt2l_end:
s_svg_txt3:      byte "m</text>\n"
s_svg_txt3_end:

s_svg_tb0:
	byte "</g>\n"
	byte "<g font-family=\"monospace\" fill=\"#0f172a\">\n"
	byte "<rect x=\"616\" y=\"772\" width=\"556\" height=\"100\" fill=\"#f8fafc\" stroke=\"#1e293b\" stroke-width=\"1.5\"/>\n"
	byte "<line x1=\"616\" y1=\"802\" x2=\"1172\" y2=\"802\" stroke=\"#94a3b8\" stroke-width=\"1\"/>\n"
	byte "<text x=\"628\" y=\"792\" font-size=\"13\" font-weight=\"bold\">REGIGIGAS BLUEPRINT</text>\n"
	byte "<text x=\"628\" y=\"824\" font-size=\"11\">BBOX: "
s_svg_tb0_end:
s_svg_tb_x:      byte " x "
s_svg_tb_x_end:
s_svg_tb1:       byte " m</text>\n<text x=\"628\" y=\"844\" font-size=\"11\">V: "
s_svg_tb1_end:
s_svg_tb2:       byte "  F: "
s_svg_tb2_end:
s_svg_tb_wt:     byte "</text>\n<text x=\"628\" y=\"864\" font-size=\"11\" fill=\"#15803d\">STATUS: WATERTIGHT</text>\n"
s_svg_tb_wt_end:
s_svg_tb_op:     byte "</text>\n<text x=\"628\" y=\"864\" font-size=\"11\" fill=\"#b91c1c\">STATUS: OPEN</text>\n"
s_svg_tb_op_end:
s_svg_close:     byte "</g>\n</svg>\n"
s_svg_close_end:

	// 3MF OPC Package Strings (Multi-Object Core 1.2)
s_3mf_fn0:      byte "[Content_Types].xml"
s_3mf_fn0_end:
s_3mf_ct:       byte "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"model\" ContentType=\"application/vnd.ms-package.3dmanufacturing-3dmodel+xml\"/></Types>\n"
s_3mf_ct_end:

s_3mf_fn1:      byte "_rels/.rels"
s_3mf_fn1_end:
s_3mf_rels:     byte "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Target=\"/3D/3dmodel.model\" Id=\"rel0\" Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/></Relationships>\n"
s_3mf_rels_end:

s_3mf_fn2:      byte "3D/3dmodel.model"
s_3mf_fn2_end:
s_3mf_hdr:      byte "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<model unit=\"millimeter\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\"><resources>"
s_3mf_hdr_end:
s_3mf_obj0:     byte "<object id=\""
s_3mf_obj0_end:
s_3mf_obj1:     byte "\" type=\"model\"><mesh><vertices>"
s_3mf_obj1_end:
s_3mf_v0:       byte "<vertex x=\""
s_3mf_v0_end:
s_3mf_v1:       byte "\" y=\""
s_3mf_v1_end:
s_3mf_v2:       byte "\" z=\""
s_3mf_v2_end:
s_3mf_v3:       byte "\"/>"
s_3mf_v3_end:
s_3mf_t_open:   byte "</vertices><triangles>"
s_3mf_t_open_end:
s_3mf_t0:       byte "<triangle v1=\""
s_3mf_t0_end:
s_3mf_t1:       byte "\" v2=\""
s_3mf_t1_end:
s_3mf_t2:       byte "\" v3=\""
s_3mf_t2_end:
s_3mf_obj_end:  byte "</triangles></mesh></object>"
s_3mf_obj_end_end:
s_3mf_bld0:     byte "</resources><build>"
s_3mf_bld0_end:
s_3mf_itm0:     byte "<item objectid=\""
s_3mf_itm0_end:
s_3mf_itm1:     byte "\"/>"
s_3mf_itm1_end:
s_3mf_ftr:      byte "</build></model>\n"
s_3mf_ftr_end:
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
			invoke bb.push_u64_dec
			a0 = outb
			addr @a1, s_ply_h1
			addr @a2, s_ply_h1_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = mem64[stack + frame.tot_f]
			invoke bb.push_u64_dec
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
					a1 = 32
					invoke bb.push_u8

					// R G B
					a1 = col
					a1 &= 0xFF
					a0 = outb
					invoke bb.push_u64_dec
					a0 = outb
					a1 = 32
					invoke bb.push_u8
					a1 = col
					a1 >>= 8
					a1 &= 0xFF
					a0 = outb
					invoke bb.push_u64_dec
					a0 = outb
					a1 = 32
					invoke bb.push_u8
					a1 = col
					a1 >>= 16
					a1 &= 0xFF
					a0 = outb
					invoke bb.push_u64_dec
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

// ---- 2. Engineering 4-View Sharp + Silhouette Vector SVG Blueprint Exporter ----

// _svg_project_pt(arg0=*SvgProjCtx, arg1=q, arg2=*Vec3f64 pt, arg3=*i64 out_sx, arg4=*i64 out_sy)
// Views: q=0 TOP (308,225), q=1 ISO (892,225), q=2 FRONT (308,660), q=3 RIGHT (892,610)
align 4
_svg_project_pt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(dx: u64, dy: u64, dz: u64, px: u64, py: u64, vcx: u64, vcy: u64), align 16
			let ctx @ abi.s0, q @ abi.s1, pt @ abi.s2, out_x @ abi.s3, out_y @ abi.s4
			ctx = a0
			q = a1
			pt = a2
			out_x = a3
			out_y = a4

			a0 = mem64[pt + 0]
			a1 = mem64[ctx + SvgProjCtx.cx]
			invoke fm.sub
			mem64[stack + frame.dx] = r0

			a0 = mem64[pt + 8]
			a1 = mem64[ctx + SvgProjCtx.cy]
			invoke fm.sub
			mem64[stack + frame.dy] = r0

			a0 = mem64[pt + 16]
			a1 = mem64[ctx + SvgProjCtx.cz]
			invoke fm.sub
			mem64[stack + frame.dz] = r0

			if q == 0 then
				// TOP: (dx, dy) @ (308, 225)
				movi @a0, F64_SVG_CX_LEFT
				mem64[stack + frame.vcx] = a0
				movi @a0, F64_SVG_CY_TOP
				mem64[stack + frame.vcy] = a0
				a0 = mem64[stack + frame.dx]
				mem64[stack + frame.px] = a0
				a0 = mem64[stack + frame.dy]
				mem64[stack + frame.py] = a0
			elseif q == 2 then
				// FRONT: (dx, dz) @ (308, 660)
				movi @a0, F64_SVG_CX_LEFT
				mem64[stack + frame.vcx] = a0
				movi @a0, F64_SVG_CY_FRONT
				mem64[stack + frame.vcy] = a0
				a0 = mem64[stack + frame.dx]
				mem64[stack + frame.px] = a0
				a0 = mem64[stack + frame.dz]
				mem64[stack + frame.py] = a0
			elseif q == 3 then
				// RIGHT: (dy, dz) @ (892, 610)
				movi @a0, F64_SVG_CX_RIGHT
				mem64[stack + frame.vcx] = a0
				movi @a0, F64_SVG_CY_RIGHT
				mem64[stack + frame.vcy] = a0
				a0 = mem64[stack + frame.dy]
				mem64[stack + frame.px] = a0
				a0 = mem64[stack + frame.dz]
				mem64[stack + frame.py] = a0
			else
				// ISO: orthonormal projection @ (892, 225)
				// px = (dx + dy)/sqrt(2), py = sqrt(2/3)*dz + (dy - dx)/sqrt(6)
				movi @a0, F64_SVG_CX_RIGHT
				mem64[stack + frame.vcx] = a0
				movi @a0, F64_SVG_CY_TOP
				mem64[stack + frame.vcy] = a0

				a0 = mem64[stack + frame.dx]
				a1 = mem64[stack + frame.dy]
				invoke fm.add
				a0 := r0
				movi @a1, F64_SVG_INV_SQRT2
				invoke fm.mul
				mem64[stack + frame.px] = r0

				a0 = mem64[stack + frame.dy]
				a1 = mem64[stack + frame.dx]
				invoke fm.sub
				a0 := r0
				movi @a1, F64_SVG_INV_SQRT6
				invoke fm.mul
				mem64[stack + frame.py] = r0

				a0 = mem64[stack + frame.dz]
				movi @a1, F64_SVG_SQRT_2_3
				invoke fm.mul
				a1 = r0
				a0 = mem64[stack + frame.py]
				invoke fm.add
				mem64[stack + frame.py] = r0
			end

			// sx = floor(vcx + px * scale + 0.5)
			a0 = mem64[stack + frame.px]
			a1 = mem64[ctx + SvgProjCtx.scale]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.vcx]
			invoke fm.add
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.add
			a0 := r0
			invoke fm.to_i64_trunc
			mem64[out_x] = r0

			// sy = floor(vcy - py * scale + 0.5)
			a0 = mem64[stack + frame.py]
			a1 = mem64[ctx + SvgProjCtx.scale]
			invoke fm.mul
			a1 = r0
			a0 = mem64[stack + frame.vcy]
			invoke fm.sub
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.add
			a0 := r0
			invoke fm.to_i64_trunc
			mem64[out_y] = r0
		end
		ret
	end

// _svg_emit_line(arg0=*ByteBuf outb, arg1=x1, arg2=y1, arg3=x2, arg4=y2)
align 4
_svg_emit_line:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let outb @ abi.s0, lx1 @ abi.s1, ly1 @ abi.s2, lx2 @ abi.s3, ly2 @ abi.s4
			outb = a0
			lx1 = a1
			ly1 = a2
			lx2 = a3
			ly2 = a4

			a0 = outb
			addr @a1, s_svg_l0
			addr @a2, s_svg_l0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = lx1
			invoke bb.push_i64_dec

			a0 = outb
			addr @a1, s_svg_l1
			addr @a2, s_svg_l1_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = ly1
			invoke bb.push_i64_dec

			a0 = outb
			addr @a1, s_svg_l2
			addr @a2, s_svg_l2_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = lx2
			invoke bb.push_i64_dec

			a0 = outb
			addr @a1, s_svg_l3
			addr @a2, s_svg_l3_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = ly2
			invoke bb.push_i64_dec

			a0 = outb
			addr @a1, s_svg_l4
			addr @a2, s_svg_l4_end
			a2 -= a1
			invoke bb.push_bytes
		end
		ret
	end

// _svg_emit_mesh(arg0=*EditMesh mp, arg1=*SvgProjCtx ctx) -> ret0=REGI_OK|err
// Dynamically allocates face normals & undirected edge adjacency via vm.alloc_rw,
// then emits sharp dihedral (<cos 22 deg), boundary, and smooth silhouette edges across all 4 views.
align 4
_svg_emit_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(slab_p: u64, slab_sz: u64, nrm_p: u64, eht_p: u64, eht_cap: u64, eht_mask: u64, tc: u64, i: u64, k: u64, q: u64, lo_v: u64, hi_v: u64, p0: u8[24], p1: u8[24], p2: u8[24], e1: u8[24], e2: u8[24], vdir: u8[24], da: u64, db: u64, sx1: i64, sy1: i64, sx2: i64, sy2: i64, rc: i64), align 16
			let mp @ abi.s0, ctx @ abi.s1, cur @ abi.s2, tmp @ abi.s3, draw @ abi.s4
			mp = a0
			ctx = a1
			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0

			t0 = mem32[mp + abi0.EditMesh.tri_count]
			mem64[stack + frame.tc] = t0
			if t0 >u 0 then
				// eht_cap = next_pow2(tc * 6) >= 32
				a0 = t0
				t1 = 6
				a0 *= t1
				cur = 32
				while cur <u a0 do
					cur <<= 1
				end
				mem64[stack + frame.eht_cap] = cur
				t1 = cur
				t1 -= 1
				mem64[stack + frame.eht_mask] = t1

				// Single slab: normals (tc * 24) + edge hash table (eht_cap * 16)
				t0 = mem64[stack + frame.tc]
				t1 = 24
				t0 *= t1
				t1 = cur
				t1 <<= 4
				t0 += t1
				t0 += 4095
				movi @t1, 0xFFFFFFFFFFFFF000
				t0 &= t1
				mem64[stack + frame.slab_sz] = t0
				a0 = t0
				invoke vm.alloc_rw
				if r0 == 0 then
					t0 = abi0.REGI_ERR_OOM
					mem64[stack + frame.rc] = t0
				else
					mem64[stack + frame.slab_p] = r0
					mem64[stack + frame.nrm_p] = r0
					t0 = mem64[stack + frame.tc]
					t1 = 24
					t0 *= t1
					r0 += t0
					mem64[stack + frame.eht_p] = r0

					// ---- Pass 1: Compute outward unit face normals & build undirected edge adjacency ----
					t0 = 0
					mem64[stack + frame.i] = t0
					t1 = mem64[stack + frame.tc]
					while t0 <u t1 do
						t1 = t0
						t1 <<= 2
						a0 = mem64[mp + abi0.EditMesh.tris_i0]
						cur = mem32[a0 + t1]
						a0 = mem64[mp + abi0.EditMesh.tris_i1]
						tmp = mem32[a0 + t1]
						a0 = mem64[mp + abi0.EditMesh.tris_i2]
						draw = mem32[a0 + t1]

						// Load P0, P1, P2
						a1 = cur
						a1 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						t0 = mem64[a0 + a1]
						mem64[stack + frame.p0 + 0] = t0
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						t0 = mem64[a0 + a1]
						mem64[stack + frame.p0 + 8] = t0
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						t0 = mem64[a0 + a1]
						mem64[stack + frame.p0 + 16] = t0

						a1 = tmp
						a1 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						t0 = mem64[a0 + a1]
						mem64[stack + frame.p1 + 0] = t0
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						t0 = mem64[a0 + a1]
						mem64[stack + frame.p1 + 8] = t0
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						t0 = mem64[a0 + a1]
						mem64[stack + frame.p1 + 16] = t0

						a1 = draw
						a1 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						t0 = mem64[a0 + a1]
						mem64[stack + frame.p2 + 0] = t0
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						t0 = mem64[a0 + a1]
						mem64[stack + frame.p2 + 8] = t0
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						t0 = mem64[a0 + a1]
						mem64[stack + frame.p2 + 16] = t0

						// nrm[i] = normalize((P1 - P0) x (P2 - P0))
						addr_stack @a0, frame.e1
						addr_stack @a1, frame.p1
						addr_stack @a2, frame.p0
						invoke fm.vec3_sub

						addr_stack @a0, frame.e2
						addr_stack @a1, frame.p2
						addr_stack @a2, frame.p0
						invoke fm.vec3_sub

						addr_stack @a0, frame.e1
						addr_stack @a1, frame.e2
						addr_stack @a2, frame.vdir
						invoke fm.vec3_cross

						t0 = mem64[stack + frame.i]
						t1 = 24
						t0 *= t1
						t1 = mem64[stack + frame.nrm_p]
						t0 += t1
						addr_stack @a0, frame.vdir
						a1 = t0
						invoke fm.vec3_norm

						// Insert 3 undirected edges into eht_p
						t0 = 0
						mem64[stack + frame.k] = t0
						while t0 <u 3 do
							if t0 == 0 then
								a0 = cur
								a1 = tmp
							elseif t0 == 1 then
								a0 = tmp
								a1 = draw
							else
								a0 = draw
								a1 = cur
							end

							if a0 ~= a1 then
								if a0 <u a1 then
									mem64[stack + frame.lo_v] = a0
									mem64[stack + frame.hi_v] = a1
								else
									mem64[stack + frame.lo_v] = a1
									mem64[stack + frame.hi_v] = a0
								end

								a0 = mem64[stack + frame.lo_v]
								movi @t1, SVG_HASH_K0
								a0 *= t1
								a1 = mem64[stack + frame.hi_v]
								movi @t1, SVG_HASH_K1
								a1 *= t1
								a0 ^= a1
								a1 = a0
								a1 >>= 33
								a0 ^= a1
								t1 = mem64[stack + frame.eht_mask]
								a0 &= t1

								repeat
									a2 = a0
									a2 <<= 4
									t1 = mem64[stack + frame.eht_p]
									a2 += t1
									t1 = mem32[a2 + SvgEdgeSlot.v0_plus1]
									if t1 == 0 then
										t1 = mem64[stack + frame.lo_v]
										t1 += 1
										mem32[a2 + SvgEdgeSlot.v0_plus1] = t1:32
										t1 = mem64[stack + frame.hi_v]
										mem32[a2 + SvgEdgeSlot.v1] = t1:32
										t1 = mem64[stack + frame.i]
										mem32[a2 + SvgEdgeSlot.tri_a] = t1:32
										movi @t1, SVG_EDGE_BOUNDARY
										mem32[a2 + SvgEdgeSlot.tri_b] = t1:32
										break
									end
									a3 = mem64[stack + frame.lo_v]
									a3 += 1
									if t1 == a3 then
										t1 = mem32[a2 + SvgEdgeSlot.v1]
										a3 = mem64[stack + frame.hi_v]
										if t1 == a3 then
											t1 = mem32[a2 + SvgEdgeSlot.tri_b]
											movi @a3, SVG_EDGE_BOUNDARY
											if t1 == a3 then
												t1 = mem64[stack + frame.i]
												mem32[a2 + SvgEdgeSlot.tri_b] = t1:32
											else
												movi @t1, SVG_EDGE_NONMANI
												mem32[a2 + SvgEdgeSlot.tri_b] = t1:32
											end
											break
										end
									end
									a0 += 1
									t1 = mem64[stack + frame.eht_mask]
									a0 &= t1
								until a0 ~= a0
							end

							t0 = mem64[stack + frame.k]
							t0 += 1
							mem64[stack + frame.k] = t0
						end

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
						t1 = mem64[stack + frame.tc]
					end

					// ---- Pass 2: Emit sharp + boundary + silhouette edges across all 4 views ----
					t0 = 0
					mem64[stack + frame.q] = t0
					while t0 <u 4 do
						// Set view_dir for view q
						if t0 == 0 then
							// TOP: (0, 0, +1)
							a0 = 0
							mem64[stack + frame.vdir + 0] = a0
							mem64[stack + frame.vdir + 8] = a0
							movi @a0, fm.F64_ONE
							mem64[stack + frame.vdir + 16] = a0
						elseif t0 == 2 then
							// FRONT: (0, -1, 0)
							a0 = 0
							mem64[stack + frame.vdir + 0] = a0
							movi @a1, fm.F64_NEG_ONE
							mem64[stack + frame.vdir + 8] = a1
							mem64[stack + frame.vdir + 16] = a0
						elseif t0 == 3 then
							// RIGHT: (+1, 0, 0)
							movi @a1, fm.F64_ONE
							mem64[stack + frame.vdir + 0] = a1
							a0 = 0
							mem64[stack + frame.vdir + 8] = a0
							mem64[stack + frame.vdir + 16] = a0
						else
							// ISO: (1/sqrt(3), -1/sqrt(3), 1/sqrt(3))
							movi @a0, F64_SVG_INV_SQRT3
							mem64[stack + frame.vdir + 0] = a0
							movi @a1, F64_SVG_NEG_INV_S3
							mem64[stack + frame.vdir + 8] = a1
							mem64[stack + frame.vdir + 16] = a0
						end

						t0 = 0
						mem64[stack + frame.i] = t0
						t1 = mem64[stack + frame.eht_cap]
						while t0 <u t1 do
							cur = t0
							cur <<= 4
							t1 = mem64[stack + frame.eht_p]
							cur += t1
							t1 = mem32[cur + SvgEdgeSlot.v0_plus1]
							if t1 ~= 0 then
								draw = 0
								tmp = mem32[cur + SvgEdgeSlot.tri_b]
								movi @a0, SVG_EDGE_NONMANI
								if tmp >=u a0 then
									// Boundary or non-manifold feature edge
									draw = 1
								else
									// Dihedral angle test: dot(n_a, n_b) < cos(22 deg)
									a0 = mem32[cur + SvgEdgeSlot.tri_a]
									t0 = 24
									a0 *= t0
									t1 = mem64[stack + frame.nrm_p]
									a0 += t1
									a1 = tmp
									a1 *= t0
									a1 += t1
									invoke fm.vec3_dot
									a0 := r0
									movi @a1, F64_SVG_COS22
									invoke fm.cmp_lt
									if r0 ~= 0 then
										draw = 1
									else
										// View-dependent smooth silhouette: strict front/back sign transition
										a0 = mem32[cur + SvgEdgeSlot.tri_a]
										t0 = 24
										a0 *= t0
										t1 = mem64[stack + frame.nrm_p]
										a0 += t1
										addr_stack @a1, frame.vdir
										invoke fm.vec3_dot
										mem64[stack + frame.da] = r0

										a0 = tmp
										t0 = 24
										a0 *= t0
										t1 = mem64[stack + frame.nrm_p]
										a0 += t1
										addr_stack @a1, frame.vdir
										invoke fm.vec3_dot
										mem64[stack + frame.db] = r0

										// Check (da > 0 && db <= 0) || (db > 0 && da <= 0)
										a0 = mem64[stack + frame.da]
										a1 = 0
										invoke fm.cmp_gt
										if r0 ~= 0 then
											a0 = mem64[stack + frame.db]
											a1 = 0
											invoke fm.cmp_le
											if r0 ~= 0 then
												draw = 1
											end
										else
											a0 = mem64[stack + frame.db]
											a1 = 0
											invoke fm.cmp_gt
											if r0 ~= 0 then
												a0 = mem64[stack + frame.da]
												a1 = 0
												invoke fm.cmp_le
												if r0 ~= 0 then
													draw = 1
												end
											end
										end
									end
								end

								if draw ~= 0 then
									// Project v0 and v1 into current view q
									a1 = mem32[cur + SvgEdgeSlot.v0_plus1]
									a1 -= 1
									a1 <<= 3
									a0 = mem64[mp + abi0.EditMesh.verts_x]
									t0 = mem64[a0 + a1]
									mem64[stack + frame.p0 + 0] = t0
									a0 = mem64[mp + abi0.EditMesh.verts_y]
									t0 = mem64[a0 + a1]
									mem64[stack + frame.p0 + 8] = t0
									a0 = mem64[mp + abi0.EditMesh.verts_z]
									t0 = mem64[a0 + a1]
									mem64[stack + frame.p0 + 16] = t0

									a1 = mem32[cur + SvgEdgeSlot.v1]
									a1 <<= 3
									a0 = mem64[mp + abi0.EditMesh.verts_x]
									t0 = mem64[a0 + a1]
									mem64[stack + frame.p1 + 0] = t0
									a0 = mem64[mp + abi0.EditMesh.verts_y]
									t0 = mem64[a0 + a1]
									mem64[stack + frame.p1 + 8] = t0
									a0 = mem64[mp + abi0.EditMesh.verts_z]
									t0 = mem64[a0 + a1]
									mem64[stack + frame.p1 + 16] = t0

									a0 = ctx
									a1 = mem64[stack + frame.q]
									addr_stack @a2, frame.p0
									addr_stack @a3, frame.sx1
									addr_stack @a4, frame.sy1
									invoke _svg_project_pt

									a0 = ctx
									a1 = mem64[stack + frame.q]
									addr_stack @a2, frame.p1
									addr_stack @a3, frame.sx2
									addr_stack @a4, frame.sy2
									invoke _svg_project_pt

									// Skip zero-length projected lines (edges collinear with view ray)
									a1 = mem64[stack + frame.sx1]
									a2 = mem64[stack + frame.sy1]
									a3 = mem64[stack + frame.sx2]
									a4 = mem64[stack + frame.sy2]
									t0 = 0
									if a1 ~= a3 then
										t0 = 1
									elseif a2 ~= a4 then
										t0 = 1
									end
									if t0 ~= 0 then
										a0 = mem64[ctx + SvgProjCtx.outb]
										invoke _svg_emit_line
									end
								end
							end

							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
							t1 = mem64[stack + frame.eht_cap]
						end

						t0 = mem64[stack + frame.q]
						t0 += 1
						mem64[stack + frame.q] = t0
					end

					a0 = mem64[stack + frame.slab_p]
					a1 = mem64[stack + frame.slab_sz]
					invoke vm.free
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// _svg_dim_h(arg0=*ByteBuf, arg1=dx0, arg2=dx1, arg3=y_model, arg4=label_char, arg5=val_f64)
// Draws blue horizontal dimension extension lines, dimension line, arrowheads, and numeric label.
align 4
_svg_dim_h:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(lbl: u64, valf: u64), align 16
			let outb @ abi.s0, dx0 @ abi.s1, dx1 @ abi.s2, ym @ abi.s3, yd @ abi.s4
			outb = a0
			dx0 = a1
			dx1 = a2
			ym = a3
			mem64[stack + frame.lbl] = a4
			mem64[stack + frame.valf] = a5
			yd = ym
			yd += 26

			// Extension lines
			a0 = outb
			a1 = dx0
			a2 = ym
			a2 += 4
			a3 = dx0
			a4 = yd
			a4 += 5
			invoke _svg_emit_line

			a0 = outb
			a1 = dx1
			a2 = ym
			a2 += 4
			a3 = dx1
			a4 = yd
			a4 += 5
			invoke _svg_emit_line

			// Main dimension line
			a0 = outb
			a1 = dx0
			a2 = yd
			a3 = dx1
			a4 = yd
			invoke _svg_emit_line

			// Left arrowhead: (dx0,yd) (dx0+7,yd-3) (dx0+7,yd+3)
			a0 = outb
			addr @a1, s_svg_arr0
			addr @a2, s_svg_arr0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = dx0
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = yd
			invoke bb.push_i64_dec
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = dx0
			a1 += 7
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = yd
			a1 -= 3
			invoke bb.push_i64_dec
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = dx0
			a1 += 7
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = yd
			a1 += 3
			invoke bb.push_i64_dec
			a0 = outb
			addr @a1, s_svg_arr1
			addr @a2, s_svg_arr1_end
			a2 -= a1
			invoke bb.push_bytes

			// Right arrowhead: (dx1,yd) (dx1-7,yd-3) (dx1-7,yd+3)
			a0 = outb
			addr @a1, s_svg_arr0
			addr @a2, s_svg_arr0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = dx1
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = yd
			invoke bb.push_i64_dec
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = dx1
			a1 -= 7
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = yd
			a1 -= 3
			invoke bb.push_i64_dec
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = dx1
			a1 -= 7
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = yd
			a1 += 3
			invoke bb.push_i64_dec
			a0 = outb
			addr @a1, s_svg_arr1
			addr @a2, s_svg_arr1_end
			a2 -= a1
			invoke bb.push_bytes

			// Numeric dimension callout centered above dimension line
			a0 = outb
			addr @a1, s_svg_txt0
			addr @a2, s_svg_txt0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			t0 = dx0
			t0 += dx1
			t0 >>= 1
			a1 = t0
			invoke bb.push_i64_dec
			a0 = outb
			addr @a1, s_svg_txt1
			addr @a2, s_svg_txt1_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = yd
			a1 -= 5
			invoke bb.push_i64_dec
			a0 = outb
			addr @a1, s_svg_txt2
			addr @a2, s_svg_txt2_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = mem64[stack + frame.lbl]
			invoke bb.push_u8
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = mem64[stack + frame.valf]
			invoke iou.push_f64_short
			a0 = outb
			addr @a1, s_svg_txt3
			addr @a2, s_svg_txt3_end
			a2 -= a1
			invoke bb.push_bytes
		end
		ret
	end

// _svg_dim_v(arg0=*ByteBuf, arg1=y0, arg2=y1, arg3=x_model, arg4=label_char, arg5=val_f64)
// Draws blue vertical dimension extension lines, dimension line, arrowheads, and numeric label.
align 4
_svg_dim_v:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(lbl: u64, valf: u64), align 16
			let outb @ abi.s0, y0 @ abi.s1, y1 @ abi.s2, xm @ abi.s3, xd @ abi.s4
			outb = a0
			y0 = a1
			y1 = a2
			xm = a3
			mem64[stack + frame.lbl] = a4
			mem64[stack + frame.valf] = a5
			xd = xm
			xd += 26

			// Extension lines
			a0 = outb
			a1 = xm
			a1 += 4
			a2 = y0
			a3 = xd
			a3 += 5
			a4 = y0
			invoke _svg_emit_line

			a0 = outb
			a1 = xm
			a1 += 4
			a2 = y1
			a3 = xd
			a3 += 5
			a4 = y1
			invoke _svg_emit_line

			// Main vertical dimension line
			a0 = outb
			a1 = xd
			a2 = y0
			a3 = xd
			a4 = y1
			invoke _svg_emit_line

			// Top arrowhead: (xd,y0) (xd-3,y0+7) (xd+3,y0+7)
			a0 = outb
			addr @a1, s_svg_arr0
			addr @a2, s_svg_arr0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = xd
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = y0
			invoke bb.push_i64_dec
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = xd
			a1 -= 3
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = y0
			a1 += 7
			invoke bb.push_i64_dec
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = xd
			a1 += 3
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = y0
			a1 += 7
			invoke bb.push_i64_dec
			a0 = outb
			addr @a1, s_svg_arr1
			addr @a2, s_svg_arr1_end
			a2 -= a1
			invoke bb.push_bytes

			// Bottom arrowhead: (xd,y1) (xd-3,y1-7) (xd+3,y1-7)
			a0 = outb
			addr @a1, s_svg_arr0
			addr @a2, s_svg_arr0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = xd
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = y1
			invoke bb.push_i64_dec
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = xd
			a1 -= 3
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = y1
			a1 -= 7
			invoke bb.push_i64_dec
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = xd
			a1 += 3
			invoke bb.push_i64_dec
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = y1
			a1 -= 7
			invoke bb.push_i64_dec
			a0 = outb
			addr @a1, s_svg_arr1
			addr @a2, s_svg_arr1_end
			a2 -= a1
			invoke bb.push_bytes

			// Callout label to right of vertical line
			a0 = outb
			addr @a1, s_svg_txt0
			addr @a2, s_svg_txt0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = xd
			a1 += 7
			invoke bb.push_i64_dec
			a0 = outb
			addr @a1, s_svg_txt1
			addr @a2, s_svg_txt1_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			t0 = y0
			t0 += y1
			t0 >>= 1
			t0 += 4
			a1 = t0
			invoke bb.push_i64_dec
			a0 = outb
			addr @a1, s_svg_txt2l
			addr @a2, s_svg_txt2l_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = mem64[stack + frame.lbl]
			invoke bb.push_u8
			a0 = outb
			a1 = 32
			invoke bb.push_u8
			a0 = outb
			a1 = mem64[stack + frame.valf]
			invoke iou.push_f64_short
			a0 = outb
			addr @a1, s_svg_txt3
			addr @a2, s_svg_txt3_end
			a2 -= a1
			invoke bb.push_bytes
		end
		ret
	end

// _svg_emit_dims(arg0=*SvgProjCtx ctx)
// Emits W, D, H dimension callouts on TOP, FRONT, and RIGHT views.
align 4
_svg_emit_dims:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let ctx @ abi.s0, outb @ abi.s1, hw @ abi.s2, hd @ abi.s3, hh @ abi.s4
			ctx = a0
			outb = mem64[ctx + SvgProjCtx.outb]

			// Compute half-pixel spans: hw, hd, hh
			a0 = mem64[ctx + SvgProjCtx.ext_x]
			a1 = mem64[ctx + SvgProjCtx.scale]
			invoke fm.mul
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.add
			a0 := r0
			invoke fm.to_i64_trunc
			hw = r0

			a0 = mem64[ctx + SvgProjCtx.ext_y]
			a1 = mem64[ctx + SvgProjCtx.scale]
			invoke fm.mul
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.add
			a0 := r0
			invoke fm.to_i64_trunc
			hd = r0

			a0 = mem64[ctx + SvgProjCtx.ext_z]
			a1 = mem64[ctx + SvgProjCtx.scale]
			invoke fm.mul
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.add
			a0 := r0
			invoke fm.to_i64_trunc
			hh = r0

			// Open blue dimensions group
			a0 = outb
			addr @a1, s_svg_dim_open
			addr @a2, s_svg_dim_open_end
			a2 -= a1
			invoke bb.push_bytes

			// TOP view (center 308, 225): W horizontal, D vertical
			a0 = outb
			a1 = 308
			a1 -= hw
			a2 = 308
			a2 += hw
			a3 = 225
			a3 += hd
			a4 = 'W'
			a5 = mem64[ctx + SvgProjCtx.ext_x]
			invoke _svg_dim_h

			a0 = outb
			a1 = 225
			a1 -= hd
			a2 = 225
			a2 += hd
			a3 = 308
			a3 += hw
			a4 = 'D'
			a5 = mem64[ctx + SvgProjCtx.ext_y]
			invoke _svg_dim_v

			// FRONT view (center 308, 660): W horizontal, H vertical
			a0 = outb
			a1 = 308
			a1 -= hw
			a2 = 308
			a2 += hw
			a3 = 660
			a3 += hh
			a4 = 'W'
			a5 = mem64[ctx + SvgProjCtx.ext_x]
			invoke _svg_dim_h

			a0 = outb
			a1 = 660
			a1 -= hh
			a2 = 660
			a2 += hh
			a3 = 308
			a3 += hw
			a4 = 'H'
			a5 = mem64[ctx + SvgProjCtx.ext_z]
			invoke _svg_dim_v

			// RIGHT view (center 892, 610): D horizontal, H vertical
			a0 = outb
			a1 = 892
			a1 -= hd
			a2 = 892
			a2 += hd
			a3 = 610
			a3 += hh
			a4 = 'D'
			a5 = mem64[ctx + SvgProjCtx.ext_y]
			invoke _svg_dim_h

			a0 = outb
			a1 = 610
			a1 -= hh
			a2 = 610
			a2 += hh
			a3 = 892
			a3 += hd
			a4 = 'H'
			a5 = mem64[ctx + SvgProjCtx.ext_z]
			invoke _svg_dim_v
		end
		ret
	end

// export_svg(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out) -> ret0=REGI_OK / error
// Emits a 1200x900 4-view (TOP, ISO, FRONT, RIGHT) light-background technical SVG blueprint
// with sharp dihedral + smooth silhouette edges, blue dimension callouts, and an ISO title block.
align 4
export_svg:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tmp_inv: u8[96], ctx: u8[64], min_x: u64, min_y: u64, min_z: u64, max_x: u64, max_y: u64, max_z: u64, mi: u64, tot_v: u64, tot_f: u64, all_wt: u64, rc: i64), align 16
			let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, invp @ abi.s3, ctxp @ abi.s4
			arr = a0
			cnt = a1
			outb = a2
			addr_stack @invp, frame.tmp_inv
			addr_stack @ctxp, frame.ctx

			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0
			t0 = 0
			mem64[stack + frame.tot_v] = t0
			mem64[stack + frame.tot_f] = t0
			t0 = 1
			mem64[stack + frame.all_wt] = t0

			// 1. Emit 1200x900 technical blueprint sheet header
			a0 = outb
			addr @a1, s_svg_open
			addr @a2, s_svg_open_end
			a2 -= a1
			invoke bb.push_bytes

			// 2. Compute combined scene AABB, total V/F, and watertight status
			movi @t0, fm.F64_POS_INF
			mem64[stack + frame.min_x] = t0
			mem64[stack + frame.min_y] = t0
			mem64[stack + frame.min_z] = t0
			movi @t0, fm.F64_NEG_INF
			mem64[stack + frame.max_x] = t0
			mem64[stack + frame.max_y] = t0
			mem64[stack + frame.max_z] = t0

			t0 = 0
			mem64[stack + frame.mi] = t0
			while t0 <u cnt do
				t1 = t0
				t1 <<= 3
				a0 = mem64[arr + t1]
				a1 = invp
				invoke em.compute_invariants

				a0 = mem32[invp + abi0.MeshInvariants.v_count]
				a1 = mem64[stack + frame.tot_v]
				a1 += a0
				mem64[stack + frame.tot_v] = a1

				a0 = mem32[invp + abi0.MeshInvariants.f_count]
				a1 = mem64[stack + frame.tot_f]
				a1 += a0
				mem64[stack + frame.tot_f] = a1

				a0 = mem32[invp + abi0.MeshInvariants.watertight]
				if a0 == 0 then
					a1 = 0
					mem64[stack + frame.all_wt] = a1
				end

				a0 = mem64[stack + frame.min_x]
				a1 = mem64[invp + abi0.MeshInvariants.bbox_min_x]
				invoke fm.min
				mem64[stack + frame.min_x] = r0

				a0 = mem64[stack + frame.min_y]
				a1 = mem64[invp + abi0.MeshInvariants.bbox_min_y]
				invoke fm.min
				mem64[stack + frame.min_y] = r0

				a0 = mem64[stack + frame.min_z]
				a1 = mem64[invp + abi0.MeshInvariants.bbox_min_z]
				invoke fm.min
				mem64[stack + frame.min_z] = r0

				a0 = mem64[stack + frame.max_x]
				a1 = mem64[invp + abi0.MeshInvariants.bbox_max_x]
				invoke fm.max
				mem64[stack + frame.max_x] = r0

				a0 = mem64[stack + frame.max_y]
				a1 = mem64[invp + abi0.MeshInvariants.bbox_max_y]
				invoke fm.max
				mem64[stack + frame.max_y] = r0

				a0 = mem64[stack + frame.max_z]
				a1 = mem64[invp + abi0.MeshInvariants.bbox_max_z]
				invoke fm.max
				mem64[stack + frame.max_z] = r0

				t0 = mem64[stack + frame.mi]
				t0 += 1
				mem64[stack + frame.mi] = t0
			end

			// 3. Populate SvgProjCtx: center, extents (W, D, H), uniform scale = 220 / max_ext
			mem64[ctxp + SvgProjCtx.outb] = outb

			a0 = mem64[stack + frame.min_x]
			a1 = mem64[stack + frame.max_x]
			invoke fm.add
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			mem64[ctxp + SvgProjCtx.cx] = r0

			a0 = mem64[stack + frame.min_y]
			a1 = mem64[stack + frame.max_y]
			invoke fm.add
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			mem64[ctxp + SvgProjCtx.cy] = r0

			a0 = mem64[stack + frame.min_z]
			a1 = mem64[stack + frame.max_z]
			invoke fm.add
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			mem64[ctxp + SvgProjCtx.cz] = r0

			a0 = mem64[stack + frame.max_x]
			a1 = mem64[stack + frame.min_x]
			invoke fm.sub
			mem64[ctxp + SvgProjCtx.ext_x] = r0

			a0 = mem64[stack + frame.max_y]
			a1 = mem64[stack + frame.min_y]
			invoke fm.sub
			mem64[ctxp + SvgProjCtx.ext_y] = r0

			a0 = mem64[stack + frame.max_z]
			a1 = mem64[stack + frame.min_z]
			invoke fm.sub
			mem64[ctxp + SvgProjCtx.ext_z] = r0

			a0 = mem64[ctxp + SvgProjCtx.ext_x]
			a1 = mem64[ctxp + SvgProjCtx.ext_y]
			invoke fm.max
			a0 := r0
			a1 = mem64[ctxp + SvgProjCtx.ext_z]
			invoke fm.max
			a0 := r0
			movi @a1, F64_SVG_MIN_EXT
			invoke fm.max
			a1 = r0
			movi @a0, F64_SVG_SCALE_SPAN
			invoke fm.div
			mem64[ctxp + SvgProjCtx.scale] = r0

			// 4. Emit sharp + silhouette edges for each mesh across all 4 views
			t0 = 0
			mem64[stack + frame.mi] = t0
			while t0 <u cnt do
				t1 = t0
				t1 <<= 3
				a0 = mem64[arr + t1]
				a1 = ctxp
				invoke _svg_emit_mesh
				if r0 ~= 0 then
					mem64[stack + frame.rc] = r0
					break
				end

				t0 = mem64[stack + frame.mi]
				t0 += 1
				mem64[stack + frame.mi] = t0
			end

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// 5. Emit blue engineering dimensions (W, D, H) on TOP, FRONT, RIGHT views
				a0 = ctxp
				invoke _svg_emit_dims

				// 6. Emit ISO title block (bottom-right)
				a0 = outb
				addr @a1, s_svg_tb0
				addr @a2, s_svg_tb0_end
				a2 -= a1
				invoke bb.push_bytes

				a0 = outb
				a1 = mem64[ctxp + SvgProjCtx.ext_x]
				invoke iou.push_f64_short
				a0 = outb
				addr @a1, s_svg_tb_x
				addr @a2, s_svg_tb_x_end
				a2 -= a1
				invoke bb.push_bytes
				a0 = outb
				a1 = mem64[ctxp + SvgProjCtx.ext_y]
				invoke iou.push_f64_short
				a0 = outb
				addr @a1, s_svg_tb_x
				addr @a2, s_svg_tb_x_end
				a2 -= a1
				invoke bb.push_bytes
				a0 = outb
				a1 = mem64[ctxp + SvgProjCtx.ext_z]
				invoke iou.push_f64_short

				a0 = outb
				addr @a1, s_svg_tb1
				addr @a2, s_svg_tb1_end
				a2 -= a1
				invoke bb.push_bytes
				a0 = outb
				a1 = mem64[stack + frame.tot_v]
				invoke bb.push_u64_dec

				a0 = outb
				addr @a1, s_svg_tb2
				addr @a2, s_svg_tb2_end
				a2 -= a1
				invoke bb.push_bytes
				a0 = outb
				a1 = mem64[stack + frame.tot_f]
				invoke bb.push_u64_dec

				a0 = outb
				t1 = mem64[stack + frame.all_wt]
				if t1 ~= 0 then
					addr @a1, s_svg_tb_wt
					addr @a2, s_svg_tb_wt_end
				else
					addr @a1, s_svg_tb_op
					addr @a2, s_svg_tb_op_end
				end
				a2 -= a1
				invoke bb.push_bytes

				a0 = outb
				addr @a1, s_svg_close
				addr @a2, s_svg_close_end
				a2 -= a1
				invoke bb.push_bytes

				a0 = outb
				invoke bb.error
				if r0 ~= 0 then
					t0 = abi0.REGI_ERR_CAP
					mem64[stack + frame.rc] = t0
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- 3. Multi-Object Dynamic 3MF (3D Manufacturing Format) ZIP Container Helpers & Exporter ----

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
// Writes a valid multi-object 3MF Core 1.2 ZIP package with dynamically sized XML scratch allocation
// (zero hardcoded cap!) and one distinct <object id="N"> + <item objectid="N"/> per input mesh.
align 4
export_3mf:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(xml_bb: u8[32], xml_buf: u64, xml_cap: u64, xml_len: u64, mi: u64, i: u64, tot_v: u64, tot_f: u64, crc0: u64, crc1: u64, crc2: u64, off0: u64, off1: u64, off2: u64, cd_off: u64, cd_len: u64), align 16
			let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, xbb @ abi.s4
			arr = a0
			cnt = a1
			outb = a2
			addr_stack @xbb, frame.xml_bb

			// 1. Dynamically compute required XML buffer size from total vertex/triangle/part counts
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

			// xml_cap = page_align(tot_v*128 + tot_f*80 + cnt*192 + 8192)
			t0 = mem64[stack + frame.tot_v]
			t0 <<= 7                    // * 128 bytes/vertex
			t1 = mem64[stack + frame.tot_f]
			a0 = 80
			t1 *= a0                    // * 80 bytes/triangle
			t0 += t1
			t1 = cnt
			a0 = 192
			t1 *= a0                    // * 192 bytes/object wrapper + build item
			t0 += t1
			movi @t1, 12287             // 8192 overhead + 4095 page align
			t0 += t1
			movi @t1, 0xFFFFFFFFFFFFF000
			t0 &= t1
			mem64[stack + frame.xml_cap] = t0

			a0 = t0
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				mem64[stack + frame.xml_buf] = r0
				a1 = r0
				a0 = xbb
				a2 = mem64[stack + frame.xml_cap]
				invoke bb.init

				// 2. Build multi-object 3D/3dmodel.model XML (mm = m * 1000.0)
				a0 = xbb
				addr @a1, s_3mf_hdr
				addr @a2, s_3mf_hdr_end
				a2 -= a1
				invoke bb.push_bytes

				t0 = 0
				mem64[stack + frame.mi] = t0
				while t0 <u cnt do
					t1 = t0
					t1 <<= 3
					mp = mem64[arr + t1]

					// <object id="<mi+1>" type="model"><mesh><vertices>
					a0 = xbb
					addr @a1, s_3mf_obj0
					addr @a2, s_3mf_obj0_end
					a2 -= a1
					invoke bb.push_bytes
					a0 = xbb
					a1 = mem64[stack + frame.mi]
					a1 += 1
					invoke bb.push_u64_dec
					a0 = xbb
					addr @a1, s_3mf_obj1
					addr @a2, s_3mf_obj1_end
					a2 -= a1
					invoke bb.push_bytes

					// Emit vertices for this object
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
						invoke fm.mul
						a0 := r0
						invoke fm.canon_zero
						a1 = r0
						a0 = xbb
						invoke iou.push_f64_short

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
						invoke fm.mul
						a0 := r0
						invoke fm.canon_zero
						a1 = r0
						a0 = xbb
						invoke iou.push_f64_short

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
						invoke fm.mul
						a0 := r0
						invoke fm.canon_zero
						a1 = r0
						a0 = xbb
						invoke iou.push_f64_short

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

					a0 = xbb
					addr @a1, s_3mf_t_open
					addr @a2, s_3mf_t_open_end
					a2 -= a1
					invoke bb.push_bytes

					// Emit triangles for this object (local 0-based indices!)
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
						a0 = xbb
						invoke bb.push_u64_dec

						a0 = xbb
						addr @a1, s_3mf_t1
						addr @a2, s_3mf_t1_end
						a2 -= a1
						invoke bb.push_bytes
						t1 = mem64[stack + frame.i]
						t1 <<= 2
						a0 = mem64[mp + abi0.EditMesh.tris_i1]
						a1 = mem32[a0 + t1]
						a0 = xbb
						invoke bb.push_u64_dec

						a0 = xbb
						addr @a1, s_3mf_t2
						addr @a2, s_3mf_t2_end
						a2 -= a1
						invoke bb.push_bytes
						t1 = mem64[stack + frame.i]
						t1 <<= 2
						a0 = mem64[mp + abi0.EditMesh.tris_i2]
						a1 = mem32[a0 + t1]
						a0 = xbb
						invoke bb.push_u64_dec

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

					a0 = xbb
					addr @a1, s_3mf_obj_end
					addr @a2, s_3mf_obj_end_end
					a2 -= a1
					invoke bb.push_bytes

					t0 = mem64[stack + frame.mi]
					t0 += 1
					mem64[stack + frame.mi] = t0
				end

				// Emit </resources><build><item objectid="1"/>...</build></model>\n
				a0 = xbb
				addr @a1, s_3mf_bld0
				addr @a2, s_3mf_bld0_end
				a2 -= a1
				invoke bb.push_bytes

				t0 = 0
				mem64[stack + frame.mi] = t0
				while t0 <u cnt do
					a0 = xbb
					addr @a1, s_3mf_itm0
					addr @a2, s_3mf_itm0_end
					a2 -= a1
					invoke bb.push_bytes
					a0 = xbb
					a1 = mem64[stack + frame.mi]
					a1 += 1
					invoke bb.push_u64_dec
					a0 = xbb
					addr @a1, s_3mf_itm1
					addr @a2, s_3mf_itm1_end
					a2 -= a1
					invoke bb.push_bytes

					t0 = mem64[stack + frame.mi]
					t0 += 1
					mem64[stack + frame.mi] = t0
				end

				a0 = xbb
				addr @a1, s_3mf_ftr
				addr @a2, s_3mf_ftr_end
				a2 -= a1
				invoke bb.push_bytes

				a0 = xbb
				invoke bb.len
				mem64[stack + frame.xml_len] = r0

				// Compute IEEE CRC-32 for all 3 ZIP entries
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

				// Check xbb for XML scratch overflow before releasing dynamic mmap
				a0 = xbb
				invoke bb.error
				mem64[stack + frame.cd_len] = r0

				// Release dynamic XML buffer
				a0 = mem64[stack + frame.xml_buf]
				a1 = mem64[stack + frame.xml_cap]
				invoke vm.free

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
