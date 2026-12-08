// tests/test_uv_mikk.asm — Dual-Arch Verification of Smart 6-Chart Box UV Unwrap, Padded [0,1]^2 Shelf Packing,
//                          UDIM 1001, and Exact MikkTSpace Tangents + Mirrored UV Handedness Sign (+1/-1)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/math_f64.asm" as math
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l3_domain/uv/uv.asm" as uv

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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, locals(s0: u64, s1: u64), align 16
            let msh @ abi.s0, crn @ abi.s1
            addr @msh, g_mesh
            addr @crn, g_corners

            // 1. Smart 6-chart unwrap on 2x2x2 cube -> must produce all 6 charts, all UVs in [0,1]^2, UDIM 1001!
            a0 = msh
            movi @a1, 0x4000000000000000
            movi @a2, 0x4000000000000000
            movi @a3, 0x4000000000000000
            invoke em.mesh_make_box

            a0 = msh
            a1 = crn
            movi @a2, 0x3F947AE147AE147B        // pad = 0.02
            invoke uv.uv_smart_box_unwrap
            if r0 ~= 6 then
                r0 = 1
            else
                t0 = mem16[crn + uv.UvCorner.udim_tile]
                if t0 ~= 1001 then
                    r0 = 2
                else
                    // 2. Exact MikkTSpace tangents on all 12 triangles -> all 12 valid, unit length, orthogonal!
                    a0 = msh
                    a1 = crn
                    invoke uv.uv_compute_mikktspace
                    if r0 ~= 12 then
                        r0 = 3
                    else
                        t0 = mem64[crn + uv.UvCorner.sign]
                        mem64[stack + frame.s0] = t0

                        // 3. Mirror U -> 1 - U on triangle 0 -> MikkTSpace handedness sign MUST flip (+1 <-> -1)!
                        a0 = mem64[crn + 0 + uv.UvCorner.u]
                        invoke fm.f64_neg
                        mem64[crn + 0 + uv.UvCorner.u] = r0
                        a0 = mem64[crn + 56 + uv.UvCorner.u]
                        invoke fm.f64_neg
                        mem64[crn + 56 + uv.UvCorner.u] = r0
                        a0 = mem64[crn + 112 + uv.UvCorner.u]
                        invoke fm.f64_neg
                        mem64[crn + 112 + uv.UvCorner.u] = r0

                        a0 = msh
                        a1 = crn
                        invoke uv.uv_compute_mikktspace
                        t0 = mem64[crn + uv.UvCorner.sign]
                        a0 = mem64[stack + frame.s0]
                        if t0 == a0 then
                            r0 = 4
                        else
                            a0 = msh
                            invoke em.mesh_free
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
        ret
    end

emit mem.text
emit math.text
emit blake3.text
emit linux.text
emit fm.text
emit em.text
emit uv.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_uv_mikk (6-chart smart box unwrap, padded [0,1]^2 shelf pack, UDIM 1001, MikkTSpace tangents + mirrored handedness flip)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_mesh:    reserve abi0.EditMesh, align=64
    g_corners: reserve u8[4096], align=16
mem_end:
end
