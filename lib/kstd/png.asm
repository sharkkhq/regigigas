// lib/kstd/png.asm — Local Layer 1 Polyfill: Freestanding Dual-Arch PNG RGBA8 Encoder
// Bridges verified gap in kyogre/std/gfx/: std/compress/deflate.asm already provides
// dual-arch zlib_compress + crc32_ieee_update, yet std/gfx/ has only QOI/TGA (no PNG).
//
// Zero OS, zero heap allocation, caller-owned scratch buffers:
//   - raw_buf: (w * 4 + 1) * h bytes for filter-byte-prefixed RGBA8 scanlines
//   - deflate_scratch: 8192 bytes (def.DEFLATE_SCRATCH_BYTES)
//
// Dependencies: std/compress/deflate.asm, std/mem.asm
// Regions: rodata, text (0 bytes emitted on import; dual-arch sysv_x64 & aapcs64)

import "std/compress/deflate.asm" as def
import "std/mem.asm" as mem

if_arch x86
    bits 64
end

// Caller parameter block for png_encode_rgba8 (64 bytes, 8-byte aligned)
// Keeps register usage clean (<= 2 args) across dual-arch portable ABI.
struct PngEncodeArgs
    rgba_ptr:        u64    // +0   source RGBA8 pixels (w * h * 4 bytes)
    width:           u32    // +8   image width (> 0)
    height:          u32    // +12  image height (> 0)
    dst_ptr:         u64    // +16  destination PNG buffer
    dst_cap:         u64    // +24  destination capacity in bytes (>= 67 + compressed size)
    raw_buf:         u64    // +32  caller scratch >= (width * 4 + 1) * height bytes
    raw_cap:         u64    // +40  raw_buf capacity
    deflate_scratch: u64    // +48  caller 8192-byte scratch for deflate.zlib_compress
    _pad0:           u64    // +56
end
assert PngEncodeArgs.SIZE == 64

// ---- Contracts ----

// _png_put_be32(dst: *u8, val: u32)
contract _png_put_be32
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.arg1, abi.t0, flags
    stack_max 0
    stack_net 0
end

// png_encode_rgba8(args: *PngEncodeArgs) -> (ret0=bytes_written, ret1=ok_bool)
contract png_encode_rgba8
    inputs    abi.arg0
    outputs   abi.ret0, abi.ret1
    clobbers  abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5, abi.ret0, abi.ret1, abi.t0, abi.t1, flags
    stack_max 368
    stack_net 0
end

// ---- Read-Only Data ----
region rodata
_png_sig:
    byte 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a
_png_ihdr_tag:
    byte 'I', 'H', 'D', 'R'
_png_idat_tag:
    byte 'I', 'D', 'A', 'T'
_png_iend_chunk:
    byte 0x00, 0x00, 0x00, 0x00, 'I', 'E', 'N', 'D', 0xae, 0x42, 0x60, 0x82
end

// ---- Code Region ----
region text
align 4

// _png_put_be32(arg0=dst, arg1=val_u32)
_png_put_be32:
    do
        let dst @ abi.arg0, v @ abi.arg1, b @ abi.t0
        b:32 = v:32
        b:32 >>= 24
        mem8[dst] = b:32
        b:32 = v:32
        b:32 >>= 16
        mem8[dst + 1] = b:32
        b:32 = v:32
        b:32 >>= 8
        mem8[dst + 2] = b:32
        mem8[dst + 3] = v:32
        ret
    end

// png_encode_rgba8(arg0=PngEncodeArgs*) -> (ret0=png_bytes, ret1=1 ok / 0 fail)
png_encode_rgba8:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(raw_len: u64, dst_cap: u64, idat_len: u64, src_row: u64, dst_row: u64, row_y: u64), align 16
            let ap @ abi.s0, width @ abi.s1, height @ abi.s2, dst @ abi.s3, cur @ abi.s4, row_bytes @ abi.s5
            let tmp @ abi.t0, tmp2 @ abi.t1

            ap = a0
            width:32 = mem32[ap + PngEncodeArgs.width]
            height:32 = mem32[ap + PngEncodeArgs.height]
            dst = mem64[ap + PngEncodeArgs.dst_ptr]
            tmp = mem64[ap + PngEncodeArgs.dst_cap]
            mem64[stack + frame.dst_cap] = tmp

            // Validate dimensions and minimum PNG overhead (8 sig + 25 IHDR + 12 IDAT hdr/crc + 12 IEND = 57)
            if width == 0 then
                r0 = 0
                r1 = 0
            elseif height == 0 then
                r0 = 0
                r1 = 0
            elseif tmp <u 64 then
                r0 = 0
                r1 = 0
            else
                // row_bytes = width * 4; raw_len = (row_bytes + 1) * height
                row_bytes = width
                row_bytes <<= 2
                tmp = row_bytes
                tmp += 1
                tmp *= height
                mem64[stack + frame.raw_len] = tmp

                tmp2 = mem64[ap + PngEncodeArgs.raw_cap]
                if tmp >u tmp2 then
                    r0 = 0
                    r1 = 0
                else
                    // 1. Build filter-0 (None) scanlines in raw_buf (spilled across mem.copy!)
                    tmp = mem64[ap + PngEncodeArgs.rgba_ptr]
                    mem64[stack + frame.src_row] = tmp
                    tmp = mem64[ap + PngEncodeArgs.raw_buf]
                    mem64[stack + frame.dst_row] = tmp
                    tmp = 0
                    mem64[stack + frame.row_y] = tmp
                    while tmp <u height do
                        a0 = mem64[stack + frame.dst_row]
                        tmp2 = 0
                        mem8[a0] = tmp2:32          // filter type 0 (None)
                        a0 += 1
                        a1 = mem64[stack + frame.src_row]
                        a2 = row_bytes
                        invoke mem.copy

                        tmp2 = mem64[stack + frame.dst_row]
                        tmp2 += 1
                        tmp2 += row_bytes
                        mem64[stack + frame.dst_row] = tmp2

                        tmp2 = mem64[stack + frame.src_row]
                        tmp2 += row_bytes
                        mem64[stack + frame.src_row] = tmp2

                        tmp = mem64[stack + frame.row_y]
                        tmp += 1
                        mem64[stack + frame.row_y] = tmp
                    end

                    // 2. Write 8-byte PNG signature at dst[0..8]
                    a0 = dst
                    addr.near @a1, _png_sig
                    a2 = 8
                    invoke mem.copy
                    cur = dst
                    cur += 8

                    // 3. Write IHDR chunk (25 bytes: len=13, "IHDR", w, h, 8, 6, 0, 0, 0, crc32)
                    a0 = cur
                    a1 = 13
                    invoke _png_put_be32
                    cur += 4

                    a0 = cur
                    addr.near @a1, _png_ihdr_tag
                    a2 = 4
                    invoke mem.copy

                    a0 = cur
                    a0 += 4
                    a1 = width
                    invoke _png_put_be32

                    a0 = cur
                    a0 += 8
                    a1 = height
                    invoke _png_put_be32

                    tmp = 8
                    mem8[cur + 12] = tmp:32         // bit depth = 8
                    tmp = 6
                    mem8[cur + 13] = tmp:32         // color type = 6 (RGBA)
                    tmp = 0
                    mem8[cur + 14] = tmp:32         // compression = 0 (zlib)
                    mem8[cur + 15] = tmp:32         // filter = 0
                    mem8[cur + 16] = tmp:32         // interlace = 0

                    // CRC32 over "IHDR" + 13 payload bytes = 17 bytes at cur
                    a0 = 0
                    a1 = cur
                    a2 = 17
                    invoke def.crc32_ieee_update
                    a1 = r0                         // copy r0 BEFORE writing a0 (x0==r0 on aapcs64!)
                    a0 = cur
                    a0 += 17
                    invoke _png_put_be32
                    cur += 21                       // now at dst + 33

                    // 4. Write IDAT chunk: [len:4]["IDAT":4][zlib_payload:N][crc:4]
                    // Write "IDAT" tag at cur + 4
                    a0 = cur
                    a0 += 4
                    addr.near @a1, _png_idat_tag
                    a2 = 4
                    invoke mem.copy

                    // Remaining capacity for zlib payload = dst_cap - 57
                    tmp = mem64[stack + frame.dst_cap]
                    tmp -= 57

                    // zlib_compress(src=raw_buf, src_len=raw_len, dst=cur+8, dst_cap=tmp, scratch=deflate_scratch)
                    a0 = mem64[ap + PngEncodeArgs.raw_buf]
                    a1 = mem64[stack + frame.raw_len]
                    a2 = cur
                    a2 += 8
                    a3 = tmp
                    a4 = mem64[ap + PngEncodeArgs.deflate_scratch]
                    invoke def.zlib_compress
                    if r1 == 0 then
                        r0 = 0
                        r1 = 0
                    else
                        mem64[stack + frame.idat_len] = r0

                        // Write IDAT length (BE32) at cur
                        a1 = r0
                        a0 = cur
                        invoke _png_put_be32

                        // Compute IDAT CRC32 over "IDAT" + zlib_payload (len = 4 + idat_len)
                        a0 = 0
                        a1 = cur
                        a1 += 4
                        a2 = mem64[stack + frame.idat_len]
                        a2 += 4
                        invoke def.crc32_ieee_update

                        // Store IDAT CRC32 at cur + 8 + idat_len
                        a1 = r0
                        cur += 8
                        tmp2 = mem64[stack + frame.idat_len]
                        cur += tmp2
                        a0 = cur
                        invoke _png_put_be32
                        cur += 4

                        // 5. Append 12-byte IEND chunk
                        a0 = cur
                        addr.near @a1, _png_iend_chunk
                        a2 = 12
                        invoke mem.copy
                        cur += 12

                        // Total PNG bytes = cur - dst
                        r0 = cur
                        r0 -= dst
                        r1 = 1
                    end
                end
            end
        end
        ret
    end

end
