// tests/test_csg_fast.asm — Dual-Arch Verification & Benchmark of Milestone P2:
//   fast_repair_tjunctions, merge_disjoint_instances, fast_boolean
//   Tests: T-junction repair, J1_flange_plate, J2_l_bracket, J3_steinmetz_cyls,
//          J4_pipe_elbow, J5_pegboard_14holes, J9_adv_tangent_cut, J10_sliver_1e-4,
//          coplanar identical boxes, box-inside-box cut, disjoint union/cut/intersect.

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/str.hydro" as strings
import "std/fmt.hydro" as fmt
import "std/math/ops.hydro" as mops
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/math/noise.hydro" as noise
import "std/crypto/blake3.hydro" as blake3
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/os/epoll_linux.asm" as epl
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l2_core/modeling_ops.hydro" as cad_ops
import "l2_core/csg_fast.hydro" as csgf

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// IEEE-754 f64 constants
F_0_0    = 0x0000000000000000 // 0.0
F_0_0001 = 0x3F1A36E2EB1C432D // 0.0001
F_0_00035 = 0x3F36F0068DB8BAC7 // 0.00035
F_0_00045 = 0x3F3D7DBF487FCB92 // 0.00045
F_0_4    = 0x3FD999999999999A // 0.4
F_0_5    = 0x3FE0000000000000 // 0.5
F_1_0    = 0x3FF0000000000000 // 1.0
F_1_5    = 0x3FF8000000000000 // 1.5
F_2_0    = 0x4000000000000000 // 2.0
F_2_5    = 0x4004000000000000 // 2.5
F_3_0    = 0x4008000000000000 // 3.0
F_3_2    = 0x400999999999999A // 3.2
F_3_5    = 0x400C000000000000 // 3.5
F_4_0    = 0x4010000000000000 // 4.0
F_5_0    = 0x4014000000000000 // 5.0
F_6_0    = 0x4018000000000000 // 6.0
F_7_0    = 0x401C000000000000 // 7.0
F_7_5    = 0x401E000000000000 // 7.5
F_8_0    = 0x4020000000000000 // 8.0
F_10_0   = 0x4024000000000000 // 10.0
F_16_0   = 0x4030000000000000 // 16.0
F_20_0   = 0x4034000000000000 // 20.0
F_41_0   = 0x4044800000000000 // 41.0
F_43_5   = 0x4045C00000000000 // 43.5
F_50_0   = 0x4049000000000000 // 50.0
F_53_0   = 0x404A800000000000 // 53.0
F_55_5   = 0x404BC00000000000 // 55.5
F_56_5   = 0x404C400000000000 // 56.5
F_66_0   = 0x4050800000000000 // 66.0
F_70_0   = 0x4051800000000000 // 70.0
F_90_0   = 0x4056800000000000 // 90.0
F_190_0  = 0x4067C00000000000 // 190.0
F_196_0  = 0x4068800000000000 // 196.0
F_NEG_2_0 = 0xC000000000000000 // -2.0
F_NEG_2_5 = 0xC004000000000000 // -2.5
F_NEG_3_2 = 0xC00999999999999A // -3.2
F_NEG_5_0 = 0xC014000000000000 // -5.0
F_NEG_7_5 = 0xC01E000000000000 // -7.5
F_0_99   = 0x3FEFAE147AE147AE // 0.99
F_1_01   = 0x3FF028F5C28F5C29 // 1.01
F_7_99   = 0x401FF5C28F5C28F6 // 7.99
F_8_01   = 0x4020051EB851EB85 // 8.01
F_15_99  = 0x402FFAE147AE147B // 15.99
F_16_01  = 0x4030028F5C28F5C3 // 16.01
F_18_0   = 0x4032000000000000 // 18.0
F_22_0   = 0x4036000000000000 // 22.0
F_QNAN   = 0x7FF8000000000000 // quiet NaN
F_0_2    = 0x3FC999999999999A // 0.2
F_0_08   = 0x3FB47AE147AE147B // 0.08
F_0_25   = 0x3FD0000000000000 // 0.25
F_0_6    = 0x3FE3333333333333 // 0.6
F_0_64   = 0x3FE47AE147AE147B // 0.64
F_0_7    = 0x3FE6666666666666 // 0.7
F_0_70   = 0x3FE6666666666666 // 0.70
F_0_8    = 0x3FE999999999999A // 0.8
F_1_13   = 0x3FF2147AE147AE14 // 1.13
F_1_16   = 0x3FF28F5C28F5C28F // 1.16
F_1_2    = 0x3FF3333333333333 // 1.2
F_1_25   = 0x3FF4000000000000 // 1.25
F_1_32   = 0x3FF51EB851EB851F // 1.32
F_1_4    = 0x3FF6666666666666 // 1.4
F_2_50   = 0x4004000000000000 // 2.50
F_2_65   = 0x4005333333333333 // 2.65
F_NEG_1_0 = 0xBFF0000000000000 // -1.0
F_NEG_0_4 = 0xBFD999999999999A // -0.4
F_NEG_0_7 = 0xBFE6666666666666 // -0.7
F_NEG_0_5 = 0xBFE0000000000000 // -0.5
F_NEG_0_8 = 0xBFE999999999999A // -0.8
F_NEG_1_2 = 0xBFF3333333333333 // -1.2
F_NEG_1_4 = 0xBFF6666666666666 // -1.4

contract _print_z
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _print_u64
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _print_bench
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract check_wt_vol_range
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract test_tjunction_repair
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_J1_flange_plate
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_J2_l_bracket
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_J3_steinmetz
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_J4_pipe_elbow
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_J5_pegboard
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_edge_cases
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_guards
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_bench_J1
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_bench_J2
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_bench_J3
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_bench_J4
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_bench_J5
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
_print_z:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let p @ abi.s0
			p = a0
			invoke strings.len
			a2 = r0
			a1 = p
			a0 = 1
			invoke linux.write
		end
		ret
	end

align 4
_print_u64:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		frame save abi.lr, locals(buf: u8[32]), align 16
			a2 = a0
			addr_stack @a0, frame.buf
			a1 = 30
			invoke fmt.u64_dec
			a2 = r0
			addr_stack @a1, frame.buf
			a0 = 1
			invoke linux.write
		end
		ret
	end

// _print_bench(arg0=label_z, arg1=elapsed_ns, arg2=tri_count)
align 4
_print_bench:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let lbl @ abi.s0, us @ abi.s1, tc @ abi.s2, ms @ abi.s3
			lbl = a0
			tc = a2
			a0 = a1
			movi @a1, 1000
			invoke mops.div_u64_checked
			us = r0

			a0 = lbl
			invoke _print_z

			a0 = us
			movi @a1, 1000
			invoke mops.div_u64_checked
			ms = r0
			a0 = ms
			invoke _print_u64

			addr @a0, s_dot
			invoke _print_z

			// rem = us - ms * 1000
			t0 = ms
			movi @a1, 1000
			t0 *= a1
			a0 = us
			a0 -= t0
			ms = a0
			if ms <u 100 then
				addr @a0, s_zero
				invoke _print_z
			end
			if ms <u 10 then
				addr @a0, s_zero
				invoke _print_z
			end
			a0 = ms
			invoke _print_u64

			addr @a0, s_ms_tris
			invoke _print_z
			a0 = tc
			invoke _print_u64
			addr @a0, s_wt_nl
			invoke _print_z
		end
		ret
	end

// check_wt_vol_range(arg0=*EditMesh, arg1=lo_f64, arg2=hi_f64) -> ret0 = 1 ok / 0 fail
align 4
check_wt_vol_range:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv: u8[96]), align 16
			let mp @ abi.s0, lo @ abi.s1, hi @ abi.s2
			mp = a0
			lo = a1
			hi = a2
			addr_stack @a1, frame.inv
			invoke em.compute_invariants
			r0 = 0
			addr_stack @t0, frame.inv
			t0 = mem32[t0 + abi0.MeshInvariants.watertight]
			if t0 == 1 then
				addr_stack @t0, frame.inv
				t0 = mem32[t0 + abi0.MeshInvariants.nm_edges]
				if t0 == 0 then
					addr_stack @t0, frame.inv
					t0 = mem32[t0 + abi0.MeshInvariants.b_edges]
					if t0 == 0 then
						addr_stack @t0, frame.inv
						a0 = mem64[t0 + abi0.MeshInvariants.volume]
						a1 = lo
						invoke fm.cmp_gt
						if r0 == 1 then
							addr_stack @t0, frame.inv
							a0 = mem64[t0 + abi0.MeshInvariants.volume]
							a1 = hi
							invoke fm.cmp_lt
						end
					end
				end
			end
		end
		ret
	end

// ============================================================================
// Test 1: fast_repair_tjunctions unit test (cube with deliberate T-junction)
// ============================================================================
align 4
test_tjunction_repair:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv: u8[96]), align 16
			let msh @ abi.s0, i @ abi.s1, tbl @ abi.s2
			addr @msh, g_mesh_a

			a0 = msh
			a1 = 32
			a2 = 32
			invoke em.init
			if r0 ~= 0 then
				r0 = 10
				goto tj_done
			end

			// 9 vertices: 8 cube corners + 1 midpoint (0.5, 0.0, 1.0) on top-front edge
			addr @tbl, c_tj_verts
			i = 0
			while i <u 9 do
				t0 = i
				t0 <<= 3
				t1 = t0
				t0 <<= 1
				t0 += t1
				t0 += tbl
				a0 = msh
				a1 = mem64[t0 + 0]
				a2 = mem64[t0 + 8]
				a3 = mem64[t0 + 16]
				invoke em.add_vertex
				i += 1
			end

			// 13 triangles: top face split using midpoint 8, front face NOT split -> T-junction!
			addr @tbl, c_tj_tris
			i = 0
			while i <u 13 do
				t0 = i
				t0 <<= 2
				t1 = t0
				t0 <<= 1
				t0 += t1
				t0 += tbl
				a0 = msh
				a1 = mem32[t0 + 0]
				a2 = mem32[t0 + 4]
				a3 = mem32[t0 + 8]
				a4 = abi0.FaceTag.SIDE
				invoke em.add_triangle
				i += 1
			end

			// BEFORE: must NOT be watertight
			a0 = msh
			addr_stack @a1, frame.inv
			invoke em.compute_invariants
			addr_stack @t0, frame.inv
			t0 = mem32[t0 + abi0.MeshInvariants.watertight]
			if t0 ~= 0 then
				a0 = msh
				invoke em.free
				r0 = 11
				goto tj_done
			end

			// Repair T-junctions
			a0 = msh
			invoke csgf.fast_repair_tjunctions
			if r0 <s 1 then
				a0 = msh
				invoke em.free
				r0 = 12
				goto tj_done
			end

			// AFTER: must be watertight with vol == 1.0
			a0 = msh
			movi @a1, F_0_99
			movi @a2, F_1_01
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = msh
				invoke em.free
				r0 = 13
				goto tj_done
			end

			a0 = msh
			invoke em.free
			r0 = 0
		tj_done:
		end
		ret
	end

// ============================================================================
// Test 2: J1_flange_plate (5 cuts, seg 48/32)
// ============================================================================
align 4
test_J1_flange_plate:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let cur @ abi.s0, tool @ abi.s1, nxt @ abi.s2, t_start @ abi.s3, i @ abi.s4
			addr @cur, g_mesh_a
			addr @tool, g_mesh_b
			addr @nxt, g_mesh_c

			// Base flange cylinder: r=5.0, h=1.0, seg=48
			a0 = cur
			movi @a1, F_5_0
			movi @a2, F_1_0
			a3 = 48
			invoke em.make_cylinder
			if r0 ~= 0 then
				r0 = 20
				goto j1_done
			end

			invoke epl.clock_monotonic_ns
			t_start = r0

			// Cut 0: center bore r=1.5, h=2.0, seg=32
			a0 = tool
			movi @a1, F_1_5
			movi @a2, F_2_0
			a3 = 32
			invoke em.make_cylinder
			a0 = cur
			a1 = tool
			a2 = 1 // CUT
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 21
				goto j1_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			// Swap cur <-> nxt
			t0 = cur
			cur = nxt
			nxt = t0

			// Cuts 1..4: batch 4 disjoint bolt holes r=0.5, h=2.0, seg=32 at (+-3.2, 0), (0, +-3.2)
			a0 = tool
			movi @a1, F_0_5
			movi @a2, F_2_0
			a3 = 32
			invoke em.make_cylinder
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				r0 = 22
				goto j1_done
			end

			addr @i, g_mesh_d
			a0 = tool
			addr @a1, c_j1_bolt_offs
			a2 = 4
			a3 = i
			invoke csgf.merge_disjoint_instances
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 22
				goto j1_done
			end
			a0 = tool
			invoke em.free

			a0 = cur
			a1 = i
			a2 = 1 // CUT
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = i
				invoke em.free
				r0 = 22
				goto j1_done
			end
			a0 = cur
			invoke em.free
			a0 = i
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_j1
			a2 = mem32[cur + abi0.EditMesh.tri_count]
			invoke _print_bench

			a0 = cur
			movi @a1, F_66_0
			movi @a2, F_70_0
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = cur
				invoke em.free
				r0 = 23
				goto j1_done
			end

			a0 = cur
			invoke em.free
			r0 = 0
		j1_done:
		end
		ret
	end

// ============================================================================
// Test 3: J2_l_bracket (Union of two perpendicular boxes + 2 bolt cuts)
// ============================================================================
align 4
test_J2_l_bracket:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let cur @ abi.s0, tool @ abi.s1, nxt @ abi.s2, t_start @ abi.s3
			addr @cur, g_mesh_a
			addr @tool, g_mesh_b
			addr @nxt, g_mesh_c

			invoke epl.clock_monotonic_ns
			t_start = r0

			// Arm A: 6x2x1 at (0, 0, 0.5)
			a0 = cur
			movi @a1, F_6_0
			movi @a2, F_2_0
			movi @a3, F_1_0
			invoke em.make_box
			a0 = cur
			movi @a1, F_0_0
			movi @a2, F_0_0
			movi @a3, F_0_5
			invoke em.move

			// Arm B: 1x2x5 at (-2.5, 0, 2.5) -> vol(A U B) = 12 + 10 - 2 = 20.0
			a0 = tool
			movi @a1, F_1_0
			movi @a2, F_2_0
			movi @a3, F_5_0
			invoke em.make_box
			a0 = tool
			movi @a1, F_NEG_2_5
			movi @a2, F_0_0
			movi @a3, F_2_5
			invoke em.move

			a0 = cur
			a1 = tool
			a2 = 0 // UNION
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 30
				goto j2_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			// Cut vertical hole through horizontal arm at (1.5, 0, 0.5), r=0.4, h=3.0, seg=24
			a0 = tool
			movi @a1, F_0_4
			movi @a2, F_3_0
			a3 = 24
			invoke em.make_cylinder
			a0 = tool
			movi @a1, F_1_5
			movi @a2, F_0_0
			movi @a3, F_0_5
			invoke em.move
			a0 = cur
			a1 = tool
			a2 = 1 // CUT
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 31
				goto j2_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			// Cut horizontal hole through vertical arm at (-2.5, 0, 3.5), r=0.4, h=3.0, seg=24
			a0 = tool
			movi @a1, F_0_4
			movi @a2, F_3_0
			a3 = 24
			invoke em.make_cylinder
			a0 = tool
			movi @a1, F_0_0
			movi @a2, F_90_0
			movi @a3, F_0_0
			invoke em.rotate_xyz
			a0 = tool
			movi @a1, F_NEG_2_5
			movi @a2, F_0_0
			movi @a3, F_3_5
			invoke em.move
			a0 = cur
			a1 = tool
			a2 = 1 // CUT
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 32
				goto j2_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_j2
			a2 = mem32[cur + abi0.EditMesh.tri_count]
			invoke _print_bench

			// Vol ≈ 20.0 - 2 * pi * 0.16 * 1.0 ≈ 18.99
			a0 = cur
			movi @a1, F_18_0
			movi @a2, F_22_0
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = cur
				invoke em.free
				r0 = 33
				goto j2_done
			end

			a0 = cur
			invoke em.free
			r0 = 0
		j2_done:
		end
		ret
	end

// ============================================================================
// Test 4: J3_steinmetz_cyls (Intersect of two perpendicular equal-radius cyls)
// ============================================================================
align 4
test_J3_steinmetz:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let ma @ abi.s0, mb @ abi.s1, mout @ abi.s2, t_start @ abi.s3
			addr @ma, g_mesh_a
			addr @mb, g_mesh_b
			addr @mout, g_mesh_c

			a0 = ma
			movi @a1, F_2_0
			movi @a2, F_6_0
			a3 = 32
			invoke em.make_cylinder

			a0 = mb
			movi @a1, F_2_0
			movi @a2, F_6_0
			a3 = 32
			invoke em.make_cylinder
			a0 = mb
			movi @a1, F_0_0
			movi @a2, F_90_0
			movi @a3, F_0_0
			invoke em.rotate_xyz

			invoke epl.clock_monotonic_ns
			t_start = r0

			a0 = ma
			a1 = mb
			a2 = 2 // INTERSECT
			a3 = mout
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 40
				goto j3_done
			end

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_j3
			a2 = mem32[mout + abi0.EditMesh.tri_count]
			invoke _print_bench

			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free

			// Steinmetz volume = 16/3 * 2^3 = 42.67
			a0 = mout
			movi @a1, F_41_0
			movi @a2, F_43_5
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = mout
				invoke em.free
				r0 = 41
				goto j3_done
			end

			a0 = mout
			invoke em.free
			r0 = 0
		j3_done:
		end
		ret
	end

// ============================================================================
// Test 5: J4_pipe_elbow (Outer Z+Sphere+X union, cut by inner bore Z+Sphere+X)
// ============================================================================
align 4
test_J4_pipe_elbow:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let cur @ abi.s0, tool @ abi.s1, nxt @ abi.s2, t_start @ abi.s3
			addr @cur, g_mesh_a
			addr @tool, g_mesh_b
			addr @nxt, g_mesh_c

			invoke epl.clock_monotonic_ns
			t_start = r0

			// Outer Z cyl r=1.5, h=6.0 at (0, 0, 3.0)
			a0 = cur
			movi @a1, F_1_5
			movi @a2, F_6_0
			a3 = 24
			invoke em.make_cylinder
			a0 = cur
			movi @a1, F_0_0
			movi @a2, F_0_0
			movi @a3, F_3_0
			invoke em.move

			// Outer corner sphere r=1.5
			a0 = tool
			movi @a1, F_1_5
			a2 = 24
			a3 = 12
			invoke em.make_sphere
			a0 = cur
			a1 = tool
			a2 = 0 // UNION
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 50
				goto j4_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			// Outer X cyl r=1.5, h=6.0 at (3.0, 0, 0)
			a0 = tool
			movi @a1, F_1_5
			movi @a2, F_6_0
			a3 = 24
			invoke em.make_cylinder
			a0 = tool
			movi @a1, F_0_0
			movi @a2, F_90_0
			movi @a3, F_0_0
			invoke em.rotate_xyz
			a0 = tool
			movi @a1, F_3_0
			movi @a2, F_0_0
			movi @a3, F_0_0
			invoke em.move
			a0 = cur
			a1 = tool
			a2 = 0 // UNION
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 51
				goto j4_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			// Cut inner Z bore r=1.0, h=7.0 at (0, 0, 3.5)
			a0 = tool
			movi @a1, F_1_0
			movi @a2, F_7_0
			a3 = 24
			invoke em.make_cylinder
			a0 = tool
			movi @a1, F_0_0
			movi @a2, F_0_0
			movi @a3, F_3_5
			invoke em.move
			a0 = cur
			a1 = tool
			a2 = 1 // CUT
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 52
				goto j4_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			// Cut inner X bore r=1.0, h=7.0 at (3.5, 0, 0)
			a0 = tool
			movi @a1, F_1_0
			movi @a2, F_7_0
			a3 = 24
			invoke em.make_cylinder
			a0 = tool
			movi @a1, F_0_0
			movi @a2, F_90_0
			movi @a3, F_0_0
			invoke em.rotate_xyz
			a0 = tool
			movi @a1, F_3_5
			movi @a2, F_0_0
			movi @a3, F_0_0
			invoke em.move
			a0 = cur
			a1 = tool
			a2 = 1 // CUT
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 53
				goto j4_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_j4
			a2 = mem32[cur + abi0.EditMesh.tri_count]
			invoke _print_bench

			// Volume ≈ 44.9 (solid pipe wall)
			a0 = cur
			movi @a1, F_41_0
			movi @a2, F_50_0
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = cur
				invoke em.free
				r0 = 54
				goto j4_done
			end

			a0 = cur
			invoke em.free
			r0 = 0
		j4_done:
		end
		ret
	end

// ============================================================================
// Test 6: J5_pegboard_14holes (merge_disjoint_instances + 1 fast_boolean!)
// ============================================================================
align 4
test_J5_pegboard:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let plate @ abi.s0, peg @ abi.s1, batch @ abi.s2, out @ abi.s3, t_start @ abi.s4
			addr @plate, g_mesh_a
			addr @peg, g_mesh_b
			addr @batch, g_mesh_c
			addr @out, g_mesh_d

			a0 = plate
			movi @a1, F_20_0
			movi @a2, F_10_0
			movi @a3, F_1_0
			invoke em.make_box

			a0 = peg
			movi @a1, F_0_4
			movi @a2, F_2_0
			a3 = 24
			invoke em.make_cylinder

			// First verify overlapping offsets return 1 (fallback)
			a0 = peg
			addr @a1, c_overlap_offs
			a2 = 2
			a3 = batch
			invoke csgf.merge_disjoint_instances
			if r0 ~= 1 then
				a0 = plate
				invoke em.free
				a0 = peg
				invoke em.free
				r0 = 60
				goto j5_done
			end

			invoke epl.clock_monotonic_ns
			t_start = r0

			// Batch all 14 disjoint holes in O(N)
			a0 = peg
			addr @a1, c_peg_offs
			a2 = 14
			a3 = batch
			invoke csgf.merge_disjoint_instances
			if r0 ~= 0 then
				a0 = plate
				invoke em.free
				a0 = peg
				invoke em.free
				r0 = 61
				goto j5_done
			end

			// Single fast_boolean CUT!
			a0 = plate
			a1 = batch
			a2 = 1 // CUT
			a3 = out
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = plate
				invoke em.free
				a0 = peg
				invoke em.free
				a0 = batch
				invoke em.free
				r0 = 62
				goto j5_done
			end

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_j5
			a2 = mem32[out + abi0.EditMesh.tri_count]
			invoke _print_bench

			a0 = plate
			invoke em.free
			a0 = peg
			invoke em.free
			a0 = batch
			invoke em.free

			// Vol ≈ 200 - 14 * pi * 0.16 ≈ 192.96
			a0 = out
			movi @a1, F_190_0
			movi @a2, F_196_0
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = out
				invoke em.free
				r0 = 63
				goto j5_done
			end

			a0 = out
			invoke em.free
			r0 = 0
		j5_done:
		end
		ret
	end

// ============================================================================
// Test 7: Edge Cases (J9 tangent cut, J10 1e-4 sliver, coplanar identical boxes,
//         box-inside-box cut, disjoint union/cut/intersect)
// ============================================================================
align 4
test_edge_cases:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let ma @ abi.s0, mb @ abi.s1, mout @ abi.s2, tmp_rc @ abi.s3
			addr @ma, g_mesh_a
			addr @mb, g_mesh_b
			addr @mout, g_mesh_c

			// ---- 7a. J9_adv_tangent_cut: Box 4x4x4 cut by cyl r=1, h=6 at (1.0, 0, 0) ----
			a0 = ma
			movi @a1, F_4_0
			movi @a2, F_4_0
			movi @a3, F_4_0
			invoke em.make_box
			a0 = mb
			movi @a1, F_1_0
			movi @a2, F_6_0
			a3 = 32
			invoke em.make_cylinder
			a0 = mb
			movi @a1, F_1_0
			movi @a2, F_0_0
			movi @a3, F_0_0
			invoke em.move
			a0 = ma
			a1 = mb
			a2 = 1 // CUT
			a3 = mout
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 70
				goto ec_done
			end
			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free
			// Vol = 64 - 4*pi ≈ 51.43
			a0 = mout
			movi @a1, F_50_0
			movi @a2, F_53_0
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = mout
				invoke em.free
				r0 = 71
				goto ec_done
			end
			a0 = mout
			invoke em.free

			// ---- 7b. J10_sliver_1e-4: Box 2x2x2 cut by Box 2x2x2 shifted by +0.0001 ----
			a0 = ma
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_2_0
			invoke em.make_box
			a0 = mb
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_2_0
			invoke em.make_box
			a0 = mb
			movi @a1, F_0_0001
			movi @a2, F_0_0
			movi @a3, F_0_0
			invoke em.move
			a0 = ma
			a1 = mb
			a2 = 1 // CUT
			a3 = mout
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 72
				goto ec_done
			end
			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free
			// Vol = 0.0004
			a0 = mout
			movi @a1, F_0_00035
			movi @a2, F_0_00045
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = mout
				invoke em.free
				r0 = 73
				goto ec_done
			end
			a0 = mout
			invoke em.free

			// ---- 7c. Coplanar identical boxes UNION -> vol 8.0 ----
			a0 = ma
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_2_0
			invoke em.make_box
			a0 = mb
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_2_0
			invoke em.make_box
			a0 = ma
			a1 = mb
			a2 = 0 // UNION
			a3 = mout
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 74
				goto ec_done
			end
			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free
			a0 = mout
			movi @a1, F_7_99
			movi @a2, F_8_01
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = mout
				invoke em.free
				r0 = 75
				goto ec_done
			end
			a0 = mout
			invoke em.free

			// ---- 7d. Box-inside-box CUT: Box 4x4x4 CUT Box 2x2x2 -> vol 56.0 ----
			a0 = ma
			movi @a1, F_4_0
			movi @a2, F_4_0
			movi @a3, F_4_0
			invoke em.make_box
			a0 = mb
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_2_0
			invoke em.make_box
			a0 = ma
			a1 = mb
			a2 = 1 // CUT
			a3 = mout
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 76
				goto ec_done
			end
			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free
			a0 = mout
			movi @a1, F_55_5
			movi @a2, F_56_5
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = mout
				invoke em.free
				r0 = 77
				goto ec_done
			end
			a0 = mout
			invoke em.free

			// ---- 7e. Disjoint UNION / CUT / INTERSECT ----
			a0 = ma
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_2_0
			invoke em.make_box
			a0 = mb
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_2_0
			invoke em.make_box
			a0 = mb
			movi @a1, F_10_0
			movi @a2, F_0_0
			movi @a3, F_0_0
			invoke em.move

			// Disjoint UNION -> vol 16.0
			a0 = ma
			a1 = mb
			a2 = 0
			a3 = mout
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				r0 = 78
				goto ec_free_ab
			end
			a0 = mout
			movi @a1, F_15_99
			movi @a2, F_16_01
			invoke check_wt_vol_range
			tmp_rc = r0
			a0 = mout
			invoke em.free
			if tmp_rc == 0 then
				r0 = 79
				goto ec_free_ab
			end

			// Disjoint CUT -> vol 8.0
			a0 = ma
			a1 = mb
			a2 = 1
			a3 = mout
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				r0 = 80
				goto ec_free_ab
			end
			a0 = mout
			movi @a1, F_7_99
			movi @a2, F_8_01
			invoke check_wt_vol_range
			tmp_rc = r0
			a0 = mout
			invoke em.free
			if tmp_rc == 0 then
				r0 = 81
				goto ec_free_ab
			end

			// Disjoint INTERSECT -> 0 tris
			a0 = ma
			a1 = mb
			a2 = 2
			a3 = mout
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				r0 = 82
				goto ec_free_ab
			end
			tmp_rc = mem32[mout + abi0.EditMesh.tri_count]
			a0 = mout
			invoke em.free
			if tmp_rc ~= 0 then
				r0 = 83
				goto ec_free_ab
			end

			r0 = 0
		ec_free_ab:
			tmp_rc = r0
			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free
			r0 = tmp_rc
		ec_done:
		end
		ret
	end

// ============================================================================
// Test 8: Input validation / guard regressions
// ============================================================================
align 4
test_guards:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let peg @ abi.s0, out @ abi.s1, rc @ abi.s2, vp @ abi.s3
			addr @peg, g_mesh_b
			addr @out, g_mesh_c

			a0 = peg
			movi @a1, F_1_0
			movi @a2, F_2_0
			a3 = 24
			invoke em.make_cylinder
			if r0 ~= 0 then
				r0 = 90
				goto guards_done
			end

			// count == 0 / count == 1 -> safe FALLBACK (1)
			a0 = peg
			addr @a1, c_overlap_offs
			a2 = 0
			a3 = out
			invoke csgf.merge_disjoint_instances
			if r0 ~= 1 then
				r0 = 91
				goto guards_done
			end
			a0 = peg
			addr @a1, c_overlap_offs
			a2 = 1
			a3 = out
			invoke csgf.merge_disjoint_instances
			if r0 ~= 1 then
				r0 = 92
				goto guards_done
			end

			// huge count overflow -> OOM (-1) before touching offsets
			a0 = peg
			addr @a1, c_overlap_offs
			movi @a2, 0xFFFFFFFF
			a3 = out
			invoke csgf.merge_disjoint_instances
			movi @t0, -1
			if r0 ~= t0 then
				r0 = 93
				goto guards_done
			end

			// NaN offset -> INVAL (-2)
			a0 = peg
			addr @a1, c_nan_offs
			a2 = 2
			a3 = out
			invoke csgf.merge_disjoint_instances
			movi @t0, -2
			if r0 ~= t0 then
				r0 = 94
				goto guards_done
			end

			// NaN vertex mesh -> INVAL (-2) for boolean & T-junction repair
			addr @a0, g_mesh_a
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_2_0
			invoke em.make_box
			addr @vp, g_mesh_a
			vp = mem64[vp + abi0.EditMesh.verts_x]
			movi @t0, F_QNAN
			mem64[vp] = t0

			addr @a0, g_mesh_a
			a1 = peg
			a2 = 0
			a3 = out
			invoke csgf.fast_boolean
			movi @t0, -2
			if r0 ~= t0 then
				r0 = 95
				goto guards_free
			end
			addr @a0, g_mesh_a
			invoke csgf.fast_repair_tjunctions
			movi @t0, -2
			if r0 ~= t0 then
				r0 = 96
				goto guards_free
			end
			addr @a0, g_mesh_a
			invoke em.free

			// Out-of-range triangle index -> INVAL (-2)
			addr @a0, g_mesh_a
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_2_0
			invoke em.make_box
			addr @vp, g_mesh_a
			vp = mem64[vp + abi0.EditMesh.tris_i0]
			movi @t0, 99
			mem32[vp] = t0
			addr @a0, g_mesh_a
			a1 = peg
			a2 = 0
			a3 = out
			invoke csgf.fast_boolean
			movi @t0, -2
			if r0 ~= t0 then
				rc = 97
				addr @a0, g_mesh_a
				invoke em.free
				a0 = peg
				invoke em.free
				r0 = rc
				goto guards_done
			end
			addr @a0, g_mesh_a
			invoke em.free
			a0 = peg
			invoke em.free
			r0 = 0
			goto guards_done
		guards_free:
			rc = r0
			addr @a0, g_mesh_a
			invoke em.free
			a0 = peg
			invoke em.free
			r0 = rc
		guards_done:
		end
		ret
	end

// ============================================================================
// Benchmarks matching bench_arena.py J1..J5 (seg:48 / exact dimensions)
// ============================================================================
align 4
test_bench_J1:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let cur @ abi.s0, tool @ abi.s1, nxt @ abi.s2, t_start @ abi.s3, batch @ abi.s4
			addr @cur, g_mesh_a
			addr @tool, g_mesh_b
			addr @nxt, g_mesh_c
			addr @batch, g_mesh_d

			invoke epl.clock_monotonic_ns
			t_start = r0

			a0 = cur
			movi @a1, F_4_0
			movi @a2, F_2_0
			movi @a3, F_0_4
			invoke em.make_box

			a0 = tool
			movi @a1, F_0_5
			movi @a2, F_0_6
			a3 = 48
			invoke em.make_cylinder
			a0 = cur
			a1 = tool
			a2 = 1
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				addr @a0, g_mesh_a
				invoke em.free
				addr @a0, g_mesh_b
				invoke em.free
				r0 = 100
				goto bj1_done
			end
			addr @a0, g_mesh_a
			invoke em.free
			addr @a0, g_mesh_b
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			a0 = tool
			movi @a1, F_0_25
			movi @a2, F_0_6
			a3 = 32
			invoke em.make_cylinder
			a0 = tool
			addr @a1, c_b1_bolt_offs
			a2 = 4
			a3 = batch
			invoke csgf.merge_disjoint_instances
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 101
				goto bj1_done
			end
			a0 = tool
			invoke em.free
			a0 = cur
			a1 = batch
			a2 = 1
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = batch
				invoke em.free
				r0 = 102
				goto bj1_done
			end
			a0 = cur
			invoke em.free
			a0 = batch
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_bj1
			a2 = mem32[cur + abi0.EditMesh.tri_count]
			invoke _print_bench

			a0 = cur
			movi @a1, F_2_50
			movi @a2, F_2_65
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = cur
				invoke em.free
				r0 = 103
				goto bj1_done
			end
			a0 = cur
			invoke em.free
			r0 = 0
		bj1_done:
		end
		ret
	end

align 4
test_bench_J2:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let cur @ abi.s0, tool @ abi.s1, nxt @ abi.s2, t_start @ abi.s3
			addr @cur, g_mesh_a
			addr @tool, g_mesh_b
			addr @nxt, g_mesh_c

			invoke epl.clock_monotonic_ns
			t_start = r0

			a0 = cur
			movi @a1, F_2_0
			movi @a2, F_1_0
			movi @a3, F_0_4
			invoke em.make_box
			a0 = cur
			movi @a1, F_0_0
			movi @a2, F_0_0
			movi @a3, F_NEG_0_8
			invoke em.move

			a0 = tool
			movi @a1, F_0_4
			movi @a2, F_1_0
			movi @a3, F_2_0
			invoke em.make_box
			a0 = tool
			movi @a1, F_NEG_0_8
			movi @a2, F_0_0
			movi @a3, F_0_0
			invoke em.move

			a0 = cur
			a1 = tool
			a2 = 0
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 110
				goto bj2_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			a0 = tool
			movi @a1, F_0_25
			movi @a2, F_0_6
			a3 = 48
			invoke em.make_cylinder
			a0 = tool
			movi @a1, F_0_4
			movi @a2, F_0_0
			movi @a3, F_NEG_0_8
			invoke em.move
			a0 = cur
			a1 = tool
			a2 = 1
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 111
				goto bj2_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			a0 = tool
			movi @a1, F_0_25
			movi @a2, F_0_6
			a3 = 48
			invoke em.make_cylinder
			a0 = tool
			movi @a1, F_0_0
			movi @a2, F_90_0
			movi @a3, F_0_0
			invoke em.rotate_xyz
			a0 = tool
			movi @a1, F_NEG_0_8
			movi @a2, F_0_0
			movi @a3, F_0_4
			invoke em.move
			a0 = cur
			a1 = tool
			a2 = 1
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 112
				goto bj2_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_bj2
			a2 = mem32[cur + abi0.EditMesh.tri_count]
			invoke _print_bench

			a0 = cur
			movi @a1, F_1_25
			movi @a2, F_1_32
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = cur
				invoke em.free
				r0 = 113
				goto bj2_done
			end
			a0 = cur
			invoke em.free
			r0 = 0
		bj2_done:
		end
		ret
	end

align 4
test_bench_J3:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let ma @ abi.s0, mb @ abi.s1, mout @ abi.s2, t_start @ abi.s3
			addr @ma, g_mesh_a
			addr @mb, g_mesh_b
			addr @mout, g_mesh_c

			invoke epl.clock_monotonic_ns
			t_start = r0

			a0 = ma
			movi @a1, F_0_5
			movi @a2, F_2_0
			a3 = 48
			invoke em.make_cylinder
			a0 = ma
			movi @a1, F_0_0
			movi @a2, F_90_0
			movi @a3, F_0_0
			invoke em.rotate_xyz

			a0 = mb
			movi @a1, F_0_5
			movi @a2, F_2_0
			a3 = 48
			invoke em.make_cylinder
			a0 = mb
			movi @a1, F_90_0
			movi @a2, F_0_0
			movi @a3, F_0_0
			invoke em.rotate_xyz

			a0 = ma
			a1 = mb
			a2 = 2
			a3 = mout
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 120
				goto bj3_done
			end

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_bj3
			a2 = mem32[mout + abi0.EditMesh.tri_count]
			invoke _print_bench

			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free

			a0 = mout
			movi @a1, F_0_64
			movi @a2, F_0_70
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = mout
				invoke em.free
				r0 = 121
				goto bj3_done
			end
			a0 = mout
			invoke em.free
			r0 = 0
		bj3_done:
		end
		ret
	end

align 4
test_bench_J4:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let cur @ abi.s0, tool @ abi.s1, nxt @ abi.s2, t_start @ abi.s3
			addr @cur, g_mesh_a
			addr @tool, g_mesh_b
			addr @nxt, g_mesh_c

			invoke epl.clock_monotonic_ns
			t_start = r0

			a0 = cur
			movi @a1, F_0_5
			movi @a2, F_2_0
			a3 = 48
			invoke em.make_cylinder
			a0 = cur
			movi @a1, F_0_0
			movi @a2, F_90_0
			movi @a3, F_0_0
			invoke em.rotate_xyz
			a0 = cur
			movi @a1, F_NEG_1_0
			movi @a2, F_0_0
			movi @a3, F_0_0
			invoke em.move

			a0 = tool
			movi @a1, F_0_5
			movi @a2, F_2_0
			a3 = 48
			invoke em.make_cylinder
			a0 = tool
			movi @a1, F_90_0
			movi @a2, F_0_0
			movi @a3, F_0_0
			invoke em.rotate_xyz
			a0 = tool
			movi @a1, F_0_0
			movi @a2, F_1_0
			movi @a3, F_0_0
			invoke em.move

			a0 = cur
			a1 = tool
			a2 = 0
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 130
				goto bj4_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			a0 = tool
			movi @a1, F_0_5
			a2 = 48
			a3 = 24
			invoke em.make_sphere
			a0 = cur
			a1 = tool
			a2 = 0
			a3 = nxt
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = cur
				invoke em.free
				a0 = tool
				invoke em.free
				r0 = 131
				goto bj4_done
			end
			a0 = cur
			invoke em.free
			a0 = tool
			invoke em.free
			t0 = cur
			cur = nxt
			nxt = t0

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_bj4
			a2 = mem32[cur + abi0.EditMesh.tri_count]
			invoke _print_bench

			a0 = cur
			movi @a1, F_3_0
			movi @a2, F_3_2
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = cur
				invoke em.free
				r0 = 132
				goto bj4_done
			end
			a0 = cur
			invoke em.free
			r0 = 0
		bj4_done:
		end
		ret
	end

align 4
test_bench_J5:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let plate @ abi.s0, peg @ abi.s1, batch @ abi.s2, out @ abi.s3, t_start @ abi.s4
			addr @plate, g_mesh_a
			addr @peg, g_mesh_b
			addr @batch, g_mesh_c
			addr @out, g_mesh_d

			invoke epl.clock_monotonic_ns
			t_start = r0
			a0 = plate
			movi @a1, F_3_0
			movi @a2, F_2_0
			movi @a3, F_0_2
			invoke em.make_box

			a0 = peg
			movi @a1, F_0_08
			movi @a2, F_0_4
			a3 = 16
			invoke em.make_cylinder

			a0 = peg
			addr @a1, c_b5_peg_offs
			a2 = 14
			a3 = batch
			invoke csgf.merge_disjoint_instances
			if r0 ~= 0 then
				a0 = plate
				invoke em.free
				a0 = peg
				invoke em.free
				r0 = 140
				goto bj5_done
			end

			a0 = plate
			a1 = batch
			a2 = 1
			a3 = out
			invoke csgf.fast_boolean
			if r0 ~= 0 then
				a0 = plate
				invoke em.free
				a0 = peg
				invoke em.free
				a0 = batch
				invoke em.free
				r0 = 141
				goto bj5_done
			end

			invoke epl.clock_monotonic_ns
			r0 -= t_start
			a1 = r0
			addr @a0, s_bj5
			a2 = mem32[out + abi0.EditMesh.tri_count]
			invoke _print_bench

			a0 = plate
			invoke em.free
			a0 = peg
			invoke em.free
			a0 = batch
			invoke em.free

			a0 = out
			movi @a1, F_1_13
			movi @a2, F_1_16
			invoke check_wt_vol_range
			if r0 == 0 then
				a0 = out
				invoke em.free
				r0 = 142
				goto bj5_done
			end
			a0 = out
			invoke em.free
			r0 = 0
		bj5_done:
		end
		ret
	end

// ============================================================================
// Main Runner
// ============================================================================
align 4
run_tests:
	do
		let a0 @ abi.arg0
		let r0 @ abi.ret0

		frame save abi.lr, align 16
			invoke test_tjunction_repair
			if r0 ~= 0 then
				goto fail
			end

			invoke test_J1_flange_plate
			if r0 ~= 0 then
				goto fail
			end

			invoke test_J2_l_bracket
			if r0 ~= 0 then
				goto fail
			end

			invoke test_J3_steinmetz
			if r0 ~= 0 then
				goto fail
			end

			invoke test_J4_pipe_elbow
			if r0 ~= 0 then
				goto fail
			end

			invoke test_J5_pegboard
			if r0 ~= 0 then
				goto fail
			end

			invoke test_edge_cases
			if r0 ~= 0 then
				goto fail
			end

			invoke test_guards
			if r0 ~= 0 then
				goto fail
			end

			invoke test_bench_J1
			if r0 ~= 0 then
				goto fail
			end

			invoke test_bench_J2
			if r0 ~= 0 then
				goto fail
			end

			invoke test_bench_J3
			if r0 ~= 0 then
				goto fail
			end

			invoke test_bench_J4
			if r0 ~= 0 then
				goto fail
			end

			invoke test_bench_J5
			if r0 ~= 0 then
				goto fail
			end

			addr @a0, s_pass
			invoke _print_z
			r0 = 0
		fail:
		end
		ret
	end

emit mem.text
emit strings.text
emit fmt.text
emit mops.text
emit fb.text
emit m3d.text
emit noise.text
emit blake3.text
emit linux.text
emit vm.text
emit epl.text
emit fm.text
emit em.text
emit cad_ops.text
emit csgf.text

align 0x1000
rx_end:

ro_start:
	align 8

// Cube [0,1]^3 with midpoint vertex 8 at (0.5, 0.0, 1.0)
c_tj_verts:
	qword F_0_0, F_0_0, F_0_0 // 0
	qword F_1_0, F_0_0, F_0_0 // 1
	qword F_1_0, F_1_0, F_0_0 // 2
	qword F_0_0, F_1_0, F_0_0 // 3
	qword F_0_0, F_0_0, F_1_0 // 4
	qword F_1_0, F_0_0, F_1_0 // 5
	qword F_1_0, F_1_0, F_1_0 // 6
	qword F_0_0, F_1_0, F_1_0 // 7
	qword F_0_5, F_0_0, F_1_0 // 8 (T-junction midpoint on edge 4-5)

c_tj_tris:
	// Bottom (z=0): outward -Z
	dword 0, 3, 2
	dword 0, 2, 1
	// Top (z=1): outward +Z, split using vertex 8 -> edges (4,8) and (8,5)
	dword 4, 8, 7
	dword 8, 5, 6
	dword 8, 6, 7
	// Front (y=0): outward -Y, uses unsplit edge (5,4) -> T-junction at 8!
	dword 0, 1, 5
	dword 0, 5, 4
	// Back (y=1): outward +Y
	dword 2, 3, 7
	dword 2, 7, 6
	// Left (x=0): outward -X
	dword 3, 0, 4
	dword 3, 4, 7
	// Right (x=1): outward +X
	dword 1, 2, 6
	dword 1, 6, 5

// 4 disjoint bolt-circle offsets for J1_flange_plate
c_j1_bolt_offs:
	qword F_3_2,     F_0_0,     F_0_0
	qword F_NEG_3_2, F_0_0,     F_0_0
	qword F_0_0,     F_3_2,     F_0_0
	qword F_0_0,     F_NEG_3_2, F_0_0

// 14 disjoint pegboard offsets (7x2 grid)
c_peg_offs:
	qword F_NEG_7_5, F_NEG_2_0, F_0_0
	qword F_NEG_5_0, F_NEG_2_0, F_0_0
	qword F_NEG_2_5, F_NEG_2_0, F_0_0
	qword F_0_0,     F_NEG_2_0, F_0_0
	qword F_2_5,     F_NEG_2_0, F_0_0
	qword F_5_0,     F_NEG_2_0, F_0_0
	qword F_7_5,     F_NEG_2_0, F_0_0
	qword F_NEG_7_5, F_2_0,     F_0_0
	qword F_NEG_5_0, F_2_0,     F_0_0
	qword F_NEG_2_5, F_2_0,     F_0_0
	qword F_0_0,     F_2_0,     F_0_0
	qword F_2_5,     F_2_0,     F_0_0
	qword F_5_0,     F_2_0,     F_0_0
	qword F_7_5,     F_2_0,     F_0_0

// Overlapping offsets for negative test of merge_disjoint_instances
c_overlap_offs:
	qword F_0_0, F_0_0, F_0_0
	qword F_0_4, F_0_0, F_0_0

// NaN offsets for guard regression test
c_nan_offs:
	qword F_QNAN, F_0_0, F_0_0
	qword F_0_0, F_0_0, F_0_0

// J1 bench (box 4x2x0.4) 4 bolt-hole offsets
c_b1_bolt_offs:
	qword F_1_4,     F_0_5,     F_0_0
	qword F_NEG_1_4, F_0_5,     F_0_0
	qword F_1_4,     F_NEG_0_5, F_0_0
	qword F_NEG_1_4, F_NEG_0_5, F_0_0

// J5 bench (box 3x2x0.2) 14 pegboard offsets (7x2 grid)
c_b5_peg_offs:
	qword F_NEG_1_2, F_NEG_0_7, F_0_0
	qword F_NEG_0_8, F_NEG_0_7, F_0_0
	qword F_NEG_0_4, F_NEG_0_7, F_0_0
	qword F_0_0,     F_NEG_0_7, F_0_0
	qword F_0_4,     F_NEG_0_7, F_0_0
	qword F_0_8,     F_NEG_0_7, F_0_0
	qword F_1_2,     F_NEG_0_7, F_0_0
	qword F_NEG_1_2, F_0_7,     F_0_0
	qword F_NEG_0_8, F_0_7,     F_0_0
	qword F_NEG_0_4, F_0_7,     F_0_0
	qword F_0_0,     F_0_7,     F_0_0
	qword F_0_4,     F_0_7,     F_0_0
	qword F_0_8,     F_0_7,     F_0_0
	qword F_1_2,     F_0_7,     F_0_0

s_j1:      byte "J1_flange_plate:     ", 0
s_j2:      byte "J2_l_bracket:        ", 0
s_j3:      byte "J3_steinmetz_cyls:   ", 0
s_j4:      byte "J4_pipe_elbow:       ", 0
s_j5:      byte "J5_pegboard_14holes: ", 0
s_bj1:     byte "J1_48_flange_plate:  ", 0
s_bj2:     byte "J2_48_l_bracket:     ", 0
s_bj3:     byte "J3_48_steinmetz:     ", 0
s_bj4:     byte "J4_48_pipe_elbow:    ", 0
s_bj5:     byte "J5_16_pegboard_14h:  ", 0
s_dot:     byte ".", 0
s_zero:    byte "0", 0
s_ms_tris: byte " ms (tris=", 0
s_wt_nl:   byte ", WT=ok, NM=0, B=0)\n", 0
s_pass:    byte "PASS: test_csg_fast (P2 spatial-grid CSG + O(T+V) T-junction + disjoint batcher: all J1..J5, J9, J10, coplanar, hollow, disjoint WT=ok)\n", 0

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_mesh_a: reserve abi0.EditMesh, align=8
g_mesh_b: reserve abi0.EditMesh, align=8
g_mesh_c: reserve abi0.EditMesh, align=8
g_mesh_d: reserve abi0.EditMesh, align=8
mem_end:
end
