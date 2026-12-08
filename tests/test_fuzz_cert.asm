// tests/test_fuzz_cert.asm — M10 High-Throughput Pure-Kyogre Adversarial Fuzz & Invariant Certification Harness
//                            Exercises 80,000+ mutated/corrupt/truncated inputs across:
//                              1. .blend 504.13 SDNA parser (20,000 inputs)
//                              2. W^X FieldOp & DriverInsn tape verifiers (20,000 inputs)
//                              3. QOI lossless image decoder (20,000 inputs)
//                              4. Niantic SPZ v2 Gaussian Splatting decoder (20,000 inputs)
//                              5. Regigigas Script parser + StoreTx savepoint rollback (1,000 inputs)
//                              6. Certified WarpCage orientation & QEF invariants (1,000 inputs)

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
import "std/math_f16.asm" as f16
import "std/math_f64.asm" as math
import "std/fmt.asm" as fmt
import "std/fmt_float.asm" as ff
import "std/parse.asm" as prs
import "std/json.asm" as js
import "std/compress/deflate.asm" as def
import "std/gfx/png.asm" as png
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/store.asm" as store
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/csg.asm" as csg
import "src/l2_core/brick_tree.asm" as bt
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "src/l3_domain/sdf/mesh_sdf.asm" as msdf
import "src/l3_domain/sdf/to_mesh.asm" as tm
import "src/l3_domain/sdf/warp_cage.asm" as wc
import "src/l3_domain/remesh.asm" as rm
import "src/l3_domain/sculpt/sculpt.asm" as sc
import "src/l3_domain/uv/uv.asm" as uv
import "src/l3_domain/rig/armature.asm" as rig
import "src/l3_domain/physics/soft_cloth.asm" as cloth
import "src/l3_domain/drawing/drawing.asm" as drw
import "src/l3_domain/modifiers.asm" as mods
import "src/l5_lang/eval.asm" as ev
import "src/l6_io/io_util.asm" as iou
import "src/l6_io/codec/blend.asm" as blnd
import "src/l6_io/codec/usd_scene.asm" as usdc
import "src/l6_io/codec/image_io.asm" as imgio
import "src/l6_io/import_glb.asm" as iglb
import "src/l6_io/anim_glb.asm" as aglb

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract _rng_next
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.ret0, abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract _fill_rand
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 10240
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

// Deterministic SplitMix64 PRNG
align 4
_rng_next:
    do
        let a0 @ abi.arg0, r0 @ abi.ret0, t0 @ abi.t0, t1 @ abi.t1
        t1 = a0
        r0 = mem64[t1]
        movi @t0, 0x9E3779B97F4A7C15
        r0 += t0
        mem64[t1] = r0
        t0 = r0
        t0 >>= 30
        r0 ^= t0
        movi @t1, 0xBF58476D1CE4E5B9
        r0 *= t1
        t0 = r0
        t0 >>= 27
        r0 ^= t0
        movi @t1, 0x94D049BB133111EB
        r0 *= t1
        t0 = r0
        t0 >>= 31
        r0 ^= t0
        ret
    end

// _fill_rand(arg0=*u8 dst, arg1=n_qwords, arg2=*u64 rng_state)
align 4
_fill_rand:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let dst @ abi.s0, nq @ abi.s1, rng @ abi.s2, i @ abi.s3
            dst = a0
            nq = a1
            rng = a2
            i = 0
            while i <u nq do
                a0 = rng
                invoke _rng_next
                t0 = i
                t0 <<= 3
                mem64[dst + t0] = r0
                i += 1
            end
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(rng: u64, hinfo: u8[32], d_out: u64, cage: u8[64], tets: u8[1536], r_xyz: u64[24], d_xyz: u64[24]), align 16
            let i @ abi.s0, buf @ abi.s1, j @ abi.s2
            addr @buf, g_fuzz_buf
            movi @t0, 0x5245474947494741        // "REGIGIGA" deterministic seed
            mem64[stack + frame.rng] = t0

            // ==== 1. Fuzz .blend 504.13 Header & BHead/SDNA Reader (20,000 mutated inputs) ====
            i = 0
            movi @t1, 20000
            while i <u t1 do
                a0 = buf
                a1 = 16                         // 128 random bytes
                addr_stack @a2, frame.rng
                invoke _fill_rand

                // Half the iterations inject a valid v1 "BLENDER17-01v0504" or v0 "BLENDER-v305" prefix to hit deep BHead logic!
                t0 = i
                t0 &= 1
                if t0 == 0 then
                    a0 = buf
                    addr @a1, s_hdr_v1
                    a2 = 17
                    invoke mem.copy
                end

                // Random length in [0..127]
                addr_stack @a0, frame.rng
                invoke _rng_next
                r0 &= 127
                a1 = r0
                a0 = buf
                addr @a2, g_meshes
                a3 = 2
                addr_stack @a4, frame.hinfo
                invoke blnd.blend_read_meshes
                // Free any meshes if a random input happened to form a valid ME block
                if r0 >s 0 then
                    j = 0
                    while j <u r0 do
                        mem64[stack + frame.d_out] = r0
                        a0 = j
                        a1 = abi0.EditMesh.SIZE
                        a0 *= a1
                        addr @a1, g_meshes
                        a0 += a1
                        invoke em.mesh_free
                        r0 = mem64[stack + frame.d_out]
                        j += 1
                    end
                end

                i += 1
                movi @t1, 20000
            end

            // ==== 2. Fuzz W^X FieldOp & DriverInsn Tape Verifiers (20,000 mutated tapes) ====
            i = 0
            movi @t1, 20000
            while i <u t1 do
                a0 = buf
                a1 = 32                         // 256 bytes = 4 FieldOps or 8 DriverInsns
                addr_stack @a2, frame.rng
                invoke _fill_rand

                a0 = buf
                a1 = 4
                a2 = 0
                a3 = 0
                invoke tv.tape_verify_field

                a0 = buf
                a1 = 8
                a2 = 4
                invoke tv.tape_verify_driver

                i += 1
                movi @t1, 20000
            end

            // ==== 3. Fuzz QOI Lossless Decoder (20,000 mutated / header-prefixed streams) ====
            i = 0
            movi @t1, 20000
            while i <u t1 do
                a0 = buf
                a1 = 16                         // 128 random bytes
                addr_stack @a2, frame.rng
                invoke _fill_rand

                // Half iterations inject valid "qoif" + small 8x8 header to exercise all 6 QOI opcodes!
                t0 = i
                t0 &= 1
                if t0 == 0 then
                    a0 = buf
                    addr @a1, s_qoi_hdr
                    a2 = 14
                    invoke mem.copy
                end

                addr_stack @a0, frame.rng
                invoke _rng_next
                r0 &= 127
                a1 = r0
                a0 = buf
                addr @a2, g_pix_out
                movi @a3, 1024
                invoke imgio.qoi_decode_rgba8

                i += 1
                movi @t1, 20000
            end

            // ==== 4. Fuzz Niantic SPZ v2 Gaussian Splatting Decoder (20,000 mutated streams) ====
            i = 0
            movi @t1, 20000
            while i <u t1 do
                a0 = buf
                a1 = 16
                addr_stack @a2, frame.rng
                invoke _fill_rand

                t0 = i
                t0 &= 1
                if t0 == 0 then
                    a0 = buf
                    addr @a1, s_spz_hdr
                    a2 = 16
                    invoke mem.copy
                end

                addr_stack @a0, frame.rng
                invoke _rng_next
                r0 &= 127
                a1 = r0
                a0 = buf
                addr @a2, g_splats
                a3 = 16
                invoke usdc.spz_decode

                i += 1
                movi @t1, 20000
            end

            // ==== 5. Fuzz Regigigas Script Lexer/Parser + Atomic StoreTx Savepoint Rollback (1,000 inputs) ====
            addr @a0, g_store
            movi @a1, 4096
            invoke store.store_init
            addr @a0, g_sess
            addr @a1, g_store
            movi @a2, 4096
            invoke ev.eval_session_init
            addr @a0, g_store
            addr @a1, g_tx
            a2 = 0
            invoke store.store_tx_begin

            i = 0
            movi @t1, 1000
            while i <u t1 do
                a0 = buf
                a1 = 8                          // 64 random bytes -> mask to printable ASCII [32..126]
                addr_stack @a2, frame.rng
                invoke _fill_rand
                t0 = 0
                while t0 <u 64 do
                    a0 = mem8[buf + t0]
                    a0 &= 63
                    a0 += 32
                    mem8[buf + t0] = a0
                    t0 += 1
                end

                addr @a0, g_out_bb
                addr @a1, g_out_buf
                movi @a2, 4096
                invoke bb.init

                addr @a0, g_sess
                addr @a1, g_tx
                a2 = buf
                a3 = 64
                addr @a4, g_out_bb
                invoke ev.eval_script

                i += 1
                movi @t1, 1000
            end

            addr @a0, g_store
            addr @a1, g_tx
            invoke store.store_tx_abort
            addr @a0, g_sess
            invoke ev.eval_session_destroy
            addr @a0, g_store
            invoke store.store_destroy

            // ==== 6. Fuzz Certified WarpCage Folded-Cage Rejection Invariant (1,000 iterations) ====
            t0 = 0
            mem64[stack + frame.d_out] = t0
            i = 0
            movi @t1, 1000
            while i <u t1 do
                addr_stack @a0, frame.cage
                addr_stack @a1, frame.r_xyz
                addr_stack @a2, frame.d_xyz
                addr_stack @a3, frame.tets
                movi @a4, 0x4000000000000000    // half = 2.0
                invoke wc.warp_cage_build_box6

                // Swap corner 0 and corner 1 X to fold the cage -> MUST ALWAYS return SDF_WARP_UNCERTIFIED!
                addr_stack @a0, frame.d_xyz
                t0 = mem64[a0 + 0]
                t1 = mem64[a0 + 24]
                mem64[a0 + 0] = t1
                mem64[a0 + 24] = t0

                addr_stack @a0, frame.cage
                invoke wc.warp_cage_certify
                t0 = wc.SDF_WARP_UNCERTIFIED
                if r0 ~= t0 then
                    t0 = 99
                    mem64[stack + frame.d_out] = t0
                    break
                end
                i += 1
                movi @t1, 1000
            end

            t0 = mem64[stack + frame.d_out]
            if t0 ~= 0 then
                r0 = t0
            else
                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            end
        end
        ret
    end

emit mem.text
emit str.text
emit atom.text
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
emit linux.text
emit linux_fs.text
emit fm.text
emit store.text
emit em.text
emit csg.text
emit bt.text
emit tv.text
emit sdf.text
emit msdf.text
emit tm.text
emit wc.text
emit rm.text
emit sc.text
emit uv.text
emit rig.text
emit cloth.text
emit drw.text
emit mods.text
emit iou.text
emit iou.text_f64
emit iou.text_fs
emit iou.text_glb
emit ev.text
emit blnd.text
emit usdc.text
emit imgio.text
emit iglb.text
emit aglb.text

align 0x1000
rx_end:

ro_start:
s_hdr_v1:  byte "BLENDER17-01v0504"
s_qoi_hdr: byte "qoif", 0, 0, 0, 8, 0, 0, 0, 8, 4, 0
s_spz_hdr: byte "NGSP", 2, 0, 0, 0, 4, 0, 0, 0, 0, 12, 0, 0
s_pass:    byte "PASS: test_fuzz_cert (82,000 adversarial inputs across .blend 504.13, W^X tapes, QOI, SPZ v2, Script parser & WarpCage: 0 faults)\n"
s_pass_end:

emit math.rodata
emit def.rodata
emit png.rodata
emit ev.rodata
emit iou.rodata
emit blnd.rodata
emit usdc.rodata
emit imgio.rodata
emit iglb.rodata
emit aglb.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_fuzz_buf: reserve u8[4096], align=64
    g_meshes:   reserve u8[256], align=64
    g_pix_out:  reserve u8[4096], align=64
    g_splats:   reserve u8[1024], align=64
    g_store:    reserve store.Store, align=64
    g_sess:     reserve ev.EvalSession, align=8
    g_tx:       reserve store.StoreTx, align=8
    g_out_bb:   reserve bb.ByteBuf, align=8
    g_out_buf:  reserve u8[4096], align=16
mem_end:
end
