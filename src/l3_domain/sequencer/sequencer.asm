// src/l3_domain/sequencer/sequencer.asm — Layer 3: M8b 128-Channel Video Sequence Editor
//   128 Channels, 13 Canonical Transitions, 12 Strip Modifiers (8 Video + 4 Audio),
//   Deterministic f64 Audio DSP & OpenTimelineIO (.otio) JSON Exporter
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/fmt.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "std/fmt.asm" as fmt
import "std/ds/bytebuf.asm" as bb

if_arch x86
    bits 64
end

// ---- Canonical Constants ----

SEQ_MAX_CHANNELS        = 128

// All 13 Canonical Transitions (1..13; 0 = NONE / default alpha-over)
SEQ_TRANS_NONE          = 0
SEQ_TRANS_CROSS         = 1
SEQ_TRANS_GAMMA_CROSS   = 2
SEQ_TRANS_WIPE          = 3
SEQ_TRANS_ADD           = 4
SEQ_TRANS_SUBTRACT      = 5
SEQ_TRANS_MULTIPLY      = 6
SEQ_TRANS_ALPHA_OVER    = 7
SEQ_TRANS_ALPHA_UNDER   = 8
SEQ_TRANS_OVER_DROP     = 9
SEQ_TRANS_GLOW          = 10
SEQ_TRANS_SPEED         = 11
SEQ_TRANS_TRANSFORM     = 12
SEQ_TRANS_COLORMIX      = 13
SEQ_TRANS_COUNT         = 13

// All 12 Strip Modifiers (1..8 Video + 9..12 Audio; 0 = NONE)
SEQ_MOD_NONE            = 0
SEQ_MOD_COLOR_BALANCE   = 1
SEQ_MOD_CURVES          = 2
SEQ_MOD_HUE_CORRECT     = 3
SEQ_MOD_BRIGHT_CONTRAST = 4
SEQ_MOD_MASK            = 5
SEQ_MOD_WHITE_BALANCE   = 6
SEQ_MOD_TONEMAP         = 7
SEQ_MOD_BLUR            = 8
SEQ_MOD_EQ              = 9
SEQ_MOD_PITCH           = 10
SEQ_MOD_ECHO            = 11
SEQ_MOD_COMPRESSOR      = 12
SEQ_MOD_COUNT           = 12

// Strip Kinds
SEQ_KIND_COLOR          = 0
SEQ_KIND_IMAGE          = 1
SEQ_KIND_TRANSITION     = 2
SEQ_KIND_AUDIO          = 3
SEQ_KIND_COMPOSITOR     = 4

// Audio Echo Fixed Delay (samples)
SEQ_ECHO_DELAY          = 4

// Internal f64 Constants
SEQ_F64_256             = 0x4070000000000000    // 256.0

// ---- ABI Structs ----

struct SeqStrip, layout=c
    channel:     u32            // +0   1..128
    kind:        u32            // +4   SEQ_KIND_*
    start_frame: i32            // +8   inclusive
    end_frame:   i32            // +12  exclusive
    trans_kind:  u32            // +16  SEQ_TRANS_*
    mod_kind:    u32            // +20  SEQ_MOD_*
    width:       u32            // +24  source image width (0 => timeline width)
    height:      u32            // +28  source image height (0 => timeline height)
    color_rgba:  u32            // +32  packed RGBA8 (byte0=R, byte1=G, byte2=B, byte3=A)
    flags:       u32            // +36
    opacity:     u64            // +40  IEEE-754 f64 [0.0, 1.0]
    img_ptr:     u64            // +48  *u8 RGBA8 pixels (SEQ_KIND_IMAGE)
    mod_param:   u64            // +56  IEEE-754 f64 modifier parameter
    name:        u8[32]         // +64..95 NUL-terminated ASCII label
end
assert SeqStrip.SIZE == 96
assert SeqStrip.opacity == 40
assert SeqStrip.name == 64

struct SeqTimeline, layout=c
    strips_ptr:   u64           // +0   *SeqStrip array
    strip_count:  u32           // +8
    fps:          u32           // +12
    width:        u32           // +16
    height:       u32           // +20
    total_frames: u32           // +24
    _pad:         u32           // +28
    _res:         u64[2]        // +32..47
end
assert SeqTimeline.SIZE == 48
assert SeqTimeline.strip_count == 8
assert SeqTimeline.total_frames == 24

// ---- Contracts ----

contract seq_max_channels
    inputs    none
    outputs   abi.ret0
    clobbers  none
    stack_max 0
    stack_net 0
end

contract seq_trans_count
    inputs    none
    outputs   abi.ret0
    clobbers  none
    stack_max 0
    stack_net 0
end

contract seq_mod_count
    inputs    none
    outputs   abi.ret0
    clobbers  none
    stack_max 0
    stack_net 0
end

contract _seq_sext32
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract _seq_clamp_u8
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  flags
    stack_max 0
    stack_net 0
end

contract _seq_blend_chan
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _seq_blend_pixel
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract _seq_eval_strip
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

contract seq_eval_frame_rgba8
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract seq_audio_dsp
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _seq_bb_push_u64_dec
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract _seq_bb_push_i64_dec
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract seq_export_otio
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

// ---- Read-Only Data (OTIO JSON Fragments) ----

region rodata
s_otio_open:     byte "{\"OTIO_SCHEMA\":\"Timeline.1\",\"name\":\"Regigigas\",\"tracks\":{\"OTIO_SCHEMA\":\"Stack.1\",\"children\":[{\"OTIO_SCHEMA\":\"Track.1\",\"kind\":\"Video\",\"children\":["
s_otio_open_end:
s_otio_clip0:    byte "{\"OTIO_SCHEMA\":\"Clip.1\",\"name\":\""
s_otio_clip0_end:
s_otio_defname:  byte "strip_"
s_otio_defname_end:
s_otio_clip1:    byte "\",\"source_range\":{\"OTIO_SCHEMA\":\"TimeRange.1\",\"start_time\":{\"OTIO_SCHEMA\":\"RationalTime.1\",\"rate\":"
s_otio_clip1_end:
s_otio_val:      byte ",\"value\":"
s_otio_val_end:
s_otio_dur:      byte "},\"duration\":{\"OTIO_SCHEMA\":\"RationalTime.1\",\"rate\":"
s_otio_dur_end:
s_otio_clip_end: byte "}}}"
s_otio_clip_end_end:
s_otio_close:    byte "]}]}}"
s_otio_close_end:
end

// ---- Portable Code ----

region text

// seq_max_channels() -> ret0=128
align 4
seq_max_channels:
    do
        let r0 @ abi.ret0
        r0 = SEQ_MAX_CHANNELS
        ret
    end

// seq_trans_count() -> ret0=13
align 4
seq_trans_count:
    do
        let r0 @ abi.ret0
        r0 = SEQ_TRANS_COUNT
        ret
    end

// seq_mod_count() -> ret0=12
align 4
seq_mod_count:
    do
        let r0 @ abi.ret0
        r0 = SEQ_MOD_COUNT
        ret
    end

// _seq_sext32(arg0=u32_in_u64) -> ret0=i64
align 4
_seq_sext32:
    do
        let a0 @ abi.arg0, r0 @ abi.ret0, t0 @ abi.t0, t1 @ abi.t1
        r0 = a0
        movi @t0, 0x80000000
        t1 = r0
        t1 &= t0
        if t1 ~= 0 then
            movi @t0, 0xFFFFFFFF00000000
            r0 |= t0
        end
        ret
    end

// _seq_clamp_u8(arg0=i64_val) -> ret0=u64 in [0, 255]
align 4
_seq_clamp_u8:
    do
        let a0 @ abi.arg0, r0 @ abi.ret0
        r0 = a0
        if r0 <s 0 then
            r0 = 0
        elseif r0 >s 255 then
            r0 = 255
        end
        ret
    end

// _seq_blend_chan(arg0=dst_c, arg1=src_c, arg2=tkind, arg3=effa, arg4=dst_a) -> ret0=out_c [0..255]
align 4
_seq_blend_chan:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let dc @ abi.s0, sc @ abi.s1, tk @ abi.s2, ea @ abi.s3, da @ abi.s4
            dc = a0
            sc = a1
            tk = a2
            ea = a3
            da = a4

            if tk == SEQ_TRANS_ADD then
                t0 = sc
                t0 *= ea
                t0 >>= 8
                t0 += dc
                if t0 >s 255 then
                    t0 = 255
                end
                r0 = t0
            elseif tk == SEQ_TRANS_GLOW then
                t0 = sc
                t0 *= ea
                t0 >>= 8
                t0 += dc
                if t0 >s 255 then
                    t0 = 255
                end
                r0 = t0
            elseif tk == SEQ_TRANS_SUBTRACT then
                t0 = sc
                t0 *= ea
                t0 >>= 8
                t1 = dc
                t1 -= t0
                if t1 <s 0 then
                    t1 = 0
                end
                r0 = t1
            elseif tk == SEQ_TRANS_MULTIPLY then
                // Exact floor((dc * sc) / 255) = ((prod + 1 + (prod >> 8)) >> 8) for 0..65025
                t0 = dc
                t0 *= sc
                t1 = t0
                t1 >>= 8
                t0 += t1
                t0 += 1
                t0 >>= 8
                // Blend dc toward mul_c by effa
                t0 *= ea
                t1 = 256
                t1 -= ea
                t1 *= dc
                t0 += t1
                t0 >>= 8
                r0 = t0
            elseif tk == SEQ_TRANS_ALPHA_UNDER then
                if da <u 255 then
                    t0 = da
                    t0 >>= 7
                    t0 += da
                    t1 = 256
                    t1 -= t0
                    t1 *= ea
                    t1 >>= 8
                    // ua in t1
                    t0 = 256
                    t0 -= t1
                    t0 *= dc
                    t1 *= sc
                    t0 += t1
                    t0 >>= 8
                    r0 = t0
                else
                    r0 = dc
                end
            else
                // Standard alpha-over / cross / wipe / gamma-cross / fallback
                t0 = 256
                t0 -= ea
                t0 *= dc
                t1 = sc
                t1 *= ea
                t0 += t1
                t0 >>= 8
                r0 = t0
            end
        end
        ret
    end

// _seq_blend_pixel(arg0=dst_rgba, arg1=src_rgba, arg2=trans_kind, arg3=w256, arg4=bright_off) -> ret0=out_rgba
align 4
_seq_blend_pixel:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(dr: u64, dg: u64, db: u64, da: u64, sr: u64, sg: u64, sb: u64, out_r: u64, out_g: u64), align 16
            let dstp @ abi.s0, srcp @ abi.s1, tk @ abi.s2, effa @ abi.s3, boff @ abi.s4
            dstp = a0
            srcp = a1
            tk = a2
            effa = a3
            boff = a4

            // Unpack dst RGBA8
            t0 = dstp
            t0 &= 255
            mem64[stack + frame.dr] = t0
            t0 = dstp
            t0 >>= 8
            t0 &= 255
            mem64[stack + frame.dg] = t0
            t0 = dstp
            t0 >>= 16
            t0 &= 255
            mem64[stack + frame.db] = t0
            t0 = dstp
            t0 >>= 24
            t0 &= 255
            mem64[stack + frame.da] = t0

            // Unpack src RGBA8 + apply brightness offset if nonzero
            t0 = srcp
            t0 &= 255
            if boff ~= 0 then
                t0 += boff
                a0 = t0
                invoke _seq_clamp_u8
                t0 = r0
            end
            mem64[stack + frame.sr] = t0

            t0 = srcp
            t0 >>= 8
            t0 &= 255
            if boff ~= 0 then
                t0 += boff
                a0 = t0
                invoke _seq_clamp_u8
                t0 = r0
            end
            mem64[stack + frame.sg] = t0

            t0 = srcp
            t0 >>= 16
            t0 &= 255
            if boff ~= 0 then
                t0 += boff
                a0 = t0
                invoke _seq_clamp_u8
                t0 = r0
            end
            mem64[stack + frame.sb] = t0

            // src_a in [0..255] -> src_a_256 = src_a + (src_a >> 7) in [0..256]
            // effa = (src_a_256 * w256) >> 8 in [0..256]
            t0 = srcp
            t0 >>= 24
            t0 &= 255
            t1 = t0
            t1 >>= 7
            t0 += t1
            effa *= t0
            effa >>= 8

            // Blend R
            a0 = mem64[stack + frame.dr]
            a1 = mem64[stack + frame.sr]
            a2 = tk
            a3 = effa
            a4 = mem64[stack + frame.da]
            invoke _seq_blend_chan
            mem64[stack + frame.out_r] = r0

            // Blend G
            a0 = mem64[stack + frame.dg]
            a1 = mem64[stack + frame.sg]
            a2 = tk
            a3 = effa
            a4 = mem64[stack + frame.da]
            invoke _seq_blend_chan
            mem64[stack + frame.out_g] = r0

            // Blend B
            a0 = mem64[stack + frame.db]
            a1 = mem64[stack + frame.sb]
            a2 = tk
            a3 = effa
            a4 = mem64[stack + frame.da]
            invoke _seq_blend_chan
            t1 = r0

            // Pack R | (G << 8) | (B << 16) | (255 << 24)
            t1 <<= 16
            t0 = mem64[stack + frame.out_g]
            t0 <<= 8
            t1 |= t0
            t0 = mem64[stack + frame.out_r]
            t1 |= t0
            movi @t0, 0xFF000000
            t1 |= t0
            r0 = t1
        end
        ret
    end

// _seq_eval_strip(arg0=*SeqTimeline tl, arg1=*SeqStrip st, arg2=frame_idx, arg3=*u8 out_rgba8)
align 4
_seq_eval_strip:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(outp: u64, tlw: u64, tlh: u64, tk: u64, w256: u64, wipex: u64, boff: u64, skind: u64, imptr: u64, imw: u64, imh: u64, tf64: u64, opf64: u64, num: u64, den: u64), align 16
            let tlp @ abi.s0, stp @ abi.s1, fidx @ abi.s2, py @ abi.s3, px @ abi.s4
            tlp = a0
            stp = a1
            fidx = a2
            mem64[stack + frame.outp] = a3

            // Skip audio strips during video frame compositing
            t0 = mem32[stp + SeqStrip.kind]
            mem64[stack + frame.skind] = t0
            if t0 ~= SEQ_KIND_AUDIO then
                t1 = mem32[tlp + SeqTimeline.width]
                mem64[stack + frame.tlw] = t1
                t1 = mem32[tlp + SeqTimeline.height]
                mem64[stack + frame.tlh] = t1

                // Validate image pointer if SEQ_KIND_IMAGE
                t1 = 1
                if t0 == SEQ_KIND_IMAGE then
                    a0 = mem64[stp + SeqStrip.img_ptr]
                    mem64[stack + frame.imptr] = a0
                    if a0 == 0 then
                        t1 = 0
                    else
                        a1 = mem32[stp + SeqStrip.width]
                        if a1 == 0 then
                            a1 = mem64[stack + frame.tlw]
                        end
                        mem64[stack + frame.imw] = a1
                        a1 = mem32[stp + SeqStrip.height]
                        if a1 == 0 then
                            a1 = mem64[stack + frame.tlh]
                        end
                        mem64[stack + frame.imh] = a1
                    end
                end

                if t1 ~= 0 then
                    // Compute progress t = (frame_idx - start_frame) / (end_frame - start_frame)
                    a0 = mem32[stp + SeqStrip.start_frame]
                    invoke _seq_sext32
                    py = r0
                    a0 = mem32[stp + SeqStrip.end_frame]
                    invoke _seq_sext32
                    px = r0

                    t0 = fidx
                    t0 -= py
                    mem64[stack + frame.num] = t0
                    t1 = px
                    t1 -= py
                    mem64[stack + frame.den] = t1

                    a0 = mem64[stack + frame.num]
                    invoke fm.i64_to_f64
                    py = r0
                    a0 = mem64[stack + frame.den]
                    invoke fm.i64_to_f64
                    a1 = r0
                    a0 = py
                    invoke fm.f64_div
                    mem64[stack + frame.tf64] = r0

                    // Clamp opacity to [0.0, 1.0]
                    a0 = mem64[stp + SeqStrip.opacity]
                    movi @a1, fm.F64_ZERO
                    invoke fm.f64_max
                    a0 = r0
                    movi @a1, fm.F64_ONE
                    invoke fm.f64_min
                    mem64[stack + frame.opf64] = r0

                    // Compute effective strip weight w256 in [0..256]
                    t0 = mem32[stp + SeqStrip.trans_kind]
                    mem64[stack + frame.tk] = t0
                    if t0 == SEQ_TRANS_CROSS then
                        a0 = mem64[stack + frame.tf64]
                        a1 = mem64[stack + frame.opf64]
                        invoke fm.f64_mul
                        py = r0
                    elseif t0 == SEQ_TRANS_GAMMA_CROSS then
                        a0 = mem64[stack + frame.tf64]
                        invoke fm.f64_sqrt
                        a0 = r0
                        a1 = mem64[stack + frame.opf64]
                        invoke fm.f64_mul
                        py = r0
                    else
                        py = mem64[stack + frame.opf64]
                    end

                    a0 = py
                    movi @a1, SEQ_F64_256
                    invoke fm.f64_mul
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    t0 = r0
                    if t0 <s 0 then
                        t0 = 0
                    elseif t0 >s 256 then
                        t0 = 256
                    end
                    mem64[stack + frame.w256] = t0

                    // Compute wipe_x = trunc(t * width) if SEQ_TRANS_WIPE
                    t0 = mem64[stack + frame.tk]
                    if t0 == SEQ_TRANS_WIPE then
                        a0 = mem64[stack + frame.tlw]
                        invoke fm.i64_to_f64
                        a1 = r0
                        a0 = mem64[stack + frame.tf64]
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.wipex] = r0
                    else
                        t1 = 0
                        mem64[stack + frame.wipex] = t1
                    end

                    // Video strip modifier: SEQ_MOD_BRIGHT_CONTRAST (4)
                    t0 = mem32[stp + SeqStrip.mod_kind]
                    if t0 == SEQ_MOD_BRIGHT_CONTRAST then
                        a0 = mem64[stp + SeqStrip.mod_param]
                        invoke fm.f64_to_i64_trunc
                        mem64[stack + frame.boff] = r0
                    else
                        t1 = 0
                        mem64[stack + frame.boff] = t1
                    end

                    // Raster loop over py = 0..tlh-1, px = 0..tlw-1
                    py = 0
                    t0 = mem64[stack + frame.tlh]
                    while py <u t0 do
                        px = 0
                        t1 = mem64[stack + frame.tlw]
                        while px <u t1 do
                            // Horizontal wipe test
                            a0 = mem64[stack + frame.tk]
                            a1 = 1
                            if a0 == SEQ_TRANS_WIPE then
                                a2 = mem64[stack + frame.wipex]
                                if px >=s a2 then
                                    a1 = 0
                                end
                            end

                            if a1 ~= 0 then
                                // Source pixel RGBA8
                                a0 = mem64[stack + frame.skind]
                                if a0 == SEQ_KIND_IMAGE then
                                    a2 = mem64[stack + frame.imw]
                                    a3 = mem64[stack + frame.imh]
                                    if px <u a2 then
                                        if py <u a3 then
                                            t0 = py
                                            t0 *= a2
                                            t0 += px
                                            t0 <<= 2
                                            a4 = mem64[stack + frame.imptr]
                                            a1 = mem32[a4 + t0]
                                        else
                                            a1 = 0
                                        end
                                    else
                                        a1 = 0
                                    end
                                else
                                    a1 = mem32[stp + SeqStrip.color_rgba]
                                end

                                // Destination pixel offset
                                t0 = py
                                t1 = mem64[stack + frame.tlw]
                                t0 *= t1
                                t0 += px
                                t0 <<= 2
                                a2 = mem64[stack + frame.outp]
                                a0 = mem32[a2 + t0]

                                a2 = mem64[stack + frame.tk]
                                a3 = mem64[stack + frame.w256]
                                a4 = mem64[stack + frame.boff]
                                invoke _seq_blend_pixel

                                // Write blended pixel back to out_rgba8
                                t0 = py
                                t1 = mem64[stack + frame.tlw]
                                t0 *= t1
                                t0 += px
                                t0 <<= 2
                                a2 = mem64[stack + frame.outp]
                                mem32[a2 + t0] = r0:32
                            end

                            px += 1
                            t1 = mem64[stack + frame.tlw]
                        end
                        py += 1
                        t0 = mem64[stack + frame.tlh]
                    end
                end
            end
        end
        ret
    end

// seq_eval_frame_rgba8(arg0=*SeqTimeline tl, arg1=frame_idx, arg2=*u8 out_rgba8) -> ret0=active_strip_count
align 4
seq_eval_frame_rgba8:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(acnt: u64, scnt: u64, sarr: u64, stp: u64, st_start: u64), align 16
            let tlp @ abi.s0, fidx @ abi.s1, outp @ abi.s2, chan @ abi.s3, sidx @ abi.s4
            tlp = a0
            fidx = a1
            outp = a2
            t0 = 0
            mem64[stack + frame.acnt] = t0

            if tlp ~= 0 then
                if outp ~= 0 then
                    // Clear output buffer to opaque black 0xFF000000
                    t0 = mem32[tlp + SeqTimeline.width]
                    t1 = mem32[tlp + SeqTimeline.height]
                    t0 *= t1
                    if t0 ~= 0 then
                        sidx = 0
                        movi @chan, 0xFF000000
                        while sidx <u t0 do
                            t1 = sidx
                            t1 <<= 2
                            mem32[outp + t1] = chan:32
                            sidx += 1
                        end

                        t0 = mem64[tlp + SeqTimeline.strips_ptr]
                        mem64[stack + frame.sarr] = t0
                        t1 = mem32[tlp + SeqTimeline.strip_count]
                        mem64[stack + frame.scnt] = t1

                        if t0 ~= 0 then
                            if t1 ~= 0 then
                                // Evaluate active strips in ascending channel order 1..128
                                chan = 1
                                while chan <=u SEQ_MAX_CHANNELS do
                                    sidx = 0
                                    t1 = mem64[stack + frame.scnt]
                                    while sidx <u t1 do
                                        // Strip offset = sidx * 96 = (sidx << 6) + (sidx << 5)
                                        t0 = sidx
                                        t0 <<= 6
                                        a0 = sidx
                                        a0 <<= 5
                                        t0 += a0
                                        a1 = mem64[stack + frame.sarr]
                                        t0 += a1
                                        mem64[stack + frame.stp] = t0

                                        a0 = mem32[t0 + SeqStrip.channel]
                                        if a0 == chan then
                                            a0 = mem32[t0 + SeqStrip.start_frame]
                                            invoke _seq_sext32
                                            mem64[stack + frame.st_start] = r0

                                            t0 = mem64[stack + frame.stp]
                                            a0 = mem32[t0 + SeqStrip.end_frame]
                                            invoke _seq_sext32
                                            t1 = r0
                                            t0 = mem64[stack + frame.st_start]

                                            if fidx >=s t0 then
                                                if fidx <s t1 then
                                                    t0 = mem64[stack + frame.acnt]
                                                    t0 += 1
                                                    mem64[stack + frame.acnt] = t0

                                                    a0 = tlp
                                                    a1 = mem64[stack + frame.stp]
                                                    a2 = fidx
                                                    a3 = outp
                                                    invoke _seq_eval_strip
                                                end
                                            end
                                        end

                                        sidx += 1
                                        t1 = mem64[stack + frame.scnt]
                                    end
                                    chan += 1
                                end
                            end
                        end
                    end
                end
            end

            r0 = mem64[stack + frame.acnt]
        end
        ret
    end

// seq_audio_dsp(arg0=*u64 samples_f64, arg1=sample_count, arg2=mod_kind, arg3=p0_f64, arg4=p1_f64) -> ret0=REGI_OK|err
align 4
seq_audio_dsp:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(mkind: u64, onem: u64, yprev: u64, idx: u64, xval: u64, retv: u64), align 16
            let sbuf @ abi.s0, cnt @ abi.s1, p0 @ abi.s2, p1 @ abi.s3, tmp @ abi.s4
            sbuf = a0
            cnt = a1
            mem64[stack + frame.mkind] = a2
            p0 = a3
            p1 = a4
            t0 = abi0.REGI_OK
            mem64[stack + frame.retv] = t0

            if sbuf == 0 then
                t0 = abi0.REGI_ERR_INVAL
                mem64[stack + frame.retv] = t0
            elseif a2 <u SEQ_MOD_EQ then
                t0 = abi0.REGI_ERR_INVAL
                mem64[stack + frame.retv] = t0
            elseif a2 >u SEQ_MOD_COMPRESSOR then
                t0 = abi0.REGI_ERR_INVAL
                mem64[stack + frame.retv] = t0
            elseif cnt ~= 0 then
                t0 = mem64[stack + frame.mkind]
                if t0 == SEQ_MOD_EQ then
                    // 1-pole low-pass filter: y[i] = p0 * x[i] + (1 - p0) * y[i-1]
                    movi @a0, fm.F64_ONE
                    a1 = p0
                    invoke fm.f64_sub
                    mem64[stack + frame.onem] = r0
                    t1 = fm.F64_ZERO
                    mem64[stack + frame.yprev] = t1

                    tmp = 0
                    while tmp <u cnt do
                        t0 = tmp
                        t0 <<= 3
                        a1 = mem64[sbuf + t0]
                        a0 = p0
                        invoke fm.f64_mul
                        mem64[stack + frame.xval] = r0

                        a0 = mem64[stack + frame.onem]
                        a1 = mem64[stack + frame.yprev]
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.xval]
                        invoke fm.f64_add

                        mem64[stack + frame.yprev] = r0
                        t0 = tmp
                        t0 <<= 3
                        mem64[sbuf + t0] = r0
                        tmp += 1
                    end
                elseif t0 == SEQ_MOD_PITCH then
                    // Gain / scaling modulation: y[i] = x[i] * p0
                    tmp = 0
                    while tmp <u cnt do
                        t0 = tmp
                        t0 <<= 3
                        a0 = mem64[sbuf + t0]
                        a1 = p0
                        invoke fm.f64_mul
                        t0 = tmp
                        t0 <<= 3
                        mem64[sbuf + t0] = r0
                        tmp += 1
                    end
                elseif t0 == SEQ_MOD_ECHO then
                    // Feedforward echo: y[i] = x[i] + p0 * x[i - SEQ_ECHO_DELAY]
                    // Reverse iteration preserves dry input x[i - delay] in-place!
                    if cnt >u SEQ_ECHO_DELAY then
                        tmp = cnt
                        tmp -= 1
                        while tmp >=u SEQ_ECHO_DELAY do
                            t0 = tmp
                            t0 -= SEQ_ECHO_DELAY
                            t0 <<= 3
                            a1 = mem64[sbuf + t0]
                            a0 = p0
                            invoke fm.f64_mul
                            a1 = r0
                            t0 = tmp
                            t0 <<= 3
                            a0 = mem64[sbuf + t0]
                            invoke fm.f64_add
                            t0 = tmp
                            t0 <<= 3
                            mem64[sbuf + t0] = r0
                            tmp -= 1
                        end
                    end
                else
                    // SEQ_MOD_COMPRESSOR (12): threshold p0 >= 0, ratio p1 > 0
                    // If |x| > p0: new_mag = p0 + (|x| - p0) / p1, preserving sign of x
                    a0 = p1
                    movi @a1, fm.F64_ZERO
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        t0 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.retv] = t0
                    else
                        a0 = p0
                        movi @a1, fm.F64_ZERO
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            t0 = abi0.REGI_ERR_INVAL
                            mem64[stack + frame.retv] = t0
                        else
                            tmp = 0
                            while tmp <u cnt do
                                t0 = tmp
                                t0 <<= 3
                                a0 = mem64[sbuf + t0]
                                mem64[stack + frame.xval] = a0
                                invoke fm.f64_abs
                                mem64[stack + frame.idx] = r0
                                a0 = r0
                                a1 = p0
                                invoke fm.f64_cmp_gt
                                if r0 ~= 0 then
                                    a0 = mem64[stack + frame.idx]
                                    a1 = p0
                                    invoke fm.f64_sub
                                    a0 = r0
                                    a1 = p1
                                    invoke fm.f64_div
                                    a1 = r0
                                    a0 = p0
                                    invoke fm.f64_add

                                    t1 = mem64[stack + frame.xval]
                                    movi @t0, fm.F64_SIGN_MASK
                                    t1 &= t0
                                    if t1 ~= 0 then
                                        a0 = r0
                                        invoke fm.f64_neg
                                    end

                                    t0 = tmp
                                    t0 <<= 3
                                    mem64[sbuf + t0] = r0
                                end
                                tmp += 1
                            end
                        end
                    end
                end
            end

            r0 = mem64[stack + frame.retv]
        end
        ret
    end

// _seq_bb_push_u64_dec(arg0=*ByteBuf, arg1=val_u64) -> ret0=1 ok / 0 fail
align 4
_seq_bb_push_u64_dec:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, locals(dbuf: u8[32]), align 16
            let bbp @ abi.s0
            bbp = a0
            a2 = a1
            addr_stack @a0, frame.dbuf
            a1 = 30
            invoke fmt.u64_dec
            if r1 == 0 then
                r0 = 0
            else
                a2 = r0
                a0 = bbp
                addr_stack @a1, frame.dbuf
                invoke bb.bb_push_bytes
            end
        end
        ret
    end

// _seq_bb_push_i64_dec(arg0=*ByteBuf, arg1=val_i64) -> ret0=1 ok / 0 fail
align 4
_seq_bb_push_i64_dec:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, locals(dbuf: u8[32]), align 16
            let bbp @ abi.s0
            bbp = a0
            a2 = a1
            addr_stack @a0, frame.dbuf
            a1 = 30
            invoke fmt.i64_dec
            if r1 == 0 then
                r0 = 0
            else
                a2 = r0
                a0 = bbp
                addr_stack @a1, frame.dbuf
                invoke bb.bb_push_bytes
            end
        end
        ret
    end

// seq_export_otio(arg0=*SeqTimeline tl, arg1=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
seq_export_otio:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scnt: u64, sarr: u64, fpsv: u64, stp: u64, st_start: u64, st_end: u64, nlen: u64), align 16
            let tlp @ abi.s0, bbp @ abi.s1, sidx @ abi.s2, ok @ abi.s3, tmp @ abi.s4
            tlp = a0
            bbp = a1

            if tlp == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif bbp == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                ok = 1
                t0 = mem32[tlp + SeqTimeline.fps]
                if t0 == 0 then
                    t0 = 24
                end
                mem64[stack + frame.fpsv] = t0

                t0 = mem64[tlp + SeqTimeline.strips_ptr]
                mem64[stack + frame.sarr] = t0
                t1 = mem32[tlp + SeqTimeline.strip_count]
                if t0 == 0 then
                    t1 = 0
                end
                mem64[stack + frame.scnt] = t1

                // Emit OTIO Timeline/Stack/Track opening header
                a0 = bbp
                addr @a1, s_otio_open
                addr @a2, s_otio_open_end
                a2 -= a1
                invoke bb.bb_push_bytes
                ok &= r0

                // Emit Clip.1 entries for each strip
                sidx = 0
                t1 = mem64[stack + frame.scnt]
                while sidx <u t1 do
                    if ok ~= 0 then
                        if sidx ~= 0 then
                            a0 = bbp
                            a1 = 44                 // ','
                            invoke bb.bb_push_u8
                            ok &= r0
                        end

                        // Strip pointer = sarr + sidx * 96
                        t0 = sidx
                        t0 <<= 6
                        tmp = sidx
                        tmp <<= 5
                        t0 += tmp
                        tmp = mem64[stack + frame.sarr]
                        t0 += tmp
                        mem64[stack + frame.stp] = t0

                        // {"OTIO_SCHEMA":"Clip.1","name":"
                        a0 = bbp
                        addr @a1, s_otio_clip0
                        addr @a2, s_otio_clip0_end
                        a2 -= a1
                        invoke bb.bb_push_bytes
                        ok &= r0

                        // Emit sanitized strip name (or fallback "strip_<i>")
                        t0 = 0
                        mem64[stack + frame.nlen] = t0
                        tmp = 0
                        while tmp <u 32 do
                            t0 = mem64[stack + frame.stp]
                            t0 += SeqStrip.name
                            t1 = mem8[t0 + tmp]
                            if t1 == 0 then
                                tmp = 32
                            else
                                if t1 >=u 32 then
                                    if t1 <u 127 then
                                        if t1 ~= 34 then
                                            if t1 ~= 92 then
                                                a0 = bbp
                                                a1 = t1
                                                invoke bb.bb_push_u8
                                                ok &= r0
                                                t0 = mem64[stack + frame.nlen]
                                                t0 += 1
                                                mem64[stack + frame.nlen] = t0
                                            end
                                        end
                                    end
                                end
                                tmp += 1
                            end
                        end

                        t0 = mem64[stack + frame.nlen]
                        if t0 == 0 then
                            a0 = bbp
                            addr @a1, s_otio_defname
                            addr @a2, s_otio_defname_end
                            a2 -= a1
                            invoke bb.bb_push_bytes
                            ok &= r0
                            a0 = bbp
                            a1 = sidx
                            invoke _seq_bb_push_u64_dec
                            ok &= r0
                        end

                        // ","source_range":{"OTIO_SCHEMA":"TimeRange.1","start_time":{"OTIO_SCHEMA":"RationalTime.1","rate":
                        a0 = bbp
                        addr @a1, s_otio_clip1
                        addr @a2, s_otio_clip1_end
                        a2 -= a1
                        invoke bb.bb_push_bytes
                        ok &= r0

                        a0 = bbp
                        a1 = mem64[stack + frame.fpsv]
                        invoke _seq_bb_push_u64_dec
                        ok &= r0

                        // ,"value":<start_frame>
                        a0 = bbp
                        addr @a1, s_otio_val
                        addr @a2, s_otio_val_end
                        a2 -= a1
                        invoke bb.bb_push_bytes
                        ok &= r0

                        t0 = mem64[stack + frame.stp]
                        a0 = mem32[t0 + SeqStrip.start_frame]
                        invoke _seq_sext32
                        mem64[stack + frame.st_start] = r0
                        a1 = r0
                        a0 = bbp
                        invoke _seq_bb_push_i64_dec
                        ok &= r0

                        // },"duration":{"OTIO_SCHEMA":"RationalTime.1","rate":
                        a0 = bbp
                        addr @a1, s_otio_dur
                        addr @a2, s_otio_dur_end
                        a2 -= a1
                        invoke bb.bb_push_bytes
                        ok &= r0

                        a0 = bbp
                        a1 = mem64[stack + frame.fpsv]
                        invoke _seq_bb_push_u64_dec
                        ok &= r0

                        // ,"value":<duration>
                        a0 = bbp
                        addr @a1, s_otio_val
                        addr @a2, s_otio_val_end
                        a2 -= a1
                        invoke bb.bb_push_bytes
                        ok &= r0

                        t0 = mem64[stack + frame.stp]
                        a0 = mem32[t0 + SeqStrip.end_frame]
                        invoke _seq_sext32
                        mem64[stack + frame.st_end] = r0
                        t1 = r0
                        t0 = mem64[stack + frame.st_start]
                        if t1 >s t0 then
                            t1 -= t0
                        else
                            t1 = 0
                        end
                        a0 = bbp
                        a1 = t1
                        invoke _seq_bb_push_u64_dec
                        ok &= r0

                        // }}}
                        a0 = bbp
                        addr @a1, s_otio_clip_end
                        addr @a2, s_otio_clip_end_end
                        a2 -= a1
                        invoke bb.bb_push_bytes
                        ok &= r0
                    end

                    sidx += 1
                    t1 = mem64[stack + frame.scnt]
                end

                // Close Track/Stack/Timeline JSON
                a0 = bbp
                addr @a1, s_otio_close
                addr @a2, s_otio_close_end
                a2 -= a1
                invoke bb.bb_push_bytes
                ok &= r0

                if ok ~= 0 then
                    r0 = abi0.REGI_OK
                else
                    r0 = abi0.REGI_ERR_OOM
                end
            end
        end
        ret
    end

end
