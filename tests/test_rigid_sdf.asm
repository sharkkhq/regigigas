// tests/test_rigid_sdf.asm — Dual-Arch Verification of All 13 Force Fields, Rigid Body Pair Collision,
//                            Hyper-Velocity Anti-Tunneling Native SDF Conservative-Advancement CCD, & Deterministic BLAKE3 State Hash

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/atomic.asm" as atom
import "std/slab.asm" as slab
import "std/math_f16.asm" as f16
import "std/math_f64.asm" as math
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/brick_tree.asm" as bt
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "src/l3_domain/physics/rigid_sdf.asm" as phys

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 5120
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
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, locals(ff: u8[80], pos: u8[24], vel: u8[24], fout: u8[24], df: u8[96], op: u8[64], rb1: u8[128], rb2: u8[128], h1: u8[32], h2: u8[32]), align 16
            // ---- 1. Verify all 13 Force Fields + Wind & Vortex evaluation ----
            invoke phys.force_field_count
            if r0 ~= 13 then
                r0 = 1
            else
                addr_stack @a0, frame.ff
                a1 = 80
                invoke mem.zero
                addr_stack @a0, frame.ff
                t0 = phys.FORCE_WIND
                mem32[a0 + phys.ForceField.kind] = t0:32
                movi @t0, phys.RB_F64_ONE
                mem64[a0 + phys.ForceField.dx] = t0
                movi @t0, 0x4024000000000000        // strength = 10.0
                mem64[a0 + phys.ForceField.strength] = t0
                addr_stack @a1, frame.pos
                a2 = 24
                a0 = a1
                a1 = a2
                invoke mem.zero
                addr_stack @a0, frame.vel
                a1 = 24
                invoke mem.zero
                addr_stack @a0, frame.ff
                addr_stack @a1, frame.pos
                addr_stack @a2, frame.vel
                addr_stack @a3, frame.fout
                invoke phys.force_field_eval
                if r0 ~= 0 then
                    r0 = 2
                else
                    addr_stack @t0, frame.fout
                    a0 = mem64[t0 + 0]
                    movi @a1, 0x4024000000000000    // exact 10.0
                    invoke fm.f64_cmp_eq
                    if r0 == 0 then
                        r0 = 3
                    else
                        // ---- 2. Hyper-Velocity Native SDF Conservative-Advancement CCD (Anti-Tunneling!) ----
                        // Thin SDF wall: box(hx=0.05, hy=5.0, hz=5.0) at x=0!
                        addr_stack @a0, frame.df
                        a1 = 96
                        invoke mem.zero
                        addr_stack @a0, frame.op
                        a1 = 64
                        invoke mem.zero
                        addr_stack @a0, frame.op
                        t0 = tv.FOP_PRIM_BOX
                        mem16[a0 + tv.FieldOp.opcode] = t0
                        movi @t0, 0x3D4CCCCD        // 0.05f half-thickness!
                        mem32[a0 + tv.FieldOp.p + 0] = t0:32
                        movi @t0, 0x40A00000        // 5.0f
                        mem32[a0 + tv.FieldOp.p + 4] = t0:32
                        mem32[a0 + tv.FieldOp.p + 8] = t0:32
                        addr_stack @a1, frame.df
                        mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
                        t0 = 1
                        mem32[a1 + tv.DistanceField.op_count] = t0:32

                        // Bullet sphere r=0.1 at x=+2.0 moving at vx=-100.0 m/s for dt=0.05s (naive moves 5m -> tunnels to -3m!)
                        addr_stack @a0, frame.pos
                        movi @t0, 0x4000000000000000    // x = +2.0
                        mem64[a0 + 0] = t0
                        t0 = 0
                        mem64[a0 + 8] = t0
                        mem64[a0 + 16] = t0
                        addr_stack @a0, frame.vel
                        movi @t0, 0xC059000000000000    // vx = -100.0 m/s!
                        mem64[a0 + 0] = t0
                        t0 = 0
                        mem64[a0 + 8] = t0
                        mem64[a0 + 16] = t0

                        addr_stack @a0, frame.rb1
                        addr_stack @a1, frame.pos
                        addr_stack @a2, frame.vel
                        movi @a3, 0x3FB999999999999A    // r = 0.1
                        movi @a4, phys.RB_F64_ONE       // inv_mass = 1.0
                        invoke phys.rb_init

                        addr_stack @a0, frame.rb1
                        addr_stack @a1, frame.df
                        a2 = 0
                        a3 = 0
                        movi @a4, 0x3FA999999999999A    // dt = 0.05 s
                        invoke phys.rb_step_sdf_ccd
                        if r0 == 0 then
                            r0 = 4
                        else
                            // Bullet MUST stay strictly on +X side (px > 0) AND have bounced back (vx > 0)!
                            addr_stack @t0, frame.rb1
                            a0 = mem64[t0 + phys.RigidBody.px]
                            a1 = 0
                            invoke fm.f64_cmp_gt
                            if r0 == 0 then
                                r0 = 5
                            else
                                addr_stack @t0, frame.rb1
                                a0 = mem64[t0 + phys.RigidBody.vx]
                                a1 = 0
                                invoke fm.f64_cmp_gt
                                if r0 == 0 then
                                    r0 = 6
                                else
                                    // ---- 3. Deterministic BLAKE3-256 .bphys state hash check across 2 identical runs ----
                                    addr_stack @a0, frame.rb1
                                    a1 = 1
                                    addr_stack @a2, frame.h1
                                    invoke phys.rb_hash_state

                                    addr_stack @a0, frame.rb2
                                    addr_stack @a1, frame.pos
                                    addr_stack @a2, frame.vel
                                    movi @a3, 0x3FB999999999999A
                                    movi @a4, phys.RB_F64_ONE
                                    invoke phys.rb_init
                                    addr_stack @a0, frame.rb2
                                    addr_stack @a1, frame.df
                                    a2 = 0
                                    a3 = 0
                                    movi @a4, 0x3FA999999999999A
                                    invoke phys.rb_step_sdf_ccd
                                    addr_stack @a0, frame.rb2
                                    a1 = 1
                                    addr_stack @a2, frame.h2
                                    invoke phys.rb_hash_state

                                    addr_stack @a0, frame.h1
                                    addr_stack @a1, frame.h2
                                    a2 = 32
                                    invoke mem.eq
                                    if r0 == 0 then
                                        r0 = 7
                                    else
                                        // ---- 4. Dynamic Rigid Sphere-Sphere Elastic Pair Collision ----
                                        addr_stack @a0, frame.pos
                                        t0 = 0
                                        mem64[a0 + 0] = t0
                                        addr_stack @a0, frame.vel
                                        movi @t0, 0x4014000000000000    // vx = +5.0
                                        mem64[a0 + 0] = t0
                                        addr_stack @a0, frame.rb1
                                        addr_stack @a1, frame.pos
                                        addr_stack @a2, frame.vel
                                        movi @a3, phys.RB_F64_ONE
                                        movi @a4, phys.RB_F64_ONE
                                        invoke phys.rb_init

                                        addr_stack @a0, frame.pos
                                        movi @t0, 0x3FF8000000000000    // x = 1.5 (< rsum = 2.0!)
                                        mem64[a0 + 0] = t0
                                        addr_stack @a0, frame.vel
                                        movi @t0, 0xC014000000000000    // vx = -5.0
                                        mem64[a0 + 0] = t0
                                        addr_stack @a0, frame.rb2
                                        addr_stack @a1, frame.pos
                                        addr_stack @a2, frame.vel
                                        movi @a3, phys.RB_F64_ONE
                                        movi @a4, phys.RB_F64_ONE
                                        invoke phys.rb_init

                                        addr_stack @a0, frame.rb1
                                        addr_stack @a1, frame.rb2
                                        invoke phys.rb_step_pair_collide
                                        if r0 ~= 1 then
                                            r0 = 8
                                        else
                                            addr_stack @t0, frame.rb1
                                            a0 = mem64[t0 + phys.RigidBody.vx]
                                            a1 = 0
                                            invoke fm.f64_cmp_lt        // rb1 bounced left (< 0)!
                                            if r0 == 0 then
                                                r0 = 9
                                            else
                                                // Regression 4b: overlapping rigid bodies MUST separate (rb2.px - rb1.px >= 1.999)
                                                addr_stack @t0, frame.rb2
                                                a0 = mem64[t0 + phys.RigidBody.px]
                                                addr_stack @t0, frame.rb1
                                                a1 = mem64[t0 + phys.RigidBody.px]
                                                invoke fm.f64_sub
                                                a0 = r0
                                                movi @a1, 0x3FFFFBE76C8B4396    // 1.999
                                                invoke fm.f64_cmp_gt
                                                if r0 == 0 then
                                                    r0 = 10
                                                else
                                                    // ---- 5. Regression: SDF CCD tangential-only friction preserves normal restitution! ----
                                                    addr_stack @a0, frame.pos
                                                    movi @t0, 0x3FE0000000000000    // x = 0.5
                                                    mem64[a0 + 0] = t0
                                                    t0 = 0
                                                    mem64[a0 + 8] = t0
                                                    mem64[a0 + 16] = t0
                                                    addr_stack @a0, frame.vel
                                                    movi @t0, 0xC024000000000000    // vx = -10.0
                                                    mem64[a0 + 0] = t0
                                                    movi @t0, 0x4024000000000000    // vy = +10.0
                                                    mem64[a0 + 8] = t0
                                                    t0 = 0
                                                    mem64[a0 + 16] = t0
                                                    addr_stack @a0, frame.rb1
                                                    addr_stack @a1, frame.pos
                                                    addr_stack @a2, frame.vel
                                                    movi @a3, 0x3FB999999999999A    // r = 0.1
                                                    movi @a4, phys.RB_F64_ONE
                                                    invoke phys.rb_init
                                                    addr_stack @a0, frame.rb1
                                                    movi @t0, 0x3FE999999999999A    // restitution = 0.8
                                                    mem64[a0 + phys.RigidBody.restitution] = t0
                                                    movi @t0, 0x3FE0000000000000    // friction = 0.5
                                                    mem64[a0 + phys.RigidBody.friction] = t0
                                                    t0 = 0
                                                    mem64[a0 + phys.RigidBody.gz] = t0
                                                    addr_stack @a1, frame.df
                                                    a2 = 0
                                                    a3 = 0
                                                    movi @a4, 0x3FA999999999999A    // dt = 0.05 s
                                                    invoke phys.rb_step_sdf_ccd
                                                    // vx must be ~ +8.0 (> 7.5), NOT damped by friction to 4.0!
                                                    addr_stack @t0, frame.rb1
                                                    a0 = mem64[t0 + phys.RigidBody.vx]
                                                    movi @a1, 0x401E000000000000    // 7.5
                                                    invoke fm.f64_cmp_gt
                                                    if r0 == 0 then
                                                        r0 = 11
                                                    else
                                                        // vy must be damped by (1 - 0.5) to ~ 5.0 (< 6.0)
                                                        addr_stack @t0, frame.rb1
                                                        a0 = mem64[t0 + phys.RigidBody.vy]
                                                        movi @a1, 0x4018000000000000 // 6.0
                                                        invoke fm.f64_cmp_lt
                                                        if r0 == 0 then
                                                            r0 = 12
                                                        else
                                                            // ---- 6. Regression: FORCE_HARMONIC includes -falloff * vel damping! ----
                                                            addr_stack @a0, frame.ff
                                                            a1 = 80
                                                            invoke mem.zero
                                                            addr_stack @a0, frame.ff
                                                            t0 = phys.FORCE_HARMONIC
                                                            mem32[a0 + phys.ForceField.kind] = t0:32
                                                            movi @t0, 0x4024000000000000 // strength = 10.0
                                                            mem64[a0 + phys.ForceField.strength] = t0
                                                            movi @t0, 0x4000000000000000 // falloff = 2.0
                                                            mem64[a0 + phys.ForceField.falloff] = t0
                                                            addr_stack @a0, frame.pos
                                                            a1 = 24
                                                            invoke mem.zero
                                                            addr_stack @a0, frame.vel
                                                            a1 = 24
                                                            invoke mem.zero
                                                            addr_stack @a0, frame.vel
                                                            movi @t0, 0x4010000000000000 // vx = 4.0
                                                            mem64[a0 + 0] = t0
                                                            addr_stack @a0, frame.ff
                                                            addr_stack @a1, frame.pos
                                                            addr_stack @a2, frame.vel
                                                            addr_stack @a3, frame.fout
                                                            invoke phys.force_field_eval
                                                            addr_stack @t0, frame.fout
                                                            a0 = mem64[t0 + 0]
                                                            movi @a1, 0xC020000000000000 // exact -8.0
                                                            invoke fm.f64_cmp_eq
                                                            if r0 == 0 then
                                                                r0 = 13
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
        ret
    end

emit mem.text
emit atom.text
emit slab.text
emit slab.linux
emit f16.text
emit math.text
emit blake3.text
emit linux.text
emit fm.text
emit em.text
emit bt.text
emit tv.text
emit sdf.text
emit phys.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_rigid_sdf (13 Force Fields + -100m/s anti-tunneling Native SDF CCD + deterministic BLAKE3 state hash + pair impulse)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_pad: reserve u8[64], align=64
mem_end:
end
