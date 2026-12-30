// src/l3_domain/remesh.asm — Layer 3: Manifold-Preserving Garland-Heckbert Edge-Collapse QEM Decimation
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, std/{mem,os/vm}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Computes exact 4x4 symmetric Garland-Heckbert face-plane quadrics Q_v (10 f64s/vertex), prioritizes
// edges in a dynamic binary min-heap, and enforces the exact 2-manifold Link Condition
// (shared_tris == 2, |N(u) \cap N(v)| == 2, no duplicate opposite face) + no triangle normal inversion
// before every collapse so closed meshes stay 100% watertight manifold (WT=1, NM=0, B=0) with zero 16^3 cap!

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/mem.hydro" as mem
import "std/os/vm.asm" as vm

REMESH_F64_HALF    = 0x3FE0000000000000     // 0.5
REMESH_F64_1P5     = 0x3FF8000000000000     // 1.5
REMESH_F64_EPS     = 0x3E112E0BE826D695     // 1e-9
REMESH_F64_DET_EPS = 0x3D719799812DEA11     // 1e-12
REMESH_F64_N2_EPS  = 0x3C32725DD1D243AB     // 1e-18
REMESH_F64_COS2    = 0x3F847AE147AE147B     // 0.01 (cos(theta) > 0.1 => no fold-over!)
REMESH_F64_INF     = 0x43E0000000000000
REMESH_MAX_DEG     = 64

// ---- Working Structs (Dynamic mmap, Zero Fixed Grid Cap) ----

// Symmetric 4x4 Garland-Heckbert quadric (10 f64s packed into 128 B slot)
struct Qem4, layout=c
	q00: u64                                // +0
	q01: u64                                // +8
	q02: u64                                // +16
	q03: u64                                // +24
	q11: u64                                // +32
	q12: u64                                // +40
	q13: u64                                // +48
	q22: u64                                // +56
	q23: u64                                // +64
	q33: u64                                // +72
	_p:  u64[6]                             // +80..127
end
assert Qem4.SIZE == 128

// Working vertex (32 B)
struct DecimVert, layout=c
	x:     u64                              // +0
	y:     u64                              // +8
	z:     u64                              // +16
	alive: u32                              // +24 (1=alive, 0=dead/unreferenced)
	ver:   u32                              // +28 (version counter; reused as new_vid on emit)
end
assert DecimVert.SIZE == 32

// Working triangle (16 B)
struct DecimTri, layout=c
	v0:    u32                              // +0
	v1:    u32                              // +4
	v2:    u32                              // +8
	tag:   u16                              // +12
	alive: u16                              // +14
end
assert DecimTri.SIZE == 16

// Vertex->Triangle incidence linked-list pool node (8 B)
struct AdjNode, layout=c
	tri_id: u32                             // +0
	next:   u32                             // +4 (0xFFFFFFFF = end)
end
assert AdjNode.SIZE == 8

// Min-heap candidate edge entry (32 B)
struct HeapEdge, layout=c
	cost: u64                               // +0  f64 QEM error cost
	u:    u32                               // +8
	v:    u32                               // +12
	vu:   u32                               // +16 version of u at push time
	vv:   u32                               // +20 version of v at push time
	_pad: u64                               // +24
end
assert HeapEdge.SIZE == 32

// Decimation working context (128 B on stack)
struct DecimCtx, layout=c
	verts_p:  u64                           // +0
	quads_p:  u64                           // +8
	tris_p:   u64                           // +16
	vhead_p:  u64                           // +24
	adj_p:    u64                           // +32
	heap_p:   u64                           // +40
	heap_cap: u64                           // +48
	heap_len: u64                           // +56
	buf_p:    u64                           // +64
	buf_sz:   u64                           // +72
	vc:       u64                           // +80
	tc:       u64                           // +88
	max_len2: u64                           // +96
	max_err:  u64                           // +104
	alive_tc: u64                           // +112
	_pad:     u64                           // +120
end
assert DecimCtx.SIZE == 128

// ---- Contracts ----

// _rm_qem_add_plane(arg0=*Qem4 q, arg1=*Vec3 pt, arg2=*Vec3 unit_n)
contract _rm_qem_add_plane
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

// _rm_qem_eval_pt(arg0=*Qem4 q, arg1=*Vec3 pt) -> ret0=err_f64 (>= 0.0)
contract _rm_qem_eval_pt
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

// _rm_qem_eval_edge(arg0=*Qem4 qu, arg1=*Qem4 qv, arg2=*Vec3 pu, arg3=*Vec3 pv, arg4=*Vec3 out_p) -> ret0=cost_f64
contract _rm_qem_eval_edge
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// _rm_dist2(arg0=*Vec3 a, arg1=*Vec3 b) -> ret0=dist2_f64
contract _rm_dist2
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// _rm_heap_push(arg0=*DecimCtx ctx, arg1=*HeapEdge entry)
contract _rm_heap_push
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

// _rm_heap_pop(arg0=*DecimCtx ctx, arg1=*HeapEdge out_entry) -> ret0=1|0
contract _rm_heap_pop
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

// _rm_tri_normal_ok(arg0=*DecimCtx ctx, arg1=tri_id, arg2=rep_vid, arg3=*Vec3 new_p) -> ret0=1|0
contract _rm_tri_normal_ok
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// _rm_can_collapse(arg0=*DecimCtx ctx, arg1=u, arg2=v, arg3=*Vec3 new_p) -> ret0=1|0
contract _rm_can_collapse
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1280
	stack_net 0
end

// _rm_push_edge_if_ok(arg0=*DecimCtx ctx, arg1=u, arg2=v)
contract _rm_push_edge_if_ok
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 1280
	stack_net 0
end

// remesh_decimate_qem(arg0=*EditMesh src, arg1=*EditMesh dst, arg2=cell_size_f64) -> ret0=REGI_OK|err
contract decimate_qem
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
	stack_net 0
end

region text

// ---- 1. Exact 4x4 Symmetric Garland-Heckbert Plane Quadric Helpers ----

align 4
_rm_dist2:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, locals(acc: u64), align 16
			let pa @ abi.s0, pb @ abi.s1
			pa = a0
			pb = a1

			a0 = mem64[pa + 0]
			a1 = mem64[pb + 0]
			invoke fm.sub
			a0 := r0
			a1 = r0
			invoke fm.mul
			mem64[stack + frame.acc] = r0

			a0 = mem64[pa + 8]
			a1 = mem64[pb + 8]
			invoke fm.sub
			a0 := r0
			a1 = r0
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0

			a0 = mem64[pa + 16]
			a1 = mem64[pb + 16]
			invoke fm.sub
			a0 := r0
			a1 = r0
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
		end
		ret
	end

// _rm_qem_add_plane(arg0=*Qem4 q, arg1=*Vec3 pt, arg2=*Vec3 unit_n)
align 4
_rm_qem_add_plane:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(pd: u64), align 16
			let qp @ abi.s0, pp @ abi.s1, np @ abi.s2
			qp = a0
			pp = a1
			np = a2

			// d = -dot(n, pt)
			a0 = np
			a1 = pp
			invoke fm.vec3_dot
			a0 := r0
			invoke fm.neg
			mem64[stack + frame.pd] = r0

			// q00 += nx*nx
			a0 = mem64[np + 0]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q00]
			invoke fm.add
			mem64[qp + Qem4.q00] = r0

			// q01 += nx*ny
			a0 = mem64[np + 0]
			a1 = mem64[np + 8]
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q01]
			invoke fm.add
			mem64[qp + Qem4.q01] = r0

			// q02 += nx*nz
			a0 = mem64[np + 0]
			a1 = mem64[np + 16]
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q02]
			invoke fm.add
			mem64[qp + Qem4.q02] = r0

			// q03 += nx*d
			a0 = mem64[np + 0]
			a1 = mem64[stack + frame.pd]
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q03]
			invoke fm.add
			mem64[qp + Qem4.q03] = r0

			// q11 += ny*ny
			a0 = mem64[np + 8]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q11]
			invoke fm.add
			mem64[qp + Qem4.q11] = r0

			// q12 += ny*nz
			a0 = mem64[np + 8]
			a1 = mem64[np + 16]
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q12]
			invoke fm.add
			mem64[qp + Qem4.q12] = r0

			// q13 += ny*d
			a0 = mem64[np + 8]
			a1 = mem64[stack + frame.pd]
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q13]
			invoke fm.add
			mem64[qp + Qem4.q13] = r0

			// q22 += nz*nz
			a0 = mem64[np + 16]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q22]
			invoke fm.add
			mem64[qp + Qem4.q22] = r0

			// q23 += nz*d
			a0 = mem64[np + 16]
			a1 = mem64[stack + frame.pd]
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q23]
			invoke fm.add
			mem64[qp + Qem4.q23] = r0

			// q33 += d*d
			a0 = mem64[stack + frame.pd]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q33]
			invoke fm.add
			mem64[qp + Qem4.q33] = r0
		end
		ret
	end

// _rm_qem_eval_pt(arg0=*Qem4 q, arg1=*Vec3 pt) -> ret0=max(v^T Q v, 0.0)
align 4
_rm_qem_eval_pt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, locals(acc: u64, tmp: u64), align 16
			let qp @ abi.s0, pp @ abi.s1
			qp = a0
			pp = a1

			// q00*x*x
			a0 = mem64[pp + 0]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q00]
			invoke fm.mul
			mem64[stack + frame.acc] = r0

			// 2*q01*x*y
			a0 = mem64[pp + 0]
			a1 = mem64[pp + 8]
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q01]
			invoke fm.mul
			a0 := r0
			a1 = r0
			invoke fm.add
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0

			// 2*q02*x*z
			a0 = mem64[pp + 0]
			a1 = mem64[pp + 16]
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q02]
			invoke fm.mul
			a0 := r0
			a1 = r0
			invoke fm.add
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0

			// 2*q03*x
			a0 = mem64[pp + 0]
			a1 = mem64[qp + Qem4.q03]
			invoke fm.mul
			a0 := r0
			a1 = r0
			invoke fm.add
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0

			// q11*y*y
			a0 = mem64[pp + 8]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q11]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0

			// 2*q12*y*z
			a0 = mem64[pp + 8]
			a1 = mem64[pp + 16]
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q12]
			invoke fm.mul
			a0 := r0
			a1 = r0
			invoke fm.add
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0

			// 2*q13*y
			a0 = mem64[pp + 8]
			a1 = mem64[qp + Qem4.q13]
			invoke fm.mul
			a0 := r0
			a1 = r0
			invoke fm.add
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0

			// q22*z*z
			a0 = mem64[pp + 16]
			a1 = a0
			invoke fm.mul
			a0 := r0
			a1 = mem64[qp + Qem4.q22]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0

			// 2*q23*z
			a0 = mem64[pp + 16]
			a1 = mem64[qp + Qem4.q23]
			invoke fm.mul
			a0 := r0
			a1 = r0
			invoke fm.add
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0

			// + q33, clamp >= 0.0
			a0 = mem64[qp + Qem4.q33]
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			a0 := r0
			a1 = 0
			invoke fm.max
		end
		ret
	end

// _rm_qem_eval_edge(arg0=*Qem4 qu, arg1=*Qem4 qv, arg2=*Vec3 pu, arg3=*Vec3 pv, arg4=*Vec3 out_p) -> ret0=cost_f64
align 4
_rm_qem_eval_edge:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(qs: u8[128], mid: u8[24], opt: u8[24], c00: u64, c01: u64, c02: u64, c11: u64, c12: u64, c22: u64, det: u64, r0v: u64, r1v: u64, r2v: u64, best_e: u64, tmp: u64, elen2: u64), align 16
			let qu @ abi.s0, qv @ abi.s1, pu @ abi.s2, pv @ abi.s3, outp @ abi.s4
			qu = a0
			qv = a1
			pu = a2
			pv = a3
			outp = a4

			// Qsum = qu + qv (10 f64s)
			t0 = 0
			mem64[stack + frame.tmp] = t0
			while t0 <u 80 do
				a0 = mem64[qu + t0]
				a1 = mem64[qv + t0]
				invoke fm.add
				t0 = mem64[stack + frame.tmp]
				addr_stack @t1, frame.qs
				mem64[t1 + t0] = r0
				t0 += 8
				mem64[stack + frame.tmp] = t0
			end

			// edge_len2 = ||pu - pv||^2
			a0 = pu
			a1 = pv
			invoke _rm_dist2
			mem64[stack + frame.elen2] = r0

			// mid = 0.5 * (pu + pv)
			a0 = mem64[pu + 0]
			a1 = mem64[pv + 0]
			invoke fm.add
			a0 := r0
			movi @a1, REMESH_F64_HALF
			invoke fm.mul
			addr_stack @t0, frame.mid
			mem64[t0 + 0] = r0

			a0 = mem64[pu + 8]
			a1 = mem64[pv + 8]
			invoke fm.add
			a0 := r0
			movi @a1, REMESH_F64_HALF
			invoke fm.mul
			addr_stack @t0, frame.mid
			mem64[t0 + 8] = r0

			a0 = mem64[pu + 16]
			a1 = mem64[pv + 16]
			invoke fm.add
			a0 := r0
			movi @a1, REMESH_F64_HALF
			invoke fm.mul
			addr_stack @t0, frame.mid
			mem64[t0 + 16] = r0

			// Evaluate candidate 1: mid (default best)
			addr_stack @a0, frame.qs
			addr_stack @a1, frame.mid
			invoke _rm_qem_eval_pt
			mem64[stack + frame.best_e] = r0
			a0 = outp
			addr_stack @a1, frame.mid
			a2 = 24
			invoke mem.copy

			// Evaluate candidate 2: pu
			addr_stack @a0, frame.qs
			a1 = pu
			invoke _rm_qem_eval_pt
			mem64[stack + frame.tmp] = r0
			a0 := r0
			a1 = mem64[stack + frame.best_e]
			invoke fm.cmp_lt
			if r0 ~= 0 then
				t0 = mem64[stack + frame.tmp]
				mem64[stack + frame.best_e] = t0
				a0 = outp
				a1 = pu
				a2 = 24
				invoke mem.copy
			end

			// Evaluate candidate 3: pv
			addr_stack @a0, frame.qs
			a1 = pv
			invoke _rm_qem_eval_pt
			mem64[stack + frame.tmp] = r0
			a0 := r0
			a1 = mem64[stack + frame.best_e]
			invoke fm.cmp_lt
			if r0 ~= 0 then
				t0 = mem64[stack + frame.tmp]
				mem64[stack + frame.best_e] = t0
				a0 = outp
				a1 = pv
				a2 = 24
				invoke mem.copy
			end

			// Candidate 4: Exact 3x3 symmetric QEM minimizer A * p = -b via cofactors
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q11]
			a1 = mem64[t0 + Qem4.q22]
			invoke fm.mul
			mem64[stack + frame.tmp] = r0
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q12]
			a1 = a0
			invoke fm.mul
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			invoke fm.sub
			mem64[stack + frame.c00] = r0

			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q02]
			a1 = mem64[t0 + Qem4.q12]
			invoke fm.mul
			mem64[stack + frame.tmp] = r0
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q01]
			a1 = mem64[t0 + Qem4.q22]
			invoke fm.mul
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			invoke fm.sub
			mem64[stack + frame.c01] = r0

			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q01]
			a1 = mem64[t0 + Qem4.q12]
			invoke fm.mul
			mem64[stack + frame.tmp] = r0
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q02]
			a1 = mem64[t0 + Qem4.q11]
			invoke fm.mul
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			invoke fm.sub
			mem64[stack + frame.c02] = r0

			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q00]
			a1 = mem64[t0 + Qem4.q22]
			invoke fm.mul
			mem64[stack + frame.tmp] = r0
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q02]
			a1 = a0
			invoke fm.mul
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			invoke fm.sub
			mem64[stack + frame.c11] = r0

			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q01]
			a1 = mem64[t0 + Qem4.q02]
			invoke fm.mul
			mem64[stack + frame.tmp] = r0
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q00]
			a1 = mem64[t0 + Qem4.q12]
			invoke fm.mul
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			invoke fm.sub
			mem64[stack + frame.c12] = r0

			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q00]
			a1 = mem64[t0 + Qem4.q11]
			invoke fm.mul
			mem64[stack + frame.tmp] = r0
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q01]
			a1 = a0
			invoke fm.mul
			a1 = r0
			a0 = mem64[stack + frame.tmp]
			invoke fm.sub
			mem64[stack + frame.c22] = r0

			// det = q00*c00 + q01*c01 + q02*c02
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q00]
			a1 = mem64[stack + frame.c00]
			invoke fm.mul
			mem64[stack + frame.det] = r0
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q01]
			a1 = mem64[stack + frame.c01]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.det]
			invoke fm.add
			mem64[stack + frame.det] = r0
			addr_stack @t0, frame.qs
			a0 = mem64[t0 + Qem4.q02]
			a1 = mem64[stack + frame.c02]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.det]
			invoke fm.add
			mem64[stack + frame.det] = r0

			a0 := r0
			invoke fm.abs
			a0 := r0
			movi @a1, REMESH_F64_DET_EPS
			invoke fm.cmp_gt
			if r0 ~= 0 then
				// rhs = (-q03, -q13, -q23)
				addr_stack @t0, frame.qs
				a0 = mem64[t0 + Qem4.q03]
				invoke fm.neg
				mem64[stack + frame.r0v] = r0
				addr_stack @t0, frame.qs
				a0 = mem64[t0 + Qem4.q13]
				invoke fm.neg
				mem64[stack + frame.r1v] = r0
				addr_stack @t0, frame.qs
				a0 = mem64[t0 + Qem4.q23]
				invoke fm.neg
				mem64[stack + frame.r2v] = r0

				// opt.x = (c00*r0 + c01*r1 + c02*r2) / det
				a0 = mem64[stack + frame.c00]
				a1 = mem64[stack + frame.r0v]
				invoke fm.mul
				mem64[stack + frame.tmp] = r0
				a0 = mem64[stack + frame.c01]
				a1 = mem64[stack + frame.r1v]
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				invoke fm.add
				mem64[stack + frame.tmp] = r0
				a0 = mem64[stack + frame.c02]
				a1 = mem64[stack + frame.r2v]
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				invoke fm.add
				a0 := r0
				a1 = mem64[stack + frame.det]
				invoke fm.div
				addr_stack @t0, frame.opt
				mem64[t0 + 0] = r0

				// opt.y = (c01*r0 + c11*r1 + c12*r2) / det
				a0 = mem64[stack + frame.c01]
				a1 = mem64[stack + frame.r0v]
				invoke fm.mul
				mem64[stack + frame.tmp] = r0
				a0 = mem64[stack + frame.c11]
				a1 = mem64[stack + frame.r1v]
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				invoke fm.add
				mem64[stack + frame.tmp] = r0
				a0 = mem64[stack + frame.c12]
				a1 = mem64[stack + frame.r2v]
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				invoke fm.add
				a0 := r0
				a1 = mem64[stack + frame.det]
				invoke fm.div
				addr_stack @t0, frame.opt
				mem64[t0 + 8] = r0

				// opt.z = (c02*r0 + c12*r1 + c22*r2) / det
				a0 = mem64[stack + frame.c02]
				a1 = mem64[stack + frame.r0v]
				invoke fm.mul
				mem64[stack + frame.tmp] = r0
				a0 = mem64[stack + frame.c12]
				a1 = mem64[stack + frame.r1v]
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				invoke fm.add
				mem64[stack + frame.tmp] = r0
				a0 = mem64[stack + frame.c22]
				a1 = mem64[stack + frame.r2v]
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.tmp]
				invoke fm.add
				a0 := r0
				a1 = mem64[stack + frame.det]
				invoke fm.div
				addr_stack @t0, frame.opt
				mem64[t0 + 16] = r0

				// Accept opt only if within edge_len of midpoint (prevents ill-conditioned spikes!)
				addr_stack @a0, frame.opt
				addr_stack @a1, frame.mid
				invoke _rm_dist2
				a0 := r0
				a1 = mem64[stack + frame.elen2]
				invoke fm.cmp_le
				if r0 ~= 0 then
					addr_stack @a0, frame.qs
					addr_stack @a1, frame.opt
					invoke _rm_qem_eval_pt
					mem64[stack + frame.tmp] = r0
					a0 := r0
					a1 = mem64[stack + frame.best_e]
					invoke fm.cmp_lt
					if r0 ~= 0 then
						t0 = mem64[stack + frame.tmp]
						mem64[stack + frame.best_e] = t0
						a0 = outp
						addr_stack @a1, frame.opt
						a2 = 24
						invoke mem.copy
					end
				end
			end

			r0 = mem64[stack + frame.best_e]
		end
		ret
	end

// ---- 2. Dynamic Binary Min-Heap of Candidate Edges ----

align 4
_rm_heap_push:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(tmp: u8[32]), align 16
			let ctx @ abi.s0, i @ abi.s1, p @ abi.s2
			ctx = a0
			t0 = mem64[ctx + DecimCtx.heap_len]
			t1 = mem64[ctx + DecimCtx.heap_cap]
			if t0 <u t1 then
				i = t0
				t0 += 1
				mem64[ctx + DecimCtx.heap_len] = t0

				// Copy entry to heap[i]
				a0 = i
				a0 <<= 5
				t0 = mem64[ctx + DecimCtx.heap_p]
				a0 += t0
				a2 = HeapEdge.SIZE
				invoke mem.copy

				// Sift up
				while i >u 0 do
					p = i
					p -= 1
					p >>= 1
					t0 = mem64[ctx + DecimCtx.heap_p]
					a0 = i
					a0 <<= 5
					a0 += t0
					a0 = mem64[a0 + HeapEdge.cost]
					a1 = p
					a1 <<= 5
					a1 += t0
					a1 = mem64[a1 + HeapEdge.cost]
					invoke fm.cmp_lt
					if r0 == 0 then
						break
					end
					// Swap heap[i] and heap[p]
					addr_stack @a0, frame.tmp
					t0 = mem64[ctx + DecimCtx.heap_p]
					a1 = i
					a1 <<= 5
					a1 += t0
					a2 = HeapEdge.SIZE
					invoke mem.copy

					t0 = mem64[ctx + DecimCtx.heap_p]
					a0 = i
					a0 <<= 5
					a0 += t0
					a1 = p
					a1 <<= 5
					a1 += t0
					a2 = HeapEdge.SIZE
					invoke mem.copy

					t0 = mem64[ctx + DecimCtx.heap_p]
					a0 = p
					a0 <<= 5
					a0 += t0
					addr_stack @a1, frame.tmp
					a2 = HeapEdge.SIZE
					invoke mem.copy

					i = p
				end
			end
		end
		ret
	end

align 4
_rm_heap_pop:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tmp: u8[32]), align 16
			let ctx @ abi.s0, i @ abi.s1, n @ abi.s2, best @ abi.s3
			ctx = a0
			n = mem64[ctx + DecimCtx.heap_len]
			if n == 0 then
				r0 = 0
			else
				// Copy heap[0] -> out_entry
				a0 = a1
				a1 = mem64[ctx + DecimCtx.heap_p]
				a2 = HeapEdge.SIZE
				invoke mem.copy

				n -= 1
				mem64[ctx + DecimCtx.heap_len] = n
				if n >u 0 then
					// Move heap[n] -> heap[0]
					a0 = mem64[ctx + DecimCtx.heap_p]
					a1 = n
					a1 <<= 5
					a1 += a0
					a2 = HeapEdge.SIZE
					invoke mem.copy

					// Sift down
					i = 0
					while i <u n do
						best = i
						t0 = i
						t0 <<= 1
						t0 += 1                             // left = 2*i + 1
						if t0 <u n then
							t1 = mem64[ctx + DecimCtx.heap_p]
							a0 = t0
							a0 <<= 5
							a0 += t1
							a0 = mem64[a0 + HeapEdge.cost]
							a1 = best
							a1 <<= 5
							a1 += t1
							a1 = mem64[a1 + HeapEdge.cost]
							invoke fm.cmp_lt
							if r0 ~= 0 then
								best = i
								best <<= 1
								best += 1
							end
						end
						t0 = i
						t0 <<= 1
						t0 += 2                             // right = 2*i + 2
						if t0 <u n then
							t1 = mem64[ctx + DecimCtx.heap_p]
							a0 = t0
							a0 <<= 5
							a0 += t1
							a0 = mem64[a0 + HeapEdge.cost]
							a1 = best
							a1 <<= 5
							a1 += t1
							a1 = mem64[a1 + HeapEdge.cost]
							invoke fm.cmp_lt
							if r0 ~= 0 then
								best = i
								best <<= 1
								best += 2
							end
						end

						if best == i then
							break
						end
						// Swap heap[i] and heap[best]
						addr_stack @a0, frame.tmp
						t0 = mem64[ctx + DecimCtx.heap_p]
						a1 = i
						a1 <<= 5
						a1 += t0
						a2 = HeapEdge.SIZE
						invoke mem.copy

						t0 = mem64[ctx + DecimCtx.heap_p]
						a0 = i
						a0 <<= 5
						a0 += t0
						a1 = best
						a1 <<= 5
						a1 += t0
						a2 = HeapEdge.SIZE
						invoke mem.copy

						t0 = mem64[ctx + DecimCtx.heap_p]
						a0 = best
						a0 <<= 5
						a0 += t0
						addr_stack @a1, frame.tmp
						a2 = HeapEdge.SIZE
						invoke mem.copy

						i = best
					end
				end
				r0 = 1
			end
		end
		ret
	end

// ---- 3. Link-Condition & No-Normal-Inversion Manifold Collapse Guard ----

// _rm_tri_normal_ok(arg0=*DecimCtx ctx, arg1=tri_id, arg2=rep_vid, arg3=*Vec3 new_p) -> ret0=1 ok / 0 inverted or degenerate
align 4
_rm_tri_normal_ok:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(p0: u8[24], p1: u8[24], p2: u8[24], e1: u8[24], e2: u8[24], n_old: u8[24], n_new: u8[24], len2_old: u64, len2_new: u64, dotv: u64, v0: u64, v1: u64, v2: u64), align 16
			let ctx @ abi.s0, tid @ abi.s1, repv @ abi.s2, newp @ abi.s3
			ctx = a0
			tid = a1
			repv = a2
			newp = a3

			a0 = tid
			a0 <<= 4
			t0 = mem64[ctx + DecimCtx.tris_p]
			a0 += t0
			t0 = mem32[a0 + DecimTri.v0]
			mem64[stack + frame.v0] = t0
			t0 = mem32[a0 + DecimTri.v1]
			mem64[stack + frame.v1] = t0
			t0 = mem32[a0 + DecimTri.v2]
			mem64[stack + frame.v2] = t0

			// Load old p0, p1, p2
			t1 = mem64[ctx + DecimCtx.verts_p]
			addr_stack @a0, frame.p0
			a1 = mem64[stack + frame.v0]
			a1 <<= 5
			a1 += t1
			a2 = 24
			invoke mem.copy

			t1 = mem64[ctx + DecimCtx.verts_p]
			addr_stack @a0, frame.p1
			a1 = mem64[stack + frame.v1]
			a1 <<= 5
			a1 += t1
			a2 = 24
			invoke mem.copy

			t1 = mem64[ctx + DecimCtx.verts_p]
			addr_stack @a0, frame.p2
			a1 = mem64[stack + frame.v2]
			a1 <<= 5
			a1 += t1
			a2 = 24
			invoke mem.copy

			// old_n = cross(p1 - p0, p2 - p0)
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
			addr_stack @a2, frame.n_old
			invoke fm.vec3_cross
			addr_stack @a0, frame.n_old
			a1 = a0
			invoke fm.vec3_dot
			mem64[stack + frame.len2_old] = r0

			// Replace repv corner with new_p
			t0 = mem64[stack + frame.v0]
			if t0 == repv then
				addr_stack @a0, frame.p0
				a1 = newp
				a2 = 24
				invoke mem.copy
			end
			t0 = mem64[stack + frame.v1]
			if t0 == repv then
				addr_stack @a0, frame.p1
				a1 = newp
				a2 = 24
				invoke mem.copy
			end
			t0 = mem64[stack + frame.v2]
			if t0 == repv then
				addr_stack @a0, frame.p2
				a1 = newp
				a2 = 24
				invoke mem.copy
			end

			// new_n = cross(p1' - p0', p2' - p0')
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
			addr_stack @a2, frame.n_new
			invoke fm.vec3_cross
			addr_stack @a0, frame.n_new
			a1 = a0
			invoke fm.vec3_dot
			mem64[stack + frame.len2_new] = r0

			// Reject degenerate zero-area triangle (len2_new <= 1e-18)
			a0 := r0
			movi @a1, REMESH_F64_N2_EPS
			invoke fm.cmp_gt
			if r0 ~= 0 then
				addr_stack @a0, frame.n_old
				addr_stack @a1, frame.n_new
				invoke fm.vec3_dot
				mem64[stack + frame.dotv] = r0

				// Require dot(old_n, new_n) > 0 AND dot^2 > 0.01 * len2_old * len2_new (cos > 0.1)
				a0 := r0
				a1 = 0
				invoke fm.cmp_gt
				if r0 ~= 0 then
					a0 = mem64[stack + frame.len2_old]
					a1 = mem64[stack + frame.len2_new]
					invoke fm.mul
					a0 := r0
					movi @a1, REMESH_F64_COS2
					invoke fm.mul
					mem64[stack + frame.len2_old] = r0
					a0 = mem64[stack + frame.dotv]
					a1 = a0
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.len2_old]
					invoke fm.cmp_gt
				end
			end
		end
		ret
	end

// _rm_can_collapse(arg0=*DecimCtx ctx, arg1=u, arg2=v, arg3=*Vec3 new_p) -> ret0=1 safe / 0 reject
align 4
_rm_can_collapse:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(nu: u32[64], nv: u32[64], n_u: u64, n_v: u64, shared: u64, opp0: u64, opp1: u64, ok: u64, cur: u64, tid: u64, c0: u64, c1: u64, c2: u64, i: u64, j: u64, common: u64, u_ab: u64, v_ab: u64), align 16
			let ctx @ abi.s0, u @ abi.s1, v @ abi.s2, newp @ abi.s3, tmpv @ abi.s4
			ctx = a0
			u = a1
			v = a2
			newp = a3
			t0 = 1
			mem64[stack + frame.ok] = t0

			// Never collapse a 4-triangle tetrahedron
			t0 = mem64[ctx + DecimCtx.alive_tc]
			if t0 <=u 4 then
				t0 = 0
				mem64[stack + frame.ok] = t0
			end

			// 1. Walk vhead[u]: collect unique 1-ring neighbors N(u) and count shared_tris with v
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				t0 = 0
				mem64[stack + frame.n_u] = t0
				mem64[stack + frame.shared] = t0
				movi @t0, 0xFFFFFFFF
				mem64[stack + frame.opp0] = t0
				mem64[stack + frame.opp1] = t0

				t0 = u
				t0 <<= 2
				t1 = mem64[ctx + DecimCtx.vhead_p]
				t0 = mem32[t1 + t0]
				mem64[stack + frame.cur] = t0
				movi @t1, 0xFFFFFFFF
				while t0 ~= t1 do
					a0 = t0
					a0 <<= 3
					a1 = mem64[ctx + DecimCtx.adj_p]
					a0 += a1
					a2 = mem32[a0 + AdjNode.tri_id]
					a3 = mem32[a0 + AdjNode.next]
					mem64[stack + frame.cur] = a3
					mem64[stack + frame.tid] = a2

					a0 = a2
					a0 <<= 4
					a1 = mem64[ctx + DecimCtx.tris_p]
					a0 += a1
					t0 = mem16[a0 + DecimTri.alive]
					if t0 ~= 0 then
						t0 = mem32[a0 + DecimTri.v0]
						mem64[stack + frame.c0] = t0
						t0 = mem32[a0 + DecimTri.v1]
						mem64[stack + frame.c1] = t0
						t0 = mem32[a0 + DecimTri.v2]
						mem64[stack + frame.c2] = t0

						// Check if this tri contains v (shared triangle!)
						a2 = 0
						t0 = mem64[stack + frame.c0]
						if t0 == v then
							a2 = 1
						end
						t0 = mem64[stack + frame.c1]
						if t0 == v then
							a2 = 1
						end
						t0 = mem64[stack + frame.c2]
						if t0 == v then
							a2 = 1
						end

						if a2 ~= 0 then
							// Find opposite vertex != u and != v
							tmpv = mem64[stack + frame.c0]
							if tmpv == u then
								tmpv = mem64[stack + frame.c1]
							elseif tmpv == v then
								tmpv = mem64[stack + frame.c1]
							end
							if tmpv == u then
								tmpv = mem64[stack + frame.c2]
							elseif tmpv == v then
								tmpv = mem64[stack + frame.c2]
							end
							t0 = mem64[stack + frame.shared]
							if t0 == 0 then
								mem64[stack + frame.opp0] = tmpv
							elseif t0 == 1 then
								mem64[stack + frame.opp1] = tmpv
							end
							t0 += 1
							mem64[stack + frame.shared] = t0
						end

						// Add the 2 vertices != u into nu[] (deduped)
						t0 = 0
						mem64[stack + frame.i] = t0
						while t0 <u 3 do
							if t0 == 0 then
								tmpv = mem64[stack + frame.c0]
							elseif t0 == 1 then
								tmpv = mem64[stack + frame.c1]
							else
								tmpv = mem64[stack + frame.c2]
							end
							if tmpv ~= u then
								a2 = 0
								a3 = mem64[stack + frame.n_u]
								addr_stack @a1, frame.nu
								a0 = 0
								while a0 <u a3 do
									t1 = a0
									t1 <<= 2
									t1 = mem32[a1 + t1]
									if t1 == tmpv then
										a2 = 1
										break
									end
									a0 += 1
								end
								if a2 == 0 then
									if a3 >=u REMESH_MAX_DEG then
										t1 = 0
										mem64[stack + frame.ok] = t1
										break
									end
									t1 = a3
									t1 <<= 2
									mem32[a1 + t1] = tmpv:32
									a3 += 1
									mem64[stack + frame.n_u] = a3
								end
							end
							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
						end
					end

					t0 = mem64[stack + frame.ok]
					if t0 == 0 then
						break
					end
					t0 = mem64[stack + frame.cur]
					movi @t1, 0xFFFFFFFF
				end

				// Require interior manifold edge: shared == 2 and opp0 != opp1
				t0 = mem64[stack + frame.shared]
				if t0 ~= 2 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				else
					t0 = mem64[stack + frame.opp0]
					t1 = mem64[stack + frame.opp1]
					if t0 == t1 then
						t0 = 0
						mem64[stack + frame.ok] = t0
					end
				end
			end

			// 2. Walk vhead[v]: collect unique 1-ring neighbors N(v)
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				t0 = 0
				mem64[stack + frame.n_v] = t0
				t0 = v
				t0 <<= 2
				t1 = mem64[ctx + DecimCtx.vhead_p]
				t0 = mem32[t1 + t0]
				mem64[stack + frame.cur] = t0
				movi @t1, 0xFFFFFFFF
				while t0 ~= t1 do
					a0 = t0
					a0 <<= 3
					a1 = mem64[ctx + DecimCtx.adj_p]
					a0 += a1
					a2 = mem32[a0 + AdjNode.tri_id]
					a3 = mem32[a0 + AdjNode.next]
					mem64[stack + frame.cur] = a3

					a0 = a2
					a0 <<= 4
					a1 = mem64[ctx + DecimCtx.tris_p]
					a0 += a1
					t0 = mem16[a0 + DecimTri.alive]
					if t0 ~= 0 then
						t0 = mem32[a0 + DecimTri.v0]
						mem64[stack + frame.c0] = t0
						t0 = mem32[a0 + DecimTri.v1]
						mem64[stack + frame.c1] = t0
						t0 = mem32[a0 + DecimTri.v2]
						mem64[stack + frame.c2] = t0

						t0 = 0
						mem64[stack + frame.i] = t0
						while t0 <u 3 do
							if t0 == 0 then
								tmpv = mem64[stack + frame.c0]
							elseif t0 == 1 then
								tmpv = mem64[stack + frame.c1]
							else
								tmpv = mem64[stack + frame.c2]
							end
							if tmpv ~= v then
								a2 = 0
								a3 = mem64[stack + frame.n_v]
								addr_stack @a1, frame.nv
								a0 = 0
								while a0 <u a3 do
									t1 = a0
									t1 <<= 2
									t1 = mem32[a1 + t1]
									if t1 == tmpv then
										a2 = 1
										break
									end
									a0 += 1
								end
								if a2 == 0 then
									if a3 >=u REMESH_MAX_DEG then
										t1 = 0
										mem64[stack + frame.ok] = t1
										break
									end
									t1 = a3
									t1 <<= 2
									mem32[a1 + t1] = tmpv:32
									a3 += 1
									mem64[stack + frame.n_v] = a3
								end
							end
							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
						end
					end

					t0 = mem64[stack + frame.ok]
					if t0 == 0 then
						break
					end
					t0 = mem64[stack + frame.cur]
					movi @t1, 0xFFFFFFFF
				end
			end

			// 3. Link Condition: |N(u) \cap N(v)| == 2!
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				t0 = 0
				mem64[stack + frame.common] = t0
				a0 = 0
				a1 = mem64[stack + frame.n_u]
				addr_stack @a2, frame.nu
				addr_stack @a3, frame.nv
				while a0 <u a1 do
					t0 = a0
					t0 <<= 2
					tmpv = mem32[a2 + t0]
					t0 = 0
					t1 = mem64[stack + frame.n_v]
					while t0 <u t1 do
						a4 = t0
						a4 <<= 2
						a4 = mem32[a3 + a4]
						if a4 == tmpv then
							a4 = mem64[stack + frame.common]
							a4 += 1
							mem64[stack + frame.common] = a4
							break
						end
						t0 += 1
					end
					a0 += 1
				end
				t0 = mem64[stack + frame.common]
				if t0 ~= 2 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end

			// 4. Edge Link Condition (no duplicate face (u, opp0, opp1)) + No Normal Inversion on all non-shared incident tris!
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				t0 = 0
				mem64[stack + frame.u_ab] = t0
				mem64[stack + frame.v_ab] = t0

				// Check non-shared triangles incident to u
				t0 = u
				t0 <<= 2
				t1 = mem64[ctx + DecimCtx.vhead_p]
				t0 = mem32[t1 + t0]
				mem64[stack + frame.cur] = t0
				movi @t1, 0xFFFFFFFF
				while t0 ~= t1 do
					a0 = t0
					a0 <<= 3
					a1 = mem64[ctx + DecimCtx.adj_p]
					a0 += a1
					a2 = mem32[a0 + AdjNode.tri_id]
					a3 = mem32[a0 + AdjNode.next]
					mem64[stack + frame.cur] = a3
					mem64[stack + frame.tid] = a2

					a0 = a2
					a0 <<= 4
					a1 = mem64[ctx + DecimCtx.tris_p]
					a0 += a1
					t0 = mem16[a0 + DecimTri.alive]
					if t0 ~= 0 then
						t0 = mem32[a0 + DecimTri.v0]
						mem64[stack + frame.c0] = t0
						t0 = mem32[a0 + DecimTri.v1]
						mem64[stack + frame.c1] = t0
						t0 = mem32[a0 + DecimTri.v2]
						mem64[stack + frame.c2] = t0

						a2 = 0
						t0 = mem64[stack + frame.c0]
						if t0 == v then
							a2 = 1
						end
						t0 = mem64[stack + frame.c1]
						if t0 == v then
							a2 = 1
						end
						t0 = mem64[stack + frame.c2]
						if t0 == v then
							a2 = 1
						end
						if a2 == 0 then
							// Check if this tri contains both opp0 and opp1
							a3 = 0
							a4 = 0
							tmpv = mem64[stack + frame.opp0]
							t0 = mem64[stack + frame.c0]
							if t0 == tmpv then
								a3 = 1
							end
							t0 = mem64[stack + frame.c1]
							if t0 == tmpv then
								a3 = 1
							end
							t0 = mem64[stack + frame.c2]
							if t0 == tmpv then
								a3 = 1
							end
							tmpv = mem64[stack + frame.opp1]
							t0 = mem64[stack + frame.c0]
							if t0 == tmpv then
								a4 = 1
							end
							t0 = mem64[stack + frame.c1]
							if t0 == tmpv then
								a4 = 1
							end
							t0 = mem64[stack + frame.c2]
							if t0 == tmpv then
								a4 = 1
							end
							a3 &= a4
							if a3 ~= 0 then
								t0 = 1
								mem64[stack + frame.u_ab] = t0
							end

							a0 = ctx
							a1 = mem64[stack + frame.tid]
							a2 = u
							a3 = newp
							invoke _rm_tri_normal_ok
							if r0 == 0 then
								t0 = 0
								mem64[stack + frame.ok] = t0
								break
							end
						end
					end

					t0 = mem64[stack + frame.cur]
					movi @t1, 0xFFFFFFFF
				end
			end

			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				// Check non-shared triangles incident to v
				t0 = v
				t0 <<= 2
				t1 = mem64[ctx + DecimCtx.vhead_p]
				t0 = mem32[t1 + t0]
				mem64[stack + frame.cur] = t0
				movi @t1, 0xFFFFFFFF
				while t0 ~= t1 do
					a0 = t0
					a0 <<= 3
					a1 = mem64[ctx + DecimCtx.adj_p]
					a0 += a1
					a2 = mem32[a0 + AdjNode.tri_id]
					a3 = mem32[a0 + AdjNode.next]
					mem64[stack + frame.cur] = a3
					mem64[stack + frame.tid] = a2

					a0 = a2
					a0 <<= 4
					a1 = mem64[ctx + DecimCtx.tris_p]
					a0 += a1
					t0 = mem16[a0 + DecimTri.alive]
					if t0 ~= 0 then
						t0 = mem32[a0 + DecimTri.v0]
						mem64[stack + frame.c0] = t0
						t0 = mem32[a0 + DecimTri.v1]
						mem64[stack + frame.c1] = t0
						t0 = mem32[a0 + DecimTri.v2]
						mem64[stack + frame.c2] = t0

						a2 = 0
						t0 = mem64[stack + frame.c0]
						if t0 == u then
							a2 = 1
						end
						t0 = mem64[stack + frame.c1]
						if t0 == u then
							a2 = 1
						end
						t0 = mem64[stack + frame.c2]
						if t0 == u then
							a2 = 1
						end
						if a2 == 0 then
							a3 = 0
							a4 = 0
							tmpv = mem64[stack + frame.opp0]
							t0 = mem64[stack + frame.c0]
							if t0 == tmpv then
								a3 = 1
							end
							t0 = mem64[stack + frame.c1]
							if t0 == tmpv then
								a3 = 1
							end
							t0 = mem64[stack + frame.c2]
							if t0 == tmpv then
								a3 = 1
							end
							tmpv = mem64[stack + frame.opp1]
							t0 = mem64[stack + frame.c0]
							if t0 == tmpv then
								a4 = 1
							end
							t0 = mem64[stack + frame.c1]
							if t0 == tmpv then
								a4 = 1
							end
							t0 = mem64[stack + frame.c2]
							if t0 == tmpv then
								a4 = 1
							end
							a3 &= a4
							if a3 ~= 0 then
								t0 = 1
								mem64[stack + frame.v_ab] = t0
							end

							a0 = ctx
							a1 = mem64[stack + frame.tid]
							a2 = v
							a3 = newp
							invoke _rm_tri_normal_ok
							if r0 == 0 then
								t0 = 0
								mem64[stack + frame.ok] = t0
								break
							end
						end
					end

					t0 = mem64[stack + frame.cur]
					movi @t1, 0xFFFFFFFF
				end

				t0 = mem64[stack + frame.u_ab]
				t1 = mem64[stack + frame.v_ab]
				t0 &= t1
				if t0 ~= 0 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end
			end

			r0 = mem64[stack + frame.ok]
		end
		ret
	end

// _rm_push_edge_if_ok(arg0=*DecimCtx ctx, arg1=u, arg2=v)
align 4
_rm_push_edge_if_ok:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(opt: u8[24], ent: u8[32], cost: u64), align 16
			let ctx @ abi.s0, u @ abi.s1, v @ abi.s2
			ctx = a0
			u = a1
			v = a2

			if u ~= v then
				t0 = mem64[ctx + DecimCtx.verts_p]
				a0 = u
				a0 <<= 5
				a0 += t0
				a1 = v
				a1 <<= 5
				a1 += t0
				invoke _rm_dist2
				a0 := r0
				a1 = mem64[ctx + DecimCtx.max_len2]
				invoke fm.cmp_le
				if r0 ~= 0 then
					t0 = mem64[ctx + DecimCtx.quads_p]
					a0 = u
					a0 <<= 7
					a0 += t0
					a1 = v
					a1 <<= 7
					a1 += t0
					t1 = mem64[ctx + DecimCtx.verts_p]
					a2 = u
					a2 <<= 5
					a2 += t1
					a3 = v
					a3 <<= 5
					a3 += t1
					addr_stack @a4, frame.opt
					invoke _rm_qem_eval_edge
					mem64[stack + frame.cost] = r0
					a0 := r0
					a1 = mem64[ctx + DecimCtx.max_err]
					invoke fm.cmp_le
					if r0 ~= 0 then
						addr_stack @a1, frame.ent
						t0 = mem64[stack + frame.cost]
						mem64[a1 + HeapEdge.cost] = t0
						mem32[a1 + HeapEdge.u] = u:32
						mem32[a1 + HeapEdge.v] = v:32
						t1 = mem64[ctx + DecimCtx.verts_p]
						t0 = u
						t0 <<= 5
						t0 += t1
						t0 = mem32[t0 + DecimVert.ver]
						mem32[a1 + HeapEdge.vu] = t0:32
						t0 = v
						t0 <<= 5
						t0 += t1
						t0 = mem32[t0 + DecimVert.ver]
						mem32[a1 + HeapEdge.vv] = t0:32
						a0 = ctx
						invoke _rm_heap_push
					end
				end
			end
		end
		ret
	end

// ---- 4. Public Garland-Heckbert Manifold-Preserving Edge-Collapse QEM Decimator ----

// remesh_decimate_qem(arg0=*EditMesh src, arg1=*EditMesh dst, arg2=cell_size_f64) -> ret0=REGI_OK|err
align 4
decimate_qem:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ctx: u8[128], edge: u8[32], new_p: u8[24], e1: u8[24], e2: u8[24], fn: u8[24], seen: u32[64], step: u64, off_q: u64, off_t: u64, off_vh: u64, off_adj: u64, off_h: u64, v0: u64, v1: u64, v2: u64, cur: u64, nxt: u64, n_seen: u64, rc: u64), align 16
			let src @ abi.s0, dst @ abi.s1, ctxp @ abi.s2, i @ abi.s3, adj_idx @ abi.s4
			src = a0
			dst = a1
			mem64[stack + frame.step] = a2
			addr_stack @ctxp, frame.ctx
			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0

			t0 = mem32[src + abi0.EditMesh.mat_rgba]
			mem32[dst + abi0.EditMesh.mat_rgba] = t0:32
			t0 = mem32[src + abi0.EditMesh.mat_mr]
			mem32[dst + abi0.EditMesh.mat_mr] = t0:32

			a0 = ctxp
			a1 = DecimCtx.SIZE
			invoke mem.zero

			t0 = mem32[src + abi0.EditMesh.vert_count]
			mem64[ctxp + DecimCtx.vc] = t0
			t1 = mem32[src + abi0.EditMesh.tri_count]
			mem64[ctxp + DecimCtx.tc] = t1
			mem64[ctxp + DecimCtx.alive_tc] = t1

			// Validate cell_size > 0.0 and finite (not 0, negative, NaN, or Inf)
			a0 = mem64[stack + frame.step]
			movi @a1, 0x7FF0000000000000
			if a0 == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif a0 >=u a1 then
				r0 = abi0.REGI_ERR_INVAL
			elseif t0 == 0 then
				r0 = abi0.REGI_OK
			elseif t1 == 0 then
				r0 = abi0.REGI_OK
			else
				// Thresholds derived from cell_size: max_len2 = (1.5 * step)^2, max_err = (0.5 * step)^2
				a0 = mem64[stack + frame.step]
				movi @a1, REMESH_F64_1P5
				invoke fm.mul
				a0 := r0
				a1 = r0
				invoke fm.mul
				mem64[ctxp + DecimCtx.max_len2] = r0

				a0 = mem64[stack + frame.step]
				movi @a1, REMESH_F64_HALF
				invoke fm.mul
				a0 := r0
				a1 = r0
				invoke fm.mul
				mem64[ctxp + DecimCtx.max_err] = r0

				// Compute single dynamic page-aligned mmap layout (zero 16^3 ceiling!)
				t0 = mem64[ctxp + DecimCtx.vc]
				a0 = t0
				a0 <<= 5                                    // verts: vc * 32 B
				a0 += 63
				a0 &= -64
				mem64[stack + frame.off_q] = a0

				a1 = t0
				a1 <<= 7                                    // quads: vc * 128 B
				a0 += a1
				mem64[stack + frame.off_t] = a0

				t1 = mem64[ctxp + DecimCtx.tc]
				a1 = t1
				a1 <<= 4                                    // tris: tc * 16 B
				a1 += 63
				a1 &= -64
				a0 += a1
				mem64[stack + frame.off_vh] = a0

				a1 = t0
				a1 <<= 2                                    // vhead: vc * 4 B
				a1 += 63
				a1 &= -64
				a0 += a1
				mem64[stack + frame.off_adj] = a0

				a1 = t1
				a1 <<= 1
				a1 += t1                                    // 3 * tc
				a1 <<= 3                                    // adj: 3 * tc * 8 B
				a1 += 63
				a1 &= -64
				a0 += a1
				mem64[stack + frame.off_h] = a0

				a2 = t1
				a2 <<= 4                                    // heap_cap = max(16 * tc, 256)
				if a2 <u 256 then
					a2 = 256
				end
				mem64[ctxp + DecimCtx.heap_cap] = a2
				a1 = a2
				a1 <<= 5                                    // heap: heap_cap * 32 B
				a0 += a1
				a0 += 4095
				movi @t0, 0xFFFFFFFFFFFFF000
				a0 &= t0
				mem64[ctxp + DecimCtx.buf_sz] = a0
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					mem64[ctxp + DecimCtx.buf_p] = r0
					mem64[ctxp + DecimCtx.verts_p] = r0
					t0 = mem64[stack + frame.off_q]
					t0 += r0
					mem64[ctxp + DecimCtx.quads_p] = t0
					t0 = mem64[stack + frame.off_t]
					t0 += r0
					mem64[ctxp + DecimCtx.tris_p] = t0
					t0 = mem64[stack + frame.off_vh]
					t0 += r0
					mem64[ctxp + DecimCtx.vhead_p] = t0
					t0 = mem64[stack + frame.off_adj]
					t0 += r0
					mem64[ctxp + DecimCtx.adj_p] = t0
					t0 = mem64[stack + frame.off_h]
					t0 += r0
					mem64[ctxp + DecimCtx.heap_p] = t0

					// Sentinel-fill vhead with 0xFFFFFFFF
					a0 = mem64[ctxp + DecimCtx.vhead_p]
					a1 = 0xFF
					a2 = mem64[ctxp + DecimCtx.vc]
					a2 <<= 2
					invoke mem.set

					// 1. Copy source vertex positions into working DecimVert array
					i = 0
					t1 = mem64[ctxp + DecimCtx.vc]
					while i <u t1 do
						a0 = i
						a0 <<= 5
						a1 = mem64[ctxp + DecimCtx.verts_p]
						a0 += a1
						t0 = i
						t0 <<= 3
						a2 = mem64[src + abi0.EditMesh.verts_x]
						a3 = mem64[a2 + t0]
						mem64[a0 + DecimVert.x] = a3
						a2 = mem64[src + abi0.EditMesh.verts_y]
						a3 = mem64[a2 + t0]
						mem64[a0 + DecimVert.y] = a3
						a2 = mem64[src + abi0.EditMesh.verts_z]
						a3 = mem64[a2 + t0]
						mem64[a0 + DecimVert.z] = a3
						i += 1
					end

					// 2. Copy triangles, build vertex->tri adjacency lists, and accumulate 4x4 face-plane quadrics!
					adj_idx = 0
					i = 0
					t1 = mem64[ctxp + DecimCtx.tc]
					while i <u t1 do
						t0 = i
						t0 <<= 2
						a0 = mem64[src + abi0.EditMesh.tris_i0]
						a1 = mem32[a0 + t0]
						mem64[stack + frame.v0] = a1
						a0 = mem64[src + abi0.EditMesh.tris_i1]
						a2 = mem32[a0 + t0]
						mem64[stack + frame.v1] = a2
						a0 = mem64[src + abi0.EditMesh.tris_i2]
						a3 = mem32[a0 + t0]
						mem64[stack + frame.v2] = a3
						a0 = mem64[src + abi0.EditMesh.tri_tags]
						t0 = i
						t0 <<= 1
						a4 = mem16[a0 + t0]

						// Store DecimTri[i]
						a0 = i
						a0 <<= 4
						t0 = mem64[ctxp + DecimCtx.tris_p]
						a0 += t0
						mem32[a0 + DecimTri.v0] = a1:32
						mem32[a0 + DecimTri.v1] = a2:32
						mem32[a0 + DecimTri.v2] = a3:32
						mem16[a0 + DecimTri.tag] = a4
						t0 = 1
						mem16[a0 + DecimTri.alive] = t0

						// Mark v0, v1, v2 alive and prepend incidence nodes to vhead[v0], vhead[v1], vhead[v2]
						a0 = mem64[ctxp + DecimCtx.verts_p]
						t0 = 1
						a1 <<= 5
						a1 += a0
						mem32[a1 + DecimVert.alive] = t0:32
						a2 <<= 5
						a2 += a0
						mem32[a2 + DecimVert.alive] = t0:32
						a3 <<= 5
						a3 += a0
						mem32[a3 + DecimVert.alive] = t0:32

						// Insert (i) into vhead[v0], vhead[v1], vhead[v2]
						a0 = mem64[ctxp + DecimCtx.vhead_p]
						a1 = mem64[ctxp + DecimCtx.adj_p]

						t0 = mem64[stack + frame.v0]
						t0 <<= 2
						a2 = mem32[a0 + t0]
						a3 = adj_idx
						a3 <<= 3
						a3 += a1
						mem32[a3 + AdjNode.tri_id] = i:32
						mem32[a3 + AdjNode.next] = a2:32
						mem32[a0 + t0] = adj_idx:32
						adj_idx += 1

						t0 = mem64[stack + frame.v1]
						t0 <<= 2
						a2 = mem32[a0 + t0]
						a3 = adj_idx
						a3 <<= 3
						a3 += a1
						mem32[a3 + AdjNode.tri_id] = i:32
						mem32[a3 + AdjNode.next] = a2:32
						mem32[a0 + t0] = adj_idx:32
						adj_idx += 1

						t0 = mem64[stack + frame.v2]
						t0 <<= 2
						a2 = mem32[a0 + t0]
						a3 = adj_idx
						a3 <<= 3
						a3 += a1
						mem32[a3 + AdjNode.tri_id] = i:32
						mem32[a3 + AdjNode.next] = a2:32
						mem32[a0 + t0] = adj_idx:32
						adj_idx += 1

						// Compute unit face normal fn = normalize(cross(p1 - p0, p2 - p0))
						t0 = mem64[ctxp + DecimCtx.verts_p]
						a1 = mem64[stack + frame.v1]
						a1 <<= 5
						a1 += t0
						a2 = mem64[stack + frame.v0]
						a2 <<= 5
						a2 += t0
						addr_stack @a0, frame.e1
						invoke fm.vec3_sub

						t0 = mem64[ctxp + DecimCtx.verts_p]
						a1 = mem64[stack + frame.v2]
						a1 <<= 5
						a1 += t0
						a2 = mem64[stack + frame.v0]
						a2 <<= 5
						a2 += t0
						addr_stack @a0, frame.e2
						invoke fm.vec3_sub

						addr_stack @a0, frame.e1
						addr_stack @a1, frame.e2
						addr_stack @a2, frame.fn
						invoke fm.vec3_cross
						addr_stack @a0, frame.fn
						addr_stack @a1, frame.fn
						invoke fm.vec3_norm
						a0 := r0
						movi @a1, REMESH_F64_EPS
						invoke fm.cmp_gt
						if r0 ~= 0 then
							// Add face plane quadric to Q[v0], Q[v1], Q[v2]
							a0 = mem64[stack + frame.v0]
							a0 <<= 7
							t0 = mem64[ctxp + DecimCtx.quads_p]
							a0 += t0
							a1 = mem64[stack + frame.v0]
							a1 <<= 5
							t0 = mem64[ctxp + DecimCtx.verts_p]
							a1 += t0
							addr_stack @a2, frame.fn
							invoke _rm_qem_add_plane

							a0 = mem64[stack + frame.v1]
							a0 <<= 7
							t0 = mem64[ctxp + DecimCtx.quads_p]
							a0 += t0
							a1 = mem64[stack + frame.v1]
							a1 <<= 5
							t0 = mem64[ctxp + DecimCtx.verts_p]
							a1 += t0
							addr_stack @a2, frame.fn
							invoke _rm_qem_add_plane

							a0 = mem64[stack + frame.v2]
							a0 <<= 7
							t0 = mem64[ctxp + DecimCtx.quads_p]
							a0 += t0
							a1 = mem64[stack + frame.v2]
							a1 <<= 5
							t0 = mem64[ctxp + DecimCtx.verts_p]
							a1 += t0
							addr_stack @a2, frame.fn
							invoke _rm_qem_add_plane
						end

						i += 1
						t1 = mem64[ctxp + DecimCtx.tc]
					end

					// 3. Seed min-heap with unique interior undirected edges (a < b on oriented half-edges)
					i = 0
					t1 = mem64[ctxp + DecimCtx.tc]
					while i <u t1 do
						a0 = i
						a0 <<= 4
						t0 = mem64[ctxp + DecimCtx.tris_p]
						a0 += t0
						t0 = mem32[a0 + DecimTri.v0]
						mem64[stack + frame.v0] = t0
						t0 = mem32[a0 + DecimTri.v1]
						mem64[stack + frame.v1] = t0
						t0 = mem32[a0 + DecimTri.v2]
						mem64[stack + frame.v2] = t0

						a1 = mem64[stack + frame.v0]
						a2 = mem64[stack + frame.v1]
						if a1 <u a2 then
							a0 = ctxp
							invoke _rm_push_edge_if_ok
						end
						a1 = mem64[stack + frame.v1]
						a2 = mem64[stack + frame.v2]
						if a1 <u a2 then
							a0 = ctxp
							invoke _rm_push_edge_if_ok
						end
						a1 = mem64[stack + frame.v2]
						a2 = mem64[stack + frame.v0]
						if a1 <u a2 then
							a0 = ctxp
							invoke _rm_push_edge_if_ok
						end

						i += 1
						t1 = mem64[ctxp + DecimCtx.tc]
					end

					// 4. Greedy Garland-Heckbert QEM Edge Collapse Loop (Link-Condition + No-Normal-Inversion!)
					while ctxp ~= 0 do
						a0 = ctxp
						addr_stack @a1, frame.edge
						invoke _rm_heap_pop
						if r0 == 0 then
							break
						end

						addr_stack @a0, frame.edge
						a1 = mem32[a0 + HeapEdge.u]
						a2 = mem32[a0 + HeapEdge.v]
						mem64[stack + frame.v0] = a1                // u
						mem64[stack + frame.v1] = a2                // v
						if a1 == a2 then
							continue
						end

						// Verify both endpoints are alive and versions match (lazy deletion of stale heap entries)
						t1 = mem64[ctxp + DecimCtx.verts_p]
						t0 = a1
						t0 <<= 5
						t0 += t1
						a3 = mem32[t0 + DecimVert.alive]
						if a3 == 0 then
							continue
						end
						a3 = mem32[t0 + DecimVert.ver]
						a4 = mem32[a0 + HeapEdge.vu]
						if a3 ~= a4 then
							continue
						end
						t0 = a2
						t0 <<= 5
						t0 += t1
						a3 = mem32[t0 + DecimVert.alive]
						if a3 == 0 then
							continue
						end
						a3 = mem32[t0 + DecimVert.ver]
						a4 = mem32[a0 + HeapEdge.vv]
						if a3 ~= a4 then
							continue
						end

						// Recompute optimal collapse position new_p & verify length/error thresholds
						a0 = mem64[stack + frame.v0]
						a0 <<= 5
						a0 += t1
						a1 = mem64[stack + frame.v1]
						a1 <<= 5
						a1 += t1
						invoke _rm_dist2
						a0 := r0
						a1 = mem64[ctxp + DecimCtx.max_len2]
						invoke fm.cmp_le
						if r0 == 0 then
							continue
						end

						t0 = mem64[ctxp + DecimCtx.quads_p]
						t1 = mem64[ctxp + DecimCtx.verts_p]
						a0 = mem64[stack + frame.v0]
						a0 <<= 7
						a0 += t0
						a1 = mem64[stack + frame.v1]
						a1 <<= 7
						a1 += t0
						a2 = mem64[stack + frame.v0]
						a2 <<= 5
						a2 += t1
						a3 = mem64[stack + frame.v1]
						a3 <<= 5
						a3 += t1
						addr_stack @a4, frame.new_p
						invoke _rm_qem_eval_edge
						a0 := r0
						a1 = mem64[ctxp + DecimCtx.max_err]
						invoke fm.cmp_le
						if r0 == 0 then
							continue
						end

						// Exact Link Condition + no triangle normal inversion guard!
						a0 = ctxp
						a1 = mem64[stack + frame.v0]
						a2 = mem64[stack + frame.v1]
						addr_stack @a3, frame.new_p
						invoke _rm_can_collapse
						if r0 == 0 then
							continue
						end

						// ---- Execute Collapse v -> u ----
						// Update pos[u] = new_p, ver[u] += 1, alive[v] = 0
						t1 = mem64[ctxp + DecimCtx.verts_p]
						a0 = mem64[stack + frame.v0]
						a0 <<= 5
						a0 += t1
						addr_stack @a1, frame.new_p
						a2 = 24
						invoke mem.copy

						t1 = mem64[ctxp + DecimCtx.verts_p]
						t0 = mem64[stack + frame.v0]
						t0 <<= 5
						t0 += t1
						a0 = mem32[t0 + DecimVert.ver]
						a0 += 1
						mem32[t0 + DecimVert.ver] = a0:32
						t0 = mem64[stack + frame.v1]
						t0 <<= 5
						t0 += t1
						a0 = 0
						mem32[t0 + DecimVert.alive] = a0:32

						// Q[u] += Q[v] (10 f64s)
						i = 0
						while i <u 80 do
							t1 = mem64[ctxp + DecimCtx.quads_p]
							a0 = mem64[stack + frame.v0]
							a0 <<= 7
							a0 += t1
							a0 = mem64[a0 + i]
							a1 = mem64[stack + frame.v1]
							a1 <<= 7
							a1 += t1
							a1 = mem64[a1 + i]
							invoke fm.add
							t1 = mem64[ctxp + DecimCtx.quads_p]
							a2 = mem64[stack + frame.v0]
							a2 <<= 7
							a2 += t1
							mem64[a2 + i] = r0
							i += 8
						end

						// Update triangles in vhead[v]: kill shared tris, redirect v->u & splice nodes onto vhead[u]!
						t0 = mem64[stack + frame.v1]
						t0 <<= 2
						t1 = mem64[ctxp + DecimCtx.vhead_p]
						a0 = mem32[t1 + t0]
						mem64[stack + frame.cur] = a0
						movi @a1, 0xFFFFFFFF
						mem32[t1 + t0] = a1:32
						while a0 ~= a1 do
							a2 = a0
							a2 <<= 3
							a3 = mem64[ctxp + DecimCtx.adj_p]
							a2 += a3
							a4 = mem32[a2 + AdjNode.tri_id]
							t0 = mem32[a2 + AdjNode.next]
							mem64[stack + frame.nxt] = t0

							t0 = a4
							t0 <<= 4
							t1 = mem64[ctxp + DecimCtx.tris_p]
							t0 += t1
							a1 = mem16[t0 + DecimTri.alive]
							if a1 ~= 0 then
								a1 = mem64[stack + frame.v0]
								t1 = 0
								a2 = mem32[t0 + DecimTri.v0]
								if a2 == a1 then
									t1 = 1
								end
								a2 = mem32[t0 + DecimTri.v1]
								if a2 == a1 then
									t1 = 1
								end
								a2 = mem32[t0 + DecimTri.v2]
								if a2 == a1 then
									t1 = 1
								end
								if t1 ~= 0 then
									// Shared triangle containing both u and v -> delete!
									t1 = 0
									mem16[t0 + DecimTri.alive] = t1
									t1 = mem64[ctxp + DecimCtx.alive_tc]
									t1 -= 1
									mem64[ctxp + DecimCtx.alive_tc] = t1
								else
									// Redirect v -> u in triangle and splice pool node onto vhead[u]!
									a4 = mem64[stack + frame.v1]
									a2 = mem32[t0 + DecimTri.v0]
									if a2 == a4 then
										mem32[t0 + DecimTri.v0] = a1:32
									end
									a2 = mem32[t0 + DecimTri.v1]
									if a2 == a4 then
										mem32[t0 + DecimTri.v1] = a1:32
									end
									a2 = mem32[t0 + DecimTri.v2]
									if a2 == a4 then
										mem32[t0 + DecimTri.v2] = a1:32
									end

									t0 = a1
									t0 <<= 2
									t1 = mem64[ctxp + DecimCtx.vhead_p]
									a2 = mem32[t1 + t0]
									a4 = a0
									a4 <<= 3
									a4 += a3
									mem32[a4 + AdjNode.next] = a2:32
									mem32[t1 + t0] = a0:32
								end
							end

							a0 = mem64[stack + frame.nxt]
							mem64[stack + frame.cur] = a0
							movi @a1, 0xFFFFFFFF
						end

						// Re-push unique incident edges (u, w) with updated quadric & version!
						t0 = 0
						mem64[stack + frame.n_seen] = t0
						t0 = mem64[stack + frame.v0]
						t0 <<= 2
						t1 = mem64[ctxp + DecimCtx.vhead_p]
						t0 = mem32[t1 + t0]
						mem64[stack + frame.cur] = t0
						movi @t1, 0xFFFFFFFF
						while t0 ~= t1 do
							a0 = t0
							a0 <<= 3
							a1 = mem64[ctxp + DecimCtx.adj_p]
							a0 += a1
							a2 = mem32[a0 + AdjNode.tri_id]
							a3 = mem32[a0 + AdjNode.next]
							mem64[stack + frame.cur] = a3

							a0 = a2
							a0 <<= 4
							a1 = mem64[ctxp + DecimCtx.tris_p]
							a0 += a1
							t0 = mem16[a0 + DecimTri.alive]
							if t0 ~= 0 then
								a2 = mem32[a0 + DecimTri.v0]
								a3 = mem32[a0 + DecimTri.v1]
								a4 = mem32[a0 + DecimTri.v2]
								// Store 3 corners temporarily in v1, v2, nxt (v0 holds u!)
								mem64[stack + frame.v1] = a2
								mem64[stack + frame.v2] = a3
								mem64[stack + frame.nxt] = a4

								i = 0
								while i <u 3 do
									if i == 0 then
										a2 = mem64[stack + frame.v1]
									elseif i == 1 then
										a2 = mem64[stack + frame.v2]
									else
										a2 = mem64[stack + frame.nxt]
									end
									a1 = mem64[stack + frame.v0]
									if a2 ~= a1 then
										// Dedup w against seen[0..n_seen-1]
										a3 = 0
										a4 = mem64[stack + frame.n_seen]
										addr_stack @a0, frame.seen
										t0 = 0
										while t0 <u a4 do
											t1 = t0
											t1 <<= 2
											t1 = mem32[a0 + t1]
											if t1 == a2 then
												a3 = 1
												break
											end
											t0 += 1
										end
										if a3 == 0 then
											if a4 <u REMESH_MAX_DEG then
												t1 = a4
												t1 <<= 2
												mem32[a0 + t1] = a2:32
												a4 += 1
												mem64[stack + frame.n_seen] = a4
											end
											a0 = ctxp
											invoke _rm_push_edge_if_ok
										end
									end
									i += 1
								end
							end

							t0 = mem64[stack + frame.cur]
							movi @t1, 0xFFFFFFFF
						end
					end

					// 5. Compact & emit ONLY vertices referenced by surviving triangles into dst!
					// Reset alive = 0 on all vertices, then mark alive = 1 for corners of surviving tris
					i = 0
					t1 = mem64[ctxp + DecimCtx.vc]
					t0 = mem64[ctxp + DecimCtx.verts_p]
					a0 = 0
					while i <u t1 do
						a1 = i
						a1 <<= 5
						a1 += t0
						mem32[a1 + DecimVert.alive] = a0:32
						i += 1
					end

					i = 0
					t1 = mem64[ctxp + DecimCtx.tc]
					while i <u t1 do
						a0 = i
						a0 <<= 4
						t0 = mem64[ctxp + DecimCtx.tris_p]
						a0 += t0
						t0 = mem16[a0 + DecimTri.alive]
						if t0 ~= 0 then
							a4 = mem64[ctxp + DecimCtx.verts_p]
							t0 = 1
							a1 = mem32[a0 + DecimTri.v0]
							a1 <<= 5
							a1 += a4
							mem32[a1 + DecimVert.alive] = t0:32
							a1 = mem32[a0 + DecimTri.v1]
							a1 <<= 5
							a1 += a4
							mem32[a1 + DecimVert.alive] = t0:32
							a1 = mem32[a0 + DecimTri.v2]
							a1 <<= 5
							a1 += a4
							mem32[a1 + DecimVert.alive] = t0:32
						end
						i += 1
					end

					// Emit alive vertices -> store remapped new_vid in DecimVert.ver
					i = 0
					t1 = mem64[ctxp + DecimCtx.vc]
					while i <u t1 do
						a4 = i
						a4 <<= 5
						t0 = mem64[ctxp + DecimCtx.verts_p]
						a4 += t0
						t0 = mem32[a4 + DecimVert.alive]
						if t0 ~= 0 then
							a0 = dst
							a1 = mem64[a4 + DecimVert.x]
							a2 = mem64[a4 + DecimVert.y]
							a3 = mem64[a4 + DecimVert.z]
							invoke em.add_vertex
							if r0 <s 0 then
								mem64[stack + frame.rc] = r0
								break
							end
							a4 = i
							a4 <<= 5
							t0 = mem64[ctxp + DecimCtx.verts_p]
							a4 += t0
							mem32[a4 + DecimVert.ver] = r0:32
						end
						i += 1
						t1 = mem64[ctxp + DecimCtx.vc]
					end

					// Emit surviving triangles with remapped vertex indices
					t0 = mem64[stack + frame.rc]
					if t0 == abi0.REGI_OK then
						i = 0
						t1 = mem64[ctxp + DecimCtx.tc]
						while i <u t1 do
							a0 = i
							a0 <<= 4
							t0 = mem64[ctxp + DecimCtx.tris_p]
							a0 += t0
							t0 = mem16[a0 + DecimTri.alive]
							if t0 ~= 0 then
								t0 = mem64[ctxp + DecimCtx.verts_p]
								a1 = mem32[a0 + DecimTri.v0]
								a1 <<= 5
								a1 += t0
								a1 = mem32[a1 + DecimVert.ver]
								a2 = mem32[a0 + DecimTri.v1]
								a2 <<= 5
								a2 += t0
								a2 = mem32[a2 + DecimVert.ver]
								a3 = mem32[a0 + DecimTri.v2]
								a3 <<= 5
								a3 += t0
								a3 = mem32[a3 + DecimVert.ver]
								a4 = mem16[a0 + DecimTri.tag]
								a0 = dst
								invoke em.add_triangle
								if r0 <s 0 then
									mem64[stack + frame.rc] = r0
									break
								end
							end
							i += 1
							t1 = mem64[ctxp + DecimCtx.tc]
						end
					end

					a0 = mem64[ctxp + DecimCtx.buf_p]
					a1 = mem64[ctxp + DecimCtx.buf_sz]
					invoke vm.free
					r0 = mem64[stack + frame.rc]
				end
			end
		end
		ret
	end

end
