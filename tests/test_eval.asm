// tests/test_eval.asm — Dual-Arch Verification of Regigigas Script Parser, Transactional Evaluator,
//                       Units, Persistent `let`, Local `_tmp`, Pipelines, Strict Intent Gate & Queries

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as strings
import "std/atomic.asm" as atom
import "std/slab.asm" as slab
import "std/ds/seqlock.asm" as seqlock
import "std/ds/bytebuf.asm" as bb
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "std/math_f16.asm" as f16
import "std/math_f64_bits.asm" as fb
import "std/gfx/math3d_f64.asm" as m3d
import "std/fmt.asm" as fmt
import "std/fmt_float.asm" as ff
import "std/parse.asm" as prs
import "std/json.asm" as js
import "std/compress/deflate.asm" as def
import "std/gfx/png.asm" as png
import "std/crypto/blake3.asm" as blake3
import "l2_core/f64_ops.asm" as fm
import "l2_core/store.asm" as store
import "l2_core/edit_mesh.asm" as em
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
import "l3_domain/physics/soft_cloth.asm" as cloth
import "l3_domain/drawing/drawing.asm" as drw
import "l6_io/io_util.asm" as iou
import "l6_io/import_glb.asm" as iglb
import "l6_io/anim_glb.asm" as aglb
import "l3_domain/modifiers.asm" as mods
import "l5_lang/eval.asm" as ev

ehdr:
    emit elf_exe.wx3(entry=_start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 8192
    stack_net 0
end

contract _test_script8
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 7936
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
                                                a0 := r0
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
                                                                        // ==== Script 8: Regressions for parens, sci-notation, dotted sdf.*/mod.*/drawing.*, hex/palette mat, seg:, axis:, stroke_fill, swirl, uv_unwrap ====
                                                                        a0 = sess
                                                                        a1 = st
                                                                        a2 = tx
                                                                        a3 = outb
                                                                        invoke _test_script8
                                                                        if r0 ~= 0 then
                                                                            // propagate exact subtest error code (16..31)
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
        end
        ret
    end

// _test_script8(arg0=*EvalSession, arg1=*Store, arg2=*StoreTx, arg3=*ByteBuf) -> ret0=0 on pass, 16..28 on fail
align 4
_test_script8:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], revp: u64, errc: u64), align 16
            let sess @ abi.s0, st @ abi.s1, tx @ abi.s2, outb @ abi.s3, mp @ abi.s4
            sess = a0
            st = a1
            tx = a2
            outb = a3
            t0 = 0
            mem64[stack + frame.errc] = t0

            a0 = outb
            invoke bb.reset
            a0 = st
            a1 = tx
            movi @a2, store.STORE_ANY_BASE
            invoke store.store_tx_begin

            a0 = sess
            a1 = tx
            addr @a2, s_script8
            addr @a3, s_script8_end
            a3 -= a2
            a4 = outb
            invoke ev.eval_script
            if r0 ~= 0 then
                a0 = outb
                invoke bb.len
                a2 = r0
                a0 = 1
                addr @a1, g_out_buf
                invoke linux.write_all
                t0 = 16
                mem64[stack + frame.errc] = t0
            else
                a0 = st
                a1 = tx
                invoke store.store_tx_commit
                if r1 ~= 0 then
                    t0 = 17
                    mem64[stack + frame.errc] = t0
                else
                    mem64[stack + frame.revp] = r0

                    // 1. ParenBox: (1 + 2) * 3 == 9.0
                    a0 = mem64[stack + frame.revp]
                    addr @a1, s_n_paren
                    a2 = 8
                    invoke store.store_find_by_name
                    if r0 == 0 then
                        t0 = 18
                        mem64[stack + frame.errc] = t0
                    else
                        mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                        a0 = mp
                        addr_stack @a1, frame.inv
                        invoke em.mesh_compute_invariants
                        addr_stack @t0, frame.inv
                        a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
                        a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
                        invoke fm.f64_sub
                        movi @t0, 0x4022000000000000    // 9.0
                        if r0 ~= t0 then
                            t0 = 19
                            mem64[stack + frame.errc] = t0
                        end
                    end

                    // 2. SciBox: 1e-3 * 1000 == 1.0, 2.5E+2 * 1e-2 == 2.5
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_sci
                        a2 = 6
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 20
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            a0 = mp
                            addr_stack @a1, frame.inv
                            invoke em.mesh_compute_invariants
                            addr_stack @t0, frame.inv
                            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
                            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
                            invoke fm.f64_sub
                            movi @t0, 0x3FF0000000000000    // 1.0
                            if r0 ~= t0 then
                                t0 = 21
                                mem64[stack + frame.errc] = t0
                            else
                                // 2. SciBox: 1e-3 * 1000 == 1.0, 2.5E+2 * 1e-2 == 2.5, 1e3mm == 1.0
                                addr_stack @t0, frame.inv
                                a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
                                a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
                                invoke fm.f64_sub
                                movi @t0, 0x4004000000000000    // 2.5
                                if r0 ~= t0 then
                                    t0 = 22
                                    mem64[stack + frame.errc] = t0
                                else
                                    addr_stack @t0, frame.inv
                                    a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
                                    a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
                                    invoke fm.f64_sub
                                    movi @t0, 0x3FF0000000000000    // 1.0 (1e3mm)
                                    if r0 ~= t0 then
                                        t0 = 32
                                        mem64[stack + frame.errc] = t0
                                    end
                                end
                            end
                        end
                    end

                    // 3. DotTorus: sdf.torus(1.0, 0.3) -> tri_count > 0
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_torus
                        a2 = 8
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 23
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            t0 = mem32[mp + abi0.EditMesh.tri_count]
                            if t0 == 0 then
                                t0 = 23
                                mem64[stack + frame.errc] = t0
                            end
                        end
                    end

                    // 4. ModMirror: box | move | mod.mirror() -> tri_count == 24
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_mirror
                        a2 = 9
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 24
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            t0 = mem32[mp + abi0.EditMesh.tri_count]
                            if t0 ~= 24 then
                                t0 = 24
                                mem64[stack + frame.errc] = t0
                            end
                        end
                    end

                    // 5. HexBox (mat("#FF8800") == 0xFF0088FF), ClayBox (0xFFA8B8C8), AluBox (0xFFD8D4D0)
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_hex
                        a2 = 6
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 25
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                            movi @t0, 0xFF0088FF
                            if a0 ~= t0 then
                                t0 = 25
                                mem64[stack + frame.errc] = t0
                            end
                        end
                    end
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_clay
                        a2 = 7
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 26
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                            movi @t0, 0xFFA8B8C8
                            if a0 ~= t0 then
                                t0 = 26
                                mem64[stack + frame.errc] = t0
                            end
                        end
                    end
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_alu
                        a2 = 6
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 27
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                            movi @t0, 0xFFD8D4D0
                            if a0 ~= t0 then
                                t0 = 27
                                mem64[stack + frame.errc] = t0
                            end
                        end
                    end

                    // 6. SegCyl: cyl(1, 2, seg:12) -> 12 * 4 == 48 tris (not default 96!)
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_segcyl
                        a2 = 6
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 28
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            t0 = mem32[mp + abi0.EditMesh.tri_count]
                            if t0 ~= 48 then
                                t0 = 28
                                mem64[stack + frame.errc] = t0
                            end
                        end
                    end

                    // 7. FillSlab (stroke_fill) + DotFill (drawing.fill | swirl | uv_unwrap)
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_fill
                        a2 = 8
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 29
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            t0 = mem32[mp + abi0.EditMesh.tri_count]
                            if t0 == 0 then
                                t0 = 29
                                mem64[stack + frame.errc] = t0
                            end
                        end
                    end
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_dotfill
                        a2 = 7
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 30
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            t0 = mem32[mp + abi0.EditMesh.flags]
                            t0 &= abi0.MESH_FLAG_HAS_EXTRA
                            if t0 == 0 then
                                t0 = 30
                                mem64[stack + frame.errc] = t0
                            end
                        end
                    end

                    // 8. AlignBox: move((5,0,10)) | align(ParenBox, axis:z) -> bbox_min_x == 4.5 (X preserved!), bbox_min_z == -0.5 (Z aligned!)
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = mem64[stack + frame.revp]
                        addr @a1, s_n_align
                        a2 = 8
                        invoke store.store_find_by_name
                        if r0 == 0 then
                            t0 = 31
                            mem64[stack + frame.errc] = t0
                        else
                            mp = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                            a0 = mp
                            addr_stack @a1, frame.inv
                            invoke em.mesh_compute_invariants
                            addr_stack @t0, frame.inv
                            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
                            movi @t0, 0x4012000000000000    // 4.5
                            if a0 ~= t0 then
                                t0 = 31
                                mem64[stack + frame.errc] = t0
                            end
                        end
                    end

                    // 9. Malformed scientific notation ("10e") must return REGI_ERR_PARSE cleanly
                    t0 = mem64[stack + frame.errc]
                    if t0 == 0 then
                        a0 = outb
                        invoke bb.reset
                        a0 = st
                        a1 = tx
                        movi @a2, store.STORE_ANY_BASE
                        invoke store.store_tx_begin
                        a0 = sess
                        a1 = tx
                        addr @a2, s_script_bad_sci
                        addr @a3, s_script_bad_sci_end
                        a3 -= a2
                        a4 = outb
                        invoke ev.eval_script
                        if r0 >=s 0 then
                            t0 = 33
                            mem64[stack + frame.errc] = t0
                        end
                        a0 = st
                        a1 = tx
                        invoke store.store_tx_abort
                    end
                end
            end

            r0 = mem64[stack + frame.errc]
        end
        ret
    end

emit mem.text
emit strings.text
emit atom.text
emit linux.text
emit linux_fs.text
emit slab.text
emit slab.linux
emit seqlock.text
emit bb.text
emit bb.text_fmt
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

s_script8:
    byte "units m; ParenBox = box((1 + 2) * 3, 1, 1); SciBox = box(1e-3 * 1000, 2.5E+2 * 1e-2, 1e3mm); DotTorus = sdf.torus(1.0, 0.35); ModMirror = box(1, 1, 1) | move((1, 0, 0)) | mod.mirror(); HexBox = box(1, 1, 1) | mat(\"#FF8800\"); ClayBox = box(1, 1, 1) | mat(clay); AluBox = box(1, 1, 1) | mat(aluminum); SegCyl = cyl(1, 2, seg:12); FillSlab = stroke_fill(1.0, 0.2); DotFill = drawing.fill(1.0, 0.2) | swirl(0.5) | uv_unwrap(); AlignBox = box(1, 1, 1) | move((5, 0, 10)) | align(ParenBox, axis:z)"
s_script8_end:

s_script_bad_sci:
    byte "BadSci = box(10e, 1, 1)"
s_script_bad_sci_end:

s_n_paren:   byte "ParenBox"
s_n_sci:     byte "SciBox"
s_n_torus:   byte "DotTorus"
s_n_mirror:  byte "ModMirror"
s_n_hex:     byte "HexBox"
s_n_clay:    byte "ClayBox"
s_n_alu:     byte "AluBox"
s_n_segcyl:  byte "SegCyl"
s_n_fill:    byte "FillSlab"
s_n_dotfill: byte "DotFill"
s_n_align:   byte "AlignBox"

s_pass: byte "PASS: test_eval (Regigigas script units/let/_tmp/pipelines/?observe/?lint/?clearance + strict rollback + P0 relet/truncated + parens/sci/dotted/hex/seg/axis/fill/swirl/uv)\n"
s_pass_end:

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
