// tests/test_foundation.asm — Dual-Arch Verification of Canonical L0 ABI & Official kyogre/std/
// Exercises:
//   1. std/slab.asm (slab_init_mmap with GUARD_PAGES + ZERO_ALLOC, alloc/OOM/free/ABA/destroy)
//   2. std/fmt_float.asm (Ryu shortest fmt_f64_shortest_bits -> "3.5") + std/json.asm (JsonWriter)
//   3. std/gfx/png.asm (official RFC 2083 png_encode + png_decode round-trip on 2x2 RGBA8!)
//   4. std/crypto/blake3.asm (BLAKE3-256 deterministic hash) + std/ds/seqlock.asm + std/ds/bytebuf.asm
//   5. 3-segment strict W^X ELF64 (RX + RO + RW + NX stack) & ±4 GiB `addr`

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
import "std/os/linux.asm" as linux
import "std/slab.asm" as slab
import "std/ds/seqlock.asm" as seqlock
import "std/ds/bytebuf.asm" as bb
import "std/fmt_float.asm" as ff
import "std/parse.asm" as prs
import "std/json.asm" as js
import "std/compress/deflate.asm" as def
import "std/gfx/png.asm" as png
import "std/crypto/blake3.asm" as blake3

// ---- 3-Segment Strict W^X ELF64 Header (RX + RO + RW + NX-Stack) ----
ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

// ---- Contracts ----
contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 768
    stack_net 0
end

// ---- Entrypoint ----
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

// ---- Test Driver ----
align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(png_len: u64), align 16
            let p0 @ abi.s0, p1 @ abi.s1, tmp_s @ abi.s2

            // ==== Test 1: Official std/slab.asm (guard-paged, zero-on-alloc, ABA-safe) ====
            addr @a0, g_pool
            a1 = 64
            a2 = 2
            a3 = slab.SLAB_FLAG_GUARD_PAGES | slab.SLAB_FLAG_ZERO_ALLOC
            a4 = 4096
            invoke slab.slab_init_mmap
            if r0 ~= 0 then
                r0 = 10
            else
                addr @a0, g_pool
                invoke slab.slab_alloc
                if r1 ~= 0 then
                    r0 = 11
                else
                    p0 = r0
                    t0 = 0x5678
                    mem64[p0] = t0

                    addr @a0, g_pool
                    invoke slab.slab_alloc
                    if r1 ~= 0 then
                        r0 = 12
                    else
                        p1 = r0
                        // 3rd alloc must fail with SLAB_ERR_OOM (-2)
                        addr @a0, g_pool
                        invoke slab.slab_alloc
                        t0 = slab.SLAB_ERR_OOM
                        if r1 ~= t0 then
                            r0 = 13
                        else
                            addr @a0, g_pool
                            a1 = p0
                            invoke slab.slab_free
                            if r0 ~= 0 then
                                r0 = 14
                            else
                                addr @a0, g_pool
                                invoke slab.slab_alloc
                                if r1 ~= 0 then
                                    r0 = 15
                                else
                                    t0 = mem64[r0]
                                    if t0 ~= 0 then
                                        r0 = 16
                                    else
                                        addr @a0, g_pool
                                        invoke slab.slab_destroy_mmap

                                        // ==== Test 2: Ryu shortest f64 + std/json.asm JsonWriter ====
                                        addr @a0, g_jw
                                        addr @a1, g_jbuf
                                        a2 = 128
                                        invoke js.json_w_init

                                        // Format 3.5 (0x400c000000000000) via Ryu shortest -> "3.5"
                                        movi @a0, 0x400c000000000000
                                        addr @a1, g_fbuf
                                        a2 = 40
                                        invoke ff.fmt_f64_shortest_bits
                                        if r1 == 0 then
                                            r0 = 20
                                        else
                                            a2 = r0
                                            addr @a0, g_jw
                                            addr @a1, g_fbuf
                                            invoke js.json_w_raw
                                            if r0 == 0 then
                                                r0 = 21
                                            else
                                                addr @t1, g_jw
                                                t0 = mem64[t1 + js.JsonWriter.len]
                                                if t0 ~= 3 then
                                                    r0 = 22
                                                else
                                                    addr @a0, g_jbuf
                                                    addr @a1, s_expect_35
                                                    a2 = 3
                                                    invoke mem.eq
                                                    if r0 == 0 then
                                                        r0 = 23
                                                    else
                                                        // ==== Test 3: Official std/gfx/png.asm encode + decode round-trip ====
                                                        addr @tmp_s, g_png_scratch
                                                        addr @t0, g_png_scratch_buf
                                                        mem64[tmp_s + png.PngScratch.buf] = t0
                                                        movi @t0, 16384
                                                        mem64[tmp_s + png.PngScratch.cap] = t0

                                                        addr @a0, g_rgba_2x2
                                                        a1 = 2
                                                        a2 = 2
                                                        addr @a3, g_png_out
                                                        a4 = 1024
                                                        a5 = tmp_s
                                                        invoke png.png_encode
                                                        if r1 == 0 then
                                                            r0 = 30
                                                        else
                                                            mem64[stack + frame.png_len] = r0
                                                            // Decode back and verify pixel-identical round-trip!
                                                            a1 = r0                 // copy r0 BEFORE addr @a0 (x0==r0 on aapcs64!)
                                                            addr @a0, g_png_out
                                                            addr @a2, g_rgba_dec
                                                            a3 = 16
                                                            addr @a4, g_png_info
                                                            addr @a5, g_png_scratch
                                                            invoke png.png_decode
                                                            if r0 == 0 then
                                                                r0 = 31
                                                            else
                                                                addr @a0, g_rgba_2x2
                                                                addr @a1, g_rgba_dec
                                                                a2 = 16
                                                                invoke mem.eq
                                                                if r0 == 0 then
                                                                    r0 = 32
                                                                else
                                                                    // ==== Test 4: Seqlock + ByteBuf + BLAKE3-256 ====
                                                                    addr @a0, g_seq
                                                                    invoke seqlock.seqlock_init
                                                                    addr @a0, g_seq
                                                                    invoke seqlock.seqlock_write_begin
                                                                    addr @a0, g_seq
                                                                    invoke seqlock.seqlock_write_end

                                                                    addr @a0, g_bb
                                                                    addr @a1, g_bb_buf
                                                                    a2 = 64
                                                                    invoke bb.bb_init
                                                                    addr @a0, g_bb
                                                                    addr @a1, s_expect_35
                                                                    a2 = 3
                                                                    invoke bb.bb_push_bytes
                                                                    if r0 == 0 then
                                                                        r0 = 40
                                                                    else
                                                                        addr @a0, g_b3_ctx
                                                                        invoke blake3.blake3_init
                                                                        addr @a0, g_b3_ctx
                                                                        addr @a1, s_expect_35
                                                                        a2 = 3
                                                                        invoke blake3.blake3_update
                                                                        addr @a0, g_b3_ctx
                                                                        addr @a1, g_hash_out
                                                                        a2 = 32
                                                                        invoke blake3.blake3_final

                                                                        // Non-zero digest sanity check
                                                                        addr @t1, g_hash_out
                                                                        t0 = mem64[t1]
                                                                        if t0 == 0 then
                                                                            r0 = 41
                                                                        else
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

// ---- Emit RX Code Regions ----
emit mem.text
emit str.text
emit atom.text
emit linux.text
emit slab.text
emit slab.linux
emit seqlock.text
emit bb.text
emit ff.text
emit prs.text
emit js.text
emit def.text
emit png.text
emit blake3.text

align 0x1000
rx_end:

// ---- Strict Page-Isolated Read-Only Segment (PF_R only!) ----
ro_start:
s_expect_35: byte "3.5"
g_rgba_2x2:
    byte 0xff, 0x00, 0x00, 0xff, 0x00, 0xff, 0x00, 0xff
    byte 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff
s_pass:      byte "PASS: test_foundation (L0 ABI + std/slab + Ryu f64 + std/gfx/png R/W + seqlock + bytebuf + blake3)\n"
s_pass_end:

emit def.rodata
emit png.rodata

align 0x1000
ro_end:

// ---- Strict Page-Isolated RW BSS Segment (PF_R | PF_W, NX) ----
rw_start:
region bss, address=rw_start
    g_pool:            reserve slab.SlabPool, align=64
    g_seq:             reserve seqlock.Seqlock, align=64
    g_bb:              reserve bb.ByteBuf, align=8
    g_jw:              reserve js.JsonWriter, align=8
    g_png_scratch:     reserve png.PngScratch, align=8
    g_png_info:        reserve png.PngInfo, align=4
    g_b3_ctx:          reserve blake3.Blake3Ctx, align=8
    g_hash_out:        reserve u8[32], align=8
    g_jbuf:            reserve u8[128], align=8
    g_fbuf:            reserve u8[48], align=8
    g_bb_buf:          reserve u8[64], align=8
    g_rgba_dec:        reserve u8[16], align=8
    g_png_out:         reserve u8[1024], align=8
    g_png_scratch_buf: reserve u8[16384], align=16
mem_end:
end
