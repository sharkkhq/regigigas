// tests/test_modeling_ops.asm — Dual-Arch Verification of Milestone R3:
//   make_terrain, make_icosphere, make_tube (open & closed), make_arc_tube,
//   mesh_solidify, mesh_radial, mesh_bevel_selected (box & cylinder), split_nonmanifold

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.asm" as mem
import "std/math_f64_bits.asm" as fb
import "std/gfx/math3d_f64.asm" as m3d
import "std/gfx/noise.asm" as noise
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l2_core/modeling_ops.asm" as mo

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// Helper: verify WT==1, NM==0, B==0, vol > 0
contract check_wt_solid
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract test_terrain_ico_tube
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract test_solidify_radial_bevel
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract test_split_nonmanifold
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract test_edge_cases
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// arg0 = *MeshInvariants -> ret0 = 1 if WT==1 && NM==0 && B==0 && vol>0, else 0
align 4
check_wt_solid:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, align 16
			let inv @ abi.s0
			inv = a0
			r0 = 0
			t0 = mem32[inv + abi0.MeshInvariants.watertight]
			if t0 == 1 then
				t0 = mem32[inv + abi0.MeshInvariants.nm_edges]
				if t0 == 0 then
					t0 = mem32[inv + abi0.MeshInvariants.b_edges]
					if t0 == 0 then
						a0 = mem64[inv + abi0.MeshInvariants.volume]
						a1 = 0
						invoke fm.cmp_gt
					end
				end
			end
		end
		ret
	end

// Tests 1..4: make_terrain, make_icosphere, make_tube (open + closed), make_arc_tube
align 4
test_terrain_ico_tube:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, locals(inv: u8[96], td: u8[80], tube: u8[32], arc: u8[72]), align 16
			let msh @ abi.s0, invp @ abi.s1
			addr @msh, g_mesh_a
			addr_stack @invp, frame.inv

			// ---- 1. make_terrain (ridged + flat lake basin) ----
			addr_stack @a0, frame.td
			a1 = 80
			invoke mem.zero
			addr_stack @a0, frame.td
			movi @t0, 0x4024000000000000        // sx = 10.0
			mem64[a0 + mo.TerrainDesc.sx] = t0
			mem64[a0 + mo.TerrainDesc.sy] = t0  // sy = 10.0
			movi @t0, 0x4008000000000000        // height = 3.0
			mem64[a0 + mo.TerrainDesc.height] = t0
			movi @t0, 0x3FC3333333333333        // falloff = 0.15
			mem64[a0 + mo.TerrainDesc.falloff] = t0
			movi @t0, 0x3FD6666666666666        // scale = 0.35
			mem64[a0 + mo.TerrainDesc.scale] = t0
			movi @t0, 0x4000000000000000        // flat_r = 2.0
			mem64[a0 + mo.TerrainDesc.flat_r] = t0
			t0 = 16
			mem32[a0 + mo.TerrainDesc.res] = t0:32
			t0 = 42
			mem32[a0 + mo.TerrainDesc.seed] = t0:32
			t0 = 4
			mem32[a0 + mo.TerrainDesc.octaves] = t0:32
			t0 = 1
			mem32[a0 + mo.TerrainDesc.ridged] = t0:32

			a0 = msh
			addr_stack @a1, frame.td
			invoke mo.make_terrain
			if r0 ~= 0 then
				r0 = 10
				goto done_1
			end

			a0 = msh
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = msh
				invoke em.free
				r0 = 11
				goto done_1
			end
			t0 = mem32[invp + abi0.MeshInvariants.genus]
			if t0 ~= 0 then
				a0 = msh
				invoke em.free
				r0 = 12
				goto done_1
			end
			a0 = msh
			invoke em.free

			// ---- 2. make_icosphere (r=2.0, subdiv=2 -> vol ≈ 33.51) ----
			a0 = msh
			movi @a1, 0x4000000000000000        // radius = 2.0
			a2 = 2
			invoke mo.make_icosphere
			if r0 ~= 0 then
				r0 = 20
				goto done_1
			end
			a0 = msh
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = msh
				invoke em.free
				r0 = 21
				goto done_1
			end
			t0 = mem32[invp + abi0.MeshInvariants.genus]
			if t0 ~= 0 then
				a0 = msh
				invoke em.free
				r0 = 22
				goto done_1
			end
			// Volume in (31.0, 34.0)
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			movi @a1, 0x403F000000000000        // 31.0
			invoke fm.cmp_gt
			if r0 == 0 then
				a0 = msh
				invoke em.free
				r0 = 23
				goto done_1
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			movi @a1, 0x4041000000000000        // 34.0
			invoke fm.cmp_lt
			if r0 == 0 then
				a0 = msh
				invoke em.free
				r0 = 24
				goto done_1
			end
			a0 = msh
			invoke em.free

			// ---- 3a. make_tube (open 3D bent polyline) ----
			addr_stack @a0, frame.tube
			addr @t0, c_open_pts
			mem64[a0 + mo.TubeDesc.pts_xyz] = t0
			t0 = 4
			mem32[a0 + mo.TubeDesc.pt_count] = t0:32
			t0 = 12
			mem32[a0 + mo.TubeDesc.segs] = t0:32
			t0 = 0
			mem32[a0 + mo.TubeDesc.closed] = t0:32
			mem32[a0 + mo.TubeDesc._pad] = t0:32
			movi @t0, 0x3FD0000000000000        // radius = 0.25
			mem64[a0 + mo.TubeDesc.radius] = t0

			a0 = msh
			addr_stack @a1, frame.tube
			invoke mo.make_tube
			if r0 ~= 0 then
				r0 = 30
				goto done_1
			end
			a0 = msh
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = msh
				invoke em.free
				r0 = 31
				goto done_1
			end
			a0 = msh
			invoke em.free

			// ---- 3b. make_tube (closed loop -> torus, genus == 1) ----
			addr_stack @a0, frame.tube
			addr @t0, c_loop_pts
			mem64[a0 + mo.TubeDesc.pts_xyz] = t0
			t0 = 8
			mem32[a0 + mo.TubeDesc.pt_count] = t0:32
			t0 = 12
			mem32[a0 + mo.TubeDesc.segs] = t0:32
			t0 = 1
			mem32[a0 + mo.TubeDesc.closed] = t0:32
			movi @t0, 0x3FD0000000000000        // radius = 0.25
			mem64[a0 + mo.TubeDesc.radius] = t0

			a0 = msh
			addr_stack @a1, frame.tube
			invoke mo.make_tube
			if r0 ~= 0 then
				r0 = 32
				goto done_1
			end
			a0 = msh
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = msh
				invoke em.free
				r0 = 33
				goto done_1
			end
			t0 = mem32[invp + abi0.MeshInvariants.genus]
			if t0 ~= 1 then
				a0 = msh
				invoke em.free
				r0 = 34
				goto done_1
			end
			a0 = msh
			invoke em.free

			// ---- 4. make_arc_tube (mug handle arc in XZ plane) ----
			addr_stack @a0, frame.arc
			a1 = 72
			invoke mem.zero
			addr_stack @a0, frame.arc
			movi @t0, 0x3FF0000000000000        // cx = 1.0, cz = 1.0
			mem64[a0 + mo.ArcTubeDesc.cx] = t0
			mem64[a0 + mo.ArcTubeDesc.cz] = t0
			movi @t0, 0x3FE999999999999A        // rx = 0.8
			mem64[a0 + mo.ArcTubeDesc.rx] = t0
			movi @t0, 0x3FE6666666666666        // rz = 0.7
			mem64[a0 + mo.ArcTubeDesc.rz] = t0
			movi @t0, 0xC056800000000000        // start_deg = -90.0
			mem64[a0 + mo.ArcTubeDesc.start_deg] = t0
			movi @t0, 0x4056800000000000        // end_deg = +90.0
			mem64[a0 + mo.ArcTubeDesc.end_deg] = t0
			movi @t0, 0x3FC3333333333333        // radius = 0.15
			mem64[a0 + mo.ArcTubeDesc.radius] = t0
			t0 = 12
			mem32[a0 + mo.ArcTubeDesc.segs] = t0:32
			t0 = 16
			mem32[a0 + mo.ArcTubeDesc.arc_segs] = t0:32

			a0 = msh
			addr_stack @a1, frame.arc
			invoke mo.make_arc_tube
			if r0 ~= 0 then
				r0 = 40
				goto done_1
			end
			a0 = msh
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = msh
				invoke em.free
				r0 = 41
				goto done_1
			end
			a0 = msh
			invoke em.free
			r0 = 0
		done_1:
		end
		ret
	end

// Tests 5..7: mesh_solidify, mesh_radial, mesh_bevel_selected (box & cylinder)
align 4
test_solidify_radial_bevel:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv: u8[96], rad: u8[16], bev: u8[16], orig_vol: u64), align 16
			let ma @ abi.s0, mb @ abi.s1, invp @ abi.s2
			addr @ma, g_mesh_a
			addr @mb, g_mesh_b
			addr_stack @invp, frame.inv

			// ---- 5. mesh_solidify (open 4x3 plane -> 4x3x0.5 watertight slab, vol == 6.0) ----
			a0 = ma
			movi @a1, 0x4010000000000000        // sx = 4.0
			movi @a2, 0x4008000000000000        // sy = 3.0
			invoke em.make_plane
			a0 = ma
			movi @a1, 0x3FE0000000000000        // thickness = 0.5
			a2 = mb
			invoke mo.mesh_solidify
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				r0 = 50
				goto done
			end
			a0 = ma
			invoke em.free

			a0 = mb
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = mb
				invoke em.free
				r0 = 51
				goto done
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			movi @a1, 0x401799999999999A        // 5.9
			invoke fm.cmp_gt
			if r0 == 0 then
				a0 = mb
				invoke em.free
				r0 = 52
				goto done
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			movi @a1, 0x4018666666666666        // 6.1
			invoke fm.cmp_lt
			if r0 == 0 then
				a0 = mb
				invoke em.free
				r0 = 53
				goto done
			end
			a0 = mb
			invoke em.free

			// ---- 6. mesh_radial (6x unit box around Z at r=3.0 -> vol == 6.0, WT=1) ----
			a0 = ma
			movi @a1, 0x3FF0000000000000        // 1.0
			movi @a2, 0x3FF0000000000000
			movi @a3, 0x3FF0000000000000
			invoke em.make_box
			addr_stack @a0, frame.rad
			t0 = 6
			mem32[a0 + mo.RadialDesc.count] = t0:32
			t0 = 2                              // Z axis
			mem32[a0 + mo.RadialDesc.axis] = t0:32
			movi @t0, 0x4008000000000000        // radius = 3.0
			mem64[a0 + mo.RadialDesc.radius] = t0

			a0 = ma
			addr_stack @a1, frame.rad
			a2 = mb
			invoke mo.mesh_radial
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				r0 = 60
				goto done
			end
			a0 = ma
			invoke em.free

			a0 = mb
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = mb
				invoke em.free
				r0 = 61
				goto done
			end
			t0 = mem32[invp + abi0.MeshInvariants.comps]
			if t0 ~= 6 then
				a0 = mb
				invoke em.free
				r0 = 62
				goto done
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			movi @a1, 0x401799999999999A        // 5.9
			invoke fm.cmp_gt
			if r0 == 0 then
				a0 = mb
				invoke em.free
				r0 = 63
				goto done
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			movi @a1, 0x4018666666666666        // 6.1
			invoke fm.cmp_lt
			if r0 == 0 then
				a0 = mb
				invoke em.free
				r0 = 64
				goto done
			end
			a0 = mb
			invoke em.free

			// ---- 7a. mesh_bevel_selected on 2x2x2 box: vertical (sel=1), segs=3 ----
			a0 = ma
			movi @a1, 0x4000000000000000        // 2.0
			movi @a2, 0x4000000000000000
			movi @a3, 0x4000000000000000
			invoke em.make_box
			a0 = ma
			a1 = invp
			invoke em.compute_invariants
			t0 = mem64[invp + abi0.MeshInvariants.volume]
			mem64[stack + frame.orig_vol] = t0

			addr_stack @a0, frame.bev
			t0 = 1                              // vertical
			mem32[a0 + mo.BevelSelDesc.selector] = t0:32
			t0 = 3                              // segs = 3
			mem32[a0 + mo.BevelSelDesc.segs] = t0:32
			movi @t0, 0x3FC999999999999A        // width = 0.2
			mem64[a0 + mo.BevelSelDesc.width] = t0

			a0 = ma
			addr_stack @a1, frame.bev
			a2 = mb
			invoke mo.mesh_bevel_selected
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				r0 = 70
				goto done
			end
			a0 = mb
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 71
				goto done
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			a1 = mem64[stack + frame.orig_vol]
			invoke fm.cmp_lt
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 72
				goto done
			end
			a0 = mb
			invoke em.free

			// ---- 7b. box: top_rim (sel=2), segs=2 ----
			addr_stack @a0, frame.bev
			t0 = 2
			mem32[a0 + mo.BevelSelDesc.selector] = t0:32
			t0 = 2
			mem32[a0 + mo.BevelSelDesc.segs] = t0:32
			a0 = ma
			addr_stack @a1, frame.bev
			a2 = mb
			invoke mo.mesh_bevel_selected
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				r0 = 73
				goto done
			end
			a0 = mb
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 74
				goto done
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			a1 = mem64[stack + frame.orig_vol]
			invoke fm.cmp_lt
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 75
				goto done
			end
			a0 = mb
			invoke em.free

			// ---- 7c. box: all (sel=0), segs=1 ----
			addr_stack @a0, frame.bev
			t0 = 0
			mem32[a0 + mo.BevelSelDesc.selector] = t0:32
			t0 = 1
			mem32[a0 + mo.BevelSelDesc.segs] = t0:32
			a0 = ma
			addr_stack @a1, frame.bev
			a2 = mb
			invoke mo.mesh_bevel_selected
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				r0 = 76
				goto done
			end
			a0 = mb
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 77
				goto done
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			a1 = mem64[stack + frame.orig_vol]
			invoke fm.cmp_lt
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 78
				goto done
			end
			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free

			// ---- 7d. cylinder (r=1, h=2, segs=16): top_rim (sel=2), segs=2 ----
			a0 = ma
			movi @a1, 0x3FF0000000000000        // r = 1.0
			movi @a2, 0x4000000000000000        // h = 2.0
			a3 = 16
			invoke em.make_cylinder
			a0 = ma
			a1 = invp
			invoke em.compute_invariants
			t0 = mem64[invp + abi0.MeshInvariants.volume]
			mem64[stack + frame.orig_vol] = t0

			addr_stack @a0, frame.bev
			t0 = 2                              // top_rim
			mem32[a0 + mo.BevelSelDesc.selector] = t0:32
			t0 = 2                              // segs = 2
			mem32[a0 + mo.BevelSelDesc.segs] = t0:32
			movi @t0, 0x3FC3333333333333        // width = 0.15
			mem64[a0 + mo.BevelSelDesc.width] = t0

			a0 = ma
			addr_stack @a1, frame.bev
			a2 = mb
			invoke mo.mesh_bevel_selected
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				r0 = 79
				goto done
			end
			a0 = mb
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 80
				goto done
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			a1 = mem64[stack + frame.orig_vol]
			invoke fm.cmp_lt
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 81
				goto done
			end
			a0 = ma
			invoke em.free
			a0 = mb
			invoke em.free
			r0 = 0
		done:
		end
		ret
	end

// Test 8: split_nonmanifold on two cubes sharing a non-manifold edge (2, 6)
align 4
test_split_nonmanifold:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96]), align 16
			let msh @ abi.s0, invp @ abi.s1, i @ abi.s2, tbl @ abi.s3
			addr @msh, g_mesh_a
			addr_stack @invp, frame.inv

			a0 = msh
			a1 = 32
			a2 = 32
			invoke em.init
			if r0 ~= 0 then
				r0 = 90
				goto done_3
			end

			// Add 14 vertices from c_nm_verts (Cube A: 0..7, Cube B: reuses 2 & 6 + 8..13)
			addr @tbl, c_nm_verts
			i = 0
			while i <u 14 do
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

			// Add 24 triangles from c_nm_tris
			addr @tbl, c_nm_tris
			i = 0
			while i <u 24 do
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

			// BEFORE: must have nm_edges == 1 and watertight == 0
			a0 = msh
			a1 = invp
			invoke em.compute_invariants
			t0 = mem32[invp + abi0.MeshInvariants.nm_edges]
			if t0 ~= 1 then
				a0 = msh
				invoke em.free
				r0 = 91
				goto done_3
			end
			t0 = mem32[invp + abi0.MeshInvariants.watertight]
			if t0 ~= 0 then
				a0 = msh
				invoke em.free
				r0 = 92
				goto done_3
			end

			// Run split_nonmanifold -> must split both shared vertices (>= 2 splits)
			a0 = msh
			invoke mo.split_nonmanifold
			if r0 <s 2 then
				a0 = msh
				invoke em.free
				r0 = 93
				goto done_3
			end

			// AFTER: must have nm_edges == 0, b_edges == 0, watertight == 1, comps == 2!
			a0 = msh
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = msh
				invoke em.free
				r0 = 94
				goto done_3
			end
			t0 = mem32[invp + abi0.MeshInvariants.comps]
			if t0 ~= 2 then
				a0 = msh
				invoke em.free
				r0 = 95
				goto done_3
			end

			a0 = msh
			invoke em.free
			r0 = 0
		done_3:
		end
		ret
	end

// Tests 9: Edge cases — invalid/NaN/Inf inputs, overflow guards, duplicate/collinear tubes,
//           0-triangle rejection, huge bevel width, and pinch-vertex fan splitting.
align 4
test_edge_cases:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], td: u8[80], tube: u8[32], arc: u8[72], rad: u8[16], bev: u8[16], vol: u64), align 16
			let ma @ abi.s0, mb @ abi.s1, invp @ abi.s2, tbl @ abi.s3, i @ abi.s4
			addr @ma, g_mesh_a
			addr @mb, g_mesh_b
			addr_stack @invp, frame.inv

			// ---- 9a. Icosphere: NaN/Inf radius & unrepresentable subdiv rejected ----
			a0 = ma
			movi @a1, 0x7FF8000000000000        // NaN radius
			a2 = 1
			invoke mo.make_icosphere
			if r0 == 0 then
				r0 = 100
				goto done_e
			end

			a0 = ma
			movi @a1, 0x7FF0000000000000        // +Inf radius
			a2 = 1
			invoke mo.make_icosphere
			if r0 == 0 then
				r0 = 101
				goto done_e
			end

			a0 = ma
			movi @a1, 0x3FF0000000000000        // radius = 1.0
			a2 = 14                              // 20 * 4^14 overflows u32
			invoke mo.make_icosphere
			if r0 == 0 then
				r0 = 102
				goto done_e
			end

			// ---- 9b. Terrain: u32 count overflow & NaN rejected ----
			addr_stack @a0, frame.td
			a1 = 80
			invoke mem.zero
			addr_stack @a0, frame.td
			movi @t0, 0x4024000000000000        // sx = 10.0
			mem64[a0 + mo.TerrainDesc.sx] = t0
			mem64[a0 + mo.TerrainDesc.sy] = t0
			movi @t0, 0x4008000000000000        // height = 3.0
			mem64[a0 + mo.TerrainDesc.height] = t0
			movi @t0, 0xFFFFFFFF
			mem32[a0 + mo.TerrainDesc.res] = t0:32
			a0 = ma
			addr_stack @a1, frame.td
			invoke mo.make_terrain
			if r0 == 0 then
				r0 = 103
				goto done_e
			end

			addr_stack @a0, frame.td
			t0 = 4
			mem32[a0 + mo.TerrainDesc.res] = t0:32
			movi @t0, 0x7FF8000000000000        // NaN sx
			mem64[a0 + mo.TerrainDesc.sx] = t0
			a0 = ma
			addr_stack @a1, frame.td
			invoke mo.make_terrain
			if r0 == 0 then
				r0 = 104
				goto done_e
			end

			// ---- 9c. Tube: NaN radius, capacity overflow, collinear closed loop rejected ----
			addr_stack @a0, frame.tube
			a1 = 32
			invoke mem.zero
			addr_stack @a0, frame.tube
			addr @t0, c_open_pts
			mem64[a0 + mo.TubeDesc.pts_xyz] = t0
			t0 = 4
			mem32[a0 + mo.TubeDesc.pt_count] = t0:32
			t0 = 8
			mem32[a0 + mo.TubeDesc.segs] = t0:32
			t0 = 0
			mem32[a0 + mo.TubeDesc.closed] = t0:32
			movi @t0, 0x7FF8000000000000        // NaN radius
			mem64[a0 + mo.TubeDesc.radius] = t0
			a0 = ma
			addr_stack @a1, frame.tube
			invoke mo.make_tube
			if r0 == 0 then
				r0 = 110
				goto done_e
			end

			addr_stack @a0, frame.tube
			movi @t0, 0xFFFFFFFF
			mem32[a0 + mo.TubeDesc.segs] = t0:32
			movi @t0, 0x3FD0000000000000        // radius = 0.25
			mem64[a0 + mo.TubeDesc.radius] = t0
			a0 = ma
			addr_stack @a1, frame.tube
			invoke mo.make_tube
			if r0 == 0 then
				r0 = 111
				goto done_e
			end

			addr_stack @a0, frame.tube
			addr @t0, c_collinear_pts
			mem64[a0 + mo.TubeDesc.pts_xyz] = t0
			t0 = 3
			mem32[a0 + mo.TubeDesc.pt_count] = t0:32
			t0 = 8
			mem32[a0 + mo.TubeDesc.segs] = t0:32
			t0 = 1
			mem32[a0 + mo.TubeDesc.closed] = t0:32
			movi @t0, 0x3FD0000000000000        // radius = 0.25
			mem64[a0 + mo.TubeDesc.radius] = t0
			a0 = ma
			addr_stack @a1, frame.tube
			invoke mo.make_tube
			if r0 == 0 then
				r0 = 112
				goto done_e
			end

			// Duplicate consecutive points filtered -> valid watertight tube
			addr_stack @a0, frame.tube
			addr @t0, c_dup_pts
			mem64[a0 + mo.TubeDesc.pts_xyz] = t0
			t0 = 4
			mem32[a0 + mo.TubeDesc.pt_count] = t0:32
			t0 = 8
			mem32[a0 + mo.TubeDesc.segs] = t0:32
			t0 = 0
			mem32[a0 + mo.TubeDesc.closed] = t0:32
			movi @t0, 0x3FD0000000000000        // radius = 0.25
			mem64[a0 + mo.TubeDesc.radius] = t0
			a0 = ma
			addr_stack @a1, frame.tube
			invoke mo.make_tube
			if r0 ~= 0 then
				r0 = 113
				goto done_e
			end
			a0 = ma
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = ma
				invoke em.free
				r0 = 114
				goto done_e
			end
			a0 = ma
			invoke em.free

			// ---- 9d. ArcTube: arc_segs overflow & NaN rejected ----
			addr_stack @a0, frame.arc
			a1 = 72
			invoke mem.zero
			addr_stack @a0, frame.arc
			movi @t0, 0x3FE999999999999A        // rx = 0.8
			mem64[a0 + mo.ArcTubeDesc.rx] = t0
			movi @t0, 0x3FE6666666666666        // rz = 0.7
			mem64[a0 + mo.ArcTubeDesc.rz] = t0
			movi @t0, 0x4056800000000000        // end_deg = 90.0
			mem64[a0 + mo.ArcTubeDesc.end_deg] = t0
			movi @t0, 0x3FC3333333333333        // radius = 0.15
			mem64[a0 + mo.ArcTubeDesc.radius] = t0
			t0 = 12
			mem32[a0 + mo.ArcTubeDesc.segs] = t0:32
			movi @t0, 0xFFFFFFFF
			mem32[a0 + mo.ArcTubeDesc.arc_segs] = t0:32
			a0 = ma
			addr_stack @a1, frame.arc
			invoke mo.make_arc_tube
			if r0 == 0 then
				r0 = 120
				goto done_e
			end

			addr_stack @a0, frame.arc
			t0 = 16
			mem32[a0 + mo.ArcTubeDesc.arc_segs] = t0:32
			movi @t0, 0x7FF8000000000000        // NaN radius
			mem64[a0 + mo.ArcTubeDesc.radius] = t0
			a0 = ma
			addr_stack @a1, frame.arc
			invoke mo.make_arc_tube
			if r0 == 0 then
				r0 = 121
				goto done_e
			end

			// ---- 9e. 0-triangle mesh rejected by solidify/radial/bevel; split returns 0 ----
			a0 = ma
			a1 = 16
			a2 = 16
			invoke em.init
			if r0 ~= 0 then
				r0 = 130
				goto done_e
			end

			a0 = ma
			movi @a1, 0x3FE0000000000000        // thickness = 0.5
			a2 = mb
			invoke mo.mesh_solidify
			if r0 == 0 then
				a0 = ma
				invoke em.free
				r0 = 131
				goto done_e
			end

			addr_stack @a0, frame.rad
			t0 = 2
			mem32[a0 + mo.RadialDesc.count] = t0:32
			t0 = 2
			mem32[a0 + mo.RadialDesc.axis] = t0:32
			movi @t0, 0x4008000000000000        // radius = 3.0
			mem64[a0 + mo.RadialDesc.radius] = t0
			a0 = ma
			addr_stack @a1, frame.rad
			a2 = mb
			invoke mo.mesh_radial
			if r0 == 0 then
				a0 = ma
				invoke em.free
				r0 = 132
				goto done_e
			end

			addr_stack @a0, frame.bev
			t0 = 0
			mem32[a0 + mo.BevelSelDesc.selector] = t0:32
			t0 = 1
			mem32[a0 + mo.BevelSelDesc.segs] = t0:32
			movi @t0, 0x3FC999999999999A        // width = 0.2
			mem64[a0 + mo.BevelSelDesc.width] = t0
			a0 = ma
			addr_stack @a1, frame.bev
			a2 = mb
			invoke mo.mesh_bevel_selected
			if r0 == 0 then
				a0 = ma
				invoke em.free
				r0 = 133
				goto done_e
			end

			a0 = ma
			invoke mo.split_nonmanifold
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				r0 = 134
				goto done_e
			end
			a0 = ma
			invoke em.free

			// ---- 9f. Radial count overflow & NaN radius rejected ----
			a0 = ma
			movi @a1, 0x3FF0000000000000
			movi @a2, 0x3FF0000000000000
			movi @a3, 0x3FF0000000000000
			invoke em.make_box

			addr_stack @a0, frame.rad
			movi @t0, 0x40000001                // count * vc overflows u32
			mem32[a0 + mo.RadialDesc.count] = t0:32
			t0 = 2
			mem32[a0 + mo.RadialDesc.axis] = t0:32
			movi @t0, 0x4008000000000000        // radius = 3.0
			mem64[a0 + mo.RadialDesc.radius] = t0
			a0 = ma
			addr_stack @a1, frame.rad
			a2 = mb
			invoke mo.mesh_radial
			if r0 == 0 then
				a0 = ma
				invoke em.free
				r0 = 140
				goto done_e
			end

			addr_stack @a0, frame.rad
			t0 = 2
			mem32[a0 + mo.RadialDesc.count] = t0:32
			movi @t0, 0x7FF8000000000000        // NaN radius
			mem64[a0 + mo.RadialDesc.radius] = t0
			a0 = ma
			addr_stack @a1, frame.rad
			a2 = mb
			invoke mo.mesh_radial
			if r0 == 0 then
				a0 = ma
				invoke em.free
				r0 = 141
				goto done_e
			end

			// ---- 9g. Bevel: NaN/Inf width rejected; huge width clamped & watertight ----
			a0 = ma
			invoke em.free
			a0 = ma
			movi @a1, 0x4000000000000000        // 2x2x2 box
			movi @a2, 0x4000000000000000
			movi @a3, 0x4000000000000000
			invoke em.make_box
			a0 = ma
			a1 = invp
			invoke em.compute_invariants
			t0 = mem64[invp + abi0.MeshInvariants.volume]
			mem64[stack + frame.vol] = t0

			addr_stack @a0, frame.bev
			t0 = 0
			mem32[a0 + mo.BevelSelDesc.selector] = t0:32
			t0 = 1
			mem32[a0 + mo.BevelSelDesc.segs] = t0:32
			movi @t0, 0x7FF8000000000000        // NaN width
			mem64[a0 + mo.BevelSelDesc.width] = t0
			a0 = ma
			addr_stack @a1, frame.bev
			a2 = mb
			invoke mo.mesh_bevel_selected
			if r0 == 0 then
				a0 = ma
				invoke em.free
				r0 = 150
				goto done_e
			end

			addr_stack @a0, frame.bev
			movi @t0, 0x7FF0000000000000        // +Inf width
			mem64[a0 + mo.BevelSelDesc.width] = t0
			a0 = ma
			addr_stack @a1, frame.bev
			a2 = mb
			invoke mo.mesh_bevel_selected
			if r0 == 0 then
				a0 = ma
				invoke em.free
				r0 = 151
				goto done_e
			end

			addr_stack @a0, frame.bev
			t0 = 2
			mem32[a0 + mo.BevelSelDesc.segs] = t0:32
			movi @t0, 0x408F400000000000        // width = 1000.0
			mem64[a0 + mo.BevelSelDesc.width] = t0
			a0 = ma
			addr_stack @a1, frame.bev
			a2 = mb
			invoke mo.mesh_bevel_selected
			if r0 ~= 0 then
				a0 = ma
				invoke em.free
				r0 = 152
				goto done_e
			end
			a0 = mb
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 153
				goto done_e
			end
			a0 = mem64[invp + abi0.MeshInvariants.volume]
			a1 = mem64[stack + frame.vol]
			invoke fm.cmp_lt
			if r0 == 0 then
				a0 = ma
				invoke em.free
				a0 = mb
				invoke em.free
				r0 = 154
				goto done_e
			end
			a0 = mb
			invoke em.free
			a0 = ma
			invoke em.free

			// ---- 9h. Pinch vertex (two cubes sharing one vertex) splits into 2 solids ----
			a0 = ma
			a1 = 32
			a2 = 32
			invoke em.init
			if r0 ~= 0 then
				r0 = 160
				goto done_e
			end
			addr @tbl, c_pinch_verts
			i = 0
			while i <u 15 do
				t0 = i
				t0 <<= 3
				t1 = t0
				t0 <<= 1
				t0 += t1
				t0 += tbl
				a0 = ma
				a1 = mem64[t0 + 0]
				a2 = mem64[t0 + 8]
				a3 = mem64[t0 + 16]
				invoke em.add_vertex
				i += 1
			end
			addr @tbl, c_pinch_tris
			i = 0
			while i <u 24 do
				t0 = i
				t0 <<= 2
				t1 = t0
				t0 <<= 1
				t0 += t1
				t0 += tbl
				a0 = ma
				a1 = mem32[t0 + 0]
				a2 = mem32[t0 + 4]
				a3 = mem32[t0 + 8]
				a4 = abi0.FaceTag.SIDE
				invoke em.add_triangle
				i += 1
			end

			a0 = ma
			invoke mo.split_nonmanifold
			if r0 <s 1 then
				a0 = ma
				invoke em.free
				r0 = 161
				goto done_e
			end
			a0 = ma
			a1 = invp
			invoke em.compute_invariants
			a0 = invp
			invoke check_wt_solid
			if r0 == 0 then
				a0 = ma
				invoke em.free
				r0 = 162
				goto done_e
			end
			t0 = mem32[invp + abi0.MeshInvariants.comps]
			if t0 ~= 2 then
				a0 = ma
				invoke em.free
				r0 = 163
				goto done_e
			end
			a0 = ma
			invoke em.free
			r0 = 0
		done_e:
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0

		frame save abi.lr, align 16
			invoke test_terrain_ico_tube
			if r0 == 0 then
				invoke test_solidify_radial_bevel
				if r0 == 0 then
					invoke test_split_nonmanifold
					if r0 == 0 then
						invoke test_edge_cases
						if r0 == 0 then
							a0 = 1
							addr @a1, s_pass
							addr @a2, s_pass_end
							a2 -= a1
							invoke linux.write_all
							r0 = 0
						end
					end
				end
			end
		end
		ret
	end

emit mem.text
emit fb.text
emit m3d.text
emit noise.text
emit blake3.text
emit linux.text
emit vm.text
emit fm.text
emit em.text
emit mo.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_modeling_ops (terrain + icosphere + tube/arc_tube + solidify + radial + bevel_selected + split_nonmanifold)\n"
s_pass_end:

align 8
// Open 3D bent polyline: (0,0,0), (2,0,0), (2,2,0), (2,2,2)
c_open_pts:
	qword 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
	qword 0x4000000000000000, 0x0000000000000000, 0x0000000000000000
	qword 0x4000000000000000, 0x4000000000000000, 0x0000000000000000
	qword 0x4000000000000000, 0x4000000000000000, 0x4000000000000000

// Closed octagon loop in XY plane (radius ~2.0)
c_loop_pts:
	qword 0x4000000000000000, 0x0000000000000000, 0x0000000000000000
	qword 0x3FF69FBE76C8B439, 0x3FF69FBE76C8B439, 0x0000000000000000
	qword 0x0000000000000000, 0x4000000000000000, 0x0000000000000000
	qword 0xBFF69FBE76C8B439, 0x3FF69FBE76C8B439, 0x0000000000000000
	qword 0xC000000000000000, 0x0000000000000000, 0x0000000000000000
	qword 0xBFF69FBE76C8B439, 0xBFF69FBE76C8B439, 0x0000000000000000
	qword 0x0000000000000000, 0xC000000000000000, 0x0000000000000000
	qword 0x3FF69FBE76C8B439, 0xBFF69FBE76C8B439, 0x0000000000000000

// 14 vertices for two unit cubes sharing edge (2, 6):
// Cube A: [0,1]^3 (verts 0..7)
// Cube B: [1,2]x[1,2]x[0,1] (reuses 2=(1,1,0) & 6=(1,1,1), adds 8..13)
c_nm_verts:
	qword 0x0000000000000000, 0x0000000000000000, 0x0000000000000000 // 0: (0,0,0)
	qword 0x3FF0000000000000, 0x0000000000000000, 0x0000000000000000 // 1: (1,0,0)
	qword 0x3FF0000000000000, 0x3FF0000000000000, 0x0000000000000000 // 2: (1,1,0) SHARED
	qword 0x0000000000000000, 0x3FF0000000000000, 0x0000000000000000 // 3: (0,1,0)
	qword 0x0000000000000000, 0x0000000000000000, 0x3FF0000000000000 // 4: (0,0,1)
	qword 0x3FF0000000000000, 0x0000000000000000, 0x3FF0000000000000 // 5: (1,0,1)
	qword 0x3FF0000000000000, 0x3FF0000000000000, 0x3FF0000000000000 // 6: (1,1,1) SHARED
	qword 0x0000000000000000, 0x3FF0000000000000, 0x3FF0000000000000 // 7: (0,1,1)
	qword 0x4000000000000000, 0x3FF0000000000000, 0x0000000000000000 // 8: (2,1,0)
	qword 0x4000000000000000, 0x4000000000000000, 0x0000000000000000 // 9: (2,2,0)
	qword 0x3FF0000000000000, 0x4000000000000000, 0x0000000000000000 // 10: (1,2,0)
	qword 0x4000000000000000, 0x3FF0000000000000, 0x3FF0000000000000 // 11: (2,1,1)
	qword 0x4000000000000000, 0x4000000000000000, 0x3FF0000000000000 // 12: (2,2,1)
	qword 0x3FF0000000000000, 0x4000000000000000, 0x3FF0000000000000 // 13: (1,2,1)

align 4
c_nm_tris:
	// Cube A (0,1,2,3 bottom; 4,5,6,7 top)
	dword 0, 3, 2,  0, 2, 1 // bottom (-Z)
	dword 4, 5, 6,  4, 6, 7 // top (+Z)
	dword 0, 1, 5,  0, 5, 4 // front (-Y)
	dword 2, 3, 7,  2, 7, 6 // back (+Y)
	dword 0, 4, 7,  0, 7, 3 // left (-X)
	dword 1, 2, 6,  1, 6, 5 // right (+X)
	// Cube B (2,8,9,10 bottom; 6,11,12,13 top)
	dword 2, 10, 9,  2, 9, 8   // bottom (-Z)
	dword 6, 11, 12, 6, 12, 13 // top (+Z)
	dword 2, 8, 11,  2, 11, 6  // front (-Y)
	dword 9, 10, 13, 9, 13, 12 // back (+Y)
	dword 2, 6, 13,  2, 13, 10 // left (-X)
	dword 8, 9, 12,  8, 12, 11 // right (+X)

// Collinear closed loop (degenerate) & duplicate-consecutive open polyline
align 8
c_collinear_pts:
	qword 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
	qword 0x3FF0000000000000, 0x0000000000000000, 0x0000000000000000
	qword 0x4000000000000000, 0x0000000000000000, 0x0000000000000000

c_dup_pts:
	qword 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
	qword 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
	qword 0x4000000000000000, 0x0000000000000000, 0x0000000000000000
	qword 0x4000000000000000, 0x0000000000000000, 0x0000000000000000

// 15 vertices for two unit cubes sharing only vertex 6=(1,1,1):
// Cube A: [0,1]^3 (verts 0..7)
// Cube B: [1,2]^3 (shared min corner = vert 6, new verts 8..14)
c_pinch_verts:
	qword 0x0000000000000000, 0x0000000000000000, 0x0000000000000000 // 0: (0,0,0)
	qword 0x3FF0000000000000, 0x0000000000000000, 0x0000000000000000 // 1: (1,0,0)
	qword 0x3FF0000000000000, 0x3FF0000000000000, 0x0000000000000000 // 2: (1,1,0)
	qword 0x0000000000000000, 0x3FF0000000000000, 0x0000000000000000 // 3: (0,1,0)
	qword 0x0000000000000000, 0x0000000000000000, 0x3FF0000000000000 // 4: (0,0,1)
	qword 0x3FF0000000000000, 0x0000000000000000, 0x3FF0000000000000 // 5: (1,0,1)
	qword 0x3FF0000000000000, 0x3FF0000000000000, 0x3FF0000000000000 // 6: (1,1,1) SHARED
	qword 0x0000000000000000, 0x3FF0000000000000, 0x3FF0000000000000 // 7: (0,1,1)
	qword 0x4000000000000000, 0x3FF0000000000000, 0x3FF0000000000000 // 8: (2,1,1)
	qword 0x4000000000000000, 0x4000000000000000, 0x3FF0000000000000 // 9: (2,2,1)
	qword 0x3FF0000000000000, 0x4000000000000000, 0x3FF0000000000000 // 10: (1,2,1)
	qword 0x3FF0000000000000, 0x3FF0000000000000, 0x4000000000000000 // 11: (1,1,2)
	qword 0x4000000000000000, 0x3FF0000000000000, 0x4000000000000000 // 12: (2,1,2)
	qword 0x4000000000000000, 0x4000000000000000, 0x4000000000000000 // 13: (2,2,2)
	qword 0x3FF0000000000000, 0x4000000000000000, 0x4000000000000000 // 14: (1,2,2)

align 4
c_pinch_tris:
	// Cube A (0,1,2,3 bottom; 4,5,6,7 top)
	dword 0, 3, 2,  0, 2, 1 // bottom (-Z)
	dword 4, 5, 6,  4, 6, 7 // top (+Z)
	dword 0, 1, 5,  0, 5, 4 // front (-Y)
	dword 2, 3, 7,  2, 7, 6 // back (+Y)
	dword 0, 4, 7,  0, 7, 3 // left (-X)
	dword 1, 2, 6,  1, 6, 5 // right (+X)
	// Cube B (shared 6 as b0, 8..14 as b1..b7)
	dword 6, 10, 9,   6, 9, 8    // bottom (-Z)
	dword 11, 12, 13, 11, 13, 14 // top (+Z)
	dword 6, 8, 12,   6, 12, 11  // front (-Y)
	dword 9, 10, 14,  9, 14, 13  // back (+Y)
	dword 6, 11, 14,  6, 14, 10  // left (-X)
	dword 8, 9, 13,   8, 13, 12  // right (+X)

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_mesh_a: reserve abi0.EditMesh, align=64
g_mesh_b: reserve abi0.EditMesh, align=64
mem_end:
end
