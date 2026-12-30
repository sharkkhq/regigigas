// tests/test_project.asm — Dual-Arch Verification of Transactional Bidirectional Projection Editing Engine
// Proves & executes project_hash, project_open (JSON & script lens, whole-scene & single-part),
// project_apply (matching CAS hash, stale hash conflict rejection, syntax-error tx rollback,
// missing-target creation + concurrent creation conflict, and near-miss warning surfacing)
// on BOTH sysv_x64 and aapcs64.

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/mem_simd.hydro" as smem
import "std/bifrost/drivers/cpu_pixel.hydro" as spix
import "std/str.hydro" as strings
import "std/algo.hydro" as algo
import "std/atomic.asm" as atom
import "std/alloc/slab.asm" as slab
import "std/ds/seqlock.hydro" as seqlock
import "std/ds/bytebuf.asm" as bb
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/os/fs.asm" as os_fs
import "std/math/f16.hydro" as f16
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/fmt.hydro" as fmt
import "std/fmt_float.hydro" as ff
import "std/parse.hydro" as prs
import "std/json.hydro" as js
import "std/compress/deflate.hydro" as def
import "std/image/png.hydro" as png
import "std/crypto/blake3.hydro" as blake3
import "std/hash/crc32c.hydro" as crc32c
import "l2_core/f64_ops.asm" as fm
import "l2_core/store.asm" as store
import "l2_core/eval_graph.asm" as eg
import "l2_core/edit_mesh.asm" as em
import "std/math/noise.hydro" as noise
import "l2_core/modeling_ops.hydro" as cad_ops
import "l2_core/csg_fast.hydro" as csg_fast
import "l2_core/csg.asm" as csg
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "l3_domain/sdf/mesh_sdf.asm" as msdf
import "l3_domain/sdf/to_mesh.asm" as tm
import "l3_domain/remesh.asm" as rm
import "l3_domain/sculpt/sculpt.asm" as sc
import "l3_domain/uv/uv.asm" as uv
import "l3_domain/rig/armature.asm" as rig
import "l3_domain/rig/constraints.asm" as con
import "l3_domain/anim/animation.asm" as anim
import "l3_domain/physics/rigid_sdf.asm" as phys
import "l3_domain/physics/soft_cloth.asm" as cloth
import "l3_domain/physics/fluid_vol.asm" as fvol
import "l3_domain/drawing/drawing.asm" as drw
import "l3_domain/sequencer/sequencer.asm" as seq
import "l3_domain/graph.asm" as ng
import "l4_render/core/render_core.asm" as rc
import "l4_render/compositor/compositor.asm" as comp
import "l6_io/io_util.asm" as iou
import "l6_io/import_glb.asm" as iglb
import "l6_io/import_mesh.asm" as imesh
import "l6_io/anim_glb.asm" as aglb
import "l3_domain/modifiers.asm" as mods
import "std/scene/model.hydro" as model_core
import "std/scene/model_mat.hydro" as model_mat
import "std/scene/model_text.hydro" as model_text
import "l6_io/codec_model.hydro" as cmod
import "l5_lang/eval.asm" as ev
import "l7_runtime/project.hydro" as proj

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 12288
	stack_net 0
end

contract _has_substr
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// _has_substr(arg0=*ByteBuf, arg1=needle_ptr, arg2=needle_len) -> ret0=1 if found else 0
align 4
_has_substr:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, align 16
			a3 = a2
			a2 = a1
			a1 = mem64[a0 + bb.ByteBuf.len]
			a0 = mem64[a0 + bb.ByteBuf.data]
			invoke strings.find_substr
			r0 = r1
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(open_d: u8[48], apply_d: u8[80], h_scene0: u8[64], h_check: u8[64], h_mug0: u8[64], h_mug0_s: u8[64], h_mug1: u8[64], h_miss: u8[64], h_hdl1: u8[64], rev_p: u64, errc: i64, unit_base: u64, var_base: u64), align 16
			let st @ abi.s0, sess @ abi.s1, outb @ abi.s2, dp @ abi.s3
			addr @st, g_store
			addr @sess, g_sess
			addr @outb, g_out_bb
			t0 = 0
			mem64[stack + frame.errc] = t0

			// 0. Init Store, EvalSession, and ByteBuf
			a0 = st
			movi @a1, 4096
			invoke store.init
			if r0 ~= 0 then
				t0 = 1
				mem64[stack + frame.errc] = t0
			end

			a0 = sess
			a1 = st
			movi @a2, 4096
			invoke ev.session_init
			if r0 ~= 0 then
				t0 = 2
				mem64[stack + frame.errc] = t0
			end

			a0 = outb
			addr @a1, g_out_buf
			movi @a2, 16384
			invoke bb.init

			// ---- Setup: Commit initial 2-part scene (Base + Mug with 1mm near-miss gap) ----
			// Base: box(100, 100, 10) -> z in [-5, +5] mm
			// Mug:  cyl(r:40, h:80) | move((0, 0, 46)) -> z in [+6, +86] mm -> gap = 1mm < 2.77mm threshold!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				addr_stack @dp, frame.apply_d
				a0 = dp
				a1 = proj.ProjectApplyDesc.SIZE
				invoke mem.zero
				mem64[dp + proj.ProjectApplyDesc.store] = st
				mem64[dp + proj.ProjectApplyDesc.sess] = sess
				addr @t0, s_star
				mem64[dp + proj.ProjectApplyDesc.target_ptr] = t0
				t0 = 1
				mem64[dp + proj.ProjectApplyDesc.target_len] = t0
				addr @t0, s_init_scene
				addr @t1, s_init_scene_end
				t1 -= t0
				mem64[dp + proj.ProjectApplyDesc.patch_ptr] = t0
				mem64[dp + proj.ProjectApplyDesc.patch_len] = t1
				mem64[dp + proj.ProjectApplyDesc.out_bb] = outb
				a0 = dp
				invoke proj.project_apply
				if r0 ~= 0 then
					t0 = 10
					mem64[stack + frame.errc] = t0
				end
			end

			// ---- Test 1: project_open on whole scene ("*"), JSON format (0) ----
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = st
				invoke store.head_acquire
				mem64[stack + frame.rev_p] = r0

				a0 = outb
				invoke bb.reset
				addr_stack @dp, frame.open_d
				a0 = dp
				a1 = proj.ProjectOpenDesc.SIZE
				invoke mem.zero
				t0 = mem64[stack + frame.rev_p]
				mem64[dp + proj.ProjectOpenDesc.rev] = t0
				addr @t0, s_star
				mem64[dp + proj.ProjectOpenDesc.target_ptr] = t0
				t0 = 1
				mem64[dp + proj.ProjectOpenDesc.target_len] = t0
				t0 = 0
				mem32[dp + proj.ProjectOpenDesc.format] = t0:32
				mem64[dp + proj.ProjectOpenDesc.out_bb] = outb
				addr_stack @t0, frame.h_scene0
				mem64[dp + proj.ProjectOpenDesc.out_hash64] = t0
				a0 = dp
				invoke proj.project_open
				if r0 ~= 0 then
					t0 = 11
					mem64[stack + frame.errc] = t0
				end

				// Verify JSON contains target "*", Base, Mug, watertight:true, near_miss warning, and h_scene0
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr @a1, s_j_target_star
					addr @a2, s_j_target_star_end
					a2 -= a1
					invoke _has_substr
					if r0 == 0 then
						t0 = 12
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr @a1, s_j_part_base
					addr @a2, s_j_part_base_end
					a2 -= a1
					invoke _has_substr
					if r0 == 0 then
						t0 = 13
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr @a1, s_j_part_mug
					addr @a2, s_j_part_mug_end
					a2 -= a1
					invoke _has_substr
					if r0 == 0 then
						t0 = 14
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr @a1, s_j_wt_true
					addr @a2, s_j_wt_true_end
					a2 -= a1
					invoke _has_substr
					if r0 == 0 then
						t0 = 15
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr @a1, s_j_near_miss
					addr @a2, s_j_near_miss_end
					a2 -= a1
					invoke _has_substr
					if r0 == 0 then
						t0 = 16
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr_stack @a1, frame.h_scene0
					a2 = 64
					invoke _has_substr
					if r0 == 0 then
						t0 = 17
						mem64[stack + frame.errc] = t0
					end
				end

				// Verify direct project_hash call matches h_scene0 deterministically
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = mem64[stack + frame.rev_p]
					addr @a1, s_star
					a2 = 1
					addr_stack @a3, frame.h_check
					invoke proj.project_hash
					if r0 ~= 0 then
						t0 = 18
						mem64[stack + frame.errc] = t0
					else
						addr_stack @a0, frame.h_scene0
						addr_stack @a1, frame.h_check
						a2 = 64
						invoke mem.eq
						if r0 == 0 then
							t0 = 19
							mem64[stack + frame.errc] = t0
						end
					end
				end

				// ---- Test 2: project_open on single part ("Mug"), JSON format (0) ----
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					invoke bb.reset
					addr_stack @dp, frame.open_d
					a0 = dp
					a1 = proj.ProjectOpenDesc.SIZE
					invoke mem.zero
					t0 = mem64[stack + frame.rev_p]
					mem64[dp + proj.ProjectOpenDesc.rev] = t0
					addr @t0, s_mug
					mem64[dp + proj.ProjectOpenDesc.target_ptr] = t0
					t0 = 3
					mem64[dp + proj.ProjectOpenDesc.target_len] = t0
					t0 = 0
					mem32[dp + proj.ProjectOpenDesc.format] = t0:32
					mem64[dp + proj.ProjectOpenDesc.out_bb] = outb
					addr_stack @t0, frame.h_mug0
					mem64[dp + proj.ProjectOpenDesc.out_hash64] = t0
					a0 = dp
					invoke proj.project_open
					if r0 ~= 0 then
						t0 = 20
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					// Must include Mug part, must NOT include Base in parts, must still surface near_miss warning!
					a0 = outb
					addr @a1, s_j_part_mug
					addr @a2, s_j_part_mug_end
					a2 -= a1
					invoke _has_substr
					if r0 == 0 then
						t0 = 21
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr @a1, s_j_part_base
					addr @a2, s_j_part_base_end
					a2 -= a1
					invoke _has_substr
					if r0 ~= 0 then
						t0 = 22
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr @a1, s_j_near_miss
					addr @a2, s_j_near_miss_end
					a2 -= a1
					invoke _has_substr
					if r0 == 0 then
						t0 = 23
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					// Focused Mug hash must differ from whole-scene hash
					addr_stack @a0, frame.h_mug0
					addr_stack @a1, frame.h_scene0
					a2 = 64
					invoke mem.eq
					if r0 ~= 0 then
						t0 = 24
						mem64[stack + frame.errc] = t0
					end
				end

				// ---- Test 3: project_open on single part ("Mug"), Script lens format (1) ----
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					invoke bb.reset
					addr_stack @dp, frame.open_d
					a0 = dp
					a1 = proj.ProjectOpenDesc.SIZE
					invoke mem.zero
					t0 = mem64[stack + frame.rev_p]
					mem64[dp + proj.ProjectOpenDesc.rev] = t0
					addr @t0, s_mug
					mem64[dp + proj.ProjectOpenDesc.target_ptr] = t0
					t0 = 3
					mem64[dp + proj.ProjectOpenDesc.target_len] = t0
					t0 = 1
					mem32[dp + proj.ProjectOpenDesc.format] = t0:32
					mem64[dp + proj.ProjectOpenDesc.out_bb] = outb
					addr_stack @t0, frame.h_mug0_s
					mem64[dp + proj.ProjectOpenDesc.out_hash64] = t0
					a0 = dp
					invoke proj.project_open
					if r0 ~= 0 then
						t0 = 30
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					// Format-independent hash must match h_mug0
					addr_stack @a0, frame.h_mug0
					addr_stack @a1, frame.h_mug0_s
					a2 = 64
					invoke mem.eq
					if r0 == 0 then
						t0 = 31
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr @a1, s_s_hdr_mug
					addr @a2, s_s_hdr_mug_end
					a2 -= a1
					invoke _has_substr
					if r0 == 0 then
						t0 = 32
						mem64[stack + frame.errc] = t0
					end
				end
				t0 = mem64[stack + frame.errc]
				if t0 == 0 then
					a0 = outb
					addr @a1, s_s_near_miss
					addr @a2, s_s_near_miss_end
					a2 -= a1
					invoke _has_substr
					if r0 == 0 then
						t0 = 33
						mem64[stack + frame.errc] = t0
					end
				end

				// Release pinned head rev r1 before applying mutations
				a0 = st
				a1 = mem64[stack + frame.rev_p]
				invoke store.revision_release
			end

			// ---- Test 4: project_apply with matching hash (h_mug0) -> commits atomically -> r2 + new distinct hash ----
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				addr_stack @dp, frame.apply_d
				a0 = dp
				a1 = proj.ProjectApplyDesc.SIZE
				invoke mem.zero
				mem64[dp + proj.ProjectApplyDesc.store] = st
				mem64[dp + proj.ProjectApplyDesc.sess] = sess
				addr @t0, s_mug
				mem64[dp + proj.ProjectApplyDesc.target_ptr] = t0
				t0 = 3
				mem64[dp + proj.ProjectApplyDesc.target_len] = t0
				addr_stack @t0, frame.h_mug0
				mem64[dp + proj.ProjectApplyDesc.expected_hash] = t0
				t0 = 64
				mem64[dp + proj.ProjectApplyDesc.expected_hash_len] = t0
				addr @t0, s_patch_mug
				addr @t1, s_patch_mug_end
				t1 -= t0
				mem64[dp + proj.ProjectApplyDesc.patch_ptr] = t0
				mem64[dp + proj.ProjectApplyDesc.patch_len] = t1
				mem64[dp + proj.ProjectApplyDesc.out_bb] = outb
				addr_stack @t0, frame.h_mug1
				mem64[dp + proj.ProjectApplyDesc.out_new_hash64] = t0
				a0 = dp
				invoke proj.project_apply
				if r0 ~= 0 then
					t0 = 40
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				// New hash must differ from old hash
				addr_stack @a0, frame.h_mug0
				addr_stack @a1, frame.h_mug1
				a2 = 64
				invoke mem.eq
				if r0 ~= 0 then
					t0 = 41
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				// Head revision must now be r2
				a0 = st
				invoke store.head_acquire
				mem64[stack + frame.rev_p] = r0
				t0 = mem64[r0 + abi0.Revision.revision_id]
				if t0 ~= 2 then
					t1 = 42
					mem64[stack + frame.errc] = t1
				end
				a0 = st
				a1 = mem64[stack + frame.rev_p]
				invoke store.revision_release
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				// Post-commit out_bb must contain committed r2 header + near-miss warning!
				a0 = outb
				addr @a1, s_committed_r2
				addr @a2, s_committed_r2_end
				a2 -= a1
				invoke _has_substr
				if r0 == 0 then
					t0 = 43
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				addr @a1, s_obs_near_miss
				addr @a2, s_obs_near_miss_end
				a2 -= a1
				invoke _has_substr
				if r0 == 0 then
					t0 = 44
					mem64[stack + frame.errc] = t0
				end
			end

			// ---- Test 5: project_apply with stale old hash (h_mug0) -> REGI_ERR_CONFLICT (-5), rev untouched ----
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				addr_stack @dp, frame.apply_d
				a0 = dp
				a1 = proj.ProjectApplyDesc.SIZE
				invoke mem.zero
				mem64[dp + proj.ProjectApplyDesc.store] = st
				mem64[dp + proj.ProjectApplyDesc.sess] = sess
				addr @t0, s_mug
				mem64[dp + proj.ProjectApplyDesc.target_ptr] = t0
				t0 = 3
				mem64[dp + proj.ProjectApplyDesc.target_len] = t0
				addr_stack @t0, frame.h_mug0
				mem64[dp + proj.ProjectApplyDesc.expected_hash] = t0
				t0 = 64
				mem64[dp + proj.ProjectApplyDesc.expected_hash_len] = t0
				addr @t0, s_patch_mug
				addr @t1, s_patch_mug_end
				t1 -= t0
				mem64[dp + proj.ProjectApplyDesc.patch_ptr] = t0
				mem64[dp + proj.ProjectApplyDesc.patch_len] = t1
				mem64[dp + proj.ProjectApplyDesc.out_bb] = outb
				a0 = dp
				invoke proj.project_apply
				movi @t1, abi0.REGI_ERR_CONFLICT
				if r0 ~= t1 then
					t0 = 50
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				addr @a1, s_conflict_pre
				addr @a2, s_conflict_pre_end
				a2 -= a1
				invoke _has_substr
				if r0 == 0 then
					t0 = 51
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = st
				invoke store.head_acquire
				mem64[stack + frame.rev_p] = r0
				t0 = mem64[r0 + abi0.Revision.revision_id]
				if t0 ~= 2 then
					t1 = 52
					mem64[stack + frame.errc] = t1
				end
				a0 = st
				a1 = mem64[stack + frame.rev_p]
				invoke store.revision_release
			end

			// ---- Test 6: project_apply with invalid syntax patch -> StoreTx rolled back cleanly, rev still r2 ----
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				addr_stack @dp, frame.apply_d
				a0 = dp
				a1 = proj.ProjectApplyDesc.SIZE
				invoke mem.zero
				mem64[dp + proj.ProjectApplyDesc.store] = st
				mem64[dp + proj.ProjectApplyDesc.sess] = sess
				addr @t0, s_mug
				mem64[dp + proj.ProjectApplyDesc.target_ptr] = t0
				t0 = 3
				mem64[dp + proj.ProjectApplyDesc.target_len] = t0
				addr_stack @t0, frame.h_mug1
				mem64[dp + proj.ProjectApplyDesc.expected_hash] = t0
				t0 = 64
				mem64[dp + proj.ProjectApplyDesc.expected_hash_len] = t0
				addr @t0, s_patch_bad
				addr @t1, s_patch_bad_end
				t1 -= t0
				mem64[dp + proj.ProjectApplyDesc.patch_ptr] = t0
				mem64[dp + proj.ProjectApplyDesc.patch_len] = t1
				mem64[dp + proj.ProjectApplyDesc.out_bb] = outb
				a0 = dp
				invoke proj.project_apply
				if r0 == 0 then
					t0 = 60
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = st
				invoke store.head_acquire
				mem64[stack + frame.rev_p] = r0
				t0 = mem64[r0 + abi0.Revision.revision_id]
				if t0 ~= 2 then
					t1 = 61
					mem64[stack + frame.errc] = t1
				end
				// Verify Mug hash is still identical to h_mug1
				a0 := r0
				addr @a1, s_mug
				a2 = 3
				addr_stack @a3, frame.h_check
				invoke proj.project_hash
				addr_stack @a0, frame.h_mug1
				addr_stack @a1, frame.h_check
				a2 = 64
				invoke mem.eq
				if r0 == 0 then
					t1 = 62
					mem64[stack + frame.errc] = t1
				end
				a0 = st
				a1 = mem64[stack + frame.rev_p]
				invoke store.revision_release
			end

			// ---- Test 6b: failing/conflicting project_apply mutating let/units rolls back EvalSession cleanly ----
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[sess + ev.EvalSession.unit_scale]
				mem64[stack + frame.unit_base] = t0
				t0 = mem32[sess + ev.EvalSession.var_count]
				mem64[stack + frame.var_base] = t0
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				addr_stack @dp, frame.apply_d
				a0 = dp
				a1 = proj.ProjectApplyDesc.SIZE
				invoke mem.zero
				mem64[dp + proj.ProjectApplyDesc.store] = st
				mem64[dp + proj.ProjectApplyDesc.sess] = sess
				addr @t0, s_mug
				mem64[dp + proj.ProjectApplyDesc.target_ptr] = t0
				t0 = 3
				mem64[dp + proj.ProjectApplyDesc.target_len] = t0
				addr_stack @t0, frame.h_mug1
				mem64[dp + proj.ProjectApplyDesc.expected_hash] = t0
				t0 = 64
				mem64[dp + proj.ProjectApplyDesc.expected_hash_len] = t0
				addr @t0, s_patch_mut_fail
				addr @t1, s_patch_mut_fail_end
				t1 -= t0
				mem64[dp + proj.ProjectApplyDesc.patch_ptr] = t0
				mem64[dp + proj.ProjectApplyDesc.patch_len] = t1
				mem64[dp + proj.ProjectApplyDesc.out_bb] = outb
				a0 = dp
				invoke proj.project_apply
				if r0 == 0 then
					t0 = 63
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[sess + ev.EvalSession.unit_scale]
				t1 = mem64[stack + frame.unit_base]
				if t0 ~= t1 then
					t0 = 64
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem32[sess + ev.EvalSession.var_count]
				t1 = mem64[stack + frame.var_base]
				if t0 ~= t1 then
					t0 = 65
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem32[sess + ev.EvalSession.snap_valid]
				if t0 ~= 0 then
					t0 = 66
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				// Conflicting (stale-hash) apply that would mutate units/let must not touch EvalSession
				a0 = outb
				invoke bb.reset
				addr_stack @dp, frame.apply_d
				a0 = dp
				a1 = proj.ProjectApplyDesc.SIZE
				invoke mem.zero
				mem64[dp + proj.ProjectApplyDesc.store] = st
				mem64[dp + proj.ProjectApplyDesc.sess] = sess
				addr @t0, s_mug
				mem64[dp + proj.ProjectApplyDesc.target_ptr] = t0
				t0 = 3
				mem64[dp + proj.ProjectApplyDesc.target_len] = t0
				addr_stack @t0, frame.h_mug0
				mem64[dp + proj.ProjectApplyDesc.expected_hash] = t0
				t0 = 64
				mem64[dp + proj.ProjectApplyDesc.expected_hash_len] = t0
				addr @t0, s_patch_mut_conflict
				addr @t1, s_patch_mut_conflict_end
				t1 -= t0
				mem64[dp + proj.ProjectApplyDesc.patch_ptr] = t0
				mem64[dp + proj.ProjectApplyDesc.patch_len] = t1
				mem64[dp + proj.ProjectApplyDesc.out_bb] = outb
				a0 = dp
				invoke proj.project_apply
				movi @t1, abi0.REGI_ERR_CONFLICT
				if r0 ~= t1 then
					t0 = 67
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[sess + ev.EvalSession.unit_scale]
				t1 = mem64[stack + frame.unit_base]
				if t0 ~= t1 then
					t0 = 68
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem32[sess + ev.EvalSession.var_count]
				t1 = mem64[stack + frame.var_base]
				if t0 ~= t1 then
					t0 = 69
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem32[sess + ev.EvalSession.snap_valid]
				if t0 ~= 0 then
					t0 = 70
					mem64[stack + frame.errc] = t0
				end
			end

			// ---- Test 7: Missing target hash -> create new part "Handle" -> concurrent-creation conflict detection ----
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = st
				invoke store.head_acquire
				mem64[stack + frame.rev_p] = r0
				a0 := r0
				addr @a1, s_handle
				a2 = 6
				addr_stack @a3, frame.h_miss
				invoke proj.project_hash
				if r0 ~= 0 then
					t0 = 70
					mem64[stack + frame.errc] = t0
				end
				a0 = st
				a1 = mem64[stack + frame.rev_p]
				invoke store.revision_release
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outb
				invoke bb.reset
				addr_stack @dp, frame.apply_d
				a0 = dp
				a1 = proj.ProjectApplyDesc.SIZE
				invoke mem.zero
				mem64[dp + proj.ProjectApplyDesc.store] = st
				mem64[dp + proj.ProjectApplyDesc.sess] = sess
				addr @t0, s_handle
				mem64[dp + proj.ProjectApplyDesc.target_ptr] = t0
				t0 = 6
				mem64[dp + proj.ProjectApplyDesc.target_len] = t0
				addr_stack @t0, frame.h_miss
				mem64[dp + proj.ProjectApplyDesc.expected_hash] = t0
				t0 = 64
				mem64[dp + proj.ProjectApplyDesc.expected_hash_len] = t0
				addr @t0, s_patch_handle
				addr @t1, s_patch_handle_end
				t1 -= t0
				mem64[dp + proj.ProjectApplyDesc.patch_ptr] = t0
				mem64[dp + proj.ProjectApplyDesc.patch_len] = t1
				mem64[dp + proj.ProjectApplyDesc.out_bb] = outb
				addr_stack @t0, frame.h_hdl1
				mem64[dp + proj.ProjectApplyDesc.out_new_hash64] = t0
				a0 = dp
				invoke proj.project_apply
				if r0 ~= 0 then
					t0 = 71
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				// Re-applying with h_miss must fail with REGI_ERR_CONFLICT (-5)
				a0 = outb
				invoke bb.reset
				addr_stack @dp, frame.apply_d
				a0 = dp
				invoke proj.project_apply
				movi @t1, abi0.REGI_ERR_CONFLICT
				if r0 ~= t1 then
					t0 = 72
					mem64[stack + frame.errc] = t0
				end
			end

			a0 = sess
			invoke ev.session_destroy
			a0 = st
			invoke store.destroy
			r0 = mem64[stack + frame.errc]
			if r0 == 0 then
				a0 = 1
				addr @a1, s_pass
				addr @a2, s_pass_end
				a2 -= a1
				invoke linux.write
				r0 = 0
			end
		end
		ret
	end

emit mem.text
emit smem.text
emit spix.text
emit strings.text
emit algo.text
emit atom.text
emit linux.text
emit vm.text
emit os_fs.text
emit slab.text
emit slab.linux
emit seqlock.text
emit bb.text
emit bb.text_fmt
emit bb.vm
emit f16.text
emit fb.text
emit m3d.text
emit fmt.text
emit ff.text
emit prs.text
emit prs.text_fp
emit js.text
emit js.text_fp
emit def.text
emit png.text
emit blake3.text
emit crc32c.text
emit fm.text
emit store.text
emit eg.text
emit em.text
emit noise.text
emit cad_ops.text
emit csg_fast.text
emit csg.text
emit bt.text
emit tv.text
emit sdf.text
emit msdf.text
emit tm.text
emit rm.text
emit sc.text
emit uv.text
emit rig.text
emit con.text
emit anim.text
emit phys.text
emit cloth.text
emit fvol.text
emit drw.text
emit seq.text
emit ng.text
emit rc.text
emit comp.text
emit iou.text_f64
emit iou.text_fs
emit iou.text_glb
emit iglb.text
emit imesh.text
emit aglb.text
emit mods.text
emit ev.text
emit model_core.text
emit model_mat.text
emit model_text.text
emit cmod.text
emit proj.text

align 0x1000
rx_end:

ro_start:
s_star:          byte "*"
s_mug:           byte "Mug"
s_handle:        byte "Handle"

s_init_scene:
	byte "units mm; Base = box(100, 100, 10) | mat(clay); Mug = cyl(r:40, h:80) | move((0, 0, 46)) | mat(terracotta)"
s_init_scene_end:

s_patch_mug:
	byte "units mm; Mug = cyl(r:40, h:90) | move((0, 0, 51)) | mat(brass)"
s_patch_mug_end:

s_patch_bad:
	byte "units mm; Mug = box(10, 10, 10) | move("
s_patch_bad_end:

s_patch_handle:
	byte "units mm; Handle = box(20, 20, 20) | move((60, 0, 20)) | mat(steel)"
s_patch_handle_end:

s_patch_mut_fail:
	byte "units cm; let leaked = 42; Mug = box(10, 10, 10) | move("
s_patch_mut_fail_end:

s_patch_mut_conflict:
	byte "units cm; let leaked2 = 77; Mug = box(5, 5, 5)"
s_patch_mut_conflict_end:

s_j_target_star: byte "\"target\":\"*\""
s_j_target_star_end:
s_j_part_base:   byte "\"name\":\"Base\""
s_j_part_base_end:
s_j_part_mug:    byte "\"name\":\"Mug\""
s_j_part_mug_end:
s_j_wt_true:     byte "\"watertight\":true"
s_j_wt_true_end:
s_j_near_miss:   byte "\"kind\":\"near_miss\""
s_j_near_miss_end:

s_s_hdr_mug:     byte "# project target=Mug rev=r1 hash="
s_s_hdr_mug_end:
s_s_near_miss:   byte "# warning: near-miss Base <-> Mug:"
s_s_near_miss_end:

s_committed_r2:  byte "committed rev=r2 hash="
s_committed_r2_end:
s_obs_near_miss: byte "warning: near-miss"
s_obs_near_miss_end:
s_conflict_pre:  byte "conflict: stale projection hash"
s_conflict_pre_end:

s_pass:
	byte "PASS: test_project (project_hash + project_open JSON/script whole-scene/single-part + project_apply atomic CAS commit + stale hash REGI_ERR_CONFLICT + invalid syntax rollback + missing-target creation/conflict + near-miss warnings)\n"
s_pass_end:

emit spix.rodata
emit crc32c.rodata
emit def.rodata
emit con.rodata
emit fvol.rodata
emit seq.rodata
emit ev.rodata
emit model_text.rodata
emit cmod.rodata
emit iou.rodata
emit iglb.rodata
emit aglb.rodata
emit proj.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_store:   reserve store.Store, align=64
g_sess:    reserve ev.EvalSession, align=8
g_out_bb:  reserve bb.ByteBuf, align=8
g_out_buf: reserve u8[16384], align=16
mem_end:
end
