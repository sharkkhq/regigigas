// tests/test_sdf_field.asm — Dual-Arch Verification of Analytic DistanceField (Exact Primitives, Ellipsoid,
//                            Helix, Reconciled Blends, Lipschitz Conformance) & Watertight Surface Nets to_mesh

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

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 6144
    stack_net 0
end

// Helper: assert |a - b| < 1e-4 (0x3F1A36E2EB1C432D) -> ret0=1 ok / 0 fail
contract _near
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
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
_near:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, align 16
            invoke fm.f64_sub
            a0 = r0
            invoke fm.f64_abs
            a0 = r0
            movi @a1, 0x3F1A36E2EB1C432D        // 1e-4
            invoke fm.f64_cmp_lt
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(df: u8[96], ops: u8[320], pt: u8[24], inv: u8[96], d0: u64, d1: u64), align 16
            let dfp @ abi.s0, opp @ abi.s1, msh @ abi.s2
            addr_stack @dfp, frame.df
            addr_stack @opp, frame.ops
            addr @msh, g_mesh

            // ---- 1. Exact Shifted-Lagrange Ellipsoid (rx=2, ry=1, rz=1): f(0,2,0) == +1.0, f(0,0,0) == -1.0 ----
            a0 = dfp
            a1 = 96
            invoke mem.zero
            a0 = opp
            a1 = 320
            invoke mem.zero

            t0 = tv.FOP_PRIM_ELLIPSOID
            mem16[opp + tv.FieldOp.opcode] = t0
            movi @t0, 0x40000000                // 2.0f
            mem32[opp + tv.FieldOp.p + 0] = t0:32
            movi @t0, 0x3F800000                // 1.0f
            mem32[opp + tv.FieldOp.p + 4] = t0:32
            mem32[opp + tv.FieldOp.p + 8] = t0:32

            mem64[dfp + tv.DistanceField.op_tape_ptr] = opp
            t0 = 1
            mem32[dfp + tv.DistanceField.op_count] = t0:32

            a0 = opp
            a1 = 1
            a2 = 0
            a3 = 0
            invoke tv.tape_verify_field
            if r1 ~= abi0.REGI_OK then
                r0 = 1
            else
                // Test (0, 2, 0) -> exact distance = 1.0
                addr_stack @a0, frame.pt
                t0 = 0
                mem64[a0 + fm.Vec3f64.x] = t0
                movi @t0, 0x4000000000000000    // 2.0
                mem64[a0 + fm.Vec3f64.y] = t0
                t0 = 0
                mem64[a0 + fm.Vec3f64.z] = t0
                a0 = dfp
                addr_stack @a1, frame.pt
                invoke sdf.sdf_eval_point
                a0 = r0
                movi @a1, fm.F64_ONE
                invoke _near
                if r0 == 0 then
                    r0 = 2
                else
                    // Test (0, 0, 0) -> exact distance = -1.0
                    addr_stack @a0, frame.pt
                    t0 = 0
                    mem64[a0 + fm.Vec3f64.y] = t0
                    a0 = dfp
                    addr_stack @a1, frame.pt
                    invoke sdf.sdf_eval_point
                    a0 = r0
                    movi @a1, 0xBFF0000000000000    // -1.0
                    invoke _near
                    if r0 == 0 then
                        r0 = 3
                    else
                        // ---- 2. Exact Helix (R=2, pitch=2, turns=1, tube=0.5): f(2.5, 0, 0) == 0.0 ----
                        a0 = opp
                        a1 = 320
                        invoke mem.zero
                        t0 = tv.FOP_PRIM_HELIX
                        mem16[opp + tv.FieldOp.opcode] = t0
                        movi @t0, 0x40000000        // R = 2.0f
                        mem32[opp + tv.FieldOp.p + 0] = t0:32
                        mem32[opp + tv.FieldOp.p + 4] = t0:32   // pitch = 2.0f
                        movi @t0, 0x3F800000        // turns = 1.0f
                        mem32[opp + tv.FieldOp.p + 8] = t0:32
                        movi @t0, 0x3F000000        // tube = 0.5f
                        mem32[opp + tv.FieldOp.p + 12] = t0:32

                        addr_stack @a0, frame.pt
                        movi @t0, 0x4004000000000000    // 2.5
                        mem64[a0 + fm.Vec3f64.x] = t0
                        t0 = 0
                        mem64[a0 + fm.Vec3f64.y] = t0
                        mem64[a0 + fm.Vec3f64.z] = t0
                        a0 = dfp
                        addr_stack @a1, frame.pt
                        invoke sdf.sdf_eval_point
                        a0 = r0
                        a1 = 0
                        invoke _near
                        if r0 == 0 then
                            r0 = 4
                        else
                            // ---- 3. Smooth Union of Torus (R=2, r=0.7) + Sphere (r=1.2) with k=0.6 + Lipschitz check + Surface Nets to_mesh! ----
                            a0 = opp
                            a1 = 320
                            invoke mem.zero
                            // op[0]: Torus (R=2.0, r=0.7)
                            t0 = tv.FOP_PRIM_TORUS
                            mem16[opp + 0 + tv.FieldOp.opcode] = t0
                            movi @t0, 0x40000000            // 2.0f
                            mem32[opp + 0 + tv.FieldOp.p + 0] = t0:32
                            movi @t0, 0x3F333333            // 0.7f
                            mem32[opp + 0 + tv.FieldOp.p + 4] = t0:32

                            // op[1]: Sphere (r=1.5)
                            t0 = tv.FOP_PRIM_SPHERE
                            mem16[opp + 64 + tv.FieldOp.opcode] = t0
                            movi @t0, 0x3FC00000            // 1.5f
                            mem32[opp + 64 + tv.FieldOp.p + 0] = t0:32

                            // op[2]: Smooth Union (k=0.6)
                            t0 = tv.FOP_BOOL_UNION
                            mem16[opp + 128 + tv.FieldOp.opcode] = t0
                            t0 = tv.FBLEND_SMOOTH << 4
                            mem16[opp + 128 + tv.FieldOp.flags] = t0
                            movi @t0, 0x3F19999A            // 0.6f
                            mem32[opp + 128 + tv.FieldOp.geo_blend_k] = t0:32

                            t0 = 3
                            mem32[dfp + tv.DistanceField.op_count] = t0:32
                            // Bbox [-3, -3, -2] .. [+3, +3, +2]
                            movi @t0, 0xC0400000            // -3.0f
                            mem32[dfp + tv.DistanceField.bbox_min + 0] = t0:32
                            mem32[dfp + tv.DistanceField.bbox_min + 4] = t0:32
                            movi @t0, 0xC0000000            // -2.0f
                            mem32[dfp + tv.DistanceField.bbox_min + 8] = t0:32
                            movi @t0, 0x40400000            // +3.0f
                            mem32[dfp + tv.DistanceField.bbox_max + 0] = t0:32
                            mem32[dfp + tv.DistanceField.bbox_max + 4] = t0:32
                            movi @t0, 0x40000000            // +2.0f
                            mem32[dfp + tv.DistanceField.bbox_max + 8] = t0:32

                            // Verify tape certifies L_max == 1.0
                            a0 = opp
                            a1 = 3
                            a2 = 0
                            a3 = 0
                            invoke tv.tape_verify_field
                            if r1 ~= abi0.REGI_OK then
                                r0 = 5
                            else
                                // Finite-difference Lipschitz check at (1.5, 0.2, 0.3) with h=0.01: |f(p+h)-f(p)| <= 1.001*0.01
                                addr_stack @a0, frame.pt
                                movi @t0, 0x3FF8000000000000    // 1.5
                                mem64[a0 + fm.Vec3f64.x] = t0
                                movi @t0, 0x3FC999999999999A    // 0.2
                                mem64[a0 + fm.Vec3f64.y] = t0
                                movi @t0, 0x3FD3333333333333    // 0.3
                                mem64[a0 + fm.Vec3f64.z] = t0
                                a0 = dfp
                                addr_stack @a1, frame.pt
                                invoke sdf.sdf_eval_point
                                mem64[stack + frame.d0] = r0

                                addr_stack @a0, frame.pt
                                movi @t0, 0x3FF828F5C28F5C29    // 1.51
                                mem64[a0 + fm.Vec3f64.x] = t0
                                a0 = dfp
                                addr_stack @a1, frame.pt
                                invoke sdf.sdf_eval_point
                                a0 = r0
                                a1 = mem64[stack + frame.d0]
                                invoke fm.f64_sub
                                a0 = r0
                                invoke fm.f64_abs
                                a0 = r0
                                movi @a1, 0x3F847E28240B7803    // 0.010006
                                invoke fm.f64_cmp_le
                                if r0 == 0 then
                                    r0 = 6
                                else
                                    // ---- 4. Dual Surface Nets to_mesh -> STRICTLY WATERTIGHT (WT=1, NM=0, B=0)! ----
                                    a0 = msh
                                    movi @a1, 16384
                                    movi @a2, 32768
                                    invoke em.mesh_init
                                    if r0 ~= 0 then
                                        r0 = 7
                                    else
                                        a0 = dfp
                                        a1 = msh
                                        movi @a2, 0x3FD3333333333333    // pitch = 0.3
                                        a3 = 1
                                        invoke sdf.sdf_to_mesh_surface_nets
                                        if r0 ~= 0 then
                                            r0 = 8
                                        else
                                            // Verify tri_count, nm_edges, b_edges, watertight!
                                            a0 = msh
                                            addr_stack @a1, frame.inv
                                            invoke em.mesh_compute_invariants
                                            addr_stack @a0, frame.inv
                                            t0 = mem32[msh + abi0.EditMesh.tri_count]
                                            if t0 <u 500 then
                                                r0 = 12
                                            else
                                                t0 = mem32[a0 + abi0.MeshInvariants.nm_edges]
                                                if t0 ~= 0 then
                                                    r0 = 10
                                                else
                                                    t0 = mem32[a0 + abi0.MeshInvariants.b_edges]
                                                    if t0 ~= 0 then
                                                        r0 = 11
                                                    else
                                                        t0 = mem32[a0 + abi0.MeshInvariants.watertight]
                                                        if t0 ~= 1 then
                                                            r0 = 9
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

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_sdf_field (exact Ellipsoid/Helix/Torus+Sphere smooth blend + Lipschitz check + watertight WT=1 NM=0 B=0 Surface Nets to_mesh)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_mesh: reserve abi0.EditMesh, align=64
mem_end:
end
