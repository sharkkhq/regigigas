// tests/test_sequencer.asm — Dual-Arch Verification of M8b 128-Channel Video Sequence Editor,
//                            13 Transitions, 12 Strip Modifiers, Audio DSP & OpenTimelineIO (.otio) Exporter

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/math_f64.asm" as math
import "std/fmt.asm" as fmt
import "std/ds/bytebuf.asm" as bb
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l6_io/io_util.asm" as iou
import "src/l3_domain/sequencer/sequencer.asm" as seq

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract _find_substr
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 96
    stack_net 0
end

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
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

// _find_substr(arg0=hay, arg1=hay_len, arg2=needle, arg3=needle_len) -> ret0=1 found / 0 not found
align 4
_find_substr:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(lim: u64, found: u64), align 16
            let hay @ abi.s0, hlen @ abi.s1, ndl @ abi.s2, nlen @ abi.s3, pos @ abi.s4
            hay = a0
            hlen = a1
            ndl = a2
            nlen = a3
            t0 = 0
            mem64[stack + frame.found] = t0

            if nlen == 0 then
                t0 = 1
                mem64[stack + frame.found] = t0
            elseif hlen >=u nlen then
                t0 = hlen
                t0 -= nlen
                mem64[stack + frame.lim] = t0
                pos = 0
                while pos <=u t0 do
                    a0 = 0
                    a1 = 1
                    while a0 <u nlen do
                        t1 = pos
                        t1 += a0
                        a2 = mem8[hay + t1]
                        a3 = mem8[ndl + a0]
                        if a2 ~= a3 then
                            a1 = 0
                            a0 = nlen
                        else
                            a0 += 1
                        end
                    end
                    if a1 ~= 0 then
                        t1 = 1
                        mem64[stack + frame.found] = t1
                        pos = t0
                    end
                    pos += 1
                end
            end
            r0 = mem64[stack + frame.found]
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rc: u64, olen: u64), align 16
            let tlp @ abi.s0, sarr @ abi.s1, fb @ abi.s2, aud @ abi.s3, bbp @ abi.s4
            t0 = 0
            mem64[stack + frame.rc] = t0

            // ---- 1. Verify constants & query APIs ----
            invoke seq.seq_max_channels
            if r0 ~= 128 then
                t0 = 1
                mem64[stack + frame.rc] = t0
            end

            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                invoke seq.seq_trans_count
                if r0 ~= 13 then
                    t0 = 2
                    mem64[stack + frame.rc] = t0
                end
            end

            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                invoke seq.seq_mod_count
                if r0 ~= 12 then
                    t0 = 3
                    mem64[stack + frame.rc] = t0
                end
            end

            // ---- 2. Build 16x16 Timeline (fps=24, total_frames=20) ----
            addr @tlp, g_timeline
            addr @sarr, g_strips
            addr @fb, g_framebuf
            addr @aud, g_audio
            addr @bbp, g_otio_bb

            mem64[tlp + seq.SeqTimeline.strips_ptr] = sarr
            t0 = 2
            mem32[tlp + seq.SeqTimeline.strip_count] = t0:32
            t0 = 24
            mem32[tlp + seq.SeqTimeline.fps] = t0:32
            t0 = 16
            mem32[tlp + seq.SeqTimeline.width] = t0:32
            mem32[tlp + seq.SeqTimeline.height] = t0:32
            t0 = 20
            mem32[tlp + seq.SeqTimeline.total_frames] = t0:32

            // Strip 0: Channel 1, frames 0..20, solid RED (0xFF0000FF), ALPHA_OVER, opacity=1.0, name="red"
            t0 = 1
            mem32[sarr + seq.SeqStrip.channel] = t0:32
            t0 = seq.SEQ_KIND_COLOR
            mem32[sarr + seq.SeqStrip.kind] = t0:32
            t0 = 0
            mem32[sarr + seq.SeqStrip.start_frame] = t0:32
            t0 = 20
            mem32[sarr + seq.SeqStrip.end_frame] = t0:32
            t0 = seq.SEQ_TRANS_ALPHA_OVER
            mem32[sarr + seq.SeqStrip.trans_kind] = t0:32
            t0 = seq.SEQ_MOD_NONE
            mem32[sarr + seq.SeqStrip.mod_kind] = t0:32
            movi @t0, 0xFF0000FF
            mem32[sarr + seq.SeqStrip.color_rgba] = t0:32
            movi @t0, fm.F64_ONE
            mem64[sarr + seq.SeqStrip.opacity] = t0
            t0 = 114                // 'r'
            mem8[sarr + seq.SeqStrip.name + 0] = t0
            t0 = 101                // 'e'
            mem8[sarr + seq.SeqStrip.name + 1] = t0
            t0 = 100                // 'd'
            mem8[sarr + seq.SeqStrip.name + 2] = t0
            t0 = 0
            mem8[sarr + seq.SeqStrip.name + 3] = t0

            // Strip 1 (+96): Channel 2, frames 0..20, solid BLUE (0xFFFF0000), SEQ_TRANS_CROSS, opacity=1.0, name="blue"
            t1 = sarr
            t1 += 96
            t0 = 2
            mem32[t1 + seq.SeqStrip.channel] = t0:32
            t0 = seq.SEQ_KIND_COLOR
            mem32[t1 + seq.SeqStrip.kind] = t0:32
            t0 = 0
            mem32[t1 + seq.SeqStrip.start_frame] = t0:32
            t0 = 20
            mem32[t1 + seq.SeqStrip.end_frame] = t0:32
            t0 = seq.SEQ_TRANS_CROSS
            mem32[t1 + seq.SeqStrip.trans_kind] = t0:32
            t0 = seq.SEQ_MOD_NONE
            mem32[t1 + seq.SeqStrip.mod_kind] = t0:32
            movi @t0, 0xFFFF0000
            mem32[t1 + seq.SeqStrip.color_rgba] = t0:32
            movi @t0, fm.F64_ONE
            mem64[t1 + seq.SeqStrip.opacity] = t0
            t0 = 98                 // 'b'
            mem8[t1 + seq.SeqStrip.name + 0] = t0
            t0 = 108                // 'l'
            mem8[t1 + seq.SeqStrip.name + 1] = t0
            t0 = 117                // 'u'
            mem8[t1 + seq.SeqStrip.name + 2] = t0
            t0 = 101                // 'e'
            mem8[t1 + seq.SeqStrip.name + 3] = t0
            t0 = 0
            mem8[t1 + seq.SeqStrip.name + 4] = t0

            // Evaluate frame 10 (t = 0.5) with 2 strips -> center pixel (8, 8) = exact purple (R=127, G=0, B=127, A=255)
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                a0 = tlp
                a1 = 10
                a2 = fb
                invoke seq.seq_eval_frame_rgba8
                if r0 ~= 2 then
                    t0 = 4
                    mem64[stack + frame.rc] = t0
                else
                    // Pixel (8, 8) byte offset = (8 * 16 + 8) * 4 = 544
                    t0 = mem32[fb + 544]
                    movi @t1, 0xFF7F007F
                    if t0 ~= t1 then
                        t0 = 5
                        mem64[stack + frame.rc] = t0
                    end
                end
            end

            // Strip 2 (+192): Channel 3, frames 0..20, solid GREEN (0xFF00FF00), SEQ_TRANS_WIPE, opacity=1.0, name="green"
            t1 = sarr
            t1 += 192
            t0 = 3
            mem32[t1 + seq.SeqStrip.channel] = t0:32
            t0 = seq.SEQ_KIND_COLOR
            mem32[t1 + seq.SeqStrip.kind] = t0:32
            t0 = 0
            mem32[t1 + seq.SeqStrip.start_frame] = t0:32
            t0 = 20
            mem32[t1 + seq.SeqStrip.end_frame] = t0:32
            t0 = seq.SEQ_TRANS_WIPE
            mem32[t1 + seq.SeqStrip.trans_kind] = t0:32
            t0 = seq.SEQ_MOD_NONE
            mem32[t1 + seq.SeqStrip.mod_kind] = t0:32
            movi @t0, 0xFF00FF00
            mem32[t1 + seq.SeqStrip.color_rgba] = t0:32
            movi @t0, fm.F64_ONE
            mem64[t1 + seq.SeqStrip.opacity] = t0
            t0 = 103                // 'g'
            mem8[t1 + seq.SeqStrip.name + 0] = t0
            t0 = 114                // 'r'
            mem8[t1 + seq.SeqStrip.name + 1] = t0
            t0 = 101                // 'e'
            mem8[t1 + seq.SeqStrip.name + 2] = t0
            t0 = 101                // 'e'
            mem8[t1 + seq.SeqStrip.name + 3] = t0
            t0 = 110                // 'n'
            mem8[t1 + seq.SeqStrip.name + 4] = t0
            t0 = 0
            mem8[t1 + seq.SeqStrip.name + 5] = t0

            t0 = 3
            mem32[tlp + seq.SeqTimeline.strip_count] = t0:32

            // Evaluate frame 10 with 3 strips -> x=2 is GREEN (0xFF00FF00), x=14 stays PURPLE (0xFF7F007F)
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                a0 = tlp
                a1 = 10
                a2 = fb
                invoke seq.seq_eval_frame_rgba8
                if r0 ~= 3 then
                    t0 = 6
                    mem64[stack + frame.rc] = t0
                else
                    // Left pixel (x=2, y=8) offset = (8 * 16 + 2) * 4 = 520 -> GREEN 0xFF00FF00
                    t0 = mem32[fb + 520]
                    movi @t1, 0xFF00FF00
                    if t0 ~= t1 then
                        t0 = 7
                        mem64[stack + frame.rc] = t0
                    else
                        // Right pixel (x=14, y=8) offset = (8 * 16 + 14) * 4 = 568 -> PURPLE 0xFF7F007F
                        t0 = mem32[fb + 568]
                        movi @t1, 0xFF7F007F
                        if t0 ~= t1 then
                            t0 = 8
                            mem64[stack + frame.rc] = t0
                        end
                    end
                end
            end

            // ---- 2b. Verify SEQ_TRANS_ADD + SEQ_MOD_BRIGHT_CONTRAST (4) ----
            // Strip 3 (+288): Channel 4, frames 0..20, color=(10, 20, 0, 255), ADD, BRIGHT_CONTRAST(+20.0)
            // After brightness +20 -> src = (30, 40, 20, 255)
            // Added to x=14 purple (127, 0, 127) -> (157, 40, 147, 255) = 0xFF93289D
            // Added to x=2 green (0, 255, 0) -> (30, 255, 20, 255) = 0xFF14FF1E (G clamped!)
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                t1 = sarr
                t1 += 288
                t0 = 4
                mem32[t1 + seq.SeqStrip.channel] = t0:32
                t0 = seq.SEQ_KIND_COLOR
                mem32[t1 + seq.SeqStrip.kind] = t0:32
                t0 = 0
                mem32[t1 + seq.SeqStrip.start_frame] = t0:32
                t0 = 20
                mem32[t1 + seq.SeqStrip.end_frame] = t0:32
                t0 = seq.SEQ_TRANS_ADD
                mem32[t1 + seq.SeqStrip.trans_kind] = t0:32
                t0 = seq.SEQ_MOD_BRIGHT_CONTRAST
                mem32[t1 + seq.SeqStrip.mod_kind] = t0:32
                movi @t0, 0xFF00140A
                mem32[t1 + seq.SeqStrip.color_rgba] = t0:32
                movi @t0, fm.F64_ONE
                mem64[t1 + seq.SeqStrip.opacity] = t0
                movi @t0, 0x4034000000000000        // +20.0
                mem64[t1 + seq.SeqStrip.mod_param] = t0

                t0 = 4
                mem32[tlp + seq.SeqTimeline.strip_count] = t0:32
                a0 = tlp
                a1 = 10
                a2 = fb
                invoke seq.seq_eval_frame_rgba8
                if r0 ~= 4 then
                    t0 = 9
                    mem64[stack + frame.rc] = t0
                else
                    t0 = mem32[fb + 568]
                    movi @t1, 0xFF93289D
                    if t0 ~= t1 then
                        t0 = 9
                        mem64[stack + frame.rc] = t0
                    else
                        t0 = mem32[fb + 520]
                        movi @t1, 0xFF14FF1E
                        if t0 ~= t1 then
                            t0 = 9
                            mem64[stack + frame.rc] = t0
                        end
                    end
                end
                // Restore 3-strip count for OTIO export
                t0 = 3
                mem32[tlp + seq.SeqTimeline.strip_count] = t0:32
            end

            // ---- 2c. Verify SEQ_KIND_IMAGE + SEQ_TRANS_MULTIPLY ----
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                addr @a0, g_img_tl
                addr @a1, g_img_strips
                addr @a2, g_img_pix

                // 2x2 image filled with RGBA(200, 100, 50, 255) = 0xFF3264C8
                movi @t0, 0xFF3264C8
                mem32[a2 + 0] = t0:32
                mem32[a2 + 4] = t0:32
                mem32[a2 + 8] = t0:32
                mem32[a2 + 12] = t0:32

                mem64[a0 + seq.SeqTimeline.strips_ptr] = a1
                t0 = 2
                mem32[a0 + seq.SeqTimeline.strip_count] = t0:32
                t0 = 24
                mem32[a0 + seq.SeqTimeline.fps] = t0:32
                t0 = 2
                mem32[a0 + seq.SeqTimeline.width] = t0:32
                mem32[a0 + seq.SeqTimeline.height] = t0:32
                t0 = 10
                mem32[a0 + seq.SeqTimeline.total_frames] = t0:32

                // Strip 0: Channel 1, SEQ_KIND_IMAGE
                t0 = 1
                mem32[a1 + seq.SeqStrip.channel] = t0:32
                t0 = seq.SEQ_KIND_IMAGE
                mem32[a1 + seq.SeqStrip.kind] = t0:32
                t0 = 0
                mem32[a1 + seq.SeqStrip.start_frame] = t0:32
                t0 = 10
                mem32[a1 + seq.SeqStrip.end_frame] = t0:32
                t0 = seq.SEQ_TRANS_ALPHA_OVER
                mem32[a1 + seq.SeqStrip.trans_kind] = t0:32
                t0 = 2
                mem32[a1 + seq.SeqStrip.width] = t0:32
                mem32[a1 + seq.SeqStrip.height] = t0:32
                movi @t0, fm.F64_ONE
                mem64[a1 + seq.SeqStrip.opacity] = t0
                mem64[a1 + seq.SeqStrip.img_ptr] = a2

                // Strip 1 (+96): Channel 2, SEQ_TRANS_MULTIPLY with RGBA(128, 255, 128, 255) = 0xFF80FF80
                // Expected pixel: (200*128/255=100=0x64, 100*255/255=100=0x64, 50*128/255=25=0x19, A=255) = 0xFF196464
                t1 = a1
                t1 += 96
                t0 = 2
                mem32[t1 + seq.SeqStrip.channel] = t0:32
                t0 = seq.SEQ_KIND_COLOR
                mem32[t1 + seq.SeqStrip.kind] = t0:32
                t0 = 0
                mem32[t1 + seq.SeqStrip.start_frame] = t0:32
                t0 = 10
                mem32[t1 + seq.SeqStrip.end_frame] = t0:32
                t0 = seq.SEQ_TRANS_MULTIPLY
                mem32[t1 + seq.SeqStrip.trans_kind] = t0:32
                movi @t0, 0xFF80FF80
                mem32[t1 + seq.SeqStrip.color_rgba] = t0:32
                movi @t0, fm.F64_ONE
                mem64[t1 + seq.SeqStrip.opacity] = t0

                a1 = 0
                a2 = fb
                invoke seq.seq_eval_frame_rgba8
                t0 = mem32[fb + 0]
                movi @t1, 0xFF196464
                if t0 ~= t1 then
                    t0 = 10
                    mem64[stack + frame.rc] = t0
                end
            end

            // ---- 3. Audio DSP Tests (16-sample f64 buffer) ----
            // Reject invalid mod_kind < 9 or > 12 with REGI_ERR_INVAL
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                a0 = aud
                a1 = 16
                a2 = 8
                movi @a3, fm.F64_HALF
                movi @a4, fm.F64_ONE
                invoke seq.seq_audio_dsp
                movi @t1, abi0.REGI_ERR_INVAL
                if r0 ~= t1 then
                    t0 = 11
                    mem64[stack + frame.rc] = t0
                end
            end

            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                a0 = aud
                a1 = 16
                a2 = 13
                movi @a3, fm.F64_HALF
                movi @a4, fm.F64_ONE
                invoke seq.seq_audio_dsp
                movi @t1, abi0.REGI_ERR_INVAL
                if r0 ~= t1 then
                    t0 = 12
                    mem64[stack + frame.rc] = t0
                end
            end

            // 3a. SEQ_MOD_COMPRESSOR: thresh=0.5, ratio=4.0 -> peak 2.0 compresses to 0.5 + (2.0-0.5)/4.0 = 0.875!
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                t0 = 0
                while t0 <u 16 do
                    t1 = t0
                    t1 <<= 3
                    a0 = 0
                    mem64[aud + t1] = a0
                    t0 += 1
                end
                movi @t0, 0x3FD0000000000000        // 0.25 (below threshold -> untouched)
                mem64[aud + 0] = t0
                movi @t0, fm.F64_TWO                // 2.0 -> 0.875
                mem64[aud + 24] = t0
                movi @t0, 0xC000000000000000        // -2.0 -> -0.875
                mem64[aud + 40] = t0

                a0 = aud
                a1 = 16
                a2 = seq.SEQ_MOD_COMPRESSOR
                movi @a3, fm.F64_HALF               // thresh = 0.5
                movi @a4, 0x4010000000000000        // ratio = 4.0
                invoke seq.seq_audio_dsp
                if r0 ~= abi0.REGI_OK then
                    t0 = 13
                    mem64[stack + frame.rc] = t0
                else
                    t0 = mem64[aud + 0]
                    movi @t1, 0x3FD0000000000000    // 0.25
                    if t0 ~= t1 then
                        t0 = 13
                        mem64[stack + frame.rc] = t0
                    end
                    t0 = mem64[aud + 24]
                    movi @t1, 0x3FEC000000000000    // 0.875 exact
                    if t0 ~= t1 then
                        t0 = 13
                        mem64[stack + frame.rc] = t0
                    end
                    t0 = mem64[aud + 40]
                    movi @t1, 0xBFEC000000000000    // -0.875 exact
                    if t0 ~= t1 then
                        t0 = 13
                        mem64[stack + frame.rc] = t0
                    end
                end
            end

            // 3b. SEQ_MOD_ECHO: impulse [1.0, 0, ...] with p0=0.5, delay=4 -> samples[0]=1.0, samples[4]=0.5, samples[8]=0.0
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                t0 = 0
                while t0 <u 16 do
                    t1 = t0
                    t1 <<= 3
                    a0 = 0
                    mem64[aud + t1] = a0
                    t0 += 1
                end
                movi @t0, fm.F64_ONE
                mem64[aud + 0] = t0

                a0 = aud
                a1 = 16
                a2 = seq.SEQ_MOD_ECHO
                movi @a3, fm.F64_HALF               // gain = 0.5
                movi @a4, fm.F64_ZERO
                invoke seq.seq_audio_dsp
                if r0 ~= abi0.REGI_OK then
                    t0 = 14
                    mem64[stack + frame.rc] = t0
                else
                    t0 = mem64[aud + 0]
                    movi @t1, fm.F64_ONE
                    if t0 ~= t1 then
                        t0 = 14
                        mem64[stack + frame.rc] = t0
                    end
                    t0 = mem64[aud + 32]            // sample[4]
                    movi @t1, fm.F64_HALF
                    if t0 ~= t1 then
                        t0 = 14
                        mem64[stack + frame.rc] = t0
                    end
                    t0 = mem64[aud + 64]            // sample[8] must be 0.0 (feedforward)
                    if t0 ~= 0 then
                        t0 = 14
                        mem64[stack + frame.rc] = t0
                    end
                end
            end

            // 3c. SEQ_MOD_EQ: 1-pole LPF y[i] = 0.5*x[i] + 0.5*y[i-1] on impulse [1.0, 0, ...] -> y[0]=0.5, y[1]=0.25
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                t0 = 0
                while t0 <u 16 do
                    t1 = t0
                    t1 <<= 3
                    a0 = 0
                    mem64[aud + t1] = a0
                    t0 += 1
                end
                movi @t0, fm.F64_ONE
                mem64[aud + 0] = t0

                a0 = aud
                a1 = 16
                a2 = seq.SEQ_MOD_EQ
                movi @a3, fm.F64_HALF
                movi @a4, fm.F64_ZERO
                invoke seq.seq_audio_dsp
                if r0 ~= abi0.REGI_OK then
                    t0 = 15
                    mem64[stack + frame.rc] = t0
                else
                    t0 = mem64[aud + 0]
                    movi @t1, fm.F64_HALF           // 0.5
                    if t0 ~= t1 then
                        t0 = 15
                        mem64[stack + frame.rc] = t0
                    end
                    t0 = mem64[aud + 8]
                    movi @t1, 0x3FD0000000000000    // 0.25
                    if t0 ~= t1 then
                        t0 = 15
                        mem64[stack + frame.rc] = t0
                    end
                end
            end

            // 3d. SEQ_MOD_PITCH: gain scaling x[0]=0.5 * 2.0 = 1.0
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                a0 = aud
                a1 = 16
                a2 = seq.SEQ_MOD_PITCH
                movi @a3, fm.F64_TWO
                movi @a4, fm.F64_ZERO
                invoke seq.seq_audio_dsp
                if r0 ~= abi0.REGI_OK then
                    t0 = 16
                    mem64[stack + frame.rc] = t0
                else
                    t0 = mem64[aud + 0]
                    movi @t1, fm.F64_ONE
                    if t0 ~= t1 then
                        t0 = 16
                        mem64[stack + frame.rc] = t0
                    end
                end
            end

            // ---- 4. OpenTimelineIO (.otio) JSON Export ----
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                a0 = bbp
                addr @a1, g_otio_buf
                movi @a2, 4096
                invoke bb.init

                a0 = tlp
                a1 = bbp
                invoke seq.seq_export_otio
                if r0 ~= abi0.REGI_OK then
                    t0 = 17
                    mem64[stack + frame.rc] = t0
                else
                    a0 = bbp
                    invoke bb.len
                    mem64[stack + frame.olen] = r0
                    if r0 == 0 then
                        t0 = 17
                        mem64[stack + frame.rc] = t0
                    end
                end
            end

            // Verify "Timeline.1" present
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                addr @a0, g_otio_buf
                a1 = mem64[stack + frame.olen]
                addr @a2, s_chk_timeline
                addr @a3, s_chk_timeline_end
                a3 -= a2
                invoke _find_substr
                if r0 == 0 then
                    t0 = 18
                    mem64[stack + frame.rc] = t0
                end
            end

            // Verify "Clip.1" present
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                addr @a0, g_otio_buf
                a1 = mem64[stack + frame.olen]
                addr @a2, s_chk_clip
                addr @a3, s_chk_clip_end
                a3 -= a2
                invoke _find_substr
                if r0 == 0 then
                    t0 = 19
                    mem64[stack + frame.rc] = t0
                end
            end

            // Verify "RationalTime.1" present
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                addr @a0, g_otio_buf
                a1 = mem64[stack + frame.olen]
                addr @a2, s_chk_rtime
                addr @a3, s_chk_rtime_end
                a3 -= a2
                invoke _find_substr
                if r0 == 0 then
                    t0 = 20
                    mem64[stack + frame.rc] = t0
                end
            end

            // ---- 5. Print PASS summary on success ----
            t0 = mem64[stack + frame.rc]
            if t0 == 0 then
                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
            end

            r0 = mem64[stack + frame.rc]
        end
        ret
    end

emit math.text
emit fmt.text
emit bb.text
emit linux.text
emit fm.text
emit iou.text
emit seq.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_sequencer (128-ch VSE, 13 transitions, 12 mods, CROSS/WIPE/ADD/MULTIPLY/BRIGHT_CONTRAST, Audio DSP compressor/echo/eq/pitch, OTIO JSON export)\n"
s_pass_end:
s_chk_timeline: byte "Timeline.1"
s_chk_timeline_end:
s_chk_clip: byte "Clip.1"
s_chk_clip_end:
s_chk_rtime: byte "RationalTime.1"
s_chk_rtime_end:

emit math.rodata
emit seq.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_timeline:   reserve seq.SeqTimeline, align=16
    g_strips:     reserve u8[512], align=16
    g_img_tl:     reserve seq.SeqTimeline, align=16
    g_img_strips: reserve u8[256], align=16
    g_img_pix:    reserve u8[64], align=16
    g_framebuf:   reserve u8[1024], align=16
    g_audio:      reserve u8[128], align=16
    g_otio_bb:    reserve bb.ByteBuf, align=16
    g_otio_buf:   reserve u8[4096], align=16
mem_end:
end
