// tests/test_pt_fast.asm — Dual-Arch Verification of Fast Path-Trace Kernels
//   (BVH2 near-first Moller-Trumbore + packed tri accel parity, f32 A-Trous denoiser
//    variance/edge/NaN safety, bit-exact tonemapper parity with render_core, cgroup CPU count)

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.asm" as mem
import "std/algo.asm" as algo
import "std/os/linux.asm" as linux
import "std/math/f64_bits.asm" as fb
import "std/math/math3d_f64.asm" as m3d
import "l2_core/f64_ops.asm" as fm
import "l4_render/core/render_core.asm" as rc
import "l4_render/path_trace/pt_fast.asm" as pt_fast

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 9216
	stack_net 0
end

contract _near6
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _ref_hit_tri
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1280
	stack_net 0
end

contract _set_ray
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 0
	stack_net 0
end

contract _check_parity
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_hit
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

contract test_denoise
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
	stack_net 0
end

contract test_tonemap
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract test_tonemap_inf
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract test_cpus
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
_near6:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		frame save abi.lr, align 16
			invoke fm.sub
			a0 := r0
			invoke fm.abs
			a0 := r0
			movi @a1, 0x3EB0C6F7A0B5ED8D        // 1e-6
			invoke fm.cmp_lt
		end
		ret
	end

// _set_ray(ray, ox, oy, oz, dir_mode): dir_mode 0=+Z, 1=+X
align 4
_set_ray:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0, t1 @ abi.t1
		mem64[a0 + 0] = a1
		mem64[a0 + 8] = a2
		mem64[a0 + 16] = a3
		t0 = 0
		mem64[a0 + 24] = t0
		mem64[a0 + 32] = t0
		mem64[a0 + 40] = t0
		movi @t1, 0x3FF0000000000000
		if a4 == 0 then
			mem64[a0 + 40] = t1
		else
			mem64[a0 + 24] = t1
		end
		ret
	end

// _ref_hit_tri(mp, tri_idx, ray, best_t, out_hit) -> ret0 1 updated / 0 no
align 4
_ref_hit_tri:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(v0: u8[24], e1: u8[24], e2: u8[24], pvec: u8[24], tvec: u8[24], qvec: u8[24], det: u64, inv: u64, ub: u64, vb: u64, tb: u64, best: u64, voff: u64), align 16
			let mp @ abi.s0, ray @ abi.s1, outp @ abi.s2, tri @ abi.s3
			mp = a0
			tri = a1
			ray = a2
			mem64[stack + frame.best] = a3
			outp = a4

			// v0
			t0 = tri
			t0 <<= 2
			a0 = mem64[mp + abi0.EditMesh.tris_i0]
			a1 = mem32[a0 + t0]
			a1 <<= 3
			mem64[stack + frame.voff] = a1
			addr_stack @t0, frame.v0
			a0 = mem64[mp + abi0.EditMesh.verts_x]
			a0 = mem64[a0 + a1]
			mem64[t0 + 0] = a0
			a1 = mem64[stack + frame.voff]
			a0 = mem64[mp + abi0.EditMesh.verts_y]
			a0 = mem64[a0 + a1]
			mem64[t0 + 8] = a0
			a1 = mem64[stack + frame.voff]
			a0 = mem64[mp + abi0.EditMesh.verts_z]
			a0 = mem64[a0 + a1]
			mem64[t0 + 16] = a0

			// e1 = v1 - v0
			t0 = tri
			t0 <<= 2
			a0 = mem64[mp + abi0.EditMesh.tris_i1]
			a1 = mem32[a0 + t0]
			a1 <<= 3
			mem64[stack + frame.voff] = a1
			addr_stack @t0, frame.v0
			addr_stack @t1, frame.e1
			a0 = mem64[mp + abi0.EditMesh.verts_x]
			a0 = mem64[a0 + a1]
			a1 = mem64[t0 + 0]
			r0 = f64_sub(a0, a1)
			mem64[t1 + 0] = r0
			a1 = mem64[stack + frame.voff]
			a0 = mem64[mp + abi0.EditMesh.verts_y]
			a0 = mem64[a0 + a1]
			addr_stack @t0, frame.v0
			a1 = mem64[t0 + 8]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.e1
			mem64[t0 + 8] = r0
			a1 = mem64[stack + frame.voff]
			a0 = mem64[mp + abi0.EditMesh.verts_z]
			a0 = mem64[a0 + a1]
			addr_stack @t0, frame.v0
			a1 = mem64[t0 + 16]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.e1
			mem64[t0 + 16] = r0

			// e2 = v2 - v0
			t0 = tri
			t0 <<= 2
			a0 = mem64[mp + abi0.EditMesh.tris_i2]
			a1 = mem32[a0 + t0]
			a1 <<= 3
			mem64[stack + frame.voff] = a1
			addr_stack @t0, frame.v0
			addr_stack @t1, frame.e2
			a0 = mem64[mp + abi0.EditMesh.verts_x]
			a0 = mem64[a0 + a1]
			a1 = mem64[t0 + 0]
			r0 = f64_sub(a0, a1)
			mem64[t1 + 0] = r0
			a1 = mem64[stack + frame.voff]
			a0 = mem64[mp + abi0.EditMesh.verts_y]
			a0 = mem64[a0 + a1]
			addr_stack @t0, frame.v0
			a1 = mem64[t0 + 8]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.e2
			mem64[t0 + 8] = r0
			a1 = mem64[stack + frame.voff]
			a0 = mem64[mp + abi0.EditMesh.verts_z]
			a0 = mem64[a0 + a1]
			addr_stack @t0, frame.v0
			a1 = mem64[t0 + 16]
			r0 = f64_sub(a0, a1)
			addr_stack @t0, frame.e2
			mem64[t0 + 16] = r0

			// pvec = cross(D, e2); det = dot(e1, pvec)
			a0 = ray
			a0 += 24
			addr_stack @a1, frame.e2
			addr_stack @a2, frame.pvec
			invoke fm.vec3_cross
			addr_stack @a0, frame.e1
			addr_stack @a1, frame.pvec
			invoke fm.vec3_dot
			mem64[stack + frame.det] = r0
			a0 := r0
			invoke fm.abs
			a1 := r0
			movi @a0, 0x3E45798EE2308C3A        // 1e-8
			invoke fm.cmp_lt
			if r0 == 0 then
				r0 = 0
			else
				movi @a0, 0x3FF0000000000000
				a1 = mem64[stack + frame.det]
				r0 = f64_div(a0, a1)
				mem64[stack + frame.inv] = r0

				// tvec = O - v0
				addr_stack @t0, frame.v0
				addr_stack @t1, frame.tvec
				a0 = mem64[ray + 0]
				a1 = mem64[t0 + 0]
				r0 = f64_sub(a0, a1)
				mem64[t1 + 0] = r0
				a0 = mem64[ray + 8]
				a1 = mem64[t0 + 8]
				r0 = f64_sub(a0, a1)
				mem64[t1 + 8] = r0
				a0 = mem64[ray + 16]
				a1 = mem64[t0 + 16]
				r0 = f64_sub(a0, a1)
				mem64[t1 + 16] = r0

				// u = dot(tvec, pvec) * inv
				addr_stack @a0, frame.tvec
				addr_stack @a1, frame.pvec
				invoke fm.vec3_dot
				a1 := r0
				a0 = mem64[stack + frame.inv]
				r0 = f64_mul(a0, a1)
				mem64[stack + frame.ub] = r0
				a0 := r0
				a1 = 0
				r0 = f64_cmp_lt(a0, a1)
				if r0 ~= 0 then
					r0 = 0
				else
					movi @a0, 0x3FF0000000000000
					a1 = mem64[stack + frame.ub]
					r0 = f64_cmp_lt(a0, a1)
					if r0 ~= 0 then
						r0 = 0
					else
						// qvec = cross(tvec, e1); v = dot(D, qvec) * inv
						addr_stack @a0, frame.tvec
						addr_stack @a1, frame.e1
						addr_stack @a2, frame.qvec
						invoke fm.vec3_cross
						a0 = ray
						a0 += 24
						addr_stack @a1, frame.qvec
						invoke fm.vec3_dot
						a1 := r0
						a0 = mem64[stack + frame.inv]
						r0 = f64_mul(a0, a1)
						mem64[stack + frame.vb] = r0
						a0 := r0
						a1 = 0
						r0 = f64_cmp_lt(a0, a1)
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = mem64[stack + frame.ub]
							a1 = mem64[stack + frame.vb]
							r0 = f64_add(a0, a1)
							a0 := r0
							movi @a1, 0x3FF0000000000000
							r0 = f64_cmp_lt(a1, a0)
							if r0 ~= 0 then
								r0 = 0
							else
								// t = dot(e2, qvec) * inv
								addr_stack @a0, frame.e2
								addr_stack @a1, frame.qvec
								invoke fm.vec3_dot
								a1 := r0
								a0 = mem64[stack + frame.inv]
								r0 = f64_mul(a0, a1)
								mem64[stack + frame.tb] = r0
								a0 := r0
								movi @a1, 0x3EE4F8B588E368F1    // 1e-5
								r0 = f64_cmp_lt(a1, a0)
								if r0 == 0 then
									r0 = 0
								else
									a0 = mem64[stack + frame.tb]
									a1 = mem64[stack + frame.best]
									r0 = f64_cmp_lt(a0, a1)
									if r0 == 0 then
										r0 = 0
									else
										t0 = mem64[stack + frame.tb]
										mem64[outp + 0] = t0
										t0 = mem64[stack + frame.ub]
										mem64[outp + 80] = t0
										t0 = mem64[stack + frame.vb]
										mem64[outp + 88] = t0
										t0 = 1
										mem32[outp + 68] = t0:32
										mem32[outp + 60] = tri:32
										mem32[outp + 76] = tri:32
										// Hit point P = O + t*D
										a0 = mem64[ray + 24]
										a1 = mem64[stack + frame.tb]
										r0 = f64_mul(a0, a1)
										a0 := r0
										a1 = mem64[ray + 0]
										r0 = f64_add(a0, a1)
										mem64[outp + 8] = r0
										a0 = mem64[ray + 32]
										a1 = mem64[stack + frame.tb]
										r0 = f64_mul(a0, a1)
										a0 := r0
										a1 = mem64[ray + 8]
										r0 = f64_add(a0, a1)
										mem64[outp + 16] = r0
										a0 = mem64[ray + 40]
										a1 = mem64[stack + frame.tb]
										r0 = f64_mul(a0, a1)
										a0 := r0
										a1 = mem64[ray + 16]
										r0 = f64_add(a0, a1)
										mem64[outp + 24] = r0
										// normal = normalize(cross(e1, e2))
										addr_stack @a0, frame.e1
										addr_stack @a1, frame.e2
										a2 = outp
										a2 += 32
										invoke fm.vec3_cross
										a0 = outp
										a0 += 32
										a1 = a0
										invoke fm.vec3_norm
										r0 = 1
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

// _check_parity(mp, nodes, accel, map, ray) -> ret0 0 ok else error code
align 4
_check_parity:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, locals(hit: u8[96], refhit: u8[96], mp_p: u64, nodes_p: u64, accel_p: u64, map_p: u64, ray_p: u64, rb: u64, rfound: u64, tri: u64, ptfound: u64, res: u64), align 16
			mem64[stack + frame.mp_p] = a0
			mem64[stack + frame.nodes_p] = a1
			mem64[stack + frame.accel_p] = a2
			mem64[stack + frame.map_p] = a3
			mem64[stack + frame.ray_p] = a4
			t0 = 0
			mem64[stack + frame.rfound] = t0
			mem64[stack + frame.tri] = t0
			mem64[stack + frame.res] = t0
			movi @t0, 0x4059000000000000
			mem64[stack + frame.rb] = t0

			addr_stack @a0, frame.hit
			a1 = 96
			invoke mem.zero
			addr_stack @a0, frame.refhit
			a1 = 96
			invoke mem.zero

			// pt_fast result
			a0 = mem64[stack + frame.nodes_p]
			a1 = mem64[stack + frame.accel_p]
			a2 = mem64[stack + frame.map_p]
			a3 = mem64[stack + frame.ray_p]
			movi @a4, 0x4059000000000000
			addr_stack @a5, frame.hit
			invoke pt_fast.pt_fast_hit_bvh2
			mem64[stack + frame.ptfound] = r0

			// Reference result across all 3 original triangles
			t1 = 0
			while t1 <u 3 do
				a0 = mem64[stack + frame.mp_p]
				a1 = t1
				a2 = mem64[stack + frame.ray_p]
				a3 = mem64[stack + frame.rb]
				addr_stack @a4, frame.refhit
				invoke _ref_hit_tri
				if r0 ~= 0 then
					t0 = 1
					mem64[stack + frame.rfound] = t0
					addr_stack @t0, frame.refhit
					t0 = mem64[t0 + 0]
					mem64[stack + frame.rb] = t0
				end
				t1 = mem64[stack + frame.tri]
				t1 += 1
				mem64[stack + frame.tri] = t1
			end

			t0 = mem64[stack + frame.ptfound]
			t1 = mem64[stack + frame.rfound]
			if t0 ~= t1 then
				t0 = 1
				mem64[stack + frame.res] = t0
			elseif t0 ~= 0 then
				// t
				addr_stack @t0, frame.hit
				a0 = mem64[t0 + 0]
				addr_stack @t0, frame.refhit
				a1 = mem64[t0 + 0]
				invoke _near6
				if r0 == 0 then
					t0 = 2
					mem64[stack + frame.res] = t0
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @t0, frame.hit
					a0 = mem32[t0 + 60]
					addr_stack @t0, frame.refhit
					a1 = mem32[t0 + 60]
					if a0 ~= a1 then
						t0 = 3
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 80]
					addr_stack @t0, frame.refhit
					a1 = mem64[t0 + 80]
					invoke _near6
					if r0 == 0 then
						t0 = 4
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 88]
					addr_stack @t0, frame.refhit
					a1 = mem64[t0 + 88]
					invoke _near6
					if r0 == 0 then
						t0 = 5
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 32]
					addr_stack @t0, frame.refhit
					a1 = mem64[t0 + 32]
					invoke _near6
					if r0 == 0 then
						t0 = 6
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 40]
					addr_stack @t0, frame.refhit
					a1 = mem64[t0 + 40]
					invoke _near6
					if r0 == 0 then
						t0 = 7
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 48]
					addr_stack @t0, frame.refhit
					a1 = mem64[t0 + 48]
					invoke _near6
					if r0 == 0 then
						t0 = 8
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 8]
					addr_stack @t0, frame.refhit
					a1 = mem64[t0 + 8]
					invoke _near6
					if r0 == 0 then
						t0 = 9
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 16]
					addr_stack @t0, frame.refhit
					a1 = mem64[t0 + 16]
					invoke _near6
					if r0 == 0 then
						t0 = 10
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 24]
					addr_stack @t0, frame.refhit
					a1 = mem64[t0 + 24]
					invoke _near6
					if r0 == 0 then
						t0 = 11
						mem64[stack + frame.res] = t0
					end
				end
			end
			r0 = mem64[stack + frame.res]
		end
		ret
	end

// Test 1: BVH2 traversal + packed accel parity/culling/grazing/behind-origin/NaN
align 4
test_hit:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(mesh: u8[96], vx: u64[9], vy: u64[9], vz: u64[9], i0: u32[3], i1: u32[3], i2: u32[3], map: u32[3], accel: u64[27], nodes: u8[96], ray: u8[48], hit: u8[96], res: u64), align 16
			t0 = 0
			mem64[stack + frame.res] = t0
			// zero arrays
			addr_stack @a0, frame.mesh
			a1 = 96
			invoke mem.zero
			addr_stack @a0, frame.vx
			a1 = 72
			invoke mem.zero
			addr_stack @a0, frame.vy
			a1 = 72
			invoke mem.zero
			addr_stack @a0, frame.vz
			a1 = 72
			invoke mem.zero
			addr_stack @a0, frame.i0
			a1 = 12
			invoke mem.zero
			addr_stack @a0, frame.i1
			a1 = 12
			invoke mem.zero
			addr_stack @a0, frame.i2
			a1 = 12
			invoke mem.zero
			addr_stack @a0, frame.map
			a1 = 12
			invoke mem.zero
			addr_stack @a0, frame.nodes
			a1 = 96
			invoke mem.zero
			addr_stack @a0, frame.ray
			a1 = 48
			invoke mem.zero
			addr_stack @a0, frame.hit
			a1 = 96
			invoke mem.zero

			// vertices: 0=(0,0,0) 1=(1,0,0) 2=(0,1,0) 3=(0,0,2) 4=(1,0,2) 5=(0,1,2) 6=(1,0,2) 7=(0,1,2) 8=(1,1,2)
			addr_stack @t0, frame.vx
			movi @t1, 0x3FF0000000000000
			mem64[t0 + 8] = t1
			mem64[t0 + 32] = t1
			mem64[t0 + 48] = t1
			mem64[t0 + 64] = t1
			addr_stack @t0, frame.vy
			mem64[t0 + 16] = t1
			mem64[t0 + 40] = t1
			mem64[t0 + 56] = t1
			mem64[t0 + 64] = t1
			addr_stack @t0, frame.vz
			movi @t1, 0x4000000000000000        // 2.0
			mem64[t0 + 24] = t1
			mem64[t0 + 32] = t1
			mem64[t0 + 40] = t1
			mem64[t0 + 48] = t1
			mem64[t0 + 56] = t1
			mem64[t0 + 64] = t1

			// triangles: tri0=(0,1,2), tri1=(3,4,5), tri2=(8,4,5)
			addr_stack @t0, frame.i0
			t1 = 0
			mem32[t0 + 0] = t1:32
			t1 = 3
			mem32[t0 + 4] = t1:32
			t1 = 8
			mem32[t0 + 8] = t1:32
			addr_stack @t0, frame.i1
			t1 = 1
			mem32[t0 + 0] = t1:32
			t1 = 4
			mem32[t0 + 4] = t1:32
			mem32[t0 + 8] = t1:32
			addr_stack @t0, frame.i2
			t1 = 2
			mem32[t0 + 0] = t1:32
			t1 = 5
			mem32[t0 + 4] = t1:32
			mem32[t0 + 8] = t1:32
			// reorder map [2,1,0]
			addr_stack @t0, frame.map
			t1 = 2
			mem32[t0 + 0] = t1:32
			t1 = 1
			mem32[t0 + 4] = t1:32
			t1 = 0
			mem32[t0 + 8] = t1:32

			// mesh descriptor
			addr_stack @t0, frame.mesh
			addr_stack @t1, frame.vx
			mem64[t0 + abi0.EditMesh.verts_x] = t1
			addr_stack @t1, frame.vy
			mem64[t0 + abi0.EditMesh.verts_y] = t1
			addr_stack @t1, frame.vz
			mem64[t0 + abi0.EditMesh.verts_z] = t1
			addr_stack @t1, frame.i0
			mem64[t0 + abi0.EditMesh.tris_i0] = t1
			addr_stack @t1, frame.i1
			mem64[t0 + abi0.EditMesh.tris_i1] = t1
			addr_stack @t1, frame.i2
			mem64[t0 + abi0.EditMesh.tris_i2] = t1
			t1 = 3
			mem32[t0 + abi0.EditMesh.tri_count] = t1:32

			// pack accel
			addr_stack @a0, frame.mesh
			addr_stack @a1, frame.map
			a2 = 3
			addr_stack @a3, frame.accel
			invoke pt_fast.pt_fast_build_tri_accel

			// nodes: 0=root(left1,right2), 1=leaf(pos0,count1,z=2), 2=leaf(pos1..2,count2,z0..2)
			addr_stack @t0, frame.nodes
			movi @t1, 0x3F800000                // 1.0f
			mem32[t0 + 16] = t1:32               // node0 max_x
			mem32[t0 + 20] = t1:32               // node0 max_y
			mem32[t0 + 48] = t1:32               // node1 max_x
			mem32[t0 + 52] = t1:32               // node1 max_y
			mem32[t0 + 80] = t1:32               // node2 max_x
			mem32[t0 + 84] = t1:32               // node2 max_y
			movi @t1, 0x40000000                // 2.0f
			mem32[t0 + 24] = t1:32               // node0 max_z
			mem32[t0 + 56] = t1:32               // node1 max_z
			mem32[t0 + 88] = t1:32               // node2 max_z
			mem32[t0 + 40] = t1:32               // node1 min_z = 2
			t1 = 1
			mem32[t0 + 12] = t1:32               // node0 left=1
			mem32[t0 + 76] = t1:32               // node2 left=1
			mem32[t0 + 60] = t1:32               // node1 count=1
			t1 = 2
			mem32[t0 + 92] = t1:32               // node2 count=2

			// ---- Ray A: (0.25,0.25,-1) +Z -> tri0 t=1 ----
			addr_stack @a0, frame.ray
			movi @a1, 0x3FD0000000000000
			movi @a2, 0x3FD0000000000000
			movi @a3, 0xBFF0000000000000
			a4 = 0
			invoke _set_ray
			addr_stack @a0, frame.nodes
			addr_stack @a1, frame.accel
			addr_stack @a2, frame.map
			addr_stack @a3, frame.ray
			movi @a4, 0x4059000000000000
			addr_stack @a5, frame.hit
			invoke pt_fast.pt_fast_hit_bvh2
			if r0 ~= 1 then
				t0 = 101
				mem64[stack + frame.res] = t0
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @t0, frame.hit
				a0 = mem64[t0 + 0]
				movi @a1, 0x3FF0000000000000
				invoke _near6
				if r0 == 0 then
					t0 = 102
					mem64[stack + frame.res] = t0
				end
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @t0, frame.hit
				t0 = mem32[t0 + 60]
				if t0 ~= 0 then
					t0 = 103
					mem64[stack + frame.res] = t0
				end
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @t0, frame.hit
				a0 = mem64[t0 + 80]
				movi @a1, 0x3FD0000000000000
				invoke _near6
				if r0 == 0 then
					t0 = 104
					mem64[stack + frame.res] = t0
				end
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @t0, frame.hit
				a0 = mem64[t0 + 32]
				a1 = 0
				invoke _near6
				if r0 == 0 then
					t0 = 105
					mem64[stack + frame.res] = t0
				end
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @t0, frame.hit
				a0 = mem64[t0 + 48]
				movi @a1, 0x3FF0000000000000
				invoke _near6
				if r0 == 0 then
					t0 = 106
					mem64[stack + frame.res] = t0
				end
			end

			// ---- Ray B: (0.8,0.8,-1) +Z -> tri2 t=3 (near leaf misses, far leaf hits) ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FE999999999999A
				movi @a2, 0x3FE999999999999A
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x4059000000000000
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 1 then
					t0 = 110
					mem64[stack + frame.res] = t0
				else
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 0]
					movi @a1, 0x4008000000000000
					invoke _near6
					if r0 == 0 then
						t0 = 111
						mem64[stack + frame.res] = t0
					else
						addr_stack @t0, frame.hit
						t0 = mem32[t0 + 60]
						if t0 ~= 2 then
							t0 = 112
							mem64[stack + frame.res] = t0
						end
					end
				end
			end

			// ---- Ray edge: (0.25,0,-1) +Z -> tri0 t=1, bary_v=0 ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FD0000000000000
				a2 = 0
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x4059000000000000
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 1 then
					t0 = 120
					mem64[stack + frame.res] = t0
				else
					addr_stack @t0, frame.hit
					a0 = mem64[t0 + 88]
					a1 = 0
					invoke _near6
					if r0 == 0 then
						t0 = 121
						mem64[stack + frame.res] = t0
					end
				end
			end

			// ---- Behind-origin miss ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FD0000000000000
				movi @a2, 0x3FD0000000000000
				movi @a3, 0x4014000000000000        // 5.0
				a4 = 0
				invoke _set_ray
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x4059000000000000
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 0 then
					t0 = 130
					mem64[stack + frame.res] = t0
				end
			end

			// ---- Grazing parallel ray (+X in z=2 plane) miss ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FD0000000000000
				movi @a2, 0x3FD0000000000000
				movi @a3, 0x4000000000000000
				a4 = 1
				invoke _set_ray
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x4059000000000000
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 0 then
					t0 = 131
					mem64[stack + frame.res] = t0
				end
			end

			// ---- Outside-box miss ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FF8000000000000        // 1.5
				movi @a2, 0x3FE0000000000000        // 0.5
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x4059000000000000
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 0 then
					t0 = 132
					mem64[stack + frame.res] = t0
				end
			end

			// ---- best_t culling: ray A with best_t=0.5 / 1.0 (strict) / 2.0 ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FD0000000000000
				movi @a2, 0x3FD0000000000000
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x3FE0000000000000        // 0.5
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 0 then
					t0 = 140
					mem64[stack + frame.res] = t0
				end
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x3FF0000000000000        // 1.0 (strict t<best)
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 0 then
					t0 = 141
					mem64[stack + frame.res] = t0
				end
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x4000000000000000        // 2.0
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 1 then
					t0 = 142
					mem64[stack + frame.res] = t0
				end
			end

			// ---- NaN origin / zero direction / NaN best_t safety ----
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FD0000000000000
				movi @a2, 0x3FD0000000000000
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @t0, frame.ray
				movi @t1, 0x7FF8000000000000
				mem64[t0 + 0] = t1
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x4059000000000000
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 0 then
					t0 = 150
					mem64[stack + frame.res] = t0
				end
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FD0000000000000
				movi @a2, 0x3FD0000000000000
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @t0, frame.ray
				t1 = 0
				mem64[t0 + 40] = t1              // zero direction
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x4059000000000000
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 0 then
					t0 = 151
					mem64[stack + frame.res] = t0
				end
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FD0000000000000
				movi @a2, 0x3FD0000000000000
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @a0, frame.nodes
				addr_stack @a1, frame.accel
				addr_stack @a2, frame.map
				addr_stack @a3, frame.ray
				movi @a4, 0x7FF8000000000000        // NaN best_t
				addr_stack @a5, frame.hit
				invoke pt_fast.pt_fast_hit_bvh2
				if r0 ~= 0 then
					t0 = 152
					mem64[stack + frame.res] = t0
				end
			end

			// ---- Parity with independent reference for three rays ----
			// Ray A
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FD0000000000000
				movi @a2, 0x3FD0000000000000
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @a0, frame.mesh
				addr_stack @a1, frame.nodes
				addr_stack @a2, frame.accel
				addr_stack @a3, frame.map
				addr_stack @a4, frame.ray
				invoke _check_parity
				if r0 ~= 0 then
					t0 = 160
					t0 += r0
					mem64[stack + frame.res] = t0
				end
			end
			// Ray B
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FE999999999999A
				movi @a2, 0x3FE999999999999A
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @a0, frame.mesh
				addr_stack @a1, frame.nodes
				addr_stack @a2, frame.accel
				addr_stack @a3, frame.map
				addr_stack @a4, frame.ray
				invoke _check_parity
				if r0 ~= 0 then
					t0 = 170
					t0 += r0
					mem64[stack + frame.res] = t0
				end
			end
			// Ray edge
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				addr_stack @a0, frame.ray
				movi @a1, 0x3FD0000000000000
				a2 = 0
				movi @a3, 0xBFF0000000000000
				a4 = 0
				invoke _set_ray
				addr_stack @a0, frame.mesh
				addr_stack @a1, frame.nodes
				addr_stack @a2, frame.accel
				addr_stack @a3, frame.map
				addr_stack @a4, frame.ray
				invoke _check_parity
				if r0 ~= 0 then
					t0 = 180
					t0 += r0
					mem64[stack + frame.res] = t0
				end
			end

			r0 = mem64[stack + frame.res]
		end
		ret
	end

// Test 2: Pure-f32 A-Trous denoiser (variance reduction, edge preservation, NaN safety, row range)
align 4
test_denoise:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, locals(aov: u8[64], res: u64, idx: u64, k: u64, x: u64, y: u64, var1: u64, var2: u64, sum: u64, val: u64, t: u64, v2: u64), align 16
			t0 = 0
			mem64[stack + frame.res] = t0

			// aov descriptor 16x16
			addr_stack @a0, frame.aov
			a1 = 64
			invoke mem.zero
			addr_stack @t0, frame.aov
			movi @t1, 16
			mem32[t0 + rc.AovBuffer.width] = t1:32
			mem32[t0 + rc.AovBuffer.height] = t1:32
			addr @t1, g_beauty
			mem64[t0 + rc.AovBuffer.beauty] = t1
			addr @t1, g_albedo
			mem64[t0 + rc.AovBuffer.albedo] = t1
			addr @t1, g_normal
			mem64[t0 + rc.AovBuffer.normal] = t1
			addr @t1, g_depth
			mem64[t0 + rc.AovBuffer.depth] = t1
			addr @t1, g_tmp
			mem64[t0 + rc.AovBuffer.tmp_rgb] = t1

			// ===== Test 1: checkerboard noise variance reduction =====
			t0 = 0
			mem64[stack + frame.var1] = t0
			t0 = 0
			mem64[stack + frame.y] = t0
			while t0 <u 16 do
				t1 = 0
				mem64[stack + frame.x] = t1
				while t1 <u 16 do
					a0 = t0
					a0 <<= 4
					a0 += t1
					mem64[stack + frame.idx] = a0
					a1 = 12
					a0 *= a1
					mem64[stack + frame.k] = a0
					// depth = 2.0f
					addr @a0, g_depth
					a1 = mem64[stack + frame.idx]
					a1 <<= 2
					a0 += a1
					movi @a1, 0x40000000
					mem32[a0] = a1:32
					// normal = (0,0,1)
					addr @a0, g_normal
					a1 = mem64[stack + frame.k]
					a0 += a1
					a1 = 0
					mem32[a0 + 0] = a1:32
					mem32[a0 + 4] = a1:32
					movi @a1, 0x3F800000
					mem32[a0 + 8] = a1:32
					// albedo = 0.5
					addr @a0, g_albedo
					a1 = mem64[stack + frame.k]
					a0 += a1
					movi @a1, 0x3F000000
					mem32[a0 + 0] = a1:32
					mem32[a0 + 4] = a1:32
					mem32[a0 + 8] = a1:32
					// beauty checkerboard R=1.1 / 0.9, G=0.5, B=0.25
					a2 = mem64[stack + frame.x]
					a3 = mem64[stack + frame.y]
					a2 += a3
					a2 &= 1
					movi @a1, 0x3F8CCCCD
					if a2 ~= 0 then
						movi @a1, 0x3F666666
					end
					addr @a0, g_beauty
					a3 = mem64[stack + frame.k]
					a0 += a3
					mem32[a0 + 0] = a1:32
					movi @a2, 0x3F000000
					mem32[a0 + 4] = a2:32
					movi @a2, 0x3E800000
					mem32[a0 + 8] = a2:32
					// var1 += (R - 1)^2
					a0 = a1
					r0 = f32_to_f64(a0)
					a0 := r0
					movi @a1, 0x3FF0000000000000
					r0 = f64_sub(a0, a1)
					a0 := r0
					a1 = r0
					r0 = f64_mul(a0, a1)
					a0 := r0
					a1 = mem64[stack + frame.var1]
					r0 = f64_add(a0, a1)
					mem64[stack + frame.var1] = r0
					t1 = mem64[stack + frame.x]
					t1 += 1
					mem64[stack + frame.x] = t1
					t0 = mem64[stack + frame.y]
				end
				t0 += 1
				mem64[stack + frame.y] = t0
			end

			// step=1 denoise rows 0..16
			addr_stack @a0, frame.aov
			addr @a1, g_beauty
			addr @a2, g_tmp
			a3 = 1
			a4 = 0
			a5 = 16
			invoke pt_fast.pt_fast_denoise_rows

			// var2 & sum
			t0 = 0
			mem64[stack + frame.var2] = t0
			mem64[stack + frame.sum] = t0
			mem64[stack + frame.idx] = t0
			while t0 <u 256 do
				a0 = 12
				a0 *= t0
				mem64[stack + frame.k] = a0
				addr @a1, g_tmp
				a0 += a1
				a0 = mem32[a0]
				r0 = f32_to_f64(a0)
				mem64[stack + frame.val] = r0
				// sum += out
				a0 := r0
				a1 = mem64[stack + frame.sum]
				r0 = f64_add(a0, a1)
				mem64[stack + frame.sum] = r0
				// var2 += (out-1)^2
				a0 = mem64[stack + frame.val]
				movi @a1, 0x3FF0000000000000
				r0 = f64_sub(a0, a1)
				a0 := r0
				a1 = r0
				r0 = f64_mul(a0, a1)
				a0 := r0
				a1 = mem64[stack + frame.var2]
				r0 = f64_add(a0, a1)
				mem64[stack + frame.var2] = r0
				t0 = mem64[stack + frame.idx]
				t0 += 1
				mem64[stack + frame.idx] = t0
			end

			// var2 < 0.5 * var1
			a0 = mem64[stack + frame.var1]
			movi @a1, 0x3FE0000000000000
			r0 = f64_mul(a0, a1)
			a1 := r0
			a0 = mem64[stack + frame.var2]
			r0 = f64_cmp_lt(a0, a1)
			if r0 == 0 then
				t0 = 201
				mem64[stack + frame.res] = t0
			end
			// mean in (0.98, 1.02)
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = mem64[stack + frame.sum]
				movi @a1, 0x4070000000000000        // 256.0
				r0 = f64_div(a0, a1)
				mem64[stack + frame.val] = r0
				movi @a0, 0x3FEF5C28F5C28F5C        // 0.98
				a1 = mem64[stack + frame.val]
				r0 = f64_cmp_lt(a0, a1)
				if r0 == 0 then
					t0 = 202
					mem64[stack + frame.res] = t0
				else
					a0 = mem64[stack + frame.val]
					movi @a1, 0x3FF051EB851EB852    // 1.02
					r0 = f64_cmp_lt(a0, a1)
					if r0 == 0 then
						t0 = 203
						mem64[stack + frame.res] = t0
					end
				end
			end

			// ===== Test 2a: depth edge preservation =====
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				t0 = 0
				mem64[stack + frame.y] = t0
				while t0 <u 16 do
					t1 = 0
					mem64[stack + frame.x] = t1
					while t1 <u 16 do
						a0 = t0
						a0 <<= 4
						a0 += t1
						mem64[stack + frame.idx] = a0
						a1 = 12
						a0 *= a1
						mem64[stack + frame.k] = a0
						// depth: left 1.0f, right 5.0f
						addr @a0, g_depth
						a1 = mem64[stack + frame.idx]
						a1 <<= 2
						a0 += a1
						a2 = mem64[stack + frame.x]
						movi @a1, 0x3F800000
						if a2 >=u 8 then
							movi @a1, 0x40A00000
						end
						mem32[a0] = a1:32
						// normal z
						addr @a0, g_normal
						a1 = mem64[stack + frame.k]
						a0 += a1
						a1 = 0
						mem32[a0 + 0] = a1:32
						mem32[a0 + 4] = a1:32
						movi @a1, 0x3F800000
						mem32[a0 + 8] = a1:32
						// albedo 0.5
						addr @a0, g_albedo
						a1 = mem64[stack + frame.k]
						a0 += a1
						movi @a1, 0x3F000000
						mem32[a0 + 0] = a1:32
						mem32[a0 + 4] = a1:32
						mem32[a0 + 8] = a1:32
						// beauty R=1 left / 0 right
						addr @a0, g_beauty
						a1 = mem64[stack + frame.k]
						a0 += a1
						a2 = mem64[stack + frame.x]
						movi @a1, 0x3F800000
						if a2 >=u 8 then
							a1 = 0
						end
						mem32[a0 + 0] = a1:32
						movi @a2, 0x3F000000
						mem32[a0 + 4] = a2:32
						movi @a2, 0x3E800000
						mem32[a0 + 8] = a2:32
						t1 = mem64[stack + frame.x]
						t1 += 1
						mem64[stack + frame.x] = t1
						t0 = mem64[stack + frame.y]
					end
					t0 += 1
					mem64[stack + frame.y] = t0
				end

				addr_stack @a0, frame.aov
				addr @a1, g_beauty
				addr @a2, g_tmp
				a3 = 1
				a4 = 0
				a5 = 16
				invoke pt_fast.pt_fast_denoise_rows

				// left boundary pixel (7,4): idx=71, k=852 -> R == 1.0
				addr @t0, g_tmp
				a0 = mem32[t0 + 852]
				r0 = f32_to_f64(a0)
				a0 := r0
				movi @a1, 0x3FF0000000000000
				invoke _near6
				if r0 == 0 then
					t0 = 210
					mem64[stack + frame.res] = t0
				end
				// right boundary pixel (8,4): idx=72, k=864 -> R == 0.0
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr @t0, g_tmp
					a0 = mem32[t0 + 864]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = 0
					invoke _near6
					if r0 == 0 then
						t0 = 211
						mem64[stack + frame.res] = t0
					end
				end
			end

			// ===== Test 2b: albedo edge preservation =====
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				t0 = 0
				mem64[stack + frame.y] = t0
				while t0 <u 16 do
					t1 = 0
					mem64[stack + frame.x] = t1
					while t1 <u 16 do
						a0 = t0
						a0 <<= 4
						a0 += t1
						mem64[stack + frame.idx] = a0
						a1 = 12
						a0 *= a1
						mem64[stack + frame.k] = a0
						// depth 2.0
						addr @a0, g_depth
						a1 = mem64[stack + frame.idx]
						a1 <<= 2
						a0 += a1
						movi @a1, 0x40000000
						mem32[a0] = a1:32
						// normal z
						addr @a0, g_normal
						a1 = mem64[stack + frame.k]
						a0 += a1
						a1 = 0
						mem32[a0 + 0] = a1:32
						mem32[a0 + 4] = a1:32
						movi @a1, 0x3F800000
						mem32[a0 + 8] = a1:32
						// albedo left (0.9,0.1,0.1) right (0.1,0.9,0.1)
						addr @a0, g_albedo
						a1 = mem64[stack + frame.k]
						a0 += a1
						a2 = mem64[stack + frame.x]
						movi @a1, 0x3F666666        // 0.9
						movi @a3, 0x3DCCCCCD        // 0.1
						if a2 >=u 8 then
							movi @a1, 0x3DCCCCCD
							movi @a3, 0x3F666666
						end
						mem32[a0 + 0] = a1:32
						mem32[a0 + 4] = a3:32
						movi @a1, 0x3DCCCCCD
						mem32[a0 + 8] = a1:32
						// beauty R=1 left / 0 right
						addr @a0, g_beauty
						a1 = mem64[stack + frame.k]
						a0 += a1
						a2 = mem64[stack + frame.x]
						movi @a1, 0x3F800000
						if a2 >=u 8 then
							a1 = 0
						end
						mem32[a0 + 0] = a1:32
						movi @a2, 0x3F000000
						mem32[a0 + 4] = a2:32
						movi @a2, 0x3E800000
						mem32[a0 + 8] = a2:32
						t1 = mem64[stack + frame.x]
						t1 += 1
						mem64[stack + frame.x] = t1
						t0 = mem64[stack + frame.y]
					end
					t0 += 1
					mem64[stack + frame.y] = t0
				end

				addr_stack @a0, frame.aov
				addr @a1, g_beauty
				addr @a2, g_tmp
				a3 = 1
				a4 = 0
				a5 = 16
				invoke pt_fast.pt_fast_denoise_rows

				addr @t0, g_tmp
				a0 = mem32[t0 + 852]
				r0 = f32_to_f64(a0)
				a0 := r0
				movi @a1, 0x3FF0000000000000
				invoke _near6
				if r0 == 0 then
					t0 = 212
					mem64[stack + frame.res] = t0
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr @t0, g_tmp
					a0 = mem32[t0 + 864]
					r0 = f32_to_f64(a0)
					a0 := r0
					a1 = 0
					invoke _near6
					if r0 == 0 then
						t0 = 213
						mem64[stack + frame.res] = t0
					end
				end
			end

			// ===== Test 3: NaN safety =====
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				t0 = 0
				mem64[stack + frame.idx] = t0
				while t0 <u 256 do
					a1 = 12
					a0 = t0
					a0 *= a1
					// depth 2.0
					addr @a1, g_depth
					a2 = t0
					a2 <<= 2
					a1 += a2
					movi @a2, 0x40000000
					mem32[a1] = a2:32
					// normal z
					addr @a1, g_normal
					a1 += a0
					a2 = 0
					mem32[a1 + 0] = a2:32
					mem32[a1 + 4] = a2:32
					movi @a2, 0x3F800000
					mem32[a1 + 8] = a2:32
					// albedo 0.5
					addr @a1, g_albedo
					a1 += a0
					movi @a2, 0x3F000000
					mem32[a1 + 0] = a2:32
					mem32[a1 + 4] = a2:32
					mem32[a1 + 8] = a2:32
					// beauty all 1.0
					addr @a1, g_beauty
					a1 += a0
					movi @a2, 0x3F800000
					mem32[a1 + 0] = a2:32
					mem32[a1 + 4] = a2:32
					mem32[a1 + 8] = a2:32
					t0 = mem64[stack + frame.idx]
					t0 += 1
					mem64[stack + frame.idx] = t0
				end
				// NaN at pixel (8,8): idx=136 -> k=1632
				addr @t0, g_beauty
				movi @t1, 0x7FC00000
				mem32[t0 + 1632] = t1:32
				mem32[t0 + 1636] = t1:32
				mem32[t0 + 1640] = t1:32
				// Inf at pixel (7,8): idx=135 -> k=1620, G channel +4
				movi @t1, 0x7F800000
				mem32[t0 + 1624] = t1:32

				addr_stack @a0, frame.aov
				addr @a1, g_beauty
				addr @a2, g_tmp
				a3 = 1
				a4 = 0
				a5 = 16
				invoke pt_fast.pt_fast_denoise_rows

				// all 768 f32 outputs must be finite
				t0 = 0
				mem64[stack + frame.idx] = t0
				while t0 <u 768 do
					addr @a1, g_tmp
					a2 = t0
					a2 <<= 2
					a1 += a2
					a1 = mem32[a1]
					movi @a2, 0x7F800000
					a1 &= a2
					if a1 == a2 then
						t1 = 230
						mem64[stack + frame.res] = t1
						break
					end
					t0 = mem64[stack + frame.idx]
					t0 += 1
					mem64[stack + frame.idx] = t0
				end
				// far pixel (0,0) remains ~1.0
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr @t0, g_tmp
					a0 = mem32[t0 + 0]
					r0 = f32_to_f64(a0)
					a0 := r0
					movi @a1, 0x3FF0000000000000
					invoke _near6
					if r0 == 0 then
						t0 = 231
						mem64[stack + frame.res] = t0
					end
				end
			end

			// ===== Test 4: row-range isolation =====
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				// fill tmp with 7.0f marker
				t0 = 0
				mem64[stack + frame.idx] = t0
				while t0 <u 768 do
					addr @a1, g_tmp
					a2 = t0
					a2 <<= 2
					a1 += a2
					movi @a2, 0x40E00000        // 7.0f
					mem32[a1] = a2:32
					t0 = mem64[stack + frame.idx]
					t0 += 1
					mem64[stack + frame.idx] = t0
				end
				// constant beauty 1.0 / AOVs normal
				t0 = 0
				mem64[stack + frame.idx] = t0
				while t0 <u 256 do
					a1 = 12
					a0 = t0
					a0 *= a1
					addr @a1, g_depth
					a2 = t0
					a2 <<= 2
					a1 += a2
					movi @a2, 0x40000000
					mem32[a1] = a2:32
					addr @a1, g_normal
					a1 += a0
					a2 = 0
					mem32[a1 + 0] = a2:32
					mem32[a1 + 4] = a2:32
					movi @a2, 0x3F800000
					mem32[a1 + 8] = a2:32
					addr @a1, g_albedo
					a1 += a0
					movi @a2, 0x3F000000
					mem32[a1 + 0] = a2:32
					mem32[a1 + 4] = a2:32
					mem32[a1 + 8] = a2:32
					addr @a1, g_beauty
					a1 += a0
					movi @a2, 0x3F800000
					mem32[a1 + 0] = a2:32
					movi @a2, 0x3F000000
					mem32[a1 + 4] = a2:32
					movi @a2, 0x3E800000
					mem32[a1 + 8] = a2:32
					t0 = mem64[stack + frame.idx]
					t0 += 1
					mem64[stack + frame.idx] = t0
				end
				addr_stack @a0, frame.aov
				addr @a1, g_beauty
				addr @a2, g_tmp
				a3 = 1
				a4 = 2
				a5 = 6
				invoke pt_fast.pt_fast_denoise_rows
				// untouched rows 0,1,6,15 at x=3 must remain 7.0f
				// row0 x3: idx=3 k=36; row1 x3 idx=19 k=228; row6 x3 idx=99 k=1188; row15 x3 idx=243 k=2916
				movi @a2, 0x40E00000
				addr @t0, g_tmp
				a1 = mem32[t0 + 36]
				if a1 ~= a2 then
					t0 = 240
					mem64[stack + frame.res] = t0
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr @t0, g_tmp
					a1 = mem32[t0 + 228]
					if a1 ~= a2 then
						t0 = 241
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr @t0, g_tmp
					a1 = mem32[t0 + 1188]
					if a1 ~= a2 then
						t0 = 242
						mem64[stack + frame.res] = t0
					end
				end
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr @t0, g_tmp
					a1 = mem32[t0 + 2916]
					if a1 ~= a2 then
						t0 = 243
						mem64[stack + frame.res] = t0
					end
				end
				// processed pixel (3,3): idx=51 k=612 R ~ 1.0
				t0 = mem64[stack + frame.res]
				if t0 == 0 then
					addr @t0, g_tmp
					a0 = mem32[t0 + 612]
					r0 = f32_to_f64(a0)
					a0 := r0
					movi @a1, 0x3FF0000000000000
					invoke _near6
					if r0 == 0 then
						t0 = 244
						mem64[stack + frame.res] = t0
					end
				end
			end

			r0 = mem64[stack + frame.res]
		end
		ret
	end

// Test 3: tonemapper bit-exact parity with rc.ocio_tonemap_rgb across all 6 modes
align 4
test_tonemap:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, locals(tin: u8[64], tout: u8[24], lin: u8[24], srgb: u8[24], modes: u32[6], res: u64, mi: u64, pi: u64, ch: u64, k: u64, mode: u64), align 16
			t0 = 0
			mem64[stack + frame.res] = t0
			addr_stack @a0, frame.tin
			a1 = 64
			invoke mem.zero
			addr_stack @a0, frame.tout
			a1 = 24
			invoke mem.zero
			addr_stack @t0, frame.tin
			movi @t1, 0x3E000000
			mem32[t0 + 12] = t1:32
			mem32[t0 + 16] = t1:32
			mem32[t0 + 20] = t1:32
			movi @t1, 0x3F800000
			mem32[t0 + 24] = t1:32
			movi @t1, 0x3F000000
			mem32[t0 + 28] = t1:32
			movi @t1, 0x3E4CCCCD
			mem32[t0 + 32] = t1:32
			movi @t1, 0x40800000
			mem32[t0 + 36] = t1:32
			movi @t1, 0x3F800000
			mem32[t0 + 40] = t1:32
			movi @t1, 0x3DCCCCCD
			mem32[t0 + 44] = t1:32
			movi @t1, 0x3A83126F
			mem32[t0 + 48] = t1:32
			movi @t1, 0x3B03126F
			mem32[t0 + 52] = t1:32
			movi @t1, 0x3B83126F
			mem32[t0 + 56] = t1:32
			// modes 0..5
			addr_stack @t0, frame.modes
			t1 = 0
			while t1 <u 6 do
				a1 = t1
				a2 = t1
				a2 <<= 2
				a2 += t0
				mem32[a2] = a1:32
				t1 += 1
			end

			// outer mode loop
			t0 = 0
			mem64[stack + frame.mi] = t0
			while t0 <u 6 do
				addr_stack @t1, frame.modes
				a0 = t0
				a0 <<= 2
				a0 += t1
				a0 = mem32[a0]
				mem64[stack + frame.mode] = a0
				addr_stack @a0, frame.tin
				addr_stack @a1, frame.tout
				a2 = 5
				a3 = 0
				a4 = 1
				a5 = mem64[stack + frame.mode]
				invoke pt_fast.pt_fast_tonemap_rows

				// inner pixel loop
				t0 = 0
				mem64[stack + frame.pi] = t0
				while t0 <u 5 do
					a2 = t0
					t1 = 12
					a2 *= t1
					mem64[stack + frame.k] = a2
					addr_stack @t1, frame.tin
					t1 += a2
					addr_stack @t0, frame.lin
					a0 = mem32[t1 + 0]
					r0 = f32_to_f64(a0)
					mem64[t0 + 0] = r0
					a0 = mem32[t1 + 4]
					r0 = f32_to_f64(a0)
					mem64[t0 + 8] = r0
					a0 = mem32[t1 + 8]
					r0 = f32_to_f64(a0)
					mem64[t0 + 16] = r0

					a0 = mem64[stack + frame.mode]
					if a0 == 0 then
						a0 = 2
					end
					addr_stack @a1, frame.lin
					addr_stack @a2, frame.srgb
					invoke rc.ocio_tonemap_rgb

					// compare 3 channels
					t0 = 0
					mem64[stack + frame.ch] = t0
					while t0 <u 3 do
						addr_stack @a0, frame.srgb
						a1 = t0
						a1 <<= 3
						a0 += a1
						a0 = mem64[a0]
						movi @a1, 0x406FE00000000000    // 255.0
						r0 = f64_mul(a0, a1)
						a0 := r0
						movi @a1, 0x3FE0000000000000    // 0.5
						r0 = f64_add(a0, a1)
						a0 := r0
						r0 = f64_to_i64(a0)
						if r0 <s 0 then
							r0 = 0
						elseif r0 >u 255 then
							r0 = 255
						end
						a1 = mem64[stack + frame.pi]
						a1 <<= 2
						a1 += t0
						addr_stack @a2, frame.tout
						a2 += a1
						a2 = mem8[a2]
						if a2 ~= r0 then
							a2 = 700
							a3 = mem64[stack + frame.pi]
							a2 += a3
							a2 <<= 2
							a2 += t0
							a3 = mem64[stack + frame.mode]
							a2 += a3
							a2 <<= 6
							mem64[stack + frame.res] = a2
						end
						t0 = mem64[stack + frame.ch]
						t0 += 1
						mem64[stack + frame.ch] = t0
					end

					// alpha == 255
					a1 = mem64[stack + frame.pi]
					a1 <<= 2
					addr_stack @a2, frame.tout
					a2 += a1
					a2 = mem8[a2 + 3]
					if a2 ~= 255 then
						a2 = 699
						mem64[stack + frame.res] = a2
					end
					t0 = mem64[stack + frame.pi]
					t0 += 1
					mem64[stack + frame.pi] = t0
				end
				t0 = mem64[stack + frame.mi]
				t0 += 1
				mem64[stack + frame.mi] = t0
			end
			r0 = mem64[stack + frame.res]
		end
		ret
	end

// Test 3b: +Inf HDR channel regression: Filmic / Khronos Neutral / ACES 2.0 must map cleanly to 255 (never NaN/0)
align 4
test_tonemap_inf:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, locals(tin: f32[3], tout: u8[4], res: u64, mi: u64, modes: u32[3], ch: u64), align 16
			t0 = 0
			mem64[stack + frame.res] = t0
			// +Inf f32 (0x7F800000) in all three channels
			movi @t1, 0x7F800000
			addr_stack @t0, frame.tin
			mem32[t0 + 0] = t1:32
			mem32[t0 + 4] = t1:32
			mem32[t0 + 8] = t1:32
			// Modes to verify: 3 = FILMIC, 4 = KHRONOS_PBR_NEUTRAL, 5 = ACES_2_0
			addr_stack @t0, frame.modes
			t1 = 3
			mem32[t0 + 0] = t1:32
			t1 = 4
			mem32[t0 + 4] = t1:32
			t1 = 5
			mem32[t0 + 8] = t1:32

			t0 = 0
			mem64[stack + frame.mi] = t0
			while t0 <u 3 do
				addr_stack @t1, frame.modes
				a0 = t0
				a0 <<= 2
				a0 += t1
				a5 = mem32[a0]
				addr_stack @a0, frame.tin
				addr_stack @a1, frame.tout
				a2 = 1
				a3 = 0
				a4 = 1
				invoke pt_fast.pt_fast_tonemap_rows
				// Every channel must be 255 and alpha 255
				t0 = 0
				mem64[stack + frame.ch] = t0
				while t0 <u 4 do
					addr_stack @a1, frame.tout
					a1 += t0
					a1 = mem8[a1]
					if a1 ~= 255 then
						t0 = 450
						t1 = mem64[stack + frame.mi]
						t0 += t1
						mem64[stack + frame.res] = t0
					end
					t0 = mem64[stack + frame.ch]
					t0 += 1
					mem64[stack + frame.ch] = t0
				end
				t0 = mem64[stack + frame.mi]
				t0 += 1
				mem64[stack + frame.mi] = t0
			end
			r0 = mem64[stack + frame.res]
		end
		ret
	end

// Test 4: cgroup v2 cpu.max quota-aware effective CPU count
align 4
test_cpus:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, locals(buf: u8[128], res: u64, fd: u64, n: u64, i: u64, quota: u64, period: u64, digits: u64, valid: u64, hosts: u32[4], t: u64, eff: u64, exp: u64, c: u64), align 16
			t0 = 0
			mem64[stack + frame.res] = t0
			mem64[stack + frame.valid] = t0
			mem64[stack + frame.quota] = t0
			mem64[stack + frame.period] = t0
			// hosts = [4, 8, 32, 64]
			addr_stack @t0, frame.hosts
			t1 = 4
			mem32[t0 + 0] = t1:32
			t1 = 8
			mem32[t0 + 4] = t1:32
			t1 = 32
			mem32[t0 + 8] = t1:32
			t1 = 64
			mem32[t0 + 12] = t1:32
			// degenerate host counts clamp to 1
			a0 = 0
			invoke pt_fast.pt_effective_cpus
			if r0 ~= 1 then
				t0 = 301
				mem64[stack + frame.res] = t0
			end
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				a0 = 1
				invoke pt_fast.pt_effective_cpus
				if r0 ~= 1 then
					t0 = 302
					mem64[stack + frame.res] = t0
				end
			end
			// Read /sys/fs/cgroup/cpu.max to independently derive expected
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				movi @a0, -100
				addr @a1, s_cpu_max
				movi @a2, 0x80000
				a3 = 0
				invoke linux.openat
				if r0 <s 0 then
					t0 = 0
					mem64[stack + frame.valid] = t0
				else
					mem64[stack + frame.fd] = r0
					a0 := r0
					addr_stack @a1, frame.buf
					a2 = 128
					invoke linux.read
					mem64[stack + frame.n] = r0
					a0 = mem64[stack + frame.fd]
					invoke linux.close
					t0 = mem64[stack + frame.n]
					if t0 <=s 0 then
						t0 = 0
						mem64[stack + frame.valid] = t0
					else
						// parse quota / period
						t0 = 0
						mem64[stack + frame.i] = t0
						mem64[stack + frame.digits] = t0
						mem64[stack + frame.quota] = t0
						t0 = 1
						while t0 ~= 0 do
							t1 = mem64[stack + frame.i]
							a1 = mem64[stack + frame.n]
							if t1 >=u a1 then
								break
							end
							addr_stack @a0, frame.buf
							a0 += t1
							a0 = mem8[a0]
							t1 = 0
							if a0 >=u 48 then
								if a0 <=u 57 then
									t1 = 1
								end
							end
							if t1 == 0 then
								break
							end
							a2 = mem64[stack + frame.quota]
							a3 = 10
							a2 *= a3
							a0 -= 48
							a2 += a0
							mem64[stack + frame.quota] = a2
							a2 = mem64[stack + frame.digits]
							a2 += 1
							mem64[stack + frame.digits] = a2
							a2 = mem64[stack + frame.i]
							a2 += 1
							mem64[stack + frame.i] = a2
							t0 = 1
						end
						// skip whitespace
						while t0 ~= 0 do
							t1 = mem64[stack + frame.i]
							a1 = mem64[stack + frame.n]
							if t1 >=u a1 then
								break
							end
							addr_stack @a0, frame.buf
							a0 += t1
							a0 = mem8[a0]
							if a0 <=u 32 then
								a2 = mem64[stack + frame.i]
								a2 += 1
								mem64[stack + frame.i] = a2
							else
								break
							end
						end
						t0 = 0
						mem64[stack + frame.digits] = t0
						t0 = 1
						while t0 ~= 0 do
							t1 = mem64[stack + frame.i]
							a1 = mem64[stack + frame.n]
							if t1 >=u a1 then
								break
							end
							addr_stack @a0, frame.buf
							a0 += t1
							a0 = mem8[a0]
							t1 = 0
							if a0 >=u 48 then
								if a0 <=u 57 then
									t1 = 1
								end
							end
							if t1 == 0 then
								break
							end
							a2 = mem64[stack + frame.period]
							a3 = 10
							a2 *= a3
							a0 -= 48
							a2 += a0
							mem64[stack + frame.period] = a2
							a2 = mem64[stack + frame.digits]
							a2 += 1
							mem64[stack + frame.digits] = a2
							a2 = mem64[stack + frame.i]
							a2 += 1
							mem64[stack + frame.i] = a2
							t0 = 1
						end
						t0 = 1
						a2 = mem64[stack + frame.quota]
						if a2 == 0 then
							t0 = 0
						end
						a2 = mem64[stack + frame.digits]
						if a2 == 0 then
							t0 = 0
						end
						a2 = mem64[stack + frame.period]
						if a2 == 0 then
							t0 = 0
						end
						mem64[stack + frame.valid] = t0
					end
				end
			end

			// Compare expected vs actual across hosts
			t0 = mem64[stack + frame.res]
			if t0 == 0 then
				t0 = 0
				mem64[stack + frame.t] = t0
				while t0 <u 4 do
					addr_stack @a1, frame.hosts
					a2 = t0
					a2 <<= 2
					a1 += a2
					a1 = mem32[a1]
					mem64[stack + frame.exp] = a1
					a0 = a1
					invoke pt_fast.pt_effective_cpus
					mem64[stack + frame.eff] = r0
					t1 = mem64[stack + frame.valid]
					if t1 == 0 then
						t1 = mem64[stack + frame.exp]
					else
						a0 = mem64[stack + frame.quota]
						a1 = mem64[stack + frame.period]
						if_arch x86
							mov rax, @a0
							xor edx, edx
							div @a1
							mov @a0, rax
							mov @a1, rdx
						elseif_arch aarch64
							mov @a2, @a0
							udiv @a0, @a2, @a1
							msub @a2, @a0, @a1, @a2
							mov @a1, @a2
						end
						t1 = a0
						if a1 ~= 0 then
							t1 += 1
						end
						if t1 <u 1 then
							t1 = 1
						end
						a2 = mem64[stack + frame.exp]
						if a2 <u t1 then
							t1 = a2
						end
					end
					t0 = mem64[stack + frame.t]
					a0 = mem64[stack + frame.eff]
					if a0 ~= t1 then
						t0 = 320
						a3 = mem64[stack + frame.t]
						t0 += a3
						mem64[stack + frame.res] = t0
						break
					end
					t0 += 1
					mem64[stack + frame.t] = t0
				end
			end
			r0 = mem64[stack + frame.res]
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(res: u64), align 16
			t0 = 0
			mem64[stack + frame.res] = t0
			invoke test_hit
			if r0 ~= 0 then
				mem64[stack + frame.res] = r0
			else
				invoke test_denoise
				if r0 ~= 0 then
					mem64[stack + frame.res] = r0
				else
					invoke test_tonemap
					if r0 ~= 0 then
						mem64[stack + frame.res] = r0
					else
						invoke test_tonemap_inf
						if r0 ~= 0 then
							mem64[stack + frame.res] = r0
						else
							invoke test_cpus
							if r0 ~= 0 then
								mem64[stack + frame.res] = r0
							else
								a0 = 1
								addr @a1, s_pass
								addr @a2, s_pass_end
								a2 -= a1
								invoke linux.write_all
							end
						end
					end
				end
			end
			r0 = mem64[stack + frame.res]
		end
		ret
	end

emit mem.text
emit algo.text
emit linux.text
emit fb.text
emit m3d.text
emit fm.text
emit rc.text
emit pt_fast.text

align 0x1000
rx_end:

ro_start:
s_pass:     byte "PASS: test_pt_fast (BVH2 hit parity + culling, f32 A-Trous denoise, tonemap parity + Inf regression, cgroup CPUs)\n"
s_pass_end:
s_cpu_max:  byte "/sys/fs/cgroup/cpu.max", 0

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_beauty: reserve u8[3072], align=64
g_albedo: reserve u8[3072], align=64
g_normal: reserve u8[3072], align=64
g_depth:  reserve u8[1024], align=64
g_tmp:    reserve u8[3072], align=64
mem_end:
end
