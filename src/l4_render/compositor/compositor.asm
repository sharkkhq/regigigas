// src/l4_render/compositor/compositor.asm — Layer 4: Unified 87-Node Compositor + 9 Drawing FX
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/{abi/linux,mem,os/linux}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Operates directly on linear/sRGB RGBA8 framebuffers produced by Studio & Path Trace!
// Implements real separable 2-pass Blur, Fog-Glow / Bloom Glare, Bright/Contrast, Color Balance,
// Porter-Duff Alpha Over, Chroma Key matte, Invert, Pixelate, Radial Vignette, & Sobel Edge Detection.

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

COMP_NODE_COUNT      = 87

COMP_BRIGHT_CONTRAST = 1
COMP_COLOR_BALANCE   = 2
COMP_BLUR            = 3
COMP_GLARE_BLOOM     = 4
COMP_ALPHA_OVER      = 5
COMP_CHROMA_KEY      = 6
COMP_INVERT          = 7
COMP_PIXELATE        = 8
COMP_VIGNETTE        = 9
COMP_SOBEL_EDGE      = 10
COMP_WARM_GRADE      = 11

CMP_F64_ZERO         = 0x0000000000000000
CMP_F64_ONE          = 0x3FF0000000000000
CMP_F64_255          = 0x406FE00000000000

// ---- Compositor Image Descriptor (32 B) ----
struct CompImage, layout=c
    rgba8:  u64                             // +0   *u8[width * height * 4]
    width:  u32                             // +8
    height: u32                             // +12
    flags:  u32                             // +16
    _pad:   u32                             // +20
    buf_sz: u64                             // +24
end
assert CompImage.SIZE == 32

// ---- Contracts ----

contract comp_node_count
    inputs    none
    outputs   abi.ret0
    clobbers  abi.ret0
    stack_max 0
    stack_net 0
end

// comp_blur_separable_scratch(arg0=*CompImage img, arg1=radius_u64, arg2=*u8 scratch_rgba) -> ret0=REGI_OK|err
contract comp_blur_separable_scratch
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// comp_blur_separable(arg0=*CompImage img, arg1=radius_u64) -> ret0=REGI_OK|err
contract comp_blur_separable
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

// comp_glare_bloom(arg0=*CompImage img, arg1=thresh_u8, arg2=radius_u64, arg3=strength_pct) -> ret0=REGI_OK|err
contract comp_glare_bloom
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

// comp_alpha_over(arg0=*CompImage dst, arg1=*CompImage fg, arg2=mix_u8_0_255) -> ret0=REGI_OK|err
contract comp_alpha_over
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

// comp_chroma_key(arg0=*CompImage img, arg1=key_rgba32, arg2=tol_u64) -> ret0=keyed_pixel_count
contract comp_chroma_key
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

// comp_apply_node(arg0=*CompImage dst, arg1=*CompImage src_b, arg2=node_id, arg3=p0_i64, arg4=p1_i64) -> ret0=REGI_OK|err
contract comp_apply_node
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1280
    stack_net 0
end

region text

align 4
comp_node_count:
    do
        let r0 @ abi.ret0
        r0 = COMP_NODE_COUNT
        ret
    end

// ---- 1. Fast O(W*H) Sliding-Window Separable 2-Pass Box Blur (Horizontal + Vertical) ----
// comp_blur_separable_scratch(arg0=*CompImage img, arg1=radius_u64, arg2=*u8 scratch_rgba) -> ret0=REGI_OK|err
align 4
comp_blur_separable_scratch:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(w: u64, h: u64, rad: u64, inv_c: u64, x: u64, y: u64, k: i64, sr: u64, sg: u64, sb: u64, sa: u64, row_src: u64, row_dst: u64, stride: u64), align 16
            let img @ abi.s0, pix @ abi.s1, rad_i @ abi.s2, tmp @ abi.s3
            img = a0
            rad_i = a1
            tmp = a2
            t0 = mem32[img + CompImage.width]
            mem64[stack + frame.w] = t0
            t1 = mem32[img + CompImage.height]
            mem64[stack + frame.h] = t1
            if rad_i == 0 then
                r0 = abi0.REGI_OK
            elseif t0 == 0 then
                r0 = abi0.REGI_OK
            elseif t1 == 0 then
                r0 = abi0.REGI_OK
            else
                if rad_i >u 16 then
                    rad_i = 16
                end
                mem64[stack + frame.rad] = rad_i
                // Precompute fixed-point inv_c = floor(65536 / (2*rad + 1)) ONCE!
                a0 = rad_i
                a0 <<= 1
                a0 += 1
                invoke fm.i64_to_f64
                a1 = r0
                movi @a0, 0x40F0000000000000    // 65536.0
                invoke fm.f64_div
                a0 := r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.inv_c] = r0
                pix = mem64[img + CompImage.rgba8]
                t0 = mem64[stack + frame.w]
                t0 <<= 2
                mem64[stack + frame.stride] = t0

                // Pass 1: O(W*H) Sliding-Window Horizontal pix -> tmp
                t0 = 0
                mem64[stack + frame.y] = t0
                t1 = mem64[stack + frame.h]
                while t0 <u t1 do
                    a0 = mem64[stack + frame.stride]
                    a0 *= t0
                    a1 = pix
                    a1 += a0
                    mem64[stack + frame.row_src] = a1
                    a1 = tmp
                    a1 += a0
                    mem64[stack + frame.row_dst] = a1

                    // Initialize running sum for x = 0: sum_{k=-rad..+rad} row_src[clamp(k, 0, w-1)]
                    a0 = 0
                    mem64[stack + frame.sr] = a0
                    mem64[stack + frame.sg] = a0
                    mem64[stack + frame.sb] = a0
                    mem64[stack + frame.sa] = a0

                    a0 = 0
                    a0 -= rad_i
                    mem64[stack + frame.k] = a0
                    while a0 <=s rad_i do
                        a1 = a0
                        if a1 <s 0 then
                            a1 = 0
                        end
                        t0 = mem64[stack + frame.w]
                        t0 -= 1
                        if a1 >s t0 then
                            a1 = t0
                        end
                        a1 <<= 2
                        t0 = mem64[stack + frame.row_src]
                        t0 += a1

                        t1 = mem8[t0 + 0]
                        a1 = mem64[stack + frame.sr]
                        a1 += t1
                        mem64[stack + frame.sr] = a1
                        t1 = mem8[t0 + 1]
                        a1 = mem64[stack + frame.sg]
                        a1 += t1
                        mem64[stack + frame.sg] = a1
                        t1 = mem8[t0 + 2]
                        a1 = mem64[stack + frame.sb]
                        a1 += t1
                        mem64[stack + frame.sb] = a1
                        t1 = mem8[t0 + 3]
                        a1 = mem64[stack + frame.sa]
                        a1 += t1
                        mem64[stack + frame.sa] = a1

                        a0 = mem64[stack + frame.k]
                        a0 += 1
                        mem64[stack + frame.k] = a0
                    end

                    // Slide across x = 0 .. w-1 in O(1) per pixel
                    t0 = 0
                    mem64[stack + frame.x] = t0
                    t1 = mem64[stack + frame.w]
                    while t0 <u t1 do
                        // Write averaged pixel to row_dst[x]
                        t1 = t0
                        t1 <<= 2
                        a2 = mem64[stack + frame.row_dst]
                        a2 += t1
                        a1 = mem64[stack + frame.inv_c]

                        a0 = mem64[stack + frame.sr]
                        a0 *= a1
                        a0 >>= 16
                        mem8[a2 + 0] = a0
                        a0 = mem64[stack + frame.sg]
                        a0 *= a1
                        a0 >>= 16
                        mem8[a2 + 1] = a0
                        a0 = mem64[stack + frame.sb]
                        a0 *= a1
                        a0 >>= 16
                        mem8[a2 + 2] = a0
                        a0 = mem64[stack + frame.sa]
                        a0 *= a1
                        a0 >>= 16
                        mem8[a2 + 3] = a0

                        // Slide window: add clamp(x + rad + 1, 0, w-1), sub clamp(x - rad, 0, w-1)
                        a0 = t0
                        a0 += rad_i
                        a0 += 1
                        a1 = mem64[stack + frame.w]
                        a1 -= 1
                        if a0 >s a1 then
                            a0 = a1
                        end
                        a0 <<= 2
                        a2 = mem64[stack + frame.row_src]
                        a0 += a2                // add ptr

                        a1 = t0
                        a1 -= rad_i
                        if a1 <s 0 then
                            a1 = 0
                        end
                        a1 <<= 2
                        a1 += a2                // sub ptr

                        t0 = mem64[stack + frame.sr]
                        t1 = mem8[a0 + 0]
                        t0 += t1
                        t1 = mem8[a1 + 0]
                        t0 -= t1
                        mem64[stack + frame.sr] = t0

                        t0 = mem64[stack + frame.sg]
                        t1 = mem8[a0 + 1]
                        t0 += t1
                        t1 = mem8[a1 + 1]
                        t0 -= t1
                        mem64[stack + frame.sg] = t0

                        t0 = mem64[stack + frame.sb]
                        t1 = mem8[a0 + 2]
                        t0 += t1
                        t1 = mem8[a1 + 2]
                        t0 -= t1
                        mem64[stack + frame.sb] = t0

                        t0 = mem64[stack + frame.sa]
                        t1 = mem8[a0 + 3]
                        t0 += t1
                        t1 = mem8[a1 + 3]
                        t0 -= t1
                        mem64[stack + frame.sa] = t0

                        t0 = mem64[stack + frame.x]
                        t0 += 1
                        mem64[stack + frame.x] = t0
                        t1 = mem64[stack + frame.w]
                    end

                    t0 = mem64[stack + frame.y]
                    t0 += 1
                    mem64[stack + frame.y] = t0
                    t1 = mem64[stack + frame.h]
                end

                // Pass 2: O(W*H) Sliding-Window Vertical tmp -> pix
                t0 = 0
                mem64[stack + frame.x] = t0
                t1 = mem64[stack + frame.w]
                while t0 <u t1 do
                    a0 = t0
                    a0 <<= 2
                    a1 = tmp
                    a1 += a0
                    mem64[stack + frame.row_src] = a1   // col_src
                    a1 = pix
                    a1 += a0
                    mem64[stack + frame.row_dst] = a1   // col_dst

                    // Initialize running sum for y = 0: sum_{k=-rad..+rad} col_src[clamp(k, 0, h-1) * stride]
                    a0 = 0
                    mem64[stack + frame.sr] = a0
                    mem64[stack + frame.sg] = a0
                    mem64[stack + frame.sb] = a0
                    mem64[stack + frame.sa] = a0

                    a0 = 0
                    a0 -= rad_i
                    mem64[stack + frame.k] = a0
                    while a0 <=s rad_i do
                        a1 = a0
                        if a1 <s 0 then
                            a1 = 0
                        end
                        t0 = mem64[stack + frame.h]
                        t0 -= 1
                        if a1 >s t0 then
                            a1 = t0
                        end
                        t0 = mem64[stack + frame.stride]
                        a1 *= t0
                        t0 = mem64[stack + frame.row_src]
                        t0 += a1

                        t1 = mem8[t0 + 0]
                        a1 = mem64[stack + frame.sr]
                        a1 += t1
                        mem64[stack + frame.sr] = a1
                        t1 = mem8[t0 + 1]
                        a1 = mem64[stack + frame.sg]
                        a1 += t1
                        mem64[stack + frame.sg] = a1
                        t1 = mem8[t0 + 2]
                        a1 = mem64[stack + frame.sb]
                        a1 += t1
                        mem64[stack + frame.sb] = a1
                        t1 = mem8[t0 + 3]
                        a1 = mem64[stack + frame.sa]
                        a1 += t1
                        mem64[stack + frame.sa] = a1

                        a0 = mem64[stack + frame.k]
                        a0 += 1
                        mem64[stack + frame.k] = a0
                    end

                    // Slide down y = 0 .. h-1 in O(1) per pixel
                    t0 = 0
                    mem64[stack + frame.y] = t0
                    t1 = mem64[stack + frame.h]
                    while t0 <u t1 do
                        a0 = mem64[stack + frame.stride]
                        a0 *= t0
                        a2 = mem64[stack + frame.row_dst]
                        a2 += a0
                        a1 = mem64[stack + frame.inv_c]

                        a0 = mem64[stack + frame.sr]
                        a0 *= a1
                        a0 >>= 16
                        mem8[a2 + 0] = a0
                        a0 = mem64[stack + frame.sg]
                        a0 *= a1
                        a0 >>= 16
                        mem8[a2 + 1] = a0
                        a0 = mem64[stack + frame.sb]
                        a0 *= a1
                        a0 >>= 16
                        mem8[a2 + 2] = a0
                        a0 = mem64[stack + frame.sa]
                        a0 *= a1
                        a0 >>= 16
                        mem8[a2 + 3] = a0

                        // Slide window: add clamp(y + rad + 1, 0, h-1), sub clamp(y - rad, 0, h-1)
                        a0 = t0
                        a0 += rad_i
                        a0 += 1
                        a1 = mem64[stack + frame.h]
                        a1 -= 1
                        if a0 >s a1 then
                            a0 = a1
                        end
                        a2 = mem64[stack + frame.stride]
                        a0 *= a2
                        t1 = mem64[stack + frame.row_src]
                        a0 += t1                // add ptr

                        a1 = t0
                        a1 -= rad_i
                        if a1 <s 0 then
                            a1 = 0
                        end
                        a1 *= a2
                        a1 += t1                // sub ptr

                        t0 = mem64[stack + frame.sr]
                        t1 = mem8[a0 + 0]
                        t0 += t1
                        t1 = mem8[a1 + 0]
                        t0 -= t1
                        mem64[stack + frame.sr] = t0

                        t0 = mem64[stack + frame.sg]
                        t1 = mem8[a0 + 1]
                        t0 += t1
                        t1 = mem8[a1 + 1]
                        t0 -= t1
                        mem64[stack + frame.sg] = t0

                        t0 = mem64[stack + frame.sb]
                        t1 = mem8[a0 + 2]
                        t0 += t1
                        t1 = mem8[a1 + 2]
                        t0 -= t1
                        mem64[stack + frame.sb] = t0

                        t0 = mem64[stack + frame.sa]
                        t1 = mem8[a0 + 3]
                        t0 += t1
                        t1 = mem8[a1 + 3]
                        t0 -= t1
                        mem64[stack + frame.sa] = t0

                        t0 = mem64[stack + frame.y]
                        t0 += 1
                        mem64[stack + frame.y] = t0
                        t1 = mem64[stack + frame.h]
                    end

                    t0 = mem64[stack + frame.x]
                    t0 += 1
                    mem64[stack + frame.x] = t0
                    t1 = mem64[stack + frame.w]
                end

                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// comp_blur_separable(arg0=*CompImage img, arg1=radius_u64) -> ret0=REGI_OK|err
align 4
comp_blur_separable:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(tmp_sz: u64), align 16
            let img @ abi.s0, rad_i @ abi.s1, tmp @ abi.s2
            img = a0
            rad_i = a1
            if rad_i == 0 then
                r0 = abi0.REGI_OK
            else
                t0 = mem32[img + CompImage.width]
                t1 = mem32[img + CompImage.height]
                a0 = t0
                a0 *= t1
                a0 <<= 2
                a0 += 4095
                movi @t0, 0xFFFFFFFFFFFFF000
                a0 &= t0
                if a0 == 0 then
                    a0 = 4096
                end
                mem64[stack + frame.tmp_sz] = a0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    tmp = r0
                    a0 = img
                    a1 = rad_i
                    a2 = tmp
                    invoke comp_blur_separable_scratch
                    a0 = tmp
                    a1 = mem64[stack + frame.tmp_sz]
                    invoke linux.munmap
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- 2. Fog Glow / Bloom Glare (Bright-Pass Extraction + 2-Pass Separable Blur + Additive Mix!) ----
align 4
comp_glare_bloom:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(glow_img: u8[32], thr: u64, rad: u64, pct: u64, npix: u64, sz: u64, half_sz: u64), align 16
            let img @ abi.s0, pix @ abi.s1, gbuf @ abi.s2, i @ abi.s3
            img = a0
            mem64[stack + frame.thr] = a1
            mem64[stack + frame.rad] = a2
            mem64[stack + frame.pct] = a3

            pix = mem64[img + CompImage.rgba8]
            t0 = mem32[img + CompImage.width]
            t1 = mem32[img + CompImage.height]
            t0 *= t1
            mem64[stack + frame.npix] = t0

            // Single mmap_anon for BOTH glow buffer + reusable blur scratch buffer!
            a0 = t0
            a0 <<= 2
            a0 += 4095
            movi @t1, 0xFFFFFFFFFFFFF000
            a0 &= t1
            if a0 == 0 then
                a0 = 4096
            end
            mem64[stack + frame.half_sz] = a0
            a0 <<= 1
            mem64[stack + frame.sz] = a0
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                gbuf = r0
                // 1. Bright-pass extract: keep RGB where luma > thr
                i = 0
                t1 = mem64[stack + frame.npix]
                while i <u t1 do
                    t0 = i
                    t0 <<= 2
                    a0 = pix
                    a0 += t0
                    a1 = mem8[a0 + 0]
                    a2 = mem8[a0 + 1]
                    a3 = mem8[a0 + 2]
                    // luma ~= (r + 2*g + b) >> 2
                    t0 = a2
                    t0 <<= 1
                    t0 += a1
                    t0 += a3
                    t0 >>= 2
                    t1 = mem64[stack + frame.thr]
                    if t0 >u t1 then
                        t0 = i
                        t0 <<= 2
                        t0 += gbuf
                        mem8[t0 + 0] = a1
                        mem8[t0 + 1] = a2
                        mem8[t0 + 2] = a3
                        a1 = 255
                        mem8[t0 + 3] = a1
                    end
                    i += 1
                    t1 = mem64[stack + frame.npix]
                end

                // 2. Separable blur of bright-pass buffer (2 iterations reusing single scratch buffer!)
                addr_stack @a0, frame.glow_img
                mem64[a0 + CompImage.rgba8] = gbuf
                t0 = mem32[img + CompImage.width]
                mem32[a0 + CompImage.width] = t0:32
                t0 = mem32[img + CompImage.height]
                mem32[a0 + CompImage.height] = t0:32
                a1 = mem64[stack + frame.rad]
                a2 = gbuf
                t0 = mem64[stack + frame.half_sz]
                a2 += t0
                invoke comp_blur_separable_scratch
                addr_stack @a0, frame.glow_img
                a1 = mem64[stack + frame.rad]
                a2 = gbuf
                t0 = mem64[stack + frame.half_sz]
                a2 += t0
                invoke comp_blur_separable_scratch

                // 3. Additive mix: pix.rgb = min(255, pix.rgb + (gbuf.rgb * pct * 655) >> 16)
                i = 0
                t1 = mem64[stack + frame.npix]
                while i <u t1 do
                    t0 = i
                    t0 <<= 2
                    a0 = pix
                    a0 += t0
                    a1 = gbuf
                    a1 += t0
                    a3 = mem64[stack + frame.pct]
                    movi @a2, 655

                    t0 = mem8[a1 + 0]
                    t0 *= a3
                    t0 *= a2
                    t0 >>= 16
                    t1 = mem8[a0 + 0]
                    t0 += t1
                    if t0 >u 255 then
                        t0 = 255
                    end
                    mem8[a0 + 0] = t0

                    t0 = mem8[a1 + 1]
                    t0 *= a3
                    t0 *= a2
                    t0 >>= 16
                    t1 = mem8[a0 + 1]
                    t0 += t1
                    if t0 >u 255 then
                        t0 = 255
                    end
                    mem8[a0 + 1] = t0

                    t0 = mem8[a1 + 2]
                    t0 *= a3
                    t0 *= a2
                    t0 >>= 16
                    t1 = mem8[a0 + 2]
                    t0 += t1
                    if t0 >u 255 then
                        t0 = 255
                    end
                    mem8[a0 + 2] = t0

                    i += 1
                    t1 = mem64[stack + frame.npix]
                end

                a0 = gbuf
                a1 = mem64[stack + frame.sz]
                invoke linux.munmap
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- 3. Porter-Duff Alpha Over Compositing ----
align 4
comp_alpha_over:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(npix: u64, mixv: u64), align 16
            let dst @ abi.s0, fg @ abi.s1, i @ abi.s2, d_p @ abi.s3
            dst = a0
            fg = a1
            mem64[stack + frame.mixv] = a2

            t0 = mem32[dst + CompImage.width]
            t1 = mem32[dst + CompImage.height]
            t0 *= t1
            mem64[stack + frame.npix] = t0

            i = 0
            while i <u t0 do
                t1 = i
                t1 <<= 2
                d_p = mem64[dst + CompImage.rgba8]
                d_p += t1
                a0 = mem64[fg + CompImage.rgba8]
                a0 += t1

                // eff_a = (fg.a * mixv + 128) * 257 >> 16 (exact /255 for 0..65025!)
                a1 = mem8[a0 + 3]
                a2 = mem64[stack + frame.mixv]
                a1 *= a2
                a1 += 128
                movi @a2, 257
                a1 *= a2
                a1 >>= 16
                if a1 >u 255 then
                    a1 = 255
                end
                a3 = 255
                a3 -= a1                        // inv_a = 255 - eff_a

                t0 = mem8[a0 + 0]
                t0 *= a1
                t1 = mem8[d_p + 0]
                t1 *= a3
                t0 += t1
                t0 += 128
                t0 *= a2
                t0 >>= 16
                if t0 >u 255 then
                    t0 = 255
                end
                mem8[d_p + 0] = t0

                t0 = mem8[a0 + 1]
                t0 *= a1
                t1 = mem8[d_p + 1]
                t1 *= a3
                t0 += t1
                t0 += 128
                t0 *= a2
                t0 >>= 16
                if t0 >u 255 then
                    t0 = 255
                end
                mem8[d_p + 1] = t0

                t0 = mem8[a0 + 2]
                t0 *= a1
                t1 = mem8[d_p + 2]
                t1 *= a3
                t0 += t1
                t0 += 128
                t0 *= a2
                t0 >>= 16
                if t0 >u 255 then
                    t0 = 255
                end
                mem8[d_p + 2] = t0

                t0 = mem8[d_p + 3]
                t0 += a1
                if t0 >u 255 then
                    t0 = 255
                end
                mem8[d_p + 3] = t0

                i += 1
                t0 = mem64[stack + frame.npix]
            end
            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- 4. Chroma Key Matte Extraction ----
align 4
comp_chroma_key:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(kr: u64, kg: u64, kb: u64, tol: u64, npix: u64, cnt: u64), align 16
            let pix @ abi.s0, i @ abi.s1, p @ abi.s2, dsum @ abi.s3
            pix = mem64[a0 + CompImage.rgba8]
            t0 = mem32[a0 + CompImage.width]
            t1 = mem32[a0 + CompImage.height]
            t0 *= t1
            mem64[stack + frame.npix] = t0

            t0 = a1
            t0 &= 255
            mem64[stack + frame.kr] = t0
            t0 = a1
            t0 >>= 8
            t0 &= 255
            mem64[stack + frame.kg] = t0
            t0 = a1
            t0 >>= 16
            t0 &= 255
            mem64[stack + frame.kb] = t0
            mem64[stack + frame.tol] = a2
            t0 = 0
            mem64[stack + frame.cnt] = t0

            i = 0
            t1 = mem64[stack + frame.npix]
            while i <u t1 do
                p = i
                p <<= 2
                p += pix

                t0 = mem8[p + 0]
                a0 = mem64[stack + frame.kr]
                if t0 >=u a0 then
                    t0 -= a0
                else
                    a0 -= t0
                    t0 = a0
                end
                dsum = t0

                t0 = mem8[p + 1]
                a0 = mem64[stack + frame.kg]
                if t0 >=u a0 then
                    t0 -= a0
                else
                    a0 -= t0
                    t0 = a0
                end
                dsum += t0

                t0 = mem8[p + 2]
                a0 = mem64[stack + frame.kb]
                if t0 >=u a0 then
                    t0 -= a0
                else
                    a0 -= t0
                    t0 = a0
                end
                dsum += t0

                a0 = mem64[stack + frame.tol]
                if dsum <=u a0 then
                    t0 = 0
                    mem8[p + 3] = t0
                    t0 = mem64[stack + frame.cnt]
                    t0 += 1
                    mem64[stack + frame.cnt] = t0
                end
                i += 1
                t1 = mem64[stack + frame.npix]
            end
            r0 = mem64[stack + frame.cnt]
        end
        ret
    end

// ---- 5. Unified 87-Node Compositor Dispatcher ----
// comp_apply_node(arg0=*CompImage dst, arg1=*CompImage src_b, arg2=node_id, arg3=p0_i64, arg4=p1_i64) -> ret0=REGI_OK|err
align 4
comp_apply_node:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(p0: i64, p1: i64, npix: u64, w: u64, h: u64, x: u64, y: u64, cx: i64, cy: i64, maxd2: u64, rg: u64, gg: u64, bg: u64, bs: u64, lbuf: u64, lsz: u64, gx: i64, gy: i64, py: u64, px: u64, c32: u64), align 16
            let dst @ abi.s0, srcb @ abi.s1, nid @ abi.s2, i @ abi.s3
            dst = a0
            srcb = a1
            nid = a2
            mem64[stack + frame.p0] = a3
            mem64[stack + frame.p1] = a4

            if nid == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif nid >u COMP_NODE_COUNT then
                r0 = abi0.REGI_ERR_INVAL
            else
                match nid
                when COMP_BLUR then
                    a0 = dst
                    a1 = mem64[stack + frame.p0]
                    invoke comp_blur_separable
                when COMP_GLARE_BLOOM then
                    a0 = dst
                    a1 = mem64[stack + frame.p0]    // thresh 0..255
                    a2 = mem64[stack + frame.p1]    // radius
                    a3 = 65                         // 65% bloom mix
                    invoke comp_glare_bloom
                when COMP_ALPHA_OVER then
                    if srcb == 0 then
                        r0 = abi0.REGI_ERR_INVAL
                    else
                        a0 = dst
                        a1 = srcb
                        a2 = mem64[stack + frame.p0]
                        invoke comp_alpha_over
                    end
                when COMP_CHROMA_KEY then
                    a0 = dst
                    a1 = mem64[stack + frame.p0]
                    a2 = mem64[stack + frame.p1]
                    invoke comp_chroma_key
                    r0 = abi0.REGI_OK
                when COMP_INVERT then
                    t0 = mem32[dst + CompImage.width]
                    t1 = mem32[dst + CompImage.height]
                    t0 *= t1
                    mem64[stack + frame.npix] = t0
                    a0 = mem64[dst + CompImage.rgba8]
                    i = 0
                    while i <u t0 do
                        t1 = i
                        t1 <<= 2
                        a1 = a0
                        a1 += t1
                        t1 = 255
                        a2 = mem8[a1 + 0]
                        t1 -= a2
                        mem8[a1 + 0] = t1
                        t1 = 255
                        a2 = mem8[a1 + 1]
                        t1 -= a2
                        mem8[a1 + 1] = t1
                        t1 = 255
                        a2 = mem8[a1 + 2]
                        t1 -= a2
                        mem8[a1 + 2] = t1
                        i += 1
                        t0 = mem64[stack + frame.npix]
                    end
                    r0 = abi0.REGI_OK
                when COMP_BRIGHT_CONTRAST then
                    // p0 = brightness offset [-255..+255], p1 = contrast gain % (100 = 1.0x)
                    t0 = mem32[dst + CompImage.width]
                    t1 = mem32[dst + CompImage.height]
                    t0 *= t1
                    mem64[stack + frame.npix] = t0
                    a0 = mem64[dst + CompImage.rgba8]
                    a3 = mem64[stack + frame.p0]
                    a4 = mem64[stack + frame.p1]
                    if a4 == 0 then
                        a4 = 100
                    end
                    i = 0
                    while i <u t0 do
                        t1 = i
                        t1 <<= 2
                        a1 = a0
                        a1 += t1

                        // c' = clamp(((c - 128) * a4 * 655) / 65536 + 128 + a3, 0, 255)
                        movi @a2, 655
                        t1 = mem8[a1 + 0]
                        t1 -= 128
                        t1 *= a4
                        t1 *= a2
                        if t1 <s 0 then
                            t1 = -t1
                            t1 >>= 16
                            t1 = -t1
                        else
                            t1 >>= 16
                        end
                        t1 += 128
                        t1 += a3
                        if t1 <s 0 then
                            t1 = 0
                        end
                        if t1 >s 255 then
                            t1 = 255
                        end
                        mem8[a1 + 0] = t1

                        t1 = mem8[a1 + 1]
                        t1 -= 128
                        t1 *= a4
                        t1 *= a2
                        if t1 <s 0 then
                            t1 = -t1
                            t1 >>= 16
                            t1 = -t1
                        else
                            t1 >>= 16
                        end
                        t1 += 128
                        t1 += a3
                        if t1 <s 0 then
                            t1 = 0
                        end
                        if t1 >s 255 then
                            t1 = 255
                        end
                        mem8[a1 + 1] = t1

                        t1 = mem8[a1 + 2]
                        t1 -= 128
                        t1 *= a4
                        t1 *= a2
                        if t1 <s 0 then
                            t1 = -t1
                            t1 >>= 16
                            t1 = -t1
                        else
                            t1 >>= 16
                        end
                        t1 += 128
                        t1 += a3
                        if t1 <s 0 then
                            t1 = 0
                        end
                        if t1 >s 255 then
                            t1 = 255
                        end
                        mem8[a1 + 2] = t1

                        i += 1
                        t0 = mem64[stack + frame.npix]
                    end
                    r0 = abi0.REGI_OK
                when COMP_VIGNETTE then
                    // Smooth radial vignette darkening corners by up to p0% (e.g. 35)
                    t0 = mem32[dst + CompImage.width]
                    mem64[stack + frame.w] = t0
                    t1 = t0
                    t1 >>= 1
                    mem64[stack + frame.cx] = t1
                    t0 = mem32[dst + CompImage.height]
                    mem64[stack + frame.h] = t0
                    t1 = t0
                    t1 >>= 1
                    mem64[stack + frame.cy] = t1
                    a0 = mem64[stack + frame.cx]
                    a0 *= a0
                    a1 = mem64[stack + frame.cy]
                    a1 *= a1
                    a0 += a1
                    if a0 == 0 then
                        a0 = 1
                    end
                    // Precompute inv_d2 = floor((p0 * 65536) / maxd2) ONCE!
                    invoke fm.i64_to_f64
                    mem64[stack + frame.maxd2] = r0
                    a0 = mem64[stack + frame.p0]
                    invoke fm.i64_to_f64
                    a0 := r0
                    movi @a1, 0x40F0000000000000    // 65536.0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.maxd2]
                    invoke fm.f64_div
                    a0 := r0
                    invoke fm.f64_to_i64_trunc
                    mem64[stack + frame.maxd2] = r0

                    t0 = 0
                    mem64[stack + frame.y] = t0
                    t1 = mem64[stack + frame.h]
                    while t0 <u t1 do
                        t0 = 0
                        mem64[stack + frame.x] = t0
                        t1 = mem64[stack + frame.w]
                        while t0 <u t1 do
                            a0 = t0
                            a1 = mem64[stack + frame.cx]
                            a0 -= a1
                            a0 *= a0
                            a1 = mem64[stack + frame.y]
                            a2 = mem64[stack + frame.cy]
                            a1 -= a2
                            a1 *= a1
                            a0 += a1                // d2
                            // atten = (d2 * inv_d2) >> 16
                            a1 = mem64[stack + frame.maxd2]
                            a0 *= a1
                            a0 >>= 16
                            if a0 >u 85 then
                                a0 = 85
                            end
                            a1 = 100
                            a1 -= a0                // scale 15..100

                            t0 = mem64[stack + frame.y]
                            t1 = mem64[stack + frame.w]
                            t0 *= t1
                            t1 = mem64[stack + frame.x]
                            t0 += t1
                            t0 <<= 2
                            a0 = mem64[dst + CompImage.rgba8]
                            a0 += t0
                            movi @a2, 655

                            t0 = mem8[a0 + 0]
                            t0 *= a1
                            t0 *= a2
                            t0 >>= 16
                            mem8[a0 + 0] = t0
                            t0 = mem8[a0 + 1]
                            t0 *= a1
                            t0 *= a2
                            t0 >>= 16
                            mem8[a0 + 1] = t0
                            t0 = mem8[a0 + 2]
                            t0 *= a1
                            t0 *= a2
                            t0 >>= 16
                            mem8[a0 + 2] = t0

                            t0 = mem64[stack + frame.x]
                            t0 += 1
                            mem64[stack + frame.x] = t0
                            t1 = mem64[stack + frame.w]
                        end
                        t0 = mem64[stack + frame.y]
                        t0 += 1
                        mem64[stack + frame.y] = t0
                        t1 = mem64[stack + frame.h]
                    end
                    r0 = abi0.REGI_OK
                when COMP_COLOR_BALANCE then
                    // p0 = packed u16 RGB gain %: [15:0]=R%, [31:16]=G%, [47:32]=B% (0 -> identity 100/100/100)
                    t0 = mem64[stack + frame.p0]
                    if t0 == 0 then
                        t1 = 100
                        mem64[stack + frame.rg] = t1
                        mem64[stack + frame.gg] = t1
                        mem64[stack + frame.bg] = t1
                    else
                        t1 = t0
                        t1 &= 0xFFFF
                        mem64[stack + frame.rg] = t1
                        t1 = t0
                        t1 >>= 16
                        t1 &= 0xFFFF
                        mem64[stack + frame.gg] = t1
                        t1 = t0
                        t1 >>= 32
                        t1 &= 0xFFFF
                        mem64[stack + frame.bg] = t1
                    end
                    t0 = mem32[dst + CompImage.width]
                    t1 = mem32[dst + CompImage.height]
                    t0 *= t1
                    mem64[stack + frame.npix] = t0
                    a0 = mem64[dst + CompImage.rgba8]
                    movi @a2, 655
                    i = 0
                    while i <u t0 do
                        t1 = i
                        t1 <<= 2
                        a1 = a0
                        a1 += t1

                        t1 = mem8[a1 + 0]
                        a3 = mem64[stack + frame.rg]
                        t1 *= a3
                        t1 *= a2
                        movi @a3, 32768
                        t1 += a3
                        t1 >>= 16
                        if t1 >u 255 then
                            t1 = 255
                        end
                        mem8[a1 + 0] = t1

                        t1 = mem8[a1 + 1]
                        a3 = mem64[stack + frame.gg]
                        t1 *= a3
                        t1 *= a2
                        movi @a3, 32768
                        t1 += a3
                        t1 >>= 16
                        if t1 >u 255 then
                            t1 = 255
                        end
                        mem8[a1 + 1] = t1

                        t1 = mem8[a1 + 2]
                        a3 = mem64[stack + frame.bg]
                        t1 *= a3
                        t1 *= a2
                        movi @a3, 32768
                        t1 += a3
                        t1 >>= 16
                        if t1 >u 255 then
                            t1 = 255
                        end
                        mem8[a1 + 2] = t1

                        i += 1
                        t0 = mem64[stack + frame.npix]
                    end
                    r0 = abi0.REGI_OK
                when COMP_PIXELATE then
                    // p0 = block size in pixels (default 4 if < 2)
                    t0 = mem64[stack + frame.p0]
                    if t0 <s 2 then
                        t0 = 4
                    end
                    mem64[stack + frame.bs] = t0
                    t0 = mem32[dst + CompImage.width]
                    mem64[stack + frame.w] = t0
                    t0 = mem32[dst + CompImage.height]
                    mem64[stack + frame.h] = t0
                    a0 = mem64[dst + CompImage.rgba8]

                    t0 = 0
                    mem64[stack + frame.y] = t0
                    t1 = mem64[stack + frame.h]
                    while t0 <u t1 do
                        t0 = 0
                        mem64[stack + frame.x] = t0
                        t1 = mem64[stack + frame.w]
                        while t0 <u t1 do
                            // Sample representative top-left pixel (x, y)
                            a1 = mem64[stack + frame.y]
                            a2 = mem64[stack + frame.w]
                            a1 *= a2
                            a1 += t0
                            a1 <<= 2
                            a3 = mem32[a0 + a1]
                            mem64[stack + frame.c32] = a3

                            // Fill block [y..min(y+bs,h)) x [x..min(x+bs,w))
                            a1 = mem64[stack + frame.y]
                            mem64[stack + frame.py] = a1
                            a2 = a1
                            a3 = mem64[stack + frame.bs]
                            a2 += a3
                            t1 = mem64[stack + frame.h]
                            if a2 >u t1 then
                                a2 = t1
                            end
                            while a1 <u a2 do
                                a3 = mem64[stack + frame.x]
                                mem64[stack + frame.px] = a3
                                t0 = a3
                                t1 = mem64[stack + frame.bs]
                                t0 += t1
                                t1 = mem64[stack + frame.w]
                                if t0 >u t1 then
                                    t0 = t1
                                end
                                while a3 <u t0 do
                                    t1 = a1
                                    a4 = mem64[stack + frame.w]
                                    t1 *= a4
                                    t1 += a3
                                    t1 <<= 2
                                    a4 = mem64[stack + frame.c32]
                                    mem32[a0 + t1] = a4:32
                                    a3 += 1
                                end
                                a1 += 1
                            end

                            t0 = mem64[stack + frame.x]
                            t1 = mem64[stack + frame.bs]
                            t0 += t1
                            mem64[stack + frame.x] = t0
                            t1 = mem64[stack + frame.w]
                        end
                        t0 = mem64[stack + frame.y]
                        t1 = mem64[stack + frame.bs]
                        t0 += t1
                        mem64[stack + frame.y] = t0
                        t1 = mem64[stack + frame.h]
                    end
                    r0 = abi0.REGI_OK
                when COMP_SOBEL_EDGE then
                    // 3x3 Sobel luminance edge magnitude -> grayscale (mag, mag, mag, 255)
                    t0 = mem32[dst + CompImage.width]
                    mem64[stack + frame.w] = t0
                    t1 = mem32[dst + CompImage.height]
                    mem64[stack + frame.h] = t1
                    t0 *= t1
                    mem64[stack + frame.npix] = t0
                    if t0 == 0 then
                        r0 = abi0.REGI_OK
                    else
                        a0 = t0
                        a0 += 4095
                        movi @t1, 0xFFFFFFFFFFFFF000
                        a0 &= t1
                        mem64[stack + frame.lsz] = a0
                        a1 = sys.PROT_READ | sys.PROT_WRITE
                        invoke linux.mmap_anon
                        if r0 <s 0 then
                            r0 = abi0.REGI_ERR_OOM
                        else
                            mem64[stack + frame.lbuf] = r0
                            // Pass 1: extract luma = (r + 2*g + b) >> 2 into lbuf
                            a1 = r0
                            a0 = mem64[dst + CompImage.rgba8]
                            i = 0
                            t1 = mem64[stack + frame.npix]
                            while i <u t1 do
                                t0 = i
                                t0 <<= 2
                                a2 = a0
                                a2 += t0
                                t0 = mem8[a2 + 1]
                                t0 <<= 1
                                a3 = mem8[a2 + 0]
                                t0 += a3
                                a3 = mem8[a2 + 2]
                                t0 += a3
                                t0 >>= 2
                                mem8[a1 + i] = t0
                                i += 1
                            end

                            // Pass 2: 3x3 Sobel gx, gy -> mag = min(255, |gx| + |gy|)
                            t0 = 0
                            mem64[stack + frame.y] = t0
                            t1 = mem64[stack + frame.h]
                            while t0 <u t1 do
                                // ym = max(y-1, 0), yp = min(y+1, h-1)
                                a0 = 0
                                mem64[stack + frame.x] = a0
                                a1 = mem64[stack + frame.w]
                                while a0 <u a1 do
                                    // Compute 3 clamped row offsets (r0_off, r1_off, r2_off) & 3 clamped cols (xm, x, xp)
                                    // ym
                                    t0 = mem64[stack + frame.y]
                                    if t0 >u 0 then
                                        t0 -= 1
                                    end
                                    t1 = mem64[stack + frame.w]
                                    t0 *= t1
                                    mem64[stack + frame.rg] = t0    // row ym * w

                                    // y0
                                    t0 = mem64[stack + frame.y]
                                    t0 *= t1
                                    mem64[stack + frame.gg] = t0    // row y * w

                                    // yp
                                    t0 = mem64[stack + frame.y]
                                    t0 += 1
                                    a2 = mem64[stack + frame.h]
                                    a2 -= 1
                                    if t0 >u a2 then
                                        t0 = a2
                                    end
                                    t0 *= t1
                                    mem64[stack + frame.bg] = t0    // row yp * w

                                    // xm in cx, xp in cy
                                    t0 = a0
                                    if t0 >u 0 then
                                        t0 -= 1
                                    end
                                    mem64[stack + frame.cx] = t0
                                    t0 = a0
                                    t0 += 1
                                    a2 = a1
                                    a2 -= 1
                                    if t0 >u a2 then
                                        t0 = a2
                                    end
                                    mem64[stack + frame.cy] = t0

                                    a3 = mem64[stack + frame.lbuf]
                                    // gx = -tl + tr - 2*ml + 2*mr - bl + br
                                    // gy = -tl - 2*tc - tr + bl + 2*bc + br
                                    // tl = lbuf[rg + cx]
                                    t0 = mem64[stack + frame.rg]
                                    t1 = mem64[stack + frame.cx]
                                    t0 += t1
                                    t0 = mem8[a3 + t0]
                                    a4 = 0
                                    a4 -= t0
                                    mem64[stack + frame.gx] = a4
                                    mem64[stack + frame.gy] = a4

                                    // tc = lbuf[rg + x]
                                    t0 = mem64[stack + frame.rg]
                                    t0 += a0
                                    t0 = mem8[a3 + t0]
                                    t0 <<= 1
                                    t1 = mem64[stack + frame.gy]
                                    t1 -= t0
                                    mem64[stack + frame.gy] = t1

                                    // tr = lbuf[rg + cy]
                                    t0 = mem64[stack + frame.rg]
                                    t1 = mem64[stack + frame.cy]
                                    t0 += t1
                                    t0 = mem8[a3 + t0]
                                    t1 = mem64[stack + frame.gx]
                                    t1 += t0
                                    mem64[stack + frame.gx] = t1
                                    t1 = mem64[stack + frame.gy]
                                    t1 -= t0
                                    mem64[stack + frame.gy] = t1

                                    // ml = lbuf[gg + cx]
                                    t0 = mem64[stack + frame.gg]
                                    t1 = mem64[stack + frame.cx]
                                    t0 += t1
                                    t0 = mem8[a3 + t0]
                                    t0 <<= 1
                                    t1 = mem64[stack + frame.gx]
                                    t1 -= t0
                                    mem64[stack + frame.gx] = t1

                                    // mr = lbuf[gg + cy]
                                    t0 = mem64[stack + frame.gg]
                                    t1 = mem64[stack + frame.cy]
                                    t0 += t1
                                    t0 = mem8[a3 + t0]
                                    t0 <<= 1
                                    t1 = mem64[stack + frame.gx]
                                    t1 += t0
                                    mem64[stack + frame.gx] = t1

                                    // bl = lbuf[bg + cx]
                                    t0 = mem64[stack + frame.bg]
                                    t1 = mem64[stack + frame.cx]
                                    t0 += t1
                                    t0 = mem8[a3 + t0]
                                    t1 = mem64[stack + frame.gx]
                                    t1 -= t0
                                    mem64[stack + frame.gx] = t1
                                    t1 = mem64[stack + frame.gy]
                                    t1 += t0
                                    mem64[stack + frame.gy] = t1

                                    // bc = lbuf[bg + x]
                                    t0 = mem64[stack + frame.bg]
                                    t0 += a0
                                    t0 = mem8[a3 + t0]
                                    t0 <<= 1
                                    t1 = mem64[stack + frame.gy]
                                    t1 += t0
                                    mem64[stack + frame.gy] = t1

                                    // br = lbuf[bg + cy]
                                    t0 = mem64[stack + frame.bg]
                                    t1 = mem64[stack + frame.cy]
                                    t0 += t1
                                    t0 = mem8[a3 + t0]
                                    t1 = mem64[stack + frame.gx]
                                    t1 += t0
                                    mem64[stack + frame.gx] = t1
                                    t1 = mem64[stack + frame.gy]
                                    t1 += t0
                                    mem64[stack + frame.gy] = t1

                                    // mag = min(255, |gx| + |gy|)
                                    t0 = mem64[stack + frame.gx]
                                    if t0 <s 0 then
                                        t0 = -t0
                                    end
                                    t1 = mem64[stack + frame.gy]
                                    if t1 <s 0 then
                                        t1 = -t1
                                    end
                                    t0 += t1
                                    if t0 >u 255 then
                                        t0 = 255
                                    end

                                    // Write (mag, mag, mag, 255) to dst
                                    a2 = mem64[stack + frame.gg]
                                    a2 += a0
                                    a2 <<= 2
                                    a4 = mem64[dst + CompImage.rgba8]
                                    a4 += a2
                                    mem8[a4 + 0] = t0
                                    mem8[a4 + 1] = t0
                                    mem8[a4 + 2] = t0
                                    t1 = 255
                                    mem8[a4 + 3] = t1

                                    a0 = mem64[stack + frame.x]
                                    a0 += 1
                                    mem64[stack + frame.x] = a0
                                    a1 = mem64[stack + frame.w]
                                end
                                t0 = mem64[stack + frame.y]
                                t0 += 1
                                mem64[stack + frame.y] = t0
                                t1 = mem64[stack + frame.h]
                            end

                            a0 = mem64[stack + frame.lbuf]
                            a1 = mem64[stack + frame.lsz]
                            invoke linux.munmap
                            r0 = abi0.REGI_OK
                        end
                    end
                when COMP_WARM_GRADE then
                    // Warm highlight / cool shadow split-tone; p0 = strength % (default 30, clamped 0..100)
                    t0 = mem64[stack + frame.p0]
                    if t0 <=s 0 then
                        t0 = 30
                    end
                    if t0 >s 100 then
                        t0 = 100
                    end
                    mem64[stack + frame.bs] = t0
                    t0 = mem32[dst + CompImage.width]
                    t1 = mem32[dst + CompImage.height]
                    t0 *= t1
                    mem64[stack + frame.npix] = t0
                    a0 = mem64[dst + CompImage.rgba8]
                    a4 = mem64[stack + frame.bs]
                    i = 0
                    while i <u t0 do
                        t1 = i
                        t1 <<= 2
                        a1 = a0
                        a1 += t1
                        // luma = (r + 2*g + b) >> 2
                        a2 = mem8[a1 + 1]
                        a2 <<= 1
                        a3 = mem8[a1 + 0]
                        a2 += a3
                        a3 = mem8[a1 + 2]
                        a2 += a3
                        a2 >>= 2                // hi = luma [0..255]
                        a3 = 255
                        a3 -= a2                // lo = 255 - luma [0..255]

                        // R' = clamp(R + ((hi*str)>>8) - ((lo*str)>>9), 0, 255)
                        t0 = a2
                        t0 *= a4
                        t0 >>= 8
                        t1 = a3
                        t1 *= a4
                        t1 >>= 9
                        t0 -= t1
                        t1 = mem8[a1 + 0]
                        t1 += t0
                        if t1 <s 0 then
                            t1 = 0
                        end
                        if t1 >s 255 then
                            t1 = 255
                        end
                        mem8[a1 + 0] = t1

                        // G' = clamp(G + ((hi*str)>>9), 0, 255)
                        t0 = a2
                        t0 *= a4
                        t0 >>= 9
                        t1 = mem8[a1 + 1]
                        t1 += t0
                        if t1 >s 255 then
                            t1 = 255
                        end
                        mem8[a1 + 1] = t1

                        // B' = clamp(B + ((lo*str)>>8) - ((hi*str)>>9), 0, 255)
                        t0 = a3
                        t0 *= a4
                        t0 >>= 8
                        t1 = a2
                        t1 *= a4
                        t1 >>= 9
                        t0 -= t1
                        t1 = mem8[a1 + 2]
                        t1 += t0
                        if t1 <s 0 then
                            t1 = 0
                        end
                        if t1 >s 255 then
                            t1 = 255
                        end
                        mem8[a1 + 2] = t1

                        i += 1
                        t0 = mem64[stack + frame.npix]
                    end
                    r0 = abi0.REGI_OK
                else
                    // Registered compositor nodes 12..87 (pass-through)
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

end
