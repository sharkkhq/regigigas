// src/l2_core/edit_mesh.asm — Layer 2: Double-Precision (f64) SoA EditMesh, Primitives, Transforms,
//                             Automatic MeshInvariants (WT/NM/B/Genus/Vol/AABB) & Contacts
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm,
//               std/mem.asm, std/os/vm.asm, std/crypto/blake3.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/mem.hydro" as mem
import "std/os/vm.asm" as vm
import "std/crypto/blake3.hydro" as blake3

// ---- Contact Classification Constants ----
enum ContactKind
	SEPARATED
	TOUCHING
	OVERLAPPING
end

// ---- Align Axis Bitmask ----
ALIGN_X             = (1 << 0)
ALIGN_Y             = (1 << 1)
ALIGN_Z             = (1 << 2)

// Default Studio warm-clay RGBA8 (R=200, G=192, B=184, A=255 -> 0xFFB8C0C8 LE) & roughness=0.5, metallic=0.0
DEFAULT_MAT_RGBA    = 0xFFB8C0C8
DEFAULT_MAT_MR      = 0x80000000

// IEEE-754 f64 constants for topology & narrow-phase geometry
F64_EXP_MASK        = 0x7FF0000000000000
F64_1E_9            = 0x3E112E0BE826D695 // 1e-9
F64_NEG_1E_9        = 0xBE112E0BE826D695 // -1e-9
F64_1E_6            = 0x3EB0C6F7A0B5ED8D // 1e-6
F64_NEG_1E_12       = 0xBD719799812DEA11 // -1e-12
F64_1E_12           = 0x3D719799812DEA11 // 1e-12
F64_1E_15           = 0x3CD203AF9EE75616 // 1e-15
F64_NEG_1E_15       = 0xBCD203AF9EE75616 // -1e-15
F64_1E_18           = 0x3C32725DD1D243AC // 1e-18
F64_1E_24           = 0x3AF357C299A88EA7 // 1e-24
F64_THREE           = 0x4008000000000000 // 3.0
F64_1P25            = 0x3FF4000000000000 // 1.25
F64_0P30            = 0x3FD3333333333333 // 0.30
F64_0P16            = 0x3FC47AE147AE147B // 0.16

// ---- Contracts ----

contract init
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract free
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract clone
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract add_vertex
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.arg4, abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract add_triangle
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.arg5, abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract add_quad
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract make_plane
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract make_box
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 320
	stack_net 0
end

contract make_cylinder
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract make_cone
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract make_sphere
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 448
	stack_net 0
end

contract make_pipe
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract make_loft
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract make_gear
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract make_revolve
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract _cross2d_pts
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract make_extrude2d
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract move
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract scale
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

contract _snap_trig
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 0
	stack_net 0
end

contract rotate_xyz
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract compute_aabb
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// hydro: function compute_invariants(m: *const u8, out_inv: *u8): i64
contract compute_invariants
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract check_intent
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract place_on
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract align_to
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract check_contact
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

// hydro: function check_contact_meshes(ma: *const u8, mb: *const u8, tol_f64_bits: u64): (u64, u64)
contract check_contact_meshes
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

contract hash_geometry
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 2688
	stack_net 0
end

// Internal topology & narrow-phase contact helpers
contract _uf_union
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 0
	stack_net 0
end

contract _heapsort_edges16
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _load_tri
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 0
	stack_net 0
end

contract _aabb_dist_sq
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _pt_tri_dist_sq
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract _seg_seg_dist_sq
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 320
	stack_net 0
end

contract _seg_pierces_tri
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract _tri_tri_narrow
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract _point_in_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 704
	stack_net 0
end

contract _check_mesh_containment
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 896
	stack_net 0
end

region text

// ---- Internal Buffer Size Calculation Helper (inlined in mesh_init/free) ----
// Total slab bytes = (vert_cap * 24) + (tri_cap * 14), rounded up to 4096.

// mesh_init(arg0=*EditMesh, arg1=vert_cap, arg2=tri_cap) -> ret0=REGI_OK / REGI_ERR_OOM
align 4
init:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let mp @ abi.s0, vcap @ abi.s1, tcap @ abi.s2, base @ abi.s3
			mp = a0
			vcap = a1
			tcap = a2
			if vcap <u 16 then
				vcap = 16
			end
			if tcap <u 16 then
				tcap = 16
			end

			a0 = mp
			a1 = abi0.EditMesh.SIZE
			invoke mem.zero

			// Compute total bytes = vcap*24 + tcap*16 (aligned 8) rounded up to 4096
			t0 = vcap
			t0 <<= 4
			t1 = vcap
			t1 <<= 3
			t0 += t1                    // vcap * 24
			t1 = tcap
			t1 <<= 4                    // tcap * 16 (>= 14, keeps 8-byte alignment)
			t0 += t1
			t0 += 4095
			movi @t1, 0xFFFFFFFFFFFFF000
			t0 &= t1

			a0 = t0
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				base = r0
				mem64[mp + abi0.EditMesh.verts_x] = base
				t0 = vcap
				t0 <<= 3
				base += t0
				mem64[mp + abi0.EditMesh.verts_y] = base
				base += t0
				mem64[mp + abi0.EditMesh.verts_z] = base
				base += t0
				mem64[mp + abi0.EditMesh.tris_i0] = base
				t1 = tcap
				t1 <<= 2
				base += t1
				mem64[mp + abi0.EditMesh.tris_i1] = base
				base += t1
				mem64[mp + abi0.EditMesh.tris_i2] = base
				base += t1
				mem64[mp + abi0.EditMesh.tri_tags] = base

				mem32[mp + abi0.EditMesh.vert_capacity] = vcap:32
				mem32[mp + abi0.EditMesh.tri_capacity] = tcap:32
				movi @t0, DEFAULT_MAT_RGBA
				mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
				movi @t0, DEFAULT_MAT_MR
				mem32[mp + abi0.EditMesh.mat_mr] = t0:32
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// mesh_free(arg0=*EditMesh)
align 4
free:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, align 16
			let mp @ abi.s0
			mp = a0
			a0 = mem64[mp + abi0.EditMesh.verts_x]
			if a0 ~= 0 then
				t0 = mem32[mp + abi0.EditMesh.vert_capacity]
				t1 = t0
				t0 <<= 4
				t1 <<= 3
				t0 += t1
				t1 = mem32[mp + abi0.EditMesh.tri_capacity]
				t1 <<= 4
				t0 += t1
				t0 += 4095
				movi @t1, 0xFFFFFFFFFFFFF000
				t0 &= t1
				a1 = t0
				invoke vm.free
			end
			a0 = mp
			a1 = abi0.EditMesh.SIZE
			invoke mem.zero
		end
		ret
	end

// mesh_clone(arg0=*EditMesh dst, arg1=*EditMesh src) -> ret0=REGI_OK / REGI_ERR_OOM
align 4
clone:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, align 16
			let dst @ abi.s0, src @ abi.s1
			dst = a0
			src = a1

			a0 = dst
			a1 = mem32[src + abi0.EditMesh.vert_capacity]
			a2 = mem32[src + abi0.EditMesh.tri_capacity]
			invoke init
			if r0 == 0 then
				t0 = mem32[src + abi0.EditMesh.vert_count]
				mem32[dst + abi0.EditMesh.vert_count] = t0:32
				t0 <<= 3
				if t0 >u 0 then
					a0 = mem64[dst + abi0.EditMesh.verts_x]
					a1 = mem64[src + abi0.EditMesh.verts_x]
					a2 = t0
					invoke mem.copy

					t0 = mem32[src + abi0.EditMesh.vert_count]
					t0 <<= 3
					a0 = mem64[dst + abi0.EditMesh.verts_y]
					a1 = mem64[src + abi0.EditMesh.verts_y]
					a2 = t0
					invoke mem.copy

					t0 = mem32[src + abi0.EditMesh.vert_count]
					t0 <<= 3
					a0 = mem64[dst + abi0.EditMesh.verts_z]
					a1 = mem64[src + abi0.EditMesh.verts_z]
					a2 = t0
					invoke mem.copy
				end

				t0 = mem32[src + abi0.EditMesh.tri_count]
				mem32[dst + abi0.EditMesh.tri_count] = t0:32
				t0 <<= 2
				if t0 >u 0 then
					a0 = mem64[dst + abi0.EditMesh.tris_i0]
					a1 = mem64[src + abi0.EditMesh.tris_i0]
					a2 = t0
					invoke mem.copy

					t0 = mem32[src + abi0.EditMesh.tri_count]
					t0 <<= 2
					a0 = mem64[dst + abi0.EditMesh.tris_i1]
					a1 = mem64[src + abi0.EditMesh.tris_i1]
					a2 = t0
					invoke mem.copy

					t0 = mem32[src + abi0.EditMesh.tri_count]
					t0 <<= 2
					a0 = mem64[dst + abi0.EditMesh.tris_i2]
					a1 = mem64[src + abi0.EditMesh.tris_i2]
					a2 = t0
					invoke mem.copy

					t0 = mem32[src + abi0.EditMesh.tri_count]
					t0 <<= 1
					a0 = mem64[dst + abi0.EditMesh.tri_tags]
					a1 = mem64[src + abi0.EditMesh.tri_tags]
					a2 = t0
					invoke mem.copy
				end

				t0 = mem32[src + abi0.EditMesh.mat_rgba]
				mem32[dst + abi0.EditMesh.mat_rgba] = t0:32
				t0 = mem32[src + abi0.EditMesh.mat_mr]
				mem32[dst + abi0.EditMesh.mat_mr] = t0:32
				t0 = mem32[src + abi0.EditMesh.flags]
				mem32[dst + abi0.EditMesh.flags] = t0:32
				t0 = mem64[src + abi0.EditMesh.name_off]
				mem64[dst + abi0.EditMesh.name_off] = t0
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// mesh_add_vert(arg0=*EditMesh, arg1=x_f64, arg2=y_f64, arg3=z_f64) -> ret0=idx or REGI_ERR_CAP
align 4
add_vertex:
	do
		let mp @ abi.arg0, vx @ abi.arg1, vy @ abi.arg2, vz @ abi.arg3
		let p @ abi.arg4, res @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		t0 = mem32[mp + abi0.EditMesh.vert_count]
		t1 = mem32[mp + abi0.EditMesh.vert_capacity]
		if t0 >=u t1 then
			res = abi0.REGI_ERR_CAP
		else
			t1 = t0
			t1 <<= 3
			p = mem64[mp + abi0.EditMesh.verts_x]
			mem64[p + t1] = vx
			p = mem64[mp + abi0.EditMesh.verts_y]
			mem64[p + t1] = vy
			p = mem64[mp + abi0.EditMesh.verts_z]
			mem64[p + t1] = vz
			t1 = t0
			t1 += 1
			mem32[mp + abi0.EditMesh.vert_count] = t1:32
			res = t0
		end
		ret
	end

// mesh_add_tri(arg0=*EditMesh, arg1=i0, arg2=i1, arg3=i2, arg4=tag) -> ret0=idx or REGI_ERR_CAP
align 4
add_triangle:
	do
		let mp @ abi.arg0, i0 @ abi.arg1, i1 @ abi.arg2, i2 @ abi.arg3, tag @ abi.arg4
		let p @ abi.arg5, res @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		t0 = mem32[mp + abi0.EditMesh.tri_count]
		t1 = mem32[mp + abi0.EditMesh.tri_capacity]
		if t0 >=u t1 then
			res = abi0.REGI_ERR_CAP
		else
			t1 = t0
			t1 <<= 2
			p = mem64[mp + abi0.EditMesh.tris_i0]
			mem32[p + t1] = i0:32
			p = mem64[mp + abi0.EditMesh.tris_i1]
			mem32[p + t1] = i1:32
			p = mem64[mp + abi0.EditMesh.tris_i2]
			mem32[p + t1] = i2:32

			t1 = t0
			t1 <<= 1
			p = mem64[mp + abi0.EditMesh.tri_tags]
			mem16[p + t1] = tag

			t1 = t0
			t1 += 1
			mem32[mp + abi0.EditMesh.tri_count] = t1:32
			res = t0
		end
		ret
	end

// mesh_add_quad(arg0=*EditMesh, arg1=i0, arg2=i1, arg3=i2, arg4=i3, arg5=tag) -> ret0=REGI_OK / REGI_ERR_CAP
align 4
add_quad:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tag_l: u64), align 16
			let mp @ abi.s0, vi0 @ abi.s1, vi1 @ abi.s2, vi2 @ abi.s3, vi3 @ abi.s4
			mp = a0
			vi0 = a1
			vi1 = a2
			vi2 = a3
			vi3 = a4
			mem64[stack + frame.tag_l] = a5

			a0 = mp
			a1 = vi0
			a2 = vi1
			a3 = vi2
			a4 = mem64[stack + frame.tag_l]
			invoke add_triangle
			if r0 <s 0 then
				r0 = abi0.REGI_ERR_CAP
			else
				a0 = mp
				a1 = vi0
				a2 = vi2
				a3 = vi3
				a4 = mem64[stack + frame.tag_l]
				invoke add_triangle
				if r0 <s 0 then
					r0 = abi0.REGI_ERR_CAP
				else
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ---- Core Primitives ----

// mesh_make_plane(arg0=*EditMesh, arg1=w_f64, arg2=d_f64) -> ret0=REGI_OK / error
// Open 4-vertex, 2-triangle quad on z=0 facing +Z (WT=0, B=4, NM=0; passes MESH_INTENT_SURFACE).
align 4
make_plane:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let mp @ abi.s0, hx @ abi.s1, hy @ abi.s2, nhx @ abi.s3, nhy @ abi.s4
			mp = a0
			hx = a1
			hy = a2

			a0 = mp
			a1 = 16
			a2 = 16
			invoke init
			if r0 == 0 then
				a0 = hx
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				hx = r0
				a0 = hx
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				nhx = r0

				a0 = hy
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				hy = r0
				a0 = hy
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				nhy = r0

				a0 = mp
				a1 = nhx
				a2 = nhy
				a3 = 0
				invoke add_vertex
				a0 = mp
				a1 = hx
				a2 = nhy
				a3 = 0
				invoke add_vertex
				a0 = mp
				a1 = hx
				a2 = hy
				a3 = 0
				invoke add_vertex
				a0 = mp
				a1 = nhx
				a2 = hy
				a3 = 0
				invoke add_vertex

				a0 = mp
				a1 = 0
				a2 = 1
				a3 = 2
				a4 = 3
				a5 = abi0.FaceTag.TOP
				invoke add_quad
			end
		end
		ret
	end

// mesh_make_box(arg0=*EditMesh, arg1=w_f64, arg2=d_f64, arg3=h_f64) -> ret0=REGI_OK / error
// Watertight 8-vertex, 12-triangle box centered at origin with outward CCW winding & 6 face tags.
align 4
make_box:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(hx: u64, hy: u64, hz: u64, nhx: u64, nhy: u64, nhz: u64), align 16
			let mp @ abi.s0, wx @ abi.s1, wy @ abi.s2, wz @ abi.s3
			mp = a0
			wx = a1
			wy = a2
			wz = a3

			a0 = mp
			a1 = 16
			a2 = 16
			invoke init
			if r0 == 0 then
				a0 = wx
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.hx] = r0
				a0 := r0
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				mem64[stack + frame.nhx] = r0

				a0 = wy
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.hy] = r0
				a0 := r0
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				mem64[stack + frame.nhy] = r0

				a0 = wz
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.hz] = r0
				a0 := r0
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				mem64[stack + frame.nhz] = r0

				// Bottom ring (z = -hz): 0(-,-,-), 1(+,-,-), 2(+,+,-), 3(-,+,-)
				a0 = mp
				a1 = mem64[stack + frame.nhx]
				a2 = mem64[stack + frame.nhy]
				a3 = mem64[stack + frame.nhz]
				invoke add_vertex
				a0 = mp
				a1 = mem64[stack + frame.hx]
				a2 = mem64[stack + frame.nhy]
				a3 = mem64[stack + frame.nhz]
				invoke add_vertex
				a0 = mp
				a1 = mem64[stack + frame.hx]
				a2 = mem64[stack + frame.hy]
				a3 = mem64[stack + frame.nhz]
				invoke add_vertex
				a0 = mp
				a1 = mem64[stack + frame.nhx]
				a2 = mem64[stack + frame.hy]
				a3 = mem64[stack + frame.nhz]
				invoke add_vertex

				// Top ring (z = +hz): 4(-,-,+), 5(+,-,+), 6(+,+,+), 7(-,+,+)
				a0 = mp
				a1 = mem64[stack + frame.nhx]
				a2 = mem64[stack + frame.nhy]
				a3 = mem64[stack + frame.hz]
				invoke add_vertex
				a0 = mp
				a1 = mem64[stack + frame.hx]
				a2 = mem64[stack + frame.nhy]
				a3 = mem64[stack + frame.hz]
				invoke add_vertex
				a0 = mp
				a1 = mem64[stack + frame.hx]
				a2 = mem64[stack + frame.hy]
				a3 = mem64[stack + frame.hz]
				invoke add_vertex
				a0 = mp
				a1 = mem64[stack + frame.nhx]
				a2 = mem64[stack + frame.hy]
				a3 = mem64[stack + frame.hz]
				invoke add_vertex

				// 6 outward CCW quads
				// Bottom (-Z): 0, 3, 2, 1
				a0 = mp
				a1 = 0
				a2 = 3
				a3 = 2
				a4 = 1
				a5 = abi0.FaceTag.BOTTOM
				invoke add_quad
				// Top (+Z): 4, 5, 6, 7
				a0 = mp
				a1 = 4
				a2 = 5
				a3 = 6
				a4 = 7
				a5 = abi0.FaceTag.TOP
				invoke add_quad
				// Front (-Y): 0, 1, 5, 4
				a0 = mp
				a1 = 0
				a2 = 1
				a3 = 5
				a4 = 4
				a5 = abi0.FaceTag.FRONT
				invoke add_quad
				// Right (+X): 1, 2, 6, 5
				a0 = mp
				a1 = 1
				a2 = 2
				a3 = 6
				a4 = 5
				a5 = abi0.FaceTag.RIGHT
				invoke add_quad
				// Back (+Y): 2, 3, 7, 6
				a0 = mp
				a1 = 2
				a2 = 3
				a3 = 7
				a4 = 6
				a5 = abi0.FaceTag.BACK
				invoke add_quad
				// Left (-X): 3, 0, 4, 7
				a0 = mp
				a1 = 3
				a2 = 0
				a3 = 4
				a4 = 7
				a5 = abi0.FaceTag.LEFT
				invoke add_quad
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// mesh_make_cyl(arg0=*EditMesh, arg1=r_f64, arg2=h_f64, arg3=segs_u64) -> ret0=REGI_OK / error
// Watertight capped cylinder centered at origin (2*segs + 2 verts, 4*segs tris, WT=ok, g=0).
align 4
make_cylinder:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(hz: u64, nhz: u64, dtheta: u64, cos_dt: u64, sin_dt: u64, cs: u64, ss: u64, vx: u64, vy: u64, i: u64), align 16
			let mp @ abi.s0, rad @ abi.s1, segs @ abi.s2, bot_c @ abi.s3, top_c @ abi.s4
			mp = a0
			rad = a1
			segs = a3
			if segs <u 3 then
				segs = 24
			end

			// Compute hz = h/2, nhz = -hz
			a0 = a2
			movi @a1, fm.F64_HALF
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.hz] = r0
			a0 := r0
			movi @t0, fm.F64_SIGN_MASK
			r0 := a0
			r0 ^= t0
			mem64[stack + frame.nhz] = r0

			// Init mesh: 2*segs + 2 verts, 4*segs tris
			a0 = mp
			a1 = segs
			a1 <<= 1
			a1 += 4
			a2 = segs
			a2 <<= 2
			a2 += 4
			invoke init
			if r0 == 0 then
				// dtheta = 2*pi / segs; compute cos(dtheta), sin(dtheta) once and step via hardware FP!
				a0 = segs
				r0 = i64_to_f64(a0)
				a1 = r0
				movi @a0, fm.F64_TAU
				r0 = f64_div(a0, a1)
				mem64[stack + frame.dtheta] = r0
				a0 := r0
				invoke fm.cos
				mem64[stack + frame.cos_dt] = r0
				a0 = mem64[stack + frame.dtheta]
				invoke fm.sin
				mem64[stack + frame.sin_dt] = r0

				// Bottom ring verts 0..segs-1 and Top ring verts segs..2*segs-1 in a single recurrence pass
				movi @t0, fm.F64_ONE
				mem64[stack + frame.cs] = t0
				t0 = 0
				mem64[stack + frame.ss] = t0
				mem64[stack + frame.i] = t0
				while t0 <u segs do
					a0 = mem64[stack + frame.cs]
					a1 = rad
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.vx] = r0
					a0 = mem64[stack + frame.ss]
					a1 = rad
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.vy] = r0

					t0 = mem64[stack + frame.i]
					t1 = t0
					t1 <<= 3
					a4 = t0
					a4 += segs
					a4 <<= 3

					a0 = mem64[mp + abi0.EditMesh.verts_x]
					a1 = mem64[stack + frame.vx]
					mem64[a0 + t1] = a1
					mem64[a0 + a4] = a1

					a0 = mem64[mp + abi0.EditMesh.verts_y]
					a1 = mem64[stack + frame.vy]
					mem64[a0 + t1] = a1
					mem64[a0 + a4] = a1

					a0 = mem64[mp + abi0.EditMesh.verts_z]
					a1 = mem64[stack + frame.nhz]
					a2 = mem64[stack + frame.hz]
					mem64[a0 + t1] = a1
					mem64[a0 + a4] = a2

					// Step (cs, ss) by (cos_dt, sin_dt)
					a0 = mem64[stack + frame.cs]
					a1 = mem64[stack + frame.cos_dt]
					r0 = f64_mul(a0, a1)
					bot_c = r0
					a0 = mem64[stack + frame.ss]
					a1 = mem64[stack + frame.sin_dt]
					r0 = f64_mul(a0, a1)
					a1 = r0
					a0 = bot_c
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.vx] = r0

					a0 = mem64[stack + frame.ss]
					a1 = mem64[stack + frame.cos_dt]
					r0 = f64_mul(a0, a1)
					bot_c = r0
					a0 = mem64[stack + frame.cs]
					a1 = mem64[stack + frame.sin_dt]
					r0 = f64_mul(a0, a1)
					a1 = r0
					a0 = bot_c
					r0 = f64_add(a0, a1)
					mem64[stack + frame.ss] = r0
					t0 = mem64[stack + frame.vx]
					mem64[stack + frame.cs] = t0

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end
				t0 = segs
				t0 <<= 1
				mem32[mp + abi0.EditMesh.vert_count] = t0:32

				// Center bottom & center top vertices
				a0 = mp
				a1 = 0
				a2 = 0
				a3 = mem64[stack + frame.nhz]
				invoke add_vertex
				bot_c = r0

				a0 = mp
				a1 = 0
				a2 = 0
				a3 = mem64[stack + frame.hz]
				invoke add_vertex
				top_c = r0

				// Emit side quads + top & bottom cap triangles
				t0 = 0
				mem64[stack + frame.i] = t0
				while t0 <u segs do
					t1 = t0
					t1 += 1
					if t1 == segs then
						t1 = 0
					end
					// Side quad: (b0=t0, b1=t1, t1+segs, t0+segs)
					a0 = mp
					a1 = t0
					a2 = t1
					a3 = t1
					a3 += segs
					a4 = t0
					a4 += segs
					a5 = abi0.FaceTag.SIDE
					invoke add_quad

					t0 = mem64[stack + frame.i]
					t1 = t0
					t1 += 1
					if t1 == segs then
						t1 = 0
					end
					// Bottom cap (-Z): (bot_c, t1, t0)
					a0 = mp
					a1 = bot_c
					a2 = t1
					a3 = t0
					a4 = abi0.FaceTag.BOTTOM
					invoke add_triangle

					t0 = mem64[stack + frame.i]
					t1 = t0
					t1 += 1
					if t1 == segs then
						t1 = 0
					end
					// Top cap (+Z): (top_c, t0+segs, t1+segs)
					a0 = mp
					a1 = top_c
					a2 = t0
					a2 += segs
					a3 = t1
					a3 += segs
					a4 = abi0.FaceTag.TOP
					invoke add_triangle

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// mesh_make_cone(arg0=*EditMesh, arg1=r_f64, arg2=h_f64, arg3=segs_u64) -> ret0=REGI_OK / error
// Watertight cone centered at origin (segs + 2 verts, 2*segs tris, WT=ok, g=0).
align 4
make_cone:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(hz: u64, nhz: u64, dtheta: u64, vx: u64, vy: u64, i: u64), align 16
			let mp @ abi.s0, rad @ abi.s1, segs @ abi.s2, bot_c @ abi.s3, apex @ abi.s4
			mp = a0
			rad = a1
			segs = a3
			if segs <u 3 then
				segs = 24
			end

			a0 = a2
			movi @a1, fm.F64_HALF
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.hz] = r0
			a0 := r0
			movi @t0, fm.F64_SIGN_MASK
			r0 := a0
			r0 ^= t0
			mem64[stack + frame.nhz] = r0

			a0 = mp
			a1 = segs
			a1 += 4
			a2 = segs
			a2 <<= 1
			a2 += 4
			invoke init
			if r0 == 0 then
				a0 = segs
				r0 = i64_to_f64(a0)
				a1 = r0
				movi @a0, fm.F64_TAU
				r0 = f64_div(a0, a1)
				mem64[stack + frame.dtheta] = r0

				t0 = 0
				mem64[stack + frame.i] = t0
				while t0 <u segs do
					a0 = t0
					r0 = i64_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.dtheta]
					r0 = f64_mul(a0, a1)
					bot_c = r0
					a0 = bot_c
					invoke fm.cos
					a0 := r0
					a1 = rad
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.vx] = r0
					a0 = bot_c
					invoke fm.sin
					a0 := r0
					a1 = rad
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.vy] = r0

					a0 = mp
					a1 = mem64[stack + frame.vx]
					a2 = mem64[stack + frame.vy]
					a3 = mem64[stack + frame.nhz]
					invoke add_vertex

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end

				a0 = mp
				a1 = 0
				a2 = 0
				a3 = mem64[stack + frame.nhz]
				invoke add_vertex
				bot_c = r0

				a0 = mp
				a1 = 0
				a2 = 0
				a3 = mem64[stack + frame.hz]
				invoke add_vertex
				apex = r0

				t0 = 0
				mem64[stack + frame.i] = t0
				while t0 <u segs do
					t1 = t0
					t1 += 1
					if t1 == segs then
						t1 = 0
					end
					// Side triangle: (t0, t1, apex)
					a0 = mp
					a1 = t0
					a2 = t1
					a3 = apex
					a4 = abi0.FaceTag.SIDE
					invoke add_triangle

					t0 = mem64[stack + frame.i]
					t1 = t0
					t1 += 1
					if t1 == segs then
						t1 = 0
					end
					// Bottom cap: (bot_c, t1, t0)
					a0 = mp
					a1 = bot_c
					a2 = t1
					a3 = t0
					a4 = abi0.FaceTag.BOTTOM
					invoke add_triangle

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// mesh_make_sphere(arg0=*EditMesh, arg1=r_f64, arg2=segs_u64, arg3=rings_u64) -> ret0=REGI_OK / error
// Watertight UV sphere centered at origin (poles + (rings-1)*segs verts, WT=ok, g=0).
align 4
make_sphere:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(dtheta: u64, dphi: u64, cos_dt: u64, sin_dt: u64, cs: u64, ss: u64, r_idx: u64, s_idx: u64, ring_r: u64, ring_z: u64, vx: u64, vy: u64, south: u64, north: u64), align 16
			let mp @ abi.s0, rad @ abi.s1, segs @ abi.s2, rings @ abi.s3, tmp @ abi.s4
			mp = a0
			rad = a1
			segs = a2
			rings = a3
			if segs <u 4 then
				segs = 16
			end
			if rings <u 3 then
				rings = 12
			end

			// Capacity: rings * segs + 4 verts, 2 * rings * segs + 4 tris
			t0 = rings
			t0 *= segs
			a1 = t0
			a1 += 4
			a2 = t0
			a2 <<= 1
			a2 += 4
			a0 = mp
			invoke init
			if r0 == 0 then
				// dtheta = 2*pi / segs, dphi = pi / rings
				a0 = segs
				r0 = i64_to_f64(a0)
				a1 = r0
				movi @a0, fm.F64_TAU
				r0 = f64_div(a0, a1)
				mem64[stack + frame.dtheta] = r0
				a0 := r0
				invoke fm.cos
				mem64[stack + frame.cos_dt] = r0
				a0 = mem64[stack + frame.dtheta]
				invoke fm.sin
				mem64[stack + frame.sin_dt] = r0

				a0 = rings
				r0 = i64_to_f64(a0)
				a1 = r0
				movi @a0, fm.F64_PI
				r0 = f64_div(a0, a1)
				mem64[stack + frame.dphi] = r0

				// South pole (0, 0, -rad) -> idx 0
				a0 = rad
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				a3 = r0
				a0 = mp
				a1 = 0
				a2 = 0
				invoke add_vertex
				mem64[stack + frame.south] = r0

				// Intermediate latitude rings r = 1 .. rings-1 (from south toward north: phi = pi - r*dphi)
				t0 = 1
				mem64[stack + frame.r_idx] = t0
				while t0 <u rings do
					a0 = t0
					r0 = i64_to_f64(a0)
					a0 := r0
					a1 = mem64[stack + frame.dphi]
					r0 = f64_mul(a0, a1)
					a1 = r0
					movi @a0, fm.F64_PI
					r0 = f64_sub(a0, a1)
					tmp = r0                // phi in (0, pi)

					a0 = tmp
					invoke fm.sin
					a0 := r0
					a1 = rad
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.ring_r] = r0

					a0 = tmp
					invoke fm.cos
					a0 := r0
					a1 = rad
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.ring_z] = r0

					movi @t0, fm.F64_ONE
					mem64[stack + frame.cs] = t0
					t0 = 0
					mem64[stack + frame.ss] = t0
					t1 = 0
					mem64[stack + frame.s_idx] = t1
					while t1 <u segs do
						a0 = mem64[stack + frame.cs]
						a1 = mem64[stack + frame.ring_r]
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.vx] = r0
						a0 = mem64[stack + frame.ss]
						a1 = mem64[stack + frame.ring_r]
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.vy] = r0

						a0 = mp
						a1 = mem64[stack + frame.vx]
						a2 = mem64[stack + frame.vy]
						a3 = mem64[stack + frame.ring_z]
						invoke add_vertex

						// Step (cs, ss) by (cos_dt, sin_dt): O(1) hardware FP instead of sin/cos per vertex!
						a0 = mem64[stack + frame.cs]
						a1 = mem64[stack + frame.cos_dt]
						r0 = f64_mul(a0, a1)
						tmp = r0
						a0 = mem64[stack + frame.ss]
						a1 = mem64[stack + frame.sin_dt]
						r0 = f64_mul(a0, a1)
						a1 = r0
						a0 = tmp
						r0 = f64_sub(a0, a1)
						mem64[stack + frame.vx] = r0    // next_cs

						a0 = mem64[stack + frame.ss]
						a1 = mem64[stack + frame.cos_dt]
						r0 = f64_mul(a0, a1)
						tmp = r0
						a0 = mem64[stack + frame.cs]
						a1 = mem64[stack + frame.sin_dt]
						r0 = f64_mul(a0, a1)
						a1 = r0
						a0 = tmp
						r0 = f64_add(a0, a1)
						mem64[stack + frame.ss] = r0
						t0 = mem64[stack + frame.vx]
						mem64[stack + frame.cs] = t0

						t1 = mem64[stack + frame.s_idx]
						t1 += 1
						mem64[stack + frame.s_idx] = t1
					end

					t0 = mem64[stack + frame.r_idx]
					t0 += 1
					mem64[stack + frame.r_idx] = t0
				end

				// North pole (0, 0, +rad)
				a0 = mp
				a1 = 0
				a2 = 0
				a3 = rad
				invoke add_vertex
				mem64[stack + frame.north] = r0

				// South cap triangles: (south, 1+next, 1+s)
				t1 = 0
				mem64[stack + frame.s_idx] = t1
				while t1 <u segs do
					t0 = t1
					t0 += 1
					if t0 == segs then
						t0 = 0
					end
					a0 = mp
					a1 = mem64[stack + frame.south]
					a2 = t0
					a2 += 1
					a3 = t1
					a3 += 1
					a4 = abi0.FaceTag.SIDE
					invoke add_triangle

					t1 = mem64[stack + frame.s_idx]
					t1 += 1
					mem64[stack + frame.s_idx] = t1
				end

				// Middle latitude quads between ring r and r+1 (r = 0 .. rings-3)
				t0 = 0
				mem64[stack + frame.r_idx] = t0
				tmp = rings
				tmp -= 2
				while t0 <u tmp do
					t1 = 0
					mem64[stack + frame.s_idx] = t1
					while t1 <u segs do
						// base0 = 1 + r*segs, base1 = base0 + segs
						a1 = mem64[stack + frame.r_idx]
						a1 *= segs
						a1 += 1
						a2 = t1
						a2 += 1
						if a2 == segs then
							a2 = 0
						end
						// Quad: (base0+s, base0+s_next, base1+s_next, base1+s)
						a0 = mp
						a3 = a1
						a3 += segs
						a4 = a3
						a4 += t1            // base1 + s
						a3 += a2            // base1 + s_next
						a2 += a1            // base0 + s_next
						a1 += t1            // base0 + s
						a5 = abi0.FaceTag.SIDE
						invoke add_quad

						t1 = mem64[stack + frame.s_idx]
						t1 += 1
						mem64[stack + frame.s_idx] = t1
					end
					t0 = mem64[stack + frame.r_idx]
					t0 += 1
					mem64[stack + frame.r_idx] = t0
				end

				// North cap triangles: (north, last_base+s, last_base+s_next)
				tmp = rings
				tmp -= 2
				tmp *= segs
				tmp += 1
				t1 = 0
				mem64[stack + frame.s_idx] = t1
				while t1 <u segs do
					t0 = t1
					t0 += 1
					if t0 == segs then
						t0 = 0
					end
					a0 = mp
					a1 = mem64[stack + frame.north]
					a2 = tmp
					a2 += t1
					a3 = tmp
					a3 += t0
					a4 = abi0.FaceTag.SIDE
					invoke add_triangle

					t1 = mem64[stack + frame.s_idx]
					t1 += 1
					mem64[stack + frame.s_idx] = t1
				end
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// make_pipe(arg0=*EditMesh, arg1=r_outer_f64, arg2=r_inner_f64, arg3=h_f64, arg4=segs_u64) -> ret0=REGI_OK|err
// Watertight hollow cylinder centered at origin (z in [-h/2, +h/2], 0 < r_inner < r_outer, segs >= 3, genus=1, WT=ok).
align 4
make_pipe:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(hz: u64, nhz: u64, dtheta: u64, cth: u64, sth: u64, i: u64, ok: u64), align 16
			let mp @ abi.s0, rout @ abi.s1, rin @ abi.s2, segs @ abi.s3, tmp @ abi.s4
			mp = a0
			rout = a1
			rin = a2
			mem64[stack + frame.hz] = a3            // hold h temporarily
			segs = a4
			if segs == 0 then
				segs = 24
			end
			t0 = 1
			mem64[stack + frame.ok] = t0

			// Validate segs >= 3, rin > 0, rout > rin, h > 0
			if segs <u 3 then
				t0 = 0
				mem64[stack + frame.ok] = t0
			end
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = rin
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = rout
				a1 = rin
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = mem64[stack + frame.hz]
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end

			t0 = mem64[stack + frame.ok]
			if t0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				a0 = mem64[stack + frame.hz]
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.hz] = r0
				a0 := r0
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				mem64[stack + frame.nhz] = r0

				// 4*segs verts, 8*segs tris
				a0 = mp
				a1 = segs
				a1 <<= 2
				a1 += 4
				a2 = segs
				a2 <<= 3
				a2 += 4
				invoke init
				if r0 == 0 then
					a0 = segs
					r0 = i64_to_f64(a0)
					a1 = r0
					movi @a0, fm.F64_TAU
					r0 = f64_div(a0, a1)
					mem64[stack + frame.dtheta] = r0

					// Emit 4 rings: [0..S-1]=ob, [S..2S-1]=ot, [2S..3S-1]=ib, [3S..4S-1]=it
					t0 = 0
					mem64[stack + frame.i] = t0
					while t0 <u segs do
						a0 = t0
						r0 = i64_to_f64(a0)
						a0 := r0
						a1 = mem64[stack + frame.dtheta]
						r0 = f64_mul(a0, a1)
						tmp = r0
						a0 = tmp
						invoke fm.cos
						mem64[stack + frame.cth] = r0
						a0 = tmp
						invoke fm.sin
						mem64[stack + frame.sth] = r0

						// Outer x, y
						a0 = mem64[stack + frame.cth]
						a1 = rout
						r0 = f64_mul(a0, a1)
						tmp = r0                    // ox
						t0 = mem64[stack + frame.i]
						t1 = t0
						t1 <<= 3
						a4 = t0
						a4 += segs
						a4 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						mem64[a0 + t1] = tmp
						mem64[a0 + a4] = tmp

						a0 = mem64[stack + frame.sth]
						a1 = rout
						r0 = f64_mul(a0, a1)
						tmp = r0                    // oy
						t0 = mem64[stack + frame.i]
						t1 = t0
						t1 <<= 3
						a4 = t0
						a4 += segs
						a4 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						mem64[a0 + t1] = tmp
						mem64[a0 + a4] = tmp

						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a1 = mem64[stack + frame.nhz]
						a2 = mem64[stack + frame.hz]
						mem64[a0 + t1] = a1
						mem64[a0 + a4] = a2

						// Inner x, y (ring 2 = 2*S + i, ring 3 = 3*S + i)
						a0 = mem64[stack + frame.cth]
						a1 = rin
						r0 = f64_mul(a0, a1)
						tmp = r0                    // ix
						t0 = mem64[stack + frame.i]
						t1 = segs
						t1 <<= 1
						t1 += t0
						a4 = t1
						a4 += segs
						t1 <<= 3
						a4 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						mem64[a0 + t1] = tmp
						mem64[a0 + a4] = tmp

						a0 = mem64[stack + frame.sth]
						a1 = rin
						r0 = f64_mul(a0, a1)
						tmp = r0                    // iy
						t0 = mem64[stack + frame.i]
						t1 = segs
						t1 <<= 1
						t1 += t0
						a4 = t1
						a4 += segs
						t1 <<= 3
						a4 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						mem64[a0 + t1] = tmp
						mem64[a0 + a4] = tmp

						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a1 = mem64[stack + frame.nhz]
						a2 = mem64[stack + frame.hz]
						mem64[a0 + t1] = a1
						mem64[a0 + a4] = a2

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
					end
					t0 = segs
					t0 <<= 2
					mem32[mp + abi0.EditMesh.vert_count] = t0:32

					// Emit 4 quads per segment: outer wall, inner wall, top annulus, bottom annulus
					t0 = 0
					mem64[stack + frame.i] = t0
					while t0 <u segs do
						tmp = t0
						tmp += 1
						if tmp == segs then
							tmp = 0
						end
						// 1. Outer wall: (ob[i], ob[j], ot[j], ot[i])
						a0 = mp
						a1 = t0
						a2 = tmp
						a3 = tmp
						a3 += segs
						a4 = t0
						a4 += segs
						a5 = abi0.FaceTag.SIDE
						invoke add_quad

						// 2. Inner wall: (ib[j], ib[i], it[i], it[j])
						t0 = mem64[stack + frame.i]
						t1 = segs
						t1 <<= 1                    // 2*S
						a0 = mp
						a1 = t1
						a1 += tmp                   // ib[j]
						a2 = t1
						a2 += t0                    // ib[i]
						a3 = a2
						a3 += segs                  // it[i]
						a4 = a1
						a4 += segs                  // it[j]
						a5 = abi0.FaceTag.HOLE
						invoke add_quad

						// 3. Top annulus (+Z): (ot[i], ot[j], it[j], it[i])
						t0 = mem64[stack + frame.i]
						t1 = segs
						t1 <<= 1
						t1 += segs                  // 3*S
						a0 = mp
						a1 = t0
						a1 += segs                  // ot[i]
						a2 = tmp
						a2 += segs                  // ot[j]
						a3 = t1
						a3 += tmp                   // it[j]
						a4 = t1
						a4 += t0                    // it[i]
						a5 = abi0.FaceTag.TOP
						invoke add_quad

						// 4. Bottom annulus (-Z): (ob[j], ob[i], ib[i], ib[j])
						t0 = mem64[stack + frame.i]
						t1 = segs
						t1 <<= 1                    // 2*S
						a0 = mp
						a1 = tmp                    // ob[j]
						a2 = t0                     // ob[i]
						a3 = t1
						a3 += t0                    // ib[i]
						a4 = t1
						a4 += tmp                   // ib[j]
						a5 = abi0.FaceTag.BOTTOM
						invoke add_quad

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
					end
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// make_loft(arg0=*EditMesh, arg1=r0_f64, arg2=r1_f64, arg3=h_f64, arg4=segs_u64) -> ret0=REGI_OK|err
// Watertight tapered frustum centered at origin (z in [-h/2, +h/2], r0>0, r1>0, h>0, segs>=3, WT=ok, g=0).
align 4
make_loft:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(hz: u64, nhz: u64, dtheta: u64, cth: u64, sth: u64, i: u64, ok: u64, bot_c: u64, top_c: u64), align 16
			let mp @ abi.s0, rad0 @ abi.s1, rad1 @ abi.s2, segs @ abi.s3, tmp @ abi.s4
			mp = a0
			rad0 = a1
			rad1 = a2
			mem64[stack + frame.hz] = a3
			segs = a4
			if segs == 0 then
				segs = 24
			end
			t0 = 1
			mem64[stack + frame.ok] = t0
			if segs <u 3 then
				t0 = 0
				mem64[stack + frame.ok] = t0
			end
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = rad0
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = rad1
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = mem64[stack + frame.hz]
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end

			t0 = mem64[stack + frame.ok]
			if t0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				a0 = mem64[stack + frame.hz]
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.hz] = r0
				a0 := r0
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				mem64[stack + frame.nhz] = r0

				a0 = mp
				a1 = segs
				a1 <<= 1
				a1 += 4
				a2 = segs
				a2 <<= 2
				a2 += 4
				invoke init
				if r0 == 0 then
					a0 = segs
					r0 = i64_to_f64(a0)
					a1 = r0
					movi @a0, fm.F64_TAU
					r0 = f64_div(a0, a1)
					mem64[stack + frame.dtheta] = r0

					t0 = 0
					mem64[stack + frame.i] = t0
					while t0 <u segs do
						a0 = t0
						r0 = i64_to_f64(a0)
						a0 := r0
						a1 = mem64[stack + frame.dtheta]
						r0 = f64_mul(a0, a1)
						tmp = r0
						a0 = tmp
						invoke fm.cos
						mem64[stack + frame.cth] = r0
						a0 = tmp
						invoke fm.sin
						mem64[stack + frame.sth] = r0

						// Bottom ring (r0, -hz)
						a0 = mem64[stack + frame.cth]
						a1 = rad0
						r0 = f64_mul(a0, a1)
						a1 = r0
						t0 = mem64[stack + frame.i]
						t1 = t0
						t1 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						mem64[a0 + t1] = a1

						a0 = mem64[stack + frame.sth]
						a1 = rad0
						r0 = f64_mul(a0, a1)
						a1 = r0
						t0 = mem64[stack + frame.i]
						t1 = t0
						t1 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						mem64[a0 + t1] = a1

						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a1 = mem64[stack + frame.nhz]
						mem64[a0 + t1] = a1

						// Top ring (r1, +hz)
						a0 = mem64[stack + frame.cth]
						a1 = rad1
						r0 = f64_mul(a0, a1)
						a1 = r0
						t0 = mem64[stack + frame.i]
						t1 = t0
						t1 += segs
						t1 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						mem64[a0 + t1] = a1

						a0 = mem64[stack + frame.sth]
						a1 = rad1
						r0 = f64_mul(a0, a1)
						a1 = r0
						t0 = mem64[stack + frame.i]
						t1 = t0
						t1 += segs
						t1 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						mem64[a0 + t1] = a1

						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a1 = mem64[stack + frame.hz]
						mem64[a0 + t1] = a1

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
					end
					t0 = segs
					t0 <<= 1
					mem32[mp + abi0.EditMesh.vert_count] = t0:32

					a0 = mp
					a1 = 0
					a2 = 0
					a3 = mem64[stack + frame.nhz]
					invoke add_vertex
					mem64[stack + frame.bot_c] = r0

					a0 = mp
					a1 = 0
					a2 = 0
					a3 = mem64[stack + frame.hz]
					invoke add_vertex
					mem64[stack + frame.top_c] = r0

					t0 = 0
					mem64[stack + frame.i] = t0
					while t0 <u segs do
						tmp = t0
						tmp += 1
						if tmp == segs then
							tmp = 0
						end
						// Side quad: (b0, b1, t1, t0)
						a0 = mp
						a1 = t0
						a2 = tmp
						a3 = tmp
						a3 += segs
						a4 = t0
						a4 += segs
						a5 = abi0.FaceTag.SIDE
						invoke add_quad

						t0 = mem64[stack + frame.i]
						// Bottom cap: (bot_c, b1, b0)
						a0 = mp
						a1 = mem64[stack + frame.bot_c]
						a2 = tmp
						a3 = t0
						a4 = abi0.FaceTag.BOTTOM
						invoke add_triangle

						t0 = mem64[stack + frame.i]
						// Top cap: (top_c, t0, t1)
						a0 = mp
						a1 = mem64[stack + frame.top_c]
						a2 = t0
						a2 += segs
						a3 = tmp
						a3 += segs
						a4 = abi0.FaceTag.TOP
						invoke add_triangle

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
					end
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// make_gear(arg0=*EditMesh, arg1=teeth_u64, arg2=module_f64, arg3=h_f64, arg4=bore_r_f64) -> ret0=REGI_OK|err
// Watertight involute-style trapezoidal spur gear (teeth>=6, module>0, h>0, tooth 0 centered on +X,
// r_p = m*z/2, r_tip = r_p + m, r_root = r_p - 1.25*m, optional bore_r in (0, r_root - 1e-6), WT=ok, g=0|1).
align 4
make_gear:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(mod_f: u64, hz: u64, nhz: u64, bore: u64, r_tip: u64, r_root: u64, dphi: u64, phi_k: u64, ang: u64, cth: u64, sth: u64, cur_r: u64, k: u64, sub: u64, nverts: u64, has_bore: u64, ok: u64, bot_c: u64, top_c: u64), align 16
			let mp @ abi.s0, teeth @ abi.s1, nring @ abi.s2, idx @ abi.s3, tmp @ abi.s4
			mp = a0
			teeth = a1
			mem64[stack + frame.mod_f] = a2
			mem64[stack + frame.hz] = a3
			mem64[stack + frame.bore] = a4
			t0 = 1
			mem64[stack + frame.ok] = t0
			t0 = 0
			mem64[stack + frame.has_bore] = t0

			if teeth <u 6 then
				t0 = 0
				mem64[stack + frame.ok] = t0
			end
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = mem64[stack + frame.mod_f]
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = mem64[stack + frame.hz]
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = mem64[stack + frame.bore]
				a1 = 0
				r0 = f64_cmp_lt(a0, a1)
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end

			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				// r_p = module * teeth * 0.5; r_tip = r_p + module; r_root = r_p - 1.25 * module
				a0 = teeth
				r0 = i64_to_f64(a0)
				a0 := r0
				a1 = mem64[stack + frame.mod_f]
				r0 = f64_mul(a0, a1)
				a0 := r0
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				tmp = r0                            // r_p

				a0 = tmp
				a1 = mem64[stack + frame.mod_f]
				r0 = f64_add(a0, a1)
				mem64[stack + frame.r_tip] = r0

				a0 = mem64[stack + frame.mod_f]
				movi @a1, F64_1P25
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = tmp
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.r_root] = r0

				// Check optional bore_r: if bore > 0 then require bore < r_root - 1e-6
				a0 = mem64[stack + frame.bore]
				a1 = 0
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					a0 = mem64[stack + frame.r_root]
					movi @a1, F64_1E_6
					r0 = f64_sub(a0, a1)
					a1 = r0
					a0 = mem64[stack + frame.bore]
					r0 = f64_cmp_lt(a0, a1)
					if r0 == 0 then
						t0 = 0
						mem64[stack + frame.ok] = t0
					else
						t0 = 1
						mem64[stack + frame.has_bore] = t0
					end
				end
			end

			t0 = mem64[stack + frame.ok]
			if t0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				a0 = mem64[stack + frame.hz]
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.hz] = r0
				a0 := r0
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				mem64[stack + frame.nhz] = r0

				// nring = 4 * teeth
				nring = teeth
				nring <<= 2

				// Capacity: with bore -> 4*nring verts, 8*nring tris; without -> 2*nring+2 verts, 4*nring tris
				t0 = mem64[stack + frame.has_bore]
				if t0 ~= 0 then
					a1 = nring
					a1 <<= 2
					a1 += 4
					a2 = nring
					a2 <<= 3
					a2 += 4
				else
					a1 = nring
					a1 <<= 1
					a1 += 4
					a2 = nring
					a2 <<= 2
					a2 += 4
				end
				a0 = mp
				invoke init
				if r0 == 0 then
					// dphi = 2*pi / teeth
					a0 = teeth
					r0 = i64_to_f64(a0)
					a1 = r0
					movi @a0, fm.F64_TAU
					r0 = f64_div(a0, a1)
					mem64[stack + frame.dphi] = r0

					// Generate outer rings (0..nring-1 bottom, nring..2*nring-1 top) and optional inner bore rings (2*nring..4*nring-1)
					t0 = 0
					mem64[stack + frame.k] = t0
					while t0 <u teeth do
						a0 = t0
						r0 = i64_to_f64(a0)
						a0 := r0
						a1 = mem64[stack + frame.dphi]
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.phi_k] = r0

						t1 = 0
						mem64[stack + frame.sub] = t1
						while t1 <u 4 do
							// sub=0: phi_k - 0.30*dphi (r_root)
							// sub=1: phi_k - 0.16*dphi (r_tip)
							// sub=2: phi_k + 0.16*dphi (r_tip)
							// sub=3: phi_k + 0.30*dphi (r_root)
							match t1
								when 0 then
									a0 = mem64[stack + frame.dphi]
									movi @a1, F64_0P30
									r0 = f64_mul(a0, a1)
									a1 = r0
									a0 = mem64[stack + frame.phi_k]
									r0 = f64_sub(a0, a1)
									mem64[stack + frame.ang] = r0
									t0 = mem64[stack + frame.r_root]
									mem64[stack + frame.cur_r] = t0
								when 1 then
									a0 = mem64[stack + frame.dphi]
									movi @a1, F64_0P16
									r0 = f64_mul(a0, a1)
									a1 = r0
									a0 = mem64[stack + frame.phi_k]
									r0 = f64_sub(a0, a1)
									mem64[stack + frame.ang] = r0
									t0 = mem64[stack + frame.r_tip]
									mem64[stack + frame.cur_r] = t0
								when 2 then
									a0 = mem64[stack + frame.dphi]
									movi @a1, F64_0P16
									r0 = f64_mul(a0, a1)
									a0 := r0
									a1 = mem64[stack + frame.phi_k]
									r0 = f64_add(a0, a1)
									mem64[stack + frame.ang] = r0
									t0 = mem64[stack + frame.r_tip]
									mem64[stack + frame.cur_r] = t0
								else
									a0 = mem64[stack + frame.dphi]
									movi @a1, F64_0P30
									r0 = f64_mul(a0, a1)
									a0 := r0
									a1 = mem64[stack + frame.phi_k]
									r0 = f64_add(a0, a1)
									mem64[stack + frame.ang] = r0
									t0 = mem64[stack + frame.r_root]
									mem64[stack + frame.cur_r] = t0
							end

							a0 = mem64[stack + frame.ang]
							invoke fm.cos
							mem64[stack + frame.cth] = r0
							a0 = mem64[stack + frame.ang]
							invoke fm.sin
							mem64[stack + frame.sth] = r0

							idx = mem64[stack + frame.k]
							idx <<= 2
							t1 = mem64[stack + frame.sub]
							idx += t1

							// Outer bottom [idx] & outer top [idx + nring]
							a0 = mem64[stack + frame.cth]
							a1 = mem64[stack + frame.cur_r]
							r0 = f64_mul(a0, a1)
							a1 = r0
							t0 = idx
							t0 <<= 3
							a4 = idx
							a4 += nring
							a4 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							mem64[a0 + t0] = a1
							mem64[a0 + a4] = a1

							a0 = mem64[stack + frame.sth]
							a1 = mem64[stack + frame.cur_r]
							r0 = f64_mul(a0, a1)
							a1 = r0
							t0 = idx
							t0 <<= 3
							a4 = idx
							a4 += nring
							a4 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							mem64[a0 + t0] = a1
							mem64[a0 + a4] = a1

							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a1 = mem64[stack + frame.nhz]
							a2 = mem64[stack + frame.hz]
							mem64[a0 + t0] = a1
							mem64[a0 + a4] = a2

							// Optional inner bore rings [2*nring + idx] & [3*nring + idx] on exact same ray!
							t0 = mem64[stack + frame.has_bore]
							if t0 ~= 0 then
								a0 = mem64[stack + frame.cth]
								a1 = mem64[stack + frame.bore]
								r0 = f64_mul(a0, a1)
								a1 = r0
								t0 = nring
								t0 <<= 1
								t0 += idx
								a4 = t0
								a4 += nring
								t0 <<= 3
								a4 <<= 3
								a0 = mem64[mp + abi0.EditMesh.verts_x]
								mem64[a0 + t0] = a1
								mem64[a0 + a4] = a1

								a0 = mem64[stack + frame.sth]
								a1 = mem64[stack + frame.bore]
								r0 = f64_mul(a0, a1)
								a1 = r0
								t0 = nring
								t0 <<= 1
								t0 += idx
								a4 = t0
								a4 += nring
								t0 <<= 3
								a4 <<= 3
								a0 = mem64[mp + abi0.EditMesh.verts_y]
								mem64[a0 + t0] = a1
								mem64[a0 + a4] = a1

								a0 = mem64[mp + abi0.EditMesh.verts_z]
								a1 = mem64[stack + frame.nhz]
								a2 = mem64[stack + frame.hz]
								mem64[a0 + t0] = a1
								mem64[a0 + a4] = a2
							end

							t1 = mem64[stack + frame.sub]
							t1 += 1
							mem64[stack + frame.sub] = t1
						end

						t0 = mem64[stack + frame.k]
						t0 += 1
						mem64[stack + frame.k] = t0
					end

					t0 = mem64[stack + frame.has_bore]
					if t0 ~= 0 then
						t1 = nring
						t1 <<= 2
						mem32[mp + abi0.EditMesh.vert_count] = t1:32

						idx = 0
						while idx <u nring do
							tmp = idx
							tmp += 1
							if tmp == nring then
								tmp = 0
							end
							// Outer wall
							a0 = mp
							a1 = idx
							a2 = tmp
							a3 = tmp
							a3 += nring
							a4 = idx
							a4 += nring
							a5 = abi0.FaceTag.SIDE
							invoke add_quad

							// Inner bore wall
							t1 = nring
							t1 <<= 1
							a0 = mp
							a1 = t1
							a1 += tmp
							a2 = t1
							a2 += idx
							a3 = a2
							a3 += nring
							a4 = a1
							a4 += nring
							a5 = abi0.FaceTag.HOLE
							invoke add_quad

							// Top annular face
							t1 = nring
							t1 <<= 1
							t1 += nring
							a0 = mp
							a1 = idx
							a1 += nring
							a2 = tmp
							a2 += nring
							a3 = t1
							a3 += tmp
							a4 = t1
							a4 += idx
							a5 = abi0.FaceTag.TOP
							invoke add_quad

							// Bottom annular face
							t1 = nring
							t1 <<= 1
							a0 = mp
							a1 = tmp
							a2 = idx
							a3 = t1
							a3 += idx
							a4 = t1
							a4 += tmp
							a5 = abi0.FaceTag.BOTTOM
							invoke add_quad

							idx += 1
						end
					else
						t1 = nring
						t1 <<= 1
						mem32[mp + abi0.EditMesh.vert_count] = t1:32

						a0 = mp
						a1 = 0
						a2 = 0
						a3 = mem64[stack + frame.nhz]
						invoke add_vertex
						mem64[stack + frame.bot_c] = r0

						a0 = mp
						a1 = 0
						a2 = 0
						a3 = mem64[stack + frame.hz]
						invoke add_vertex
						mem64[stack + frame.top_c] = r0

						idx = 0
						while idx <u nring do
							tmp = idx
							tmp += 1
							if tmp == nring then
								tmp = 0
							end
							// Outer side wall
							a0 = mp
							a1 = idx
							a2 = tmp
							a3 = tmp
							a3 += nring
							a4 = idx
							a4 += nring
							a5 = abi0.FaceTag.SIDE
							invoke add_quad

							// Bottom cap
							a0 = mp
							a1 = mem64[stack + frame.bot_c]
							a2 = tmp
							a3 = idx
							a4 = abi0.FaceTag.BOTTOM
							invoke add_triangle

							// Top cap
							a0 = mp
							a1 = mem64[stack + frame.top_c]
							a2 = idx
							a2 += nring
							a3 = tmp
							a3 += nring
							a4 = abi0.FaceTag.TOP
							invoke add_triangle

							idx += 1
						end
					end
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// make_revolve(arg0=*EditMesh, arg1=*f64 pts_rz_pairs, arg2=npts, arg3=segs) -> ret0=REGI_OK|err
// Watertight solid of revolution around Z-axis from 2D (r, z) profile (npts>=3, segs>=3).
// Merges pole vertices (r <= 1e-9) cleanly with zero degenerate triangles; normalizes winding to outward CCW!
align 4
make_revolve:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(in_pts: u64, npts: u64, work_p: u64, work_sz: u64, rbase_p: u64, pole_p: u64, nc: u64, nrings: u64, npoles: u64, dtheta: u64, area2: u64, cur_r: u64, cur_z: u64, ang: u64, vx: u64, k: u64, kn: u64, s: u64, sn: u64, rc: i64), align 16
			let mp @ abi.s0, segs @ abi.s1, pts @ abi.s2, i @ abi.s3, j @ abi.s4
			mp = a0
			mem64[stack + frame.in_pts] = a1
			mem64[stack + frame.npts] = a2
			segs = a3
			if segs == 0 then
				segs = 24
			end
			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0
			t0 = 0
			mem64[stack + frame.work_p] = t0
			mem64[stack + frame.work_sz] = t0

			if a1 == 0 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.rc] = t0
			elseif a2 <u 3 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.rc] = t0
			elseif segs <u 3 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.rc] = t0
			else
				// Allocate work buffer: pts_copy (npts*16) + rbase (npts*4) + is_pole (npts*4)
				a0 = a2
				a0 <<= 4
				t0 = a2
				t0 <<= 3
				a0 += t0
				a0 += 4095
				movi @a1, 0xFFFFFFFFFFFFF000
				a0 &= a1
				mem64[stack + frame.work_sz] = a0
				invoke vm.alloc_rw
				if r0 == 0 then
					t0 = abi0.REGI_ERR_OOM
					mem64[stack + frame.rc] = t0
				else
					mem64[stack + frame.work_p] = r0
					pts = r0
					t0 = mem64[stack + frame.npts]
					t0 <<= 4
					a0 = pts
					a0 += t0
					mem64[stack + frame.rbase_p] = a0
					t0 = mem64[stack + frame.npts]
					t0 <<= 2
					a0 += t0
					mem64[stack + frame.pole_p] = a0

					// Copy & clean profile points: reject r < -1e-9, snap r <= 1e-9 to 0, dedupe consecutive
					i = 0
					j = 0                           // nc
					t1 = mem64[stack + frame.npts]
					while i <u t1 do
						a0 = mem64[stack + frame.in_pts]
						t0 = i
						t0 <<= 4
						a0 += t0
						a1 = mem64[a0 + 0]          // r
						a2 = mem64[a0 + 8]          // z
						mem64[stack + frame.cur_r] = a1
						mem64[stack + frame.cur_z] = a2

						a0 = a1
						movi @a1, F64_NEG_1E_9
						r0 = f64_cmp_lt(a0, a1)
						if r0 ~= 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.rc] = t0
							break
						end
						a0 = mem64[stack + frame.cur_r]
						movi @a1, F64_1E_9
						r0 = f64_cmp_le(a0, a1)
						if r0 ~= 0 then
							t0 = 0
							mem64[stack + frame.cur_r] = t0
						end

						// Skip if duplicate of previous cleaned point
						t0 = 0
						if j >u 0 then
							a2 = j
							a2 -= 1
							a2 <<= 4
							a2 += pts
							a0 = mem64[a2 + 0]
							a1 = mem64[stack + frame.cur_r]
							r0 = f64_sub(a0, a1)
							a0 := r0
							r0 := a0
							r0 <<= 1
							r0 >>= 1
							a0 := r0
							movi @a1, F64_1E_9
							r0 = f64_cmp_le(a0, a1)
							if r0 ~= 0 then
								a2 = j
								a2 -= 1
								a2 <<= 4
								a2 += pts
								a0 = mem64[a2 + 8]
								a1 = mem64[stack + frame.cur_z]
								r0 = f64_sub(a0, a1)
								a0 := r0
								r0 := a0
								r0 <<= 1
								r0 >>= 1
								a0 := r0
								movi @a1, F64_1E_9
								r0 = f64_cmp_le(a0, a1)
								if r0 ~= 0 then
									t0 = 1
								end
							end
						end
						if t0 == 0 then
							a2 = j
							a2 <<= 4
							a2 += pts
							a0 = mem64[stack + frame.cur_r]
							a1 = mem64[stack + frame.cur_z]
							mem64[a2 + 0] = a0
							mem64[a2 + 8] = a1
							j += 1
						end
						i += 1
						t1 = mem64[stack + frame.npts]
					end

					// Drop trailing point if it duplicates point 0
					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						if j >u 1 then
							a2 = j
							a2 -= 1
							a2 <<= 4
							a2 += pts
							a0 = mem64[a2 + 0]
							a1 = mem64[pts + 0]
							r0 = f64_sub(a0, a1)
							a0 := r0
							r0 := a0
							r0 <<= 1
							r0 >>= 1
							a0 := r0
							movi @a1, F64_1E_9
							r0 = f64_cmp_le(a0, a1)
							if r0 ~= 0 then
								a2 = j
								a2 -= 1
								a2 <<= 4
								a2 += pts
								a0 = mem64[a2 + 8]
								a1 = mem64[pts + 8]
								r0 = f64_sub(a0, a1)
								a0 := r0
								r0 := a0
								r0 <<= 1
								r0 >>= 1
								a0 := r0
								movi @a1, F64_1E_9
								r0 = f64_cmp_le(a0, a1)
								if r0 ~= 0 then
									j -= 1
								end
							end
						end
						mem64[stack + frame.nc] = j
						if j <u 3 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.rc] = t0
						end
					end

					// Compute signed 2D area A2 = sum (r_i*z_next - r_next*z_i)
					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						t0 = 0
						mem64[stack + frame.area2] = t0
						i = 0
						j = mem64[stack + frame.nc]
						while i <u j do
							t0 = i
							t0 += 1
							if t0 == j then
								t0 = 0
							end
							mem64[stack + frame.kn] = t0
							a2 = i
							a2 <<= 4
							a2 += pts
							a3 = t0
							a3 <<= 4
							a3 += pts
							a0 = mem64[a2 + 0]
							a1 = mem64[a3 + 8]
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.cur_r] = r0
							a2 = i
							a2 <<= 4
							a2 += pts
							a3 = mem64[stack + frame.kn]
							a3 <<= 4
							a3 += pts
							a0 = mem64[a3 + 0]
							a1 = mem64[a2 + 8]
							r0 = f64_mul(a0, a1)
							a1 = r0
							a0 = mem64[stack + frame.cur_r]
							r0 = f64_sub(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.area2]
							r0 = f64_add(a0, a1)
							mem64[stack + frame.area2] = r0
							i += 1
							j = mem64[stack + frame.nc]
						end

						a0 = mem64[stack + frame.area2]
						r0 := a0
						r0 <<= 1
						r0 >>= 1
						a0 := r0
						movi @a1, F64_1E_18
						r0 = f64_cmp_le(a0, a1)
						if r0 ~= 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.rc] = t0
						else
							// If A2 < 0, reverse pts[0..nc-1] so normals point outward!
							a0 = mem64[stack + frame.area2]
							a1 = 0
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								i = 0
								j = mem64[stack + frame.nc]
								j -= 1
								while i <u j do
									a2 = i
									a2 <<= 4
									a2 += pts
									a3 = j
									a3 <<= 4
									a3 += pts
									t0 = mem64[a2 + 0]
									t1 = mem64[a3 + 0]
									mem64[a2 + 0] = t1
									mem64[a3 + 0] = t0
									t0 = mem64[a2 + 8]
									t1 = mem64[a3 + 8]
									mem64[a2 + 8] = t1
									mem64[a3 + 8] = t0
									i += 1
									j -= 1
								end
							end
						end
					end

					// Mark poles & count rings/poles, then init EditMesh
					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						t0 = 0
						mem64[stack + frame.nrings] = t0
						mem64[stack + frame.npoles] = t0
						i = 0
						j = mem64[stack + frame.nc]
						while i <u j do
							a2 = i
							a2 <<= 4
							a2 += pts
							a0 = mem64[a2 + 0]
							movi @a1, F64_1E_9
							r0 = f64_cmp_le(a0, a1)
							a3 = mem64[stack + frame.pole_p]
							a2 = i
							a2 <<= 2
							if r0 ~= 0 then
								t0 = 1
								mem32[a3 + a2] = t0:32
								t0 = mem64[stack + frame.npoles]
								t0 += 1
								mem64[stack + frame.npoles] = t0
							else
								t0 = 0
								mem32[a3 + a2] = t0:32
								t0 = mem64[stack + frame.nrings]
								t0 += 1
								mem64[stack + frame.nrings] = t0
							end
							i += 1
							j = mem64[stack + frame.nc]
						end

						t0 = mem64[stack + frame.nrings]
						if t0 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.rc] = t0
						else
							a1 = t0
							a1 *= segs
							t1 = mem64[stack + frame.npoles]
							a1 += t1
							a1 += 4
							a2 = mem64[stack + frame.nc]
							a2 *= segs
							a2 <<= 1
							a2 += 4
							a0 = mp
							invoke init
							if r0 ~= 0 then
								mem64[stack + frame.rc] = r0
							else
								a0 = segs
								r0 = i64_to_f64(a0)
								a1 = r0
								movi @a0, fm.F64_TAU
								r0 = f64_div(a0, a1)
								mem64[stack + frame.dtheta] = r0

								// Emit vertices for each profile point
								t0 = 0
								mem64[stack + frame.k] = t0
								t1 = mem64[stack + frame.nc]
								while t0 <u t1 do
									a2 = t0
									a2 <<= 4
									a2 += pts
									a0 = mem64[a2 + 0]
									mem64[stack + frame.cur_r] = a0
									a1 = mem64[a2 + 8]
									mem64[stack + frame.cur_z] = a1

									a3 = mem64[stack + frame.pole_p]
									a2 = t0
									a2 <<= 2
									a0 = mem32[a3 + a2]
									if a0 ~= 0 then
										a0 = mp
										a1 = 0
										a2 = 0
										a3 = mem64[stack + frame.cur_z]
										invoke add_vertex
										a3 = mem64[stack + frame.rbase_p]
										a2 = mem64[stack + frame.k]
										a2 <<= 2
										mem32[a3 + a2] = r0:32
									else
										a0 = mem32[mp + abi0.EditMesh.vert_count]
										a3 = mem64[stack + frame.rbase_p]
										a2 = t0
										a2 <<= 2
										mem32[a3 + a2] = a0:32

										t0 = 0
										mem64[stack + frame.s] = t0
										while t0 <u segs do
											a0 = t0
											r0 = i64_to_f64(a0)
											a0 := r0
											a1 = mem64[stack + frame.dtheta]
											r0 = f64_mul(a0, a1)
											mem64[stack + frame.ang] = r0
											a0 := r0
											invoke fm.cos
											a0 := r0
											a1 = mem64[stack + frame.cur_r]
											r0 = f64_mul(a0, a1)
											mem64[stack + frame.vx] = r0
											a0 = mem64[stack + frame.ang]
											invoke fm.sin
											a0 := r0
											a1 = mem64[stack + frame.cur_r]
											r0 = f64_mul(a0, a1)
											a2 = r0
											a0 = mp
											a1 = mem64[stack + frame.vx]
											a3 = mem64[stack + frame.cur_z]
											invoke add_vertex

											t0 = mem64[stack + frame.s]
											t0 += 1
											mem64[stack + frame.s] = t0
										end
									end

									t0 = mem64[stack + frame.k]
									t0 += 1
									mem64[stack + frame.k] = t0
									t1 = mem64[stack + frame.nc]
								end

								// Emit revolved faces for each edge k -> kn
								t0 = 0
								mem64[stack + frame.k] = t0
								t1 = mem64[stack + frame.nc]
								while t0 <u t1 do
									a0 = t0
									a0 += 1
									if a0 == t1 then
										a0 = 0
									end
									mem64[stack + frame.kn] = a0

									a3 = mem64[stack + frame.pole_p]
									a2 = t0
									a2 <<= 2
									i = mem32[a3 + a2]          // pk
									a2 = a0
									a2 <<= 2
									j = mem32[a3 + a2]          // pkn

									a3 = mem64[stack + frame.rbase_p]
									a2 = t0
									a2 <<= 2
									a1 = mem32[a3 + a2]
									mem64[stack + frame.cur_r] = a1     // bk
									a2 = a0
									a2 <<= 2
									a1 = mem32[a3 + a2]
									mem64[stack + frame.cur_z] = a1     // bkn

									if i ~= 0 then
										if j == 0 then
											// Pole k -> Ring kn: tri (bk, bkn+sn, bkn+s)
											t0 = 0
											mem64[stack + frame.s] = t0
											while t0 <u segs do
												t1 = t0
												t1 += 1
												if t1 == segs then
													t1 = 0
												end
												a0 = mp
												a1 = mem64[stack + frame.cur_r]
												a2 = mem64[stack + frame.cur_z]
												a3 = a2
												a2 += t1
												a3 += t0
												a4 = abi0.FaceTag.SIDE
												invoke add_triangle
												t0 = mem64[stack + frame.s]
												t0 += 1
												mem64[stack + frame.s] = t0
											end
										end
									else
										if j ~= 0 then
											// Ring k -> Pole kn: tri (bk+s, bk+sn, bkn)
											t0 = 0
											mem64[stack + frame.s] = t0
											while t0 <u segs do
												t1 = t0
												t1 += 1
												if t1 == segs then
													t1 = 0
												end
												a0 = mp
												a1 = mem64[stack + frame.cur_r]
												a2 = a1
												a1 += t0
												a2 += t1
												a3 = mem64[stack + frame.cur_z]
												a4 = abi0.FaceTag.SIDE
												invoke add_triangle
												t0 = mem64[stack + frame.s]
												t0 += 1
												mem64[stack + frame.s] = t0
											end
										else
											// Ring k -> Ring kn: quad (bk+s, bk+sn, bkn+sn, bkn+s)
											t0 = 0
											mem64[stack + frame.s] = t0
											while t0 <u segs do
												t1 = t0
												t1 += 1
												if t1 == segs then
													t1 = 0
												end
												a0 = mp
												a1 = mem64[stack + frame.cur_r]
												a2 = a1
												a1 += t0
												a2 += t1
												a3 = mem64[stack + frame.cur_z]
												a4 = a3
												a3 += t1
												a4 += t0
												a5 = abi0.FaceTag.SIDE
												invoke add_quad
												t0 = mem64[stack + frame.s]
												t0 += 1
												mem64[stack + frame.s] = t0
											end
										end
									end

									t0 = mem64[stack + frame.k]
									t0 += 1
									mem64[stack + frame.k] = t0
									t1 = mem64[stack + frame.nc]
								end
							end
						end
					end
				end
			end

			a0 = mem64[stack + frame.work_p]
			if a0 ~= 0 then
				a1 = mem64[stack + frame.work_sz]
				invoke vm.free
			end
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// _cross2d_pts(arg0=*f64 pts_xy, arg1=ia, arg2=ib, arg3=ic) -> ret0=f64_bits
// Computes 2D signed cross product (B - A) x (C - A).
align 4
_cross2d_pts:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(abx: u64, aby: u64, acx: u64, acy: u64), align 16
			let pa @ abi.s1, pb @ abi.s2, pc @ abi.s3
			pa = a1
			pa <<= 4
			pa += a0
			pb = a2
			pb <<= 4
			pb += a0
			pc = a3
			pc <<= 4
			pc += a0

			// abx = xb - xa
			a0 = mem64[pb + 0]
			a1 = mem64[pa + 0]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.abx] = r0

			// aby = yb - ya
			a0 = mem64[pb + 8]
			a1 = mem64[pa + 8]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.aby] = r0

			// acx = xc - xa
			a0 = mem64[pc + 0]
			a1 = mem64[pa + 0]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.acx] = r0

			// acy = yc - ya
			a0 = mem64[pc + 8]
			a1 = mem64[pa + 8]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.acy] = r0

			// abx * acy - aby * acx
			a0 = mem64[stack + frame.abx]
			a1 = mem64[stack + frame.acy]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.abx] = r0

			a0 = mem64[stack + frame.aby]
			a1 = mem64[stack + frame.acx]
			r0 = f64_mul(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.abx]
			r0 = f64_sub(a0, a1)
		end
		ret
	end

// make_extrude2d(arg0=*EditMesh, arg1=*f64 pts_xy_pairs, arg2=npts, arg3=h_f64) -> ret0=REGI_OK|err
// Watertight 2D simple polygon extrusion (z in [-h/2, +h/2]) with CCW normalization + ear-clipping triangulation!
// Handles BOTH convex and concave simple polygons (L-shapes, T-slots, stars, brackets) -> WT=ok NM=0 B=0 g=0.
align 4
make_extrude2d:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(in_pts: u64, npts: u64, hz: u64, nhz: u64, work_p: u64, work_sz: u64, idx_p: u64, nc: u64, area2: u64, cur_x: u64, cur_y: u64, pass: u64, found: u64, k: u64, kp: u64, kn: u64, va: u64, vb: u64, vc: u64, j: u64, blocked: u64, rc: i64), align 16
			let mp @ abi.s0, pts @ abi.s1, idxp @ abi.s2, rem @ abi.s3, tmp @ abi.s4
			mp = a0
			mem64[stack + frame.in_pts] = a1
			mem64[stack + frame.npts] = a2
			mem64[stack + frame.hz] = a3
			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0
			t0 = 0
			mem64[stack + frame.work_p] = t0
			mem64[stack + frame.work_sz] = t0

			if a1 == 0 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.rc] = t0
			elseif a2 <u 3 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.rc] = t0
			else
				a0 = mem64[stack + frame.hz]
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = abi0.REGI_ERR_INVAL
					mem64[stack + frame.rc] = t0
				end
			end

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = mem64[stack + frame.hz]
				movi @a1, fm.F64_HALF
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.hz] = r0
				a0 := r0
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				mem64[stack + frame.nhz] = r0

				// Work buffer: pts_copy (npts*16) + idx_arr (npts*4)
				t0 = mem64[stack + frame.npts]
				a0 = t0
				a0 <<= 4
				t0 <<= 2
				a0 += t0
				a0 += 4095
				movi @a1, 0xFFFFFFFFFFFFF000
				a0 &= a1
				mem64[stack + frame.work_sz] = a0
				invoke vm.alloc_rw
				if r0 == 0 then
					t0 = abi0.REGI_ERR_OOM
					mem64[stack + frame.rc] = t0
				else
					mem64[stack + frame.work_p] = r0
					pts = r0
					t0 = mem64[stack + frame.npts]
					t0 <<= 4
					idxp = pts
					idxp += t0
					mem64[stack + frame.idx_p] = idxp

					// Copy & dedupe consecutive vertices
					rem = 0                         // loop index i
					tmp = 0                         // nc
					t1 = mem64[stack + frame.npts]
					while rem <u t1 do
						a0 = mem64[stack + frame.in_pts]
						t0 = rem
						t0 <<= 4
						a0 += t0
						a1 = mem64[a0 + 0]
						a2 = mem64[a0 + 8]
						mem64[stack + frame.cur_x] = a1
						mem64[stack + frame.cur_y] = a2

						t0 = 0
						if tmp >u 0 then
							a2 = tmp
							a2 -= 1
							a2 <<= 4
							a2 += pts
							a0 = mem64[a2 + 0]
							a1 = mem64[stack + frame.cur_x]
							r0 = f64_sub(a0, a1)
							a0 := r0
							r0 := a0
							r0 <<= 1
							r0 >>= 1
							a0 := r0
							movi @a1, F64_1E_9
							r0 = f64_cmp_le(a0, a1)
							if r0 ~= 0 then
								a2 = tmp
								a2 -= 1
								a2 <<= 4
								a2 += pts
								a0 = mem64[a2 + 8]
								a1 = mem64[stack + frame.cur_y]
								r0 = f64_sub(a0, a1)
								a0 := r0
								r0 := a0
								r0 <<= 1
								r0 >>= 1
								a0 := r0
								movi @a1, F64_1E_9
								r0 = f64_cmp_le(a0, a1)
								if r0 ~= 0 then
									t0 = 1
								end
							end
						end
						if t0 == 0 then
							a2 = tmp
							a2 <<= 4
							a2 += pts
							a0 = mem64[stack + frame.cur_x]
							a1 = mem64[stack + frame.cur_y]
							mem64[a2 + 0] = a0
							mem64[a2 + 8] = a1
							tmp += 1
						end
						rem += 1
						t1 = mem64[stack + frame.npts]
					end

					// Drop trailing point if duplicate of point 0
					if tmp >u 1 then
						a2 = tmp
						a2 -= 1
						a2 <<= 4
						a2 += pts
						a0 = mem64[a2 + 0]
						a1 = mem64[pts + 0]
						r0 = f64_sub(a0, a1)
						a0 := r0
						r0 := a0
						r0 <<= 1
						r0 >>= 1
						a0 := r0
						movi @a1, F64_1E_9
						r0 = f64_cmp_le(a0, a1)
						if r0 ~= 0 then
							a2 = tmp
							a2 -= 1
							a2 <<= 4
							a2 += pts
							a0 = mem64[a2 + 8]
							a1 = mem64[pts + 8]
							r0 = f64_sub(a0, a1)
							a0 := r0
							r0 := a0
							r0 <<= 1
							r0 >>= 1
							a0 := r0
							movi @a1, F64_1E_9
							r0 = f64_cmp_le(a0, a1)
							if r0 ~= 0 then
								tmp -= 1
							end
						end
					end

					mem64[stack + frame.nc] = tmp
					if tmp <u 3 then
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.rc] = t0
					end

					// Compute signed 2D area A2 = sum (x_i*y_next - x_next*y_i)
					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						t0 = 0
						mem64[stack + frame.area2] = t0
						rem = 0
						tmp = mem64[stack + frame.nc]
						while rem <u tmp do
							t0 = rem
							t0 += 1
							if t0 == tmp then
								t0 = 0
							end
							mem64[stack + frame.kn] = t0
							a2 = rem
							a2 <<= 4
							a2 += pts
							a3 = t0
							a3 <<= 4
							a3 += pts
							a0 = mem64[a2 + 0]
							a1 = mem64[a3 + 8]
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.cur_x] = r0
							a2 = rem
							a2 <<= 4
							a2 += pts
							a3 = mem64[stack + frame.kn]
							a3 <<= 4
							a3 += pts
							a0 = mem64[a3 + 0]
							a1 = mem64[a2 + 8]
							r0 = f64_mul(a0, a1)
							a1 = r0
							a0 = mem64[stack + frame.cur_x]
							r0 = f64_sub(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.area2]
							r0 = f64_add(a0, a1)
							mem64[stack + frame.area2] = r0
							rem += 1
							tmp = mem64[stack + frame.nc]
						end

						a0 = mem64[stack + frame.area2]
						r0 := a0
						r0 <<= 1
						r0 >>= 1
						a0 := r0
						movi @a1, F64_1E_18
						r0 = f64_cmp_le(a0, a1)
						if r0 ~= 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.rc] = t0
						else
							// Reverse CW input to CCW so A2 > 0
							a0 = mem64[stack + frame.area2]
							a1 = 0
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								rem = 0
								tmp = mem64[stack + frame.nc]
								tmp -= 1
								while rem <u tmp do
									a2 = rem
									a2 <<= 4
									a2 += pts
									a3 = tmp
									a3 <<= 4
									a3 += pts
									t0 = mem64[a2 + 0]
									t1 = mem64[a3 + 0]
									mem64[a2 + 0] = t1
									mem64[a3 + 0] = t0
									t0 = mem64[a2 + 8]
									t1 = mem64[a3 + 8]
									mem64[a2 + 8] = t1
									mem64[a3 + 8] = t0
									rem += 1
									tmp -= 1
								end
							end
						end
					end

					// Init EditMesh: 2*nc verts, 4*nc tris
					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						tmp = mem64[stack + frame.nc]
						a0 = mp
						a1 = tmp
						a1 <<= 1
						a1 += 4
						a2 = tmp
						a2 <<= 2
						a2 += 4
						invoke init
						if r0 ~= 0 then
							mem64[stack + frame.rc] = r0
						else
							// Emit bottom ring 0..nc-1 and top ring nc..2*nc-1
							rem = 0
							while rem <u tmp do
								a2 = rem
								a2 <<= 4
								a2 += pts
								a1 = mem64[a2 + 0]
								a3 = mem64[a2 + 8]
								t0 = rem
								t0 <<= 3
								t1 = rem
								t1 += tmp
								t1 <<= 3

								a0 = mem64[mp + abi0.EditMesh.verts_x]
								mem64[a0 + t0] = a1
								mem64[a0 + t1] = a1
								a0 = mem64[mp + abi0.EditMesh.verts_y]
								mem64[a0 + t0] = a3
								mem64[a0 + t1] = a3
								a0 = mem64[mp + abi0.EditMesh.verts_z]
								a1 = mem64[stack + frame.nhz]
								a3 = mem64[stack + frame.hz]
								mem64[a0 + t0] = a1
								mem64[a0 + t1] = a3

								// Also initialize active index list idxp[rem] = rem
								a2 = rem
								a2 <<= 2
								mem32[idxp + a2] = rem:32
								rem += 1
							end
							t0 = tmp
							t0 <<= 1
							mem32[mp + abi0.EditMesh.vert_count] = t0:32

							// Emit side quads
							rem = 0
							while rem <u tmp do
								t0 = rem
								t0 += 1
								if t0 == tmp then
									t0 = 0
								end
								a0 = mp
								a1 = rem
								a2 = t0
								a3 = t0
								a3 += tmp
								a4 = rem
								a4 += tmp
								a5 = abi0.FaceTag.SIDE
								invoke add_quad
								rem += 1
							end

							// Ear-clipping triangulation of CCW polygon idxp[0..rem-1]
							rem = tmp
							while rem >u 3 do
								t0 = 0
								mem64[stack + frame.found] = t0
								mem64[stack + frame.pass] = t0
								while t0 <u 2 do
									t1 = mem64[stack + frame.found]
									if t1 ~= 0 then
										break
									end
									t1 = 0
									mem64[stack + frame.k] = t1
									while t1 <u rem do
										// kp = (k == 0) ? rem-1 : k-1; kn = (k+1 == rem) ? 0 : k+1
										if t1 == 0 then
											a0 = rem
											a0 -= 1
										else
											a0 = t1
											a0 -= 1
										end
										mem64[stack + frame.kp] = a0
										a1 = t1
										a1 += 1
										if a1 == rem then
											a1 = 0
										end
										mem64[stack + frame.kn] = a1

										a0 <<= 2
										a0 = mem32[idxp + a0]
										mem64[stack + frame.va] = a0
										a2 = t1
										a2 <<= 2
										a2 = mem32[idxp + a2]
										mem64[stack + frame.vb] = a2
										a1 <<= 2
										a1 = mem32[idxp + a1]
										mem64[stack + frame.vc] = a1

										// Convexity check: cross(va, vb, vc)
										a0 = pts
										a1 = mem64[stack + frame.va]
										a2 = mem64[stack + frame.vb]
										a3 = mem64[stack + frame.vc]
										invoke _cross2d_pts
										t0 = mem64[stack + frame.pass]
										if t0 == 0 then
											a0 := r0
											movi @a1, F64_1E_15
											r0 = f64_cmp_lt(a1, a0)
										else
											a1 = r0
											movi @a0, F64_NEG_1E_15
											r0 = f64_cmp_le(a0, a1)
										end

										if r0 ~= 0 then
											// Verify no other active vertex lies inside triangle (va, vb, vc)
											t0 = 0
											mem64[stack + frame.blocked] = t0
											mem64[stack + frame.j] = t0
											while t0 <u rem do
												a0 = mem64[stack + frame.kp]
												a1 = mem64[stack + frame.k]
												a2 = mem64[stack + frame.kn]
												if t0 ~= a0 then
													if t0 ~= a1 then
														if t0 ~= a2 then
															a3 = t0
															a3 <<= 2
															a3 = mem32[idxp + a3]
															mem64[stack + frame.cur_x] = a3     // vq

															// c0 = cross(va, vb, vq)
															a0 = pts
															a1 = mem64[stack + frame.va]
															a2 = mem64[stack + frame.vb]
															invoke _cross2d_pts
															t1 = mem64[stack + frame.pass]
															if t1 == 0 then
																a1 = r0
																movi @a0, F64_NEG_1E_12
																r0 = f64_cmp_le(a0, a1)
															else
																a0 := r0
																movi @a1, F64_1E_12
																r0 = f64_cmp_lt(a1, a0)
															end
															if r0 ~= 0 then
																// c1 = cross(vb, vc, vq)
																a0 = pts
																a1 = mem64[stack + frame.vb]
																a2 = mem64[stack + frame.vc]
																a3 = mem64[stack + frame.cur_x]
																invoke _cross2d_pts
																t1 = mem64[stack + frame.pass]
																if t1 == 0 then
																	a1 = r0
																	movi @a0, F64_NEG_1E_12
																	r0 = f64_cmp_le(a0, a1)
																else
																	a0 := r0
																	movi @a1, F64_1E_12
																	r0 = f64_cmp_lt(a1, a0)
																end
																if r0 ~= 0 then
																	// c2 = cross(vc, va, vq)
																	a0 = pts
																	a1 = mem64[stack + frame.vc]
																	a2 = mem64[stack + frame.va]
																	a3 = mem64[stack + frame.cur_x]
																	invoke _cross2d_pts
																	t1 = mem64[stack + frame.pass]
																	if t1 == 0 then
																		a1 = r0
																		movi @a0, F64_NEG_1E_12
																		r0 = f64_cmp_le(a0, a1)
																	else
																		a0 := r0
																		movi @a1, F64_1E_12
																		r0 = f64_cmp_lt(a1, a0)
																	end
																	if r0 ~= 0 then
																		t0 = 1
																		mem64[stack + frame.blocked] = t0
																		break
																	end
																end
															end
														end
													end
												end
												t0 = mem64[stack + frame.j]
												t0 += 1
												mem64[stack + frame.j] = t0
											end

											t0 = mem64[stack + frame.blocked]
											if t0 == 0 then
												// Valid ear! Emit top (+Z) & bottom (-Z) triangles
												a0 = mp
												a1 = mem64[stack + frame.va]
												a1 += tmp
												a2 = mem64[stack + frame.vb]
												a2 += tmp
												a3 = mem64[stack + frame.vc]
												a3 += tmp
												a4 = abi0.FaceTag.TOP
												invoke add_triangle

												a0 = mp
												a1 = mem64[stack + frame.va]
												a2 = mem64[stack + frame.vc]
												a3 = mem64[stack + frame.vb]
												a4 = abi0.FaceTag.BOTTOM
												invoke add_triangle

												// Remove idxp[k] by shifting k+1..rem-1 down
												t0 = mem64[stack + frame.k]
												rem -= 1
												while t0 <u rem do
													a1 = t0
													a1 += 1
													a1 <<= 2
													a2 = mem32[idxp + a1]
													a0 = t0
													a0 <<= 2
													mem32[idxp + a0] = a2:32
													t0 += 1
												end
												t0 = 1
												mem64[stack + frame.found] = t0
												break
											end
										end

										t1 = mem64[stack + frame.k]
										t1 += 1
										mem64[stack + frame.k] = t1
									end

									t0 = mem64[stack + frame.pass]
									t0 += 1
									mem64[stack + frame.pass] = t0
								end

								t0 = mem64[stack + frame.found]
								if t0 == 0 then
									// Self-intersecting polygon
									a0 = mp
									invoke free
									t0 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.rc] = t0
									break
								end
							end

							// Emit final triangle (rem == 3)
							t0 = mem64[stack + frame.rc]
							if t0 == 0 then
								a1 = mem32[idxp + 0]
								a2 = mem32[idxp + 4]
								a3 = mem32[idxp + 8]
								mem64[stack + frame.va] = a1
								mem64[stack + frame.vb] = a2
								mem64[stack + frame.vc] = a3

								a0 = mp
								a1 += tmp
								a2 += tmp
								a3 += tmp
								a4 = abi0.FaceTag.TOP
								invoke add_triangle

								a0 = mp
								a1 = mem64[stack + frame.va]
								a2 = mem64[stack + frame.vc]
								a3 = mem64[stack + frame.vb]
								a4 = abi0.FaceTag.BOTTOM
								invoke add_triangle
							end
						end
					end
				end
			end

			a0 = mem64[stack + frame.work_p]
			if a0 ~= 0 then
				a1 = mem64[stack + frame.work_sz]
				invoke vm.free
			end
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Transforms ----

// mesh_move(arg0=*EditMesh, arg1=dx_f64, arg2=dy_f64, arg3=dz_f64)
align 4
move:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let mp @ abi.s0, tx @ abi.s1, ty @ abi.s2, tz @ abi.s3, i @ abi.s4
			mp = a0
			tx = a1
			ty = a2
			tz = a3
			i = 0

			t0 = mem32[mp + abi0.EditMesh.vert_count]
			while i <u t0 do
				t1 = i
				t1 <<= 3

				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + t1]
				a1 = tx
				r0 = f64_add(a0, a1)
				t1 = i
				t1 <<= 3
				t0 = mem64[mp + abi0.EditMesh.verts_x]
				mem64[t0 + t1] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + t1]
				a1 = ty
				r0 = f64_add(a0, a1)
				t1 = i
				t1 <<= 3
				t0 = mem64[mp + abi0.EditMesh.verts_y]
				mem64[t0 + t1] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + t1]
				a1 = tz
				r0 = f64_add(a0, a1)
				t1 = i
				t1 <<= 3
				t0 = mem64[mp + abi0.EditMesh.verts_z]
				mem64[t0 + t1] = r0

				i += 1
				t0 = mem32[mp + abi0.EditMesh.vert_count]
			end
		end
		ret
	end

// mesh_scale(arg0=*EditMesh, arg1=sx_f64, arg2=sy_f64, arg3=sz_f64)
// Scales vertices; flips triangle winding if sx*sy*sz < 0 to preserve outward orientation.
align 4
scale:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let mp @ abi.s0, sx @ abi.s1, sy @ abi.s2, sz @ abi.s3, i @ abi.s4
			mp = a0
			sx = a1
			sy = a2
			sz = a3
			i = 0

			t0 = mem32[mp + abi0.EditMesh.vert_count]
			while i <u t0 do
				t1 = i
				t1 <<= 3

				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + t1]
				a1 = sx
				r0 = f64_mul(a0, a1)
				t1 = i
				t1 <<= 3
				t0 = mem64[mp + abi0.EditMesh.verts_x]
				mem64[t0 + t1] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + t1]
				a1 = sy
				r0 = f64_mul(a0, a1)
				t1 = i
				t1 <<= 3
				t0 = mem64[mp + abi0.EditMesh.verts_y]
				mem64[t0 + t1] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + t1]
				a1 = sz
				r0 = f64_mul(a0, a1)
				t1 = i
				t1 <<= 3
				t0 = mem64[mp + abi0.EditMesh.verts_z]
				mem64[t0 + t1] = r0

				i += 1
				t0 = mem32[mp + abi0.EditMesh.vert_count]
			end

			// Check orientation parity: sx*sy*sz < 0 => swap tris_i1 <-> tris_i2
			a0 = sx
			a1 = sy
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = sz
			r0 = f64_mul(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_cmp_lt(a0, a1)
			if r0 ~= 0 then
				i = 0
				t0 = mem32[mp + abi0.EditMesh.tri_count]
				while i <u t0 do
					t1 = i
					t1 <<= 2
					a0 = mem64[mp + abi0.EditMesh.tris_i1]
					a1 = mem64[mp + abi0.EditMesh.tris_i2]
					a2 = mem32[a0 + t1]
					a3 = mem32[a1 + t1]
					mem32[a0 + t1] = a3:32
					mem32[a1 + t1] = a2:32
					i += 1
				end
			end
		end
		ret
	end

// mesh_rot_xyz(arg0=*EditMesh, arg1=rx_deg_f64, arg2=ry_deg_f64, arg3=rz_deg_f64)
// Applies intrinsic/extrinsic X -> Y -> Z rotation in degrees to all vertices.
// _snap_trig(arg0=f64_bits) -> ret0=f64_bits: snap exact cardinal trig values within 1e-14 of 0, +1, -1
align 4
_snap_trig:
	do
		let a0 @ abi.arg0, r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		movi @t1, 0x7FFFFFFFFFFFFFFF
		t0 = a0
		t0 &= t1                        // abs(v) bits
		movi @t1, 0x3D06849B86A12B9B    // 1.0e-14
		if t0 <u t1 then
			r0 = 0
		else
			movi @t1, 0x3FEFFFFFFFFFFFA6 // 1.0 - 1e-14
			if t0 >=u t1 then
				movi @t1, 0x3FF000000000002D // 1.0 + 1e-14
				if t0 <=u t1 then
					movi @t1, fm.F64_SIGN_MASK
					r0 := a0
					r0 &= t1
					movi @t1, fm.F64_ONE
					r0 |= t1
				else
					r0 := a0
				end
			else
				r0 := a0
			end
		end
		ret
	end

align 4
rotate_xyz:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(sx: u64, cx: u64, sy: u64, cy: u64, sz: u64, cz: u64, r00: u64, r01: u64, r02: u64, r10: u64, r11: u64, r12: u64, r20: u64, r21: u64, r22: u64, px: u64, py: u64, pz: u64, tmp: u64), align 16
			let mp @ abi.s0, i @ abi.s1, rx @ abi.s2, ry @ abi.s3, rz @ abi.s4
			mp = a0
			rx = a1
			ry = a2
			rz = a3

			// Precompute sin/cos for X, Y, Z (snapped for exact 90/180/270 deg rotations)
			a0 = rx
			movi @a1, fm.F64_DEG_TO_RAD
			r0 = f64_mul(a0, a1)
			rx = r0
			a0 = rx
			invoke fm.sin
			a0 := r0
			invoke _snap_trig
			mem64[stack + frame.sx] = r0
			a0 = rx
			invoke fm.cos
			a0 := r0
			invoke _snap_trig
			mem64[stack + frame.cx] = r0

			a0 = ry
			movi @a1, fm.F64_DEG_TO_RAD
			r0 = f64_mul(a0, a1)
			ry = r0
			a0 = ry
			invoke fm.sin
			a0 := r0
			invoke _snap_trig
			mem64[stack + frame.sy] = r0
			a0 = ry
			invoke fm.cos
			a0 := r0
			invoke _snap_trig
			mem64[stack + frame.cy] = r0

			a0 = rz
			movi @a1, fm.F64_DEG_TO_RAD
			r0 = f64_mul(a0, a1)
			rz = r0
			a0 = rz
			invoke fm.sin
			a0 := r0
			invoke _snap_trig
			mem64[stack + frame.sz] = r0
			a0 = rz
			invoke fm.cos
			a0 := r0
			invoke _snap_trig
			mem64[stack + frame.cz] = r0

			// Precompute 3x3 rotation matrix R = Rz * Ry * Rx once
			// r00 = cz*cy
			a0 := r0
			a1 = mem64[stack + frame.cy]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.r00] = r0

			// rx = cz*sy, ry = sz*sy (reused for r01, r02, r11, r12)
			a0 = mem64[stack + frame.cz]
			a1 = mem64[stack + frame.sy]
			r0 = f64_mul(a0, a1)
			rx = r0
			a0 = mem64[stack + frame.sz]
			a1 = mem64[stack + frame.sy]
			r0 = f64_mul(a0, a1)
			ry = r0

			// r01 = cz*sy*sx - sz*cx
			a0 = rx
			a1 = mem64[stack + frame.sx]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.tmp] = r0
			a0 = mem64[stack + frame.sz]
			a1 = mem64[stack + frame.cx]
			r0 = f64_mul(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.r01] = r0

			// r02 = cz*sy*cx + sz*sx
			a0 = rx
			a1 = mem64[stack + frame.cx]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.tmp] = r0
			a0 = mem64[stack + frame.sz]
			a1 = mem64[stack + frame.sx]
			r0 = f64_mul(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			r0 = f64_add(a0, a1)
			mem64[stack + frame.r02] = r0

			// r10 = sz*cy
			a0 = mem64[stack + frame.sz]
			a1 = mem64[stack + frame.cy]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.r10] = r0

			// r11 = sz*sy*sx + cz*cx
			a0 = ry
			a1 = mem64[stack + frame.sx]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.tmp] = r0
			a0 = mem64[stack + frame.cz]
			a1 = mem64[stack + frame.cx]
			r0 = f64_mul(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			r0 = f64_add(a0, a1)
			mem64[stack + frame.r11] = r0

			// r12 = sz*sy*cx - cz*sx
			a0 = ry
			a1 = mem64[stack + frame.cx]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.tmp] = r0
			a0 = mem64[stack + frame.cz]
			a1 = mem64[stack + frame.sx]
			r0 = f64_mul(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.r12] = r0

			// r20 = -sy, r21 = cy*sx, r22 = cy*cx
			a0 = mem64[stack + frame.sy]
			movi @t0, fm.F64_SIGN_MASK
			r0 := a0
			r0 ^= t0
			mem64[stack + frame.r20] = r0
			a0 = mem64[stack + frame.cy]
			a1 = mem64[stack + frame.sx]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.r21] = r0
			a0 = mem64[stack + frame.cy]
			a1 = mem64[stack + frame.cx]
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.r22] = r0

			i = 0
			t0 = mem32[mp + abi0.EditMesh.vert_count]
			while i <u t0 do
				t1 = i
				t1 <<= 3
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a1 = mem64[a0 + t1]
				mem64[stack + frame.px] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a1 = mem64[a0 + t1]
				mem64[stack + frame.py] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a1 = mem64[a0 + t1]
				mem64[stack + frame.pz] = a1

				// x' = r00*px + r01*py + r02*pz
				a0 = mem64[stack + frame.r00]
				a1 = mem64[stack + frame.px]
				r0 = f64_mul(a0, a1)
				rx = r0
				a0 = mem64[stack + frame.r01]
				a1 = mem64[stack + frame.py]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = rx
				r0 = f64_add(a0, a1)
				rx = r0
				a0 = mem64[stack + frame.r02]
				a1 = mem64[stack + frame.pz]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = rx
				r0 = f64_add(a0, a1)
				rx = r0

				// y' = r10*px + r11*py + r12*pz
				a0 = mem64[stack + frame.r10]
				a1 = mem64[stack + frame.px]
				r0 = f64_mul(a0, a1)
				ry = r0
				a0 = mem64[stack + frame.r11]
				a1 = mem64[stack + frame.py]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = ry
				r0 = f64_add(a0, a1)
				ry = r0
				a0 = mem64[stack + frame.r12]
				a1 = mem64[stack + frame.pz]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = ry
				r0 = f64_add(a0, a1)
				ry = r0

				// z' = r20*px + r21*py + r22*pz
				a0 = mem64[stack + frame.r20]
				a1 = mem64[stack + frame.px]
				r0 = f64_mul(a0, a1)
				rz = r0
				a0 = mem64[stack + frame.r21]
				a1 = mem64[stack + frame.py]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = rz
				r0 = f64_add(a0, a1)
				rz = r0
				a0 = mem64[stack + frame.r22]
				a1 = mem64[stack + frame.pz]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = rz
				r0 = f64_add(a0, a1)
				t1 = i
				t1 <<= 3
				t0 = mem64[mp + abi0.EditMesh.verts_x]
				mem64[t0 + t1] = rx
				t0 = mem64[mp + abi0.EditMesh.verts_y]
				mem64[t0 + t1] = ry
				t0 = mem64[mp + abi0.EditMesh.verts_z]
				mem64[t0 + t1] = r0

				i += 1
				t0 = mem32[mp + abi0.EditMesh.vert_count]
			end
		end
		ret
	end

// ---- Fast O(V) Zero-Allocation AABB Helper ----

// mesh_compute_aabb(arg0=*EditMesh, arg1=*MeshInvariants) -> ret0=REGI_OK
// Populates v_count, f_count, and bbox_min/max in O(V) with zero heap/mmap allocations.
align 4
compute_aabb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let mp @ abi.s0, inv @ abi.s1, i @ abi.s2, tmp @ abi.s3
			mp = a0
			inv = a1

			a0 = inv
			a1 = abi0.MeshInvariants.SIZE
			invoke mem.zero

			t0 = mem32[mp + abi0.EditMesh.vert_count]
			mem32[inv + abi0.MeshInvariants.v_count] = t0:32
			t1 = mem32[mp + abi0.EditMesh.tri_count]
			mem32[inv + abi0.MeshInvariants.f_count] = t1:32

			if t0 >u 0 then
				movi @t0, fm.F64_POS_INF
				mem64[inv + abi0.MeshInvariants.bbox_min_x] = t0
				mem64[inv + abi0.MeshInvariants.bbox_min_y] = t0
				mem64[inv + abi0.MeshInvariants.bbox_min_z] = t0
				movi @t0, fm.F64_NEG_INF
				mem64[inv + abi0.MeshInvariants.bbox_max_x] = t0
				mem64[inv + abi0.MeshInvariants.bbox_max_y] = t0
				mem64[inv + abi0.MeshInvariants.bbox_max_z] = t0

				i = 0
				t0 = mem32[mp + abi0.EditMesh.vert_count]
				while i <u t0 do
					t1 = i
					t1 <<= 3

					a0 = mem64[mp + abi0.EditMesh.verts_x]
					tmp = mem64[a0 + t1]
					a0 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
					a1 = tmp
					r0 = f64_min(a0, a1)
					mem64[inv + abi0.MeshInvariants.bbox_min_x] = r0
					a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
					a1 = tmp
					r0 = f64_max(a0, a1)
					mem64[inv + abi0.MeshInvariants.bbox_max_x] = r0

					t1 = i
					t1 <<= 3
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					tmp = mem64[a0 + t1]
					a0 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
					a1 = tmp
					r0 = f64_min(a0, a1)
					mem64[inv + abi0.MeshInvariants.bbox_min_y] = r0
					a0 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
					a1 = tmp
					r0 = f64_max(a0, a1)
					mem64[inv + abi0.MeshInvariants.bbox_max_y] = r0

					t1 = i
					t1 <<= 3
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					tmp = mem64[a0 + t1]
					a0 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
					a1 = tmp
					r0 = f64_min(a0, a1)
					mem64[inv + abi0.MeshInvariants.bbox_min_z] = r0
					a0 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
					a1 = tmp
					r0 = f64_max(a0, a1)
					mem64[inv + abi0.MeshInvariants.bbox_max_z] = r0

					i += 1
					t0 = mem32[mp + abi0.EditMesh.vert_count]
				end
			end
			r0 = abi0.REGI_OK
		end
		ret
	end

// ---- Internal Topology Helpers (Union-Find & 16-Byte Edge Record Heapsort) ----

// _uf_union(arg0=*u32 uf_buf, arg1=a, arg2=b) -> ret0=1 if merged, 0 if already same set
align 4
_uf_union:
	do
		let buf @ abi.arg0, a @ abi.arg1, b @ abi.arg2, merged @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		t0 = a
		t0 <<= 2
		t1 = mem32[buf + t0]
		while t1 ~= a do
			t0 = t1
			t0 <<= 2
			t0 = mem32[buf + t0]
			t1 = a
			t1 <<= 2
			mem32[buf + t1] = t0:32
			a = t0
			t0 <<= 2
			t1 = mem32[buf + t0]
		end

		t0 = b
		t0 <<= 2
		t1 = mem32[buf + t0]
		while t1 ~= b do
			t0 = t1
			t0 <<= 2
			t0 = mem32[buf + t0]
			t1 = b
			t1 <<= 2
			mem32[buf + t1] = t0:32
			b = t0
			t0 <<= 2
			t1 = mem32[buf + t0]
		end

		if a ~= b then
			t0 = b
			t0 <<= 2
			mem32[buf + t0] = a:32
			merged = 1
		else
			merged = 0
		end
		ret
	end

// _heapsort_edges16(arg0=*u8 edge_buf, arg1=count)
// Iterative O(N log N) heapsort of 16-byte records [key: u64, c_pair: u64] ordered by unsigned key.
align 4
_heapsort_edges16:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let buf @ abi.s0, n @ abi.s1, i @ abi.s2, cur @ abi.s3
			buf = a0
			n = a1

			if n >u 1 then
				// Phase A: Floyd bottom-up max-heapify
				i = n
				i >>= 1
				while i >u 0 do
					i -= 1
					cur = i
					a0 = cur
					a0 <<= 1
					a0 += 1
					while a0 <u n do
						a1 = cur
						t0 = a1
						t0 <<= 4
						a2 = mem64[buf + t0]
						t1 = a0
						t1 <<= 4
						a4 = mem64[buf + t1]
						if a2 <u a4 then
							a1 = a0
							a2 = a4
						end
						a0 += 1
						if a0 <u n then
							t1 = a0
							t1 <<= 4
							a4 = mem64[buf + t1]
							if a2 <u a4 then
								a1 = a0
								a2 = a4
							end
						end
						if a1 == cur then
							break
						end
						t0 = cur
						t0 <<= 4
						t0 += buf
						t1 = a1
						t1 <<= 4
						t1 += buf
						a4 = mem64[t0]
						mem64[t0] = a2
						mem64[t1] = a4
						a2 = mem64[t0 + 8]
						a4 = mem64[t1 + 8]
						mem64[t0 + 8] = a4
						mem64[t1 + 8] = a2
						cur = a1
						a0 = cur
						a0 <<= 1
						a0 += 1
					end
				end

				// Phase B: Extract max repeatedly
				i = n
				while i >u 1 do
					i -= 1
					t0 = i
					t0 <<= 4
					t0 += buf
					a0 = mem64[buf]
					a1 = mem64[t0]
					mem64[buf] = a1
					mem64[t0] = a0
					a0 = mem64[buf + 8]
					a1 = mem64[t0 + 8]
					mem64[buf + 8] = a1
					mem64[t0 + 8] = a0

					cur = 0
					a0 = 1
					while a0 <u i do
						a1 = cur
						t0 = a1
						t0 <<= 4
						a2 = mem64[buf + t0]
						t1 = a0
						t1 <<= 4
						a4 = mem64[buf + t1]
						if a2 <u a4 then
							a1 = a0
							a2 = a4
						end
						a0 += 1
						if a0 <u i then
							t1 = a0
							t1 <<= 4
							a4 = mem64[buf + t1]
							if a2 <u a4 then
								a1 = a0
								a2 = a4
							end
						end
						if a1 == cur then
							break
						end
						t0 = cur
						t0 <<= 4
						t0 += buf
						t1 = a1
						t1 <<= 4
						t1 += buf
						a4 = mem64[t0]
						mem64[t0] = a2
						mem64[t1] = a4
						a2 = mem64[t0 + 8]
						a4 = mem64[t1 + 8]
						mem64[t0 + 8] = a4
						mem64[t1 + 8] = a2
						cur = a1
						a0 = cur
						a0 <<= 1
						a0 += 1
					end
				end
			end
		end
		ret
	end

// ---- Automatic Domain Invariants (V, F, E, NM, B, Comps, Genus, Volume, Area, AABB, WT) ----

// mesh_compute_invariants(arg0=*EditMesh, arg1=*MeshInvariants) -> ret0=REGI_OK / REGI_ERR_OOM
align 4
compute_invariants:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], v1: u8[24], v2: u8[24], center: u8[24], cr: u8[24], vol6: u64, area2: u64, edge_buf: u64, edge_cap: u64, edge_n: u64, uf_buf: u64, cuf_buf: u64, vused_buf: u64, comps: u64, total_fans: u64, used_verts: u64, has_bad: u64), align 16
			let mp @ abi.s0, inv @ abi.s1, i @ abi.s2, k @ abi.s3, tmp @ abi.s4
			mp = a0
			inv = a1

			// 1. O(V) AABB + v_count/f_count pass
			invoke compute_aabb

			t0 = mem32[mp + abi0.EditMesh.vert_count]
			if t0 == 0 then
				r0 = abi0.REGI_OK
			else
				// 1b. NaN / Inf vertex finiteness guard
				t1 = 0
				mem64[stack + frame.has_bad] = t1
				movi @tmp, F64_EXP_MASK
				i = 0
				while i <u t0 do
					k = i
					k <<= 3
					a0 = mem64[mp + abi0.EditMesh.verts_x]
					a1 = mem64[a0 + k]
					a1 &= tmp
					if a1 == tmp then
						t1 = 1
						mem64[stack + frame.has_bad] = t1
						break
					end
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					a1 = mem64[a0 + k]
					a1 &= tmp
					if a1 == tmp then
						t1 = 1
						mem64[stack + frame.has_bad] = t1
						break
					end
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					a1 = mem64[a0 + k]
					a1 &= tmp
					if a1 == tmp then
						t1 = 1
						mem64[stack + frame.has_bad] = t1
						break
					end
					i += 1
				end

				// 1c. Compute bbox.center() so far-from-origin vol6 keeps full f64 precision
				addr_stack @tmp, frame.center
				t0 = mem64[stack + frame.has_bad]
				if t0 ~= 0 then
					t1 = 0
					mem64[tmp + fm.Vec3f64.x] = t1
					mem64[tmp + fm.Vec3f64.y] = t1
					mem64[tmp + fm.Vec3f64.z] = t1
				else
					a0 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
					a1 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[tmp + fm.Vec3f64.x] = r0

					a0 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
					a1 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[tmp + fm.Vec3f64.y] = r0

					a0 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
					a1 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[tmp + fm.Vec3f64.z] = r0
				end

				// 2. Signed volume (center-translated), surface area, and directed half-edge multiset pass
				t0 = 0
				mem64[stack + frame.vol6] = t0
				mem64[stack + frame.area2] = t0
				mem64[stack + frame.edge_n] = t0
				mem64[stack + frame.used_verts] = t0

				// Allocate temp buffer:
				//   [edge_buf: F*48 B] [uf_buf: V*4 B] [cuf_buf: F*12 B] [vused_buf: V B]
				t0 = mem32[mp + abi0.EditMesh.tri_count]
				t1 = t0
				t0 <<= 5
				t1 <<= 4
				t0 += t1                    // F * 48 bytes (8-byte aligned)
				k = t0                      // offset of uf_buf
				t1 = mem32[mp + abi0.EditMesh.vert_count]
				t1 <<= 2                    // V * 4 bytes
				t0 += t1
				tmp = t0                    // offset of cuf_buf
				t1 = mem32[mp + abi0.EditMesh.tri_count]
				a0 = t1
				t1 <<= 3
				a0 <<= 2
				t1 += a0                    // F * 12 bytes
				t0 += t1
				a4 = t0                     // offset of vused_buf
				t1 = mem32[mp + abi0.EditMesh.vert_count]
				t0 += t1                    // + V bytes
				t0 += 4095
				movi @t1, 0xFFFFFFFFFFFFF000
				t0 &= t1
				if t0 == 0 then
					t0 = 4096
				end
				mem64[stack + frame.edge_cap] = t0
				mem64[stack + frame.uf_buf] = k
				mem64[stack + frame.cuf_buf] = tmp
				mem64[stack + frame.vused_buf] = a4

				a0 = t0
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					mem64[stack + frame.edge_buf] = r0
					t0 = mem64[stack + frame.uf_buf]
					t0 += r0
					mem64[stack + frame.uf_buf] = t0
					t1 = mem64[stack + frame.cuf_buf]
					t1 += r0
					mem64[stack + frame.cuf_buf] = t1
					t1 = mem64[stack + frame.vused_buf]
					t1 += r0
					mem64[stack + frame.vused_buf] = t1

					// Initialize vertex union-find parent[v] = v for 0..V-1
					a0 = mem64[stack + frame.uf_buf]
					t0 = mem32[mp + abi0.EditMesh.vert_count]
					mem64[stack + frame.comps] = t0
					i = 0
					while i <u t0 do
						t1 = i
						t1 <<= 2
						mem32[a0 + t1] = i:32
						i += 1
					end

					// Initialize corner union-find parent[c] = c for 0..3*F-1
					a0 = mem64[stack + frame.cuf_buf]
					t0 = mem32[mp + abi0.EditMesh.tri_count]
					t1 = t0
					t0 <<= 1
					t0 += t1                // 3 * F
					mem64[stack + frame.total_fans] = t0
					i = 0
					while i <u t0 do
						t1 = i
						t1 <<= 2
						mem32[a0 + t1] = i:32
						i += 1
					end

					i = 0
					t0 = mem32[mp + abi0.EditMesh.tri_count]
					while i <u t0 do
						t1 = i
						t1 <<= 2

						// Load & bounds-check triangle indices (i0, i1, i2)
						a0 = mem64[mp + abi0.EditMesh.tris_i0]
						a2 = mem32[a0 + t1]
						a0 = mem64[mp + abi0.EditMesh.tris_i1]
						a3 = mem32[a0 + t1]
						a0 = mem64[mp + abi0.EditMesh.tris_i2]
						a4 = mem32[a0 + t1]
						a1 = mem32[mp + abi0.EditMesh.vert_count]
						if a2 >=u a1 then
							t1 = 1
							mem64[stack + frame.has_bad] = t1
						elseif a3 >=u a1 then
							t1 = 1
							mem64[stack + frame.has_bad] = t1
						elseif a4 >=u a1 then
							t1 = 1
							mem64[stack + frame.has_bad] = t1
						else
							// Flag repeated-vertex degenerate triangle
							if a2 == a3 then
								t1 = 1
								mem64[stack + frame.has_bad] = t1
							elseif a3 == a4 then
								t1 = 1
								mem64[stack + frame.has_bad] = t1
							elseif a4 == a2 then
								t1 = 1
								mem64[stack + frame.has_bad] = t1
							end

							// Mark used vertices for pinched-vertex fan count check
							a0 = mem64[stack + frame.vused_buf]
							t1 = mem8[a0 + a2]
							if t1 == 0 then
								t1 = 1
								mem8[a0 + a2] = t1
								t1 = mem64[stack + frame.used_verts]
								t1 += 1
								mem64[stack + frame.used_verts] = t1
							end
							t1 = mem8[a0 + a3]
							if t1 == 0 then
								t1 = 1
								mem8[a0 + a3] = t1
								t1 = mem64[stack + frame.used_verts]
								t1 += 1
								mem64[stack + frame.used_verts] = t1
							end
							t1 = mem8[a0 + a4]
							if t1 == 0 then
								t1 = 1
								mem8[a0 + a4] = t1
								t1 = mem64[stack + frame.used_verts]
								t1 += 1
								mem64[stack + frame.used_verts] = t1
							end

							// Load center-translated vertex coordinates into v0, v1, v2
							t1 = i
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							k = mem32[a0 + t1]
							k <<= 3
							addr_stack @tmp, frame.center
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a0 + k]
							a1 = mem64[tmp + fm.Vec3f64.x]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.v0
							mem64[t0 + fm.Vec3f64.x] = r0
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a0 = mem64[a0 + k]
							a1 = mem64[tmp + fm.Vec3f64.y]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.v0
							mem64[t0 + fm.Vec3f64.y] = r0
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a0 = mem64[a0 + k]
							a1 = mem64[tmp + fm.Vec3f64.z]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.v0
							mem64[t0 + fm.Vec3f64.z] = r0

							t1 = i
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							k = mem32[a0 + t1]
							k <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a0 + k]
							a1 = mem64[tmp + fm.Vec3f64.x]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.v1
							mem64[t0 + fm.Vec3f64.x] = r0
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a0 = mem64[a0 + k]
							a1 = mem64[tmp + fm.Vec3f64.y]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.v1
							mem64[t0 + fm.Vec3f64.y] = r0
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a0 = mem64[a0 + k]
							a1 = mem64[tmp + fm.Vec3f64.z]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.v1
							mem64[t0 + fm.Vec3f64.z] = r0

							t1 = i
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							k = mem32[a0 + t1]
							k <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a0 + k]
							a1 = mem64[tmp + fm.Vec3f64.x]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.v2
							mem64[t0 + fm.Vec3f64.x] = r0
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a0 = mem64[a0 + k]
							a1 = mem64[tmp + fm.Vec3f64.y]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.v2
							mem64[t0 + fm.Vec3f64.y] = r0
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a0 = mem64[a0 + k]
							a1 = mem64[tmp + fm.Vec3f64.z]
							r0 = f64_sub(a0, a1)
							addr_stack @t0, frame.v2
							mem64[t0 + fm.Vec3f64.z] = r0

							// Signed 6*volume += dot(v0, cross(v1, v2))
							addr_stack @a0, frame.v1
							addr_stack @a1, frame.v2
							addr_stack @a2, frame.cr
							invoke fm.vec3_cross
							addr_stack @a0, frame.v0
							addr_stack @a1, frame.cr
							invoke fm.vec3_dot
							a1 = r0
							a0 = mem64[stack + frame.vol6]
							r0 = f64_add(a0, a1)
							mem64[stack + frame.vol6] = r0

							// In-place e1 = v1 - v0, e2 = v2 - v0; 2*area += |cross(e1, e2)|
							addr_stack @k, frame.v0
							addr_stack @tmp, frame.v1
							a0 = mem64[tmp + fm.Vec3f64.x]
							a1 = mem64[k + fm.Vec3f64.x]
							r0 = f64_sub(a0, a1)
							mem64[tmp + fm.Vec3f64.x] = r0
							a0 = mem64[tmp + fm.Vec3f64.y]
							a1 = mem64[k + fm.Vec3f64.y]
							r0 = f64_sub(a0, a1)
							mem64[tmp + fm.Vec3f64.y] = r0
							a0 = mem64[tmp + fm.Vec3f64.z]
							a1 = mem64[k + fm.Vec3f64.z]
							r0 = f64_sub(a0, a1)
							mem64[tmp + fm.Vec3f64.z] = r0

							addr_stack @tmp, frame.v2
							a0 = mem64[tmp + fm.Vec3f64.x]
							a1 = mem64[k + fm.Vec3f64.x]
							r0 = f64_sub(a0, a1)
							mem64[tmp + fm.Vec3f64.x] = r0
							a0 = mem64[tmp + fm.Vec3f64.y]
							a1 = mem64[k + fm.Vec3f64.y]
							r0 = f64_sub(a0, a1)
							mem64[tmp + fm.Vec3f64.y] = r0
							a0 = mem64[tmp + fm.Vec3f64.z]
							a1 = mem64[k + fm.Vec3f64.z]
							r0 = f64_sub(a0, a1)
							mem64[tmp + fm.Vec3f64.z] = r0

							addr_stack @a0, frame.v1
							addr_stack @a1, frame.v2
							addr_stack @a2, frame.cr
							invoke fm.vec3_cross
							addr_stack @a0, frame.cr
							addr_stack @a1, frame.cr
							invoke fm.vec3_dot
							a0 := r0
							r0 = f64_sqrt(a0)
							tmp = r0
							// Degenerate zero-area triangle guard (tri_area2 <= 0 or NaN)
							a0 = tmp
							a1 = 0
							r0 = f64_cmp_lt(a1, a0)
							if r0 == 0 then
								t1 = 1
								mem64[stack + frame.has_bad] = t1
							end
							a0 = mem64[stack + frame.area2]
							a1 = tmp
							r0 = f64_add(a0, a1)
							mem64[stack + frame.area2] = r0

							// Append 3 directed half-edges: [key = (lo<<33)|(hi<<1)|dir, c_pair = (c_lo<<32)|c_hi]
							t1 = i
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							k = mem32[a0 + t1]      // i0
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							tmp = mem32[a0 + t1]    // i1
							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a4 = mem32[a0 + t1]     // i2

							// Base corner index c0 = 3 * i
							a3 = i
							a3 <<= 1
							a3 += i

							// Half-edge 0: (i0=k -> i1=tmp), corners (c0=a3, c1=a3+1)
							a0 = k
							a1 = tmp
							if a0 <u a1 then
								a0 <<= 33
								a1 <<= 1
								a0 |= a1
								a2 = a3
								a2 <<= 32
								t0 = a3
								t0 += 1
								a2 |= t0
							else
								a1 <<= 33
								a0 <<= 1
								a0 |= a1
								a0 |= 1
								a2 = a3
								a2 += 1
								a2 <<= 32
								a2 |= a3
							end
							t0 = mem64[stack + frame.edge_n]
							t1 = t0
							t1 <<= 4
							a1 = mem64[stack + frame.edge_buf]
							t1 += a1
							mem64[t1] = a0
							mem64[t1 + 8] = a2
							t0 += 1
							mem64[stack + frame.edge_n] = t0

							// Half-edge 1: (i1=tmp -> i2=a4), corners (c1=a3+1, c2=a3+2)
							a0 = tmp
							a1 = a4
							if a0 <u a1 then
								a0 <<= 33
								a1 <<= 1
								a0 |= a1
								a2 = a3
								a2 += 1
								a2 <<= 32
								t0 = a3
								t0 += 2
								a2 |= t0
							else
								a1 <<= 33
								a0 <<= 1
								a0 |= a1
								a0 |= 1
								a2 = a3
								a2 += 2
								a2 <<= 32
								t0 = a3
								t0 += 1
								a2 |= t0
							end
							t0 = mem64[stack + frame.edge_n]
							t1 = t0
							t1 <<= 4
							a1 = mem64[stack + frame.edge_buf]
							t1 += a1
							mem64[t1] = a0
							mem64[t1 + 8] = a2
							t0 += 1
							mem64[stack + frame.edge_n] = t0

							// Half-edge 2: (i2=a4 -> i0=k), corners (c2=a3+2, c0=a3)
							a0 = a4
							a1 = k
							if a0 <u a1 then
								a0 <<= 33
								a1 <<= 1
								a0 |= a1
								a2 = a3
								a2 += 2
								a2 <<= 32
								a2 |= a3
							else
								a1 <<= 33
								a0 <<= 1
								a0 |= a1
								a0 |= 1
								a2 = a3
								a2 <<= 32
								t0 = a3
								t0 += 2
								a2 |= t0
							end
							t0 = mem64[stack + frame.edge_n]
							t1 = t0
							t1 <<= 4
							a1 = mem64[stack + frame.edge_buf]
							t1 += a1
							mem64[t1] = a0
							mem64[t1 + 8] = a2
							t0 += 1
							mem64[stack + frame.edge_n] = t0
						end

						i += 1
						t0 = mem32[mp + abi0.EditMesh.tri_count]
					end

					// Finalize volume = vol6 / 6.0 and area = area2 * 0.5
					a0 = mem64[stack + frame.vol6]
					movi @a1, fm.F64_SIX
					r0 = f64_div(a0, a1)
					mem64[inv + abi0.MeshInvariants.volume] = r0

					a0 = mem64[stack + frame.area2]
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[inv + abi0.MeshInvariants.area] = r0

					// 3. Iterative O(F log F) Heapsort of 16-byte directed half-edge records
					a0 = mem64[stack + frame.edge_buf]
					a1 = mem64[stack + frame.edge_n]
					invoke _heapsort_edges16

					// 4. Linear run-length scan over sorted edges:
					//    - Count unique undirected edges E, boundary B (total==1),
					//      non-manifold NM (total>2 OR same-winding total==2 with fwd!=1||rev!=1)
					//    - Merge triangle corners across valid manifold interior edges (fwd==1 && rev==1)
					//      to detect pinched/non-manifold vertices (total_fans > used_verts)
					//    - Merge vertex endpoints in uf_buf to count connected components
					k = mem64[stack + frame.edge_buf]
					t0 = mem64[stack + frame.edge_n]
					i = 0
					while i <u t0 do
						a0 = i
						a0 <<= 4
						a1 = mem64[k + a0]
						tmp = a1
						tmp >>= 1               // base_key = (lo<<32)|hi
						a3 = 0                  // fwd count (dir==0)
						a4 = 0                  // rev count (dir==1)
						a2 = i
						while a2 <u t0 do
							t1 = a2
							t1 <<= 4
							t1 = mem64[k + t1]
							a0 = t1
							a0 >>= 1
							if a0 ~= tmp then
								break
							end
							t1 &= 1
							if t1 == 0 then
								a3 += 1
							else
								a4 += 1
							end
							a2 += 1
						end

						t1 = mem32[inv + abi0.MeshInvariants.e_count]
						t1 += 1
						mem32[inv + abi0.MeshInvariants.e_count] = t1:32

						a0 = a3
						a0 += a4                // total incident half-edges
						if a0 == 1 then
							t1 = mem32[inv + abi0.MeshInvariants.b_edges]
							t1 += 1
							mem32[inv + abi0.MeshInvariants.b_edges] = t1:32
							i = a2
						elseif a0 == 2 then
							if a3 == 1 then
								if a4 == 1 then
									// Valid manifold interior edge (1 fwd + 1 rev): merge corner fans at lo and hi
									t1 = i
									t1 <<= 4
									t1 += k
									a0 = mem64[t1 + 8]
									a1 = mem64[t1 + 24]
									addr_stack @t0, frame.v0
									mem64[t0] = a0
									mem64[t0 + 8] = a1
									i = a2

									a1 = a0
									a1 >>= 32
									a2 = mem64[t0 + 8]
									a2 >>= 32
									a0 = mem64[stack + frame.cuf_buf]
									invoke _uf_union
									if r0 ~= 0 then
										t0 = mem64[stack + frame.total_fans]
										t0 -= 1
										mem64[stack + frame.total_fans] = t0
									end

									addr_stack @t0, frame.v0
									movi @t1, 0xFFFFFFFF
									a1 = mem64[t0]
									a1 &= t1
									a2 = mem64[t0 + 8]
									a2 &= t1
									a0 = mem64[stack + frame.cuf_buf]
									invoke _uf_union
									if r0 ~= 0 then
										t0 = mem64[stack + frame.total_fans]
										t0 -= 1
										mem64[stack + frame.total_fans] = t0
									end
								else
									t1 = mem32[inv + abi0.MeshInvariants.nm_edges]
									t1 += 1
									mem32[inv + abi0.MeshInvariants.nm_edges] = t1:32
									i = a2
								end
							else
								// Same-winding non-manifold edge (fwd==2||rev==2)
								t1 = mem32[inv + abi0.MeshInvariants.nm_edges]
								t1 += 1
								mem32[inv + abi0.MeshInvariants.nm_edges] = t1:32
								i = a2
							end
						else
							t1 = mem32[inv + abi0.MeshInvariants.nm_edges]
							t1 += 1
							mem32[inv + abi0.MeshInvariants.nm_edges] = t1:32
							i = a2
						end

						// Union-find merge of undirected edge endpoints (lo, hi)
						a1 = tmp
						a1 >>= 32
						a2 = tmp
						movi @t1, 0xFFFFFFFF
						a2 &= t1
						a3 = mem32[mp + abi0.EditMesh.vert_count]
						if a1 <u a3 then
							if a2 <u a3 then
								a0 = mem64[stack + frame.uf_buf]
								invoke _uf_union
								if r0 ~= 0 then
									t0 = mem64[stack + frame.comps]
									t0 -= 1
									mem64[stack + frame.comps] = t0
								end
							end
						end

						t0 = mem64[stack + frame.edge_n]
					end

					// Free temp topology buffer
					a0 = mem64[stack + frame.edge_buf]
					a1 = mem64[stack + frame.edge_cap]
					invoke vm.free

					// Store connected components and compute Euler genus g = (2*comps - (V - E + F)) / 2
					t0 = mem64[stack + frame.comps]
					mem32[inv + abi0.MeshInvariants.comps] = t0:32
					t1 = t0
					t1 <<= 1                    // 2 * comps
					t0 = mem32[inv + abi0.MeshInvariants.v_count]
					a0 = mem32[inv + abi0.MeshInvariants.e_count]
					t0 -= a0
					a0 = mem32[inv + abi0.MeshInvariants.f_count]
					t0 += a0                    // chi = V - E + F
					t1 -= t0                    // 2*comps - chi
					if t1 <s 0 then
						t0 = 0
						t0 -= t1
						t0 >>= 1
						t1 = 0
						t1 -= t0
					else
						t1 >>= 1
					end
					mem32[inv + abi0.MeshInvariants.genus] = t1:32

					// Sound watertightness gate:
					//   f_count > 0 && nm_edges == 0 && b_edges == 0 && has_bad == 0 &&
					//   total_fans == used_verts (no pinched verts) &&
					//   volume > 0 && area > 0 && volume / (area * sqrt(area)) > 1e-9
					t0 = mem32[inv + abi0.MeshInvariants.f_count]
					t1 = mem32[inv + abi0.MeshInvariants.nm_edges]
					a0 = mem32[inv + abi0.MeshInvariants.b_edges]
					a1 = mem64[stack + frame.has_bad]
					a2 = mem64[stack + frame.total_fans]
					a3 = mem64[stack + frame.used_verts]
					if t0 >u 0 then
						if t1 == 0 then
							if a0 == 0 then
								if a1 == 0 then
									if a2 == a3 then
										// Check volume & area finite and > 0
										movi @tmp, F64_EXP_MASK
										a0 = mem64[inv + abi0.MeshInvariants.volume]
										t0 = a0
										t0 &= tmp
										a1 = mem64[inv + abi0.MeshInvariants.area]
										t1 = a1
										t1 &= tmp
										if t0 ~= tmp then
											if t1 ~= tmp then
												a1 = 0
												r0 = f64_cmp_lt(a1, a0)
												if r0 ~= 0 then
													a0 = mem64[inv + abi0.MeshInvariants.area]
													a1 = 0
													r0 = f64_cmp_lt(a1, a0)
													if r0 ~= 0 then
														// Compactness: volume / (area * sqrt(area)) > 1e-9
														a0 = mem64[inv + abi0.MeshInvariants.area]
														r0 = f64_sqrt(a0)
														a0 := r0
														a1 = mem64[inv + abi0.MeshInvariants.area]
														r0 = f64_mul(a0, a1)
														a1 = r0
														a0 = mem64[inv + abi0.MeshInvariants.volume]
														r0 = f64_div(a0, a1)
														a0 := r0
														movi @a1, F64_1E_9
														r0 = f64_cmp_lt(a1, a0)
														if r0 ~= 0 then
															t0 = 1
															mem32[inv + abi0.MeshInvariants.watertight] = t0:32
														end
													end
												end
											end
										end
									end
								end
							end
						end
					end

					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// mesh_check_intent(arg0=*MeshInvariants, arg1=mesh_intent) -> ret0=REGI_OK / REGI_ERR_STRICT
align 4
check_intent:
	do
		let inv @ abi.arg0, intent @ abi.arg1, res @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		if intent == abi0.MeshIntent.SOLID then
			t0 = mem32[inv + abi0.MeshInvariants.watertight]
			if t0 ~= 0 then
				res = abi0.REGI_OK
			else
				res = abi0.REGI_ERR_STRICT
			end
		elseif intent == abi0.MeshIntent.SURFACE then
			t0 = mem32[inv + abi0.MeshInvariants.f_count]
			t1 = mem32[inv + abi0.MeshInvariants.nm_edges]
			if t0 >u 0 then
				if t1 == 0 then
					res = abi0.REGI_OK
				else
					res = abi0.REGI_ERR_STRICT
				end
			else
				res = abi0.REGI_ERR_STRICT
			end
		else
			res = abi0.REGI_OK
		end
		ret
	end

// ---- Semantic Placement (on / align) ----

// mesh_on(arg0=*EditMesh subject, arg1=*EditMesh target) -> ret0=REGI_OK / error
// Places subject cleanly on top of target (dz = target.max_z - subject.min_z).
align 4
place_on:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, locals(inv_s: u8[96], inv_t: u8[96]), align 16
			let sub @ abi.s0, tgt @ abi.s1
			sub = a0
			tgt = a1

			a0 = sub
			addr_stack @a1, frame.inv_s
			invoke compute_aabb
			if r0 == 0 then
				a0 = tgt
				addr_stack @a1, frame.inv_t
				invoke compute_aabb
				if r0 == 0 then
					addr_stack @a0, frame.inv_t
					a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
					addr_stack @a1, frame.inv_s
					a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
					r0 = f64_sub(a0, a1)
					a3 = r0
					a0 = sub
					a1 = 0
					a2 = 0
					invoke move
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// mesh_align(arg0=*EditMesh subject, arg1=*EditMesh target, arg2=axis_mask) -> ret0=REGI_OK / error
// Centers subject on target along axes specified in axis_mask (ALIGN_X | ALIGN_Y | ALIGN_Z).
align 4
align_to:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv_s: u8[96], inv_t: u8[96], dx: u64, dy: u64, dz: u64), align 16
			let sub @ abi.s0, tgt @ abi.s1, mask @ abi.s2
			sub = a0
			tgt = a1
			mask = a2
			t0 = 0
			mem64[stack + frame.dx] = t0
			mem64[stack + frame.dy] = t0
			mem64[stack + frame.dz] = t0

			a0 = sub
			addr_stack @a1, frame.inv_s
			invoke compute_aabb
			if r0 == 0 then
				a0 = tgt
				addr_stack @a1, frame.inv_t
				invoke compute_aabb
				if r0 == 0 then
					t0 = mask
					t0 &= ALIGN_X
					if t0 ~= 0 then
						addr_stack @a0, frame.inv_t
						a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
						a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, fm.F64_HALF
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.dx] = r0

						addr_stack @a0, frame.inv_s
						a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
						a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, fm.F64_HALF
						r0 = f64_mul(a0, a1)
						a1 = r0
						a0 = mem64[stack + frame.dx]
						r0 = f64_sub(a0, a1)
						mem64[stack + frame.dx] = r0
					end

					t0 = mask
					t0 &= ALIGN_Y
					if t0 ~= 0 then
						addr_stack @a0, frame.inv_t
						a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
						a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, fm.F64_HALF
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.dy] = r0

						addr_stack @a0, frame.inv_s
						a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
						a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, fm.F64_HALF
						r0 = f64_mul(a0, a1)
						a1 = r0
						a0 = mem64[stack + frame.dy]
						r0 = f64_sub(a0, a1)
						mem64[stack + frame.dy] = r0
					end

					t0 = mask
					t0 &= ALIGN_Z
					if t0 ~= 0 then
						addr_stack @a0, frame.inv_t
						a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
						a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, fm.F64_HALF
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.dz] = r0

						addr_stack @a0, frame.inv_s
						a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
						a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, fm.F64_HALF
						r0 = f64_mul(a0, a1)
						a1 = r0
						a0 = mem64[stack + frame.dz]
						r0 = f64_sub(a0, a1)
						mem64[stack + frame.dz] = r0
					end

					a0 = sub
					a1 = mem64[stack + frame.dx]
					a2 = mem64[stack + frame.dy]
					a3 = mem64[stack + frame.dz]
					invoke move
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ---- Pairwise Contacts Classification (Separated / Touching / Overlapping) ----

// mesh_check_contact(arg0=*MeshInvariants a, arg1=*MeshInvariants b, arg2=eps_f64)
//   -> (ret0=CONTACT_SEPARATED|TOUCHING|OVERLAPPING, ret1=signed_gap_f64)
align 4
check_contact:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(gx: u64, gy: u64, gz: u64), align 16
			let ia @ abi.s0, ib @ abi.s1, eps @ abi.s2, gap @ abi.s3
			ia = a0
			ib = a1
			eps = a2

			// gap_x = max(a.min_x - b.max_x, b.min_x - a.max_x)
			a0 = mem64[ia + abi0.MeshInvariants.bbox_min_x]
			a1 = mem64[ib + abi0.MeshInvariants.bbox_max_x]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.gx] = r0
			a0 = mem64[ib + abi0.MeshInvariants.bbox_min_x]
			a1 = mem64[ia + abi0.MeshInvariants.bbox_max_x]
			r0 = f64_sub(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.gx]
			r0 = f64_max(a0, a1)
			mem64[stack + frame.gx] = r0

			// gap_y
			a0 = mem64[ia + abi0.MeshInvariants.bbox_min_y]
			a1 = mem64[ib + abi0.MeshInvariants.bbox_max_y]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.gy] = r0
			a0 = mem64[ib + abi0.MeshInvariants.bbox_min_y]
			a1 = mem64[ia + abi0.MeshInvariants.bbox_max_y]
			r0 = f64_sub(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.gy]
			r0 = f64_max(a0, a1)
			mem64[stack + frame.gy] = r0

			// gap_z
			a0 = mem64[ia + abi0.MeshInvariants.bbox_min_z]
			a1 = mem64[ib + abi0.MeshInvariants.bbox_max_z]
			r0 = f64_sub(a0, a1)
			mem64[stack + frame.gz] = r0
			a0 = mem64[ib + abi0.MeshInvariants.bbox_min_z]
			a1 = mem64[ia + abi0.MeshInvariants.bbox_max_z]
			r0 = f64_sub(a0, a1)
			a1 = r0
			a0 = mem64[stack + frame.gz]
			r0 = f64_max(a0, a1)
			mem64[stack + frame.gz] = r0

			// signed_gap = max(gx, gy, gz)
			a0 = mem64[stack + frame.gx]
			a1 = mem64[stack + frame.gy]
			r0 = f64_max(a0, a1)
			a0 := r0
			a1 = mem64[stack + frame.gz]
			r0 = f64_max(a0, a1)
			gap = r0

			a0 = gap
			a1 = eps
			r0 = f64_cmp_lt(a1, a0)
			if r0 ~= 0 then
				r0 = ContactKind.SEPARATED
				r1 = gap
			else
				a0 = eps
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				a1 = r0
				a0 = gap
				r0 = f64_cmp_lt(a0, a1)
				if r0 ~= 0 then
					r0 = ContactKind.OVERLAPPING
					r1 = gap
				else
					r0 = ContactKind.TOUCHING
					r1 = gap
				end
			end
		end
		ret
	end

// ---- Exact Narrow-Phase Mesh-Mesh Contact Helpers ----

// _load_tri(arg0=*EditMesh, arg1=tri_idx, arg2=*u8 out_tri72)
// Loads triangle vertices (A, B, C) into out_tri[0..23], [24..47], [48..71].
align 4
_load_tri:
	do
		let mp @ abi.arg0, tidx @ abi.arg1, outp @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1, a3 @ abi.arg3, a4 @ abi.arg4

		tidx <<= 2

		a3 = mem64[mp + abi0.EditMesh.tris_i0]
		t0 = mem32[a3 + tidx]
		t0 <<= 3
		a4 = mem64[mp + abi0.EditMesh.verts_x]
		t1 = mem64[a4 + t0]
		mem64[outp] = t1
		a4 = mem64[mp + abi0.EditMesh.verts_y]
		t1 = mem64[a4 + t0]
		mem64[outp + 8] = t1
		a4 = mem64[mp + abi0.EditMesh.verts_z]
		t1 = mem64[a4 + t0]
		mem64[outp + 16] = t1

		a3 = mem64[mp + abi0.EditMesh.tris_i1]
		t0 = mem32[a3 + tidx]
		t0 <<= 3
		a4 = mem64[mp + abi0.EditMesh.verts_x]
		t1 = mem64[a4 + t0]
		mem64[outp + 24] = t1
		a4 = mem64[mp + abi0.EditMesh.verts_y]
		t1 = mem64[a4 + t0]
		mem64[outp + 32] = t1
		a4 = mem64[mp + abi0.EditMesh.verts_z]
		t1 = mem64[a4 + t0]
		mem64[outp + 40] = t1

		a3 = mem64[mp + abi0.EditMesh.tris_i2]
		t0 = mem32[a3 + tidx]
		t0 <<= 3
		a4 = mem64[mp + abi0.EditMesh.verts_x]
		t1 = mem64[a4 + t0]
		mem64[outp + 48] = t1
		a4 = mem64[mp + abi0.EditMesh.verts_y]
		t1 = mem64[a4 + t0]
		mem64[outp + 56] = t1
		a4 = mem64[mp + abi0.EditMesh.verts_z]
		t1 = mem64[a4 + t0]
		mem64[outp + 64] = t1
		ret
	end

// _aabb_dist_sq(arg0=*f64[6] box_a, arg1=*f64[6] box_b) -> ret0=dist_sq_f64
// Computes exact squared Euclidean distance between two [min_x..max_z] AABBs (0.0 if overlapping/touching).
align 4
_aabb_dist_sq:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let ba @ abi.s0, bb @ abi.s1, acc @ abi.s2, g @ abi.s3
			ba = a0
			bb = a1
			acc = 0

			// X gap
			a0 = mem64[ba]
			a1 = mem64[bb + 24]
			r0 = f64_sub(a0, a1)
			g = r0
			a0 = mem64[bb]
			a1 = mem64[ba + 24]
			r0 = f64_sub(a0, a1)
			a1 = r0
			a0 = g
			r0 = f64_max(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			a1 = a0
			r0 = f64_mul(a0, a1)
			acc = r0

			// Y gap
			a0 = mem64[ba + 8]
			a1 = mem64[bb + 32]
			r0 = f64_sub(a0, a1)
			g = r0
			a0 = mem64[bb + 8]
			a1 = mem64[ba + 32]
			r0 = f64_sub(a0, a1)
			a1 = r0
			a0 = g
			r0 = f64_max(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			a1 = a0
			r0 = f64_mul(a0, a1)
			a1 = r0
			a0 = acc
			r0 = f64_add(a0, a1)
			acc = r0

			// Z gap
			a0 = mem64[ba + 16]
			a1 = mem64[bb + 40]
			r0 = f64_sub(a0, a1)
			g = r0
			a0 = mem64[bb + 16]
			a1 = mem64[ba + 40]
			r0 = f64_sub(a0, a1)
			a1 = r0
			a0 = g
			r0 = f64_max(a0, a1)
			a0 := r0
			a1 = 0
			r0 = f64_max(a0, a1)
			a0 := r0
			a1 = a0
			r0 = f64_mul(a0, a1)
			a1 = r0
			a0 = acc
			r0 = f64_add(a0, a1)
		end
		ret
	end

// _pt_tri_dist_sq(arg0=*Vec3 P, arg1=*Vec3[3] tri) -> ret0=dist_sq_f64
// Exact Ericson Voronoi-region point-to-triangle squared distance.
align 4
_pt_tri_dist_sq:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ab: u8[24], ac: u8[24], ap: u8[24], bp: u8[24], cp: u8[24], qv: u8[24], diff: u8[24], d1: u64, d2: u64, d3: u64, d4: u64, d5: u64, d6: u64, va: u64, vb: u64, vc: u64), align 16
			let pp @ abi.s0, tp @ abi.s1, done @ abi.s2, res @ abi.s3
			pp = a0
			tp = a1
			done = 0
			res = 0

			// ab = B - A, ac = C - A, ap = P - A
			addr_stack @a0, frame.ab
			a1 = tp
			a1 += 24
			a2 = tp
			invoke fm.vec3_sub

			addr_stack @a0, frame.ac
			a1 = tp
			a1 += 48
			a2 = tp
			invoke fm.vec3_sub

			addr_stack @a0, frame.ap
			a1 = pp
			a2 = tp
			invoke fm.vec3_sub

			// d1 = dot(ab, ap), d2 = dot(ac, ap)
			addr_stack @a0, frame.ab
			addr_stack @a1, frame.ap
			invoke fm.vec3_dot
			mem64[stack + frame.d1] = r0

			addr_stack @a0, frame.ac
			addr_stack @a1, frame.ap
			invoke fm.vec3_dot
			mem64[stack + frame.d2] = r0

			// Region A: d1 <= 0 && d2 <= 0
			a0 = mem64[stack + frame.d1]
			a1 = 0
			r0 = f64_cmp_le(a0, a1)
			if r0 ~= 0 then
				a0 = mem64[stack + frame.d2]
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					addr_stack @a0, frame.ap
					addr_stack @a1, frame.ap
					invoke fm.vec3_dot
					res = r0
					done = 1
				end
			end

			if done == 0 then
				// bp = P - B; d3 = dot(ab, bp), d4 = dot(ac, bp)
				addr_stack @a0, frame.bp
				a1 = pp
				a2 = tp
				a2 += 24
				invoke fm.vec3_sub

				addr_stack @a0, frame.ab
				addr_stack @a1, frame.bp
				invoke fm.vec3_dot
				mem64[stack + frame.d3] = r0

				addr_stack @a0, frame.ac
				addr_stack @a1, frame.bp
				invoke fm.vec3_dot
				mem64[stack + frame.d4] = r0

				// Region B: d3 >= 0 && d4 <= d3
				a0 = 0
				a1 = mem64[stack + frame.d3]
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					a0 = mem64[stack + frame.d4]
					a1 = mem64[stack + frame.d3]
					r0 = f64_cmp_le(a0, a1)
					if r0 ~= 0 then
						addr_stack @a0, frame.bp
						addr_stack @a1, frame.bp
						invoke fm.vec3_dot
						res = r0
						done = 1
					end
				end
			end

			if done == 0 then
				// vc = d1*d4 - d3*d2; Region AB: vc <= 0 && d1 >= 0 && d3 <= 0
				a0 = mem64[stack + frame.d1]
				a1 = mem64[stack + frame.d4]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.vc] = r0
				a0 = mem64[stack + frame.d3]
				a1 = mem64[stack + frame.d2]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.vc]
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.vc] = r0

				a0 := r0
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					a0 = 0
					a1 = mem64[stack + frame.d1]
					r0 = f64_cmp_le(a0, a1)
					if r0 ~= 0 then
						a0 = mem64[stack + frame.d3]
						a1 = 0
						r0 = f64_cmp_le(a0, a1)
						if r0 ~= 0 then
							a0 = mem64[stack + frame.d1]
							a1 = mem64[stack + frame.d3]
							r0 = f64_sub(a0, a1)
							t0 = r0
							a0 := r0
							movi @a1, F64_1E_24
							r0 = f64_cmp_lt(a1, a0)
							if r0 ~= 0 then
								a0 = mem64[stack + frame.d1]
								a1 = t0
								r0 = f64_div(a0, a1)
								a2 = r0
							else
								a2 = 0
							end
							addr_stack @a0, frame.qv
							addr_stack @a1, frame.ab
							invoke fm.vec3_scale
							addr_stack @a0, frame.qv
							a1 = tp
							addr_stack @a2, frame.qv
							invoke fm.vec3_add
							addr_stack @a0, frame.diff
							a1 = pp
							addr_stack @a2, frame.qv
							invoke fm.vec3_sub
							addr_stack @a0, frame.diff
							addr_stack @a1, frame.diff
							invoke fm.vec3_dot
							res = r0
							done = 1
						end
					end
				end
			end

			if done == 0 then
				// cp = P - C; d5 = dot(ab, cp), d6 = dot(ac, cp)
				addr_stack @a0, frame.cp
				a1 = pp
				a2 = tp
				a2 += 48
				invoke fm.vec3_sub

				addr_stack @a0, frame.ab
				addr_stack @a1, frame.cp
				invoke fm.vec3_dot
				mem64[stack + frame.d5] = r0

				addr_stack @a0, frame.ac
				addr_stack @a1, frame.cp
				invoke fm.vec3_dot
				mem64[stack + frame.d6] = r0

				// Region C: d6 >= 0 && d5 <= d6
				a0 = 0
				a1 = mem64[stack + frame.d6]
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					a0 = mem64[stack + frame.d5]
					a1 = mem64[stack + frame.d6]
					r0 = f64_cmp_le(a0, a1)
					if r0 ~= 0 then
						addr_stack @a0, frame.cp
						addr_stack @a1, frame.cp
						invoke fm.vec3_dot
						res = r0
						done = 1
					end
				end
			end

			if done == 0 then
				// vb = d5*d2 - d1*d6; Region AC: vb <= 0 && d2 >= 0 && d6 <= 0
				a0 = mem64[stack + frame.d5]
				a1 = mem64[stack + frame.d2]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.vb] = r0
				a0 = mem64[stack + frame.d1]
				a1 = mem64[stack + frame.d6]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.vb]
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.vb] = r0

				a0 := r0
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					a0 = 0
					a1 = mem64[stack + frame.d2]
					r0 = f64_cmp_le(a0, a1)
					if r0 ~= 0 then
						a0 = mem64[stack + frame.d6]
						a1 = 0
						r0 = f64_cmp_le(a0, a1)
						if r0 ~= 0 then
							a0 = mem64[stack + frame.d2]
							a1 = mem64[stack + frame.d6]
							r0 = f64_sub(a0, a1)
							t0 = r0
							a0 := r0
							movi @a1, F64_1E_24
							r0 = f64_cmp_lt(a1, a0)
							if r0 ~= 0 then
								a0 = mem64[stack + frame.d2]
								a1 = t0
								r0 = f64_div(a0, a1)
								a2 = r0
							else
								a2 = 0
							end
							addr_stack @a0, frame.qv
							addr_stack @a1, frame.ac
							invoke fm.vec3_scale
							addr_stack @a0, frame.qv
							a1 = tp
							addr_stack @a2, frame.qv
							invoke fm.vec3_add
							addr_stack @a0, frame.diff
							a1 = pp
							addr_stack @a2, frame.qv
							invoke fm.vec3_sub
							addr_stack @a0, frame.diff
							addr_stack @a1, frame.diff
							invoke fm.vec3_dot
							res = r0
							done = 1
						end
					end
				end
			end

			if done == 0 then
				// va = d3*d6 - d5*d4; Region BC: va <= 0 && (d4-d3) >= 0 && (d5-d6) >= 0
				a0 = mem64[stack + frame.d3]
				a1 = mem64[stack + frame.d6]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.va] = r0
				a0 = mem64[stack + frame.d5]
				a1 = mem64[stack + frame.d4]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.va]
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.va] = r0

				a0 := r0
				a1 = 0
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					a0 = mem64[stack + frame.d4]
					a1 = mem64[stack + frame.d3]
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.d1] = r0        // reuse d1 = d4 - d3
					a0 = 0
					a1 = mem64[stack + frame.d1]
					r0 = f64_cmp_le(a0, a1)
					if r0 ~= 0 then
						a0 = mem64[stack + frame.d5]
						a1 = mem64[stack + frame.d6]
						r0 = f64_sub(a0, a1)
						mem64[stack + frame.d2] = r0    // reuse d2 = d5 - d6
						a0 = 0
						a1 = mem64[stack + frame.d2]
						r0 = f64_cmp_le(a0, a1)
						if r0 ~= 0 then
							a0 = mem64[stack + frame.d1]
							a1 = mem64[stack + frame.d2]
							r0 = f64_add(a0, a1)
							t0 = r0
							a0 := r0
							movi @a1, F64_1E_24
							r0 = f64_cmp_lt(a1, a0)
							if r0 ~= 0 then
								a0 = mem64[stack + frame.d1]
								a1 = t0
								r0 = f64_div(a0, a1)
								mem64[stack + frame.d3] = r0
							else
								t0 = 0
								mem64[stack + frame.d3] = t0
							end
							// bc = C - B in diff, Q = B + w*bc
							addr_stack @a0, frame.diff
							a1 = tp
							a1 += 48
							a2 = tp
							a2 += 24
							invoke fm.vec3_sub
							addr_stack @a0, frame.qv
							addr_stack @a1, frame.diff
							a2 = mem64[stack + frame.d3]
							invoke fm.vec3_scale
							addr_stack @a0, frame.qv
							a1 = tp
							a1 += 24
							addr_stack @a2, frame.qv
							invoke fm.vec3_add
							addr_stack @a0, frame.diff
							a1 = pp
							addr_stack @a2, frame.qv
							invoke fm.vec3_sub
							addr_stack @a0, frame.diff
							addr_stack @a1, frame.diff
							invoke fm.vec3_dot
							res = r0
							done = 1
						end
					end
				end
			end

			if done == 0 then
				// Interior region ABC: Q = A + (vb/sum)*ab + (vc/sum)*ac
				a0 = mem64[stack + frame.va]
				a1 = mem64[stack + frame.vb]
				r0 = f64_add(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.vc]
				r0 = f64_add(a0, a1)
				mem64[stack + frame.d1] = r0            // sum
				a0 := r0
				movi @a1, F64_1E_24
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					a0 = mem64[stack + frame.vb]
					a1 = mem64[stack + frame.d1]
					r0 = f64_div(a0, a1)
					a2 = r0
					addr_stack @a0, frame.qv
					addr_stack @a1, frame.ab
					invoke fm.vec3_scale
					addr_stack @a0, frame.qv
					a1 = tp
					addr_stack @a2, frame.qv
					invoke fm.vec3_add

					a0 = mem64[stack + frame.vc]
					a1 = mem64[stack + frame.d1]
					r0 = f64_div(a0, a1)
					a2 = r0
					addr_stack @a0, frame.diff
					addr_stack @a1, frame.ac
					invoke fm.vec3_scale
					addr_stack @a0, frame.qv
					addr_stack @a1, frame.qv
					addr_stack @a2, frame.diff
					invoke fm.vec3_add

					addr_stack @a0, frame.diff
					a1 = pp
					addr_stack @a2, frame.qv
					invoke fm.vec3_sub
					addr_stack @a0, frame.diff
					addr_stack @a1, frame.diff
					invoke fm.vec3_dot
					res = r0
				else
					addr_stack @a0, frame.ap
					addr_stack @a1, frame.ap
					invoke fm.vec3_dot
					res = r0
				end
			end

			r0 = res
		end
		ret
	end

// _seg_seg_dist_sq(arg0=*Vec3 P1, arg1=*Vec3 Q1, arg2=*Vec3 P2, arg3=*Vec3 Q2) -> ret0=dist_sq_f64
// Exact Ericson §5.1.9 closest-points squared distance between two 3D line segments.
align 4
_seg_seg_dist_sq:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(d1: u8[24], d2: u8[24], rv: u8[24], c1: u8[24], c2: u8[24], sa: u64, sb: u64, sc: u64, se: u64, sf: u64, ps: u64, pt: u64), align 16
			let pa @ abi.s0, qa @ abi.s1, pb @ abi.s2, qb @ abi.s3
			pa = a0
			qa = a1
			pb = a2
			qb = a3

			// d1 = Q1 - P1, d2 = Q2 - P2, rv = P1 - P2
			addr_stack @a0, frame.d1
			a1 = qa
			a2 = pa
			invoke fm.vec3_sub

			addr_stack @a0, frame.d2
			a1 = qb
			a2 = pb
			invoke fm.vec3_sub

			addr_stack @a0, frame.rv
			a1 = pa
			a2 = pb
			invoke fm.vec3_sub

			addr_stack @a0, frame.d1
			addr_stack @a1, frame.d1
			invoke fm.vec3_dot
			mem64[stack + frame.sa] = r0

			addr_stack @a0, frame.d2
			addr_stack @a1, frame.d2
			invoke fm.vec3_dot
			mem64[stack + frame.se] = r0

			addr_stack @a0, frame.d2
			addr_stack @a1, frame.rv
			invoke fm.vec3_dot
			mem64[stack + frame.sf] = r0

			t0 = 0
			mem64[stack + frame.ps] = t0
			mem64[stack + frame.pt] = t0

			// Check if seg1 is degenerate (a <= 1e-24)
			a0 = mem64[stack + frame.sa]
			movi @a1, F64_1E_24
			r0 = f64_cmp_le(a0, a1)
			if r0 ~= 0 then
				a0 = mem64[stack + frame.se]
				movi @a1, F64_1E_24
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					a0 = mem64[stack + frame.sf]
					a1 = mem64[stack + frame.se]
					r0 = f64_div(a0, a1)
					a0 := r0
					a1 = 0
					r0 = f64_max(a0, a1)
					a0 := r0
					movi @a1, fm.F64_ONE
					r0 = f64_min(a0, a1)
					mem64[stack + frame.pt] = r0
				end
			else
				addr_stack @a0, frame.d1
				addr_stack @a1, frame.rv
				invoke fm.vec3_dot
				mem64[stack + frame.sc] = r0

				// Check if seg2 is degenerate (e <= 1e-24)
				a0 = mem64[stack + frame.se]
				movi @a1, F64_1E_24
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					a0 = mem64[stack + frame.sc]
					movi @t0, fm.F64_SIGN_MASK
					r0 := a0
					r0 ^= t0
					a0 := r0
					a1 = mem64[stack + frame.sa]
					r0 = f64_div(a0, a1)
					a0 := r0
					a1 = 0
					r0 = f64_max(a0, a1)
					a0 := r0
					movi @a1, fm.F64_ONE
					r0 = f64_min(a0, a1)
					mem64[stack + frame.ps] = r0
				else
					// General non-degenerate case
					addr_stack @a0, frame.d1
					addr_stack @a1, frame.d2
					invoke fm.vec3_dot
					mem64[stack + frame.sb] = r0

					// denom = a*e - b*b
					a0 = mem64[stack + frame.sa]
					a1 = mem64[stack + frame.se]
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.ps] = r0        // temp a*e
					a0 = mem64[stack + frame.sb]
					a1 = a0
					r0 = f64_mul(a0, a1)
					a1 = r0
					a0 = mem64[stack + frame.ps]
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.pt] = r0        // temp denom

					a0 := r0
					movi @a1, F64_1E_24
					r0 = f64_cmp_lt(a1, a0)
					if r0 ~= 0 then
						// s = clamp((b*f - c*e) / denom, 0, 1)
						a0 = mem64[stack + frame.sb]
						a1 = mem64[stack + frame.sf]
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.ps] = r0
						a0 = mem64[stack + frame.sc]
						a1 = mem64[stack + frame.se]
						r0 = f64_mul(a0, a1)
						a1 = r0
						a0 = mem64[stack + frame.ps]
						r0 = f64_sub(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.pt]
						r0 = f64_div(a0, a1)
						a0 := r0
						a1 = 0
						r0 = f64_max(a0, a1)
						a0 := r0
						movi @a1, fm.F64_ONE
						r0 = f64_min(a0, a1)
						mem64[stack + frame.ps] = r0
					else
						t0 = 0
						mem64[stack + frame.ps] = t0
					end

					// t = (b*s + f) / e
					a0 = mem64[stack + frame.sb]
					a1 = mem64[stack + frame.ps]
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.sf]
					r0 = f64_add(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.se]
					r0 = f64_div(a0, a1)
					mem64[stack + frame.pt] = r0

					// If t < 0: t = 0, s = clamp(-c / a, 0, 1)
					a0 := r0
					a1 = 0
					r0 = f64_cmp_lt(a0, a1)
					if r0 ~= 0 then
						t0 = 0
						mem64[stack + frame.pt] = t0
						a0 = mem64[stack + frame.sc]
						movi @t0, fm.F64_SIGN_MASK
						r0 := a0
						r0 ^= t0
						a0 := r0
						a1 = mem64[stack + frame.sa]
						r0 = f64_div(a0, a1)
						a0 := r0
						a1 = 0
						r0 = f64_max(a0, a1)
						a0 := r0
						movi @a1, fm.F64_ONE
						r0 = f64_min(a0, a1)
						mem64[stack + frame.ps] = r0
					else
						// Else if t > 1: t = 1, s = clamp((b - c) / a, 0, 1)
						a0 = mem64[stack + frame.pt]
						movi @a1, fm.F64_ONE
						r0 = f64_cmp_lt(a1, a0)
						if r0 ~= 0 then
							movi @t0, fm.F64_ONE
							mem64[stack + frame.pt] = t0
							a0 = mem64[stack + frame.sb]
							a1 = mem64[stack + frame.sc]
							r0 = f64_sub(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.sa]
							r0 = f64_div(a0, a1)
							a0 := r0
							a1 = 0
							r0 = f64_max(a0, a1)
							a0 := r0
							movi @a1, fm.F64_ONE
							r0 = f64_min(a0, a1)
							mem64[stack + frame.ps] = r0
						end
					end
				end
			end

			// c1 = P1 + s*d1, c2 = P2 + t*d2, return |c1 - c2|^2
			addr_stack @a0, frame.c1
			addr_stack @a1, frame.d1
			a2 = mem64[stack + frame.ps]
			invoke fm.vec3_scale
			addr_stack @a0, frame.c1
			a1 = pa
			addr_stack @a2, frame.c1
			invoke fm.vec3_add

			addr_stack @a0, frame.c2
			addr_stack @a1, frame.d2
			a2 = mem64[stack + frame.pt]
			invoke fm.vec3_scale
			addr_stack @a0, frame.c2
			a1 = pb
			addr_stack @a2, frame.c2
			invoke fm.vec3_add

			addr_stack @a0, frame.rv
			addr_stack @a1, frame.c1
			addr_stack @a2, frame.c2
			invoke fm.vec3_sub
			addr_stack @a0, frame.rv
			addr_stack @a1, frame.rv
			invoke fm.vec3_dot
		end
		ret
	end

// _seg_pierces_tri(arg0=*Vec3 P, arg1=*Vec3 Q, arg2=*Vec3[3] tri, arg3=eps_p_f64) -> ret0=1 if strict interior piercing else 0
align 4
_seg_pierces_tri:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(e1: u8[24], e2: u8[24], nv: u8[24], xp: u8[24], tmpv: u8[24], cr: u8[24], n2: u64, nlen: u64, dp: u64, dq: u64, neg_eps: u64), align 16
			let pp @ abi.s0, qp @ abi.s1, tp @ abi.s2, eps @ abi.s3, straddle @ abi.s4
			pp = a0
			qp = a1
			tp = a2
			eps = a3

			// e1 = B - A, e2 = C - A, nv = cross(e1, e2), n2 = dot(nv, nv)
			addr_stack @a0, frame.e1
			a1 = tp
			a1 += 24
			a2 = tp
			invoke fm.vec3_sub

			addr_stack @a0, frame.e2
			a1 = tp
			a1 += 48
			a2 = tp
			invoke fm.vec3_sub

			addr_stack @a0, frame.e1
			addr_stack @a1, frame.e2
			addr_stack @a2, frame.nv
			invoke fm.vec3_cross

			addr_stack @a0, frame.nv
			addr_stack @a1, frame.nv
			invoke fm.vec3_dot
			mem64[stack + frame.n2] = r0

			a0 := r0
			movi @a1, F64_1E_24
			r0 = f64_cmp_le(a0, a1)
			if r0 ~= 0 then
				r0 = 0
			else
				a0 = mem64[stack + frame.n2]
				r0 = f64_sqrt(a0)
				mem64[stack + frame.nlen] = r0

				// dp = dot(P - A, nv) / nlen, dq = dot(Q - A, nv) / nlen
				addr_stack @a0, frame.tmpv
				a1 = pp
				a2 = tp
				invoke fm.vec3_sub
				addr_stack @a0, frame.tmpv
				addr_stack @a1, frame.nv
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[stack + frame.nlen]
				r0 = f64_div(a0, a1)
				mem64[stack + frame.dp] = r0

				addr_stack @a0, frame.tmpv
				a1 = qp
				a2 = tp
				invoke fm.vec3_sub
				addr_stack @a0, frame.tmpv
				addr_stack @a1, frame.nv
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[stack + frame.nlen]
				r0 = f64_div(a0, a1)
				mem64[stack + frame.dq] = r0

				a0 = eps
				movi @t0, fm.F64_SIGN_MASK
				r0 := a0
				r0 ^= t0
				mem64[stack + frame.neg_eps] = r0

				// Check strict opposite sides: (dp > eps && dq < -eps) || (dp < -eps && dq > eps)
				straddle = 0
				a0 = mem64[stack + frame.dp]
				a1 = eps
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					a0 = mem64[stack + frame.dq]
					a1 = mem64[stack + frame.neg_eps]
					r0 = f64_cmp_lt(a0, a1)
					if r0 ~= 0 then
						straddle = 1
					end
				end
				if straddle == 0 then
					a0 = mem64[stack + frame.dp]
					a1 = mem64[stack + frame.neg_eps]
					r0 = f64_cmp_lt(a0, a1)
					if r0 ~= 0 then
						a0 = mem64[stack + frame.dq]
						a1 = eps
						r0 = f64_cmp_lt(a1, a0)
						if r0 ~= 0 then
							straddle = 1
						end
					end
				end

				if straddle == 0 then
					r0 = 0
				else
					// X = P + (dp / (dp - dq)) * (Q - P)
					a0 = mem64[stack + frame.dp]
					a1 = mem64[stack + frame.dq]
					r0 = f64_sub(a0, a1)
					a1 = r0
					a0 = mem64[stack + frame.dp]
					r0 = f64_div(a0, a1)
					mem64[stack + frame.dp] = r0        // t in (0, 1)

					addr_stack @a0, frame.tmpv
					a1 = qp
					a2 = pp
					invoke fm.vec3_sub
					addr_stack @a0, frame.xp
					addr_stack @a1, frame.tmpv
					a2 = mem64[stack + frame.dp]
					invoke fm.vec3_scale
					addr_stack @a0, frame.xp
					a1 = pp
					addr_stack @a2, frame.xp
					invoke fm.vec3_add

					// Barycentric strict interior test: all 3 coords > 1e-9
					// w = dot(cross(B - A, X - A), nv) / n2
					addr_stack @a0, frame.tmpv
					addr_stack @a1, frame.xp
					a2 = tp
					invoke fm.vec3_sub
					addr_stack @a0, frame.e1
					addr_stack @a1, frame.tmpv
					addr_stack @a2, frame.cr
					invoke fm.vec3_cross
					addr_stack @a0, frame.cr
					addr_stack @a1, frame.nv
					invoke fm.vec3_dot
					a0 := r0
					a1 = mem64[stack + frame.n2]
					r0 = f64_div(a0, a1)
					a0 := r0
					movi @a1, F64_1E_9
					r0 = f64_cmp_lt(a1, a0)
					if r0 == 0 then
						r0 = 0
					else
						// u = dot(cross(C - B, X - B), nv) / n2
						addr_stack @a0, frame.e1
						a1 = tp
						a1 += 48
						a2 = tp
						a2 += 24
						invoke fm.vec3_sub
						addr_stack @a0, frame.tmpv
						addr_stack @a1, frame.xp
						a2 = tp
						a2 += 24
						invoke fm.vec3_sub
						addr_stack @a0, frame.e1
						addr_stack @a1, frame.tmpv
						addr_stack @a2, frame.cr
						invoke fm.vec3_cross
						addr_stack @a0, frame.cr
						addr_stack @a1, frame.nv
						invoke fm.vec3_dot
						a0 := r0
						a1 = mem64[stack + frame.n2]
						r0 = f64_div(a0, a1)
						a0 := r0
						movi @a1, F64_1E_9
						r0 = f64_cmp_lt(a1, a0)
						if r0 == 0 then
							r0 = 0
						else
							// v = dot(cross(A - C, X - C), nv) / n2
							addr_stack @a0, frame.e1
							a1 = tp
							a2 = tp
							a2 += 48
							invoke fm.vec3_sub
							addr_stack @a0, frame.tmpv
							addr_stack @a1, frame.xp
							a2 = tp
							a2 += 48
							invoke fm.vec3_sub
							addr_stack @a0, frame.e1
							addr_stack @a1, frame.tmpv
							addr_stack @a2, frame.cr
							invoke fm.vec3_cross
							addr_stack @a0, frame.cr
							addr_stack @a1, frame.nv
							invoke fm.vec3_dot
							a0 := r0
							a1 = mem64[stack + frame.n2]
							r0 = f64_div(a0, a1)
							a0 := r0
							movi @a1, F64_1E_9
							r0 = f64_cmp_lt(a1, a0)
						end
					end
				end
			end
		end
		ret
	end

// _tri_tri_narrow(arg0=*Vec3[3] ta, arg1=*Vec3[3] tb, arg2=eps_p_f64, arg3=check_pierce)
//   -> (ret0=pierced_bool, ret1=min_dist_sq_f64)
align 4
_tri_tri_narrow:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(i: u64, j: u64), align 16
			let ta @ abi.s0, tb @ abi.s1, eps @ abi.s2, best @ abi.s3, pierced @ abi.s4
			ta = a0
			tb = a1
			eps = a2
			pierced = 0
			movi @best, fm.F64_POS_INF

			if a3 ~= 0 then
				// Test 3 edges of ta against tb, then 3 edges of tb against ta
				a0 = ta
				a1 = ta
				a1 += 24
				a2 = tb
				a3 = eps
				invoke _seg_pierces_tri
				if r0 ~= 0 then
					pierced = 1
				end

				if pierced == 0 then
					a0 = ta
					a0 += 24
					a1 = ta
					a1 += 48
					a2 = tb
					a3 = eps
					invoke _seg_pierces_tri
					if r0 ~= 0 then
						pierced = 1
					end
				end

				if pierced == 0 then
					a0 = ta
					a0 += 48
					a1 = ta
					a2 = tb
					a3 = eps
					invoke _seg_pierces_tri
					if r0 ~= 0 then
						pierced = 1
					end
				end

				if pierced == 0 then
					a0 = tb
					a1 = tb
					a1 += 24
					a2 = ta
					a3 = eps
					invoke _seg_pierces_tri
					if r0 ~= 0 then
						pierced = 1
					end
				end

				if pierced == 0 then
					a0 = tb
					a0 += 24
					a1 = tb
					a1 += 48
					a2 = ta
					a3 = eps
					invoke _seg_pierces_tri
					if r0 ~= 0 then
						pierced = 1
					end
				end

				if pierced == 0 then
					a0 = tb
					a0 += 48
					a1 = tb
					a2 = ta
					a3 = eps
					invoke _seg_pierces_tri
					if r0 ~= 0 then
						pierced = 1
					end
				end
			end

			if pierced ~= 0 then
				r0 = 1
				r1 = 0
			else
				// 6 vertex-to-other-triangle distances
				let t1 @ abi.t1
				t0 = 0
				mem64[stack + frame.i] = t0
				while t0 <u 3 do
					a0 = t0
					t1 = t0
					a0 <<= 4
					t1 <<= 3
					a0 += t1
					a0 += ta
					a1 = tb
					invoke _pt_tri_dist_sq
					a0 := r0
					a1 = best
					r0 = f64_min(a0, a1)
					best = r0

					t0 = mem64[stack + frame.i]
					a0 = t0
					t1 = t0
					a0 <<= 4
					t1 <<= 3
					a0 += t1
					a0 += tb
					a1 = ta
					invoke _pt_tri_dist_sq
					a0 := r0
					a1 = best
					r0 = f64_min(a0, a1)
					best = r0

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end

				// 9 edge-to-edge segment distances
				t0 = 0
				mem64[stack + frame.i] = t0
				while t0 <u 3 do
					a0 = 0
					mem64[stack + frame.j] = a0
					while a0 <u 3 do
						// P1 = ta + i*24, Q1 = ta + ((i+1)%3)*24
						a1 = t0
						a1 += 1
						if a1 == 3 then
							a1 = 0
						end
						t1 = a1
						a1 <<= 4
						t1 <<= 3
						a1 += t1
						a1 += ta

						a2 = a0
						t1 = a0
						a2 <<= 4
						t1 <<= 3
						a2 += t1
						a2 += tb

						a3 = a0
						a3 += 1
						if a3 == 3 then
							a3 = 0
						end
						t1 = a3
						a3 <<= 4
						t1 <<= 3
						a3 += t1
						a3 += tb

						a0 = t0
						t1 = t0
						a0 <<= 4
						t1 <<= 3
						a0 += t1
						a0 += ta
						invoke _seg_seg_dist_sq
						a0 := r0
						a1 = best
						r0 = f64_min(a0, a1)
						best = r0

						a0 = mem64[stack + frame.j]
						a0 += 1
						mem64[stack + frame.j] = a0
						t0 = mem64[stack + frame.i]
					end
					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end

				r0 = 0
				r1 = best
			end
		end
		ret
	end

// _point_in_mesh(arg0=*Vec3 P, arg1=*EditMesh M, arg2=tol_sq_f64) -> ret0=1 if strictly inside M else 0
// Uses exact Van Oosterom & Strackee solid-angle winding number; returns 0 immediately if dist_sq(P, tri) <= tol_sq.
align 4
_point_in_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tri: u8[72], va: u8[24], vb: u8[24], vc: u8[24], cr: u8[24], la: u64, lb: u64, lc: u64, num: u64, den: u64, on_surf: u64), align 16
			let pp @ abi.s0, mp @ abi.s1, tsq @ abi.s2, omega @ abi.s3, i @ abi.s4
			pp = a0
			mp = a1
			tsq = a2
			omega = 0
			i = 0
			t0 = 0
			mem64[stack + frame.on_surf] = t0

			t0 = mem32[mp + abi0.EditMesh.tri_count]
			while i <u t0 do
				a0 = mp
				a1 = i
				addr_stack @a2, frame.tri
				invoke _load_tri

				// Reject points on or within tol of the boundary surface
				a0 = pp
				addr_stack @a1, frame.tri
				invoke _pt_tri_dist_sq
				a0 := r0
				a1 = tsq
				r0 = f64_cmp_le(a0, a1)
				if r0 ~= 0 then
					t0 = 1
					mem64[stack + frame.on_surf] = t0
					break
				end

				// va = A - P, vb = B - P, vc = C - P
				addr_stack @a0, frame.va
				addr_stack @a1, frame.tri
				a2 = pp
				invoke fm.vec3_sub

				addr_stack @a0, frame.vb
				addr_stack @a1, frame.tri
				a1 += 24
				a2 = pp
				invoke fm.vec3_sub

				addr_stack @a0, frame.vc
				addr_stack @a1, frame.tri
				a1 += 48
				a2 = pp
				invoke fm.vec3_sub

				// la = |va|, lb = |vb|, lc = |vc|
				addr_stack @a0, frame.va
				addr_stack @a1, frame.va
				invoke fm.vec3_dot
				a0 := r0
				r0 = f64_sqrt(a0)
				mem64[stack + frame.la] = r0

				addr_stack @a0, frame.vb
				addr_stack @a1, frame.vb
				invoke fm.vec3_dot
				a0 := r0
				r0 = f64_sqrt(a0)
				mem64[stack + frame.lb] = r0

				addr_stack @a0, frame.vc
				addr_stack @a1, frame.vc
				invoke fm.vec3_dot
				a0 := r0
				r0 = f64_sqrt(a0)
				mem64[stack + frame.lc] = r0

				// num = dot(va, cross(vb, vc))
				addr_stack @a0, frame.vb
				addr_stack @a1, frame.vc
				addr_stack @a2, frame.cr
				invoke fm.vec3_cross
				addr_stack @a0, frame.va
				addr_stack @a1, frame.cr
				invoke fm.vec3_dot
				mem64[stack + frame.num] = r0

				// den = la*lb*lc + dot(va,vb)*lc + dot(vb,vc)*la + dot(vc,va)*lb
				a0 = mem64[stack + frame.la]
				a1 = mem64[stack + frame.lb]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.lc]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.den] = r0

				addr_stack @a0, frame.va
				addr_stack @a1, frame.vb
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[stack + frame.lc]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.den]
				r0 = f64_add(a0, a1)
				mem64[stack + frame.den] = r0

				addr_stack @a0, frame.vb
				addr_stack @a1, frame.vc
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[stack + frame.la]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.den]
				r0 = f64_add(a0, a1)
				mem64[stack + frame.den] = r0

				addr_stack @a0, frame.vc
				addr_stack @a1, frame.va
				invoke fm.vec3_dot
				a0 := r0
				a1 = mem64[stack + frame.lb]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.den]
				r0 = f64_add(a0, a1)
				mem64[stack + frame.den] = r0

				a0 = mem64[stack + frame.num]
				a1 = mem64[stack + frame.den]
				invoke fm.atan2
				a1 = r0
				a0 = omega
				r0 = f64_add(a0, a1)
				omega = r0

				i += 1
				t0 = mem32[mp + abi0.EditMesh.tri_count]
			end

			t0 = mem64[stack + frame.on_surf]
			if t0 ~= 0 then
				r0 = 0
			else
				a0 = omega
				movi @a1, fm.F64_PI
				r0 = f64_cmp_lt(a1, a0)
			end
		end
		ret
	end

// _check_mesh_containment(arg0=*EditMesh src, arg1=*EditMesh dst, arg2=*MeshInvariants dst_inv, arg3=tol_sq, arg4=check_centroids) -> ret0=1 if any point of src is strictly inside dst
align 4
_check_mesh_containment:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pt: u8[24], tri: u8[72], tsq: u64, do_cen: u64, stride: u64, found: u64), align 16
			let src @ abi.s0, dst @ abi.s1, dinv @ abi.s2, i @ abi.s3, n @ abi.s4
			src = a0
			dst = a1
			dinv = a2
			mem64[stack + frame.tsq] = a3
			mem64[stack + frame.do_cen] = a4
			t0 = 0
			mem64[stack + frame.found] = t0

			// Test vertices of src strictly inside dst's AABB (bounded stride for huge meshes)
			n = mem32[src + abi0.EditMesh.vert_count]
			t0 = 1
			if n >u 256 then
				t0 = n
				t0 >>= 8
			end
			mem64[stack + frame.stride] = t0

			i = 0
			while i <u n do
				t1 = i
				t1 <<= 3
				addr_stack @t0, frame.pt
				a0 = mem64[src + abi0.EditMesh.verts_x]
				a1 = mem64[a0 + t1]
				mem64[t0] = a1
				a0 = mem64[src + abi0.EditMesh.verts_y]
				a1 = mem64[a0 + t1]
				mem64[t0 + 8] = a1
				a0 = mem64[src + abi0.EditMesh.verts_z]
				a1 = mem64[a0 + t1]
				mem64[t0 + 16] = a1

				// Strictly inside dst's AABB?
				a0 = mem64[t0]
				a1 = mem64[dinv + abi0.MeshInvariants.bbox_min_x]
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					addr_stack @t0, frame.pt
					a0 = mem64[t0]
					a1 = mem64[dinv + abi0.MeshInvariants.bbox_max_x]
					r0 = f64_cmp_lt(a0, a1)
					if r0 ~= 0 then
						addr_stack @t0, frame.pt
						a0 = mem64[t0 + 8]
						a1 = mem64[dinv + abi0.MeshInvariants.bbox_min_y]
						r0 = f64_cmp_lt(a1, a0)
						if r0 ~= 0 then
							addr_stack @t0, frame.pt
							a0 = mem64[t0 + 8]
							a1 = mem64[dinv + abi0.MeshInvariants.bbox_max_y]
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								addr_stack @t0, frame.pt
								a0 = mem64[t0 + 16]
								a1 = mem64[dinv + abi0.MeshInvariants.bbox_min_z]
								r0 = f64_cmp_lt(a1, a0)
								if r0 ~= 0 then
									addr_stack @t0, frame.pt
									a0 = mem64[t0 + 16]
									a1 = mem64[dinv + abi0.MeshInvariants.bbox_max_z]
									r0 = f64_cmp_lt(a0, a1)
									if r0 ~= 0 then
										addr_stack @a0, frame.pt
										a1 = dst
										a2 = mem64[stack + frame.tsq]
										invoke _point_in_mesh
										if r0 ~= 0 then
											t0 = 1
											mem64[stack + frame.found] = t0
											break
										end
									end
								end
							end
						end
					end
				end

				t0 = mem64[stack + frame.stride]
				i += t0
			end

			// Optionally test triangle centroids of src strictly inside dst's AABB
			t0 = mem64[stack + frame.found]
			t1 = mem64[stack + frame.do_cen]
			if t0 == 0 then
				if t1 ~= 0 then
					n = mem32[src + abi0.EditMesh.tri_count]
					t0 = 1
					if n >u 256 then
						t0 = n
						t0 >>= 8
					end
					mem64[stack + frame.stride] = t0

					i = 0
					while i <u n do
						a0 = src
						a1 = i
						addr_stack @a2, frame.tri
						invoke _load_tri

						// pt = (A + B + C) / 3.0
						addr_stack @a0, frame.pt
						addr_stack @a1, frame.tri
						addr_stack @a2, frame.tri
						a2 += 24
						invoke fm.vec3_add
						addr_stack @a0, frame.pt
						addr_stack @a1, frame.pt
						addr_stack @a2, frame.tri
						a2 += 48
						invoke fm.vec3_add
						addr_stack @t0, frame.pt
						a0 = mem64[t0]
						movi @a1, F64_THREE
						r0 = f64_div(a0, a1)
						addr_stack @t0, frame.pt
						mem64[t0] = r0
						a0 = mem64[t0 + 8]
						movi @a1, F64_THREE
						r0 = f64_div(a0, a1)
						addr_stack @t0, frame.pt
						mem64[t0 + 8] = r0
						a0 = mem64[t0 + 16]
						movi @a1, F64_THREE
						r0 = f64_div(a0, a1)
						addr_stack @t0, frame.pt
						mem64[t0 + 16] = r0

						a0 = mem64[t0]
						a1 = mem64[dinv + abi0.MeshInvariants.bbox_min_x]
						r0 = f64_cmp_lt(a1, a0)
						if r0 ~= 0 then
							addr_stack @t0, frame.pt
							a0 = mem64[t0]
							a1 = mem64[dinv + abi0.MeshInvariants.bbox_max_x]
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								addr_stack @t0, frame.pt
								a0 = mem64[t0 + 8]
								a1 = mem64[dinv + abi0.MeshInvariants.bbox_min_y]
								r0 = f64_cmp_lt(a1, a0)
								if r0 ~= 0 then
									addr_stack @t0, frame.pt
									a0 = mem64[t0 + 8]
									a1 = mem64[dinv + abi0.MeshInvariants.bbox_max_y]
									r0 = f64_cmp_lt(a0, a1)
									if r0 ~= 0 then
										addr_stack @t0, frame.pt
										a0 = mem64[t0 + 16]
										a1 = mem64[dinv + abi0.MeshInvariants.bbox_min_z]
										r0 = f64_cmp_lt(a1, a0)
										if r0 ~= 0 then
											addr_stack @t0, frame.pt
											a0 = mem64[t0 + 16]
											a1 = mem64[dinv + abi0.MeshInvariants.bbox_max_z]
											r0 = f64_cmp_lt(a0, a1)
											if r0 ~= 0 then
												addr_stack @a0, frame.pt
												a1 = dst
												a2 = mem64[stack + frame.tsq]
												invoke _point_in_mesh
												if r0 ~= 0 then
													t0 = 1
													mem64[stack + frame.found] = t0
													break
												end
											end
										end
									end
								end
							end
						end

						t0 = mem64[stack + frame.stride]
						i += t0
					end
				end
			end

			r0 = mem64[stack + frame.found]
		end
		ret
	end

// check_contact_meshes(arg0=*EditMesh a, arg1=*EditMesh b, arg2=tol_f64)
//   -> (ret0=ContactKind.SEPARATED|TOUCHING|OVERLAPPING, ret1=dist_f64)
// Fast AABB broad-phase culling followed by exact narrow-phase triangle-triangle distance,
// strict interior piercing detection, and solid-angle winding-number containment tests.
align 4
check_contact_meshes:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv_a: u8[96], inv_b: u8[96], tri_a: u8[72], tri_b: u8[72], box_a: u8[48], mid: u8[24], tol_sq: u64, eps_p: u64, min_d2: u64, pierced: u64, b_aabbs: u64, b_cap: u64, ia: u64, ib: u64, fa: u64, fb: u64, omin: u64, omax: u64), align 16
			let ma @ abi.s0, mb @ abi.s1, tol @ abi.s2, tmp @ abi.s3, res_kind @ abi.s4
			ma = a0
			mb = a1
			tol = a2
			res_kind = ContactKind.SEPARATED

			t0 = mem32[ma + abi0.EditMesh.tri_count]
			t1 = mem32[mb + abi0.EditMesh.tri_count]
			mem64[stack + frame.fa] = t0
			mem64[stack + frame.fb] = t1
			if t0 == 0 then
				r0 = ContactKind.SEPARATED
				movi @r1, fm.F64_POS_INF
			elseif t1 == 0 then
				r0 = ContactKind.SEPARATED
				movi @r1, fm.F64_POS_INF
			else
				// 1. Fast broad-phase mesh AABB check
				a0 = ma
				addr_stack @a1, frame.inv_a
				invoke compute_aabb
				a0 = mb
				addr_stack @a1, frame.inv_b
				invoke compute_aabb

				addr_stack @a0, frame.inv_a
				addr_stack @a1, frame.inv_b
				invoke _aabb_dist_sq
				a0 := r0
				r0 = f64_sqrt(a0)
				tmp = r0

				a0 = tmp
				a1 = tol
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					r0 = ContactKind.SEPARATED
					r1 = tmp
				else
					// 2. Narrow-phase setup: tol_sq = tol*tol, eps_p = max(1e-9, tol)
					a0 = tol
					a1 = tol
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.tol_sq] = r0

					a0 = tol
					movi @a1, F64_1E_9
					r0 = f64_max(a0, a1)
					mem64[stack + frame.eps_p] = r0

					movi @t0, fm.F64_POS_INF
					mem64[stack + frame.min_d2] = t0
					t0 = 0
					mem64[stack + frame.pierced] = t0

					// Precompute per-triangle AABBs for mesh B (fb * 48 bytes)
					t0 = mem64[stack + frame.fb]
					t1 = t0
					t0 <<= 5
					t1 <<= 4
					t0 += t1                // fb * 48
					t0 += 4095
					movi @t1, 0xFFFFFFFFFFFFF000
					t0 &= t1
					if t0 == 0 then
						t0 = 4096
					end
					mem64[stack + frame.b_cap] = t0
					a0 = t0
					invoke vm.alloc_rw
					mem64[stack + frame.b_aabbs] = r0

					if r0 ~= 0 then
						t0 = 0
						mem64[stack + frame.ib] = t0
						t1 = mem64[stack + frame.fb]
						while t0 <u t1 do
							a0 = mb
							a1 = t0
							addr_stack @a2, frame.tri_b
							invoke _load_tri

							t0 = mem64[stack + frame.ib]
							t1 = t0
							t0 <<= 5
							t1 <<= 4
							t0 += t1
							tmp = mem64[stack + frame.b_aabbs]
							tmp += t0

							// min_x, max_x
							addr_stack @a4, frame.tri_b
							a0 = mem64[a4]
							a1 = mem64[a4 + 24]
							r0 = f64_min(a0, a1)
							a0 := r0
							addr_stack @a4, frame.tri_b
							a1 = mem64[a4 + 48]
							r0 = f64_min(a0, a1)
							mem64[tmp] = r0

							addr_stack @a4, frame.tri_b
							a0 = mem64[a4]
							a1 = mem64[a4 + 24]
							r0 = f64_max(a0, a1)
							a0 := r0
							addr_stack @a4, frame.tri_b
							a1 = mem64[a4 + 48]
							r0 = f64_max(a0, a1)
							mem64[tmp + 24] = r0

							// min_y, max_y
							addr_stack @a4, frame.tri_b
							a0 = mem64[a4 + 8]
							a1 = mem64[a4 + 32]
							r0 = f64_min(a0, a1)
							a0 := r0
							addr_stack @a4, frame.tri_b
							a1 = mem64[a4 + 56]
							r0 = f64_min(a0, a1)
							mem64[tmp + 8] = r0

							addr_stack @a4, frame.tri_b
							a0 = mem64[a4 + 8]
							a1 = mem64[a4 + 32]
							r0 = f64_max(a0, a1)
							a0 := r0
							addr_stack @a4, frame.tri_b
							a1 = mem64[a4 + 56]
							r0 = f64_max(a0, a1)
							mem64[tmp + 32] = r0

							// min_z, max_z
							addr_stack @a4, frame.tri_b
							a0 = mem64[a4 + 16]
							a1 = mem64[a4 + 40]
							r0 = f64_min(a0, a1)
							a0 := r0
							addr_stack @a4, frame.tri_b
							a1 = mem64[a4 + 64]
							r0 = f64_min(a0, a1)
							mem64[tmp + 16] = r0

							addr_stack @a4, frame.tri_b
							a0 = mem64[a4 + 16]
							a1 = mem64[a4 + 40]
							r0 = f64_max(a0, a1)
							a0 := r0
							addr_stack @a4, frame.tri_b
							a1 = mem64[a4 + 64]
							r0 = f64_max(a0, a1)
							mem64[tmp + 40] = r0

							t0 = mem64[stack + frame.ib]
							t0 += 1
							mem64[stack + frame.ib] = t0
							t1 = mem64[stack + frame.fb]
						end
					end

					// 3. Per-triangle AABB culled narrow-phase distance & strict piercing loop
					t0 = 0
					mem64[stack + frame.ia] = t0
					t1 = mem64[stack + frame.fa]
					while t0 <u t1 do
						a0 = ma
						a1 = t0
						addr_stack @a2, frame.tri_a
						invoke _load_tri

						// Compute box_a for tri_a
						addr_stack @tmp, frame.box_a
						addr_stack @a4, frame.tri_a
						a0 = mem64[a4]
						a1 = mem64[a4 + 24]
						r0 = f64_min(a0, a1)
						a0 := r0
						addr_stack @a4, frame.tri_a
						a1 = mem64[a4 + 48]
						r0 = f64_min(a0, a1)
						mem64[tmp] = r0

						addr_stack @a4, frame.tri_a
						a0 = mem64[a4]
						a1 = mem64[a4 + 24]
						r0 = f64_max(a0, a1)
						a0 := r0
						addr_stack @a4, frame.tri_a
						a1 = mem64[a4 + 48]
						r0 = f64_max(a0, a1)
						mem64[tmp + 24] = r0

						addr_stack @a4, frame.tri_a
						a0 = mem64[a4 + 8]
						a1 = mem64[a4 + 32]
						r0 = f64_min(a0, a1)
						a0 := r0
						addr_stack @a4, frame.tri_a
						a1 = mem64[a4 + 56]
						r0 = f64_min(a0, a1)
						mem64[tmp + 8] = r0

						addr_stack @a4, frame.tri_a
						a0 = mem64[a4 + 8]
						a1 = mem64[a4 + 32]
						r0 = f64_max(a0, a1)
						a0 := r0
						addr_stack @a4, frame.tri_a
						a1 = mem64[a4 + 56]
						r0 = f64_max(a0, a1)
						mem64[tmp + 32] = r0

						addr_stack @a4, frame.tri_a
						a0 = mem64[a4 + 16]
						a1 = mem64[a4 + 40]
						r0 = f64_min(a0, a1)
						a0 := r0
						addr_stack @a4, frame.tri_a
						a1 = mem64[a4 + 64]
						r0 = f64_min(a0, a1)
						mem64[tmp + 16] = r0

						addr_stack @a4, frame.tri_a
						a0 = mem64[a4 + 16]
						a1 = mem64[a4 + 40]
						r0 = f64_max(a0, a1)
						a0 := r0
						addr_stack @a4, frame.tri_a
						a1 = mem64[a4 + 64]
						r0 = f64_max(a0, a1)
						mem64[tmp + 40] = r0

						// Cull tri_a against whole mesh B AABB
						addr_stack @a0, frame.box_a
						addr_stack @a1, frame.inv_b
						invoke _aabb_dist_sq
						tmp = r0
						a0 = tmp
						a1 = 0
						r0 = f64_cmp_lt(a1, a0)
						a3 = r0
						if a3 ~= 0 then
							a0 = mem64[stack + frame.min_d2]
							a1 = tmp
							r0 = f64_cmp_le(a0, a1)
							a3 = r0
						end

						if a3 == 0 then
							t0 = 0
							mem64[stack + frame.ib] = t0
							t1 = mem64[stack + frame.fb]
							while t0 <u t1 do
								a3 = 0
								tmp = 0
								a4 = mem64[stack + frame.b_aabbs]
								if a4 ~= 0 then
									t1 = t0
									t0 <<= 5
									t1 <<= 4
									t0 += t1
									a1 = a4
									a1 += t0
									addr_stack @a0, frame.box_a
									invoke _aabb_dist_sq
									tmp = r0
									a0 = tmp
									a1 = 0
									r0 = f64_cmp_lt(a1, a0)
									a3 = r0
									if a3 ~= 0 then
										a0 = mem64[stack + frame.min_d2]
										a1 = tmp
										r0 = f64_cmp_le(a0, a1)
										a3 = r0
									end
								end

								if a3 == 0 then
									a0 = mb
									a1 = mem64[stack + frame.ib]
									addr_stack @a2, frame.tri_b
									invoke _load_tri

									// Only check piercing when triangle AABBs actually touch/overlap (d2_box == 0.0)
									a0 = tmp
									a1 = 0
									r0 = f64_cmp_eq(a0, a1)
									a3 = r0

									addr_stack @a0, frame.tri_a
									addr_stack @a1, frame.tri_b
									a2 = mem64[stack + frame.eps_p]
									invoke _tri_tri_narrow
									if r0 ~= 0 then
										t0 = 1
										mem64[stack + frame.pierced] = t0
										break
									end
									a0 = r1
									a1 = mem64[stack + frame.min_d2]
									r0 = f64_min(a0, a1)
									mem64[stack + frame.min_d2] = r0
								end

								t0 = mem64[stack + frame.ib]
								t0 += 1
								mem64[stack + frame.ib] = t0
								t1 = mem64[stack + frame.fb]
							end
						end

						t0 = mem64[stack + frame.pierced]
						if t0 ~= 0 then
							break
						end

						t0 = mem64[stack + frame.ia]
						t0 += 1
						mem64[stack + frame.ia] = t0
						t1 = mem64[stack + frame.fa]
					end

					// Free per-triangle AABB buffer for B
					a0 = mem64[stack + frame.b_aabbs]
					if a0 ~= 0 then
						a1 = mem64[stack + frame.b_cap]
						invoke vm.free
					end

					t0 = mem64[stack + frame.pierced]
					if t0 ~= 0 then
						r0 = ContactKind.OVERLAPPING
						r1 = 0
					else
						a0 = mem64[stack + frame.min_d2]
						r0 = f64_sqrt(a0)
						tmp = r0            // exact min_dist

						// 4. Containment checks (catches nested solids, coincident boxes, shifted same-XY boxes)
						res_kind = 0

						// 4a. Check overlap-AABB midpoint (if overlap volume is non-degenerate)
						addr_stack @t0, frame.inv_a
						addr_stack @t1, frame.inv_b
						a0 = mem64[t0]
						a1 = mem64[t1]
						r0 = f64_max(a0, a1)
						mem64[stack + frame.omin] = r0
						addr_stack @t0, frame.inv_a
						addr_stack @t1, frame.inv_b
						a0 = mem64[t0 + 24]
						a1 = mem64[t1 + 24]
						r0 = f64_min(a0, a1)
						mem64[stack + frame.omax] = r0
						a0 = mem64[stack + frame.omin]
						a1 = mem64[stack + frame.omax]
						r0 = f64_cmp_lt(a0, a1)
						if r0 ~= 0 then
							a0 = mem64[stack + frame.omin]
							a1 = mem64[stack + frame.omax]
							r0 = f64_add(a0, a1)
							a0 := r0
							movi @a1, fm.F64_HALF
							r0 = f64_mul(a0, a1)
							addr_stack @t0, frame.mid
							mem64[t0] = r0

							addr_stack @t0, frame.inv_a
							addr_stack @t1, frame.inv_b
							a0 = mem64[t0 + 8]
							a1 = mem64[t1 + 8]
							r0 = f64_max(a0, a1)
							mem64[stack + frame.omin] = r0
							addr_stack @t0, frame.inv_a
							addr_stack @t1, frame.inv_b
							a0 = mem64[t0 + 32]
							a1 = mem64[t1 + 32]
							r0 = f64_min(a0, a1)
							mem64[stack + frame.omax] = r0
							a0 = mem64[stack + frame.omin]
							a1 = mem64[stack + frame.omax]
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								a0 = mem64[stack + frame.omin]
								a1 = mem64[stack + frame.omax]
								r0 = f64_add(a0, a1)
								a0 := r0
								movi @a1, fm.F64_HALF
								r0 = f64_mul(a0, a1)
								addr_stack @t0, frame.mid
								mem64[t0 + 8] = r0

								addr_stack @t0, frame.inv_a
								addr_stack @t1, frame.inv_b
								a0 = mem64[t0 + 16]
								a1 = mem64[t1 + 16]
								r0 = f64_max(a0, a1)
								mem64[stack + frame.omin] = r0
								addr_stack @t0, frame.inv_a
								addr_stack @t1, frame.inv_b
								a0 = mem64[t0 + 40]
								a1 = mem64[t1 + 40]
								r0 = f64_min(a0, a1)
								mem64[stack + frame.omax] = r0
								a0 = mem64[stack + frame.omin]
								a1 = mem64[stack + frame.omax]
								r0 = f64_cmp_lt(a0, a1)
								if r0 ~= 0 then
									a0 = mem64[stack + frame.omin]
									a1 = mem64[stack + frame.omax]
									r0 = f64_add(a0, a1)
									a0 := r0
									movi @a1, fm.F64_HALF
									r0 = f64_mul(a0, a1)
									addr_stack @t0, frame.mid
									mem64[t0 + 16] = r0

									addr_stack @a0, frame.mid
									a1 = ma
									a2 = mem64[stack + frame.tol_sq]
									invoke _point_in_mesh
									if r0 ~= 0 then
										addr_stack @a0, frame.mid
										a1 = mb
										a2 = mem64[stack + frame.tol_sq]
										invoke _point_in_mesh
										if r0 ~= 0 then
											res_kind = 1
										end
									end
								end
							end
						end

						// 4b. Check vertices (and triangle centroids when min_dist <= tol) of A in B and B in A
						if res_kind == 0 then
							a0 = tmp
							a1 = tol
							r0 = f64_cmp_le(a0, a1)
							a4 = r0
							mem64[stack + frame.pierced] = a4

							a0 = ma
							a1 = mb
							addr_stack @a2, frame.inv_b
							a3 = mem64[stack + frame.tol_sq]
							invoke _check_mesh_containment
							res_kind = r0
						end

						if res_kind == 0 then
							a0 = mb
							a1 = ma
							addr_stack @a2, frame.inv_a
							a3 = mem64[stack + frame.tol_sq]
							a4 = mem64[stack + frame.pierced]
							invoke _check_mesh_containment
							res_kind = r0
						end

						if res_kind ~= 0 then
							r0 = ContactKind.OVERLAPPING
							r1 = 0
						else
							a0 = tmp
							a1 = tol
							r0 = f64_cmp_lt(a1, a0)
							if r0 ~= 0 then
								r0 = ContactKind.SEPARATED
								r1 = tmp
							else
								r0 = ContactKind.TOUCHING
								r1 = tmp
							end
						end
					end
				end
			end
		end
		ret
	end

// ---- Deterministic BLAKE3-128 Geometry Hash (with -0.0 Canonicalization) ----

// mesh_hash_geo(arg0=*EditMesh, arg1=out16_ptr)
align 4
hash_geometry:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(b3ctx: u8[1920], vbuf: u8[96]), align 16
			let mp @ abi.s0, outp @ abi.s1, i @ abi.s2, vc @ abi.s3, bpos @ abi.s4
			mp = a0
			outp = a1

			addr_stack @a0, frame.b3ctx
			invoke blake3.init

			// Hash canonicalized f64 coordinates (-0.0 -> +0.0) in 4-vertex (96 B) batches
			// (12x fewer blake3.update calls, 0 canon_zero calls, bit-identical BLAKE3-128 output!)
			i = 0
			vc = mem32[mp + abi0.EditMesh.vert_count]
			bpos = 0
			while i <u vc do
				t1 = i
				t1 <<= 3
				addr_stack @a1, frame.vbuf
				a1 += bpos
				movi @a2, fm.F64_SIGN_MASK

				a0 = mem64[mp + abi0.EditMesh.verts_x]
				t0 = mem64[a0 + t1]
				if t0 == a2 then
					t0 = 0
				end
				mem64[a1 + 0] = t0

				a0 = mem64[mp + abi0.EditMesh.verts_y]
				t0 = mem64[a0 + t1]
				if t0 == a2 then
					t0 = 0
				end
				mem64[a1 + 8] = t0

				a0 = mem64[mp + abi0.EditMesh.verts_z]
				t0 = mem64[a0 + t1]
				if t0 == a2 then
					t0 = 0
				end
				mem64[a1 + 16] = t0

				bpos += 24
				i += 1
				if bpos == 96 then
					addr_stack @a0, frame.b3ctx
					addr_stack @a1, frame.vbuf
					a2 = 96
					invoke blake3.update
					bpos = 0
				end
			end
			if bpos >u 0 then
				addr_stack @a0, frame.b3ctx
				addr_stack @a1, frame.vbuf
				a2 = bpos
				invoke blake3.update
			end

			// Hash triangle index buffers
			t0 = mem32[mp + abi0.EditMesh.tri_count]
			if t0 >u 0 then
				t0 <<= 2
				addr_stack @a0, frame.b3ctx
				a1 = mem64[mp + abi0.EditMesh.tris_i0]
				a2 = t0
				invoke blake3.update

				t0 = mem32[mp + abi0.EditMesh.tri_count]
				t0 <<= 2
				addr_stack @a0, frame.b3ctx
				a1 = mem64[mp + abi0.EditMesh.tris_i1]
				a2 = t0
				invoke blake3.update

				t0 = mem32[mp + abi0.EditMesh.tri_count]
				t0 <<= 2
				addr_stack @a0, frame.b3ctx
				a1 = mem64[mp + abi0.EditMesh.tris_i2]
				a2 = t0
				invoke blake3.update
			end

			addr_stack @a0, frame.b3ctx
			a1 = outp
			a2 = 16
			invoke blake3.finish
		end
		ret
	end

end
