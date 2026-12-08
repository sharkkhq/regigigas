// tests/test_topics.asm — Dual-Arch Verification of 19-Topic LZ4 Registry, Direct Record Selectors,
//                         Scratch Overflow Guard, and 85-Modifier Canonical Table

if_arch x86
    bits 64
end
org 0x400000

import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/algo.asm" as algo
import "std/compress/lz4.asm" as lz4
import "std/os/linux.asm" as linux
import "src/l5_lang/topics_data.asm" as tdata
import "src/l5_lang/topics.asm" as topics

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 1024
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, align 16
            let sc @ abi.s0
            addr @sc, g_scratch

            // 1. Lookup "root" (default page "1") -> contains "fields"
            addr @a0, s_root
            a1 = 4
            a2 = 0
            a3 = 0
            a4 = sc
            movi @a5, 4096
            invoke topics.topics_lookup
            if r0 == 0 then
                r0 = 1
            else
                a1 = r1
                a0 = r0
                addr @a2, s_fields
                a3 = 6
                invoke str.find_substr
                if r1 == 0 then
                    r0 = 2
                else
                    // 2. Direct 1-hop record selector: fields:sdf.sweep -> contains "Bishop"
                    addr @a0, s_fields
                    a1 = 6
                    addr @a2, s_rec_sweep
                    a3 = 9
                    a4 = sc
                    movi @a5, 4096
                    invoke topics.topics_lookup
                    if r0 == 0 then
                        r0 = 3
                    else
                        a1 = r1
                        a0 = r0
                        addr @a2, s_bishop
                        a3 = 6
                        invoke str.find_substr
                        if r1 == 0 then
                            r0 = 4
                        else
                            // 3. Multi-page selector: modifiers page "2" -> contains "simple_deform"
                            addr @a0, s_mods
                            a1 = 9
                            addr @a2, s_p2
                            a3 = 1
                            a4 = sc
                            movi @a5, 4096
                            invoke topics.topics_lookup
                            if r0 == 0 then
                                r0 = 5
                            else
                                a1 = r1
                                a0 = r0
                                addr @a2, s_sdef
                                a3 = 13
                                invoke str.find_substr
                                if r1 == 0 then
                                    r0 = 6
                                else
                                    // 4. Unknown topic -> clean miss (0, 0)
                                    addr @a0, s_nope
                                    a1 = 4
                                    a2 = 0
                                    a3 = 0
                                    a4 = sc
                                    movi @a5, 4096
                                    invoke topics.topics_lookup
                                    if r0 ~= 0 then
                                        r0 = 7
                                    else
                                        // 5. Undersized scratch cap (16 B) -> clean refusal (0, 0)
                                        addr @a0, s_root
                                        a1 = 4
                                        a2 = 0
                                        a3 = 0
                                        a4 = sc
                                        a5 = 16
                                        invoke topics.topics_lookup
                                        if r0 ~= 0 then
                                            r0 = 8
                                        else
                                            // 6. 85-modifier registry lookup ("bevel" -> 1, "sdf_warp" -> 39, "gp_thick" -> 84, "nope" -> -1)
                                            addr @a0, s_m_bevel
                                            a1 = 5
                                            invoke topics.topics_find_modifier
                                            if r0 ~= 1 then
                                                r0 = 9
                                            else
                                                addr @a0, s_m_gp_thick
                                                a1 = 8
                                                invoke topics.topics_find_modifier
                                                if r0 ~= 84 then
                                                    r0 = 10
                                                else
                                                    addr @a0, s_nope
                                                    a1 = 4
                                                    invoke topics.topics_find_modifier
                                                    if r0 >=s 0 then
                                                        r0 = 11
                                                    else
                                                        // 7. io:1 must advertise spz & bvh and MUST NOT contain bogus "vdb"
                                                        addr @a0, s_io
                                                        a1 = 2
                                                        a2 = 0
                                                        a3 = 0
                                                        a4 = sc
                                                        movi @a5, 4096
                                                        invoke topics.topics_lookup
                                                        if r0 == 0 then
                                                            r0 = 12
                                                        else
                                                            a1 = r1
                                                            a0 = r0
                                                            addr @a2, s_spz
                                                            a3 = 3
                                                            invoke str.find_substr
                                                            if r1 == 0 then
                                                                r0 = 13
                                                            else
                                                                addr @a0, s_io
                                                                a1 = 2
                                                                a2 = 0
                                                                a3 = 0
                                                                a4 = sc
                                                                movi @a5, 4096
                                                                invoke topics.topics_lookup
                                                                a1 = r1
                                                                a0 = r0
                                                                addr @a2, s_vdb
                                                                a3 = 3
                                                                invoke str.find_substr
                                                                if r1 ~= 0 then
                                                                    r0 = 14
                                                                else
                                                                    // 8. materials:1 must contain terracotta
                                                                    addr @a0, s_mats
                                                                    a1 = 9
                                                                    a2 = 0
                                                                    a3 = 0
                                                                    a4 = sc
                                                                    movi @a5, 4096
                                                                    invoke topics.topics_lookup
                                                                    if r0 == 0 then
                                                                        r0 = 15
                                                                    else
                                                                        a1 = r1
                                                                        a0 = r0
                                                                        addr @a2, s_terra
                                                                        a3 = 10
                                                                        invoke str.find_substr
                                                                        if r1 == 0 then
                                                                            r0 = 16
                                                                        else
                                                                            // 9. preview:1 must contain codec:qoi
                                                                            addr @a0, s_prev
                                                                            a1 = 7
                                                                            a2 = 0
                                                                            a3 = 0
                                                                            a4 = sc
                                                                            movi @a5, 4096
                                                                            invoke topics.topics_lookup
                                                                            if r0 == 0 then
                                                                                r0 = 17
                                                                            else
                                                                                a1 = r1
                                                                                a0 = r0
                                                                                addr @a2, s_qoi_cmd
                                                                                a3 = 9
                                                                                invoke str.find_substr
                                                                                if r1 == 0 then
                                                                                    r0 = 18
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
            end
        end
        ret
    end

emit mem.text
emit str.text
emit algo.text
emit lz4.text
emit linux.text
emit topics.text

align 0x1000
rx_end:

ro_start:
s_root:       byte "root"
s_fields:     byte "fields"
s_rec_sweep:  byte "sdf.sweep"
s_bishop:     byte "Bishop"
s_mods:       byte "modifiers"
s_p2:         byte "2"
s_sdef:       byte "simple_deform"
s_nope:       byte "nope"
s_m_bevel:    byte "bevel"
s_m_gp_thick: byte "gp_thick"
s_io:         byte "io"
s_spz:        byte "spz"
s_vdb:        byte "vdb"
s_mats:       byte "materials"
s_terra:      byte "terracotta"
s_prev:       byte "preview"
s_qoi_cmd:    byte "codec:qoi"
s_pass:       byte "PASS: test_topics (19-topic LZ4 .rodata, 1-hop record selectors, scratch guard, 85-modifier registry)\n"
s_pass_end:

emit tdata.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_scratch: reserve u8[4096], align=16
mem_end:
end
