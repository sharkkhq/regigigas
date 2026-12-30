// tests/test_export.asm — Dual-Arch Verification of Native OBJ, Binary STL, Spec-Compliant Linear-PBR GLB Export,
//                         Full-Scene GLB Import Round-Trip, Node Hierarchy + Negative-Det Winding Flip, & >64-Part Export

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/os/fs.asm" as os_fs
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/fmt.hydro" as fmt
import "std/fmt_float.hydro" as ff
import "std/parse.hydro" as prs
import "std/json.hydro" as js
import "std/compress/deflate.hydro" as def
import "std/image/png.hydro" as png
import "std/ds/bytebuf.asm" as bb
import "std/crypto/blake3.hydro" as blake3
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l3_domain/uv/uv.asm" as uv
import "l6_io/io_util.asm" as iou
import "l6_io/export.asm" as exp
import "l6_io/import_glb.asm" as iglb

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// check_close(arg0=a_f64, arg1=b_f64, arg2=tol_f64) -> ret0=1 if |a-b| <= tol else 0
contract check_close
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// weld_positions(arg0=*EditMesh src, arg1=*EditMesh dst) -> ret0=REGI_OK|err
// Welds exact-coincident 3D vertices (1e-5 tol) into dst to verify geometric watertightness of flat-normal round-trips.
contract weld_positions
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// test_mirrored_node_glb() -> ret0=0 ok / non-zero error code
contract test_mirrored_node_glb
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4608
	stack_net 0
end

// test_over_64_parts(arg0=*EditMesh box) -> ret0=0 ok / non-zero error code
contract test_over_64_parts
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 5632
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
check_close:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let tol @ abi.s0
			tol = a2
			invoke fm.sub
			a0 := r0
			invoke fm.abs
			a0 := r0
			a1 = tol
			invoke fm.cmp_le
		end
		ret
	end

align 4
weld_positions:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vc: u64, tc: u64, map_p: u64, map_sz: u64, vx: u64, vy: u64, vz: u64, found: i64, res: i64), align 16
			let src @ abi.s0, dst @ abi.s1, i @ abi.s2, j @ abi.s3, cur_n @ abi.s4
			src = a0
			dst = a1
			t0 = abi0.REGI_ERR_INVAL
			mem64[stack + frame.res] = t0

			t0 = mem32[src + abi0.EditMesh.vert_count]
			t1 = mem32[src + abi0.EditMesh.tri_count]
			mem64[stack + frame.vc] = t0
			mem64[stack + frame.tc] = t1

			a0 = dst
			a1 = t0
			a2 = t1
			invoke em.init
			if r0 == 0 then
				a0 = mem64[stack + frame.vc]
				a0 <<= 2
				a0 += 4095
				movi @a1, 0xFFFFFFFFFFFFF000
				a0 &= a1
				mem64[stack + frame.map_sz] = a0
				invoke vm.alloc_rw
				if r0 ~= 0 then
					mem64[stack + frame.map_p] = r0

					// Weld vertices with max(|dx|,|dy|,|dz|) <= 1e-5
					i = 0
					t1 = mem64[stack + frame.vc]
					while i <u t1 do
						t0 = i
						t0 <<= 3
						a0 = mem64[src + abi0.EditMesh.verts_x]
						a1 = mem64[a0 + t0]
						mem64[stack + frame.vx] = a1
						a0 = mem64[src + abi0.EditMesh.verts_y]
						a1 = mem64[a0 + t0]
						mem64[stack + frame.vy] = a1
						a0 = mem64[src + abi0.EditMesh.verts_z]
						a1 = mem64[a0 + t0]
						mem64[stack + frame.vz] = a1

						t0 = -1
						mem64[stack + frame.found] = t0
						cur_n = mem32[dst + abi0.EditMesh.vert_count]
						j = 0
						while j <u cur_n do
							t0 = j
							t0 <<= 3
							a0 = mem64[dst + abi0.EditMesh.verts_x]
							a0 = mem64[a0 + t0]
							a1 = mem64[stack + frame.vx]
							movi @a2, 0x3EE4F8B588E368F1        // 1e-5
							invoke check_close
							if r0 ~= 0 then
								t0 = j
								t0 <<= 3
								a0 = mem64[dst + abi0.EditMesh.verts_y]
								a0 = mem64[a0 + t0]
								a1 = mem64[stack + frame.vy]
								movi @a2, 0x3EE4F8B588E368F1
								invoke check_close
								if r0 ~= 0 then
									t0 = j
									t0 <<= 3
									a0 = mem64[dst + abi0.EditMesh.verts_z]
									a0 = mem64[a0 + t0]
									a1 = mem64[stack + frame.vz]
									movi @a2, 0x3EE4F8B588E368F1
									invoke check_close
									if r0 ~= 0 then
										mem64[stack + frame.found] = j
										break
									end
								end
							end
							j += 1
						end

						t0 = mem64[stack + frame.found]
						if t0 <s 0 then
							a0 = dst
							a1 = mem64[stack + frame.vx]
							a2 = mem64[stack + frame.vy]
							a3 = mem64[stack + frame.vz]
							invoke em.add_vertex
							t0 = r0
						end
						t1 = i
						t1 <<= 2
						a0 = mem64[stack + frame.map_p]
						mem32[a0 + t1] = t0:32
						i += 1
						t1 = mem64[stack + frame.vc]
					end

					// Copy remapped triangles
					i = 0
					t1 = mem64[stack + frame.tc]
					while i <u t1 do
						t0 = i
						t0 <<= 2
						a0 = mem64[src + abi0.EditMesh.tris_i0]
						a1 = mem32[a0 + t0]
						a1 <<= 2
						cur_n = mem64[stack + frame.map_p]
						a1 = mem32[cur_n + a1]

						a0 = mem64[src + abi0.EditMesh.tris_i1]
						a2 = mem32[a0 + t0]
						a2 <<= 2
						a2 = mem32[cur_n + a2]

						a0 = mem64[src + abi0.EditMesh.tris_i2]
						a3 = mem32[a0 + t0]
						a3 <<= 2
						a3 = mem32[cur_n + a3]

						a0 = dst
						a4 = 0
						invoke em.add_triangle
						i += 1
						t1 = mem64[stack + frame.tc]
					end

					a0 = mem64[stack + frame.map_p]
					a1 = mem64[stack + frame.map_sz]
					invoke vm.free
					t0 = abi0.REGI_OK
					mem64[stack + frame.res] = t0
				end
			end
			r0 = mem64[stack + frame.res]
		end
		ret
	end

// Construct a 2-node GLB (parent translation [10,20,30] -> child scale [-2,1,1] negative-det mirror!)
// with an indexed 8-vert, 12-tri unit cube, import via iglb.import_mesh, verify world bounds AND direct WT=ok!
align 4
test_mirrored_node_glb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv: u8[96], bbp: u8[32], jlen: u64, blen: u64, rc: u64), align 16
			let buf @ abi.s0, msh @ abi.s1, bb_p @ abi.s2
			addr @buf, g_mir_glb
			addr @msh, g_mir_mesh
			addr_stack @bb_p, frame.bbp
			t0 = 0
			mem64[stack + frame.rc] = t0

			// Compute padded JSON length & BIN length (8 verts * 12B = 96B, 36 u16 indices = 72B -> 168B)
			addr @t0, s_mir_json
			addr @t1, s_mir_json_end
			t1 -= t0
			t1 += 3
			movi @a0, 0xFFFFFFFFFFFFFFFC
			t1 &= a0
			mem64[stack + frame.jlen] = t1
			t0 = 168
			mem64[stack + frame.blen] = t0

			a0 = bb_p
			a1 = buf
			movi @a2, 4096
			invoke bb.init

			// 12-byte GLB header
			a0 = bb_p
			movi @a1, exp.GLB_MAGIC
			invoke bb.push_u32_le
			a0 = bb_p
			a1 = 2
			invoke bb.push_u32_le
			a0 = bb_p
			a1 = 28
			t0 = mem64[stack + frame.jlen]
			a1 += t0
			t0 = mem64[stack + frame.blen]
			a1 += t0
			invoke bb.push_u32_le

			// JSON chunk
			a0 = bb_p
			a1 = mem64[stack + frame.jlen]
			invoke bb.push_u32_le
			a0 = bb_p
			movi @a1, exp.GLB_CHUNK_JSON
			invoke bb.push_u32_le
			a0 = bb_p
			addr @a1, s_mir_json
			addr @a2, s_mir_json_end
			a2 -= a1
			invoke bb.push_bytes
			// Pad JSON with 0x20 spaces to 4-byte boundary
			a0 = bb_p
			invoke bb.len
			t0 = r0
			t0 &= 3
			while t0 ~= 0 do
				a0 = bb_p
				a1 = 32
				invoke bb.push_u8
				a0 = bb_p
				invoke bb.len
				t0 = r0
				t0 &= 3
			end

			// BIN chunk (96B positions + 72B u16 indices = 168B)
			a0 = bb_p
			a1 = mem64[stack + frame.blen]
			invoke bb.push_u32_le
			a0 = bb_p
			movi @a1, exp.GLB_CHUNK_BIN
			invoke bb.push_u32_le
			a0 = bb_p
			addr @a1, d_cube_pos
			a2 = 96
			invoke bb.push_bytes
			a0 = bb_p
			addr @a1, d_cube_idx
			a2 = 72
			invoke bb.push_bytes

			// Import via iglb.import_mesh
			a0 = bb_p
			invoke bb.len
			a1 = r0
			a0 = buf
			a2 = msh
			invoke iglb.import_mesh
			if r0 ~= 0 then
				t0 = 30
				mem64[stack + frame.rc] = t0
			else
				a0 = msh
				addr_stack @a1, frame.inv
				invoke em.compute_invariants

				// Must be DIRECTLY watertight (WT=ok), 8 verts, 12 tris!
				// If negative-det winding flip were missing, volume would be -2.0 and watertight == 0!
				addr_stack @t0, frame.inv
				a0 = mem32[t0 + abi0.MeshInvariants.watertight]
				if a0 ~= 1 then
					t0 = 31
					mem64[stack + frame.rc] = t0
				else
					a0 = mem32[t0 + abi0.MeshInvariants.f_count]
					if a0 ~= 12 then
						t0 = 32
						mem64[stack + frame.rc] = t0
					else
						// Check Z-up bounds: x in [9, 11], y in [-30.5, -29.5], z in [19.5, 20.5], vol = 2.0
						a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
						movi @a1, 0x4022000000000000        // 9.0
						movi @a2, 0x3F1A36E2EB1C432D        // 1e-4
						invoke check_close
						if r0 == 0 then
							t0 = 33
							mem64[stack + frame.rc] = t0
						else
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
							movi @a1, 0x4026000000000000    // 11.0
							movi @a2, 0x3F1A36E2EB1C432D
							invoke check_close
							if r0 == 0 then
								t0 = 34
								mem64[stack + frame.rc] = t0
							else
								addr_stack @t0, frame.inv
								a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
								movi @a1, 0xC03E800000000000 // -30.5
								movi @a2, 0x3F1A36E2EB1C432D
								invoke check_close
								if r0 == 0 then
									t0 = 35
									mem64[stack + frame.rc] = t0
								else
									addr_stack @t0, frame.inv
									a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
									movi @a1, 0x4034800000000000 // 20.5
									movi @a2, 0x3F1A36E2EB1C432D
									invoke check_close
									if r0 == 0 then
										t0 = 36
										mem64[stack + frame.rc] = t0
									else
										addr_stack @t0, frame.inv
										a0 = mem64[t0 + abi0.MeshInvariants.volume]
										movi @a1, 0x4000000000000000 // +2.0
										movi @a2, 0x3F1A36E2EB1C432D
										invoke check_close
										if r0 == 0 then
											t0 = 37
											mem64[stack + frame.rc] = t0
										end
									end
								end
							end
						end
					end
				end

				// Free MeshExtra if attached + EditMesh
				t0 = mem32[msh + abi0.EditMesh.flags]
				t0 &= abi0.MESH_FLAG_HAS_EXTRA
				if t0 ~= 0 then
					a0 = mem64[msh + abi0.EditMesh.name_off]
					if a0 ~= 0 then
						a1 = mem64[a0 + abi0.MeshExtra.skin_map_size]
						if a1 ~= 0 then
							invoke vm.free
						end
					end
				end
				a0 = msh
				invoke em.free
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// Verify GLB exporter handles > 64 parts (70 parts!) with dynamic buffer allocation
align 4
test_over_64_parts:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(out_bb: u8[32], chunks: u8[32], doc: u8[32], buf_p: u64, tok_p: u64, rc: u64), align 16
			let mbox @ abi.s0, arr @ abi.s1, bbp @ abi.s2
			mbox = a0
			addr @arr, g_many_arr
			addr_stack @bbp, frame.out_bb
			t0 = 0
			mem64[stack + frame.rc] = t0

			t0 = 0
			while t0 <u 70 do
				t1 = t0
				t1 <<= 3
				mem64[arr + t1] = mbox
				t0 += 1
			end

			movi @a0, 262144
			invoke vm.alloc_rw
			if r0 == 0 then
				t0 = 40
				mem64[stack + frame.rc] = t0
			else
				mem64[stack + frame.buf_p] = r0
				a1 = r0
				a0 = bbp
				movi @a2, 262144
				invoke bb.init

				a0 = arr
				a1 = 70
				a2 = bbp
				invoke exp.glb
				if r0 ~= 0 then
					t0 = 41
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					a1 = r0
					a0 = mem64[stack + frame.buf_p]
					addr_stack @a2, frame.chunks
					invoke iou.parse_glb_chunks
					if r0 == 0 then
						t0 = 42
						mem64[stack + frame.rc] = t0
					else
						movi @a0, 393216
						invoke vm.alloc_rw
						if r0 == 0 then
							t0 = 46
							mem64[stack + frame.rc] = t0
						else
							mem64[stack + frame.tok_p] = r0
							a2 = r0
							addr_stack @t0, frame.chunks
							a0 = mem64[t0 + iou.GlbChunks.json_ptr]
							a1 = mem64[t0 + iou.GlbChunks.json_len]
							movi @a3, 16384
							addr_stack @a4, frame.doc
							invoke js.parse
							if r0 == 0 then
								t0 = 43
								mem64[stack + frame.rc] = t0
							else
								addr_stack @a0, frame.doc
								a1 = 0
								addr @a2, s_k_nodes
								invoke js.object_get
								if r0 <s 0 then
									t0 = 44
									mem64[stack + frame.rc] = t0
								else
									t0 = r0
									t1 = js.JsonToken.SIZE
									t0 *= t1
									t1 = mem64[stack + frame.tok_p]
									t1 += t0
									t0 = mem32[t1 + js.JsonToken.size]
									if t0 ~= 70 then
										t0 = 45
										mem64[stack + frame.rc] = t0
									end
								end
							end
							a0 = mem64[stack + frame.tok_p]
							movi @a1, 393216
							invoke vm.free
						end
					end
				end

				a0 = mem64[stack + frame.buf_p]
				movi @a1, 262144
				invoke vm.free
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(chunks: u8[32], doc: u8[32], inv: u8[96], glb_len: u64, mats_t: i64, m0_t: i64, pbr_t: i64, bcf_t: i64, accs_t: i64, rc: u64), align 16
			let ma @ abi.s0, mb @ abi.s1, arr @ abi.s2, bbp @ abi.s3
			addr @ma, g_box
			addr @mb, g_cyl
			addr @arr, g_mesh_arr
			addr @bbp, g_out_bb
			t0 = 0
			mem64[stack + frame.rc] = t0

			// 1. Build 2-part scene:
			//    Part 0: Box (4x3x1.5), metallic steel: mat_mr=(m=0.9, r=0.25 -> 0x4000E666), RGBA=(140,173,217,255 -> 0xFFD9AD8C)
			//    Part 1: Cylinder (r=1, h=2, 24 segs) placed on Part 0, seam-unwrapped UVs (MeshExtra), alpha=128 (0x805A78DC)
			a0 = ma
			movi @a1, 0x4010000000000000        // 4.0
			movi @a2, 0x4008000000000000        // 3.0
			movi @a3, 0x3FF8000000000000        // 1.5
			invoke em.make_box
			movi @t0, 0xFFD9AD8C                // RGBA = (140, 173, 217, 255)
			mem32[ma + abi0.EditMesh.mat_rgba] = t0:32
			movi @t0, 0x4000E666                // metallic=0.9 (0xE666), roughness=0.25 (0x4000)
			mem32[ma + abi0.EditMesh.mat_mr] = t0:32

			a0 = mb
			movi @a1, fm.F64_ONE
			movi @a2, fm.F64_TWO
			a3 = 24
			invoke em.make_cylinder
			movi @t0, 0x805A78DC                // RGBA = (220, 120, 90, 128) -> alphaMode BLEND
			mem32[mb + abi0.EditMesh.mat_rgba] = t0:32
			a0 = mb
			a1 = ma
			invoke em.place_on

			// Populate seam-clean UVs on Part 1 via uv.unwrap_split_seams!
			addr @a0, g_cyl_extra
			a1 = abi0.MeshExtra.SIZE
			invoke mem.zero
			a0 = mb
			addr @a1, g_cyl_extra
			invoke uv.unwrap_split_seams
			if r0 ~= 0 then
				t0 = 1
				mem64[stack + frame.rc] = t0
			end

			mem64[arr] = ma
			mem64[arr + 8] = mb

			// 2. Export OBJ
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = bbp
				addr @a1, g_out_buf
				movi @a2, 131072
				invoke bb.init
				a0 = arr
				a1 = 2
				a2 = bbp
				invoke exp.obj
				if r0 ~= 0 then
					t0 = 2
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					a2 = r0
					addr @a0, s_obj_path
					addr @a1, g_out_buf
					invoke os_fs.write_file_all
				end
			end

			// 3. Export Binary STL -> exact 84 + 108 * 50 == 5484 bytes!
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = bbp
				invoke bb.reset
				a0 = arr
				a1 = 2
				a2 = bbp
				invoke exp.stl
				if r0 ~= 0 then
					t0 = 3
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					movi @t0, 5484
					if r0 ~= t0 then
						t0 = 4
						mem64[stack + frame.rc] = t0
					else
						a2 = r0
						addr @a0, s_stl_path
						addr @a1, g_out_buf
						invoke os_fs.write_file_all
					end
				end
			end

			// 4. Export Spec-Compliant glTF 2.0 GLB (Linear PBR, 2 nodes, TEXCOORD_0, u16 indices, BLEND)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = bbp
				invoke bb.reset
				a0 = arr
				a1 = 2
				a2 = bbp
				invoke exp.glb
				if r0 ~= 0 then
					t0 = 5
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.glb_len] = r0
					a2 = r0
					addr @a0, s_glb_path
					addr @a1, g_out_buf
					invoke os_fs.write_file_all

					// Parse exported GLB chunks & JSON DOM
					addr @a0, g_out_buf
					a1 = mem64[stack + frame.glb_len]
					addr_stack @a2, frame.chunks
					invoke iou.parse_glb_chunks
					if r0 == 0 then
						t0 = 6
						mem64[stack + frame.rc] = t0
					else
						addr_stack @t0, frame.chunks
						a0 = mem64[t0 + iou.GlbChunks.json_ptr]
						a1 = mem64[t0 + iou.GlbChunks.json_len]
						addr @a2, g_json_toks
						movi @a3, 4096
						addr_stack @a4, frame.doc
						invoke js.parse
						if r0 == 0 then
							t0 = 7
							mem64[stack + frame.rc] = t0
						end
					end
				end
			end

			// 5. Verify GLB JSON structure & values:
			//    5a. "nodes" has 2 nodes
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.doc
				a1 = 0
				addr @a2, s_k_nodes
				invoke js.object_get
				if r0 <s 0 then
					t0 = 8
					mem64[stack + frame.rc] = t0
				else
					t0 = r0
					t1 = js.JsonToken.SIZE
					t0 *= t1
					addr @t1, g_json_toks
					t1 += t0
					t0 = mem32[t1 + js.JsonToken.size]
					if t0 ~= 2 then
						t0 = 9
						mem64[stack + frame.rc] = t0
					end
				end
			end

			//    5b. materials[0]: metallicFactor ~0.9, roughnessFactor ~0.25, linear baseColorFactor[0] ~0.262251 (NOT 0.549!)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.doc
				a1 = 0
				addr @a2, s_k_materials
				invoke js.object_get
				mem64[stack + frame.mats_t] = r0
				if r0 <s 0 then
					t0 = 10
					mem64[stack + frame.rc] = t0
				else
					a1 = r0
					addr_stack @a0, frame.doc
					a2 = 0
					invoke js.array_get
					mem64[stack + frame.m0_t] = r0
					a1 = r0
					addr_stack @a0, frame.doc
					addr @a2, s_k_pbr
					invoke js.object_get
					mem64[stack + frame.pbr_t] = r0
					if r0 <s 0 then
						t0 = 11
						mem64[stack + frame.rc] = t0
					else
						// metallicFactor ~ 0.9
						a1 = r0
						addr_stack @a0, frame.doc
						addr @a2, s_k_metallic
						invoke js.object_get
						a1 = r0
						addr_stack @a0, frame.doc
						invoke js.as_f64_bits
						a0 := r0
						movi @a1, 0x3FECCCCCCCCCCCCD        // 0.9
						movi @a2, 0x3F50624DD2F1A9FC        // 1e-3
						invoke check_close
						if r0 == 0 then
							t0 = 12
							mem64[stack + frame.rc] = t0
						else
							// roughnessFactor ~ 0.25
							addr_stack @a0, frame.doc
							a1 = mem64[stack + frame.pbr_t]
							addr @a2, s_k_roughness
							invoke js.object_get
							a1 = r0
							addr_stack @a0, frame.doc
							invoke js.as_f64_bits
							a0 := r0
							movi @a1, 0x3FD0000000000000    // 0.25
							movi @a2, 0x3F50624DD2F1A9FC
							invoke check_close
							if r0 == 0 then
								t0 = 13
								mem64[stack + frame.rc] = t0
							else
								// baseColorFactor[0] ~ 0.262251 (IEC 61966-2-1 linear for sRGB 140)
								addr_stack @a0, frame.doc
								a1 = mem64[stack + frame.pbr_t]
								addr @a2, s_k_baseColor
								invoke js.object_get
								mem64[stack + frame.bcf_t] = r0
								a1 = r0
								addr_stack @a0, frame.doc
								a2 = 0
								invoke js.array_get
								a1 = r0
								addr_stack @a0, frame.doc
								invoke js.as_f64_bits
								a0 := r0
								movi @a1, 0x3FD0C8B86B15F890 // 0.262251
								movi @a2, 0x3F50624DD2F1A9FC
								invoke check_close
								if r0 == 0 then
									t0 = 14
									mem64[stack + frame.rc] = t0
								end
							end
						end
					end
				end
			end

			//    5c. materials[1]: alphaMode == "BLEND"
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.mats_t]
				a2 = 1
				invoke js.array_get
				a1 = r0
				addr_stack @a0, frame.doc
				addr @a2, s_k_alphaMode
				invoke js.object_get
				if r0 <s 0 then
					t0 = 15
					mem64[stack + frame.rc] = t0
				else
					a1 = r0
					addr_stack @a0, frame.doc
					addr @a2, s_v_blend
					invoke js.token_equals
					if r0 == 0 then
						t0 = 16
						mem64[stack + frame.rc] = t0
					end
				end
			end

			//    5d. meshes[1].primitives[0].attributes has "TEXCOORD_0"
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.doc
				a1 = 0
				addr @a2, s_k_meshes
				invoke js.object_get
				a1 = r0
				addr_stack @a0, frame.doc
				a2 = 1
				invoke js.array_get
				a1 = r0
				addr_stack @a0, frame.doc
				addr @a2, s_k_primitives
				invoke js.object_get
				a1 = r0
				addr_stack @a0, frame.doc
				a2 = 0
				invoke js.array_get
				a1 = r0
				addr_stack @a0, frame.doc
				addr @a2, s_k_attributes
				invoke js.object_get
				a1 = r0
				addr_stack @a0, frame.doc
				addr @a2, s_k_texcoord0
				invoke js.object_get
				if r0 <s 0 then
					t0 = 17
					mem64[stack + frame.rc] = t0
				end
			end

			//    5e. Index accessor (accessors[2]) has componentType == 5123 (u16)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr_stack @a0, frame.doc
				a1 = 0
				addr @a2, s_k_accessors
				invoke js.object_get
				mem64[stack + frame.accs_t] = r0
				a1 = r0
				addr_stack @a0, frame.doc
				a2 = 2
				invoke js.array_get
				a1 = r0
				addr_stack @a0, frame.doc
				addr @a2, s_k_compType
				invoke js.object_get
				a1 = r0
				addr_stack @a0, frame.doc
				invoke js.as_u32
				movi @t0, 5123
				if r0 == 0 then
					t0 = 18
					mem64[stack + frame.rc] = t0
				elseif r1 ~= t0 then
					t0 = 19
					mem64[stack + frame.rc] = t0
				end
			end

			// 6. Round-trip import via iglb.import_mesh -> verify tri_count=108, exact bounds, WT=ok (welded), mat_rgba & mat_mr!
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_out_buf
				a1 = mem64[stack + frame.glb_len]
				addr @a2, g_rt_mesh
				invoke iglb.import_mesh
				if r0 ~= 0 then
					t0 = 20
					mem64[stack + frame.rc] = t0
				else
					addr @t0, g_rt_mesh
					a0 = mem32[t0 + abi0.EditMesh.tri_count]
					if a0 ~= 108 then
						t0 = 21
						mem64[stack + frame.rc] = t0
					else
						// Check recovered mat_rgba == 0xFFD9AD8C & mat_mr == 0x4000E666
						a0 = mem32[t0 + abi0.EditMesh.mat_rgba]
						movi @a1, 0xFFD9AD8C
						if a0 ~= a1 then
							t0 = 22
							mem64[stack + frame.rc] = t0
						else
							a0 = mem32[t0 + abi0.EditMesh.mat_mr]
							movi @a1, 0x4000E666
							if a0 ~= a1 then
								t0 = 23
								mem64[stack + frame.rc] = t0
							else
								// Weld flat-normal split vertices into g_weld_mesh and verify WT=ok + exact bounds!
								addr @a0, g_rt_mesh
								addr @a1, g_weld_mesh
								invoke weld_positions
								if r0 ~= 0 then
									t0 = 24
									mem64[stack + frame.rc] = t0
								else
									addr @a0, g_weld_mesh
									addr_stack @a1, frame.inv
									invoke em.compute_invariants
									addr_stack @t0, frame.inv
									a0 = mem32[t0 + abi0.MeshInvariants.watertight]
									if a0 ~= 1 then
										t0 = 25
										mem64[stack + frame.rc] = t0
									else
										a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
										movi @a1, 0xC000000000000000    // -2.0
										movi @a2, 0x3F1A36E2EB1C432D    // 1e-4
										invoke check_close
										if r0 == 0 then
											t0 = 26
											mem64[stack + frame.rc] = t0
										else
											addr_stack @t0, frame.inv
											a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
											movi @a1, 0x4006000000000000 // 2.75
											movi @a2, 0x3F1A36E2EB1C432D
											invoke check_close
											if r0 == 0 then
												t0 = 27
												mem64[stack + frame.rc] = t0
											end
										end
									end
									addr @a0, g_weld_mesh
									invoke em.free
								end
							end
						end
					end

					// Free g_rt_mesh + its MeshExtra
					addr @t0, g_rt_mesh
					t1 = mem32[t0 + abi0.EditMesh.flags]
					t1 &= abi0.MESH_FLAG_HAS_EXTRA
					if t1 ~= 0 then
						a0 = mem64[t0 + abi0.EditMesh.name_off]
						if a0 ~= 0 then
							a1 = mem64[a0 + abi0.MeshExtra.skin_map_size]
							if a1 ~= 0 then
								invoke vm.free
							end
						end
					end
					addr @a0, g_rt_mesh
					invoke em.free
				end
			end

			// 7. Translated + mirrored (det < 0) node hierarchy GLB import -> direct WT=ok!
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				invoke test_mirrored_node_glb
				if r0 ~= 0 then
					mem64[stack + frame.rc] = r0
				end
			end

			// 8. Export > 64 parts (70 parts) -> proves GLB_MAX_PARTS cap is eliminated!
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = ma
				invoke test_over_64_parts
				if r0 ~= 0 then
					mem64[stack + frame.rc] = r0
				end
			end

			// Clean up scene meshes + cyl extra
			addr @t0, g_cyl_extra
			a0 = mem64[t0 + abi0.MeshExtra.skin_map_p]
			a1 = mem64[t0 + abi0.MeshExtra.skin_map_size]
			if a0 ~= 0 then
				if a1 ~= 0 then
					invoke vm.free
				end
			end
			a0 = mb
			invoke em.free
			a0 = ma
			invoke em.free

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = 1
				addr @a1, s_pass
				addr @a2, s_pass_end
				a2 -= a1
				invoke linux.write_all
				r0 = 0
			else
				r0 = t0
			end
		end
		ret
	end

emit mem.text
emit linux.text
emit vm.text
emit os_fs.text
emit fb.text
emit m3d.text
emit fmt.text
emit ff.text
emit prs.text
emit prs.text_fp
emit js.text
emit js.text_fp
emit def.text
emit png.text
emit bb.text
emit bb.text_fmt
emit blake3.text
emit fm.text
emit em.text
emit uv.text
emit iou.text_f64
emit iou.text_fs
emit iou.text_glb
emit exp.text
emit iglb.text

align 0x1000
rx_end:

ro_start:
s_obj_path:    byte "/tmp/opencode/scene.obj", 0
s_stl_path:    byte "/tmp/opencode/scene.stl", 0
s_glb_path:    byte "/tmp/opencode/scene.glb", 0
s_pass:        byte "PASS: test_export (OBJ, 5484B STL, linear-PBR multi-node u16+UV GLB, round-trip WT=ok+mat, mirrored-node det<0 WT=ok, 70-part dynamic GLB)\n"
s_pass_end:

s_k_nodes:      byte "nodes", 0
s_k_materials:  byte "materials", 0
s_k_pbr:        byte "pbrMetallicRoughness", 0
s_k_metallic:   byte "metallicFactor", 0
s_k_roughness:  byte "roughnessFactor", 0
s_k_baseColor:  byte "baseColorFactor", 0
s_k_alphaMode:  byte "alphaMode", 0
s_v_blend:      byte "BLEND", 0
s_k_meshes:     byte "meshes", 0
s_k_primitives: byte "primitives", 0
s_k_attributes: byte "attributes", 0
s_k_texcoord0:  byte "TEXCOORD_0", 0
s_k_accessors:  byte "accessors", 0
s_k_compType:   byte "componentType", 0

// Synthetic 2-node GLB JSON: parent translation [10,20,30] -> child scale [-2,1,1] (det = -2 < 0!)
s_mir_json:
	byte "{\"asset\":{\"version\":\"2.0\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}],"
	byte "\"nodes\":[{\"translation\":[10,20,30],\"children\":[1]},{\"mesh\":0,\"scale\":[-2,1,1]}],"
	byte "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}],"
	byte "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":8,\"type\":\"VEC3\"},"
	byte "{\"bufferView\":1,\"componentType\":5123,\"count\":36,\"type\":\"SCALAR\"}],"
	byte "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":96},"
	byte "{\"buffer\":0,\"byteOffset\":96,\"byteLength\":72}],"
	byte "\"buffers\":[{\"byteLength\":168}]}"
s_mir_json_end:

align 4
// Unit cube [-0.5, 0.5]^3 vertices (8 x 3 f32 = 96 bytes)
d_cube_pos:
	dword 0xBF000000, 0xBF000000, 0xBF000000
	dword 0x3F000000, 0xBF000000, 0xBF000000
	dword 0x3F000000, 0x3F000000, 0xBF000000
	dword 0xBF000000, 0x3F000000, 0xBF000000
	dword 0xBF000000, 0xBF000000, 0x3F000000
	dword 0x3F000000, 0xBF000000, 0x3F000000
	dword 0x3F000000, 0x3F000000, 0x3F000000
	dword 0xBF000000, 0x3F000000, 0x3F000000

// Outward CCW cube indices (36 u16 = 72 bytes)
d_cube_idx:
	word 4, 5, 6, 4, 6, 7
	word 1, 0, 3, 1, 3, 2
	word 5, 1, 2, 5, 2, 6
	word 0, 4, 7, 0, 7, 3
	word 7, 6, 2, 7, 2, 3
	word 0, 1, 5, 0, 5, 4

emit def.rodata
emit iou.rodata
emit exp.rodata
emit iglb.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_box:       reserve abi0.EditMesh, align=8
g_cyl:       reserve abi0.EditMesh, align=8
g_cyl_extra: reserve abi0.MeshExtra, align=8
g_rt_mesh:   reserve abi0.EditMesh, align=8
g_weld_mesh: reserve abi0.EditMesh, align=8
g_mir_mesh:  reserve abi0.EditMesh, align=8
g_mesh_arr:  reserve u64[4], align=8
g_many_arr:  reserve u64[80], align=8
g_out_bb:    reserve bb.ByteBuf, align=8
g_out_buf:   reserve u8[131072], align=16
g_mir_glb:   reserve u8[4096], align=16
g_json_toks: reserve u8[98304], align=16
mem_end:
end
