// src/l2_core/csg.asm — Layer 2: Exact f64 Non-Recursive BSP CSG Booleans (Union / Cut / Intersect),
//                       NormFrame Scale Normalization, Output-Sensitive LocalPatch CSG,
//                       Watertight T-Junction Repair, Polyhedral Sharp-Edge Bevel & Vertex-Normal Shell
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/edit_mesh.asm,
//               std/gfx/math3d_f64.asm, std/mem.asm, std/os/vm.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l2_core/modeling_ops.asm" as cad_ops
import "std/gfx/math3d_f64.asm" as m3d
import "std/mem.asm" as mem
import "std/os/vm.asm" as vm

// ---- CSG Operation Codes ----
enum CsgOp
	UNION
	CUT
	INTERSECT
end

// ---- Classification Flags ----
enum PolyClass
	COPLANAR
	FRONT
	BACK
	SPANNING
end

// ---- Dynamic Workspace Floors & Polygon Limits ----
MIN_MAX_POLYS   = 32768
MAX_GROW_POLYS  = 262144
POLY_MAX_V      = 30                // max vertices per convex polygon
POLY_HALVE_V    = 24                // halve convex polygon before it can approach POLY_MAX_V
LOCAL_MIN_TRIS  = 32                // minimum A.tri_count to enable LocalPatch CSG

WELD_INV_CELL   = 0x40C3880000000000 // 10000.0 (cell = 1e-4 in normalized [-0.5, 0.5]^3)

// IEEE-754 f64 CSG / geometry constants
EPS             = 0x3E112E0BE826D695 // 1e-9
NEG_EPS         = 0xBE112E0BE826D695 // -1e-9
WELD_EPS2       = 0x3D06849B86A12B9B // 1e-14 (dist < 1e-7 in normalized coords)
TJ_EPS          = 0x3E7AD7F29ABCAF48 // 1e-7
ONE_MINUS_1E6   = 0x3FEFFFFDE7210BE9 // 1.0 - 1e-6
PATCH_MARGIN    = 0x3F1A36E2EB1C432D // 1e-4
COS_20_DEG      = 0x3FEE11F642522D1C // cos(20 deg) = 0.9396926207859084
F64_0_22        = 0x3FCC28F5C28F5C29 // 0.22
F64_0_25        = 0x3FD0000000000000 // 0.25
F64_0_35        = 0x3FD6666666666666 // 0.35
F64_2_5         = 0x4004000000000000 // 2.5
F64_3_0         = 0x4008000000000000 // 3.0
F64_0_99        = 0x3FEFAE147AE147AE // 0.99
F64_0_999       = 0x3FEFF7CED916872B // 0.999
F64_1E_5        = 0x3EE4F8B588E368F1 // 1e-5
F64_1E_6        = 0x3EB0C6F7A0B5ED8D // 1e-6
F64_1E_18       = 0x3C32725DD1D243AC // 1e-18
F64_1E_24       = 0x3AF357C299A88EA7 // 1e-24

// ---- Convex Polygon (800 bytes: plane + tag/mat + up to 30 f64 Vec3 vertices) ----
struct CsgPoly, layout=c
	nx:       u64                       // +0   plane unit normal X (f64)
	ny:       u64                       // +8   plane unit normal Y
	nz:       u64                       // +16  plane unit normal Z
	w:        u64                       // +24  plane offset dot(n, p)
	nverts:   u32                       // +32
	mat_rgba: u32                       // +36
	tag:      u16                       // +40
	_pad0:    u16                       // +42
	_pad1:    u32                       // +44
	vx:       u64[30]                   // +48..287   (240 B)
	vy:       u64[30]                   // +288..527  (240 B)
	vz:       u64[30]                   // +528..767  (240 B)
	_pad2:    u8[32]                    // +768..799
end
assert CsgPoly.SIZE == 800
assert CsgPoly.vx == 48
assert CsgPoly.vy == 288
assert CsgPoly.vz == 528

// ---- Flat BSP Tree Node (64 bytes = 1 cache line) ----
struct BspNode, layout=c
	nx:        u64                      // +0
	ny:        u64                      // +8
	nz:        u64                      // +16
	w:         u64                      // +24
	front_idx: i64                      // +32  -1 if none
	back_idx:  i64                      // +40  -1 if none
	_pad0:     u64                      // +48
	_pad1:     u64                      // +56
end
assert BspNode.SIZE == 64

// ---- Scale-Invariant Normalization Frame (40 bytes) ----
struct NormFrame, layout=c
	cx:        u64                      // +0   combined AABB center X
	cy:        u64                      // +8   combined AABB center Y
	cz:        u64                      // +16  combined AABB center Z
	scale:     u64                      // +24  max(ext_x, ext_y, ext_z, 1e-12)
	inv_scale: u64                      // +32  1.0 / scale
end
assert NormFrame.SIZE == 40

// ---- Normalized 3D AABB (48 bytes) ----
struct Aabb3, layout=c
	min_x: u64                          // +0
	min_y: u64                          // +8
	min_z: u64                          // +16
	max_x: u64                          // +24
	max_y: u64                          // +32
	max_z: u64                          // +40
end
assert Aabb3.SIZE == 48

// ---- Dynamic CSG Arena State (128 bytes, on stack) ----
struct CsgCtx, layout=c
	base:       u64                     // +0   mmap base
	map_bytes:  u64                     // +8   mmap size in bytes
	polys:      u64                     // +16  *CsgPoly[max_polys]
	nodes:      u64                     // +24  *BspNode[max_nodes]
	work_stk:   u64                     // +32  *u64[max_stack] ({u32 node_idx, u32 poly_idx})
	list_a:     u64                     // +40  *u32[max_polys]
	list_b:     u64                     // +48  *u32[max_polys]
	list_c:     u64                     // +56  *u32[max_polys * 3]
	list_far:   u64                     // +64  *u32[max_polys]
	weld_head:  u64                     // +72  *u32[weld_buckets]
	weld_next:  u64                     // +80  *u32[max_weld]
	max_polys:  u32                     // +88
	max_nodes:  u32                     // +92
	max_stack:  u32                     // +96
	max_weld:   u32                     // +100
	weld_mask:  u32                     // +104 (weld_buckets - 1)
	poly_count: u32                     // +108
	node_count: u32                     // +112
	_pad0:      u32                     // +116
	err:        i64                     // +120
end
assert CsgCtx.SIZE == 128

// ---- Shared Mesh Half-Edge Topology Descriptor (56 bytes) ----
struct TopoBuf, layout=c
	fn_x:    u64                        // +0   *f64[F]
	fn_y:    u64                        // +8   *f64[F]
	fn_z:    u64                        // +16  *f64[F]
	twin:    u64                        // +24  *i32[3*F]
	ht_key:  u64                        // +32  *u64[ht_cap]
	ht_val:  u64                        // +40  *i32[ht_cap]
	ht_mask: u64                        // +48  ht_cap - 1
end
assert TopoBuf.SIZE == 56

// ---- Dynamic Bevel Workspace Descriptor (144 bytes) ----
struct BevelWs, layout=c
	base:       u64                     // +0   mmap base
	map_bytes:  u64                     // +8   mmap size
	tb:         TopoBuf                 // +16..71
	is_sharp:   u64                     // +72  *u8[H]
	he_out_v:   u64                     // +80  *i32[H]
	flat_flag:  u64                     // +88  *u8[out_vcap]
	relax_x:    u64                     // +96  *f64[out_vcap]
	relax_y:    u64                     // +104 *f64[out_vcap]
	relax_z:    u64                     // +112 *f64[out_vcap]
	relax_cnt:  u64                     // +120 *u32[out_vcap]
	v_sharp_n:  u64                     // +128 *u32[V] (incident sharp edge count per src vertex)
	out_vcap:   u32                     // +136
	out_tcap:   u32                     // +140
end
assert BevelWs.SIZE == 144

// ---- Dynamic Shell Workspace Descriptor (120 bytes) ----
struct ShellWs, layout=c
	base:      u64                      // +0   mmap base
	map_bytes: u64                      // +8   mmap size
	tb:        TopoBuf                  // +16..71
	kept:      u64                      // +72  *u8[F]
	outer_vid: u64                      // +80  *i32[V]
	inner_vid: u64                      // +88  *i32[V]
	v_he_head: u64                      // +96  *i32[V]
	he_next:   u64                      // +104 *i32[H]
	he_tri:    u64                      // +112 *u32[H]
end
assert ShellWs.SIZE == 120

// ---- Contracts ----

contract boolean
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

contract bevel
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract shell
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1920
	stack_net 0
end

// Internal helpers
contract _csg_ctx_alloc
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _csg_ctx_free
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _poly_ptr
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _poly_alloc
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _poly_halve
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _poly_flip
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract _poly_split_plane
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 576
	stack_net 0
end

contract _mesh_to_polylist_norm
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 576
	stack_net 0
end

contract _bsp_pick_root
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 320
	stack_net 0
end

contract _bsp_build
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract _bsp_clip_list
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract _polylist_to_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 832
	stack_net 0
end

contract _mesh_denormalize
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract _mesh_repair_tjunctions
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract _csg_execute
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1216
	stack_net 0
end

contract _he_tri_e
	inputs    abi.arg0
	outputs   abi.ret0, abi.ret1
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _he_verts
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0, abi.ret1
	clobbers  abi.arg2, abi.arg3, abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _he_next
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _he_prev
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _build_mesh_topo
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

contract _bevel_emit
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract _shell_solve_offset
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

region text

// ---- Dynamic CSG Workspace Allocation & Free ----

// _csg_ctx_alloc(arg0=*CsgCtx, arg1=req_polys) -> ret0=REGI_OK / REGI_ERR_OOM
align 4
_csg_ctx_alloc:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let ctx @ abi.s0, mp @ abi.s1, wb @ abi.s2, mw @ abi.s3, tot @ abi.s4
			ctx = a0
			mp = a1
			movi @t0, MIN_MAX_POLYS
			if mp <u t0 then
				mp = t0
			end
			// Round mp up to multiple of 64 (keeps polys/nodes 64-byte aligned)
			mp += 63
			movi @t0, 0xFFFFFFFFFFFFFFC0
			mp &= t0

			// mw = mp * 2; wb = (mw > 32768) ? 65536 : 16384
			mw = mp
			mw <<= 1
			movi @t0, 32768
			if mw >u t0 then
				movi @wb, 65536
			else
				movi @wb, 16384
			end

			// Compute total bytes:
			//   polys:     mp * 800
			//   nodes:     mp * 64
			//   work_stk:  (mp * 2) * 8 = mp * 16
			//   list_a:    mp * 4
			//   list_b:    mp * 4
			//   list_c:    mp * 12 (3 * mp u32s)
			//   list_far:  mp * 4
			//   weld_head: wb * 4
			//   weld_next: mw * 4
			// Sum of mp-proportional bytes = mp * (800 + 64 + 16 + 4 + 4 + 12 + 4) = mp * 904
			tot = mp
			tot <<= 9                   // 512
			t0 = mp
			t0 <<= 8                    // 256
			tot += t0
			t0 = mp
			t0 <<= 7                    // 128
			tot += t0
			t0 = mp
			t0 <<= 3                    // 8 -> 512+256+128+8 = 904
			tot += t0

			t0 = wb
			t0 <<= 2
			tot += t0
			t0 = mw
			t0 <<= 2
			tot += t0
			// Page-align up to 4096
			tot += 4095
			movi @t0, 0xFFFFFFFFFFFFF000
			tot &= t0

			a0 = tot
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				mem64[ctx + CsgCtx.base] = r0
				mem64[ctx + CsgCtx.map_bytes] = tot
				mem64[ctx + CsgCtx.polys] = r0

				// nodes = base + mp * 800
				t0 = mp
				t0 <<= 9
				t1 = mp
				t1 <<= 8
				t0 += t1
				t1 = mp
				t1 <<= 5
				t0 += t1
				a0 := r0
				a0 += t0
				mem64[ctx + CsgCtx.nodes] = a0

				// work_stk = nodes + mp * 64
				t0 = mp
				t0 <<= 6
				a0 += t0
				mem64[ctx + CsgCtx.work_stk] = a0

				// list_a = work_stk + (mp * 2) * 8
				t0 = mp
				t0 <<= 4
				a0 += t0
				mem64[ctx + CsgCtx.list_a] = a0

				// list_b = list_a + mp * 4
				t0 = mp
				t0 <<= 2
				a0 += t0
				mem64[ctx + CsgCtx.list_b] = a0

				// list_c = list_b + mp * 4
				a0 += t0
				mem64[ctx + CsgCtx.list_c] = a0

				// list_far = list_c + mp * 12
				t1 = t0
				t1 <<= 1
				t1 += t0
				a0 += t1
				mem64[ctx + CsgCtx.list_far] = a0

				// weld_head = list_far + mp * 4
				a0 += t0
				mem64[ctx + CsgCtx.weld_head] = a0

				// weld_next = weld_head + wb * 4
				t1 = wb
				t1 <<= 2
				a0 += t1
				mem64[ctx + CsgCtx.weld_next] = a0

				mem32[ctx + CsgCtx.max_polys] = mp:32
				mem32[ctx + CsgCtx.max_nodes] = mp:32
				t0 = mp
				t0 <<= 1
				mem32[ctx + CsgCtx.max_stack] = t0:32
				mem32[ctx + CsgCtx.max_weld] = mw:32
				t0 = wb
				t0 -= 1
				mem32[ctx + CsgCtx.weld_mask] = t0:32
				t0 = 0
				mem32[ctx + CsgCtx.poly_count] = t0:32
				mem32[ctx + CsgCtx.node_count] = t0:32
				mem64[ctx + CsgCtx.err] = t0
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// _csg_ctx_free(arg0=*CsgCtx)
align 4
_csg_ctx_free:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, align 16
			a1 = mem64[a0 + CsgCtx.map_bytes]
			a0 = mem64[a0 + CsgCtx.base]
			if a0 ~= 0 then
				invoke vm.free
			end
		end
		ret
	end

// ---- Polygon Address & Allocation Helpers ----

// _poly_ptr(arg0=*CsgCtx, arg1=idx) -> ret0=*CsgPoly (idx * 800 = idx*(512+256+32))
align 4
_poly_ptr:
	do
		let ctx @ abi.arg0, idx @ abi.arg1, res @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = idx
		t0 <<= 9                        // * 512
		t1 = idx
		t1 <<= 8                        // * 256
		t0 += t1
		t1 = idx
		t1 <<= 5                        // * 32
		t0 += t1                        // * 800
		t1 = mem64[ctx + CsgCtx.polys]
		res = t0
		res += t1
		ret
	end

// _poly_alloc(arg0=*CsgCtx) -> ret0=poly_idx or -1
align 4
_poly_alloc:
	do
		let ctx @ abi.arg0, res @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = mem32[ctx + CsgCtx.poly_count]
		t1 = mem32[ctx + CsgCtx.max_polys]
		if t0 >=u t1 then
			t1 = abi0.REGI_ERR_CAP
			mem64[ctx + CsgCtx.err] = t1
			res = -1
		else
			t1 = t0
			t1 += 1
			mem32[ctx + CsgCtx.poly_count] = t1:32
			res = t0
		end
		ret
	end

// _poly_halve(arg0=*CsgCtx, arg1=poly_idx) -> ret0=new_poly_idx or -1
// Splits convex polygon P (nverts >= POLY_HALVE_V) along diagonal (0 -> n/2) into P and Q!
align 4
_poly_halve:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let ctx @ abi.s0, pp @ abi.s1, qp @ abi.s2, mid @ abi.s3, qidx @ abi.s4
			ctx = a0
			invoke _poly_ptr
			pp = r0

			a0 = ctx
			invoke _poly_alloc
			if r0 <s 0 then
				r0 = -1
			else
				qidx = r0
				a0 = ctx
				a1 = qidx
				invoke _poly_ptr
				qp = r0

				// Copy plane/mat/tag header (48 bytes)
				a0 = qp
				a1 = pp
				a2 = 48
				invoke mem.copy

				// mid = n >> 1; Q gets v[0], v[mid..n-1]; P keeps v[0..mid]
				t0 = mem32[pp + CsgPoly.nverts]
				mid = t0
				mid >>= 1

				// Copy v[0] to Q[0]
				t1 = mem64[pp + CsgPoly.vx]
				mem64[qp + CsgPoly.vx] = t1
				t1 = mem64[pp + CsgPoly.vy]
				mem64[qp + CsgPoly.vy] = t1
				t1 = mem64[pp + CsgPoly.vz]
				mem64[qp + CsgPoly.vz] = t1

				// Copy v[mid..n-1] to Q[1..n-mid]
				let a4 @ abi.arg4
				a0 = mid
				a1 = 1
				while a0 <u t0 do
					a2 = a0
					a2 <<= 3
					a3 = a1
					a3 <<= 3
					a4 = pp
					a4 += CsgPoly.vx
					t1 = mem64[a4 + a2]
					a4 = qp
					a4 += CsgPoly.vx
					mem64[a4 + a3] = t1

					a4 = pp
					a4 += CsgPoly.vy
					t1 = mem64[a4 + a2]
					a4 = qp
					a4 += CsgPoly.vy
					mem64[a4 + a3] = t1

					a4 = pp
					a4 += CsgPoly.vz
					t1 = mem64[a4 + a2]
					a4 = qp
					a4 += CsgPoly.vz
					mem64[a4 + a3] = t1
					a0 += 1
					a1 += 1
				end

				mem32[qp + CsgPoly.nverts] = a1:32
				t1 = mid
				t1 += 1
				mem32[pp + CsgPoly.nverts] = t1:32
				r0 = qidx
			end
		end
		ret
	end

// _poly_flip(arg0=*CsgPoly) — flips plane normal/w and reverses vertex winding
align 4
_poly_flip:
	do
		let a0 @ abi.arg0, r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let pp @ abi.s0, i @ abi.s1, j @ abi.s2
			pp = a0

			a0 = mem64[pp + CsgPoly.nx]
			movi @t0, fm.F64_SIGN_MASK
			r0 := a0
			r0 ^= t0
			mem64[pp + CsgPoly.nx] = r0
			a0 = mem64[pp + CsgPoly.ny]
			movi @t0, fm.F64_SIGN_MASK
			r0 := a0
			r0 ^= t0
			mem64[pp + CsgPoly.ny] = r0
			a0 = mem64[pp + CsgPoly.nz]
			movi @t0, fm.F64_SIGN_MASK
			r0 := a0
			r0 ^= t0
			mem64[pp + CsgPoly.nz] = r0
			a0 = mem64[pp + CsgPoly.w]
			movi @t0, fm.F64_SIGN_MASK
			r0 := a0
			r0 ^= t0
			mem64[pp + CsgPoly.w] = r0

			i = 0
			j = mem32[pp + CsgPoly.nverts]
			if j >u 1 then
				j -= 1
				let a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
				while i <u j do
					t0 = i
					t0 <<= 3
					t1 = j
					t1 <<= 3
					// Swap vx[i] <-> vx[j]
					a2 = pp
					a2 += CsgPoly.vx
					a3 = mem64[a2 + t0]
					a1 = mem64[a2 + t1]
					mem64[a2 + t0] = a1
					mem64[a2 + t1] = a3
					// Swap vy[i] <-> vy[j]
					a2 = pp
					a2 += CsgPoly.vy
					a3 = mem64[a2 + t0]
					a1 = mem64[a2 + t1]
					mem64[a2 + t0] = a1
					mem64[a2 + t1] = a3
					// Swap vz[i] <-> vz[j]
					a2 = pp
					a2 += CsgPoly.vz
					a3 = mem64[a2 + t0]
					a1 = mem64[a2 + t1]
					mem64[a2 + t0] = a1
					mem64[a2 + t1] = a3

					i += 1
					j -= 1
				end
			end
		end
		ret
	end

// ---- Exact f64 Plane-Polygon Splitter ----
// _poly_split_plane(arg0=*CsgCtx, arg1=*BspNode plane, arg2=poly_idx, arg3=*i32 out_front_idx, arg4=*i32 out_back_idx)
//   -> ret0 = POLY_COPLANAR(0) | POLY_FRONT(1) | POLY_BACK(2) | POLY_SPANNING(3)
// When POLY_SPANNING: allocates two new CsgPoly indices and stores them in *out_front_idx and *out_back_idx.
// When POLY_COPLANAR: writes poly_idx to *out_front_idx if dot(poly.n, plane.n) >= 0, else to *out_back_idx!
align 4
_poly_split_plane:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vtype: u8[32], dist: u64[32], ptype: u64, nverts: u64, out_f: u64, out_b: u64, f_ptr: u64, b_ptr: u64, ti: u64, tj: u64, di: u64, dj: u64, frac: u64, ix: u64, iy: u64, iz: u64, pidx: u64), align 16
			let ctx @ abi.s0, pln @ abi.s1, pp @ abi.s2, i @ abi.s3, j @ abi.s4
			ctx = a0
			pln = a1
			mem64[stack + frame.pidx] = a2
			mem64[stack + frame.out_f] = a3
			mem64[stack + frame.out_b] = a4

			t0 = -1
			mem64[a3] = t0
			mem64[a4] = t0

			a0 = ctx
			a1 = a2
			invoke _poly_ptr
			pp = r0

			t0 = mem32[pp + CsgPoly.nverts]
			mem64[stack + frame.nverts] = t0
			t1 = 0
			mem64[stack + frame.ptype] = t1

			// Classify every vertex against plane: d = dot(pln.n, v) - pln.w
			i = 0
			while i <u t0 do
				j = i
				j <<= 3
				a0 = pp
				a0 += CsgPoly.vx
				a0 = mem64[a0 + j]
				a1 = mem64[pln + BspNode.nx]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.di] = r0

				a0 = pp
				a0 += CsgPoly.vy
				a0 = mem64[a0 + j]
				a1 = mem64[pln + BspNode.ny]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.di]
				r0 = f64_add(a0, a1)
				mem64[stack + frame.di] = r0

				a0 = pp
				a0 += CsgPoly.vz
				a0 = mem64[a0 + j]
				a1 = mem64[pln + BspNode.nz]
				r0 = f64_mul(a0, a1)
				a1 = r0
				a0 = mem64[stack + frame.di]
				r0 = f64_add(a0, a1)
				a0 := r0
				a1 = mem64[pln + BspNode.w]
				r0 = f64_sub(a0, a1)
				mem64[stack + frame.di] = r0
				a1 = r0
				addr_stack @a0, frame.dist
				mem64[a0 + j] = a1

				a0 = a1
				movi @a1, NEG_EPS
				r0 = f64_cmp_lt(a0, a1)
				if r0 ~= 0 then
					t1 = PolyClass.BACK
				else
					a0 = mem64[stack + frame.di]
					movi @a1, EPS
					r0 = f64_cmp_lt(a1, a0)
					if r0 ~= 0 then
						t1 = PolyClass.FRONT
					else
						t1 = PolyClass.COPLANAR
					end
				end
				addr_stack @a0, frame.vtype
				mem8[a0 + i] = t1
				t0 = mem64[stack + frame.ptype]
				t0 |= t1
				mem64[stack + frame.ptype] = t0

				i += 1
				t0 = mem64[stack + frame.nverts]
			end

			t0 = mem64[stack + frame.ptype]
			match t0
				when PolyClass.COPLANAR then
					// Compare normal orientation dot(pp.n, pln.n) >= 0 -> coplanar-front, else coplanar-back
					a0 = pp
					a1 = pln
					invoke fm.vec3_dot
					a0 := r0
					a1 = 0
					r0 = f64_cmp_lt(a0, a1)
					t1 = mem64[stack + frame.pidx]
					if r0 == 0 then
						a0 = mem64[stack + frame.out_f]
						mem64[a0] = t1
					else
						a0 = mem64[stack + frame.out_b]
						mem64[a0] = t1
					end
					r0 = PolyClass.COPLANAR
				when PolyClass.FRONT then
					t1 = mem64[stack + frame.pidx]
					a0 = mem64[stack + frame.out_f]
					mem64[a0] = t1
					r0 = PolyClass.FRONT
				when PolyClass.BACK then
					t1 = mem64[stack + frame.pidx]
					a0 = mem64[stack + frame.out_b]
					mem64[a0] = t1
					r0 = PolyClass.BACK
				else
					// POLY_SPANNING: split polygon into front_poly and back_poly!
					a0 = ctx
					invoke _poly_alloc
					if r0 <s 0 then
						r0 = PolyClass.COPLANAR
					else
						a1 = r0
						t0 = mem64[stack + frame.out_f]
						mem64[t0] = a1
						a0 = ctx
						invoke _poly_ptr
						mem64[stack + frame.f_ptr] = r0

						a0 = ctx
						invoke _poly_alloc
						if r0 <s 0 then
							r0 = PolyClass.COPLANAR
						else
							a1 = r0
							t0 = mem64[stack + frame.out_b]
							mem64[t0] = a1
							a0 = ctx
							invoke _poly_ptr
							mem64[stack + frame.b_ptr] = r0

							// Copy plane/mat/tag headers to front & back polys, set nverts = 0
							a0 = mem64[stack + frame.f_ptr]
							a1 = pp
							a2 = 48
							invoke mem.copy
							a0 = mem64[stack + frame.f_ptr]
							t0 = 0
							mem32[a0 + CsgPoly.nverts] = t0:32

							a0 = mem64[stack + frame.b_ptr]
							a1 = pp
							a2 = 48
							invoke mem.copy
							a0 = mem64[stack + frame.b_ptr]
							t0 = 0
							mem32[a0 + CsgPoly.nverts] = t0:32

							// Walk edges (i -> j = (i+1) % nverts)
							i = 0
							t0 = mem64[stack + frame.nverts]
							while i <u t0 do
								j = i
								j += 1
								if j == t0 then
									j = 0
								end
								addr_stack @a0, frame.vtype
								t1 = mem8[a0 + i]
								mem64[stack + frame.ti] = t1
								t1 = mem8[a0 + j]
								mem64[stack + frame.tj] = t1

								// Append vi to front if ti != POLY_BACK
								t0 = mem64[stack + frame.ti]
								if t0 ~= PolyClass.BACK then
									a0 = mem64[stack + frame.f_ptr]
									t1 = mem32[a0 + CsgPoly.nverts]
									if t1 <u POLY_MAX_V then
										a1 = t1
										a1 <<= 3
										a2 = i
										a2 <<= 3
										a3 = pp
										a3 += CsgPoly.vx
										a4 = mem64[a3 + a2]
										a3 = a0
										a3 += CsgPoly.vx
										mem64[a3 + a1] = a4

										a3 = pp
										a3 += CsgPoly.vy
										a4 = mem64[a3 + a2]
										a3 = a0
										a3 += CsgPoly.vy
										mem64[a3 + a1] = a4

										a3 = pp
										a3 += CsgPoly.vz
										a4 = mem64[a3 + a2]
										a3 = a0
										a3 += CsgPoly.vz
										mem64[a3 + a1] = a4

										t1 += 1
										mem32[a0 + CsgPoly.nverts] = t1:32
									else
										a1 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a1
									end
								end

								// Append vi to back if ti != POLY_FRONT
								t0 = mem64[stack + frame.ti]
								if t0 ~= PolyClass.FRONT then
									a0 = mem64[stack + frame.b_ptr]
									t1 = mem32[a0 + CsgPoly.nverts]
									if t1 <u POLY_MAX_V then
										a1 = t1
										a1 <<= 3
										a2 = i
										a2 <<= 3
										a3 = pp
										a3 += CsgPoly.vx
										a4 = mem64[a3 + a2]
										a3 = a0
										a3 += CsgPoly.vx
										mem64[a3 + a1] = a4

										a3 = pp
										a3 += CsgPoly.vy
										a4 = mem64[a3 + a2]
										a3 = a0
										a3 += CsgPoly.vy
										mem64[a3 + a1] = a4

										a3 = pp
										a3 += CsgPoly.vz
										a4 = mem64[a3 + a2]
										a3 = a0
										a3 += CsgPoly.vz
										mem64[a3 + a1] = a4

										t1 += 1
										mem32[a0 + CsgPoly.nverts] = t1:32
									else
										a1 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a1
									end
								end

								// If edge (i -> j) strictly straddles plane (ti | tj == POLY_SPANNING), compute intersection!
								t0 = mem64[stack + frame.ti]
								t1 = mem64[stack + frame.tj]
								t0 |= t1
								if t0 == PolyClass.SPANNING then
									// Reuse cached signed plane distances dist[i], dist[j] from classification pass
									addr_stack @a0, frame.dist
									a2 = i
									a2 <<= 3
									a1 = mem64[a0 + a2]
									mem64[stack + frame.di] = a1
									a2 = j
									a2 <<= 3
									a1 = mem64[a0 + a2]
									mem64[stack + frame.dj] = a1

									// frac = di / (di - dj)
									a0 = mem64[stack + frame.di]
									a1 = mem64[stack + frame.dj]
									r0 = f64_sub(a0, a1)
									a1 = r0
									a0 = mem64[stack + frame.di]
									r0 = f64_div(a0, a1)
									mem64[stack + frame.frac] = r0

									// ix = vi.x + frac * (vj.x - vi.x)
									a2 = i
									a2 <<= 3
									a3 = j
									a3 <<= 3
									a4 = pp
									a4 += CsgPoly.vx
									a0 = mem64[a4 + a3]
									a1 = mem64[a4 + a2]
									r0 = f64_sub(a0, a1)
									a0 := r0
									a1 = mem64[stack + frame.frac]
									r0 = f64_mul(a0, a1)
									a1 = r0
									a2 = i
									a2 <<= 3
									a4 = pp
									a4 += CsgPoly.vx
									a0 = mem64[a4 + a2]
									r0 = f64_add(a0, a1)
									mem64[stack + frame.ix] = r0

									// iy = vi.y + frac * (vj.y - vi.y)
									a2 = i
									a2 <<= 3
									a3 = j
									a3 <<= 3
									a4 = pp
									a4 += CsgPoly.vy
									a0 = mem64[a4 + a3]
									a1 = mem64[a4 + a2]
									r0 = f64_sub(a0, a1)
									a0 := r0
									a1 = mem64[stack + frame.frac]
									r0 = f64_mul(a0, a1)
									a1 = r0
									a2 = i
									a2 <<= 3
									a4 = pp
									a4 += CsgPoly.vy
									a0 = mem64[a4 + a2]
									r0 = f64_add(a0, a1)
									mem64[stack + frame.iy] = r0

									// iz = vi.z + frac * (vj.z - vi.z)
									a2 = i
									a2 <<= 3
									a3 = j
									a3 <<= 3
									a4 = pp
									a4 += CsgPoly.vz
									a0 = mem64[a4 + a3]
									a1 = mem64[a4 + a2]
									r0 = f64_sub(a0, a1)
									a0 := r0
									a1 = mem64[stack + frame.frac]
									r0 = f64_mul(a0, a1)
									a1 = r0
									a2 = i
									a2 <<= 3
									a4 = pp
									a4 += CsgPoly.vz
									a0 = mem64[a4 + a2]
									r0 = f64_add(a0, a1)
									mem64[stack + frame.iz] = r0

									// Append (ix, iy, iz) to BOTH front and back polys!
									a0 = mem64[stack + frame.f_ptr]
									t1 = mem32[a0 + CsgPoly.nverts]
									if t1 <u POLY_MAX_V then
										a1 = t1
										a1 <<= 3
										a3 = a0
										a3 += CsgPoly.vx
										a4 = mem64[stack + frame.ix]
										mem64[a3 + a1] = a4
										a3 = a0
										a3 += CsgPoly.vy
										a4 = mem64[stack + frame.iy]
										mem64[a3 + a1] = a4
										a3 = a0
										a3 += CsgPoly.vz
										a4 = mem64[stack + frame.iz]
										mem64[a3 + a1] = a4
										t1 += 1
										mem32[a0 + CsgPoly.nverts] = t1:32
									else
										a1 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a1
									end

									a0 = mem64[stack + frame.b_ptr]
									t1 = mem32[a0 + CsgPoly.nverts]
									if t1 <u POLY_MAX_V then
										a1 = t1
										a1 <<= 3
										a3 = a0
										a3 += CsgPoly.vx
										a4 = mem64[stack + frame.ix]
										mem64[a3 + a1] = a4
										a3 = a0
										a3 += CsgPoly.vy
										a4 = mem64[stack + frame.iy]
										mem64[a3 + a1] = a4
										a3 = a0
										a3 += CsgPoly.vz
										a4 = mem64[stack + frame.iz]
										mem64[a3 + a1] = a4
										t1 += 1
										mem32[a0 + CsgPoly.nverts] = t1:32
									else
										a1 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a1
									end
								end

								i += 1
								t0 = mem64[stack + frame.nverts]
							end
							r0 = PolyClass.SPANNING
						end
					end
			end
		end
		ret
	end

// ---- Convert EditMesh -> Normalized CsgPoly Index List(s) ----
// _mesh_to_polylist_norm(arg0=*CsgCtx, arg1=*EditMesh, arg2=*NormFrame, arg3=*Aabb3 bpad_or_0,
//                        arg4=*u32 out_near, arg5=*u32 out_far_or_0) -> ret0=near_cnt, ret1=far_cnt
align 4
_mesh_to_polylist_norm:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], bpad: u64, onear: u64, ofar: u64, cnt_n: u64, cnt_f: u64, ti: u64, pidx: u64, tmin: u64, tmax: u64, is_near: u64), align 16
			let ctx @ abi.s0, mp @ abi.s1, nf @ abi.s2, pp @ abi.s3, k @ abi.s4
			ctx = a0
			mp = a1
			nf = a2
			mem64[stack + frame.bpad] = a3
			mem64[stack + frame.onear] = a4
			mem64[stack + frame.ofar] = a5
			t0 = 0
			mem64[stack + frame.cnt_n] = t0
			mem64[stack + frame.cnt_f] = t0
			mem64[stack + frame.ti] = t0

			t1 = mem32[mp + abi0.EditMesh.tri_count]
			while t0 <u t1 do
				// Load & normalize v0, v1, v2: (p - nf.center) * nf.inv_scale
				// v0
				t1 = t0
				t1 <<= 2
				a0 = mem64[mp + abi0.EditMesh.tris_i0]
				k = mem32[a0 + t1]
				k <<= 3
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + k]
				a1 = mem64[nf + NormFrame.cx]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.inv_scale]
				r0 = f64_mul(a0, a1)
				addr_stack @a2, frame.v0
				mem64[a2 + fm.Vec3f64.x] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + k]
				a1 = mem64[nf + NormFrame.cy]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.inv_scale]
				r0 = f64_mul(a0, a1)
				addr_stack @a2, frame.v0
				mem64[a2 + fm.Vec3f64.y] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + k]
				a1 = mem64[nf + NormFrame.cz]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.inv_scale]
				r0 = f64_mul(a0, a1)
				addr_stack @a2, frame.v0
				mem64[a2 + fm.Vec3f64.z] = r0

				// v1
				t1 = mem64[stack + frame.ti]
				t1 <<= 2
				a0 = mem64[mp + abi0.EditMesh.tris_i1]
				k = mem32[a0 + t1]
				k <<= 3
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + k]
				a1 = mem64[nf + NormFrame.cx]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.inv_scale]
				r0 = f64_mul(a0, a1)
				addr_stack @a2, frame.v1
				mem64[a2 + fm.Vec3f64.x] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + k]
				a1 = mem64[nf + NormFrame.cy]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.inv_scale]
				r0 = f64_mul(a0, a1)
				addr_stack @a2, frame.v1
				mem64[a2 + fm.Vec3f64.y] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + k]
				a1 = mem64[nf + NormFrame.cz]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.inv_scale]
				r0 = f64_mul(a0, a1)
				addr_stack @a2, frame.v1
				mem64[a2 + fm.Vec3f64.z] = r0

				// v2
				t1 = mem64[stack + frame.ti]
				t1 <<= 2
				a0 = mem64[mp + abi0.EditMesh.tris_i2]
				k = mem32[a0 + t1]
				k <<= 3
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + k]
				a1 = mem64[nf + NormFrame.cx]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.inv_scale]
				r0 = f64_mul(a0, a1)
				addr_stack @a2, frame.v2
				mem64[a2 + fm.Vec3f64.x] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + k]
				a1 = mem64[nf + NormFrame.cy]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.inv_scale]
				r0 = f64_mul(a0, a1)
				addr_stack @a2, frame.v2
				mem64[a2 + fm.Vec3f64.y] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + k]
				a1 = mem64[nf + NormFrame.cz]
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.inv_scale]
				r0 = f64_mul(a0, a1)
				addr_stack @a2, frame.v2
				mem64[a2 + fm.Vec3f64.z] = r0

				// Unit face normal in normalized space
				addr_stack @a0, frame.e1
				addr_stack @a1, frame.v1
				addr_stack @a2, frame.v0
				invoke fm.vec3_sub

				addr_stack @a0, frame.e2
				addr_stack @a1, frame.v2
				addr_stack @a2, frame.v0
				invoke fm.vec3_sub

				addr_stack @a0, frame.e1
				addr_stack @a1, frame.e2
				addr_stack @a2, frame.nrm
				invoke fm.vec3_cross
				addr_stack @a0, frame.nrm
				addr_stack @a1, frame.nrm
				invoke fm.vec3_norm
				a0 := r0
				movi @a1, fm.F64_EPS
				r0 = f64_cmp_lt(a1, a0)
				if r0 ~= 0 then
					a0 = ctx
					invoke _poly_alloc
					if r0 <s 0 then
						break
					end
					mem64[stack + frame.pidx] = r0
					a1 = r0
					a0 = ctx
					invoke _poly_ptr
					pp = r0

					addr_stack @k, frame.nrm
					a0 = mem64[k + fm.Vec3f64.x]
					mem64[pp + CsgPoly.nx] = a0
					a0 = mem64[k + fm.Vec3f64.y]
					mem64[pp + CsgPoly.ny] = a0
					a0 = mem64[k + fm.Vec3f64.z]
					mem64[pp + CsgPoly.nz] = a0

					addr_stack @a0, frame.nrm
					addr_stack @a1, frame.v0
					invoke fm.vec3_dot
					mem64[pp + CsgPoly.w] = r0

					t0 = 3
					mem32[pp + CsgPoly.nverts] = t0:32
					t0 = mem32[mp + abi0.EditMesh.mat_rgba]
					mem32[pp + CsgPoly.mat_rgba] = t0:32
					t0 = mem64[stack + frame.ti]
					t0 <<= 1
					a0 = mem64[mp + abi0.EditMesh.tri_tags]
					t0 = mem16[a0 + t0]
					mem16[pp + CsgPoly.tag] = t0

					// Copy 3 vertices into vx/vy/vz[0..2]
					addr_stack @k, frame.v0
					t0 = mem64[k + fm.Vec3f64.x]
					mem64[pp + CsgPoly.vx] = t0
					t0 = mem64[k + fm.Vec3f64.y]
					mem64[pp + CsgPoly.vy] = t0
					t0 = mem64[k + fm.Vec3f64.z]
					mem64[pp + CsgPoly.vz] = t0

					addr_stack @k, frame.v1
					t0 = mem64[k + fm.Vec3f64.x]
					mem64[pp + CsgPoly.vx + 8] = t0
					t0 = mem64[k + fm.Vec3f64.y]
					mem64[pp + CsgPoly.vy + 8] = t0
					t0 = mem64[k + fm.Vec3f64.z]
					mem64[pp + CsgPoly.vz + 8] = t0

					addr_stack @k, frame.v2
					t0 = mem64[k + fm.Vec3f64.x]
					mem64[pp + CsgPoly.vx + 16] = t0
					t0 = mem64[k + fm.Vec3f64.y]
					mem64[pp + CsgPoly.vy + 16] = t0
					t0 = mem64[k + fm.Vec3f64.z]
					mem64[pp + CsgPoly.vz + 16] = t0

					// Partition into near vs far if bpad != 0
					t0 = 1
					mem64[stack + frame.is_near] = t0
					k = mem64[stack + frame.bpad]
					if k ~= 0 then
						// X overlap check
						a0 = mem64[pp + CsgPoly.vx]
						a1 = mem64[pp + CsgPoly.vx + 8]
						r0 = f64_min(a0, a1)
						a0 := r0
						a1 = mem64[pp + CsgPoly.vx + 16]
						r0 = f64_min(a0, a1)
						mem64[stack + frame.tmin] = r0

						a0 = mem64[pp + CsgPoly.vx]
						a1 = mem64[pp + CsgPoly.vx + 8]
						r0 = f64_max(a0, a1)
						a0 := r0
						a1 = mem64[pp + CsgPoly.vx + 16]
						r0 = f64_max(a0, a1)
						mem64[stack + frame.tmax] = r0

						a0 := r0
						a1 = mem64[k + Aabb3.min_x]
						r0 = f64_cmp_lt(a0, a1)
						if r0 ~= 0 then
							t0 = 0
							mem64[stack + frame.is_near] = t0
						else
							a0 = mem64[stack + frame.tmin]
							a1 = mem64[k + Aabb3.max_x]
							r0 = f64_cmp_lt(a1, a0)
							if r0 ~= 0 then
								t0 = 0
								mem64[stack + frame.is_near] = t0
							end
						end

						// Y overlap check
						t0 = mem64[stack + frame.is_near]
						if t0 ~= 0 then
							a0 = mem64[pp + CsgPoly.vy]
							a1 = mem64[pp + CsgPoly.vy + 8]
							r0 = f64_min(a0, a1)
							a0 := r0
							a1 = mem64[pp + CsgPoly.vy + 16]
							r0 = f64_min(a0, a1)
							mem64[stack + frame.tmin] = r0

							a0 = mem64[pp + CsgPoly.vy]
							a1 = mem64[pp + CsgPoly.vy + 8]
							r0 = f64_max(a0, a1)
							a0 := r0
							a1 = mem64[pp + CsgPoly.vy + 16]
							r0 = f64_max(a0, a1)
							mem64[stack + frame.tmax] = r0

							a0 := r0
							a1 = mem64[k + Aabb3.min_y]
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								t0 = 0
								mem64[stack + frame.is_near] = t0
							else
								a0 = mem64[stack + frame.tmin]
								a1 = mem64[k + Aabb3.max_y]
								r0 = f64_cmp_lt(a1, a0)
								if r0 ~= 0 then
									t0 = 0
									mem64[stack + frame.is_near] = t0
								end
							end
						end

						// Z overlap check
						t0 = mem64[stack + frame.is_near]
						if t0 ~= 0 then
							a0 = mem64[pp + CsgPoly.vz]
							a1 = mem64[pp + CsgPoly.vz + 8]
							r0 = f64_min(a0, a1)
							a0 := r0
							a1 = mem64[pp + CsgPoly.vz + 16]
							r0 = f64_min(a0, a1)
							mem64[stack + frame.tmin] = r0

							a0 = mem64[pp + CsgPoly.vz]
							a1 = mem64[pp + CsgPoly.vz + 8]
							r0 = f64_max(a0, a1)
							a0 := r0
							a1 = mem64[pp + CsgPoly.vz + 16]
							r0 = f64_max(a0, a1)
							mem64[stack + frame.tmax] = r0

							a0 := r0
							a1 = mem64[k + Aabb3.min_z]
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								t0 = 0
								mem64[stack + frame.is_near] = t0
							else
								a0 = mem64[stack + frame.tmin]
								a1 = mem64[k + Aabb3.max_z]
								r0 = f64_cmp_lt(a1, a0)
								if r0 ~= 0 then
									t0 = 0
									mem64[stack + frame.is_near] = t0
								end
							end
						end
					end

					t0 = mem64[stack + frame.is_near]
					if t0 ~= 0 then
						t0 = mem64[stack + frame.cnt_n]
						t1 = mem32[ctx + CsgCtx.max_polys]
						if t0 <u t1 then
							a0 = t0
							a0 <<= 2
							a1 = mem64[stack + frame.pidx]
							a2 = mem64[stack + frame.onear]
							mem32[a2 + a0] = a1:32
							t0 += 1
							mem64[stack + frame.cnt_n] = t0
						else
							t1 = abi0.REGI_ERR_CAP
							mem64[ctx + CsgCtx.err] = t1
							break
						end
					else
						t0 = mem64[stack + frame.cnt_f]
						t1 = mem32[ctx + CsgCtx.max_polys]
						if t0 <u t1 then
							a0 = t0
							a0 <<= 2
							a1 = mem64[stack + frame.pidx]
							a2 = mem64[stack + frame.ofar]
							mem32[a2 + a0] = a1:32
							t0 += 1
							mem64[stack + frame.cnt_f] = t0
						else
							t1 = abi0.REGI_ERR_CAP
							mem64[ctx + CsgCtx.err] = t1
							break
						end
					end
				end

				t0 = mem64[stack + frame.ti]
				t0 += 1
				mem64[stack + frame.ti] = t0
				t1 = mem32[mp + abi0.EditMesh.tri_count]
			end
			r0 = mem64[stack + frame.cnt_n]
			r1 = mem64[stack + frame.cnt_f]
		end
		ret
	end

// ---- Balanced Root Plane Picker (Samples up to 12 candidates x 24 test polys) ----
// _bsp_pick_root(arg0=*CsgCtx, arg1=*u32 poly_list, arg2=poly_cnt) -> ret0=best_index
align 4
_bsp_pick_root:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(best_i: u64, best_sc: u64, ci: u64, cstep: u64, tstep: u64, ti: u64, nfront: u64, nback: u64, nsplit: u64, vi: u64, nv: u64, acc: u64, ptype: u64, cptr: u64), align 16
			let ctx @ abi.s0, plist @ abi.s1, pcnt @ abi.s2, tptr @ abi.s3, k @ abi.s4
			ctx = a0
			plist = a1
			pcnt = a2

			t0 = 0
			mem64[stack + frame.best_i] = t0
			if pcnt >u 4 then
				movi @t0, 0x7FFFFFFFFFFFFFFF
				mem64[stack + frame.best_sc] = t0

				// cstep = max(1, pcnt >> 3) (~8-15 candidates)
				t0 = pcnt
				t0 >>= 3
				if t0 == 0 then
					t0 = 1
				end
				mem64[stack + frame.cstep] = t0

				// tstep = max(1, pcnt >> 4) (~16-31 test polygons)
				t0 = pcnt
				t0 >>= 4
				if t0 == 0 then
					t0 = 1
				end
				mem64[stack + frame.tstep] = t0

				t0 = 0
				mem64[stack + frame.ci] = t0
				while t0 <u pcnt do
					a0 = t0
					a0 <<= 2
					a1 = mem32[plist + a0]
					a0 = ctx
					invoke _poly_ptr
					mem64[stack + frame.cptr] = r0

					t0 = 0
					mem64[stack + frame.nfront] = t0
					mem64[stack + frame.nback] = t0
					mem64[stack + frame.nsplit] = t0
					mem64[stack + frame.ti] = t0

					while t0 <u pcnt do
						a0 = t0
						a0 <<= 2
						a1 = mem32[plist + a0]
						a0 = ctx
						invoke _poly_ptr
						tptr = r0

						t1 = mem32[tptr + CsgPoly.nverts]
						mem64[stack + frame.nv] = t1
						t1 = 0
						mem64[stack + frame.ptype] = t1
						mem64[stack + frame.vi] = t1

						t1 = mem64[stack + frame.nv]
						k = 0
						while k <u t1 do
							a2 = k
							a2 <<= 3
							a1 = mem64[stack + frame.cptr]
							a0 = tptr
							a0 += CsgPoly.vx
							a0 = mem64[a0 + a2]
							a1 = mem64[a1 + CsgPoly.nx]
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.acc] = r0

							a2 = k
							a2 <<= 3
							a1 = mem64[stack + frame.cptr]
							a0 = tptr
							a0 += CsgPoly.vy
							a0 = mem64[a0 + a2]
							a1 = mem64[a1 + CsgPoly.ny]
							r0 = f64_mul(a0, a1)
							a1 = r0
							a0 = mem64[stack + frame.acc]
							r0 = f64_add(a0, a1)
							mem64[stack + frame.acc] = r0

							a2 = k
							a2 <<= 3
							a1 = mem64[stack + frame.cptr]
							a0 = tptr
							a0 += CsgPoly.vz
							a0 = mem64[a0 + a2]
							a1 = mem64[a1 + CsgPoly.nz]
							r0 = f64_mul(a0, a1)
							a1 = r0
							a0 = mem64[stack + frame.acc]
							r0 = f64_add(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.cptr]
							a1 = mem64[a1 + CsgPoly.w]
							r0 = f64_sub(a0, a1)
							mem64[stack + frame.acc] = r0

							a0 := r0
							movi @a1, NEG_EPS
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								t0 = mem64[stack + frame.ptype]
								t0 |= PolyClass.BACK
								mem64[stack + frame.ptype] = t0
							else
								a0 = mem64[stack + frame.acc]
								movi @a1, EPS
								r0 = f64_cmp_lt(a1, a0)
								if r0 ~= 0 then
									t0 = mem64[stack + frame.ptype]
									t0 |= PolyClass.FRONT
									mem64[stack + frame.ptype] = t0
								end
							end
							t0 = mem64[stack + frame.ptype]
							if t0 == PolyClass.SPANNING then
								break
							end
							k += 1
							t1 = mem64[stack + frame.nv]
						end

						t0 = mem64[stack + frame.ptype]
						match t0
							when PolyClass.FRONT then
								t1 = mem64[stack + frame.nfront]
								t1 += 1
								mem64[stack + frame.nfront] = t1
							when PolyClass.BACK then
								t1 = mem64[stack + frame.nback]
								t1 += 1
								mem64[stack + frame.nback] = t1
							when PolyClass.SPANNING then
								t1 = mem64[stack + frame.nsplit]
								t1 += 1
								mem64[stack + frame.nsplit] = t1
							else
								t1 = 0
						end

						t0 = mem64[stack + frame.ti]
						t1 = mem64[stack + frame.tstep]
						t0 += t1
						mem64[stack + frame.ti] = t0
					end

					// score = nsplit * 8 + |nfront - nback|
					t0 = mem64[stack + frame.nfront]
					t1 = mem64[stack + frame.nback]
					if t0 >=u t1 then
						t0 -= t1
					else
						t1 -= t0
						t0 = t1
					end
					t1 = mem64[stack + frame.nsplit]
					t1 <<= 3
					t0 += t1
					t1 = mem64[stack + frame.best_sc]
					if t0 <u t1 then
						mem64[stack + frame.best_sc] = t0
						t0 = mem64[stack + frame.ci]
						mem64[stack + frame.best_i] = t0
					end

					t0 = mem64[stack + frame.ci]
					t1 = mem64[stack + frame.cstep]
					t0 += t1
					mem64[stack + frame.ci] = t0
				end
			end
			r0 = mem64[stack + frame.best_i]
		end
		ret
	end

// ---- Non-Recursive Iterative BSP Builder ----

// _bsp_build(arg0=*CsgCtx, arg1=*u32 poly_list, arg2=poly_cnt) -> ret0=root_node_idx or -1
// Builds a balanced binary space partition tree iteratively using ctx.work_stk (0 recursion!).
align 4
_bsp_build:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(root_idx: i64, stk_top: u64, f_idx: i64, b_idx: i64, cur_n: i64, cur_p: i64, best_i: u64, stride: u64, idx: u64, step: u64), align 16
			let ctx @ abi.s0, plist @ abi.s1, pcnt @ abi.s2, wst @ abi.s3, np @ abi.s4
			ctx = a0
			plist = a1
			pcnt = a2
			wst = mem64[ctx + CsgCtx.work_stk]

			if pcnt == 0 then
				r0 = -1
			else
				// Pick well-balanced root plane
				a0 = ctx
				a1 = plist
				a2 = pcnt
				invoke _bsp_pick_root
				mem64[stack + frame.best_i] = r0

				// Allocate root node from plist[best_i]'s plane
				t0 = mem32[ctx + CsgCtx.node_count]
				t1 = mem32[ctx + CsgCtx.max_nodes]
				if t0 >=u t1 then
					t1 = abi0.REGI_ERR_CAP
					mem64[ctx + CsgCtx.err] = t1
					r0 = -1
				else
					mem64[stack + frame.root_idx] = t0
					t1 = t0
					t1 += 1
					mem32[ctx + CsgCtx.node_count] = t1:32

					np = t0
					np <<= 6
					a0 = mem64[ctx + CsgCtx.nodes]
					np += a0

					a0 = mem64[stack + frame.best_i]
					a0 <<= 2
					a1 = mem32[plist + a0]
					a0 = ctx
					invoke _poly_ptr
					// Copy plane (32 bytes) from root poly -> root node, init front/back = -1
					a1 = r0
					a0 = np
					a2 = 32
					invoke mem.copy
					t0 = -1
					mem64[np + BspNode.front_idx] = t0
					mem64[np + BspNode.back_idx] = t0

					// Compute coprime golden-ratio stride (~0.382 * pcnt) to avoid O(N^2) cylinder chains!
					t0 = 1
					if pcnt >u 3 then
						t0 = pcnt
						movi @t1, 25031
						t0 *= t1
						t0 >>= 16
						t0 |= 1
						if t0 >=u pcnt then
							t0 = 1
						end
						// Find nearest stride coprime to pcnt via binary GCD
						while t0 >u 1 do
							a0 = t0
							a1 = pcnt
							a2 = a0
							a2 |= a1
							a2 &= 1
							if a2 == 0 then
								// Both even -> gcd >= 2
								a0 = 2
							else
								repeat
									a2 = a0
									a2 &= 1
									if a2 ~= 0 then
										break
									end
									a0 >>= 1
								until a0 == 0
								repeat
									a2 = a1
									a2 &= 1
									if a2 ~= 0 then
										break
									end
									a1 >>= 1
								until a1 == 0
								while a0 ~= a1 do
									if a0 >u a1 then
										a0 -= a1
										repeat
											a2 = a0
											a2 &= 1
											if a2 ~= 0 then
												break
											end
											a0 >>= 1
										until a0 == 0
									else
										a1 -= a0
										repeat
											a2 = a1
											a2 &= 1
											if a2 ~= 0 then
												break
											end
											a1 >>= 1
										until a1 == 0
									end
								end
							end
							if a0 == 1 then
								break
							end
							t0 += 1
							if t0 >=u pcnt then
								t0 = 1
							end
						end
					end
					mem64[stack + frame.stride] = t0

					// Push remaining polygons in coprime stride order onto iterative workstack
					t0 = 0
					mem64[stack + frame.stk_top] = t0
					mem64[stack + frame.idx] = t0
					mem64[stack + frame.step] = t0
					while t0 <u pcnt do
						a0 = mem64[stack + frame.idx]
						a1 = mem64[stack + frame.best_i]
						if a0 ~= a1 then
							a0 <<= 2
							a1 = mem32[plist + a0]
							a0 = mem64[stack + frame.stk_top]
							a2 = mem32[ctx + CsgCtx.max_stack]
							if a0 <u a2 then
								a2 = a0
								a2 <<= 3
								a3 = mem64[stack + frame.root_idx]
								mem32[wst + a2] = a3:32
								a2 += 4
								mem32[wst + a2] = a1:32
								a0 += 1
								mem64[stack + frame.stk_top] = a0
							else
								a2 = abi0.REGI_ERR_CAP
								mem64[ctx + CsgCtx.err] = a2
							end
						end
						a0 = mem64[stack + frame.idx]
						a1 = mem64[stack + frame.stride]
						a0 += a1
						if a0 >=u pcnt then
							a0 -= pcnt
						end
						mem64[stack + frame.idx] = a0
						t0 = mem64[stack + frame.step]
						t0 += 1
						mem64[stack + frame.step] = t0
					end

					// Iterative BSP insertion loop!
					repeat
						t0 = mem64[stack + frame.stk_top]
						if t0 == 0 then
							break
						end
						t1 = mem64[ctx + CsgCtx.err]
						if t1 ~= 0 then
							break
						end
						t0 -= 1
						mem64[stack + frame.stk_top] = t0
						t1 = t0
						t1 <<= 3
						a0 = mem32[wst + t1]
						mem64[stack + frame.cur_n] = a0
						t1 += 4
						a1 = mem32[wst + t1]
						mem64[stack + frame.cur_p] = a1

						np = a0
						np <<= 6
						t0 = mem64[ctx + CsgCtx.nodes]
						np += t0

						a0 = ctx
						a1 = np
						a2 = mem64[stack + frame.cur_p]
						addr_stack @a3, frame.f_idx
						addr_stack @a4, frame.b_idx
						invoke _poly_split_plane
						// Ignore POLY_COPLANAR (already on this node's plane); insert front & back children!
						if r0 ~= PolyClass.COPLANAR then
							// Handle front piece
							t0 = mem64[stack + frame.f_idx]
							if t0 >=s 0 then
								// Halve if approaching POLY_MAX_V
								a0 = ctx
								a1 = t0
								invoke _poly_ptr
								a0 = mem32[r0 + CsgPoly.nverts]
								if a0 >=u POLY_HALVE_V then
									a0 = ctx
									a1 = mem64[stack + frame.f_idx]
									invoke _poly_halve
									if r0 >=s 0 then
										a3 = r0
										t1 = mem64[np + BspNode.front_idx]
										if t1 >=s 0 then
											a0 = mem64[stack + frame.stk_top]
											a1 = mem32[ctx + CsgCtx.max_stack]
											if a0 <u a1 then
												a2 = a0
												a2 <<= 3
												mem32[wst + a2] = t1:32
												a2 += 4
												mem32[wst + a2] = a3:32
												a0 += 1
												mem64[stack + frame.stk_top] = a0
											else
												a1 = abi0.REGI_ERR_CAP
												mem64[ctx + CsgCtx.err] = a1
											end
										end
									end
								end

								t0 = mem64[stack + frame.f_idx]
								t1 = mem64[np + BspNode.front_idx]
								if t1 <s 0 then
									// Create new front child node with f_idx's plane
									a0 = mem32[ctx + CsgCtx.node_count]
									a1 = mem32[ctx + CsgCtx.max_nodes]
									if a0 <u a1 then
										mem64[np + BspNode.front_idx] = a0
										a1 = a0
										a1 += 1
										mem32[ctx + CsgCtx.node_count] = a1:32
										a0 <<= 6
										a1 = mem64[ctx + CsgCtx.nodes]
										a0 += a1
										mem64[stack + frame.cur_n] = a0
										a0 = ctx
										a1 = mem64[stack + frame.f_idx]
										invoke _poly_ptr
										a1 = r0
										a0 = mem64[stack + frame.cur_n]
										a2 = 32
										invoke mem.copy
										a0 = mem64[stack + frame.cur_n]
										a1 = -1
										mem64[a0 + BspNode.front_idx] = a1
										mem64[a0 + BspNode.back_idx] = a1
									else
										a1 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a1
									end
								else
									a0 = mem64[stack + frame.stk_top]
									a1 = mem32[ctx + CsgCtx.max_stack]
									if a0 <u a1 then
										a2 = a0
										a2 <<= 3
										mem32[wst + a2] = t1:32
										a2 += 4
										mem32[wst + a2] = t0:32
										a0 += 1
										mem64[stack + frame.stk_top] = a0
									else
										a1 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a1
									end
								end
							end

							// Handle back piece
							t0 = mem64[stack + frame.b_idx]
							if t0 >=s 0 then
								a0 = ctx
								a1 = t0
								invoke _poly_ptr
								a0 = mem32[r0 + CsgPoly.nverts]
								if a0 >=u POLY_HALVE_V then
									a0 = ctx
									a1 = mem64[stack + frame.b_idx]
									invoke _poly_halve
									if r0 >=s 0 then
										a3 = r0
										t1 = mem64[np + BspNode.back_idx]
										if t1 >=s 0 then
											a0 = mem64[stack + frame.stk_top]
											a1 = mem32[ctx + CsgCtx.max_stack]
											if a0 <u a1 then
												a2 = a0
												a2 <<= 3
												mem32[wst + a2] = t1:32
												a2 += 4
												mem32[wst + a2] = a3:32
												a0 += 1
												mem64[stack + frame.stk_top] = a0
											else
												a1 = abi0.REGI_ERR_CAP
												mem64[ctx + CsgCtx.err] = a1
											end
										end
									end
								end

								t0 = mem64[stack + frame.b_idx]
								t1 = mem64[np + BspNode.back_idx]
								if t1 <s 0 then
									a0 = mem32[ctx + CsgCtx.node_count]
									a1 = mem32[ctx + CsgCtx.max_nodes]
									if a0 <u a1 then
										mem64[np + BspNode.back_idx] = a0
										a1 = a0
										a1 += 1
										mem32[ctx + CsgCtx.node_count] = a1:32
										a0 <<= 6
										a1 = mem64[ctx + CsgCtx.nodes]
										a0 += a1
										mem64[stack + frame.cur_n] = a0
										a0 = ctx
										a1 = mem64[stack + frame.b_idx]
										invoke _poly_ptr
										a1 = r0
										a0 = mem64[stack + frame.cur_n]
										a2 = 32
										invoke mem.copy
										a0 = mem64[stack + frame.cur_n]
										a1 = -1
										mem64[a0 + BspNode.front_idx] = a1
										mem64[a0 + BspNode.back_idx] = a1
									else
										a1 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a1
									end
								else
									a0 = mem64[stack + frame.stk_top]
									a1 = mem32[ctx + CsgCtx.max_stack]
									if a0 <u a1 then
										a2 = a0
										a2 <<= 3
										mem32[wst + a2] = t1:32
										a2 += 4
										mem32[wst + a2] = t0:32
										a0 += 1
										mem64[stack + frame.stk_top] = a0
									else
										a1 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a1
									end
								end
							end
						end
					until ctx == 0

					r0 = mem64[stack + frame.root_idx]
				end
			end
		end
		ret
	end

// ---- Non-Recursive Iterative BSP Clipper ----
// _bsp_clip_list(arg0=*CsgCtx, arg1=root_node_idx, arg2=*u32 in_list, arg3=in_cnt, arg4=*u32 out_list) -> ret0=out_cnt
// Keeps all polygon pieces strictly OUTSIDE (front of) the BSP solid!
// Note: Passing keep_inside via negative root_node_idx? Even cleaner: to keep INSIDE a solid B,
//       flip all planes of B's BSP nodes OR use `keep_mode`:
//       Here arg1 = (keep_inside_bit:1 << 31) | root_node_idx!
//       keep_inside=0 -> keep pieces OUTSIDE solid (front leaf = keep, back leaf = discard).
//       keep_inside=1 -> keep pieces INSIDE solid (back leaf = keep, front leaf = discard).
//       Coplanar tie-breaking: bit 30 (`coplanar_keep_same`):
//         for A-side: coplanar-same goes front (outside), coplanar-opp goes back (inside).
//         for B-side in Union: coplanar-same goes back (discarded so no duplicate coplanar face!).
align 4
_bsp_clip_list:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(root_n: i64, keep_in: u64, cop_back: u64, in_cnt: u64, out_cnt: u64, stk_top: u64, f_idx: i64, b_idx: i64, cur_p: i64), align 16
			let ctx @ abi.s0, inl @ abi.s1, outl @ abi.s2, wst @ abi.s3, np @ abi.s4
			ctx = a0
			inl = a2
			mem64[stack + frame.in_cnt] = a3
			outl = a4
			wst = mem64[ctx + CsgCtx.work_stk]

			// Decode flags from arg1
			t0 = a1
			t0 >>= 31
			t0 &= 1
			mem64[stack + frame.keep_in] = t0
			t0 = a1
			t0 >>= 30
			t0 &= 1
			mem64[stack + frame.cop_back] = t0
			t0 = a1
			movi @t1, 0x3FFFFFFF
			t0 &= t1
			mem64[stack + frame.root_n] = t0

			t0 = 0
			mem64[stack + frame.out_cnt] = t0
			mem64[stack + frame.stk_top] = t0

			// Push all input polygons onto iterative workstack at root_n
			t1 = 0
			a2 = mem64[stack + frame.in_cnt]
			while t1 <u a2 do
				a0 = t1
				a0 <<= 2
				a1 = mem32[inl + a0]
				a0 = mem64[stack + frame.stk_top]
				a3 = mem32[ctx + CsgCtx.max_stack]
				if a0 <u a3 then
					a3 = a0
					a3 <<= 3
					a4 = mem64[stack + frame.root_n]
					mem32[wst + a3] = a4:32
					a3 += 4
					mem32[wst + a3] = a1:32
					a0 += 1
					mem64[stack + frame.stk_top] = a0
				else
					a3 = abi0.REGI_ERR_CAP
					mem64[ctx + CsgCtx.err] = a3
				end
				t1 += 1
			end

			// Iterative clip loop
			repeat
				t0 = mem64[stack + frame.stk_top]
				if t0 == 0 then
					break
				end
				t1 = mem64[ctx + CsgCtx.err]
				if t1 ~= 0 then
					break
				end
				t0 -= 1
				mem64[stack + frame.stk_top] = t0
				t1 = t0
				t1 <<= 3
				a0 = mem32[wst + t1]
				t1 += 4
				a1 = mem32[wst + t1]
				mem64[stack + frame.cur_p] = a1

				np = a0
				np <<= 6
				t0 = mem64[ctx + CsgCtx.nodes]
				np += t0

				a0 = ctx
				a1 = np
				a2 = mem64[stack + frame.cur_p]
				addr_stack @a3, frame.f_idx
				addr_stack @a4, frame.b_idx
				invoke _poly_split_plane

				// Handle coplanar tie-breaking when cop_back == 1 (swap f_idx -> b_idx for coplanar-same!)
				if r0 == PolyClass.COPLANAR then
					t0 = mem64[stack + frame.cop_back]
					if t0 ~= 0 then
						t1 = mem64[stack + frame.f_idx]
						if t1 >=s 0 then
							mem64[stack + frame.b_idx] = t1
							t1 = -1
							mem64[stack + frame.f_idx] = t1
						end
					end
				end

				// Route front piece
				t0 = mem64[stack + frame.f_idx]
				if t0 >=s 0 then
					// Halve if approaching POLY_MAX_V
					a0 = ctx
					a1 = t0
					invoke _poly_ptr
					a0 = mem32[r0 + CsgPoly.nverts]
					if a0 >=u POLY_HALVE_V then
						a0 = ctx
						a1 = mem64[stack + frame.f_idx]
						invoke _poly_halve
						if r0 >=s 0 then
							a3 = r0
							t1 = mem64[np + BspNode.front_idx]
							if t1 >=s 0 then
								a0 = mem64[stack + frame.stk_top]
								a1 = mem32[ctx + CsgCtx.max_stack]
								if a0 <u a1 then
									a2 = a0
									a2 <<= 3
									mem32[wst + a2] = t1:32
									a2 += 4
									mem32[wst + a2] = a3:32
									a0 += 1
									mem64[stack + frame.stk_top] = a0
								else
									a1 = abi0.REGI_ERR_CAP
									mem64[ctx + CsgCtx.err] = a1
								end
							else
								a0 = mem64[stack + frame.keep_in]
								if a0 == 0 then
									a1 = mem64[stack + frame.out_cnt]
									a2 = mem32[ctx + CsgCtx.max_polys]
									if a1 <u a2 then
										a2 = a1
										a2 <<= 2
										mem32[outl + a2] = a3:32
										a1 += 1
										mem64[stack + frame.out_cnt] = a1
									else
										a2 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a2
									end
								end
							end
						end
					end

					t0 = mem64[stack + frame.f_idx]
					t1 = mem64[np + BspNode.front_idx]
					if t1 >=s 0 then
						a0 = mem64[stack + frame.stk_top]
						a1 = mem32[ctx + CsgCtx.max_stack]
						if a0 <u a1 then
							a2 = a0
							a2 <<= 3
							mem32[wst + a2] = t1:32
							a2 += 4
							mem32[wst + a2] = t0:32
							a0 += 1
							mem64[stack + frame.stk_top] = a0
						else
							a1 = abi0.REGI_ERR_CAP
							mem64[ctx + CsgCtx.err] = a1
						end
					else
						// Front leaf = OUTSIDE solid: keep if keep_in == 0!
						a0 = mem64[stack + frame.keep_in]
						if a0 == 0 then
							a1 = mem64[stack + frame.out_cnt]
							a2 = mem32[ctx + CsgCtx.max_polys]
							if a1 <u a2 then
								a2 = a1
								a2 <<= 2
								mem32[outl + a2] = t0:32
								a1 += 1
								mem64[stack + frame.out_cnt] = a1
							else
								a2 = abi0.REGI_ERR_CAP
								mem64[ctx + CsgCtx.err] = a2
							end
						end
					end
				end

				// Route back piece
				t0 = mem64[stack + frame.b_idx]
				if t0 >=s 0 then
					a0 = ctx
					a1 = t0
					invoke _poly_ptr
					a0 = mem32[r0 + CsgPoly.nverts]
					if a0 >=u POLY_HALVE_V then
						a0 = ctx
						a1 = mem64[stack + frame.b_idx]
						invoke _poly_halve
						if r0 >=s 0 then
							a3 = r0
							t1 = mem64[np + BspNode.back_idx]
							if t1 >=s 0 then
								a0 = mem64[stack + frame.stk_top]
								a1 = mem32[ctx + CsgCtx.max_stack]
								if a0 <u a1 then
									a2 = a0
									a2 <<= 3
									mem32[wst + a2] = t1:32
									a2 += 4
									mem32[wst + a2] = a3:32
									a0 += 1
									mem64[stack + frame.stk_top] = a0
								else
									a1 = abi0.REGI_ERR_CAP
									mem64[ctx + CsgCtx.err] = a1
								end
							else
								a0 = mem64[stack + frame.keep_in]
								if a0 ~= 0 then
									a1 = mem64[stack + frame.out_cnt]
									a2 = mem32[ctx + CsgCtx.max_polys]
									if a1 <u a2 then
										a2 = a1
										a2 <<= 2
										mem32[outl + a2] = a3:32
										a1 += 1
										mem64[stack + frame.out_cnt] = a1
									else
										a2 = abi0.REGI_ERR_CAP
										mem64[ctx + CsgCtx.err] = a2
									end
								end
							end
						end
					end

					t0 = mem64[stack + frame.b_idx]
					t1 = mem64[np + BspNode.back_idx]
					if t1 >=s 0 then
						a0 = mem64[stack + frame.stk_top]
						a1 = mem32[ctx + CsgCtx.max_stack]
						if a0 <u a1 then
							a2 = a0
							a2 <<= 3
							mem32[wst + a2] = t1:32
							a2 += 4
							mem32[wst + a2] = t0:32
							a0 += 1
							mem64[stack + frame.stk_top] = a0
						else
							a1 = abi0.REGI_ERR_CAP
							mem64[ctx + CsgCtx.err] = a1
						end
					else
						// Back leaf = INSIDE solid: keep if keep_in == 1!
						a0 = mem64[stack + frame.keep_in]
						if a0 ~= 0 then
							a1 = mem64[stack + frame.out_cnt]
							a2 = mem32[ctx + CsgCtx.max_polys]
							if a1 <u a2 then
								a2 = a1
								a2 <<= 2
								mem32[outl + a2] = t0:32
								a1 += 1
								mem64[stack + frame.out_cnt] = a1
							else
								a2 = abi0.REGI_ERR_CAP
								mem64[ctx + CsgCtx.err] = a2
							end
						end
					end
				end
			until ctx == 0

			r0 = mem64[stack + frame.out_cnt]
		end
		ret
	end

// ---- Convert Polygon List -> Welded EditMesh + Watertight T-Junction Repair ----

// _polylist_to_mesh(arg0=*CsgCtx, arg1=*u32 plist, arg2=pcnt, arg3=*EditMesh out_mesh) -> ret0=REGI_OK / error
align 4
_polylist_to_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vids: u32[32], pi: u64, vi: u64, nv: u64, vx: u64, vy: u64, vz: u64, d2: u64, found_v: i64, scan_v: u64, qx: i64, qy: i64, qz: i64, ox: i64, oy: i64, oz: i64, nb: u64, w_head: u64, w_next: u64), align 16
			let ctx @ abi.s0, plist @ abi.s1, pcnt @ abi.s2, mp @ abi.s3, pp @ abi.s4
			ctx = a0
			plist = a1
			pcnt = a2
			mp = a3

			// Initialize spatial weld hash table in dynamic CSG workspace
			a0 = mem64[ctx + CsgCtx.weld_head]
			mem64[stack + frame.w_head] = a0
			a1 = 0xFF
			a2 = mem32[ctx + CsgCtx.weld_mask]
			a2 += 1
			a2 <<= 2
			invoke mem.set

			a0 = mem64[ctx + CsgCtx.weld_next]
			mem64[stack + frame.w_next] = a0

			// Estimate required output EditMesh capacity from polygon list
			t0 = 0
			mem64[stack + frame.pi] = t0
			mem64[stack + frame.vi] = t0            // sum_nv
			mem64[stack + frame.nv] = t0            // sum_tris
			while t0 <u pcnt do
				a0 = t0
				a0 <<= 2
				a1 = mem32[plist + a0]
				a0 = ctx
				invoke _poly_ptr
				t1 = mem32[r0 + CsgPoly.nverts]
				if t1 >=u 3 then
					a0 = mem64[stack + frame.vi]
					a0 += t1
					mem64[stack + frame.vi] = a0
					a0 = mem64[stack + frame.nv]
					t1 -= 2
					a0 += t1
					mem64[stack + frame.nv] = a0
				end
				t0 = mem64[stack + frame.pi]
				t0 += 1
				mem64[stack + frame.pi] = t0
			end

			// vcap = clamp(max(16384, sum_nv), 16384, ctx.max_weld); tcap = max(32768, sum_tris * 4)
			a1 = mem64[stack + frame.vi]
			movi @t0, 16384
			if a1 <u t0 then
				a1 = t0
			end
			t0 = mem32[ctx + CsgCtx.max_weld]
			if a1 >u t0 then
				a1 = t0
			end
			a2 = mem64[stack + frame.nv]
			a2 <<= 2
			movi @t0, 32768
			if a2 <u t0 then
				a2 = t0
			end
			a0 = mp
			invoke em.init
			if r0 == 0 then
				// Inherit material from first polygon if present
				if pcnt >u 0 then
					a0 = ctx
					a1 = mem32[plist]
					invoke _poly_ptr
					t0 = mem32[r0 + CsgPoly.mat_rgba]
					mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
				end

				t0 = 0
				mem64[stack + frame.pi] = t0
				while t0 <u pcnt do
					a0 = t0
					a0 <<= 2
					a1 = mem32[plist + a0]
					a0 = ctx
					invoke _poly_ptr
					pp = r0

					t0 = mem32[pp + CsgPoly.nverts]
					mem64[stack + frame.nv] = t0
					if t0 >=u 3 then
						// Spatial-hashed O(1) vertex welding (exact CSG_WELD_EPS2 via 2x2x2 nearest cell probe)
						t1 = 0
						mem64[stack + frame.vi] = t1
						while t1 <u t0 do
							a2 = t1
							a2 <<= 3
							a0 = pp
							a0 += CsgPoly.vx
							a0 = mem64[a0 + a2]
							mem64[stack + frame.vx] = a0
							a0 = pp
							a0 += CsgPoly.vy
							a0 = mem64[a0 + a2]
							mem64[stack + frame.vy] = a0
							a0 = pp
							a0 += CsgPoly.vz
							a0 = mem64[a0 + a2]
							mem64[stack + frame.vz] = a0

							// Compute quantized cell (qx, qy, qz) and nearest neighbor step (ox, oy, oz) in {-1, +1}
							a0 = mem64[stack + frame.vx]
							movi @a1, WELD_INV_CELL
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.d2] = r0
							a0 := r0
							invoke fm.floor
							a1 = r0
							a0 = mem64[stack + frame.d2]
							r0 = f64_sub(a0, a1)
							a0 := r0
							movi @a1, fm.F64_HALF
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								t0 = -1
							else
								t0 = 1
							end
							mem64[stack + frame.ox] = t0
							a0 = mem64[stack + frame.d2]
							invoke fm.floor
							a0 := r0
							r0 = f64_to_i64(a0)
							mem64[stack + frame.qx] = r0

							a0 = mem64[stack + frame.vy]
							movi @a1, WELD_INV_CELL
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.d2] = r0
							a0 := r0
							invoke fm.floor
							a1 = r0
							a0 = mem64[stack + frame.d2]
							r0 = f64_sub(a0, a1)
							a0 := r0
							movi @a1, fm.F64_HALF
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								t0 = -1
							else
								t0 = 1
							end
							mem64[stack + frame.oy] = t0
							a0 = mem64[stack + frame.d2]
							invoke fm.floor
							a0 := r0
							r0 = f64_to_i64(a0)
							mem64[stack + frame.qy] = r0

							a0 = mem64[stack + frame.vz]
							movi @a1, WELD_INV_CELL
							r0 = f64_mul(a0, a1)
							mem64[stack + frame.d2] = r0
							a0 := r0
							invoke fm.floor
							a1 = r0
							a0 = mem64[stack + frame.d2]
							r0 = f64_sub(a0, a1)
							a0 := r0
							movi @a1, fm.F64_HALF
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								t0 = -1
							else
								t0 = 1
							end
							mem64[stack + frame.oz] = t0
							a0 = mem64[stack + frame.d2]
							invoke fm.floor
							a0 := r0
							r0 = f64_to_i64(a0)
							mem64[stack + frame.qz] = r0

							a0 = -1
							mem64[stack + frame.found_v] = a0
							a0 = 0
							mem64[stack + frame.nb] = a0
							while a0 <u 8 do
								// Probe cell (qx + (b0?ox:0), qy + (b1?oy:0), qz + (b2?oz:0))
								a1 = mem64[stack + frame.qx]
								t0 = a0
								t0 &= 1
								if t0 ~= 0 then
									t1 = mem64[stack + frame.ox]
									a1 += t1
								end
								movi @t0, 73856093
								a1 *= t0

								a2 = mem64[stack + frame.qy]
								t0 = a0
								t0 &= 2
								if t0 ~= 0 then
									t1 = mem64[stack + frame.oy]
									a2 += t1
								end
								movi @t0, 19349663
								a2 *= t0
								a1 ^= a2

								a2 = mem64[stack + frame.qz]
								t0 = a0
								t0 &= 4
								if t0 ~= 0 then
									t1 = mem64[stack + frame.oz]
									a2 += t1
								end
								movi @t0, 83492791
								a2 *= t0
								a1 ^= a2

								t0 = mem32[ctx + CsgCtx.weld_mask]
								a1 &= t0
								a1 <<= 2
								a2 = mem64[stack + frame.w_head]
								a0 = mem32[a2 + a1]
								mem64[stack + frame.scan_v] = a0
								movi @t1, 0xFFFFFFFF
								while a0 ~= t1 do
									a2 = a0
									a2 <<= 3
									a0 = mem64[mp + abi0.EditMesh.verts_x]
									a0 = mem64[a0 + a2]
									a1 = mem64[stack + frame.vx]
									r0 = f64_sub(a0, a1)
									a0 := r0
									a1 = r0
									r0 = f64_mul(a0, a1)
									mem64[stack + frame.d2] = r0

									a2 = mem64[stack + frame.scan_v]
									a2 <<= 3
									a0 = mem64[mp + abi0.EditMesh.verts_y]
									a0 = mem64[a0 + a2]
									a1 = mem64[stack + frame.vy]
									r0 = f64_sub(a0, a1)
									a0 := r0
									a1 = r0
									r0 = f64_mul(a0, a1)
									a1 = r0
									a0 = mem64[stack + frame.d2]
									r0 = f64_add(a0, a1)
									mem64[stack + frame.d2] = r0

									a2 = mem64[stack + frame.scan_v]
									a2 <<= 3
									a0 = mem64[mp + abi0.EditMesh.verts_z]
									a0 = mem64[a0 + a2]
									a1 = mem64[stack + frame.vz]
									r0 = f64_sub(a0, a1)
									a0 := r0
									a1 = r0
									r0 = f64_mul(a0, a1)
									a1 = r0
									a0 = mem64[stack + frame.d2]
									r0 = f64_add(a0, a1)

									a0 := r0
									movi @a1, WELD_EPS2
									r0 = f64_cmp_lt(a0, a1)
									if r0 ~= 0 then
										a0 = mem64[stack + frame.scan_v]
										mem64[stack + frame.found_v] = a0
										break
									end

									a0 = mem64[stack + frame.scan_v]
									a0 <<= 2
									a1 = mem64[stack + frame.w_next]
									a0 = mem32[a1 + a0]
									mem64[stack + frame.scan_v] = a0
									movi @t1, 0xFFFFFFFF
								end

								t0 = mem64[stack + frame.found_v]
								if t0 >=s 0 then
									break
								end
								a0 = mem64[stack + frame.nb]
								a0 += 1
								mem64[stack + frame.nb] = a0
							end

							t1 = mem64[stack + frame.found_v]
							if t1 <s 0 then
								a0 = mp
								a1 = mem64[stack + frame.vx]
								a2 = mem64[stack + frame.vy]
								a3 = mem64[stack + frame.vz]
								invoke em.add_vertex
								if r0 <s 0 then
									t1 = abi0.REGI_ERR_CAP
									mem64[ctx + CsgCtx.err] = t1
									break
								end
								t1 = r0

								// Insert new vertex t1 into spatial hash bucket (qx, qy, qz)
								a1 = mem64[stack + frame.qx]
								movi @t0, 73856093
								a1 *= t0
								a2 = mem64[stack + frame.qy]
								movi @t0, 19349663
								a2 *= t0
								a1 ^= a2
								a2 = mem64[stack + frame.qz]
								movi @t0, 83492791
								a2 *= t0
								a1 ^= a2
								t0 = mem32[ctx + CsgCtx.weld_mask]
								a1 &= t0
								a1 <<= 2
								a2 = mem64[stack + frame.w_head]
								a0 = mem32[a2 + a1]
								mem32[a2 + a1] = t1:32
								a3 = t1
								a3 <<= 2
								a4 = mem64[stack + frame.w_next]
								mem32[a4 + a3] = a0:32
							end

							a0 = mem64[stack + frame.vi]
							a1 = a0
							a1 <<= 2
							addr_stack @a2, frame.vids
							mem32[a2 + a1] = t1:32

							t1 = a0
							t1 += 1
							mem64[stack + frame.vi] = t1
							t0 = mem64[stack + frame.nv]
						end

						t0 = mem64[ctx + CsgCtx.err]
						if t0 ~= 0 then
							break
						end

						// Fan-triangulate convex polygon (vids[0], vids[k], vids[k+1]), skipping degenerate tris
						t1 = 1
						mem64[stack + frame.vi] = t1
						t0 = mem64[stack + frame.nv]
						t0 -= 1
						while t1 <u t0 do
							addr_stack @a0, frame.vids
							a1 = mem32[a0]
							a2 = t1
							a2 <<= 2
							a3 = mem32[a0 + a2]
							a2 += 4
							a4 = mem32[a0 + a2]
							if a1 ~= a3 then
								if a3 ~= a4 then
									if a4 ~= a1 then
										a0 = mp
										a2 = a3
										a3 = a4
										a4 = mem16[pp + CsgPoly.tag]
										invoke em.add_triangle
										if r0 <s 0 then
											t1 = abi0.REGI_ERR_CAP
											mem64[ctx + CsgCtx.err] = t1
											break
										end
									end
								end
							end
							t1 = mem64[stack + frame.vi]
							t1 += 1
							mem64[stack + frame.vi] = t1
							t0 = mem64[stack + frame.nv]
							t0 -= 1
						end

						t0 = mem64[ctx + CsgCtx.err]
						if t0 ~= 0 then
							break
						end
					end

					t0 = mem64[stack + frame.pi]
					t0 += 1
					mem64[stack + frame.pi] = t0
				end

				t0 = mem64[ctx + CsgCtx.err]
				if t0 ~= 0 then
					a0 = mp
					invoke em.free
					r0 = mem64[ctx + CsgCtx.err]
				else
					// Repair all T-junctions and split any non-manifold pinch vertices/creases so CSG output is strictly watertight (WT=ok, NM=0, B=0)!
					a0 = mp
					invoke _mesh_repair_tjunctions
					if r0 <s 0 then
						mem64[ctx + CsgCtx.err] = r0
						a0 = mp
						invoke em.free
						r0 = mem64[ctx + CsgCtx.err]
					else
						a0 = mp
						invoke cad_ops.split_nonmanifold
						if r0 <s 0 then
							mem64[ctx + CsgCtx.err] = r0
							a0 = mp
							invoke em.free
							r0 = mem64[ctx + CsgCtx.err]
						else
							r0 = abi0.REGI_OK
						end
					end
				end
			end
		end
		ret
	end

// ---- Watertight T-Junction Edge Splitter ----
// _mesh_repair_tjunctions(arg0=*EditMesh) -> ret0=splits_done
// Splits any triangle edge (a, b) if another mesh vertex v lies strictly on segment (a, b) within 1e-6.
align 4
_mesh_repair_tjunctions:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(va: u8[24], vb: u8[24], ab: u8[24], av: u8[24], cr: u8[24], emin_x: u64, emax_x: u64, emin_y: u64, emax_y: u64, emin_z: u64, emax_z: u64, v_tmp: u64, len2: u64, proj: u64, splits: u64, pass_s: u64, ti: u64, ei: u64, vi: u64, ia: u64, ib: u64, ic: u64, tag_v: u64), align 16
			let mp @ abi.s0, k @ abi.s1, tmp @ abi.s2, p1 @ abi.s3, p2 @ abi.s4
			mp = a0
			t0 = 0
			mem64[stack + frame.splits] = t0

			// Up to 32 repair passes (handles chains of collinear T-junctions on multi-hole plates / cylinders)
			t1 = 0
			mem64[stack + frame.pass_s] = t1
			while t1 <u 32 do
				k = 0                   // splits in this pass
				t0 = 0
				mem64[stack + frame.ti] = t0
				t1 = mem32[mp + abi0.EditMesh.tri_count]
				while t0 <u t1 do
					t1 = t0
					t1 <<= 2
					a0 = mem64[mp + abi0.EditMesh.tris_i0]
					a1 = mem32[a0 + t1]
					mem64[stack + frame.ia] = a1
					a0 = mem64[mp + abi0.EditMesh.tris_i1]
					a1 = mem32[a0 + t1]
					mem64[stack + frame.ib] = a1
					a0 = mem64[mp + abi0.EditMesh.tris_i2]
					a1 = mem32[a0 + t1]
					mem64[stack + frame.ic] = a1
					t1 = t0
					t1 <<= 1
					a0 = mem64[mp + abi0.EditMesh.tri_tags]
					a1 = mem16[a0 + t1]
					mem64[stack + frame.tag_v] = a1

					// Test all 3 edges: ei=0:(ia,ib,ic), ei=1:(ib,ic,ia), ei=2:(ic,ia,ib)
					t0 = 0
					mem64[stack + frame.ei] = t0
					tmp = 0             // split flag for current tri
					while t0 <u 3 do
						match t0
							when 0 then
								p1 = mem64[stack + frame.ia]
								p2 = mem64[stack + frame.ib]
							when 1 then
								p1 = mem64[stack + frame.ib]
								p2 = mem64[stack + frame.ic]
							else
								p1 = mem64[stack + frame.ic]
								p2 = mem64[stack + frame.ia]
						end

						// Load va, vb and ab = vb - va, len2 = dot(ab, ab)
						a2 = p1
						a2 <<= 3
						addr_stack @a1, frame.va
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						a3 = mem64[a0 + a2]
						mem64[a1 + fm.Vec3f64.x] = a3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						a3 = mem64[a0 + a2]
						mem64[a1 + fm.Vec3f64.y] = a3
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a3 = mem64[a0 + a2]
						mem64[a1 + fm.Vec3f64.z] = a3

						a2 = p2
						a2 <<= 3
						addr_stack @a1, frame.vb
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						a3 = mem64[a0 + a2]
						mem64[a1 + fm.Vec3f64.x] = a3
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						a3 = mem64[a0 + a2]
						mem64[a1 + fm.Vec3f64.y] = a3
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a3 = mem64[a0 + a2]
						mem64[a1 + fm.Vec3f64.z] = a3

						addr_stack @a2, frame.va
						addr_stack @a3, frame.vb
						a0 = mem64[a3 + fm.Vec3f64.x]
						a1 = mem64[a2 + fm.Vec3f64.x]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.ab
						mem64[t0 + fm.Vec3f64.x] = r0
						addr_stack @a2, frame.va
						addr_stack @a3, frame.vb
						a0 = mem64[a3 + fm.Vec3f64.y]
						a1 = mem64[a2 + fm.Vec3f64.y]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.ab
						mem64[t0 + fm.Vec3f64.y] = r0
						addr_stack @a2, frame.va
						addr_stack @a3, frame.vb
						a0 = mem64[a3 + fm.Vec3f64.z]
						a1 = mem64[a2 + fm.Vec3f64.z]
						r0 = f64_sub(a0, a1)
						addr_stack @t0, frame.ab
						mem64[t0 + fm.Vec3f64.z] = r0

						addr_stack @a0, frame.ab
						addr_stack @a1, frame.ab
						invoke fm.vec3_dot
						mem64[stack + frame.len2] = r0

						a0 := r0
						movi @a1, WELD_EPS2
						r0 = f64_cmp_lt(a1, a0)
						if r0 ~= 0 then
							// Precompute expanded edge AABB [min - CSG_TJ_EPS, max + CSG_TJ_EPS] for fast rejection
							addr_stack @a2, frame.va
							addr_stack @a3, frame.vb
							a0 = mem64[a2 + fm.Vec3f64.x]
							a1 = mem64[a3 + fm.Vec3f64.x]
							r0 = f64_min(a0, a1)
							a0 := r0
							movi @a1, TJ_EPS
							r0 = f64_sub(a0, a1)
							mem64[stack + frame.emin_x] = r0
							addr_stack @a2, frame.va
							addr_stack @a3, frame.vb
							a0 = mem64[a2 + fm.Vec3f64.x]
							a1 = mem64[a3 + fm.Vec3f64.x]
							r0 = f64_max(a0, a1)
							a0 := r0
							movi @a1, TJ_EPS
							r0 = f64_add(a0, a1)
							mem64[stack + frame.emax_x] = r0

							addr_stack @a2, frame.va
							addr_stack @a3, frame.vb
							a0 = mem64[a2 + fm.Vec3f64.y]
							a1 = mem64[a3 + fm.Vec3f64.y]
							r0 = f64_min(a0, a1)
							a0 := r0
							movi @a1, TJ_EPS
							r0 = f64_sub(a0, a1)
							mem64[stack + frame.emin_y] = r0
							addr_stack @a2, frame.va
							addr_stack @a3, frame.vb
							a0 = mem64[a2 + fm.Vec3f64.y]
							a1 = mem64[a3 + fm.Vec3f64.y]
							r0 = f64_max(a0, a1)
							a0 := r0
							movi @a1, TJ_EPS
							r0 = f64_add(a0, a1)
							mem64[stack + frame.emax_y] = r0

							addr_stack @a2, frame.va
							addr_stack @a3, frame.vb
							a0 = mem64[a2 + fm.Vec3f64.z]
							a1 = mem64[a3 + fm.Vec3f64.z]
							r0 = f64_min(a0, a1)
							a0 := r0
							movi @a1, TJ_EPS
							r0 = f64_sub(a0, a1)
							mem64[stack + frame.emin_z] = r0
							addr_stack @a2, frame.va
							addr_stack @a3, frame.vb
							a0 = mem64[a2 + fm.Vec3f64.z]
							a1 = mem64[a3 + fm.Vec3f64.z]
							r0 = f64_max(a0, a1)
							a0 := r0
							movi @a1, TJ_EPS
							r0 = f64_add(a0, a1)
							mem64[stack + frame.emax_z] = r0

							// Scan candidate vertices vi = 0..vert_count-1
							t0 = 0
							mem64[stack + frame.vi] = t0
							t1 = mem32[mp + abi0.EditMesh.vert_count]
							while t0 <u t1 do
								a0 = mem64[stack + frame.ia]
								if t0 ~= a0 then
									a0 = mem64[stack + frame.ib]
									if t0 ~= a0 then
										a0 = mem64[stack + frame.ic]
										if t0 ~= a0 then
											// Fast per-edge AABB rejection before computing av/dot/cross
											a2 = t0
											a2 <<= 3
											a0 = mem64[mp + abi0.EditMesh.verts_x]
											a0 = mem64[a0 + a2]
											mem64[stack + frame.v_tmp] = a0
											a1 = mem64[stack + frame.emin_x]
											r0 = f64_cmp_lt(a0, a1)
											if r0 == 0 then
												a0 = mem64[stack + frame.v_tmp]
												a1 = mem64[stack + frame.emax_x]
												r0 = f64_cmp_lt(a1, a0)
												if r0 == 0 then
													a2 = mem64[stack + frame.vi]
													a2 <<= 3
													a0 = mem64[mp + abi0.EditMesh.verts_y]
													a0 = mem64[a0 + a2]
													mem64[stack + frame.v_tmp] = a0
													a1 = mem64[stack + frame.emin_y]
													r0 = f64_cmp_lt(a0, a1)
													if r0 == 0 then
														a0 = mem64[stack + frame.v_tmp]
														a1 = mem64[stack + frame.emax_y]
														r0 = f64_cmp_lt(a1, a0)
														if r0 == 0 then
															a2 = mem64[stack + frame.vi]
															a2 <<= 3
															a0 = mem64[mp + abi0.EditMesh.verts_z]
															a0 = mem64[a0 + a2]
															mem64[stack + frame.v_tmp] = a0
															a1 = mem64[stack + frame.emin_z]
															r0 = f64_cmp_lt(a0, a1)
															if r0 == 0 then
																a0 = mem64[stack + frame.v_tmp]
																a1 = mem64[stack + frame.emax_z]
																r0 = f64_cmp_lt(a1, a0)
																if r0 == 0 then
																	// av = vv - va
																	a2 = mem64[stack + frame.vi]
																	a2 <<= 3
																	addr_stack @a3, frame.va
																	a0 = mem64[mp + abi0.EditMesh.verts_x]
																	a0 = mem64[a0 + a2]
																	a1 = mem64[a3 + fm.Vec3f64.x]
																	r0 = f64_sub(a0, a1)
																	addr_stack @t1, frame.av
																	mem64[t1 + fm.Vec3f64.x] = r0

																	a2 = mem64[stack + frame.vi]
																	a2 <<= 3
																	addr_stack @a3, frame.va
																	a0 = mem64[mp + abi0.EditMesh.verts_y]
																	a0 = mem64[a0 + a2]
																	a1 = mem64[a3 + fm.Vec3f64.y]
																	r0 = f64_sub(a0, a1)
																	addr_stack @t1, frame.av
																	mem64[t1 + fm.Vec3f64.y] = r0

																	a2 = mem64[stack + frame.vi]
																	a2 <<= 3
																	addr_stack @a3, frame.va
																	a0 = mem64[mp + abi0.EditMesh.verts_z]
																	a0 = mem64[a0 + a2]
																	a1 = mem64[a3 + fm.Vec3f64.z]
																	r0 = f64_sub(a0, a1)
																	addr_stack @t1, frame.av
																	mem64[t1 + fm.Vec3f64.z] = r0

																	// t = dot(av, ab) / len2; must satisfy 1e-5 < t < 1 - 1e-5
																	addr_stack @a0, frame.av
																	addr_stack @a1, frame.ab
																	invoke fm.vec3_dot
																	a0 := r0
																	a1 = mem64[stack + frame.len2]
																	r0 = f64_div(a0, a1)
																	mem64[stack + frame.proj] = r0

																	a0 := r0
																	movi @a1, TJ_EPS
																	r0 = f64_cmp_lt(a1, a0)
																	if r0 ~= 0 then
																		a0 = mem64[stack + frame.proj]
																		movi @a1, 0x3FEFFFF7CED91687    // 1.0 - 1e-6
																		r0 = f64_cmp_lt(a0, a1)
																		if r0 ~= 0 then
																			// Perpendicular distance^2 = |av x ab|^2 / len2 < 1e-12!
																			addr_stack @a0, frame.av
																			addr_stack @a1, frame.ab
																			addr_stack @a2, frame.cr
																			invoke fm.vec3_cross
																			addr_stack @a0, frame.cr
																			addr_stack @a1, frame.cr
																			invoke fm.vec3_dot
																			a0 := r0
																			a1 = mem64[stack + frame.len2]
																			r0 = f64_div(a0, a1)
																			a0 := r0
																			movi @a1, WELD_EPS2
																			r0 = f64_cmp_lt(a0, a1)
																			if r0 ~= 0 then
																				// SPLIT triangle ti along edge ei at vertex vi!
																				t1 = mem64[stack + frame.ti]
																				t1 <<= 2
																				a4 = mem64[stack + frame.vi]
																				t0 = mem64[stack + frame.ei]
																				match t0
																					when 0 then
																						// (ia, ib, ic) -> (ia, vi, ic) + (vi, ib, ic)
																						a0 = mp
																						a1 = a4
																						a2 = mem64[stack + frame.ib]
																						a3 = mem64[stack + frame.ic]
																						a4 = mem64[stack + frame.tag_v]
																						invoke em.add_triangle
																						if r0 <s 0 then
																							tmp = 2
																							break
																						end
																						t1 = mem64[stack + frame.ti]
																						t1 <<= 2
																						a4 = mem64[stack + frame.vi]
																						a0 = mem64[mp + abi0.EditMesh.tris_i1]
																						mem32[a0 + t1] = a4:32
																					when 1 then
																						// (ia, ib, ic) -> (ia, ib, vi) + (ia, vi, ic)
																						a0 = mp
																						a1 = mem64[stack + frame.ia]
																						a2 = a4
																						a3 = mem64[stack + frame.ic]
																						a4 = mem64[stack + frame.tag_v]
																						invoke em.add_triangle
																						if r0 <s 0 then
																							tmp = 2
																							break
																						end
																						t1 = mem64[stack + frame.ti]
																						t1 <<= 2
																						a4 = mem64[stack + frame.vi]
																						a0 = mem64[mp + abi0.EditMesh.tris_i2]
																						mem32[a0 + t1] = a4:32
																					else
																						// (ia, ib, ic) -> (vi, ib, ic) + (ia, ib, vi)
																						a0 = mp
																						a1 = mem64[stack + frame.ia]
																						a2 = mem64[stack + frame.ib]
																						a3 = a4
																						a4 = mem64[stack + frame.tag_v]
																						invoke em.add_triangle
																						if r0 <s 0 then
																							tmp = 2
																							break
																						end
																						t1 = mem64[stack + frame.ti]
																						t1 <<= 2
																						a4 = mem64[stack + frame.vi]
																						a0 = mem64[mp + abi0.EditMesh.tris_i0]
																						mem32[a0 + t1] = a4:32
																				end
																				k += 1
																				tmp = 1
																				break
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
									end
								end
								t0 = mem64[stack + frame.vi]
								t0 += 1
								mem64[stack + frame.vi] = t0
								t1 = mem32[mp + abi0.EditMesh.vert_count]
							end
						end

						if tmp ~= 0 then
							break
						end
						t0 = mem64[stack + frame.ei]
						t0 += 1
						mem64[stack + frame.ei] = t0
					end

					if tmp == 2 then
						break
					end
					t0 = mem64[stack + frame.ti]
					t0 += 1
					mem64[stack + frame.ti] = t0
					t1 = mem32[mp + abi0.EditMesh.tri_count]
				end

				if tmp == 2 then
					t0 = abi0.REGI_ERR_CAP
					mem64[stack + frame.splits] = t0
					break
				end
				a0 = mem64[stack + frame.splits]
				a0 += k
				mem64[stack + frame.splits] = a0
				if k == 0 then
					break
				end
				t1 = mem64[stack + frame.pass_s]
				t1 += 1
				mem64[stack + frame.pass_s] = t1
			end

			r0 = mem64[stack + frame.splits]
		end
		ret
	end

// ---- Denormalize EditMesh vertices from NormFrame back to World Space ----
// _mesh_denormalize(arg0=*EditMesh mp, arg1=*NormFrame nf)
align 4
_mesh_denormalize:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let mp @ abi.s0, nf @ abi.s1, i @ abi.s2, off @ abi.s3
			mp = a0
			nf = a1
			i = 0
			t0 = mem32[mp + abi0.EditMesh.vert_count]
			while i <u t0 do
				off = i
				off <<= 3

				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + off]
				a1 = mem64[nf + NormFrame.scale]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.cx]
				r0 = f64_add(a0, a1)
				a1 = mem64[mp + abi0.EditMesh.verts_x]
				mem64[a1 + off] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + off]
				a1 = mem64[nf + NormFrame.scale]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.cy]
				r0 = f64_add(a0, a1)
				a1 = mem64[mp + abi0.EditMesh.verts_y]
				mem64[a1 + off] = r0

				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + off]
				a1 = mem64[nf + NormFrame.scale]
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[nf + NormFrame.cz]
				r0 = f64_add(a0, a1)
				a1 = mem64[mp + abi0.EditMesh.verts_z]
				mem64[a1 + off] = r0

				i += 1
				t0 = mem32[mp + abi0.EditMesh.vert_count]
			end
		end
		ret
	end

// ---- Single-Pass Normalized BSP CSG Executor (supports Full or LocalPatch mode) ----
// _csg_execute(arg0=*EditMesh A, arg1=*EditMesh B, arg2=op|(use_local<<8)|(cap<<16),
//              arg3=*EditMesh out, arg4=*NormFrame nf, arg5=*Aabb3 bpad) -> ret0=REGI_OK | err | 1 (retry full)
align 4
_csg_execute:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ctx: u8[128], nf: u64, bpad: u64, op_v: u64, use_loc: u64, cnt_a: u64, cnt_far: u64, cnt_b: u64, bsp_a: i64, bsp_b: i64, out_a: u64, out_b: u64, res: i64), align 16
			let ma @ abi.s0, mb @ abi.s1, mout @ abi.s2, ctxp @ abi.s3, i @ abi.s4
			ma = a0
			mb = a1
			mout = a3
			mem64[stack + frame.nf] = a4
			mem64[stack + frame.bpad] = a5

			t0 = a2
			t0 &= 0xFF
			mem64[stack + frame.op_v] = t0
			t0 = a2
			t0 >>= 8
			t0 &= 0xFF
			mem64[stack + frame.use_loc] = t0

			addr_stack @ctxp, frame.ctx
			a0 = ctxp
			a1 = a2
			a1 >>= 16
			invoke _csg_ctx_alloc
			if r0 ~= 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				// Convert A -> normalized list_a (and list_far if use_loc != 0)
				a0 = ctxp
				a1 = ma
				a2 = mem64[stack + frame.nf]
				t0 = mem64[stack + frame.use_loc]
				if t0 ~= 0 then
					a3 = mem64[stack + frame.bpad]
				else
					a3 = 0
				end
				a4 = mem64[ctxp + CsgCtx.list_a]
				a5 = mem64[ctxp + CsgCtx.list_far]
				invoke _mesh_to_polylist_norm
				mem64[stack + frame.cnt_a] = r0
				mem64[stack + frame.cnt_far] = r1

				// If LocalPatch found 0 near triangles of A, ask caller to run full BSP (B might be inside A!)
				t0 = mem64[stack + frame.use_loc]
				t1 = mem64[stack + frame.cnt_a]
				if t0 ~= 0 then
					if t1 == 0 then
						t0 = 1
						mem64[stack + frame.res] = t0
					else
						t0 = 0
						mem64[stack + frame.res] = t0
					end
				else
					t0 = 0
					mem64[stack + frame.res] = t0
				end

				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					// Convert B -> normalized list_b
					a0 = ctxp
					a1 = mb
					a2 = mem64[stack + frame.nf]
					a3 = 0
					a4 = mem64[ctxp + CsgCtx.list_b]
					a5 = 0
					invoke _mesh_to_polylist_norm
					mem64[stack + frame.cnt_b] = r0

					// Build BSP_A and BSP_B
					a0 = ctxp
					a1 = mem64[ctxp + CsgCtx.list_a]
					a2 = mem64[stack + frame.cnt_a]
					invoke _bsp_build
					mem64[stack + frame.bsp_a] = r0

					a0 = ctxp
					a1 = mem64[ctxp + CsgCtx.list_b]
					a2 = mem64[stack + frame.cnt_b]
					invoke _bsp_build
					mem64[stack + frame.bsp_b] = r0

					t0 = mem64[ctxp + CsgCtx.err]
					if t0 == 0 then
						t0 = mem64[stack + frame.op_v]
						match t0
							when CsgOp.UNION then
								a0 = ctxp
								a1 = mem64[stack + frame.bsp_b]
								a2 = mem64[ctxp + CsgCtx.list_a]
								a3 = mem64[stack + frame.cnt_a]
								a4 = mem64[ctxp + CsgCtx.list_c]
								invoke _bsp_clip_list
								mem64[stack + frame.out_a] = r0

								a0 = ctxp
								a1 = mem64[stack + frame.bsp_a]
								movi @t0, 0x40000000            // cop_back=1
								a1 |= t0
								a2 = mem64[ctxp + CsgCtx.list_b]
								a3 = mem64[stack + frame.cnt_b]
								a4 = mem64[ctxp + CsgCtx.list_c]
								t1 = mem64[stack + frame.out_a]
								t1 <<= 2
								a4 += t1
								invoke _bsp_clip_list
								mem64[stack + frame.out_b] = r0
							when CsgOp.CUT then
								a0 = ctxp
								a1 = mem64[stack + frame.bsp_b]
								movi @t0, 0x40000000            // cop_back=1
								a1 |= t0
								a2 = mem64[ctxp + CsgCtx.list_a]
								a3 = mem64[stack + frame.cnt_a]
								a4 = mem64[ctxp + CsgCtx.list_c]
								invoke _bsp_clip_list
								mem64[stack + frame.out_a] = r0

								a0 = ctxp
								a1 = mem64[stack + frame.bsp_a]
								movi @t0, 0x80000000            // keep_in=1, cop_back=0
								a1 |= t0
								a2 = mem64[ctxp + CsgCtx.list_b]
								a3 = mem64[stack + frame.cnt_b]
								a4 = mem64[ctxp + CsgCtx.list_c]
								t1 = mem64[stack + frame.out_a]
								t1 <<= 2
								a4 += t1
								invoke _bsp_clip_list
								mem64[stack + frame.out_b] = r0

								// Flip kept B-inside-A polygons
								i = 0
								t1 = mem64[stack + frame.out_b]
								while i <u t1 do
									a0 = mem64[stack + frame.out_a]
									a0 += i
									a0 <<= 2
									a1 = mem64[ctxp + CsgCtx.list_c]
									a1 = mem32[a1 + a0]
									a0 = ctxp
									invoke _poly_ptr
									a0 := r0
									invoke _poly_flip
									i += 1
									t1 = mem64[stack + frame.out_b]
								end
							else
								// INTERSECT
								a0 = ctxp
								a1 = mem64[stack + frame.bsp_b]
								movi @t0, 0xC0000000            // keep_in=1, cop_back=1
								a1 |= t0
								a2 = mem64[ctxp + CsgCtx.list_a]
								a3 = mem64[stack + frame.cnt_a]
								a4 = mem64[ctxp + CsgCtx.list_c]
								invoke _bsp_clip_list
								mem64[stack + frame.out_a] = r0

								a0 = ctxp
								a1 = mem64[stack + frame.bsp_a]
								movi @t0, 0x80000000            // keep_in=1, cop_back=0
								a1 |= t0
								a2 = mem64[ctxp + CsgCtx.list_b]
								a3 = mem64[stack + frame.cnt_b]
								a4 = mem64[ctxp + CsgCtx.list_c]
								t1 = mem64[stack + frame.out_a]
								t1 <<= 2
								a4 += t1
								invoke _bsp_clip_list
								mem64[stack + frame.out_b] = r0
						end
					end

					t0 = mem64[ctxp + CsgCtx.err]
					if t0 ~= 0 then
						mem64[stack + frame.res] = t0
					else
						// Splice far_A back into list_c for CUT and UNION (discarded for INTERSECT)
						i = mem64[stack + frame.out_a]
						t0 = mem64[stack + frame.out_b]
						i += t0
						t0 = mem64[stack + frame.cnt_far]
						if t0 >u 0 then
							t1 = mem64[stack + frame.op_v]
							if t1 ~= CsgOp.INTERSECT then
								a0 = mem64[ctxp + CsgCtx.list_c]
								t1 = i
								t1 <<= 2
								a0 += t1
								a1 = mem64[ctxp + CsgCtx.list_far]
								a2 = t0
								a2 <<= 2
								invoke mem.copy
								t0 = mem64[stack + frame.cnt_far]
								i += t0
							end
						end

						// Build final welded + T-junction-repaired EditMesh in normalized space
						a0 = ctxp
						a1 = mem64[ctxp + CsgCtx.list_c]
						a2 = i
						a3 = mout
						invoke _polylist_to_mesh
						mem64[stack + frame.res] = r0
						if r0 == abi0.REGI_OK then
							a0 = mout
							a1 = mem64[stack + frame.nf]
							invoke _mesh_denormalize
						end
					end
				end

				a0 = ctxp
				invoke _csg_ctx_free
				r0 = mem64[stack + frame.res]
			end
		end
		ret
	end

// ---- Public CSG Boolean Entrypoint (Union / Cut / Intersect) ----

// csg.boolean(arg0=*EditMesh A, arg1=*EditMesh B, arg2=op (CsgOp), arg3=*EditMesh out) -> ret0=REGI_OK / error
align 4
boolean:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], nf: u8[40], bpad: u8[48], abox: u8[48], cap: u64, use_loc: u64, res: i64), align 16
			let ma @ abi.s0, mb @ abi.s1, op @ abi.s2, mout @ abi.s3, p @ abi.s4
			ma = a0
			mb = a1
			op = a2
			mout = a3

			// Handle empty inputs cleanly
			t0 = mem32[ma + abi0.EditMesh.tri_count]
			t1 = mem32[mb + abi0.EditMesh.tri_count]
			if t0 == 0 then
				if t1 == 0 then
					a0 = mout
					a1 = 16
					a2 = 16
					invoke em.init
				else
					if op == CsgOp.UNION then
						a0 = mout
						a1 = mb
						invoke em.clone
					else
						a0 = mout
						a1 = 16
						a2 = 16
						invoke em.init
					end
				end
			else
				if t1 == 0 then
					if op == CsgOp.INTERSECT then
						a0 = mout
						a1 = 16
						a2 = 16
						invoke em.init
					else
						a0 = mout
						a1 = ma
						invoke em.clone
					end
				else
					// 1. Compute AABB of A -> abox, AABB of B -> inv
					a0 = ma
					addr_stack @a1, frame.inv
					invoke em.compute_aabb
					addr_stack @p, frame.inv
					addr_stack @a2, frame.abox
					a0 = mem64[p + abi0.MeshInvariants.bbox_min_x]
					mem64[a2 + Aabb3.min_x] = a0
					a0 = mem64[p + abi0.MeshInvariants.bbox_min_y]
					mem64[a2 + Aabb3.min_y] = a0
					a0 = mem64[p + abi0.MeshInvariants.bbox_min_z]
					mem64[a2 + Aabb3.min_z] = a0
					a0 = mem64[p + abi0.MeshInvariants.bbox_max_x]
					mem64[a2 + Aabb3.max_x] = a0
					a0 = mem64[p + abi0.MeshInvariants.bbox_max_y]
					mem64[a2 + Aabb3.max_y] = a0
					a0 = mem64[p + abi0.MeshInvariants.bbox_max_z]
					mem64[a2 + Aabb3.max_z] = a0

					a0 = mb
					addr_stack @a1, frame.inv
					invoke em.compute_aabb

					// 2. Build NormFrame from combined AABB(A, B)
					//    Use bpad temporarily to hold combined [cmin, cmax]
					addr_stack @p, frame.inv
					addr_stack @a3, frame.abox
					a0 = mem64[a3 + Aabb3.min_x]
					a1 = mem64[p + abi0.MeshInvariants.bbox_min_x]
					r0 = f64_min(a0, a1)
					mem64[stack + frame.bpad + Aabb3.min_x] = r0

					addr_stack @p, frame.inv
					addr_stack @a3, frame.abox
					a0 = mem64[a3 + Aabb3.min_y]
					a1 = mem64[p + abi0.MeshInvariants.bbox_min_y]
					r0 = f64_min(a0, a1)
					mem64[stack + frame.bpad + Aabb3.min_y] = r0

					addr_stack @p, frame.inv
					addr_stack @a3, frame.abox
					a0 = mem64[a3 + Aabb3.min_z]
					a1 = mem64[p + abi0.MeshInvariants.bbox_min_z]
					r0 = f64_min(a0, a1)
					mem64[stack + frame.bpad + Aabb3.min_z] = r0

					addr_stack @p, frame.inv
					addr_stack @a3, frame.abox
					a0 = mem64[a3 + Aabb3.max_x]
					a1 = mem64[p + abi0.MeshInvariants.bbox_max_x]
					r0 = f64_max(a0, a1)
					mem64[stack + frame.bpad + Aabb3.max_x] = r0

					addr_stack @p, frame.inv
					addr_stack @a3, frame.abox
					a0 = mem64[a3 + Aabb3.max_y]
					a1 = mem64[p + abi0.MeshInvariants.bbox_max_y]
					r0 = f64_max(a0, a1)
					mem64[stack + frame.bpad + Aabb3.max_y] = r0

					addr_stack @p, frame.inv
					addr_stack @a3, frame.abox
					a0 = mem64[a3 + Aabb3.max_z]
					a1 = mem64[p + abi0.MeshInvariants.bbox_max_z]
					r0 = f64_max(a0, a1)
					mem64[stack + frame.bpad + Aabb3.max_z] = r0

					// center = (cmin + cmax) * 0.5
					addr_stack @p, frame.bpad
					a0 = mem64[p + Aabb3.min_x]
					a1 = mem64[p + Aabb3.max_x]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.nf + NormFrame.cx] = r0

					a0 = mem64[p + Aabb3.min_y]
					a1 = mem64[p + Aabb3.max_y]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.nf + NormFrame.cy] = r0

					a0 = mem64[p + Aabb3.min_z]
					a1 = mem64[p + Aabb3.max_z]
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, fm.F64_HALF
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.nf + NormFrame.cz] = r0

					// scale = max(ex, ey, ez, 1e-12); inv_scale = 1.0 / scale
					a0 = mem64[p + Aabb3.max_x]
					a1 = mem64[p + Aabb3.min_x]
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.nf + NormFrame.scale] = r0

					a0 = mem64[p + Aabb3.max_y]
					a1 = mem64[p + Aabb3.min_y]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.nf + NormFrame.scale]
					r0 = f64_max(a0, a1)
					mem64[stack + frame.nf + NormFrame.scale] = r0

					a0 = mem64[p + Aabb3.max_z]
					a1 = mem64[p + Aabb3.min_z]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.nf + NormFrame.scale]
					r0 = f64_max(a0, a1)
					a0 := r0
					movi @a1, fm.F64_EPS
					r0 = f64_max(a0, a1)
					mem64[stack + frame.nf + NormFrame.scale] = r0

					a1 = r0
					movi @a0, fm.F64_ONE
					r0 = f64_div(a0, a1)
					mem64[stack + frame.nf + NormFrame.inv_scale] = r0

					// 3. Compute B's normalized AABB padded by PATCH_MARGIN (1e-4) into bpad
					addr_stack @p, frame.inv
					a0 = mem64[p + abi0.MeshInvariants.bbox_min_x]
					a1 = mem64[stack + frame.nf + NormFrame.cx]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.nf + NormFrame.inv_scale]
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, PATCH_MARGIN
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.bpad + Aabb3.min_x] = r0

					a0 = mem64[p + abi0.MeshInvariants.bbox_max_x]
					a1 = mem64[stack + frame.nf + NormFrame.cx]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.nf + NormFrame.inv_scale]
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, PATCH_MARGIN
					r0 = f64_add(a0, a1)
					mem64[stack + frame.bpad + Aabb3.max_x] = r0

					a0 = mem64[p + abi0.MeshInvariants.bbox_min_y]
					a1 = mem64[stack + frame.nf + NormFrame.cy]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.nf + NormFrame.inv_scale]
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, PATCH_MARGIN
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.bpad + Aabb3.min_y] = r0

					a0 = mem64[p + abi0.MeshInvariants.bbox_max_y]
					a1 = mem64[stack + frame.nf + NormFrame.cy]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.nf + NormFrame.inv_scale]
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, PATCH_MARGIN
					r0 = f64_add(a0, a1)
					mem64[stack + frame.bpad + Aabb3.max_y] = r0

					a0 = mem64[p + abi0.MeshInvariants.bbox_min_z]
					a1 = mem64[stack + frame.nf + NormFrame.cz]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.nf + NormFrame.inv_scale]
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, PATCH_MARGIN
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.bpad + Aabb3.min_z] = r0

					a0 = mem64[p + abi0.MeshInvariants.bbox_max_z]
					a1 = mem64[stack + frame.nf + NormFrame.cz]
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.nf + NormFrame.inv_scale]
					r0 = f64_mul(a0, a1)
					a0 := r0
					movi @a1, PATCH_MARGIN
					r0 = f64_add(a0, a1)
					mem64[stack + frame.bpad + Aabb3.max_z] = r0

					// 4. Size initial dynamic capacity = max(MIN_MAX_POLYS, (na + nb) * 16)
					t0 = mem32[ma + abi0.EditMesh.tri_count]
					t1 = mem32[mb + abi0.EditMesh.tri_count]
					t0 += t1
					t0 <<= 4
					movi @t1, MIN_MAX_POLYS
					if t0 <u t1 then
						t0 = t1
					end
					mem64[stack + frame.cap] = t0

					// Enable LocalPatch when A.tri_count >= LOCAL_MIN_TRIS (32)
					t0 = mem32[ma + abi0.EditMesh.tri_count]
					if t0 >=u LOCAL_MIN_TRIS then
						t1 = 1
					else
						t1 = 0
					end
					mem64[stack + frame.use_loc] = t1

					// 5. Execute with LocalPatch verification fallback & dynamic capacity growth!
					t0 = abi0.REGI_ERR_CAP
					mem64[stack + frame.res] = t0
					repeat
						a0 = ma
						a1 = mb
						a2 = mem64[stack + frame.cap]
						a2 <<= 16
						t0 = mem64[stack + frame.use_loc]
						t0 <<= 8
						a2 |= t0
						a2 |= op
						a3 = mout
						addr_stack @a4, frame.nf
						addr_stack @a5, frame.bpad
						invoke _csg_execute

						if r0 == 1 then
							// LocalPatch asked for full normalized BSP fallback
							t0 = 0
							mem64[stack + frame.use_loc] = t0
						else
							t0 = abi0.REGI_ERR_CAP
							if r0 == t0 then
								mem64[stack + frame.res] = r0
								t0 = mem64[stack + frame.cap]
								movi @t1, MAX_GROW_POLYS
								if t0 <u t1 then
									t0 <<= 1
									if t0 >u t1 then
										t0 = t1
									end
									mem64[stack + frame.cap] = t0
								else
									break
								end
							else
								if r0 == abi0.REGI_OK then
									// If LocalPatch was used, verify watertight invariants; fallback to full BSP if needed!
									t0 = mem64[stack + frame.use_loc]
									if t0 ~= 0 then
										t1 = mem32[mout + abi0.EditMesh.tri_count]
										if t1 >u 0 then
											a0 = mout
											addr_stack @a1, frame.inv
											invoke em.compute_invariants
											addr_stack @p, frame.inv
											t0 = mem32[p + abi0.MeshInvariants.watertight]
											if t0 == 1 then
												t0 = mem32[p + abi0.MeshInvariants.nm_edges]
												t1 = mem32[p + abi0.MeshInvariants.b_edges]
												t0 |= t1
												if t0 == 0 then
													t0 = abi0.REGI_OK
													mem64[stack + frame.res] = t0
													break
												end
											end
											// Non-watertight LocalPatch edge case -> free and retry with full normalized BSP!
											a0 = mout
											invoke em.free
											t0 = 0
											mem64[stack + frame.use_loc] = t0
										else
											t0 = abi0.REGI_OK
											mem64[stack + frame.res] = t0
											break
										end
									else
										t0 = abi0.REGI_OK
										mem64[stack + frame.res] = t0
										break
									end
								else
									mem64[stack + frame.res] = r0
									break
								end
							end
						end
					until ma == 0
					r0 = mem64[stack + frame.res]
				end
			end
		end
		ret
	end

// ---- Shared Half-Edge & Mesh Topology Helpers (used by bevel & shell) ----

// _he_tri_e(arg0=h) -> ret0=tri_idx (h/3), ret1=edge_slot (h%3)
align 4
_he_tri_e:
	do
		let h @ abi.arg0, r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = h
		movi @t1, 0x55555556
		t0 *= t1
		t0 >>= 32
		t1 = t0
		t1 <<= 1
		t1 += t0
		r1 = h
		r1 -= t1
		r0 = t0
		ret
	end

// _he_verts(arg0=*EditMesh mp, arg1=h) -> ret0=orig_v, ret1=dest_v
align 4
_he_verts:
	do
		let mp @ abi.arg0, h @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		a2 = mp
		a3 = h
		movi @t0, 0x55555556
		t0 *= a3
		t0 >>= 32
		t1 = t0
		t1 <<= 1
		t1 += t0
		a3 -= t1
		t0 <<= 2
		if a3 == 0 then
			t1 = mem64[a2 + abi0.EditMesh.tris_i0]
			r0 = mem32[t1 + t0]
			t1 = mem64[a2 + abi0.EditMesh.tris_i1]
			r1 = mem32[t1 + t0]
		else
			if a3 == 1 then
				t1 = mem64[a2 + abi0.EditMesh.tris_i1]
				r0 = mem32[t1 + t0]
				t1 = mem64[a2 + abi0.EditMesh.tris_i2]
				r1 = mem32[t1 + t0]
			else
				t1 = mem64[a2 + abi0.EditMesh.tris_i2]
				r0 = mem32[t1 + t0]
				t1 = mem64[a2 + abi0.EditMesh.tris_i0]
				r1 = mem32[t1 + t0]
			end
		end
		ret
	end

// _he_next(arg0=h) -> ret0=next half-edge in same triangle
align 4
_he_next:
	do
		let h @ abi.arg0, r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = h
		movi @t1, 0x55555556
		t0 *= t1
		t0 >>= 32
		t1 = t0
		t1 <<= 1
		t1 += t0
		t0 = h
		t0 -= t1
		if t0 == 2 then
			r0 := h
			r0 -= 2
		else
			r0 := h
			r0 += 1
		end
		ret
	end

// _he_prev(arg0=h) -> ret0=prev half-edge in same triangle
align 4
_he_prev:
	do
		let h @ abi.arg0, r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = h
		movi @t1, 0x55555556
		t0 *= t1
		t0 >>= 32
		t1 = t0
		t1 <<= 1
		t1 += t0
		t0 = h
		t0 -= t1
		if t0 == 0 then
			r0 := h
			r0 += 2
		else
			r0 := h
			r0 -= 1
		end
		ret
	end

// _build_mesh_topo(arg0=*EditMesh src, arg1=*TopoBuf tb)
// Computes per-triangle unit normals (fn_x, fn_y, fn_z) and O(F) hashed twin[3*F] table.
align 4
_build_mesh_topo:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], n_he: u64), align 16
			let mp @ abi.s0, tb @ abi.s1, i @ abi.s2, k @ abi.s3, fcnt @ abi.s4
			mp = a0
			tb = a1
			fcnt = mem32[mp + abi0.EditMesh.tri_count]
			t0 = fcnt
			t0 <<= 1
			t0 += fcnt
			mem64[stack + frame.n_he] = t0

			// 1. Compute unit face normals fn_x/fn_y/fn_z[0..F-1]
			i = 0
			while i <u fcnt do
				t1 = i
				t1 <<= 2
				a0 = mem64[mp + abi0.EditMesh.tris_i0]
				k = mem32[a0 + t1]
				k <<= 3
				addr_stack @a2, frame.v0
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a1 = mem64[a0 + k]
				mem64[a2 + fm.Vec3f64.x] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a1 = mem64[a0 + k]
				mem64[a2 + fm.Vec3f64.y] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a1 = mem64[a0 + k]
				mem64[a2 + fm.Vec3f64.z] = a1

				a0 = mem64[mp + abi0.EditMesh.tris_i1]
				k = mem32[a0 + t1]
				k <<= 3
				addr_stack @a2, frame.v1
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a1 = mem64[a0 + k]
				mem64[a2 + fm.Vec3f64.x] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a1 = mem64[a0 + k]
				mem64[a2 + fm.Vec3f64.y] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a1 = mem64[a0 + k]
				mem64[a2 + fm.Vec3f64.z] = a1

				a0 = mem64[mp + abi0.EditMesh.tris_i2]
				k = mem32[a0 + t1]
				k <<= 3
				addr_stack @a2, frame.v2
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a1 = mem64[a0 + k]
				mem64[a2 + fm.Vec3f64.x] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a1 = mem64[a0 + k]
				mem64[a2 + fm.Vec3f64.y] = a1
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a1 = mem64[a0 + k]
				mem64[a2 + fm.Vec3f64.z] = a1

				addr_stack @a0, frame.e1
				addr_stack @a1, frame.v1
				addr_stack @a2, frame.v0
				invoke fm.vec3_sub

				addr_stack @a0, frame.e2
				addr_stack @a1, frame.v2
				addr_stack @a2, frame.v0
				invoke fm.vec3_sub

				addr_stack @a0, frame.e1
				addr_stack @a1, frame.e2
				addr_stack @a2, frame.nrm
				invoke fm.vec3_cross

				addr_stack @a0, frame.nrm
				addr_stack @a1, frame.nrm
				invoke fm.vec3_norm

				k = i
				k <<= 3
				addr_stack @a2, frame.nrm
				a0 = mem64[tb + TopoBuf.fn_x]
				a1 = mem64[a2 + fm.Vec3f64.x]
				mem64[a0 + k] = a1
				a0 = mem64[tb + TopoBuf.fn_y]
				a1 = mem64[a2 + fm.Vec3f64.y]
				mem64[a0 + k] = a1
				a0 = mem64[tb + TopoBuf.fn_z]
				a1 = mem64[a2 + fm.Vec3f64.z]
				mem64[a0 + k] = a1

				i += 1
			end

			// 2. Init hash table keys = 0xFFFFFFFFFFFFFFFF and twin[0..3*F-1] = -1
			a0 = mem64[tb + TopoBuf.ht_key]
			a1 = 0xFF
			a2 = mem64[tb + TopoBuf.ht_mask]
			a2 += 1
			a2 <<= 3
			invoke mem.set

			a0 = mem64[tb + TopoBuf.twin]
			a1 = 0xFF
			a2 = mem64[stack + frame.n_he]
			a2 <<= 2
			invoke mem.set

			// 3. Insert all half-edges h = 0..3*F-1 with key = (u << 32) | v
			i = 0
			k = mem64[stack + frame.n_he]
			while i <u k do
				a0 = mp
				a1 = i
				invoke _he_verts
				// Save r1 (v) into a3 BEFORE writing a2 (a2 == r1 == rdx on sysv_x64!)
				a3 = r1
				a1 = r0
				// key = (u << 32) | v; slot = ((u * 73856093) ^ (v * 19349663)) & ht_mask
				a2 = a1
				a2 <<= 32
				a2 |= a3
				t0 = a1
				movi @t1, 73856093
				t0 *= t1
				movi @t1, 19349663
				a3 *= t1
				t0 ^= a3
				t1 = mem64[tb + TopoBuf.ht_mask]
				t0 &= t1
				a0 = mem64[tb + TopoBuf.ht_key]
				movi @a3, 0xFFFFFFFFFFFFFFFF
				repeat
					a1 = t0
					a1 <<= 3
					a1 = mem64[a0 + a1]
					if a1 == a3 then
						a1 = t0
						a1 <<= 3
						mem64[a0 + a1] = a2
						a0 = mem64[tb + TopoBuf.ht_val]
						a1 = t0
						a1 <<= 2
						mem32[a0 + a1] = i:32
						break
					end
					t0 += 1
					t0 &= t1
				until mp == 0
				i += 1
			end

			// 4. Lookup twin for every half-edge h = (u -> v) via reverse key (v << 32) | u
			i = 0
			k = mem64[stack + frame.n_he]
			while i <u k do
				a0 = mp
				a1 = i
				invoke _he_verts
				// Save r1 (v) into a3 and r0 (u) into a1 BEFORE writing a2!
				a3 = r1
				a1 = r0
				a2 = a3
				a2 <<= 32
				a2 |= a1
				t0 = a3
				movi @t1, 73856093
				t0 *= t1
				movi @t1, 19349663
				a1 *= t1
				t0 ^= a1
				t1 = mem64[tb + TopoBuf.ht_mask]
				t0 &= t1
				a0 = mem64[tb + TopoBuf.ht_key]
				movi @a3, 0xFFFFFFFFFFFFFFFF
				repeat
					a1 = t0
					a1 <<= 3
					a1 = mem64[a0 + a1]
					if a1 == a2 then
						a0 = mem64[tb + TopoBuf.ht_val]
						a1 = t0
						a1 <<= 2
						a0 = mem32[a0 + a1]
						a1 = mem64[tb + TopoBuf.twin]
						a2 = i
						a2 <<= 2
						mem32[a1 + a2] = a0:32
						break
					end
					if a1 == a3 then
						break
					end
					t0 += 1
					t0 &= t1
				until mp == 0
				i += 1
			end
		end
		ret
	end

// ---- Real Polyhedral Sharp-Edge Bevel Emitter ----
// _bevel_emit(arg0=*EditMesh src, arg1=*BevelWs ws, arg2=w_f64, arg3=*EditMesh dst) -> ret0=REGI_OK | err
align 4
_bevel_emit:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(sec_v: u32[64], n0: u8[24], n_s: u8[24], d_s: u8[24], t_s: u8[24], t_e: u8[24], bis: u8[24], delta: u8[24], pv: u8[24], pu: u8[24], w: u64, n_he: u64, h0: u64, v_src: u64, num_sh: u64, h_fsh: u64, all_cop: u64, closed: u64, h_cur: u64, h_st: u64, h_end: u64, h_nxt: u64, sec_cnt: u64, steps: u64, vid: u64, err: i64, pass_i: u64, va: u64, vb: u64, vc: u64, vd: u64), align 16
			let src @ abi.s0, ws @ abi.s1, dst @ abi.s2, h @ abi.s3, k @ abi.s4
			src = a0
			ws = a1
			mem64[stack + frame.w] = a2
			dst = a3

			t0 = 0
			mem64[stack + frame.err] = t0
			t0 = mem32[src + abi0.EditMesh.tri_count]
			t1 = t0
			t0 <<= 1
			t0 += t1
			mem64[stack + frame.n_he] = t0

			a0 = dst
			a1 = mem32[ws + BevelWs.out_vcap]
			a2 = mem32[ws + BevelWs.out_tcap]
			invoke em.init
			if r0 ~= 0 then
				mem64[stack + frame.err] = r0
			else
				t0 = mem32[src + abi0.EditMesh.mat_rgba]
				mem32[dst + abi0.EditMesh.mat_rgba] = t0:32
				t0 = mem32[src + abi0.EditMesh.mat_mr]
				mem32[dst + abi0.EditMesh.mat_mr] = t0:32

				// Init he_out_v[0..n_he-1] = 0xFFFFFFFF and flat_flag[0..out_vcap-1] = 0
				a0 = mem64[ws + BevelWs.he_out_v]
				a1 = 0xFF
				a2 = mem64[stack + frame.n_he]
				a2 <<= 2
				invoke mem.set

				a0 = mem64[ws + BevelWs.flat_flag]
				a1 = mem32[ws + BevelWs.out_vcap]
				invoke mem.zero

				// 1. Walk every vertex umbrella (via unvisited half-edge h0)
				t0 = 0
				mem64[stack + frame.h0] = t0
				t1 = mem64[stack + frame.n_he]
				while t0 <u t1 do
					a0 = mem64[ws + BevelWs.he_out_v]
					a1 = t0
					a1 <<= 2
					a2 = mem32[a0 + a1]
					movi @a3, 0xFFFFFFFF
					if a2 == a3 then
						// Unvisited umbrella starting at h0
						a0 = src
						a1 = t0
						invoke _he_verts
						mem64[stack + frame.v_src] = r0

						// Load reference face normal n0 = fn[tri(h0)]
						a0 = mem64[stack + frame.h0]
						invoke _he_tri_e
						k = r0
						k <<= 3
						addr_stack @a2, frame.n0
						a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_x]
						a1 = mem64[a0 + k]
						mem64[a2 + fm.Vec3f64.x] = a1
						a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_y]
						a1 = mem64[a0 + k]
						mem64[a2 + fm.Vec3f64.y] = a1
						a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_z]
						a1 = mem64[a0 + k]
						mem64[a2 + fm.Vec3f64.z] = a1

						// Pass A: scan umbrella CCW to count sharp edges, find first sharp edge, check coplanarity
						t0 = 0
						mem64[stack + frame.num_sh] = t0
						mem64[stack + frame.steps] = t0
						movi @t0, 0xFFFFFFFF
						mem64[stack + frame.h_fsh] = t0
						t0 = 1
						mem64[stack + frame.all_cop] = t0
						mem64[stack + frame.closed] = t0
						h = mem64[stack + frame.h0]

						repeat
							a0 = mem64[ws + BevelWs.is_sharp]
							t0 = mem8[a0 + h]
							if t0 ~= 0 then
								t1 = mem64[stack + frame.num_sh]
								if t1 == 0 then
									mem64[stack + frame.h_fsh] = h
								end
								t1 += 1
								mem64[stack + frame.num_sh] = t1
							end

							// Check coplanarity dot(fn[tri(h)], n0) >= 0.999
							t0 = mem64[stack + frame.all_cop]
							if t0 ~= 0 then
								a0 = h
								invoke _he_tri_e
								k = r0
								k <<= 3
								addr_stack @a2, frame.n_s
								a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_x]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.x] = a1
								a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_y]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.y] = a1
								a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_z]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.z] = a1
								addr_stack @a0, frame.n_s
								addr_stack @a1, frame.n0
								invoke fm.vec3_dot
								a0 := r0
								movi @a1, F64_0_999
								r0 = f64_cmp_lt(a0, a1)
								if r0 ~= 0 then
									t0 = 0
									mem64[stack + frame.all_cop] = t0
								end
							end

							// Advance CCW: h = twin[prev(h)]
							a0 = h
							invoke _he_prev
							k = r0
							k <<= 2
							a0 = mem64[ws + BevelWs.tb + TopoBuf.twin]
							h = mem32[a0 + k]
							movi @t0, 0xFFFFFFFF
							if h == t0 then
								t0 = 0
								mem64[stack + frame.closed] = t0
								break
							end
							t0 = mem64[stack + frame.steps]
							t0 += 1
							mem64[stack + frame.steps] = t0
							if t0 >=u 256 then
								t0 = 0
								mem64[stack + frame.closed] = t0
								break
							end
							t1 = mem64[stack + frame.h0]
						until h == t1

						// Load original vertex position pv = pos[v_src]
						k = mem64[stack + frame.v_src]
						k <<= 3
						addr_stack @a2, frame.pv
						a0 = mem64[src + abi0.EditMesh.verts_x]
						a1 = mem64[a0 + k]
						mem64[a2 + fm.Vec3f64.x] = a1
						a0 = mem64[src + abi0.EditMesh.verts_y]
						a1 = mem64[a0 + k]
						mem64[a2 + fm.Vec3f64.y] = a1
						a0 = mem64[src + abi0.EditMesh.verts_z]
						a1 = mem64[a0 + k]
						mem64[a2 + fm.Vec3f64.z] = a1

						// Case 1: num_sh < 2 or open umbrella -> emit single untouched vertex
						t0 = mem64[stack + frame.num_sh]
						t1 = mem64[stack + frame.closed]
						a0 = 0
						if t0 >=u 2 then
							if t1 ~= 0 then
								a0 = 1
							end
						end
						if a0 == 0 then
							addr_stack @k, frame.pv
							a0 = dst
							a1 = mem64[k + fm.Vec3f64.x]
							a2 = mem64[k + fm.Vec3f64.y]
							a3 = mem64[k + fm.Vec3f64.z]
							invoke em.add_vertex
							if r0 <s 0 then
								mem64[stack + frame.err] = r0
								break
							end
							mem64[stack + frame.vid] = r0

							// Mark flat_flag[vid] = 1 if num_sh == 0 && all_cop == 1 && closed == 1
							t0 = mem64[stack + frame.num_sh]
							if t0 == 0 then
								t0 = mem64[stack + frame.all_cop]
								t1 = mem64[stack + frame.closed]
								t0 &= t1
								if t0 ~= 0 then
									a0 = mem64[ws + BevelWs.flat_flag]
									a1 = mem64[stack + frame.vid]
									t0 = 1
									mem8[a0 + a1] = t0
								end
							end

							// Assign he_out_v[h] = vid around umbrella
							h = mem64[stack + frame.h0]
							t0 = 0
							mem64[stack + frame.steps] = t0
							repeat
								a0 = mem64[ws + BevelWs.he_out_v]
								a1 = h
								a1 <<= 2
								a2 = mem64[stack + frame.vid]
								mem32[a0 + a1] = a2:32
								a0 = h
								invoke _he_prev
								k = r0
								k <<= 2
								a0 = mem64[ws + BevelWs.tb + TopoBuf.twin]
								h = mem32[a0 + k]
								movi @t0, 0xFFFFFFFF
								if h == t0 then
									break
								end
								t0 = mem64[stack + frame.steps]
								t0 += 1
								mem64[stack + frame.steps] = t0
								if t0 >=u 256 then
									break
								end
								t1 = mem64[stack + frame.h0]
							until h == t1
						else
							// Case 2: num_sh >= 2 & closed -> split umbrella into sharp-bounded smooth sectors!
							t0 = mem64[stack + frame.h_fsh]
							mem64[stack + frame.h_cur] = t0
							t0 = 0
							mem64[stack + frame.sec_cnt] = t0

							repeat
								h = mem64[stack + frame.h_cur]
								mem64[stack + frame.h_st] = h
								// Walk CCW inside sector until prev(h) is sharp
								t0 = 0
								mem64[stack + frame.steps] = t0
								repeat
									a0 = h
									invoke _he_prev
									k = r0
									mem64[stack + frame.h_end] = k
									a0 = mem64[ws + BevelWs.is_sharp]
									t1 = mem8[a0 + k]
									if t1 ~= 0 then
										break
									end
									k <<= 2
									a0 = mem64[ws + BevelWs.tb + TopoBuf.twin]
									h = mem32[a0 + k]
									t0 = mem64[stack + frame.steps]
									t0 += 1
									mem64[stack + frame.steps] = t0
								until t0 >=u 256

								// Next sector starts at twin[h_end]
								k = mem64[stack + frame.h_end]
								k <<= 2
								a0 = mem64[ws + BevelWs.tb + TopoBuf.twin]
								t0 = mem32[a0 + k]
								mem64[stack + frame.h_nxt] = t0

								// Compute t_s = fn[tri(h_st)] x normalize(pos[dest(h_st)] - pos[v])
								a0 = src
								a1 = mem64[stack + frame.h_st]
								invoke _he_verts
								k = r1
								k <<= 3
								addr_stack @a2, frame.pu
								a0 = mem64[src + abi0.EditMesh.verts_x]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.x] = a1
								a0 = mem64[src + abi0.EditMesh.verts_y]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.y] = a1
								a0 = mem64[src + abi0.EditMesh.verts_z]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.z] = a1

								addr_stack @a0, frame.d_s
								addr_stack @a1, frame.pu
								addr_stack @a2, frame.pv
								invoke fm.vec3_sub
								addr_stack @a0, frame.d_s
								addr_stack @a1, frame.d_s
								invoke fm.vec3_norm

								a0 = mem64[stack + frame.h_st]
								invoke _he_tri_e
								k = r0
								k <<= 3
								addr_stack @a2, frame.n_s
								a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_x]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.x] = a1
								a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_y]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.y] = a1
								a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_z]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.z] = a1

								addr_stack @a0, frame.n_s
								addr_stack @a1, frame.d_s
								addr_stack @a2, frame.t_s
								invoke fm.vec3_cross
								addr_stack @a0, frame.t_s
								addr_stack @a1, frame.t_s
								invoke fm.vec3_norm

								// Compute t_e = normalize(pos[orig(h_end)] - pos[v]) x fn[tri(h_end)]
								a0 = src
								a1 = mem64[stack + frame.h_end]
								invoke _he_verts
								k = r0
								k <<= 3
								addr_stack @a2, frame.pu
								a0 = mem64[src + abi0.EditMesh.verts_x]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.x] = a1
								a0 = mem64[src + abi0.EditMesh.verts_y]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.y] = a1
								a0 = mem64[src + abi0.EditMesh.verts_z]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.z] = a1

								addr_stack @a0, frame.d_s
								addr_stack @a1, frame.pu
								addr_stack @a2, frame.pv
								invoke fm.vec3_sub
								addr_stack @a0, frame.d_s
								addr_stack @a1, frame.d_s
								invoke fm.vec3_norm

								a0 = mem64[stack + frame.h_end]
								invoke _he_tri_e
								k = r0
								k <<= 3
								addr_stack @a2, frame.n_s
								a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_x]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.x] = a1
								a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_y]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.y] = a1
								a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_z]
								a1 = mem64[a0 + k]
								mem64[a2 + fm.Vec3f64.z] = a1

								addr_stack @a0, frame.d_s
								addr_stack @a1, frame.n_s
								addr_stack @a2, frame.t_e
								invoke fm.vec3_cross
								addr_stack @a0, frame.t_e
								addr_stack @a1, frame.t_e
								invoke fm.vec3_norm

								// Exact miter shift: delta = (w / max(1 + dot(t_s, t_e), 0.25)) * (t_s + t_e)
								addr_stack @a0, frame.bis
								addr_stack @a1, frame.t_s
								addr_stack @a2, frame.t_e
								invoke fm.vec3_add

								addr_stack @a0, frame.t_s
								addr_stack @a1, frame.t_e
								invoke fm.vec3_dot
								a0 := r0
								movi @a1, fm.F64_ONE
								r0 = f64_add(a0, a1)
								a0 := r0
								movi @a1, F64_0_25
								r0 = f64_max(a0, a1)
								a1 = r0
								a0 = mem64[stack + frame.w]
								r0 = f64_div(a0, a1)
								a2 = r0
								addr_stack @a0, frame.delta
								addr_stack @a1, frame.bis
								invoke fm.vec3_scale

								// Clamp |delta| <= 2.5 * w
								addr_stack @a0, frame.delta
								addr_stack @a1, frame.delta
								invoke fm.vec3_dot
								a0 := r0
								r0 = f64_sqrt(a0)
								k = r0                      // dlen
								a0 = mem64[stack + frame.w]
								movi @a1, F64_2_5
								r0 = f64_mul(a0, a1)
								mem64[stack + frame.va] = r0 // max_d
								a1 = r0
								a0 = k
								r0 = f64_cmp_lt(a1, a0)
								if r0 ~= 0 then
									a0 = mem64[stack + frame.va]
									a1 = k
									r0 = f64_div(a0, a1)
									a2 = r0
									addr_stack @a0, frame.delta
									addr_stack @a1, frame.delta
									invoke fm.vec3_scale
								end

								// p_out = pv + delta
								addr_stack @a0, frame.pu
								addr_stack @a1, frame.pv
								addr_stack @a2, frame.delta
								invoke fm.vec3_add

								addr_stack @k, frame.pu
								a0 = dst
								a1 = mem64[k + fm.Vec3f64.x]
								a2 = mem64[k + fm.Vec3f64.y]
								a3 = mem64[k + fm.Vec3f64.z]
								invoke em.add_vertex
								if r0 <s 0 then
									mem64[stack + frame.err] = r0
									break
								end
								mem64[stack + frame.vid] = r0

								// Assign he_out_v[h_walk] = vid for all half-edges in [h_st .. h_end's tri]
								k = mem64[stack + frame.h_st]
								t0 = 0
								mem64[stack + frame.steps] = t0
								repeat
									a0 = mem64[ws + BevelWs.he_out_v]
									a1 = k
									a1 <<= 2
									a2 = mem64[stack + frame.vid]
									mem32[a0 + a1] = a2:32
									a0 = k
									invoke _he_prev
									t1 = mem64[stack + frame.h_end]
									if r0 == t1 then
										break
									end
									a1 = r0
									a1 <<= 2
									a0 = mem64[ws + BevelWs.tb + TopoBuf.twin]
									k = mem32[a0 + a1]
									t0 = mem64[stack + frame.steps]
									t0 += 1
									mem64[stack + frame.steps] = t0
								until t0 >=u 256

								// Record vid in sec_v[sec_cnt++]
								t0 = mem64[stack + frame.sec_cnt]
								if t0 <u 64 then
									a0 = t0
									a0 <<= 2
									addr_stack @a1, frame.sec_v
									a2 = mem64[stack + frame.vid]
									mem32[a1 + a0] = a2:32
									t0 += 1
									mem64[stack + frame.sec_cnt] = t0
								end

								t0 = mem64[stack + frame.h_nxt]
								mem64[stack + frame.h_cur] = t0
								t1 = mem64[stack + frame.h_fsh]
							until t0 == t1

							t0 = mem64[stack + frame.err]
							if t0 ~= 0 then
								break
							end

							// Emit corner fan triangles (sec_v[0], sec_v[k], sec_v[k+1]) for sec_cnt >= 3!
							t0 = mem64[stack + frame.sec_cnt]
							if t0 >=u 3 then
								k = 1
								t1 = t0
								t1 -= 1
								while k <u t1 do
									addr_stack @a0, frame.sec_v
									a1 = mem32[a0]
									a2 = k
									a2 <<= 2
									a3 = mem32[a0 + a2]
									a2 += 4
									a4 = mem32[a0 + a2]
									a0 = dst
									a2 = a3
									a3 = a4
									a4 = abi0.FaceTag.BEVEL
									invoke em.add_triangle
									if r0 <s 0 then
										mem64[stack + frame.err] = r0
										break
									end
									k += 1
									t1 = mem64[stack + frame.sec_cnt]
									t1 -= 1
								end
								t0 = mem64[stack + frame.err]
								if t0 ~= 0 then
									break
								end
							end
						end
					end

					t0 = mem64[stack + frame.h0]
					t0 += 1
					mem64[stack + frame.h0] = t0
					t1 = mem64[stack + frame.n_he]
				end

				// 2. Emit all original face triangles using their inset sector vertices
				t0 = mem64[stack + frame.err]
				if t0 == 0 then
					h = 0
					k = mem32[src + abi0.EditMesh.tri_count]
					while h <u k do
						a0 = h
						a0 <<= 1
						a0 += h                         // 3 * t
						a0 <<= 2                        // * 4 bytes
						a4 = mem64[ws + BevelWs.he_out_v]
						a1 = mem32[a4 + a0]
						a0 += 4
						a2 = mem32[a4 + a0]
						a0 += 4
						a3 = mem32[a4 + a0]
						a4 = mem64[src + abi0.EditMesh.tri_tags]
						t0 = h
						t0 <<= 1
						a4 = mem16[a4 + t0]
						a0 = dst
						invoke em.add_triangle
						if r0 <s 0 then
							mem64[stack + frame.err] = r0
							break
						end
						h += 1
					end
				end

				// 3. Relax flat-interior planar vertices (3 Laplacian passes in-plane; prevents BSP sliver folds)
				t0 = mem64[stack + frame.err]
				if t0 == 0 then
					t0 = 0
					mem64[stack + frame.pass_i] = t0
					while t0 <u 3 do
						a0 = mem64[ws + BevelWs.relax_x]
						a1 = mem32[dst + abi0.EditMesh.vert_count]
						a1 <<= 3
						invoke mem.zero
						a0 = mem64[ws + BevelWs.relax_y]
						a1 = mem32[dst + abi0.EditMesh.vert_count]
						a1 <<= 3
						invoke mem.zero
						a0 = mem64[ws + BevelWs.relax_z]
						a1 = mem32[dst + abi0.EditMesh.vert_count]
						a1 <<= 3
						invoke mem.zero
						a0 = mem64[ws + BevelWs.relax_cnt]
						a1 = mem32[dst + abi0.EditMesh.vert_count]
						a1 <<= 2
						invoke mem.zero

						// Accumulate neighbor positions over original face triangles 0..F-1
						h = 0
						k = mem32[src + abi0.EditMesh.tri_count]
						while h <u k do
							t1 = h
							t1 <<= 1
							t1 += h
							t1 <<= 2
							a4 = mem64[ws + BevelWs.he_out_v]
							a0 = mem32[a4 + t1]
							mem64[stack + frame.va] = a0
							t1 += 4
							a0 = mem32[a4 + t1]
							mem64[stack + frame.vb] = a0
							t1 += 4
							a0 = mem32[a4 + t1]
							mem64[stack + frame.vc] = a0

							// Check all 3 cyclic pairs (va<-vb, vb<-vc, vc<-va and reverse via edges)
							// For each corner of triangle (va, vb, vc), if flat_flag[corner]==1 add the other 2 verts
							a4 = mem64[ws + BevelWs.flat_flag]
							a0 = mem64[stack + frame.va]
							t0 = mem8[a4 + a0]
							if t0 ~= 0 then
								a2 = mem64[stack + frame.va]
								a2 <<= 3
								a3 = mem64[stack + frame.vb]
								a3 <<= 3
								a4 = mem64[stack + frame.vc]
								a4 <<= 3
								// X
								a0 = mem64[dst + abi0.EditMesh.verts_x]
								a1 = mem64[a0 + a4]
								a0 = mem64[a0 + a3]
								r0 = f64_add(a0, a1)
								a0 := r0
								a2 = mem64[stack + frame.va]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_x]
								a1 = mem64[a3 + a2]
								r0 = f64_add(a0, a1)
								a2 = mem64[stack + frame.va]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_x]
								mem64[a3 + a2] = r0
								// Y
								a3 = mem64[stack + frame.vb]
								a3 <<= 3
								a4 = mem64[stack + frame.vc]
								a4 <<= 3
								a0 = mem64[dst + abi0.EditMesh.verts_y]
								a1 = mem64[a0 + a4]
								a0 = mem64[a0 + a3]
								r0 = f64_add(a0, a1)
								a0 := r0
								a2 = mem64[stack + frame.va]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_y]
								a1 = mem64[a3 + a2]
								r0 = f64_add(a0, a1)
								a2 = mem64[stack + frame.va]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_y]
								mem64[a3 + a2] = r0
								// Z
								a3 = mem64[stack + frame.vb]
								a3 <<= 3
								a4 = mem64[stack + frame.vc]
								a4 <<= 3
								a0 = mem64[dst + abi0.EditMesh.verts_z]
								a1 = mem64[a0 + a4]
								a0 = mem64[a0 + a3]
								r0 = f64_add(a0, a1)
								a0 := r0
								a2 = mem64[stack + frame.va]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_z]
								a1 = mem64[a3 + a2]
								r0 = f64_add(a0, a1)
								a2 = mem64[stack + frame.va]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_z]
								mem64[a3 + a2] = r0
								// cnt += 2
								a2 = mem64[stack + frame.va]
								a2 <<= 2
								a3 = mem64[ws + BevelWs.relax_cnt]
								t0 = mem32[a3 + a2]
								t0 += 2
								mem32[a3 + a2] = t0:32
							end

							a4 = mem64[ws + BevelWs.flat_flag]
							a0 = mem64[stack + frame.vb]
							t0 = mem8[a4 + a0]
							if t0 ~= 0 then
								a3 = mem64[stack + frame.vc]
								a3 <<= 3
								a4 = mem64[stack + frame.va]
								a4 <<= 3
								a0 = mem64[dst + abi0.EditMesh.verts_x]
								a1 = mem64[a0 + a4]
								a0 = mem64[a0 + a3]
								r0 = f64_add(a0, a1)
								a0 := r0
								a2 = mem64[stack + frame.vb]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_x]
								a1 = mem64[a3 + a2]
								r0 = f64_add(a0, a1)
								a2 = mem64[stack + frame.vb]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_x]
								mem64[a3 + a2] = r0

								a3 = mem64[stack + frame.vc]
								a3 <<= 3
								a4 = mem64[stack + frame.va]
								a4 <<= 3
								a0 = mem64[dst + abi0.EditMesh.verts_y]
								a1 = mem64[a0 + a4]
								a0 = mem64[a0 + a3]
								r0 = f64_add(a0, a1)
								a0 := r0
								a2 = mem64[stack + frame.vb]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_y]
								a1 = mem64[a3 + a2]
								r0 = f64_add(a0, a1)
								a2 = mem64[stack + frame.vb]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_y]
								mem64[a3 + a2] = r0

								a3 = mem64[stack + frame.vc]
								a3 <<= 3
								a4 = mem64[stack + frame.va]
								a4 <<= 3
								a0 = mem64[dst + abi0.EditMesh.verts_z]
								a1 = mem64[a0 + a4]
								a0 = mem64[a0 + a3]
								r0 = f64_add(a0, a1)
								a0 := r0
								a2 = mem64[stack + frame.vb]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_z]
								a1 = mem64[a3 + a2]
								r0 = f64_add(a0, a1)
								a2 = mem64[stack + frame.vb]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_z]
								mem64[a3 + a2] = r0

								a2 = mem64[stack + frame.vb]
								a2 <<= 2
								a3 = mem64[ws + BevelWs.relax_cnt]
								t0 = mem32[a3 + a2]
								t0 += 2
								mem32[a3 + a2] = t0:32
							end

							a4 = mem64[ws + BevelWs.flat_flag]
							a0 = mem64[stack + frame.vc]
							t0 = mem8[a4 + a0]
							if t0 ~= 0 then
								a3 = mem64[stack + frame.va]
								a3 <<= 3
								a4 = mem64[stack + frame.vb]
								a4 <<= 3
								a0 = mem64[dst + abi0.EditMesh.verts_x]
								a1 = mem64[a0 + a4]
								a0 = mem64[a0 + a3]
								r0 = f64_add(a0, a1)
								a0 := r0
								a2 = mem64[stack + frame.vc]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_x]
								a1 = mem64[a3 + a2]
								r0 = f64_add(a0, a1)
								a2 = mem64[stack + frame.vc]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_x]
								mem64[a3 + a2] = r0

								a3 = mem64[stack + frame.va]
								a3 <<= 3
								a4 = mem64[stack + frame.vb]
								a4 <<= 3
								a0 = mem64[dst + abi0.EditMesh.verts_y]
								a1 = mem64[a0 + a4]
								a0 = mem64[a0 + a3]
								r0 = f64_add(a0, a1)
								a0 := r0
								a2 = mem64[stack + frame.vc]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_y]
								a1 = mem64[a3 + a2]
								r0 = f64_add(a0, a1)
								a2 = mem64[stack + frame.vc]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_y]
								mem64[a3 + a2] = r0

								a3 = mem64[stack + frame.va]
								a3 <<= 3
								a4 = mem64[stack + frame.vb]
								a4 <<= 3
								a0 = mem64[dst + abi0.EditMesh.verts_z]
								a1 = mem64[a0 + a4]
								a0 = mem64[a0 + a3]
								r0 = f64_add(a0, a1)
								a0 := r0
								a2 = mem64[stack + frame.vc]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_z]
								a1 = mem64[a3 + a2]
								r0 = f64_add(a0, a1)
								a2 = mem64[stack + frame.vc]
								a2 <<= 3
								a3 = mem64[ws + BevelWs.relax_z]
								mem64[a3 + a2] = r0

								a2 = mem64[stack + frame.vc]
								a2 <<= 2
								a3 = mem64[ws + BevelWs.relax_cnt]
								t0 = mem32[a3 + a2]
								t0 += 2
								mem32[a3 + a2] = t0:32
							end

							h += 1
						end

						// Update flat-interior vertices to neighbor centroid
						h = 0
						k = mem32[dst + abi0.EditMesh.vert_count]
						while h <u k do
							a4 = mem64[ws + BevelWs.flat_flag]
							t0 = mem8[a4 + h]
							if t0 ~= 0 then
								a2 = h
								a2 <<= 2
								a3 = mem64[ws + BevelWs.relax_cnt]
								a0 = mem32[a3 + a2]
								if a0 >u 0 then
									r0 = i64_to_f64(a0)
									mem64[stack + frame.vd] = r0
									a2 = h
									a2 <<= 3
									a3 = mem64[ws + BevelWs.relax_x]
									a0 = mem64[a3 + a2]
									a1 = mem64[stack + frame.vd]
									r0 = f64_div(a0, a1)
									a2 = h
									a2 <<= 3
									a3 = mem64[dst + abi0.EditMesh.verts_x]
									mem64[a3 + a2] = r0

									a3 = mem64[ws + BevelWs.relax_y]
									a0 = mem64[a3 + a2]
									a1 = mem64[stack + frame.vd]
									r0 = f64_div(a0, a1)
									a2 = h
									a2 <<= 3
									a3 = mem64[dst + abi0.EditMesh.verts_y]
									mem64[a3 + a2] = r0

									a3 = mem64[ws + BevelWs.relax_z]
									a0 = mem64[a3 + a2]
									a1 = mem64[stack + frame.vd]
									r0 = f64_div(a0, a1)
									a2 = h
									a2 <<= 3
									a3 = mem64[dst + abi0.EditMesh.verts_z]
									mem64[a3 + a2] = r0
								end
							end
							h += 1
						end

						t0 = mem64[stack + frame.pass_i]
						t0 += 1
						mem64[stack + frame.pass_i] = t0
					end
				end

				// 3b. Verify every inset original-face triangle preserves positive outward orientation & non-zero area
				// (catches acute/equilateral corner folds so bevel's 0.5*w retry loop shrinks w cleanly)
				t0 = mem64[stack + frame.err]
				if t0 == 0 then
					h = 0
					k = mem32[src + abi0.EditMesh.tri_count]
					while h <u k do
						t1 = h
						t1 <<= 1
						t1 += h
						t1 <<= 2
						a4 = mem64[ws + BevelWs.he_out_v]
						a0 = mem32[a4 + t1]
						mem64[stack + frame.va] = a0
						t1 += 4
						a0 = mem32[a4 + t1]
						mem64[stack + frame.vb] = a0
						t1 += 4
						a0 = mem32[a4 + t1]
						mem64[stack + frame.vc] = a0

						// Load p0 -> frame.pv, p1 -> frame.pu, p2 -> frame.bis
						a2 = mem64[stack + frame.va]
						a2 <<= 3
						addr_stack @a3, frame.pv
						a0 = mem64[dst + abi0.EditMesh.verts_x]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.x] = a1
						a0 = mem64[dst + abi0.EditMesh.verts_y]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.y] = a1
						a0 = mem64[dst + abi0.EditMesh.verts_z]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.z] = a1

						a2 = mem64[stack + frame.vb]
						a2 <<= 3
						addr_stack @a3, frame.pu
						a0 = mem64[dst + abi0.EditMesh.verts_x]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.x] = a1
						a0 = mem64[dst + abi0.EditMesh.verts_y]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.y] = a1
						a0 = mem64[dst + abi0.EditMesh.verts_z]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.z] = a1

						a2 = mem64[stack + frame.vc]
						a2 <<= 3
						addr_stack @a3, frame.bis
						a0 = mem64[dst + abi0.EditMesh.verts_x]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.x] = a1
						a0 = mem64[dst + abi0.EditMesh.verts_y]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.y] = a1
						a0 = mem64[dst + abi0.EditMesh.verts_z]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.z] = a1

						// new_n = cross(p1 - p0, p2 - p0) -> frame.delta
						addr_stack @a0, frame.t_s
						addr_stack @a1, frame.pu
						addr_stack @a2, frame.pv
						invoke fm.vec3_sub

						addr_stack @a0, frame.t_e
						addr_stack @a1, frame.bis
						addr_stack @a2, frame.pv
						invoke fm.vec3_sub

						addr_stack @a0, frame.t_s
						addr_stack @a1, frame.t_e
						addr_stack @a2, frame.delta
						invoke fm.vec3_cross

						// Load orig_face_n = fn[h] (unit normal) -> frame.n0
						a2 = h
						a2 <<= 3
						addr_stack @a3, frame.n0
						a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_x]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.x] = a1
						a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_y]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.y] = a1
						a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_z]
						a1 = mem64[a0 + a2]
						mem64[a3 + fm.Vec3f64.z] = a1

						// Require dot(new_n, orig_face_n) > 1e-18 AND area2 = dot(new_n, new_n) > 1e-24
						addr_stack @a0, frame.delta
						addr_stack @a1, frame.n0
						invoke fm.vec3_dot
						a0 := r0
						movi @a1, F64_1E_18
						r0 = f64_cmp_lt(a1, a0)
						if r0 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.err] = t0
							break
						end

						addr_stack @a0, frame.delta
						addr_stack @a1, frame.delta
						invoke fm.vec3_dot
						a0 := r0
						movi @a1, F64_1E_24
						r0 = f64_cmp_lt(a1, a0)
						if r0 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.err] = t0
							break
						end

						h += 1
					end
				end

				// 3c. Verify every sharp half-edge preserves its original edge direction (catches 180-deg
				// uniform corner-triangle inversion where cross(e1,e2) stays positive while edges reverse!)
				t0 = mem64[stack + frame.err]
				if t0 == 0 then
					h = 0
					k = mem64[stack + frame.n_he]
					while h <u k do
						a0 = mem64[ws + BevelWs.is_sharp]
						t0 = mem8[a0 + h]
						if t0 ~= 0 then
							a0 = src
							a1 = h
							invoke _he_verts
							mem64[stack + frame.va] = r0
							mem64[stack + frame.vb] = r1

							// orig_e = src.pos[vb] - src.pos[va] -> frame.t_s
							a2 = mem64[stack + frame.va]
							a2 <<= 3
							addr_stack @a3, frame.pv
							a0 = mem64[src + abi0.EditMesh.verts_x]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.x] = a1
							a0 = mem64[src + abi0.EditMesh.verts_y]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.y] = a1
							a0 = mem64[src + abi0.EditMesh.verts_z]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.z] = a1

							a2 = mem64[stack + frame.vb]
							a2 <<= 3
							addr_stack @a3, frame.pu
							a0 = mem64[src + abi0.EditMesh.verts_x]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.x] = a1
							a0 = mem64[src + abi0.EditMesh.verts_y]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.y] = a1
							a0 = mem64[src + abi0.EditMesh.verts_z]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.z] = a1

							addr_stack @a0, frame.t_s
							addr_stack @a1, frame.pu
							addr_stack @a2, frame.pv
							invoke fm.vec3_sub

							// new_e = dst.pos[he_out_v[next(h)]] - dst.pos[he_out_v[h]] -> frame.t_e
							a1 = h
							a1 <<= 2
							a4 = mem64[ws + BevelWs.he_out_v]
							a0 = mem32[a4 + a1]
							mem64[stack + frame.vc] = a0
							a0 = h
							invoke _he_next
							a1 = r0
							a1 <<= 2
							a4 = mem64[ws + BevelWs.he_out_v]
							a0 = mem32[a4 + a1]
							mem64[stack + frame.vd] = a0

							a2 = mem64[stack + frame.vc]
							a2 <<= 3
							addr_stack @a3, frame.pv
							a0 = mem64[dst + abi0.EditMesh.verts_x]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.x] = a1
							a0 = mem64[dst + abi0.EditMesh.verts_y]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.y] = a1
							a0 = mem64[dst + abi0.EditMesh.verts_z]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.z] = a1

							a2 = mem64[stack + frame.vd]
							a2 <<= 3
							addr_stack @a3, frame.pu
							a0 = mem64[dst + abi0.EditMesh.verts_x]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.x] = a1
							a0 = mem64[dst + abi0.EditMesh.verts_y]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.y] = a1
							a0 = mem64[dst + abi0.EditMesh.verts_z]
							a1 = mem64[a0 + a2]
							mem64[a3 + fm.Vec3f64.z] = a1

							addr_stack @a0, frame.t_e
							addr_stack @a1, frame.pu
							addr_stack @a2, frame.pv
							invoke fm.vec3_sub

							addr_stack @a0, frame.t_e
							addr_stack @a1, frame.t_s
							invoke fm.vec3_dot
							a0 := r0
							movi @a1, F64_1E_18
							r0 = f64_cmp_lt(a1, a0)
							if r0 == 0 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.err] = t0
								break
							end
						end
						h += 1
					end
				end

				// 4. Emit watertight 2-triangle bevel quads for every sharp edge pair (h < twin[h])
				t0 = mem64[stack + frame.err]
				if t0 == 0 then
					h = 0
					k = mem64[stack + frame.n_he]
					while h <u k do
						a0 = mem64[ws + BevelWs.is_sharp]
						t0 = mem8[a0 + h]
						if t0 ~= 0 then
							a1 = h
							a1 <<= 2
							a0 = mem64[ws + BevelWs.tb + TopoBuf.twin]
							t1 = mem32[a0 + a1]
							movi @a2, 0xFFFFFFFF
							if t1 ~= a2 then
								if h <u t1 then
									mem64[stack + frame.h_nxt] = t1
									a4 = mem64[ws + BevelWs.he_out_v]
									a0 = mem32[a4 + a1]
									mem64[stack + frame.va] = a0
									a0 = h
									invoke _he_next
									a1 = r0
									a1 <<= 2
									a4 = mem64[ws + BevelWs.he_out_v]
									a0 = mem32[a4 + a1]
									mem64[stack + frame.vb] = a0

									t1 = mem64[stack + frame.h_nxt]
									a1 = t1
									a1 <<= 2
									a0 = mem32[a4 + a1]
									mem64[stack + frame.vc] = a0
									a0 = t1
									invoke _he_next
									a1 = r0
									a1 <<= 2
									a4 = mem64[ws + BevelWs.he_out_v]
									a0 = mem32[a4 + a1]
									mem64[stack + frame.vd] = a0

									// Quad (vb, va, vd, vc): skip degenerate triangles if a==d or b==c
									t0 = mem64[stack + frame.va]
									t1 = mem64[stack + frame.vd]
									a0 = mem64[stack + frame.vb]
									a1 = mem64[stack + frame.vc]
									if t0 ~= t1 then
										a0 = dst
										a1 = mem64[stack + frame.vb]
										a2 = mem64[stack + frame.va]
										a3 = mem64[stack + frame.vd]
										a4 = abi0.FaceTag.BEVEL
										invoke em.add_triangle
										if r0 <s 0 then
											mem64[stack + frame.err] = r0
											break
										end
									end
									a0 = mem64[stack + frame.vb]
									a1 = mem64[stack + frame.vc]
									if a0 ~= a1 then
										a0 = dst
										a1 = mem64[stack + frame.vb]
										a2 = mem64[stack + frame.vd]
										a3 = mem64[stack + frame.vc]
										a4 = abi0.FaceTag.BEVEL
										invoke em.add_triangle
										if r0 <s 0 then
											mem64[stack + frame.err] = r0
											break
										end
									end
								end
							end
						end
						h += 1
					end
				end

				t0 = mem64[stack + frame.err]
				if t0 ~= 0 then
					a0 = dst
					invoke em.free
				end
			end
			r0 = mem64[stack + frame.err]
		end
		ret
	end

// ---- Real Polyhedral Sharp-Edge Bevel ----
// csg.bevel(arg0=*EditMesh src, arg1=amt_f64, arg2=*EditMesh out) -> ret0=REGI_OK / error
// General watertight polyhedral chamfering for boxes, cylinders, L-brackets, and holed plates!
align 4
bevel:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ws: u8[144], inv: u8[96], n1: u8[24], n2: u8[24], min_ext: u64, min_clen: u64, w: u64, n_he: u64, ht_cap: u64, sh_cnt: u64, retry: u64, res: i64), align 16
			let src @ abi.s0, amt @ abi.s1, mout @ abi.s2, ws @ abi.s3, i @ abi.s4
			src = a0
			amt = a1
			mout = a2
			addr_stack @ws, frame.ws

			// Validate mesh & amt
			t0 = mem32[src + abi0.EditMesh.tri_count]
			t1 = mem32[src + abi0.EditMesh.vert_count]
			if t0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				if t1 == 0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					a0 = amt
					movi @a1, fm.F64_ZERO
					r0 = f64_cmp_lt(a0, a1)
					if r0 ~= 0 then
						r0 = abi0.REGI_ERR_INVAL
					else
						a0 = amt
						movi @a1, fm.F64_ZERO
						r0 = f64_cmp_eq(a0, a1)
						if r0 ~= 0 then
							a0 = mout
							a1 = src
							invoke em.clone
						else
							// Compute AABB extents -> min_ext
							a0 = src
							addr_stack @a1, frame.inv
							invoke em.compute_aabb
							addr_stack @i, frame.inv
							a0 = mem64[i + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[i + abi0.MeshInvariants.bbox_min_x]
							r0 = f64_sub(a0, a1)
							mem64[stack + frame.min_ext] = r0
							a0 = mem64[i + abi0.MeshInvariants.bbox_max_y]
							a1 = mem64[i + abi0.MeshInvariants.bbox_min_y]
							r0 = f64_sub(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.min_ext]
							r0 = f64_min(a0, a1)
							mem64[stack + frame.min_ext] = r0
							a0 = mem64[i + abi0.MeshInvariants.bbox_max_z]
							a1 = mem64[i + abi0.MeshInvariants.bbox_min_z]
							r0 = f64_sub(a0, a1)
							a0 := r0
							a1 = mem64[stack + frame.min_ext]
							r0 = f64_min(a0, a1)
							mem64[stack + frame.min_ext] = r0

							a0 := r0
							movi @a1, fm.F64_EPS
							r0 = f64_cmp_le(a0, a1)
							if r0 ~= 0 then
								r0 = abi0.REGI_ERR_INVAL
							else
								// Size BevelWs dynamic mmap slab
								t0 = mem32[src + abi0.EditMesh.tri_count]
								t1 = t0
								t0 <<= 1
								t0 += t1                    // H = 3 * F
								mem64[stack + frame.n_he] = t0

								// ht_cap = next_pow2(max(64, H * 2))
								a0 = t0
								a0 <<= 1
								a1 = 64
								while a1 <u a0 do
									a1 <<= 1
								end
								mem64[stack + frame.ht_cap] = a1

								// out_vcap = (H + 23) & ~7; out_tcap = H * 4 + 32
								a0 = t0
								a0 += 23
								movi @a2, 0xFFFFFFFFFFFFFFF8
								a0 &= a2
								if a0 <u 64 then
									a0 = 64
								end
								mem32[ws + BevelWs.out_vcap] = a0:32
								a2 = t0
								a2 <<= 2
								a2 += 32
								if a2 <u 64 then
									a2 = 64
								end
								mem32[ws + BevelWs.out_tcap] = a2:32

								// Compute total slab bytes (all sub-buffers 8-byte aligned)
								// F*24 + align8(H*4) + ht_cap*12 + align8(H) + align8(H*4)
								//   + align8(out_vcap) + out_vcap*28 + align8(V*4)
								i = mem32[src + abi0.EditMesh.tri_count]
								t1 = i
								i <<= 4
								t1 <<= 3
								i += t1                     // F * 24 (fn_x/y/z)

								t0 = mem64[stack + frame.n_he]
								t1 = t0
								t1 <<= 2
								t1 += 7
								movi @a2, 0xFFFFFFFFFFFFFFF8
								t1 &= a2
								i += t1                     // twin
								i += t1                     // he_out_v

								t1 = mem64[stack + frame.ht_cap]
								a2 = t1
								t1 <<= 3
								a2 <<= 2
								i += t1                     // ht_key
								i += a2                     // ht_val

								t1 = t0
								t1 += 7
								movi @a2, 0xFFFFFFFFFFFFFFF8
								t1 &= a2
								i += t1                     // is_sharp

								t1 = mem32[ws + BevelWs.out_vcap]
								i += t1                     // flat_flag (out_vcap is mult of 8)
								a2 = t1
								a2 <<= 4
								i += a2
								a2 = t1
								a2 <<= 3
								i += a2                     // relax_x/y/z = out_vcap * 24
								a2 = t1
								a2 <<= 2
								i += a2                     // relax_cnt = out_vcap * 4

								t1 = mem32[src + abi0.EditMesh.vert_count]
								t1 <<= 2
								t1 += 7
								movi @a2, 0xFFFFFFFFFFFFFFF8
								t1 &= a2
								i += t1                     // v_sharp_n

								i += 4095
								movi @a2, 0xFFFFFFFFFFFFF000
								i &= a2

								a0 = i
								invoke vm.alloc_rw
								if r0 == 0 then
									r0 = abi0.REGI_ERR_OOM
								else
									mem64[ws + BevelWs.base] = r0
									mem64[ws + BevelWs.map_bytes] = i

									// Partition pointers inside slab
									a0 := r0
									t0 = mem32[src + abi0.EditMesh.tri_count]
									t0 <<= 3                // F * 8
									mem64[ws + BevelWs.tb + TopoBuf.fn_x] = a0
									a0 += t0
									mem64[ws + BevelWs.tb + TopoBuf.fn_y] = a0
									a0 += t0
									mem64[ws + BevelWs.tb + TopoBuf.fn_z] = a0
									a0 += t0

									t0 = mem64[stack + frame.n_he]
									t0 <<= 2
									t0 += 7
									movi @a2, 0xFFFFFFFFFFFFFFF8
									t0 &= a2
									mem64[ws + BevelWs.tb + TopoBuf.twin] = a0
									a0 += t0
									mem64[ws + BevelWs.he_out_v] = a0
									a0 += t0

									t0 = mem64[stack + frame.ht_cap]
									mem64[ws + BevelWs.tb + TopoBuf.ht_key] = a0
									t1 = t0
									t1 <<= 3
									a0 += t1
									mem64[ws + BevelWs.tb + TopoBuf.ht_val] = a0
									t1 = t0
									t1 <<= 2
									a0 += t1
									t1 = t0
									t1 -= 1
									mem64[ws + BevelWs.tb + TopoBuf.ht_mask] = t1

									mem64[ws + BevelWs.is_sharp] = a0
									t0 = mem64[stack + frame.n_he]
									t0 += 7
									movi @a2, 0xFFFFFFFFFFFFFFF8
									t0 &= a2
									a0 += t0

									t0 = mem32[ws + BevelWs.out_vcap]
									mem64[ws + BevelWs.flat_flag] = a0
									a0 += t0
									mem64[ws + BevelWs.relax_x] = a0
									t1 = t0
									t1 <<= 3
									a0 += t1
									mem64[ws + BevelWs.relax_y] = a0
									a0 += t1
									mem64[ws + BevelWs.relax_z] = a0
									a0 += t1
									mem64[ws + BevelWs.relax_cnt] = a0
									t1 = t0
									t1 <<= 2
									a0 += t1
									mem64[ws + BevelWs.v_sharp_n] = a0

									// 1. Build face normals & half-edge twin table
									a0 = src
									a1 = ws
									a1 += BevelWs.tb
									invoke _build_mesh_topo

									// Zero v_sharp_n[0..V-1]
									a0 = mem64[ws + BevelWs.v_sharp_n]
									a1 = mem32[src + abi0.EditMesh.vert_count]
									a1 <<= 2
									invoke mem.zero

									// 2. Mark sharp edges (dihedral > 20 deg <=> dot(n1, n2) < cos(20 deg))
									t0 = 0
									mem64[stack + frame.sh_cnt] = t0
									i = 0
									t1 = mem64[stack + frame.n_he]
									while i <u t1 do
										a0 = mem64[ws + BevelWs.is_sharp]
										t0 = 0
										mem8[a0 + i] = t0

										a1 = i
										a1 <<= 2
										a0 = mem64[ws + BevelWs.tb + TopoBuf.twin]
										a2 = mem32[a0 + a1]
										movi @a3, 0xFFFFFFFF
										if a2 ~= a3 then
											mem64[stack + frame.retry] = a2
											a0 = i
											invoke _he_tri_e
											a1 = r0
											a1 <<= 3
											addr_stack @a2, frame.n1
											a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_x]
											t0 = mem64[a0 + a1]
											mem64[a2 + fm.Vec3f64.x] = t0
											a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_y]
											t0 = mem64[a0 + a1]
											mem64[a2 + fm.Vec3f64.y] = t0
											a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_z]
											t0 = mem64[a0 + a1]
											mem64[a2 + fm.Vec3f64.z] = t0

											a0 = mem64[stack + frame.retry]
											invoke _he_tri_e
											a1 = r0
											a1 <<= 3
											addr_stack @a2, frame.n2
											a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_x]
											t0 = mem64[a0 + a1]
											mem64[a2 + fm.Vec3f64.x] = t0
											a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_y]
											t0 = mem64[a0 + a1]
											mem64[a2 + fm.Vec3f64.y] = t0
											a0 = mem64[ws + BevelWs.tb + TopoBuf.fn_z]
											t0 = mem64[a0 + a1]
											mem64[a2 + fm.Vec3f64.z] = t0

											addr_stack @a0, frame.n1
											addr_stack @a1, frame.n2
											invoke fm.vec3_dot
											a0 := r0
											movi @a1, COS_20_DEG
											r0 = f64_cmp_lt(a0, a1)
											if r0 ~= 0 then
												a0 = mem64[ws + BevelWs.is_sharp]
												t0 = 1
												mem8[a0 + i] = t0
												t0 = mem64[stack + frame.sh_cnt]
												t0 += 1
												mem64[stack + frame.sh_cnt] = t0
												// Increment v_sharp_n[orig(i)]
												a0 = src
												a1 = i
												invoke _he_verts
												a1 = r0
												a1 <<= 2
												a0 = mem64[ws + BevelWs.v_sharp_n]
												t0 = mem32[a0 + a1]
												t0 += 1
												mem32[a0 + a1] = t0:32
											end
										end
										i += 1
										t1 = mem64[stack + frame.n_he]
									end

									t0 = mem64[stack + frame.sh_cnt]
									if t0 == 0 then
										// Completely smooth mesh -> clone untouched
										a0 = mout
										a1 = src
										invoke em.clone
										mem64[stack + frame.res] = r0
									else
										// 3. Clamp bevel width w <= 0.35 * min(min_ext, min_corner_edge_len)
										a0 = mem64[stack + frame.min_ext]
										mem64[stack + frame.min_clen] = a0
										a0 = mem64[stack + frame.min_ext]
										movi @a1, F64_1E_6
										r0 = f64_mul(a0, a1)
										mem64[stack + frame.ht_cap] = r0    // reuse as min_valid_len

										i = 0
										t1 = mem64[stack + frame.n_he]
										while i <u t1 do
											a0 = mem64[ws + BevelWs.is_sharp]
											t0 = mem8[a0 + i]
											if t0 ~= 0 then
												a0 = src
												a1 = i
												invoke _he_verts
												a3 = r1
												a2 = r0
												a0 = mem64[ws + BevelWs.v_sharp_n]
												t0 = a2
												t0 <<= 2
												t0 = mem32[a0 + t0]
												t1 = a3
												t1 <<= 2
												t1 = mem32[a0 + t1]
												if t0 >=u 3 then
													if t1 >=u 3 then
														// Compute edge length |pos[a3] - pos[a2]|
														t0 = a2
														t0 <<= 3
														t1 = a3
														t1 <<= 3
														addr_stack @a0, frame.n1
														a1 = mem64[src + abi0.EditMesh.verts_x]
														a2 = mem64[a1 + t0]
														mem64[a0 + fm.Vec3f64.x] = a2
														a2 = mem64[a1 + t1]
														addr_stack @a3, frame.n2
														mem64[a3 + fm.Vec3f64.x] = a2
														a1 = mem64[src + abi0.EditMesh.verts_y]
														a2 = mem64[a1 + t0]
														mem64[a0 + fm.Vec3f64.y] = a2
														a2 = mem64[a1 + t1]
														mem64[a3 + fm.Vec3f64.y] = a2
														a1 = mem64[src + abi0.EditMesh.verts_z]
														a2 = mem64[a1 + t0]
														mem64[a0 + fm.Vec3f64.z] = a2
														a2 = mem64[a1 + t1]
														mem64[a3 + fm.Vec3f64.z] = a2

														addr_stack @a0, frame.n1
														addr_stack @a1, frame.n2
														addr_stack @a2, frame.n1
														invoke fm.vec3_sub
														addr_stack @a0, frame.n1
														addr_stack @a1, frame.n1
														invoke fm.vec3_dot
														a0 := r0
														r0 = f64_sqrt(a0)
														mem64[stack + frame.retry] = r0
														a0 := r0
														a1 = mem64[stack + frame.ht_cap]
														r0 = f64_cmp_lt(a1, a0)
														if r0 ~= 0 then
															a0 = mem64[stack + frame.retry]
															a1 = mem64[stack + frame.min_clen]
															r0 = f64_min(a0, a1)
															mem64[stack + frame.min_clen] = r0
														end
													end
												end
											end
											i += 1
											t1 = mem64[stack + frame.n_he]
										end

										a0 = mem64[stack + frame.min_clen]
										movi @a1, F64_0_22
										r0 = f64_mul(a0, a1)
										a1 = r0
										a0 = amt
										r0 = f64_min(a0, a1)
										mem64[stack + frame.w] = r0

										// 4. Emit beveled mesh & validate invariants (retry with 0.5*w on fold/degenerate or non-WT)
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.res] = t0
										t0 = 0
										mem64[stack + frame.retry] = t0
										while t0 <u 6 do
											a0 = src
											a1 = ws
											a2 = mem64[stack + frame.w]
											a3 = mout
											invoke _bevel_emit
											if r0 == abi0.REGI_OK then
												a0 = mout
												addr_stack @a1, frame.inv
												invoke em.compute_invariants
												addr_stack @i, frame.inv
												t0 = mem32[i + abi0.MeshInvariants.watertight]
												if t0 == 1 then
													t0 = mem32[i + abi0.MeshInvariants.nm_edges]
													t1 = mem32[i + abi0.MeshInvariants.b_edges]
													t0 |= t1
													if t0 == 0 then
														a0 = mem64[i + abi0.MeshInvariants.volume]
														movi @a1, fm.F64_ZERO
														r0 = f64_cmp_lt(a1, a0)
														if r0 ~= 0 then
															t0 = abi0.REGI_OK
															mem64[stack + frame.res] = t0
															break
														end
													end
												end
												a0 = mout
												invoke em.free
											else
												t1 = abi0.REGI_ERR_INVAL
												if r0 ~= t1 then
													mem64[stack + frame.res] = r0
													break
												end
											end

											t0 = mem64[stack + frame.retry]
											if t0 <u 5 then
												a0 = mem64[stack + frame.w]
												movi @a1, fm.F64_HALF
												r0 = f64_mul(a0, a1)
												mem64[stack + frame.w] = r0
											else
												t0 = abi0.REGI_ERR_INVAL
												mem64[stack + frame.res] = t0
											end
											t0 = mem64[stack + frame.retry]
											t0 += 1
											mem64[stack + frame.retry] = t0
										end
									end

									// Free BevelWs slab
									a0 = mem64[ws + BevelWs.base]
									a1 = mem64[ws + BevelWs.map_bytes]
									invoke vm.free
									r0 = mem64[stack + frame.res]
								end
							end
						end
					end
				end
			end
		end
		ret
	end

// ---- Exact Miter / 3x3 QEF Vertex-Normal Offset Solver ----
// _shell_solve_offset(arg0=*Vec3f64 norms, arg1=cnt, arg2=thick_f64, arg3=*Vec3f64 out_delta)
// Computes exact inward displacement delta satisfying dot(n_k, delta) = -thick for 1, 2, or 3+ planes.
align 4
_shell_solve_offset:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(mat_a: u8[72], mat_inv: u8[72], rhs: u8[24], bis: u8[24], neg_t: u64, best_j: u64, best_d: u64, solved: u64, max_d: u64, dlen: u64, tmp_v: u64), align 16
			let norms @ abi.s0, cnt @ abi.s1, thick @ abi.s2, outd @ abi.s3, k @ abi.s4
			norms = a0
			cnt = a1
			thick = a2
			outd = a3

			a0 = thick
			movi @t0, fm.F64_SIGN_MASK
			r0 := a0
			r0 ^= t0
			mem64[stack + frame.neg_t] = r0

			t0 = 0
			mem64[stack + frame.solved] = t0

			if cnt == 1 then
				a0 = outd
				a1 = norms
				a2 = mem64[stack + frame.neg_t]
				invoke fm.vec3_scale
				t0 = 1
				mem64[stack + frame.solved] = t0
			else
				if cnt == 2 then
					// Exact 2-plane miter: delta = (-t / max(1 + dot(n0, n1), 0.25)) * (n0 + n1)
					a0 = norms
					a1 = norms
					a1 += 24
					invoke fm.vec3_dot
					a0 := r0
					movi @a1, fm.F64_ONE
					r0 = f64_add(a0, a1)
					a0 := r0
					movi @a1, F64_0_25
					r0 = f64_max(a0, a1)
					a1 = r0
					a0 = mem64[stack + frame.neg_t]
					r0 = f64_div(a0, a1)
					mem64[stack + frame.tmp_v] = r0

					addr_stack @a0, frame.bis
					a1 = norms
					a2 = norms
					a2 += 24
					invoke fm.vec3_add

					a0 = outd
					addr_stack @a1, frame.bis
					a2 = mem64[stack + frame.tmp_v]
					invoke fm.vec3_scale
					t0 = 1
					mem64[stack + frame.solved] = t0
				else
					// 3+ distinct planes: assemble symmetric 3x3 A = sum(n_k n_k^T), rhs = sum((-t) * n_k)
					addr_stack @a0, frame.mat_a
					a1 = 72
					invoke mem.zero
					addr_stack @a0, frame.rhs
					a1 = 24
					invoke mem.zero

					k = 0
					while k <u cnt do
						// p = norms + k * 24
						t0 = k
						t0 <<= 4
						t1 = k
						t1 <<= 3
						t0 += t1
						t0 += norms
						mem64[stack + frame.tmp_v] = t0

						// rhs += (-t) * n_k
						a0 = mem64[t0 + fm.Vec3f64.x]
						a1 = mem64[stack + frame.neg_t]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.rhs + fm.Vec3f64.x]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.rhs + fm.Vec3f64.x] = r0

						t0 = mem64[stack + frame.tmp_v]
						a0 = mem64[t0 + fm.Vec3f64.y]
						a1 = mem64[stack + frame.neg_t]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.rhs + fm.Vec3f64.y]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.rhs + fm.Vec3f64.y] = r0

						t0 = mem64[stack + frame.tmp_v]
						a0 = mem64[t0 + fm.Vec3f64.z]
						a1 = mem64[stack + frame.neg_t]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.rhs + fm.Vec3f64.z]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.rhs + fm.Vec3f64.z] = r0

						// Accumulate 6 unique entries of symmetric 3x3 matrix A (col-major = row-major since symmetric!)
						// m[0] += nx*nx
						t0 = mem64[stack + frame.tmp_v]
						a0 = mem64[t0 + fm.Vec3f64.x]
						a1 = a0
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.mat_a + 0]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.mat_a + 0] = r0

						// m[4] += ny*ny
						t0 = mem64[stack + frame.tmp_v]
						a0 = mem64[t0 + fm.Vec3f64.y]
						a1 = a0
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.mat_a + 32]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.mat_a + 32] = r0

						// m[8] += nz*nz
						t0 = mem64[stack + frame.tmp_v]
						a0 = mem64[t0 + fm.Vec3f64.z]
						a1 = a0
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.mat_a + 64]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.mat_a + 64] = r0

						// m[1] = m[3] += nx*ny
						t0 = mem64[stack + frame.tmp_v]
						a0 = mem64[t0 + fm.Vec3f64.x]
						a1 = mem64[t0 + fm.Vec3f64.y]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.mat_a + 8]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.mat_a + 8] = r0
						mem64[stack + frame.mat_a + 24] = r0

						// m[2] = m[6] += nx*nz
						t0 = mem64[stack + frame.tmp_v]
						a0 = mem64[t0 + fm.Vec3f64.x]
						a1 = mem64[t0 + fm.Vec3f64.z]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.mat_a + 16]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.mat_a + 16] = r0
						mem64[stack + frame.mat_a + 48] = r0

						// m[5] = m[7] += ny*nz
						t0 = mem64[stack + frame.tmp_v]
						a0 = mem64[t0 + fm.Vec3f64.y]
						a1 = mem64[t0 + fm.Vec3f64.z]
						r0 = f64_mul(a0, a1)
						a0 := r0
						a1 = mem64[stack + frame.mat_a + 40]
						r0 = f64_add(a0, a1)
						mem64[stack + frame.mat_a + 40] = r0
						mem64[stack + frame.mat_a + 56] = r0

						k += 1
					end

					// Solve if |det(A)| > 1e-5 and mat3_inv succeeds
					addr_stack @a0, frame.mat_a
					invoke m3d.mat3_det
					a0 := r0
					r0 := a0
					r0 <<= 1
					r0 >>= 1
					a0 := r0
					movi @a1, F64_1E_5
					r0 = f64_cmp_lt(a1, a0)
					if r0 ~= 0 then
						addr_stack @a0, frame.mat_inv
						addr_stack @a1, frame.mat_a
						invoke m3d.mat3_inv
						if r0 ~= 0 then
							a0 = outd
							addr_stack @a1, frame.mat_inv
							addr_stack @a2, frame.rhs
							invoke m3d.mat3_mul_vec3
							t0 = 1
							mem64[stack + frame.solved] = t0
						end
					end

					// Fallback for rank-2 (coplanar) normal fan: 2-plane miter of most-separated pair (0, best_j)
					t0 = mem64[stack + frame.solved]
					if t0 == 0 then
						t0 = 1
						mem64[stack + frame.best_j] = t0
						movi @t0, fm.F64_TWO
						mem64[stack + frame.best_d] = t0
						k = 1
						while k <u cnt do
							t0 = k
							t0 <<= 4
							t1 = k
							t1 <<= 3
							t0 += t1
							a0 = norms
							a1 = norms
							a1 += t0
							invoke fm.vec3_dot
							mem64[stack + frame.tmp_v] = r0
							a0 := r0
							a1 = mem64[stack + frame.best_d]
							r0 = f64_cmp_lt(a0, a1)
							if r0 ~= 0 then
								a0 = mem64[stack + frame.tmp_v]
								mem64[stack + frame.best_d] = a0
								mem64[stack + frame.best_j] = k
							end
							k += 1
						end

						a0 = mem64[stack + frame.best_d]
						movi @a1, fm.F64_ONE
						r0 = f64_add(a0, a1)
						a0 := r0
						movi @a1, F64_0_25
						r0 = f64_max(a0, a1)
						a1 = r0
						a0 = mem64[stack + frame.neg_t]
						r0 = f64_div(a0, a1)
						mem64[stack + frame.tmp_v] = r0

						t0 = mem64[stack + frame.best_j]
						t1 = t0
						t0 <<= 4
						t1 <<= 3
						t0 += t1
						addr_stack @a0, frame.bis
						a1 = norms
						a2 = norms
						a2 += t0
						invoke fm.vec3_add

						a0 = outd
						addr_stack @a1, frame.bis
						a2 = mem64[stack + frame.tmp_v]
						invoke fm.vec3_scale
					end
				end
			end

			// Clamp |delta| <= 3.0 * thick
			a0 = outd
			a1 = outd
			invoke fm.vec3_dot
			a0 := r0
			r0 = f64_sqrt(a0)
			mem64[stack + frame.dlen] = r0
			a0 = thick
			movi @a1, F64_3_0
			r0 = f64_mul(a0, a1)
			mem64[stack + frame.max_d] = r0
			a1 = r0
			a0 = mem64[stack + frame.dlen]
			r0 = f64_cmp_lt(a1, a0)
			if r0 ~= 0 then
				a0 = mem64[stack + frame.max_d]
				a1 = mem64[stack + frame.dlen]
				r0 = f64_div(a0, a1)
				a2 = r0
				a0 = outd
				a1 = outd
				invoke fm.vec3_scale
			end
		end
		ret
	end

// ---- Real Vertex-Normal Mitered Watertight Hollow Shell ----
// csg.shell(arg0=*EditMesh src, arg1=thickness_f64, arg2=*EditMesh out) -> ret0=REGI_OK / error
// Creates an open-top hollow enclosure with uniform wall/floor thickness `thickness` via exact
// mitered/QEF vertex-normal offsetting + boundary rim stitching (works on boxes, cylinders & concave L-brackets!).
align 4
shell:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ws: u8[120], src_inv: u8[96], inv: u8[96], norms: u8[384], cur_n: u8[24], delta: u8[24], pv: u8[24], dx: u64, dy: u64, dz: u64, two_t: u64, z_thr: u64, n_he: u64, ht_cap: u64, kept_n: u64, ncnt: u64, node: u64, dup: u64, j: u64, u_v: u64, v_v: u64, res: i64), align 16
			let src @ abi.s0, thick @ abi.s1, mout @ abi.s2, ws @ abi.s3, i @ abi.s4
			src = a0
			thick = a1
			mout = a2
			addr_stack @ws, frame.ws

			// 1. Validate mesh & thickness (0 < 2*thick < dx, dy and thick < dz)
			t0 = mem32[src + abi0.EditMesh.tri_count]
			t1 = mem32[src + abi0.EditMesh.vert_count]
			if t0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				if t1 == 0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					a0 = src
					addr_stack @a1, frame.src_inv
					invoke em.compute_invariants

					addr_stack @i, frame.src_inv
					a0 = mem64[i + abi0.MeshInvariants.bbox_max_x]
					a1 = mem64[i + abi0.MeshInvariants.bbox_min_x]
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.dx] = r0

					a0 = mem64[i + abi0.MeshInvariants.bbox_max_y]
					a1 = mem64[i + abi0.MeshInvariants.bbox_min_y]
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.dy] = r0

					a0 = mem64[i + abi0.MeshInvariants.bbox_max_z]
					a1 = mem64[i + abi0.MeshInvariants.bbox_min_z]
					r0 = f64_sub(a0, a1)
					mem64[stack + frame.dz] = r0

					a0 = thick
					movi @a1, fm.F64_TWO
					r0 = f64_mul(a0, a1)
					mem64[stack + frame.two_t] = r0

					a0 = thick
					movi @a1, fm.F64_ZERO
					r0 = f64_cmp_le(a0, a1)
					if r0 ~= 0 then
						r0 = abi0.REGI_ERR_INVAL
					else
						a0 = mem64[stack + frame.dx]
						a1 = mem64[stack + frame.two_t]
						r0 = f64_cmp_le(a0, a1)
						if r0 ~= 0 then
							r0 = abi0.REGI_ERR_INVAL
						else
							a0 = mem64[stack + frame.dy]
							a1 = mem64[stack + frame.two_t]
							r0 = f64_cmp_le(a0, a1)
							if r0 ~= 0 then
								r0 = abi0.REGI_ERR_INVAL
							else
								a0 = mem64[stack + frame.dz]
								a1 = thick
								r0 = f64_cmp_le(a0, a1)
								if r0 ~= 0 then
									r0 = abi0.REGI_ERR_INVAL
								else
									// Compute top-opening threshold z_thr = z_max - max(dz * 1e-6, 1e-9)
									a0 = mem64[stack + frame.dz]
									movi @a1, F64_1E_6
									r0 = f64_mul(a0, a1)
									a0 := r0
									movi @a1, EPS
									r0 = f64_max(a0, a1)
									a1 = r0
									addr_stack @i, frame.src_inv
									a0 = mem64[i + abi0.MeshInvariants.bbox_max_z]
									r0 = f64_sub(a0, a1)
									mem64[stack + frame.z_thr] = r0

									// 2. Allocate ShellWs dynamic mmap slab
									t0 = mem32[src + abi0.EditMesh.tri_count]
									t1 = t0
									t0 <<= 1
									t0 += t1                // H = 3 * F
									mem64[stack + frame.n_he] = t0

									a0 = t0
									a0 <<= 1
									a1 = 64
									while a1 <u a0 do
										a1 <<= 1
									end
									mem64[stack + frame.ht_cap] = a1

									// Total bytes: F*24 + align8(H*4)*3 + ht_cap*12 + align8(F) + align8(V*4)*3
									i = mem32[src + abi0.EditMesh.tri_count]
									t1 = i
									i <<= 4
									t1 <<= 3
									i += t1                 // F * 24

									t0 = mem64[stack + frame.n_he]
									t0 <<= 2
									t0 += 7
									movi @a2, 0xFFFFFFFFFFFFFFF8
									t0 &= a2
									i += t0                 // twin
									i += t0                 // he_next
									i += t0                 // he_tri

									t0 = mem64[stack + frame.ht_cap]
									a2 = t0
									t0 <<= 3
									a2 <<= 2
									i += t0                 // ht_key
									i += a2                 // ht_val

									t0 = mem32[src + abi0.EditMesh.tri_count]
									t0 += 7
									movi @a2, 0xFFFFFFFFFFFFFFF8
									t0 &= a2
									i += t0                 // kept

									t0 = mem32[src + abi0.EditMesh.vert_count]
									t0 <<= 2
									t0 += 7
									movi @a2, 0xFFFFFFFFFFFFFFF8
									t0 &= a2
									i += t0                 // outer_vid
									i += t0                 // inner_vid
									i += t0                 // v_he_head

									i += 4095
									movi @a2, 0xFFFFFFFFFFFFF000
									i &= a2

									a0 = i
									invoke vm.alloc_rw
									if r0 == 0 then
										r0 = abi0.REGI_ERR_OOM
									else
										mem64[ws + ShellWs.base] = r0
										mem64[ws + ShellWs.map_bytes] = i

										// Partition slab pointers
										a0 := r0
										t0 = mem32[src + abi0.EditMesh.tri_count]
										t0 <<= 3
										mem64[ws + ShellWs.tb + TopoBuf.fn_x] = a0
										a0 += t0
										mem64[ws + ShellWs.tb + TopoBuf.fn_y] = a0
										a0 += t0
										mem64[ws + ShellWs.tb + TopoBuf.fn_z] = a0
										a0 += t0

										t0 = mem64[stack + frame.n_he]
										t0 <<= 2
										t0 += 7
										movi @a2, 0xFFFFFFFFFFFFFFF8
										t0 &= a2
										mem64[ws + ShellWs.tb + TopoBuf.twin] = a0
										a0 += t0
										mem64[ws + ShellWs.he_next] = a0
										a0 += t0
										mem64[ws + ShellWs.he_tri] = a0
										a0 += t0

										t0 = mem64[stack + frame.ht_cap]
										mem64[ws + ShellWs.tb + TopoBuf.ht_key] = a0
										t1 = t0
										t1 <<= 3
										a0 += t1
										mem64[ws + ShellWs.tb + TopoBuf.ht_val] = a0
										t1 = t0
										t1 <<= 2
										a0 += t1
										t1 = t0
										t1 -= 1
										mem64[ws + ShellWs.tb + TopoBuf.ht_mask] = t1

										mem64[ws + ShellWs.kept] = a0
										t0 = mem32[src + abi0.EditMesh.tri_count]
										t0 += 7
										movi @a2, 0xFFFFFFFFFFFFFFF8
										t0 &= a2
										a0 += t0

										t0 = mem32[src + abi0.EditMesh.vert_count]
										t0 <<= 2
										t0 += 7
										movi @a2, 0xFFFFFFFFFFFFFFF8
										t0 &= a2
										mem64[ws + ShellWs.outer_vid] = a0
										a0 += t0
										mem64[ws + ShellWs.inner_vid] = a0
										a0 += t0
										mem64[ws + ShellWs.v_he_head] = a0

										// 3. Build face normals & half-edge twins
										a0 = src
										a1 = ws
										a1 += ShellWs.tb
										invoke _build_mesh_topo

										// 4. Identify top-opening faces (fn_z > 0.99 && all 3 verts z >= z_thr)
										t0 = 0
										mem64[stack + frame.kept_n] = t0
										i = 0
										t1 = mem32[src + abi0.EditMesh.tri_count]
										while i <u t1 do
											a1 = i
											a1 <<= 3
											a0 = mem64[ws + ShellWs.tb + TopoBuf.fn_z]
											a0 = mem64[a0 + a1]
											movi @a1, F64_0_99
											r0 = f64_cmp_lt(a1, a0)
											a2 = 1                  // default: keep
											if r0 ~= 0 then
												// Check all 3 vertices z >= z_thr (i.e. !(z < z_thr))
												a3 = i
												a3 <<= 2
												a0 = mem64[src + abi0.EditMesh.tris_i0]
												a0 = mem32[a0 + a3]
												a0 <<= 3
												a1 = mem64[src + abi0.EditMesh.verts_z]
												a0 = mem64[a1 + a0]
												a1 = mem64[stack + frame.z_thr]
												r0 = f64_cmp_lt(a0, a1)
												if r0 == 0 then
													a3 = i
													a3 <<= 2
													a0 = mem64[src + abi0.EditMesh.tris_i1]
													a0 = mem32[a0 + a3]
													a0 <<= 3
													a1 = mem64[src + abi0.EditMesh.verts_z]
													a0 = mem64[a1 + a0]
													a1 = mem64[stack + frame.z_thr]
													r0 = f64_cmp_lt(a0, a1)
													if r0 == 0 then
														a3 = i
														a3 <<= 2
														a0 = mem64[src + abi0.EditMesh.tris_i2]
														a0 = mem32[a0 + a3]
														a0 <<= 3
														a1 = mem64[src + abi0.EditMesh.verts_z]
														a0 = mem64[a1 + a0]
														a1 = mem64[stack + frame.z_thr]
														r0 = f64_cmp_lt(a0, a1)
														if r0 == 0 then
															a2 = 0          // top opening -> remove!
														end
													end
												end
											end
											a0 = mem64[ws + ShellWs.kept]
											mem8[a0 + i] = a2
											if a2 ~= 0 then
												t0 = mem64[stack + frame.kept_n]
												t0 += 1
												mem64[stack + frame.kept_n] = t0
											end
											i += 1
											t1 = mem32[src + abi0.EditMesh.tri_count]
										end

										t0 = mem64[stack + frame.kept_n]
										a2 = 0
										if t0 == 0 then
											a2 = 1
										else
											// Closed hollow shell (no top face removed): enforce 2 * thick < dz
											t1 = mem32[src + abi0.EditMesh.tri_count]
											if t0 == t1 then
												a0 = mem64[stack + frame.dz]
												a1 = mem64[stack + frame.two_t]
												r0 = f64_cmp_le(a0, a1)
												if r0 ~= 0 then
													a2 = 1
												end
											end
										end
										if a2 ~= 0 then
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.res] = t0
										else
											// 5. Build vertex -> kept-triangle adjacency lists
											a0 = mem64[ws + ShellWs.v_he_head]
											a1 = 0xFF
											a2 = mem32[src + abi0.EditMesh.vert_count]
											a2 <<= 2
											invoke mem.set

											a0 = mem64[ws + ShellWs.outer_vid]
											a1 = 0xFF
											a2 = mem32[src + abi0.EditMesh.vert_count]
											a2 <<= 2
											invoke mem.set

											a0 = mem64[ws + ShellWs.inner_vid]
											a1 = 0xFF
											a2 = mem32[src + abi0.EditMesh.vert_count]
											a2 <<= 2
											invoke mem.set

											i = 0
											t1 = mem32[src + abi0.EditMesh.tri_count]
											while i <u t1 do
												a0 = mem64[ws + ShellWs.kept]
												t0 = mem8[a0 + i]
												if t0 ~= 0 then
													// Link corners 0, 1, 2
													a4 = i
													a4 <<= 1
													a4 += i         // node0 = 3 * i
													a3 = i
													a3 <<= 2

													// Corner 0
													a0 = mem64[src + abi0.EditMesh.tris_i0]
													a1 = mem32[a0 + a3]
													a1 <<= 2
													a2 = mem64[ws + ShellWs.v_he_head]
													t0 = mem32[a2 + a1]
													mem32[a2 + a1] = a4:32
													a2 = a4
													a2 <<= 2
													a0 = mem64[ws + ShellWs.he_next]
													mem32[a0 + a2] = t0:32
													a0 = mem64[ws + ShellWs.he_tri]
													mem32[a0 + a2] = i:32

													// Corner 1
													a4 += 1
													a0 = mem64[src + abi0.EditMesh.tris_i1]
													a1 = mem32[a0 + a3]
													a1 <<= 2
													a2 = mem64[ws + ShellWs.v_he_head]
													t0 = mem32[a2 + a1]
													mem32[a2 + a1] = a4:32
													a2 = a4
													a2 <<= 2
													a0 = mem64[ws + ShellWs.he_next]
													mem32[a0 + a2] = t0:32
													a0 = mem64[ws + ShellWs.he_tri]
													mem32[a0 + a2] = i:32

													// Corner 2
													a4 += 1
													a0 = mem64[src + abi0.EditMesh.tris_i2]
													a1 = mem32[a0 + a3]
													a1 <<= 2
													a2 = mem64[ws + ShellWs.v_he_head]
													t0 = mem32[a2 + a1]
													mem32[a2 + a1] = a4:32
													a2 = a4
													a2 <<= 2
													a0 = mem64[ws + ShellWs.he_next]
													mem32[a0 + a2] = t0:32
													a0 = mem64[ws + ShellWs.he_tri]
													mem32[a0 + a2] = i:32
												end
												i += 1
												t1 = mem32[src + abi0.EditMesh.tri_count]
											end

											// 6. Initialize output EditMesh
											a1 = mem32[src + abi0.EditMesh.vert_count]
											a1 <<= 1
											a1 += 32
											a2 = mem64[stack + frame.kept_n]
											a2 <<= 1
											t0 = mem64[stack + frame.n_he]
											t0 <<= 1
											a2 += t0
											a2 += 32
											a0 = mout
											invoke em.init
											mem64[stack + frame.res] = r0
											if r0 == abi0.REGI_OK then
												t0 = mem32[src + abi0.EditMesh.mat_rgba]
												mem32[mout + abi0.EditMesh.mat_rgba] = t0:32
												t0 = mem32[src + abi0.EditMesh.mat_mr]
												mem32[mout + abi0.EditMesh.mat_mr] = t0:32

												// 7. Compute mitered/QEF inward offset for every used vertex
												i = 0
												t1 = mem32[src + abi0.EditMesh.vert_count]
												while i <u t1 do
													a1 = i
													a1 <<= 2
													a0 = mem64[ws + ShellWs.v_he_head]
													a2 = mem32[a0 + a1]
													movi @a3, 0xFFFFFFFF
													if a2 ~= a3 then
														mem64[stack + frame.node] = a2
														t0 = 0
														mem64[stack + frame.ncnt] = t0

														// Collect up to 16 distinct incident face normals
														repeat
															a0 = mem64[stack + frame.node]
															a0 <<= 2
															a1 = mem64[ws + ShellWs.he_tri]
															a2 = mem32[a1 + a0]
															a2 <<= 3
															addr_stack @a3, frame.cur_n
															a0 = mem64[ws + ShellWs.tb + TopoBuf.fn_x]
															t0 = mem64[a0 + a2]
															mem64[a3 + fm.Vec3f64.x] = t0
															a0 = mem64[ws + ShellWs.tb + TopoBuf.fn_y]
															t0 = mem64[a0 + a2]
															mem64[a3 + fm.Vec3f64.y] = t0
															a0 = mem64[ws + ShellWs.tb + TopoBuf.fn_z]
															t0 = mem64[a0 + a2]
															mem64[a3 + fm.Vec3f64.z] = t0

															// Deduplicate against norms[0..ncnt-1]
															t0 = 0
															mem64[stack + frame.dup] = t0
															mem64[stack + frame.j] = t0
															t1 = mem64[stack + frame.ncnt]
															while t0 <u t1 do
																a1 = t0
																a2 = t0
																a1 <<= 4
																a2 <<= 3
																a1 += a2
																addr_stack @a0, frame.norms
																a1 += a0
																addr_stack @a0, frame.cur_n
																invoke fm.vec3_dot
																a0 := r0
																movi @a1, F64_0_999
																r0 = f64_cmp_lt(a1, a0)
																if r0 ~= 0 then
																	t0 = 1
																	mem64[stack + frame.dup] = t0
																	break
																end
																t0 = mem64[stack + frame.j]
																t0 += 1
																mem64[stack + frame.j] = t0
																t1 = mem64[stack + frame.ncnt]
															end

															t0 = mem64[stack + frame.dup]
															if t0 == 0 then
																t1 = mem64[stack + frame.ncnt]
																if t1 <u 16 then
																	a1 = t1
																	a2 = t1
																	a1 <<= 4
																	a2 <<= 3
																	a1 += a2
																	addr_stack @a0, frame.norms
																	a0 += a1
																	addr_stack @a1, frame.cur_n
																	a2 = mem64[a1 + fm.Vec3f64.x]
																	mem64[a0 + fm.Vec3f64.x] = a2
																	a2 = mem64[a1 + fm.Vec3f64.y]
																	mem64[a0 + fm.Vec3f64.y] = a2
																	a2 = mem64[a1 + fm.Vec3f64.z]
																	mem64[a0 + fm.Vec3f64.z] = a2
																	t1 += 1
																	mem64[stack + frame.ncnt] = t1
																end
															end

															a0 = mem64[stack + frame.node]
															a0 <<= 2
															a1 = mem64[ws + ShellWs.he_next]
															a2 = mem32[a1 + a0]
															mem64[stack + frame.node] = a2
															movi @a3, 0xFFFFFFFF
														until a2 == a3

														// Solve inward offset delta
														addr_stack @a0, frame.norms
														a1 = mem64[stack + frame.ncnt]
														a2 = thick
														addr_stack @a3, frame.delta
														invoke _shell_solve_offset

														// Load outer pos[i] -> pv
														a2 = i
														a2 <<= 3
														addr_stack @a3, frame.pv
														a0 = mem64[src + abi0.EditMesh.verts_x]
														t0 = mem64[a0 + a2]
														mem64[a3 + fm.Vec3f64.x] = t0
														a0 = mem64[src + abi0.EditMesh.verts_y]
														t0 = mem64[a0 + a2]
														mem64[a3 + fm.Vec3f64.y] = t0
														a0 = mem64[src + abi0.EditMesh.verts_z]
														t0 = mem64[a0 + a2]
														mem64[a3 + fm.Vec3f64.z] = t0

														// Emit outer vertex
														a0 = mout
														a1 = mem64[a3 + fm.Vec3f64.x]
														a2 = mem64[a3 + fm.Vec3f64.y]
														a4 = mem64[a3 + fm.Vec3f64.z]
														a3 = a4
														invoke em.add_vertex
														if r0 <s 0 then
															mem64[stack + frame.res] = r0
															break
														end
														a1 = i
														a1 <<= 2
														a2 = mem64[ws + ShellWs.outer_vid]
														mem32[a2 + a1] = r0:32

														// Emit inner vertex at pv + delta
														addr_stack @a0, frame.cur_n
														addr_stack @a1, frame.pv
														addr_stack @a2, frame.delta
														invoke fm.vec3_add

														addr_stack @a4, frame.cur_n
														a0 = mout
														a1 = mem64[a4 + fm.Vec3f64.x]
														a2 = mem64[a4 + fm.Vec3f64.y]
														a3 = mem64[a4 + fm.Vec3f64.z]
														invoke em.add_vertex
														if r0 <s 0 then
															mem64[stack + frame.res] = r0
															break
														end
														a1 = i
														a1 <<= 2
														a2 = mem64[ws + ShellWs.inner_vid]
														mem32[a2 + a1] = r0:32
													end
													i += 1
													t1 = mem32[src + abi0.EditMesh.vert_count]
												end

												// 8. Emit outer & reversed inner triangles for every kept face
												t0 = mem64[stack + frame.res]
												if t0 == abi0.REGI_OK then
													i = 0
													t1 = mem32[src + abi0.EditMesh.tri_count]
													while i <u t1 do
														a0 = mem64[ws + ShellWs.kept]
														t0 = mem8[a0 + i]
														if t0 ~= 0 then
															a3 = i
															a3 <<= 2
															a4 = mem64[ws + ShellWs.outer_vid]
															a0 = mem64[src + abi0.EditMesh.tris_i0]
															a1 = mem32[a0 + a3]
															a1 <<= 2
															a1 = mem32[a4 + a1]
															a0 = mem64[src + abi0.EditMesh.tris_i1]
															a2 = mem32[a0 + a3]
															a2 <<= 2
															a2 = mem32[a4 + a2]
															a0 = mem64[src + abi0.EditMesh.tris_i2]
															a0 = mem32[a0 + a3]
															a0 <<= 2
															a3 = mem32[a4 + a0]
															a4 = mem64[src + abi0.EditMesh.tri_tags]
															t0 = i
															t0 <<= 1
															a4 = mem16[a4 + t0]
															a0 = mout
															invoke em.add_triangle
															if r0 <s 0 then
																mem64[stack + frame.res] = r0
																break
															end

															// Inner triangle: reversed winding (inner[v0], inner[v2], inner[v1])
															a3 = i
															a3 <<= 2
															a4 = mem64[ws + ShellWs.inner_vid]
															a0 = mem64[src + abi0.EditMesh.tris_i0]
															a1 = mem32[a0 + a3]
															a1 <<= 2
															a1 = mem32[a4 + a1]
															a0 = mem64[src + abi0.EditMesh.tris_i2]
															a2 = mem32[a0 + a3]
															a2 <<= 2
															a2 = mem32[a4 + a2]
															a0 = mem64[src + abi0.EditMesh.tris_i1]
															a0 = mem32[a0 + a3]
															a0 <<= 2
															a3 = mem32[a4 + a0]
															a4 = mem64[src + abi0.EditMesh.tri_tags]
															t0 = i
															t0 <<= 1
															a4 = mem16[a4 + t0]
															a0 = mout
															invoke em.add_triangle
															if r0 <s 0 then
																mem64[stack + frame.res] = r0
																break
															end
														end
														i += 1
														t1 = mem32[src + abi0.EditMesh.tri_count]
													end
												end

												// 9. Stitch every opening boundary edge with watertight rim quad (outer[v], outer[u], inner[u], inner[v])
												t0 = mem64[stack + frame.res]
												if t0 == abi0.REGI_OK then
													i = 0
													t1 = mem64[stack + frame.n_he]
													while i <u t1 do
														a0 = i
														invoke _he_tri_e
														a1 = r0
														a0 = mem64[ws + ShellWs.kept]
														t0 = mem8[a0 + a1]
														if t0 ~= 0 then
															a1 = i
															a1 <<= 2
															a0 = mem64[ws + ShellWs.tb + TopoBuf.twin]
															a2 = mem32[a0 + a1]
															a3 = 0          // is_boundary flag
															movi @t0, 0xFFFFFFFF
															if a2 == t0 then
																a3 = 1
															else
																a0 = a2
																invoke _he_tri_e
																a1 = r0
																a0 = mem64[ws + ShellWs.kept]
																t0 = mem8[a0 + a1]
																if t0 == 0 then
																	a3 = 1
																end
															end
															if a3 ~= 0 then
																a0 = src
																a1 = i
																invoke _he_verts
																mem64[stack + frame.u_v] = r0
																mem64[stack + frame.v_v] = r1

																a0 = mem64[ws + ShellWs.outer_vid]
																t0 = mem64[stack + frame.v_v]
																t0 <<= 2
																a1 = mem32[a0 + t0]
																t0 = mem64[stack + frame.u_v]
																t0 <<= 2
																a2 = mem32[a0 + t0]
																a0 = mem64[ws + ShellWs.inner_vid]
																a3 = mem32[a0 + t0]
																t0 = mem64[stack + frame.v_v]
																t0 <<= 2
																a4 = mem32[a0 + t0]
																a5 = abi0.FaceTag.TOP
																a0 = mout
																invoke em.add_quad
																if r0 <s 0 then
																	mem64[stack + frame.res] = r0
																	break
																end
															end
														end
														i += 1
														t1 = mem64[stack + frame.n_he]
													end
												end

												// 10. Validate watertight invariants, volume reduction & bbox containment (prevents inner-cavity inversion)
												t0 = mem64[stack + frame.res]
												if t0 == abi0.REGI_OK then
													a0 = mout
													addr_stack @a1, frame.inv
													invoke em.compute_invariants
													addr_stack @i, frame.inv
													t0 = mem32[i + abi0.MeshInvariants.watertight]
													if t0 == 1 then
														t0 = mem32[i + abi0.MeshInvariants.nm_edges]
														t1 = mem32[i + abi0.MeshInvariants.b_edges]
														t0 |= t1
														if t0 == 0 then
															a0 = mem64[i + abi0.MeshInvariants.volume]
															movi @a1, fm.F64_ZERO
															r0 = f64_cmp_lt(a1, a0)
															if r0 == 0 then
																t0 = abi0.REGI_ERR_INVAL
																mem64[stack + frame.res] = t0
															else
																// Require out_inv.volume < src_inv.volume
																a0 = mem64[i + abi0.MeshInvariants.volume]
																addr_stack @a2, frame.src_inv
																a1 = mem64[a2 + abi0.MeshInvariants.volume]
																r0 = f64_cmp_lt(a0, a1)
																if r0 == 0 then
																	t0 = abi0.REGI_ERR_INVAL
																	mem64[stack + frame.res] = t0
																else
																	// Require out_inv.bbox contained within src_inv.bbox +/- 1e-6 on all 6 faces
																	// min_x >= src.min_x - 1e-6
																	addr_stack @a2, frame.src_inv
																	a0 = mem64[a2 + abi0.MeshInvariants.bbox_min_x]
																	movi @a1, F64_1E_6
																	r0 = f64_sub(a0, a1)
																	a1 = r0
																	a0 = mem64[i + abi0.MeshInvariants.bbox_min_x]
																	r0 = f64_cmp_lt(a0, a1)
																	if r0 ~= 0 then
																		t0 = abi0.REGI_ERR_INVAL
																		mem64[stack + frame.res] = t0
																	end
																	// max_x <= src.max_x + 1e-6
																	t0 = mem64[stack + frame.res]
																	if t0 == abi0.REGI_OK then
																		addr_stack @a2, frame.src_inv
																		a0 = mem64[a2 + abi0.MeshInvariants.bbox_max_x]
																		movi @a1, F64_1E_6
																		r0 = f64_add(a0, a1)
																		a1 = r0
																		a0 = mem64[i + abi0.MeshInvariants.bbox_max_x]
																		r0 = f64_cmp_lt(a1, a0)
																		if r0 ~= 0 then
																			t0 = abi0.REGI_ERR_INVAL
																			mem64[stack + frame.res] = t0
																		end
																	end
																	// min_y >= src.min_y - 1e-6
																	t0 = mem64[stack + frame.res]
																	if t0 == abi0.REGI_OK then
																		addr_stack @a2, frame.src_inv
																		a0 = mem64[a2 + abi0.MeshInvariants.bbox_min_y]
																		movi @a1, F64_1E_6
																		r0 = f64_sub(a0, a1)
																		a1 = r0
																		a0 = mem64[i + abi0.MeshInvariants.bbox_min_y]
																		r0 = f64_cmp_lt(a0, a1)
																		if r0 ~= 0 then
																			t0 = abi0.REGI_ERR_INVAL
																			mem64[stack + frame.res] = t0
																		end
																	end
																	// max_y <= src.max_y + 1e-6
																	t0 = mem64[stack + frame.res]
																	if t0 == abi0.REGI_OK then
																		addr_stack @a2, frame.src_inv
																		a0 = mem64[a2 + abi0.MeshInvariants.bbox_max_y]
																		movi @a1, F64_1E_6
																		r0 = f64_add(a0, a1)
																		a1 = r0
																		a0 = mem64[i + abi0.MeshInvariants.bbox_max_y]
																		r0 = f64_cmp_lt(a1, a0)
																		if r0 ~= 0 then
																			t0 = abi0.REGI_ERR_INVAL
																			mem64[stack + frame.res] = t0
																		end
																	end
																	// min_z >= src.min_z - 1e-6
																	t0 = mem64[stack + frame.res]
																	if t0 == abi0.REGI_OK then
																		addr_stack @a2, frame.src_inv
																		a0 = mem64[a2 + abi0.MeshInvariants.bbox_min_z]
																		movi @a1, F64_1E_6
																		r0 = f64_sub(a0, a1)
																		a1 = r0
																		a0 = mem64[i + abi0.MeshInvariants.bbox_min_z]
																		r0 = f64_cmp_lt(a0, a1)
																		if r0 ~= 0 then
																			t0 = abi0.REGI_ERR_INVAL
																			mem64[stack + frame.res] = t0
																		end
																	end
																	// max_z <= src.max_z + 1e-6
																	t0 = mem64[stack + frame.res]
																	if t0 == abi0.REGI_OK then
																		addr_stack @a2, frame.src_inv
																		a0 = mem64[a2 + abi0.MeshInvariants.bbox_max_z]
																		movi @a1, F64_1E_6
																		r0 = f64_add(a0, a1)
																		a1 = r0
																		a0 = mem64[i + abi0.MeshInvariants.bbox_max_z]
																		r0 = f64_cmp_lt(a1, a0)
																		if r0 ~= 0 then
																			t0 = abi0.REGI_ERR_INVAL
																			mem64[stack + frame.res] = t0
																		end
																	end
																end
															end
														else
															t0 = abi0.REGI_ERR_INVAL
															mem64[stack + frame.res] = t0
														end
													else
														t0 = abi0.REGI_ERR_INVAL
														mem64[stack + frame.res] = t0
													end
												end

												t0 = mem64[stack + frame.res]
												if t0 ~= abi0.REGI_OK then
													a0 = mout
													invoke em.free
												end
											end
										end

										// Free ShellWs slab
										a0 = mem64[ws + ShellWs.base]
										a1 = mem64[ws + ShellWs.map_bytes]
										invoke vm.free
										r0 = mem64[stack + frame.res]
									end
								end
							end
						end
					end
				end
			end
		end
		ret
	end

end
