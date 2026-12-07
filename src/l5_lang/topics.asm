// src/l5_lang/topics.asm — Layer 5: 1-Hop LZ4 Progressive Disclosure Lookup (19 Topics) & 85-Modifier Table
// Dependencies: src/l5_lang/topics_data.asm, std/{mem,algo}.asm, std/compress/lz4.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l5_lang/topics_data.asm" as tdata
import "std/mem.asm" as mem
import "std/algo.asm" as algo
import "std/compress/lz4.asm" as lz4

if_arch x86
    bits 64
end

TOPICS_MAX_RAW = 4096

// ---- Contracts ----

// topics_lookup(arg0=topic_ptr, arg1=topic_len, arg2=page_ptr_or_0, arg3=page_len, arg4=scratch, arg5=scratch_cap)
//   -> (ret0=json_ptr, ret1=json_len) or (0, 0) on miss/malformed
contract topics_lookup
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

// topics_find_modifier(arg0=name_ptr, arg1=name_len) -> (ret0=mod_id 0..84 or -1, ret1=flags)
contract topics_find_modifier
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

region text

// topics_lookup(arg0=topic_p, arg1=topic_l, arg2=page_p, arg3=page_l, arg4=scratch, arg5=scap) -> (ret0=ptr, ret1=len)
align 4
topics_lookup:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(keybuf: u8[128], klen: u64, khash: u64, scap: u64, lo: u64, hi: u64, off_v: u64, clen_v: u64, rlen_v: u64), align 16
            let scratch @ abi.s0, idx_base @ abi.s1, cur @ abi.s2, found @ abi.s3
            scratch = a4
            mem64[stack + frame.scap] = a5
            found = 0

            // 1. Validate lengths & construct "<topic>:<page>" (default page = "1")
            if a0 == 0 then
                r0 = 0
                r1 = 0
            elseif a1 == 0 then
                r0 = 0
                r1 = 0
            elseif a1 >u 64 then
                r0 = 0
                r1 = 0
            elseif scratch == 0 then
                r0 = 0
                r1 = 0
            else
                // Copy topic bytes into keybuf[0..topic_l)
                mem64[stack + frame.lo] = a1        // stash topic_l
                mem64[stack + frame.off_v] = a2     // stash page_p
                mem64[stack + frame.clen_v] = a3    // stash page_l

                a2 = a1
                a1 = a0
                addr_stack @a0, frame.keybuf
                invoke mem.copy

                // Append ':'
                t0 = mem64[stack + frame.lo]
                addr_stack @a0, frame.keybuf
                t1 = ':'
                mem8[a0 + t0] = t1
                t0 += 1

                a1 = mem64[stack + frame.off_v]     // page_p
                a2 = mem64[stack + frame.clen_v]    // page_l
                if a1 == 0 then
                    t1 = '1'
                    mem8[a0 + t0] = t1
                    t0 += 1
                    mem64[stack + frame.klen] = t0
                elseif a2 == 0 then
                    t1 = '1'
                    mem8[a0 + t0] = t1
                    t0 += 1
                    mem64[stack + frame.klen] = t0
                elseif a2 >u 56 then
                    t0 = 0
                    mem64[stack + frame.klen] = t0
                else
                    mem64[stack + frame.hi] = t0    // offset after ':'
                    a0 += t0
                    invoke mem.copy
                    t0 = mem64[stack + frame.hi]
                    t1 = mem64[stack + frame.clen_v]
                    t0 += t1
                    mem64[stack + frame.klen] = t0
                end

                t0 = mem64[stack + frame.klen]
                if t0 == 0 then
                    r0 = 0
                    r1 = 0
                else
                    // 2. Hash "<topic>:<page>" with FNV-1a 64-bit
                    addr_stack @a0, frame.keybuf
                    a1 = t0
                    invoke algo.fnv1a_64
                    mem64[stack + frame.khash] = r0

                    // 3. Lower-bound binary search on sorted 24-byte TopicEntry table
                    addr @idx_base, tdata.topic_index
                    t0 = 0
                    mem64[stack + frame.lo] = t0
                    movi @t1, tdata.TOPIC_ENTRY_COUNT
                    mem64[stack + frame.hi] = t1

                    while t0 <u t1 do
                        // mid = (lo + hi) >> 1
                        cur = t0
                        cur += t1
                        cur >>= 1
                        // entry_off = cur * 24 = (cur << 4) + (cur << 3)
                        a0 = cur
                        a0 <<= 4
                        a1 = cur
                        a1 <<= 3
                        a0 += a1
                        a0 = mem64[idx_base + a0]
                        a1 = mem64[stack + frame.khash]
                        if a0 <u a1 then
                            cur += 1
                            mem64[stack + frame.lo] = cur
                        else
                            mem64[stack + frame.hi] = cur
                        end
                        t0 = mem64[stack + frame.lo]
                        t1 = mem64[stack + frame.hi]
                    end

                    // 4. Linear scan over all colliding hash entries + LZ4 decompress + exact key verify!
                    cur = mem64[stack + frame.lo]
                    movi @t1, tdata.TOPIC_ENTRY_COUNT
                    while cur <u t1 do
                        a0 = cur
                        a0 <<= 4
                        a1 = cur
                        a1 <<= 3
                        a0 += a1
                        a0 += idx_base
                        t0 = mem64[a0 + tdata.TopicEntry.key_hash]
                        a1 = mem64[stack + frame.khash]
                        if t0 ~= a1 then
                            break
                        end

                        // Bounds-check compressed extent & raw length <= min(4096, scap)
                        t0 = mem32[a0 + tdata.TopicEntry.off]
                        mem64[stack + frame.off_v] = t0
                        t1 = mem32[a0 + tdata.TopicEntry.clen]
                        mem64[stack + frame.clen_v] = t1
                        t0 += t1
                        movi @a1, tdata.TOPIC_BLOB_BYTES
                        if t0 <=u a1 then
                            t0 = mem32[a0 + tdata.TopicEntry.rlen]
                            mem64[stack + frame.rlen_v] = t0
                            movi @a1, TOPICS_MAX_RAW
                            a2 = mem64[stack + frame.scap]
                            if t0 >u 0 then
                                if t0 <=u a1 then
                                    if t0 <=u a2 then
                                        // Decompress raw LZ4 block directly into caller scratch
                                        addr @a0, tdata.topic_lz4_blob
                                        t1 = mem64[stack + frame.off_v]
                                        a0 += t1
                                        a1 = mem64[stack + frame.clen_v]
                                        a2 = scratch
                                        a3 = t0
                                        invoke lz4.lz4_decompress
                                        if r1 ~= 0 then
                                            t0 = mem64[stack + frame.rlen_v]
                                            if r0 == t0 then
                                                // Verify exact key header: [0]=klen, [1..1+klen)=keybuf
                                                t0 = mem8[scratch]
                                                t1 = mem64[stack + frame.klen]
                                                if t0 == t1 then
                                                    a0 = scratch
                                                    a0 += 1
                                                    addr_stack @a1, frame.keybuf
                                                    a2 = t1
                                                    invoke mem.eq
                                                    if r0 ~= 0 then
                                                        found = 1
                                                        break
                                                    end
                                                end
                                            end
                                        end
                                    end
                                end
                            end
                        end

                        cur += 1
                        movi @t1, tdata.TOPIC_ENTRY_COUNT
                    end

                    if found ~= 0 then
                        t0 = mem64[stack + frame.klen]
                        t0 += 1
                        r0 = scratch
                        r0 += t0
                        r1 = mem64[stack + frame.rlen_v]
                        r1 -= t0
                    else
                        r0 = 0
                        r1 = 0
                    end
                end
            end
        end
        ret
    end

// topics_find_modifier(arg0=name_p, arg1=name_l) -> (ret0=mod_id 0..84 or -1, ret1=cat_tier_flags)
align 4
topics_find_modifier:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, align 16
            let kh @ abi.s0, tbl @ abi.s1
            if a0 == 0 then
                r0 = -1
                r1 = 0
            elseif a1 == 0 then
                r0 = -1
                r1 = 0
            else
                invoke algo.fnv1a_64
                kh = r0
                addr @tbl, tdata.mod_registry_table
                a4 = 0
                movi @a5, tdata.MOD_REGISTRY_COUNT
                r0 = -1
                r1 = 0
                while a4 <u a5 do
                    t0 = a4
                    t0 <<= 4                    // * 16 bytes
                    t0 += tbl
                    t1 = mem64[t0]
                    if t1 == kh then
                        r0 = mem16[t0 + 8]
                        r1 = mem16[t0 + 10]
                        break
                    end
                    a4 += 1
                end
            end
        end
        ret
    end

end
