// tests/test_import_glb.asm — Dual-Arch Verification of TEXCOORD_n per Material, Multi-Material
// Metadata/URIs, and Uncapped JSON Token Arena (> 16,384 tokens)
//
// Test 1: Dynamically built GLB v2 with 2 primitives & 2 materials:
//   - Mat 0: OPAQUE, baseColorTexture texCoord=0 -> "albedo0.png"
//   - Mat 1: MASK, alphaCutoff=0.25, doubleSided, baseColorTexture texCoord=1 -> "foliage.png",
//            normalTexture texCoord=0 -> "foliage_n.png"
//   - Primitive 1 has TEXCOORD_0=(0,0) and TEXCOORD_1=(0.75,0.25); verifies TEXCOORD_1 UVs are used.
//   - Verifies EditMesh tri_tags [0,1], UVs, GlbMatTable count/metadata/URIs, cleanup.
// Test 2: Dynamically built GLB with 20,000-element extras.pad array (> old 16,384 token cap),
//   verifying dynamic token-arena growth, REGI_OK, vert_count=3, tri_count=1, clean em.free.

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/os/fs.asm" as os_fs
import "std/mem.hydro" as mem
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/parse.hydro" as prs
import "std/json.hydro" as js
import "std/compress/deflate.hydro" as def
import "std/image/png.hydro" as png
import "std/crypto/blake3.hydro" as blake3
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l6_io/io_util.asm" as iou
import "l6_io/import_glb.asm" as iglb

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// check_eq(arg0=cur_rc, arg1=actual, arg2=expected, arg3=code) -> ret0=updated rc
contract check_eq
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 0
	stack_net 0
end

// check_uri(arg0=uri_buf, arg1=off, arg2=len, arg3=expected_cstr) -> ret0=1 match else 0
contract check_uri
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// check_uv(arg0=*MeshExtra, arg1=base_vert, arg2=count, arg3=u_bits, arg4=v_bits) -> ret0=1 match else 0
contract check_uv
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// check_uv4(arg0=*MeshExtra, arg1=vert_idx, arg2=ch_0_3, arg3=u_bits, arg4=v_bits) -> ret0=1 match else 0
contract check_uv4
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

// append_cstr(arg0=dst, arg1=cstr) -> ret0=dst+len
contract append_cstr
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// append_u32(arg0=dst, arg1=val) -> ret0=dst+4
contract append_u32
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

// append_vec3(arg0=dst, arg1=x_bits, arg2=y_bits, arg3=z_bits) -> ret0=dst+12
contract append_vec3
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// append_vec2(arg0=dst, arg1=u_bits, arg2=v_bits) -> ret0=dst+8
contract append_vec2
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// pad_to_4(arg0=cur, arg1=chunk_start, arg2=pad_byte) -> ret0=aligned_cur
contract pad_to_4
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// build_test1_glb() -> ret0=total_len
contract build_test1_glb
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// build_test2_glb() -> ret0=total_len
contract build_test2_glb
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// test_multi_uv_and_mats() -> ret0=0 ok | errcode
contract test_multi_uv_and_mats
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

// test_token_arena_uncapped() -> ret0=0 ok | errcode
contract test_token_arena_uncapped
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

contract build_test3_glb
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract test_multi_uv_edge_guards
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

// run_tests() -> ret0=0 ok | errcode
contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 16384
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// check_eq(arg0=cur_rc, arg1=actual, arg2=expected, arg3=code) -> ret0=updated rc
align 4
check_eq:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		r0 := a0
		if r0 == 0 then
			if a1 ~= a2 then
				r0 = a3
			end
		end
		ret
	end

// check_uri(arg0=uri_buf, arg1=off, arg2=len, arg3=expected_cstr) -> ret0=1 match else 0
align 4
check_uri:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let ptr @ abi.s0, len @ abi.s1, exp @ abi.s2, i @ abi.s3, ok @ abi.s4
			ptr = a0
			ptr += a1
			len = a2
			exp = a3
			ok = 0
			if a1 ~= 0 then
				ok = 1
				i = 0
				t0 = 1
				while t0 ~= 0 do
					a4 = mem8[exp + i]
					if a4 == 0 then
						t0 = 0
					else
						if i >=u len then
							ok = 0
							t0 = 0
						else
							t1 = mem8[ptr + i]
							if t1 ~= a4 then
								ok = 0
								t0 = 0
							else
								i += 1
								t0 = 1
							end
						end
					end
				end
				if ok ~= 0 then
					if i ~= len then
						ok = 0
					else
						t0 = mem8[ptr + len]
						if t0 ~= 0 then
							ok = 0
						end
					end
				end
			end
			r0 = ok
		end
		ret
	end

// check_uv(arg0=*MeshExtra, arg1=base_vert, arg2=count, arg3=u_bits, arg4=v_bits) -> ret0=1 match else 0
align 4
check_uv:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vi: u64, ok: u64), align 16
			let ex @ abi.s0, bidx @ abi.s1, cnt @ abi.s2, ue @ abi.s3, ve @ abi.s4
			ex = a0
			bidx = a1
			cnt = a2
			ue = a3
			ve = a4
			t0 = 1
			mem64[stack + frame.ok] = t0
			t0 = 0
			mem64[stack + frame.vi] = t0
			if ex == 0 then
				t0 = 0
				mem64[stack + frame.ok] = t0
			end
			t0 = 0
			t1 = cnt
			while t0 <u t1 do
				t1 = bidx
				t1 += t0
				t1 <<= 2
				a0 = mem64[ex + abi0.MeshExtra.uv_u]
				a0 += t1
				a0 = mem32[a0]
				a1 = ue
				if a0 ~= a1 then
					t0 = 0
					mem64[stack + frame.ok] = t0
					break
				end
				a0 = mem64[ex + abi0.MeshExtra.uv_v]
				a0 += t1
				a0 = mem32[a0]
				a1 = ve
				if a0 ~= a1 then
					t0 = 0
					mem64[stack + frame.ok] = t0
					break
				end
				t0 = mem64[stack + frame.vi]
				t0 += 1
				mem64[stack + frame.vi] = t0
				t1 = cnt
			end
			r0 = mem64[stack + frame.ok]
		end
		ret
	end

// check_uv4(arg0=*MeshExtra, arg1=vert_idx, arg2=ch_0_3, arg3=u_bits, arg4=v_bits) -> ret0=1 match else 0
align 4
check_uv4:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = mem64[a0 + abi0.MeshExtra.uv4_ptr]
		r0 = 0
		if t0 ~= 0 then
			t1 = a1
			t1 <<= 5
			t0 += t1
			t1 = a2
			t1 <<= 3
			t0 += t1
			t1 = mem32[t0 + 0]
			if t1 == a3 then
				t1 = mem32[t0 + 4]
				if t1 == a4 then
					r0 = 1
				end
			end
		end
		ret
	end

// append_cstr(arg0=dst, arg1=cstr) -> ret0=dst+len
align 4
append_cstr:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let dst @ abi.s0, src @ abi.s1, n @ abi.s2
			dst = a0
			src = a1
			n = 0
			t0 = 1
			while t0 ~= 0 do
				t0 = mem8[src + n]
				if t0 == 0 then
					t0 = 0
				else
					n += 1
					t0 = 1
				end
			end
			if n ~= 0 then
				a0 = dst
				a1 = src
				a2 = n
				invoke mem.copy
			end
			r0 = dst
			r0 += n
		end
		ret
	end

// append_u32(arg0=dst, arg1=val) -> ret0=dst+4
align 4
append_u32:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		r0 := a0
		mem32[r0] = a1:32
		r0 += 4
		ret
	end

// append_vec3(arg0=dst, arg1=x_bits, arg2=y_bits, arg3=z_bits) -> ret0=dst+12
align 4
append_vec3:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let cur @ abi.s0, vx @ abi.s1, vy @ abi.s2, vz @ abi.s3
			cur = a0
			vx = a1
			vy = a2
			vz = a3
			a0 = cur
			a1 = vx
			invoke append_u32
			cur = r0
			a0 = cur
			a1 = vy
			invoke append_u32
			cur = r0
			a0 = cur
			a1 = vz
			invoke append_u32
		end
		ret
	end

// append_vec2(arg0=dst, arg1=u_bits, arg2=v_bits) -> ret0=dst+8
align 4
append_vec2:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let cur @ abi.s0, vu @ abi.s1, vv @ abi.s2
			cur = a0
			vu = a1
			vv = a2
			a0 = cur
			a1 = vu
			invoke append_u32
			cur = r0
			a0 = cur
			a1 = vv
			invoke append_u32
		end
		ret
	end

// pad_to_4(arg0=cur, arg1=chunk_start, arg2=pad_byte) -> ret0=aligned_cur
align 4
pad_to_4:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let pos @ abi.s0, start @ abi.s1, pb @ abi.s2
			pos = a0
			start = a1
			pb = a2
			t0 = 1
			while t0 ~= 0 do
				t0 = pos
				t0 -= start
				t0 &= 3
				if t0 == 0 then
					t0 = 0
				else
					t0 = pb
					t1 = pos
					mem8[t1] = t0
					pos += 1
					t0 = 1
				end
			end
			r0 = pos
		end
		ret
	end

// build_test1_glb() -> ret0=total_len
align 4
build_test1_glb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, align 16
			let pos @ abi.s0, jstart @ abi.s1
			addr @pos, g_t1_glb
			// GLB header: magic, version 2, total length placeholder
			a0 = pos
			movi @a1, 0x46546C67
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 2
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 0
			invoke append_u32
			pos = r0
			// JSON chunk header: length placeholder, type JSON
			a0 = pos
			a1 = 0
			invoke append_u32
			pos = r0
			a0 = pos
			movi @a1, 0x4E4F534A
			invoke append_u32
			pos = r0
			jstart = pos

			// JSON chunk body
			a0 = pos
			addr @a1, s_t1_j0
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t1_j1
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t1_j2
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t1_j3
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t1_j4
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t1_j5
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t1_j6
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t1_j7
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t1_j8
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t1_j9
			invoke append_cstr
			pos = r0

			// Pad JSON with spaces to 4-byte alignment and patch length at +12
			a0 = pos
			a1 = jstart
			a2 = 0x20
			invoke pad_to_4
			pos = r0
			t0 = pos
			t0 -= jstart
			addr @t1, g_t1_glb
			mem32[t1 + 12] = t0:32

			// BIN chunk header: length 208, type BIN\0
			a0 = pos
			a1 = 208
			invoke append_u32
			pos = r0
			a0 = pos
			movi @a1, 0x004E4942
			invoke append_u32
			pos = r0

			// BIN data (160 bytes):
			// pos0: (0,0,0), (1,0,0), (0,1,0)
			a0 = pos
			a1 = 0
			a2 = 0
			a3 = 0
			invoke append_vec3
			pos = r0
			a0 = pos
			movi @a1, 0x3F800000
			a2 = 0
			a3 = 0
			invoke append_vec3
			pos = r0
			a0 = pos
			a1 = 0
			movi @a2, 0x3F800000
			a3 = 0
			invoke append_vec3
			pos = r0
			// uv0 prim0: (0.1, 0.2) x3
			a0 = pos
			movi @a1, 0x3DCCCCCD
			movi @a2, 0x3E4CCCCD
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3DCCCCCD
			movi @a2, 0x3E4CCCCD
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3DCCCCCD
			movi @a2, 0x3E4CCCCD
			invoke append_vec2
			pos = r0
			// idx0: u16 [0,1,2] + 2 pad bytes
			a0 = pos
			movi @a1, 0x00010000
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 0x00000002
			invoke append_u32
			pos = r0
			// pos1: (2,0,0), (3,0,0), (2,1,0)
			a0 = pos
			movi @a1, 0x40000000
			a2 = 0
			a3 = 0
			invoke append_vec3
			pos = r0
			a0 = pos
			movi @a1, 0x40400000
			a2 = 0
			a3 = 0
			invoke append_vec3
			pos = r0
			a0 = pos
			movi @a1, 0x40000000
			movi @a2, 0x3F800000
			a3 = 0
			invoke append_vec3
			pos = r0
			// uv0 prim1: (0,0) x3
			a0 = pos
			a1 = 0
			a2 = 0
			invoke append_vec2
			pos = r0
			a0 = pos
			a1 = 0
			a2 = 0
			invoke append_vec2
			pos = r0
			a0 = pos
			a1 = 0
			a2 = 0
			invoke append_vec2
			pos = r0
			// uv1 prim1: (0.75, 0.25) x3
			a0 = pos
			movi @a1, 0x3F400000
			movi @a2, 0x3E800000
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3F400000
			movi @a2, 0x3E800000
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3F400000
			movi @a2, 0x3E800000
			invoke append_vec2
			pos = r0
			// idx1: u16 [0,1,2] + 2 pad bytes
			a0 = pos
			movi @a1, 0x00010000
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 0x00000002
			invoke append_u32
			pos = r0
			// uv2 prim1: (0.5, 0.625) x3
			a0 = pos
			movi @a1, 0x3F000000
			movi @a2, 0x3F200000
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3F000000
			movi @a2, 0x3F200000
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3F000000
			movi @a2, 0x3F200000
			invoke append_vec2
			pos = r0
			// uv3 prim1: (0.125, 0.875) x3
			a0 = pos
			movi @a1, 0x3E000000
			movi @a2, 0x3F600000
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3E000000
			movi @a2, 0x3F600000
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3E000000
			movi @a2, 0x3F600000
			invoke append_vec2
			pos = r0

			// Patch total length at +8
			addr @t1, g_t1_glb
			t0 = pos
			t0 -= t1
			mem32[t1 + 8] = t0:32
			r0 = t0
		end
		ret
	end

// build_test2_glb() -> ret0=total_len
align 4
build_test2_glb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(limit: u64), align 16
			let pos @ abi.s0, jstart @ abi.s1, cnt @ abi.s2
			addr @pos, g_t2_glb
			// GLB header
			a0 = pos
			movi @a1, 0x46546C67
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 2
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 0
			invoke append_u32
			pos = r0
			// JSON chunk header
			a0 = pos
			a1 = 0
			invoke append_u32
			pos = r0
			a0 = pos
			movi @a1, 0x4E4F534A
			invoke append_u32
			pos = r0
			jstart = pos

			// JSON prefix
			a0 = pos
			addr @a1, s_t2_prefix
			invoke append_cstr
			pos = r0
			// 19,999 x "0," then final "0" => 20,000 numeric elements
			cnt = 0
			t0 = 19999
			mem64[stack + frame.limit] = t0
			t0 = cnt
			t1 = mem64[stack + frame.limit]
			while t0 <u t1 do
				a0 = pos
				addr @a1, s_zero_comma
				invoke append_cstr
				pos = r0
				cnt += 1
				t0 = cnt
				t1 = mem64[stack + frame.limit]
			end
			a0 = pos
			addr @a1, s_zero
			invoke append_cstr
			pos = r0
			// JSON suffix
			a0 = pos
			addr @a1, s_t2_suffix
			invoke append_cstr
			pos = r0

			// Pad JSON with spaces and patch length at +12
			a0 = pos
			a1 = jstart
			a2 = 0x20
			invoke pad_to_4
			pos = r0
			t0 = pos
			t0 -= jstart
			addr @t1, g_t2_glb
			mem32[t1 + 12] = t0:32

			// BIN chunk header: length 44, type BIN\0
			a0 = pos
			a1 = 44
			invoke append_u32
			pos = r0
			a0 = pos
			movi @a1, 0x004E4942
			invoke append_u32
			pos = r0

			// BIN data: 3 vec3 positions (36 B) + indices [0,1,2] + 2 pad (8 B)
			a0 = pos
			a1 = 0
			a2 = 0
			a3 = 0
			invoke append_vec3
			pos = r0
			a0 = pos
			movi @a1, 0x3F800000
			a2 = 0
			a3 = 0
			invoke append_vec3
			pos = r0
			a0 = pos
			a1 = 0
			movi @a2, 0x3F800000
			a3 = 0
			invoke append_vec3
			pos = r0
			a0 = pos
			movi @a1, 0x00010000
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 0x00000002
			invoke append_u32
			pos = r0

			// Patch total length at +8
			addr @t1, g_t2_glb
			t0 = pos
			t0 -= t1
			mem32[t1 + 8] = t0:32
			r0 = t0
		end
		ret
	end

// test_multi_uv_and_mats() -> ret0=0 ok | errcode
align 4
test_multi_uv_and_mats:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rc: i64, glen: u64), align 16
			let mp @ abi.s0, mt @ abi.s1, ex @ abi.s2, meta0 @ abi.s3, meta1 @ abi.s4
			t0 = 0
			mem64[stack + frame.rc] = t0

			invoke build_test1_glb
			mem64[stack + frame.glen] = r0
			addr @mp, g_t1_mesh
			addr @mt, g_t1_mats
			addr @a0, g_t1_glb
			a1 = mem64[stack + frame.glen]
			a2 = mp
			a3 = mt
			invoke iglb.import_mesh_ex
			if r0 ~= 0 then
				t0 = 10
				mem64[stack + frame.rc] = t0
			end
			// Verify mesh geo counts, tri_tags, and per-primitive selected UVs
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem32[mp + abi0.EditMesh.tri_count]
				a2 = 2
				movi @a3, 11
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem32[mp + abi0.EditMesh.vert_count]
				a2 = 6
				movi @a3, 12
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				t0 = mem64[mp + abi0.EditMesh.tri_tags]
				a0 = mem64[stack + frame.rc]
				a1 = mem16[t0 + 0]
				a2 = 0
				movi @a3, 13
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				t0 = mem64[mp + abi0.EditMesh.tri_tags]
				a0 = mem64[stack + frame.rc]
				a1 = mem16[t0 + 2]
				a2 = 1
				movi @a3, 14
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end

			ex = mem64[mp + abi0.EditMesh.name_off]
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				if ex == 0 then
					t0 = 15
					mem64[stack + frame.rc] = t0
				end
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Primitive 0 uses TEXCOORD_0 = (0.1, 0.2) for vertices 0..2
				a0 = ex
				a1 = 0
				a2 = 3
				movi @a3, 0x3DCCCCCD
				movi @a4, 0x3E4CCCCD
				invoke check_uv
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 16
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Primitive 1 uses TEXCOORD_1 = (0.75, 0.25), NOT TEXCOORD_0 = (0,0)
				a0 = ex
				a1 = 3
				a2 = 3
				movi @a3, 0x3F400000
				movi @a4, 0x3E800000
				invoke check_uv
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 17
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end

			// Verify MeshExtra.uv4_ptr carries TEXCOORD_0..3 for Prim 1 and UV0 fallback for Prim 0
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Prim 0 vert 0 ch 0 == (0.1, 0.2)
				a0 = ex
				a1 = 0
				a2 = 0
				movi @a3, 0x3DCCCCCD
				movi @a4, 0x3E4CCCCD
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 45
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Prim 0 vert 2 ch 3 falls back to (0.1, 0.2)
				a0 = ex
				a1 = 2
				a2 = 3
				movi @a3, 0x3DCCCCCD
				movi @a4, 0x3E4CCCCD
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 46
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Prim 1 vert 3 ch 0 == (0.0, 0.0)
				a0 = ex
				a1 = 3
				a2 = 0
				a3 = 0
				a4 = 0
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 47
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Prim 1 vert 4 ch 1 == (0.75, 0.25)
				a0 = ex
				a1 = 4
				a2 = 1
				movi @a3, 0x3F400000
				movi @a4, 0x3E800000
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 48
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Prim 1 vert 5 ch 2 == (0.5, 0.625)
				a0 = ex
				a1 = 5
				a2 = 2
				movi @a3, 0x3F000000
				movi @a4, 0x3F200000
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 49
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				// Prim 1 vert 3 ch 3 == (0.125, 0.875)
				a0 = ex
				a1 = 3
				a2 = 3
				movi @a3, 0x3E000000
				movi @a4, 0x3F600000
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 50
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end

			// Verify GlbMatTable header + material metadata
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem32[mt + iglb.GlbMatTable.count]
				a2 = 2
				movi @a3, 18
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			meta0 = mem64[mt + iglb.GlbMatTable.mats_ptr]
			meta1 = meta0
			meta1 += 32
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				t0 = mem64[mt + iglb.GlbMatTable.map_base]
				if t0 == 0 then
					t0 = 19
					mem64[stack + frame.rc] = t0
				end
			end

			// Mat 0 metadata: baseColorFactor [1,0,0,1] -> 0x000000FF, default rough/metal FFFF
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem32[meta0 + iglb.GlbMatMeta.base_rgba8]
				movi @a2, 0xFF0000FF
				movi @a3, 20
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem16[meta0 + iglb.GlbMatMeta.roughness_u16]
				a2 = 0xFFFF
				movi @a3, 21
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem16[meta0 + iglb.GlbMatMeta.metallic_u16]
				a2 = 0xFFFF
				movi @a3, 22
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem8[meta0 + iglb.GlbMatMeta.alpha_mode]
				a2 = 0
				movi @a3, 23
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem8[meta0 + iglb.GlbMatMeta.double_sided]
				a2 = 0
				movi @a3, 24
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem8[meta0 + iglb.GlbMatMeta.base_tex_coord]
				a2 = 0
				movi @a3, 25
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem32[meta0 + iglb.GlbMatMeta.alpha_cutoff_f32]
				movi @a2, 0x3F000000
				movi @a3, 26
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[mt + iglb.GlbMatTable.uri_buf]
				a1 = mem32[meta0 + iglb.GlbMatMeta.base_uri_off]
				a2 = mem32[meta0 + iglb.GlbMatMeta.base_uri_len]
				addr @a3, s_uri_albedo
				invoke check_uri
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 27
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end

			// Mat 1 metadata: [0,1,0,1] -> 0x0000FF00, MASK, doubleSided, cutoff 0.25f, texCoord 1
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem32[meta1 + iglb.GlbMatMeta.base_rgba8]
				movi @a2, 0xFF00FF00
				movi @a3, 30
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem8[meta1 + iglb.GlbMatMeta.alpha_mode]
				a2 = 1
				movi @a3, 31
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem8[meta1 + iglb.GlbMatMeta.double_sided]
				a2 = 1
				movi @a3, 32
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem8[meta1 + iglb.GlbMatMeta.base_tex_coord]
				a2 = 1
				movi @a3, 33
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem8[meta1 + iglb.GlbMatMeta.norm_tex_coord]
				a2 = 0
				movi @a3, 34
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem32[meta1 + iglb.GlbMatMeta.alpha_cutoff_f32]
				movi @a2, 0x3E800000
				movi @a3, 35
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[mt + iglb.GlbMatTable.uri_buf]
				a1 = mem32[meta1 + iglb.GlbMatMeta.base_uri_off]
				a2 = mem32[meta1 + iglb.GlbMatMeta.base_uri_len]
				addr @a3, s_uri_foliage
				invoke check_uri
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 36
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[mt + iglb.GlbMatTable.uri_buf]
				a1 = mem32[meta1 + iglb.GlbMatMeta.norm_uri_off]
				a2 = mem32[meta1 + iglb.GlbMatMeta.norm_uri_len]
				addr @a3, s_uri_foliage_n
				invoke check_uri
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 37
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end

			// Free material table (must zero it) + MeshExtra mmap + EditMesh
			addr @a0, g_t1_mats
			invoke iglb.mat_table_free
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @t1, g_t1_mats
				a0 = mem64[stack + frame.rc]
				a1 = mem32[t1 + iglb.GlbMatTable.count]
				a2 = 0
				movi @a3, 40
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @t1, g_t1_mats
				a0 = mem64[stack + frame.rc]
				a1 = mem64[t1 + iglb.GlbMatTable.map_base]
				a2 = 0
				movi @a3, 41
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end

			// Release MeshExtra then EditMesh
			ex = mem64[mp + abi0.EditMesh.name_off]
			if ex ~= 0 then
				a0 = mem64[ex + abi0.MeshExtra.skin_map_p]
				a1 = mem64[ex + abi0.MeshExtra.skin_map_size]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
			end
			addr @a0, g_t1_mesh
			invoke em.free

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// test_token_arena_uncapped() -> ret0=0 ok | errcode
align 4
test_token_arena_uncapped:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, locals(rc: i64, glen: u64), align 16
			let mp @ abi.s0, ex @ abi.s1
			t0 = 0
			mem64[stack + frame.rc] = t0

			invoke build_test2_glb
			mem64[stack + frame.glen] = r0
			addr @mp, g_t2_mesh
			addr @a0, g_t2_glb
			a1 = mem64[stack + frame.glen]
			a2 = mp
			invoke iglb.import_mesh
			if r0 ~= 0 then
				t0 = 20
				mem64[stack + frame.rc] = t0
			end

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem32[mp + abi0.EditMesh.vert_count]
				a2 = 3
				movi @a3, 21
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				a1 = mem32[mp + abi0.EditMesh.tri_count]
				a2 = 1
				movi @a3, 22
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end

			ex = mem64[mp + abi0.EditMesh.name_off]
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				if ex ~= 0 then
					// Single-UV / no-UV mesh must NOT allocate uv4_ptr
					a0 = mem64[stack + frame.rc]
					a1 = mem64[ex + abi0.MeshExtra.uv4_ptr]
					a2 = 0
					movi @a3, 23
					invoke check_eq
					mem64[stack + frame.rc] = r0
				end
			end
			if ex ~= 0 then
				a0 = mem64[ex + abi0.MeshExtra.skin_map_p]
				a1 = mem64[ex + abi0.MeshExtra.skin_map_size]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
			end
			addr @a0, g_t2_mesh
			invoke em.free

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// build_test3_glb() -> ret0=total_len
// Edge-case GLB:
//   - TEXCOORD_0: VEC2 FLOAT count=3 -> (0.2, 0.3)
//   - TEXCOORD_1: VEC2 FLOAT count=1 (< vcnt=3) -> vert 0 gets (0.6, 0.7), verts 1..2 keep seeded (0.2, 0.3)
//   - TEXCOORD_2: VEC2 UNSIGNED_SHORT (5123 != 5126) -> skipped, all verts keep seeded (0.2, 0.3)
//   - TEXCOORD_3: missing bufferView (resolve_glb_accessor=0) -> skipped, all verts keep seeded (0.2, 0.3)
align 4
build_test3_glb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, align 16
			let pos @ abi.s0, jstart @ abi.s1
			addr @pos, g_t3_glb
			// GLB header
			a0 = pos
			movi @a1, 0x46546C67
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 2
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 0
			invoke append_u32
			pos = r0
			// JSON chunk header
			a0 = pos
			a1 = 0
			invoke append_u32
			pos = r0
			a0 = pos
			movi @a1, 0x4E4F534A
			invoke append_u32
			pos = r0
			jstart = pos

			a0 = pos
			addr @a1, s_t3_j0
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t3_j1
			invoke append_cstr
			pos = r0
			a0 = pos
			addr @a1, s_t3_j2
			invoke append_cstr
			pos = r0

			a0 = pos
			a1 = jstart
			a2 = 0x20
			invoke pad_to_4
			pos = r0
			t0 = pos
			t0 -= jstart
			addr @t1, g_t3_glb
			mem32[t1 + 12] = t0:32

			// BIN chunk header: 36(pos) + 24(uv0) + 8(uv1 count=1) + 12(uv2 u16) + 8(idx+pad) = 88 bytes
			a0 = pos
			a1 = 88
			invoke append_u32
			pos = r0
			a0 = pos
			movi @a1, 0x004E4942
			invoke append_u32
			pos = r0

			// pos (0..36): (0,0,0), (1,0,0), (0,1,0)
			a0 = pos
			a1 = 0
			a2 = 0
			a3 = 0
			invoke append_vec3
			pos = r0
			a0 = pos
			movi @a1, 0x3F800000
			a2 = 0
			a3 = 0
			invoke append_vec3
			pos = r0
			a0 = pos
			a1 = 0
			movi @a2, 0x3F800000
			a3 = 0
			invoke append_vec3
			pos = r0
			// uv0 (36..60): (0.2, 0.3) x3
			a0 = pos
			movi @a1, 0x3E4CCCCD
			movi @a2, 0x3E99999A
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3E4CCCCD
			movi @a2, 0x3E99999A
			invoke append_vec2
			pos = r0
			a0 = pos
			movi @a1, 0x3E4CCCCD
			movi @a2, 0x3E99999A
			invoke append_vec2
			pos = r0
			// uv1 (60..68): count=1 (0.6, 0.7)
			a0 = pos
			movi @a1, 0x3F19999A
			movi @a2, 0x3F333333
			invoke append_vec2
			pos = r0
			// uv2 (68..80): 12 bytes of non-float sentinel bytes (u16)
			a0 = pos
			movi @a1, 0xBEEFCAFE
			invoke append_u32
			pos = r0
			a0 = pos
			movi @a1, 0xDEAD1234
			invoke append_u32
			pos = r0
			a0 = pos
			movi @a1, 0x56789ABC
			invoke append_u32
			pos = r0
			// idx (80..88): [0,1,2] + pad
			a0 = pos
			movi @a1, 0x00010000
			invoke append_u32
			pos = r0
			a0 = pos
			a1 = 0x00000002
			invoke append_u32
			pos = r0

			// Patch total length at +8
			addr @t1, g_t3_glb
			t0 = pos
			t0 -= t1
			mem32[t1 + 8] = t0:32
			r0 = t0
		end
		ret
	end

// test_multi_uv_edge_guards() -> ret0=0 ok | errcode
align 4
test_multi_uv_edge_guards:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, locals(rc: i64, glen: u64), align 16
			let mp @ abi.s0, ex @ abi.s1
			t0 = 0
			mem64[stack + frame.rc] = t0

			invoke build_test3_glb
			mem64[stack + frame.glen] = r0
			addr @mp, g_t3_mesh
			addr @a0, g_t3_glb
			a1 = mem64[stack + frame.glen]
			a2 = mp
			invoke iglb.import_mesh
			if r0 ~= 0 then
				t0 = 60
				mem64[stack + frame.rc] = t0
			end

			ex = mem64[mp + abi0.EditMesh.name_off]
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				if ex == 0 then
					t0 = 61
					mem64[stack + frame.rc] = t0
				end
			end
			// Vert 0 ch 1 == (0.6, 0.7) (within acc.count=1)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = ex
				a1 = 0
				a2 = 1
				movi @a3, 0x3F19999A
				movi @a4, 0x3F333333
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 62
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			// Vert 1 ch 1 must NOT read past acc.count=1 -> keeps seeded UV0 (0.2, 0.3)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = ex
				a1 = 1
				a2 = 1
				movi @a3, 0x3E4CCCCD
				movi @a4, 0x3E99999A
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 63
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			// Vert 0 ch 2 (UNSIGNED_SHORT 5123 != FLOAT 5126) skipped -> keeps seeded (0.2, 0.3)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = ex
				a1 = 0
				a2 = 2
				movi @a3, 0x3E4CCCCD
				movi @a4, 0x3E99999A
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 64
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end
			// Vert 0 ch 3 (missing bufferView -> resolve_glb_accessor=0) skipped -> keeps seeded (0.2, 0.3)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = ex
				a1 = 0
				a2 = 3
				movi @a3, 0x3E4CCCCD
				movi @a4, 0x3E99999A
				invoke check_uv4
				t1 = r0
				a0 = mem64[stack + frame.rc]
				a1 = t1
				a2 = 1
				movi @a3, 65
				invoke check_eq
				mem64[stack + frame.rc] = r0
			end

			if ex ~= 0 then
				a0 = mem64[ex + abi0.MeshExtra.skin_map_p]
				a1 = mem64[ex + abi0.MeshExtra.skin_map_size]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
			end
			addr @a0, g_t3_mesh
			invoke em.free

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, locals(rc: i64), align 16
			t0 = 0
			mem64[stack + frame.rc] = t0
			invoke test_multi_uv_and_mats
			if r0 ~= 0 then
				mem64[stack + frame.rc] = r0
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				invoke test_token_arena_uncapped
				if r0 ~= 0 then
					mem64[stack + frame.rc] = r0
				end
			end
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				invoke test_multi_uv_edge_guards
				if r0 ~= 0 then
					mem64[stack + frame.rc] = r0
				end
			end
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
emit prs.text
emit prs.text_fp
emit js.text
emit js.text_fp
emit def.text
emit png.text
emit blake3.text
emit fm.text
emit em.text
emit iou.text_fs
emit iou.text_glb
emit iglb.text

align 0x1000
rx_end:

ro_start:

s_t1_j0: byte "{\"asset\":{\"version\":\"2.0\"},\"meshes\":[{\"primitives\":[", 0
s_t1_j1: byte "{\"attributes\":{\"POSITION\":0,\"TEXCOORD_0\":1},\"indices\":2,\"material\":0},", 0
s_t1_j2: byte "{\"attributes\":{\"POSITION\":3,\"TEXCOORD_0\":4,\"TEXCOORD_1\":5,\"TEXCOORD_2\":7,\"TEXCOORD_3\":8},\"indices\":6,\"material\":1}]}],", 0
s_t1_j3: byte "\"materials\":[", 0
s_t1_j4: byte "{\"pbrMetallicRoughness\":{\"baseColorFactor\":[1,0,0,1],\"baseColorTexture\":{\"index\":0,\"texCoord\":0}},\"alphaMode\":\"OPAQUE\"},", 0
s_t1_j5: byte "{\"pbrMetallicRoughness\":{\"baseColorFactor\":[0,1,0,1],\"baseColorTexture\":{\"index\":1,\"texCoord\":1}},\"alphaMode\":\"MASK\",\"alphaCutoff\":0.25,\"doubleSided\":true,\"normalTexture\":{\"index\":2,\"texCoord\":0}}],", 0
s_t1_j6: byte "\"textures\":[{\"source\":0},{\"source\":1},{\"source\":2}],", 0
s_t1_j7: byte "\"images\":[{\"uri\":\"albedo0.png\"},{\"uri\":\"foliage.png\"},{\"uri\":\"foliage_n.png\"}],", 0
s_t1_j8: byte "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36},{\"buffer\":0,\"byteOffset\":36,\"byteLength\":24},{\"buffer\":0,\"byteOffset\":60,\"byteLength\":6},{\"buffer\":0,\"byteOffset\":68,\"byteLength\":36},{\"buffer\":0,\"byteOffset\":104,\"byteLength\":24},{\"buffer\":0,\"byteOffset\":128,\"byteLength\":24},{\"buffer\":0,\"byteOffset\":152,\"byteLength\":6},{\"buffer\":0,\"byteOffset\":160,\"byteLength\":24},{\"buffer\":0,\"byteOffset\":184,\"byteLength\":24}],", 0
s_t1_j9: byte "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},{\"bufferView\":1,\"componentType\":5126,\"count\":3,\"type\":\"VEC2\"},{\"bufferView\":2,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"},{\"bufferView\":3,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},{\"bufferView\":4,\"componentType\":5126,\"count\":3,\"type\":\"VEC2\"},{\"bufferView\":5,\"componentType\":5126,\"count\":3,\"type\":\"VEC2\"},{\"bufferView\":6,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"},{\"bufferView\":7,\"componentType\":5126,\"count\":3,\"type\":\"VEC2\"},{\"bufferView\":8,\"componentType\":5126,\"count\":3,\"type\":\"VEC2\"}]}", 0

s_t2_prefix: byte "{\"asset\":{\"version\":\"2.0\"},\"extras\":{\"pad\":[", 0
s_t2_suffix: byte "]},\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36},{\"buffer\":0,\"byteOffset\":36,\"byteLength\":6}],\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},{\"bufferView\":1,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}]}", 0
s_t3_j0: byte "{\"asset\":{\"version\":\"2.0\"},\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0,\"TEXCOORD_0\":1,\"TEXCOORD_1\":2,\"TEXCOORD_2\":3,\"TEXCOORD_3\":4},\"indices\":5}]}],", 0
s_t3_j1: byte "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36},{\"buffer\":0,\"byteOffset\":36,\"byteLength\":24},{\"buffer\":0,\"byteOffset\":60,\"byteLength\":8},{\"buffer\":0,\"byteOffset\":68,\"byteLength\":12},{\"buffer\":0,\"byteOffset\":80,\"byteLength\":6}],", 0
s_t3_j2: byte "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},{\"bufferView\":1,\"componentType\":5126,\"count\":3,\"type\":\"VEC2\"},{\"bufferView\":2,\"componentType\":5126,\"count\":1,\"type\":\"VEC2\"},{\"bufferView\":3,\"componentType\":5123,\"count\":3,\"type\":\"VEC2\"},{\"componentType\":5126,\"count\":3,\"type\":\"VEC2\"},{\"bufferView\":4,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"}]}", 0
s_zero_comma: byte "0,", 0
s_zero: byte "0", 0

s_uri_albedo:  byte "albedo0.png", 0
s_uri_foliage: byte "foliage.png", 0
s_uri_foliage_n: byte "foliage_n.png", 0

s_pass: byte "PASS: test_import_glb (TEXCOORD_0..3 uv4_ptr, multi-material metadata+URIs, 20000-token uncapped arena)\n"
s_pass_end:

emit def.rodata
emit iou.rodata
emit iglb.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_t1_mesh: reserve abi0.EditMesh, align=64
g_t1_mats: reserve iglb.GlbMatTable, align=16
g_t1_glb:  reserve u8[8192], align=16
g_t2_mesh: reserve abi0.EditMesh, align=64
g_t2_glb:  reserve u8[65536], align=16
g_t3_mesh: reserve abi0.EditMesh, align=64
g_t3_glb:  reserve u8[4096], align=16
mem_end:
end
