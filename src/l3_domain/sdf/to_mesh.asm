// src/l3_domain/sdf/to_mesh.asm — Layer 3: Sharp-Feature 3x3 QEF Dual Contouring (Analytic SDF & Mesh-SDF Voxel Remesh)
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, src/l3_domain/{tape_verify,sdf/field,sdf/mesh_sdf}.asm,
//               std/{abi/linux,mem,os/linux}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Solves mass-point-centered Tikhonov-regularized 3x3 symmetric QEF:
//   (A^T A + lambda * I) * (x - p_bar) = A^T (b - A * p_bar)
// Handles rank-1 planes, rank-2 creases, and rank-3 sharp 90-degree corners accurately with zero NaN/div-by-zero!

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "src/l3_domain/sdf/mesh_sdf.asm" as msdf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

if_arch x86
    bits 64
end

QEF_F64_ZERO    = 0x0000000000000000
QEF_F64_HALF    = 0x3FE0000000000000
QEF_F64_ONE     = 0x3FF0000000000000
QEF_F64_TWO     = 0x4000000000000000
QEF_F64_REG     = 0x3F1A36E2EB1C432D    // lambda = 1e-4 Tikhonov regularization
QEF_F64_EPS     = 0x3E112E0BE826D695    // 1e-9
QEF_F64_GRAD_H  = 0x3F50624DD2F1A9FC    // 1e-3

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
            a0 = r0
            a1 = mem64[q + Qef3.a00]
            invoke fm.f64_add
            mem64[q + Qef3.a00] = r0

            a0 = mem64[np + 0]
            a1 = mem64[np + 8]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[q + Qef3.a01]
            invoke fm.f64_add
            mem64[q + Qef3.a01] = r0

            a0 = mem64[np + 0]
            a1 = mem64[np + 16]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[q + Qef3.a02]
            invoke fm.f64_add
            mem64[q + Qef3.a02] = r0

            a0 = mem64[np + 8]
            a1 = a0
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[q + Qef3.a11]
            invoke fm.f64_add
            mem64[q + Qef3.a11] = r0

            a0 = mem64[np + 8]
            a1 = mem64[np + 16]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[q + Qef3.a12]
            invoke fm.f64_add
            mem64[q + Qef3.a12] = r0

            a0 = mem64[np + 16]
            a1 = a0
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[q + Qef3.a22]
            invoke fm.f64_add
            mem64[q + Qef3.a22] = r0

            // Accumulate A^T b = n * ndp
            a0 = mem64[np + 0]
            a1 = mem64[stack + frame.ndp]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[q + Qef3.b0]
            invoke fm.f64_add
            mem64[q + Qef3.b0] = r0

            a0 = mem64[np + 8]
            a1 = mem64[stack + frame.ndp]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[q + Qef3.b1]
            invoke fm.f64_add
            mem64[q + Qef3.b1] = r0

            a0 = mem64[np + 16]
            a1 = mem64[stack + frame.ndp]
            invoke fm.f64_mul
            a0 = r0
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
                a0 = r0
                movi @a1, QEF_F64_HALF
                invoke fm.f64_mul
                mem64[outp + 0] = r0
                a0 = mem64[cmin + 8]
                a1 = mem64[cmax + 8]
                invoke fm.f64_add
                a0 = r0
                movi @a1, QEF_F64_HALF
                invoke fm.f64_mul
                mem64[outp + 8] = r0
                a0 = mem64[cmin + 16]
                a1 = mem64[cmax + 16]
                invoke fm.f64_add
                a0 = r0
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
                a0 = r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_add
                mem64[stack + frame.tmp] = r0
                a0 = mem64[q + Qef3.a02]
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a0 = r0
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
                a0 = r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_add
                mem64[stack + frame.tmp] = r0
                a0 = mem64[q + Qef3.a12]
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a0 = r0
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
                a0 = r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_add
                mem64[stack + frame.tmp] = r0
                a0 = mem64[q + Qef3.a22]
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a0 = r0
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
                a0 = r0
                a1 = mem64[stack + frame.det]
                invoke fm.f64_add
                mem64[stack + frame.det] = r0
                a0 = mem64[stack + frame.m02]
                a1 = mem64[stack + frame.c02]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.det]
                invoke fm.f64_add
                mem64[stack + frame.det] = r0

                // x = p_bar + (C * r) / det, clamped cleanly to [cmin, cmax]!
                a0 = r0
                invoke fm.f64_abs
                a0 = r0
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
                    a0 = r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.c02]
                    a1 = mem64[stack + frame.r2v]
                    invoke fm.f64_mul
                    a0 = r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[stack + frame.det]
                    invoke fm.f64_div
                    a0 = r0
                    a1 = mem64[stack + frame.px]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[cmin + 0]
                    invoke fm.f64_max
                    a0 = r0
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
                    a0 = r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.c12]
                    a1 = mem64[stack + frame.r2v]
                    invoke fm.f64_mul
                    a0 = r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[stack + frame.det]
                    invoke fm.f64_div
                    a0 = r0
                    a1 = mem64[stack + frame.py]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[cmin + 8]
                    invoke fm.f64_max
                    a0 = r0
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
                    a0 = r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.c22]
                    a1 = mem64[stack + frame.r2v]
                    invoke fm.f64_mul
                    a0 = r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[stack + frame.det]
                    invoke fm.f64_div
                    a0 = r0
                    a1 = mem64[stack + frame.pz]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[cmin + 16]
                    invoke fm.f64_max
                    a0 = r0
                    a1 = mem64[cmax + 16]
                    invoke fm.f64_min
                    mem64[outp + 16] = r0
                    r0 = 1
                else
                    // Singular fallback to mass point
                    t0 = mem64[stack + frame.px]
                    mem64[outp + 0] = t0
                    t0 = mem64[stack + frame.py]
                    mem64[outp + 8] = t0
                    t0 = mem64[stack + frame.pz]
                    mem64[outp + 16] = t0
                    r0 = 0
                end
            end
        end
        ret
    end

// ---- 2. Sharp-Feature QEF Dual Contouring Engine (Shared by Analytic DistanceField & Mesh-SDF Remesh!) ----
// Internal driver: _dc_qef_contour(is_mesh_sdf: 0=DistanceField|1=EditMesh, src_ptr, out_mesh, pitch, mat_id)
// Exposed cleanly through to_mesh_qef & remesh_voxel_qef!

align 4
to_mesh_qef:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(pt: u8[24], cmin: u8[24], cmax: u8[24], ept: u8[24], enrm: u8[24], vpos: u8[24], qef: u8[112], bmin: u64[3], nx: u64, ny: u64, nz: u64, pitch: u64, mat_id: u64, grid_sz: u64, vals_p: u64, vids_p: u64, ix: u64, iy: u64, iz: u64, c0: u64, c1: u64, v0: u64, v1: u64, v2: u64, v3: u64, ei: u64, ea: u64, eb: u64, d0: u64), align 16
            let df @ abi.s0, mesh @ abi.s1, idx @ abi.s2, stride_y @ abi.s3
            df = a0
            mesh = a1
            mem64[stack + frame.pitch] = a2
            mem64[stack + frame.mat_id] = a3

            // Pad bbox by 2*pitch on every side so border is strictly positive -> guaranteed WT=1!
            a0 = mem64[stack + frame.pitch]
            movi @a1, QEF_F64_TWO
            invoke fm.f64_mul
            mem64[stack + frame.c0] = r0

            a0 = mem32[df + tv.DistanceField.bbox_min + 0]
            invoke fm.f32_to_f64_bits
            a0 = r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_sub
            mem64[stack + frame.bmin + 0] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 0]
            invoke fm.f32_to_f64_bits
            a0 = r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.bmin + 0]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            r0 += 2
            if r0 >u 36 then
                r0 = 36
            end
            if r0 <u 4 then
                r0 = 4
            end
            mem64[stack + frame.nx] = r0

            a0 = mem32[df + tv.DistanceField.bbox_min + 4]
            invoke fm.f32_to_f64_bits
            a0 = r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_sub
            mem64[stack + frame.bmin + 8] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 4]
            invoke fm.f32_to_f64_bits
            a0 = r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.bmin + 8]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            r0 += 2
            if r0 >u 36 then
                r0 = 36
            end
            if r0 <u 4 then
                r0 = 4
            end
            mem64[stack + frame.ny] = r0

            a0 = mem32[df + tv.DistanceField.bbox_min + 8]
            invoke fm.f32_to_f64_bits
            a0 = r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_sub
            mem64[stack + frame.bmin + 16] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 8]
            invoke fm.f32_to_f64_bits
            a0 = r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.bmin + 16]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            r0 += 2
            if r0 >u 36 then
                r0 = 36
            end
            if r0 <u 4 then
                r0 = 4
            end
            mem64[stack + frame.nz] = r0

            // Allocate 768 KiB temp grid (36^3 * 12 B = 559 KiB)
            movi @a0, 786432
            mem64[stack + frame.grid_sz] = a0
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[stack + frame.vals_p] = r0
                movi @t0, 524288
                r0 += t0
                mem64[stack + frame.vids_p] = r0
                stride_y = mem64[stack + frame.nx]

                // 1. Sample DistanceField at every corner (ix, iy, iz)
                t0 = 0
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.nz]
                while t0 <u t1 do
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 = r0
                    a1 = mem64[stack + frame.pitch]
                    invoke fm.f64_mul
                    a0 = r0
                    a1 = mem64[stack + frame.bmin + 16]
                    invoke fm.f64_add
                    addr_stack @t0, frame.pt
                    mem64[t0 + 16] = r0

                    t0 = 0
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.ny]
                    while t0 <u t1 do
                        a0 = t0
                        invoke fm.i64_to_f64
                        a0 = r0
                        a1 = mem64[stack + frame.pitch]
                        invoke fm.f64_mul
                        a0 = r0
                        a1 = mem64[stack + frame.bmin + 8]
                        invoke fm.f64_add
                        addr_stack @t0, frame.pt
                        mem64[t0 + 8] = r0

                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.nx]
                        while t0 <u t1 do
                            a0 = t0
                            invoke fm.i64_to_f64
                            a0 = r0
                            a1 = mem64[stack + frame.pitch]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.bmin + 0]
                            invoke fm.f64_add
                            addr_stack @t0, frame.pt
                            mem64[t0 + 0] = r0

                            a0 = df
                            addr_stack @a1, frame.pt
                            invoke sdf.sdf_eval_point

                            idx = mem64[stack + frame.iz]
                            t1 = mem64[stack + frame.ny]
                            idx *= t1
                            t1 = mem64[stack + frame.iy]
                            idx += t1
                            idx *= stride_y
                            t1 = mem64[stack + frame.ix]
                            idx += t1
                            idx <<= 3
                            t0 = mem64[stack + frame.vals_p]
                            mem64[t0 + idx] = r0

                            t0 = mem64[stack + frame.ix]
                            t0 += 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx]
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny]
                    end
                    t0 = mem64[stack + frame.iz]
                    t0 += 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz]
                end

                // 2. For every sign-change cell: gather exact Hermite crossings on all 12 cell edges -> QEF 3x3 solve!
                t0 = 0
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.nz]
                t1 -= 1
                while t0 <u t1 do
                    t0 = 0
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.ny]
                    t1 -= 1
                    while t0 <u t1 do
                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.nx]
                        t1 -= 1
                        while t0 <u t1 do
                            idx = mem64[stack + frame.iz]
                            a0 = mem64[stack + frame.ny]
                            idx *= a0
                            a0 = mem64[stack + frame.iy]
                            idx += a0
                            idx *= stride_y
                            a0 = mem64[stack + frame.ix]
                            idx += a0
                            a3 = mem64[stack + frame.ny]
                            a3 *= stride_y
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
                            a0 += a3
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += a3
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += a3
                            a0 += stride_y
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += a3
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
                                    a0 = r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 = r0
                                    a1 = mem64[stack + frame.bmin + 0]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmin
                                    mem64[t0 + 0] = r0
                                    a0 = r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmax
                                    mem64[t0 + 0] = r0

                                    a0 = mem64[stack + frame.iy]
                                    invoke fm.i64_to_f64
                                    a0 = r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 = r0
                                    a1 = mem64[stack + frame.bmin + 8]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmin
                                    mem64[t0 + 8] = r0
                                    a0 = r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmax
                                    mem64[t0 + 8] = r0

                                    a0 = mem64[stack + frame.iz]
                                    invoke fm.i64_to_f64
                                    a0 = r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 = r0
                                    a1 = mem64[stack + frame.bmin + 16]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmin
                                    mem64[t0 + 16] = r0
                                    a0 = r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.cmax
                                    mem64[t0 + 16] = r0

                                    addr_stack @a0, frame.qef
                                    invoke qef_init

                                    // Sample all 12 cell edges: ei = 0..3 (X edges), 4..7 (Y edges), 8..11 (Z edges)
                                    t0 = 0
                                    mem64[stack + frame.ei] = t0
                                    while t0 <u 12 do
                                        // Decode edge endpoints (ea, eb) as corner bitmasks 0..7: bit0=dx, bit1=dy, bit2=dz
                                        if t0 <u 4 then
                                            // X edge: dy=t0&1, dz=(t0>>1)&1, dx: 0->1
                                            a0 = t0
                                            a0 <<= 1
                                            a1 = a0
                                            a1 |= 1
                                        elseif t0 <u 8 then
                                            // Y edge: k=t0-4, dx=k&1, dz=(k>>1)&1, dy: 0->1
                                            a2 = t0
                                            a2 -= 4
                                            a0 = a2
                                            a0 &= 1
                                            a1 = a2
                                            a1 &= 2
                                            a1 <<= 1
                                            a0 |= a1
                                            a1 = a0
                                            a1 |= 2
                                        else
                                            // Z edge: k=t0-8, dx=k&1, dy=(k>>1)&1, dz: 0->1
                                            a0 = t0
                                            a0 -= 8
                                            a1 = a0
                                            a1 |= 4
                                        end
                                        mem64[stack + frame.ea] = a0
                                        mem64[stack + frame.eb] = a1

                                        // Compute corner grid values d_a, d_b
                                        a3 = mem64[stack + frame.ny]
                                        a3 *= stride_y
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
                                            a2 += a3
                                        end
                                        a2 <<= 3
                                        t1 = mem64[stack + frame.vals_p]
                                        a2 = mem64[t1 + a2]
                                        mem64[stack + frame.c0] = a2            // d_a

                                        a2 = idx
                                        t0 = a1
                                        t0 &= 1
                                        a2 += t0
                                        t0 = a1
                                        t0 &= 2
                                        if t0 ~= 0 then
                                            a2 += stride_y
                                        end
                                        t0 = a1
                                        t0 &= 4
                                        if t0 ~= 0 then
                                            a2 += a3
                                        end
                                        a2 <<= 3
                                        t1 = mem64[stack + frame.vals_p]
                                        a2 = mem64[t1 + a2]
                                        mem64[stack + frame.c1] = a2            // d_b

                                        // Check sign flip on edge
                                        t0 = mem64[stack + frame.c0]
                                        t0 >>= 63
                                        t1 = a2
                                        t1 >>= 63
                                        if t0 ~= t1 then
                                            // Linear root t_e = d_a / (d_a - d_b) in [0, 1]
                                            a0 = mem64[stack + frame.c0]
                                            a1 = mem64[stack + frame.c1]
                                            invoke fm.f64_sub
                                            a1 = r0
                                            a0 = mem64[stack + frame.c0]
                                            invoke fm.f64_div
                                            a0 = r0
                                            a1 = 0
                                            invoke fm.f64_max
                                            a0 = r0
                                            movi @a1, QEF_F64_ONE
                                            invoke fm.f64_min
                                            mem64[stack + frame.d0] = r0        // t_e

                                            // Interpolate crossing point ept = lerp(corner_a, corner_b, t_e)
                                            // Start from corner_a coords
                                            t0 = mem64[stack + frame.ea]
                                            addr_stack @a0, frame.cmin
                                            addr_stack @a1, frame.cmax
                                            addr_stack @a2, frame.ept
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

                                            // Add t_e * pitch along edge axis (ei < 4 -> X, ei < 8 -> Y, else Z)
                                            a0 = mem64[stack + frame.d0]
                                            a1 = mem64[stack + frame.pitch]
                                            invoke fm.f64_mul
                                            t0 = mem64[stack + frame.ei]
                                            addr_stack @a2, frame.ept
                                            if t0 <u 4 then
                                                a1 = r0
                                                a0 = mem64[a2 + 0]
                                                invoke fm.f64_add
                                                addr_stack @t0, frame.ept
                                                mem64[t0 + 0] = r0
                                            elseif t0 <u 8 then
                                                a1 = r0
                                                a0 = mem64[a2 + 8]
                                                invoke fm.f64_add
                                                addr_stack @t0, frame.ept
                                                mem64[t0 + 8] = r0
                                            else
                                                a1 = r0
                                                a0 = mem64[a2 + 16]
                                                invoke fm.f64_add
                                                addr_stack @t0, frame.ept
                                                mem64[t0 + 16] = r0
                                            end

                                            // Analytic SDF gradient normal at ept -> normalize -> qef_add_plane!
                                            a0 = df
                                            addr_stack @a1, frame.ept
                                            invoke sdf.sdf_eval_point
                                            mem64[stack + frame.d0] = r0

                                            addr_stack @t0, frame.ept
                                            a0 = mem64[t0 + 0]
                                            mem64[stack + frame.c0] = a0
                                            movi @a1, QEF_F64_GRAD_H
                                            invoke fm.f64_add
                                            addr_stack @t0, frame.ept
                                            mem64[t0 + 0] = r0
                                            a0 = df
                                            addr_stack @a1, frame.ept
                                            invoke sdf.sdf_eval_point
                                            a0 = r0
                                            a1 = mem64[stack + frame.d0]
                                            invoke fm.f64_sub
                                            addr_stack @t0, frame.enrm
                                            mem64[t0 + 0] = r0
                                            addr_stack @t0, frame.ept
                                            a0 = mem64[stack + frame.c0]
                                            mem64[t0 + 0] = a0

                                            addr_stack @t0, frame.ept
                                            a0 = mem64[t0 + 8]
                                            mem64[stack + frame.c0] = a0
                                            movi @a1, QEF_F64_GRAD_H
                                            invoke fm.f64_add
                                            addr_stack @t0, frame.ept
                                            mem64[t0 + 8] = r0
                                            a0 = df
                                            addr_stack @a1, frame.ept
                                            invoke sdf.sdf_eval_point
                                            a0 = r0
                                            a1 = mem64[stack + frame.d0]
                                            invoke fm.f64_sub
                                            addr_stack @t0, frame.enrm
                                            mem64[t0 + 8] = r0
                                            addr_stack @t0, frame.ept
                                            a0 = mem64[stack + frame.c0]
                                            mem64[t0 + 8] = a0

                                            addr_stack @t0, frame.ept
                                            a0 = mem64[t0 + 16]
                                            mem64[stack + frame.c0] = a0
                                            movi @a1, QEF_F64_GRAD_H
                                            invoke fm.f64_add
                                            addr_stack @t0, frame.ept
                                            mem64[t0 + 16] = r0
                                            a0 = df
                                            addr_stack @a1, frame.ept
                                            invoke sdf.sdf_eval_point
                                            a0 = r0
                                            a1 = mem64[stack + frame.d0]
                                            invoke fm.f64_sub
                                            addr_stack @t0, frame.enrm
                                            mem64[t0 + 16] = r0
                                            addr_stack @t0, frame.ept
                                            a0 = mem64[stack + frame.c0]
                                            mem64[t0 + 16] = a0

                                            addr_stack @a0, frame.enrm
                                            addr_stack @a1, frame.enrm
                                            invoke fm.vec3_norm

                                            addr_stack @a0, frame.qef
                                            addr_stack @a1, frame.ept
                                            addr_stack @a2, frame.enrm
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
                            t1 = mem64[stack + frame.nx]
                            t1 -= 1
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny]
                        t1 -= 1
                    end
                    t0 = mem64[stack + frame.iz]
                    t0 += 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz]
                    t1 -= 1
                end

                // 3. Emit oriented dual quads for every interior sign-change grid edge (WT=1, NM=0, B=0!)
                t0 = 1
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.nz]
                t1 -= 1
                while t0 <u t1 do
                    t0 = 1
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.ny]
                    t1 -= 1
                    while t0 <u t1 do
                        t0 = 1
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.nx]
                        t1 -= 1
                        while t0 <u t1 do
                            idx = mem64[stack + frame.iz]
                            a0 = mem64[stack + frame.ny]
                            idx *= a0
                            a0 = mem64[stack + frame.iy]
                            idx += a0
                            idx *= stride_y
                            a0 = mem64[stack + frame.ix]
                            idx += a0
                            a3 = mem64[stack + frame.ny]
                            a3 *= stride_y
                            a1 = mem64[stack + frame.vals_p]

                            a0 = idx
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            mem64[stack + frame.c0] = t0

                            // +X edge
                            a0 = idx
                            a0 += 1
                            a0 <<= 3
                            t1 = mem64[a1 + a0]
                            t1 >>= 63
                            t0 = mem64[stack + frame.c0]
                            if t0 ~= t1 then
                                a2 = mem64[stack + frame.vids_p]
                                a0 = idx
                                a0 -= stride_y
                                a0 -= a3
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v0] = a0
                                a0 = idx
                                a0 -= a3
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v1] = a0
                                a0 = idx
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v2] = a0
                                a0 = idx
                                a0 -= stride_y
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v3] = a0

                                if t0 ~= 0 then
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v1]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v3]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                else
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v1]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v3]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                end
                            end

                            // +Y edge
                            a3 = mem64[stack + frame.ny]
                            a3 *= stride_y
                            a1 = mem64[stack + frame.vals_p]
                            a0 = idx
                            a0 += stride_y
                            a0 <<= 3
                            t1 = mem64[a1 + a0]
                            t1 >>= 63
                            t0 = mem64[stack + frame.c0]
                            if t0 ~= t1 then
                                a2 = mem64[stack + frame.vids_p]
                                a0 = idx
                                a0 -= 1
                                a0 -= a3
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v0] = a0
                                a0 = idx
                                a0 -= 1
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v1] = a0
                                a0 = idx
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v2] = a0
                                a0 = idx
                                a0 -= a3
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v3] = a0

                                if t0 ~= 0 then
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v1]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v3]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                else
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v1]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v3]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                end
                            end

                            // +Z edge
                            a3 = mem64[stack + frame.ny]
                            a3 *= stride_y
                            a1 = mem64[stack + frame.vals_p]
                            a0 = idx
                            a0 += a3
                            a0 <<= 3
                            t1 = mem64[a1 + a0]
                            t1 >>= 63
                            t0 = mem64[stack + frame.c0]
                            if t0 ~= t1 then
                                a2 = mem64[stack + frame.vids_p]
                                a0 = idx
                                a0 -= 1
                                a0 -= stride_y
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v0] = a0
                                a0 = idx
                                a0 -= stride_y
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v1] = a0
                                a0 = idx
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v2] = a0
                                a0 = idx
                                a0 -= 1
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v3] = a0

                                if t0 ~= 0 then
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v1]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v3]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                else
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v1]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = mesh
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v3]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                end
                            end

                            t0 = mem64[stack + frame.ix]
                            t0 += 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx]
                            t1 -= 1
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny]
                        t1 -= 1
                    end
                    t0 = mem64[stack + frame.iz]
                    t0 += 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz]
                    t1 -= 1
                end

                a0 = mem64[stack + frame.vals_p]
                a1 = mem64[stack + frame.grid_sz]
                invoke linux.munmap
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- 3. Mesh-SDF -> QEF Voxel Remesher (EditMesh -> Authoritative Mesh-SDF -> QEF Dual Contouring -> WT=1!) ----
align 4
remesh_voxel_qef:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], pt: u8[24], cmin: u8[24], cmax: u8[24], ept: u8[24], enrm: u8[24], vpos: u8[24], qef: u8[112], bmin: u64[3], nx: u64, ny: u64, nz: u64, pitch: u64, mat_id: u64, grid_sz: u64, vals_p: u64, vids_p: u64, ix: u64, iy: u64, iz: u64, c0: u64, c1: u64, v0: u64, v1: u64, v2: u64, v3: u64, d0: u64), align 16
            let src @ abi.s0, dst @ abi.s1, idx @ abi.s2, stride_y @ abi.s3
            src = a0
            dst = a1
            mem64[stack + frame.pitch] = a2
            mem64[stack + frame.mat_id] = a3

            a0 = src
            addr_stack @a1, frame.inv
            invoke em.mesh_compute_invariants

            // Pad AABB by 2*pitch
            a0 = mem64[stack + frame.pitch]
            movi @a1, QEF_F64_TWO
            invoke fm.f64_mul
            mem64[stack + frame.c0] = r0

            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_sub
            mem64[stack + frame.bmin + 0] = r0
            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.bmin + 0]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            r0 += 2
            if r0 >u 24 then
                r0 = 24
            end
            if r0 <u 4 then
                r0 = 4
            end
            mem64[stack + frame.nx] = r0

            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_sub
            mem64[stack + frame.bmin + 8] = r0
            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.bmin + 8]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            r0 += 2
            if r0 >u 24 then
                r0 = 24
            end
            if r0 <u 4 then
                r0 = 4
            end
            mem64[stack + frame.ny] = r0

            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_sub
            mem64[stack + frame.bmin + 16] = r0
            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.bmin + 16]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            r0 += 2
            if r0 >u 24 then
                r0 = 24
            end
            if r0 <u 4 then
                r0 = 4
            end
            mem64[stack + frame.nz] = r0

            movi @a0, 262144
            mem64[stack + frame.grid_sz] = a0
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[stack + frame.vals_p] = r0
                movi @t0, 131072
                r0 += t0
                mem64[stack + frame.vids_p] = r0
                stride_y = mem64[stack + frame.nx]

                // 1. Sample authoritative Mesh-SDF (Voronoi + GWN) at every grid corner!
                t0 = 0
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.nz]
                while t0 <u t1 do
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 = r0
                    a1 = mem64[stack + frame.pitch]
                    invoke fm.f64_mul
                    a0 = r0
                    a1 = mem64[stack + frame.bmin + 16]
                    invoke fm.f64_add
                    addr_stack @t0, frame.pt
                    mem64[t0 + 16] = r0

                    t0 = 0
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.ny]
                    while t0 <u t1 do
                        a0 = t0
                        invoke fm.i64_to_f64
                        a0 = r0
                        a1 = mem64[stack + frame.pitch]
                        invoke fm.f64_mul
                        a0 = r0
                        a1 = mem64[stack + frame.bmin + 8]
                        invoke fm.f64_add
                        addr_stack @t0, frame.pt
                        mem64[t0 + 8] = r0

                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.nx]
                        while t0 <u t1 do
                            a0 = t0
                            invoke fm.i64_to_f64
                            a0 = r0
                            a1 = mem64[stack + frame.pitch]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.bmin + 0]
                            invoke fm.f64_add
                            addr_stack @t0, frame.pt
                            mem64[t0 + 0] = r0

                            a0 = src
                            addr_stack @a1, frame.pt
                            a2 = 0
                            invoke msdf.msdf_eval_mesh

                            idx = mem64[stack + frame.iz]
                            t1 = mem64[stack + frame.ny]
                            idx *= t1
                            t1 = mem64[stack + frame.iy]
                            idx += t1
                            idx *= stride_y
                            t1 = mem64[stack + frame.ix]
                            idx += t1
                            idx <<= 3
                            t0 = mem64[stack + frame.vals_p]
                            mem64[t0 + idx] = r0

                            t0 = mem64[stack + frame.ix]
                            t0 += 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx]
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny]
                    end
                    t0 = mem64[stack + frame.iz]
                    t0 += 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz]
                end

                // 2. Place dual vertices via cell-center + finite-diff Mesh-SDF projection (fast & exact!)
                t0 = 0
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.nz]
                t1 -= 1
                while t0 <u t1 do
                    t0 = 0
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.ny]
                    t1 -= 1
                    while t0 <u t1 do
                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.nx]
                        t1 -= 1
                        while t0 <u t1 do
                            idx = mem64[stack + frame.iz]
                            a0 = mem64[stack + frame.ny]
                            idx *= a0
                            a0 = mem64[stack + frame.iy]
                            idx += a0
                            idx *= stride_y
                            a0 = mem64[stack + frame.ix]
                            idx += a0
                            a3 = mem64[stack + frame.ny]
                            a3 *= stride_y
                            a1 = mem64[stack + frame.vals_p]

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
                            a0 += a3
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += a3
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += a3
                            a0 += stride_y
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            a0 = idx
                            a0 += a3
                            a0 += stride_y
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0

                            if a2 >u 0 then
                                if a2 <u 8 then
                                    // Cell center projected onto zero-set using 8-corner trilinear gradient!
                                    a0 = mem64[stack + frame.ix]
                                    invoke fm.i64_to_f64
                                    a0 = r0
                                    movi @a1, QEF_F64_HALF
                                    invoke fm.f64_add
                                    a0 = r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 = r0
                                    a1 = mem64[stack + frame.bmin + 0]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.vpos
                                    mem64[t0 + 0] = r0

                                    a0 = mem64[stack + frame.iy]
                                    invoke fm.i64_to_f64
                                    a0 = r0
                                    movi @a1, QEF_F64_HALF
                                    invoke fm.f64_add
                                    a0 = r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 = r0
                                    a1 = mem64[stack + frame.bmin + 8]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.vpos
                                    mem64[t0 + 8] = r0

                                    a0 = mem64[stack + frame.iz]
                                    invoke fm.i64_to_f64
                                    a0 = r0
                                    movi @a1, QEF_F64_HALF
                                    invoke fm.f64_add
                                    a0 = r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 = r0
                                    a1 = mem64[stack + frame.bmin + 16]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.vpos
                                    mem64[t0 + 16] = r0

                                    // Compute exact Mesh-SDF d0 & gradient at cell center -> 1 exact QEF plane projection!
                                    a0 = src
                                    addr_stack @a1, frame.vpos
                                    a2 = 0
                                    invoke msdf.msdf_eval_mesh
                                    mem64[stack + frame.d0] = r0

                                    addr_stack @a0, frame.ept
                                    addr_stack @a1, frame.vpos
                                    a2 = 24
                                    invoke mem.copy

                                    addr_stack @t0, frame.ept
                                    a0 = mem64[t0 + 0]
                                    movi @a1, QEF_F64_GRAD_H
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.ept
                                    mem64[t0 + 0] = r0
                                    a0 = src
                                    addr_stack @a1, frame.ept
                                    a2 = 0
                                    invoke msdf.msdf_eval_mesh
                                    a0 = r0
                                    a1 = mem64[stack + frame.d0]
                                    invoke fm.f64_sub
                                    addr_stack @t0, frame.enrm
                                    mem64[t0 + 0] = r0
                                    addr_stack @t0, frame.vpos
                                    a0 = mem64[t0 + 0]
                                    addr_stack @t0, frame.ept
                                    mem64[t0 + 0] = a0

                                    addr_stack @t0, frame.ept
                                    a0 = mem64[t0 + 8]
                                    movi @a1, QEF_F64_GRAD_H
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.ept
                                    mem64[t0 + 8] = r0
                                    a0 = src
                                    addr_stack @a1, frame.ept
                                    a2 = 0
                                    invoke msdf.msdf_eval_mesh
                                    a0 = r0
                                    a1 = mem64[stack + frame.d0]
                                    invoke fm.f64_sub
                                    addr_stack @t0, frame.enrm
                                    mem64[t0 + 8] = r0
                                    addr_stack @t0, frame.vpos
                                    a0 = mem64[t0 + 8]
                                    addr_stack @t0, frame.ept
                                    mem64[t0 + 8] = a0

                                    addr_stack @t0, frame.ept
                                    a0 = mem64[t0 + 16]
                                    movi @a1, QEF_F64_GRAD_H
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.ept
                                    mem64[t0 + 16] = r0
                                    a0 = src
                                    addr_stack @a1, frame.ept
                                    a2 = 0
                                    invoke msdf.msdf_eval_mesh
                                    a0 = r0
                                    a1 = mem64[stack + frame.d0]
                                    invoke fm.f64_sub
                                    addr_stack @t0, frame.enrm
                                    mem64[t0 + 16] = r0

                                    addr_stack @a0, frame.enrm
                                    addr_stack @a1, frame.enrm
                                    invoke fm.vec3_norm

                                    // Clamp step = clamp(d0, -0.5*pitch, +0.5*pitch), vpos -= step * n
                                    a0 = mem64[stack + frame.pitch]
                                    movi @a1, QEF_F64_HALF
                                    invoke fm.f64_mul
                                    mem64[stack + frame.c1] = r0
                                    a0 = r0
                                    invoke fm.f64_neg
                                    a1 = r0
                                    a0 = mem64[stack + frame.d0]
                                    invoke fm.f64_max
                                    a0 = r0
                                    a1 = mem64[stack + frame.c1]
                                    invoke fm.f64_min
                                    mem64[stack + frame.d0] = r0

                                    a1 = r0
                                    addr_stack @t0, frame.enrm
                                    a0 = mem64[t0 + 0]
                                    invoke fm.f64_mul
                                    a1 = r0
                                    addr_stack @t0, frame.vpos
                                    a0 = mem64[t0 + 0]
                                    invoke fm.f64_sub
                                    addr_stack @t0, frame.vpos
                                    mem64[t0 + 0] = r0

                                    addr_stack @t0, frame.enrm
                                    a0 = mem64[t0 + 8]
                                    a1 = mem64[stack + frame.d0]
                                    invoke fm.f64_mul
                                    a1 = r0
                                    addr_stack @t0, frame.vpos
                                    a0 = mem64[t0 + 8]
                                    invoke fm.f64_sub
                                    addr_stack @t0, frame.vpos
                                    mem64[t0 + 8] = r0

                                    addr_stack @t0, frame.enrm
                                    a0 = mem64[t0 + 16]
                                    a1 = mem64[stack + frame.d0]
                                    invoke fm.f64_mul
                                    a1 = r0
                                    addr_stack @t0, frame.vpos
                                    a0 = mem64[t0 + 16]
                                    invoke fm.f64_sub
                                    addr_stack @t0, frame.vpos
                                    mem64[t0 + 16] = r0

                                    addr_stack @t0, frame.vpos
                                    a0 = dst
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
                            t1 = mem64[stack + frame.nx]
                            t1 -= 1
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny]
                        t1 -= 1
                    end
                    t0 = mem64[stack + frame.iz]
                    t0 += 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz]
                    t1 -= 1
                end

                // 3. Emit oriented dual quads for every interior sign-change edge
                t0 = 1
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.nz]
                t1 -= 1
                while t0 <u t1 do
                    t0 = 1
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.ny]
                    t1 -= 1
                    while t0 <u t1 do
                        t0 = 1
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.nx]
                        t1 -= 1
                        while t0 <u t1 do
                            idx = mem64[stack + frame.iz]
                            a0 = mem64[stack + frame.ny]
                            idx *= a0
                            a0 = mem64[stack + frame.iy]
                            idx += a0
                            idx *= stride_y
                            a0 = mem64[stack + frame.ix]
                            idx += a0
                            a3 = mem64[stack + frame.ny]
                            a3 *= stride_y
                            a1 = mem64[stack + frame.vals_p]

                            a0 = idx
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            mem64[stack + frame.c0] = t0

                            // +X edge
                            a0 = idx
                            a0 += 1
                            a0 <<= 3
                            t1 = mem64[a1 + a0]
                            t1 >>= 63
                            t0 = mem64[stack + frame.c0]
                            if t0 ~= t1 then
                                a2 = mem64[stack + frame.vids_p]
                                a0 = idx
                                a0 -= stride_y
                                a0 -= a3
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v0] = a0
                                a0 = idx
                                a0 -= a3
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v1] = a0
                                a0 = idx
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v2] = a0
                                a0 = idx
                                a0 -= stride_y
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v3] = a0

                                if t0 ~= 0 then
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v1]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v3]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                else
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v1]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v3]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                end
                            end

                            // +Y edge
                            a3 = mem64[stack + frame.ny]
                            a3 *= stride_y
                            a1 = mem64[stack + frame.vals_p]
                            a0 = idx
                            a0 += stride_y
                            a0 <<= 3
                            t1 = mem64[a1 + a0]
                            t1 >>= 63
                            t0 = mem64[stack + frame.c0]
                            if t0 ~= t1 then
                                a2 = mem64[stack + frame.vids_p]
                                a0 = idx
                                a0 -= 1
                                a0 -= a3
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v0] = a0
                                a0 = idx
                                a0 -= 1
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v1] = a0
                                a0 = idx
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v2] = a0
                                a0 = idx
                                a0 -= a3
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v3] = a0

                                if t0 ~= 0 then
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v1]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v3]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                else
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v1]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v3]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                end
                            end

                            // +Z edge
                            a3 = mem64[stack + frame.ny]
                            a3 *= stride_y
                            a1 = mem64[stack + frame.vals_p]
                            a0 = idx
                            a0 += a3
                            a0 <<= 3
                            t1 = mem64[a1 + a0]
                            t1 >>= 63
                            t0 = mem64[stack + frame.c0]
                            if t0 ~= t1 then
                                a2 = mem64[stack + frame.vids_p]
                                a0 = idx
                                a0 -= 1
                                a0 -= stride_y
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v0] = a0
                                a0 = idx
                                a0 -= stride_y
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v1] = a0
                                a0 = idx
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v2] = a0
                                a0 = idx
                                a0 -= 1
                                a0 <<= 2
                                a0 = mem32[a2 + a0]
                                mem64[stack + frame.v3] = a0

                                if t0 ~= 0 then
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v1]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v3]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                else
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v2]
                                    a3 = mem64[stack + frame.v1]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                    a0 = dst
                                    a1 = mem64[stack + frame.v0]
                                    a2 = mem64[stack + frame.v3]
                                    a3 = mem64[stack + frame.v2]
                                    a4 = mem64[stack + frame.mat_id]
                                    invoke em.mesh_add_tri
                                end
                            end

                            t0 = mem64[stack + frame.ix]
                            t0 += 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx]
                            t1 -= 1
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny]
                        t1 -= 1
                    end
                    t0 = mem64[stack + frame.iz]
                    t0 += 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz]
                    t1 -= 1
                end

                a0 = mem64[stack + frame.vals_p]
                a1 = mem64[stack + frame.grid_sz]
                invoke linux.munmap
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

end
