// src/l7_runtime/wal_intent.asm — Layer 7: Crash-Safe .regigigas/intent.wal (PREPARED->COMMITTED->APPLIED)
//                                 & Streaming Decompression Bomb Guard
// Dependencies: src/l0_abi/core.asm, std/abi/linux.asm, std/mem.asm, std/os/{linux,linux_fs}.asm,
//               std/storage/wal.asm, std/compress/deflate.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "std/storage/wal.asm" as wal
import "std/compress/deflate.asm" as def

if_arch x86
    bits 64
end

// ---- Intent WAL Phase Flags ----
WAL_PHASE_PREPARED  = 1
WAL_PHASE_COMMITTED = 2
WAL_PHASE_APPLIED   = 3

// ---- On-Disk Intent Payload (64 bytes, CRC32C-protected inside WAL1 record) ----
struct IntentRec, layout=c
    rev_id:   u64                       // +0
    phase:    u32                       // +8   WAL_PHASE_*
    path_len: u32                       // +12
    path:     u8[48]                    // +16..63 truncated relative artifact path
end
assert IntentRec.SIZE == 64

// ---- Caller-Owned Intent WAL State (80 bytes) ----
struct IntentWal, layout=c
    wal_st:           u8[32]            // +0   wal.Wal
    recovered_recs:   u64               // +32  valid records recovered at startup
    truncated_tail:   u64               // +40  1 if unclean torn tail was truncated
    last_prepared:    u64               // +48
    last_committed:   u64               // +56
    last_applied:     u64               // +64
    open_ok:          u32               // +72  1 if active
    incomplete_count: u32               // +76  recovered PREPARED without APPLIED
end
assert IntentWal.SIZE == 80

// ---- Contracts ----

contract wal_intent_open
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 1024
    stack_net 0
end

contract wal_intent_close
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract wal_intent_log
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 320
    stack_net 0
end

contract bomb_guard_zlib_inflate
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

region rodata
s_regi_dir:     byte ".regigigas", 0
s_wal_path:     byte ".regigigas/intent.wal", 0
s_tmp_stale:    byte ".regigigas/tmp_pub", 0
end

region text

// ---- 1. Crash-Safe Intent WAL Open & Recovery ----

// wal_intent_open(arg0=*IntentWal, arg1=root_fd) -> ret0=REGI_OK / error
// Creates .regigigas/, opens .regigigas/intent.wal, recovers valid CRC32C records,
// truncates torn tails, detects incomplete PREPARED intents, and unlinks any stale temp file.
align 4
wal_intent_open:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(hdr: u8[16], rec: u8[64], scr: u8[256], how: u8[24], pending: u64[32], off: u64, end_off: u64, fd_l: i64), align 16
            let iw @ abi.s0, rfd @ abi.s1, pend_n @ abi.s2, pend_ovf @ abi.s3
            iw = a0
            rfd = a1

            a0 = iw
            a1 = IntentWal.SIZE
            invoke mem.zero

            // Ensure .regigigas directory exists beneath root_fd (ignore -EEXIST)
            a0 = rfd
            addr @a1, s_regi_dir
            a2 = 493                    // 0755
            invoke linux_fs.mkdirat

            // Clean up any leftover atomic temp file from a prior crash
            a0 = rfd
            addr @a1, s_tmp_stale
            a2 = 0
            invoke linux_fs.unlinkat

            // Open .regigigas/intent.wal strictly beneath root_fd via openat2(RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS)
            addr_stack @t0, frame.how
            movi @t1, sys.O_RDWR | sys.O_CREAT | sys.O_CLOEXEC
            mem64[t0 + sys.OpenHow.flags] = t1
            t1 = 420                    // 0644
            mem64[t0 + sys.OpenHow.mode] = t1
            t1 = sys.RESOLVE_BENEATH | sys.RESOLVE_NO_MAGICLINKS | sys.RESOLVE_NO_SYMLINKS
            mem64[t0 + sys.OpenHow.resolve] = t1

            a0 = rfd
            addr @a1, s_wal_path
            addr_stack @a2, frame.how
            a3 = sys.OpenHow.SIZE
            invoke linux_fs.openat2
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_IO
            else
                mem64[stack + frame.fd_l] = r0
                a0 = r0
                a1 = 0
                a2 = sys.SEEK_END
                invoke linux_fs.lseek
                if r0 <s 0 then
                    a0 = mem64[stack + frame.fd_l]
                    invoke linux.close
                    r0 = abi0.REGI_ERR_IO
                else
                    t0 = mem64[stack + frame.fd_l]
                    mem64[iw + wal.Wal.fd] = t0
                    mem64[iw + wal.Wal.write_off] = r0
                    t0 = 0
                    mem64[iw + wal.Wal.valid_records] = t0
                    mem64[iw + wal.Wal.truncated_tail] = t0

                    // Recover & truncate any torn tail using official CRC32C wal_recover!
                    a0 = iw
                    addr_stack @a1, frame.scr
                    a2 = 256
                    invoke wal.recover
                    if r0 <s 0 then
                        a0 = iw
                        invoke wal.close
                        r0 = abi0.REGI_ERR_IO
                    else
                        t0 = mem64[iw + wal.Wal.valid_records]
                        mem64[iw + IntentWal.recovered_recs] = t0
                        t0 = mem64[iw + wal.Wal.truncated_tail]
                        mem64[iw + IntentWal.truncated_tail] = t0
                        t0 = mem64[iw + wal.Wal.write_off]
                        mem64[stack + frame.end_off] = t0

                        // Replay recovered records with per-intent (rev_id) pending tracking
                        t0 = 0
                        mem64[stack + frame.off] = t0
                        pend_n = 0
                        pend_ovf = 0
                        t1 = mem64[stack + frame.end_off]
                        while t0 <u t1 do
                            a0 = iw
                            a1 = t0
                            addr_stack @a2, frame.hdr
                            addr_stack @a3, frame.rec
                            a4 = IntentRec.SIZE
                            invoke wal.read_at
                            if r0 <s 0 then
                                break
                            end
                            a4 = r0
                            // Advance offset by WalRecHdr.SIZE (16) + payload_len
                            addr_stack @a0, frame.hdr
                            a1 = mem32[a0 + wal.WalRecHdr.payload_len]
                            t0 = mem64[stack + frame.off]
                            t0 += wal.WalRecHdr.SIZE
                            t0 += a1
                            mem64[stack + frame.off] = t0

                            if a4 >=s IntentRec.SIZE then
                                addr_stack @a0, frame.rec
                                a1 = mem32[a0 + IntentRec.phase]
                                a2 = mem64[a0 + IntentRec.rev_id]
                                if a1 == WAL_PHASE_PREPARED then
                                    mem64[iw + IntentWal.last_prepared] = a2
                                    if pend_n <u 32 then
                                        addr_stack @a3, frame.pending
                                        t1 = pend_n
                                        t1 <<= 3
                                        mem64[a3 + t1] = a2
                                        pend_n += 1
                                    else
                                        pend_ovf += 1
                                    end
                                elseif a1 == WAL_PHASE_COMMITTED then
                                    mem64[iw + IntentWal.last_committed] = a2
                                elseif a1 == WAL_PHASE_APPLIED then
                                    mem64[iw + IntentWal.last_applied] = a2
                                    // Match & remove one pending PREPARED intent for this rev_id
                                    addr_stack @a3, frame.pending
                                    a4 = 0
                                    while a4 <u pend_n do
                                        t1 = a4
                                        t1 <<= 3
                                        a0 = mem64[a3 + t1]
                                        if a0 == a2 then
                                            pend_n -= 1
                                            if a4 <u pend_n then
                                                a0 = pend_n
                                                a0 <<= 3
                                                a0 = mem64[a3 + a0]
                                                mem64[a3 + t1] = a0
                                            end
                                            break
                                        end
                                        a4 += 1
                                    end
                                end
                            end

                            t1 = mem64[stack + frame.end_off]
                        end

                        pend_n += pend_ovf
                        mem32[iw + IntentWal.incomplete_count] = pend_n:32
                        t0 = 1
                        mem32[iw + IntentWal.open_ok] = t0:32
                        r0 = abi0.REGI_OK
                    end
                end
            end
        end
        ret
    end

// wal_intent_close(arg0=*IntentWal)
align 4
wal_intent_close:
    do
        let a0 @ abi.arg0, t0 @ abi.t0
        frame save abi.lr, abi.s0, align 16
            let iw @ abi.s0
            iw = a0
            t0 = mem32[iw + IntentWal.open_ok]
            if t0 ~= 0 then
                a0 = iw
                invoke wal.close
                t0 = 0
                mem32[iw + IntentWal.open_ok] = t0:32
            end
        end
        ret
    end

// wal_intent_log(arg0=*IntentWal, arg1=phase, arg2=rev_id, arg3=path_ptr, arg4=path_len) -> ret0=REGI_OK / error
align 4
wal_intent_log:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rec: u8[64]), align 16
            let iw @ abi.s0, ph @ abi.s1, rid @ abi.s2, pptr @ abi.s3, plen @ abi.s4
            iw = a0
            ph = a1
            rid = a2
            pptr = a3
            plen = a4

            t0 = mem32[iw + IntentWal.open_ok]
            if t0 == 0 then
                r0 = abi0.REGI_OK
            else
                addr_stack @a0, frame.rec
                a1 = IntentRec.SIZE
                invoke mem.zero

                addr_stack @t0, frame.rec
                mem64[t0 + IntentRec.rev_id] = rid
                mem32[t0 + IntentRec.phase] = ph:32
                if plen >u 47 then
                    plen = 47
                end
                mem32[t0 + IntentRec.path_len] = plen:32
                if pptr ~= 0 then
                    if plen >u 0 then
                        a0 = t0
                        a0 += IntentRec.path
                        a1 = pptr
                        a2 = plen
                        invoke mem.copy
                    end
                end

                a0 = iw
                a1 = ph
                addr_stack @a2, frame.rec
                a3 = IntentRec.SIZE
                invoke wal.append
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_IO
                else
                    a0 = iw
                    invoke wal.sync
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- 2. Streaming Decompression Bomb Guard (using official std/compress/deflate.asm!) ----

// bomb_guard_zlib_inflate(arg0=src_ptr, arg1=src_len, arg2=dst_ptr, arg3=dst_cap, arg4=max_ratio)
//   -> (ret0=out_len, ret1=REGI_OK | REGI_ERR_CAP | REGI_ERR_PARSE)
// Streams zlib inflate in 4 KiB steps; aborts IMMEDIATELY with REGI_ERR_CAP if output exceeds
// dst_cap OR exceeds (src_len * max_ratio) (defeating zip/zlib decompression bombs with O(1) memory!).
align 4
bomb_guard_zlib_inflate:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(in_off: u64, out_off: u64, max_out: u64, consumed: u64, step_dst: u64, ret_st: i64, mmap_p: u64), align 16
            let src @ abi.s0, slen @ abi.s1, dst @ abi.s2, dcap @ abi.s3, ratio @ abi.s4
            src = a0
            slen = a1
            dst = a2
            dcap = a3
            ratio = a4
            if ratio == 0 then
                ratio = 100
            end

            // Effective output limit = min(dst_cap, slen * ratio)
            t0 = slen
            t0 *= ratio
            if dcap <u t0 then
                t0 = dcap
            end
            mem64[stack + frame.max_out] = t0

            // Allocate 36 KiB temp mmap: [0..1200) DeflateStream + [4096..36864) 32 KiB circular window
            movi @a0, 36864
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = 0
                r1 = abi0.REGI_ERR_OOM
            else
                mem64[stack + frame.mmap_p] = r0
                a0 = r0
                a1 = r0
                movi @t0, 4096
                a1 += t0
                invoke def.zlib_stream_init

                t0 = 0
                mem64[stack + frame.in_off] = t0
                mem64[stack + frame.out_off] = t0
                mem64[stack + frame.ret_st] = t0

                repeat
                    // Remaining allowed output bytes (chunked <= 4096 so bomb aborts within 1 chunk!)
                    t0 = mem64[stack + frame.max_out]
                    t1 = mem64[stack + frame.out_off]
                    if t1 >=u t0 then
                        // Cap already reached: pass 0 output cap so trailer can finish without OOB write!
                        t0 = 0
                    else
                        t0 -= t1
                        movi @t1, 4096
                        if t0 >u t1 then
                            t0 = t1
                        end
                    end
                    mem64[stack + frame.step_dst] = t0

                    a0 = mem64[stack + frame.mmap_p]
                    t1 = mem64[stack + frame.in_off]
                    a1 = src
                    a1 += t1
                    a2 = slen
                    a2 -= t1
                    a3 = dst
                    t1 = mem64[stack + frame.out_off]
                    a3 += t1
                    a4 = mem64[stack + frame.step_dst]
                    addr_stack @a5, frame.consumed
                    invoke def.stream_step

                    // Update offsets
                    t0 = mem64[stack + frame.out_off]
                    t0 += r0
                    mem64[stack + frame.out_off] = t0
                    t1 = mem64[stack + frame.in_off]
                    a0 = mem64[stack + frame.consumed]
                    t1 += a0
                    mem64[stack + frame.in_off] = t1

                    if r1 == def.DEFLATE_STREAM_DONE then
                        t0 = abi0.REGI_OK
                        mem64[stack + frame.ret_st] = t0
                        break
                    elseif r1 == def.DEFLATE_STREAM_NEED_OUT then
                        t0 = mem64[stack + frame.out_off]
                        t1 = mem64[stack + frame.max_out]
                        if t0 >=u t1 then
                            // Decompression bomb / cap exceeded!
                            t0 = abi0.REGI_ERR_CAP
                            mem64[stack + frame.ret_st] = t0
                            break
                        end
                    elseif r1 == def.DEFLATE_STREAM_NEED_IN then
                        // NEED_IN with no more input -> truncated/corrupt stream
                        t0 = mem64[stack + frame.in_off]
                        if t0 >=u slen then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.ret_st] = t0
                            break
                        end
                    else
                        t0 = abi0.REGI_ERR_PARSE
                        mem64[stack + frame.ret_st] = t0
                        break
                    end
                until src == 0

                a0 = mem64[stack + frame.mmap_p]
                movi @a1, 36864
                invoke linux.munmap

                r0 = mem64[stack + frame.out_off]
                r1 = mem64[stack + frame.ret_st]
            end
        end
        ret
    end

end
