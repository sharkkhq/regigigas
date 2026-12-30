// tests/test_glb_scene.asm — Dual-Arch Verification of Full-Scene GLB 2.0 Exporter
// Verifies: multi-mesh GLB, Y-up positions, crease-aware smooth normals (35 deg),
// V-flipped UVs incl. MESH_FLAG_CORNER_UV, dynamic extensionsUsed + KHR_materials_*,
// KHR_lights_punctual (point, spot, area->90deg spot, sun->directional), perspective camera,
// exact look-at quaternions, bbox min/max, chunk alignment, and exact GLB byte lengths.

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/ds/bytebuf.asm" as bb
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/fmt_float.hydro" as ff
import "std/crypto/blake3.hydro" as blake3
import "std/parse.hydro" as prs
import "std/json.hydro" as js
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l6_io/io_util.asm" as iou
import "l6_io/glb_scene.hydro" as cglb

GLB_MAGIC      = 0x46546C67
GLB_CHUNK_JSON = 0x4E4F534A
GLB_CHUNK_BIN  = 0x004E4942
GLB_BIN_LEN    = 1672

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// check_close(arg0=a_f64_bits, arg1=b_f64_bits, arg2=tol_f64_bits) -> ret0=1 if |a-b| <= tol
contract check_close
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// check_finite_bits(arg0=fbits) -> ret0=1 if finite
contract check_finite_bits
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 0
	stack_net 0
end

// token_size(arg0=doc, arg1=tok_idx) -> ret0=size (u32 zero-extended)
contract token_size
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, abi.arg2, flags
	stack_max 0
	stack_net 0
end

// check_u32_eq(arg0=doc, arg1=tok, arg2=expected) -> ret0=1 if numeric u32 equals expected
contract check_u32_eq
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// check_f64_array_close(arg0=doc, arg1=arr_tok, arg2=*exp_bits[count], arg3=count, arg4=tol_bits) -> ret0=1
contract check_f64_array_close
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// array_has_str(arg0=doc, arg1=arr_tok, arg2=keyc) -> ret0=1 if any string element equals keyc
contract array_has_str
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// f64_array_all_finite(arg0=doc, arg1=arr_tok) -> ret0=1 if array non-empty/all finite
contract f64_array_all_finite
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// check_f32_val(arg0=bin_ptr, arg1=byte_off, arg2=exp_bits, arg3=tol_bits) -> ret0=1
contract check_f32_val
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

// bin_f32_finite(arg0=ptr, arg1=count) -> ret0=1 if all count f32s finite
contract bin_f32_finite
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

// build_scene() -> ret0=0
contract build_scene
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// verify_container(arg0=buf, arg1=len, arg2=*GlbChunks) -> ret0=0 or error code
contract verify_container
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// verify_json_top(arg0=doc) -> ret0=0 or error code
contract verify_json_top
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// verify_json_meshes(arg0=doc) -> ret0=0 or error code
contract verify_json_meshes
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// verify_json_camera(arg0=doc) -> ret0=0 or error code
contract verify_json_camera
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// verify_json_lights(arg0=doc) -> ret0=0 or error code
contract verify_json_lights
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

// verify_json_materials(arg0=doc) -> ret0=0 or error code
contract verify_json_materials
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// verify_bin(arg0=*GlbChunks) -> ret0=0 or error code
contract verify_bin
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// verify_edge_cases() -> ret0=0 or error code
contract verify_edge_cases
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

// print_bench_ms(arg0=prefix_cstr, arg1=elapsed_ns) -> ret0=0
contract print_bench_ms
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// verify_sharp_box_creases() -> ret0=0 or error code
contract verify_sharp_box_creases
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

// verify_grid_bench_and_indexed_vs_flat() -> ret0=0 or error code
contract verify_grid_bench_and_indexed_vs_flat
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

// run_tests() -> ret0=0 ok / non-zero error code
contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// ---- Helpers ----

align 4
check_close:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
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
check_finite_bits:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		movi @t0, 0x7FF0000000000000
		a0 &= t0
		if a0 ~= t0 then
			r0 = 1
		else
			r0 = 0
		end
		ret
	end

align 4
token_size:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = mem64[a0 + js.JsonDoc.tokens]
		t1 = a1
		a2 = js.JsonToken.SIZE
		t1 *= a2
		t0 += t1
		r0 = mem32[t0 + js.JsonToken.size]
		ret
	end

align 4
check_u32_eq:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, abi.s0, align 16
			let exp @ abi.s0
			exp = a2
			invoke js.as_u32
			if r0 == 0 then
				r0 = 0
			elseif r1 == exp then
				r0 = 1
			else
				r0 = 0
			end
		end
		ret
	end

align 4
check_f64_array_close:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(exp_p: u64, count: u64, tol: u64, tok: i64, fbits: u64), align 16
			let doc @ abi.s0, arr @ abi.s1, i @ abi.s2, okv @ abi.s3
			doc = a0
			arr = a1
			mem64[stack + frame.exp_p] = a2
			mem64[stack + frame.count] = a3
			mem64[stack + frame.tol] = a4
			okv = 1
			i = 0

			a0 = doc
			a1 = arr
			invoke token_size
			t0 = mem64[stack + frame.count]
			if r0 ~= t0 then
				okv = 0
			end

			if okv ~= 0 then
				t1 = mem64[stack + frame.count]
				while i <u t1 do
					a0 = doc
					a1 = arr
					a2 = i
					invoke js.array_get
					mem64[stack + frame.tok] = r0
					if r0 <s 0 then
						okv = 0
						break
					end
					a0 = doc
					a1 = mem64[stack + frame.tok]
					invoke js.as_f64_bits
					mem64[stack + frame.fbits] = r0
					if r1 == 0 then
						okv = 0
						break
					end
					a0 = mem64[stack + frame.fbits]
					invoke check_finite_bits
					if r0 == 0 then
						okv = 0
						break
					end
					a0 = mem64[stack + frame.fbits]
					t0 = i
					t0 <<= 3
					t1 = mem64[stack + frame.exp_p]
					a1 = mem64[t1 + t0]
					a2 = mem64[stack + frame.tol]
					invoke check_close
					if r0 == 0 then
						okv = 0
						break
					end
					i += 1
					t1 = mem64[stack + frame.count]
				end
			end
			r0 = okv
		end
		ret
	end

align 4
array_has_str:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(n: u64, tok: i64), align 16
			let doc @ abi.s0, arr @ abi.s1, keyc @ abi.s2, i @ abi.s3, found @ abi.s4
			doc = a0
			arr = a1
			keyc = a2
			a0 = doc
			a1 = arr
			invoke token_size
			mem64[stack + frame.n] = r0
			i = 0
			found = 0
			t1 = r0
			while i <u t1 do
				a0 = doc
				a1 = arr
				a2 = i
				invoke js.array_get
				mem64[stack + frame.tok] = r0
				if r0 >=s 0 then
					a0 = doc
					a1 = mem64[stack + frame.tok]
					a2 = keyc
					invoke js.token_equals
					if r0 ~= 0 then
						found = 1
						break
					end
				end
				i += 1
				t1 = mem64[stack + frame.n]
			end
			r0 = found
		end
		ret
	end

align 4
f64_array_all_finite:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(n: u64, tok: i64, fbits: u64), align 16
			let doc @ abi.s0, arr @ abi.s1, i @ abi.s2, okv @ abi.s3
			doc = a0
			arr = a1
			a0 = doc
			a1 = arr
			invoke token_size
			mem64[stack + frame.n] = r0
			i = 0
			okv = 1
			if r0 == 0 then
				okv = 0
			end
			t1 = r0
			while i <u t1 do
				a0 = doc
				a1 = arr
				a2 = i
				invoke js.array_get
				mem64[stack + frame.tok] = r0
				if r0 <s 0 then
					okv = 0
					break
				end
				a0 = doc
				a1 = mem64[stack + frame.tok]
				invoke js.as_f64_bits
				mem64[stack + frame.fbits] = r0
				if r1 == 0 then
					okv = 0
					break
				end
				a0 = mem64[stack + frame.fbits]
				invoke check_finite_bits
				if r0 == 0 then
					okv = 0
					break
				end
				i += 1
				t1 = mem64[stack + frame.n]
			end
			r0 = okv
		end
		ret
	end

align 4
check_f32_val:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, align 16
			let exp @ abi.s0, tol @ abi.s1
			exp = a2
			tol = a3
			t0 = a0
			t0 += a1
			a0 = mem32[t0]
			invoke fm.from_f32
			a0 := r0
			a1 = exp
			a2 = tol
			invoke check_close
		end
		ret
	end

align 4
bin_f32_finite:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let ptr @ abi.s0, cnt @ abi.s1, i @ abi.s2, okv @ abi.s3
			ptr = a0
			cnt = a1
			i = 0
			okv = 1
			while i <u cnt do
				t0 = i
				t0 <<= 2
				t1 = ptr
				t1 += t0
				t0 = mem32[t1]
				movi @t1, 0x7F800000
				t0 &= t1
				if t0 == t1 then
					okv = 0
					break
				end
				i += 1
			end
			r0 = okv
		end
		ret
	end

// ---- Scene Construction ----

align 4
build_scene:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(c: u64, k: u64), align 16
			let p @ abi.s0, q @ abi.s1
			// ---- Mesh 0: crease-aware tent (7 verts, 5 tris) ----
			addr @a0, g_tent
			a1 = abi0.EditMesh.SIZE
			invoke mem.zero
			addr @t0, d_tent_vx
			addr @p, g_tent
			mem64[p + abi0.EditMesh.verts_x] = t0
			addr @t0, d_tent_vy
			mem64[p + abi0.EditMesh.verts_y] = t0
			addr @t0, d_tent_vz
			mem64[p + abi0.EditMesh.verts_z] = t0
			addr @t0, d_tent_i0
			mem64[p + abi0.EditMesh.tris_i0] = t0
			addr @t0, d_tent_i1
			mem64[p + abi0.EditMesh.tris_i1] = t0
			addr @t0, d_tent_i2
			mem64[p + abi0.EditMesh.tris_i2] = t0
			movi @t0, 7
			mem32[p + abi0.EditMesh.vert_count] = t0:32
			movi @t0, 5
			mem32[p + abi0.EditMesh.tri_count] = t0:32
			movi @t0, 0xFF3264C8
			mem32[p + abi0.EditMesh.mat_rgba] = t0:32
			movi @t0, 0x3333CCCC
			mem32[p + abi0.EditMesh.mat_mr] = t0:32
			movi @t0, abi0.MESH_FLAG_HAS_EXTRA
			mem32[p + abi0.EditMesh.flags] = t0:32
			addr @t0, g_tent_extra
			mem64[p + abi0.EditMesh.name_off] = t0

			addr @a0, g_tent_extra
			a1 = abi0.MeshExtra.SIZE
			invoke mem.zero
			addr @t0, d_tent_uv
			addr @p, g_tent_extra
			mem64[p + abi0.MeshExtra.uv_u] = t0
			addr @t0, d_tent_uv
			mem64[p + abi0.MeshExtra.uv_v] = t0
			movi @t0, 7
			mem32[p + abi0.MeshExtra.vert_count] = t0:32

			// ---- Mesh 1: 4x3x1.5 box, corner UVs ----
			addr @a0, g_box
			movi @a1, 0x4010000000000000
			movi @a2, 0x4008000000000000
			movi @a3, 0x3FF8000000000000
			invoke em.make_box
			movi @t0, 0x805A78DC
			addr @p, g_box
			mem32[p + abi0.EditMesh.mat_rgba] = t0:32
			movi @t0, 0x4000E666
			mem32[p + abi0.EditMesh.mat_mr] = t0:32

			addr @a0, g_box_extra
			a1 = abi0.MeshExtra.SIZE
			invoke mem.zero
			addr @t0, g_box_uv_u
			addr @p, g_box_extra
			mem64[p + abi0.MeshExtra.uv_u] = t0
			addr @t0, g_box_uv_v
			mem64[p + abi0.MeshExtra.uv_v] = t0
			movi @t0, 36
			mem32[p + abi0.MeshExtra.vert_count] = t0:32

			addr @p, g_box_uv_u
			addr @q, g_box_uv_v
			t0 = 0
			while t0 <u 36 do
				t1 = t0
				t1 <<= 2
				movi @a0, 0x3E000000
				mem32[p + t1] = a0:32
				movi @a1, 0x3E800000
				mem32[q + t1] = a1:32
				t0 += 1
			end
			movi @t0, (abi0.MESH_FLAG_HAS_EXTRA | abi0.MESH_FLAG_CORNER_UV)
			addr @p, g_box
			mem32[p + abi0.EditMesh.flags] = t0:32
			addr @t0, g_box_extra
			mem64[p + abi0.EditMesh.name_off] = t0

			addr @t0, g_tent
			addr @p, g_mesh_arr
			mem64[p] = t0
			addr @t0, g_box
			mem64[p + 8] = t0

			// ---- Material extension descriptors ----
			addr @a0, g_mat_exts
			a1 = cglb.GlbMatExtDesc.SIZE
			a1 <<= 1
			invoke mem.zero
			// Ext 0: transmission + ior + smooth 35deg
			movi @t0, 0x3FE3333333333333
			addr @p, g_mat_exts
			mem64[p + cglb.GlbMatExtDesc.transmission] = t0
			movi @t0, 0x3FF7333333333333
			mem64[p + cglb.GlbMatExtDesc.ior] = t0
			movi @t0, 0x4041800000000000
			mem64[p + cglb.GlbMatExtDesc.smooth_angle_deg] = t0
			addr @t0, s_name0
			mem64[p + cglb.GlbMatExtDesc.name_ptr] = t0
			movi @t0, 9
			mem32[p + cglb.GlbMatExtDesc.name_len] = t0:32
			// Ext 1: clearcoat, sheen, emissive strength, flat normals (alpha<255 too)
			addr @p, g_mat_exts
			p += cglb.GlbMatExtDesc.SIZE
			movi @t0, 0x3FF0000000000000
			mem64[p + cglb.GlbMatExtDesc.ior] = t0
			movi @t0, 0x3FE999999999999A
			mem64[p + cglb.GlbMatExtDesc.clearcoat] = t0
			movi @t0, 0x3FC3333333333333
			mem64[p + cglb.GlbMatExtDesc.clearcoat_rough] = t0
			movi @t0, 0x3FD3333333333333
			mem64[p + cglb.GlbMatExtDesc.sheen_rgb] = t0
			movi @t0, 0x3FD999999999999A
			mem64[p + cglb.GlbMatExtDesc.sheen_rgb + 8] = t0
			movi @t0, 0x3FE0000000000000
			mem64[p + cglb.GlbMatExtDesc.sheen_rgb + 16] = t0
			movi @t0, 0x3FE3333333333333
			mem64[p + cglb.GlbMatExtDesc.sheen_rough] = t0
			movi @t0, 0x3FECCCCCCCCCCCCD
			mem64[p + cglb.GlbMatExtDesc.emissive_rgb] = t0
			movi @t0, 0x3FC999999999999A
			mem64[p + cglb.GlbMatExtDesc.emissive_rgb + 8] = t0
			movi @t0, 0x3FB999999999999A
			mem64[p + cglb.GlbMatExtDesc.emissive_rgb + 16] = t0
			movi @t0, 0x4014000000000000
			mem64[p + cglb.GlbMatExtDesc.emissive_strength] = t0
			addr @t0, s_name1
			mem64[p + cglb.GlbMatExtDesc.name_ptr] = t0
			movi @t0, 10
			mem32[p + cglb.GlbMatExtDesc.name_len] = t0:32

			// ---- 4 Lights: point, spot, area, directional ----
			addr @a0, g_lights
			a1 = cglb.GlbLightDesc.SIZE
			a1 <<= 2
			invoke mem.zero
			// Light 0: point (kind=0), pos (1,2,3), color (1,0.5,0.25), power=4pi -> intensity=1
			movi @t0, 0x3FF0000000000000
			addr @p, g_lights
			mem64[p + cglb.GlbLightDesc.pos] = t0
			movi @t0, 0x4000000000000000
			mem64[p + cglb.GlbLightDesc.pos + 8] = t0
			movi @t0, 0x4008000000000000
			mem64[p + cglb.GlbLightDesc.pos + 16] = t0
			movi @t0, 0x3FF0000000000000
			mem64[p + cglb.GlbLightDesc.color] = t0
			movi @t0, 0x3FE0000000000000
			mem64[p + cglb.GlbLightDesc.color + 8] = t0
			movi @t0, 0x3FD0000000000000
			mem64[p + cglb.GlbLightDesc.color + 16] = t0
			movi @t0, 0x402921FB54442D18
			mem64[p + cglb.GlbLightDesc.power] = t0

			// Light 1: spot (kind=1), pos (-2,0,5), dir +X, color (0.2,0.4,0.8), power=4pi, cones 0.2/0.5
			addr @p, g_lights
			p += cglb.GlbLightDesc.SIZE
			movi @t0, 1
			mem32[p + cglb.GlbLightDesc.kind] = t0:32
			movi @t0, 0xC000000000000000
			mem64[p + cglb.GlbLightDesc.pos] = t0
			movi @t0, 0x4014000000000000
			mem64[p + cglb.GlbLightDesc.pos + 16] = t0
			movi @t0, 0x3FF0000000000000
			mem64[p + cglb.GlbLightDesc.dir] = t0
			movi @t0, 0x3FC999999999999A
			mem64[p + cglb.GlbLightDesc.color] = t0
			movi @t0, 0x3FD999999999999A
			mem64[p + cglb.GlbLightDesc.color + 8] = t0
			movi @t0, 0x3FE999999999999A
			mem64[p + cglb.GlbLightDesc.color + 16] = t0
			movi @t0, 0x402921FB54442D18
			mem64[p + cglb.GlbLightDesc.power] = t0
			movi @t0, 0x3FC999999999999A
			mem64[p + cglb.GlbLightDesc.inner_cone_rad] = t0
			movi @t0, 0x3FE0000000000000
			mem64[p + cglb.GlbLightDesc.outer_cone_rad] = t0

			// Light 2: area (kind=2), pos (3,0,4), dir -Z, color (1,1,1), power=2pi
			addr @p, g_lights
			p += cglb.GlbLightDesc.SIZE
			p += cglb.GlbLightDesc.SIZE
			movi @t0, 2
			mem32[p + cglb.GlbLightDesc.kind] = t0:32
			movi @t0, 0x4008000000000000
			mem64[p + cglb.GlbLightDesc.pos] = t0
			movi @t0, 0x4010000000000000
			mem64[p + cglb.GlbLightDesc.pos + 16] = t0
			movi @t0, 0xBFF0000000000000
			mem64[p + cglb.GlbLightDesc.dir + 16] = t0
			movi @t0, 0x3FF0000000000000
			mem64[p + cglb.GlbLightDesc.color] = t0
			mem64[p + cglb.GlbLightDesc.color + 8] = t0
			mem64[p + cglb.GlbLightDesc.color + 16] = t0
			movi @t0, 0x401921FB54442D18
			mem64[p + cglb.GlbLightDesc.power] = t0

			// Light 3: directional/sun (kind=3), pos (0,0,10), dir +Y(Z-up), power=3.0
			addr @p, g_lights
			p += cglb.GlbLightDesc.SIZE
			p += cglb.GlbLightDesc.SIZE
			p += cglb.GlbLightDesc.SIZE
			movi @t0, 3
			mem32[p + cglb.GlbLightDesc.kind] = t0:32
			movi @t0, 0x4024000000000000
			mem64[p + cglb.GlbLightDesc.pos + 16] = t0
			movi @t0, 0x3FF0000000000000
			mem64[p + cglb.GlbLightDesc.dir + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[p + cglb.GlbLightDesc.color] = t0
			mem64[p + cglb.GlbLightDesc.color + 8] = t0
			mem64[p + cglb.GlbLightDesc.color + 16] = t0
			movi @t0, 0x4008000000000000
			mem64[p + cglb.GlbLightDesc.power] = t0

			// ---- Camera ----
			addr @a0, g_cam
			a1 = cglb.GlbCameraDesc.SIZE
			invoke mem.zero
			movi @t0, 1
			addr @p, g_cam
			mem32[p + cglb.GlbCameraDesc.enabled] = t0:32
			movi @t0, 0x3FF0000000000000
			mem64[p + cglb.GlbCameraDesc.pos] = t0
			movi @t0, 0x4000000000000000
			mem64[p + cglb.GlbCameraDesc.pos + 8] = t0
			movi @t0, 0x4008000000000000
			mem64[p + cglb.GlbCameraDesc.pos + 16] = t0
			movi @t0, 0x4000000000000000
			mem64[p + cglb.GlbCameraDesc.target] = t0
			movi @t0, 0x4000000000000000
			mem64[p + cglb.GlbCameraDesc.target + 8] = t0
			movi @t0, 0x4008000000000000
			mem64[p + cglb.GlbCameraDesc.target + 16] = t0
			movi @t0, 0x4046800000000000
			mem64[p + cglb.GlbCameraDesc.yfov_deg] = t0
			movi @t0, 0x3FF55554FBDAD752
			mem64[p + cglb.GlbCameraDesc.aspect] = t0
			movi @t0, 0x3F847AE147AE147B
			mem64[p + cglb.GlbCameraDesc.znear] = t0

			// ---- Scene descriptor ----
			addr @a0, g_desc
			a1 = cglb.GlbSceneDesc.SIZE
			invoke mem.zero
			addr @t0, g_mesh_arr
			addr @p, g_desc
			mem64[p + cglb.GlbSceneDesc.meshes] = t0
			movi @t0, 2
			mem64[p + cglb.GlbSceneDesc.mesh_count] = t0
			addr @t0, g_mat_exts
			mem64[p + cglb.GlbSceneDesc.mat_exts] = t0
			addr @t0, g_lights
			mem64[p + cglb.GlbSceneDesc.lights] = t0
			movi @t0, 4
			mem64[p + cglb.GlbSceneDesc.light_count] = t0
			addr @t0, g_cam
			mem64[p + cglb.GlbSceneDesc.camera] = t0

			r0 = 0
		end
		ret
	end

// ---- GLB Container Verification ----

align 4
verify_container:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(jlen: u64, blen: u64, jptr: u64, bptr: u64, bhdr: u64, idx: u64, padc: u64), align 16
			let buf @ abi.s0, len @ abi.s1, chunkp @ abi.s2, rcv @ abi.s3
			buf = a0
			len = a1
			chunkp = a2
			t0 = 0
			rcv = t0

			// magic + version + total length
			t0 = mem32[buf]
			movi @t1, GLB_MAGIC
			if t0 ~= t1 then
				movi @t0, 60
				rcv = t0
			end
			t0 = rcv
			if t0 == 0 then
				t0 = mem32[buf + 4]
				if t0 ~= 2 then
					movi @t0, 61
					rcv = t0
				end
			end
			t0 = rcv
			if t0 == 0 then
				t0 = mem32[buf + 8]
				if t0 ~= len then
					movi @t0, 62
					rcv = t0
				end
			end
			if rcv == 0 then
				t0 = len
				movi @t1, 3
				t0 &= t1
				if t0 ~= 0 then
					movi @t0, 63
					rcv = t0
				end
			end

			// chunk descriptors
			if rcv == 0 then
				t0 = mem64[chunkp + iou.GlbChunks.json_ptr]
				mem64[stack + frame.jptr] = t0
				t0 = mem64[chunkp + iou.GlbChunks.json_len]
				mem64[stack + frame.jlen] = t0
				t0 = mem64[chunkp + iou.GlbChunks.bin_ptr]
				mem64[stack + frame.bptr] = t0
				t0 = mem64[chunkp + iou.GlbChunks.bin_len]
				mem64[stack + frame.blen] = t0
				// json_ptr == buf+20
				t0 = buf
				t0 += 20
				t1 = mem64[stack + frame.jptr]
				if t0 ~= t1 then
					movi @t0, 64
					rcv = t0
				end
			end
			if rcv == 0 then
				t0 = mem64[stack + frame.jlen]
				t1 = 3
				t0 &= t1
				if t0 ~= 0 then
					movi @t0, 65
					rcv = t0
				end
				t0 = mem64[stack + frame.blen]
				t1 = 3
				t0 &= t1
				if t0 ~= 0 then
					movi @t0, 66
					rcv = t0
				end
			end
			if rcv == 0 then
				// exact total = 28 + json_len + bin_len and u32 header lengths
				t0 = mem64[stack + frame.jlen]
				t1 = mem64[stack + frame.blen]
				t0 += t1
				t0 += 28
				if t0 ~= len then
					movi @t0, 67
					rcv = t0
				end
			end
			if rcv == 0 then
				t0 = mem32[buf + 12]
				t1 = mem64[stack + frame.jlen]
				if t0 ~= t1 then
					movi @t0, 68
					rcv = t0
				end
			end
			if rcv == 0 then
				t0 = mem32[buf + 16]
				movi @t1, GLB_CHUNK_JSON
				if t0 ~= t1 then
					movi @t0, 69
					rcv = t0
				end
			end
			if rcv == 0 then
				t0 = buf
				t0 += 20
				t1 = mem64[stack + frame.jlen]
				t0 += t1
				mem64[stack + frame.bhdr] = t0
				t1 = t0
				t1 += 8
				t0 = mem64[stack + frame.bptr]
				if t1 ~= t0 then
					movi @t0, 70
					rcv = t0
				end
			end
			if rcv == 0 then
				t0 = mem64[stack + frame.bhdr]
				t1 = mem32[t0]
				t0 = mem64[stack + frame.blen]
				if t1 ~= t0 then
					movi @t0, 71
					rcv = t0
				end
			end
			if rcv == 0 then
				t0 = mem64[stack + frame.bhdr]
				t0 = mem32[t0 + 4]
				movi @t1, GLB_CHUNK_BIN
				if t0 ~= t1 then
					movi @t0, 72
					rcv = t0
				end
			end
			if rcv == 0 then
				t0 = mem64[stack + frame.bptr]
				t1 = mem64[stack + frame.blen]
				t0 += t1
				t1 = buf
				t1 += len
				if t0 ~= t1 then
					movi @t0, 73
					rcv = t0
				end
			end
			// exact BIN byte length for this 2-mesh scene (512 + 432 + 432 + 288 + 72)
			if rcv == 0 then
				t0 = mem64[stack + frame.blen]
				movi @t1, GLB_BIN_LEN
				if t0 ~= t1 then
					movi @t0, 74
					rcv = t0
				end
			end
			// JSON padding must be 0..3 trailing 0x20 spaces after closing '}'
			if rcv == 0 then
				t0 = mem64[stack + frame.jptr]
				t1 = mem64[stack + frame.jlen]
				t0 += t1
				t0 -= 1
				mem64[stack + frame.idx] = t0
				movi @t1, 0
				mem64[stack + frame.padc] = t1
				t1 = 0
				while t1 <u 3 do
					t0 = mem64[stack + frame.idx]
					t0 = mem8[t0]
					if t0 ~= 32 then
						break
					end
					t0 = mem64[stack + frame.idx]
					t0 -= 1
					mem64[stack + frame.idx] = t0
					t1 += 1
					mem64[stack + frame.padc] = t1
				end
				t1 = mem64[stack + frame.idx]
				t1 = mem8[t1]
				if t1 ~= 125 then
					movi @t0, 75
					rcv = t0
				end
			end
			r0 = rcv
		end
		ret
	end

// ---- JSON Top-Level / extensionsUsed Verification ----

align 4
verify_json_top:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, locals(tok: i64), align 16
			let doc @ abi.s0, rcv @ abi.s1
			doc = a0
			t0 = 0
			rcv = t0

			// nodes size == 7 (2 meshes + 4 lights + 1 camera)
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_nodes
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 80
					rcv = t0
				else
					mem64[stack + frame.tok] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				invoke token_size
				if r0 ~= 7 then
					movi @t0, 81
					rcv = t0
				end
			end

			// meshes array size == 2
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_meshes
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 82
					rcv = t0
				else
					mem64[stack + frame.tok] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				invoke token_size
				if r0 ~= 2 then
					movi @t0, 83
					rcv = t0
				end
			end

			// materials array size == 2
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_materials
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 84
					rcv = t0
				else
					mem64[stack + frame.tok] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				invoke token_size
				if r0 ~= 2 then
					movi @t0, 85
					rcv = t0
				end
			end

			// accessors size == 8
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_accessors
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 86
					rcv = t0
				else
					mem64[stack + frame.tok] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				invoke token_size
				if r0 ~= 8 then
					movi @t0, 87
					rcv = t0
				end
			end

			// bufferViews size == 8
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_bvs
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 88
					rcv = t0
				else
					mem64[stack + frame.tok] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				invoke token_size
				if r0 ~= 8 then
					movi @t0, 89
					rcv = t0
				end
			end

			// extensionsUsed: exactly 6 entries and all expected extension names present
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_ext_used
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 90
					rcv = t0
				else
					mem64[stack + frame.tok] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				invoke token_size
				if r0 ~= 6 then
					movi @t0, 91
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				addr @a2, s_ext_trans
				invoke array_has_str
				if r0 == 0 then
					movi @t0, 92
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				addr @a2, s_ext_ior
				invoke array_has_str
				if r0 == 0 then
					movi @t0, 93
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				addr @a2, s_ext_clearcoat
				invoke array_has_str
				if r0 == 0 then
					movi @t0, 94
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				addr @a2, s_ext_sheen
				invoke array_has_str
				if r0 == 0 then
					movi @t0, 95
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				addr @a2, s_ext_emissive
				invoke array_has_str
				if r0 == 0 then
					movi @t0, 96
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.tok]
				addr @a2, s_ext_lights
				invoke array_has_str
				if r0 == 0 then
					movi @t0, 97
					rcv = t0
				end
			end

			r0 = rcv
		end
		ret
	end

// ---- Meshes / Accessors / BBox Verification ----

align 4
verify_json_meshes:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, locals(t_meshes: i64, t_mesh: i64, t_prims: i64, t_prim: i64, t_attrs: i64, t_accs: i64, t_acc: i64, t_tmp: i64, t_bufs: i64), align 16
			let doc @ abi.s0, rcv @ abi.s1
			doc = a0
			t0 = 0
			rcv = t0

			// meshes[0] = GlassTent with POSITION/NORMAL/TEXCOORD_0
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_meshes
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 100
					rcv = t0
				else
					mem64[stack + frame.t_meshes] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_meshes]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 101
					rcv = t0
				else
					mem64[stack + frame.t_mesh] = r0
				end
			end
			if rcv == 0 then
				// name == "GlassTent"
				a0 = doc
				a1 = mem64[stack + frame.t_mesh]
				addr @a2, s_k_name
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 102
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_name0
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 103
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mesh]
				addr @a2, s_k_primitives
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 104
					rcv = t0
				else
					mem64[stack + frame.t_prims] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_prims]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 105
					rcv = t0
				else
					mem64[stack + frame.t_prim] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_prim]
				addr @a2, s_k_attributes
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 106
					rcv = t0
				else
					mem64[stack + frame.t_attrs] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_attrs]
				addr @a2, s_k_position
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 107
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_attrs]
				addr @a2, s_k_normal
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 108
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_attrs]
				addr @a2, s_k_texcoord0
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 109
					rcv = t0
				end
			end

			// meshes[1] = PaintedBox with TEXCOORD_0
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_meshes]
				a2 = 1
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 110
					rcv = t0
				else
					mem64[stack + frame.t_mesh] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mesh]
				addr @a2, s_k_name
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 111
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_name1
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 112
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mesh]
				addr @a2, s_k_primitives
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 113
					rcv = t0
				else
					mem64[stack + frame.t_prims] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_prims]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 114
					rcv = t0
				else
					mem64[stack + frame.t_prim] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_prim]
				addr @a2, s_k_attributes
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 115
					rcv = t0
				else
					mem64[stack + frame.t_attrs] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_attrs]
				addr @a2, s_k_texcoord0
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 116
					rcv = t0
				end
			end

			// accessors[]
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_accessors
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 120
					rcv = t0
				else
					mem64[stack + frame.t_accs] = r0
				end
			end
			// accessors[0] POSITION count=13 (5 smooth + 8 sharp corners), type VEC3, bbox min/max exact
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_accs]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 121
					rcv = t0
				else
					mem64[stack + frame.t_acc] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_count
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 122
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 13
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 123
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_type
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 124
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_v_vec3
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 125
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_min
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 126
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_bbox_min
				a3 = 3
				movi @a4, 0x3F1A36E2EB1C432D
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 127
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_max
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 128
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_bbox_max
				a3 = 3
				movi @a4, 0x3F1A36E2EB1C432D
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 129
					rcv = t0
				end
			end
			// accessors[2] TEXCOORD_0 VEC2 count15; accessors[3] INDICES u16 count15
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_accs]
				a2 = 2
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 130
					rcv = t0
				else
					mem64[stack + frame.t_acc] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_type
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 131
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_v_vec2
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 132
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_accs]
				a2 = 3
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 133
					rcv = t0
				else
					mem64[stack + frame.t_acc] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_comp_type
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 134
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 5123
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 135
					rcv = t0
				end
			end
			// accessors[4] mesh1 POSITION count=36, finite min/max
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_accs]
				a2 = 4
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 136
					rcv = t0
				else
					mem64[stack + frame.t_acc] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_count
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 137
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 36
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 138
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_min
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 139
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				invoke f64_array_all_finite
				if r0 == 0 then
					movi @t0, 140
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_max
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 141
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				invoke f64_array_all_finite
				if r0 == 0 then
					movi @t0, 142
					rcv = t0
				end
			end
			// buffers[0].byteLength == GLB_BIN_LEN (1672)
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_buffers
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 143
					rcv = t0
				else
					mem64[stack + frame.t_bufs] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_bufs]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 144
					rcv = t0
				else
					mem64[stack + frame.t_acc] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_byteLength
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 145
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = GLB_BIN_LEN
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 146
					rcv = t0
				end
			end

			r0 = rcv
		end
		ret
	end

// ---- Camera + Camera Node Verification ----

align 4
verify_json_camera:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, locals(t_cams: i64, t_cam: i64, t_persp: i64, t_nodes: i64, t_node: i64, t_tmp: i64, t_tmp2: i64), align 16
			let doc @ abi.s0, rcv @ abi.s1
			doc = a0
			t0 = 0
			rcv = t0

			// cameras array size == 1
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_cameras
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 160
					rcv = t0
				else
					mem64[stack + frame.t_cams] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_cams]
				invoke token_size
				if r0 ~= 1 then
					movi @t0, 161
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_cams]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 162
					rcv = t0
				else
					mem64[stack + frame.t_cam] = r0
				end
			end
			// type == "perspective"
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_cam]
				addr @a2, s_k_type
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 163
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_v_perspective
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 164
					rcv = t0
				end
			end
			// perspective object yfov/znear/aspectRatio
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_cam]
				addr @a2, s_k_perspective
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 165
					rcv = t0
				else
					mem64[stack + frame.t_persp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_persp]
				addr @a2, s_k_yfov
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 166
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FE921FB54442D18
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 167
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_persp]
				addr @a2, s_k_znear
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 168
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3F847AE147AE147B
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 169
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_persp]
				addr @a2, s_k_aspect
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 170
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FF55554FBDAD752
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 171
					rcv = t0
				end
			end

			// nodes[6] camera node: camera=0, translation (1,3,-2), rotation [0,-1/sqrt2,0,1/sqrt2]
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_nodes
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 172
					rcv = t0
				else
					mem64[stack + frame.t_nodes] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_nodes]
				a2 = 6
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 173
					rcv = t0
				else
					mem64[stack + frame.t_node] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_camera
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 174
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 0
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 175
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_translation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 176
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_tr_cam
				a3 = 3
				movi @a4, 0x3F1A36E2EB1C432D
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 177
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_rotation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 178
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_q_px
				a3 = 4
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 179
					rcv = t0
				end
			end

			r0 = rcv
		end
		ret
	end

// ---- Lights Punctual + Light Nodes Verification ----

align 4
verify_json_lights:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, locals(t_ext: i64, t_kl: i64, t_lights: i64, t_li: i64, t_spot: i64, t_tmp: i64, t_tmp2: i64, t_nodes: i64, t_node: i64), align 16
			let doc @ abi.s0, rcv @ abi.s1
			doc = a0
			t0 = 0
			rcv = t0

			// extensions.KHR_lights_punctual.lights
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_extensions
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 190
					rcv = t0
				else
					mem64[stack + frame.t_ext] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_ext]
				addr @a2, s_k_klp
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 191
					rcv = t0
				else
					mem64[stack + frame.t_kl] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_kl]
				addr @a2, s_k_lights
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 192
					rcv = t0
				else
					mem64[stack + frame.t_lights] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_lights]
				invoke token_size
				if r0 ~= 4 then
					movi @t0, 193
					rcv = t0
				end
			end

			// Light 0 point: type, color (1,0.5,0.25), intensity 1.0
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_lights]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 194
					rcv = t0
				else
					mem64[stack + frame.t_li] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_type
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 195
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_v_point
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 196
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_color
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 197
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_col0
				a3 = 3
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 198
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_intensity
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 199
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FF0000000000000
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 200
					rcv = t0
				end
			end

			// Light 1 spot: type spot, color, intensity 1.0, spot inner 0.2/outer 0.5
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_lights]
				a2 = 1
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 201
					rcv = t0
				else
					mem64[stack + frame.t_li] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_type
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 202
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_v_spot
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 203
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_color
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 204
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_col1
				a3 = 3
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 205
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_spot
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 206
					rcv = t0
				else
					mem64[stack + frame.t_spot] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_spot]
				addr @a2, s_k_inner
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 207
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FC999999999999A
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 208
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_spot]
				addr @a2, s_k_outer
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 209
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FE0000000000000
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 210
					rcv = t0
				end
			end

			// Light 2 area->spot: type spot, intensity 1.0, spot inner 0 outer pi/2
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_lights]
				a2 = 2
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 211
					rcv = t0
				else
					mem64[stack + frame.t_li] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_type
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 212
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_v_spot
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 213
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_intensity
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 214
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FF0000000000000
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 215
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_spot
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 216
					rcv = t0
				else
					mem64[stack + frame.t_spot] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_spot]
				addr @a2, s_k_inner
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 217
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x0000000000000000
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 218
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_spot]
				addr @a2, s_k_outer
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 219
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FF921FB54442D18
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 220
					rcv = t0
				end
			end

			// Light 3 directional: type directional, intensity 3.0
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_lights]
				a2 = 3
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 221
					rcv = t0
				else
					mem64[stack + frame.t_li] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_type
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 222
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_v_directional
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 223
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_li]
				addr @a2, s_k_intensity
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 224
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x4008000000000000
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 225
					rcv = t0
				end
			end

			// nodes[2..5] light nodes: extensions link + translation + rotation
			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_nodes
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 230
					rcv = t0
				else
					mem64[stack + frame.t_nodes] = r0
				end
			end
			// helper sequence repeated per light node
			// Node 2 (point): light ext == 0, translation d_tr_l0; no rotation expected
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_nodes]
				a2 = 2
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 231
					rcv = t0
				else
					mem64[stack + frame.t_node] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_translation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 232
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_tr_l0
				a3 = 3
				movi @a4, 0x3F1A36E2EB1C432D
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 233
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_extensions
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 234
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_k_klp
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 235
					rcv = t0
				else
					mem64[stack + frame.t_tmp2] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp2]
				addr @a2, s_k_light
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 236
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 0
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 237
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_rotation
				invoke js.object_get
				if r0 >=s 0 then
					movi @t0, 238
					rcv = t0
				end
			end

			// Node 3 (spot, dir +X): translation d_tr_l1, rotation d_q_px
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_nodes]
				a2 = 3
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 240
					rcv = t0
				else
					mem64[stack + frame.t_node] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_translation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 241
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_tr_l1
				a3 = 3
				movi @a4, 0x3F1A36E2EB1C432D
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 242
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_rotation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 243
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_q_px
				a3 = 4
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 244
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_extensions
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 245
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_k_klp
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 246
					rcv = t0
				else
					mem64[stack + frame.t_tmp2] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp2]
				addr @a2, s_k_light
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 247
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 1
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 248
					rcv = t0
				end
			end

			// Node 4 (area, dir -Z): translation d_tr_l2, rotation d_q_negz
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_nodes]
				a2 = 4
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 250
					rcv = t0
				else
					mem64[stack + frame.t_node] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_translation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 251
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_tr_l2
				a3 = 3
				movi @a4, 0x3F1A36E2EB1C432D
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 252
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_rotation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 253
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_q_negz
				a3 = 4
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 254
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_extensions
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 255
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_k_klp
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 256
					rcv = t0
				else
					mem64[stack + frame.t_tmp2] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp2]
				addr @a2, s_k_light
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 257
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 2
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 258
					rcv = t0
				end
			end

			// Node 5 (directional, dir +Y Z-up -> -Z Y-up): translation d_tr_l3, rotation identity
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_nodes]
				a2 = 5
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 260
					rcv = t0
				else
					mem64[stack + frame.t_node] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_translation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 261
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_tr_l3
				a3 = 3
				movi @a4, 0x3F1A36E2EB1C432D
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 262
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_rotation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 263
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_q_id
				a3 = 4
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 264
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_extensions
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 265
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_k_klp
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 266
					rcv = t0
				else
					mem64[stack + frame.t_tmp2] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp2]
				addr @a2, s_k_light
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 267
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 3
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 268
					rcv = t0
				end
			end

			r0 = rcv
		end
		ret
	end

// ---- Materials Verification ----

align 4
verify_json_materials:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, locals(t_mats: i64, t_mat: i64, t_pbr: i64, t_ext: i64, t_sub: i64, t_tmp: i64), align 16
			let doc @ abi.s0, rcv @ abi.s1
			doc = a0
			t0 = 0
			rcv = t0

			if rcv == 0 then
				a0 = doc
				a1 = 0
				addr @a2, s_k_materials
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 280
					rcv = t0
				else
					mem64[stack + frame.t_mats] = r0
				end
			end
			// Material 0: name, PBR metallic/roughness/linear base color, transmission + ior
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mats]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 281
					rcv = t0
				else
					mem64[stack + frame.t_mat] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mat]
				addr @a2, s_k_name
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 282
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_name0
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 283
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mat]
				addr @a2, s_k_pbr
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 284
					rcv = t0
				else
					mem64[stack + frame.t_pbr] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_pbr]
				addr @a2, s_k_baseColor
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 285
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 286
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FE27B89F9CE8C4B
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 287
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_pbr]
				addr @a2, s_k_metallic
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 288
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FE999999999999A
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 289
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_pbr]
				addr @a2, s_k_roughness
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 290
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FC999999999999A
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 291
					rcv = t0
				end
			end
			// Mat0 extensions: transmission 0.6, ior 1.45
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mat]
				addr @a2, s_k_extensions
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 292
					rcv = t0
				else
					mem64[stack + frame.t_ext] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_ext]
				addr @a2, s_k_trans
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 293
					rcv = t0
				else
					mem64[stack + frame.t_sub] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_sub]
				addr @a2, s_k_factor
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 294
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FE3333333333333
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 295
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_ext]
				addr @a2, s_k_ior
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 296
					rcv = t0
				else
					mem64[stack + frame.t_sub] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_sub]
				addr @a2, s_k_iorv
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 297
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FF7333333333333
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 298
					rcv = t0
				end
			end

			// Material 1: alphaMode BLEND, emissiveFactor, clearcoat/sheen/emissive_strength
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mats]
				a2 = 1
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 300
					rcv = t0
				else
					mem64[stack + frame.t_mat] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mat]
				addr @a2, s_k_name
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 301
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_name1
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 302
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mat]
				addr @a2, s_k_alphaMode
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 303
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, s_v_blend
				invoke js.token_equals
				if r0 == 0 then
					movi @t0, 304
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mat]
				addr @a2, s_k_emissive_factor
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 305
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_emissive
				a3 = 3
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 306
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_mat]
				addr @a2, s_k_extensions
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 307
					rcv = t0
				else
					mem64[stack + frame.t_ext] = r0
				end
			end
			// clearcoatFactor 0.8, clearcoatRoughnessFactor 0.15
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_ext]
				addr @a2, s_k_clearcoat
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 308
					rcv = t0
				else
					mem64[stack + frame.t_sub] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_sub]
				addr @a2, s_k_cc_factor
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 309
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FE999999999999A
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 310
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_sub]
				addr @a2, s_k_cc_rough
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 311
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FC3333333333333
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 312
					rcv = t0
				end
			end
			// sheen color [0.3,0.4,0.5], rough 0.6
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_ext]
				addr @a2, s_k_sheen
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 313
					rcv = t0
				else
					mem64[stack + frame.t_sub] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_sub]
				addr @a2, s_k_sheen_color
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 314
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				addr @a2, d_sheen
				a3 = 3
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 315
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_sub]
				addr @a2, s_k_sheen_rough
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 316
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x3FE3333333333333
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 317
					rcv = t0
				end
			end
			// emissive strength 5.0
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_ext]
				addr @a2, s_k_emissive_ext
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 318
					rcv = t0
				else
					mem64[stack + frame.t_sub] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_sub]
				addr @a2, s_k_emissive_strength
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 319
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				a0 = doc
				a1 = mem64[stack + frame.t_tmp]
				movi @a2, 0x4014000000000000
				movi @a3, 0x3F50624DD2F1A9FC
				invoke check_num_close_tok
				if r0 == 0 then
					movi @t0, 320
					rcv = t0
				end
			end

			r0 = rcv
		end
		ret
	end

// check_num_close_tok(arg0=doc, arg1=tok, arg2=expected_bits, arg3=tol_bits) -> ret0=1
contract check_num_close_tok
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

align 4
check_num_close_tok:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let exp @ abi.s0, tol @ abi.s1, fbits @ abi.s2
			exp = a2
			tol = a3
			invoke js.as_f64_bits
			fbits = r0
			if r1 == 0 then
				r0 = 0
			else
				a0 = fbits
				invoke check_finite_bits
				if r0 == 0 then
					r0 = 0
				else
					a0 = fbits
					a1 = exp
					a2 = tol
					invoke check_close
				end
			end
		end
		ret
	end

// ---- BIN Geometry / Normals / UV Verification ----

align 4
verify_bin:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(binp: u64), align 16
			let chunkp @ abi.s0, rcv @ abi.s1
			chunkp = a0
			t0 = mem64[chunkp + iou.GlbChunks.bin_ptr]
			mem64[stack + frame.binp] = t0
			t0 = 0
			rcv = t0

			// All position/normal/uv f32s must be finite
			// Mesh 0 (13 verts, 15 u16 idx): pos=0..155, nrm=156..311, uv=312..415, idx=416..445 (+2 pad = 448)
			// Mesh 1 (36 verts, 36 u16 idx): pos=448..879, nrm=880..1311, uv=1312..1599, idx=1600..1671
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 39
				invoke bin_f32_finite
				if r0 == 0 then
					movi @t0, 330
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a0 += 156
				a1 = 39
				invoke bin_f32_finite
				if r0 == 0 then
					movi @t0, 331
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a0 += 448
				a1 = 108
				invoke bin_f32_finite
				if r0 == 0 then
					movi @t0, 332
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a0 += 880
				a1 = 108
				invoke bin_f32_finite
				if r0 == 0 then
					movi @t0, 333
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a0 += 312
				a1 = 26
				invoke bin_f32_finite
				if r0 == 0 then
					movi @t0, 334
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a0 += 1312
				a1 = 72
				invoke bin_f32_finite
				if r0 == 0 then
					movi @t0, 335
					rcv = t0
				end
			end

			// Mesh 0 Y-up positions: ov0=v2(-1,0.3,1), ov5=v0(0,0.5,1), ov6=v1(0,0.5,-1)
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 60
				addr @a2, d_pos0
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 336
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 72
				addr @a2, d_pos1
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 337
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 0
				addr @a2, d_pos2
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 338
					rcv = t0
				end
			end

			// Mesh 0 smooth/crease normals:
			// ov5(v0 roof)/ov6(v1 roof) -> (0,1,0); ov0(v2 left) -> (-0.196,0.981,0)
			// tri4 flap corners: ov11(v0 flap), ov4(v6 smooth flap), ov12(v1 flap) -> (1,0,0)
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 156 + 5 * 12
				addr @a2, d_nrm_shared
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 339
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 156 + 6 * 12
				addr @a2, d_nrm_shared
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 340
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 156
				addr @a2, d_nrm_left
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 341
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 156 + 11 * 12
				addr @a2, d_nrm_flap
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 342
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 156 + 4 * 12
				addr @a2, d_nrm_flap
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 343
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 156 + 12 * 12
				addr @a2, d_nrm_flap
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 344
					rcv = t0
				end
			end

			// V-flipped UVs: mesh0 uv0 = (0.25, 0.75); mesh1 corner uv0 = (0.125, 0.75)
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 312
				movi @a2, 0x3FD0000000000000
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_f32_val
				if r0 == 0 then
					movi @t0, 345
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 316
				movi @a2, 0x3FE8000000000000
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_f32_val
				if r0 == 0 then
					movi @t0, 346
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 1312
				movi @a2, 0x3FC0000000000000
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_f32_val
				if r0 == 0 then
					movi @t0, 347
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = mem64[stack + frame.binp]
				a1 = 1316
				movi @a2, 0x3FE8000000000000
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_f32_val
				if r0 == 0 then
					movi @t0, 348
					rcv = t0
				end
			end

			r0 = rcv
		end
		ret
	end

// check_f32_triple(arg0=bin_ptr, arg1=byte_off, arg2=*exp_f64[3]) -> ret0=1
contract check_f32_triple
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

align 4
check_f32_triple:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let binp @ abi.s0, off @ abi.s1, exp @ abi.s2
			binp = a0
			off = a1
			exp = a2
			a0 = binp
			a1 = off
			a2 = mem64[exp]
			movi @a3, 0x3F1A36E2EB1C432D
			invoke check_f32_val
			if r0 == 0 then
				r0 = 0
			else
				a0 = binp
				a1 = off
				a1 += 4
				a2 = mem64[exp + 8]
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_f32_val
				if r0 == 0 then
					r0 = 0
				else
					a0 = binp
					a1 = off
					a1 += 8
					a2 = mem64[exp + 16]
					movi @a3, 0x3F1A36E2EB1C432D
					invoke check_f32_val
				end
			end
		end
		ret
	end

// ---- Edge Cases: JSON escaping, antiparallel/vertical look-at, degenerate smooth normals, corner-UV bound, mat_exts=NULL+alpha ----

align 4
verify_edge_cases:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(chunks: u8[32], doc: u8[32], glb_len: u64, tok: i64, t_nodes: i64, t_node: i64), align 16
			let p @ abi.s0, rcv @ abi.s1, bbp @ abi.s2
			rcv = 0
			addr @bbp, g_bb

			// Edge Case 1: degenerate tri + corner_uv with ex.vert_count=1 < 3 + escaped name + antiparallel/vertical lights
			addr @a0, g_tent
			a1 = abi0.EditMesh.SIZE
			invoke mem.zero
			addr @p, g_tent
			addr @t0, d_deg_vx
			mem64[p + abi0.EditMesh.verts_x] = t0
			addr @t0, d_deg_vy
			mem64[p + abi0.EditMesh.verts_y] = t0
			addr @t0, d_deg_vz
			mem64[p + abi0.EditMesh.verts_z] = t0
			addr @t0, d_deg_i0
			mem64[p + abi0.EditMesh.tris_i0] = t0
			addr @t0, d_deg_i1
			mem64[p + abi0.EditMesh.tris_i1] = t0
			addr @t0, d_deg_i2
			mem64[p + abi0.EditMesh.tris_i2] = t0
			movi @t0, 3
			mem32[p + abi0.EditMesh.vert_count] = t0:32
			movi @t0, 1
			mem32[p + abi0.EditMesh.tri_count] = t0:32
			movi @t0, 0x80FFFFFF
			mem32[p + abi0.EditMesh.mat_rgba] = t0:32
			movi @t0, (abi0.MESH_FLAG_HAS_EXTRA | abi0.MESH_FLAG_CORNER_UV)
			mem32[p + abi0.EditMesh.flags] = t0:32
			addr @t0, g_tent_extra
			mem64[p + abi0.EditMesh.name_off] = t0

			addr @a0, g_tent_extra
			a1 = abi0.MeshExtra.SIZE
			invoke mem.zero
			addr @p, g_tent_extra
			addr @t0, d_tent_uv
			mem64[p + abi0.MeshExtra.uv_u] = t0
			mem64[p + abi0.MeshExtra.uv_v] = t0
			movi @t0, 1
			mem32[p + abi0.MeshExtra.vert_count] = t0:32

			addr @p, g_mesh_arr
			addr @t0, g_tent
			mem64[p] = t0

			addr @a0, g_mat_exts
			a1 = cglb.GlbMatExtDesc.SIZE
			invoke mem.zero
			addr @p, g_mat_exts
			movi @t0, 0x4041800000000000
			mem64[p + cglb.GlbMatExtDesc.smooth_angle_deg] = t0
			addr @t0, s_name_esc
			mem64[p + cglb.GlbMatExtDesc.name_ptr] = t0
			movi @t0, 11
			mem32[p + cglb.GlbMatExtDesc.name_len] = t0:32

			// 2 directional lights: L0 antiparallel (Z-up dir (0,-1,0) -> Y-up (0,0,+1)), L1 vertical +Y (Z-up dir (0,0,1) -> Y-up (0,+1,0))
			addr @a0, g_lights
			a1 = cglb.GlbLightDesc.SIZE
			a1 <<= 1
			invoke mem.zero
			addr @p, g_lights
			movi @t0, 3
			mem32[p + cglb.GlbLightDesc.kind] = t0:32
			movi @t0, 0xBFF0000000000000
			mem64[p + cglb.GlbLightDesc.dir + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[p + cglb.GlbLightDesc.color] = t0
			mem64[p + cglb.GlbLightDesc.power] = t0

			addr @p, g_lights
			p += cglb.GlbLightDesc.SIZE
			movi @t0, 3
			mem32[p + cglb.GlbLightDesc.kind] = t0:32
			movi @t0, 0x3FF0000000000000
			mem64[p + cglb.GlbLightDesc.dir + 16] = t0
			mem64[p + cglb.GlbLightDesc.color] = t0
			mem64[p + cglb.GlbLightDesc.power] = t0

			addr @a0, g_desc
			a1 = cglb.GlbSceneDesc.SIZE
			invoke mem.zero
			addr @p, g_desc
			addr @t0, g_mesh_arr
			mem64[p + cglb.GlbSceneDesc.meshes] = t0
			movi @t0, 1
			mem64[p + cglb.GlbSceneDesc.mesh_count] = t0
			addr @t0, g_mat_exts
			mem64[p + cglb.GlbSceneDesc.mat_exts] = t0
			addr @t0, g_lights
			mem64[p + cglb.GlbSceneDesc.lights] = t0
			movi @t0, 2
			mem64[p + cglb.GlbSceneDesc.light_count] = t0

			a0 = bbp
			addr @a1, g_out_buf
			movi @a2, 131072
			invoke bb.init

			addr @a0, g_desc
			a1 = bbp
			invoke cglb.export_glb_scene
			if r0 ~= 0 then
				movi @t0, 400
				rcv = t0
			end
			if rcv == 0 then
				a0 = bbp
				invoke bb.len
				mem64[stack + frame.glb_len] = r0
				a1 = r0
				addr @a0, g_out_buf
				addr_stack @a2, frame.chunks
				invoke iou.parse_glb_chunks
				if r0 == 0 then
					movi @t0, 401
					rcv = t0
				end
			end
			// JSON with escaped quotes/backslashes/control chars MUST parse cleanly
			if rcv == 0 then
				addr_stack @t0, frame.chunks
				a0 = mem64[t0 + iou.GlbChunks.json_ptr]
				a1 = mem64[t0 + iou.GlbChunks.json_len]
				addr @a2, g_json_toks
				movi @a3, 8192
				addr_stack @a4, frame.doc
				invoke js.parse
				if r0 == 0 then
					movi @t0, 402
					rcv = t0
				end
			end
			// Verify antiparallel light node[1] rotation == (0,1,0,0) and vertical +Y light node[2] rotation == (sqrt2/2,0,0,sqrt2/2)
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = 0
				addr @a2, s_k_nodes
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 403
					rcv = t0
				else
					mem64[stack + frame.t_nodes] = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.t_nodes]
				a2 = 1
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 404
					rcv = t0
				else
					mem64[stack + frame.t_node] = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_rotation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 405
					rcv = t0
				else
					mem64[stack + frame.tok] = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.tok]
				addr @a2, d_q_antipar
				a3 = 4
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 406
					rcv = t0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.t_nodes]
				a2 = 2
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 407
					rcv = t0
				else
					mem64[stack + frame.t_node] = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.t_node]
				addr @a2, s_k_rotation
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 408
					rcv = t0
				else
					mem64[stack + frame.tok] = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.tok]
				addr @a2, d_q_posz
				a3 = 4
				movi @a4, 0x3F50624DD2F1A9FC
				invoke check_f64_array_close
				if r0 == 0 then
					movi @t0, 409
					rcv = t0
				end
			end
			// Verify degenerate triangle smooth normal == (0,1,0) and corner UV[1] clamped to (0.0, 1.0)
			// BIN layout for 1 tri (evc=3): pos=0..35, nrm=36..71, uv=72..95 (uv[0]=72..79, uv[1]=80..87)
			if rcv == 0 then
				addr_stack @t0, frame.chunks
				a0 = mem64[t0 + iou.GlbChunks.bin_ptr]
				a1 = 36
				addr @a2, d_nrm_shared
				invoke check_f32_triple
				if r0 == 0 then
					movi @t0, 410
					rcv = t0
				end
			end
			if rcv == 0 then
				addr_stack @t0, frame.chunks
				a0 = mem64[t0 + iou.GlbChunks.bin_ptr]
				a1 = 80
				movi @a2, 0x0000000000000000
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_f32_val
				if r0 == 0 then
					movi @t0, 411
					rcv = t0
				end
			end
			if rcv == 0 then
				addr_stack @t0, frame.chunks
				a0 = mem64[t0 + iou.GlbChunks.bin_ptr]
				a1 = 84
				movi @a2, 0x3FF0000000000000
				movi @a3, 0x3F1A36E2EB1C432D
				invoke check_f32_val
				if r0 == 0 then
					movi @t0, 412
					rcv = t0
				end
			end

			// Edge Case 2: mat_exts == NULL with alpha < 255 MUST emit extensionsUsed with KHR_materials_transmission + KHR_materials_ior
			if rcv == 0 then
				addr @p, g_desc
				t0 = 0
				mem64[p + cglb.GlbSceneDesc.mat_exts] = t0
				mem64[p + cglb.GlbSceneDesc.lights] = t0
				mem64[p + cglb.GlbSceneDesc.light_count] = t0

				a0 = bbp
				addr @a1, g_out_buf
				movi @a2, 131072
				invoke bb.init

				addr @a0, g_desc
				a1 = bbp
				invoke cglb.export_glb_scene
				if r0 ~= 0 then
					movi @t0, 420
					rcv = t0
				end
			end
			if rcv == 0 then
				a0 = bbp
				invoke bb.len
				a1 = r0
				addr @a0, g_out_buf
				addr_stack @a2, frame.chunks
				invoke iou.parse_glb_chunks
				if r0 == 0 then
					movi @t0, 421
					rcv = t0
				end
			end
			if rcv == 0 then
				addr_stack @t0, frame.chunks
				a0 = mem64[t0 + iou.GlbChunks.json_ptr]
				a1 = mem64[t0 + iou.GlbChunks.json_len]
				addr @a2, g_json_toks
				movi @a3, 8192
				addr_stack @a4, frame.doc
				invoke js.parse
				if r0 == 0 then
					movi @t0, 422
					rcv = t0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = 0
				addr @a2, s_k_ext_used
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 423
					rcv = t0
				else
					mem64[stack + frame.tok] = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.tok]
				addr @a2, s_ext_trans
				invoke array_has_str
				if r0 == 0 then
					movi @t0, 424
					rcv = t0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.tok]
				addr @a2, s_ext_ior
				invoke array_has_str
				if r0 == 0 then
					movi @t0, 425
					rcv = t0
				end
			end

			r0 = rcv
		end
		ret
	end

// ---- Timing Print Helper ----

align 4
print_bench_ms:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, locals(b: u8[32], buf: u8[128]), align 16
			let pfx @ abi.s0, ns @ abi.s1
			pfx = a0
			ns = a1

			addr_stack @a0, frame.b
			addr_stack @a1, frame.buf
			a2 = 128
			invoke bb.init

			addr_stack @a0, frame.b
			a1 = pfx
			invoke bb.push_cstr

			a0 = ns
			invoke fm.from_i64
			a0 := r0
			movi @a1, 0x412E848000000000
			invoke fm.div
			a1 := r0
			addr_stack @a0, frame.b
			invoke bb.push_f64_short

			addr_stack @a0, frame.b
			addr @a1, s_ms_nl
			invoke bb.push_cstr

			addr_stack @a0, frame.b
			invoke bb.len
			a2 := r0
			a0 = 1
			addr_stack @a1, frame.buf
			invoke linux.write_all
			r0 = 0
		end
		ret
	end

// ---- Sharp-Box Crease Normal Verification (8 verts, 12 tris, smooth=35deg, no corner UV) ----

align 4
verify_sharp_box_creases:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(chunks: u8[32], doc: u8[32], t_accs: i64, t_acc: i64, t_tmp: i64, binp: u64, nrm_i: u64, sum_abs: u64), align 16
			let p @ abi.s0, rcv @ abi.s1, bbp @ abi.s2
			rcv = 0
			addr @bbp, g_bb

			addr @a0, g_box
			movi @a1, 0x4010000000000000
			movi @a2, 0x4008000000000000
			movi @a3, 0x3FF8000000000000
			invoke em.make_box

			addr @p, g_mesh_arr
			addr @t0, g_box
			mem64[p] = t0

			addr @a0, g_mat_exts
			a1 = cglb.GlbMatExtDesc.SIZE
			invoke mem.zero
			addr @p, g_mat_exts
			movi @t0, 0x4041800000000000
			mem64[p + cglb.GlbMatExtDesc.smooth_angle_deg] = t0

			addr @a0, g_desc
			a1 = cglb.GlbSceneDesc.SIZE
			invoke mem.zero
			addr @p, g_desc
			addr @t0, g_mesh_arr
			mem64[p + cglb.GlbSceneDesc.meshes] = t0
			movi @t0, 1
			mem64[p + cglb.GlbSceneDesc.mesh_count] = t0
			addr @t0, g_mat_exts
			mem64[p + cglb.GlbSceneDesc.mat_exts] = t0

			a0 = bbp
			addr @a1, g_out_buf
			movi @a2, 131072
			invoke bb.init

			addr @a0, g_desc
			a1 = bbp
			invoke cglb.export_glb_scene
			if r0 ~= 0 then
				movi @t0, 440
				rcv = t0
			end
			if rcv == 0 then
				a0 = bbp
				invoke bb.len
				a1 := r0
				addr @a0, g_out_buf
				addr_stack @a2, frame.chunks
				invoke iou.parse_glb_chunks
				if r0 == 0 then
					movi @t0, 441
					rcv = t0
				end
			end
			if rcv == 0 then
				addr_stack @t0, frame.chunks
				a0 = mem64[t0 + iou.GlbChunks.json_ptr]
				a1 = mem64[t0 + iou.GlbChunks.json_len]
				addr @a2, g_json_toks
				movi @a3, 8192
				addr_stack @a4, frame.doc
				invoke js.parse
				if r0 == 0 then
					movi @t0, 442
					rcv = t0
				end
			end
			// POSITION accessor[0].count == 36 (all 8 box corners are 90deg sharp -> split)
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = 0
				addr @a2, s_k_accessors
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 443
					rcv = t0
				else
					mem64[stack + frame.t_accs] = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.t_accs]
				a2 = 0
				invoke js.array_get
				if r0 <s 0 then
					movi @t0, 444
					rcv = t0
				else
					mem64[stack + frame.t_acc] = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.t_acc]
				addr @a2, s_k_count
				invoke js.object_get
				if r0 <s 0 then
					movi @t0, 445
					rcv = t0
				else
					mem64[stack + frame.t_tmp] = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				a1 = mem64[stack + frame.t_tmp]
				a2 = 36
				invoke check_u32_eq
				if r0 == 0 then
					movi @t0, 446
					rcv = t0
				end
			end
			// Verify all 36 normals at bin+432 are axis-aligned: |nx|+|ny|+|nz| in [0.999, 1.001]
			if rcv == 0 then
				addr_stack @t0, frame.chunks
				t1 = mem64[t0 + iou.GlbChunks.bin_ptr]
				mem64[stack + frame.binp] = t1
				a0 = t1
				a0 += 432
				a1 = 108
				invoke bin_f32_finite
				if r0 == 0 then
					movi @t0, 447
					rcv = t0
				end
			end
			if rcv == 0 then
				t0 = 0
				mem64[stack + frame.nrm_i] = t0
				while t0 <u 36 do
					t1 = t0
					a0 = 12
					t1 *= a0
					t1 += 432
					p = mem64[stack + frame.binp]
					p += t1
					a0 = mem32[p]
					invoke fm.from_f32
					a0 := r0
					invoke fm.abs
					mem64[stack + frame.sum_abs] = r0
					a0 = mem32[p + 4]
					invoke fm.from_f32
					a0 := r0
					invoke fm.abs
					a0 := r0
					a1 = mem64[stack + frame.sum_abs]
					invoke fm.add
					mem64[stack + frame.sum_abs] = r0
					a0 = mem32[p + 8]
					invoke fm.from_f32
					a0 := r0
					invoke fm.abs
					a0 := r0
					a1 = mem64[stack + frame.sum_abs]
					invoke fm.add
					a0 := r0
					movi @a1, 0x3FF0000000000000
					movi @a2, 0x3F50624DD2F1A9FC
					invoke check_close
					if r0 == 0 then
						movi @t0, 448
						rcv = t0
						break
					end
					t0 = mem64[stack + frame.nrm_i]
					t0 += 1
					mem64[stack + frame.nrm_i] = t0
				end
			end

			addr @a0, g_box
			invoke em.free
			r0 = rcv
		end
		ret
	end

// ---- 34K-tri Smooth Grid Benchmark + Indexed-vs-Flat + 2.8K-tri Mixed Crease Benchmark ----

align 4
verify_grid_bench_and_indexed_vs_flat:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(chunks: u8[32], doc: u8[32], ts0: u8[16], ts1: u8[16], mesh: u8[96], out_p: u64, out_sz: u64, vx_p: u64, vy_p: u64, vz_p: u64, i0_p: u64, i1_p: u64, i2_p: u64, t_accs: i64, t_acc: i64, t_tmp: i64, smooth_min: u64[3], smooth_max: u64[3], ix: u64, iy: u64, ti: u64, vi: u64, grid_n: u64, grid_vc: u64, grid_tc: u64), align 16
			let p @ abi.s0, rcv @ abi.s1, bbp @ abi.s2, slab @ abi.s3
			rcv = 0
			addr @bbp, g_bb

			// Allocate 8 MiB output buffer + 2 MiB mesh scratch slab
			movi @a0, 8388608
			mem64[stack + frame.out_sz] = a0
			invoke vm.alloc_rw
			mem64[stack + frame.out_p] = r0
			if r0 == 0 then
				r0 = 460
			else
				movi @a0, 2097152
				invoke vm.alloc_rw
				slab = r0
				if slab == 0 then
					a0 = mem64[stack + frame.out_p]
					a1 = mem64[stack + frame.out_sz]
					invoke vm.free
					r0 = 461
				else
					// Sub-allocate vx, vy, vz (17424*8 = 139392 each) and i0, i1, i2 (34322*4 = 137288 each)
					t0 = slab
					movi @t1, 147456
					mem64[stack + frame.vx_p] = t0
					t0 += t1
					mem64[stack + frame.vy_p] = t0
					t0 += t1
					mem64[stack + frame.vz_p] = t0
					t0 += t1
					mem64[stack + frame.i0_p] = t0
					t0 += t1
					mem64[stack + frame.i1_p] = t0
					t0 += t1
					mem64[stack + frame.i2_p] = t0

					// Build 132x132 smooth terrain grid (17424 verts, 34322 tris)
					// z = 0.0005 * ((ix - 65)^2 + (iy - 65)^2) -> gentle parabola, slopes < 5 deg
					movi @t0, 132
					mem64[stack + frame.grid_n] = t0
					movi @t0, 17424
					mem64[stack + frame.grid_vc] = t0
					movi @t0, 34322
					mem64[stack + frame.grid_tc] = t0

					t0 = 0
					mem64[stack + frame.iy] = t0
					mem64[stack + frame.vi] = t0
					while t0 <u 132 do
						t1 = 0
						mem64[stack + frame.ix] = t1
						while t1 <u 132 do
							// vx = ix, vy = iy
							a0 = t1
							invoke fm.from_i64
							t0 = mem64[stack + frame.vi]
							t0 <<= 3
							p = mem64[stack + frame.vx_p]
							mem64[p + t0] = r0

							a0 = mem64[stack + frame.iy]
							invoke fm.from_i64
							t0 = mem64[stack + frame.vi]
							t0 <<= 3
							p = mem64[stack + frame.vy_p]
							mem64[p + t0] = r0

							// vz = ((ix-65)^2 + (iy-65)^2) * 0.0005
							t0 = mem64[stack + frame.ix]
							t0 -= 65
							t0 *= t0
							t1 = mem64[stack + frame.iy]
							t1 -= 65
							t1 *= t1
							t0 += t1
							a0 = t0
							invoke fm.from_i64
							a0 := r0
							movi @a1, 0x3F40624DD2F1A9FC
							invoke fm.mul
							t0 = mem64[stack + frame.vi]
							t0 <<= 3
							p = mem64[stack + frame.vz_p]
							mem64[p + t0] = r0

							t0 = mem64[stack + frame.vi]
							t0 += 1
							mem64[stack + frame.vi] = t0
							t1 = mem64[stack + frame.ix]
							t1 += 1
							mem64[stack + frame.ix] = t1
						end
						t0 = mem64[stack + frame.iy]
						t0 += 1
						mem64[stack + frame.iy] = t0
					end

					// Fill 131*131*2 = 34322 triangles
					t0 = 0
					mem64[stack + frame.iy] = t0
					mem64[stack + frame.ti] = t0
					while t0 <u 131 do
						t1 = 0
						mem64[stack + frame.ix] = t1
						while t1 <u 131 do
							// v00 = iy*132 + ix
							a0 = mem64[stack + frame.iy]
							a1 = 132
							a0 *= a1
							a0 += t1
							a1 = a0
							a1 += 1
							a2 = a0
							a2 += 132
							a3 = a2
							a3 += 1
							a4 = mem64[stack + frame.ti]
							a4 <<= 2
							// tri A: (v00, v10, v11)
							p = mem64[stack + frame.i0_p]
							mem32[p + a4] = a0:32
							p = mem64[stack + frame.i1_p]
							mem32[p + a4] = a1:32
							p = mem64[stack + frame.i2_p]
							mem32[p + a4] = a3:32
							// tri B: (v00, v11, v01)
							a4 += 4
							p = mem64[stack + frame.i0_p]
							mem32[p + a4] = a0:32
							p = mem64[stack + frame.i1_p]
							mem32[p + a4] = a3:32
							p = mem64[stack + frame.i2_p]
							mem32[p + a4] = a2:32

							t0 = mem64[stack + frame.ti]
							t0 += 2
							mem64[stack + frame.ti] = t0
							t1 = mem64[stack + frame.ix]
							t1 += 1
							mem64[stack + frame.ix] = t1
						end
						t0 = mem64[stack + frame.iy]
						t0 += 1
						mem64[stack + frame.iy] = t0
					end

					// Setup EditMesh struct
					addr_stack @a0, frame.mesh
					a1 = abi0.EditMesh.SIZE
					invoke mem.zero
					addr_stack @p, frame.mesh
					t0 = mem64[stack + frame.vx_p]
					mem64[p + abi0.EditMesh.verts_x] = t0
					t0 = mem64[stack + frame.vy_p]
					mem64[p + abi0.EditMesh.verts_y] = t0
					t0 = mem64[stack + frame.vz_p]
					mem64[p + abi0.EditMesh.verts_z] = t0
					t0 = mem64[stack + frame.i0_p]
					mem64[p + abi0.EditMesh.tris_i0] = t0
					t0 = mem64[stack + frame.i1_p]
					mem64[p + abi0.EditMesh.tris_i1] = t0
					t0 = mem64[stack + frame.i2_p]
					mem64[p + abi0.EditMesh.tris_i2] = t0
					movi @t0, 17424
					mem32[p + abi0.EditMesh.vert_count] = t0:32
					movi @t0, 34322
					mem32[p + abi0.EditMesh.tri_count] = t0:32
					movi @t0, 0xFF80A060
					mem32[p + abi0.EditMesh.mat_rgba] = t0:32

					addr @p, g_mesh_arr
					addr_stack @t0, frame.mesh
					mem64[p] = t0

					addr @a0, g_mat_exts
					a1 = cglb.GlbMatExtDesc.SIZE
					invoke mem.zero
					addr @p, g_mat_exts
					movi @t0, 0x4041800000000000
					mem64[p + cglb.GlbMatExtDesc.smooth_angle_deg] = t0

					addr @a0, g_desc
					a1 = cglb.GlbSceneDesc.SIZE
					invoke mem.zero
					addr @p, g_desc
					addr @t0, g_mesh_arr
					mem64[p + cglb.GlbSceneDesc.meshes] = t0
					movi @t0, 1
					mem64[p + cglb.GlbSceneDesc.mesh_count] = t0
					addr @t0, g_mat_exts
					mem64[p + cglb.GlbSceneDesc.mat_exts] = t0

					// Warm-up run
					a0 = bbp
					a1 = mem64[stack + frame.out_p]
					a2 = mem64[stack + frame.out_sz]
					invoke bb.init
					addr @a0, g_desc
					a1 = bbp
					invoke cglb.export_glb_scene
					if r0 ~= 0 then
						movi @t0, 462
						rcv = t0
					end

					// Timed run: 34,322-tri smooth terrain GLB export
					if rcv == 0 then
						a0 = bbp
						a1 = mem64[stack + frame.out_p]
						a2 = mem64[stack + frame.out_sz]
						invoke bb.init
						a0 = 1
						addr_stack @a1, frame.ts0
						invoke linux.clock_gettime
						addr @a0, g_desc
						a1 = bbp
						invoke cglb.export_glb_scene
						if r0 ~= 0 then
							movi @t0, 463
							rcv = t0
						end
						a0 = 1
						addr_stack @a1, frame.ts1
						invoke linux.clock_gettime
					end
					if rcv == 0 then
						t0 = mem64[stack + frame.ts1 + 0]
						t1 = mem64[stack + frame.ts0 + 0]
						t0 -= t1
						movi @t1, 1000000000
						t0 *= t1
						t1 = mem64[stack + frame.ts1 + 8]
						t0 += t1
						t1 = mem64[stack + frame.ts0 + 8]
						t0 -= t1
						addr @a0, s_bench_34k
						a1 = t0
						invoke print_bench_ms
					end

					// Verify Case A indexed smooth terrain GLB: POSITION.count==17424, INDICES.count==102966, u16 (5123), all finite
					if rcv == 0 then
						a0 = bbp
						invoke bb.len
						a1 := r0
						a0 = mem64[stack + frame.out_p]
						addr_stack @a2, frame.chunks
						invoke iou.parse_glb_chunks
						if r0 == 0 then
							movi @t0, 464
							rcv = t0
						end
					end
					if rcv == 0 then
						addr_stack @t0, frame.chunks
						a0 = mem64[t0 + iou.GlbChunks.json_ptr]
						a1 = mem64[t0 + iou.GlbChunks.json_len]
						addr @a2, g_json_toks
						movi @a3, 8192
						addr_stack @a4, frame.doc
						invoke js.parse
						if r0 == 0 then
							movi @t0, 465
							rcv = t0
						end
					end
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = 0
						addr @a2, s_k_accessors
						invoke js.object_get
						if r0 <s 0 then
							movi @t0, 466
							rcv = t0
						else
							mem64[stack + frame.t_accs] = r0
						end
					end
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = mem64[stack + frame.t_accs]
						a2 = 0
						invoke js.array_get
						mem64[stack + frame.t_acc] = r0
						a1 := r0
						addr_stack @a0, frame.doc
						addr @a2, s_k_count
						invoke js.object_get
						a1 := r0
						addr_stack @a0, frame.doc
						movi @a2, 17424
						invoke check_u32_eq
						if r0 == 0 then
							movi @t0, 467
							rcv = t0
						end
					end
					// Save smooth min/max[0..2] for indexed-vs-flat comparison
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = mem64[stack + frame.t_acc]
						addr @a2, s_k_min
						invoke js.object_get
						mem64[stack + frame.t_tmp] = r0
						t0 = 0
						mem64[stack + frame.ix] = t0
						while t0 <u 3 do
							addr_stack @a0, frame.doc
							a1 = mem64[stack + frame.t_tmp]
							a2 = t0
							invoke js.array_get
							a1 := r0
							addr_stack @a0, frame.doc
							invoke js.as_f64_bits
							t0 = mem64[stack + frame.ix]
							t1 = t0
							t1 <<= 3
							addr_stack @p, frame.smooth_min
							mem64[p + t1] = r0
							t0 += 1
							mem64[stack + frame.ix] = t0
						end
						addr_stack @a0, frame.doc
						a1 = mem64[stack + frame.t_acc]
						addr @a2, s_k_max
						invoke js.object_get
						mem64[stack + frame.t_tmp] = r0
						t0 = 0
						mem64[stack + frame.ix] = t0
						while t0 <u 3 do
							addr_stack @a0, frame.doc
							a1 = mem64[stack + frame.t_tmp]
							a2 = t0
							invoke js.array_get
							a1 := r0
							addr_stack @a0, frame.doc
							invoke js.as_f64_bits
							t0 = mem64[stack + frame.ix]
							t1 = t0
							t1 <<= 3
							addr_stack @p, frame.smooth_max
							mem64[p + t1] = r0
							t0 += 1
							mem64[stack + frame.ix] = t0
						end
					end
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = mem64[stack + frame.t_accs]
						a2 = 2
						invoke js.array_get
						mem64[stack + frame.t_acc] = r0
						a1 := r0
						addr_stack @a0, frame.doc
						addr @a2, s_k_count
						invoke js.object_get
						a1 := r0
						addr_stack @a0, frame.doc
						movi @a2, 102966
						invoke check_u32_eq
						if r0 == 0 then
							movi @t0, 468
							rcv = t0
						end
					end
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = mem64[stack + frame.t_acc]
						addr @a2, s_k_comp_type
						invoke js.object_get
						a1 := r0
						addr_stack @a0, frame.doc
						a2 = 5123
						invoke check_u32_eq
						if r0 == 0 then
							movi @t0, 469
							rcv = t0
						end
					end
					if rcv == 0 then
						addr_stack @t0, frame.chunks
						a0 = mem64[t0 + iou.GlbChunks.bin_ptr]
						movi @a1, 104544
						invoke bin_f32_finite
						if r0 == 0 then
							movi @t0, 470
							rcv = t0
						end
					end

					// Indexed-vs-Flat validity check on the SAME 34,322-tri grid (smooth_angle = 0.0)
					if rcv == 0 then
						addr @p, g_mat_exts
						t0 = 0
						mem64[p + cglb.GlbMatExtDesc.smooth_angle_deg] = t0
						a0 = bbp
						a1 = mem64[stack + frame.out_p]
						a2 = mem64[stack + frame.out_sz]
						invoke bb.init
						addr @a0, g_desc
						a1 = bbp
						invoke cglb.export_glb_scene
						if r0 ~= 0 then
							movi @t0, 471
							rcv = t0
						end
					end
					if rcv == 0 then
						a0 = bbp
						invoke bb.len
						a1 := r0
						a0 = mem64[stack + frame.out_p]
						addr_stack @a2, frame.chunks
						invoke iou.parse_glb_chunks
						if r0 == 0 then
							movi @t0, 472
							rcv = t0
						end
					end
					if rcv == 0 then
						addr_stack @t0, frame.chunks
						a0 = mem64[t0 + iou.GlbChunks.json_ptr]
						a1 = mem64[t0 + iou.GlbChunks.json_len]
						addr @a2, g_json_toks
						movi @a3, 8192
						addr_stack @a4, frame.doc
						invoke js.parse
						if r0 == 0 then
							movi @t0, 473
							rcv = t0
						end
					end
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = 0
						addr @a2, s_k_accessors
						invoke js.object_get
						mem64[stack + frame.t_accs] = r0
						a1 := r0
						addr_stack @a0, frame.doc
						a2 = 0
						invoke js.array_get
						mem64[stack + frame.t_acc] = r0
						a1 := r0
						addr_stack @a0, frame.doc
						addr @a2, s_k_count
						invoke js.object_get
						a1 := r0
						addr_stack @a0, frame.doc
						movi @a2, 102966
						invoke check_u32_eq
						if r0 == 0 then
							movi @t0, 474
							rcv = t0
						end
					end
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = mem64[stack + frame.t_acc]
						addr @a2, s_k_min
						invoke js.object_get
						a1 := r0
						addr_stack @a0, frame.doc
						addr_stack @a2, frame.smooth_min
						a3 = 3
						movi @a4, 0x3F1A36E2EB1C432D
						invoke check_f64_array_close
						if r0 == 0 then
							movi @t0, 475
							rcv = t0
						end
					end
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = mem64[stack + frame.t_acc]
						addr @a2, s_k_max
						invoke js.object_get
						a1 := r0
						addr_stack @a0, frame.doc
						addr_stack @a2, frame.smooth_max
						a3 = 3
						movi @a4, 0x3F1A36E2EB1C432D
						invoke check_f64_array_close
						if r0 == 0 then
							movi @t0, 476
							rcv = t0
						end
					end

					// 2,888-tri mixed smooth+sharp ridge mesh (39x39 = 1521 verts, 38*38*2 = 2888 tris)
					// z = |ix - 19| * 0.5 -> sharp 53deg ridge along ix==19, smooth everywhere else (Case B!)
					if rcv == 0 then
						t0 = 0
						mem64[stack + frame.iy] = t0
						mem64[stack + frame.vi] = t0
						while t0 <u 39 do
							t1 = 0
							mem64[stack + frame.ix] = t1
							while t1 <u 39 do
								a0 = t1
								invoke fm.from_i64
								t0 = mem64[stack + frame.vi]
								t0 <<= 3
								p = mem64[stack + frame.vx_p]
								mem64[p + t0] = r0

								a0 = mem64[stack + frame.iy]
								invoke fm.from_i64
								t0 = mem64[stack + frame.vi]
								t0 <<= 3
								p = mem64[stack + frame.vy_p]
								mem64[p + t0] = r0

								t0 = mem64[stack + frame.ix]
								if t0 >=u 19 then
									t0 -= 19
								else
									t1 = 19
									t1 -= t0
									t0 = t1
								end
								a0 = t0
								invoke fm.from_i64
								a0 := r0
								movi @a1, 0x3FE0000000000000
								invoke fm.mul
								t0 = mem64[stack + frame.vi]
								t0 <<= 3
								p = mem64[stack + frame.vz_p]
								mem64[p + t0] = r0

								t0 = mem64[stack + frame.vi]
								t0 += 1
								mem64[stack + frame.vi] = t0
								t1 = mem64[stack + frame.ix]
								t1 += 1
								mem64[stack + frame.ix] = t1
							end
							t0 = mem64[stack + frame.iy]
							t0 += 1
							mem64[stack + frame.iy] = t0
						end

						t0 = 0
						mem64[stack + frame.iy] = t0
						mem64[stack + frame.ti] = t0
						while t0 <u 38 do
							t1 = 0
							mem64[stack + frame.ix] = t1
							while t1 <u 38 do
								a0 = mem64[stack + frame.iy]
								a1 = 39
								a0 *= a1
								a0 += t1
								a1 = a0
								a1 += 1
								a2 = a0
								a2 += 39
								a3 = a2
								a3 += 1
								a4 = mem64[stack + frame.ti]
								a4 <<= 2
								p = mem64[stack + frame.i0_p]
								mem32[p + a4] = a0:32
								p = mem64[stack + frame.i1_p]
								mem32[p + a4] = a1:32
								p = mem64[stack + frame.i2_p]
								mem32[p + a4] = a3:32
								a4 += 4
								p = mem64[stack + frame.i0_p]
								mem32[p + a4] = a0:32
								p = mem64[stack + frame.i1_p]
								mem32[p + a4] = a3:32
								p = mem64[stack + frame.i2_p]
								mem32[p + a4] = a2:32

								t0 = mem64[stack + frame.ti]
								t0 += 2
								mem64[stack + frame.ti] = t0
								t1 = mem64[stack + frame.ix]
								t1 += 1
								mem64[stack + frame.ix] = t1
							end
							t0 = mem64[stack + frame.iy]
							t0 += 1
							mem64[stack + frame.iy] = t0
						end

						addr_stack @p, frame.mesh
						movi @t0, 1521
						mem32[p + abi0.EditMesh.vert_count] = t0:32
						movi @t0, 2888
						mem32[p + abi0.EditMesh.tri_count] = t0:32
						addr @p, g_mat_exts
						movi @t0, 0x4041800000000000
						mem64[p + cglb.GlbMatExtDesc.smooth_angle_deg] = t0

						// Warm-up + timed run for 2,888-tri mixed crease mesh
						a0 = bbp
						a1 = mem64[stack + frame.out_p]
						a2 = mem64[stack + frame.out_sz]
						invoke bb.init
						addr @a0, g_desc
						a1 = bbp
						invoke cglb.export_glb_scene
						if r0 ~= 0 then
							movi @t0, 480
							rcv = t0
						end
					end
					if rcv == 0 then
						a0 = bbp
						a1 = mem64[stack + frame.out_p]
						a2 = mem64[stack + frame.out_sz]
						invoke bb.init
						a0 = 1
						addr_stack @a1, frame.ts0
						invoke linux.clock_gettime
						addr @a0, g_desc
						a1 = bbp
						invoke cglb.export_glb_scene
						if r0 ~= 0 then
							movi @t0, 481
							rcv = t0
						end
						a0 = 1
						addr_stack @a1, frame.ts1
						invoke linux.clock_gettime
					end
					if rcv == 0 then
						t0 = mem64[stack + frame.ts1 + 0]
						t1 = mem64[stack + frame.ts0 + 0]
						t0 -= t1
						movi @t1, 1000000000
						t0 *= t1
						t1 = mem64[stack + frame.ts1 + 8]
						t0 += t1
						t1 = mem64[stack + frame.ts0 + 8]
						t0 -= t1
						addr @a0, s_bench_2k8
						a1 = t0
						invoke print_bench_ms

						a0 = bbp
						invoke bb.len
						a1 := r0
						a0 = mem64[stack + frame.out_p]
						addr_stack @a2, frame.chunks
						invoke iou.parse_glb_chunks
						if r0 == 0 then
							movi @t0, 482
							rcv = t0
						end
					end
					if rcv == 0 then
						addr_stack @t0, frame.chunks
						a0 = mem64[t0 + iou.GlbChunks.json_ptr]
						a1 = mem64[t0 + iou.GlbChunks.json_len]
						addr @a2, g_json_toks
						movi @a3, 8192
						addr_stack @a4, frame.doc
						invoke js.parse
						if r0 == 0 then
							movi @t0, 483
							rcv = t0
						end
					end
					// Verify Case B vertex sharing: 1521 < POSITION.count < 8664 and INDICES.count == 8664
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = 0
						addr @a2, s_k_accessors
						invoke js.object_get
						mem64[stack + frame.t_accs] = r0
						a1 := r0
						addr_stack @a0, frame.doc
						a2 = 0
						invoke js.array_get
						a1 := r0
						addr_stack @a0, frame.doc
						addr @a2, s_k_count
						invoke js.object_get
						a1 := r0
						addr_stack @a0, frame.doc
						invoke js.as_u32
						if r0 == 0 then
							movi @t0, 484
							rcv = t0
						else
							movi @t0, 1521
							movi @t1, 8664
							if r1 <=u t0 then
								movi @t0, 485
								rcv = t0
							elseif r1 >=u t1 then
								movi @t0, 486
								rcv = t0
							end
						end
					end
					if rcv == 0 then
						addr_stack @a0, frame.doc
						a1 = mem64[stack + frame.t_accs]
						a2 = 2
						invoke js.array_get
						a1 := r0
						addr_stack @a0, frame.doc
						addr @a2, s_k_count
						invoke js.object_get
						a1 := r0
						addr_stack @a0, frame.doc
						movi @a2, 8664
						invoke check_u32_eq
						if r0 == 0 then
							movi @t0, 487
							rcv = t0
						end
					end

					a0 = slab
					movi @a1, 2097152
					invoke vm.free
					a0 = mem64[stack + frame.out_p]
					a1 = mem64[stack + frame.out_sz]
					invoke vm.free
					r0 = rcv
				end
			end
		end
		ret
	end

// ---- Main Test Driver ----

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(chunks: u8[32], doc: u8[32], glb_len: u64), align 16
			let bbp @ abi.s0, rcv @ abi.s1
			addr @bbp, g_bb
			t0 = 0
			rcv = t0

			invoke build_scene

			a0 = bbp
			addr @a1, g_out_buf
			movi @a2, 131072
			invoke bb.init

			addr @a0, g_desc
			a1 = bbp
			invoke cglb.export_glb_scene
			if r0 ~= 0 then
				movi @t0, 1
				rcv = t0
			else
				a0 = bbp
				invoke bb.len
				mem64[stack + frame.glb_len] = r0
				if r0 <u 20 then
					movi @t0, 2
					rcv = t0
				end
			end

			// Parse GLB chunks
			if rcv == 0 then
				addr @a0, g_out_buf
				a1 = mem64[stack + frame.glb_len]
				addr_stack @a2, frame.chunks
				invoke iou.parse_glb_chunks
				if r0 == 0 then
					movi @t0, 3
					rcv = t0
				end
			end

			// Verify container header/chunks/alignment/lengths/padding
			if rcv == 0 then
				addr @a0, g_out_buf
				a1 = mem64[stack + frame.glb_len]
				addr_stack @a2, frame.chunks
				invoke verify_container
				if r0 ~= 0 then
					rcv = r0
				end
			end

			// Parse JSON chunk into token arena
			if rcv == 0 then
				addr_stack @t0, frame.chunks
				a0 = mem64[t0 + iou.GlbChunks.json_ptr]
				a1 = mem64[t0 + iou.GlbChunks.json_len]
				addr @a2, g_json_toks
				movi @a3, 8192
				addr_stack @a4, frame.doc
				invoke js.parse
				if r0 == 0 then
					movi @t0, 4
					rcv = t0
				end
			end

			// JSON verification stages
			if rcv == 0 then
				addr_stack @a0, frame.doc
				invoke verify_json_top
				if r0 ~= 0 then
					rcv = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				invoke verify_json_meshes
				if r0 ~= 0 then
					rcv = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				invoke verify_json_camera
				if r0 ~= 0 then
					rcv = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				invoke verify_json_lights
				if r0 ~= 0 then
					rcv = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.doc
				invoke verify_json_materials
				if r0 ~= 0 then
					rcv = r0
				end
			end
			if rcv == 0 then
				addr_stack @a0, frame.chunks
				invoke verify_bin
				if r0 ~= 0 then
					rcv = r0
				end
			end

			// Clean up box EditMesh
			addr @a0, g_box
			invoke em.free

			// Edge-case verification (escaping, antiparallel/vertical quat, degenerate smooth, corner-UV bound, mat_exts=NULL+alpha)
			if rcv == 0 then
				invoke verify_edge_cases
				if r0 ~= 0 then
					rcv = r0
				end
			end

			// Sharp-box crease normal verification (90deg corners split, axis-aligned normals)
			if rcv == 0 then
				invoke verify_sharp_box_creases
				if r0 ~= 0 then
					rcv = r0
				end
			end

			// 34K-tri smooth grid benchmark + indexed-vs-flat check + 2.8K-tri mixed crease benchmark
			if rcv == 0 then
				invoke verify_grid_bench_and_indexed_vs_flat
				if r0 ~= 0 then
					rcv = r0
				end
			end

			t0 = rcv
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
emit linux.ipc
emit vm.text
emit fb.text
emit m3d.text
emit ff.text
emit bb.text
emit bb.text_fmt
emit prs.text
emit prs.text_fp
emit js.text
emit js.text_fp
emit blake3.text
emit fm.text
emit em.text
emit iou.text_glb
emit cglb.text

align 0x1000
rx_end:

ro_start:
s_pass:
	byte "PASS: test_glb_scene (multi-mesh GLB, Y-up, crease smooth normals 35deg, V-flip+corner UV, dynamic extensionsUsed, KHR_materials_*, lights point/spot/area/sun, camera quaternion, bbox min/max, exact chunks/padding)\n"
s_pass_end:
s_ms_nl:      byte " ms\n", 0
s_bench_34k:  byte "BENCH: 34322-tri smooth terrain GLB = ", 0
s_bench_2k8:  byte "BENCH: 2888-tri mixed crease GLB = ", 0

// JSON keys and string values
s_k_nodes:          byte "nodes", 0
s_k_meshes:         byte "meshes", 0
s_k_materials:      byte "materials", 0
s_k_accessors:      byte "accessors", 0
s_k_bvs:            byte "bufferViews", 0
s_k_buffers:        byte "buffers", 0
s_k_byteLength:     byte "byteLength", 0
s_k_ext_used:       byte "extensionsUsed", 0
s_k_extensions:     byte "extensions", 0
s_k_klp:            byte "KHR_lights_punctual", 0
s_k_lights:         byte "lights", 0
s_k_light:          byte "light", 0
s_k_cameras:        byte "cameras", 0
s_k_camera:         byte "camera", 0
s_k_type:           byte "type", 0
s_k_perspective:    byte "perspective", 0
s_k_yfov:           byte "yfov", 0
s_k_znear:          byte "znear", 0
s_k_aspect:         byte "aspectRatio", 0
s_k_name:           byte "name", 0
s_k_primitives:     byte "primitives", 0
s_k_attributes:     byte "attributes", 0
s_k_position:       byte "POSITION", 0
s_k_normal:         byte "NORMAL", 0
s_k_texcoord0:      byte "TEXCOORD_0", 0
s_k_count:          byte "count", 0
s_k_min:            byte "min", 0
s_k_max:            byte "max", 0
s_k_comp_type:      byte "componentType", 0
s_k_translation:    byte "translation", 0
s_k_rotation:       byte "rotation", 0
s_k_color:          byte "color", 0
s_k_intensity:      byte "intensity", 0
s_k_spot:           byte "spot", 0
s_k_inner:          byte "innerConeAngle", 0
s_k_outer:          byte "outerConeAngle", 0
s_k_pbr:            byte "pbrMetallicRoughness", 0
s_k_baseColor:      byte "baseColorFactor", 0
s_k_metallic:       byte "metallicFactor", 0
s_k_roughness:      byte "roughnessFactor", 0
s_k_alphaMode:      byte "alphaMode", 0
s_k_emissive_factor: byte "emissiveFactor", 0
s_k_trans:          byte "KHR_materials_transmission", 0
s_k_ior:            byte "KHR_materials_ior", 0
s_k_iorv:           byte "ior", 0
s_k_factor:         byte "transmissionFactor", 0
s_k_clearcoat:      byte "KHR_materials_clearcoat", 0
s_k_cc_factor:      byte "clearcoatFactor", 0
s_k_cc_rough:       byte "clearcoatRoughnessFactor", 0
s_k_sheen:          byte "KHR_materials_sheen", 0
s_k_sheen_color:    byte "sheenColorFactor", 0
s_k_sheen_rough:    byte "sheenRoughnessFactor", 0
s_k_emissive_ext:   byte "KHR_materials_emissive_strength", 0
s_k_emissive_strength: byte "emissiveStrength", 0

s_v_vec3:        byte "VEC3", 0
s_v_vec2:        byte "VEC2", 0
s_v_perspective: byte "perspective", 0
s_v_point:       byte "point", 0
s_v_spot:        byte "spot", 0
s_v_directional: byte "directional", 0
s_v_blend:       byte "BLEND", 0

s_ext_trans:     byte "KHR_materials_transmission", 0
s_ext_ior:       byte "KHR_materials_ior", 0
s_ext_clearcoat: byte "KHR_materials_clearcoat", 0
s_ext_sheen:     byte "KHR_materials_sheen", 0
s_ext_emissive:  byte "KHR_materials_emissive_strength", 0
s_ext_lights:    byte "KHR_lights_punctual", 0

s_name0:    byte "GlassTent", 0
s_name1:    byte "PaintedBox", 0
s_name_esc: byte "a\"b\\c\nd\te", 1, 0

// Degenerate collinear triangle for edge-case verification
d_deg_vx:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x40000000
d_deg_vy:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
d_deg_vz:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
d_deg_i0:
	dword 0
d_deg_i1:
	dword 1
d_deg_i2:
	dword 2
d_q_antipar:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
d_q_posz:
	dword 0x667F3BCD, 0x3FE6A09E
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
	dword 0x667F3BCD, 0x3FE6A09E

// Tent mesh vertex data (f64 low/high dwords) and u32 indices
d_tent_vx:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0xBFF00000
	dword 0x00000000, 0xBFF00000
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x00000000
d_tent_vy:
	dword 0x00000000, 0xBFF00000
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0xBFF00000
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0xBFF00000
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x00000000
d_tent_vz:
	dword 0x00000000, 0x3FE00000
	dword 0x00000000, 0x3FE00000
	dword 0x33333333, 0x3FD33333
	dword 0x33333333, 0x3FD33333
	dword 0x33333333, 0x3FD33333
	dword 0x33333333, 0x3FD33333
	dword 0x00000000, 0x00000000
d_tent_i0:
	dword 0, 1, 0, 4, 0
d_tent_i1:
	dword 1, 3, 4, 5, 6
d_tent_i2:
	dword 2, 2, 1, 1, 1
	align 4
d_tent_uv:
	dword 0x3E800000, 0x3E800000, 0x3E800000, 0x3E800000, 0x3E800000, 0x3E800000, 0x3E800000

// Expected f64 arrays
d_tr_cam:
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x40080000
	dword 0x00000000, 0xC0000000
d_tr_l0:
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x40080000
	dword 0x00000000, 0xC0000000
d_tr_l1:
	dword 0x00000000, 0xC0000000
	dword 0x00000000, 0x40140000
	dword 0x00000000, 0x00000000
d_tr_l2:
	dword 0x00000000, 0x40080000
	dword 0x00000000, 0x40100000
	dword 0x00000000, 0x00000000
d_tr_l3:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x40240000
	dword 0x00000000, 0x00000000
d_q_px:
	dword 0x00000000, 0x00000000
	dword 0x667F3BCD, 0xBFE6A09E
	dword 0x00000000, 0x00000000
	dword 0x667F3BCD, 0x3FE6A09E
d_q_negz:
	dword 0x667F3BCD, 0xBFE6A09E
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
	dword 0x667F3BCD, 0x3FE6A09E
d_q_id:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x3FF00000
d_bbox_min:
	dword 0x00000000, 0xBFF00000
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0xBFF00000
d_bbox_max:
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x3FE00000
	dword 0x00000000, 0x3FF00000
d_col0:
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x3FE00000
	dword 0x00000000, 0x3FD00000
d_col1:
	dword 0x9999999A, 0x3FC99999
	dword 0x9999999A, 0x3FD99999
	dword 0x9999999A, 0x3FE99999
d_sheen:
	dword 0x33333333, 0x3FD33333
	dword 0x9999999A, 0x3FD99999
	dword 0x00000000, 0x3FE00000
d_emissive:
	dword 0xCCCCCCCD, 0x3FECCCCC
	dword 0x9999999A, 0x3FC99999
	dword 0x9999999A, 0x3FB99999
d_nrm_shared:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x00000000
d_nrm_left:
	dword 0x6151761B, 0xBFC91A55
	dword 0xB9A5D3A2, 0x3FEF60EA
	dword 0x00000000, 0x00000000
d_nrm_flap:
	dword 0x00000000, 0x3FF00000
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x00000000
d_pos0:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x3FE00000
	dword 0x00000000, 0x3FF00000
d_pos1:
	dword 0x00000000, 0x00000000
	dword 0x00000000, 0x3FE00000
	dword 0x00000000, 0xBFF00000
d_pos2:
	dword 0x00000000, 0xBFF00000
	dword 0x33333333, 0x3FD33333
	dword 0x00000000, 0x3FF00000

emit iou.rodata
emit cglb.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_bb:         reserve bb.ByteBuf, align=8
g_out_buf:    reserve u8[131072], align=16
g_json_toks:  reserve u8[196608], align=16
g_tent:       reserve abi0.EditMesh, align=8
g_box:        reserve abi0.EditMesh, align=8
g_tent_extra: reserve abi0.MeshExtra, align=16
g_box_extra:  reserve abi0.MeshExtra, align=16
g_box_uv_u:   reserve u32[36], align=16
g_box_uv_v:   reserve u32[36], align=16
g_mesh_arr:   reserve u64[2], align=8
g_mat_exts:   reserve cglb.GlbMatExtDesc[2], align=8
g_lights:     reserve cglb.GlbLightDesc[4], align=8
g_cam:        reserve cglb.GlbCameraDesc, align=8
g_desc:       reserve cglb.GlbSceneDesc, align=8
mem_end:
end
