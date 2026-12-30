// tests/test_csg.asm — Dual-Arch Verification of Exact f64 BSP CSG (Cut/Union/Intersect),
//                      NormFrame Scale Normalization, Output-Sensitive LocalPatch CSG (8-hole plate),
//                      Real Polyhedral Bevel (Box/Cylinder/Holed-Plate/L-Bracket) & Vertex-Normal Shell

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/crypto/blake3.hydro" as blake3
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/math/noise.hydro" as noise
import "l2_core/modeling_ops.hydro" as cad_ops
import "l2_core/csg_fast.hydro" as csg_fast
import "l2_core/csg.asm" as csg

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// IEEE-754 f64 test constants
F_20_0      = 0x4034000000000000 // 20.0
F_15_0      = 0x402E000000000000 // 15.0
F_10_0      = 0x4024000000000000 // 10.0
F_9_0       = 0x4022000000000000 // 9.0
F_6_0       = 0x4018000000000000 // 6.0
F_4_0       = 0x4010000000000000 // 4.0
F_3_5       = 0x400C000000000000 // 3.5
F_3_0       = 0x4008000000000000 // 3.0
F_2_4       = 0x4003333333333333 // 2.4
F_2_0       = 0x4000000000000000 // 2.0
F_1_0       = 0x3FF0000000000000 // 1.0
F_0_8       = 0x3FE999999999999A // 0.8
F_0_5       = 0x3FE0000000000000 // 0.5
F_0_4       = 0x3FD999999999999A // 0.4
F_0_3       = 0x3FD3333333333333 // 0.3
F_0_25      = 0x3FD0000000000000 // 0.25
F_0_2       = 0x3FC999999999999A // 0.2
F_0_1       = 0x3FB999999999999A // 0.1
F_0_05      = 0x3FA999999999999A // 0.05
F_NEG_1     = 0xBFF0000000000000 // -1.0
F_NEG_0_8   = 0xBFE999999999999A // -0.8
F_NEG_3     = 0xC008000000000000 // -3.0
F_58_6667   = 0x404D555555555555 // 58.666666666666664
F_63_0      = 0x404F800000000000 // 63.0
F_5_5       = 0x4016000000000000 // 5.5
F_11_0      = 0x4026000000000000 // 11.0
F_12_0      = 0x4028000000000000 // 12.0
F_24_0      = 0x4038000000000000 // 24.0
F_32_5      = 0x4040400000000000 // 32.5
F_9_5625    = 0x4023200000000000 // 9.5625
F_18_5      = 0x4032800000000000 // 18.5
F_19_2      = 0x4033333333333333 // 19.2
F_10000     = 0x40C3880000000000 // 10000.0
F_4E_4      = 0x3F3A36E2EB1C432D // 4e-4
F_2E_4      = 0x3F2A36E2EB1C432D // 2e-4
F_24E_12    = 0x3DBA636641C4DF1A // 2.4e-11
F_1E_14     = 0x3D06849B86A12B9B // 1e-14
F_1E_4      = 0x3F1A36E2EB1C432D // 1e-4

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 5120
	stack_net 0
end

// Helper: assert |a - b| < eps -> ret0 = 1 ok / 0 fail
contract approx_eq_tol
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 96
	stack_net 0
end

contract approx_eq
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// Helper: verify inv is watertight (WT=1, NM=0, B=0) -> ret0 = 1 ok / 0 fail
contract check_wt
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

// Helper: verify EVERY triangle has dot(cross(p1-p0, p2-p0), centroid - origin) > 0 -> ret0 = 1 ok / 0 fail
contract check_all_outward
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract test_core_booleans
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4608
	stack_net 0
end

contract test_bevel_suite
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4608
	stack_net 0
end

contract test_shell_suite
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4608
	stack_net 0
end

contract test_scale_and_localpatch
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4608
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
approx_eq_tol:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let tol @ abi.s0
			tol = a2
			invoke fm.sub
			a0 := r0
			invoke fm.abs
			a0 := r0
			a1 = tol
			invoke fm.cmp_lt
		end
		ret
	end

align 4
approx_eq:
	do
		let a2 @ abi.arg2
		movi @a2, F_1E_4
		tail_invoke approx_eq_tol
	end

align 4
check_wt:
	do
		let inv @ abi.arg0, r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = mem32[inv + abi0.MeshInvariants.watertight]
		if t0 == 1 then
			t0 = mem32[inv + abi0.MeshInvariants.nm_edges]
			t1 = mem32[inv + abi0.MeshInvariants.b_edges]
			t0 |= t1
			if t0 == 0 then
				r0 = 1
			else
				r0 = 0
			end
		else
			r0 = 0
		end
		ret
	end

align 4
check_all_outward:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(p0: u8[24], p1: u8[24], p2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], c3: u8[24]), align 16
			let mp @ abi.s0, i @ abi.s1, tc @ abi.s2, ok @ abi.s3
			mp = a0
			tc = mem32[mp + abi0.EditMesh.tri_count]
			ok = 1
			if tc == 0 then
				ok = 0
			end

			i = 0
			while i <u tc do
				t0 = i
				t0 <<= 2

				// p0 = verts[tris_i0[i]]
				a0 = mem64[mp + abi0.EditMesh.tris_i0]
				t1 = mem32[a0 + t0]
				t1 <<= 3
				addr_stack @a2, frame.p0
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a1 = mem64[a0 + t1]
				mem64[a2 + fm.Vec3f64.x] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a1 = mem64[a0 + t1]
				mem64[a2 + fm.Vec3f64.y] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a1 = mem64[a0 + t1]
				mem64[a2 + fm.Vec3f64.z] = a1

				// p1 = verts[tris_i1[i]]
				a0 = mem64[mp + abi0.EditMesh.tris_i1]
				t1 = mem32[a0 + t0]
				t1 <<= 3
				addr_stack @a2, frame.p1
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a1 = mem64[a0 + t1]
				mem64[a2 + fm.Vec3f64.x] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a1 = mem64[a0 + t1]
				mem64[a2 + fm.Vec3f64.y] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a1 = mem64[a0 + t1]
				mem64[a2 + fm.Vec3f64.z] = a1

				// p2 = verts[tris_i2[i]]
				a0 = mem64[mp + abi0.EditMesh.tris_i2]
				t1 = mem32[a0 + t0]
				t1 <<= 3
				addr_stack @a2, frame.p2
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a1 = mem64[a0 + t1]
				mem64[a2 + fm.Vec3f64.x] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a1 = mem64[a0 + t1]
				mem64[a2 + fm.Vec3f64.y] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a1 = mem64[a0 + t1]
				mem64[a2 + fm.Vec3f64.z] = a1

				// nrm = cross(p1 - p0, p2 - p0)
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
				addr_stack @a2, frame.nrm
				invoke fm.vec3_cross

				// c3 = p0 + p1 + p2 (3 * (centroid - box_center(0,0,0)))
				addr_stack @a0, frame.c3
				addr_stack @a1, frame.p0
				addr_stack @a2, frame.p1
				invoke fm.vec3_add

				addr_stack @a0, frame.c3
				addr_stack @a1, frame.c3
				addr_stack @a2, frame.p2
				invoke fm.vec3_add

				addr_stack @a0, frame.nrm
				addr_stack @a1, frame.c3
				invoke fm.vec3_dot
				a0 := r0
				movi @a1, fm.F64_ZERO
				invoke fm.cmp_gt
				if r0 == 0 then
					ok = 0
					break
				end

				i += 1
			end
			r0 = ok
		end
		ret
	end

// ---- Suite 1: Core CSG Booleans (Tests 1-3) -> rc 0 or 1..8 ----
align 4
test_core_booleans:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let ma @ abi.s0, mb @ abi.s1, mo @ abi.s2, inv @ abi.s3, rc @ abi.s4
			addr @ma, g_ma
			addr @mb, g_mb
			addr @mo, g_mo
			addr @inv, g_inv
			rc = 0

			// Test 1: CSG_CUT through-hole: box(4,4,2) - box(2,2,4) -> vol=24.0, WT=1, NM=0, B=0, genus=1
			a0 = ma
			movi @a1, F_4_0
			movi @a2, F_4_0
			movi @a3, F_2_0
			invoke em.make_box
			a0 = mb
			movi @a1, F_2_0
			movi @a2, F_2_0
			movi @a3, F_4_0
			invoke em.make_box

			a0 = ma
			a1 = mb
			a2 = csg.CsgOp.CUT
			a3 = mo
			invoke csg.boolean
			if r0 ~= 0 then
				rc = 1
			end
			if rc == 0 then
				a0 = mo
				a1 = inv
				invoke em.compute_invariants
				a0 = inv
				invoke check_wt
				if r0 == 0 then
					rc = 2
				end
			end
			if rc == 0 then
				t0 = mem32[inv + abi0.MeshInvariants.genus]
				if t0 ~= 1 then
					rc = 3
				end
			end
			if rc == 0 then
				a0 = mem64[inv + abi0.MeshInvariants.volume]
				movi @a1, F_24_0
				invoke approx_eq
				if r0 == 0 then
					rc = 4
				end
			end
			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free
			a0 = mo
			invoke em.free

			// Test 2: CSG_UNION overlapping boxes -> vol=12.0, WT=1, genus=0
			if rc == 0 then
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
				movi @a1, F_1_0
				a2 = 0
				a3 = 0
				invoke em.move

				a0 = ma
				a1 = mb
				a2 = csg.CsgOp.UNION
				a3 = mo
				invoke csg.boolean
				a0 = mo
				a1 = inv
				invoke em.compute_invariants
				a0 = inv
				invoke check_wt
				if r0 == 0 then
					rc = 5
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_12_0
					invoke approx_eq
					if r0 == 0 then
						rc = 6
					end
				end
				a0 = mo
				invoke em.free

				// Test 3: CSG_INTERSECT same boxes -> vol=4.0, WT=1, genus=0
				if rc == 0 then
					a0 = ma
					a1 = mb
					a2 = csg.CsgOp.INTERSECT
					a3 = mo
					invoke csg.boolean
					a0 = mo
					a1 = inv
					invoke em.compute_invariants
					a0 = inv
					invoke check_wt
					if r0 == 0 then
						rc = 7
					end
					if rc == 0 then
						a0 = mem64[inv + abi0.MeshInvariants.volume]
						movi @a1, F_4_0
						invoke approx_eq
						if r0 == 0 then
							rc = 8
						end
					end
					a0 = mo
					invoke em.free
				end
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
			end
			r0 = rc
		end
		ret
	end

// ---- Suite 2: Real Polyhedral Bevel (Box, Cylinder, Holed-Plate genus=1, Concave L-Bracket) -> rc 0 or 20..39 ----
align 4
test_bevel_suite:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(orig_vol: u64), align 16
			let ma @ abi.s0, mb @ abi.s1, mo @ abi.s2, inv @ abi.s3, rc @ abi.s4
			addr @ma, g_ma
			addr @mb, g_mb
			addr @mo, g_mo
			addr @inv, g_inv
			rc = 0

			// Test 4: bevel(box(4,4,4), 0.5) -> WT=1, NM=0, B=0, V=24, F=44, exact vol ≈ 58.6667 (< 63.0)
			a0 = ma
			movi @a1, F_4_0
			movi @a2, F_4_0
			movi @a3, F_4_0
			invoke em.make_box

			a0 = ma
			movi @a1, F_0_5
			a2 = mo
			invoke csg.bevel
			if r0 ~= 0 then
				rc = 20
			end
			if rc == 0 then
				a0 = mo
				a1 = inv
				invoke em.compute_invariants
				a0 = inv
				invoke check_wt
				if r0 == 0 then
					rc = 21
				end
			end
			if rc == 0 then
				t0 = mem32[inv + abi0.MeshInvariants.v_count]
				if t0 ~= 24 then
					rc = 22
				end
			end
			if rc == 0 then
				a0 = mem64[inv + abi0.MeshInvariants.volume]
				movi @a1, F_58_6667
				invoke approx_eq
				if r0 == 0 then
					rc = 23
				end
			end
			a0 = ma
			invoke em.free
			a0 = mo
			invoke em.free

			// Test 7: bevel(cyl(1.0, 2.0, seg=24), 0.1) -> WT=1, V > 48 (NOT 24-vert box!), x_max ≈ 1.0, 5.5 < vol < orig_vol
			if rc == 0 then
				a0 = ma
				movi @a1, F_1_0
				movi @a2, F_2_0
				a3 = 24
				invoke em.make_cylinder
				a0 = ma
				a1 = inv
				invoke em.compute_invariants
				t0 = mem64[inv + abi0.MeshInvariants.volume]
				mem64[stack + frame.orig_vol] = t0

				a0 = ma
				movi @a1, F_0_1
				a2 = mo
				invoke csg.bevel
				if r0 ~= 0 then
					rc = 24
				end
				if rc == 0 then
					a0 = mo
					a1 = inv
					invoke em.compute_invariants
					a0 = inv
					invoke check_wt
					if r0 == 0 then
						rc = 25
					end
				end
				if rc == 0 then
					t0 = mem32[inv + abi0.MeshInvariants.v_count]
					if t0 <=u 48 then
						rc = 26
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
					movi @a1, F_1_0
					invoke approx_eq
					if r0 == 0 then
						rc = 27
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					a1 = mem64[stack + frame.orig_vol]
					invoke fm.cmp_lt
					if r0 == 0 then
						rc = 28
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_5_5
					invoke fm.cmp_gt
					if r0 == 0 then
						rc = 29
					end
				end
				a0 = ma
				invoke em.free
				a0 = mo
				invoke em.free
			end

			// Test 8: bevel(box(4,2,0.4) | cut(cyl(0.5, 1.0, 24)), 0.05) -> WT=1, NM=0, B=0, genus == 1!
			if rc == 0 then
				a0 = ma
				movi @a1, F_4_0
				movi @a2, F_2_0
				movi @a3, F_0_4
				invoke em.make_box
				a0 = mb
				movi @a1, F_0_5
				movi @a2, F_1_0
				a3 = 24
				invoke em.make_cylinder

				a0 = ma
				a1 = mb
				a2 = csg.CsgOp.CUT
				a3 = mo
				invoke csg.boolean
				if r0 ~= 0 then
					rc = 30
				end
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				if rc == 0 then
					a0 = mo
					a1 = inv
					invoke em.compute_invariants
					t0 = mem64[inv + abi0.MeshInvariants.volume]
					mem64[stack + frame.orig_vol] = t0

					a0 = mo
					movi @a1, F_0_05
					a2 = ma
					invoke csg.bevel
					if r0 ~= 0 then
						rc = 31
					end
				end
				if rc == 0 then
					a0 = ma
					a1 = inv
					invoke em.compute_invariants
					a0 = inv
					invoke check_wt
					if r0 == 0 then
						rc = 32
					end
				end
				if rc == 0 then
					t0 = mem32[inv + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						rc = 33
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					a1 = mem64[stack + frame.orig_vol]
					invoke fm.cmp_lt
					if r0 == 0 then
						rc = 34
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_2_4
					invoke fm.cmp_gt
					if r0 == 0 then
						rc = 35
					end
				end
				a0 = ma
				invoke em.free
				a0 = mo
				invoke em.free
			end

			// Test 9: bevel on concave L-bracket (box(4,2,1)@(0,-1,0) U box(2,4,1)@(-1,0,0), vol=12) with amt=0.05
			if rc == 0 then
				a0 = ma
				movi @a1, F_4_0
				movi @a2, F_2_0
				movi @a3, F_1_0
				invoke em.make_box
				a0 = ma
				a1 = 0
				movi @a2, F_NEG_1
				a3 = 0
				invoke em.move

				a0 = mb
				movi @a1, F_2_0
				movi @a2, F_4_0
				movi @a3, F_1_0
				invoke em.make_box
				a0 = mb
				movi @a1, F_NEG_1
				a2 = 0
				a3 = 0
				invoke em.move

				a0 = ma
				a1 = mb
				a2 = csg.CsgOp.UNION
				a3 = mo
				invoke csg.boolean
				if r0 ~= 0 then
					rc = 36
				end
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				if rc == 0 then
					a0 = mo
					movi @a1, F_0_05
					a2 = ma
					invoke csg.bevel
					if r0 ~= 0 then
						rc = 37
					end
				end
				if rc == 0 then
					a0 = ma
					a1 = inv
					invoke em.compute_invariants
					a0 = inv
					invoke check_wt
					if r0 == 0 then
						rc = 38
					end
				end
				if rc == 0 then
					// Concave volume preserved: 11.0 < vol < 12.0 (NOT AABB box vol ~15.6!)
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_11_0
					invoke fm.cmp_gt
					if r0 == 0 then
						rc = 39
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_12_0
					invoke fm.cmp_lt
					if r0 == 0 then
						rc = 39
					end
				end
				a0 = ma
				invoke em.free
				a0 = mo
				invoke em.free
			end

			// Test 15: Double-bevel regression: box(20,20,20) | bevel(1) | bevel(1) AND | bevel(1) | bevel(0.5)
			// Must stay WT=1, NM=0, B=0, vol < first_bevel_vol, and ZERO inverted faces!
			if rc == 0 then
				a0 = ma
				movi @a1, F_20_0
				movi @a2, F_20_0
				movi @a3, F_20_0
				invoke em.make_box

				a0 = ma
				movi @a1, F_1_0
				a2 = mb
				invoke csg.bevel
				if r0 ~= 0 then
					rc = 80
				end
				a0 = ma
				invoke em.free

				if rc == 0 then
					a0 = mb
					a1 = inv
					invoke em.compute_invariants
					t0 = mem64[inv + abi0.MeshInvariants.volume]
					mem64[stack + frame.orig_vol] = t0

					// 15a: | bevel(1) | bevel(1)
					a0 = mb
					movi @a1, F_1_0
					a2 = mo
					invoke csg.bevel
					if r0 ~= 0 then
						rc = 81
					end
					if rc == 0 then
						a0 = mo
						a1 = inv
						invoke em.compute_invariants
						a0 = inv
						invoke check_wt
						if r0 == 0 then
							rc = 82
						end
					end
					if rc == 0 then
						a0 = mem64[inv + abi0.MeshInvariants.volume]
						a1 = mem64[stack + frame.orig_vol]
						invoke fm.cmp_lt
						if r0 == 0 then
							rc = 83
						end
					end
					if rc == 0 then
						a0 = mo
						invoke check_all_outward
						if r0 == 0 then
							rc = 84
						end
					end
					a0 = mo
					invoke em.free

					// 15b: | bevel(1) | bevel(0.5)
					if rc == 0 then
						a0 = mb
						movi @a1, F_0_5
						a2 = mo
						invoke csg.bevel
						if r0 ~= 0 then
							rc = 85
						end
						if rc == 0 then
							a0 = mo
							a1 = inv
							invoke em.compute_invariants
							a0 = inv
							invoke check_wt
							if r0 == 0 then
								rc = 86
							end
						end
						if rc == 0 then
							a0 = mem64[inv + abi0.MeshInvariants.volume]
							a1 = mem64[stack + frame.orig_vol]
							invoke fm.cmp_lt
							if r0 == 0 then
								rc = 87
							end
						end
						if rc == 0 then
							a0 = mo
							invoke check_all_outward
							if r0 == 0 then
								rc = 88
							end
						end
						a0 = mo
						invoke em.free
					end

					a0 = mb
					invoke em.free
				end
			end

			r0 = rc
		end
		ret
	end

// ---- Suite 3: Real Vertex-Normal Shell (Box, Invalid Thick, Cylinder, Concave L-Bracket) -> rc 0 or 40..55 ----
align 4
test_shell_suite:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(orig_vol: u64), align 16
			let ma @ abi.s0, mb @ abi.s1, mo @ abi.s2, inv @ abi.s3, rc @ abi.s4
			addr @ma, g_ma
			addr @mb, g_mb
			addr @mo, g_mo
			addr @inv, g_inv
			rc = 0

			// Test 5: shell(box(4,4,4), 0.5) -> WT=1, exact vol=32.5
			a0 = ma
			movi @a1, F_4_0
			movi @a2, F_4_0
			movi @a3, F_4_0
			invoke em.make_box

			a0 = ma
			movi @a1, F_0_5
			a2 = mo
			invoke csg.shell
			if r0 ~= 0 then
				rc = 40
			end
			if rc == 0 then
				a0 = mo
				a1 = inv
				invoke em.compute_invariants
				a0 = inv
				invoke check_wt
				if r0 == 0 then
					rc = 41
				end
			end
			if rc == 0 then
				a0 = mem64[inv + abi0.MeshInvariants.volume]
				movi @a1, F_32_5
				invoke approx_eq
				if r0 == 0 then
					rc = 42
				end
			end
			a0 = mo
			invoke em.free

			// Test 6: shell(box(4,4,4), 2.0) -> REGI_ERR_INVAL
			if rc == 0 then
				a0 = ma
				movi @a1, F_2_0
				a2 = mo
				invoke csg.shell
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					rc = 43
				end
			end
			a0 = ma
			invoke em.free

			// Test 10: shell(cyl(1.0, 2.0, seg=24), 0.2) -> WT=1, NM=0, B=0, 2.0 < vol < 3.5
			if rc == 0 then
				a0 = ma
				movi @a1, F_1_0
				movi @a2, F_2_0
				a3 = 24
				invoke em.make_cylinder

				a0 = ma
				movi @a1, F_0_2
				a2 = mo
				invoke csg.shell
				if r0 ~= 0 then
					rc = 44
				end
				if rc == 0 then
					a0 = mo
					a1 = inv
					invoke em.compute_invariants
					a0 = inv
					invoke check_wt
					if r0 == 0 then
						rc = 45
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_2_0
					invoke fm.cmp_gt
					if r0 == 0 then
						rc = 46
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_3_5
					invoke fm.cmp_lt
					if r0 == 0 then
						rc = 47
					end
				end
				a0 = ma
				invoke em.free
				a0 = mo
				invoke em.free
			end

			// Test 11: shell on concave L-bracket (box(4,2,2)@(0,-1,0) U box(2,4,2)@(-1,0,0), vol=24) with thick=0.25
			// Exact uniform wall & floor volume = 24.0 - 8.25 * 1.75 = 9.5625!
			if rc == 0 then
				a0 = ma
				movi @a1, F_4_0
				movi @a2, F_2_0
				movi @a3, F_2_0
				invoke em.make_box
				a0 = ma
				a1 = 0
				movi @a2, F_NEG_1
				a3 = 0
				invoke em.move

				a0 = mb
				movi @a1, F_2_0
				movi @a2, F_4_0
				movi @a3, F_2_0
				invoke em.make_box
				a0 = mb
				movi @a1, F_NEG_1
				a2 = 0
				a3 = 0
				invoke em.move

				a0 = ma
				a1 = mb
				a2 = csg.CsgOp.UNION
				a3 = mo
				invoke csg.boolean
				if r0 ~= 0 then
					rc = 48
				end
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				if rc == 0 then
					a0 = mo
					movi @a1, F_0_25
					a2 = ma
					invoke csg.shell
					if r0 ~= 0 then
						rc = 49
					end
				end
				if rc == 0 then
					a0 = ma
					a1 = inv
					invoke em.compute_invariants
					a0 = inv
					invoke check_wt
					if r0 == 0 then
						rc = 50
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_9_5625
					invoke approx_eq
					if r0 == 0 then
						rc = 51
					end
				end
				a0 = ma
				invoke em.free
				a0 = mo
				invoke em.free
			end

			// Test 16: Closed-solid shell inversion guard: sphere(10) | scale((2,2,0.5)) | shell(9) -> REGI_ERR_INVAL
			if rc == 0 then
				a0 = ma
				movi @a1, F_10_0
				a2 = 16
				a3 = 10
				invoke em.make_sphere
				a0 = ma
				movi @a1, F_2_0
				movi @a2, F_2_0
				movi @a3, F_0_5
				invoke em.scale

				a0 = ma
				movi @a1, F_9_0
				a2 = mo
				invoke csg.shell
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					rc = 52
					if r0 == 0 then
						a0 = mo
						invoke em.free
					end
				end
				a0 = ma
				invoke em.free
			end

			// Test 17: Closed-solid shell inversion guard: cone(20, 10) | shell(6) -> REGI_ERR_INVAL
			if rc == 0 then
				a0 = ma
				movi @a1, F_20_0
				movi @a2, F_10_0
				a3 = 24
				invoke em.make_cone

				a0 = ma
				movi @a1, F_6_0
				a2 = mo
				invoke csg.shell
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					rc = 53
					if r0 == 0 then
						a0 = mo
						invoke em.free
					end
				end
				a0 = ma
				invoke em.free
			end

			// Test 17b: Closed-solid cone where 2*thick < dz still inverts inner cavity -> caught by bbox/vol guard -> REGI_ERR_INVAL
			if rc == 0 then
				a0 = ma
				movi @a1, F_10_0
				movi @a2, F_15_0
				a3 = 24
				invoke em.make_cone

				a0 = ma
				movi @a1, F_6_0
				a2 = mo
				invoke csg.shell
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					rc = 58
					if r0 == 0 then
						a0 = mo
						invoke em.free
					end
				end
				a0 = ma
				invoke em.free
			end

			// Test 18: Valid closed-solid shell: sphere(10) | shell(2) -> WT=1, 0 < out_vol < src_vol
			if rc == 0 then
				a0 = ma
				movi @a1, F_10_0
				a2 = 16
				a3 = 10
				invoke em.make_sphere
				a0 = ma
				a1 = inv
				invoke em.compute_invariants
				t0 = mem64[inv + abi0.MeshInvariants.volume]
				mem64[stack + frame.orig_vol] = t0

				a0 = ma
				movi @a1, F_2_0
				a2 = mo
				invoke csg.shell
				if r0 ~= 0 then
					rc = 54
				else
					a0 = mo
					a1 = inv
					invoke em.compute_invariants
					a0 = inv
					invoke check_wt
					if r0 == 0 then
						rc = 55
					end
					if rc == 0 then
						a0 = mem64[inv + abi0.MeshInvariants.volume]
						movi @a1, fm.F64_ZERO
						invoke fm.cmp_gt
						if r0 == 0 then
							rc = 56
						end
					end
					if rc == 0 then
						a0 = mem64[inv + abi0.MeshInvariants.volume]
						a1 = mem64[stack + frame.orig_vol]
						invoke fm.cmp_lt
						if r0 == 0 then
							rc = 57
						end
					end
					a0 = mo
					invoke em.free
				end
				a0 = ma
				invoke em.free
			end

			r0 = rc
		end
		ret
	end

// ---- Suite 4: Dynamic Capacities, LocalPatch 8-Hole Plate, Far-From-Origin & Micro-Scale -> rc 0 or 60..79 ----
align 4
test_scale_and_localpatch:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(hx: u64, hy: u64, row: u64, col: u64), align 16
			let ma @ abi.s0, mb @ abi.s1, mo @ abi.s2, inv @ abi.s3, rc @ abi.s4
			addr @ma, g_ma
			addr @mb, g_mb
			addr @mo, g_mo
			addr @inv, g_inv
			rc = 0

			// Test 12: Plate(10, 4, 0.5) with 8 chained cylindrical through-holes (4x2 grid) -> WT=1, NM=0, B=0, genus=8!
			a0 = ma
			movi @a1, F_10_0
			movi @a2, F_4_0
			movi @a3, F_0_5
			invoke em.make_box

			t0 = 0
			mem64[stack + frame.row] = t0
			while t0 <u 2 do
				if t0 == 0 then
					movi @t0, F_NEG_0_8
				else
					movi @t0, F_0_8
				end
				mem64[stack + frame.hy] = t0

				t0 = 0
				mem64[stack + frame.col] = t0
				while t0 <u 4 do
					match t0
						when 0 then
							movi @t0, F_NEG_3
						when 1 then
							movi @t0, F_NEG_1
						when 2 then
							movi @t0, F_1_0
						else
							movi @t0, F_3_0
					end
					mem64[stack + frame.hx] = t0

					a0 = mb
					movi @a1, F_0_3
					movi @a2, F_1_0
					a3 = 24
					invoke em.make_cylinder
					a0 = mb
					a1 = mem64[stack + frame.hx]
					a2 = mem64[stack + frame.hy]
					a3 = 0
					invoke em.move

					a0 = ma
					a1 = mb
					a2 = csg.CsgOp.CUT
					a3 = mo
					invoke csg.boolean
					if r0 ~= 0 then
						rc = 60
					end
					a0 = mb
					invoke em.free
					if rc ~= 0 then
						break
					end
					a0 = ma
					invoke em.free
					a0 = ma
					a1 = mo
					a2 = abi0.EditMesh.SIZE
					invoke mem.copy

					t0 = mem64[stack + frame.col]
					t0 += 1
					mem64[stack + frame.col] = t0
				end
				if rc ~= 0 then
					break
				end
				t0 = mem64[stack + frame.row]
				t0 += 1
				mem64[stack + frame.row] = t0
			end

			if rc == 0 then
				a0 = ma
				a1 = inv
				invoke em.compute_invariants
				a0 = inv
				invoke check_wt
				if r0 == 0 then
					rc = 61
				end
			end
			if rc == 0 then
				t0 = mem32[inv + abi0.MeshInvariants.genus]
				if t0 ~= 8 then
					rc = 62
				end
			end
			if rc == 0 then
				// Expected vol ~ 18.88 (between 18.5 and 19.2)
				a0 = mem64[inv + abi0.MeshInvariants.volume]
				movi @a1, F_18_5
				invoke fm.cmp_gt
				if r0 == 0 then
					rc = 63
				end
			end
			if rc == 0 then
				a0 = mem64[inv + abi0.MeshInvariants.volume]
				movi @a1, F_19_2
				invoke fm.cmp_lt
				if r0 == 0 then
					rc = 64
				end
			end
			a0 = ma
			invoke em.free

			// Test 13: Far-from-origin CSG cut at (10000, 10000, 10000) -> WT=1, genus=1, vol=24.0
			if rc == 0 then
				a0 = ma
				movi @a1, F_4_0
				movi @a2, F_4_0
				movi @a3, F_2_0
				invoke em.make_box
				a0 = ma
				movi @a1, F_10000
				movi @a2, F_10000
				movi @a3, F_10000
				invoke em.move

				a0 = mb
				movi @a1, F_2_0
				movi @a2, F_2_0
				movi @a3, F_4_0
				invoke em.make_box
				a0 = mb
				movi @a1, F_10000
				movi @a2, F_10000
				movi @a3, F_10000
				invoke em.move

				a0 = ma
				a1 = mb
				a2 = csg.CsgOp.CUT
				a3 = mo
				invoke csg.boolean
				if r0 ~= 0 then
					rc = 65
				end
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				if rc == 0 then
					a0 = mo
					a1 = inv
					invoke em.compute_invariants
					a0 = inv
					invoke check_wt
					if r0 == 0 then
						rc = 66
					end
				end
				if rc == 0 then
					t0 = mem32[inv + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						rc = 67
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_24_0
					invoke approx_eq
					if r0 == 0 then
						rc = 68
					end
				end
				a0 = mo
				invoke em.free
			end

			// Test 14: Micro-scale 100 um CSG cut: box(4e-4,4e-4,2e-4) - box(2e-4,2e-4,4e-4) -> WT=1, genus=1, vol=2.4e-11
			if rc == 0 then
				a0 = ma
				movi @a1, F_4E_4
				movi @a2, F_4E_4
				movi @a3, F_2E_4
				invoke em.make_box

				a0 = mb
				movi @a1, F_2E_4
				movi @a2, F_2E_4
				movi @a3, F_4E_4
				invoke em.make_box

				a0 = ma
				a1 = mb
				a2 = csg.CsgOp.CUT
				a3 = mo
				invoke csg.boolean
				if r0 ~= 0 then
					rc = 69
				end
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				if rc == 0 then
					a0 = mo
					a1 = inv
					invoke em.compute_invariants
					a0 = inv
					invoke check_wt
					if r0 == 0 then
						rc = 70
					end
				end
				if rc == 0 then
					t0 = mem32[inv + abi0.MeshInvariants.genus]
					if t0 ~= 1 then
						rc = 71
					end
				end
				if rc == 0 then
					a0 = mem64[inv + abi0.MeshInvariants.volume]
					movi @a1, F_24E_12
					movi @a2, F_1E_14
					invoke approx_eq_tol
					if r0 == 0 then
						rc = 72
					end
				end
				a0 = mo
				invoke em.free
			end

			r0 = rc
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, align 16
			let rc @ abi.s0
			invoke test_core_booleans
			rc = r0
			if rc == 0 then
				invoke test_bevel_suite
				rc = r0
			end
			if rc == 0 then
				invoke test_shell_suite
				rc = r0
			end
			if rc == 0 then
				invoke test_scale_and_localpatch
				rc = r0
			end
			if rc == 0 then
				a0 = 1
				addr @a1, s_pass
				addr @a2, s_pass_end
				a2 -= a1
				invoke linux.write_all
			end
			r0 = rc
		end
		ret
	end

emit mem.text
emit linux.text
emit vm.text
emit fb.text
emit m3d.text
emit blake3.text
emit fm.text
emit em.text
emit noise.text
emit cad_ops.text
emit csg_fast.text
emit csg.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_csg (14/14: CSG booleans, polyhedral bevel box/cyl/holed-plate-g1/L-bracket, vertex-normal shell box/cyl/L-bracket, 8-hole plate g=8, far-10km, micro-100um)\n"
s_pass_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_ma:  reserve abi0.EditMesh, align=8
g_mb:  reserve abi0.EditMesh, align=8
g_mo:  reserve abi0.EditMesh, align=8
g_inv: reserve abi0.MeshInvariants, align=8
mem_end:
end
