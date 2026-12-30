// tests/test_bind_chai.asm — Dual-Arch Verification of Chai (Python 3.12) Host Binding for Regigigas
// Embeds Chai Python 3.12 runtime + Regigigas Store/EvalSession/Projection engine and executes
// a real Python 3.12 script exercising eval, observe, lint, project_hash, project_open,
// project_apply (atomic CAS + stale hash conflict), and explicit tx_begin/tx_abort/tx_commit
// on BOTH sysv_x64 and aapcs64.

org 0x400000

import "std/elf64_exe.asm" as elf_exe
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
import "std/parse.hydro" as prs
import "std/json.hydro" as js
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
import "chai/lib.asm" as chai
import "l7_runtime/bind_chai.hydro" as bchai

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(errc: i64), align 16
			let st @ abi.s0, sess @ abi.s1, cvm @ abi.s2, ctx @ abi.s3
			addr @st, g_store
			addr @sess, g_sess
			addr @cvm, g_chai_vm
			addr @ctx, g_bind_ctx
			t0 = 0
			mem64[stack + frame.errc] = t0

			// 1. Initialize Regigigas Store & EvalSession
			a0 = st
			movi @a1, 4096
			invoke store.init
			if r0 ~= 0 then
				t0 = 1
				mem64[stack + frame.errc] = t0
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = sess
				a1 = st
				movi @a2, 4096
				invoke ev.session_init
				if r0 ~= 0 then
					t0 = 2
					mem64[stack + frame.errc] = t0
				end
			end

			// 2. Initialize Chai Python 3.12 VM (2 MiB static heap)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = cvm
				addr @a1, g_chai_heap
				movi @a2, 2097152
				invoke chai.chai_init
				if r0 ~= 0 then
					t0 = 3
					mem64[stack + frame.errc] = t0
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = cvm
				addr @a1, g_chai_out
				movi @a2, 4096
				invoke chai.chai_set_output
			end

			// 3. Populate ChaiRegiCtx and bind `regigigas` module into Chai VM
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				mem64[ctx + bchai.ChaiRegiCtx.store] = st
				mem64[ctx + bchai.ChaiRegiCtx.sess] = sess
				addr @t0, g_tx
				mem64[ctx + bchai.ChaiRegiCtx.tx] = t0
				t0 = 0
				mem32[ctx + bchai.ChaiRegiCtx.tx_open] = t0:32
				mem32[ctx + bchai.ChaiRegiCtx._pad] = t0:32
				addr @t0, g_scratch
				mem64[ctx + bchai.ChaiRegiCtx.scratch] = t0
				movi @t0, 256
				mem64[ctx + bchai.ChaiRegiCtx.scratch_cap] = t0

				a0 = cvm
				a1 = ctx
				invoke bchai.chai_bind_regigigas
				if r0 ~= 0 then
					t0 = 4
					mem64[stack + frame.errc] = t0
				end
			end

			// 4. Execute Python 3.12 modeling + projection editing script
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = cvm
				addr @a1, s_py_script
				addr @a2, s_py_script_end
				a2 -= a1
				a3 = 0
				invoke chai.chai_eval
				if r1 ~= 0 then
					t0 = 5
					mem64[stack + frame.errc] = t0
					// Emit formatted Python exception to stderr for diagnostics
					a0 = cvm
					addr @a1, g_chai_err
					movi @a2, 2048
					invoke chai.chai_format_exception
					a2 = r0
					if a2 >u 0 then
						a0 = 2
						addr @a1, g_chai_err
						invoke linux.write
					end
				end
			end

			// 5. Teardown Chai VM, EvalSession, and Store
			a0 = cvm
			invoke chai.chai_destroy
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

emit smem.text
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
emit prs.text
emit prs.text_fp
emit js.text
emit js.text_fp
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
emit bchai.text
emit chai.text
emit spix.text

align 0x1000
rx_end:

ro_start:
	emit spix.rodata
	emit chai.rodata
	emit bchai.rodata
s_py_script:
	byte "import regigigas, json\n"
	byte "out, rc = regigigas.eval(\"units mm; Mug=box(80mm,80mm,100mm); Handle=box(20mm,10mm,60mm)|move((50.5mm,0mm,0mm))\")\n"
	byte "assert rc == 0\n"
	byte "obs = regigigas.observe()\n"
	byte "assert \"warning: near-miss\" in obs\n"
	byte "lnt = regigigas.lint()\n"
	byte "assert len(lnt) > 0\n"
	byte "proj_json, h1 = regigigas.project_open(\"Mug\", 0)\n"
	byte "doc = json.loads(proj_json)\n"
	byte "assert doc[\"target\"] == \"Mug\" and len(h1) == 64\n"
	byte "assert regigigas.project_hash(\"Mug\") == h1\n"
	byte "out2, h2, rc2 = regigigas.project_apply(\"Mug\", \"units mm; Mug=box(80mm,80mm,100mm)|bevel(4mm)\", h1)\n"
	byte "assert rc2 == 0 and h2 != h1 and len(h2) == 64\n"
	byte "out3, h3, rc3 = regigigas.project_apply(\"Mug\", \"units mm; Mug=box(10mm,10mm,10mm)\", h1)\n"
	byte "assert rc3 == -5 and h3 == \"\"\n"
	byte "assert regigigas.project_hash(\"Mug\") == h2\n"
	byte "try:\n"
	byte "    regigigas.eval()\n"
	byte "    assert False\n"
	byte "except TypeError:\n"
	byte "    pass\n"
	byte "try:\n"
	byte "    regigigas.eval(123)\n"
	byte "    assert False\n"
	byte "except TypeError:\n"
	byte "    pass\n"
	byte "try:\n"
	byte "    regigigas.observe(1)\n"
	byte "    assert False\n"
	byte "except TypeError:\n"
	byte "    pass\n"
	byte "try:\n"
	byte "    regigigas.project_hash(123)\n"
	byte "    assert False\n"
	byte "except TypeError:\n"
	byte "    pass\n"
	byte "try:\n"
	byte "    regigigas.project_open(\"Mug\", 2)\n"
	byte "    assert False\n"
	byte "except ValueError:\n"
	byte "    pass\n"
	byte "try:\n"
	byte "    regigigas.project_open(\"Mug\", -1)\n"
	byte "    assert False\n"
	byte "except ValueError:\n"
	byte "    pass\n"
	byte "try:\n"
	byte "    regigigas.project_open(\"Mug\", 4294967296)\n"
	byte "    assert False\n"
	byte "except ValueError:\n"
	byte "    pass\n"
	byte "try:\n"
	byte "    regigigas.project_apply(\"Mug\", \"units mm; Mug=box(10mm,10mm,10mm)\", \"\")\n"
	byte "    assert False\n"
	byte "except ValueError:\n"
	byte "    pass\n"
	byte "assert regigigas.project_hash(\"Mug\") == h2\n"
	byte "_, rc_empty = regigigas.eval(\"\")\n"
	byte "assert rc_empty == 0\n"
	byte "long_s = \"units mm;\\n\" + (\"# padding_padding_padding_padding_padding_padding\\n\" * 64) + \"LongBox=box(5mm,5mm,5mm)\"\n"
	byte "_, rc_long = regigigas.eval(long_s)\n"
	byte "assert rc_long == 0 and \"LongBox\" in regigigas.observe()\n"
	byte "obs_eval, rc_obs = regigigas.eval(\"?observe()\")\n"
	byte "assert rc_obs == 0 and \"Mug\" in obs_eval and \"LongBox\" in obs_eval and len(obs_eval) > 256\n"
	byte "i = 0\n"
	byte "while i < 120:\n"
	byte "    j, hj = regigigas.project_open(\"Mug\", 0)\n"
	byte "    assert len(hj) == 64\n"
	byte "    i += 1\n"
	byte "assert regigigas.tx_commit() != 0\n"
	byte "assert regigigas.tx_abort() != 0\n"
	byte "assert regigigas.tx_begin() == 0\n"
	byte "assert regigigas.tx_begin() != 0\n"
	byte "out4, rc4 = regigigas.eval(\"units mm; let TXONLY = 7mm; def txdouble(x) = x * 2; TempBox=box(TXONLY, TXONLY, TXONLY)\")\n"
	byte "assert rc4 == 0, out4\n"
	byte "assert \"TempBox\" in regigigas.observe()\n"
	byte "staged_json, sh = regigigas.project_open(\"TempBox\", 0)\n"
	byte "assert \"TempBox\" in staged_json and len(sh) == 64\n"
	byte "assert regigigas.project_hash(\"TempBox\") == sh\n"
	byte "o_ap, h_ap, rc_ap = regigigas.project_apply(\"TempBox\", \"units mm; TempBox=box(5mm,5mm,5mm)\", sh)\n"
	byte "assert rc_ap != 0 and h_ap == \"\" and \"TempBox\" in regigigas.observe()\n"
	byte "assert regigigas.project_hash(\"TempBox\") == sh\n"
	byte "txbig, rc_txbig = regigigas.eval(\"?observe()\")\n"
	byte "assert rc_txbig == 0 and \"TempBox\" in txbig and len(txbig) > 256\n"
	byte "assert regigigas.tx_abort() == 0\n"
	byte "assert \"TempBox\" not in regigigas.observe()\n"
	byte "_, rc_badv = regigigas.eval(\"units mm; AfterBad=box(TXONLY, 1mm, 1mm)\")\n"
	byte "assert rc_badv != 0\n"
	byte "_, rc_badf = regigigas.eval(\"units mm; AfterBad=box(txdouble(3mm), 1mm, 1mm)\")\n"
	byte "assert rc_badf != 0\n"
	byte "_, rc_after = regigigas.eval(\"units mm; AfterBox=box(4mm,4mm,4mm)\")\n"
	byte "assert rc_after == 0 and \"AfterBox\" in regigigas.observe()\n"
	byte "assert regigigas.tx_begin() == 0\n"
	byte "_, rc5 = regigigas.eval(\"units mm; let COMMITV = 9mm; Base=box(120mm,120mm,10mm)|move((0mm,0mm,-55mm))\")\n"
	byte "assert rc5 == 0\n"
	byte "assert regigigas.tx_commit() == 0\n"
	byte "assert \"Base\" in regigigas.observe()\n"
	byte "out6, rc6 = regigigas.eval(\"units mm; PostCommit=box(COMMITV, COMMITV, COMMITV)\")\n"
	byte "assert rc6 == 0, out6\n"
	byte "assert \"PostCommit\" in regigigas.observe()\n"
s_py_script_end:

s_pass:
	byte "PASS: test_bind_chai (Chai Python 3.12 + Regigigas eval/observe/lint/project_hash/project_open/project_apply/tx)\n"
s_pass_end:

emit crc32c.rodata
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
g_store:     reserve store.Store, align=64
g_sess:      reserve ev.EvalSession, align=8
g_tx:        reserve store.StoreTx, align=8
g_bind_ctx:  reserve bchai.ChaiRegiCtx, align=8
g_scratch:   reserve u8[65536], align=16
g_chai_vm:   reserve u8[chai.CHAI_VM_SIZE], align=16
g_chai_heap: reserve u8[2097152], align=16
g_chai_out:  reserve u8[4096], align=16
g_chai_err:  reserve u8[2048], align=16
mem_end:
end
