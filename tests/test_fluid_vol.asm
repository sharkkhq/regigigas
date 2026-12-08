// tests/test_fluid_vol.asm — Dual-Arch Verification of 3D Eulerian MAC Gas/Liquid Fluid Solver,
//                            Pressure Projection, 35 Volume/Grid Ops, Unified BrickTree Export
//                            & Deterministic BLAKE3 Hashing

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
import "src/l3_domain/physics/fluid_vol.asm" as fv

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_plume_sim
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2560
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

// Helper: run_plume_sim(arg0=*FluidGrid g)
// Injects dens=2.0 at (4,4,2) and steps 6 gas frames (dt=0.1, buoyancy=3.0, jacobi_iters=12).
align 4
run_plume_sim:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        frame save abi.lr, abi.s0, abi.s1, align 16
            let g @ abi.s0, step_i @ abi.s1
            g = a0

            a0 = g
            a1 = 4
            a2 = 4
            a3 = 2
            movi @a4, 0x4000000000000000        // 2.0
            invoke fv.fluid_add_source

            step_i = 0
            while step_i <u 6 do
                a0 = g
                movi @a1, 0x3FB999999999999A    // dt = 0.1
                movi @a2, 0x4008000000000000    // buoyancy = 3.0
                a3 = 12                         // jacobi_iters = 12
                invoke fv.fluid_step_gas
                step_i += 1
            end
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(mass: u64, d_sum: u64, div_before: u64, div_after: u64, act_before: u64, act_after: u64, idx: u64, nan_err: u64, max_v: u64, err_code: u64), align 16
            let g1 @ abi.s0, g2 @ abi.s1, tr @ abi.s2, b3ctx @ abi.s3
            addr @g1, g_fluid1
            addr @g2, g_fluid2
            addr @tr, g_tree
            addr @b3ctx, g_b3_ctx

            t0 = 0
            mem64[stack + frame.err_code] = t0

            // ---- Test 1: vol_op_count() == 35 & vol_apply_op rejects kind 0 and 36 ----
            invoke fv.vol_op_count
            if r0 ~= 35 then
                t0 = 1
                mem64[stack + frame.err_code] = t0
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = g1
                a1 = 8
                movi @a2, 0x3FE0000000000000    // cell_size = 0.5
                invoke fv.fluid_init
                if r0 ~= abi0.REGI_OK then
                    t0 = 2
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = g1
                a1 = 0
                a2 = 0                          // invalid kind 0
                a3 = 0
                invoke fv.vol_apply_op
                movi @t1, abi0.REGI_ERR_INVAL
                if r0 ~= t1 then
                    t0 = 3
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = g1
                a1 = 0
                a2 = 36                         // invalid kind 36
                a3 = 0
                invoke fv.vol_apply_op
                movi @t1, abi0.REGI_ERR_INVAL
                if r0 ~= t1 then
                    t0 = 4
                    mem64[stack + frame.err_code] = t0
                end
            end

            // ---- Test 2: 8x8x8 Buoyant Smoke Plume Rising Strictly Upward + Bounded Non-NaN Mass ----
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = g1
                invoke run_plume_sim

                // Check dens(4,4,3) + dens(4,4,4) > 0.1
                a0 = g1
                a1 = 4
                a2 = 4
                a3 = 3
                invoke fv.fluid_get_dens
                mem64[stack + frame.d_sum] = r0

                a0 = g1
                a1 = 4
                a2 = 4
                a3 = 4
                invoke fv.fluid_get_dens
                a1 = r0
                a0 = mem64[stack + frame.d_sum]
                invoke fm.f64_add
                mem64[stack + frame.d_sum] = r0

                a0 = r0
                movi @a1, 0x3FB999999999999A    // 0.1
                invoke fm.f64_cmp_gt
                if r0 == 0 then
                    t0 = 5
                    mem64[stack + frame.err_code] = t0
                end
            end

            // Verify total mass is bounded in (0.1, 2.001) and no cell is NaN
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                t0 = 0
                mem64[stack + frame.mass] = t0
                mem64[stack + frame.nan_err] = t0
                mem64[stack + frame.idx] = t0
                while t0 <u 512 do
                    t0 <<= 3
                    t1 = mem64[g1 + fv.FluidGrid.dens]
                    a0 = mem64[t1 + t0]
                    a1 = a0
                    invoke fm.f64_cmp_eq
                    if r0 == 0 then
                        t0 = 1
                        mem64[stack + frame.nan_err] = t0
                    end

                    t0 = mem64[stack + frame.idx]
                    t0 <<= 3
                    t1 = mem64[g1 + fv.FluidGrid.dens]
                    a1 = mem64[t1 + t0]
                    a0 = mem64[stack + frame.mass]
                    invoke fm.f64_add
                    mem64[stack + frame.mass] = r0

                    t0 = mem64[stack + frame.idx]
                    t0 += 1
                    mem64[stack + frame.idx] = t0
                end

                t0 = mem64[stack + frame.nan_err]
                if t0 ~= 0 then
                    t0 = 6
                    mem64[stack + frame.err_code] = t0
                else
                    a0 = mem64[stack + frame.mass]
                    movi @a1, 0x3FB999999999999A // 0.1
                    invoke fm.f64_cmp_gt
                    if r0 == 0 then
                        t0 = 7
                        mem64[stack + frame.err_code] = t0
                    else
                        a0 = mem64[stack + frame.mass]
                        movi @a1, 0x400004189374BC6A // 2.002
                        invoke fm.f64_cmp_lt
                        if r0 == 0 then
                            t0 = 8
                            mem64[stack + frame.err_code] = t0
                        end
                    end
                end
            end

            // ---- Test 6 (part 1): Hash g1.dens via BLAKE3 before mutating with VOPs ----
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = b3ctx
                invoke blake3.blake3_init
                a0 = b3ctx
                a1 = mem64[g1 + fv.FluidGrid.dens]
                movi @a2, 4096
                invoke blake3.blake3_update
                a0 = b3ctx
                addr @a1, g_hash1
                a2 = 32
                invoke blake3.blake3_final
            end

            // ---- Test 5: Export active smoke plume to unified BrickTree (f16 SDF) ----
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = tr
                movi @a1, 0x3FE0000000000000    // 0.5 m voxel size
                a2 = 4096
                invoke bt.brick_tree_init
                if r0 ~= abi0.REGI_OK then
                    t0 = 9
                    mem64[stack + frame.err_code] = t0
                else
                    a0 = g1
                    a1 = tr
                    movi @a2, 0x3FA999999999999A // threshold = 0.05
                    invoke fv.fluid_export_brick_tree
                    mem64[stack + frame.act_before] = r0
                    if r0 == 0 then
                        t0 = 10
                        mem64[stack + frame.err_code] = t0
                    else
                        // Read back active cell (4,4,3) from BrickTree DistanceBrick: must be found & strictly negative f32!
                        a0 = tr
                        a1 = 4
                        a2 = 4
                        a3 = 3
                        invoke bt.brick_get_sdf_f32
                        if r1 ~= 1 then
                            t0 = 11
                            mem64[stack + frame.err_code] = t0
                        else
                            a0 = r0
                            invoke fm.f32_to_f64_bits
                            a0 = r0
                            a1 = 0
                            invoke fm.f64_cmp_lt
                            if r0 == 0 then
                                t0 = 12
                                mem64[stack + frame.err_code] = t0
                            end
                        end
                    end
                    a0 = tr
                    invoke bt.brick_tree_destroy
                end
            end

            // ---- Test 4: Apply VOP_SMOOTH_MEAN, VOP_CLAMP, VOP_DILATE cleanly ----
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = g1
                a1 = 0
                a2 = fv.VOP_SMOOTH_MEAN
                a3 = 0
                invoke fv.vol_apply_op
                if r0 ~= abi0.REGI_OK then
                    t0 = 13
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                // Clamp densities to [0.0, 0.25]
                a0 = g1
                a1 = 0
                a2 = fv.VOP_CLAMP
                movi @a3, 0x3FD0000000000000    // 0.25
                invoke fv.vol_apply_op
                if r0 ~= abi0.REGI_OK then
                    t0 = 14
                    mem64[stack + frame.err_code] = t0
                else
                    // Verify max density across all 512 cells <= 0.25
                    t0 = 0
                    mem64[stack + frame.max_v] = t0
                    mem64[stack + frame.idx] = t0
                    while t0 <u 512 do
                        t0 <<= 3
                        t1 = mem64[g1 + fv.FluidGrid.dens]
                        a1 = mem64[t1 + t0]
                        a0 = mem64[stack + frame.max_v]
                        invoke fm.f64_max
                        mem64[stack + frame.max_v] = r0
                        t0 = mem64[stack + frame.idx]
                        t0 += 1
                        mem64[stack + frame.idx] = t0
                    end
                    a0 = mem64[stack + frame.max_v]
                    movi @a1, 0x3FD0000000000000 // 0.25
                    invoke fm.f64_cmp_le
                    if r0 == 0 then
                        t0 = 15
                        mem64[stack + frame.err_code] = t0
                    end
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                // Count cells >= 0.05 before VOP_DILATE, then dilate and verify active count grows!
                t0 = 0
                mem64[stack + frame.act_before] = t0
                mem64[stack + frame.idx] = t0
                while t0 <u 512 do
                    t0 <<= 3
                    t1 = mem64[g1 + fv.FluidGrid.dens]
                    a1 = mem64[t1 + t0]
                    movi @a0, 0x3FA999999999999A // 0.05
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        t0 = mem64[stack + frame.act_before]
                        t0 += 1
                        mem64[stack + frame.act_before] = t0
                    end
                    t0 = mem64[stack + frame.idx]
                    t0 += 1
                    mem64[stack + frame.idx] = t0
                end

                a0 = g1
                a1 = 0
                a2 = fv.VOP_DILATE
                a3 = 0
                invoke fv.vol_apply_op
                if r0 ~= abi0.REGI_OK then
                    t0 = 16
                    mem64[stack + frame.err_code] = t0
                else
                    t0 = 0
                    mem64[stack + frame.act_after] = t0
                    mem64[stack + frame.idx] = t0
                    while t0 <u 512 do
                        t0 <<= 3
                        t1 = mem64[g1 + fv.FluidGrid.dens]
                        a1 = mem64[t1 + t0]
                        movi @a0, 0x3FA999999999999A // 0.05
                        invoke fm.f64_cmp_le
                        if r0 ~= 0 then
                            t0 = mem64[stack + frame.act_after]
                            t0 += 1
                            mem64[stack + frame.act_after] = t0
                        end
                        t0 = mem64[stack + frame.idx]
                        t0 += 1
                        mem64[stack + frame.idx] = t0
                    end

                    t0 = mem64[stack + frame.act_after]
                    t1 = mem64[stack + frame.act_before]
                    if t0 <=u t1 then
                        t0 = 17
                        mem64[stack + frame.err_code] = t0
                    end
                end
            end

            // Verify every single VOP kind 1..35 executes cleanly and returns REGI_OK
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                t0 = 1
                mem64[stack + frame.idx] = t0
                while t0 <=u fv.VOP_COUNT do
                    a0 = g1
                    a1 = 0
                    a2 = t0
                    movi @a3, 0x3FE0000000000000 // 0.5
                    invoke fv.vol_apply_op
                    if r0 ~= abi0.REGI_OK then
                        t1 = 24
                        mem64[stack + frame.err_code] = t1
                        break
                    end
                    t0 = mem64[stack + frame.idx]
                    t0 += 1
                    mem64[stack + frame.idx] = t0
                end
            end

            // Free g1
            a0 = g1
            invoke fv.fluid_free

            // ---- Test 3: Pressure projection strictly reduces max divergence (div_after < div_before) ----
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = g1
                a1 = 8
                movi @a2, 0x3FE0000000000000    // cell_size = 0.5
                invoke fv.fluid_init
                if r0 ~= abi0.REGI_OK then
                    t0 = 18
                    mem64[stack + frame.err_code] = t0
                else
                    // Inject divergent velocity source at interior face (4, 4, 4): vx = 5.0
                    // offset = ((4*8 + 4)*8 + 4) << 3 = 292 * 8 = 2336
                    t0 = mem64[g1 + fv.FluidGrid.vx]
                    movi @t1, 2336
                    movi @a0, 0x4014000000000000 // 5.0
                    mem64[t0 + t1] = a0

                    a0 = g1
                    invoke fv.fluid_max_div
                    mem64[stack + frame.div_before] = r0

                    // Confirm div_before > 1.0
                    a0 = r0
                    movi @a1, fv.FV_F64_ONE
                    invoke fm.f64_cmp_gt
                    if r0 == 0 then
                        t0 = 19
                        mem64[stack + frame.err_code] = t0
                    else
                        a0 = g1
                        a1 = 16                 // 16 Jacobi passes
                        invoke fv.fluid_project

                        a0 = g1
                        invoke fv.fluid_max_div
                        mem64[stack + frame.div_after] = r0

                        // Confirm div_after < div_before (and < 0.25 * div_before!)
                        a0 = mem64[stack + frame.div_before]
                        movi @a1, 0x3FD0000000000000 // 0.25
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.div_after]
                        invoke fm.f64_cmp_lt
                        if r0 == 0 then
                            t0 = 20
                            mem64[stack + frame.err_code] = t0
                        end
                    end

                    a0 = g1
                    invoke fv.fluid_free
                end
            end

            // ---- Test 6 (part 2): Deterministic BLAKE3 hash across two identical runs ----
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = g2
                a1 = 8
                movi @a2, 0x3FE0000000000000
                invoke fv.fluid_init
                if r0 ~= abi0.REGI_OK then
                    t0 = 21
                    mem64[stack + frame.err_code] = t0
                else
                    a0 = g2
                    invoke run_plume_sim

                    a0 = b3ctx
                    invoke blake3.blake3_init
                    a0 = b3ctx
                    a1 = mem64[g2 + fv.FluidGrid.dens]
                    movi @a2, 4096
                    invoke blake3.blake3_update
                    a0 = b3ctx
                    addr @a1, g_hash2
                    a2 = 32
                    invoke blake3.blake3_final

                    a0 = g2
                    invoke fv.fluid_free

                    // Verify hash1 is non-zero and hash1 == hash2 (32 bytes)
                    addr @t0, g_hash1
                    t1 = mem64[t0]
                    if t1 == 0 then
                        t0 = 22
                        mem64[stack + frame.err_code] = t0
                    else
                        addr @a0, g_hash1
                        addr @a1, g_hash2
                        a2 = 32
                        invoke mem.cmp
                        if r0 ~= 0 then
                            t0 = 23
                            mem64[stack + frame.err_code] = t0
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            else
                r0 = t0
            end
        end
        ret
    end

emit mem.text
emit atom.text
emit linux.text
emit slab.text
emit slab.linux
emit f16.text
emit math.text
emit blake3.text
emit fm.text
emit em.text
emit bt.text
emit fv.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_fluid_vol (35 VOPs, 8x8x8 buoyant Z-up smoke plume, MAC Jacobi projection div_after<0.25*div_before, VOP_SMOOTH_MEAN/CLAMP/DILATE, unified BrickTree f16 SDF export, deterministic BLAKE3)\n"
s_pass_end:
emit math.rodata
emit fv.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_fluid1: reserve fv.FluidGrid, align=8
    g_fluid2: reserve fv.FluidGrid, align=8
    g_tree:   reserve bt.BrickTree, align=8
    g_b3_ctx: reserve blake3.Blake3Ctx, align=8
    g_hash1:  reserve u8[32], align=8
    g_hash2:  reserve u8[32], align=8
mem_end:
end
