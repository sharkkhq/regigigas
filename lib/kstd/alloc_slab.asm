// lib/kstd/alloc_slab.asm — Local Layer 2 Polyfill: ABA-Safe Guard-Paged SlabPool Allocator
// Bridges verified gap in kyogre/std/: std/arena.asm is bump-only; no freelist/slab/guard-page pool.
//
// Safety invariants:
//   - Lock-free free list packs (aba_gen:32 << 32) | (slot_idx:32) into 64-bit atomic `free_head`
//     (zero virtual-pointer bit tagging: 100% LA57 & AArch64 TBI safe!).
//   - Optional 4 KiB PROT_NONE guard pages before and after the slot array (SLAB_FLAG_GUARD_PAGES).
//   - Zero-panic error convention: returns RegiErr (0 = ok, < 0 = error).
//
// Dependencies: src/l0_abi/core.asm, std/abi/linux.asm, std/os/linux.asm,
//               lib/kstd/os_ext_linux.asm, std/atomic.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "std/abi/linux.asm" as sys
import "std/os/linux.asm" as linux
import "lib/kstd/os_ext_linux.asm" as osx
import "std/atomic.asm" as atm
import "std/mem.asm" as mem

if_arch x86
    bits 64
end

// ---- Contracts ----

// slab_pool_init(pool: *SlabPool, slot_size: u32, slot_count: u32, flags: u32) -> ret0=RegiErr
contract slab_pool_init
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5, abi.ret0, abi.ret1, abi.t0, abi.t1, abi.syscall_clobbers, flags
    stack_max 80
    stack_net 0
end

// slab_alloc(pool: *SlabPool) -> (ret0=slot_ptr_or_0, ret1=RegiErr)
contract slab_alloc
    inputs    abi.arg0
    outputs   abi.ret0, abi.ret1
    clobbers  abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.ret0, abi.ret1, abi.t0, abi.t1, flags
    stack_max 64
    stack_net 0
end

// slab_free(pool: *SlabPool, ptr: *u8) -> ret0=RegiErr
contract slab_free
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.ret0, abi.ret1, abi.t0, abi.t1, flags
    stack_max 64
    stack_net 0
end

// slab_pool_destroy(pool: *SlabPool) -> ret0=RegiErr
contract slab_pool_destroy
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.arg0, abi.arg1, abi.ret0, abi.t0, abi.syscall_clobbers, flags
    stack_max 32
    stack_net 0
end

// ---- Code Region ----
region text
align 4

// slab_pool_init(arg0=pool, arg1=slot_size, arg2=slot_count, arg3=flags) -> ret0=0 or REGI_ERR_*
slab_pool_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let res @ abi.ret0

        // Validate slot_size >= 8 and slot_count > 0
        if a1:32 <u 8 then
            res = abi0.REGI_ERR_INVAL
            ret
        end
        if a2:32 == 0 then
            res = abi0.REGI_ERR_INVAL
            ret
        end

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let pl @ abi.s0, s_sz @ abi.s1, s_cnt @ abi.s2, s_flg @ abi.s3, s_tot @ abi.s4
            let tmp @ abi.t0, tmp2 @ abi.t1

            pl = a0
            // Round slot_size up to multiple of 8
            s_sz:32 = a1:32
            s_sz += 7
            s_sz &= -8
            s_cnt:32 = a2:32
            s_flg:32 = a3:32

            // data_bytes = page_align(s_sz * s_cnt)
            s_tot = s_sz
            s_tot *= s_cnt
            s_tot += 4095
            s_tot &= -4096

            // Add 8192 bytes for leading + trailing PROT_NONE guard pages if requested
            tmp = s_flg
            tmp &= abi0.SLAB_FLAG_GUARD_PAGES
            if tmp ~= 0 then
                tmp2 = 8192
                s_tot += tmp2
            end

            // mmap_anon(len=s_tot, prot=PROT_READ|PROT_WRITE)
            a0 = s_tot
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if res <s 0 then
                res = abi0.REGI_ERR_OOM
            else
                mem64[pl + abi0.SlabPool.mmap_base] = res
                mem64[pl + abi0.SlabPool.mmap_bytes] = s_tot
                mem32[pl + abi0.SlabPool.slot_size] = s_sz:32
                mem32[pl + abi0.SlabPool.slot_count] = s_cnt:32
                mem32[pl + abi0.SlabPool.pool_flags] = s_flg:32
                tmp = 0
                mem64[pl + abi0.SlabPool.alloc_count] = tmp
                mem64[pl + abi0.SlabPool.high_water] = tmp

                tmp = s_flg
                tmp &= abi0.SLAB_FLAG_GUARD_PAGES
                if tmp ~= 0 then
                    // Protect leading guard page at mmap_base
                    a0 := res
                    a1 = 4096
                    a2 = 0          // PROT_NONE
                    invoke osx.os_mprotect

                    // Protect trailing guard page at mmap_base + s_tot - 4096
                    tmp = 4096
                    tmp2 = mem64[pl + abi0.SlabPool.mmap_base]
                    tmp2 += s_tot
                    tmp2 -= tmp
                    a0 = tmp2
                    a1 = 4096
                    a2 = 0          // PROT_NONE
                    invoke osx.os_mprotect

                    // Usable base starts after leading guard page
                    tmp = 4096
                    tmp2 = mem64[pl + abi0.SlabPool.mmap_base]
                    tmp2 += tmp
                    mem64[pl + abi0.SlabPool.base_addr] = tmp2
                else
                    mem64[pl + abi0.SlabPool.base_addr] = res
                end

                // Build intrusive u32 free-list chain: slot[i].next_idx = i + 1, last = SLAB_NULL_SLOT
                a2 = mem64[pl + abi0.SlabPool.base_addr]
                a3 = 0
                while a3 <u s_cnt do
                    a4 = a3
                    a4 += 1
                    if a4 == s_cnt then
                        movi @a4, abi0.SLAB_NULL_SLOT
                    end
                    mem32[a2] = a4:32
                    a2 += s_sz
                    a3 += 1
                end

                // Initial free_head = (gen=0 << 32) | slot 0
                tmp = 0
                mem64[pl + abi0.SlabPool.free_head] = tmp
                res = abi0.REGI_OK
            end
        end
        ret
    end

// slab_alloc(arg0=pool) -> (ret0=slot_ptr_or_0, ret1=RegiErr)
slab_alloc:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let out_ptr @ abi.ret0, out_err @ abi.ret1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let pl @ abi.s0, head @ abi.s1, slot_ptr @ abi.s2, s_sz @ abi.s3
            let idx @ abi.t0, next_idx @ abi.t1

            pl = a0
            s_sz:32 = mem32[pl + abi0.SlabPool.slot_size]

            // Lock-free CAS pop loop over (aba_gen:32 << 32 | slot_idx:32)
            repeat
                a0 = pl
                a0 += abi0.SlabPool.free_head
                invoke atm.atomic_load_acq_u64
                head = out_ptr

                idx:32 = head:32
                movi @next_idx, abi0.SLAB_NULL_SLOT
                if idx:32 == next_idx:32 then
                    out_ptr = 0
                    out_err = abi0.REGI_ERR_OOM
                    break
                end

                // slot_ptr = base_addr + idx * slot_size
                slot_ptr = idx
                slot_ptr *= s_sz
                next_idx = mem64[pl + abi0.SlabPool.base_addr]
                slot_ptr += next_idx

                // Read intrusive next_idx stored in first u32 of free slot
                next_idx:32 = mem32[slot_ptr]

                // desired = ((aba_gen + 1) << 32) | next_idx
                a2 = head
                a2 >>= 32
                a2 += 1
                a2 <<= 32
                a2 |= next_idx

                // atomic_cas_u64(&pool->free_head, head, desired) -> (old, ok)
                a0 = pl
                a0 += abi0.SlabPool.free_head
                a1 = head
                invoke atm.atomic_cas_u64
                if out_err ~= 0 then
                    a0 = pl
                    a0 += abi0.SlabPool.alloc_count
                    a1 = 1
                    invoke atm.atomic_fetch_add_u64

                    idx:32 = mem32[pl + abi0.SlabPool.pool_flags]
                    idx &= abi0.SLAB_FLAG_ZERO_ALLOC
                    if idx ~= 0 then
                        a0 = slot_ptr
                        a1 = s_sz
                        invoke mem.zero
                    end
                    out_ptr = slot_ptr
                    out_err = abi0.REGI_OK
                    break
                end
            until pl == 0
        end
        ret
    end

// slab_free(arg0=pool, arg1=ptr) -> ret0=RegiErr
slab_free:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let res @ abi.ret0, cas_ok @ abi.ret1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let pl @ abi.s0, sptr @ abi.s1, sidx @ abi.s2, head @ abi.s3
            let base @ abi.t0, ssz @ abi.t1

            pl = a0
            sptr = a1
            base = mem64[pl + abi0.SlabPool.base_addr]
            ssz:32 = mem32[pl + abi0.SlabPool.slot_size]

            if sptr <u base then
                res = abi0.REGI_ERR_INVAL
            else
                // Exact slot index = (sptr - base) / ssz, remainder in a3
                a3 = sptr
                a3 -= base
                if_arch x86
                    mov rax, @a3
                    xor edx, edx
                    div @ssz
                    mov @sidx, rax
                    mov @a3, rdx
                elseif_arch aarch64
                    udiv @sidx, @a3, @ssz
                    msub @a3, @sidx, @ssz, @a3
                end

                ssz:32 = mem32[pl + abi0.SlabPool.slot_count]
                if a3 ~= 0 then
                    res = abi0.REGI_ERR_INVAL
                else
                    if sidx >=u ssz then
                        res = abi0.REGI_ERR_INVAL
                    else
                        repeat
                            a0 = pl
                            a0 += abi0.SlabPool.free_head
                            invoke atm.atomic_load_acq_u64
                            head = res

                            mem32[sptr] = head:32

                            a2 = head
                            a2 >>= 32
                            a2 += 1
                            a2 <<= 32
                            a2 |= sidx

                            a0 = pl
                            a0 += abi0.SlabPool.free_head
                            a1 = head
                            invoke atm.atomic_cas_u64
                            if cas_ok ~= 0 then
                                a0 = pl
                                a0 += abi0.SlabPool.alloc_count
                                a1 = 1
                                invoke atm.atomic_fetch_sub_u64
                                res = abi0.REGI_OK
                                break
                            end
                        until pl == 0
                    end
                end
            end
        end
        ret
    end

// slab_pool_destroy(arg0=pool) -> ret0=RegiErr
slab_pool_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let res @ abi.ret0
        frame save abi.lr, abi.s0, align 16
            let pl @ abi.s0, mbase @ abi.t0
            pl = a0
            mbase = mem64[pl + abi0.SlabPool.mmap_base]
            if mbase ~= 0 then
                a0 = mbase
                a1 = mem64[pl + abi0.SlabPool.mmap_bytes]
                invoke linux.munmap
                mbase = 0
                mem64[pl + abi0.SlabPool.mmap_base] = mbase
                mem64[pl + abi0.SlabPool.base_addr] = mbase
                mem64[pl + abi0.SlabPool.mmap_bytes] = mbase
            end
            res = abi0.REGI_OK
        end
        ret
    end

end
