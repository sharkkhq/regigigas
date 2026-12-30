// tests/test_codec_cad.asm — Dual-Arch Verification of Wave 3A CAD I/O:
//   1. ISO 10303-21 AP214 STEP Export (single watertight beveled box + 2-part colored assembly)
//   2. Wavefront OBJ Importer (quad fan-triangulation, v/vt/vn, negative indices, comments)
//   3. Binary + ASCII STL Importer (scale-adaptive welding um..m, "solid " binary header disambiguation)
//   4. 1200x900 4-View Sharp+Silhouette Dimensioned Technical SVG Blueprint Exporter
//   5. Multi-Object Dynamic-Buffer 3MF ZIP Exporter

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/fmt.hydro" as fmt
import "std/fmt_float.hydro" as ff
import "std/parse.hydro" as prs
import "std/compress/deflate.hydro" as def
import "std/ds/bytebuf.asm" as bb
import "std/crypto/blake3.hydro" as blake3
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/math/noise.hydro" as noise
import "l2_core/modeling_ops.hydro" as cad_ops
import "l2_core/csg_fast.hydro" as csg_fast
import "l2_core/csg.asm" as csg
import "l6_io/io_util.asm" as iou
import "l6_io/export.asm" as exp
import "l6_io/codec_step.asm" as step
import "l6_io/import_mesh.asm" as imesh
import "l6_io/codec_extra.asm" as extio

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// ---- Contracts ----

// check_close(arg0=a_f64, arg1=b_f64, arg2=tol_f64) -> ret0=1 if |a-b| <= tol else 0
contract check_close
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// count_substr(arg0=hay, arg1=hay_len, arg2=needle, arg3=needle_len) -> ret0=match_count
contract count_substr
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

// test_step() -> ret0=0 ok / error code
contract test_step
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

// test_step_analytic() -> ret0=0 ok / error code
contract test_step_analytic
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 5120
	stack_net 0
end

// has_prefix(arg0=p, arg1=end, arg2=pfx, arg3=plen) -> ret0=1 if [p,end) starts with pfx[0..plen) else 0
contract has_prefix
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 0
	stack_net 0
end

// verify_step_topology(arg0=buf, arg1=len) -> ret0=0 ok / error code
// Verifies 0 dangling #id refs, 1:1 .T./.F. ORIENTED_EDGE pairing per EDGE_CURVE,
// unit-length DIRECTION vectors, and orthogonal AXIS2_PLACEMENT_3D frames.
contract verify_step_topology
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// test_step_analytic_regressions() -> ret0=0 ok / error code
contract test_step_analytic_regressions
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

// test_import_obj() -> ret0=0 ok / error code
contract test_import_obj
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

// test_import_stl() -> ret0=0 ok / error code
contract test_import_stl
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// test_svg_and_3mf() -> ret0=0 ok / error code
contract test_svg_and_3mf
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
	stack_max 5632
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
check_close:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let tol @ abi.s0
			tol = a2
			invoke fm.sub
			a0 := r0
			invoke fm.abs
			a0 := r0
			a1 = tol
			invoke fm.cmp_le
		end
		ret
	end

align 4
count_substr:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let hay @ abi.s0, hlen @ abi.s1, ndl @ abi.s2, nlen @ abi.s3, cnt @ abi.s4
			hay = a0
			hlen = a1
			ndl = a2
			nlen = a3
			cnt = 0

			if nlen >u 0 then
				if hlen >=u nlen then
					a0 = hlen
					a0 -= nlen
					a1 = 0
					while a1 <=u a0 do
						a2 = 0
						a3 = 1
						while a2 <u nlen do
							t0 = a1
							t0 += a2
							t0 = mem8[hay + t0]
							t1 = mem8[ndl + a2]
							if t0 ~= t1 then
								a3 = 0
								break
							end
							a2 += 1
						end
						if a3 ~= 0 then
							cnt += 1
						end
						a1 += 1
					end
				end
			end

			r0 = cnt
		end
		ret
	end

// ---- Test 1: ISO 10303-21 AP214 STEP Export (Single Beveled Box + 2-Part Assembly) ----
align 4
test_step:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], out_bb: u8[32], buf_p: u64, slen: u64, rc: u64), align 16
			let mbox @ abi.s0, mbev @ abi.s1, mcyl @ abi.s2, arr @ abi.s3, bbp @ abi.s4
			addr @mbox, g_m0
			addr @mbev, g_m1
			addr @mcyl, g_m2
			addr @arr, g_arr
			addr_stack @bbp, frame.out_bb
			t0 = 0
			mem64[stack + frame.rc] = t0

			// Allocate 512 KiB STEP output buffer
			movi @a0, 524288
			invoke vm.alloc_rw
			if r0 == 0 then
				t0 = 10
				mem64[stack + frame.rc] = t0
			else
				mem64[stack + frame.buf_p] = r0
				a1 = r0
				a0 = bbp
				movi @a2, 524288
				invoke bb.init

				// Build watertight beveled box (2.0 x 1.5 x 1.0, bevel 0.15)
				a0 = mbox
				movi @a1, 0x4000000000000000    // 2.0
				movi @a2, 0x3FF8000000000000    // 1.5
				movi @a3, 0x3FF0000000000000    // 1.0
				invoke em.make_box
				a0 = mbox
				movi @a1, 0x3FC3333333333333    // 0.15
				a2 = mbev
				invoke csg.bevel
				if r0 ~= 0 then
					t0 = 11
					mem64[stack + frame.rc] = t0
				else
					movi @t0, 0xFF3366CC
					mem32[mbev + abi0.EditMesh.mat_rgba] = t0:32

					a0 = mbev
					addr_stack @a1, frame.inv
					invoke em.compute_invariants
					addr_stack @t0, frame.inv
					a0 = mem32[t0 + abi0.MeshInvariants.watertight]
					if a0 ~= 1 then
						t0 = 12
						mem64[stack + frame.rc] = t0
					end
				end

				// 1A: Single beveled box STEP export
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					mem64[arr] = mbev
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 13
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0
						if r0 == 0 then
							t0 = 14
							mem64[stack + frame.rc] = t0
						else
							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_iso_start
							addr @a3, s_iso_start_end
							a3 -= a2
							invoke count_substr
							if r0 == 0 then
								t0 = 15
								mem64[stack + frame.rc] = t0
							end

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_msb
							addr @a3, s_msb_end
							a3 -= a2
							invoke count_substr
							if r0 ~= 1 then
								t0 = 16
								mem64[stack + frame.rc] = t0
							end

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_cshell
							addr @a3, s_cshell_end
							a3 -= a2
							invoke count_substr
							if r0 ~= 1 then
								t0 = 17
								mem64[stack + frame.rc] = t0
							end

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_colour
							addr @a3, s_colour_end
							a3 -= a2
							invoke count_substr
							if r0 == 0 then
								t0 = 18
								mem64[stack + frame.rc] = t0
							end

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_iso_end
							addr @a3, s_iso_end_end
							a3 -= a2
							invoke count_substr
							if r0 == 0 then
								t0 = 19
								mem64[stack + frame.rc] = t0
							end
						end
					end
				end

				// 1B: 2-part assembly STEP export (beveled box + cylinder)
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = mcyl
					movi @a1, 0x3FE0000000000000 // 0.5
					movi @a2, 0x3FF3333333333333 // 1.2
					a3 = 16
					invoke em.make_cylinder
					movi @t0, 0xFF44AA55
					mem32[mcyl + abi0.EditMesh.mat_rgba] = t0:32
					a0 = mcyl
					a1 = mbev
					invoke em.place_on

					a0 = bbp
					invoke bb.reset
					mem64[arr] = mbev
					mem64[arr + 8] = mcyl
					a0 = arr
					a1 = 2
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 20
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_msb
						addr @a3, s_msb_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 21
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_nauo
						addr @a3, s_nauo_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 22
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_colour
						addr @a3, s_colour_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 23
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_iso_end
						addr @a3, s_iso_end_end
						a3 -= a2
						invoke count_substr
						if r0 == 0 then
							t0 = 24
							mem64[stack + frame.rc] = t0
						end
					end

					a0 = mcyl
					invoke em.free
				end

				a0 = mbev
				invoke em.free
				a0 = mbox
				invoke em.free

				a0 = mem64[stack + frame.buf_p]
				movi @a1, 524288
				invoke vm.free
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Test 1C: Track 8A Analytic B-Rep STEP Lifting (Box, Cyl, Pipe, Cone, Loft, Sphere, Torus, Holed Box, Assembly) ----
align 4
test_step_analytic:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(out_bb: u8[32], buf_p: u64, slen: u64, rc: u64, i: u64, ang: u64, dth: u64, prof: u8[192]), align 16
			let ma @ abi.s0, mb @ abi.s1, mc @ abi.s2, arr @ abi.s3, bbp @ abi.s4
			addr @ma, g_m0
			addr @mb, g_m1
			addr @mc, g_m2
			addr @arr, g_arr
			addr_stack @bbp, frame.out_bb
			t0 = 0
			mem64[stack + frame.rc] = t0

			movi @a0, 524288
			invoke vm.alloc_rw
			if r0 == 0 then
				t0 = 100
				mem64[stack + frame.rc] = t0
			else
				mem64[stack + frame.buf_p] = r0
				a1 = r0
				a0 = bbp
				movi @a2, 524288
				invoke bb.init

				// 1. box(4, 2, 1) -> exact 6 ADVANCED_FACE, 6 PLANE, 12 LINE, 12 EDGE_CURVE
				a0 = ma
				movi @a1, 0x4010000000000000    // 4.0
				movi @a2, fm.F64_TWO            // 2.0
				movi @a3, fm.F64_ONE            // 1.0
				invoke em.make_box
				mem64[arr] = ma
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke step.export_step
				if r0 ~= 0 then
					t0 = 101
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.slen] = r0

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_af
					addr @a3, s_af_end
					a3 -= a2
					invoke count_substr
					if r0 ~= 6 then
						t0 = 102
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_plane
					addr @a3, s_plane_end
					a3 -= a2
					invoke count_substr
					if r0 ~= 6 then
						t0 = 103
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_line
					addr @a3, s_line_end
					a3 -= a2
					invoke count_substr
					if r0 ~= 12 then
						t0 = 104
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_ec
					addr @a3, s_ec_end
					a3 -= a2
					invoke count_substr
					if r0 ~= 12 then
						t0 = 105
						mem64[stack + frame.rc] = t0
					end
				end

				// 2. cyl(1.0, 2.0, seg=24) -> 1 CYLINDRICAL_SURFACE, 2 CIRCLE, 2 PLANE, 4 ADVANCED_FACE, 6 EDGE_CURVE
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = mb
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_TWO
					a3 = 24
					invoke em.make_cylinder
					a0 = bbp
					invoke bb.reset
					mem64[arr] = mb
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 110
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cyl
						addr @a3, s_cyl_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 111
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_circle
						addr @a3, s_circle_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 112
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_plane
						addr @a3, s_plane_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 113
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 4 then
							t0 = 114
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_ec
						addr @a3, s_ec_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 6 then
							t0 = 115
							mem64[stack + frame.rc] = t0
						end
					end

					// 7. Multi-part assembly (box ma + cyl mb) -> 2 NAUO, 2 COLOUR_RGB, 8 PLANE, 1 CYLINDRICAL_SURFACE
					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						movi @t0, 0xFF3366CC
						mem32[ma + abi0.EditMesh.mat_rgba] = t0:32
						movi @t0, 0xFF44AA55
						mem32[mb + abi0.EditMesh.mat_rgba] = t0:32
						a0 = mb
						a1 = ma
						invoke em.place_on

						a0 = bbp
						invoke bb.reset
						mem64[arr] = ma
						mem64[arr + 8] = mb
						a0 = arr
						a1 = 2
						a2 = bbp
						invoke step.export_step
						if r0 ~= 0 then
							t0 = 116
							mem64[stack + frame.rc] = t0
						else
							a0 = bbp
							invoke bb.len
							mem64[stack + frame.slen] = r0

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_nauo
							addr @a3, s_nauo_end
							a3 -= a2
							invoke count_substr
							if r0 ~= 2 then
								t0 = 117
								mem64[stack + frame.rc] = t0
							end

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_colour
							addr @a3, s_colour_end
							a3 -= a2
							invoke count_substr
							if r0 ~= 2 then
								t0 = 118
								mem64[stack + frame.rc] = t0
							end

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_plane
							addr @a3, s_plane_end
							a3 -= a2
							invoke count_substr
							if r0 ~= 8 then
								t0 = 119
								mem64[stack + frame.rc] = t0
							end

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_cyl
							addr @a3, s_cyl_end
							a3 -= a2
							invoke count_substr
							if r0 ~= 1 then
								t0 = 120
								mem64[stack + frame.rc] = t0
							end
						end
					end

					a0 = mb
					invoke em.free
				end
				a0 = ma
				invoke em.free

				// 3. pipe(1.0, 0.5, 2.0, seg=24) -> 2 CYLINDRICAL_SURFACE, 2 FACE_BOUND, 4 CIRCLE, 6 ADVANCED_FACE, 12 EDGE_CURVE
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_HALF
					movi @a3, fm.F64_TWO
					a4 = 24
					invoke em.make_pipe
					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 125
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cyl
						addr @a3, s_cyl_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 126
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_fbound
						addr @a3, s_fbound_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 127
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_circle
						addr @a3, s_circle_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 4 then
							t0 = 128
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 6 then
							t0 = 129
							mem64[stack + frame.rc] = t0
						end
					end
					a0 = ma
					invoke em.free
				end

				// 4A. cone(1.0, 2.0, seg=24) -> 1 CONICAL_SURFACE, 1 CIRCLE, 1 PLANE, 3 ADVANCED_FACE, 4 EDGE_CURVE
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_TWO
					a3 = 24
					invoke em.make_cone
					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 130
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cone
						addr @a3, s_cone_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 131
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_circle
						addr @a3, s_circle_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 132
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 3 then
							t0 = 133
							mem64[stack + frame.rc] = t0
						end
					end
					a0 = ma
					invoke em.free
				end

				// 4B. loft(1.0, 0.5, 2.0, seg=24) -> 1 CONICAL_SURFACE, 2 CIRCLE, 2 PLANE, 4 ADVANCED_FACE, 6 EDGE_CURVE
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_HALF
					movi @a3, fm.F64_TWO
					a4 = 24
					invoke em.make_loft
					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 135
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cone
						addr @a3, s_cone_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 136
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_circle
						addr @a3, s_circle_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 137
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 4 then
							t0 = 138
							mem64[stack + frame.rc] = t0
						end
					end
					a0 = ma
					invoke em.free
				end

				// 5. sphere(1.0, seg=16, rings=12) -> 1 SPHERICAL_SURFACE, 1 CIRCLE, 2 ADVANCED_FACE, 2 EDGE_CURVE
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					a2 = 16
					a3 = 12
					invoke em.make_sphere
					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 140
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_sph
						addr @a3, s_sph_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 141
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_circle
						addr @a3, s_circle_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 142
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 143
							mem64[stack + frame.rc] = t0
						end
					end
					a0 = ma
					invoke em.free
				end

				// 6. torus (revolved 12-pt circle R=2.0, r=0.5, seg=24) -> 1 TOROIDAL_SURFACE, 4 CIRCLE, 4 ADVANCED_FACE, 8 EDGE_CURVE
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = 12
					invoke fm.from_i64
					a1 := r0
					movi @a0, fm.F64_TAU
					invoke fm.div
					mem64[stack + frame.dth] = r0

					t0 = 0
					mem64[stack + frame.i] = t0
					while t0 <u 12 do
						a0 = t0
						invoke fm.from_i64
						a0 := r0
						a1 = mem64[stack + frame.dth]
						invoke fm.mul
						mem64[stack + frame.ang] = r0

						a0 := r0
						invoke fm.cos
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.mul
						a0 := r0
						movi @a1, fm.F64_TWO
						invoke fm.add
						a2 := r0

						t0 = mem64[stack + frame.i]
						t1 = t0
						t1 <<= 4
						addr_stack @a0, frame.prof
						mem64[a0 + t1] = a2

						a0 = mem64[stack + frame.ang]
						invoke fm.sin
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.mul
						a2 := r0

						t0 = mem64[stack + frame.i]
						t1 = t0
						t1 <<= 4
						t1 += 8
						addr_stack @a0, frame.prof
						mem64[a0 + t1] = a2

						t0 += 1
						mem64[stack + frame.i] = t0
					end

					a0 = ma
					addr_stack @a1, frame.prof
					a2 = 12
					a3 = 24
					invoke em.make_revolve
					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 145
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_tor
						addr @a3, s_tor_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 146
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_circle
						addr @a3, s_circle_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 4 then
							t0 = 147
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 4 then
							t0 = 148
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_ec
						addr @a3, s_ec_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 8 then
							t0 = 149
							mem64[stack + frame.rc] = t0
						end
					end
					a0 = ma
					invoke em.free
				end

				// 8. Holed box (CSG box(4,4,1) - box(2,2,2)) -> 10 PLANE faces, 10 FACE_OUTER_BOUND, 2 FACE_BOUND holes!
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, 0x4010000000000000    // 4.0
					movi @a2, 0x4010000000000000    // 4.0
					movi @a3, fm.F64_ONE            // 1.0
					invoke em.make_box
					a0 = mb
					movi @a1, fm.F64_TWO
					movi @a2, fm.F64_TWO
					movi @a3, fm.F64_TWO
					invoke em.make_box
					a0 = ma
					a1 = mb
					a2 = csg.CsgOp.CUT
					a3 = mc
					invoke csg.boolean
					if r0 ~= 0 then
						t0 = 150
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.reset
						mem64[arr] = mc
						a0 = arr
						a1 = 1
						a2 = bbp
						invoke step.export_step
						if r0 ~= 0 then
							t0 = 151
							mem64[stack + frame.rc] = t0
						else
							a0 = bbp
							invoke bb.len
							mem64[stack + frame.slen] = r0

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_af
							addr @a3, s_af_end
							a3 -= a2
							invoke count_substr
							if r0 ~= 10 then
								t0 = 152
								mem64[stack + frame.rc] = t0
							end

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_fob
							addr @a3, s_fob_end
							a3 -= a2
							invoke count_substr
							if r0 ~= 10 then
								t0 = 153
								mem64[stack + frame.rc] = t0
							end

							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							addr @a2, s_fbound
							addr @a3, s_fbound_end
							a3 -= a2
							invoke count_substr
							if r0 ~= 2 then
								t0 = 154
								mem64[stack + frame.rc] = t0
							end
						end
						a0 = mc
						invoke em.free
					end
					a0 = mb
					invoke em.free
					a0 = ma
					invoke em.free
				end

				a0 = mem64[stack + frame.buf_p]
				movi @a1, 524288
				invoke vm.free
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

align 4
has_prefix:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		a4 = 0
		t0 = a1
		t0 -= a0
		if t0 >=u a3 then
			a4 = 1
			t0 = 0
			while t0 <u a3 do
				t1 = mem8[a0 + t0]
				a1 = mem8[a2 + t0]
				if t1 ~= a1 then
					a4 = 0
					break
				end
				t0 += 1
			end
		end
		r0 := a4
		ret
	end

// verify_step_topology(arg0=buf, arg1=len) -> ret0=0 ok / error code (201..206)
// Uses g_io_buf scratch:
//   +0     defined[4096]
//   +4096  is_ec[4096]
//   +8192  ec_t[4096]
//   +12288 ec_f[4096]
//   +16384 dir_ok[1024]
//   +17408 dir_xyz[1024 * 24]
align 4
verify_step_topology:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(end_p: u64, rhs_p: u64, le_p: u64, lhs_id: u64, rc: u64, ref_i: u64, r_zdir: u64, r_xdir: u64, v_x: u64, v_y: u64, v_z: u64), align 16
			let buf @ abi.s0, scratch @ abi.s1, cur @ abi.s2, q @ abi.s3, val @ abi.s4
			buf = a0
			t0 = a0
			t0 += a1
			mem64[stack + frame.end_p] = t0
			addr @scratch, g_io_buf
			t0 = 0
			mem64[stack + frame.rc] = t0

			// Zero flags & counters (17408 bytes)
			a0 = scratch
			movi @a1, 17408
			invoke mem.zero

			// ---- Pass 1: record defined #ids, EDGE_CURVE ids, and unit-length DIRECTION vectors ----
			cur = buf
			t0 = mem64[stack + frame.end_p]
			while cur <u t0 do
				// Find line end le
				q = cur
				while q <u t0 do
					a0 = mem8[q]
					if a0 == '\n' then
						break
					end
					q += 1
				end
				mem64[stack + frame.le_p] = q

				a0 = mem8[cur]
				if a0 == '#' then
					// Parse #<lhs_id>=
					q = cur
					q += 1
					val = 0
					t1 = 0
					a1 = mem64[stack + frame.le_p]
					while q <u a1 do
						a0 = mem8[q]
						if a0 <u '0' then
							break
						elseif a0 >u '9' then
							break
						end
						a2 = 10
						val *= a2
						a0 -= '0'
						val += a0
						t1 += 1
						q += 1
					end
					movi @a2, 4096
					if t1 == 0 then
						t0 = 201
						mem64[stack + frame.rc] = t0
						break
					elseif val >=u a2 then
						t0 = 201
						mem64[stack + frame.rc] = t0
						break
					elseif q >=u a1 then
						t0 = 201
						mem64[stack + frame.rc] = t0
						break
					end
					a0 = mem8[q]
					if a0 ~= '=' then
						t0 = 201
						mem64[stack + frame.rc] = t0
						break
					end

					mem64[stack + frame.lhs_id] = val
					a0 = 1
					mem8[scratch + val] = a0
					q += 1
					mem64[stack + frame.rhs_p] = q

					// Check EDGE_CURVE(
					a0 = q
					a1 = mem64[stack + frame.le_p]
					addr @a2, s_v_ec
					addr @a3, s_v_ec_end
					a3 -= a2
					invoke has_prefix
					if r0 ~= 0 then
						t0 = mem64[stack + frame.lhs_id]
						movi @t1, 4096
						t0 += t1
						a0 = 1
						mem8[scratch + t0] = a0
					else
						// Check DIRECTION('',(
						a0 = mem64[stack + frame.rhs_p]
						a1 = mem64[stack + frame.le_p]
						addr @a2, s_v_dir
						addr @a3, s_v_dir_end
						a3 -= a2
						invoke has_prefix
						if r0 ~= 0 then
							a0 = mem64[stack + frame.rhs_p]
							a0 += 14
							a1 = mem64[stack + frame.le_p]
							invoke prs.scan_f64_bits
							if r0 == 0 then
								t0 = 202
								mem64[stack + frame.rc] = t0
								break
							end
							mem64[stack + frame.v_x] = r1
							a0 := r0
							a1 = mem64[stack + frame.le_p]
							if a0 >=u a1 then
								t0 = 202
								mem64[stack + frame.rc] = t0
								break
							end
							a0 += 1
							invoke prs.scan_f64_bits
							if r0 == 0 then
								t0 = 202
								mem64[stack + frame.rc] = t0
								break
							end
							mem64[stack + frame.v_y] = r1
							a0 := r0
							a1 = mem64[stack + frame.le_p]
							if a0 >=u a1 then
								t0 = 202
								mem64[stack + frame.rc] = t0
								break
							end
							a0 += 1
							invoke prs.scan_f64_bits
							if r0 == 0 then
								t0 = 202
								mem64[stack + frame.rc] = t0
								break
							end
							mem64[stack + frame.v_z] = r1

							// Verify |D| == 1 within 1e-4
							addr_stack @a0, frame.v_x
							addr_stack @a1, frame.v_x
							invoke fm.vec3_dot
							a0 := r0
							invoke fm.sqrt
							a0 := r0
							movi @a1, fm.F64_ONE
							movi @a2, 0x3F1A36E2EB1C432D    // 1e-4
							invoke check_close
							if r0 == 0 then
								t0 = 202
								mem64[stack + frame.rc] = t0
								break
							end

							// Store in dir_xyz if lhs_id < 1024
							t0 = mem64[stack + frame.lhs_id]
							if t0 <u 1024 then
								movi @t1, 16384
								t1 += t0
								a0 = 1
								mem8[scratch + t1] = a0
								a0 = 24
								t0 *= a0
								movi @t1, 17408
								t0 += t1
								t0 += scratch
								a0 = mem64[stack + frame.v_x]
								mem64[t0 + 0] = a0
								a0 = mem64[stack + frame.v_y]
								mem64[t0 + 8] = a0
								a0 = mem64[stack + frame.v_z]
								mem64[t0 + 16] = a0
							end
						end
					end
				end

				cur = mem64[stack + frame.le_p]
				t0 = mem64[stack + frame.end_p]
				if cur <u t0 then
					cur += 1
				end
			end

			// ---- Pass 2: verify 0 dangling #id refs, count ORIENTED_EDGE .T./.F., verify AXIS2_PLACEMENT_3D orthogonality ----
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				cur = buf
				t0 = mem64[stack + frame.end_p]
				while cur <u t0 do
					q = cur
					while q <u t0 do
						a0 = mem8[q]
						if a0 == '\n' then
							break
						end
						q += 1
					end
					mem64[stack + frame.le_p] = q

					a0 = mem8[cur]
					if a0 == '#' then
						// Advance past '='
						q = cur
						a1 = mem64[stack + frame.le_p]
						while q <u a1 do
							a0 = mem8[q]
							if a0 == '=' then
								q += 1
								break
							end
							q += 1
						end
						mem64[stack + frame.rhs_p] = q

						// 2A: Every #<id> on RHS must be defined
						while q <u a1 do
							a0 = mem8[q]
							if a0 == '#' then
								q += 1
								val = 0
								t1 = 0
								while q <u a1 do
									a0 = mem8[q]
									if a0 <u '0' then
										break
									elseif a0 >u '9' then
										break
									end
									a2 = 10
									val *= a2
									a0 -= '0'
									val += a0
									t1 += 1
									q += 1
								end
								movi @a2, 4096
								if t1 == 0 then
									t0 = 203
									mem64[stack + frame.rc] = t0
									break
								elseif val >=u a2 then
									t0 = 203
									mem64[stack + frame.rc] = t0
									break
								end
								a0 = mem8[scratch + val]
								if a0 == 0 then
									t0 = 203
									mem64[stack + frame.rc] = t0
									break
								end
							else
								q += 1
							end
						end
						t0 = mem64[stack + frame.rc]
						if t0 ~= 0 then
							break
						end

						// 2B: ORIENTED_EDGE('',*,*,#<ec_id>,.T.|.F.)
						a0 = mem64[stack + frame.rhs_p]
						a1 = mem64[stack + frame.le_p]
						addr @a2, s_v_oe
						addr @a3, s_v_oe_end
						a3 -= a2
						invoke has_prefix
						if r0 ~= 0 then
							q = mem64[stack + frame.rhs_p]
							q += 22                     // past "ORIENTED_EDGE('',*,*,#"
							a1 = mem64[stack + frame.le_p]
							val = 0
							while q <u a1 do
								a0 = mem8[q]
								if a0 <u '0' then
									break
								elseif a0 >u '9' then
									break
								end
								a2 = 10
								val *= a2
								a0 -= '0'
								val += a0
								q += 1
							end
							// Expect ",.T." or ",.F."
							q += 2
							if q >=u a1 then
								t0 = 204
								mem64[stack + frame.rc] = t0
								break
							end
							a0 = mem8[q]
							if a0 == 'T' then
								movi @t1, 8192
								t1 += val
								a0 = mem8[scratch + t1]
								a0 += 1
								mem8[scratch + t1] = a0
							elseif a0 == 'F' then
								movi @t1, 12288
								t1 += val
								a0 = mem8[scratch + t1]
								a0 += 1
								mem8[scratch + t1] = a0
							else
								t0 = 204
								mem64[stack + frame.rc] = t0
								break
							end
						else
							// 2C: AXIS2_PLACEMENT_3D(..., #cp, #zdir, #xdir) -> verify dot(Z, X) == 0
							a0 = mem64[stack + frame.rhs_p]
							a1 = mem64[stack + frame.le_p]
							addr @a2, s_v_ax2
							addr @a3, s_v_ax2_end
							a3 -= a2
							invoke has_prefix
							if r0 ~= 0 then
								t0 = 0
								mem64[stack + frame.ref_i] = t0
								mem64[stack + frame.r_zdir] = t0
								mem64[stack + frame.r_xdir] = t0
								q = mem64[stack + frame.rhs_p]
								a1 = mem64[stack + frame.le_p]
								while q <u a1 do
									a0 = mem8[q]
									if a0 == '#' then
										q += 1
										val = 0
										while q <u a1 do
											a0 = mem8[q]
											if a0 <u '0' then
												break
											elseif a0 >u '9' then
												break
											end
											a2 = 10
											val *= a2
											a0 -= '0'
											val += a0
											q += 1
										end
										t0 = mem64[stack + frame.ref_i]
										if t0 == 1 then
											mem64[stack + frame.r_zdir] = val
										elseif t0 == 2 then
											mem64[stack + frame.r_xdir] = val
										end
										t0 += 1
										mem64[stack + frame.ref_i] = t0
									else
										q += 1
									end
								end
								t0 = mem64[stack + frame.ref_i]
								if t0 ~= 3 then
									t0 = 205
									mem64[stack + frame.rc] = t0
									break
								end
								t0 = mem64[stack + frame.r_zdir]
								t1 = mem64[stack + frame.r_xdir]
								if t0 >=u 1024 then
									t0 = 205
									mem64[stack + frame.rc] = t0
									break
								elseif t1 >=u 1024 then
									t0 = 205
									mem64[stack + frame.rc] = t0
									break
								end
								movi @a2, 16384
								a2 += scratch
								a0 = mem8[a2 + t0]
								a1 = mem8[a2 + t1]
								if a0 == 0 then
									t0 = 205
									mem64[stack + frame.rc] = t0
									break
								elseif a1 == 0 then
									t0 = 205
									mem64[stack + frame.rc] = t0
									break
								end
								a2 = 24
								t0 *= a2
								t1 *= a2
								movi @a2, 17408
								a0 = scratch
								a0 += a2
								a1 = a0
								a0 += t0
								a1 += t1
								invoke fm.vec3_dot
								a0 := r0
								a1 = 0
								movi @a2, 0x3F1A36E2EB1C432D    // 1e-4
								invoke check_close
								if r0 == 0 then
									t0 = 205
									mem64[stack + frame.rc] = t0
									break
								end
							end
						end
					end

					cur = mem64[stack + frame.le_p]
					t0 = mem64[stack + frame.end_p]
					if cur <u t0 then
						cur += 1
					end
				end
			end

			// ---- Pass 3: every EDGE_CURVE has exact 1 .T. and 1 .F. ----
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				val = 0
				movi @t1, 4096
				while val <u t1 do
					movi @t0, 4096
					t0 += val
					a0 = mem8[scratch + t0]
					if a0 ~= 0 then
						movi @t0, 8192
						t0 += val
						a1 = mem8[scratch + t0]
						movi @t0, 12288
						t0 += val
						a2 = mem8[scratch + t0]
						if a1 ~= 1 then
							t0 = 206
							mem64[stack + frame.rc] = t0
							break
						elseif a2 ~= 1 then
							t0 = 206
							mem64[stack + frame.rc] = t0
							break
						end
					end
					val += 1
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Test 1D: Track 10B STEP Analytic B-Rep Regressions (Open Sphere, 8/10-gon Prisms, Rotated Cyl/Pipe/Cone/Loft) ----
align 4
test_step_analytic_regressions:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(out_bb: u8[32], buf_p: u64, slen: u64, rc: u64, i: u64, npts: u64, dth: u64, ang: u64, poly: u8[192]), align 16
			let ma @ abi.s0, arr @ abi.s1, bbp @ abi.s2, r37 @ abi.s3, r19 @ abi.s4
			addr @ma, g_m0
			addr @arr, g_arr
			addr_stack @bbp, frame.out_bb
			movi @r37, 0x4042800000000000    // 37.0 deg
			movi @r19, 0x4033000000000000    // 19.0 deg
			t0 = 0
			mem64[stack + frame.rc] = t0

			movi @a0, 524288
			invoke vm.alloc_rw
			if r0 == 0 then
				t0 = 160
				mem64[stack + frame.rc] = t0
			else
				mem64[stack + frame.buf_p] = r0
				a1 = r0
				a0 = bbp
				movi @a2, 524288
				invoke bb.init

				// R1A: Open sphere (delete 2 triangles from sphere(1.0, 16, 12)) MUST NOT lift to SPHERICAL_SURFACE!
				a0 = ma
				movi @a1, fm.F64_ONE
				a2 = 16
				a3 = 12
				invoke em.make_sphere
				t0 = mem32[ma + abi0.EditMesh.tri_count]
				t0 -= 2
				mem32[ma + abi0.EditMesh.tri_count] = t0:32
				mem64[arr] = ma
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke step.export_step
				if r0 ~= 0 then
					t0 = 161
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.slen] = r0
					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_sph
					addr @a3, s_sph_end
					a3 -= a2
					invoke count_substr
					if r0 ~= 0 then
						t0 = 162
						mem64[stack + frame.rc] = t0
					end
				end
				a0 = ma
				invoke em.free

				// R1B: Open cylinder (delete 2 triangles from cyl(1.0, 2.0, 24)) MUST NOT lift to CYLINDRICAL_SURFACE!
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_TWO
					a3 = 24
					invoke em.make_cylinder
					t0 = mem32[ma + abi0.EditMesh.tri_count]
					t0 -= 2
					mem32[ma + abi0.EditMesh.tri_count] = t0:32
					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 163
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0
						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cyl
						addr @a3, s_cyl_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 0 then
							t0 = 164
							mem64[stack + frame.rc] = t0
						end
					end
					a0 = ma
					invoke em.free
				end

				// R2A/R2B/R2C: 8-gon (10 faces), 10-gon (12 faces), and 12-gon (14 faces) extrude2d prisms -> exact PLANE polyhedra, 0 CYLINDRICAL_SURFACE!
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					t0 = 8
					mem64[stack + frame.npts] = t0
					while t0 <=u 12 do
						a0 = t0
						invoke fm.from_i64
						a1 := r0
						movi @a0, fm.F64_TAU
						invoke fm.div
						mem64[stack + frame.dth] = r0

						t0 = 0
						mem64[stack + frame.i] = t0
						t1 = mem64[stack + frame.npts]
						while t0 <u t1 do
							a0 = t0
							invoke fm.from_i64
							a0 := r0
							a1 = mem64[stack + frame.dth]
							invoke fm.mul
							mem64[stack + frame.ang] = r0

							a0 := r0
							invoke fm.cos
							a2 := r0
							t0 = mem64[stack + frame.i]
							t1 = t0
							t1 <<= 4
							addr_stack @a0, frame.poly
							mem64[a0 + t1] = a2

							a0 = mem64[stack + frame.ang]
							invoke fm.sin
							a2 := r0
							t0 = mem64[stack + frame.i]
							t1 = t0
							t1 <<= 4
							t1 += 8
							addr_stack @a0, frame.poly
							mem64[a0 + t1] = a2

							t0 += 1
							mem64[stack + frame.i] = t0
							t1 = mem64[stack + frame.npts]
						end

						a0 = ma
						addr_stack @a1, frame.poly
						a2 = mem64[stack + frame.npts]
						movi @a3, fm.F64_TWO
						invoke em.make_extrude2d
						a0 = bbp
						invoke bb.reset
						mem64[arr] = ma
						a0 = arr
						a1 = 1
						a2 = bbp
						invoke step.export_step
						if r0 ~= 0 then
							t0 = 165
							mem64[stack + frame.rc] = t0
							a0 = ma
							invoke em.free
							break
						end

						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cyl
						addr @a3, s_cyl_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 0 then
							t0 = 166
							mem64[stack + frame.rc] = t0
							a0 = ma
							invoke em.free
							break
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						t1 = mem64[stack + frame.npts]
						t1 += 2
						if r0 ~= t1 then
							t0 = 167
							mem64[stack + frame.rc] = t0
							a0 = ma
							invoke em.free
							break
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_plane
						addr @a3, s_plane_end
						a3 -= a2
						invoke count_substr
						t1 = mem64[stack + frame.npts]
						t1 += 2
						if r0 ~= t1 then
							t0 = 168
							mem64[stack + frame.rc] = t0
							a0 = ma
							invoke em.free
							break
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						invoke verify_step_topology
						if r0 ~= 0 then
							mem64[stack + frame.rc] = r0
							a0 = ma
							invoke em.free
							break
						end

						a0 = ma
						invoke em.free

						t0 = mem64[stack + frame.npts]
						t0 += 2
						mem64[stack + frame.npts] = t0
					end
				end

				// R2D: 16-seg cylinder cyl(1.0, 2.0, 16) MUST still lift analytically to CYLINDRICAL_SURFACE!
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_TWO
					a3 = 16
					invoke em.make_cylinder
					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 169
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0
						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cyl
						addr @a3, s_cyl_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 169
							mem64[stack + frame.rc] = t0
						else
							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							invoke verify_step_topology
							if r0 ~= 0 then
								mem64[stack + frame.rc] = r0
							end
						end
					end
					a0 = ma
					invoke em.free
				end

				// R3A: Rotated + translated cyl(1.0, 2.0, 24) | move(10, 20, 30) | rot(37, 19, 0)
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_TWO
					a3 = 24
					invoke em.make_cylinder
					a0 = ma
					movi @a1, 0x4024000000000000    // 10.0
					movi @a2, 0x4034000000000000    // 20.0
					movi @a3, 0x403E000000000000    // 30.0
					invoke em.move
					a0 = ma
					a1 = r37
					a2 = r19
					a3 = 0
					invoke em.rotate_xyz

					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 170
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cyl
						addr @a3, s_cyl_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 171
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 4 then
							t0 = 172
							mem64[stack + frame.rc] = t0
						end

						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							invoke verify_step_topology
							if r0 ~= 0 then
								mem64[stack + frame.rc] = r0
							end
						end
					end
					a0 = ma
					invoke em.free
				end

				// R3B: Rotated + translated pipe(1.0, 0.5, 2.0, 24) | rot(37, 19, 0) | move(10, 20, 30)
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_HALF
					movi @a3, fm.F64_TWO
					a4 = 24
					invoke em.make_pipe
					a0 = ma
					a1 = r37
					a2 = r19
					a3 = 0
					invoke em.rotate_xyz
					a0 = ma
					movi @a1, 0x4024000000000000    // 10.0
					movi @a2, 0x4034000000000000    // 20.0
					movi @a3, 0x403E000000000000    // 30.0
					invoke em.move

					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 175
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cyl
						addr @a3, s_cyl_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 2 then
							t0 = 176
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 6 then
							t0 = 177
							mem64[stack + frame.rc] = t0
						end

						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							invoke verify_step_topology
							if r0 ~= 0 then
								mem64[stack + frame.rc] = r0
							end
						end
					end
					a0 = ma
					invoke em.free
				end

				// R3C: Rotated + translated cone(1.0, 2.0, 24) | rot(37, 19, 0) | move(10, 20, 30)
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_TWO
					a3 = 24
					invoke em.make_cone
					a0 = ma
					a1 = r37
					a2 = r19
					a3 = 0
					invoke em.rotate_xyz
					a0 = ma
					movi @a1, 0x4024000000000000    // 10.0
					movi @a2, 0x4034000000000000    // 20.0
					movi @a3, 0x403E000000000000    // 30.0
					invoke em.move

					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 180
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cone
						addr @a3, s_cone_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 181
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 3 then
							t0 = 182
							mem64[stack + frame.rc] = t0
						end

						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							invoke verify_step_topology
							if r0 ~= 0 then
								mem64[stack + frame.rc] = r0
							end
						end
					end
					a0 = ma
					invoke em.free
				end

				// R3D: Rotated + translated loft(1.0, 0.5, 2.0, 24) | rot(37, 19, 0) | move(10, 20, 30)
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = ma
					movi @a1, fm.F64_ONE
					movi @a2, fm.F64_HALF
					movi @a3, fm.F64_TWO
					a4 = 24
					invoke em.make_loft
					a0 = ma
					a1 = r37
					a2 = r19
					a3 = 0
					invoke em.rotate_xyz
					a0 = ma
					movi @a1, 0x4024000000000000    // 10.0
					movi @a2, 0x4034000000000000    // 20.0
					movi @a3, 0x403E000000000000    // 30.0
					invoke em.move

					a0 = bbp
					invoke bb.reset
					mem64[arr] = ma
					a0 = arr
					a1 = 1
					a2 = bbp
					invoke step.export_step
					if r0 ~= 0 then
						t0 = 185
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_cone
						addr @a3, s_cone_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 186
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_af
						addr @a3, s_af_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 4 then
							t0 = 187
							mem64[stack + frame.rc] = t0
						end

						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.slen]
							invoke verify_step_topology
							if r0 ~= 0 then
								mem64[stack + frame.rc] = r0
							end
						end
					end
					a0 = ma
					invoke em.free
				end

				a0 = mem64[stack + frame.buf_p]
				movi @a1, 524288
				invoke vm.free
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Test 2: Wavefront OBJ Importer (Quads + v/vt/vn + Negative Indices -> V=8, F=12, WT=ok, vol=8.0) ----
align 4
test_import_obj:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, locals(inv: u8[96], rc: u64), align 16
			let msh @ abi.s0
			addr @msh, g_m0
			t0 = 0
			mem64[stack + frame.rc] = t0

			addr @a0, s_obj_cube
			addr @a1, s_obj_cube_end
			a1 -= a0
			a2 = msh
			invoke imesh.import_obj
			if r0 ~= 0 then
				t0 = 30
				mem64[stack + frame.rc] = t0
			else
				a0 = msh
				addr_stack @a1, frame.inv
				invoke em.compute_invariants

				addr_stack @t0, frame.inv
				a0 = mem32[t0 + abi0.MeshInvariants.v_count]
				if a0 ~= 8 then
					t0 = 31
					mem64[stack + frame.rc] = t0
				else
					a0 = mem32[t0 + abi0.MeshInvariants.f_count]
					if a0 ~= 12 then
						t0 = 32
						mem64[stack + frame.rc] = t0
					else
						a0 = mem32[t0 + abi0.MeshInvariants.watertight]
						if a0 ~= 1 then
							t0 = 33
							mem64[stack + frame.rc] = t0
						else
							a0 = mem64[t0 + abi0.MeshInvariants.volume]
							movi @a1, 0x4020000000000000    // 8.0
							movi @a2, 0x3F1A36E2EB1C432D    // 1e-4
							invoke check_close
							if r0 == 0 then
								t0 = 34
								mem64[stack + frame.rc] = t0
							end
						end
					end
				end

				a0 = msh
				invoke em.free
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Test 3: Binary STL + "solid "-header Binary STL + Micro-Scale STL + ASCII STL Importer ----
align 4
test_import_stl:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], out_bb: u8[32], slen: u64, rc: u64), align 16
			let ma @ abi.s0, mb @ abi.s1, mout @ abi.s2, arr @ abi.s3, bbp @ abi.s4
			addr @ma, g_m0
			addr @mb, g_m1
			addr @mout, g_m2
			addr @arr, g_arr
			addr_stack @bbp, frame.out_bb
			t0 = 0
			mem64[stack + frame.rc] = t0

			// Build 2-part box + cylinder (108 tris) and export to binary STL
			a0 = ma
			movi @a1, 0x4010000000000000        // 4.0
			movi @a2, 0x4008000000000000        // 3.0
			movi @a3, 0x3FF8000000000000        // 1.5
			invoke em.make_box

			a0 = mb
			movi @a1, fm.F64_ONE
			movi @a2, fm.F64_TWO
			a3 = 24
			invoke em.make_cylinder
			a0 = mb
			a1 = ma
			invoke em.place_on

			mem64[arr] = ma
			mem64[arr + 8] = mb

			a0 = bbp
			addr @a1, g_io_buf
			movi @a2, 65536
			invoke bb.init

			a0 = arr
			a1 = 2
			a2 = bbp
			invoke exp.stl
			if r0 ~= 0 then
				t0 = 40
				mem64[stack + frame.rc] = t0
			else
				a0 = bbp
				invoke bb.len
				mem64[stack + frame.slen] = r0

				// 3A: Import binary STL -> WT=ok, NM=0, B=0, F=108
				addr @a0, g_io_buf
				a1 = mem64[stack + frame.slen]
				a2 = mout
				invoke imesh.import_stl
				if r0 ~= 0 then
					t0 = 41
					mem64[stack + frame.rc] = t0
				else
					a0 = mout
					addr_stack @a1, frame.inv
					invoke em.compute_invariants
					addr_stack @t0, frame.inv
					a0 = mem32[t0 + abi0.MeshInvariants.watertight]
					if a0 ~= 1 then
						t0 = 42
						mem64[stack + frame.rc] = t0
					else
						a0 = mem32[t0 + abi0.MeshInvariants.nm_edges]
						a1 = mem32[t0 + abi0.MeshInvariants.b_edges]
						a0 |= a1
						if a0 ~= 0 then
							t0 = 43
							mem64[stack + frame.rc] = t0
						else
							a0 = mem32[t0 + abi0.MeshInvariants.f_count]
							if a0 ~= 108 then
								t0 = 44
								mem64[stack + frame.rc] = t0
							end
						end
					end
					a0 = mout
					invoke em.free
				end
			end

			// 3B: Binary STL whose 80-byte header begins with "solid " must STILL parse as binary!
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, g_io_buf
				addr @a1, s_solid_pfx
				a2 = 6
				invoke mem.copy

				addr @a0, g_io_buf
				a1 = mem64[stack + frame.slen]
				a2 = mout
				invoke imesh.import_stl
				if r0 ~= 0 then
					t0 = 45
					mem64[stack + frame.rc] = t0
				else
					a0 = mout
					addr_stack @a1, frame.inv
					invoke em.compute_invariants
					addr_stack @t0, frame.inv
					a0 = mem32[t0 + abi0.MeshInvariants.watertight]
					if a0 ~= 1 then
						t0 = 46
						mem64[stack + frame.rc] = t0
					end
					a0 = mout
					invoke em.free
				end
			end

			a0 = mb
			invoke em.free
			a0 = ma
			invoke em.free

			// 3C: Micro-scale (1e-5 m = 10 um) binary STL -> scale-adaptive welding keeps WT=ok, V=8, F=12!
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				a0 = ma
				movi @a1, 0x3EE4F8B588E368F1    // 1e-5 m
				movi @a2, 0x3EE4F8B588E368F1
				movi @a3, 0x3EE4F8B588E368F1
				invoke em.make_box

				a0 = bbp
				invoke bb.reset
				mem64[arr] = ma
				a0 = arr
				a1 = 1
				a2 = bbp
				invoke exp.stl

				a0 = bbp
				invoke bb.len
				a1 = r0
				addr @a0, g_io_buf
				a2 = mout
				invoke imesh.import_stl
				if r0 ~= 0 then
					t0 = 47
					mem64[stack + frame.rc] = t0
				else
					a0 = mout
					addr_stack @a1, frame.inv
					invoke em.compute_invariants
					addr_stack @t0, frame.inv
					a0 = mem32[t0 + abi0.MeshInvariants.watertight]
					if a0 ~= 1 then
						t0 = 48
						mem64[stack + frame.rc] = t0
					else
						a0 = mem32[t0 + abi0.MeshInvariants.v_count]
						if a0 ~= 8 then
							t0 = 49
							mem64[stack + frame.rc] = t0
						end
					end
					a0 = mout
					invoke em.free
				end

				a0 = ma
				invoke em.free
			end

			// 3D: ASCII STL unit cube -> WT=ok, NM=0, B=0, V=8, F=12, vol=1.0
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				addr @a0, s_ascii_stl
				addr @a1, s_ascii_stl_end
				a1 -= a0
				a2 = mout
				invoke imesh.import_stl
				if r0 ~= 0 then
					t0 = 50
					mem64[stack + frame.rc] = t0
				else
					a0 = mout
					addr_stack @a1, frame.inv
					invoke em.compute_invariants
					addr_stack @t0, frame.inv
					a0 = mem32[t0 + abi0.MeshInvariants.watertight]
					if a0 ~= 1 then
						t0 = 51
						mem64[stack + frame.rc] = t0
					else
						a0 = mem32[t0 + abi0.MeshInvariants.nm_edges]
						a1 = mem32[t0 + abi0.MeshInvariants.b_edges]
						a0 |= a1
						if a0 ~= 0 then
							t0 = 52
							mem64[stack + frame.rc] = t0
						else
							a0 = mem32[t0 + abi0.MeshInvariants.v_count]
							if a0 ~= 8 then
								t0 = 53
								mem64[stack + frame.rc] = t0
							else
								a0 = mem32[t0 + abi0.MeshInvariants.f_count]
								if a0 ~= 12 then
									t0 = 54
									mem64[stack + frame.rc] = t0
								else
									a0 = mem64[t0 + abi0.MeshInvariants.volume]
									movi @a1, fm.F64_ONE
									movi @a2, 0x3F1A36E2EB1C432D
									invoke check_close
									if r0 == 0 then
										t0 = 55
										mem64[stack + frame.rc] = t0
									end
								end
							end
						end
					end
					a0 = mout
					invoke em.free
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Test 4 & 5: Upgraded 1200x900 Engineering SVG Blueprint & Multi-Object Dynamic 3MF ----
align 4
test_svg_and_3mf:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(out_bb: u8[32], buf_p: u64, slen: u64, rc: u64), align 16
			let ma @ abi.s0, mb @ abi.s1, arr @ abi.s2, bbp @ abi.s3, lcnt @ abi.s4
			addr @ma, g_m0
			addr @mb, g_m1
			addr @arr, g_arr
			addr_stack @bbp, frame.out_bb
			t0 = 0
			mem64[stack + frame.rc] = t0

			// Allocate 256 KiB output buffer
			movi @a0, 262144
			invoke vm.alloc_rw
			if r0 == 0 then
				t0 = 60
				mem64[stack + frame.rc] = t0
			else
				mem64[stack + frame.buf_p] = r0
				a1 = r0
				a0 = bbp
				movi @a2, 262144
				invoke bb.init

				// Build 2-part scene: box (4x3x1.5) + 24-seg cylinder (r=1, h=2) = 108 tris
				a0 = ma
				movi @a1, 0x4010000000000000
				movi @a2, 0x4008000000000000
				movi @a3, 0x3FF8000000000000
				invoke em.make_box

				a0 = mb
				movi @a1, fm.F64_ONE
				movi @a2, fm.F64_TWO
				a3 = 24
				invoke em.make_cylinder
				a0 = mb
				a1 = ma
				invoke em.place_on

				mem64[arr] = ma
				mem64[arr + 8] = mb

				// Test 4: Engineering SVG Blueprint
				a0 = arr
				a1 = 2
				a2 = bbp
				invoke extio.export_svg
				if r0 ~= 0 then
					t0 = 61
					mem64[stack + frame.rc] = t0
				else
					a0 = bbp
					invoke bb.len
					mem64[stack + frame.slen] = r0

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_svg_w1200
					addr @a3, s_svg_w1200_end
					a3 -= a2
					invoke count_substr
					if r0 == 0 then
						t0 = 62
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_svg_h900
					addr @a3, s_svg_h900_end
					a3 -= a2
					invoke count_substr
					if r0 == 0 then
						t0 = 63
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_svg_front
					addr @a3, s_svg_front_end
					a3 -= a2
					invoke count_substr
					if r0 == 0 then
						t0 = 64
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_svg_right
					addr @a3, s_svg_right_end
					a3 -= a2
					invoke count_substr
					if r0 == 0 then
						t0 = 65
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_svg_top
					addr @a3, s_svg_top_end
					a3 -= a2
					invoke count_substr
					if r0 == 0 then
						t0 = 66
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_svg_iso
					addr @a3, s_svg_iso_end
					a3 -= a2
					invoke count_substr
					if r0 == 0 then
						t0 = 67
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_svg_text
					addr @a3, s_svg_text_end
					a3 -= a2
					invoke count_substr
					if r0 <u 10 then
						t0 = 68
						mem64[stack + frame.rc] = t0
					end

					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_svg_wt
					addr @a3, s_svg_wt_end
					a3 -= a2
					invoke count_substr
					if r0 == 0 then
						t0 = 69
						mem64[stack + frame.rc] = t0
					end

					// Verify crisp sharp+silhouette edge count: 0 < <line count < 4 * tri_count (432)!
					a0 = mem64[stack + frame.buf_p]
					a1 = mem64[stack + frame.slen]
					addr @a2, s_svg_line
					addr @a3, s_svg_line_end
					a3 -= a2
					invoke count_substr
					lcnt = r0
					if lcnt == 0 then
						t0 = 70
						mem64[stack + frame.rc] = t0
					elseif lcnt >=u 432 then
						t0 = 71
						mem64[stack + frame.rc] = t0
					end
				end

				// Test 5: Multi-Object Dynamic 3MF Export
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = bbp
					invoke bb.reset
					a0 = arr
					a1 = 2
					a2 = bbp
					invoke extio.export_3mf
					if r0 ~= 0 then
						t0 = 72
						mem64[stack + frame.rc] = t0
					else
						a0 = bbp
						invoke bb.len
						mem64[stack + frame.slen] = r0

						// Check ZIP LFH magic at 0 and EOCD magic at len - 22
						if r0 <u 100 then
							t0 = 73
							mem64[stack + frame.rc] = t0
						else
							a0 = mem64[stack + frame.buf_p]
							t0 = mem32[a0]
							movi @t1, extio.ZIP_SIG_LFH
							if t0 ~= t1 then
								t0 = 74
								mem64[stack + frame.rc] = t0
							else
								t0 = mem64[stack + frame.slen]
								t0 -= 22
								t0 = mem32[a0 + t0]
								movi @t1, extio.ZIP_SIG_EOCD
								if t0 ~= t1 then
									t0 = 75
									mem64[stack + frame.rc] = t0
								end
							end
						end

						// Check <object id="1", <object id="2", <item objectid="2"
						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_3mf_o1
						addr @a3, s_3mf_o1_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 76
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_3mf_o2
						addr @a3, s_3mf_o2_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 77
							mem64[stack + frame.rc] = t0
						end

						a0 = mem64[stack + frame.buf_p]
						a1 = mem64[stack + frame.slen]
						addr @a2, s_3mf_i2
						addr @a3, s_3mf_i2_end
						a3 -= a2
						invoke count_substr
						if r0 ~= 1 then
							t0 = 78
							mem64[stack + frame.rc] = t0
						end
					end
				end

				a0 = mb
				invoke em.free
				a0 = ma
				invoke em.free

				a0 = mem64[stack + frame.buf_p]
				movi @a1, 262144
				invoke vm.free
			end

			r0 = mem64[stack + frame.rc]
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
			rc = 0

			invoke test_step
			rc = r0

			if rc == 0 then
				invoke test_step_analytic
				rc = r0
			end

			if rc == 0 then
				invoke test_step_analytic_regressions
				rc = r0
			end

			if rc == 0 then
				invoke test_import_obj
				rc = r0
			end

			if rc == 0 then
				invoke test_import_stl
				rc = r0
			end

			if rc == 0 then
				invoke test_svg_and_3mf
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
emit fmt.text
emit ff.text
emit prs.text
emit prs.text_fp
emit def.text
emit bb.text
emit bb.text_fmt
emit blake3.text
emit fm.text
emit em.text
emit noise.text
emit cad_ops.text
emit csg_fast.text
emit csg.text
emit iou.text_f64
emit exp.text
emit step.text
emit imesh.text
emit extio.text

align 0x1000
rx_end:

ro_start:
s_pass:         byte "PASS: test_codec_cad (AP214 Analytic B-Rep STEP box/cyl/pipe/cone/loft/sphere/torus/holed-box/assembly, OBJ quad+v/vt/vn+neg V=8 F=12 WT=ok vol=8, Binary+SolidHdr+um+ASCII STL WT=ok, 1200x900 sharp+sil SVG, multi-object dynamic 3MF)\n"
s_pass_end:

s_iso_start:    byte "ISO-10303-21;"
s_iso_start_end:
s_msb:          byte "MANIFOLD_SOLID_BREP"
s_msb_end:
s_cshell:       byte "CLOSED_SHELL"
s_cshell_end:
s_colour:       byte "COLOUR_RGB"
s_colour_end:
s_nauo:         byte "NEXT_ASSEMBLY_USAGE_OCCURRENCE"
s_nauo_end:
s_iso_end:      byte "END-ISO-10303-21;"
s_iso_end_end:
s_af:           byte "=ADVANCED_FACE("
s_af_end:
s_plane:        byte "=PLANE("
s_plane_end:
s_line:         byte "=LINE("
s_line_end:
s_ec:           byte "=EDGE_CURVE("
s_ec_end:
s_circle:       byte "=CIRCLE("
s_circle_end:
s_cyl:          byte "=CYLINDRICAL_SURFACE("
s_cyl_end:
s_cone:         byte "=CONICAL_SURFACE("
s_cone_end:
s_sph:          byte "=SPHERICAL_SURFACE("
s_sph_end:
s_tor:          byte "=TOROIDAL_SURFACE("
s_tor_end:
s_fob:          byte "=FACE_OUTER_BOUND("
s_fob_end:
s_fbound:       byte "=FACE_BOUND("
s_fbound_end:
s_v_ec:         byte "EDGE_CURVE("
s_v_ec_end:
s_v_dir:        byte "DIRECTION('',("
s_v_dir_end:
s_v_oe:         byte "ORIENTED_EDGE('',*,*,#"
s_v_oe_end:
s_v_ax2:        byte "AXIS2_PLACEMENT_3D("
s_v_ax2_end:

s_solid_pfx:    byte "solid "

s_svg_w1200:    byte "width=\"1200\""
s_svg_w1200_end:
s_svg_h900:     byte "height=\"900\""
s_svg_h900_end:
s_svg_front:    byte ">FRONT<"
s_svg_front_end:
s_svg_right:    byte ">RIGHT<"
s_svg_right_end:
s_svg_top:      byte ">TOP<"
s_svg_top_end:
s_svg_iso:      byte ">ISO<"
s_svg_iso_end:
s_svg_text:     byte "<text"
s_svg_text_end:
s_svg_line:     byte "<line"
s_svg_line_end:
s_svg_wt:       byte "WATERTIGHT"
s_svg_wt_end:

s_3mf_o1:       byte "<object id=\"1\""
s_3mf_o1_end:
s_3mf_o2:       byte "<object id=\"2\""
s_3mf_o2_end:
s_3mf_i2:       byte "<item objectid=\"2\""
s_3mf_i2_end:

// Hand-crafted [-1, 1]^3 cube OBJ (vol = 8.0) with quads, v/vt, v//vn, v/vt/vn, negative indices & comments
s_obj_cube:
	byte "# Regigigas OBJ importer test cube (2x2x2 = vol 8.0)\n"
	byte "mtllib cube.mtl\n"
	byte "o cube\n"
	byte "v -1.0 -1.0 -1.0\n"
	byte "v  1.0 -1.0 -1.0\n"
	byte "v  1.0  1.0 -1.0\n"
	byte "v -1.0  1.0 -1.0\n"
	byte "v -1.0 -1.0  1.0\n"
	byte "v  1.0 -1.0  1.0\n"
	byte "v  1.0  1.0  1.0\n"
	byte "v -1.0  1.0  1.0\n"
	byte "vt 0.0 0.0\n"
	byte "vt 1.0 0.0\n"
	byte "vt 1.0 1.0\n"
	byte "vt 0.0 1.0\n"
	byte "vn 0.0 0.0 1.0\n"
	byte "vn 1.0 0.0 0.0\n"
	byte "usemtl steel\n"
	byte "s off\n"
	byte "f 5 6 7 8 # top +Z (plain positive)\n"
	byte "f 2/1 1/2 4/3 3/4 # bottom -Z (v/vt)\n"
	byte "f 6//1 2//1 3//1 7//1 # right +X (v//vn)\n"
	byte "f 1/1/2 5/2/2 8/3/2 4/4/2 # left -X (v/vt/vn)\n"
	byte "f -1 -2 -6 -5 # back +Y (negative indices)\n"
	byte "f -8/-1/-1 -7/-2/-1 -3/-3/-1 -4/-4/-1 # front -Y (negative v/vt/vn)\n"
s_obj_cube_end:

// Hand-crafted [0, 1]^3 unit cube ASCII STL (12 outward CCW triangles, vol = 1.0)
s_ascii_stl:
	byte "solid unit_cube\n"
	byte "  facet normal 0 0 1\n    outer loop\n      vertex 0 0 1\n      vertex 1 0 1\n      vertex 1 1 1\n    endloop\n  endfacet\n"
	byte "  facet normal 0 0 1\n    outer loop\n      vertex 0 0 1\n      vertex 1 1 1\n      vertex 0 1 1\n    endloop\n  endfacet\n"
	byte "  facet normal 0 0 -1\n    outer loop\n      vertex 1 0 0\n      vertex 0 0 0\n      vertex 0 1 0\n    endloop\n  endfacet\n"
	byte "  facet normal 0 0 -1\n    outer loop\n      vertex 1 0 0\n      vertex 0 1 0\n      vertex 1 1 0\n    endloop\n  endfacet\n"
	byte "  facet normal 1 0 0\n    outer loop\n      vertex 1 0 1\n      vertex 1 0 0\n      vertex 1 1 0\n    endloop\n  endfacet\n"
	byte "  facet normal 1 0 0\n    outer loop\n      vertex 1 0 1\n      vertex 1 1 0\n      vertex 1 1 1\n    endloop\n  endfacet\n"
	byte "  facet normal -1 0 0\n    outer loop\n      vertex 0 0 0\n      vertex 0 0 1\n      vertex 0 1 1\n    endloop\n  endfacet\n"
	byte "  facet normal -1 0 0\n    outer loop\n      vertex 0 0 0\n      vertex 0 1 1\n      vertex 0 1 0\n    endloop\n  endfacet\n"
	byte "  facet normal 0 1 0\n    outer loop\n      vertex 0 1 1\n      vertex 1 1 1\n      vertex 1 1 0\n    endloop\n  endfacet\n"
	byte "  facet normal 0 1 0\n    outer loop\n      vertex 0 1 1\n      vertex 1 1 0\n      vertex 0 1 0\n    endloop\n  endfacet\n"
	byte "  facet normal 0 -1 0\n    outer loop\n      vertex 0 0 0\n      vertex 1 0 0\n      vertex 1 0 1\n    endloop\n  endfacet\n"
	byte "  facet normal 0 -1 0\n    outer loop\n      vertex 0 0 0\n      vertex 1 0 1\n      vertex 0 0 1\n    endloop\n  endfacet\n"
	byte "endsolid unit_cube\n"
s_ascii_stl_end:

emit def.rodata
emit exp.rodata
emit step.rodata
emit extio.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_m0:     reserve abi0.EditMesh, align=8
g_m1:     reserve abi0.EditMesh, align=8
g_m2:     reserve abi0.EditMesh, align=8
g_arr:    reserve u64[4], align=8
g_io_buf: reserve u8[65536], align=16
mem_end:
end
