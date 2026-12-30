// tests/test_bifrost_studio.asm — Dual-Arch Verification of Zero-Cap Bifrost 3D CAD Studio Renderer
// Verifies:
//   Test 1: Multi-part scene (Box + Cylinder + Sphere) at 128x128 under DETERMINISTIC + max_workers=1
//           with draw_edges=1: PNG header, shaded/edge/bg pixels, MRT1 R32U pick IDs {0,1,2,3},
//           and bit-exact BLAKE3-256 hex digest of RGBA + PICK buffers across sysv_x64 & aapcs64!
//   Test 2: Zero-cap stress test (140 distinct EditMesh boxes in 14x10 grid > 128 cap):
//           REGI_OK, tri_count == 140*12, pick ID 140 present, clean out_free.
//   Test 3: Negative guards (null cfg/out/meshes, width==0, mesh_count==0 clean empty background).

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/os/vm.asm" as vm
import "std/os/io.asm" as osio
import "std/fmt.hydro" as fmt
import "std/math/ops.hydro" as mops
import "std/math/math3d_f64.hydro" as m3d
import "std/crypto/blake3.hydro" as blake3
import "std/compress/deflate.hydro" as def
import "std/image/png.hydro" as png
import "std/bifrost/bifrost.asm" as bf
import "std/bifrost/drivers/cpu.asm" as cpu_drv
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l4_render/bifrost_studio.asm" as bstudio

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract _print_hash_line
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract test_multipart
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
	stack_net 0
end

contract test_zerocap_140
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
	stack_net 0
end

contract test_guards
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2944
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3200
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// ---- _print_hash_line(label_ptr: arg0, label_len: arg1, hash32_ptr: arg2) ----
// Prints "<label><32 hex chars of first 16 bytes>\n"
align 4
_print_hash_line:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1
		let hp @ abi.s0, i @ abi.s1, out @ abi.s2
		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(hex: u8[40]), align 16
			hp := a2
			a2 := a1
			a1 := a0
			a0 = osio.STDOUT_FD
			invoke osio.write_all

			addr_stack @out, frame.hex
			i = 0
			while i <u 16 do
				t0 = mem8[hp + i]
				t1 = t0
				t1 >>= 4
				if t1 <u 10 then
					t1 += 48
				else
					t1 += 87
				end
				mem8[out] = t1:32
				out += 1

				t0 &= 15
				if t0 <u 10 then
					t0 += 48
				else
					t0 += 87
				end
				mem8[out] = t0:32
				out += 1
				i += 1
			end
			t0 = 10
			mem8[out] = t0:32

			a0 = osio.STDOUT_FD
			addr_stack @a1, frame.hex
			a2 = 33
			invoke osio.write_all
		end
		ret
	end

// ---- Test 1: Multi-part scene (Box + Cylinder + Sphere), 128x128 DETERMINISTIC + edges ----
align 4
test_multipart:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		let i @ abi.s0, rp @ abi.s1, pp @ abi.s2, err @ abi.s3
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cfg: bstudio.BifrostStudioCfg, out: bstudio.BifrostStudioOut, hash_rgba: u8[32], hash_pick: u8[32], c_bg: u64, c_edge: u64, c_shade: u64, p0: u64, p1: u64, p2: u64, p3: u64), align 16
			err = 0

			// Build Box(2.0, 2.0, 1.5)
			addr @a0, g_m0
			movi @a1, 0x4000000000000000 // 2.0
			movi @a2, 0x4000000000000000 // 2.0
			movi @a3, 0x3FF8000000000000 // 1.5
			invoke em.make_box
			if r0 ~= abi0.REGI_OK then
				err = 10
				goto .done
			end

			// Build Cylinder(0.9, 1.8, 24), terracotta color, move to (+2.8, 0, 0)
			addr @a0, g_m1
			movi @a1, 0x3FECCCCCCCCCCCCD // 0.9
			movi @a2, 0x3FFCCCCCCCCCCCCD // 1.8
			a3 = 24
			invoke em.make_cylinder
			if r0 ~= abi0.REGI_OK then
				err = 11
				goto .free_m0
			end
			addr @t0, g_m1
			movi @t1:32, 0xFF5A78DC
			mem32[t0 + abi0.EditMesh.mat_rgba] = t1:32
			addr @a0, g_m1
			movi @a1, 0x4006666666666666 // 2.8
			a2 = 0
			a3 = 0
			invoke em.move

			// Build Sphere(1.0, 16, 12), sage color, move to (0, +2.8, 0)
			addr @a0, g_m2
			movi @a1, 0x3FF0000000000000 // 1.0
			a2 = 16
			a3 = 12
			invoke em.make_sphere
			if r0 ~= abi0.REGI_OK then
				err = 12
				goto .free_m1
			end
			addr @t0, g_m2
			movi @t1:32, 0xFF70B888
			mem32[t0 + abi0.EditMesh.mat_rgba] = t1:32
			addr @a0, g_m2
			a1 = 0
			movi @a2, 0x4006666666666666 // 2.8
			a3 = 0
			invoke em.move

			// Assemble pointer array
			addr @t0, g_mesh_arr
			addr @t1, g_m0
			mem64[t0 + 0] = t1
			addr @t1, g_m1
			mem64[t0 + 8] = t1
			addr @t1, g_m2
			mem64[t0 + 16] = t1

			// Configure 128x128 DETERMINISTIC + DRAW_EDGES, max_workers=1
			addr_stack @a0, frame.cfg
			a1 = bstudio.BifrostStudioCfg.SIZE
			invoke mem.zero
			t0:32 = 128
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.width] = t0:32
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.height] = t0:32
			t0:32 = bstudio.STUDIO_FLAG_DETERMINISTIC | bstudio.STUDIO_FLAG_DRAW_EDGES
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.flags] = t0:32
			t0:32 = 1
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.max_workers] = t0:32
			movi @t0:32, bstudio.DEFAULT_BG_RGBA
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.bg_rgba] = t0:32

			addr @a0, g_mesh_arr
			a1 = 3
			addr_stack @a2, frame.cfg
			addr_stack @a3, frame.out
			invoke bstudio.render_meshes
			if r0 ~= abi0.REGI_OK then
				err = 13
				goto .free_m2
			end

			// Verify PNG header (89 50 4E 47 -> 0x474E5089 LE) and png_len > 64
			t0 = mem64[stack + frame.out + bstudio.BifrostStudioOut.png_len]
			if t0 <=u 64 then
				err = 14
				goto .free_out
			end
			t0 = mem64[stack + frame.out + bstudio.BifrostStudioOut.png_ptr]
			t1:32 = mem32[t0]
			movi @a0:32, 0x474E5089
			if t1:32 ~= a0:32 then
				err = 15
				goto .free_out
			end

			// Verify edge_count > 0
			t0:32 = mem32[stack + frame.out + bstudio.BifrostStudioOut.edge_count]
			if t0:32 == 0 then
				err = 16
				goto .free_out
			end

			// Scan all 128*128 = 16384 pixels for bg, dark edge, shaded, and pick IDs {0, 1, 2, 3}
			t0 = 0
			mem64[stack + frame.c_bg] = t0
			mem64[stack + frame.c_edge] = t0
			mem64[stack + frame.c_shade] = t0
			mem64[stack + frame.p0] = t0
			mem64[stack + frame.p1] = t0
			mem64[stack + frame.p2] = t0
			mem64[stack + frame.p3] = t0

			rp = mem64[stack + frame.out + bstudio.BifrostStudioOut.rgba_ptr]
			pp = mem64[stack + frame.out + bstudio.BifrostStudioOut.pick_ptr]
			i = 0
			movi @a1, 16384
			while i <u a1 do
				t0:32 = mem32[rp + i * 4]
				movi @t1:32, bstudio.DEFAULT_BG_RGBA
				if t0:32 == t1:32 then
					a0 = mem64[stack + frame.c_bg]
					a0 += 1
					mem64[stack + frame.c_bg] = a0
				else
					movi @t1:32, 0xFF1E1A18
					if t0:32 == t1:32 then
						a0 = mem64[stack + frame.c_edge]
						a0 += 1
						mem64[stack + frame.c_edge] = a0
					else
						a0 = mem64[stack + frame.c_shade]
						a0 += 1
						mem64[stack + frame.c_shade] = a0
					end
				end

				t0:32 = mem32[pp + i * 4]
				if t0:32 == 0 then
					a0 = mem64[stack + frame.p0]
					a0 += 1
					mem64[stack + frame.p0] = a0
				elseif t0:32 == 1 then
					a0 = mem64[stack + frame.p1]
					a0 += 1
					mem64[stack + frame.p1] = a0
				elseif t0:32 == 2 then
					a0 = mem64[stack + frame.p2]
					a0 += 1
					mem64[stack + frame.p2] = a0
				elseif t0:32 == 3 then
					a0 = mem64[stack + frame.p3]
					a0 += 1
					mem64[stack + frame.p3] = a0
				end
				i += 1
			end

			t0 = mem64[stack + frame.c_bg]
			if t0 == 0 then
				err = 17
				goto .free_out
			end
			t0 = mem64[stack + frame.c_edge]
			if t0 == 0 then
				err = 18
				goto .free_out
			end
			t0 = mem64[stack + frame.c_shade]
			if t0 == 0 then
				err = 19
				goto .free_out
			end
			t0 = mem64[stack + frame.p0]
			if t0 == 0 then
				err = 20
				goto .free_out
			end
			t0 = mem64[stack + frame.p1]
			if t0 == 0 then
				err = 21
				goto .free_out
			end
			t0 = mem64[stack + frame.p2]
			if t0 == 0 then
				err = 22
				goto .free_out
			end
			t0 = mem64[stack + frame.p3]
			if t0 == 0 then
				err = 23
				goto .free_out
			end

			// Compute & print BLAKE3-256 hex prefix of RGBA and PICK buffers
			a0 := rp
			movi @a1, 65536
			addr_stack @a2, frame.hash_rgba
			a3 = 32
			invoke blake3.hash
			addr @a0, s_b3_rgba
			a1 = 12
			addr_stack @a2, frame.hash_rgba
			invoke _print_hash_line

			a0 := pp
			movi @a1, 65536
			addr_stack @a2, frame.hash_pick
			a3 = 32
			invoke blake3.hash
			addr @a0, s_b3_pick
			a1 = 12
			addr_stack @a2, frame.hash_pick
			invoke _print_hash_line

			.free_out:
			addr_stack @a0, frame.out
			invoke bstudio.out_free
			.free_m2:
			addr @a0, g_m2
			invoke em.free
			.free_m1:
			addr @a0, g_m1
			invoke em.free
			.free_m0:
			addr @a0, g_m0
			invoke em.free
			.done:
			r0 := err
		end
		ret
	end

// ---- Test 2: Zero-cap stress test — 140 distinct boxes in a 14x10 grid (> 128 cap) ----
align 4
test_zerocap_140:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		let i @ abi.s0, mp @ abi.s1, created @ abi.s2, err @ abi.s3
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cfg: bstudio.BifrostStudioCfg, out: bstudio.BifrostStudioOut, hash_p140: u8[32], found_140: u64, gx: u64, gy: u64), align 16
			err = 0
			created = 0

			i = 0
			while i <u 140 do
				addr @mp, g_grid_meshes
				t0 = i
				movi @t1, abi0.EditMesh.SIZE
				t0 *= t1
				mp += t0

				a0 := mp
				movi @a1, 0x3FF0000000000000 // 1.0
				movi @a2, 0x3FF0000000000000 // 1.0
				movi @a3, 0x3FF0000000000000 // 1.0
				invoke em.make_box
				if r0 ~= abi0.REGI_OK then
					err = 30
					goto .free_all
				end
				created += 1

				// Grid coords: col = i % 14, row = i / 14; spacing = 1.6
				// Compute row = i / 14 via repeated subtraction (140 max -> <= 10 iters)
				t0 = i
				t1 = 0
				while t0 >=u 14 do
					t0 -= 14
					t1 += 1
				end
				a1 = i64_to_f64(t0)
				movi @a3, 0x3FF999999999999A // 1.6
				a1 = f64_mul(a1, a3)
				a2 = i64_to_f64(t1)
				a2 = f64_mul(a2, a3)
				a0 := mp
				a3 = 0
				invoke em.move

				addr @t0, g_grid_ptrs
				mem64[t0 + i * 8] = mp
				i += 1
			end

			addr_stack @a0, frame.cfg
			a1 = bstudio.BifrostStudioCfg.SIZE
			invoke mem.zero
			t0:32 = 128
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.width] = t0:32
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.height] = t0:32
			t0:32 = bstudio.STUDIO_FLAG_DETERMINISTIC
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.flags] = t0:32
			t0:32 = 1
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.max_workers] = t0:32

			addr @a0, g_grid_ptrs
			a1 = 140
			addr_stack @a2, frame.cfg
			addr_stack @a3, frame.out
			invoke bstudio.render_meshes
			if r0 ~= abi0.REGI_OK then
				err = 31
				goto .free_all
			end

			// Verify tri_count == 140 * 12 = 1680
			t0:32 = mem32[stack + frame.out + bstudio.BifrostStudioOut.tri_count]
			movi @t1:32, 1680
			if t0:32 ~= t1:32 then
				err = 32
				goto .free_out
			end

			// Verify pick ID 140 is present in pick buffer
			t0 = 0
			mem64[stack + frame.found_140] = t0
			mp = mem64[stack + frame.out + bstudio.BifrostStudioOut.pick_ptr]
			i = 0
			movi @a1, 16384
			while i <u a1 do
				t0:32 = mem32[mp + i * 4]
				if t0:32 == 140 then
					t1 = 1
					mem64[stack + frame.found_140] = t1
				end
				i += 1
			end
			t0 = mem64[stack + frame.found_140]
			if t0 == 0 then
				err = 33
				goto .free_out
			end

			// Print BLAKE3-256 hex prefix of 140-mesh pick buffer
			a0 := mp
			movi @a1, 65536
			addr_stack @a2, frame.hash_p140
			a3 = 32
			invoke blake3.hash
			addr @a0, s_b3_140
			a1 = 12
			addr_stack @a2, frame.hash_p140
			invoke _print_hash_line

			.free_out:
			addr_stack @a0, frame.out
			invoke bstudio.out_free
			.free_all:
			i = 0
			while i <u created do
				addr @a0, g_grid_meshes
				t0 = i
				movi @t1, abi0.EditMesh.SIZE
				t0 *= t1
				a0 += t0
				invoke em.free
				i += 1
			end
			r0 := err
		end
		ret
	end

// ---- Test 3: Negative guards & clean empty scene ----
align 4
test_guards:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, locals(cfg: bstudio.BifrostStudioCfg, out: bstudio.BifrostStudioOut), align 16
			// 3a: null cfg -> REGI_ERR_INVAL AND out is zeroed
			movi @t0, 0x12345678
			mem64[stack + frame.out + bstudio.BifrostStudioOut.map_base] = t0
			a0 = 0
			a1 = 0
			a2 = 0
			addr_stack @a3, frame.out
			invoke bstudio.render_meshes
			movi @t0, abi0.REGI_ERR_INVAL
			if r0 ~= t0 then
				r0 = 40
				goto .done
			end
			t0 = mem64[stack + frame.out + bstudio.BifrostStudioOut.map_base]
			if t0 ~= 0 then
				r0 = 47
				goto .done
			end

			// 3b: null out -> REGI_ERR_INVAL
			addr_stack @a0, frame.cfg
			a1 = bstudio.BifrostStudioCfg.SIZE
			invoke mem.zero
			a0 = 0
			a1 = 0
			addr_stack @a2, frame.cfg
			a3 = 0
			invoke bstudio.render_meshes
			movi @t0, abi0.REGI_ERR_INVAL
			if r0 ~= t0 then
				r0 = 41
				goto .done
			end

			// 3c: width == 0 -> REGI_ERR_INVAL
			t0:32 = 32
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.height] = t0:32
			a0 = 0
			a1 = 0
			addr_stack @a2, frame.cfg
			addr_stack @a3, frame.out
			invoke bstudio.render_meshes
			movi @t0, abi0.REGI_ERR_INVAL
			if r0 ~= t0 then
				r0 = 42
				goto .done
			end

			// 3d: mesh_count == 1 with null meshes_arr -> REGI_ERR_INVAL
			t0:32 = 32
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.width] = t0:32
			a0 = 0
			a1 = 1
			addr_stack @a2, frame.cfg
			addr_stack @a3, frame.out
			invoke bstudio.render_meshes
			movi @t0, abi0.REGI_ERR_INVAL
			if r0 ~= t0 then
				r0 = 43
				goto .done
			end

			// 3e: mesh_count == 0 -> clean empty background, valid PNG, REGI_OK
			t0:32 = bstudio.STUDIO_FLAG_DETERMINISTIC
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.flags] = t0:32
			t0:32 = 1
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.max_workers] = t0:32
			a0 = 0
			a1 = 0
			addr_stack @a2, frame.cfg
			addr_stack @a3, frame.out
			invoke bstudio.render_meshes
			if r0 ~= abi0.REGI_OK then
				r0 = 44
				goto .done
			end
			t0:32 = mem32[stack + frame.out + bstudio.BifrostStudioOut.tri_count]
			if t0:32 ~= 0 then
				addr_stack @a0, frame.out
				invoke bstudio.out_free
				r0 = 45
				goto .done
			end
			t0 = mem64[stack + frame.out + bstudio.BifrostStudioOut.png_ptr]
			t1:32 = mem32[t0]
			movi @a0:32, 0x474E5089
			if t1:32 ~= a0:32 then
				addr_stack @a0, frame.out
				invoke bstudio.out_free
				r0 = 46
				goto .done
			end
			addr_stack @a0, frame.out
			invoke bstudio.out_free

			// 3f: out_free(0) is a safe no-op
			a0 = 0
			invoke bstudio.out_free

			// 3g: adversarial huge dimensions (0xFFFFFFFF x 0xFFFFFFFF) -> REGI_ERR_INVAL without OOM/wrap
			movi @t0:32, 0xFFFFFFFF
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.width] = t0:32
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.height] = t0:32
			a0 = 0
			a1 = 0
			addr_stack @a2, frame.cfg
			addr_stack @a3, frame.out
			invoke bstudio.render_meshes
			movi @t0, abi0.REGI_ERR_INVAL
			if r0 ~= t0 then
				r0 = 48
				goto .done
			end

			// 3h: native-AOT non-deterministic path (flags=DRAW_EDGES, max_workers=1) on empty scene -> REGI_OK
			t0:32 = 32
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.width] = t0:32
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.height] = t0:32
			t0:32 = bstudio.STUDIO_FLAG_DRAW_EDGES
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.flags] = t0:32
			t0:32 = 1
			mem32[stack + frame.cfg + bstudio.BifrostStudioCfg.max_workers] = t0:32
			a0 = 0
			a1 = 0
			addr_stack @a2, frame.cfg
			addr_stack @a3, frame.out
			invoke bstudio.render_meshes
			if r0 ~= abi0.REGI_OK then
				r0 = 49
				goto .done
			end
			addr_stack @a0, frame.out
			invoke bstudio.out_free

			r0 = 0
			.done:
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let err @ abi.s0
		frame save abi.lr, abi.s0, align 16
			invoke test_multipart
			if r0 ~= 0 then
				err := r0
				goto .fail
			end

			invoke test_zerocap_140
			if r0 ~= 0 then
				err := r0
				goto .fail
			end

			invoke test_guards
			if r0 ~= 0 then
				err := r0
				goto .fail
			end

			a0 = osio.STDOUT_FD
			addr @a1, s_pass
			a2 = 20
			invoke osio.write_all
			r0 = 0
			goto .done

			.fail:
			r0 := err
			.done:
		end
		ret
	end

emit mem.text
emit vm.text
emit osio.text
emit fmt.text
emit mops.text
emit m3d.text
emit blake3.text
emit def.text
emit png.text
emit fm.text
emit em.text
emit bf.core_only
emit cpu_drv.core
emit bstudio.text

align 0x1000
rx_end:

ro_start:
	emit def.rodata
	emit bstudio.rodata
s_b3_rgba:
	byte "B3_RGBA_128="
s_b3_pick:
	byte "B3_PICK_128="
s_b3_140:
	byte "B3_PICK_140="
s_pass:
	byte "BIFROST_STUDIO_PASS\n"

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_m0:
	reserve abi0.EditMesh, align=8
g_m1:
	reserve abi0.EditMesh, align=8
g_m2:
	reserve abi0.EditMesh, align=8
g_mesh_arr:
	reserve u64[4], align=8
g_grid_meshes:
	reserve abi0.EditMesh[140], align=8
g_grid_ptrs:
	reserve u64[140], align=8
mem_end:
end
