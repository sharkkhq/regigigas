// tests/test_compositor.asm — Dual-Arch Verification of Unified 87-Node Compositor
//                             (Separable Blur, Fog-Glow/Bloom Glare, Vignette, Bright/Contrast, Chroma Key, Alpha Over, Invert)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_f64.asm" as math
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l4_render/compositor/compositor.asm" as comp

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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, locals(img1: u8[32], img2: u8[32]), align 16
            let buf1 @ abi.s0, buf2 @ abi.s1
            addr @buf1, g_buf1
            addr @buf2, g_buf2

            // 1. Registry count == 87 & invalid node rejected
            invoke comp.comp_node_count
            if r0 ~= 87 then
                r0 = 1
            else
                addr_stack @a0, frame.img1
                mem64[a0 + comp.CompImage.rgba8] = buf1
                t0 = 32
                mem32[a0 + comp.CompImage.width] = t0:32
                mem32[a0 + comp.CompImage.height] = t0:32
                a1 = 0
                a2 = 88
                a3 = 0
                a4 = 0
                invoke comp.comp_apply_node
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    r0 = 2
                else
                    // 2. Fog-Glow / Bloom Glare on 32x32 image with bright 4x4 center square (14..17, 14..17)
                    a0 = buf1
                    movi @a1, 4096
                    invoke mem.zero
                    t0 = 14
                    while t0 <u 18 do
                        t1 = 14
                        while t1 <u 18 do
                            a0 = t0
                            a0 <<= 5            // y * 32
                            a0 += t1
                            a0 <<= 2            // * 4
                            a0 += buf1
                            movi @a1, 0xFFFFFFFF
                            mem32[a0] = a1:32
                            t1 += 1
                        end
                        t0 += 1
                    end

                    addr_stack @a0, frame.img1
                    a1 = 0
                    a2 = comp.COMP_GLARE_BLOOM
                    a3 = 200                    // threshold 200
                    a4 = 3                      // blur radius 3
                    invoke comp.comp_apply_node
                    if r0 ~= 0 then
                        r0 = 3
                    else
                        // Halo pixel at (12, 16) was 0, MUST now glow (> 5)!
                        a0 = 16
                        a0 <<= 5
                        a0 += 12
                        a0 <<= 2
                        t0 = mem8[buf1 + a0]
                        if t0 <=u 5 then
                            r0 = 4
                        else
                            // 3. Radial Vignette on uniform gray (200,200,200): corner (0,0) < center (16,16)!
                            a0 = buf1
                            movi @a1, 4096
                            a2 = 200
                            invoke mem.set
                            addr_stack @a0, frame.img1
                            a1 = 0
                            a2 = comp.COMP_VIGNETTE
                            a3 = 45             // 45% corner darkening
                            a4 = 0
                            invoke comp.comp_apply_node
                            t0 = mem8[buf1 + 0]   // corner (0,0)
                            a0 = 16
                            a0 <<= 5
                            a0 += 16
                            a0 <<= 2
                            t1 = mem8[buf1 + a0]  // center (16,16)
                            if t0 >=u t1 then
                                r0 = 5
                            else
                                // 4. Chroma Key green (0,255,0) -> alpha=0 + Alpha Over onto blue background!
                                a0 = buf1
                                movi @a1, 4096
                                invoke mem.zero
                                // Fill buf1 (bg) with solid blue (R=0,G=0,B=255,A=255 = 0xFFFF0000)
                                t0 = 0
                                while t0 <u 1024 do
                                    t1 = t0
                                    t1 <<= 2
                                    movi @a0, 0xFFFF0000
                                    mem32[buf1 + t1] = a0:32
                                    t0 += 1
                                end
                                // Fill buf2 (fg) with solid green (0xFF00FF00) except pixel 0 = solid red (0xFF0000FF)
                                t0 = 0
                                while t0 <u 1024 do
                                    t1 = t0
                                    t1 <<= 2
                                    movi @a0, 0xFF00FF00
                                    mem32[buf2 + t1] = a0:32
                                    t0 += 1
                                end
                                movi @a0, 0xFF0000FF
                                mem32[buf2 + 0] = a0:32

                                addr_stack @a0, frame.img2
                                mem64[a0 + comp.CompImage.rgba8] = buf2
                                t0 = 32
                                mem32[a0 + comp.CompImage.width] = t0:32
                                mem32[a0 + comp.CompImage.height] = t0:32

                                // Key out green on img2 -> 1023 pixels keyed!
                                addr_stack @a0, frame.img2
                                movi @a1, 0xFF00FF00
                                a2 = 20
                                invoke comp.comp_chroma_key
                                if r0 ~= 1023 then
                                    r0 = 6
                                else
                                    // Alpha Over img2 onto img1 -> pixel 0 becomes red (R=255,B=0), pixel 1 stays blue (R=0,B=255)!
                                    addr_stack @a0, frame.img1
                                    addr_stack @a1, frame.img2
                                    a2 = comp.COMP_ALPHA_OVER
                                    a3 = 255
                                    a4 = 0
                                    invoke comp.comp_apply_node
                                    t0 = mem8[buf1 + 0]       // pix 0 R == 255
                                    t1 = mem8[buf1 + 6]       // pix 1 B == 255
                                    if t0 ~= 255 then
                                        r0 = 7
                                    elseif t1 ~= 255 then
                                        r0 = 8
                                    else
                                        // 5. Invert node -> pix 0 R becomes 0!
                                        addr_stack @a0, frame.img1
                                        a1 = 0
                                        a2 = comp.COMP_INVERT
                                        a3 = 0
                                        a4 = 0
                                        invoke comp.comp_apply_node
                                        t0 = mem8[buf1 + 0]
                                        if t0 ~= 0 then
                                            r0 = 9
                                        else
                                            // 6. COMP_COLOR_BALANCE: uniform (100,100,100) with R=150%, G=100%, B=50% -> R>140, B<60!
                                            a0 = buf1
                                            a1 = 100
                                            movi @a2, 4096
                                            invoke mem.set
                                            addr_stack @a0, frame.img1
                                            a1 = 0
                                            a2 = comp.COMP_COLOR_BALANCE
                                            movi @a3, (150 | (100 << 16) | (50 << 32))
                                            a4 = 0
                                            invoke comp.comp_apply_node
                                            t0 = mem8[buf1 + 0]     // R ~ 150
                                            t1 = mem8[buf1 + 2]     // B ~ 50
                                            if t0 <=u 140 then
                                                r0 = 10
                                            elseif t1 >=u 60 then
                                                r0 = 11
                                            else
                                                // 7. COMP_PIXELATE (block_size=4): pixel (0,0)=white, rest=black -> (3,3) becomes white, (4,0) stays black!
                                                a0 = buf1
                                                movi @a1, 4096
                                                invoke mem.zero
                                                movi @a0, 0xFFFFFFFF
                                                mem32[buf1 + 0] = a0:32
                                                addr_stack @a0, frame.img1
                                                a1 = 0
                                                a2 = comp.COMP_PIXELATE
                                                a3 = 4
                                                a4 = 0
                                                invoke comp.comp_apply_node
                                                a0 = 3
                                                a0 <<= 5
                                                a0 += 3
                                                a0 <<= 2
                                                t0 = mem8[buf1 + a0]    // (3,3) R == 255
                                                t1 = mem8[buf1 + 16]    // (4,0) R == 0
                                                if t0 ~= 255 then
                                                    r0 = 12
                                                elseif t1 ~= 0 then
                                                    r0 = 13
                                                else
                                                    // 8. COMP_SOBEL_EDGE: left half (x<16)=0, right half (x>=16)=200 -> edge at (16,16) > 200, flat at (4,16) == 0!
                                                    a0 = buf1
                                                    movi @a1, 4096
                                                    invoke mem.zero
                                                    t0 = 0
                                                    while t0 <u 32 do
                                                        t1 = 16
                                                        while t1 <u 32 do
                                                            a0 = t0
                                                            a0 <<= 5
                                                            a0 += t1
                                                            a0 <<= 2
                                                            a0 += buf1
                                                            movi @a1, 0xFFC8C8C8
                                                            mem32[a0] = a1:32
                                                            t1 += 1
                                                        end
                                                        t0 += 1
                                                    end
                                                    addr_stack @a0, frame.img1
                                                    a1 = 0
                                                    a2 = comp.COMP_SOBEL_EDGE
                                                    a3 = 0
                                                    a4 = 0
                                                    invoke comp.comp_apply_node
                                                    a0 = 16
                                                    a0 <<= 5
                                                    a0 += 16
                                                    a0 <<= 2
                                                    t0 = mem8[buf1 + a0]    // edge (16,16) > 200
                                                    a0 = 16
                                                    a0 <<= 5
                                                    a0 += 4
                                                    a0 <<= 2
                                                    t1 = mem8[buf1 + a0]    // flat (4,16) == 0
                                                    if t0 <=u 200 then
                                                        r0 = 14
                                                    elseif t1 ~= 0 then
                                                        r0 = 15
                                                    else
                                                        // 9. COMP_WARM_GRADE: highlight (200,200,200) -> R > B; shadow (40,40,40) -> B > R!
                                                        a0 = buf1
                                                        a1 = 200
                                                        movi @a2, 4096
                                                        invoke mem.set
                                                        movi @a0, 0xFF282828    // pixel 1 = dark shadow (40,40,40)
                                                        mem32[buf1 + 4] = a0:32
                                                        addr_stack @a0, frame.img1
                                                        a1 = 0
                                                        a2 = comp.COMP_WARM_GRADE
                                                        a3 = 50
                                                        a4 = 0
                                                        invoke comp.comp_apply_node
                                                        t0 = mem8[buf1 + 0]     // hi R
                                                        t1 = mem8[buf1 + 2]     // hi B
                                                        if t0 <=u t1 then
                                                            r0 = 16
                                                        else
                                                            t0 = mem8[buf1 + 4] // lo R
                                                            t1 = mem8[buf1 + 6] // lo B
                                                            if t1 <=u t0 then
                                                                r0 = 17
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
        ret
    end

emit mem.text
emit math.text
emit linux.text
emit fm.text
emit comp.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_compositor (87 nodes, Fog-Glow/Bloom glare, separable blur, radial vignette, chroma key 1023/1024, alpha over, invert)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_buf1: reserve u8[4096], align=64
    g_buf2: reserve u8[4096], align=64
mem_end:
end
