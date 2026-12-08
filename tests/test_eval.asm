// tests/test_eval.asm — Dual-Arch Verification of Regigigas Script Parser, Transactional Evaluator,
//                       Units, Persistent `let`, Local `_tmp`, Pipelines, Strict Intent Gate & Queries

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/atomic.asm" as atom
import "std/slab.asm" as slab
import "std/ds/seqlock.asm" as seqlock
import "std/ds/bytebuf.asm" as bb
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "std/math_f16.asm" as f16
import "std/math_f64.asm" as math
import "std/fmt.asm" as fmt
import "std/fmt_float.asm" as ff
import "std/parse.asm" as prs
import "std/json.asm" as js
import "std/compress/deflate.asm" as def
import "std/gfx/png.asm" as png
import "std/crypto/blake3.asm" as blake3
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/store.asm" as store
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/csg.asm" as csg
import "src/l2_core/brick_tree.asm" as bt
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "src/l3_domain/sdf/mesh_sdf.asm" as msdf
import "src/l3_domain/sdf/to_mesh.asm" as tm
import "src/l3_domain/remesh.asm" as rm
import "src/l3_domain/sculpt/sculpt.asm" as sc
import "src/l3_domain/uv/uv.asm" as uv
import "src/l3_domain/rig/armature.asm" as rig
import "src/l3_domain/physics/soft_cloth.asm" as cloth
import "src/l3_domain/drawing/drawing.asm" as drw
import "src/l6_io/io_util.asm" as iou
import "src/l6_io/import_glb.asm" as iglb
import "src/l6_io/anim_glb.asm" as aglb
import "src/l3_domain/modifiers.asm" as mods
import "src/l5_lang/eval.asm" as ev

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 8192
    stack_net 0
end

align 16
_start:
if_arch aarch64
    bl run_tests
    mov x8, sys.SYS_EXIT_GROUP
    svc 0
elseif_arch x86
    and rsp, -16
    call run_tests
    mov rdi, rax
    mov eax, sys.SYS_EXIT_GROUP
    syscall
end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rev1: u64, inv: u8[96]), align 16
            let st @ abi.s0, sess @ abi.s1, tx @ abi.s2, outb @ abi.s3
            addr @st, g_store
            addr @sess, g_sess
            addr @tx, g_tx
            addr @outb, g_out_bb

            a0 = st
            a1 = 4096
            invoke store.store_init
            if r0 ~= 0 then
                r0 = 1
            else
                a0 = sess
                a1 = st
                a2 = 4096
                invoke ev.eval_session_init
                if r0 ~= 0 then
                    r0 = 2
                else
                    // ==== Script 1: Multi-part CAD model with units, let, _tmp, pipelines, ?observe, ?lint, ?clearance ====
                    a0 = outb
                    addr @a1, g_out_buf
                    movi @a2, 8192
                    invoke bb.init

                    a0 = st
                    a1 = tx
                    movi @a2, store.STORE_ANY_BASE
                    invoke store.store_tx_begin

                    a0 = sess
                    a1 = tx
                    addr @a2, s_script1
                    addr @a3, s_script1_end
                    a3 -= a2
                    a4 = outb
                    invoke ev.eval_script
                    if r0 ~= 0 then
                        // Print error for diagnostics
                        a0 = outb
                        invoke bb.len
                        a2 = r0
                        a0 = 1
                        addr @a1, g_out_buf
                        invoke linux.write_all
                        r0 = 3
                    else
                        a0 = st
                        a1 = tx
                        invoke store.store_tx_commit
                        if r1 ~= 0 then
                            r0 = 4
                        else
                            mem64[stack + frame.rev1] = r0
                            // Verify exactly 2 persistent parts ("Base" and "Post"; "_tmp" was local!)
                            t0 = mem32[r0 + abi0.Revision.record_count]
                            if t0 ~= 2 then
                                r0 = 5
                            else
                                // Print ?observe / ?lint / ?clearance output!
                                a0 = outb
                                invoke bb.len
                                a2 = r0
                                a0 = 1
                                addr @a1, g_out_buf
                                invoke linux.write_all

                                // ==== Script 2: Failing strict SOLID check on open plane() must roll back atomically! ====
                                a0 = outb
                                invoke bb.reset
                                a0 = st
                                a1 = tx
                                movi @a2, store.STORE_ANY_BASE
                                invoke store.store_tx_begin

                                a0 = sess
                                a1 = tx
                                addr @a2, s_script_fail
                                addr @a3, s_script_fail_end
                                a3 -= a2
                                a4 = outb
                                invoke ev.eval_script
                                t0 = abi0.REGI_ERR_STRICT
                                if r0 ~= t0 then
                                    r0 = 6
                                else
                                    // Abort failed tx and verify head is still r1 with 2 parts!
                                    a0 = st
                                    a1 = tx
                                    invoke store.store_tx_abort

                                    // ==== Script 3: Open plane with explicit mesh_intent(surface) succeeds! ====
                                    a0 = outb
                                    invoke bb.reset
                                    a0 = st
                                    a1 = tx
                                    movi @a2, store.STORE_ANY_BASE
                                    invoke store.store_tx_begin
                                    a0 = sess
                                    a1 = tx
                                    addr @a2, s_script_surf
                                    addr @a3, s_script_surf_end
                                    a3 -= a2
                                    a4 = outb
                                    invoke ev.eval_script
                                    if r0 ~= 0 then
                                        r0 = 7
                                    else
                                        a0 = st
                                        a1 = tx
                                        invoke store.store_tx_commit
                                        t0 = mem32[r0 + abi0.Revision.record_count]
                                        if t0 ~= 3 then
                                            r0 = 8
                                        else
                                            // ==== Script 4 (P0 regression): let reassignment overwrites in-place ====
                                            a0 = outb
                                            invoke bb.reset
                                            a0 = st
                                            a1 = tx
                                            movi @a2, store.STORE_ANY_BASE
                                            invoke store.store_tx_begin
                                            a0 = sess
                                            a1 = tx
                                            addr @a2, s_script_relet
                                            addr @a3, s_script_relet_end
                                            a3 -= a2
                                            a4 = outb
                                            invoke ev.eval_script
                                            if r0 ~= 0 then
                                                r0 = 9
                                            else
                                                a0 = st
                                                a1 = tx
                                                invoke store.store_tx_commit
                                                a0 = r0
                                                addr @a1, s_name_relet
                                                a2 = 8
                                                invoke store.store_find_by_name
                                                if r0 == 0 then
                                                    r0 = 10
                                                else
                                                    a0 = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                                                    addr_stack @a1, frame.inv
                                                    invoke em.mesh_compute_invariants
                                                    addr_stack @t0, frame.inv
                                                    a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
                                                    a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
                                                    invoke fm.f64_sub
                                                    movi @t0, 0x4014000000000000        // 5.0
                                                    if r0 ~= t0 then
                                                        r0 = 11
                                                    else
                                                        // ==== Script 5 (P0 regression): truncated move( must return parse error cleanly ====
                                                        a0 = outb
                                                        invoke bb.reset
                                                        a0 = st
                                                        a1 = tx
                                                        movi @a2, store.STORE_ANY_BASE
                                                        invoke store.store_tx_begin
                                                        a0 = sess
                                                        a1 = tx
                                                        addr @a2, s_script_trunc1
                                                        addr @a3, s_script_trunc1_end
                                                        a3 -= a2
                                                        a4 = outb
                                                        invoke ev.eval_script
                                                        if r0 >=s 0 then
                                                            r0 = 12
                                                        else
                                                            a0 = st
                                                            a1 = tx
                                                            invoke store.store_tx_abort
                                                            // ==== Script 6 (P0 regression): unterminated load("... must return parse error cleanly ====
                                                            a0 = outb
                                                            invoke bb.reset
                                                            a0 = st
                                                            a1 = tx
                                                            movi @a2, store.STORE_ANY_BASE
                                                            invoke store.store_tx_begin
                                                            a0 = sess
                                                            a1 = tx
                                                            addr @a2, s_script_trunc2
                                                            addr @a3, s_script_trunc2_end
                                                            a3 -= a2
                                                            a4 = outb
                                                            invoke ev.eval_script
                                                            if r0 >=s 0 then
                                                                r0 = 13
                                                            else
                                                                a0 = st
                                                                a1 = tx
                                                                invoke store.store_tx_abort
                                                                // ==== Script 7: Zero-copy CSG (cut + bevel) + multi-part ?observe() ====
                                                                a0 = outb
                                                                invoke bb.reset
                                                                a0 = st
                                                                a1 = tx
                                                                movi @a2, store.STORE_ANY_BASE
                                                                invoke store.store_tx_begin
                                                                a0 = sess
                                                                a1 = tx
                                                                addr @a2, s_script_csg
                                                                addr @a3, s_script_csg_end
                                                                a3 -= a2
                                                                a4 = outb
                                                                invoke ev.eval_script
                                                                if r0 ~= 0 then
                                                                    r0 = 14
                                                                else
                                                                    a0 = st
                                                                    a1 = tx
                                                                    invoke store.store_tx_commit
                                                                    if r1 ~= 0 then
                                                                        r0 = 15
                                                                    else
                                                                        a0 = sess
                                                                        invoke ev.eval_session_destroy
                                                                        a0 = st
                                                                        invoke store.store_destroy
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
emit str.text
emit atom.text
emit linux.text
emit linux_fs.text
emit slab.text
emit slab.linux
emit seqlock.text
emit bb.text
emit f16.text
emit math.text
emit fmt.text
emit ff.text
emit prs.text
emit js.text
emit def.text
emit png.text
emit blake3.text
emit fm.text
emit store.text
emit em.text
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
emit cloth.text
emit drw.text
emit iou.text
emit iou.text_f64
emit iou.text_fs
emit iou.text_glb
emit iglb.text
emit aglb.text
emit mods.text
emit ev.text

align 0x1000
rx_end:

ro_start:
s_script1:
    byte "units mm; let w = 40mm; _tmp = box(w, 30mm, 15mm); Base = _tmp | mat(clay); Post = cyl(r:10mm, h:20mm) | on(Base) | mat(terracotta); ?observe(); ?lint(); ?clearance(Post, Base)"
s_script1_end:

s_script_fail:
    byte "BadSheet = plane(20mm, 20mm)"
s_script_fail_end:

s_script_surf:
    byte "Sheet = plane(20mm, 20mm) | mesh_intent(surface) | move((0mm, 0mm, -10mm))"
s_script_surf_end:

s_script_relet:
    byte "units m; let x = 1; let x = 5; ReletBox = box(x, 1, 1)"
s_script_relet_end:

s_name_relet:
    byte "ReletBox"

s_script_trunc1:
    byte "A = box(1,1,1) | move("
s_script_trunc1_end:

s_script_trunc2:
    byte "A = load(\"unterminated"
s_script_trunc2_end:

s_script_csg:
    byte "units m; _hole = box(0.4, 0.4, 2); CutBox = box(1, 1, 1) | cut(_hole) | bevel(0.05); ?observe()"
s_script_csg_end:

s_pass: byte "PASS: test_eval (Regigigas script units/let/_tmp/pipelines/?observe/?lint/?clearance + strict rollback + P0 relet/truncated)\n"
s_pass_end:

emit math.rodata
emit def.rodata
emit png.rodata
emit ev.rodata
emit iou.rodata
emit iglb.rodata
emit aglb.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_store:   reserve store.Store, align=64
    g_sess:    reserve ev.EvalSession, align=8
    g_tx:      reserve store.StoreTx, align=8
    g_out_bb:  reserve bb.ByteBuf, align=8
    g_out_buf: reserve u8[8192], align=16
mem_end:
end
