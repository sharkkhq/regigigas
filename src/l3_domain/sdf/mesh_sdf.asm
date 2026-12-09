// src/l3_domain/sdf/mesh_sdf.asm — Layer 3: Authoritative Mesh-SDF (BVH2-Accelerated Voronoi Closest-Triangle +
//                                  Exact Van Oosterom-Strackee GWN Solid-Angle Sign + 8B SurfaceRef Provenance)
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, std/{mem,os/vm}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/mem.asm" as mem
import "std/os/vm.asm" as vm

F64_ZERO    = 0x0000000000000000
F64_HALF    = 0x3FE0000000000000
F64_ONE     = 0x3FF0000000000000
F64_TWO     = 0x4000000000000000
F64_TWO_PI  = 0x401921FB54442D18   // 2 * pi (GWN interior threshold!)
F64_EPS     = 0x3E112E0BE826D695   // 1e-9
F64_SURF    = 0x3EB0C6F7A0B5ED8D   // 1e-6 on-surface guard
F64_INF     = 0x43E0000000000000
F64_NEG_INF = 0xC3E0000000000000

BVH_LEAF_MAX   = 4
BVH_STACK_MAX  = 64

// ---- Compact 64-Byte Cache-Aligned BVH2 Node ----
struct Bvh2Node, layout=c
	min_x:         u64                 // +0
	min_y:         u64                 // +8
	min_z:         u64                 // +16
	max_x:         u64                 // +24
	max_y:         u64                 // +32
	max_z:         u64                 // +40
	left_or_first: u32                 // +48  internal: left child idx; leaf: first idx into tri_ids
	right_child:   u32                 // +52  internal: right child idx
	count:         u32                 // +56  0 = internal; >0 = leaf triangle count
	_pad:          u32                 // +60
end
assert Bvh2Node.SIZE == 64

// ---- Reusable Mesh-SDF BVH2 Handle (64 B) ----
struct MeshBvh, layout=c
	nodes_ptr:   u64                   // +0   *Bvh2Node
	tri_ids_ptr: u64                   // +8   *u32
	mesh_ptr:    u64                   // +16  *EditMesh
	buf_ptr:     u64                   // +24  vm.alloc_rw base
	buf_size:    u64                   // +32  vm.alloc_rw byte size
	node_count:  u32                   // +40
	tri_count:   u32                   // +44
	_pad:        u64[2]                // +48..63
end
assert MeshBvh.SIZE == 64

// ---- Canonical 8-Byte SurfaceRef (docs/spec/08 §4.1, 09 §3) ----
// 512 SurfaceRefs = 4,096 B SurfaceBrick; 15 bricks pack into one 64 KiB Chunk (zero UV seam blur!)
SREF_FLAG_SEAM   = 1 << 0
SREF_FLAG_FLIP   = 1 << 1
SREF_FLAG_AMBIG  = 1 << 2

struct SurfaceRef, layout=c
	nearest_tri_id: u32                 // +0   backing triangle index (0xFFFFFFFF = analytic)
	chart_id:       u16                 // +4   UV chart / island ID
	flags:          u16                 // +6   SREF_FLAG_*
end
assert SurfaceRef.SIZE == 8
assert SurfaceRef.SIZE * 512 == 4096
assert 4096 * 15 <= 65536 - 64

// ---- Mesh-SDF Query Result (64 B) ----
struct MeshSdfHit, layout=c
	signed_dist: u64                    // +0   f64 exact signed distance (<0 inside, 0 on surface, >0 outside)
	bary_u:      u64                    // +8   f64 corner weight for v0
	bary_v:      u64                    // +16  f64 corner weight for v1
	bary_w:      u64                    // +24  f64 corner weight for v2
	winding_sum: u64                    // +32  f64 total signed solid angle sum (4*pi inside, 0 outside)
	ref:         u8[8]                  // +40  SurfaceRef (nearest_tri_id, chart_id, flags)
	cp_x:        u64                    // +48  closest point x (f64)
	cp_y:        u64                    // +56  closest point y (f64)
end
assert MeshSdfHit.SIZE == 64

// ---- Contracts ----

// msdf_closest_point_tri(arg0=*Vec3 P, arg1=*Vec3 A, arg2=*Vec3 B, arg3=*Vec3 C, arg4=*Vec3 out_bary) -> ret0=dist2_f64
contract closest_point_tri
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

// msdf_solid_angle_tri(arg0=*Vec3 P, arg1=*Vec3 A, arg2=*Vec3 B, arg3=*Vec3 C) -> ret0=omega_f64
// Exact Van Oosterom-Strackee oriented solid angle of triangle (A,B,C) seen from P!
contract solid_angle_tri
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

// _load_tri_verts(arg0=*EditMesh, arg1=tri_idx, arg2=*Vec3 va, arg3=*Vec3 vb, arg4=*Vec3 vc)
contract _load_tri_verts
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 0
	stack_net 0
end

// _aabb_pt_dist2(arg0=*Bvh2Node, arg1=*Vec3 P) -> ret0=dist2_f64
contract _aabb_pt_dist2
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// msdf_bvh_build(arg0=*EditMesh, arg1=*MeshBvh out) -> ret0=REGI_OK|err
contract bvh_build
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

// msdf_bvh_free(arg0=*MeshBvh)
contract bvh_free
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

// msdf_bvh_eval(arg0=*MeshBvh, arg1=*Vec3 P, arg2=*MeshSdfHit out_hit) -> ret0=signed_dist_f64
contract bvh_eval
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1280
	stack_net 0
end

// msdf_eval_mesh_batch(arg0=*EditMesh, arg1=*Vec3 pts, arg2=count, arg3=*f64 out_dists) -> ret0=REGI_OK|err
contract eval_mesh_batch
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

// msdf_eval_mesh(arg0=*EditMesh, arg1=*Vec3 P, arg2=*MeshSdfHit out_hit) -> ret0=signed_dist_f64
contract eval_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

// msdf_transfer_corner_uv(arg0=*MeshSdfHit, arg1=*u64 tri_uvs_f64x6, arg2=*u64 out_uv_f64x2)
// Exact zero-seam-blur corner barycentric UV interpolation from SurfaceRef's backing triangle!
contract transfer_corner_uv
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

region text

// ---- 1. Exact Ericson Voronoi Closest-Point-On-Triangle (All 7 Feature Regions -> Barycentrics + Dist^2) ----
align 4
closest_point_tri:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ab: u8[24], ac: u8[24], ap: u8[24], bp: u8[24], cp: u8[24], d1: u64, d2: u64, d3: u64, d4: u64, d5: u64, d6: u64, vc: u64, vb: u64, va: u64, u: u64, v: u64, w: u64, outb: u64, px: u64), align 16
			let pp @ abi.s0, pa @ abi.s1, pb @ abi.s2, pc @ abi.s3
			pp = a0
			pa = a1
			pb = a2
			pc = a3
			mem64[stack + frame.outb] = a4

			// ab = B - A, ac = C - A, ap = P - A
			a0 = mem64[pb + 0]
			a1 = mem64[pa + 0]
			invoke fm.sub
			addr_stack @t0, frame.ab
			mem64[t0 + 0] = r0
			a0 = mem64[pb + 8]
			a1 = mem64[pa + 8]
			invoke fm.sub
			addr_stack @t0, frame.ab
			mem64[t0 + 8] = r0
			a0 = mem64[pb + 16]
			a1 = mem64[pa + 16]
			invoke fm.sub
			addr_stack @t0, frame.ab
			mem64[t0 + 16] = r0

			a0 = mem64[pc + 0]
			a1 = mem64[pa + 0]
			invoke fm.sub
			addr_stack @t0, frame.ac
			mem64[t0 + 0] = r0
			a0 = mem64[pc + 8]
			a1 = mem64[pa + 8]
			invoke fm.sub
			addr_stack @t0, frame.ac
			mem64[t0 + 8] = r0
			a0 = mem64[pc + 16]
			a1 = mem64[pa + 16]
			invoke fm.sub
			addr_stack @t0, frame.ac
			mem64[t0 + 16] = r0

			a0 = mem64[pp + 0]
			a1 = mem64[pa + 0]
			invoke fm.sub
			addr_stack @t0, frame.ap
			mem64[t0 + 0] = r0
			a0 = mem64[pp + 8]
			a1 = mem64[pa + 8]
			invoke fm.sub
			addr_stack @t0, frame.ap
			mem64[t0 + 8] = r0
			a0 = mem64[pp + 16]
			a1 = mem64[pa + 16]
			invoke fm.sub
			addr_stack @t0, frame.ap
			mem64[t0 + 16] = r0

			// d1 = dot(ab, ap), d2 = dot(ac, ap)
			addr_stack @a0, frame.ab
			addr_stack @a1, frame.ap
			invoke fm.vec3_dot
			mem64[stack + frame.d1] = r0
			addr_stack @a0, frame.ac
			addr_stack @a1, frame.ap
			invoke fm.vec3_dot
			mem64[stack + frame.d2] = r0

			// Region A: d1 <= 0 && d2 <= 0 -> bary = (1, 0, 0)
			a0 = mem64[stack + frame.d1]
			a1 = 0
			invoke fm.cmp_le
			mem64[stack + frame.px] = r0
			a0 = mem64[stack + frame.d2]
			a1 = 0
			invoke fm.cmp_le
			t0 = mem64[stack + frame.px]
			t0 &= r0
			if t0 ~= 0 then
				movi @t0, F64_ONE
				mem64[stack + frame.u] = t0
				t0 = 0
				mem64[stack + frame.v] = t0
				mem64[stack + frame.w] = t0
			else
				// bp = P - B; d3 = dot(ab, bp), d4 = dot(ac, bp)
				a0 = mem64[pp + 0]
				a1 = mem64[pb + 0]
				invoke fm.sub
				addr_stack @t0, frame.bp
				mem64[t0 + 0] = r0
				a0 = mem64[pp + 8]
				a1 = mem64[pb + 8]
				invoke fm.sub
				addr_stack @t0, frame.bp
				mem64[t0 + 8] = r0
				a0 = mem64[pp + 16]
				a1 = mem64[pb + 16]
				invoke fm.sub
				addr_stack @t0, frame.bp
				mem64[t0 + 16] = r0

				addr_stack @a0, frame.ab
				addr_stack @a1, frame.bp
				invoke fm.vec3_dot
				mem64[stack + frame.d3] = r0
				addr_stack @a0, frame.ac
				addr_stack @a1, frame.bp
				invoke fm.vec3_dot
				mem64[stack + frame.d4] = r0

				// Region B: d3 >= 0 && d4 <= d3 -> bary = (0, 1, 0)
				a0 = mem64[stack + frame.d3]
				a1 = 0
				invoke fm.cmp_lt
				if r0 == 0 then
					a0 = mem64[stack + frame.d4]
					a1 = mem64[stack + frame.d3]
					invoke fm.cmp_le
				else
					r0 = 0
				end
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.u] = t0
					movi @t0, F64_ONE
					mem64[stack + frame.v] = t0
					t0 = 0
					mem64[stack + frame.w] = t0
				else
					// Edge AB: vc = d1*d4 - d3*d2 <= 0 && d1 >= 0 && d3 <= 0
					a0 = mem64[stack + frame.d1]
					a1 = mem64[stack + frame.d4]
					invoke fm.mul
					mem64[stack + frame.vc] = r0
					a0 = mem64[stack + frame.d3]
					a1 = mem64[stack + frame.d2]
					invoke fm.mul
					a1 = r0
					a0 = mem64[stack + frame.vc]
					invoke fm.sub
					mem64[stack + frame.vc] = r0

					a0 := r0
					a1 = 0
					invoke fm.cmp_le
					if r0 ~= 0 then
						a0 = mem64[stack + frame.d1]
						a1 = 0
						invoke fm.cmp_lt
						if r0 == 0 then
							a0 = mem64[stack + frame.d3]
							a1 = 0
							invoke fm.cmp_le
						else
							r0 = 0
						end
					end
					if r0 ~= 0 then
						// v = d1 / (d1 - d3); bary = (1-v, v, 0)
						a0 = mem64[stack + frame.d1]
						a1 = mem64[stack + frame.d3]
						invoke fm.sub
						movi @a1, F64_EPS
						a0 := r0
						invoke fm.max
						a1 = r0
						a0 = mem64[stack + frame.d1]
						invoke fm.div
						mem64[stack + frame.v] = r0
						a1 = r0
						movi @a0, F64_ONE
						invoke fm.sub
						mem64[stack + frame.u] = r0
						t0 = 0
						mem64[stack + frame.w] = t0
					else
						// cp = P - C; d5 = dot(ab, cp), d6 = dot(ac, cp)
						a0 = mem64[pp + 0]
						a1 = mem64[pc + 0]
						invoke fm.sub
						addr_stack @t0, frame.cp
						mem64[t0 + 0] = r0
						a0 = mem64[pp + 8]
						a1 = mem64[pc + 8]
						invoke fm.sub
						addr_stack @t0, frame.cp
						mem64[t0 + 8] = r0
						a0 = mem64[pp + 16]
						a1 = mem64[pc + 16]
						invoke fm.sub
						addr_stack @t0, frame.cp
						mem64[t0 + 16] = r0

						addr_stack @a0, frame.ab
						addr_stack @a1, frame.cp
						invoke fm.vec3_dot
						mem64[stack + frame.d5] = r0
						addr_stack @a0, frame.ac
						addr_stack @a1, frame.cp
						invoke fm.vec3_dot
						mem64[stack + frame.d6] = r0

						// Region C: d6 >= 0 && d5 <= d6 -> bary = (0, 0, 1)
						a0 = mem64[stack + frame.d6]
						a1 = 0
						invoke fm.cmp_lt
						if r0 == 0 then
							a0 = mem64[stack + frame.d5]
							a1 = mem64[stack + frame.d6]
							invoke fm.cmp_le
						else
							r0 = 0
						end
						if r0 ~= 0 then
							t0 = 0
							mem64[stack + frame.u] = t0
							mem64[stack + frame.v] = t0
							movi @t0, F64_ONE
							mem64[stack + frame.w] = t0
						else
							// Edge AC: vb = d5*d2 - d1*d6 <= 0 && d2 >= 0 && d6 <= 0
							a0 = mem64[stack + frame.d5]
							a1 = mem64[stack + frame.d2]
							invoke fm.mul
							mem64[stack + frame.vb] = r0
							a0 = mem64[stack + frame.d1]
							a1 = mem64[stack + frame.d6]
							invoke fm.mul
							a1 = r0
							a0 = mem64[stack + frame.vb]
							invoke fm.sub
							mem64[stack + frame.vb] = r0

							a0 := r0
							a1 = 0
							invoke fm.cmp_le
							if r0 ~= 0 then
								a0 = mem64[stack + frame.d2]
								a1 = 0
								invoke fm.cmp_lt
								if r0 == 0 then
									a0 = mem64[stack + frame.d6]
									a1 = 0
									invoke fm.cmp_le
								else
									r0 = 0
								end
							end
							if r0 ~= 0 then
								a0 = mem64[stack + frame.d2]
								a1 = mem64[stack + frame.d6]
								invoke fm.sub
								movi @a1, F64_EPS
								a0 := r0
								invoke fm.max
								a1 = r0
								a0 = mem64[stack + frame.d2]
								invoke fm.div
								mem64[stack + frame.w] = r0
								a1 = r0
								movi @a0, F64_ONE
								invoke fm.sub
								mem64[stack + frame.u] = r0
								t0 = 0
								mem64[stack + frame.v] = t0
							else
								// Edge BC: va = d3*d6 - d5*d4 <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0
								a0 = mem64[stack + frame.d3]
								a1 = mem64[stack + frame.d6]
								invoke fm.mul
								mem64[stack + frame.va] = r0
								a0 = mem64[stack + frame.d5]
								a1 = mem64[stack + frame.d4]
								invoke fm.mul
								a1 = r0
								a0 = mem64[stack + frame.va]
								invoke fm.sub
								mem64[stack + frame.va] = r0

								a0 := r0
								a1 = 0
								invoke fm.cmp_le
								if r0 ~= 0 then
									a0 = mem64[stack + frame.d4]
									a1 = mem64[stack + frame.d3]
									invoke fm.sub
									a0 := r0
									a1 = 0
									invoke fm.cmp_lt
									if r0 == 0 then
										a0 = mem64[stack + frame.d5]
										a1 = mem64[stack + frame.d6]
										invoke fm.sub
										a0 := r0
										a1 = 0
										invoke fm.cmp_lt
										if r0 == 0 then
											r0 = 1
										else
											r0 = 0
										end
									else
										r0 = 0
									end
								end
								if r0 ~= 0 then
									// w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
									a0 = mem64[stack + frame.d4]
									a1 = mem64[stack + frame.d3]
									invoke fm.sub
									mem64[stack + frame.px] = r0
									a0 = mem64[stack + frame.d5]
									a1 = mem64[stack + frame.d6]
									invoke fm.sub
									a0 := r0
									a1 = mem64[stack + frame.px]
									invoke fm.add
									movi @a1, F64_EPS
									a0 := r0
									invoke fm.max
									a1 = r0
									a0 = mem64[stack + frame.px]
									invoke fm.div
									mem64[stack + frame.w] = r0
									a1 = r0
									movi @a0, F64_ONE
									invoke fm.sub
									mem64[stack + frame.v] = r0
									t0 = 0
									mem64[stack + frame.u] = t0
								else
									// Interior Face Region: denom = 1 / (va + vb + vc), v = vb*denom, w = vc*denom, u = 1 - v - w
									a0 = mem64[stack + frame.va]
									a1 = mem64[stack + frame.vb]
									invoke fm.add
									a0 := r0
									a1 = mem64[stack + frame.vc]
									invoke fm.add
									movi @a1, F64_EPS
									a0 := r0
									invoke fm.max
									a1 = r0
									movi @a0, F64_ONE
									invoke fm.div
									mem64[stack + frame.px] = r0

									a1 = r0
									a0 = mem64[stack + frame.vb]
									invoke fm.mul
									mem64[stack + frame.v] = r0

									a0 = mem64[stack + frame.vc]
									a1 = mem64[stack + frame.px]
									invoke fm.mul
									mem64[stack + frame.w] = r0

									movi @a0, F64_ONE
									a1 = mem64[stack + frame.v]
									invoke fm.sub
									a0 := r0
									a1 = mem64[stack + frame.w]
									invoke fm.sub
									mem64[stack + frame.u] = r0
								end
							end
						end
					end
				end
			end

			// Store barycentrics (u, v, w) to out_bary if non-null
			a0 = mem64[stack + frame.outb]
			if a0 ~= 0 then
				t0 = mem64[stack + frame.u]
				mem64[a0 + 0] = t0
				t0 = mem64[stack + frame.v]
				mem64[a0 + 8] = t0
				t0 = mem64[stack + frame.w]
				mem64[a0 + 16] = t0
			end

			// Compute exact dist^2 = ||P - (u*A + v*B + w*C)||^2
			// X
			a0 = mem64[pa + 0]
			a1 = mem64[stack + frame.u]
			invoke fm.mul
			mem64[stack + frame.px] = r0
			a0 = mem64[pb + 0]
			a1 = mem64[stack + frame.v]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.px]
			invoke fm.add
			mem64[stack + frame.px] = r0
			a0 = mem64[pc + 0]
			a1 = mem64[stack + frame.w]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.px]
			invoke fm.add
			a1 = r0
			a0 = mem64[pp + 0]
			invoke fm.sub
			a0 := r0
			a1 = r0
			invoke fm.mul
			mem64[stack + frame.d1] = r0

			// Y
			a0 = mem64[pa + 8]
			a1 = mem64[stack + frame.u]
			invoke fm.mul
			mem64[stack + frame.px] = r0
			a0 = mem64[pb + 8]
			a1 = mem64[stack + frame.v]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.px]
			invoke fm.add
			mem64[stack + frame.px] = r0
			a0 = mem64[pc + 8]
			a1 = mem64[stack + frame.w]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.px]
			invoke fm.add
			a1 = r0
			a0 = mem64[pp + 8]
			invoke fm.sub
			a0 := r0
			a1 = r0
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.d1]
			invoke fm.add
			mem64[stack + frame.d1] = r0

			// Z
			a0 = mem64[pa + 16]
			a1 = mem64[stack + frame.u]
			invoke fm.mul
			mem64[stack + frame.px] = r0
			a0 = mem64[pb + 16]
			a1 = mem64[stack + frame.v]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.px]
			invoke fm.add
			mem64[stack + frame.px] = r0
			a0 = mem64[pc + 16]
			a1 = mem64[stack + frame.w]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.px]
			invoke fm.add
			a1 = r0
			a0 = mem64[pp + 16]
			invoke fm.sub
			a0 := r0
			a1 = r0
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.d1]
			invoke fm.add
		end
		ret
	end

// ---- 2. Exact Van Oosterom-Strackee Solid Angle for Generalized Winding Number ----
// omega = 2 * atan2(dot(a, cross(b, c)), la*lb*lc + dot(a,b)*lc + dot(b,c)*la + dot(c,a)*lb)
align 4
solid_angle_tri:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(va: u8[24], vb: u8[24], vc: u8[24], bxc: u8[24], la: u64, lb: u64, lc: u64, num: u64, den: u64), align 16
			let pp @ abi.s0, pa @ abi.s1, pb @ abi.s2, pc @ abi.s3
			pp = a0
			pa = a1
			pb = a2
			pc = a3

			// va = A - P, vb = B - P, vc = C - P
			a0 = mem64[pa + 0]
			a1 = mem64[pp + 0]
			invoke fm.sub
			addr_stack @t0, frame.va
			mem64[t0 + 0] = r0
			a0 = mem64[pa + 8]
			a1 = mem64[pp + 8]
			invoke fm.sub
			addr_stack @t0, frame.va
			mem64[t0 + 8] = r0
			a0 = mem64[pa + 16]
			a1 = mem64[pp + 16]
			invoke fm.sub
			addr_stack @t0, frame.va
			mem64[t0 + 16] = r0

			a0 = mem64[pb + 0]
			a1 = mem64[pp + 0]
			invoke fm.sub
			addr_stack @t0, frame.vb
			mem64[t0 + 0] = r0
			a0 = mem64[pb + 8]
			a1 = mem64[pp + 8]
			invoke fm.sub
			addr_stack @t0, frame.vb
			mem64[t0 + 8] = r0
			a0 = mem64[pb + 16]
			a1 = mem64[pp + 16]
			invoke fm.sub
			addr_stack @t0, frame.vb
			mem64[t0 + 16] = r0

			a0 = mem64[pc + 0]
			a1 = mem64[pp + 0]
			invoke fm.sub
			addr_stack @t0, frame.vc
			mem64[t0 + 0] = r0
			a0 = mem64[pc + 8]
			a1 = mem64[pp + 8]
			invoke fm.sub
			addr_stack @t0, frame.vc
			mem64[t0 + 8] = r0
			a0 = mem64[pc + 16]
			a1 = mem64[pp + 16]
			invoke fm.sub
			addr_stack @t0, frame.vc
			mem64[t0 + 16] = r0

			// Lengths la, lb, lc
			addr_stack @a0, frame.va
			a1 = a0
			invoke fm.vec3_dot
			a0 := r0
			invoke fm.sqrt
			mem64[stack + frame.la] = r0
			addr_stack @a0, frame.vb
			a1 = a0
			invoke fm.vec3_dot
			a0 := r0
			invoke fm.sqrt
			mem64[stack + frame.lb] = r0
			addr_stack @a0, frame.vc
			a1 = a0
			invoke fm.vec3_dot
			a0 := r0
			invoke fm.sqrt
			mem64[stack + frame.lc] = r0

			// num = dot(va, cross(vb, vc))
			addr_stack @a0, frame.vb
			addr_stack @a1, frame.vc
			addr_stack @a2, frame.bxc
			invoke fm.vec3_cross
			addr_stack @a0, frame.va
			addr_stack @a1, frame.bxc
			invoke fm.vec3_dot
			mem64[stack + frame.num] = r0

			// den = la*lb*lc + dot(va,vb)*lc + dot(vb,vc)*la + dot(vc,va)*lb
			a0 = mem64[stack + frame.la]
			a1 = mem64[stack + frame.lb]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.lc]
			invoke fm.mul
			mem64[stack + frame.den] = r0

			addr_stack @a0, frame.va
			addr_stack @a1, frame.vb
			invoke fm.vec3_dot
			a0 := r0
			a1 = mem64[stack + frame.lc]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.den]
			invoke fm.add
			mem64[stack + frame.den] = r0

			addr_stack @a0, frame.vb
			addr_stack @a1, frame.vc
			invoke fm.vec3_dot
			a0 := r0
			a1 = mem64[stack + frame.la]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.den]
			invoke fm.add
			mem64[stack + frame.den] = r0

			addr_stack @a0, frame.vc
			addr_stack @a1, frame.va
			invoke fm.vec3_dot
			a0 := r0
			a1 = mem64[stack + frame.lb]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.den]
			invoke fm.add

			// omega = 2 * atan2(num, den)
			a1 = r0
			a0 = mem64[stack + frame.num]
			invoke fm.atan2
			a0 := r0
			movi @a1, F64_TWO
			invoke fm.mul
		end
		ret
	end

// ---- 3. Compact Iterative AABB BVH2 Spatial Acceleration ----

// _load_tri_verts(arg0=*EditMesh, arg1=tri_idx, arg2=*Vec3 va, arg3=*Vec3 vb, arg4=*Vec3 vc)
align 4
_load_tri_verts:
	do
		let mp @ abi.arg0, tid @ abi.arg1, va @ abi.arg2, vb @ abi.arg3, vc @ abi.arg4
		let ptr @ abi.arg5, t0 @ abi.t0, t1 @ abi.t1

		tid <<= 2
		ptr = mem64[mp + abi0.EditMesh.tris_i0]
		t0 = mem32[ptr + tid]
		t0 <<= 3
		ptr = mem64[mp + abi0.EditMesh.verts_x]
		t1 = mem64[ptr + t0]
		mem64[va + 0] = t1
		ptr = mem64[mp + abi0.EditMesh.verts_y]
		t1 = mem64[ptr + t0]
		mem64[va + 8] = t1
		ptr = mem64[mp + abi0.EditMesh.verts_z]
		t1 = mem64[ptr + t0]
		mem64[va + 16] = t1

		ptr = mem64[mp + abi0.EditMesh.tris_i1]
		t0 = mem32[ptr + tid]
		t0 <<= 3
		ptr = mem64[mp + abi0.EditMesh.verts_x]
		t1 = mem64[ptr + t0]
		mem64[vb + 0] = t1
		ptr = mem64[mp + abi0.EditMesh.verts_y]
		t1 = mem64[ptr + t0]
		mem64[vb + 8] = t1
		ptr = mem64[mp + abi0.EditMesh.verts_z]
		t1 = mem64[ptr + t0]
		mem64[vb + 16] = t1

		ptr = mem64[mp + abi0.EditMesh.tris_i2]
		t0 = mem32[ptr + tid]
		t0 <<= 3
		ptr = mem64[mp + abi0.EditMesh.verts_x]
		t1 = mem64[ptr + t0]
		mem64[vc + 0] = t1
		ptr = mem64[mp + abi0.EditMesh.verts_y]
		t1 = mem64[ptr + t0]
		mem64[vc + 8] = t1
		ptr = mem64[mp + abi0.EditMesh.verts_z]
		t1 = mem64[ptr + t0]
		mem64[vc + 16] = t1
		ret
	end

// _aabb_pt_dist2(arg0=*Bvh2Node, arg1=*Vec3 P) -> ret0=dist2_f64 (0.0 if inside/on AABB)
align 4
_aabb_pt_dist2:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(acc: u64, lo: u64), align 16
			let np @ abi.s0, pp @ abi.s1, k @ abi.s2
			np = a0
			pp = a1
			t0 = 0
			mem64[stack + frame.acc] = t0
			k = 0
			while k <u 24 do
				a0 = mem64[np + k]                  // min[k]
				a1 = mem64[pp + k]                  // P[k]
				invoke fm.sub
				mem64[stack + frame.lo] = r0        // min[k] - P[k]

				t0 = k
				t0 += 24
				a0 = mem64[pp + k]                  // P[k]
				a1 = mem64[np + t0]                 // max[k]
				invoke fm.sub                       // P[k] - max[k]
				a0 := r0
				a1 = mem64[stack + frame.lo]
				invoke fm.max
				a0 := r0
				a1 = 0
				invoke fm.max
				a0 := r0
				a1 = r0
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.acc]
				invoke fm.add
				mem64[stack + frame.acc] = r0
				k += 8
			end
			r0 = mem64[stack + frame.acc]
		end
		ret
	end

// msdf_bvh_build(arg0=*EditMesh, arg1=*MeshBvh out) -> ret0=REGI_OK|err
align 4
bvh_build:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(va: u8[24], vb: u8[24], vc: u8[24], tc: u64, perm_sz: u64, tmp_p: u64, tmp_sz: u64, bstk_p: u64, ncnt: u64, sp: u64, nidx: u64, start: u64, cnt: u64, ax: u64, mid: u64, w: u64, k: u64, lcnt: u64, ext0: u64, ext1: u64, ext2: u64), align 16
			let mp @ abi.s0, bvh @ abi.s1, nodes @ abi.s2, tids @ abi.s3, taabb @ abi.s4
			mp = a0
			bvh = a1

			a0 = bvh
			a1 = MeshBvh.SIZE
			invoke mem.zero
			mem64[bvh + MeshBvh.mesh_ptr] = mp
			t0 = mem32[mp + abi0.EditMesh.tri_count]
			mem32[bvh + MeshBvh.tri_count] = t0:32
			mem64[stack + frame.tc] = t0

			if t0 == 0 then
				r0 = abi0.REGI_OK
			else
				// Allocate permanent BVH storage: nodes (2*tc * 64 B) + tri_ids (align64(tc * 4))
				a0 = t0
				a0 <<= 7                            // 2 * tc * 64 B
				if a0 <u 128 then
					a0 = 128
				end
				a1 = t0
				a1 <<= 2
				a1 += 63
				a1 &= -64
				mem64[stack + frame.perm_sz] = a0   // temporarily hold tri_ids_off
				a0 += a1
				a0 += 4095
				movi @t1, 0xFFFFFFFFFFFFF000
				a0 &= t1
				mem64[bvh + MeshBvh.buf_size] = a0
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					mem64[bvh + MeshBvh.buf_ptr] = r0
					mem64[bvh + MeshBvh.nodes_ptr] = r0
					nodes = r0
					t0 = mem64[stack + frame.perm_sz]
					t0 += r0
					mem64[bvh + MeshBvh.tri_ids_ptr] = t0
					tids = t0

					// Allocate temporary per-tri AABB/centroid (tc * 128 B) + iterative build stack (128 * 16 = 2048 B)
					t0 = mem64[stack + frame.tc]
					a0 = t0
					a0 <<= 7
					mem64[stack + frame.bstk_p] = a0 // offset of build stack
					a0 += 2048
					a0 += 4095
					movi @t1, 0xFFFFFFFFFFFFF000
					a0 &= t1
					mem64[stack + frame.tmp_sz] = a0
					invoke vm.alloc_rw
					if r0 == 0 then
						a0 = bvh
						invoke bvh_free
						r0 = abi0.REGI_ERR_OOM
					else
						mem64[stack + frame.tmp_p] = r0
						taabb = r0
						t0 = mem64[stack + frame.bstk_p]
						t0 += r0
						mem64[stack + frame.bstk_p] = t0

						// 1. Precompute per-triangle AABB [0..47] & centroid [48..71], init tri_ids[i] = i
						t0 = 0
						mem64[stack + frame.k] = t0
						t1 = mem64[stack + frame.tc]
						while t0 <u t1 do
							a0 = t0
							a0 <<= 2
							mem32[tids + a0] = t0:32

							a0 = mp
							a1 = t0
							addr_stack @a2, frame.va
							addr_stack @a3, frame.vb
							addr_stack @a4, frame.vc
							invoke _load_tri_verts

							// Compute min, max, centroid for each axis ax = 0, 8, 16
							t0 = 0
							mem64[stack + frame.ax] = t0
							while t0 <u 24 do
								a2 = mem64[stack + frame.ax]
								addr_stack @a3, frame.va
								a0 = mem64[a3 + a2]
								addr_stack @a3, frame.vb
								a1 = mem64[a3 + a2]
								invoke fm.min
								a0 := r0
								a2 = mem64[stack + frame.ax]
								addr_stack @a3, frame.vc
								a1 = mem64[a3 + a2]
								invoke fm.min
								mem64[stack + frame.ext0] = r0      // mn

								a2 = mem64[stack + frame.ax]
								addr_stack @a3, frame.va
								a0 = mem64[a3 + a2]
								addr_stack @a3, frame.vb
								a1 = mem64[a3 + a2]
								invoke fm.max
								a0 := r0
								a2 = mem64[stack + frame.ax]
								addr_stack @a3, frame.vc
								a1 = mem64[a3 + a2]
								invoke fm.max
								mem64[stack + frame.ext1] = r0      // mx

								// cen = 0.5 * (mn + mx)
								a1 = r0
								a0 = mem64[stack + frame.ext0]
								invoke fm.add
								a0 := r0
								movi @a1, F64_HALF
								invoke fm.mul

								t0 = mem64[stack + frame.k]
								t0 <<= 7
								t0 += taabb
								a2 = mem64[stack + frame.ax]
								t0 += a2
								t1 = mem64[stack + frame.ext0]
								mem64[t0 + 0] = t1
								t1 = mem64[stack + frame.ext1]
								mem64[t0 + 24] = t1
								mem64[t0 + 48] = r0

								t0 = mem64[stack + frame.ax]
								t0 += 8
								mem64[stack + frame.ax] = t0
							end

							t0 = mem64[stack + frame.k]
							t0 += 1
							mem64[stack + frame.k] = t0
							t1 = mem64[stack + frame.tc]
						end

						// 2. Iterative top-down median-split BVH2 build
						t0 = 1
						mem64[stack + frame.ncnt] = t0
						mem64[stack + frame.sp] = t0
						a0 = mem64[stack + frame.bstk_p]
						t0 = 0
						mem32[a0 + 0] = t0:32               // node_idx = 0
						mem32[a0 + 4] = t0:32               // start = 0
						t1 = mem64[stack + frame.tc]
						mem32[a0 + 8] = t1:32               // count = tc

						t0 = mem64[stack + frame.sp]
						while t0 >u 0 do
							t0 -= 1
							mem64[stack + frame.sp] = t0
							t0 <<= 4
							a0 = mem64[stack + frame.bstk_p]
							a0 += t0
							t1 = mem32[a0 + 0]
							mem64[stack + frame.nidx] = t1
							t1 = mem32[a0 + 4]
							mem64[stack + frame.start] = t1
							t1 = mem32[a0 + 8]
							mem64[stack + frame.cnt] = t1

							// Initialize node AABB to [+inf, -inf]
							a2 = mem64[stack + frame.nidx]
							a2 <<= 6
							a2 += nodes
							movi @t0, F64_INF
							mem64[a2 + 0] = t0
							mem64[a2 + 8] = t0
							mem64[a2 + 16] = t0
							movi @t0, F64_NEG_INF
							mem64[a2 + 24] = t0
							mem64[a2 + 32] = t0
							mem64[a2 + 40] = t0

							// Compute tight AABB over tri_ids[start .. start+cnt-1]
							t0 = 0
							mem64[stack + frame.k] = t0
							t1 = mem64[stack + frame.cnt]
							while t0 <u t1 do
								a0 = mem64[stack + frame.start]
								a0 += t0
								a0 <<= 2
								a0 = mem32[tids + a0]
								a0 <<= 7
								a0 += taabb
								mem64[stack + frame.w] = a0         // per-tri AABB ptr

								t0 = 0
								mem64[stack + frame.ax] = t0
								while t0 <u 24 do
									a2 = mem64[stack + frame.nidx]
									a2 <<= 6
									a2 += nodes
									a2 += t0
									a0 = mem64[a2 + 0]
									a3 = mem64[stack + frame.w]
									a1 = mem64[a3 + t0]
									invoke fm.min
									t0 = mem64[stack + frame.ax]
									a2 = mem64[stack + frame.nidx]
									a2 <<= 6
									a2 += nodes
									a2 += t0
									mem64[a2 + 0] = r0

									a0 = mem64[a2 + 24]
									a3 = mem64[stack + frame.w]
									a3 += t0
									a1 = mem64[a3 + 24]
									invoke fm.max
									t0 = mem64[stack + frame.ax]
									a2 = mem64[stack + frame.nidx]
									a2 <<= 6
									a2 += nodes
									a2 += t0
									mem64[a2 + 24] = r0

									t0 += 8
									mem64[stack + frame.ax] = t0
								end

								t0 = mem64[stack + frame.k]
								t0 += 1
								mem64[stack + frame.k] = t0
								t1 = mem64[stack + frame.cnt]
							end

							// Leaf if cnt <= BVH_LEAF_MAX or stack near full
							t0 = mem64[stack + frame.cnt]
							t1 = mem64[stack + frame.sp]
							a0 = 0
							if t0 <=u BVH_LEAF_MAX then
								a0 = 1
							elseif t1 >=u 124 then
								a0 = 1
							end
							if a0 ~= 0 then
								a2 = mem64[stack + frame.nidx]
								a2 <<= 6
								a2 += nodes
								t0 = mem64[stack + frame.start]
								mem32[a2 + Bvh2Node.left_or_first] = t0:32
								t0 = 0
								mem32[a2 + Bvh2Node.right_child] = t0:32
								t0 = mem64[stack + frame.cnt]
								mem32[a2 + Bvh2Node.count] = t0:32
							else
								// Pick longest axis ax in {0, 8, 16}
								a2 = mem64[stack + frame.nidx]
								a2 <<= 6
								a2 += nodes
								a0 = mem64[a2 + 24]
								a1 = mem64[a2 + 0]
								invoke fm.sub
								mem64[stack + frame.ext0] = r0
								a2 = mem64[stack + frame.nidx]
								a2 <<= 6
								a2 += nodes
								a0 = mem64[a2 + 32]
								a1 = mem64[a2 + 8]
								invoke fm.sub
								mem64[stack + frame.ext1] = r0
								a2 = mem64[stack + frame.nidx]
								a2 <<= 6
								a2 += nodes
								a0 = mem64[a2 + 40]
								a1 = mem64[a2 + 16]
								invoke fm.sub
								mem64[stack + frame.ext2] = r0

								t0 = 0
								mem64[stack + frame.ax] = t0
								a0 = mem64[stack + frame.ext1]
								a1 = mem64[stack + frame.ext0]
								invoke fm.cmp_gt
								if r0 ~= 0 then
									t0 = 8
									mem64[stack + frame.ax] = t0
									t1 = mem64[stack + frame.ext1]
									mem64[stack + frame.ext0] = t1
								end
								a0 = mem64[stack + frame.ext2]
								a1 = mem64[stack + frame.ext0]
								invoke fm.cmp_gt
								if r0 ~= 0 then
									t0 = 16
									mem64[stack + frame.ax] = t0
								end

								// Split midpoint = 0.5 * (min[ax] + max[ax])
								a2 = mem64[stack + frame.nidx]
								a2 <<= 6
								a2 += nodes
								t0 = mem64[stack + frame.ax]
								a2 += t0
								a0 = mem64[a2 + 0]
								a1 = mem64[a2 + 24]
								invoke fm.add
								a0 := r0
								movi @a1, F64_HALF
								invoke fm.mul
								mem64[stack + frame.mid] = r0

								// Lomuto partition tri_ids[start .. start+cnt-1] around cen[ax] < mid
								t0 = mem64[stack + frame.start]
								mem64[stack + frame.w] = t0
								mem64[stack + frame.k] = t0
								t1 = t0
								a0 = mem64[stack + frame.cnt]
								t1 += a0
								mem64[stack + frame.ext2] = t1      // end_idx
								while t0 <u t1 do
									a0 = t0
									a0 <<= 2
									a0 = mem32[tids + a0]
									a0 <<= 7
									a0 += taabb
									a2 = mem64[stack + frame.ax]
									a0 += a2
									a0 = mem64[a0 + 48]             // cen[ax]
									a1 = mem64[stack + frame.mid]
									invoke fm.cmp_lt
									if r0 ~= 0 then
										t0 = mem64[stack + frame.w]
										t1 = mem64[stack + frame.k]
										if t0 ~= t1 then
											a0 = t0
											a0 <<= 2
											a1 = t1
											a1 <<= 2
											a2 = mem32[tids + a0]
											a3 = mem32[tids + a1]
											mem32[tids + a0] = a3:32
											mem32[tids + a1] = a2:32
										end
										t0 += 1
										mem64[stack + frame.w] = t0
									end
									t0 = mem64[stack + frame.k]
									t0 += 1
									mem64[stack + frame.k] = t0
									t1 = mem64[stack + frame.ext2]
								end

								t0 = mem64[stack + frame.w]
								t1 = mem64[stack + frame.start]
								t0 -= t1                            // lcnt
								a0 = mem64[stack + frame.cnt]
								if t0 == 0 then
									t0 = a0
									t0 >>= 1
								elseif t0 == a0 then
									t0 = a0
									t0 >>= 1
								end
								mem64[stack + frame.lcnt] = t0

								// Allocate left and right child nodes
								a0 = mem64[stack + frame.ncnt]      // left_idx
								a1 = a0
								a1 += 1                             // right_idx
								t1 = a1
								t1 += 1
								mem64[stack + frame.ncnt] = t1

								a2 = mem64[stack + frame.nidx]
								a2 <<= 6
								a2 += nodes
								mem32[a2 + Bvh2Node.left_or_first] = a0:32
								mem32[a2 + Bvh2Node.right_child] = a1:32
								t1 = 0
								mem32[a2 + Bvh2Node.count] = t1:32

								// Push right child, then left child onto build stack
								t1 = mem64[stack + frame.sp]
								a2 = t1
								a2 <<= 4
								a3 = mem64[stack + frame.bstk_p]
								a2 += a3
								mem32[a2 + 0] = a1:32
								a4 = mem64[stack + frame.start]
								a4 += t0                            // start + lcnt
								mem32[a2 + 4] = a4:32
								a4 = mem64[stack + frame.cnt]
								a4 -= t0                            // rcnt
								mem32[a2 + 8] = a4:32

								mem32[a2 + 16] = a0:32
								a4 = mem64[stack + frame.start]
								mem32[a2 + 20] = a4:32
								mem32[a2 + 24] = t0:32

								t1 += 2
								mem64[stack + frame.sp] = t1
							end

							t0 = mem64[stack + frame.sp]
						end

						t0 = mem64[stack + frame.ncnt]
						mem32[bvh + MeshBvh.node_count] = t0:32

						a0 = mem64[stack + frame.tmp_p]
						a1 = mem64[stack + frame.tmp_sz]
						invoke vm.free
						r0 = abi0.REGI_OK
					end
				end
			end
		end
		ret
	end

// msdf_bvh_free(arg0=*MeshBvh)
align 4
bvh_free:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, abi.s0, align 16
			let bvh @ abi.s0
			bvh = a0
			a0 = mem64[bvh + MeshBvh.buf_ptr]
			if a0 ~= 0 then
				a1 = mem64[bvh + MeshBvh.buf_size]
				invoke vm.free
			end
			a0 = bvh
			a1 = MeshBvh.SIZE
			invoke mem.zero
		end
		ret
	end

// ---- 4. BVH2-Accelerated Mesh-SDF Evaluator (O(log T) Closest-Tri + Bit-Exact Van Oosterom-Strackee GWN!) ----
align 4
bvh_eval:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tstack: u32[64], va: u8[24], vb: u8[24], vc: u8[24], tbary: u8[24], best_b: u8[24], best_d2: u64, d2_tmp: u64, best_tri: u64, wsum: u64, tc: u64, root_d2: u64, sp: u64, lc: u64, rc: u64, dl: u64, dr: u64, k: u64, lim: u64, tid: u64), align 16
			let bvh @ abi.s0, pp @ abi.s1, outh @ abi.s2, mp @ abi.s3, nodes @ abi.s4
			bvh = a0
			pp = a1
			outh = a2
			mp = mem64[bvh + MeshBvh.mesh_ptr]
			nodes = mem64[bvh + MeshBvh.nodes_ptr]
			t0 = mem32[bvh + MeshBvh.tri_count]
			mem64[stack + frame.tc] = t0

			movi @t1, F64_INF
			mem64[stack + frame.best_d2] = t1
			movi @t1, 0xFFFFFFFF
			mem64[stack + frame.best_tri] = t1
			t1 = 0
			mem64[stack + frame.wsum] = t1

			if t0 >u 0 then
				// Check root AABB distance once (also tells us if P is strictly outside root AABB!)
				a0 = nodes
				a1 = pp
				invoke _aabb_pt_dist2
				mem64[stack + frame.root_d2] = r0

				// Best-first iterative BVH2 traversal for exact closest point
				addr_stack @a0, frame.tstack
				t0 = 0
				mem32[a0 + 0] = t0:32
				t0 = 1
				mem64[stack + frame.sp] = t0

				while t0 >u 0 do
					t0 -= 1
					mem64[stack + frame.sp] = t0
					t0 <<= 2
					addr_stack @a0, frame.tstack
					a0 = mem32[a0 + t0]
					a0 <<= 6
					a0 += nodes
					mem64[stack + frame.lc] = a0            // current node ptr

					a1 = pp
					invoke _aabb_pt_dist2
					a0 := r0
					a1 = mem64[stack + frame.best_d2]
					invoke fm.cmp_lt
					if r0 ~= 0 then
						a2 = mem64[stack + frame.lc]
						t0 = mem32[a2 + Bvh2Node.count]
						if t0 >u 0 then
							// Leaf: test triangles in tri_ids[first .. first+count-1]
							t1 = mem32[a2 + Bvh2Node.left_or_first]
							mem64[stack + frame.k] = t1
							t1 += t0
							mem64[stack + frame.lim] = t1
							t0 = mem64[stack + frame.k]
							while t0 <u t1 do
								a0 = mem64[bvh + MeshBvh.tri_ids_ptr]
								t0 <<= 2
								a1 = mem32[a0 + t0]
								mem64[stack + frame.tid] = a1
								a0 = mp
								addr_stack @a2, frame.va
								addr_stack @a3, frame.vb
								addr_stack @a4, frame.vc
								invoke _load_tri_verts

								a0 = pp
								addr_stack @a1, frame.va
								addr_stack @a2, frame.vb
								addr_stack @a3, frame.vc
								addr_stack @a4, frame.tbary
								invoke closest_point_tri
								mem64[stack + frame.d2_tmp] = r0
								a0 := r0
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.d2_tmp]
									mem64[stack + frame.best_d2] = t0
									t0 = mem64[stack + frame.tid]
									mem64[stack + frame.best_tri] = t0
									addr_stack @a0, frame.best_b
									addr_stack @a1, frame.tbary
									a2 = 24
									invoke mem.copy
								end

								t0 = mem64[stack + frame.k]
								t0 += 1
								mem64[stack + frame.k] = t0
								t1 = mem64[stack + frame.lim]
							end
						else
							// Internal node: evaluate both children, push farther child first!
							t0 = mem32[a2 + Bvh2Node.left_or_first]
							t1 = mem32[a2 + Bvh2Node.right_child]
							mem64[stack + frame.lc] = t0
							mem64[stack + frame.rc] = t1

							a0 = t0
							a0 <<= 6
							a0 += nodes
							a1 = pp
							invoke _aabb_pt_dist2
							mem64[stack + frame.dl] = r0

							a0 = mem64[stack + frame.rc]
							a0 <<= 6
							a0 += nodes
							a1 = pp
							invoke _aabb_pt_dist2
							mem64[stack + frame.dr] = r0

							a0 = mem64[stack + frame.dl]
							a1 = mem64[stack + frame.dr]
							invoke fm.cmp_le
							if r0 ~= 0 then
								// Left is closer -> push right first, then left
								a0 = mem64[stack + frame.dr]
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.sp]
									if t0 <u BVH_STACK_MAX then
										a0 = t0
										a0 <<= 2
										addr_stack @a1, frame.tstack
										t1 = mem64[stack + frame.rc]
										mem32[a1 + a0] = t1:32
										t0 += 1
										mem64[stack + frame.sp] = t0
									end
								end
								a0 = mem64[stack + frame.dl]
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.sp]
									if t0 <u BVH_STACK_MAX then
										a0 = t0
										a0 <<= 2
										addr_stack @a1, frame.tstack
										t1 = mem64[stack + frame.lc]
										mem32[a1 + a0] = t1:32
										t0 += 1
										mem64[stack + frame.sp] = t0
									end
								end
							else
								// Right is closer -> push left first, then right
								a0 = mem64[stack + frame.dl]
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.sp]
									if t0 <u BVH_STACK_MAX then
										a0 = t0
										a0 <<= 2
										addr_stack @a1, frame.tstack
										t1 = mem64[stack + frame.lc]
										mem32[a1 + a0] = t1:32
										t0 += 1
										mem64[stack + frame.sp] = t0
									end
								end
								a0 = mem64[stack + frame.dr]
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.sp]
									if t0 <u BVH_STACK_MAX then
										a0 = t0
										a0 <<= 2
										addr_stack @a1, frame.tstack
										t1 = mem64[stack + frame.rc]
										mem32[a1 + a0] = t1:32
										t0 += 1
										mem64[stack + frame.sp] = t0
									end
								end
							end
						end
					end

					t0 = mem64[stack + frame.sp]
				end

				// Unsigned distance = sqrt(best_d2)
				a0 = mem64[stack + frame.best_d2]
				invoke fm.sqrt
				mem64[stack + frame.best_d2] = r0

				// Exact Van Oosterom-Strackee GWN sign (fast skip when outh==0 && strictly outside root AABB!)
				a0 = 1
				if outh == 0 then
					a0 = mem64[stack + frame.root_d2]
					a1 = 0
					invoke fm.cmp_gt
					if r0 ~= 0 then
						a0 = 0                      // strictly outside root AABB -> wsum = 0, sign = +1
					else
						a0 = 1
					end
				end
				if a0 ~= 0 then
					t0 = 0
					mem64[stack + frame.k] = t0
					t1 = mem64[stack + frame.tc]
					while t0 <u t1 do
						a0 = mp
						a1 = t0
						addr_stack @a2, frame.va
						addr_stack @a3, frame.vb
						addr_stack @a4, frame.vc
						invoke _load_tri_verts

						a0 = pp
						addr_stack @a1, frame.va
						addr_stack @a2, frame.vb
						addr_stack @a3, frame.vc
						invoke solid_angle_tri
						a0 := r0
						a1 = mem64[stack + frame.wsum]
						invoke fm.add
						mem64[stack + frame.wsum] = r0

						t0 = mem64[stack + frame.k]
						t0 += 1
						mem64[stack + frame.k] = t0
						t1 = mem64[stack + frame.tc]
					end
				end

				// Apply GWN sign: inside iff |wsum| > 2*pi; on-surface guard <= 1e-6 -> 0.0
				a0 = mem64[stack + frame.best_d2]
				movi @a1, F64_SURF
				invoke fm.cmp_gt
				if r0 ~= 0 then
					a0 = mem64[stack + frame.wsum]
					invoke fm.abs
					a0 := r0
					movi @a1, F64_TWO_PI
					invoke fm.cmp_gt
					if r0 ~= 0 then
						a0 = mem64[stack + frame.best_d2]
						invoke fm.neg
						mem64[stack + frame.best_d2] = r0
					end
				else
					t0 = 0
					mem64[stack + frame.best_d2] = t0
				end
			end

			// Populate MeshSdfHit + 8B SurfaceRef if outh != 0
			if outh ~= 0 then
				a0 = outh
				a1 = MeshSdfHit.SIZE
				invoke mem.zero
				t0 = mem64[stack + frame.best_d2]
				mem64[outh + MeshSdfHit.signed_dist] = t0
				addr_stack @a0, frame.best_b
				t0 = mem64[a0 + 0]
				mem64[outh + MeshSdfHit.bary_u] = t0
				t0 = mem64[a0 + 8]
				mem64[outh + MeshSdfHit.bary_v] = t0
				t0 = mem64[a0 + 16]
				mem64[outh + MeshSdfHit.bary_w] = t0
				t0 = mem64[stack + frame.wsum]
				mem64[outh + MeshSdfHit.winding_sum] = t0
				t0 = mem64[stack + frame.best_tri]
				mem32[outh + MeshSdfHit.ref + SurfaceRef.nearest_tri_id] = t0:32
			end

			r0 = mem64[stack + frame.best_d2]
		end
		ret
	end

// msdf_eval_mesh_batch(arg0=*EditMesh, arg1=*Vec3 pts, arg2=count, arg3=*f64 out_dists) -> ret0=REGI_OK|err
align 4
eval_mesh_batch:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(bvh: u8[64]), align 16
			let pts @ abi.s0, cnt @ abi.s1, outp @ abi.s2, i @ abi.s3
			pts = a1
			cnt = a2
			outp = a3

			addr_stack @a1, frame.bvh
			invoke bvh_build
			if r0 == 0 then
				i = 0
				while i <u cnt do
					addr_stack @a0, frame.bvh
					a1 = i
					a1 <<= 4
					t0 = i
					t0 <<= 3
					a1 += t0                        // i * 24
					a1 += pts
					a2 = 0
					invoke bvh_eval
					t0 = i
					t0 <<= 3
					mem64[outp + t0] = r0
					i += 1
				end
				addr_stack @a0, frame.bvh
				invoke bvh_free
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// ---- 5. Full Authoritative Mesh-SDF Evaluator (BVH2-Accelerated Single-Point Wrapper) ----
align 4
eval_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, locals(bvh: u8[64], dist: u64), align 16
			let pp @ abi.s0, outh @ abi.s1
			pp = a1
			outh = a2

			addr_stack @a1, frame.bvh
			invoke bvh_build
			if r0 ~= 0 then
				movi @r0, F64_INF
			else
				addr_stack @a0, frame.bvh
				a1 = pp
				a2 = outh
				invoke bvh_eval
				mem64[stack + frame.dist] = r0
				addr_stack @a0, frame.bvh
				invoke bvh_free
				r0 = mem64[stack + frame.dist]
			end
		end
		ret
	end

// ---- 4. Zero-Seam-Blur Corner Barycentric UV Transfer (docs/spec/08 §4.1) ----
// msdf_transfer_corner_uv(arg0=*MeshSdfHit, arg1=*u64 tri_uvs[6]=(u0,v0,u1,v1,u2,v2), arg2=*u64 out_uv[2])
align 4
transfer_corner_uv:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(acc: u64), align 16
			let hit @ abi.s0, uvs @ abi.s1, outp @ abi.s2
			hit = a0
			uvs = a1
			outp = a2

			// U = u*u0 + v*u1 + w*u2
			a0 = mem64[hit + MeshSdfHit.bary_u]
			a1 = mem64[uvs + 0]
			invoke fm.mul
			mem64[stack + frame.acc] = r0
			a0 = mem64[hit + MeshSdfHit.bary_v]
			a1 = mem64[uvs + 16]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0
			a0 = mem64[hit + MeshSdfHit.bary_w]
			a1 = mem64[uvs + 32]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[outp + 0] = r0

			// V = u*v0 + v*v1 + w*v2
			a0 = mem64[hit + MeshSdfHit.bary_u]
			a1 = mem64[uvs + 8]
			invoke fm.mul
			mem64[stack + frame.acc] = r0
			a0 = mem64[hit + MeshSdfHit.bary_v]
			a1 = mem64[uvs + 24]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[stack + frame.acc] = r0
			a0 = mem64[hit + MeshSdfHit.bary_w]
			a1 = mem64[uvs + 40]
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.acc]
			invoke fm.add
			mem64[outp + 8] = r0
		end
		ret
	end

end
