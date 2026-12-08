// tests/test_gpu_shader.asm — Dual-Arch Verification of Adreno-Safe (<=31 vreg, <=16 KiB LDS) Portable
//                             GPU ShaderIr Wavefront SDF Path-Trace Kernel across ir3, RDNA3, and SPIR-V 1.0

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/os/linux.asm" as linux
import "std/gpu/shader_ir.asm" as shir
import "std/gpu/adreno/ir3.asm" as ir3
import "std/gpu/amd/rdna.asm" as rdna
import "std/gpu/spirv.asm" as spirv
import "src/l4_render/path_trace/gpu_kernel.asm" as gpk

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 4096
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, locals(ir: u8[40], metrics: u64[3]), align 16
            addr_stack @a0, frame.ir
            addr @a1, g_ops
            movi @a2, 512
            invoke gpk.gpu_build_wf_sdf_trace
            if r0 ~= 0 then
                r0 = 1
            else
                addr_stack @a0, frame.ir
                addr @a1, g_scratch
                addr_stack @a2, frame.metrics
                invoke gpk.gpu_verify_adreno_rdna_spirv
                if r0 ~= 0 then
                    r0 = 2
                else
                    // All 3 GPU targets emitted non-empty verified machine code / SPIR-V!
                    addr_stack @a0, frame.metrics
                    t0 = mem64[a0 + 0]
                    if t0 == 0 then
                        r0 = 3
                    else
                        t0 = mem64[a0 + 8]
                        if t0 == 0 then
                            r0 = 4
                        else
                            t0 = mem64[a0 + 16]
                            if t0 == 0 then
                                r0 = 5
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
        ret
    end

emit linux.text
emit shir.text
emit ir3.text
emit rdna.text
emit spirv.text
emit gpk.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_gpu_shader (Adreno A7xx ir3 <=31 vreg & 8 KiB LDS + AMD RDNA3 Wave32 + Vulkan SPIR-V 1.0 all verified from 1 portable ShaderIr!)\n"
s_pass_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_ops:     reserve u8[4096], align=16
    g_scratch: reserve u8[65536], align=16
mem_end:
end
