// tests/test_soft_cloth.asm — Dual-Arch Verification of M7b:
//   1. 4x4 hanging XPBD cloth (16 particles, top row pinned, 24 structural constraints, 30 frames)
//   2. Cloth drop over sphere collider (r=1.0 at origin, dist >= 0.99 & pz >= floor_z)
//   3. 6-point FTL hair strand pinned at (0,0,5) (20 frames, root locked, tip droops, seg_len within 1e-3)
//   4. Dynamic Paint (dynpaint_stamp) on 5x5 subdivided plane mesh + cloth_sync_to_mesh
//   5. Deterministic BLAKE3-256 hash match across two independent cloth runs

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/crypto/blake3.hydro" as blake3
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l3_domain/physics/soft_cloth.asm" as sc

// ---- Test f64 Bit Constants ----
T_F64_ZERO      = 0x0000000000000000
T_F64_HALF      = 0x3FE0000000000000    // 0.5
T_F64_0499      = 0x3FDFEF9DB22D0E56    // 0.499
T_F64_0501      = 0x3FE0083126E978D5    // 0.501
T_F64_075       = 0x3FE8000000000000    // 0.75
T_F64_098       = 0x3FEF5C28F5C28F5C    // 0.98
T_F64_099       = 0x3FEFAE147AE147AE    // 0.99
T_F64_0995      = 0x3FEFD70A3D70A3D7    // 0.995
T_F64_ONE       = 0x3FF0000000000000    // 1.0
T_F64_102       = 0x3FF051EB851EB852    // 1.02
T_F64_125       = 0x3FF4000000000000    // 1.25
T_F64_130       = 0x3FF4CCCCCCCCCCCD    // 1.3
T_F64_150       = 0x3FF8000000000000    // 1.5
T_F64_250       = 0x4004000000000000    // 2.5
T_F64_400       = 0x4010000000000000    // 4.0
T_F64_450       = 0x4012000000000000    // 4.5
T_F64_480       = 0x4013333333333333    // 4.8
T_F64_500       = 0x4014000000000000    // 5.0
T_F64_NEG_100   = 0xBFF0000000000000    // -1.0
T_F64_NEG_150   = 0xBFF8000000000000    // -1.5
T_F64_NEG_200   = 0xC000000000000000    // -2.0
T_F64_NEG_500   = 0xC014000000000000    // -5.0
T_F64_020       = 0x3FC999999999999A    // 0.2
T_F64_030       = 0x3FD3333333333333    // 0.3
T_F64_080       = 0x3FE999999999999A    // 0.8
T_F64_095       = 0x3FEE666666666666    // 0.95
T_F64_115       = 0x3FF2666666666666    // 1.15
T_F64_140       = 0x3FF6666666666666    // 1.4
T_F64_295       = 0x400799999999999A    // 2.95
T_F64_300       = 0x4008000000000000    // 3.0
T_F64_800       = 0x4020000000000000    // 8.0
T_F64_GRAV_Z    = 0xC0239EB851EB851F    // -9.81
T_F64_DT_60     = 0x3F91111111111111    // 1/60

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// ---- Contracts ----

contract part_dist
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract run_hanging_cloth_test
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3584
	stack_net 0
end

contract run_sphere_drop_test
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract run_hair_test
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract run_dynpaint_and_sync_test
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

contract run_drape_mesh_test
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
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

// ---- Helper: part_dist(arg0=*Particle p0, arg1=*Particle p1) -> ret0=f64 distance ----
align 4
part_dist:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let p0p @ abi.s0, p1p @ abi.s1, acc @ abi.s2
			p0p = a0
			p1p = a1

			a0 = mem64[p1p + sc.Particle.px]
			a1 = mem64[p0p + sc.Particle.px]
			invoke fm.sub
			t0 = r0
			a0 = t0
			a1 = t0
			invoke fm.mul
			acc = r0

			a0 = mem64[p1p + sc.Particle.py]
			a1 = mem64[p0p + sc.Particle.py]
			invoke fm.sub
			t0 = r0
			a0 = t0
			a1 = t0
			invoke fm.mul
			a1 = r0
			a0 = acc
			invoke fm.add
			acc = r0

			a0 = mem64[p1p + sc.Particle.pz]
			a1 = mem64[p0p + sc.Particle.pz]
			invoke fm.sub
			t0 = r0
			a0 = t0
			a1 = t0
			invoke fm.mul
			a1 = r0
			a0 = acc
			invoke fm.add
			a0 := r0
			invoke fm.sqrt
		end
		ret
	end

// ---- Test 1 & 5 helper: 4x4 hanging cloth (30 frames) + BLAKE3 hash ----
// run_hanging_cloth_test(arg0=*Particle parts, arg1=*DistConstraint cons, arg2=*u8 hash_out32) -> ret0=0 or err
align 4
run_hanging_cloth_test:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(prm: u8[96], row_i: u64, col_i: u64, c_idx: u64, fx: u64, fy: u64, err_c: u64), align 16
			let parts @ abi.s0, cons @ abi.s1, hout @ abi.s2, pptr @ abi.s3, step @ abi.s4
			parts = a0
			cons = a1
			hout = a2
			t0 = 0
			mem64[stack + frame.err_c] = t0

			// Build 4x4 grid of particles at z=5.0; top row (row_i == 0) pinned (inv_mass = 0.0)
			pptr = parts
			t0 = 0
			mem64[stack + frame.row_i] = t0
			while t0 <u 4 do
				a0 = t0
				invoke fm.from_i64
				mem64[stack + frame.fy] = r0

				t1 = 0
				mem64[stack + frame.col_i] = t1
				while t1 <u 4 do
					a0 = t1
					invoke fm.from_i64
					mem64[stack + frame.fx] = r0

					t0 = mem64[stack + frame.row_i]
					if t0 == 0 then
						a4 = 0
					else
						movi @a4, T_F64_ONE
					end
					a0 = pptr
					a1 = mem64[stack + frame.fx]
					a2 = mem64[stack + frame.fy]
					movi @a3, T_F64_500
					invoke sc.particle_init

					pptr += sc.Particle.SIZE
					t1 = mem64[stack + frame.col_i]
					t1 += 1
					mem64[stack + frame.col_i] = t1
				end

				t0 = mem64[stack + frame.row_i]
				t0 += 1
				mem64[stack + frame.row_i] = t0
			end

			// Build 24 structural distance constraints (12 horizontal + 12 vertical, rest_len=1.0, compliance=0.0)
			t0 = 0
			mem64[stack + frame.c_idx] = t0

			// 12 horizontal constraints: (r*4 + c, r*4 + c + 1) for r=0..3, c=0..2
			t0 = 0
			mem64[stack + frame.row_i] = t0
			while t0 <u 4 do
				t1 = 0
				mem64[stack + frame.col_i] = t1
				while t1 <u 3 do
					a0 = mem64[stack + frame.c_idx]
					a0 <<= 5
					a0 += cons
					a1 = mem64[stack + frame.row_i]
					a1 <<= 2
					a1 += t1
					a2 = a1
					a2 += 1
					mem32[a0 + sc.DistConstraint.i0] = a1:32
					mem32[a0 + sc.DistConstraint.i1] = a2:32
					movi @a3, T_F64_ONE
					mem64[a0 + sc.DistConstraint.rest_len] = a3
					a3 = 0
					mem64[a0 + sc.DistConstraint.compliance] = a3
					mem64[a0 + sc.DistConstraint._pad] = a3

					a0 = mem64[stack + frame.c_idx]
					a0 += 1
					mem64[stack + frame.c_idx] = a0
					t1 = mem64[stack + frame.col_i]
					t1 += 1
					mem64[stack + frame.col_i] = t1
				end
				t0 = mem64[stack + frame.row_i]
				t0 += 1
				mem64[stack + frame.row_i] = t0
			end

			// 12 vertical constraints: (r*4 + c, (r+1)*4 + c) for r=0..2, c=0..3
			t0 = 0
			mem64[stack + frame.row_i] = t0
			while t0 <u 3 do
				t1 = 0
				mem64[stack + frame.col_i] = t1
				while t1 <u 4 do
					a0 = mem64[stack + frame.c_idx]
					a0 <<= 5
					a0 += cons
					a1 = mem64[stack + frame.row_i]
					a1 <<= 2
					a1 += t1
					a2 = a1
					a2 += 4
					mem32[a0 + sc.DistConstraint.i0] = a1:32
					mem32[a0 + sc.DistConstraint.i1] = a2:32
					movi @a3, T_F64_ONE
					mem64[a0 + sc.DistConstraint.rest_len] = a3
					a3 = 0
					mem64[a0 + sc.DistConstraint.compliance] = a3
					mem64[a0 + sc.DistConstraint._pad] = a3

					a0 = mem64[stack + frame.c_idx]
					a0 += 1
					mem64[stack + frame.c_idx] = a0
					t1 = mem64[stack + frame.col_i]
					t1 += 1
					mem64[stack + frame.col_i] = t1
				end
				t0 = mem64[stack + frame.row_i]
				t0 += 1
				mem64[stack + frame.row_i] = t0
			end

			// Configure ClothParams
			addr_stack @a0, frame.prm
			a1 = sc.ClothParams.SIZE
			invoke mem.zero
			addr_stack @a0, frame.prm
			movi @t0, T_F64_DT_60
			mem64[a0 + sc.ClothParams.dt] = t0
			movi @t0, T_F64_GRAV_Z
			mem64[a0 + sc.ClothParams.gz] = t0
			movi @t0, T_F64_0995
			mem64[a0 + sc.ClothParams.damping] = t0
			movi @t0, T_F64_NEG_500
			mem64[a0 + sc.ClothParams.floor_z] = t0
			t0 = 12
			mem32[a0 + sc.ClothParams.substeps] = t0:32
			t0 = 0
			mem32[a0 + sc.ClothParams.use_sphere] = t0:32

			// Step 30 frames
			step = 0
			while step <u 30 do
				a0 = parts
				a1 = 16
				a2 = cons
				a3 = 24
				addr_stack @a4, frame.prm
				invoke sc.xpbd_step_cloth
				step += 1
			end

			// Check 1a: Top row particles (0..3) stayed pinned at exact pz == 5.0
			pptr = parts
			step = 0
			while step <u 4 do
				t0 = mem64[pptr + sc.Particle.pz]
				movi @t1, T_F64_500
				if t0 ~= t1 then
					a0 = 10
					mem64[stack + frame.err_c] = a0
				end
				pptr += sc.Particle.SIZE
				step += 1
			end

			// Check 1b: Bottom row particles (12..15) drooped under gravity: 0.0 < pz < 4.5
			pptr = parts
			pptr += 960                         // 12 * 80
			step = 0
			while step <u 4 do
				a0 = mem64[pptr + sc.Particle.pz]
				movi @a1, T_F64_450
				invoke fm.cmp_lt
				if r0 == 0 then
					a0 = 11
					mem64[stack + frame.err_c] = a0
				end
				a0 = mem64[pptr + sc.Particle.pz]
				a1 = 0
				invoke fm.cmp_gt
				if r0 == 0 then
					a0 = 12
					mem64[stack + frame.err_c] = a0
				end
				pptr += sc.Particle.SIZE
				step += 1
			end

			// Check 1c: All 24 constraint lengths stay within 2% of rest_len=1.0 (0.98 < len < 1.02)
			step = 0
			while step <u 24 do
				t0 = step
				t0 <<= 5
				t0 += cons
				a0 = mem32[t0 + sc.DistConstraint.i0]
				t1 = a0
				a0 <<= 6
				t1 <<= 4
				a0 += t1
				a0 += parts
				a1 = mem32[t0 + sc.DistConstraint.i1]
				t1 = a1
				a1 <<= 6
				t1 <<= 4
				a1 += t1
				a1 += parts
				invoke part_dist
				mem64[stack + frame.fx] = r0

				a0 := r0
				movi @a1, T_F64_098
				invoke fm.cmp_gt
				if r0 == 0 then
					a0 = 13
					mem64[stack + frame.err_c] = a0
				end

				a0 = mem64[stack + frame.fx]
				movi @a1, T_F64_102
				invoke fm.cmp_lt
				if r0 == 0 then
					a0 = 14
					mem64[stack + frame.err_c] = a0
				end

				step += 1
			end

			// Compute deterministic BLAKE3-256 hash over all 16 particles (1280 bytes)
			a0 = parts
			a1 = 1280
			a2 = hout
			a3 = 32
			invoke blake3.hash

			r0 = mem64[stack + frame.err_c]
		end
		ret
	end

// ---- Test 2: Cloth drop over sphere collider (r=1.0 at origin) ----
align 4
run_sphere_drop_test:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(prm: u8[96], row_i: u64, col_i: u64, c_idx: u64, fx: u64, fy: u64, acc: u64, err_c: u64), align 16
			let parts @ abi.s0, cons @ abi.s1, pptr @ abi.s2, step @ abi.s3, tmp @ abi.s4
			addr @parts, g_cloth_sph
			addr @cons, g_cons_sph
			t0 = 0
			mem64[stack + frame.err_c] = t0

			// 4x4 unpinned cloth centered at (0,0,1.5) with spacing 0.75
			pptr = parts
			t0 = 0
			mem64[stack + frame.row_i] = t0
			while t0 <u 4 do
				a0 = t0
				invoke fm.from_i64
				a0 := r0
				movi @a1, T_F64_150
				invoke fm.sub
				a0 := r0
				movi @a1, T_F64_075
				invoke fm.mul
				mem64[stack + frame.fy] = r0

				t1 = 0
				mem64[stack + frame.col_i] = t1
				while t1 <u 4 do
					a0 = t1
					invoke fm.from_i64
					a0 := r0
					movi @a1, T_F64_150
					invoke fm.sub
					a0 := r0
					movi @a1, T_F64_075
					invoke fm.mul
					mem64[stack + frame.fx] = r0

					a0 = pptr
					a1 = mem64[stack + frame.fx]
					a2 = mem64[stack + frame.fy]
					movi @a3, T_F64_150
					movi @a4, T_F64_ONE
					invoke sc.particle_init

					pptr += sc.Particle.SIZE
					t1 = mem64[stack + frame.col_i]
					t1 += 1
					mem64[stack + frame.col_i] = t1
				end

				t0 = mem64[stack + frame.row_i]
				t0 += 1
				mem64[stack + frame.row_i] = t0
			end

			// 24 structural constraints with rest_len = 0.75
			t0 = 0
			mem64[stack + frame.c_idx] = t0
			t0 = 0
			mem64[stack + frame.row_i] = t0
			while t0 <u 4 do
				t1 = 0
				mem64[stack + frame.col_i] = t1
				while t1 <u 3 do
					a0 = mem64[stack + frame.c_idx]
					a0 <<= 5
					a0 += cons
					a1 = mem64[stack + frame.row_i]
					a1 <<= 2
					a1 += t1
					a2 = a1
					a2 += 1
					mem32[a0 + sc.DistConstraint.i0] = a1:32
					mem32[a0 + sc.DistConstraint.i1] = a2:32
					movi @a3, T_F64_075
					mem64[a0 + sc.DistConstraint.rest_len] = a3
					a3 = 0
					mem64[a0 + sc.DistConstraint.compliance] = a3
					mem64[a0 + sc.DistConstraint._pad] = a3

					a0 = mem64[stack + frame.c_idx]
					a0 += 1
					mem64[stack + frame.c_idx] = a0
					t1 = mem64[stack + frame.col_i]
					t1 += 1
					mem64[stack + frame.col_i] = t1
				end
				t0 = mem64[stack + frame.row_i]
				t0 += 1
				mem64[stack + frame.row_i] = t0
			end

			t0 = 0
			mem64[stack + frame.row_i] = t0
			while t0 <u 3 do
				t1 = 0
				mem64[stack + frame.col_i] = t1
				while t1 <u 4 do
					a0 = mem64[stack + frame.c_idx]
					a0 <<= 5
					a0 += cons
					a1 = mem64[stack + frame.row_i]
					a1 <<= 2
					a1 += t1
					a2 = a1
					a2 += 4
					mem32[a0 + sc.DistConstraint.i0] = a1:32
					mem32[a0 + sc.DistConstraint.i1] = a2:32
					movi @a3, T_F64_075
					mem64[a0 + sc.DistConstraint.rest_len] = a3
					a3 = 0
					mem64[a0 + sc.DistConstraint.compliance] = a3
					mem64[a0 + sc.DistConstraint._pad] = a3

					a0 = mem64[stack + frame.c_idx]
					a0 += 1
					mem64[stack + frame.c_idx] = a0
					t1 = mem64[stack + frame.col_i]
					t1 += 1
					mem64[stack + frame.col_i] = t1
				end
				t0 = mem64[stack + frame.row_i]
				t0 += 1
				mem64[stack + frame.row_i] = t0
			end

			// ClothParams with sphere collider r=1.0 at (0,0,0), floor_z=-2.0
			addr_stack @a0, frame.prm
			a1 = sc.ClothParams.SIZE
			invoke mem.zero
			addr_stack @a0, frame.prm
			movi @t0, T_F64_DT_60
			mem64[a0 + sc.ClothParams.dt] = t0
			movi @t0, T_F64_GRAV_Z
			mem64[a0 + sc.ClothParams.gz] = t0
			movi @t0, T_F64_0995
			mem64[a0 + sc.ClothParams.damping] = t0
			movi @t0, T_F64_NEG_200
			mem64[a0 + sc.ClothParams.floor_z] = t0
			movi @t0, T_F64_ONE
			mem64[a0 + sc.ClothParams.sph_r] = t0
			t0 = 12
			mem32[a0 + sc.ClothParams.substeps] = t0:32
			t0 = 1
			mem32[a0 + sc.ClothParams.use_sphere] = t0:32

			// Step 40 frames so cloth drops onto and drapes over sphere
			step = 0
			while step <u 40 do
				a0 = parts
				a1 = 16
				a2 = cons
				a3 = 24
				addr_stack @a4, frame.prm
				invoke sc.xpbd_step_cloth
				step += 1
			end

			// Check every particle: ||p|| >= 0.99 AND pz >= floor_z (-2.0) AND dropped below z=1.3
			pptr = parts
			step = 0
			while step <u 16 do
				tmp = mem64[pptr + sc.Particle.px]
				a0 = tmp
				a1 = tmp
				invoke fm.mul
				mem64[stack + frame.acc] = r0

				tmp = mem64[pptr + sc.Particle.py]
				a0 = tmp
				a1 = tmp
				invoke fm.mul
				a1 = r0
				a0 = mem64[stack + frame.acc]
				invoke fm.add
				mem64[stack + frame.acc] = r0

				tmp = mem64[pptr + sc.Particle.pz]
				a0 = tmp
				a1 = tmp
				invoke fm.mul
				a1 = r0
				a0 = mem64[stack + frame.acc]
				invoke fm.add
				a0 := r0
				invoke fm.sqrt

				// dist >= 0.99 (using cmp_le(0.99, dist) which also rejects NaN)
				a1 = r0
				movi @a0, T_F64_099
				invoke fm.cmp_le
				if r0 == 0 then
					a0 = 20
					mem64[stack + frame.err_c] = a0
				end

				// pz >= floor_z (-2.0)
				movi @a0, T_F64_NEG_200
				a1 = mem64[pptr + sc.Particle.pz]
				invoke fm.cmp_le
				if r0 == 0 then
					a0 = 21
					mem64[stack + frame.err_c] = a0
				end

				// pz < 1.3 (actually fell under gravity!)
				a0 = mem64[pptr + sc.Particle.pz]
				movi @a1, T_F64_130
				invoke fm.cmp_lt
				if r0 == 0 then
					a0 = 22
					mem64[stack + frame.err_c] = a0
				end

				pptr += sc.Particle.SIZE
				step += 1
			end

			r0 = mem64[stack + frame.err_c]
		end
		ret
	end

// ---- Test 3: 6-point hair strand pinned at (0,0,5) stepped 20 frames ----
align 4
run_hair_test:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(err_c: u64, d_len: u64), align 16
			let hair @ abi.s0, pptr @ abi.s1, idx @ abi.s2, prev_p @ abi.s3
			addr @hair, g_hair
			t0 = 0
			mem64[stack + frame.err_c] = t0

			// Init 6 strand points horizontally: (i * 0.5, 0.0, 5.0), root pinned (inv_mass = 0)
			pptr = hair
			idx = 0
			while idx <u 6 do
				a0 = idx
				invoke fm.from_i64
				a0 := r0
				movi @a1, T_F64_HALF
				invoke fm.mul
				a1 = r0
				a0 = pptr
				a2 = 0
				movi @a3, T_F64_500
				if idx == 0 then
					a4 = 0
				else
					movi @a4, T_F64_ONE
				end
				invoke sc.particle_init
				pptr += sc.Particle.SIZE
				idx += 1
			end

			// Step 20 frames under gravity gz = -9.81
			idx = 0
			while idx <u 20 do
				a0 = hair
				a1 = 6
				movi @a2, T_F64_HALF
				movi @a3, T_F64_DT_60
				movi @a4, T_F64_GRAV_Z
				invoke sc.hair_step_strand
				idx += 1
			end

			// Check 3a: Root stays fixed at exact (0.0, 0.0, 5.0)
			t0 = mem64[hair + sc.Particle.px]
			if t0 ~= 0 then
				a0 = 30
				mem64[stack + frame.err_c] = a0
			end
			t0 = mem64[hair + sc.Particle.py]
			if t0 ~= 0 then
				a0 = 31
				mem64[stack + frame.err_c] = a0
			end
			t0 = mem64[hair + sc.Particle.pz]
			movi @t1, T_F64_500
			if t0 ~= t1 then
				a0 = 32
				mem64[stack + frame.err_c] = a0
			end

			// Check 3b: Tip (index 5) drops smoothly: 2.5 < tip.pz < 4.8
			pptr = hair
			pptr += 400                         // 5 * 80
			a0 = mem64[pptr + sc.Particle.pz]
			movi @a1, T_F64_480
			invoke fm.cmp_lt
			if r0 == 0 then
				a0 = 33
				mem64[stack + frame.err_c] = a0
			end
			a0 = mem64[pptr + sc.Particle.pz]
			movi @a1, T_F64_250
			invoke fm.cmp_gt
			if r0 == 0 then
				a0 = 34
				mem64[stack + frame.err_c] = a0
			end

			// Check 3c: Every segment length == seg_len (0.5) within 1e-3 (0.499 < len < 0.501)
			prev_p = hair
			pptr = hair
			pptr += sc.Particle.SIZE
			idx = 1
			while idx <u 6 do
				a0 = prev_p
				a1 = pptr
				invoke part_dist
				mem64[stack + frame.d_len] = r0

				a0 := r0
				movi @a1, T_F64_0499
				invoke fm.cmp_gt
				if r0 == 0 then
					a0 = 35
					mem64[stack + frame.err_c] = a0
				end

				a0 = mem64[stack + frame.d_len]
				movi @a1, T_F64_0501
				invoke fm.cmp_lt
				if r0 == 0 then
					a0 = 36
					mem64[stack + frame.err_c] = a0
				end

				prev_p += sc.Particle.SIZE
				pptr += sc.Particle.SIZE
				idx += 1
			end

			r0 = mem64[stack + frame.err_c]
		end
		ret
	end

// ---- Test 4: Dynamic Paint on 5x5 subdivided plane + cloth_sync_to_mesh ----
align 4
run_dynpaint_and_sync_test:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(bpos: u8[24], row_i: u64, col_i: u64, fx: u64, fy: u64, err_c: u64), align 16
			let msh @ abi.s0, parr @ abi.s1, sync_m @ abi.s2, parts @ abi.s3, idx @ abi.s4
			addr @msh, g_canvas
			addr @parr, g_paint
			addr @sync_m, g_sync_mesh
			addr @parts, g_cloth_a
			t0 = 0
			mem64[stack + frame.err_c] = t0

			// Build 5x5 subdivided plane mesh: 25 verts in [-2..2] x [-2..2] at z=0, 16 quads (32 tris)
			a0 = msh
			a1 = 32
			a2 = 64
			invoke em.init
			if r0 ~= 0 then
				a0 = 40
				mem64[stack + frame.err_c] = a0
			else
				t0 = 0
				mem64[stack + frame.row_i] = t0
				while t0 <u 5 do
					a0 = t0
					a0 -= 2
					invoke fm.from_i64
					mem64[stack + frame.fy] = r0

					t1 = 0
					mem64[stack + frame.col_i] = t1
					while t1 <u 5 do
						a0 = t1
						a0 -= 2
						invoke fm.from_i64
						mem64[stack + frame.fx] = r0

						a0 = msh
						a1 = mem64[stack + frame.fx]
						a2 = mem64[stack + frame.fy]
						a3 = 0
						invoke em.add_vertex

						t1 = mem64[stack + frame.col_i]
						t1 += 1
						mem64[stack + frame.col_i] = t1
					end

					t0 = mem64[stack + frame.row_i]
					t0 += 1
					mem64[stack + frame.row_i] = t0
				end

				// Add 16 quads covering the 5x5 grid
				t0 = 0
				mem64[stack + frame.row_i] = t0
				while t0 <u 4 do
					t1 = 0
					mem64[stack + frame.col_i] = t1
					while t1 <u 4 do
						a1 = mem64[stack + frame.row_i]
						a2 = a1
						a1 <<= 2
						a1 += a2                // row_i * 5
						a1 += t1
						a2 = a1
						a2 += 1
						a3 = a2
						a3 += 5
						a4 = a1
						a4 += 5
						a0 = msh
						a5 = abi0.FaceTag.TOP
						invoke em.add_quad

						t1 = mem64[stack + frame.col_i]
						t1 += 1
						mem64[stack + frame.col_i] = t1
					end
					t0 = mem64[stack + frame.row_i]
					t0 += 1
					mem64[stack + frame.row_i] = t0
				end

				// Zero paint wetness array (25 * 8 = 200 bytes)
				a0 = parr
				a1 = 256
				invoke mem.zero

				// Stamp at (0,0,0), radius=1.25, strength=4.0 -> hits exactly 5 verts (center + 4 cardinals)
				addr_stack @a0, frame.bpos
				t0 = 0
				mem64[a0 + fm.Vec3f64.x] = t0
				mem64[a0 + fm.Vec3f64.y] = t0
				mem64[a0 + fm.Vec3f64.z] = t0

				a0 = msh
				a1 = parr
				addr_stack @a2, frame.bpos
				movi @a3, T_F64_125
				movi @a4, T_F64_400
				invoke sc.dynpaint_stamp
				if r0 ~= 5 then
					a0 = 41
					mem64[stack + frame.err_c] = a0
				end

				// Center vertex (idx 12 = (0,0)) clamped to exact 1.0
				t0 = mem64[parr + 96]
				movi @t1, T_F64_ONE
				if t0 ~= t1 then
					a0 = 42
					mem64[stack + frame.err_c] = a0
				end

				// Cardinal neighbors (idx 7, 11, 13, 17 -> byte offsets 56, 88, 104, 136): strictly > 0.5 and < 1.0
				a0 = mem64[parr + 56]
				movi @a1, T_F64_HALF
				invoke fm.cmp_gt
				if r0 == 0 then
					a0 = 43
					mem64[stack + frame.err_c] = a0
				end
				a0 = mem64[parr + 56]
				movi @a1, T_F64_ONE
				invoke fm.cmp_lt
				if r0 == 0 then
					a0 = 44
					mem64[stack + frame.err_c] = a0
				end

				a0 = mem64[parr + 88]
				movi @a1, T_F64_HALF
				invoke fm.cmp_gt
				if r0 == 0 then
					a0 = 45
					mem64[stack + frame.err_c] = a0
				end

				a0 = mem64[parr + 104]
				movi @a1, T_F64_HALF
				invoke fm.cmp_gt
				if r0 == 0 then
					a0 = 46
					mem64[stack + frame.err_c] = a0
				end

				a0 = mem64[parr + 136]
				movi @a1, T_F64_HALF
				invoke fm.cmp_gt
				if r0 == 0 then
					a0 = 47
					mem64[stack + frame.err_c] = a0
				end

				// Far corner vertices (idx 0, 4, 20, 24 -> offsets 0, 32, 160, 192) remain exact 0.0
				t0 = mem64[parr + 0]
				if t0 ~= 0 then
					a0 = 48
					mem64[stack + frame.err_c] = a0
				end
				t0 = mem64[parr + 32]
				if t0 ~= 0 then
					a0 = 48
					mem64[stack + frame.err_c] = a0
				end
				t0 = mem64[parr + 160]
				if t0 ~= 0 then
					a0 = 48
					mem64[stack + frame.err_c] = a0
				end
				t0 = mem64[parr + 192]
				if t0 ~= 0 then
					a0 = 48
					mem64[stack + frame.err_c] = a0
				end

				a0 = msh
				invoke em.free
			end

			// Verify cloth_sync_to_mesh copies 16 cloth particle positions into EditMesh SoA arrays
			a0 = sync_m
			a1 = 16
			a2 = 32
			invoke em.init
			if r0 ~= 0 then
				a0 = 49
				mem64[stack + frame.err_c] = a0
			else
				idx = 0
				while idx <u 16 do
					a0 = sync_m
					a1 = 0
					a2 = 0
					a3 = 0
					invoke em.add_vertex
					idx += 1
				end

				a0 = parts
				a1 = sync_m
				invoke sc.sync_to_mesh

				// Check bottom-right particle (idx 15) matches synced mesh verts_x/y/z[15] bit-for-bit
				a0 = parts
				a0 += 1200                      // 15 * 80
				a1 = mem64[sync_m + abi0.EditMesh.verts_x]
				t0 = mem64[a1 + 120]
				t1 = mem64[a0 + sc.Particle.px]
				if t0 ~= t1 then
					a2 = 50
					mem64[stack + frame.err_c] = a2
				end
				a1 = mem64[sync_m + abi0.EditMesh.verts_y]
				t0 = mem64[a1 + 120]
				t1 = mem64[a0 + sc.Particle.py]
				if t0 ~= t1 then
					a2 = 51
					mem64[stack + frame.err_c] = a2
				end
				a1 = mem64[sync_m + abi0.EditMesh.verts_z]
				t0 = mem64[a1 + 120]
				t1 = mem64[a0 + sc.Particle.pz]
				if t0 ~= t1 then
					a2 = 52
					mem64[stack + frame.err_c] = a2
				end

				a0 = sync_m
				invoke em.free
			end

			r0 = mem64[stack + frame.err_c]
		end
		ret
	end

// ---- Test 6: Arbitrary-mesh drape_mesh on 10x10 grid (pinned top edge + wind, then free drop over sphere) ----
align 4
run_drape_mesh_test:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(row_i: u64, col_i: u64, fx: u64, fy: u64, fz: u64, acc: u64, err_c: u64), align 16
			let msh @ abi.s0, idx @ abi.s1, tmp @ abi.s2, ten @ abi.s3
			addr @msh, g_drape_mesh
			ten = 10
			t0 = 0
			mem64[stack + frame.err_c] = t0

			// 6a. Null mesh rejected with REGI_ERR_INVAL
			a0 = 0
			movi @a1, T_F64_300
			movi @a2, T_F64_ONE
			a3 = 0
			a4 = 10
			invoke sc.drape_mesh
			t0 = abi0.REGI_ERR_INVAL
			if r0 ~= t0 then
				a0 = 70
				mem64[stack + frame.err_c] = a0
			end

			// 6b. 10x10 vertical hanging cloth (100 verts, 81 quads = 162 tris) with pinned top edge + wind_x=8.0 + sphere r=1.0
			a0 = msh
			a1 = 128
			a2 = 256
			invoke em.init
			if r0 ~= 0 then
				a0 = 71
				mem64[stack + frame.err_c] = a0
			else
				t0 = 0
				mem64[stack + frame.row_i] = t0
				while t0 <u ten do
					// fz = 3.0 - row_i * 0.2
					a0 = t0
					invoke fm.from_i64
					a0 := r0
					movi @a1, T_F64_020
					invoke fm.mul
					a1 = r0
					movi @a0, T_F64_300
					invoke fm.sub
					mem64[stack + frame.fz] = r0

					t1 = 0
					mem64[stack + frame.col_i] = t1
					while t1 <u ten do
						// fy = (col_i - 4.5) * 0.3
						a0 = t1
						invoke fm.from_i64
						a0 := r0
						movi @a1, T_F64_450
						invoke fm.sub
						a0 := r0
						movi @a1, T_F64_030
						invoke fm.mul
						mem64[stack + frame.fy] = r0

						a0 = msh
						a1 = 0
						a2 = mem64[stack + frame.fy]
						a3 = mem64[stack + frame.fz]
						invoke em.add_vertex

						t1 = mem64[stack + frame.col_i]
						t1 += 1
						mem64[stack + frame.col_i] = t1
					end
					t0 = mem64[stack + frame.row_i]
					t0 += 1
					mem64[stack + frame.row_i] = t0
				end

				// 9x9 = 81 quads (162 tris)
				t0 = 0
				mem64[stack + frame.row_i] = t0
				while t0 <u 9 do
					t1 = 0
					mem64[stack + frame.col_i] = t1
					while t1 <u 9 do
						a1 = mem64[stack + frame.row_i]
						a1 *= ten
						a1 += t1
						a2 = a1
						a2 += 1
						a3 = a2
						a3 += ten
						a4 = a1
						a4 += ten
						a0 = msh
						a5 = abi0.FaceTag.TOP
						invoke em.add_quad

						t1 = mem64[stack + frame.col_i]
						t1 += 1
						mem64[stack + frame.col_i] = t1
					end
					t0 = mem64[stack + frame.row_i]
					t0 += 1
					mem64[stack + frame.row_i] = t0
				end

				// Drape with pin_z=2.95, sph_r=1.0, wind_x=8.0, steps=30
				a0 = msh
				movi @a1, T_F64_295
				movi @a2, T_F64_ONE
				movi @a3, T_F64_800
				a4 = 30
				invoke sc.drape_mesh
				if r0 ~= abi0.REGI_OK then
					a0 = 72
					mem64[stack + frame.err_c] = a0
				else
					// Top row (0..9) stayed pinned at exact x == 0.0 and z == 3.0
					idx = 0
					while idx <u ten do
						t0 = idx
						t0 <<= 3
						a0 = mem64[msh + abi0.EditMesh.verts_x]
						t1 = mem64[a0 + t0]
						if t1 ~= 0 then
							a0 = 73
							mem64[stack + frame.err_c] = a0
						end
						a0 = mem64[msh + abi0.EditMesh.verts_z]
						t1 = mem64[a0 + t0]
						movi @a1, T_F64_300
						if t1 ~= a1 then
							a0 = 74
							mem64[stack + frame.err_c] = a0
						end
						idx += 1
					end

					// Bottom row (90..99) blew in +X direction under wind_x=8.0: x > 0.2
					idx = 90
					while idx <u 100 do
						t0 = idx
						t0 <<= 3
						a0 = mem64[msh + abi0.EditMesh.verts_x]
						a0 = mem64[a0 + t0]
						movi @a1, T_F64_020
						invoke fm.cmp_gt
						if r0 == 0 then
							a0 = 75
							mem64[stack + frame.err_c] = a0
						end
						idx += 1
					end
				end

				a0 = msh
				invoke em.free
			end

			// 6c. 10x10 horizontal free-drop cloth (pin_z=+Inf) over sphere collider r=1.0 at origin
			a0 = msh
			a1 = 128
			a2 = 256
			invoke em.init
			if r0 ~= 0 then
				a0 = 76
				mem64[stack + frame.err_c] = a0
			else
				t0 = 0
				mem64[stack + frame.row_i] = t0
				while t0 <u ten do
					a0 = t0
					invoke fm.from_i64
					a0 := r0
					movi @a1, T_F64_450
					invoke fm.sub
					a0 := r0
					movi @a1, T_F64_030
					invoke fm.mul
					mem64[stack + frame.fy] = r0

					t1 = 0
					mem64[stack + frame.col_i] = t1
					while t1 <u ten do
						a0 = t1
						invoke fm.from_i64
						a0 := r0
						movi @a1, T_F64_450
						invoke fm.sub
						a0 := r0
						movi @a1, T_F64_030
						invoke fm.mul
						mem64[stack + frame.fx] = r0

						a0 = msh
						a1 = mem64[stack + frame.fx]
						a2 = mem64[stack + frame.fy]
						movi @a3, T_F64_140
						invoke em.add_vertex

						t1 = mem64[stack + frame.col_i]
						t1 += 1
						mem64[stack + frame.col_i] = t1
					end
					t0 = mem64[stack + frame.row_i]
					t0 += 1
					mem64[stack + frame.row_i] = t0
				end

				t0 = 0
				mem64[stack + frame.row_i] = t0
				while t0 <u 9 do
					t1 = 0
					mem64[stack + frame.col_i] = t1
					while t1 <u 9 do
						a1 = mem64[stack + frame.row_i]
						a1 *= ten
						a1 += t1
						a2 = a1
						a2 += 1
						a3 = a2
						a3 += ten
						a4 = a1
						a4 += ten
						a0 = msh
						a5 = abi0.FaceTag.TOP
						invoke em.add_quad

						t1 = mem64[stack + frame.col_i]
						t1 += 1
						mem64[stack + frame.col_i] = t1
					end
					t0 = mem64[stack + frame.row_i]
					t0 += 1
					mem64[stack + frame.row_i] = t0
				end

				// Free drop: pin_z = +Inf (no pinned vertices), sph_r = 1.0, wind_x = 0.0, steps = 40
				a0 = msh
				movi @a1, fm.F64_POS_INF
				movi @a2, T_F64_ONE
				a3 = 0
				a4 = 40
				invoke sc.drape_mesh
				if r0 ~= abi0.REGI_OK then
					a0 = 77
					mem64[stack + frame.err_c] = a0
				else
					// Every vertex stays outside sphere (||v|| >= 0.98) and above floor (z >= -1.0)
					idx = 0
					while idx <u 100 do
						t0 = idx
						t0 <<= 3
						a0 = mem64[msh + abi0.EditMesh.verts_x]
						tmp = mem64[a0 + t0]
						a0 = tmp
						a1 = tmp
						invoke fm.mul
						mem64[stack + frame.acc] = r0

						t0 = idx
						t0 <<= 3
						a0 = mem64[msh + abi0.EditMesh.verts_y]
						tmp = mem64[a0 + t0]
						a0 = tmp
						a1 = tmp
						invoke fm.mul
						a1 = r0
						a0 = mem64[stack + frame.acc]
						invoke fm.add
						mem64[stack + frame.acc] = r0

						t0 = idx
						t0 <<= 3
						a0 = mem64[msh + abi0.EditMesh.verts_z]
						tmp = mem64[a0 + t0]
						a0 = tmp
						a1 = tmp
						invoke fm.mul
						a1 = r0
						a0 = mem64[stack + frame.acc]
						invoke fm.add
						a0 := r0
						invoke fm.sqrt

						a1 = r0
						movi @a0, T_F64_098
						invoke fm.cmp_le
						if r0 == 0 then
							a0 = 78
							mem64[stack + frame.err_c] = a0
						end

						movi @a0, T_F64_NEG_100
						a1 = tmp
						invoke fm.cmp_le
						if r0 == 0 then
							a0 = 79
							mem64[stack + frame.err_c] = a0
						end

						idx += 1
					end

					// Center vertex (idx=44, near (0,0)) rests on top of sphere (0.95 < z < 1.15)
					a0 = mem64[msh + abi0.EditMesh.verts_z]
					tmp = mem64[a0 + 352]               // 44 * 8
					a0 = tmp
					movi @a1, T_F64_095
					invoke fm.cmp_gt
					if r0 == 0 then
						a0 = 80
						mem64[stack + frame.err_c] = a0
					end
					a0 = tmp
					movi @a1, T_F64_115
					invoke fm.cmp_lt
					if r0 == 0 then
						a0 = 81
						mem64[stack + frame.err_c] = a0
					end

					// Corner vertex (idx=0) draped down around sphere (z < 0.8)
					a0 = mem64[msh + abi0.EditMesh.verts_z]
					a0 = mem64[a0 + 0]
					movi @a1, T_F64_080
					invoke fm.cmp_lt
					if r0 == 0 then
						a0 = 82
						mem64[stack + frame.err_c] = a0
					end
				end

				a0 = msh
				invoke em.free
			end

			// 6d. Track 10C Regression: drape_mesh rejects steps==0, steps==2001, and steps==-1 with REGI_ERR_INVAL
			t0 = mem64[stack + frame.err_c]
			if t0 == 0 then
				a0 = msh
				a1 = 16
				a2 = 16
				invoke em.init
				a0 = msh
				a1 = 0
				a2 = 0
				movi @a3, T_F64_020
				invoke em.add_vertex
				a0 = msh
				movi @a1, T_F64_ONE
				a2 = 0
				movi @a3, T_F64_020
				invoke em.add_vertex
				a0 = msh
				movi @a1, T_F64_ONE
				movi @a2, T_F64_ONE
				movi @a3, T_F64_020
				invoke em.add_vertex
				a0 = msh
				a1 = 0
				movi @a2, T_F64_ONE
				movi @a3, T_F64_020
				invoke em.add_vertex
				a0 = msh
				a1 = 0
				a2 = 1
				a3 = 2
				a4 = 3
				a5 = abi0.FaceTag.TOP
				invoke em.add_quad

				// steps == 0 -> REGI_ERR_INVAL
				a0 = msh
				movi @a1, fm.F64_POS_INF
				a2 = 0
				a3 = 0
				a4 = 0
				invoke sc.drape_mesh
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					a0 = 83
					mem64[stack + frame.err_c] = a0
				end

				// steps == 2001 -> REGI_ERR_INVAL
				t0 = mem64[stack + frame.err_c]
				if t0 == 0 then
					a0 = msh
					movi @a1, fm.F64_POS_INF
					a2 = 0
					a3 = 0
					movi @a4, 2001
					invoke sc.drape_mesh
					t0 = abi0.REGI_ERR_INVAL
					if r0 ~= t0 then
						a0 = 84
						mem64[stack + frame.err_c] = a0
					end
				end

				// steps == -1 (0xFFFFFFFFFFFFFFFF) -> REGI_ERR_INVAL
				t0 = mem64[stack + frame.err_c]
				if t0 == 0 then
					a0 = msh
					movi @a1, fm.F64_POS_INF
					a2 = 0
					a3 = 0
					movi @a4, 0xFFFFFFFFFFFFFFFF
					invoke sc.drape_mesh
					t0 = abi0.REGI_ERR_INVAL
					if r0 ~= t0 then
						a0 = 85
						mem64[stack + frame.err_c] = a0
					end
				end

				// 6e. Free-fall with sph_r == 0.0 falls freely below z = -1.0 (no invisible z=0 floor!)
				t0 = mem64[stack + frame.err_c]
				if t0 == 0 then
					a0 = msh
					movi @a1, fm.F64_POS_INF
					a2 = 0
					a3 = 0
					a4 = 60
					invoke sc.drape_mesh
					if r0 ~= abi0.REGI_OK then
						a0 = 86
						mem64[stack + frame.err_c] = a0
					else
						a0 = mem64[msh + abi0.EditMesh.verts_z]
						a0 = mem64[a0 + 0]
						movi @a1, T_F64_NEG_100
						invoke fm.cmp_lt
						if r0 == 0 then
							a0 = 87
							mem64[stack + frame.err_c] = a0
						end
					end
				end

				// Also verify sph_r == NaN falls freely below z = -1.0
				t0 = mem64[stack + frame.err_c]
				if t0 == 0 then
					a0 = mem64[msh + abi0.EditMesh.verts_z]
					movi @t1, T_F64_020
					mem64[a0 + 0] = t1
					mem64[a0 + 8] = t1
					mem64[a0 + 16] = t1
					mem64[a0 + 24] = t1
					a0 = msh
					movi @a1, fm.F64_POS_INF
					movi @a2, 0x7FF8000000000000    // NaN sph_r
					a3 = 0
					a4 = 60
					invoke sc.drape_mesh
					if r0 ~= abi0.REGI_OK then
						a0 = 88
						mem64[stack + frame.err_c] = a0
					else
						a0 = mem64[msh + abi0.EditMesh.verts_z]
						a0 = mem64[a0 + 0]
						movi @a1, T_F64_NEG_100
						invoke fm.cmp_lt
						if r0 == 0 then
							a0 = 89
							mem64[stack + frame.err_c] = a0
						end
					end
				end

				a0 = msh
				invoke em.free
			end

			r0 = mem64[stack + frame.err_c]
		end
		ret
	end

// ---- Top-Level Test Runner ----
align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, align 16
			// 1. Hanging 4x4 cloth run A
			addr @a0, g_cloth_a
			addr @a1, g_cons_a
			addr @a2, g_hash_a
			invoke run_hanging_cloth_test
			if r0 == 0 then
				// 2. Cloth drop over sphere collider
				invoke run_sphere_drop_test
				if r0 == 0 then
					// 3. 6-point FTL hair strand
					invoke run_hair_test
					if r0 == 0 then
						// 4. Dynamic Paint + cloth_sync_to_mesh
						invoke run_dynpaint_and_sync_test
						if r0 == 0 then
							// 5. Second identical hanging cloth run B + deterministic BLAKE3 hash equality
							addr @a0, g_cloth_b
							addr @a1, g_cons_b
							addr @a2, g_hash_b
							invoke run_hanging_cloth_test
							if r0 == 0 then
								addr @a0, g_hash_a
								t0 = mem64[a0 + 0]
								if t0 == 0 then
									r0 = 60
								else
									addr @a0, g_hash_a
									addr @a1, g_hash_b
									a2 = 32
									invoke mem.eq
									if r0 ~= 1 then
										r0 = 61
									else
										// 6. Arbitrary-mesh drape_mesh on 10x10 grid (pinned+wind & free-drop sphere)
										invoke run_drape_mesh_test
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
					end
				end
			end
		end
		ret
	end

emit mem.text
emit fb.text
emit m3d.text
emit blake3.text
emit linux.text
emit vm.text
emit fm.text
emit em.text
emit sc.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_soft_cloth (4x4 XPBD hanging cloth <2% err + sphere collider + 6-pt FTL hair <1e-3 + Dynamic Paint + cloth_sync_to_mesh + deterministic BLAKE3 + 10x10 drape_mesh)\n"
s_pass_end:


align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_cloth_a:    reserve u8[1280], align=64
g_cons_a:     reserve u8[768], align=64
g_cloth_b:    reserve u8[1280], align=64
g_cons_b:     reserve u8[768], align=64
g_cloth_sph:  reserve u8[1280], align=64
g_cons_sph:   reserve u8[768], align=64
g_hair:       reserve u8[480], align=64
g_hash_a:     reserve u8[32], align=16
g_hash_b:     reserve u8[32], align=16
g_canvas:     reserve abi0.EditMesh, align=64
g_sync_mesh:  reserve abi0.EditMesh, align=64
g_drape_mesh: reserve abi0.EditMesh, align=64
g_paint:      reserve u8[256], align=16
mem_end:
end
