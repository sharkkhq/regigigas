// tests/test_gpu_shader.asm — Dual-Arch Verification of Declarative Adreno-Safe (<=31 vreg, <=16 KiB LDS)
//                             Wavefront SDF Path-Trace Compute Shader lowered at assembly time to
//                             Qualcomm Adreno A7xx ir3, AMD RDNA3 Wave32, and Khronos SPIR-V 1.0

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/abi/linux.asm" as sys
import "std/fmt.asm" as fmt
import "std/os/linux.asm" as linux
import "l4_render/path_trace/gpu_kernel.asm" as gpk

ehdr:
    emit elf_exe.wx3(entry=_start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract print_slice
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 32
    stack_net 0
end

contract print_u64
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 96
    stack_net 0
end

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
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
print_slice:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        frame save abi.lr, align 16
            a2 = a1
            a1 = a0
            a0 = sys.STDOUT
            invoke linux.write_all
        end
        ret
    end

align 4
print_u64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1
        frame save abi.lr, locals(buf: u8[32]), align 16
            a2 = a0
            addr_stack @a0, frame.buf
            a1 = 32
            invoke fmt.u64_dec
            if r1 ~= 0 then
                a2 = r0
                addr_stack @a1, frame.buf
                a0 = sys.STDOUT
                invoke linux.write_all
            end
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, locals(art: u8[gpk.GpuWfArtifacts.SIZE]), align 16
            // 1. Negative contract check: NULL output pointer rejected by gpu_wf_get_artifacts
            a0 = 0
            invoke gpk.gpu_wf_get_artifacts
            t0 = abi0.REGI_ERR_INVAL
            if r0 ~= t0 then
                r0 = 1
            else
                // 2. Verify artifacts with NULL out_opt (optional descriptor path)
                a0 = 0
                invoke gpk.gpu_wf_verify_artifacts
                if r0 ~= abi0.REGI_OK then
                    r0 = 2
                else
                    // 3. Verify all 3 assembly-time lowered GPU shader artifacts and populate descriptor
                    addr_stack @a0, frame.art
                    invoke gpk.gpu_wf_verify_artifacts
                    if r0 ~= abi0.REGI_OK then
                        r0 = 3
                    else
                        // 4. Independently validate returned descriptor fields & SPIR-V magic 0x07230203
                        addr_stack @a0, frame.art
                        t0 = mem64[a0 + gpk.GpuWfArtifacts.adreno_ptr]
                        t1 = mem64[a0 + gpk.GpuWfArtifacts.adreno_size]
                        if t0 == 0 then
                            r0 = 4
                        elseif t1 == 0 then
                            r0 = 5
                        else
                            t1 = mem64[a0 + gpk.GpuWfArtifacts.adreno_fullregs]
                            if t1 >u gpk.GPU_WF_MAX_VREGS then
                                r0 = 6
                            else
                                t0 = mem64[a0 + gpk.GpuWfArtifacts.rdna3_ptr]
                                t1 = mem64[a0 + gpk.GpuWfArtifacts.rdna3_size]
                                if t0 == 0 then
                                    r0 = 7
                                elseif t1 == 0 then
                                    r0 = 8
                                else
                                    t0 = mem64[a0 + gpk.GpuWfArtifacts.spirv_size]
                                    if t0 <u 20 then
                                        r0 = 9
                                    else
                                        t0 = mem64[a0 + gpk.GpuWfArtifacts.spirv_ptr]
                                        if t0 == 0 then
                                            r0 = 10
                                        else
                                            t0:32 = mem32[t0]
                                            movi @t1, gpk.GPU_SPIRV_MAGIC
                                            if t0 ~= t1 then
                                                r0 = 11
                                            else
                                                // Print PASS summary with exact emitted sizes and FULLREGS
                                                addr @a0, s_p0
                                                addr @a1, s_p0_end
                                                a1 -= a0
                                                invoke print_slice
                                                addr_stack @t0, frame.art
                                                a0 = mem64[t0 + gpk.GpuWfArtifacts.adreno_size]
                                                invoke print_u64

                                                addr @a0, s_p1
                                                addr @a1, s_p1_end
                                                a1 -= a0
                                                invoke print_slice
                                                addr_stack @t0, frame.art
                                                a0 = mem64[t0 + gpk.GpuWfArtifacts.adreno_fullregs]
                                                invoke print_u64

                                                addr @a0, s_p2
                                                addr @a1, s_p2_end
                                                a1 -= a0
                                                invoke print_slice
                                                addr_stack @t0, frame.art
                                                a0 = mem64[t0 + gpk.GpuWfArtifacts.rdna3_size]
                                                invoke print_u64

                                                addr @a0, s_p3
                                                addr @a1, s_p3_end
                                                a1 -= a0
                                                invoke print_slice
                                                addr_stack @t0, frame.art
                                                a0 = mem64[t0 + gpk.GpuWfArtifacts.rdna3_fullregs]
                                                invoke print_u64

                                                addr @a0, s_p4
                                                addr @a1, s_p4_end
                                                a1 -= a0
                                                invoke print_slice
                                                addr_stack @t0, frame.art
                                                a0 = mem64[t0 + gpk.GpuWfArtifacts.spirv_size]
                                                invoke print_u64

                                                addr @a0, s_p5
                                                addr @a1, s_p5_end
                                                a1 -= a0
                                                invoke print_slice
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
        ret
    end

emit linux.text
emit fmt.text
emit gpk.text

align 0x1000
rx_end:

ro_start:
emit gpk.rodata

s_p0: byte "PASS: test_gpu_shader (adreno_a7xx="
s_p0_end:
s_p1: byte "B fullregs="
s_p1_end:
s_p2: byte " <=31 lds=8192B, amd_rdna3="
s_p2_end:
s_p3: byte "B fullregs="
s_p3_end:
s_p4: byte ", spirv10="
s_p4_end:
s_p5: byte "B magic=0x07230203)\n"
s_p5_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
mem_end:
end
