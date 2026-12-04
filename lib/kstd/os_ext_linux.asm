// lib/kstd/os_ext_linux.asm — Local Layer 2 Polyfill: Missing Linux Syscall Wrappers
// Bridges verified gaps in kyogre/std/os/linux.asm:
//   - os_mprotect, os_fstat, os_mremap, os_sched_getaffinity
// Dependencies: std/abi/linux.asm
// Regions: text (0 bytes emitted on import; dual-arch sysv_x64 & aapcs64)

import "std/abi/linux.asm" as sys

if_arch x86
    bits 64
end

// Syscall numbers absent from std/abi/linux.asm
if_arch aarch64
    KSTD_SYS_MREMAP            = 216
    KSTD_SYS_SCHED_GETAFFINITY = 123
elseif_arch x86
    KSTD_SYS_MREMAP            = 25
    KSTD_SYS_SCHED_GETAFFINITY = 204
end

// ---- Contracts ----

// os_mprotect(addr: *u8, len: usize, prot: u64) -> i64 (0 or -errno)
contract os_mprotect
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.syscall_clobbers, flags
    stack_max 0
    stack_net 0
end

// os_fstat(fd: i32, stat_buf: *u8) -> i64 (0 or -errno)
contract os_fstat
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.syscall_clobbers, flags
    stack_max 0
    stack_net 0
end

// os_mremap(old_addr: *u8, old_size: usize, new_size: usize, flags: u64) -> i64 (addr or -errno)
contract os_mremap
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.t0, abi.syscall_clobbers, flags
    stack_max 0
    stack_net 0
end

// os_sched_getaffinity(pid: i32, cpusetsize: usize, mask: *u8) -> i64 (bytes written or -errno)
contract os_sched_getaffinity
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.syscall_clobbers, flags
    stack_max 0
    stack_net 0
end

// ---- Code Region ----
region text
align 4

os_mprotect:
    do
        if_arch x86
            sys_trap sys.SYS_MPROTECT
        elseif_arch aarch64
            sys_trap sys.SYS_MPROTECT
        end
        ret
    end

os_fstat:
    do
        if_arch x86
            sys_trap sys.SYS_FSTAT
        elseif_arch aarch64
            sys_trap sys.SYS_FSTAT
        end
        ret
    end

os_mremap:
    do
        if_arch x86
            mov r10, rcx
            sys_trap KSTD_SYS_MREMAP
        elseif_arch aarch64
            sys_trap KSTD_SYS_MREMAP
        end
        ret
    end

os_sched_getaffinity:
    do
        if_arch x86
            sys_trap KSTD_SYS_SCHED_GETAFFINITY
        elseif_arch aarch64
            sys_trap KSTD_SYS_SCHED_GETAFFINITY
        end
        ret
    end

end
