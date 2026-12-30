// tests/test_bind_espresso.asm — Dual-Arch Verification of Regigigas Espresso (ES2025) Host Binding
// Embeds full Espresso ECMAScript runtime + Regigigas Store/EvalSession/Projection engine,
// binds host natives via espresso_bind_regigigas(), and executes a real ES2025 JS script
// exercising modeling, ?observe near-miss, JSON.parse projection open/apply CAS editing,
// stale-hash conflict (-5), and transactional begin/eval/abort rollback + commit.

org 0x400000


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
import "espresso/lib.asm" as espresso
import "l7_runtime/bind_espresso.hydro" as besp


ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 16384
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(errc: u64, status: u64, vm_ok: u64, store_ok: u64, sess_ok: u64), align 16
			let st @ abi.s0, sess @ abi.s1, ctx @ abi.s2, vmp @ abi.s3
			addr @st, g_store
			addr @sess, g_sess
			addr @ctx, g_ctx
			addr @vmp, g_vm
			t0 = 0
			mem64[stack + frame.errc] = t0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.vm_ok] = t0
			mem64[stack + frame.store_ok] = t0
			mem64[stack + frame.sess_ok] = t0

			// 0. Initialize Espresso VM with a real 8 MiB heap
			a0 = vmp
			addr @a1, g_heap
			movi @a2, 8388608
			invoke espresso.espresso_init
			if r0 ~= 0 then
				t0 = 1
				mem64[stack + frame.errc] = t0
			else
				t0 = 1
				mem64[stack + frame.vm_ok] = t0
				a0 = vmp
				addr @a1, g_outbuf
				movi @a2, 4096
				invoke espresso.espresso_set_output
			end

			// 1. Initialize Regigigas Store + EvalSession
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = st
				movi @a1, 4096
				invoke store.init
				if r0 ~= 0 then
					t0 = 2
					mem64[stack + frame.errc] = t0
				else
					t0 = 1
					mem64[stack + frame.store_ok] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = sess
				a1 = st
				movi @a2, 4096
				invoke ev.session_init
				if r0 ~= 0 then
					t0 = 3
					mem64[stack + frame.errc] = t0
				else
					t0 = 1
					mem64[stack + frame.sess_ok] = t0
				end
			end

			// 2. Populate EspressoRegiCtx
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				mem64[ctx + besp.EspressoRegiCtx.store] = st
				mem64[ctx + besp.EspressoRegiCtx.sess] = sess
				addr @t0, g_tx
				mem64[ctx + besp.EspressoRegiCtx.tx] = t0
				t0 = 0
				mem32[ctx + besp.EspressoRegiCtx.tx_open] = t0:32
				mem32[ctx + besp.EspressoRegiCtx._pad] = t0:32
				addr @t0, g_scratch
				mem64[ctx + besp.EspressoRegiCtx.scratch] = t0
				movi @t0, 65536
				mem64[ctx + besp.EspressoRegiCtx.scratch_cap] = t0
			end

			// 3. Bind Regigigas host natives into Espresso globalThis
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = vmp
				a1 = ctx
				invoke besp.espresso_bind_regigigas
				if r0 ~= 0 then
					t0 = 4
					mem64[stack + frame.errc] = t0
				end
			end

			// 4. Evaluate real ES2025 JavaScript script
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = vmp
				addr @a1, s_js
				addr @a2, s_js_end
				a2 -= a1
				movi @a3, 0
				movi @a4, 0
				invoke espresso.espresso_eval
				mem64[stack + frame.status] = r1
				if r1 ~= 0 then
					t0 = 10
					t0 += r1
					mem64[stack + frame.errc] = t0
				else
					movi @t0, 0xFFF9000000000003
					if r0 ~= t0 then
						t0 = 15
						mem64[stack + frame.errc] = t0
					end
				end
			end

			// 5. Phase 2: tiny scratch_cap=16 forces overflow-retry dynamic bb.init_vm growth
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				movi @t0, 16
				mem64[ctx + besp.EspressoRegiCtx.scratch_cap] = t0
				a0 = vmp
				addr @a1, s_js_grow
				addr @a2, s_js_grow_end
				a2 -= a1
				movi @a3, 0
				movi @a4, 0
				invoke espresso.espresso_eval
				mem64[stack + frame.status] = r1
				if r1 ~= 0 then
					t0 = 20
					t0 += r1
					mem64[stack + frame.errc] = t0
				else
					movi @t0, 0xFFF9000000000003
					if r0 ~= t0 then
						t0 = 25
						mem64[stack + frame.errc] = t0
					end
				end
			end

			// 6. Phase 3: null scratch (scratch=0, cap=0) forces pure bb.init_vm + destroy_vm path
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = 0
				mem64[ctx + besp.EspressoRegiCtx.scratch] = t0
				mem64[ctx + besp.EspressoRegiCtx.scratch_cap] = t0
				a0 = vmp
				addr @a1, s_js_grow
				addr @a2, s_js_grow_end
				a2 -= a1
				movi @a3, 0
				movi @a4, 0
				invoke espresso.espresso_eval
				mem64[stack + frame.status] = r1
				if r1 ~= 0 then
					t0 = 30
					t0 += r1
					mem64[stack + frame.errc] = t0
				else
					movi @t0, 0xFFF9000000000003
					if r0 ~= t0 then
						t0 = 35
						mem64[stack + frame.errc] = t0
					end
				end
			end

			// 7. Host-side proof: no tx left open after JS scripts
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem32[ctx + besp.EspressoRegiCtx.tx_open]
				if t0 ~= 0 then
					t0 = 16
					mem64[stack + frame.errc] = t0
				end
			end

			// 8. Print diagnostic exception BEFORE destroying Espresso VM
			t0 = mem64[stack + frame.errc]
			if t0 ~= 0 then
				t0 = mem64[stack + frame.status]
				if t0 == 2 then
					t0 = mem64[stack + frame.vm_ok]
					if t0 ~= 0 then
						a0 = vmp
						addr @a1, g_errbuf
						movi @a2, 512
						invoke espresso.espresso_format_exception
						t0 := r0
						if t0 >u 0 then
							movi @a0, 2
							addr @a1, g_errbuf
							a2 := t0
							invoke linux.write
							movi @a0, 2
							addr @a1, s_nl
							movi @a2, 1
							invoke linux.write
						end
					end
				end
			end

			// 9. Tear down in reverse order
			t0 = mem64[stack + frame.sess_ok]
			if t0 ~= 0 then
				a0 = sess
				invoke ev.session_destroy
			end
			t0 = mem64[stack + frame.store_ok]
			if t0 ~= 0 then
				a0 = st
				invoke store.destroy
			end
			t0 = mem64[stack + frame.vm_ok]
			if t0 ~= 0 then
				a0 = vmp
				invoke espresso.espresso_destroy
			end

			r0 = mem64[stack + frame.errc]
			if r0 == 0 then
				movi @a0, 1
				addr @a1, s_pass
				addr @a2, s_pass_end
				a2 -= a1
				invoke linux.write
				r0 = 0
			else
				movi @a0, 2
				addr @a1, s_fail
				addr @a2, s_fail_end
				a2 -= a1
				invoke linux.write
			end
		end
		ret
	end


emit mem.text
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
emit besp.text
emit espresso.text
emit spix.text

align 0x1000
rx_end:

ro_start:

s_js:

byte "(() => {\n"
byte "  const assert = (c, m) => { if (!c) throw new Error(\"ASSERT: \" + m); };\n"
byte "  const ev0 = JSON.parse(regiEval(\"units mm; Mug=box(80mm,80mm,100mm); Handle=box(20mm,10mm,60mm)|move((50.5mm,0mm,0mm))\"));\n"
byte "  assert(ev0.ok === true && ev0.rc === 0, \"initial regiEval failed: \" + ev0.out);\n"
byte "  const obs = regiObserve();\n"
byte "  assert(typeof obs === \"string\" && obs.includes(\"warning: near-miss\"), \"regiObserve missing near-miss: \" + obs);\n"
byte "  assert(typeof regiLint() === \"string\", \"regiLint must return a string\");\n"
byte "  const p = JSON.parse(regiProjectOpen(\"Mug\", 0));\n"
byte "  assert(p.target === \"Mug\", \"project target mismatch\");\n"
byte "  assert(typeof p.hash === \"string\" && p.hash.length === 64, \"project hash length\");\n"
byte "  assert(p.parts.length === 1 && p.parts[0].name === \"Mug\", \"project parts mismatch\");\n"
byte "  const ph = regiProjectHash(\"Mug\");\n"
byte "  assert(ph === p.hash && ph.length === 64, \"regiProjectHash mismatch\");\n"
byte "  const r1 = JSON.parse(regiProjectApply(\"Mug\", \"units mm; Mug=box(80mm,80mm,100mm)|bevel(4mm)\", p.hash));\n"
byte "  assert(r1.rc === 0, \"apply failed rc=\" + r1.rc + \" out=\" + r1.out);\n"
byte "  assert(typeof r1.hash === \"string\" && r1.hash.length === 64 && r1.hash !== p.hash, \"apply hash mismatch\");\n"
byte "  assert(r1.out.includes(\"committed rev=\") && r1.out.includes(\"warning: near-miss\"), \"apply out mismatch: \" + r1.out);\n"
byte "  const r2 = JSON.parse(regiProjectApply(\"Mug\", \"units mm; Mug=box(10mm,10mm,10mm)\", p.hash));\n"
byte "  assert(r2.rc === -5, \"stale hash conflict rc=\" + r2.rc);\n"
byte "  assert(r2.hash === \"\", \"conflict hash must be empty\");\n"
byte "  assert(r2.out.includes(\"conflict: stale projection hash\"), \"conflict out mismatch\");\n"
byte "  assert(JSON.parse(regiProjectOpen(\"Mug\", 0)).hash === r1.hash, \"conflict mutated head\");\n"
byte "  assert(regiTxBegin() === 0, \"tx begin failed\");\n"
byte "  const evTx = JSON.parse(regiEval(\"units mm; Temp=box(10mm,10mm,10mm)\"));\n"
byte "  assert(evTx.ok === true && evTx.rc === 0, \"tx eval failed: \" + evTx.out);\n"
byte "  const staged = JSON.parse(regiProjectOpen(\"Temp\", 0));\n"
byte "  assert(staged.parts.length === 1 && staged.parts[0].name === \"Temp\", \"Temp not staged in tx\");\n"
byte "  assert(regiTxAbort() === 0, \"tx abort failed\");\n"
byte "  const postAbort = JSON.parse(regiProjectOpen(\"Temp\", 0));\n"
byte "  assert(postAbort.parts.length === 0, \"Temp not rolled back after abort\");\n"
byte "  assert(JSON.parse(regiProjectOpen(\"Mug\", 0)).hash === r1.hash, \"abort changed mug hash\");\n"
byte "  assert(!regiObserve().includes(\"Temp\"), \"Temp leaked into observe after abort\");\n"
byte "  assert(regiTxBegin() === 0, \"tx2 begin failed\");\n"
byte "  const evTx2 = JSON.parse(regiEval(\"units mm; Tag=box(5mm,5mm,5mm)|move((100mm,0mm,0mm))\"));\n"
byte "  assert(evTx2.ok === true && evTx2.rc === 0, \"tx2 eval failed: \" + evTx2.out);\n"
byte "  assert(regiTxCommit() === 0, \"tx2 commit failed\");\n"
byte "  const postCommit = JSON.parse(regiProjectOpen(\"Tag\", 0));\n"
byte "  assert(postCommit.parts.length === 1 && postCommit.parts[0].name === \"Tag\", \"Tag not committed\");\n"
byte "  // Wrong-type & missing argument checks (zero coercion, zero leaked exceptions)\n"
byte "  assert(JSON.parse(regiEval()).rc === -2, \"regiEval() missing arg\");\n"
byte "  assert(JSON.parse(regiEval(123)).rc === -2, \"regiEval(123) wrong type\");\n"
byte "  assert(regiProjectHash() === \"\", \"regiProjectHash() missing arg\");\n"
byte "  assert(regiProjectHash(42) === \"\", \"regiProjectHash(42) wrong type\");\n"
byte "  assert(JSON.parse(regiProjectOpen()).rc === -2, \"regiProjectOpen() missing arg\");\n"
byte "  assert(JSON.parse(regiProjectOpen(42)).rc === -2, \"regiProjectOpen(42) wrong type\");\n"
byte "  assert(JSON.parse(regiProjectOpen(\"Mug\", \"bad\")).rc === -2, \"regiProjectOpen bad fmt str\");\n"
byte "  assert(JSON.parse(regiProjectOpen(\"Mug\", -1)).rc === -2, \"regiProjectOpen neg fmt\");\n"
byte "  assert(JSON.parse(regiProjectOpen(\"Mug\", {})).rc === -2, \"regiProjectOpen obj fmt\");\n"
byte "  assert(JSON.parse(regiProjectOpen(\"Mug\", Symbol(\"x\"))).rc === -2, \"regiProjectOpen sym fmt\");\n"
byte "  assert(JSON.parse(regiProjectOpen(\"Mug\", undefined)).target === \"Mug\", \"regiProjectOpen undef fmt defaults 0\");\n"
byte "  assert(JSON.parse(regiProjectApply()).rc === -2, \"regiProjectApply() missing args\");\n"
byte "  assert(JSON.parse(regiProjectApply(\"Mug\", 1, \"h\")).rc === -2, \"regiProjectApply wrong type\");\n"
byte "  // tx_open state machine edge cases\n"
byte "  assert(regiTxCommit() === -2, \"txCommit without open tx\");\n"
byte "  assert(regiTxAbort() === -2, \"txAbort without open tx\");\n"
byte "  assert(regiTxBegin() === 0, \"tx3 begin\");\n"
byte "  assert(regiTxBegin() === -2, \"double txBegin must fail\");\n"
byte "  assert(JSON.parse(regiProjectApply(\"Mug\", \"units mm; Mug=box(10mm,10mm,10mm)\", r1.hash)).rc === -2, \"projectApply while tx open must fail\");\n"
byte "  const badInTx = JSON.parse(regiEval(\"???invalid_syntax\\x01\\x08\\x0c\\x1f\\\"\\\\\\t\\n\"));\n"
byte "  assert(badInTx.ok === false && badInTx.rc !== 0 && typeof badInTx.out === \"string\", \"JSON escape & error inside tx\");\n"
byte "  assert(regiTxAbort() === 0, \"tx3 abort after failed eval\");\n"
byte "  assert(regiTxAbort() === -2, \"double txAbort must fail\");\n"
byte "  // JSON escaping envelope stress (quotes, backslashes, newlines, tabs, control chars < 0x20)\n"
byte "  const escEv = JSON.parse(regiEval(\"!\\x01\\x02\\x07\\x08\\x09\\x0b\\x0c\\x0d\\x1f\\\"\\\\\"));\n"
byte "  assert(escEv.ok === false && typeof escEv.out === \"string\", \"escEv must parse as valid JSON\");\n"
byte "  return true;\n"
byte "})()"
s_js_end:

s_js_grow:
	byte "(() => {\n"
	byte "  const assert = (c, m) => { if (!c) throw new Error(\"ASSERT: \" + m); };\n"
	byte "  const obs = regiObserve();\n"
	byte "  assert(typeof obs === \"string\" && obs.includes(\"Mug\") && obs.includes(\"warning: near-miss\"), \"grow observe failed\");\n"
	byte "  const p = JSON.parse(regiProjectOpen(\"Mug\", 0));\n"
	byte "  assert(p.target === \"Mug\" && p.hash.length === 64 && p.parts.length === 1, \"grow projectOpen failed\");\n"
	byte "  const ev1 = JSON.parse(regiEval(\"units mm; Pin=box(2mm,2mm,2mm)|move((200mm,0mm,0mm))\"));\n"
	byte "  assert(ev1.ok === true && ev1.rc === 0, \"grow regiEval failed\");\n"
	byte "  const bigObs = JSON.parse(regiEval(\"?observe()\"));\n"
	byte "  assert(bigObs.ok === true && bigObs.rc === 0, \"grow eval observe rc=\" + bigObs.rc);\n"
	byte "  assert(bigObs.out.length > 16 && bigObs.out.includes(\"Mug\") && bigObs.out.includes(\"Pin\"), \"grow eval observe truncated: \" + bigObs.out);\n"
	byte "  const evRetry = JSON.parse(regiEval(\"units mm; Pin2=box(3mm,3mm,3mm)|move((220mm,0mm,0mm)); ?observe()\"));\n"
	byte "  assert(evRetry.ok === true && evRetry.rc === 0, \"grow eval retry rc=\" + evRetry.rc);\n"
	byte "  assert(evRetry.out.includes(\"Pin2\") && evRetry.out.includes(\"Mug\"), \"grow eval retry truncated: \" + evRetry.out);\n"
	byte "  const hcur = regiProjectHash(\"Mug\");\n"
	byte "  const ap = JSON.parse(regiProjectApply(\"Mug\", \"units mm; Mug=box(80mm,80mm,100mm)|bevel(1mm)\", hcur));\n"
	byte "  assert(ap.rc === 0, \"grow apply rc=\" + ap.rc + \" out=\" + ap.out);\n"
	byte "  assert(typeof ap.hash === \"string\" && ap.hash.length === 64, \"grow apply hash truncated\");\n"
	byte "  assert(ap.out.includes(\"committed rev=r\") && ap.out.includes(\"Mug\") && ap.out.includes(\"Handle\"), \"grow apply out truncated: \" + ap.out);\n"
	byte "  assert(JSON.parse(regiProjectOpen(\"Mug\", 0)).hash === ap.hash, \"grow apply hash mismatch\");\n"
	byte "  return true;\n"
	byte "})()"
s_js_grow_end:

s_pass:
	byte "PASS: test_bind_espresso (Espresso ES2025 embedded + Regigigas host binding: modeling, near-miss observe/lint, JSON.parse projectOpen/projectApply CAS bevel + stale -5 conflict, txBegin/eval/txAbort rollback + txCommit)\n"
s_pass_end:

s_fail:
	byte "FAIL: test_bind_espresso\n"
s_fail_end:

s_nl:
	byte "\n"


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
emit besp.rodata
emit espresso.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_vm:      reserve u8[768], align=16
g_heap:    reserve u8[8388608], align=16
g_store:   reserve u8[384], align=64
g_sess:    reserve u8[144], align=8
g_tx:      reserve u8[64], align=8
g_ctx:     reserve u8[48], align=8
g_scratch: reserve u8[65536], align=16
g_outbuf:  reserve u8[4096], align=16
g_errbuf:  reserve u8[512], align=16
mem_end:
end
