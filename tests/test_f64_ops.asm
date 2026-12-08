// tests/test_f64_ops.asm — Dual-Arch Verification of Deterministic IEEE-754 f64 & Vec3f64 Leaves

if_arch x86
    bits 64
end
org 0x400000

import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/os/linux.asm" as linux
import "std/math_f64.asm" as math
import "src/l2_core/f64_ops.asm" as fm

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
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
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, align 16
            // 1. 1.5 + 2.0 == 3.5 (0x400C000000000000)
            movi @a0, 0x3FF8000000000000
            movi @a1, fm.F64_TWO
            invoke fm.f64_add
            movi @t0, 0x400C000000000000
            if r0 ~= t0 then
                r0 = 1
            else
                // 2. sqrt(4.0) == 2.0
                movi @a0, 0x4010000000000000
                invoke fm.f64_sqrt
                movi @t0, fm.F64_TWO
                if r0 ~= t0 then
                    r0 = 2
                else
                    // 3. f64_canon_zero(-0.0) == +0.0
                    movi @a0, fm.F64_NEG_ZERO
                    invoke fm.f64_canon_zero
                    if r0 ~= 0 then
                        r0 = 3
                    else
                        // 4. i64_to_f64(-42) -> f64_to_i64_trunc == -42
                        a0 = -42
                        invoke fm.i64_to_f64
                        a0 = r0
                        invoke fm.f64_to_i64_trunc
                        t0 = -42
                        if r0 ~= t0 then
                            r0 = 4
                        else
                            // 5. f64_to_f32_bits(1.5) == 0x3FC00000 -> f32_to_f64_bits == 1.5
                            movi @a0, 0x3FF8000000000000
                            invoke fm.f64_to_f32_bits
                            movi @t0, 0x3FC00000
                            if r0 ~= t0 then
                                r0 = 5
                            else
                                a0 = r0
                                invoke fm.f32_to_f64_bits
                                movi @t0, 0x3FF8000000000000
                                if r0 ~= t0 then
                                    r0 = 6
                                else
                                    // 6. vec3_cross((1,0,0), (0,1,0)) == (0,0,1)
                                    t1 = 0
                                    addr @a0, g_va
                                    movi @t0, fm.F64_ONE
                                    mem64[a0 + fm.Vec3f64.x] = t0
                                    mem64[a0 + fm.Vec3f64.y] = t1
                                    mem64[a0 + fm.Vec3f64.z] = t1

                                    addr @a1, g_vb
                                    mem64[a1 + fm.Vec3f64.x] = t1
                                    mem64[a1 + fm.Vec3f64.y] = t0
                                    mem64[a1 + fm.Vec3f64.z] = t1

                                    addr @a2, g_vc
                                    invoke fm.vec3_cross

                                    addr @a0, g_vc
                                    t0 = mem64[a0 + fm.Vec3f64.z]
                                    movi @a1, fm.F64_ONE
                                    if t0 ~= a1 then
                                        r0 = 7
                                    else
                                        // 7. vec3_norm((3, 4, 0)) -> len == 5.0
                                        t1 = 0
                                        addr @a0, g_va
                                        movi @t0, 0x4008000000000000   // 3.0
                                        mem64[a0 + fm.Vec3f64.x] = t0
                                        movi @t0, 0x4010000000000000   // 4.0
                                        mem64[a0 + fm.Vec3f64.y] = t0
                                        mem64[a0 + fm.Vec3f64.z] = t1
                                        addr @a1, g_vc
                                        invoke fm.vec3_norm
                                        movi @t0, 0x4014000000000000   // 5.0
                                        if r0 ~= t0 then
                                            r0 = 8
                                        else
                                            // 8. cos(0.0) == 1.0
                                            a0 = 0
                                            invoke fm.f64_cos
                                            movi @t0, fm.F64_ONE
                                            if r0 ~= t0 then
                                                r0 = 9
                                            else
                                                // 9. Regression: f64_to_i64_trunc(NaN) == 0 (cross-arch deterministic)
                                                movi @a0, 0x7FF8000000000000
                                                invoke fm.f64_to_i64_trunc
                                                if r0 ~= 0 then
                                                    r0 = 10
                                                else
                                                    // 10. f64_lerp(2.0, 6.0, 0.25) == 3.0
                                                    movi @a0, fm.F64_TWO
                                                    movi @a1, 0x4018000000000000 // 6.0
                                                    movi @a2, 0x3FD0000000000000 // 0.25
                                                    invoke fm.f64_lerp
                                                    movi @t0, 0x4008000000000000 // 3.0
                                                    if r0 ~= t0 then
                                                        r0 = 11
                                                    else
                                                        // 11. vec3_add((1,2,3), (4,5,6)) == (5,7,9)
                                                        addr @a1, g_va
                                                        movi @t0, fm.F64_ONE
                                                        mem64[a1 + fm.Vec3f64.x] = t0
                                                        movi @t0, fm.F64_TWO
                                                        mem64[a1 + fm.Vec3f64.y] = t0
                                                        movi @t0, 0x4008000000000000 // 3.0
                                                        mem64[a1 + fm.Vec3f64.z] = t0

                                                        addr @a2, g_vb
                                                        movi @t0, 0x4010000000000000 // 4.0
                                                        mem64[a2 + fm.Vec3f64.x] = t0
                                                        movi @t0, 0x4014000000000000 // 5.0
                                                        mem64[a2 + fm.Vec3f64.y] = t0
                                                        movi @t0, 0x4018000000000000 // 6.0
                                                        mem64[a2 + fm.Vec3f64.z] = t0

                                                        addr @a0, g_vc
                                                        invoke fm.vec3_add
                                                        addr @a0, g_vc
                                                        t0 = mem64[a0 + fm.Vec3f64.x]
                                                        movi @t1, 0x4014000000000000 // 5.0
                                                        if t0 ~= t1 then
                                                            r0 = 12
                                                        else
                                                            t0 = mem64[a0 + fm.Vec3f64.y]
                                                            movi @t1, 0x401C000000000000 // 7.0
                                                            if t0 ~= t1 then
                                                                r0 = 13
                                                            else
                                                                t0 = mem64[a0 + fm.Vec3f64.z]
                                                                movi @t1, 0x4022000000000000 // 9.0
                                                                if t0 ~= t1 then
                                                                    r0 = 14
                                                                else
                                                                    // 12. vec3_sub((4,5,6), (1,2,3)) == (3,3,3)
                                                                    addr @a0, g_vc
                                                                    addr @a1, g_vb
                                                                    addr @a2, g_va
                                                                    invoke fm.vec3_sub
                                                                    addr @a0, g_vc
                                                                    t0 = mem64[a0 + fm.Vec3f64.x]
                                                                    movi @t1, 0x4008000000000000 // 3.0
                                                                    if t0 ~= t1 then
                                                                        r0 = 15
                                                                    else
                                                                        t0 = mem64[a0 + fm.Vec3f64.y]
                                                                        if t0 ~= t1 then
                                                                            r0 = 16
                                                                        else
                                                                            t0 = mem64[a0 + fm.Vec3f64.z]
                                                                            if t0 ~= t1 then
                                                                                r0 = 17
                                                                            else
                                                                                // 13. vec3_scale((1,2,3), 2.0) == (2,4,6)
                                                                                addr @a0, g_vc
                                                                                addr @a1, g_va
                                                                                movi @a2, fm.F64_TWO
                                                                                invoke fm.vec3_scale
                                                                                addr @a0, g_vc
                                                                                t0 = mem64[a0 + fm.Vec3f64.x]
                                                                                movi @t1, fm.F64_TWO
                                                                                if t0 ~= t1 then
                                                                                    r0 = 18
                                                                                else
                                                                                    t0 = mem64[a0 + fm.Vec3f64.y]
                                                                                    movi @t1, 0x4010000000000000 // 4.0
                                                                                    if t0 ~= t1 then
                                                                                        r0 = 19
                                                                                    else
                                                                                        t0 = mem64[a0 + fm.Vec3f64.z]
                                                                                        movi @t1, 0x4018000000000000 // 6.0
                                                                                        if t0 ~= t1 then
                                                                                            r0 = 20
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
            end
        end
        ret
    end

emit linux.text
emit math.text
emit fm.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_f64_ops (f64 arith, sqrt, canon_zero, f32 conv, vec3_cross/norm, cos)\n"
s_pass_end:
emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_va: reserve fm.Vec3f64, align=8
    g_vb: reserve fm.Vec3f64, align=8
    g_vc: reserve fm.Vec3f64, align=8
mem_end:
end
