// tests/test_wal_hardening.asm — Dual-Arch Verification of Crash-Safe .regigigas/intent.wal Recovery
//                                (Torn Tail Truncation + Incomplete Intent Detection) & Streaming Zlib Bomb Guard

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "std/hash/crc32c.asm" as crc32c
import "std/storage/wal.asm" as wal
import "std/compress/deflate.asm" as def
import "src/l7_runtime/wal_intent.asm" as wiw

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 1280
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
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(rfd: i64, zlen: u64), align 16
            let iw @ abi.s0, fd_l @ abi.s1, blen @ abi.s2
            addr @iw, g_iw

            // 1. Setup clean test dir /tmp/opencode/wal_test and chdir into it
            a0 = sys.AT_FDCWD
            addr @a1, s_wal_dir
            a2 = 493
            invoke linux_fs.mkdirat
            addr @a0, s_wal_dir
            invoke linux_fs.chdir
            if r0 <s 0 then
                r0 = 1
            else
                // Remove old intent.wal if any
                a0 = sys.AT_FDCWD
                addr @a1, s_wal_rel
                a2 = 0
                invoke linux_fs.unlinkat

                a0 = sys.AT_FDCWD
                addr @a1, s_dot
                movi @a2, sys.O_RDONLY | sys.O_DIRECTORY | sys.O_CLOEXEC
                a3 = 0
                invoke linux.openat
                mem64[stack + frame.rfd] = r0

                // Open fresh WAL and write PREPARED(r1)->COMMITTED(r1)->APPLIED(r1) + incomplete PREPARED(r2)
                a1 = r0
                a0 = iw
                invoke wiw.wal_intent_open
                if r0 ~= 0 then
                    r0 = 2
                else
                    a0 = iw
                    a1 = wiw.WAL_PHASE_PREPARED
                    a2 = 1
                    addr @a3, s_art1
                    a4 = 8
                    invoke wiw.wal_intent_log

                    a0 = iw
                    a1 = wiw.WAL_PHASE_COMMITTED
                    a2 = 1
                    addr @a3, s_art1
                    a4 = 8
                    invoke wiw.wal_intent_log

                    a0 = iw
                    a1 = wiw.WAL_PHASE_APPLIED
                    a2 = 1
                    addr @a3, s_art1
                    a4 = 8
                    invoke wiw.wal_intent_log

                    // Duplicate APPLIED(r1) MUST NOT cancel out incomplete PREPARED(r2)!
                    a0 = iw
                    a1 = wiw.WAL_PHASE_APPLIED
                    a2 = 1
                    addr @a3, s_art1
                    a4 = 8
                    invoke wiw.wal_intent_log

                    a0 = iw
                    a1 = wiw.WAL_PHASE_PREPARED
                    a2 = 2
                    addr @a3, s_art2
                    a4 = 8
                    invoke wiw.wal_intent_log

                    // Simulate unclean crash: append 9 torn garbage bytes to .regigigas/intent.wal!
                    t0 = mem64[iw + wal.Wal.write_off]
                    a0 = mem64[iw + wal.Wal.fd]
                    addr @a1, s_torn
                    a2 = 9
                    a3 = t0
                    invoke linux_fs.pwrite64

                    a0 = iw
                    invoke wiw.wal_intent_close

                    // 2. Re-open & recover! Must truncate torn tail, recover 4 valid recs, detect 1 incomplete PREPARED(r2)!
                    a0 = iw
                    a1 = mem64[stack + frame.rfd]
                    invoke wiw.wal_intent_open
                    if r0 ~= 0 then
                        r0 = 3
                    else
                        t0 = mem64[iw + wiw.IntentWal.truncated_tail]
                        if t0 ~= 1 then
                            r0 = 4
                        else
                            t0 = mem64[iw + wiw.IntentWal.recovered_recs]
                            if t0 ~= 5 then
                                r0 = 5
                            else
                                t0 = mem64[iw + wiw.IntentWal.last_applied]
                                if t0 ~= 1 then
                                    r0 = 6
                                else
                                    t0 = mem64[iw + wiw.IntentWal.last_prepared]
                                    if t0 ~= 2 then
                                        r0 = 7
                                    else
                                        t0 = mem32[iw + wiw.IntentWal.incomplete_count]
                                        if t0 ~= 1 then
                                            r0 = 8
                                        else
                                            a0 = iw
                                            invoke wiw.wal_intent_close
                                            a0 = mem64[stack + frame.rfd]
                                            invoke linux.close

                                            // 3. Test Streaming Zlib Bomb Guard!
                                            // Compress 32 KiB zeros -> ~50 B zlib stream (> 500:1 bomb ratio!)
                                            addr @a0, g_zeros
                                            movi @a1, 32768
                                            addr @a2, g_zbuf
                                            movi @a3, 4096
                                            addr @a4, g_dscr
                                            invoke def.zlib_compress
                                            if r1 == 0 then
                                                r0 = 9
                                            else
                                                blen = r0
                                                // Inflate with max_ratio=20 -> MUST reject with REGI_ERR_CAP (-7)!
                                                addr @a0, g_zbuf
                                                a1 = blen
                                                addr @a2, g_outbuf
                                                movi @a3, 32768
                                                a4 = 20
                                                invoke wiw.bomb_guard_zlib_inflate
                                                t0 = abi0.REGI_ERR_CAP
                                                if r1 ~= t0 then
                                                    r0 = 10
                                                else
                                                    // Normal benign zlib payload -> MUST succeed and match bytes!
                                                    addr @a0, s_benign
                                                    a1 = 15
                                                    addr @a2, g_zbuf
                                                    movi @a3, 4096
                                                    addr @a4, g_dscr
                                                    invoke def.zlib_compress
                                                    blen = r0
                                                    addr @a0, g_zbuf
                                                    a1 = blen
                                                    addr @a2, g_outbuf
                                                    movi @a3, 4096
                                                    a4 = 20
                                                    invoke wiw.bomb_guard_zlib_inflate
                                                    if r1 ~= 0 then
                                                        r0 = 11
                                                    elseif r0 ~= 15 then
                                                        r0 = 12
                                                    else
                                                        addr @a0, g_outbuf
                                                        addr @a1, s_benign
                                                        a2 = 15
                                                        invoke mem.eq
                                                        if r0 == 0 then
                                                            r0 = 13
                                                        else
                                                            // 4. Regression: bomb_guard_zlib_inflate with dst_cap=0 must return REGI_ERR_CAP without OOB write!
                                                            addr @t0, g_outbuf
                                                            t1 = 0xAA
                                                            mem8[t0] = t1
                                                            addr @a0, g_zbuf
                                                            a1 = blen
                                                            addr @a2, g_outbuf
                                                            a3 = 0
                                                            a4 = 20
                                                            invoke wiw.bomb_guard_zlib_inflate
                                                            t0 = abi0.REGI_ERR_CAP
                                                            if r1 ~= t0 then
                                                                r0 = 14
                                                            else
                                                                addr @t0, g_outbuf
                                                                t1 = mem8[t0]
                                                                if t1 ~= 0xAA then
                                                                    r0 = 15
                                                                else
                                                                    // 5. Regression: wal_intent_open honors root_fd != CWD!
                                                                    a0 = sys.AT_FDCWD
                                                                    addr @a1, s_sub_dir
                                                                    a2 = 493
                                                                    invoke linux_fs.mkdirat
                                                                    a0 = sys.AT_FDCWD
                                                                    addr @a1, s_sub_dir
                                                                    movi @a2, sys.O_RDONLY | sys.O_DIRECTORY | sys.O_CLOEXEC
                                                                    a3 = 0
                                                                    invoke linux.openat
                                                                    if r0 <s 0 then
                                                                        r0 = 16
                                                                    else
                                                                        mem64[stack + frame.rfd] = r0
                                                                        a0 = r0
                                                                        addr @a1, s_wal_rel
                                                                        a2 = 0
                                                                        invoke linux_fs.unlinkat
                                                                        a0 = iw
                                                                        a1 = mem64[stack + frame.rfd]
                                                                        invoke wiw.wal_intent_open
                                                                        if r0 ~= 0 then
                                                                            r0 = 17
                                                                        else
                                                                            a0 = iw
                                                                            a1 = wiw.WAL_PHASE_PREPARED
                                                                            a2 = 7
                                                                            addr @a3, s_art1
                                                                            a4 = 8
                                                                            invoke wiw.wal_intent_log
                                                                            a0 = iw
                                                                            invoke wiw.wal_intent_close
                                                                            a0 = iw
                                                                            a1 = mem64[stack + frame.rfd]
                                                                            invoke wiw.wal_intent_open
                                                                            blen = mem64[iw + wiw.IntentWal.recovered_recs]
                                                                            a0 = iw
                                                                            invoke wiw.wal_intent_close
                                                                            a0 = mem64[stack + frame.rfd]
                                                                            invoke linux.close
                                                                            if blen ~= 1 then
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
        ret
    end

emit mem.text
emit linux.text
emit linux_fs.text
emit crc32c.text
emit wal.text
emit def.text
emit wiw.text

align 0x1000
rx_end:

ro_start:
s_wal_dir:  byte "/tmp/opencode/wal_test", 0
s_sub_dir:  byte "sub_root", 0
s_wal_rel:  byte ".regigigas/intent.wal", 0
s_dot:      byte ".", 0
s_art1:     byte "part.glb"
s_art2:     byte "next.stl"
s_torn:     byte "WAL1\x01\x00\x00\x00\xFF"
s_benign:   byte "Regigigas M1 ok"
s_pass:     byte "PASS: test_wal_hardening (.regigigas/intent.wal crash recovery + torn-tail truncation + streaming zlib bomb guard)\n"
s_pass_end:

emit crc32c.rodata
emit def.rodata
emit wiw.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_iw:     reserve wiw.IntentWal, align=8
    g_zeros:  reserve u8[32768], align=16
    g_zbuf:   reserve u8[4096], align=16
    g_outbuf: reserve u8[32768], align=16
    g_dscr:   reserve u8[8192], align=16
mem_end:
end
