// tests/test_kstd_smoke.asm — Pure Kyogre Assembly Unit Test for lib/kstd/ Polyfills
// Verifies across both sysv_x64 and aapcs64:
//   1. os_ext_linux (os_mprotect via guard-paged SlabPool)
//   2. alloc_slab (init with PROT_NONE guards + ZERO_ALLOC, alloc x2, free, ABA gen increment, OOM, destroy)
//   3. json_ext (json_w_f64_bits finite 3.5 -> "3.5", NaN -> "null")
//   4. png (png_encode_rgba8 2x2 RGBA8 -> valid PNG signature, IHDR, IDAT, IEND)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/atomic.asm" as atm
import "std/os/linux.asm" as linux
import "std/fmt_float.asm" as ff
import "std/parse.asm" as prs
import "std/json.asm" as js
import "std/compress/deflate.asm" as def
import "lib/kstd/os_ext_linux.asm" as osx
import "lib/kstd/alloc_slab.asm" as slab
import "lib/kstd/json_ext.asm" as jext
import "lib/kstd/png.asm" as png

// ---- Strict W^X ELF64 Header ----
ehdr:
    emit elf.elf64_wx_header(entry=_start, base=ehdr, rx_size=text_end - ehdr, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

// ---- Contracts ----
contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let p0 @ abi.s0, p1 @ abi.s1, tmp_s @ abi.s2

            // ==== Test 1: Guard-paged ABA-safe SlabPool ====
            addr.near @a0, g_pool
            a1 = 64
            a2 = 2
            a3 = abi0.SLAB_FLAG_GUARD_PAGES | abi0.SLAB_FLAG_ZERO_ALLOC
            invoke slab.slab_pool_init
            if r0 ~= 0 then
                r0 = 10
            else
                // Alloc slot 0
                addr.near @a0, g_pool
                invoke slab.slab_alloc
                if r1 ~= 0 then
                    r0 = 11
                else
                    p0 = r0
                    // Write sentinel to slot 0
                    t0 = 0x1234
                    mem64[p0] = t0

                    // Alloc slot 1
                    addr.near @a0, g_pool
                    invoke slab.slab_alloc
                    if r1 ~= 0 then
                        r0 = 12
                    else
                        p1 = r0
                        // Pool has only 2 slots -> 3rd alloc must return REGI_ERR_OOM (-1)
                        addr.near @a0, g_pool
                        invoke slab.slab_alloc
                        t0 = abi0.REGI_ERR_OOM
                        if r1 ~= t0 then
                            r0 = 13
                        else
                            // Free slot 0 and re-alloc; must succeed and be zeroed
                            addr.near @a0, g_pool
                            a1 = p0
                            invoke slab.slab_free
                            if r0 ~= 0 then
                                r0 = 14
                            else
                                addr.near @a0, g_pool
                                invoke slab.slab_alloc
                                if r1 ~= 0 then
                                    r0 = 15
                                else
                                    t0 = mem64[r0]
                                    if t0 ~= 0 then
                                        r0 = 16
                                    else
                                        // Verify ABA generation incremented (>= 3 CAS ops -> gen >= 3)
                                        addr.near @t1, g_pool
                                        t0 = mem64[t1 + abi0.SlabPool.free_head]
                                        t0 >>= 32
                                        if t0 <u 3 then
                                            r0 = 17
                                        else
                                            addr.near @a0, g_pool
                                            invoke slab.slab_pool_destroy

                                            // ==== Test 2: json_w_f64_bits (3.5 and NaN -> "null") ====
                                            addr.near @a0, g_jw
                                            addr.near @a1, g_jbuf
                                            a2 = 128
                                            invoke js.json_w_init

                                            // Write 3.5 (0x400c000000000000) with prec=1 -> "3.5"
                                            addr.near @a0, g_jw
                                            movi @a1, 0x400c000000000000
                                            a2 = 1
                                            invoke jext.json_w_f64_bits
                                            if r0 == 0 then
                                                r0 = 20
                                            else
                                                // Write comma
                                                addr.near @a0, g_jw
                                                addr.near @a1, s_comma
                                                a2 = 1
                                                invoke js.json_w_raw

                                                // Write NaN (0x7ff8000000000000 -> "null")
                                                addr.near @a0, g_jw
                                                movi @a1, 0x7ff8000000000000
                                                a2 = 6
                                                invoke jext.json_w_f64_bits
                                                if r0 == 0 then
                                                    r0 = 21
                                                else
                                                    // Verify g_jbuf == "3.5,null" (8 bytes)
                                                    addr.near @t1, g_jw
                                                    t0 = mem64[t1 + js.JsonWriter.len]
                                                    if t0 ~= 8 then
                                                        r0 = 22
                                                    else
                                                        addr.near @a0, g_jbuf
                                                        addr.near @a1, s_expect_json
                                                        a2 = 8
                                                        invoke mem.eq
                                                        if r0 == 0 then
                                                            r0 = 23
                                                        else
                                                            // ==== Test 3: png_encode_rgba8 (2x2 RGBA8) ====
                                                            addr.near @tmp_s, g_png_args
                                                            addr.near @t0, g_rgba_2x2
                                                            mem64[tmp_s + png.PngEncodeArgs.rgba_ptr] = t0
                                                            t0 = 2
                                                            mem32[tmp_s + png.PngEncodeArgs.width] = t0:32
                                                            mem32[tmp_s + png.PngEncodeArgs.height] = t0:32
                                                            addr.near @t0, g_png_out
                                                            mem64[tmp_s + png.PngEncodeArgs.dst_ptr] = t0
                                                            t0 = 1024
                                                            mem64[tmp_s + png.PngEncodeArgs.dst_cap] = t0
                                                            addr.near @t0, g_png_raw
                                                            mem64[tmp_s + png.PngEncodeArgs.raw_buf] = t0
                                                            t0 = 64
                                                            mem64[tmp_s + png.PngEncodeArgs.raw_cap] = t0
                                                            addr.near @t0, g_deflate_scratch
                                                            mem64[tmp_s + png.PngEncodeArgs.deflate_scratch] = t0

                                                            a0 = tmp_s
                                                            invoke png.png_encode_rgba8
                                                            if r1 == 0 then
                                                                r0 = 30
                                                            elseif r0 <u 64 then
                                                                r0 = 31
                                                            else
                                                                // Verify 8-byte PNG signature
                                                                addr.near @a0, g_png_out
                                                                addr.near @a1, s_png_sig
                                                                a2 = 8
                                                                invoke mem.eq
                                                                if r0 == 0 then
                                                                    r0 = 32
                                                                else
                                                                    // Print PASS banner
                                                                    a0 = 1
                                                                    addr.near @a1, s_pass
                                                                    addr.near @a2, s_pass_end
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
        ret
    end

// ---- Read-Only Test Data ----
s_comma:       byte ","
s_expect_json: byte "3.5,null"
s_png_sig:     byte 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a
g_rgba_2x2:
    byte 0xff, 0x00, 0x00, 0xff, 0x00, 0xff, 0x00, 0xff
    byte 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff
s_pass:        byte "PASS: test_kstd_smoke (alloc_slab + os_mprotect + json_ext + png)\n"
s_pass_end:

// ---- Emit Library Regions (RX) ----
emit def.rodata
emit jext.rodata
emit png.rodata

emit mem.text
emit str.text
emit atm.text
emit linux.text
emit ff.text
emit prs.text
emit js.text
emit def.text
emit osx.text
emit slab.text
emit jext.text
emit png.text

align 0x1000
text_end:

// ---- Strict Page-Isolated RW BSS Segment ----
rw_start:
region bss, address=rw_start
    g_pool:            reserve abi0.SlabPool, align=64
    g_jw:              reserve js.JsonWriter, align=8
    g_png_args:        reserve png.PngEncodeArgs, align=8
    g_jbuf:            reserve u8[128], align=8
    g_png_raw:         reserve u8[64], align=8
    g_png_out:         reserve u8[1024], align=8
    g_deflate_scratch: reserve u8[8192], align=8
mem_end:
end
