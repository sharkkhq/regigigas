// tests/test_bind_kahlua.asm — Dual-Arch End-to-End Verification of the Kahlua (Lua 5.5) Regigigas Host Binding
// Embeds a real Kahlua VM + real Regigigas Store/EvalSession + bind_kahlua host natives and runs a real Lua 5.5
// script exercising regi_eval, regi_observe/regi_lint, regi_project_hash/open/apply CAS conflict, and tx rollback.

org 0x400000

import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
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
import "std/math/math3d_f64.hydro" as m3d
import "std/fmt.hydro" as fmt
import "std/fmt_float.hydro" as ff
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
import "l7_runtime/bind_kahlua.hydro" as bindk
import "kahlua/lib.asm" as klua

HEAP_BYTES = 1048576
OUT_CAP    = 8192

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 16384
	stack_net 0
end

contract _raw_has_substr
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// _raw_has_substr(hay_ptr, hay_len, needle_ptr, needle_len) -> ret0 = 1 if found else 0
align 4
_raw_has_substr:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, align 16
			invoke strings.find_substr
			r0 = r1
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(errc: i64, out_len: u64), align 16
			let st @ abi.s0, sess @ abi.s1, kvm @ abi.s2, outp @ abi.s3
			addr @st, g_store
			addr @sess, g_sess
			addr @kvm, g_kvm
			addr @outp, g_kout
			t0 = 0
			mem64[stack + frame.errc] = t0
			mem64[stack + frame.out_len] = t0

			// 1. Initialize real Regigigas Store & EvalSession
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

			// 2. Initialize real Kahlua Lua 5.5 VM
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = kvm
				addr @a1, g_kheap
				movi @a2, HEAP_BYTES
				invoke klua.kahlua_init
				if r0:32 ~= 0 then
					t0 = 3
					mem64[stack + frame.errc] = t0
				end
			end

			// 3. Configure RegiHostCtx and bind host natives
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				addr @a0, g_ctx
				a1 = bindk.RegiHostCtx.SIZE
				invoke mem.zero

				addr @t0, g_ctx
				mem64[t0 + bindk.RegiHostCtx.store] = st
				mem64[t0 + bindk.RegiHostCtx.sess] = sess
				addr @t1, g_tx
				mem64[t0 + bindk.RegiHostCtx.tx] = t1
				t1 = 0
				mem32[t0 + bindk.RegiHostCtx.tx_open] = t1:32
				addr @t1, g_scratch
				mem64[t0 + bindk.RegiHostCtx.scratch] = t1
				t1 = 256
				mem64[t0 + bindk.RegiHostCtx.scratch_cap] = t1

				a0 = kvm
				addr @a1, g_ctx
				invoke bindk.kahlua_bind_regigigas
				if r0:32 ~= 0 then
					t0 = 4
					mem64[stack + frame.errc] = t0
				end
			end

			// 4. Execute real Lua 5.5 host-binding verification script
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = kvm
				addr @a1, s_lua
				movi @a2, s_lua_end - s_lua
				movi @a3, 8000000
				a4 = outp
				movi @a5, OUT_CAP
				invoke klua.kahlua_eval
				mem64[stack + frame.out_len] = r0
				if r1:32 ~= 0 then
					t0 = 5
					mem64[stack + frame.errc] = t0
				end
			end

			// 5. Verify Lua script reached its BIND_OK marker
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = outp
				a1 = mem64[stack + frame.out_len]
				addr @a2, s_bind_ok
				movi @a3, s_bind_ok_end - s_bind_ok
				invoke _raw_has_substr
				if r0 == 0 then
					t0 = 6
					mem64[stack + frame.errc] = t0
				end
			end

			// 6. Cleanup
			a0 = kvm
			invoke klua.kahlua_destroy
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
			else
				a2 = mem64[stack + frame.out_len]
				if a2 >u 0 then
					a0 = 2
					a1 = outp
					invoke linux.write
				end
				r0 = mem64[stack + frame.errc]
			end
		end
		ret
	end

emit mem.text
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
emit m3d.text
emit fmt.text
emit ff.text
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
emit bindk.text
emit klua.text
emit spix.text

align 0x1000
rx_end:

ro_start:
	emit spix.rodata
s_lua:	byte "local out, st = regi_eval(\"units mm; Mug = cyl(r:40, h:80) | mat(terracotta); Handle = box(20, 20, 80) | move((50.1, 0, 0)) | mat(steel)\")\nassert(st == 0, \"eval1 failed: \" .. tostring(st) .. \": \" .. tostring(out))\nlocal obs = regi_observe()\nassert(string.find(obs, \"warning: near-miss\", 1, true), \"missing near-miss: \" .. obs)\nlocal lint = regi_lint()\nassert(type(lint) == \"string\" and #lint > 0, \"empty lint\")\nlocal view, h1 = regi_project_open(\"Mug\", 0)\nassert(type(view) == \"string\" and string.find(view, \"Mug\", 1, true), \"view missing Mug\")\nassert(type(h1) == \"string\" and #h1 == 64 and string.match(h1, \"^[0-9a-f]+$\"), \"bad h1\")\nlocal sview, sh1 = regi_project_open(\"Mug\", 1)\nassert(type(sview) == \"string\" and #sview > 0 and sh1 == h1, \"script lens mismatch\")\nlocal ph = regi_project_hash(\"Mug\")\nassert(ph == h1, \"project_hash mismatch\")\nlocal out2, h2, st2 = regi_project_apply(\"Mug\", \"units mm; Mug = cyl(r:40, h:90) | mat(brass)\", h1)\nassert(st2 == 0, \"apply1 failed: \" .. tostring(st2) .. \": \" .. tostring(out2))\nassert(type(h2) == \"string\" and #h2 == 64 and h2 ~= h1, \"bad h2\")\nlocal hall = regi_project_hash(\"*\")\nlocal out3, h3, st3 = regi_project_apply(\"Mug\", \"units mm; Mug = box(10, 10, 10)\", h1)\nassert(st3 == -5, \"expected conflict -5, got \" .. tostring(st3) .. \": \" .. tostring(out3))\nassert(h3 == nil, \"expected nil new hash on conflict\")\nlocal view_after, h_after = regi_project_open(\"Mug\", 0)\nassert(h_after == h2, \"stale apply mutated scene\")\nassert(regi_project_hash(\"*\") == hall, \"scene hash changed on conflict\")\n-- Missing/wrong-type argument checks (including 0-arg GC safety paths)\nlocal eo0, es0 = regi_eval()\nassert(es0 == -2 and type(eo0) == \"string\", \"eval 0-arg\")\nlocal eo1, es1 = regi_eval(123)\nassert(es1 == -2 and type(eo1) == \"string\", \"eval wrong-type\")\nassert(string.find(regi_project_hash(), \"error:\", 1, true), \"hash 0-arg\")\nassert(string.find(regi_project_hash(42), \"error:\", 1, true), \"hash wrong-type\")\nlocal po0, ph0 = regi_project_open()\nassert(string.find(po0, \"error:\", 1, true) and ph0 == \"\", \"open 0-arg\")\nlocal po1, ph1 = regi_project_open(\"Mug\", 2)\nassert(string.find(po1, \"error:\", 1, true) and ph1 == \"\", \"open bad fmt int\")\nlocal po2, ph2 = regi_project_open(\"Mug\", \"json\")\nassert(string.find(po2, \"error:\", 1, true) and ph2 == \"\", \"open bad fmt type\")\nlocal pa0, pah0, pas0 = regi_project_apply()\nassert(pas0 == -2 and pah0 == nil, \"apply 0-arg\")\nlocal pa1, pah1, pas1 = regi_project_apply(\"Mug\", \"units mm\", \"\")\nassert(pas1 == -2 and pah1 == nil, \"apply empty hash\")\nlocal pa2, pah2, pas2 = regi_project_apply(1, 2, 3)\nassert(pas2 == -2 and pah2 == nil, \"apply wrong types\")\n-- Transaction state-machine guards\nassert(regi_tx_commit() == -2, \"commit without open tx\")\nassert(regi_tx_abort() == -2, \"abort without open tx\")\nlocal obs_pre = regi_observe()\nlocal tb = regi_tx_begin()\nassert(tb == 0, \"tx_begin failed: \" .. tostring(tb))\nassert(regi_tx_begin() == -2, \"double tx_begin must fail\")\nlocal txo, txst = regi_eval(\"units mm; Mug = box(10, 10, 10) | mat(steel); Extra = box(5, 5, 5)\")\nassert(txst == 0, \"tx eval failed: \" .. tostring(txst) .. \": \" .. tostring(txo))\nlocal pao, pah, past = regi_project_apply(\"Mug\", \"units mm; Mug = box(2, 2, 2)\", h2)\nassert(past == -2 and pah == nil and string.find(pao, \"transaction is open\", 1, true), \"apply while tx open must fail\")\nlocal ta = regi_tx_abort()\nassert(ta == 0, \"tx_abort failed: \" .. tostring(ta))\nassert(regi_observe() == obs_pre, \"abort did not restore scene\")\nlocal _, h_rollback = regi_project_open(\"Mug\", 0)\nassert(h_rollback == h2, \"Mug changed after abort\")\nassert(regi_project_hash(\"*\") == hall, \"scene hash changed after abort\")\nlocal tb2 = regi_tx_begin()\nassert(tb2 == 0, \"tx_begin2 failed: \" .. tostring(tb2))\nlocal txo2, txst2 = regi_eval(\"units mm; Mug = cyl(r:40, h:100) | mat(brass)\")\nassert(txst2 == 0, \"tx eval2 failed: \" .. tostring(txst2) .. \": \" .. tostring(txo2))\nlocal tc = regi_tx_commit()\nassert(tc == 0, \"tx_commit failed: \" .. tostring(tc))\nlocal _, h_commit = regi_project_open(\"Mug\", 0)\nassert(h_commit ~= h2, \"commit did not advance hash\")\n-- Uncapped dynamic ByteBuf growth (> 4096 bytes)\nlocal parts = {\"units mm\"}\nfor i = 1, 24 do\n  parts[#parts + 1] = \"Part_\" .. tostring(i) .. \" = box(10, 10, 10) | move((\" .. tostring(i * 30) .. \", 0, 0)) | mat(steel)\"\nend\nlocal bo, bst = regi_eval(table.concat(parts, \"; \"))\nassert(bst == 0, \"big eval failed: \" .. tostring(bst) .. \": \" .. tostring(bo))\nlocal big_view, big_hash = regi_project_open(\"*\", 0)\nassert(type(big_view) == \"string\" and #big_view > 4096, \"expected >4096B projection, got \" .. tostring(#big_view))\nassert(type(big_hash) == \"string\" and #big_hash == 64, \"bad big_hash\")\n-- regi_eval output > 64 KiB must not be truncated (auto-tx overflow retry)\nlocal bo_script = \"units mm; \" .. string.rep(\"?observe();\", 32)\nlocal big_ev_out, big_ev_st = regi_eval(bo_script)\nassert(big_ev_st == 0, \"big observe eval failed: \" .. tostring(big_ev_st))\nassert(#big_ev_out > 65536, \"big observe eval truncated at \" .. tostring(#big_ev_out))\nassert(string.find(big_ev_out, \"Part_24\", 1, true), \"big observe missing Part_24\")\nbig_ev_out = nil\n-- regi_eval > 64 KiB inside explicit tx must retry without clobbering tx snapshot\nlocal tb3 = regi_tx_begin()\nassert(tb3 == 0, \"tx_begin3 failed: \" .. tostring(tb3))\nlocal tx_big_out, tx_big_st = regi_eval(string.rep(\"?observe();\", 32))\nassert(tx_big_st == 0, \"tx big observe eval failed: \" .. tostring(tx_big_st))\nassert(#tx_big_out > 65536, \"tx big observe truncated at \" .. tostring(#tx_big_out))\nassert(string.find(tx_big_out, \"Part_24\", 1, true), \"tx big observe missing Part_24\")\nlocal ta3 = regi_tx_abort()\nassert(ta3 == 0, \"tx_abort3 failed: \" .. tostring(ta3))\nprint(\"BIND_OK\")\n"
s_lua_end:

s_bind_ok: byte "BIND_OK"
s_bind_ok_end:

s_pass:
	byte "PASS: test_bind_kahlua (Lua 5.5 host binding: regi_eval + near-miss observe/lint + project_open/hash + CAS apply + stale -5 conflict zero-mutation + tx begin/eval/abort rollback/commit)\n"
s_pass_end:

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
emit bindk.rodata
emit klua.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_store:   reserve store.Store, align=64
g_sess:    reserve ev.EvalSession, align=8
g_kvm:     reserve u8[klua.KAHLUA_VM_SIZE], align=16
g_kheap:   reserve u8[HEAP_BYTES], align=16
g_kout:    reserve u8[OUT_CAP], align=16
g_ctx:     reserve bindk.RegiHostCtx, align=8
g_tx:      reserve u8[64], align=16
g_scratch: reserve u8[256], align=16
mem_end:
end
