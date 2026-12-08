// tests/test_image_io.asm — Dual-Arch Verification of M9c Production HDR & Lossless Image Codecs
//                           (QOI lossless encode+decode, OpenEXR 2.0 HALF f16 scanline, Radiance RGBE HDR)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_f64.asm" as math
import "std/math_f16.asm" as f16
import "std/fmt.asm" as fmt
import "std/ds/bytebuf.asm" as bb
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l6_io/io_util.asm" as iou
import "src/l6_io/codec/image_io.asm" as img

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3072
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(bb_qoi: u8[32], bb_exr: u8[32], bb_hdr: u8[32], qoi_len: u64, exr_len: u64, hdr_len: u64, dec_wh: u64, dec_err: i64, fail_rc: u64, cur_r: u64, cur_g: u64, cur_b: u64, cur_a: u64, row_y: u64, col_x: u64), align 16
            let src_buf @ abi.s0, dec_buf @ abi.s1, qoi_buf @ abi.s2, exr_buf @ abi.s3, hdr_buf @ abi.s4
            addr @src_buf, g_src
            addr @dec_buf, g_dec
            addr @qoi_buf, g_qoi
            addr @exr_buf, g_exr
            addr @hdr_buf, g_hdr

            t0 = 0
            mem64[stack + frame.fail_rc] = t0

            // ================================================================
            // 1. Synthesize rich 16x16 RGBA8 test image (1024 bytes):
            //    - (0,0) = black (0,0,0,255), (1,0) = white (255,255,255,255)
            //    - Rows 0..1 rest: flat run (40,120,200,255) -> QOI_OP_RUN
            //    - Rows 2..3: small diffs (+1,-1,+1) -> QOI_OP_DIFF
            //    - Rows 4..5: luma diffs (+12,+10,+8) -> QOI_OP_LUMA
            //    - Rows 6..7: 4-color palette repeats -> QOI_OP_RGB + QOI_OP_INDEX
            //    - Rows 8..11: smooth RGB gradient
            //    - Rows 12..15: varying alpha -> QOI_OP_RGBA
            // ================================================================

            // Pixel (0,0) = (0,0,0,255) -> LE u32 0xFF000000
            movi @t0, 0xFF000000
            mem32[src_buf + 0] = t0:32
            // Pixel (1,0) = (255,255,255,255) -> LE u32 0xFFFFFFFF
            movi @t0, 0xFFFFFFFF
            mem32[src_buf + 4] = t0:32

            // Pixels 2..31: flat run (R=40, G=120, B=200, A=255) -> 0xFFC87828
            t0 = 2
            while t0 <u 32 do
                t1 = t0
                t1 <<= 2
                movi @a0, 0xFFC87828
                mem32[src_buf + t1] = a0:32
                t0 += 1
            end

            // Pixels 32..63 (Rows 2..3): small diffs starting at (100, 100, 100, 255)
            t0 = 100
            mem64[stack + frame.cur_r] = t0
            mem64[stack + frame.cur_g] = t0
            mem64[stack + frame.cur_b] = t0
            t0 = 255
            mem64[stack + frame.cur_a] = t0
            t0 = 32
            while t0 <u 64 do
                a0 = mem64[stack + frame.cur_r]
                a1 = mem64[stack + frame.cur_g]
                a2 = mem64[stack + frame.cur_b]
                a3 = mem64[stack + frame.cur_a]

                t1 = a0
                a1 <<= 8
                t1 |= a1
                a2 <<= 16
                t1 |= a2
                a3 <<= 24
                t1 |= a3
                a0 = t0
                a0 <<= 2
                mem32[src_buf + a0] = t1:32

                t1 = mem64[stack + frame.cur_r]
                t1 += 1
                t1 &= 0xFF
                mem64[stack + frame.cur_r] = t1

                t1 = mem64[stack + frame.cur_g]
                t1 -= 1
                t1 &= 0xFF
                mem64[stack + frame.cur_g] = t1

                t1 = mem64[stack + frame.cur_b]
                t1 += 1
                t1 &= 0xFF
                mem64[stack + frame.cur_b] = t1

                t0 += 1
            end

            // Pixels 64..95 (Rows 4..5): luma diffs (+12, +10, +8) starting at (20, 10, 30, 255)
            t0 = 20
            mem64[stack + frame.cur_r] = t0
            t0 = 10
            mem64[stack + frame.cur_g] = t0
            t0 = 30
            mem64[stack + frame.cur_b] = t0
            t0 = 64
            while t0 <u 96 do
                a0 = mem64[stack + frame.cur_r]
                a1 = mem64[stack + frame.cur_g]
                a2 = mem64[stack + frame.cur_b]
                a3 = 255

                t1 = a0
                a1 <<= 8
                t1 |= a1
                a2 <<= 16
                t1 |= a2
                a3 <<= 24
                t1 |= a3
                a0 = t0
                a0 <<= 2
                mem32[src_buf + a0] = t1:32

                t1 = mem64[stack + frame.cur_r]
                t1 += 12
                t1 &= 0xFF
                mem64[stack + frame.cur_r] = t1

                t1 = mem64[stack + frame.cur_g]
                t1 += 10
                t1 &= 0xFF
                mem64[stack + frame.cur_g] = t1

                t1 = mem64[stack + frame.cur_b]
                t1 += 8
                t1 &= 0xFF
                mem64[stack + frame.cur_b] = t1

                t0 += 1
            end

            // Pixels 96..127 (Rows 6..7): 4-color palette repeats (QOI_OP_RGB + QOI_OP_INDEX)
            t0 = 96
            while t0 <u 128 do
                t1 = t0
                t1 &= 3
                if t1 == 0 then
                    movi @a0, 0xFF0A0AFA            // (250, 10, 10, 255)
                elseif t1 == 1 then
                    movi @a0, 0xFF0AFA0A            // (10, 250, 10, 255)
                elseif t1 == 2 then
                    movi @a0, 0xFFFA0A0A            // (10, 10, 250, 255)
                else
                    movi @a0, 0xFF0AFAFA            // (250, 250, 10, 255)
                end
                t1 = t0
                t1 <<= 2
                mem32[src_buf + t1] = a0:32
                t0 += 1
            end

            // Rows 8..11: smooth RGB gradient
            t0 = 8
            mem64[stack + frame.row_y] = t0
            while t0 <u 12 do
                t1 = 0
                mem64[stack + frame.col_x] = t1
                while t1 <u 16 do
                    // r = x*16, g = y*16, b = (x+y)*8, a = 255
                    a0 = t1
                    a0 <<= 4
                    a0 &= 0xFF

                    a1 = t0
                    a1 <<= 4
                    a1 &= 0xFF

                    a2 = t1
                    a2 += t0
                    a2 <<= 3
                    a2 &= 0xFF

                    a3 = 255
                    a1 <<= 8
                    a0 |= a1
                    a2 <<= 16
                    a0 |= a2
                    a3 <<= 24
                    a0 |= a3

                    a1 = t0
                    a1 <<= 4
                    a1 += t1
                    a1 <<= 2
                    mem32[src_buf + a1] = a0:32

                    t1 = mem64[stack + frame.col_x]
                    t1 += 1
                    mem64[stack + frame.col_x] = t1
                    t0 = mem64[stack + frame.row_y]
                end
                t0 = mem64[stack + frame.row_y]
                t0 += 1
                mem64[stack + frame.row_y] = t0
            end

            // Rows 12..15: varying alpha -> QOI_OP_RGBA
            t0 = 12
            mem64[stack + frame.row_y] = t0
            while t0 <u 16 do
                t1 = 0
                mem64[stack + frame.col_x] = t1
                while t1 <u 16 do
                    // r = (x*17)&255, g = (y*23)&255, b = ((x^y)*15)&255, a = (x*16+y)&255
                    a0 = t1
                    a0 <<= 4
                    a0 += t1
                    a0 &= 0xFF

                    a1 = t0
                    a1 <<= 4
                    a2 = t0
                    a2 <<= 3
                    a1 += a2
                    a1 -= t0
                    a1 &= 0xFF

                    a2 = t1
                    a2 ^= t0
                    a3 = a2
                    a3 <<= 4
                    a3 -= a2
                    a3 &= 0xFF          // b

                    a2 = t1
                    a2 <<= 4
                    a2 += t0
                    a2 &= 0xFF          // a

                    a1 <<= 8
                    a0 |= a1
                    a3 <<= 16
                    a0 |= a3
                    a2 <<= 24
                    a0 |= a2

                    a1 = t0
                    a1 <<= 4
                    a1 += t1
                    a1 <<= 2
                    mem32[src_buf + a1] = a0:32

                    t1 = mem64[stack + frame.col_x]
                    t1 += 1
                    mem64[stack + frame.col_x] = t1
                    t0 = mem64[stack + frame.row_y]
                end
                t0 = mem64[stack + frame.row_y]
                t0 += 1
                mem64[stack + frame.row_y] = t0
            end

            // ================================================================
            // 2. QOI Encode + Decode Round-Trip + Bad-Magic & Truncation Reject
            // ================================================================
            addr_stack @a0, frame.bb_qoi
            a1 = qoi_buf
            movi @a2, 8192
            invoke bb.init

            a0 = src_buf
            a1 = 16
            a2 = 16
            addr_stack @a3, frame.bb_qoi
            invoke img.qoi_encode_rgba8
            if r0 ~= abi0.REGI_OK then
                t0 = 1
                mem64[stack + frame.fail_rc] = t0
            end

            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                addr_stack @a0, frame.bb_qoi
                invoke bb.len
                mem64[stack + frame.qoi_len] = r0

                // Verify magic "qoif", channels=4, colorspace=0, valid compression (< 1024 B)
                t0 = mem32[qoi_buf + 0]
                movi @t1, img.QOI_MAGIC_LE
                a0 = mem64[stack + frame.qoi_len]
                a1 = mem8[qoi_buf + 12]
                a2 = mem8[qoi_buf + 13]
                if t0 ~= t1 then
                    t0 = 2
                    mem64[stack + frame.fail_rc] = t0
                elseif a0 <u 22 then
                    t0 = 3
                    mem64[stack + frame.fail_rc] = t0
                elseif a0 >=u 1024 then
                    t0 = 4
                    mem64[stack + frame.fail_rc] = t0
                elseif a1 ~= 4 then
                    t0 = 5
                    mem64[stack + frame.fail_rc] = t0
                elseif a2 ~= 0 then
                    t0 = 6
                    mem64[stack + frame.fail_rc] = t0
                end
            end

            // Decode QOI back to g_dec and verify BIT-EXACT 1024-byte match
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                a0 = dec_buf
                movi @a1, 1024
                invoke mem.zero

                a0 = qoi_buf
                a1 = mem64[stack + frame.qoi_len]
                a2 = dec_buf
                a3 = 256
                invoke img.qoi_decode_rgba8
                mem64[stack + frame.dec_wh] = r0
                mem64[stack + frame.dec_err] = r1

                t0 = mem64[stack + frame.dec_err]
                t1 = mem64[stack + frame.dec_wh]
                movi @a2, 0x0000001000000010        // (16 << 32) | 16
                if t0 ~= abi0.REGI_OK then
                    t0 = 7
                    mem64[stack + frame.fail_rc] = t0
                elseif t1 ~= a2 then
                    t0 = 8
                    mem64[stack + frame.fail_rc] = t0
                else
                    a0 = src_buf
                    a1 = dec_buf
                    movi @a2, 1024
                    invoke mem.eq
                    if r0 ~= 1 then
                        t0 = 9
                        mem64[stack + frame.fail_rc] = t0
                    end
                end
            end

            // Verify bad-magic rejection
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                t0 = 0x58                           // 'X' instead of 'q'
                mem8[qoi_buf + 0] = t0
                a0 = qoi_buf
                a1 = mem64[stack + frame.qoi_len]
                a2 = dec_buf
                a3 = 256
                invoke img.qoi_decode_rgba8
                t1 = r1
                // Restore 'q'
                t0 = 0x71
                mem8[qoi_buf + 0] = t0
                t0 = abi0.REGI_ERR_INVAL
                if t1 ~= t0 then
                    t0 = 10
                    mem64[stack + frame.fail_rc] = t0
                end
            end

            // Verify truncated-stream rejection
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                a0 = qoi_buf
                a1 = mem64[stack + frame.qoi_len]
                a1 -= 10
                a2 = dec_buf
                a3 = 256
                invoke img.qoi_decode_rgba8
                t1 = r1
                t0 = abi0.REGI_ERR_INVAL
                if t1 ~= t0 then
                    t0 = 11
                    mem64[stack + frame.fail_rc] = t0
                end
            end

            // ================================================================
            // 3. OpenEXR 2.0 HALF-float (f16) Scanline Encoder
            // ================================================================
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                addr_stack @a0, frame.bb_exr
                a1 = exr_buf
                movi @a2, 8192
                invoke bb.init

                a0 = src_buf
                a1 = 16
                a2 = 16
                addr_stack @a3, frame.bb_exr
                invoke img.exr_encode_rgba8
                if r0 ~= abi0.REGI_OK then
                    t0 = 12
                    mem64[stack + frame.fail_rc] = t0
                end
            end

            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                addr_stack @a0, frame.bb_exr
                invoke bb.len
                mem64[stack + frame.exr_len] = r0

                // Expected size: 331 (header) + 128 (offset table) + 16*136 (scanlines) = 2635
                t0 = mem64[stack + frame.exr_len]
                movi @t1, 2635
                if t0 ~= t1 then
                    t0 = 13
                    mem64[stack + frame.fail_rc] = t0
                else
                    // Magic 0x01312F76 and Version 2
                    t0 = mem32[exr_buf + 0]
                    movi @t1, img.EXR_MAGIC_LE
                    a0 = mem32[exr_buf + 4]
                    if t0 ~= t1 then
                        t0 = 14
                        mem64[stack + frame.fail_rc] = t0
                    elseif a0 ~= 2 then
                        t0 = 15
                        mem64[stack + frame.fail_rc] = t0
                    end
                end
            end

            // Verify "channels\0" at +8 and "dataWindow\0" at +130
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                a0 = exr_buf
                a0 += 8
                addr @a1, s_exp_channels
                a2 = 9
                invoke mem.eq
                if r0 ~= 1 then
                    t0 = 16
                    mem64[stack + frame.fail_rc] = t0
                end
            end

            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                a0 = exr_buf
                a0 += 130
                addr @a1, s_exp_datawin
                a2 = 11
                invoke mem.eq
                if r0 ~= 1 then
                    t0 = 17
                    mem64[stack + frame.fail_rc] = t0
                end
            end

            // Verify scanline offset table entry 0 (+331) -> 459 -> y == 0, data_size == 128, exact HALF f16 payload
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                a0 = exr_buf
                a0 += 331
                t0 = mem64[a0]
                movi @t1, 459
                if t0 ~= t1 then
                    t0 = 18
                    mem64[stack + frame.fail_rc] = t0
                else
                    a0 = exr_buf
                    a0 += t0
                    a1 = mem32[a0 + 0]              // y == 0
                    a2 = mem32[a0 + 4]              // data_size == 16 * 8 = 128
                    if a1 ~= 0 then
                        t0 = 19
                        mem64[stack + frame.fail_rc] = t0
                    elseif a2 ~= 128 then
                        t0 = 20
                        mem64[stack + frame.fail_rc] = t0
                    else
                        // Planar A[16] at +8, B[16] at +40, G[16] at +72, R[16] at +104
                        // Pixel (0,0) = (0,0,0,255): A[0] == 0x3C00 (1.0h), R[0] == 0x0000 (0.0h)
                        // Pixel (1,0) = (255,255,255,255): R[1] == 0x3C00 (1.0h)
                        t0 = mem16[a0 + 8]          // A[0]
                        t1 = mem16[a0 + 104]        // R[0]
                        a3 = mem16[a0 + 106]        // R[1]
                        movi @a1, 0x3C00
                        if t0 ~= a1 then
                            t0 = 21
                            mem64[stack + frame.fail_rc] = t0
                        elseif t1 ~= 0 then
                            t0 = 22
                            mem64[stack + frame.fail_rc] = t0
                        elseif a3 ~= a1 then
                            t0 = 23
                            mem64[stack + frame.fail_rc] = t0
                        end
                    end
                end
            end

            // Verify last scanline offset table entry 15 (+331 + 120 = +451) lands on y == 15, data_size == 128
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                a0 = exr_buf
                a0 += 451
                t0 = mem64[a0]
                a0 = exr_buf
                a0 += t0
                a1 = mem32[a0 + 0]
                a2 = mem32[a0 + 4]
                if a1 ~= 15 then
                    t0 = 24
                    mem64[stack + frame.fail_rc] = t0
                elseif a2 ~= 128 then
                    t0 = 25
                    mem64[stack + frame.fail_rc] = t0
                end
            end

            // ================================================================
            // 4. Radiance RGBE HDR Encoder
            // ================================================================
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                addr_stack @a0, frame.bb_hdr
                a1 = hdr_buf
                movi @a2, 8192
                invoke bb.init

                a0 = src_buf
                a1 = 16
                a2 = 16
                addr_stack @a3, frame.bb_hdr
                invoke img.hdr_encode_rgba8
                if r0 ~= abi0.REGI_OK then
                    t0 = 26
                    mem64[stack + frame.fail_rc] = t0
                end
            end

            // Verify header "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 16 +X 16\n" (47 B) + 1024 B payload = 1071 B
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                addr_stack @a0, frame.bb_hdr
                invoke bb.len
                mem64[stack + frame.hdr_len] = r0

                t0 = mem64[stack + frame.hdr_len]
                movi @t1, 1071
                if t0 ~= t1 then
                    t0 = 27
                    mem64[stack + frame.fail_rc] = t0
                else
                    a0 = hdr_buf
                    addr @a1, s_exp_hdr
                    addr @a2, s_exp_hdr_end
                    a2 -= a1
                    invoke mem.eq
                    if r0 ~= 1 then
                        t0 = 28
                        mem64[stack + frame.fail_rc] = t0
                    else
                        // Pixel (0,0) black -> (0,0,0,0); Pixel (1,0) white -> (128,128,128,129) = 0x81808080
                        a1 = hdr_buf
                        a1 += 47
                        t0 = mem32[a1 + 0]
                        t1 = mem32[a1 + 4]
                        movi @a0, 0x81808080
                        if t0 ~= 0 then
                            t0 = 29
                            mem64[stack + frame.fail_rc] = t0
                        elseif t1 ~= a0 then
                            t0 = 30
                            mem64[stack + frame.fail_rc] = t0
                        end
                    end
                end
            end

            // Print PASS banner on success
            t0 = mem64[stack + frame.fail_rc]
            if t0 == 0 then
                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            else
                r0 = t0
            end
        end
        ret
    end

emit mem.text
emit math.text
emit f16.text
emit fmt.text
emit bb.text
emit linux.text
emit fm.text
emit iou.text
emit img.text

align 0x1000
rx_end:

ro_start:
s_pass:
    byte "PASS: test_image_io (QOI 16x16 lossless 1024/1024 bit-exact + bad-magic/trunc reject, OpenEXR 2.0 HALF f16 scanline, Radiance RGBE HDR 1024B)\n"
s_pass_end:

s_exp_channels:
    byte "channels", 0
s_exp_datawin:
    byte "dataWindow", 0
s_exp_hdr:
    byte "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 16 +X 16\n"
s_exp_hdr_end:

emit math.rodata
emit img.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_src: reserve u8[1024], align=64
    g_dec: reserve u8[1024], align=64
    g_qoi: reserve u8[8192], align=64
    g_exr: reserve u8[8192], align=64
    g_hdr: reserve u8[8192], align=64
mem_end:
end
