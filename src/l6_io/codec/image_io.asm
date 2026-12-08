// src/l6_io/codec/image_io.asm — Layer 6: Production HDR & Lossless Image Codecs
//   1. QOI (Quite OK Image) lossless RGBA8 encoder & decoder (all 6 opcodes)
//   2. OpenEXR 2.0 HALF-float (f16) single-part scanline encoder (planar A, B, G, R)
//   3. Radiance RGBE (.hdr) shared-exponent HDR encoder
//
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/math_f16.asm,
//               std/mem.asm, std/fmt.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "std/math_f16.asm" as f16
import "std/mem.asm" as mem
import "std/fmt.asm" as fmt
import "std/ds/bytebuf.asm" as bb

if_arch x86
    bits 64
end

// ---- Format Magic Constants ----
QOI_MAGIC_BE        = 0x716F6966        // "qoif" big-endian
QOI_MAGIC_LE        = 0x66696F71        // "qoif" little-endian
QOI_OP_INDEX        = 0x00
QOI_OP_DIFF         = 0x40
QOI_OP_LUMA         = 0x80
QOI_OP_RUN          = 0xC0
QOI_OP_RGB          = 0xFE
QOI_OP_RGBA         = 0xFF

EXR_MAGIC_LE        = 0x01312F76        // OpenEXR 2.0 magic: 76 2F 31 01
EXR_VERSION         = 2

// ---- Portable Contracts ----

// qoi_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract qoi_encode_rgba8
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

// qoi_decode_rgba8(arg0=*u8 data, arg1=len, arg2=*u8 out_rgba8, arg3=max_pixels) -> (ret0=w_h_packed, ret1=REGI_OK|err)
contract qoi_decode_rgba8
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

// exr_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract exr_encode_rgba8
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// hdr_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract hdr_encode_rgba8
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// Internal decimal formatting helper: _img_push_u64_dec(arg0=*ByteBuf, arg1=val) -> ret0=1 ok / 0 fail
contract _img_push_u64_dec
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

// ============================================================================
// Read-Only Data
// ============================================================================

region rodata

// ---- OpenEXR 2.0 Static Header Segments ----

s_exr_hdr_pre:
    dword EXR_MAGIC_LE                  // +0  76 2F 31 01
    dword EXR_VERSION                   // +4  version 2, single-part scanline

    // Attribute: channels (chlist, 73 bytes: A, B, G, R in alphabetical order + NUL)
    byte "channels", 0
    byte "chlist", 0
    dword 73
    // Channel A: name="A\0"(2B), pixel_type=1 HALF(4B), pLinear=0(1B), pad(3B), xSamp=1(4B), ySamp=1(4B)
    byte "A", 0
    dword 1
    byte 0, 0, 0, 0
    dword 1
    dword 1
    // Channel B
    byte "B", 0
    dword 1
    byte 0, 0, 0, 0
    dword 1
    dword 1
    // Channel G
    byte "G", 0
    dword 1
    byte 0, 0, 0, 0
    dword 1
    dword 1
    // Channel R
    byte "R", 0
    dword 1
    byte 0, 0, 0, 0
    dword 1
    dword 1
    // End of chlist
    byte 0

    // Attribute: compression (compression, 1 byte: 0 = NO_COMPRESSION)
    byte "compression", 0
    byte "compression", 0
    dword 1
    byte 0

    // Attribute: dataWindow header (box2i, 16 bytes follow)
    byte "dataWindow", 0
    byte "box2i", 0
    dword 16
s_exr_hdr_pre_end:

s_exr_hdr_mid:
    // Attribute: displayWindow header (box2i, 16 bytes follow)
    byte "displayWindow", 0
    byte "box2i", 0
    dword 16
s_exr_hdr_mid_end:

s_exr_hdr_post:
    // Attribute: lineOrder (lineOrder, 1 byte: 0 = INCREASING_Y)
    byte "lineOrder", 0
    byte "lineOrder", 0
    dword 1
    byte 0

    // Attribute: pixelAspectRatio (float, 4 bytes: 1.0f = 0x3F800000)
    byte "pixelAspectRatio", 0
    byte "float", 0
    dword 4
    dword 0x3F800000

    // Attribute: screenWindowCenter (v2f, 8 bytes: 0.0f, 0.0f)
    byte "screenWindowCenter", 0
    byte "v2f", 0
    dword 8
    dword 0
    dword 0

    // Attribute: screenWindowWidth (float, 4 bytes: 1.0f = 0x3F800000)
    byte "screenWindowWidth", 0
    byte "float", 0
    dword 4
    dword 0x3F800000

    // End of header null byte
    byte 0
s_exr_hdr_post_end:

// ---- Radiance RGBE HDR Static Header Strings ----

s_hdr_pre:
    byte "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y "
s_hdr_pre_end:

s_hdr_mid:
    byte " +X "
s_hdr_mid_end:

end

// ============================================================================
// Portable Dual-Arch Implementation
// ============================================================================

region text

// ---- Internal Helper: _img_push_u64_dec ----

align 4
_img_push_u64_dec:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, locals(dbuf: u8[32]), align 16
            let outb @ abi.s0
            outb = a0
            a2 = a1
            addr_stack @a0, frame.dbuf
            a1 = 30
            invoke fmt.u64_dec
            if r1 == 0 then
                r0 = 0
            else
                a2 = r0
                a0 = outb
                addr_stack @a1, frame.dbuf
                invoke bb.bb_push_bytes
            end
        end
        ret
    end

// ============================================================================
// 1. QOI (Quite OK Image) Lossless RGBA8 Encoder & Decoder
// ============================================================================

// qoi_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
qoi_encode_rgba8:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(idx_tbl: u8[256], total_px: u64, last_px: u64, px_i: u64, run_cnt: u64, cur_px: u64, prev_px: u64, cur_r: u64, cur_g: u64, cur_b: u64, cur_a: u64, dr_u: u64, dg_u: u64, db_u: u64, hash_i: u64, luma_b2: u64), align 16
            let src_p @ abi.s0, img_w @ abi.s1, img_h @ abi.s2, out_b @ abi.s3, err_st @ abi.s4
            src_p = a0
            img_w = a1
            img_h = a2
            out_b = a3
            err_st = abi0.REGI_ERR_INVAL

            // Validate pointers & u32 non-zero dimensions
            a2 = 1
            if src_p == 0 then
                a2 = 0
            elseif out_b == 0 then
                a2 = 0
            elseif img_w == 0 then
                a2 = 0
            elseif img_h == 0 then
                a2 = 0
            else
                movi @t0, 0xFFFFFFFF
                if img_w >u t0 then
                    a2 = 0
                elseif img_h >u t0 then
                    a2 = 0
                end
            end

            if a2 ~= 0 then
                t0 = img_w
                t0 *= img_h
                mem64[stack + frame.total_px] = t0
                t0 -= 1
                mem64[stack + frame.last_px] = t0

                // Zero 64-entry running pixel table (256 bytes)
                addr_stack @a0, frame.idx_tbl
                a1 = 256
                invoke mem.zero

                // Emit 14-byte big-endian QOI header: "qoif", w, h, channels=4, colorspace=0
                a0 = out_b
                movi @a1, QOI_MAGIC_BE
                invoke bb.bb_push_u32_be

                a0 = out_b
                a1 = img_w
                invoke bb.bb_push_u32_be

                a0 = out_b
                a1 = img_h
                invoke bb.bb_push_u32_be

                a0 = out_b
                a1 = 4
                invoke bb.bb_push_u8

                a0 = out_b
                a1 = 0
                invoke bb.bb_push_u8

                // Initial state: prev = (0, 0, 0, 255) -> LE u32 0xFF000000, run = 0
                movi @t0, 0xFF000000
                mem64[stack + frame.prev_px] = t0
                t0 = 0
                mem64[stack + frame.run_cnt] = t0
                mem64[stack + frame.px_i] = t0

                t0 = mem64[stack + frame.px_i]
                t1 = mem64[stack + frame.total_px]
                while t0 <u t1 do
                    t0 = mem32[src_p]
                    mem64[stack + frame.cur_px] = t0
                    t1 = mem64[stack + frame.prev_px]

                    if t0 == t1 then
                        t0 = mem64[stack + frame.run_cnt]
                        t0 += 1
                        mem64[stack + frame.run_cnt] = t0

                        t1 = mem64[stack + frame.px_i]
                        a2 = mem64[stack + frame.last_px]
                        a3 = 0
                        if t0 == 62 then
                            a3 = 1
                        elseif t1 == a2 then
                            a3 = 1
                        end

                        if a3 ~= 0 then
                            t0 -= 1
                            t0 |= QOI_OP_RUN
                            a0 = out_b
                            a1 = t0
                            invoke bb.bb_push_u8
                            t0 = 0
                            mem64[stack + frame.run_cnt] = t0
                        end
                    else
                        // Flush pending run before encoding new pixel
                        t0 = mem64[stack + frame.run_cnt]
                        if t0 ~= 0 then
                            t0 -= 1
                            t0 |= QOI_OP_RUN
                            a0 = out_b
                            a1 = t0
                            invoke bb.bb_push_u8
                            t0 = 0
                            mem64[stack + frame.run_cnt] = t0
                        end

                        // Unpack cur_px into cur_r, cur_g, cur_b, cur_a
                        t0 = mem64[stack + frame.cur_px]
                        t1 = t0
                        t1 &= 0xFF
                        mem64[stack + frame.cur_r] = t1

                        t1 = t0
                        t1 >>= 8
                        t1 &= 0xFF
                        mem64[stack + frame.cur_g] = t1

                        t1 = t0
                        t1 >>= 16
                        t1 &= 0xFF
                        mem64[stack + frame.cur_b] = t1

                        t1 = t0
                        t1 >>= 24
                        t1 &= 0xFF
                        mem64[stack + frame.cur_a] = t1

                        // hash = (r*3 + g*5 + b*7 + a*11) & 63
                        t0 = mem64[stack + frame.cur_r]
                        t1 = t0
                        t1 <<= 1
                        t1 += t0            // r*3

                        t0 = mem64[stack + frame.cur_g]
                        a2 = t0
                        a2 <<= 2
                        a2 += t0            // g*5
                        t1 += a2

                        t0 = mem64[stack + frame.cur_b]
                        a2 = t0
                        a2 <<= 3
                        a2 -= t0            // b*7
                        t1 += a2

                        t0 = mem64[stack + frame.cur_a]
                        a2 = t0
                        a2 <<= 3
                        a3 = t0
                        a3 <<= 1
                        a2 += a3
                        a2 += t0            // a*11
                        t1 += a2
                        t1 &= 63
                        mem64[stack + frame.hash_i] = t1

                        // Look up idx_tbl[hash_i]
                        addr_stack @a2, frame.idx_tbl
                        t0 = t1
                        t0 <<= 2
                        a2 += t0
                        t0 = mem32[a2]
                        t1 = mem64[stack + frame.cur_px]

                        if t0 == t1 then
                            // QOI_OP_INDEX
                            a0 = out_b
                            a1 = mem64[stack + frame.hash_i]
                            invoke bb.bb_push_u8
                        else
                            // Store pixel in hash table
                            mem32[a2] = t1:32

                            // Compare alpha against prev_a
                            t0 = mem64[stack + frame.prev_px]
                            t1 = t0
                            t1 >>= 24
                            t1 &= 0xFF
                            a2 = mem64[stack + frame.cur_a]

                            if a2 == t1 then
                                // Compute 8-bit modular channel deltas (dr, dg, db)
                                t1 = t0
                                t1 &= 0xFF
                                a2 = mem64[stack + frame.cur_r]
                                a2 -= t1
                                a2 &= 0xFF
                                mem64[stack + frame.dr_u] = a2

                                t1 = t0
                                t1 >>= 8
                                t1 &= 0xFF
                                a2 = mem64[stack + frame.cur_g]
                                a2 -= t1
                                a2 &= 0xFF
                                mem64[stack + frame.dg_u] = a2

                                t1 = t0
                                t1 >>= 16
                                t1 &= 0xFF
                                a2 = mem64[stack + frame.cur_b]
                                a2 -= t1
                                a2 &= 0xFF
                                mem64[stack + frame.db_u] = a2

                                // Check QOI_OP_DIFF: dr, dg, db in [-2..1] <=> (d + 2) & 0xFF <=u 3
                                t0 = mem64[stack + frame.dr_u]
                                t0 += 2
                                t0 &= 0xFF
                                t1 = mem64[stack + frame.dg_u]
                                t1 += 2
                                t1 &= 0xFF
                                a2 = mem64[stack + frame.db_u]
                                a2 += 2
                                a2 &= 0xFF

                                a3 = 0
                                if t0 <=u 3 then
                                    if t1 <=u 3 then
                                        if a2 <=u 3 then
                                            a3 = 1
                                        end
                                    end
                                end

                                if a3 ~= 0 then
                                    t0 <<= 4
                                    t1 <<= 2
                                    t0 |= t1
                                    t0 |= a2
                                    t0 |= QOI_OP_DIFF
                                    a0 = out_b
                                    a1 = t0
                                    invoke bb.bb_push_u8
                                else
                                    // Check QOI_OP_LUMA: dg in [-32..31], (dr-dg),(db-dg) in [-8..7]
                                    t0 = mem64[stack + frame.dg_u]
                                    t1 = t0
                                    t1 += 32
                                    t1 &= 0xFF          // dg_off

                                    a2 = mem64[stack + frame.dr_u]
                                    a2 -= t0
                                    a2 += 8
                                    a2 &= 0xFF          // dr_dg_off

                                    a3 = mem64[stack + frame.db_u]
                                    a3 -= t0
                                    a3 += 8
                                    a3 &= 0xFF          // db_dg_off

                                    t0 = 0
                                    if t1 <=u 63 then
                                        if a2 <=u 15 then
                                            if a3 <=u 15 then
                                                t0 = 1
                                            end
                                        end
                                    end

                                    if t0 ~= 0 then
                                        a2 <<= 4
                                        a2 |= a3
                                        mem64[stack + frame.luma_b2] = a2
                                        t1 |= QOI_OP_LUMA
                                        a0 = out_b
                                        a1 = t1
                                        invoke bb.bb_push_u8
                                        a0 = out_b
                                        a1 = mem64[stack + frame.luma_b2]
                                        invoke bb.bb_push_u8
                                    else
                                        // QOI_OP_RGB
                                        a0 = out_b
                                        a1 = QOI_OP_RGB
                                        invoke bb.bb_push_u8
                                        a0 = out_b
                                        a1 = mem64[stack + frame.cur_r]
                                        invoke bb.bb_push_u8
                                        a0 = out_b
                                        a1 = mem64[stack + frame.cur_g]
                                        invoke bb.bb_push_u8
                                        a0 = out_b
                                        a1 = mem64[stack + frame.cur_b]
                                        invoke bb.bb_push_u8
                                    end
                                end
                            else
                                // QOI_OP_RGBA
                                a0 = out_b
                                a1 = QOI_OP_RGBA
                                invoke bb.bb_push_u8
                                a0 = out_b
                                a1 = mem64[stack + frame.cur_r]
                                invoke bb.bb_push_u8
                                a0 = out_b
                                a1 = mem64[stack + frame.cur_g]
                                invoke bb.bb_push_u8
                                a0 = out_b
                                a1 = mem64[stack + frame.cur_b]
                                invoke bb.bb_push_u8
                                a0 = out_b
                                a1 = mem64[stack + frame.cur_a]
                                invoke bb.bb_push_u8
                            end
                        end

                        t0 = mem64[stack + frame.cur_px]
                        mem64[stack + frame.prev_px] = t0
                    end

                    src_p += 4
                    t0 = mem64[stack + frame.px_i]
                    t0 += 1
                    mem64[stack + frame.px_i] = t0
                    t1 = mem64[stack + frame.total_px]
                end

                // Emit 8-byte QOI end marker: 00 00 00 00 00 00 00 01
                a0 = out_b
                a1 = 1
                invoke bb.bb_push_u64_be

                a0 = out_b
                invoke bb.bb_err
                if r0 ~= 0 then
                    err_st = abi0.REGI_ERR_CAP
                else
                    err_st = abi0.REGI_OK
                end
            end

            r0 = err_st
        end
        ret
    end

// qoi_decode_rgba8(arg0=*u8 data, arg1=len, arg2=*u8 out_rgba8, arg3=max_pixels) -> (ret0=w_h_packed, ret1=REGI_OK|err)
align 4
qoi_decode_rgba8:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(idx_tbl: u8[256], max_px: u64, img_w: u64, img_h: u64, total_px: u64, chunks_end: u64, px_i: u64, run_cnt: u64, cur_r: u64, cur_g: u64, cur_b: u64, cur_a: u64, packed_wh: u64, op_b: u64), align 16
            let src_p @ abi.s0, src_len @ abi.s1, dst_p @ abi.s2, pos @ abi.s3, err_st @ abi.s4
            src_p = a0
            src_len = a1
            dst_p = a2
            mem64[stack + frame.max_px] = a3
            err_st = abi0.REGI_ERR_INVAL
            t0 = 0
            mem64[stack + frame.packed_wh] = t0

            // Validate pointers, minimum length (14 header + 8 end marker = 22), magic & end marker
            a2 = 1
            if src_p == 0 then
                a2 = 0
            elseif dst_p == 0 then
                a2 = 0
            elseif src_len <u 22 then
                a2 = 0
            else
                t0 = mem32[src_p]
                movi @t1, QOI_MAGIC_LE
                if t0 ~= t1 then
                    a2 = 0
                else
                    // Check trailing 8-byte end marker: 00 00 00 00 00 00 00 01
                    t0 = src_len
                    t0 -= 8
                    mem64[stack + frame.chunks_end] = t0
                    a3 = src_p
                    a3 += t0
                    t0 = mem32[a3]
                    t1 = mem32[a3 + 4]
                    if t0 ~= 0 then
                        a2 = 0
                    else
                        movi @t0, 0x01000000
                        if t1 ~= t0 then
                            a2 = 0
                        end
                    end
                end
            end

            // Parse header dimensions, channels, colorspace
            if a2 ~= 0 then
                t0 = mem8[src_p + 4]
                t0 <<= 24
                t1 = mem8[src_p + 5]
                t1 <<= 16
                t0 |= t1
                t1 = mem8[src_p + 6]
                t1 <<= 8
                t0 |= t1
                t1 = mem8[src_p + 7]
                t0 |= t1
                mem64[stack + frame.img_w] = t0

                t0 = mem8[src_p + 8]
                t0 <<= 24
                t1 = mem8[src_p + 9]
                t1 <<= 16
                t0 |= t1
                t1 = mem8[src_p + 10]
                t1 <<= 8
                t0 |= t1
                t1 = mem8[src_p + 11]
                t0 |= t1
                mem64[stack + frame.img_h] = t0

                t0 = mem8[src_p + 12]       // channels
                t1 = mem8[src_p + 13]       // colorspace
                if t0 <u 3 then
                    a2 = 0
                elseif t0 >u 4 then
                    a2 = 0
                elseif t1 >u 1 then
                    a2 = 0
                else
                    t0 = mem64[stack + frame.img_w]
                    t1 = mem64[stack + frame.img_h]
                    if t0 == 0 then
                        a2 = 0
                    elseif t1 == 0 then
                        a2 = 0
                    else
                        t0 *= t1
                        mem64[stack + frame.total_px] = t0
                        t1 = mem64[stack + frame.max_px]
                        if t0 >u t1 then
                            a2 = 0
                        end
                    end
                end
            end

            if a2 ~= 0 then
                // Zero 64-entry hash table
                addr_stack @a0, frame.idx_tbl
                a1 = 256
                invoke mem.zero

                t0 = 0
                mem64[stack + frame.cur_r] = t0
                mem64[stack + frame.cur_g] = t0
                mem64[stack + frame.cur_b] = t0
                mem64[stack + frame.run_cnt] = t0
                mem64[stack + frame.px_i] = t0
                t0 = 255
                mem64[stack + frame.cur_a] = t0
                pos = 14
                err_st = abi0.REGI_OK

                t0 = mem64[stack + frame.px_i]
                t1 = mem64[stack + frame.total_px]
                while t0 <u t1 do
                    if err_st ~= abi0.REGI_OK then
                        break
                    end

                    t0 = mem64[stack + frame.run_cnt]
                    if t0 >u 0 then
                        t0 -= 1
                        mem64[stack + frame.run_cnt] = t0
                    else
                        t1 = mem64[stack + frame.chunks_end]
                        if pos >=u t1 then
                            err_st = abi0.REGI_ERR_INVAL
                        else
                            t0 = mem8[src_p + pos]
                            pos += 1
                            mem64[stack + frame.op_b] = t0

                            if t0 == QOI_OP_RGB then
                                t0 = pos
                                t0 += 3
                                t1 = mem64[stack + frame.chunks_end]
                                if t0 >u t1 then
                                    err_st = abi0.REGI_ERR_INVAL
                                else
                                    t0 = mem8[src_p + pos]
                                    mem64[stack + frame.cur_r] = t0
                                    pos += 1
                                    t0 = mem8[src_p + pos]
                                    mem64[stack + frame.cur_g] = t0
                                    pos += 1
                                    t0 = mem8[src_p + pos]
                                    mem64[stack + frame.cur_b] = t0
                                    pos += 1
                                end
                            elseif t0 == QOI_OP_RGBA then
                                t0 = pos
                                t0 += 4
                                t1 = mem64[stack + frame.chunks_end]
                                if t0 >u t1 then
                                    err_st = abi0.REGI_ERR_INVAL
                                else
                                    t0 = mem8[src_p + pos]
                                    mem64[stack + frame.cur_r] = t0
                                    pos += 1
                                    t0 = mem8[src_p + pos]
                                    mem64[stack + frame.cur_g] = t0
                                    pos += 1
                                    t0 = mem8[src_p + pos]
                                    mem64[stack + frame.cur_b] = t0
                                    pos += 1
                                    t0 = mem8[src_p + pos]
                                    mem64[stack + frame.cur_a] = t0
                                    pos += 1
                                end
                            else
                                t1 = t0
                                t1 &= 0xC0
                                if t1 == QOI_OP_INDEX then
                                    t0 &= 0x3F
                                    t0 <<= 2
                                    addr_stack @a2, frame.idx_tbl
                                    a2 += t0
                                    t0 = mem32[a2]

                                    t1 = t0
                                    t1 &= 0xFF
                                    mem64[stack + frame.cur_r] = t1
                                    t1 = t0
                                    t1 >>= 8
                                    t1 &= 0xFF
                                    mem64[stack + frame.cur_g] = t1
                                    t1 = t0
                                    t1 >>= 16
                                    t1 &= 0xFF
                                    mem64[stack + frame.cur_b] = t1
                                    t1 = t0
                                    t1 >>= 24
                                    t1 &= 0xFF
                                    mem64[stack + frame.cur_a] = t1
                                elseif t1 == QOI_OP_DIFF then
                                    // dr = ((op >> 4) & 3) - 2, dg = ((op >> 2) & 3) - 2, db = (op & 3) - 2
                                    t1 = t0
                                    t1 >>= 4
                                    t1 &= 3
                                    a2 = mem64[stack + frame.cur_r]
                                    a2 += t1
                                    a2 -= 2
                                    a2 &= 0xFF
                                    mem64[stack + frame.cur_r] = a2

                                    t1 = t0
                                    t1 >>= 2
                                    t1 &= 3
                                    a2 = mem64[stack + frame.cur_g]
                                    a2 += t1
                                    a2 -= 2
                                    a2 &= 0xFF
                                    mem64[stack + frame.cur_g] = a2

                                    t1 = t0
                                    t1 &= 3
                                    a2 = mem64[stack + frame.cur_b]
                                    a2 += t1
                                    a2 -= 2
                                    a2 &= 0xFF
                                    mem64[stack + frame.cur_b] = a2
                                elseif t1 == QOI_OP_LUMA then
                                    t1 = mem64[stack + frame.chunks_end]
                                    if pos >=u t1 then
                                        err_st = abi0.REGI_ERR_INVAL
                                    else
                                        a2 = mem8[src_p + pos]      // byte 2: (dr_dg+8)<<4 | (db_dg+8)
                                        pos += 1
                                        t0 &= 0x3F                  // dg + 32

                                        // cur_g = (cur_g + (dg+32) - 32) & 0xFF
                                        t1 = mem64[stack + frame.cur_g]
                                        t1 += t0
                                        t1 -= 32
                                        t1 &= 0xFF
                                        mem64[stack + frame.cur_g] = t1

                                        // cur_r = (cur_r + (dg+32) + ((b2>>4)&15) - 40) & 0xFF
                                        a3 = a2
                                        a3 >>= 4
                                        a3 &= 0x0F
                                        t1 = mem64[stack + frame.cur_r]
                                        t1 += t0
                                        t1 += a3
                                        t1 -= 40
                                        t1 &= 0xFF
                                        mem64[stack + frame.cur_r] = t1

                                        // cur_b = (cur_b + (dg+32) + (b2&15) - 40) & 0xFF
                                        a3 = a2
                                        a3 &= 0x0F
                                        t1 = mem64[stack + frame.cur_b]
                                        t1 += t0
                                        t1 += a3
                                        t1 -= 40
                                        t1 &= 0xFF
                                        mem64[stack + frame.cur_b] = t1
                                    end
                                else
                                    // QOI_OP_RUN (0xC0..0xFD): run_cnt = op & 0x3F
                                    t0 &= 0x3F
                                    mem64[stack + frame.run_cnt] = t0
                                end
                            end

                            // Update hash table with current pixel (matches reference qoi.h)
                            if err_st == abi0.REGI_OK then
                                t0 = mem64[stack + frame.cur_r]
                                t1 = t0
                                t1 <<= 1
                                t1 += t0                // r*3

                                t0 = mem64[stack + frame.cur_g]
                                a2 = t0
                                a2 <<= 2
                                a2 += t0                // g*5
                                t1 += a2

                                t0 = mem64[stack + frame.cur_b]
                                a2 = t0
                                a2 <<= 3
                                a2 -= t0                // b*7
                                t1 += a2

                                t0 = mem64[stack + frame.cur_a]
                                a2 = t0
                                a2 <<= 3
                                a3 = t0
                                a3 <<= 1
                                a2 += a3
                                a2 += t0                // a*11
                                t1 += a2
                                t1 &= 63
                                t1 <<= 2

                                // Pack pixel into a3
                                a3 = mem64[stack + frame.cur_r]
                                t0 = mem64[stack + frame.cur_g]
                                t0 <<= 8
                                a3 |= t0
                                t0 = mem64[stack + frame.cur_b]
                                t0 <<= 16
                                a3 |= t0
                                t0 = mem64[stack + frame.cur_a]
                                t0 <<= 24
                                a3 |= t0

                                addr_stack @a2, frame.idx_tbl
                                a2 += t1
                                mem32[a2] = a3:32
                            end
                        end
                    end

                    // Write decoded RGBA8 pixel to output buffer
                    if err_st == abi0.REGI_OK then
                        a3 = mem64[stack + frame.cur_r]
                        t0 = mem64[stack + frame.cur_g]
                        t0 <<= 8
                        a3 |= t0
                        t0 = mem64[stack + frame.cur_b]
                        t0 <<= 16
                        a3 |= t0
                        t0 = mem64[stack + frame.cur_a]
                        t0 <<= 24
                        a3 |= t0
                        mem32[dst_p] = a3:32
                        dst_p += 4
                    end

                    t0 = mem64[stack + frame.px_i]
                    t0 += 1
                    mem64[stack + frame.px_i] = t0
                    t1 = mem64[stack + frame.total_px]
                end

                // Reject leftover run pixels extending past image bounds
                if err_st == abi0.REGI_OK then
                    t0 = mem64[stack + frame.run_cnt]
                    if t0 ~= 0 then
                        err_st = abi0.REGI_ERR_INVAL
                    else
                        t0 = mem64[stack + frame.img_h]
                        t0 <<= 32
                        t1 = mem64[stack + frame.img_w]
                        t0 |= t1
                        mem64[stack + frame.packed_wh] = t0
                    end
                end
            end

            r0 = mem64[stack + frame.packed_wh]
            r1 = err_st
        end
        ret
    end

// ============================================================================
// 2. OpenEXR 2.0 HALF-float (f16) Scanline Encoder
// ============================================================================

// exr_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
exr_encode_rgba8:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(f16_lut: u8[512], f255: u64, start_off: u64, chunk_stride: u64, cur_off: u64, row_y: u64, col_x: u64, ch_pass: u64, lut_i: u64, row_base: u64, chan_ptr: u64), align 16
            let src_p @ abi.s0, img_w @ abi.s1, img_h @ abi.s2, out_b @ abi.s3, err_st @ abi.s4
            src_p = a0
            img_w = a1
            img_h = a2
            out_b = a3
            err_st = abi0.REGI_ERR_INVAL

            // Validate inputs (w, h must fit in positive i32 for box2i)
            a2 = 1
            if src_p == 0 then
                a2 = 0
            elseif out_b == 0 then
                a2 = 0
            elseif img_w == 0 then
                a2 = 0
            elseif img_h == 0 then
                a2 = 0
            else
                movi @t0, 0x7FFFFFFF
                if img_w >u t0 then
                    a2 = 0
                elseif img_h >u t0 then
                    a2 = 0
                end
            end

            if a2 ~= 0 then
                // Build exact 256-entry u8 -> IEEE-754 binary16 (f16) LUT via std/math_f16.f32_to_f16_bits
                a0 = 255
                invoke fm.i64_to_f64
                mem64[stack + frame.f255] = r0

                t0 = 0
                mem64[stack + frame.lut_i] = t0
                while t0 <u 256 do
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 = r0
                    a1 = mem64[stack + frame.f255]
                    invoke fm.f64_div
                    a0 = r0
                    invoke fm.f64_to_f32_bits
                    a0 = r0
                    invoke f16.f32_to_f16_bits
                    t0 = r0

                    t1 = mem64[stack + frame.lut_i]
                    a2 = t1
                    a2 <<= 1
                    addr_stack @a3, frame.f16_lut
                    a3 += a2
                    mem16[a3] = t0:32

                    t1 += 1
                    mem64[stack + frame.lut_i] = t1
                    t0 = t1
                end

                // Record starting ByteBuf offset for exact file-relative scanline offsets
                a0 = out_b
                invoke bb.bb_len
                mem64[stack + frame.start_off] = r0

                // Emit OpenEXR 2.0 header part 1: magic, version, channels(A,B,G,R), compression, dataWindow header
                a0 = out_b
                addr @a1, s_exr_hdr_pre
                addr @a2, s_exr_hdr_pre_end
                a2 -= a1
                invoke bb.bb_push_bytes

                // dataWindow: (0, 0, w-1, h-1)
                a0 = out_b
                a1 = 0
                invoke bb.bb_push_u32_le
                a0 = out_b
                a1 = 0
                invoke bb.bb_push_u32_le
                a0 = out_b
                a1 = img_w
                a1 -= 1
                invoke bb.bb_push_u32_le
                a0 = out_b
                a1 = img_h
                a1 -= 1
                invoke bb.bb_push_u32_le

                // Emit displayWindow header
                a0 = out_b
                addr @a1, s_exr_hdr_mid
                addr @a2, s_exr_hdr_mid_end
                a2 -= a1
                invoke bb.bb_push_bytes

                // displayWindow: (0, 0, w-1, h-1)
                a0 = out_b
                a1 = 0
                invoke bb.bb_push_u32_le
                a0 = out_b
                a1 = 0
                invoke bb.bb_push_u32_le
                a0 = out_b
                a1 = img_w
                a1 -= 1
                invoke bb.bb_push_u32_le
                a0 = out_b
                a1 = img_h
                a1 -= 1
                invoke bb.bb_push_u32_le

                // Emit lineOrder, pixelAspectRatio, screenWindowCenter, screenWindowWidth, end-of-header NUL
                a0 = out_b
                addr @a1, s_exr_hdr_post
                addr @a2, s_exr_hdr_post_end
                a2 -= a1
                invoke bb.bb_push_bytes

                // Compute scanline offset table entries (h * u64 LE)
                a0 = out_b
                invoke bb.bb_len
                t0 = r0
                t1 = mem64[stack + frame.start_off]
                t0 -= t1                        // header byte length
                t1 = img_h
                t1 <<= 3                        // offset table byte length = h * 8
                t0 += t1
                mem64[stack + frame.cur_off] = t0

                t0 = img_w
                t0 <<= 3                        // payload per scanline = w * 4 * 2
                t0 += 8                         // + y:i32 + data_size:u32
                mem64[stack + frame.chunk_stride] = t0

                t0 = 0
                mem64[stack + frame.row_y] = t0
                while t0 <u img_h do
                    a0 = out_b
                    a1 = mem64[stack + frame.cur_off]
                    invoke bb.bb_push_u64_le

                    t0 = mem64[stack + frame.cur_off]
                    t1 = mem64[stack + frame.chunk_stride]
                    t0 += t1
                    mem64[stack + frame.cur_off] = t0

                    t0 = mem64[stack + frame.row_y]
                    t0 += 1
                    mem64[stack + frame.row_y] = t0
                end

                // Emit h scanline chunks: y:i32, data_size:u32 (w*8), planar A[w], B[w], G[w], R[w] in f16 LE
                t0 = 0
                mem64[stack + frame.row_y] = t0
                mem64[stack + frame.row_base] = src_p
                while t0 <u img_h do
                    a0 = out_b
                    a1 = t0
                    invoke bb.bb_push_u32_le

                    a0 = out_b
                    a1 = img_w
                    a1 <<= 3
                    invoke bb.bb_push_u32_le

                    // ch_pass 0..3 -> RGBA8 byte offset 3, 2, 1, 0 (A, B, G, R alphabetical)
                    t0 = 0
                    mem64[stack + frame.ch_pass] = t0
                    while t0 <u 4 do
                        t1 = 3
                        t1 -= t0
                        a2 = mem64[stack + frame.row_base]
                        a2 += t1
                        mem64[stack + frame.chan_ptr] = a2

                        t0 = 0
                        mem64[stack + frame.col_x] = t0
                        while t0 <u img_w do
                            a2 = mem64[stack + frame.chan_ptr]
                            t1 = mem8[a2]
                            a2 += 4
                            mem64[stack + frame.chan_ptr] = a2

                            t1 <<= 1
                            addr_stack @a3, frame.f16_lut
                            a3 += t1
                            a1 = mem16[a3]
                            a0 = out_b
                            invoke bb.bb_push_u16_le

                            t0 = mem64[stack + frame.col_x]
                            t0 += 1
                            mem64[stack + frame.col_x] = t0
                        end

                        t0 = mem64[stack + frame.ch_pass]
                        t0 += 1
                        mem64[stack + frame.ch_pass] = t0
                    end

                    t0 = mem64[stack + frame.row_base]
                    t1 = img_w
                    t1 <<= 2
                    t0 += t1
                    mem64[stack + frame.row_base] = t0

                    t0 = mem64[stack + frame.row_y]
                    t0 += 1
                    mem64[stack + frame.row_y] = t0
                end

                a0 = out_b
                invoke bb.bb_err
                if r0 ~= 0 then
                    err_st = abi0.REGI_ERR_CAP
                else
                    err_st = abi0.REGI_OK
                end
            end

            r0 = err_st
        end
        ret
    end

// ============================================================================
// 3. Radiance RGBE (.hdr) Shared-Exponent HDR Encoder
// ============================================================================

// hdr_encode_rgba8(arg0=*u8 rgba8, arg1=w, arg2=h, arg3=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
hdr_encode_rgba8:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(f255: u64, total_px: u64, px_i: u64, cur_r: u64, cur_g: u64, cur_b: u64, scale_f: u64, rgbe_e: u64, out_r: u64, out_g: u64, out_bv: u64), align 16
            let src_p @ abi.s0, img_w @ abi.s1, img_h @ abi.s2, out_b @ abi.s3, err_st @ abi.s4
            src_p = a0
            img_w = a1
            img_h = a2
            out_b = a3
            err_st = abi0.REGI_ERR_INVAL

            a2 = 1
            if src_p == 0 then
                a2 = 0
            elseif out_b == 0 then
                a2 = 0
            elseif img_w == 0 then
                a2 = 0
            elseif img_h == 0 then
                a2 = 0
            end

            if a2 ~= 0 then
                // Emit Radiance header: "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y <h> +X <w>\n"
                a0 = out_b
                addr @a1, s_hdr_pre
                addr @a2, s_hdr_pre_end
                a2 -= a1
                invoke bb.bb_push_bytes

                a0 = out_b
                a1 = img_h
                invoke _img_push_u64_dec

                a0 = out_b
                addr @a1, s_hdr_mid
                addr @a2, s_hdr_mid_end
                a2 -= a1
                invoke bb.bb_push_bytes

                a0 = out_b
                a1 = img_w
                invoke _img_push_u64_dec

                a0 = out_b
                a1 = 10
                invoke bb.bb_push_u8

                // Prepare 255.0 constant and pixel count
                a0 = 255
                invoke fm.i64_to_f64
                mem64[stack + frame.f255] = r0

                t0 = img_w
                t0 *= img_h
                mem64[stack + frame.total_px] = t0
                t0 = 0
                mem64[stack + frame.px_i] = t0

                t0 = mem64[stack + frame.px_i]
                t1 = mem64[stack + frame.total_px]
                while t0 <u t1 do
                    t0 = mem8[src_p + 0]
                    mem64[stack + frame.cur_r] = t0
                    t1 = mem8[src_p + 1]
                    mem64[stack + frame.cur_g] = t1
                    a2 = mem8[src_p + 2]
                    mem64[stack + frame.cur_b] = a2
                    src_p += 4

                    // max_c = max(r, max(g, b))
                    if t1 >u t0 then
                        t0 = t1
                    end
                    if a2 >u t0 then
                        t0 = a2
                    end

                    if t0 == 0 then
                        // Black pixel -> (0, 0, 0, 0)
                        a0 = out_b
                        a1 = 0
                        invoke bb.bb_push_u32_le
                    else
                        // v = max_c / 255.0; IEEE-754 f64 exp_bits -> frexp exponent e = exp_bits - 1022
                        // E = e + 128 = exp_bits - 894; scale = 2^(8 - e) = 2^(1030 - exp_bits) -> f64 exp = 2053 - exp_bits
                        a0 = t0
                        invoke fm.i64_to_f64
                        a0 = r0
                        a1 = mem64[stack + frame.f255]
                        invoke fm.f64_div

                        t0 = r0
                        t0 >>= 52
                        t0 &= 0x7FF             // exp_bits

                        t1 = t0
                        t1 -= 894
                        mem64[stack + frame.rgbe_e] = t1

                        t1 = 2053
                        t1 -= t0
                        t1 <<= 52
                        mem64[stack + frame.scale_f] = t1

                        // Encode R
                        a0 = mem64[stack + frame.cur_r]
                        invoke fm.i64_to_f64
                        a0 = r0
                        a1 = mem64[stack + frame.f255]
                        invoke fm.f64_div
                        a0 = r0
                        a1 = mem64[stack + frame.scale_f]
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        t0 = r0
                        if t0 >u 255 then
                            t0 = 255
                        end
                        mem64[stack + frame.out_r] = t0

                        // Encode G
                        a0 = mem64[stack + frame.cur_g]
                        invoke fm.i64_to_f64
                        a0 = r0
                        a1 = mem64[stack + frame.f255]
                        invoke fm.f64_div
                        a0 = r0
                        a1 = mem64[stack + frame.scale_f]
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        t0 = r0
                        if t0 >u 255 then
                            t0 = 255
                        end
                        mem64[stack + frame.out_g] = t0

                        // Encode B
                        a0 = mem64[stack + frame.cur_b]
                        invoke fm.i64_to_f64
                        a0 = r0
                        a1 = mem64[stack + frame.f255]
                        invoke fm.f64_div
                        a0 = r0
                        a1 = mem64[stack + frame.scale_f]
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        t0 = r0
                        if t0 >u 255 then
                            t0 = 255
                        end
                        mem64[stack + frame.out_bv] = t0

                        // Pack (R, G, B, E) as LE u32 and emit
                        a1 = mem64[stack + frame.out_r]
                        t0 = mem64[stack + frame.out_g]
                        t0 <<= 8
                        a1 |= t0
                        t0 = mem64[stack + frame.out_bv]
                        t0 <<= 16
                        a1 |= t0
                        t0 = mem64[stack + frame.rgbe_e]
                        t0 <<= 24
                        a1 |= t0
                        a0 = out_b
                        invoke bb.bb_push_u32_le
                    end

                    t0 = mem64[stack + frame.px_i]
                    t0 += 1
                    mem64[stack + frame.px_i] = t0
                    t1 = mem64[stack + frame.total_px]
                end

                a0 = out_b
                invoke bb.bb_err
                if r0 ~= 0 then
                    err_st = abi0.REGI_ERR_CAP
                else
                    err_st = abi0.REGI_OK
                end
            end

            r0 = err_st
        end
        ret
    end

end
