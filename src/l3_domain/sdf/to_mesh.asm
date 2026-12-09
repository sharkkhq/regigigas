// src/l3_domain/sdf/to_mesh.asm — Layer 3: Sharp-Feature 3x3 QEF Dual Contouring (Analytic SDF & Mesh-SDF Voxel Remesh)
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, src/l3_domain/{tape_verify,sdf/field,sdf/mesh_sdf}.asm,
//               std/{abi/linux,mem,os/linux}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Solves mass-point-centered Tikhonov-regularized 3x3 symmetric QEF:
//   (A^T A + lambda * I) * (x - p_bar) = A^T (b - A * p_bar)
// Handles rank-1 planes, rank-2 creases, and rank-3 sharp 90-degree corners accurately with zero NaN/div-by-zero!

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "l3_domain/sdf/mesh_sdf.asm" as msdf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

QEF_F64_ZERO    = 0x0000000000000000
QEF_F64_QUARTER = 0x3FD0000000000000    // 0.25 (grad_h = pitch * 0.25)
QEF_F64_HALF    = 0x3FE0000000000000
QEF_F64_ONE     = 0x3FF0000000000000
QEF_F64_TWO     = 0x4000000000000000
QEF_F64_REG     = 0x3F1A36E2EB1C432D    // lambda = 1e-4 Tikhonov regularization
QEF_F64_EPS     = 0x3E112E0BE826D695    // 1e-9

// ---- Symmetric 3x3 QEF Accumulator (112 B) ----
struct Qef3, layout=c
    a00:   u64                          // +0   sum nx*nx
    a01:   u64                          // +8   sum nx*ny
    a02:   u64                          // +16  sum nx*nz
    a11:   u64                          // +24  sum ny*ny
    a12:   u64                          // +32  sum ny*nz
    a22:   u64                          // +40  sum nz*nz
    b0:    u64                          // +48  sum nx*(n.p)
    b1:    u64                          // +56  sum ny*(n.p)
    b2:    u64                          // +64  sum nz*(n.p)
    mpx:   u64                          // +72  sum px (mass point)
    mpy:   u64                          // +80  sum py
    mpz:   u64                          // +88  sum pz
    count: u64                          // +96  number of Hermite samples
    _pad:  u64                          // +104..111
end
assert Qef3.SIZE == 112

// ---- Contracts ----

contract qef_init
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

// qef_add_plane(arg0=*Qef3, arg1=*Vec3 pt, arg2=*Vec3 unit_n)
contract qef_add_plane
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// qef_solve(arg0=*Qef3, arg1=*Vec3 cell_min, arg2=*Vec3 cell_max, arg3=*Vec3 out_xyz) -> ret0=1 solved / 0 fallback
contract qef_solve
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

// _dc_eval_sdf(arg0=is_mesh (0=DistanceField|1=EditMesh), arg1=src_ptr, arg2=*Vec3 pt) -> ret0=f64
contract _dc_eval_sdf
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3648
    stack_net 0
end

// _dc_qef_contour(arg0=is_mesh, arg1=src_ptr, arg2=*EditMesh out, arg3=*f64 bounds6, arg4=pitch_f64, arg5=mat_id) -> ret0=REGI_OK|err
contract _dc_qef_contour
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4352
    stack_net 0
end

// to_mesh_qef(arg0=*tv.DistanceField, arg1=*EditMesh out, arg2=pitch_f64, arg3=mat_id) -> ret0=REGI_OK|err
contract to_mesh_qef
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4608
    stack_net 0
end

// remesh_voxel_qef(arg0=*EditMesh src, arg1=*EditMesh dst, arg2=pitch_f64, arg3=mat_id) -> ret0=REGI_OK|err
contract remesh_voxel_qef
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4608
    stack_net 0
end

region text

// ---- 1. QEF Accumulator & Mass-Point-Centered Regularized 3x3 Exact Solver ----

align 4
qef_init:
    do
        let a1 @ abi.arg1
        frame save abi.lr, align 16
            a1 = Qef3.SIZE
            invoke mem.zero
        end
        ret
    end

// qef_add_plane(arg0=*Qef3, arg1=*Vec3 p, arg2=*Vec3 n)
align 4
qef_add_plane:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(ndp: u64), align 16
            let q @ abi.s0, pp @ abi.s1, np @ abi.s2
            q = a0
            pp = a1
            np = a2

            // ndp = dot(n, p)
            a0 = np
            a1 = pp
            invoke fm.vec3_dot
            mem64[stack + frame.ndp] = r0

            // Accumulate symmetric A^T A
            a0 = mem64[np + 0]
            a1 = a0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[q + Qef3.a00]
            invoke fm.f64_add
            mem64[q + Qef3.a00] = r0

            a0 = mem64[np + 0]
            a1 = mem64[np + 8]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[q + Qef3.a01]
            invoke fm.f64_add
            mem64[q + Qef3.a01] = r0

            a0 = mem64[np + 0]
            a1 = mem64[np + 16]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[q + Qef3.a02]
            invoke fm.f64_add
            mem64[q + Qef3.a02] = r0

            a0 = mem64[np + 8]
            a1 = a0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[q + Qef3.a11]
            invoke fm.f64_add
            mem64[q + Qef3.a11] = r0

            a0 = mem64[np + 8]
            a1 = mem64[np + 16]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[q + Qef3.a12]
            invoke fm.f64_add
            mem64[q + Qef3.a12] = r0

            a0 = mem64[np + 16]
            a1 = a0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[q + Qef3.a22]
            invoke fm.f64_add
            mem64[q + Qef3.a22] = r0

            // Accumulate A^T b = n * ndp
            a0 = mem64[np + 0]
            a1 = mem64[stack + frame.ndp]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[q + Qef3.b0]
            invoke fm.f64_add
            mem64[q + Qef3.b0] = r0

            a0 = mem64[np + 8]
            a1 = mem64[stack + frame.ndp]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[q + Qef3.b1]
            invoke fm.f64_add
            mem64[q + Qef3.b1] = r0

            a0 = mem64[np + 16]
            a1 = mem64[stack + frame.ndp]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[q + Qef3.b2]
            invoke fm.f64_add
            mem64[q + Qef3.b2] = r0

            // Accumulate mass point
            a0 = mem64[pp + 0]
            a1 = mem64[q + Qef3.mpx]
            invoke fm.f64_add
            mem64[q + Qef3.mpx] = r0
            a0 = mem64[pp + 8]
            a1 = mem64[q + Qef3.mpy]
            invoke fm.f64_add
            mem64[q + Qef3.mpy] = r0
            a0 = mem64[pp + 16]
            a1 = mem64[q + Qef3.mpz]
            invoke fm.f64_add
            mem64[q + Qef3.mpz] = r0

            t0 = mem64[q + Qef3.count]
            t0 += 1
            mem64[q + Qef3.count] = t0
        end
        ret
    end

// qef_solve(arg0=*Qef3, arg1=*Vec3 cmin, arg2=*Vec3 cmax, arg3=*Vec3 out_xyz) -> ret0=1 solved / 0 fallback
align 4
qef_solve:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(m00: u64, m01: u64, m02: u64, m11: u64, m12: u64, m22: u64, r0v: u64, r1v: u64, r2v: u64, px: u64, py: u64, pz: u64, c00: u64, c01: u64, c02: u64, c11: u64, c12: u64, c22: u64, det: u64, tmp: u64), align 16
            let q @ abi.s0, cmin @ abi.s1, cmax @ abi.s2, outp @ abi.s3
            q = a0
            cmin = a1
            cmax = a2
            outp = a3

            t0 = mem64[q + Qef3.count]
            if t0 == 0 then
                // Empty QEF: fallback to cell midpoint
                a0 = mem64[cmin + 0]
                a1 = mem64[cmax + 0]
                invoke fm.f64_add
                a0 := r0
                movi @a1, QEF_F64_HALF
                invoke fm.f64_mul
                mem64[outp + 0] = r0
                a0 = mem64[cmin + 8]
                a1 = mem64[cmax + 8]
                invoke fm.f64_add
                a0 := r0
                movi @a1, QEF_F64_HALF
                invoke fm.f64_mul
                mem64[outp + 8] = r0
                a0 = mem64[cmin + 16]
                a1 = mem64[cmax + 16]
                invoke fm.f64_add
                a0 := r0
                movi @a1, QEF_F64_HALF
                invoke fm.f64_mul
                mem64[outp + 16] = r0
                r0 = 0
            else
                // Compute mass point p_bar = mp / count
                a0 = t0
                invoke fm.i64_to_f64
                mem64[stack + frame.tmp] = r0
                a1 = r0
                a0 = mem64[q + Qef3.mpx]
                invoke fm.f64_div
                mem64[stack + frame.px] = r0
                a0 = mem64[q + Qef3.mpy]
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_div
                mem64[stack + frame.py] = r0
                a0 = mem64[q + Qef3.mpz]
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_div
                mem64[stack + frame.pz] = r0

                // Centered RHS: r = b - A * p_bar
                // r0 = b0 - (a00*px + a01*py + a02*pz)
                a0 = mem64[q + Qef3.a00]
                a1 = mem64[stack + frame.px]
                invoke fm.f64_mul
                mem64[stack + frame.tmp] = r0
                a0 = mem64[q + Qef3.a01]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_add
                mem64[stack + frame.tmp] = r0
                a0 = mem64[q + Qef3.a02]
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[q + Qef3.b0]
                invoke fm.f64_sub
                mem64[stack + frame.r0v] = r0

                // r1 = b1 - (a01*px + a11*py + a12*pz)
                a0 = mem64[q + Qef3.a01]
                a1 = mem64[stack + frame.px]
                invoke fm.f64_mul
                mem64[stack + frame.tmp] = r0
                a0 = mem64[q + Qef3.a11]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_add
                mem64[stack + frame.tmp] = r0
                a0 = mem64[q + Qef3.a12]
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[q + Qef3.b1]
                invoke fm.f64_sub
                mem64[stack + frame.r1v] = r0

                // r2 = b2 - (a02*px + a12*py + a22*pz)
                a0 = mem64[q + Qef3.a02]
                a1 = mem64[stack + frame.px]
                invoke fm.f64_mul
                mem64[stack + frame.tmp] = r0
                a0 = mem64[q + Qef3.a12]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_add
                mem64[stack + frame.tmp] = r0
                a0 = mem64[q + Qef3.a22]
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[q + Qef3.b2]
                invoke fm.f64_sub
                mem64[stack + frame.r2v] = r0

                // Regularized SPD matrix M = A + lambda * I (lambda = 1e-4)
                a0 = mem64[q + Qef3.a00]
                movi @a1, QEF_F64_REG
                invoke fm.f64_add
                mem64[stack + frame.m00] = r0
                t0 = mem64[q + Qef3.a01]
                mem64[stack + frame.m01] = t0
                t0 = mem64[q + Qef3.a02]
                mem64[stack + frame.m02] = t0
                a0 = mem64[q + Qef3.a11]
                movi @a1, QEF_F64_REG
                invoke fm.f64_add
                mem64[stack + frame.m11] = r0
                t0 = mem64[q + Qef3.a12]
                mem64[stack + frame.m12] = t0
                a0 = mem64[q + Qef3.a22]
                movi @a1, QEF_F64_REG
                invoke fm.f64_add
                mem64[stack + frame.m22] = r0

                // Symmetric 3x3 cofactors:
                // c00 = m11*m22 - m12*m12
                a0 = mem64[stack + frame.m11]
                a1 = mem64[stack + frame.m22]
                invoke fm.f64_mul
                mem64[stack + frame.tmp] = r0
                a0 = mem64[stack + frame.m12]
                a1 = a0
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.tmp]
                invoke fm.f64_sub
                mem64[stack + frame.c00] = r0

                // c01 = m02*m12 - m01*m22
                a0 = mem64[stack + frame.m02]
                a1 = mem64[stack + frame.m12]
                invoke fm.f64_mul
                mem64[stack + frame.tmp] = r0
                a0 = mem64[stack + frame.m01]
                a1 = mem64[stack + frame.m22]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.tmp]
                invoke fm.f64_sub
                mem64[stack + frame.c01] = r0

                // c02 = m01*m12 - m02*m11
                a0 = mem64[stack + frame.m01]
                a1 = mem64[stack + frame.m12]
                invoke fm.f64_mul
                mem64[stack + frame.tmp] = r0
                a0 = mem64[stack + frame.m02]
                a1 = mem64[stack + frame.m11]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.tmp]
                invoke fm.f64_sub
                mem64[stack + frame.c02] = r0

                // c11 = m00*m22 - m02*m02
                a0 = mem64[stack + frame.m00]
                a1 = mem64[stack + frame.m22]
                invoke fm.f64_mul
                mem64[stack + frame.tmp] = r0
                a0 = mem64[stack + frame.m02]
                a1 = a0
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.tmp]
                invoke fm.f64_sub
                mem64[stack + frame.c11] = r0

                // c12 = m01*m02 - m00*m12
                a0 = mem64[stack + frame.m01]
                a1 = mem64[stack + frame.m02]
                invoke fm.f64_mul
                mem64[stack + frame.tmp] = r0
                a0 = mem64[stack + frame.m00]
                a1 = mem64[stack + frame.m12]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.tmp]
                invoke fm.f64_sub
                mem64[stack + frame.c12] = r0

                // c22 = m00*m11 - m01*m01
                a0 = mem64[stack + frame.m00]
                a1 = mem64[stack + frame.m11]
                invoke fm.f64_mul
                mem64[stack + frame.tmp] = r0
                a0 = mem64[stack + frame.m01]
                a1 = a0
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.tmp]
                invoke fm.f64_sub
                mem64[stack + frame.c22] = r0

                // det = m00*c00 + m01*c01 + m02*c02
                a0 = mem64[stack + frame.m00]
                a1 = mem64[stack + frame.c00]
                invoke fm.f64_mul
                mem64[stack + frame.det] = r0
                a0 = mem64[stack + frame.m01]
                a1 = mem64[stack + frame.c01]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.det]
                invoke fm.f64_add
                mem64[stack + frame.det] = r0
                a0 = mem64[stack + frame.m02]
                a1 = mem64[stack + frame.c02]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.det]
                invoke fm.f64_add
                mem64[stack + frame.det] = r0

                // x = p_bar + (C * r) / det, clamped cleanly to [cmin, cmax]!
                a0 := r0
                invoke fm.f64_abs
                a0 := r0
                movi @a1, QEF_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    // dx = (c00*r0 + c01*r1 + c02*r2) / det + px
                    a0 = mem64[stack + frame.c00]
                    a1 = mem64[stack + frame.r0v]
                    invoke fm.f64_mul
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.c01]
                    a1 = mem64[stack + frame.r1v]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.c02]
                    a1 = mem64[stack + frame.r2v]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[stack + frame.det]
                    invoke fm.f64_div
                    a0 := r0
                    a1 = mem64[stack + frame.px]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[cmin + 0]
                    invoke fm.f64_max
                    a0 := r0
                    a1 = mem64[cmax + 0]
                    invoke fm.f64_min
                    mem64[outp + 0] = r0

                    // dy = (c01*r0 + c11*r1 + c12*r2) / det + py
                    a0 = mem64[stack + frame.c01]
                    a1 = mem64[stack + frame.r0v]
                    invoke fm.f64_mul
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.c11]
                    a1 = mem64[stack + frame.r1v]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.c12]
                    a1 = mem64[stack + frame.r2v]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[stack + frame.det]
                    invoke fm.f64_div
                    a0 := r0
                    a1 = mem64[stack + frame.py]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[cmin + 8]
                    invoke fm.f64_max
                    a0 := r0
                    a1 = mem64[cmax + 8]
                    invoke fm.f64_min
                    mem64[outp + 8] = r0

                    // dz = (c02*r0 + c12*r1 + c22*r2) / det + pz
                    a0 = mem64[stack + frame.c02]
                    a1 = mem64[stack + frame.r0v]
                    invoke fm.f64_mul
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.c12]
                    a1 = mem64[stack + frame.r1v]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.c22]
                    a1 = mem64[stack + frame.r2v]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[stack + frame.det]
                    invoke fm.f64_div
                    a0 := r0
                    a1 = mem64[stack + frame.pz]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[cmin + 16]
                    invoke fm.f64_max
                    a0 := r0
                    a1 = mem64[cmax + 16]
                    invoke fm.f64_min
                    mem64[outp + 16] = r0
                    r0 = 1
                else
                    // Singular fallback to mass point, clamped to [cmin, cmax]
                    a0 = mem64[stack + frame.px]
                    a1 = mem64[cmin + 0]
                    invoke fm.f64_max
                    a0 := r0
                    a1 = mem64[cmax + 0]
                    invoke fm.f64_min
                    mem64[outp + 0] = r0

                    a0 = mem64[stack + frame.py]
                    a1 = mem64[cmin + 8]
                    invoke fm.f64_max
                    a0 := r0
                    a1 = mem64[cmax + 8]
                    invoke fm.f64_min
                    mem64[outp + 8] = r0

                    a0 = mem64[stack + frame.pz]
                    a1 = mem64[cmin + 16]
                    invoke fm.f64_max
                    a0 := r0
                    a1 = mem64[cmax + 16]
                    invoke fm.f64_min
                    mem64[outp + 16] = r0
                    r0 = 0
                end
            end
        end
        ret
    end

// ---- 2. Sharp-Feature QEF Dual Contouring Engine (Shared by Analytic DistanceField & Mesh-SDF Remesh!) ----
// Evaluates either analytic DistanceField (is_mesh=0) or authoritative Mesh-SDF (is_mesh=1) at pt.
align 4
_dc_eval_sdf:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let t0 @ abi.t0
        frame save abi.lr, align 16
            t0 = a0
            a0 = a1
            a1 = a2
            if t0 == 0 then
                invoke sdf.sdf_eval_point
            else
                a2 = 0
                invoke msdf.msdf_eval_mesh
            end
        end
        ret
    end

// Shared QEF dual contourer with per-edge X/Y/Z Hermite crossing cache (computes each sign-change edge once instead of 4x!)
// _dc_qef_contour(arg0=is_mesh, arg1=src_ptr, arg2=*EditMesh out, arg3=*f64 bounds6, arg4=pitch_f64, arg5=mat_id) -> ret0=REGI_OK|err
align 4
_dc_qef_contour:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pt: u8[24], cmin: u8[24], cmax: u8[24], vpos: u8[24], qef: u8[112], bmin: u64[3], dims: u64[3], is_mesh: u64, pitch: u64, grad_h: u64, mat_id: u64, grid_sz: u64, vals_p: u64, vids_p: u64, ecache_p: u64, ix: u64, iy: u64, iz: u64, c0: u64, c1: u64, ei: u64, ea: u64, eidx: u64, axis: u64, entry_p: u64, d0: u64), align 16
            let src @ abi.s0, mesh @ abi.s1, idx @ abi.s2, stride_y @ abi.s3, plane_s @ abi.s4
            mem64[stack + frame.is_mesh] = a0
            src = a1
            mesh = a2
            idx = a3                                    // temporarily hold bounds6 ptr
            mem64[stack + frame.pitch] = a4
            mem64[stack + frame.mat_id] = a5

            // grad_h = pitch * 0.25 (scaled to pitch!)
            a0 = a4
            movi @a1, QEF_F64_QUARTER
            invoke fm.f64_mul
            mem64[stack + frame.grad_h] = r0

            // Pad bbox by 2*pitch on every side so border is strictly positive -> guaranteed WT=1!
            a0 = mem64[stack + frame.pitch]
            movi @a1, QEF_F64_TWO
            invoke fm.f64_mul
            mem64[stack + frame.c0] = r0                // pad = 2*pitch

            // max_dim = (is_mesh == 0) ? 36 : 24
            t0 = mem64[stack + frame.is_mesh]
            if t0 == 0 then
                t1 = 36
            else
                t1 = 24
            end
            mem64[stack + frame.c1] = t1                // max_dim

            // Compute bmin[k] and dims[k] for k = 0, 1, 2
            t0 = 0
            mem64[stack + frame.ei] = t0
            while t0 <u 3 do
                a2 = t0
                a2 <<= 3
                a0 = mem64[idx + a2]                    // bounds6[k] = min
                a1 = mem64[stack + frame.c0]
                invoke fm.f64_sub
                t0 = mem64[stack + frame.ei]
                a2 = t0
                a2 <<= 3
                addr_stack @t1, frame.bmin
                mem64[t1 + a2] = r0

                a3 = a2
                a3 += 24                                // bounds6[k+3] = max
                a0 = mem64[idx + a3]
                a1 = mem64[stack + frame.c0]
                invoke fm.f64_add
                t0 = mem64[stack + frame.ei]
                a2 = t0
                a2 <<= 3
                addr_stack @t1, frame.bmin
                a1 = mem64[t1 + a2]
                a0 := r0
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.pitch]
                invoke fm.f64_div
                a0 := r0
                invoke fm.f64_to_i64_trunc
                r0 += 2
                t1 = mem64[stack + frame.c1]            // max_dim
                if r0 >u t1 then
                    r0 = t1
                end
                if r0 <u 4 then
                    r0 = 4
                end
                t0 = mem64[stack + frame.ei]
                a2 = t0
                a2 <<= 3
                addr_stack @t1, frame.dims
                mem64[t1 + a2] = r0

                t0 += 1
                mem64[stack + frame.ei] = t0
            end

            // Allocate single demand-paged temp mmap:
            //   vals:   N * 8 B   (f64 SDF values)
            //   vids:   N * 4 B   (u32 cell dual vertex IDs)
            //   ecache: 3 * N * 64 B (per-edge Hermite cache: [ept(24B), enrm(24B), valid(8B), pad(8B)])
            stride_y = mem64[stack + frame.dims + 0]    // nx
            plane_s = mem64[stack + frame.dims + 8]     // ny
            plane_s *= stride_y                         // nx * ny
            t0 = mem64[stack + frame.dims + 16]         // nz
            t0 *= plane_s                               // N = nx * ny * nz

            a2 = t0
            a2 <<= 3                                    // vids_off = N * 8
            mem64[stack + frame.c0] = a2

            a3 = t0
            a3 <<= 2                                    // N * 4
            a3 += a2                                    // N * 12
            a3 += 63
            a3 &= -64                                   // ecache_off = align64(N * 12)
            mem64[stack + frame.c1] = a3

            a0 = t0
            a0 <<= 7                                    // N * 128
            t1 = t0
            t1 <<= 6                                    // N * 64
            a0 += t1                                    // N * 192 = 3 * N * 64
            a0 += a3                                    // total grid_sz
            mem64[stack + frame.grid_sz] = a0
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[stack + frame.vals_p] = r0
                t0 = mem64[stack + frame.c0]
                t0 += r0
                mem64[stack + frame.vids_p] = t0
                t0 = mem64[stack + frame.c1]
                t0 += r0
                mem64[stack + frame.ecache_p] = t0

                // 1. Sample SDF at every corner (ix, iy, iz)
                t0 = 0
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.dims + 16]
                while t0 <u t1 do
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 := r0
                    a1 = mem64[stack + frame.pitch]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.bmin + 16]
                    invoke fm.f64_add
                    addr_stack @t0, frame.pt
                    mem64[t0 + 16] = r0

                    t0 = 0
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.dims + 8]
                    while t0 <u t1 do
                        a0 = t0
                        invoke fm.i64_to_f64
                        a0 := r0
                        a1 = mem64[stack + frame.pitch]
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.bmin + 8]
                        invoke fm.f64_add
                        addr_stack @t0, frame.pt
                        mem64[t0 + 8] = r0

                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.dims + 0]
                        while t0 <u t1 do
                            a0 = t0
                            invoke fm.i64_to_f64
                            a0 := r0
                            a1 = mem64[stack + frame.pitch]
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.bmin + 0]
                            invoke fm.f64_add
                            addr_stack @t0, frame.pt
                            mem64[t0 + 0] = r0

                            a0 = mem64[stack + frame.is_mesh]
                            a1 = src
                            addr_stack @a2, frame.pt
                            invoke _dc_eval_sdf

                            idx = mem64[stack + frame.iz]
                            idx *= plane_s
                            t1 = mem64[stack + frame.iy]
                            t1 *= stride_y
                            idx += t1
                            t1 = mem64[stack + frame.ix]
                            idx += t1
                            idx <<= 3
                            t0 = mem64[stack + frame.vals_p]
                            mem64[t0 + idx] = r0

                            t0 = mem64[stack + frame.ix]
                            t0 += 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.dims + 0]
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.dims + 8]
                    end
                    t0 = mem64[stack + frame.iz]
                    t0 += 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.dims + 16]
                end

                // 2. For every sign-change cell: gather cached Hermite crossings on all 12 cell edges -> QEF 3x3 solve!
                t0 = 0
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.dims + 16]
                t1 -= 1
                while t0 <u t1 do
                    t0 = 0
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.dims + 8]
                    t1 -= 1
                    while t0 <u t1 do
                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.dims + 0]
                        t1 -= 1
                        while t0 <u t1 do
                            idx = mem64[stack + frame.iz]
                            idx *= plane_s
                            a0 = mem64[stack + frame.iy]
                            a0 *= stride_y
                            idx += a0
                            a0 = mem64[stack + frame.ix]
                            idx += a0
                            a1 = mem64[stack + frame.vals_p]

                            // Count negative corners among 8 cell corners
                            a2 = 0
                            a0 = idx
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += stride_y
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += stride_y
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += plane_s
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += plane_s
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += plane_s
                            a0 += stride_y
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += plane_s
                            a0 += stride_y
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0

                            if a2 >u 0 then
                                if a2 <u 8 then
                                    // Compute cell [cmin, cmax]
                                    a0 = mem64[stack + frame.ix]
                                    invoke fm.i64_to_f64
                                    a0 := r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmin + 0]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmin
                                    mem64[t0 + 0] = r0
                                    a0 := r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmax
                                    mem64[t0 + 0] = r0

                                    a0 = mem64[stack + frame.iy]
                                    invoke fm.i64_to_f64
                                    a0 := r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmin + 8]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmin
                                    mem64[t0 + 8] = r0
                                    a0 := r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmax
                                    mem64[t0 + 8] = r0

                                    a0 = mem64[stack + frame.iz]
                                    invoke fm.i64_to_f64
                                    a0 := r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmin + 16]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmin
                                    mem64[t0 + 16] = r0
                                    a0 := r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmax
                                    mem64[t0 + 16] = r0

                                    addr_stack @a0, frame.qef
                                    invoke qef_init

                                    // Sample all 12 cell edges with per-edge Hermite cache:
                                    //   ei = 0..3 (X edges, axis=0), 4..7 (Y edges, axis=1), 8..11 (Z edges, axis=2)
                                    t0 = 0
                                    mem64[stack + frame.ei] = t0
                                    while t0 <u 12 do
                                        // Decode base corner bitmask ea (0..7), axis (0..2), eidx, and step_axis
                                        if t0 <u 4 then
                                            a0 = t0
                                            a0 <<= 1                    // ea: dx=0, dy=t0&1, dz=(t0>>1)&1
                                            a1 = 0                      // axis = 0 (+X)
                                            a3 = 1                      // step_axis = 1
                                        elseif t0 <u 8 then
                                            a2 = t0
                                            a2 -= 4
                                            a0 = a2
                                            a0 &= 1
                                            a1 = a2
                                            a1 &= 2
                                            a1 <<= 1
                                            a0 |= a1                    // ea: dx=k&1, dy=0, dz=(k>>1)&1
                                            a1 = 1                      // axis = 1 (+Y)
                                            a3 = stride_y               // step_axis = nx
                                        else
                                            a0 = t0
                                            a0 -= 8                     // ea: dx=k&1, dy=(k>>1)&1, dz=0
                                            a1 = 2                      // axis = 2 (+Z)
                                            a3 = plane_s                // step_axis = nx*ny
                                        end
                                        mem64[stack + frame.ea] = a0
                                        mem64[stack + frame.axis] = a1

                                        // eidx = idx + (ea&1) + ((ea&2)?stride_y:0) + ((ea&4)?plane_s:0)
                                        a2 = idx
                                        t0 = a0
                                        t0 &= 1
                                        a2 += t0
                                        t0 = a0
                                        t0 &= 2
                                        if t0 ~= 0 then
                                            a2 += stride_y
                                        end
                                        t0 = a0
                                        t0 &= 4
                                        if t0 ~= 0 then
                                            a2 += plane_s
                                        end
                                        mem64[stack + frame.eidx] = a2

                                        // Load d_a = vals[eidx], d_b = vals[eidx + step_axis]
                                        t1 = mem64[stack + frame.vals_p]
                                        a0 = a2
                                        a0 <<= 3
                                        a0 = mem64[t1 + a0]
                                        mem64[stack + frame.c0] = a0    // d_a

                                        a2 += a3
                                        a2 <<= 3
                                        a2 = mem64[t1 + a2]
                                        mem64[stack + frame.c1] = a2    // d_b

                                        // Check sign flip on edge
                                        t0 = a0
                                        t0 >>= 63
                                        t1 = a2
                                        t1 >>= 63
                                        if t0 ~= t1 then
                                            // Look up edge cache entry: ecache_p + ((eidx * 3 + axis) << 6)
                                            a0 = mem64[stack + frame.eidx]
                                            t1 = a0
                                            a0 <<= 1
                                            a0 += t1
                                            t0 = mem64[stack + frame.axis]
                                            a0 += t0
                                            a0 <<= 6
                                            t1 = mem64[stack + frame.ecache_p]
                                            a0 += t1
                                            mem64[stack + frame.entry_p] = a0

                                            t0 = mem64[a0 + 48]         // valid?
                                            if t0 == 0 then
                                                // Cache miss: compute Hermite crossing point & normal ONCE for all 4 sharing cells!
                                                // t_e = clamp(d_a / (d_a - d_b), 0, 1)
                                                a0 = mem64[stack + frame.c0]
                                                a1 = mem64[stack + frame.c1]
                                                invoke fm.f64_sub
                                                a1 = r0
                                                a0 = mem64[stack + frame.c0]
                                                invoke fm.f64_div
                                                a0 := r0
                                                a1 = 0
                                                invoke fm.f64_max
                                                a0 := r0
                                                movi @a1, QEF_F64_ONE
                                                invoke fm.f64_min
                                                mem64[stack + frame.d0] = r0

                                                // Store corner_a coords into entry[0..16]
                                                t0 = mem64[stack + frame.ea]
                                                addr_stack @a0, frame.cmin
                                                addr_stack @a1, frame.cmax
                                                a2 = mem64[stack + frame.entry_p]
                                                t1 = t0
                                                t1 &= 1
                                                if t1 ~= 0 then
                                                    t1 = mem64[a1 + 0]
                                                else
                                                    t1 = mem64[a0 + 0]
                                                end
                                                mem64[a2 + 0] = t1
                                                t1 = t0
                                                t1 &= 2
                                                if t1 ~= 0 then
                                                    t1 = mem64[a1 + 8]
                                                else
                                                    t1 = mem64[a0 + 8]
                                                end
                                                mem64[a2 + 8] = t1
                                                t1 = t0
                                                t1 &= 4
                                                if t1 ~= 0 then
                                                    t1 = mem64[a1 + 16]
                                                else
                                                    t1 = mem64[a0 + 16]
                                                end
                                                mem64[a2 + 16] = t1

                                                // Add t_e * pitch along edge axis
                                                a0 = mem64[stack + frame.d0]
                                                a1 = mem64[stack + frame.pitch]
                                                invoke fm.f64_mul
                                                t0 = mem64[stack + frame.axis]
                                                t0 <<= 3                // 0, 8, or 16
                                                a2 = mem64[stack + frame.entry_p]
                                                a1 = r0
                                                a0 = mem64[a2 + t0]
                                                invoke fm.f64_add
                                                t0 = mem64[stack + frame.axis]
                                                t0 <<= 3
                                                a2 = mem64[stack + frame.entry_p]
                                                mem64[a2 + t0] = r0

                                                // Evaluate SDF at ept and 3 forward-diff points with h = pitch * 0.25
                                                a0 = mem64[stack + frame.is_mesh]
                                                a1 = src
                                                a2 = mem64[stack + frame.entry_p]
                                                invoke _dc_eval_sdf
                                                mem64[stack + frame.d0] = r0

                                                // Copy ept into frame.pt for perturbation
                                                a2 = mem64[stack + frame.entry_p]
                                                addr_stack @t0, frame.pt
                                                t1 = mem64[a2 + 0]
                                                mem64[t0 + 0] = t1
                                                t1 = mem64[a2 + 8]
                                                mem64[t0 + 8] = t1
                                                t1 = mem64[a2 + 16]
                                                mem64[t0 + 16] = t1

                                                // +X gradient component
                                                a0 = mem64[a2 + 0]
                                                a1 = mem64[stack + frame.grad_h]
                                                invoke fm.f64_add
                                                addr_stack @t0, frame.pt
                                                mem64[t0 + 0] = r0
                                                a0 = mem64[stack + frame.is_mesh]
                                                a1 = src
                                                addr_stack @a2, frame.pt
                                                invoke _dc_eval_sdf
                                                a0 := r0
                                                a1 = mem64[stack + frame.d0]
                                                invoke fm.f64_sub
                                                a2 = mem64[stack + frame.entry_p]
                                                mem64[a2 + 24] = r0
                                                t1 = mem64[a2 + 0]
                                                addr_stack @t0, frame.pt
                                                mem64[t0 + 0] = t1

                                                // +Y gradient component
                                                a0 = mem64[a2 + 8]
                                                a1 = mem64[stack + frame.grad_h]
                                                invoke fm.f64_add
                                                addr_stack @t0, frame.pt
                                                mem64[t0 + 8] = r0
                                                a0 = mem64[stack + frame.is_mesh]
                                                a1 = src
                                                addr_stack @a2, frame.pt
                                                invoke _dc_eval_sdf
                                                a0 := r0
                                                a1 = mem64[stack + frame.d0]
                                                invoke fm.f64_sub
                                                a2 = mem64[stack + frame.entry_p]
                                                mem64[a2 + 32] = r0
                                                t1 = mem64[a2 + 8]
                                                addr_stack @t0, frame.pt
                                                mem64[t0 + 8] = t1

                                                // +Z gradient component
                                                a0 = mem64[a2 + 16]
                                                a1 = mem64[stack + frame.grad_h]
                                                invoke fm.f64_add
                                                addr_stack @t0, frame.pt
                                                mem64[t0 + 16] = r0
                                                a0 = mem64[stack + frame.is_mesh]
                                                a1 = src
                                                addr_stack @a2, frame.pt
                                                invoke _dc_eval_sdf
                                                a0 := r0
                                                a1 = mem64[stack + frame.d0]
                                                invoke fm.f64_sub
                                                a2 = mem64[stack + frame.entry_p]
                                                mem64[a2 + 40] = r0

                                                // Normalize enrm in place at entry[24..40]
                                                a0 = a2
                                                a0 += 24
                                                a1 = a0
                                                invoke fm.vec3_norm

                                                a2 = mem64[stack + frame.entry_p]
                                                t0 = 1
                                                mem64[a2 + 48] = t0     // mark cached!
                                            end

                                            // Add cached Hermite plane (entry+0, entry+24) to cell QEF!
                                            addr_stack @a0, frame.qef
                                            a1 = mem64[stack + frame.entry_p]
                                            a2 = a1
                                            a2 += 24
                                            invoke qef_add_plane
                                        end

                                        t0 = mem64[stack + frame.ei]
                                        t0 += 1
                                        mem64[stack + frame.ei] = t0
                                    end

                                    // Solve 3x3 QEF -> emit sharp-feature dual vertex!
                                    addr_stack @a0, frame.qef
                                    addr_stack @a1, frame.cmin
                                    addr_stack @a2, frame.cmax
                                    addr_stack @a3, frame.vpos
                                    invoke qef_solve

                                    addr_stack @t0, frame.vpos
                                    a0 = mesh
                                    a1 = mem64[t0 + 0]
                                    a2 = mem64[t0 + 8]
                                    a3 = mem64[t0 + 16]
                                    invoke em.mesh_add_vert
                                    t0 = idx
                                    t0 <<= 2
                                    t1 = mem64[stack + frame.vids_p]
                                    mem32[t1 + t0] = r0:32
                                end
                            end

                            t0 = mem64[stack + frame.ix]
                            t0 += 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.dims + 0]
                            t1 -= 1
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.dims + 8]
                        t1 -= 1
                    end
                    t0 = mem64[stack + frame.iz]
                    t0 += 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.dims + 16]
                    t1 -= 1
                end

                // 3. Emit oriented dual quads via shared contract-proven helper!
                a0 = mem64[stack + frame.vals_p]
                a1 = mem64[stack + frame.vids_p]
                addr_stack @a2, frame.dims
                a3 = mesh
                a4 = mem64[stack + frame.mat_id]
                invoke sdf.sdf_emit_dual_quads

                a0 = mem64[stack + frame.vals_p]
                a1 = mem64[stack + frame.grid_sz]
                invoke linux.munmap
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- 3. Analytic SDF -> Sharp-Feature QEF Dual Contouring ----
align 4
to_mesh_qef:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(bounds: u64[6]), align 16
            let df @ abi.s0, mesh @ abi.s1, pitch @ abi.s2, mat_id @ abi.s3
            df = a0
            mesh = a1
            pitch = a2
            mat_id = a3

            // Convert f32 bbox_min/bbox_max to f64 bounds[6]
            a0 = mem32[df + tv.DistanceField.bbox_min + 0]
            invoke fm.f32_to_f64_bits
            addr_stack @t0, frame.bounds
            mem64[t0 + 0] = r0
            a0 = mem32[df + tv.DistanceField.bbox_min + 4]
            invoke fm.f32_to_f64_bits
            addr_stack @t0, frame.bounds
            mem64[t0 + 8] = r0
            a0 = mem32[df + tv.DistanceField.bbox_min + 8]
            invoke fm.f32_to_f64_bits
            addr_stack @t0, frame.bounds
            mem64[t0 + 16] = r0

            a0 = mem32[df + tv.DistanceField.bbox_max + 0]
            invoke fm.f32_to_f64_bits
            addr_stack @t0, frame.bounds
            mem64[t0 + 24] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 4]
            invoke fm.f32_to_f64_bits
            addr_stack @t0, frame.bounds
            mem64[t0 + 32] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 8]
            invoke fm.f32_to_f64_bits
            addr_stack @t0, frame.bounds
            mem64[t0 + 40] = r0

            a0 = 0                                      // is_mesh = 0 (DistanceField)
            a1 = df
            a2 = mesh
            addr_stack @a3, frame.bounds
            a4 = pitch
            a5 = mat_id
            invoke _dc_qef_contour
        end
        ret
    end

// ---- 4. Mesh-SDF -> QEF Voxel Remesher (EditMesh -> Authoritative Mesh-SDF -> 3x3 QEF Dual Contouring -> WT=1!) ----
align 4
remesh_voxel_qef:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], bounds: u64[6]), align 16
            let src @ abi.s0, dst @ abi.s1, pitch @ abi.s2, mat_id @ abi.s3
            src = a0
            dst = a1
            pitch = a2
            mat_id = a3

            a0 = src
            addr_stack @a1, frame.inv
            invoke em.mesh_compute_invariants

            addr_stack @t0, frame.inv
            addr_stack @a0, frame.bounds
            t1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
            mem64[a0 + 0] = t1
            t1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
            mem64[a0 + 8] = t1
            t1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
            mem64[a0 + 16] = t1
            t1 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
            mem64[a0 + 24] = t1
            t1 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
            mem64[a0 + 32] = t1
            t1 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
            mem64[a0 + 40] = t1

            a0 = 1                                      // is_mesh = 1 (EditMesh)
            a1 = src
            a2 = dst
            addr_stack @a3, frame.bounds
            a4 = pitch
            a5 = mat_id
            invoke _dc_qef_contour
        end
        ret
    end

end

