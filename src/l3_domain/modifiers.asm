// src/l3_domain/modifiers.asm — Layer 3: Canonical 85-Modifier Stack Dispatch & Procedural Mesh/Deform/SDF Kernels
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh,csg,brick_tree}.asm,
//               src/l3_domain/sdf/field.asm, src/l5_lang/topics.asm, std/mem.asm, std/os/vm.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/mem.asm" as mem
import "std/os/vm.asm" as vm

// Canonical Modifier IDs (1:1 synchronized with tools/gen_registry.py MODIFIERS_85!)
enum ModKind
	ARRAY
	BEVEL
	BOOLEAN
	MIRROR = 7
	SOLIDIFY = 12
	SUBSURF
	TRIANGULATE
	TO_SDF = 18
	TO_VOXEL
	TO_MESH
	CAST = 23
	DISPLACE = 25
	SIMPLE_DEFORM = 32
	SMOOTH
	WAVE = 37
	SDF_WARP = 39
	TAPER
	TWIST
	BEND
	STRETCH
end

// ---- Contracts ----

// _mod_ensure_cap(arg0=*EditMesh, arg1=need_verts, arg2=need_tris) -> ret0=REGI_OK|err
contract _mod_ensure_cap
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 384
	stack_net 0
end

// mod_apply_mesh(arg0=mod_id, arg1=*EditMesh dst_inout, arg2=p0_f64, arg3=p1_f64, arg4=p2_u64) -> ret0=REGI_OK|err
contract apply_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// mod_mirror_mesh(arg0=*EditMesh dst_inout, arg1=axis_mask b0=X,b1=Y,b2=Z) -> ret0=REGI_OK|err
contract mirror_mesh
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// mod_array_linear(arg0=*EditMesh dst_inout, arg1=count, arg2=dx_f64, arg3=dy_f64, arg4=dz_f64) -> ret0=REGI_OK|err
contract array_linear
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

// mod_deform_twist_taper(arg0=*EditMesh dst_inout, arg1=mode(0=twist,1=taper,2=wave,3=stretch), arg2=factor_f64) -> ret0=REGI_OK|err
contract deform_twist_taper
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

// _mod_find_or_add_vert(arg0=*EditMesh, arg1=*EdgeMap, arg2=mask, arg3=u, arg4=v, arg5=opp) -> ret0=mid_vert_idx
contract _mod_find_or_add_vert
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 256
	stack_net 0
end

// _mod_loop_smooth(arg0=*EditMesh, arg1=*EdgeMap, arg2=cap, arg3=vc0) -> ret0=REGI_OK|err
contract _mod_loop_smooth
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 384
	stack_net 0
end

// mod_subdivide_mid(arg0=*EditMesh dst_inout) -> ret0=REGI_OK|err
contract subdivide_mid
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

region text

// ---- Helper: Grow EditMesh SoA capacity in-place if below (need_v, need_t) ----
align 4
_mod_ensure_cap:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(tmp: u8[96], vc: u64, tc: u64), align 16
			let mp @ abi.s0, nv @ abi.s1, nt @ abi.s2
			mp = a0
			nv = a1
			nt = a2
			r0 = abi0.REGI_OK

			t0 = mem32[mp + abi0.EditMesh.vert_capacity]
			t1 = mem32[mp + abi0.EditMesh.tri_capacity]
			if t0 >=u nv then
				if t1 >=u nt then
					r0 = abi0.REGI_OK
				else
					t0 = 0
				end
			else
				t0 = 0
			end

			if t0 == 0 then
				t0 = mem32[mp + abi0.EditMesh.vert_capacity]
				if nv <u t0 then
					nv = t0
				end
				t1 = mem32[mp + abi0.EditMesh.tri_capacity]
				if nt <u t1 then
					nt = t1
				end
				addr_stack @a0, frame.tmp
				a1 = nv
				a2 = nt
				invoke em.init
				if r0 == 0 then
					t0 = mem32[mp + abi0.EditMesh.vert_count]
					mem64[stack + frame.vc] = t0
					t1 = mem32[mp + abi0.EditMesh.tri_count]
					mem64[stack + frame.tc] = t1
					addr_stack @a0, frame.tmp
					mem32[a0 + abi0.EditMesh.vert_count] = t0:32
					mem32[a0 + abi0.EditMesh.tri_count] = t1:32
					t0 = mem32[mp + abi0.EditMesh.mat_rgba]
					mem32[a0 + abi0.EditMesh.mat_rgba] = t0:32
					t0 = mem32[mp + abi0.EditMesh.mat_mr]
					mem32[a0 + abi0.EditMesh.mat_mr] = t0:32

					a2 = mem64[stack + frame.vc]
					a2 <<= 3
					if a2 >u 0 then
						addr_stack @t0, frame.tmp
						a0 = mem64[t0 + abi0.EditMesh.verts_x]
						a1 = mem64[mp + abi0.EditMesh.verts_x]
						invoke mem.copy
						addr_stack @t0, frame.tmp
						a0 = mem64[t0 + abi0.EditMesh.verts_y]
						a1 = mem64[mp + abi0.EditMesh.verts_y]
						a2 = mem64[stack + frame.vc]
						a2 <<= 3
						invoke mem.copy
						addr_stack @t0, frame.tmp
						a0 = mem64[t0 + abi0.EditMesh.verts_z]
						a1 = mem64[mp + abi0.EditMesh.verts_z]
						a2 = mem64[stack + frame.vc]
						a2 <<= 3
						invoke mem.copy
					end

					a2 = mem64[stack + frame.tc]
					a2 <<= 2
					if a2 >u 0 then
						addr_stack @t0, frame.tmp
						a0 = mem64[t0 + abi0.EditMesh.tris_i0]
						a1 = mem64[mp + abi0.EditMesh.tris_i0]
						invoke mem.copy
						addr_stack @t0, frame.tmp
						a0 = mem64[t0 + abi0.EditMesh.tris_i1]
						a1 = mem64[mp + abi0.EditMesh.tris_i1]
						a2 = mem64[stack + frame.tc]
						a2 <<= 2
						invoke mem.copy
						addr_stack @t0, frame.tmp
						a0 = mem64[t0 + abi0.EditMesh.tris_i2]
						a1 = mem64[mp + abi0.EditMesh.tris_i2]
						a2 = mem64[stack + frame.tc]
						a2 <<= 2
						invoke mem.copy
						addr_stack @t0, frame.tmp
						a0 = mem64[t0 + abi0.EditMesh.tri_tags]
						a1 = mem64[mp + abi0.EditMesh.tri_tags]
						a2 = mem64[stack + frame.tc]
						a2 <<= 1
						invoke mem.copy
					end

					a0 = mp
					invoke em.free
					a0 = mp
					addr_stack @a1, frame.tmp
					a2 = abi0.EditMesh.SIZE
					invoke mem.copy
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ---- Mirror Modifier (Watertight! Symmetry-Plane Welding + Discards Coplanar Symmetry Faces + Flips Winding) ----

// mod_mirror_mesh(arg0=*EditMesh, arg1=axis_mask b0=X,b1=Y,b2=Z) -> ret0=REGI_OK|err
align 4
mirror_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vc: u64, tc: u64, vx: u64, vy: u64, vz: u64, msk: u64, vmap_sz: u64, w_tri: u64, rc: u64), align 16
			let mp @ abi.s0, i @ abi.s1, axi @ abi.s2, vmap @ abi.s3
			mp = a0
			mem64[stack + frame.msk] = a1
			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0

			// Apply mirroring sequentially for each set axis bit (X=0, Y=1, Z=2)
			axi = 0
			while axi <u 3 do
				t0 = mem64[stack + frame.msk]
				t1 = t0
				t1 >>= 1
				mem64[stack + frame.msk] = t1
				t0 &= 1
				if t0 ~= 0 then
					t0 = mem32[mp + abi0.EditMesh.vert_count]
					mem64[stack + frame.vc] = t0
					t1 = mem32[mp + abi0.EditMesh.tri_count]
					mem64[stack + frame.tc] = t1
					if t0 >u 0 then
						a1 = t0
						a1 <<= 1
						a2 = t1
						a2 <<= 1
						a0 = mp
						invoke _mod_ensure_cap
						if r0 ~= 0 then
							mem64[stack + frame.rc] = r0
							break
						end

						// Allocate old_vid -> mirrored_vid map (u32[vc], page-aligned)
						// Vertices on symmetry plane |coord[axi]| <= 1e-6 weld to themselves (vmap[i] == i < vc)!
						a0 = mem64[stack + frame.vc]
						a0 <<= 2
						a0 += 4095
						movi @t0, 0xFFFFFFFFFFFFF000
						a0 &= t0
						mem64[stack + frame.vmap_sz] = a0
						invoke vm.alloc_rw
						if r0 == 0 then
							t0 = abi0.REGI_ERR_OOM
							mem64[stack + frame.rc] = t0
							break
						end
						vmap = r0

						// 1. Mirror vertices, welding any vertex within 1e-6 of coord[axi] == 0 onto itself!
						i = 0
						t1 = mem64[stack + frame.vc]
						while i <u t1 do
							t0 = i
							t0 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a0 + t0]
							mem64[stack + frame.vx] = a0
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a0 = mem64[a0 + t0]
							mem64[stack + frame.vy] = a0
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a0 = mem64[a0 + t0]
							mem64[stack + frame.vz] = a0

							if axi == 0 then
								a0 = mem64[stack + frame.vx]
							elseif axi == 1 then
								a0 = mem64[stack + frame.vy]
							else
								a0 = mem64[stack + frame.vz]
							end
							invoke fm.abs
							a0 := r0
							movi @a1, 0x3EB0C6F7A0B5ED8D        // 1e-6 symmetry-plane weld tolerance
							invoke fm.cmp_le
							if r0 ~= 0 then
								// Weld onto original vertex index i!
								t0 = i
								t0 <<= 2
								mem32[vmap + t0] = i:32
							else
								if axi == 0 then
									a0 = mem64[stack + frame.vx]
									invoke fm.neg
									mem64[stack + frame.vx] = r0
								elseif axi == 1 then
									a0 = mem64[stack + frame.vy]
									invoke fm.neg
									mem64[stack + frame.vy] = r0
								else
									a0 = mem64[stack + frame.vz]
									invoke fm.neg
									mem64[stack + frame.vz] = r0
								end

								a0 = mp
								a1 = mem64[stack + frame.vx]
								a2 = mem64[stack + frame.vy]
								a3 = mem64[stack + frame.vz]
								invoke em.add_vertex
								t0 = i
								t0 <<= 2
								mem32[vmap + t0] = r0:32
							end
							i += 1
							t1 = mem64[stack + frame.vc]
						end

						// 2. Compact original triangles, discarding any triangle whose 3 vertices all lie on the symmetry plane!
						t0 = 0
						mem64[stack + frame.w_tri] = t0
						i = 0
						t1 = mem64[stack + frame.tc]
						while i <u t1 do
							t0 = i
							t0 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a1 = mem32[a0 + t0]
							mem64[stack + frame.vx] = a1        // a
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a2 = mem32[a0 + t0]
							mem64[stack + frame.vy] = a2        // b
							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a3 = mem32[a0 + t0]
							mem64[stack + frame.vz] = a3        // c

							// On-plane iff vmap[a]==a && vmap[b]==b && vmap[c]==c
							a4 = 1
							t0 = a1
							t0 <<= 2
							t0 = mem32[vmap + t0]
							if t0 ~= a1 then
								a4 = 0
							end
							t0 = a2
							t0 <<= 2
							t0 = mem32[vmap + t0]
							if t0 ~= a2 then
								a4 = 0
							end
							t0 = a3
							t0 <<= 2
							t0 = mem32[vmap + t0]
							if t0 ~= a3 then
								a4 = 0
							end

							if a4 == 0 then
								a4 = mem64[stack + frame.w_tri]
								if a4 ~= i then
									t0 = a4
									t0 <<= 2
									a0 = mem64[mp + abi0.EditMesh.tris_i0]
									mem32[a0 + t0] = a1:32
									a0 = mem64[mp + abi0.EditMesh.tris_i1]
									mem32[a0 + t0] = a2:32
									a0 = mem64[mp + abi0.EditMesh.tris_i2]
									mem32[a0 + t0] = a3:32
									a0 = mem64[mp + abi0.EditMesh.tri_tags]
									t0 = i
									t0 <<= 1
									a1 = mem16[a0 + t0]
									t0 = a4
									t0 <<= 1
									mem16[a0 + t0] = a1
								end
								a4 += 1
								mem64[stack + frame.w_tri] = a4
							end
							i += 1
							t1 = mem64[stack + frame.tc]
						end
						t0 = mem64[stack + frame.w_tri]
						mem32[mp + abi0.EditMesh.tri_count] = t0:32

						// 3. Append mirrored triangles with REVERSED winding (vmap[i0], vmap[i2], vmap[i1])!
						i = 0
						t1 = mem64[stack + frame.w_tri]
						while i <u t1 do
							t0 = i
							t0 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a1 = mem32[a0 + t0]
							a1 <<= 2
							a1 = mem32[vmap + a1]
							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a2 = mem32[a0 + t0]
							a2 <<= 2
							a2 = mem32[vmap + a2]
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a3 = mem32[a0 + t0]
							a3 <<= 2
							a3 = mem32[vmap + a3]
							a0 = mem64[mp + abi0.EditMesh.tri_tags]
							t0 = i
							t0 <<= 1
							a4 = mem16[a0 + t0]
							a0 = mp
							invoke em.add_triangle
							i += 1
							t1 = mem64[stack + frame.w_tri]
						end

						a0 = vmap
						a1 = mem64[stack + frame.vmap_sz]
						invoke vm.free
					end
				end
				axi += 1
			end
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Linear Array Modifier (N copies stepped by dx, dy, dz) ----

// mod_array_linear(arg0=*EditMesh, arg1=count, arg2=dx_f64, arg3=dy_f64, arg4=dz_f64) -> ret0=REGI_OK
align 4
array_linear:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cnt: u64, dx: u64, dy: u64, dz: u64, vc: u64, tc: u64, ox: u64, oy: u64, oz: u64, vx: u64, vy: u64, vz: u64), align 16
			let mp @ abi.s0, k @ abi.s1, i @ abi.s2, vbase @ abi.s3
			mp = a0
			mem64[stack + frame.cnt] = a1
			mem64[stack + frame.dx] = a2
			mem64[stack + frame.dy] = a3
			mem64[stack + frame.dz] = a4

			t0 = mem32[mp + abi0.EditMesh.vert_count]
			mem64[stack + frame.vc] = t0
			t0 = mem32[mp + abi0.EditMesh.tri_count]
			mem64[stack + frame.tc] = t0

			r0 = abi0.REGI_OK
			if a1 >u 1 then
				a1 = mem64[stack + frame.vc]
				t0 = mem64[stack + frame.cnt]
				a1 *= t0
				a2 = mem64[stack + frame.tc]
				a2 *= t0
				a0 = mp
				invoke _mod_ensure_cap
				if r0 == 0 then
					k = 1
					t1 = mem64[stack + frame.cnt]
					while k <u t1 do
						vbase = mem32[mp + abi0.EditMesh.vert_count]
						a0 = k
						invoke fm.from_i64
						mem64[stack + frame.ox] = r0        // fk
						a0 := r0
						a1 = mem64[stack + frame.dx]
						invoke fm.mul
						mem64[stack + frame.vx] = r0        // k*dx
						a0 = mem64[stack + frame.ox]
						a1 = mem64[stack + frame.dy]
						invoke fm.mul
						mem64[stack + frame.vy] = r0        // k*dy
						a0 = mem64[stack + frame.ox]
						a1 = mem64[stack + frame.dz]
						invoke fm.mul
						mem64[stack + frame.vz] = r0        // k*dz

						i = 0
						t1 = mem64[stack + frame.vc]
						while i <u t1 do
							t0 = i
							t0 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a0 + t0]
							a1 = mem64[stack + frame.vx]
							invoke fm.add
							mem64[stack + frame.ox] = r0

							t0 = i
							t0 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a0 = mem64[a0 + t0]
							a1 = mem64[stack + frame.vy]
							invoke fm.add
							mem64[stack + frame.oy] = r0

							t0 = i
							t0 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a0 = mem64[a0 + t0]
							a1 = mem64[stack + frame.vz]
							invoke fm.add
							a3 = r0
							a0 = mp
							a1 = mem64[stack + frame.ox]
							a2 = mem64[stack + frame.oy]
							invoke em.add_vertex
							i += 1
							t1 = mem64[stack + frame.vc]
						end

						i = 0
						t1 = mem64[stack + frame.tc]
						while i <u t1 do
							t0 = i
							t0 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a1 = mem32[a0 + t0]
							a1 += vbase
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a2 = mem32[a0 + t0]
							a2 += vbase
							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a3 = mem32[a0 + t0]
							a3 += vbase
							a0 = mem64[mp + abi0.EditMesh.tri_tags]
							t0 = i
							t0 <<= 1
							a4 = mem16[a0 + t0]
							a0 = mp
							invoke em.add_triangle
							i += 1
							t1 = mem64[stack + frame.tc]
						end

						k += 1
						t1 = mem64[stack + frame.cnt]
					end
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ---- Analytic 3D Mesh Deformers (Twist, Taper, Wave, Stretch) ----

// mod_deform_twist_taper(arg0=*EditMesh, arg1=mode 0=twist|1=taper|2=wave|3=stretch, arg2=factor_f64) -> ret0=REGI_OK
align 4
deform_twist_taper:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], fac: u64, zmin: u64, zspan: u64, vx: u64, vy: u64, vz: u64, cth: u64, sth: u64, nx: u64), align 16
			let mp @ abi.s0, mode @ abi.s1, i @ abi.s2, vc @ abi.s3
			mp = a0
			mode = a1
			mem64[stack + frame.fac] = a2

			a0 = mp
			addr_stack @a1, frame.inv
			invoke em.compute_invariants

			addr_stack @a0, frame.inv
			t0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
			mem64[stack + frame.zmin] = t0
			a1 = t0
			a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
			invoke fm.sub
			movi @a1, 0x3E112E0BE826D695            // 1e-9
			a0 := r0
			invoke fm.max
			mem64[stack + frame.zspan] = r0

			vc = mem32[mp + abi0.EditMesh.vert_count]
			i = 0
			while i <u vc do
				t0 = i
				t0 <<= 3
				a0 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a0 + t0]
				mem64[stack + frame.vx] = a0
				a0 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a0 + t0]
				mem64[stack + frame.vy] = a0
				a0 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a0 + t0]
				mem64[stack + frame.vz] = a0

				// u = (z - zmin) / zspan in [0, 1]
				a0 = mem64[stack + frame.vz]
				a1 = mem64[stack + frame.zmin]
				invoke fm.sub
				a0 := r0
				a1 = mem64[stack + frame.zspan]
				invoke fm.div
				mem64[stack + frame.nx] = r0        // u

				match mode
					when 0 then
						// TWIST: theta = factor * u; (x', y') = (x*cos - y*sin, x*sin + y*cos)
						a0 := r0
						a1 = mem64[stack + frame.fac]
						invoke fm.mul
						mem64[stack + frame.nx] = r0    // theta
						a0 := r0
						invoke fm.cos
						mem64[stack + frame.cth] = r0
						a0 = mem64[stack + frame.nx]
						invoke fm.sin
						mem64[stack + frame.sth] = r0

						a0 = mem64[stack + frame.vx]
						a1 = mem64[stack + frame.cth]
						invoke fm.mul
						mem64[stack + frame.nx] = r0
						a0 = mem64[stack + frame.vy]
						a1 = mem64[stack + frame.sth]
						invoke fm.mul
						a1 = r0
						a0 = mem64[stack + frame.nx]
						invoke fm.sub
						t0 = i
						t0 <<= 3
						t1 = mem64[mp + abi0.EditMesh.verts_x]
						mem64[t1 + t0] = r0

						a0 = mem64[stack + frame.vx]
						a1 = mem64[stack + frame.sth]
						invoke fm.mul
						mem64[stack + frame.nx] = r0
						a0 = mem64[stack + frame.vy]
						a1 = mem64[stack + frame.cth]
						invoke fm.mul
						a0 := r0
						a1 = mem64[stack + frame.nx]
						invoke fm.add
						t0 = i
						t0 <<= 3
						t1 = mem64[mp + abi0.EditMesh.verts_y]
						mem64[t1 + t0] = r0

					when 1 then
						// TAPER: s = max(0.05, 1.0 + factor * u); (x', y') = (x*s, y*s)
						a0 := r0
						a1 = mem64[stack + frame.fac]
						invoke fm.mul
						a0 := r0
						movi @a1, fm.F64_ONE
						invoke fm.add
						a0 := r0
						movi @a1, 0x3FA999999999999A    // 0.05
						invoke fm.max
						mem64[stack + frame.cth] = r0   // s

						a1 = r0
						a0 = mem64[stack + frame.vx]
						invoke fm.mul
						t0 = i
						t0 <<= 3
						t1 = mem64[mp + abi0.EditMesh.verts_x]
						mem64[t1 + t0] = r0

						a0 = mem64[stack + frame.vy]
						a1 = mem64[stack + frame.cth]
						invoke fm.mul
						t0 = i
						t0 <<= 3
						t1 = mem64[mp + abi0.EditMesh.verts_y]
						mem64[t1 + t0] = r0

					when 2 then
						// WAVE: z' = z + factor * cos(hypot(x, y))
						a0 = mem64[stack + frame.vx]
						a1 = mem64[stack + frame.vy]
						invoke fm.hypot
						a0 := r0
						invoke fm.cos
						a0 := r0
						a1 = mem64[stack + frame.fac]
						invoke fm.mul
						a0 := r0
						a1 = mem64[stack + frame.vz]
						invoke fm.add
						t0 = i
						t0 <<= 3
						t1 = mem64[mp + abi0.EditMesh.verts_z]
						mem64[t1 + t0] = r0

					when 4 then
						// BEND: smooth circular arc along Z around X axis by angle_rad = fac
						// R = zspan / angle, theta = angle * u, r = R - y, y' = R - r*cos(theta), z' = zmin + r*sin(theta)
						a0 = mem64[stack + frame.fac]
						invoke fm.abs
						a0 := r0
						movi @a1, 0x3E112E0BE826D695    // 1e-9
						invoke fm.cmp_gt
						if r0 ~= 0 then
							a0 = mem64[stack + frame.nx]
							a1 = mem64[stack + frame.fac]
							invoke fm.mul
							mem64[stack + frame.nx] = r0    // theta
							a0 := r0
							invoke fm.cos
							mem64[stack + frame.cth] = r0   // cos(theta)
							a0 = mem64[stack + frame.nx]
							invoke fm.sin
							mem64[stack + frame.sth] = r0   // sin(theta)

							a0 = mem64[stack + frame.zspan]
							a1 = mem64[stack + frame.fac]
							invoke fm.div
							mem64[stack + frame.nx] = r0    // R = zspan / angle

							a0 := r0
							a1 = mem64[stack + frame.vy]
							invoke fm.sub
							mem64[stack + frame.vz] = r0    // r = R - y

							// y' = R - r * cos(theta)
							a0 := r0
							a1 = mem64[stack + frame.cth]
							invoke fm.mul
							a1 = r0
							a0 = mem64[stack + frame.nx]
							invoke fm.sub
							t0 = i
							t0 <<= 3
							t1 = mem64[mp + abi0.EditMesh.verts_y]
							mem64[t1 + t0] = r0

							// z' = zmin + r * sin(theta)
							a0 = mem64[stack + frame.vz]
							a1 = mem64[stack + frame.sth]
							invoke fm.mul
							a0 := r0
							a1 = mem64[stack + frame.zmin]
							invoke fm.add
							t0 = i
							t0 <<= 3
							t1 = mem64[mp + abi0.EditMesh.verts_z]
							mem64[t1 + t0] = r0
						end

					else
						// STRETCH: z' = zmin + (z - zmin)*(1 + factor), (x',y') /= sqrt(1+factor)
						movi @a0, fm.F64_ONE
						a1 = mem64[stack + frame.fac]
						invoke fm.add
						a0 := r0
						movi @a1, 0x3FA999999999999A
						invoke fm.max
						mem64[stack + frame.cth] = r0   // sf
						a0 := r0
						invoke fm.sqrt
						mem64[stack + frame.sth] = r0   // sqrt(sf)

						a1 = r0
						a0 = mem64[stack + frame.vx]
						invoke fm.div
						t0 = i
						t0 <<= 3
						t1 = mem64[mp + abi0.EditMesh.verts_x]
						mem64[t1 + t0] = r0

						a0 = mem64[stack + frame.vy]
						a1 = mem64[stack + frame.sth]
						invoke fm.div
						t0 = i
						t0 <<= 3
						t1 = mem64[mp + abi0.EditMesh.verts_y]
						mem64[t1 + t0] = r0

						a0 = mem64[stack + frame.vz]
						a1 = mem64[stack + frame.zmin]
						invoke fm.sub
						a0 := r0
						a1 = mem64[stack + frame.cth]
						invoke fm.mul
						a0 := r0
						a1 = mem64[stack + frame.zmin]
						invoke fm.add
						t0 = i
						t0 <<= 3
						t1 = mem64[mp + abi0.EditMesh.verts_z]
						mem64[t1 + t0] = r0
				end

				i += 1
			end
			r0 = abi0.REGI_OK
		end
		ret
	end

// ---- Helper: O(1) Open-Addressed Edge-Midpoint Hash Map for Watertight Loop Subdivision ----
// Slot layout (32 B):
//   +0  u64 key = (min(u,v) << 32) | max(u,v)
//   +8  u32 val = mid_vid + 1 (0 = empty)
//   +12 u32 count = incident face count
//   +16 u32 opp0 = first opposite vertex index
//   +20 u32 opp1 = second opposite vertex index
//   +24 u64 _pad
align 4
_mod_find_or_add_vert:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(key: u64, opp: u64, eptr: u64), align 16
			let mp @ abi.s0, mptr @ abi.s1, mask @ abi.s2, slot @ abi.s3
			mp = a0
			mptr = a1
			mask = a2
			mem64[stack + frame.opp] = a5

			// Canonical edge key = (min(u,v) << 32) | max(u,v)
			if a3 <=u a4 then
				t0 = a3
				t0 <<= 32
				t0 |= a4
			else
				t0 = a4
				t0 <<= 32
				t0 |= a3
			end
			mem64[stack + frame.key] = t0

			// Mix 64-bit key -> initial slot
			t1 = t0
			t1 >>= 33
			t0 ^= t1
			movi @t1, 0xFF51AFD7ED558CCD
			t0 *= t1
			t1 = t0
			t1 >>= 33
			t0 ^= t1
			slot = t0
			slot &= mask

			// Linear probe until hit or empty slot (val == 0)
			r0 = 0
			while slot <=u mask do
				t0 = slot
				t0 <<= 5
				t0 += mptr
				t1 = mem32[t0 + 8]
				if t1 == 0 then
					// Cache miss: reserve odd vertex in mesh (Loop smoothing computes exact coords after splitting!)
					mem64[stack + frame.eptr] = t0
					a0 = mp
					a1 = 0
					a2 = 0
					a3 = 0
					invoke em.add_vertex

					t0 = mem64[stack + frame.eptr]
					t1 = mem64[stack + frame.key]
					mem64[t0 + 0] = t1
					t1 = r0
					t1 += 1
					mem32[t0 + 8] = t1:32
					t1 = 1
					mem32[t0 + 12] = t1:32
					t1 = mem64[stack + frame.opp]
					mem32[t0 + 16] = t1:32
					break
				end
				a0 = mem64[t0 + 0]
				a1 = mem64[stack + frame.key]
				if a0 == a1 then
					a2 = mem32[t0 + 12]
					if a2 == 1 then
						a3 = mem64[stack + frame.opp]
						mem32[t0 + 20] = a3:32
					end
					a2 += 1
					mem32[t0 + 12] = a2:32
					r0 = t1
					r0 -= 1
					break
				end
				slot += 1
				slot &= mask
			end
		end
		ret
	end

// ---- Helper: Exact Loop Subdivision Odd (3/8 + 1/8) & Even (Warren beta) Vertex Smoothing ----
// _mod_loop_smooth(arg0=*EditMesh, arg1=*EdgeMap, arg2=cap, arg3=vc0) -> ret0=REGI_OK|err
align 4
_mod_loop_smooth:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cap: u64, vc0: u64, ev_sz: u64, lo: u64, hi: u64, mid: u64, cnt: u64, opp0: u64, opp1: u64, ax: u64, w0: u64, beta: u64, acc: u64), align 16
			let mp @ abi.s0, mptr @ abi.s1, evp @ abi.s2, idx @ abi.s3, slotp @ abi.s4
			mp = a0
			mptr = a1
			mem64[stack + frame.cap] = a2
			mem64[stack + frame.vc0] = a3

			// Allocate zero-initialized per-even-vertex accumulator buffer: vc0 * 64 B
			//   +0..23:  f64 int_sum[3]
			//   +24..47: f64 bnd_sum[3]
			//   +48:     u32 val
			//   +52:     u32 bnd_cnt
			a0 = a3
			a0 <<= 6
			a0 += 4095
			movi @t0, 0xFFFFFFFFFFFFF000
			a0 &= t0
			if a0 == 0 then
				a0 = 4096
			end
			mem64[stack + frame.ev_sz] = a0
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				evp = r0

				// Pass 1: Walk all occupied edge slots -> compute odd vertex coords + accumulate even 1-ring sums!
				idx = 0
				t1 = mem64[stack + frame.cap]
				while idx <u t1 do
					slotp = idx
					slotp <<= 5
					slotp += mptr
					t0 = mem32[slotp + 8]
					if t0 ~= 0 then
						t0 -= 1
						mem64[stack + frame.mid] = t0
						t0 = mem32[slotp + 12]
						mem64[stack + frame.cnt] = t0
						t0 = mem32[slotp + 16]
						mem64[stack + frame.opp0] = t0
						t0 = mem32[slotp + 20]
						mem64[stack + frame.opp1] = t0

						t0 = mem64[slotp + 0]
						t1 = t0
						t1 >>= 32
						mem64[stack + frame.lo] = t1
						movi @a0, 0xFFFFFFFF
						t0 &= a0
						mem64[stack + frame.hi] = t0

						// Increment valence of lo and hi (and bnd_cnt if cnt == 1)
						a0 = mem64[stack + frame.lo]
						a0 <<= 6
						a0 += evp
						t0 = mem32[a0 + 48]
						t0 += 1
						mem32[a0 + 48] = t0:32
						a1 = mem64[stack + frame.cnt]
						if a1 == 1 then
							t0 = mem32[a0 + 52]
							t0 += 1
							mem32[a0 + 52] = t0:32
						end

						a0 = mem64[stack + frame.hi]
						a0 <<= 6
						a0 += evp
						t0 = mem32[a0 + 48]
						t0 += 1
						mem32[a0 + 48] = t0:32
						a1 = mem64[stack + frame.cnt]
						if a1 == 1 then
							t0 = mem32[a0 + 52]
							t0 += 1
							mem32[a0 + 52] = t0:32
						end

						// Loop over axis = 0 (X), 1 (Y), 2 (Z)
						t0 = 0
						mem64[stack + frame.ax] = t0
						while t0 <u 3 do
							// Load base pointer to mp->verts_{x,y,z}
							if t0 == 0 then
								a3 = mem64[mp + abi0.EditMesh.verts_x]
							elseif t0 == 1 then
								a3 = mem64[mp + abi0.EditMesh.verts_y]
							else
								a3 = mem64[mp + abi0.EditMesh.verts_z]
							end
							mem64[stack + frame.w0] = a3            // cache coord array ptr

							// Load V[lo] and V[hi]
							t0 = mem64[stack + frame.lo]
							t0 <<= 3
							a0 = mem64[a3 + t0]
							mem64[stack + frame.beta] = a0          // V[lo]
							t1 = mem64[stack + frame.hi]
							t1 <<= 3
							a1 = mem64[a3 + t1]
							mem64[stack + frame.acc] = a1           // V[hi]

							// Odd vertex position: interior (cnt == 2) -> 3/8*(V[lo]+V[hi]) + 1/8*(V[opp0]+V[opp1]), else 0.5*(V[lo]+V[hi])
							invoke fm.add
							t0 = mem64[stack + frame.cnt]
							if t0 == 2 then
								a0 := r0
								movi @a1, 0x3FD8000000000000        // 3/8 = 0.375
								invoke fm.mul
								a2 = r0                             // save 3/8*(V[lo]+V[hi])
								a3 = mem64[stack + frame.w0]
								t0 = mem64[stack + frame.opp0]
								t0 <<= 3
								a0 = mem64[a3 + t0]
								t1 = mem64[stack + frame.opp1]
								t1 <<= 3
								a1 = mem64[a3 + t1]
								// Preserve a2 on stack? Use slotp? No, save in frame.w0? Wait: w0 is coord ptr!
								// Re-load coord ptr after fm calls instead of clobbering w0!
								mem64[stack + frame.w0] = a2        // temporarily hold 3/8*(V[lo]+V[hi])
								invoke fm.add
								a0 := r0
								movi @a1, 0x3FC0000000000000        // 1/8 = 0.125
								invoke fm.mul
								a0 := r0
								a1 = mem64[stack + frame.w0]
								invoke fm.add
							else
								a0 := r0
								movi @a1, 0x3FE0000000000000        // 0.5
								invoke fm.mul
							end

							// Store odd vertex coord to mp->verts_{x,y,z}[mid]
							t0 = mem64[stack + frame.ax]
							if t0 == 0 then
								a3 = mem64[mp + abi0.EditMesh.verts_x]
							elseif t0 == 1 then
								a3 = mem64[mp + abi0.EditMesh.verts_y]
							else
								a3 = mem64[mp + abi0.EditMesh.verts_z]
							end
							t1 = mem64[stack + frame.mid]
							t1 <<= 3
							mem64[a3 + t1] = r0

							// Accumulate even neighbor sums: int_sum[lo] += V[hi], int_sum[hi] += V[lo]
							t0 = mem64[stack + frame.ax]
							t0 <<= 3
							a2 = mem64[stack + frame.lo]
							a2 <<= 6
							a2 += evp
							a2 += t0
							a0 = mem64[a2 + 0]
							a1 = mem64[stack + frame.acc]           // V[hi]
							invoke fm.add
							t0 = mem64[stack + frame.ax]
							t0 <<= 3
							a2 = mem64[stack + frame.lo]
							a2 <<= 6
							a2 += evp
							a2 += t0
							mem64[a2 + 0] = r0

							a2 = mem64[stack + frame.hi]
							a2 <<= 6
							a2 += evp
							a2 += t0
							a0 = mem64[a2 + 0]
							a1 = mem64[stack + frame.beta]          // V[lo]
							invoke fm.add
							t0 = mem64[stack + frame.ax]
							t0 <<= 3
							a2 = mem64[stack + frame.hi]
							a2 <<= 6
							a2 += evp
							a2 += t0
							mem64[a2 + 0] = r0

							// If boundary edge (cnt == 1), also accumulate into bnd_sum (+24)
							t1 = mem64[stack + frame.cnt]
							if t1 == 1 then
								t0 = mem64[stack + frame.ax]
								t0 <<= 3
								t0 += 24
								a2 = mem64[stack + frame.lo]
								a2 <<= 6
								a2 += evp
								a2 += t0
								a0 = mem64[a2 + 0]
								a1 = mem64[stack + frame.acc]
								invoke fm.add
								t0 = mem64[stack + frame.ax]
								t0 <<= 3
								t0 += 24
								a2 = mem64[stack + frame.lo]
								a2 <<= 6
								a2 += evp
								a2 += t0
								mem64[a2 + 0] = r0

								a2 = mem64[stack + frame.hi]
								a2 <<= 6
								a2 += evp
								a2 += t0
								a0 = mem64[a2 + 0]
								a1 = mem64[stack + frame.beta]
								invoke fm.add
								t0 = mem64[stack + frame.ax]
								t0 <<= 3
								t0 += 24
								a2 = mem64[stack + frame.hi]
								a2 <<= 6
								a2 += evp
								a2 += t0
								mem64[a2 + 0] = r0
							end

							t0 = mem64[stack + frame.ax]
							t0 += 1
							mem64[stack + frame.ax] = t0
						end
					end
					idx += 1
					t1 = mem64[stack + frame.cap]
				end

				// Pass 2: Update original (even) vertices 0..vc0-1 using Warren's exact Loop weights!
				idx = 0
				t1 = mem64[stack + frame.vc0]
				while idx <u t1 do
					slotp = idx
					slotp <<= 6
					slotp += evp
					a0 = mem32[slotp + 52]                          // bnd_cnt
					a1 = mem32[slotp + 48]                          // val

					if a0 == 2 then
						// Boundary vertex: 3/4 * v + 1/8 * bnd_sum
						movi @t0, 0x3FE8000000000000                // 0.75
						mem64[stack + frame.w0] = t0
						movi @t0, 0x3FC0000000000000                // 0.125
						mem64[stack + frame.beta] = t0
						t0 = 24                                     // bnd_sum offset
						mem64[stack + frame.cnt] = t0
					elseif a1 >=u 3 then
						// Interior vertex: beta = (n == 3) ? 3/16 : 3/(8*n); w0 = 1 - n*beta
						if a1 == 3 then
							movi @t0, 0x3FDC000000000000            // 7/16 = 0.4375
							mem64[stack + frame.w0] = t0
							movi @t0, 0x3FC8000000000000            // 3/16 = 0.1875
							mem64[stack + frame.beta] = t0
						else
							a0 = a1
							invoke fm.from_i64
							a0 := r0
							movi @a1, 0x4020000000000000            // 8.0
							invoke fm.mul
							a1 = r0
							movi @a0, 0x4008000000000000            // 3.0
							invoke fm.div
							mem64[stack + frame.beta] = r0          // 3/(8*n)
							movi @t0, 0x3FE4000000000000            // 5/8 = 1 - n*(3/(8*n))
							mem64[stack + frame.w0] = t0
						end
						t0 = 0                                      // int_sum offset
						mem64[stack + frame.cnt] = t0
					else
						t0 = 64                                     // sentinel: skip isolated/deg<3 vertex
						mem64[stack + frame.cnt] = t0
					end

					t0 = mem64[stack + frame.cnt]
					if t0 <u 64 then
						t0 = 0
						mem64[stack + frame.ax] = t0
						while t0 <u 3 do
							if t0 == 0 then
								a3 = mem64[mp + abi0.EditMesh.verts_x]
							elseif t0 == 1 then
								a3 = mem64[mp + abi0.EditMesh.verts_y]
							else
								a3 = mem64[mp + abi0.EditMesh.verts_z]
							end
							t1 = idx
							t1 <<= 3
							a0 = mem64[a3 + t1]
							a1 = mem64[stack + frame.w0]
							invoke fm.mul
							mem64[stack + frame.acc] = r0

							t0 = mem64[stack + frame.ax]
							t0 <<= 3
							t1 = mem64[stack + frame.cnt]
							t0 += t1
							a0 = mem64[slotp + t0]
							a1 = mem64[stack + frame.beta]
							invoke fm.mul
							a0 := r0
							a1 = mem64[stack + frame.acc]
							invoke fm.add

							t0 = mem64[stack + frame.ax]
							if t0 == 0 then
								a3 = mem64[mp + abi0.EditMesh.verts_x]
							elseif t0 == 1 then
								a3 = mem64[mp + abi0.EditMesh.verts_y]
							else
								a3 = mem64[mp + abi0.EditMesh.verts_z]
							end
							t1 = idx
							t1 <<= 3
							mem64[a3 + t1] = r0

							t0 = mem64[stack + frame.ax]
							t0 += 1
							mem64[stack + frame.ax] = t0
						end
					end

					idx += 1
					t1 = mem64[stack + frame.vc0]
				end

				a0 = evp
				a1 = mem64[stack + frame.ev_sz]
				invoke vm.free
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// ---- Real Loop Smooth Subdivision Modifier (Subsurf — 1-to-4 Split + Exact Odd 3/8+1/8 & Even Warren Rules!) ----

// mod_subdivide_mid(arg0=*EditMesh) -> ret0=REGI_OK|err
align 4
subdivide_mid:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tc: u64, vc0: u64, v0: u64, v1: u64, v2: u64, m01: u64, m12: u64, m20: u64, tag: u64, map_cap: u64, map_sz: u64, rc: u64), align 16
			let mp @ abi.s0, i @ abi.s1, mptr @ abi.s2, mask @ abi.s3
			mp = a0
			t0 = mem32[mp + abi0.EditMesh.vert_count]
			mem64[stack + frame.vc0] = t0
			t0 = mem32[mp + abi0.EditMesh.tri_count]
			mem64[stack + frame.tc] = t0
			a1 = t0
			a1 <<= 2
			a0 = mem64[stack + frame.vc0]
			a1 += a0
			a2 = t0
			a2 <<= 2
			a0 = mp
			invoke _mod_ensure_cap
			if r0 == 0 then
				// Allocate open-addressed edge hash map: cap = next_pow2(>= 6 * tc), 32 B/slot
				t0 = mem64[stack + frame.tc]
				t1 = 6
				t0 *= t1
				a0 = 16
				while a0 <u t0 do
					a0 <<= 1
				end
				mem64[stack + frame.map_cap] = a0
				mask = a0
				mask -= 1
				a0 <<= 5                        // cap * 32 B
				a0 += 4095
				movi @t0, 0xFFFFFFFFFFFFF000
				a0 &= t0
				mem64[stack + frame.map_sz] = a0
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					mptr = r0
					// 1. Split every triangle (v0,v1,v2) into 4 sub-triangles and record opposite vertices per edge!
					i = 0
					t1 = mem64[stack + frame.tc]
					while i <u t1 do
						t0 = i
						t0 <<= 2
						a0 = mem64[mp + abi0.EditMesh.tris_i0]
						a1 = mem32[a0 + t0]
						mem64[stack + frame.v0] = a1
						a0 = mem64[mp + abi0.EditMesh.tris_i1]
						a1 = mem32[a0 + t0]
						mem64[stack + frame.v1] = a1
						a0 = mem64[mp + abi0.EditMesh.tris_i2]
						a1 = mem32[a0 + t0]
						mem64[stack + frame.v2] = a1
						a0 = mem64[mp + abi0.EditMesh.tri_tags]
						t0 = i
						t0 <<= 1
						a1 = mem16[a0 + t0]
						mem64[stack + frame.tag] = a1

						// m01 = edge(v0, v1), opp = v2
						a0 = mp
						a1 = mptr
						a2 = mask
						a3 = mem64[stack + frame.v0]
						a4 = mem64[stack + frame.v1]
						a5 = mem64[stack + frame.v2]
						invoke _mod_find_or_add_vert
						mem64[stack + frame.m01] = r0

						// m12 = edge(v1, v2), opp = v0
						a0 = mp
						a1 = mptr
						a2 = mask
						a3 = mem64[stack + frame.v1]
						a4 = mem64[stack + frame.v2]
						a5 = mem64[stack + frame.v0]
						invoke _mod_find_or_add_vert
						mem64[stack + frame.m12] = r0

						// m20 = edge(v2, v0), opp = v1
						a0 = mp
						a1 = mptr
						a2 = mask
						a3 = mem64[stack + frame.v2]
						a4 = mem64[stack + frame.v0]
						a5 = mem64[stack + frame.v1]
						invoke _mod_find_or_add_vert
						mem64[stack + frame.m20] = r0

						// Overwrite tri[i] with center tri (m01, m12, m20) and append 3 corner tris!
						t0 = i
						t0 <<= 2
						a0 = mem64[mp + abi0.EditMesh.tris_i0]
						t1 = mem64[stack + frame.m01]
						mem32[a0 + t0] = t1:32
						a0 = mem64[mp + abi0.EditMesh.tris_i1]
						t1 = mem64[stack + frame.m12]
						mem32[a0 + t0] = t1:32
						a0 = mem64[mp + abi0.EditMesh.tris_i2]
						t1 = mem64[stack + frame.m20]
						mem32[a0 + t0] = t1:32

						a0 = mp
						a1 = mem64[stack + frame.v0]
						a2 = mem64[stack + frame.m01]
						a3 = mem64[stack + frame.m20]
						a4 = mem64[stack + frame.tag]
						invoke em.add_triangle

						a0 = mp
						a1 = mem64[stack + frame.m01]
						a2 = mem64[stack + frame.v1]
						a3 = mem64[stack + frame.m12]
						a4 = mem64[stack + frame.tag]
						invoke em.add_triangle

						a0 = mp
						a1 = mem64[stack + frame.m20]
						a2 = mem64[stack + frame.m12]
						a3 = mem64[stack + frame.v2]
						a4 = mem64[stack + frame.tag]
						invoke em.add_triangle

						i += 1
						t1 = mem64[stack + frame.tc]
					end

					// 2. Apply true Loop subdivision smoothing rules to odd & even vertices!
					a0 = mp
					a1 = mptr
					a2 = mem64[stack + frame.map_cap]
					a3 = mem64[stack + frame.vc0]
					invoke _mod_loop_smooth
					mem64[stack + frame.rc] = r0

					a0 = mptr
					a1 = mem64[stack + frame.map_sz]
					invoke vm.free
					r0 = mem64[stack + frame.rc]
				end
			end
		end
		ret
	end

// ---- Canonical 85-Modifier Unified Dispatcher ----

// mod_apply_mesh(arg0=mod_id 0..84, arg1=*EditMesh dst_inout, arg2=p0_f64, arg3=p1_f64, arg4=p2_u64) -> ret0=REGI_OK|err
// For ARRAY: p0=dx_f64, p1=dy_f64, p2 = (f32_bits(dz) << 32) | count_u32 (count_u32 in low 32b; high 32b=0 => dz=0.0).
align 4
apply_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, locals(mp: u64, dx: u64, dy: u64, cnt: u64), align 16
			if a0 >=u 85 then
				r0 = abi0.REGI_ERR_INVAL
			else
				match a0
					when ModKind.MIRROR then
						a0 = a1
						a1 = a4
						if a1 == 0 then
							a1 = 1
						end
						invoke mirror_mesh
					when ModKind.ARRAY then
						mem64[stack + frame.mp] = a1
						mem64[stack + frame.dx] = a2
						mem64[stack + frame.dy] = a3
						movi @t0, 0xFFFFFFFF
						t0 &= a4
						if t0 <u 2 then
							t0 = 2
						end
						mem64[stack + frame.cnt] = t0
						a0 = a4
						a0 >>= 32
						invoke fm.from_f32
						a4 = r0
						a0 = mem64[stack + frame.mp]
						a1 = mem64[stack + frame.cnt]
						a2 = mem64[stack + frame.dx]
						a3 = mem64[stack + frame.dy]
						invoke array_linear
					when ModKind.SUBSURF then
						a0 = a1
						invoke subdivide_mid
					when ModKind.TRIANGULATE then
						r0 = abi0.REGI_OK
					when ModKind.TWIST then
						a0 = a1
						a1 = 0
						invoke deform_twist_taper
					when ModKind.TAPER then
						a0 = a1
						a1 = 1
						invoke deform_twist_taper
					when ModKind.WAVE then
						a0 = a1
						a1 = 2
						invoke deform_twist_taper
					when ModKind.STRETCH then
						a0 = a1
						a1 = 3
						invoke deform_twist_taper
					when ModKind.BEND then
						a0 = a1
						a1 = 4
						invoke deform_twist_taper
					when ModKind.SIMPLE_DEFORM then
						a0 = a1
						a1 = a4
						invoke deform_twist_taper
					else
						// Registered capability (metadata verified via 85-mod table; kernel scheduled M5-M8)
						r0 = abi0.REGI_ERR_UNSUP
				end
			end
		end
		ret
	end

end
