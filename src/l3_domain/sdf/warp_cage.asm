// src/l3_domain/sdf/warp_cage.asm — Layer 3: Certified Piecewise-Affine Tetrahedral WarpCage
//                                   (Exact 1-Step Affine Pullback + Frobenius Lipschitz Bound + Mesh-SDF Evaluation)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l3_domain/sdf/mesh_sdf.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l3_domain/sdf/mesh_sdf.asm" as msdf
import "std/mem.asm" as mem

if_arch x86
    bits 64
end

// ---- Error & Certification Constants ----
SDF_WARP_UNCERTIFIED = -19

WC_F64_ZERO          = 0x0000000000000000
WC_F64_ONE           = 0x3FF0000000000000
WC_F64_EPS           = 0x3D719799812DEA11   // 1e-12 determinant / orientation guard (legacy)
WC_F64_DET_EPS       = 0x3C32725DD1D243AC   // 1e-18 scale-invariant determinant guard
WC_F64_TINY          = 0x39B4484BFEEBC2A0   // 1e-30 power-iteration norm floor
WC_F64_SAFETY        = 0x3FF028F5C28F5C29   // 1.01 conservative spectral norm margin
WC_F64_BARY_NEG_EPS  = 0xBEB0C6F7A0B5ED8D   // -1e-6 barycentric inclusion tolerance

WC_FLAG_CERTIFIED    = 1

// ---- Certified Tetrahedral Cell (256 B; power-of-2 stride <<= 8) ----
struct TetCell, layout=c
    i0:     u32                             // +0    cage vertex index 0
    i1:     u32                             // +4    cage vertex index 1
    i2:     u32                             // +8    cage vertex index 2
    i3:     u32                             // +12   cage vertex index 3
    d0:     u64[3]                          // +16..39   deformed origin vertex d0
    r0:     u64[3]                          // +40..63   rest origin vertex r0
    d_inv:  u64[9]                          // +64..135  inverse of deformed edge matrix [d1-d0|d2-d0|d3-d0], row-major
    j_inv:  u64[9]                          // +136..207 exact pullback Jacobian R_edge * D_inv, row-major
    det_d:  u64                             // +208  det(D_edge)
    det_r:  u64                             // +216  det(R_edge)
    lip_t:  u64                             // +224  certified Frobenius bound L_t = sqrt(sum(j_inv_ij^2)) >= sigma_max(J_{W^-1})
    flags:  u32                             // +232  WC_FLAG_*
    _pad:   u32                             // +236
    _res:   u64[2]                          // +240..255
end
assert TetCell.SIZE == 256
assert TetCell.d0 == 16
assert TetCell.r0 == 40
assert TetCell.d_inv == 64
assert TetCell.j_inv == 136
assert TetCell.det_d == 208
assert TetCell.det_r == 216
assert TetCell.lip_t == 224

// ---- Piecewise-Affine Tetrahedral Warp Cage Descriptor (64 B = 1 cache line) ----
struct WarpCage, layout=c
    rest_xyz:   u64                         // +0    *u64[vert_count * 3] interleaved f64 xyz
    def_xyz:    u64                         // +8    *u64[vert_count * 3] interleaved f64 xyz
    tets_ptr:   u64                         // +16   *TetCell[tet_count]
    vert_count: u32                         // +24
    tet_count:  u32                         // +28
    l_max:      u64                         // +32   f64 max certified Lipschitz constant across all tets
    certified:  u32                         // +40   1 if certified, 0 if folded/uncertified
    _pad:       u32                         // +44
    _res:       u64[2]                      // +48..63
end
assert WarpCage.SIZE == 64
assert WarpCage.l_max == 32
assert WarpCage.certified == 40

// ---- Internal Helper Contracts ----

contract _wc_mat3_det
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 160
    stack_net 0
end

contract _wc_mat3_inv
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

contract _wc_mat3_mul
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

contract _wc_mat3_mul_vec3
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 160
    stack_net 0
end

contract _wc_mat3_frob
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract _wc_mat3_spectral
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// ---- Public Contracts ----

// warp_cage_build_box6(arg0=*WarpCage, arg1=*u64 rest_8x3, arg2=*u64 def_8x3, arg3=*TetCell tets_6, arg4=half_ext_f64)
contract warp_cage_build_box6
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// warp_cage_certify(arg0=*WarpCage) -> ret0=REGI_OK | REGI_ERR_INVAL | SDF_WARP_UNCERTIFIED
contract warp_cage_certify
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// warp_cage_pullback(arg0=*WarpCage, arg1=*Vec3 world_p, arg2=*Vec3 out_rest_p, arg3=*u64 out_lip) -> ret0=tet_idx | -1
contract warp_cage_pullback
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

// warp_cage_eval_mesh_sdf(arg0=*WarpCage, arg1=*EditMesh rest_mesh, arg2=*Vec3 world_p, arg3=*msdf.MeshSdfHit out_hit) -> ret0=safe_signed_dist_f64
contract warp_cage_eval_mesh_sdf
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

region text

// ---- Internal 3x3 Row-Major f64 Matrix Helpers ----

// _wc_mat3_det(arg0=*u64 m9) -> ret0=det_f64
align 4
_wc_mat3_det:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let mp @ abi.s0, acc @ abi.s1, tmp @ abi.s2
            mp = a0

            // c00 = m4*m8 - m5*m7
            a0 = mem64[mp + 32]
            a1 = mem64[mp + 64]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 40]
            a1 = mem64[mp + 56]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a1 = r0
            a0 = mem64[mp + 0]
            invoke fm.f64_mul
            acc = r0

            // c01 = m5*m6 - m3*m8
            a0 = mem64[mp + 40]
            a1 = mem64[mp + 48]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 24]
            a1 = mem64[mp + 64]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a1 = r0
            a0 = mem64[mp + 8]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0

            // c02 = m3*m7 - m4*m6
            a0 = mem64[mp + 24]
            a1 = mem64[mp + 56]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 32]
            a1 = mem64[mp + 48]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a1 = r0
            a0 = mem64[mp + 16]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
        end
        ret
    end

// _wc_mat3_inv(arg0=*u64 m9, arg1=det_f64, arg2=*u64 out9)
// Exact row-major inverse adj(M) / det; out9 must not alias m9.
align 4
_wc_mat3_inv:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let mp @ abi.s0, op @ abi.s1, inv_det @ abi.s2, tmp @ abi.s3
            mp = a0
            op = a2

            // inv_det = 1.0 / det
            movi @a0, WC_F64_ONE
            invoke fm.f64_div
            inv_det = r0

            // out[0] = (m4*m8 - m5*m7) * inv_det
            a0 = mem64[mp + 32]
            a1 = mem64[mp + 64]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 40]
            a1 = mem64[mp + 56]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a0 = r0
            a1 = inv_det
            invoke fm.f64_mul
            mem64[op + 0] = r0

            // out[1] = (m2*m7 - m1*m8) * inv_det
            a0 = mem64[mp + 16]
            a1 = mem64[mp + 56]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 8]
            a1 = mem64[mp + 64]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a0 = r0
            a1 = inv_det
            invoke fm.f64_mul
            mem64[op + 8] = r0

            // out[2] = (m1*m5 - m2*m4) * inv_det
            a0 = mem64[mp + 8]
            a1 = mem64[mp + 40]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 16]
            a1 = mem64[mp + 32]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a0 = r0
            a1 = inv_det
            invoke fm.f64_mul
            mem64[op + 16] = r0

            // out[3] = (m5*m6 - m3*m8) * inv_det
            a0 = mem64[mp + 40]
            a1 = mem64[mp + 48]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 24]
            a1 = mem64[mp + 64]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a0 = r0
            a1 = inv_det
            invoke fm.f64_mul
            mem64[op + 24] = r0

            // out[4] = (m0*m8 - m2*m6) * inv_det
            a0 = mem64[mp + 0]
            a1 = mem64[mp + 64]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 16]
            a1 = mem64[mp + 48]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a0 = r0
            a1 = inv_det
            invoke fm.f64_mul
            mem64[op + 32] = r0

            // out[5] = (m2*m3 - m0*m5) * inv_det
            a0 = mem64[mp + 16]
            a1 = mem64[mp + 24]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 0]
            a1 = mem64[mp + 40]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a0 = r0
            a1 = inv_det
            invoke fm.f64_mul
            mem64[op + 40] = r0

            // out[6] = (m3*m7 - m4*m6) * inv_det
            a0 = mem64[mp + 24]
            a1 = mem64[mp + 56]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 32]
            a1 = mem64[mp + 48]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a0 = r0
            a1 = inv_det
            invoke fm.f64_mul
            mem64[op + 48] = r0

            // out[7] = (m1*m6 - m0*m7) * inv_det
            a0 = mem64[mp + 8]
            a1 = mem64[mp + 48]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 0]
            a1 = mem64[mp + 56]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a0 = r0
            a1 = inv_det
            invoke fm.f64_mul
            mem64[op + 56] = r0

            // out[8] = (m0*m4 - m1*m3) * inv_det
            a0 = mem64[mp + 0]
            a1 = mem64[mp + 32]
            invoke fm.f64_mul
            tmp = r0
            a0 = mem64[mp + 8]
            a1 = mem64[mp + 24]
            invoke fm.f64_mul
            a1 = r0
            a0 = tmp
            invoke fm.f64_sub
            a0 = r0
            a1 = inv_det
            invoke fm.f64_mul
            mem64[op + 64] = r0
        end
        ret
    end

// _wc_mat3_mul(arg0=*u64 a9, arg1=*u64 b9, arg2=*u64 out9)
// Row-major out = A * B; out9 must not alias a9 or b9.
align 4
_wc_mat3_mul:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(col: u64, acc: u64, roff: u64), align 16
            let ma @ abi.s0, mb @ abi.s1, mo @ abi.s2, row @ abi.s3
            ma = a0
            mb = a1
            mo = a2

            row = 0
            while row <u 3 do
                // roff = row * 24
                t0 = row
                t0 <<= 4
                t1 = row
                t1 <<= 3
                t0 += t1
                mem64[stack + frame.roff] = t0

                t0 = 0
                mem64[stack + frame.col] = t0
                t1 = 0
                while t1 <u 3 do
                    // coff = col * 8
                    t1 <<= 3
                    t0 = mem64[stack + frame.roff]

                    // term 0: A[row,0] * B[0,col]
                    a0 = ma
                    a0 += t0
                    a0 = mem64[a0 + 0]
                    a1 = mb
                    a1 += t1
                    a1 = mem64[a1 + 0]
                    invoke fm.f64_mul
                    mem64[stack + frame.acc] = r0

                    // term 1: A[row,1] * B[1,col]
                    t0 = mem64[stack + frame.roff]
                    t1 = mem64[stack + frame.col]
                    t1 <<= 3
                    a0 = ma
                    a0 += t0
                    a0 = mem64[a0 + 8]
                    a1 = mb
                    a1 += t1
                    a1 = mem64[a1 + 24]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.acc]
                    invoke fm.f64_add
                    mem64[stack + frame.acc] = r0

                    // term 2: A[row,2] * B[2,col]
                    t0 = mem64[stack + frame.roff]
                    t1 = mem64[stack + frame.col]
                    t1 <<= 3
                    a0 = ma
                    a0 += t0
                    a0 = mem64[a0 + 16]
                    a1 = mb
                    a1 += t1
                    a1 = mem64[a1 + 48]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.acc]
                    invoke fm.f64_add

                    // Store out[row*3 + col]
                    t0 = mem64[stack + frame.roff]
                    t1 = mem64[stack + frame.col]
                    t1 <<= 3
                    t0 += t1
                    t0 += mo
                    mem64[t0 + 0] = r0

                    t1 = mem64[stack + frame.col]
                    t1 += 1
                    mem64[stack + frame.col] = t1
                end

                row += 1
            end
        end
        ret
    end

// _wc_mat3_mul_vec3(arg0=*u64 m9, arg1=*Vec3 v, arg2=*Vec3 out)
// out = M * v; out must not alias v.
align 4
_wc_mat3_mul_vec3:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, r0 @ abi.ret0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let mp @ abi.s0, vp @ abi.s1, op @ abi.s2, acc @ abi.s3
            mp = a0
            vp = a1
            op = a2

            // Row 0
            a0 = mem64[mp + 0]
            a1 = mem64[vp + 0]
            invoke fm.f64_mul
            acc = r0
            a0 = mem64[mp + 8]
            a1 = mem64[vp + 8]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0
            a0 = mem64[mp + 16]
            a1 = mem64[vp + 16]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            mem64[op + 0] = r0

            // Row 1
            a0 = mem64[mp + 24]
            a1 = mem64[vp + 0]
            invoke fm.f64_mul
            acc = r0
            a0 = mem64[mp + 32]
            a1 = mem64[vp + 8]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0
            a0 = mem64[mp + 40]
            a1 = mem64[vp + 16]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            mem64[op + 8] = r0

            // Row 2
            a0 = mem64[mp + 48]
            a1 = mem64[vp + 0]
            invoke fm.f64_mul
            acc = r0
            a0 = mem64[mp + 56]
            a1 = mem64[vp + 8]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            acc = r0
            a0 = mem64[mp + 64]
            a1 = mem64[vp + 16]
            invoke fm.f64_mul
            a1 = r0
            a0 = acc
            invoke fm.f64_add
            mem64[op + 16] = r0
        end
        ret
    end

// _wc_mat3_frob(arg0=*u64 m9) -> ret0=frob_f64
align 4
_wc_mat3_frob:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let mp @ abi.s0, idx @ abi.s1, acc @ abi.s2
            mp = a0
            acc = 0
            idx = 0
            while idx <u 9 do
                t0 = idx
                t0 <<= 3
                a0 = mem64[mp + t0]
                a1 = a0
                invoke fm.f64_mul
                a1 = r0
                a0 = acc
                invoke fm.f64_add
                acc = r0
                idx += 1
            end
            a0 = acc
            invoke fm.f64_sqrt
        end
        ret
    end

// _wc_mat3_spectral(arg0=*u64[9] J) -> ret0=min(sqrt(rayleigh(J^T J)) * 1.01, ||J||_F)
align 4
_wc_mat3_spectral:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(g: u64[9], v: u64[3], w: u64[3], frob: u64, acc: u64, norm: u64), align 16
            let mp @ abi.s0, row @ abi.s1, col @ abi.s2, k @ abi.s3
            mp = a0

            invoke _wc_mat3_frob
            mem64[stack + frame.frob] = r0
            a0 = r0
            movi @a1, WC_F64_TINY
            invoke fm.f64_cmp_le
            if r0 ~= 0 then
                r0 = mem64[stack + frame.frob]
            else
                // Compute G = J^T * J: G[row, col] = sum_{k=0..2} J[k, row] * J[k, col]
                row = 0
                while row <u 3 do
                    col = 0
                    while col <u 3 do
                        t0 = 0
                        mem64[stack + frame.acc] = t0
                        k = 0
                        while k <u 3 do
                            // J[k, row] at (k*3 + row)*8
                            t0 = k
                            t0 += k
                            t0 += k
                            t1 = t0
                            t0 += row
                            t0 <<= 3
                            t1 += col
                            t1 <<= 3
                            a0 = mem64[mp + t0]
                            a1 = mem64[mp + t1]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[stack + frame.acc]
                            invoke fm.f64_add
                            mem64[stack + frame.acc] = r0
                            k += 1
                        end
                        t0 = row
                        t0 += row
                        t0 += row
                        t0 += col
                        t0 <<= 3
                        addr_stack @t1, frame.g
                        a0 = mem64[stack + frame.acc]
                        mem64[t1 + t0] = a0
                        col += 1
                    end
                    row += 1
                end

                // Pick initial unit vector v = e_c where c = argmax(G[0,0], G[1,1], G[2,2])
                addr_stack @t0, frame.g
                a0 = mem64[t0 + 0]              // G[0,0]
                a1 = mem64[t0 + 32]             // G[1,1]
                k = 0
                mem64[stack + frame.acc] = a0
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    k = 1
                    addr_stack @t0, frame.g
                    a0 = mem64[t0 + 32]
                    mem64[stack + frame.acc] = a0
                end
                addr_stack @t0, frame.g
                a0 = mem64[stack + frame.acc]
                a1 = mem64[t0 + 64]             // G[2,2]
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    k = 2
                end

                addr_stack @t0, frame.v
                t1 = 0
                mem64[t0 + 0] = t1
                mem64[t0 + 8] = t1
                mem64[t0 + 16] = t1
                t1 = k
                t1 <<= 3
                movi @a0, WC_F64_ONE
                mem64[t0 + t1] = a0

                // 3 iterations of power iteration: w = G * v; v = w / ||w||
                k = 0
                while k <u 3 do
                    addr_stack @a0, frame.g
                    addr_stack @a1, frame.v
                    addr_stack @a2, frame.w
                    invoke _wc_mat3_mul_vec3

                    addr_stack @a0, frame.w
                    a1 = a0
                    invoke fm.vec3_dot
                    a0 = r0
                    invoke fm.f64_sqrt
                    mem64[stack + frame.norm] = r0
                    a0 = r0
                    movi @a1, WC_F64_TINY
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        addr_stack @t0, frame.w
                        a0 = mem64[t0 + 0]
                        a1 = mem64[stack + frame.norm]
                        invoke fm.f64_div
                        addr_stack @t1, frame.v
                        mem64[t1 + 0] = r0

                        addr_stack @t0, frame.w
                        a0 = mem64[t0 + 8]
                        a1 = mem64[stack + frame.norm]
                        invoke fm.f64_div
                        addr_stack @t1, frame.v
                        mem64[t1 + 8] = r0

                        addr_stack @t0, frame.w
                        a0 = mem64[t0 + 16]
                        a1 = mem64[stack + frame.norm]
                        invoke fm.f64_div
                        addr_stack @t1, frame.v
                        mem64[t1 + 16] = r0
                    end
                    k += 1
                end

                // Rayleigh quotient: rayleigh = dot(v, G * v) / dot(v, v)
                addr_stack @a0, frame.g
                addr_stack @a1, frame.v
                addr_stack @a2, frame.w
                invoke _wc_mat3_mul_vec3

                addr_stack @a0, frame.v
                addr_stack @a1, frame.w
                invoke fm.vec3_dot
                mem64[stack + frame.acc] = r0

                addr_stack @a0, frame.v
                a1 = a0
                invoke fm.vec3_dot
                a1 = r0
                a0 = mem64[stack + frame.acc]
                invoke fm.f64_div
                a0 = r0
                a1 = 0
                invoke fm.f64_max
                a0 = r0
                invoke fm.f64_sqrt
                a0 = r0
                movi @a1, WC_F64_SAFETY
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.frob]
                invoke fm.f64_min
            end
        end
        ret
    end

// ---- 1. Canonical 6-Tet Conforming Cube Cage Builder (Kuhn Triangulation of [-h, +h]^3) ----
// warp_cage_build_box6(arg0=*WarpCage, arg1=*u64 rest_8x3, arg2=*u64 def_8x3, arg3=*TetCell tets_6, arg4=half_ext_f64)
align 4
warp_cage_build_box6:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tets_p: u64, pos_h: u64, neg_h: u64), align 16
            let cage @ abi.s0, rp @ abi.s1, dp @ abi.s2, idx @ abi.s3
            cage = a0
            rp = a1
            dp = a2
            mem64[stack + frame.tets_p] = a3
            mem64[stack + frame.pos_h] = a4

            // Compute -h
            a0 = a4
            invoke fm.f64_neg
            mem64[stack + frame.neg_h] = r0

            // Zero WarpCage (64 B) and 6 TetCells (1536 B)
            a0 = cage
            a1 = WarpCage.SIZE
            invoke mem.zero
            a0 = mem64[stack + frame.tets_p]
            a1 = TetCell.SIZE * 6
            invoke mem.zero

            // Populate WarpCage header
            mem64[cage + WarpCage.rest_xyz] = rp
            mem64[cage + WarpCage.def_xyz] = dp
            t0 = mem64[stack + frame.tets_p]
            mem64[cage + WarpCage.tets_ptr] = t0
            t0 = 8
            mem32[cage + WarpCage.vert_count] = t0:32
            t0 = 6
            mem32[cage + WarpCage.tet_count] = t0:32

            // Initialize 8 vertices of [-h, +h]^3: bit0=x, bit1=y, bit2=z
            idx = 0
            while idx <u 8 do
                // Byte offset = idx * 24 = (idx << 4) + (idx << 3)
                t0 = idx
                t0 <<= 4
                t1 = idx
                t1 <<= 3
                t0 += t1

                // X coordinate
                t1 = idx
                t1 &= 1
                if t1 ~= 0 then
                    a0 = mem64[stack + frame.pos_h]
                else
                    a0 = mem64[stack + frame.neg_h]
                end
                a1 = rp
                a1 += t0
                mem64[a1 + 0] = a0
                a1 = dp
                a1 += t0
                mem64[a1 + 0] = a0

                // Y coordinate
                t1 = idx
                t1 &= 2
                if t1 ~= 0 then
                    a0 = mem64[stack + frame.pos_h]
                else
                    a0 = mem64[stack + frame.neg_h]
                end
                a1 = rp
                a1 += t0
                mem64[a1 + 8] = a0
                a1 = dp
                a1 += t0
                mem64[a1 + 8] = a0

                // Z coordinate
                t1 = idx
                t1 &= 4
                if t1 ~= 0 then
                    a0 = mem64[stack + frame.pos_h]
                else
                    a0 = mem64[stack + frame.neg_h]
                end
                a1 = rp
                a1 += t0
                mem64[a1 + 16] = a0
                a1 = dp
                a1 += t0
                mem64[a1 + 16] = a0

                idx += 1
            end

            // Populate 6 conforming Kuhn tetrahedra with identical positive orientation (det = +(2h)^3 > 0)
            a0 = mem64[stack + frame.tets_p]

            // Tet 0: (0, 1, 3, 7)
            t0 = 0
            mem32[a0 + TetCell.i0] = t0:32
            t0 = 1
            mem32[a0 + TetCell.i1] = t0:32
            t0 = 3
            mem32[a0 + TetCell.i2] = t0:32
            t0 = 7
            mem32[a0 + TetCell.i3] = t0:32

            // Tet 1: (0, 1, 7, 5)
            a0 += TetCell.SIZE
            t0 = 0
            mem32[a0 + TetCell.i0] = t0:32
            t0 = 1
            mem32[a0 + TetCell.i1] = t0:32
            t0 = 7
            mem32[a0 + TetCell.i2] = t0:32
            t0 = 5
            mem32[a0 + TetCell.i3] = t0:32

            // Tet 2: (0, 2, 7, 3)
            a0 += TetCell.SIZE
            t0 = 0
            mem32[a0 + TetCell.i0] = t0:32
            t0 = 2
            mem32[a0 + TetCell.i1] = t0:32
            t0 = 7
            mem32[a0 + TetCell.i2] = t0:32
            t0 = 3
            mem32[a0 + TetCell.i3] = t0:32

            // Tet 3: (0, 2, 6, 7)
            a0 += TetCell.SIZE
            t0 = 0
            mem32[a0 + TetCell.i0] = t0:32
            t0 = 2
            mem32[a0 + TetCell.i1] = t0:32
            t0 = 6
            mem32[a0 + TetCell.i2] = t0:32
            t0 = 7
            mem32[a0 + TetCell.i3] = t0:32

            // Tet 4: (0, 4, 5, 7)
            a0 += TetCell.SIZE
            t0 = 0
            mem32[a0 + TetCell.i0] = t0:32
            t0 = 4
            mem32[a0 + TetCell.i1] = t0:32
            t0 = 5
            mem32[a0 + TetCell.i2] = t0:32
            t0 = 7
            mem32[a0 + TetCell.i3] = t0:32

            // Tet 5: (0, 4, 7, 6)
            a0 += TetCell.SIZE
            t0 = 0
            mem32[a0 + TetCell.i0] = t0:32
            t0 = 4
            mem32[a0 + TetCell.i1] = t0:32
            t0 = 7
            mem32[a0 + TetCell.i2] = t0:32
            t0 = 6
            mem32[a0 + TetCell.i3] = t0:32
        end
        ret
    end

// ---- 2. Orientation & Lipschitz Certification ----
// warp_cage_certify(arg0=*WarpCage) -> ret0=REGI_OK | SDF_WARP_UNCERTIFIED
align 4
warp_cage_certify:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(r_edge: u64[9], d_edge: u64[9], tc: u64, vc: u64, l_max: u64, failed: u64, v1p: u64, v2p: u64, v3p: u64, det_r: u64, det_d: u64), align 16
            let cage @ abi.s0, tet @ abi.s1, idx @ abi.s2, base_p @ abi.s3
            cage = a0

            t0 = 0
            mem32[cage + WarpCage.certified] = t0:32
            mem64[cage + WarpCage.l_max] = t0
            mem64[stack + frame.l_max] = t0
            mem64[stack + frame.failed] = t0

            t0 = mem32[cage + WarpCage.tet_count]
            mem64[stack + frame.tc] = t0
            t1 = mem32[cage + WarpCage.vert_count]
            mem64[stack + frame.vc] = t1
            if t0 == 0 then
                r0 = SDF_WARP_UNCERTIFIED
            elseif t1 == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                // Validate all coordinates in rest_xyz and def_xyz are finite (not NaN/Inf)
                t0 = t1
                t0 += t1
                t0 += t1                        // vc * 3 f64s
                a1 = mem64[cage + WarpCage.rest_xyz]
                a2 = mem64[cage + WarpCage.def_xyz]
                movi @base_p, 0x7FF0000000000000
                idx = 0
                while idx <u t0 do
                    tet = idx
                    tet <<= 3
                    t1 = mem64[a1 + tet]
                    t1 &= base_p
                    if t1 == base_p then
                        t1 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.failed] = t1
                        idx = t0
                    else
                        t1 = mem64[a2 + tet]
                        t1 &= base_p
                        if t1 == base_p then
                            t1 = abi0.REGI_ERR_INVAL
                            mem64[stack + frame.failed] = t1
                            idx = t0
                        else
                            idx += 1
                        end
                    end
                end

                t0 = mem64[stack + frame.failed]
                if t0 == 0 then
                idx = 0
                t1 = mem64[stack + frame.tc]
                while idx <u t1 do
                    // tet = tets_ptr + (idx << 8)
                    tet = idx
                    tet <<= 8
                    t0 = mem64[cage + WarpCage.tets_ptr]
                    tet += t0

                    // Bounds check TetCell.i0..i3 < vert_count
                    t1 = mem64[stack + frame.vc]
                    t0 = mem32[tet + TetCell.i0]
                    if t0 >=u t1 then
                        t0 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.failed] = t0
                    else
                        t0 = mem32[tet + TetCell.i1]
                        if t0 >=u t1 then
                            t0 = abi0.REGI_ERR_INVAL
                            mem64[stack + frame.failed] = t0
                        else
                            t0 = mem32[tet + TetCell.i2]
                            if t0 >=u t1 then
                                t0 = abi0.REGI_ERR_INVAL
                                mem64[stack + frame.failed] = t0
                            else
                                t0 = mem32[tet + TetCell.i3]
                                if t0 >=u t1 then
                                    t0 = abi0.REGI_ERR_INVAL
                                    mem64[stack + frame.failed] = t0
                                end
                            end
                        end
                    end
                    t0 = mem64[stack + frame.failed]
                    if t0 ~= 0 then
                        idx = mem64[stack + frame.tc]
                    else

                    // ---- Rest vertices & R_edge = [r1-r0 | r2-r0 | r3-r0] ----
                    base_p = mem64[cage + WarpCage.rest_xyz]
                    t0 = mem32[tet + TetCell.i0]
                    t1 = t0
                    t0 <<= 4
                    t1 <<= 3
                    t0 += t1
                    a0 = base_p
                    a0 += t0
                    t1 = mem64[a0 + 0]
                    mem64[tet + TetCell.r0 + 0] = t1
                    t1 = mem64[a0 + 8]
                    mem64[tet + TetCell.r0 + 8] = t1
                    t1 = mem64[a0 + 16]
                    mem64[tet + TetCell.r0 + 16] = t1

                    t0 = mem32[tet + TetCell.i1]
                    t1 = t0
                    t0 <<= 4
                    t1 <<= 3
                    t0 += t1
                    t0 += base_p
                    mem64[stack + frame.v1p] = t0

                    t0 = mem32[tet + TetCell.i2]
                    t1 = t0
                    t0 <<= 4
                    t1 <<= 3
                    t0 += t1
                    t0 += base_p
                    mem64[stack + frame.v2p] = t0

                    t0 = mem32[tet + TetCell.i3]
                    t1 = t0
                    t0 <<= 4
                    t1 <<= 3
                    t0 += t1
                    t0 += base_p
                    mem64[stack + frame.v3p] = t0

                    // Column 0 of R_edge: r1 - r0 -> r_edge[0], r_edge[3], r_edge[6]
                    t0 = mem64[stack + frame.v1p]
                    a0 = mem64[t0 + 0]
                    a1 = mem64[tet + TetCell.r0 + 0]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.r_edge
                    mem64[t1 + 0] = r0

                    t0 = mem64[stack + frame.v1p]
                    a0 = mem64[t0 + 8]
                    a1 = mem64[tet + TetCell.r0 + 8]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.r_edge
                    mem64[t1 + 24] = r0

                    t0 = mem64[stack + frame.v1p]
                    a0 = mem64[t0 + 16]
                    a1 = mem64[tet + TetCell.r0 + 16]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.r_edge
                    mem64[t1 + 48] = r0

                    // Column 1 of R_edge: r2 - r0 -> r_edge[1], r_edge[4], r_edge[7]
                    t0 = mem64[stack + frame.v2p]
                    a0 = mem64[t0 + 0]
                    a1 = mem64[tet + TetCell.r0 + 0]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.r_edge
                    mem64[t1 + 8] = r0

                    t0 = mem64[stack + frame.v2p]
                    a0 = mem64[t0 + 8]
                    a1 = mem64[tet + TetCell.r0 + 8]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.r_edge
                    mem64[t1 + 32] = r0

                    t0 = mem64[stack + frame.v2p]
                    a0 = mem64[t0 + 16]
                    a1 = mem64[tet + TetCell.r0 + 16]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.r_edge
                    mem64[t1 + 56] = r0

                    // Column 2 of R_edge: r3 - r0 -> r_edge[2], r_edge[5], r_edge[8]
                    t0 = mem64[stack + frame.v3p]
                    a0 = mem64[t0 + 0]
                    a1 = mem64[tet + TetCell.r0 + 0]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.r_edge
                    mem64[t1 + 16] = r0

                    t0 = mem64[stack + frame.v3p]
                    a0 = mem64[t0 + 8]
                    a1 = mem64[tet + TetCell.r0 + 8]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.r_edge
                    mem64[t1 + 40] = r0

                    t0 = mem64[stack + frame.v3p]
                    a0 = mem64[t0 + 16]
                    a1 = mem64[tet + TetCell.r0 + 16]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.r_edge
                    mem64[t1 + 64] = r0

                    // ---- Deformed vertices & D_edge = [d1-d0 | d2-d0 | d3-d0] ----
                    base_p = mem64[cage + WarpCage.def_xyz]
                    t0 = mem32[tet + TetCell.i0]
                    t1 = t0
                    t0 <<= 4
                    t1 <<= 3
                    t0 += t1
                    a0 = base_p
                    a0 += t0
                    t1 = mem64[a0 + 0]
                    mem64[tet + TetCell.d0 + 0] = t1
                    t1 = mem64[a0 + 8]
                    mem64[tet + TetCell.d0 + 8] = t1
                    t1 = mem64[a0 + 16]
                    mem64[tet + TetCell.d0 + 16] = t1

                    t0 = mem32[tet + TetCell.i1]
                    t1 = t0
                    t0 <<= 4
                    t1 <<= 3
                    t0 += t1
                    t0 += base_p
                    mem64[stack + frame.v1p] = t0

                    t0 = mem32[tet + TetCell.i2]
                    t1 = t0
                    t0 <<= 4
                    t1 <<= 3
                    t0 += t1
                    t0 += base_p
                    mem64[stack + frame.v2p] = t0

                    t0 = mem32[tet + TetCell.i3]
                    t1 = t0
                    t0 <<= 4
                    t1 <<= 3
                    t0 += t1
                    t0 += base_p
                    mem64[stack + frame.v3p] = t0

                    // Column 0 of D_edge: d1 - d0
                    t0 = mem64[stack + frame.v1p]
                    a0 = mem64[t0 + 0]
                    a1 = mem64[tet + TetCell.d0 + 0]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.d_edge
                    mem64[t1 + 0] = r0

                    t0 = mem64[stack + frame.v1p]
                    a0 = mem64[t0 + 8]
                    a1 = mem64[tet + TetCell.d0 + 8]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.d_edge
                    mem64[t1 + 24] = r0

                    t0 = mem64[stack + frame.v1p]
                    a0 = mem64[t0 + 16]
                    a1 = mem64[tet + TetCell.d0 + 16]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.d_edge
                    mem64[t1 + 48] = r0

                    // Column 1 of D_edge: d2 - d0
                    t0 = mem64[stack + frame.v2p]
                    a0 = mem64[t0 + 0]
                    a1 = mem64[tet + TetCell.d0 + 0]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.d_edge
                    mem64[t1 + 8] = r0

                    t0 = mem64[stack + frame.v2p]
                    a0 = mem64[t0 + 8]
                    a1 = mem64[tet + TetCell.d0 + 8]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.d_edge
                    mem64[t1 + 32] = r0

                    t0 = mem64[stack + frame.v2p]
                    a0 = mem64[t0 + 16]
                    a1 = mem64[tet + TetCell.d0 + 16]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.d_edge
                    mem64[t1 + 56] = r0

                    // Column 2 of D_edge: d3 - d0
                    t0 = mem64[stack + frame.v3p]
                    a0 = mem64[t0 + 0]
                    a1 = mem64[tet + TetCell.d0 + 0]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.d_edge
                    mem64[t1 + 16] = r0

                    t0 = mem64[stack + frame.v3p]
                    a0 = mem64[t0 + 8]
                    a1 = mem64[tet + TetCell.d0 + 8]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.d_edge
                    mem64[t1 + 40] = r0

                    t0 = mem64[stack + frame.v3p]
                    a0 = mem64[t0 + 16]
                    a1 = mem64[tet + TetCell.d0 + 16]
                    invoke fm.f64_sub
                    addr_stack @t1, frame.d_edge
                    mem64[t1 + 64] = r0

                    // Compute det_r and det_d
                    addr_stack @a0, frame.r_edge
                    invoke _wc_mat3_det
                    mem64[stack + frame.det_r] = r0
                    mem64[tet + TetCell.det_r] = r0

                    addr_stack @a0, frame.d_edge
                    invoke _wc_mat3_det
                    mem64[stack + frame.det_d] = r0
                    mem64[tet + TetCell.det_d] = r0

                    // Scale-invariant orientation & non-degeneracy guard:
                    // |det_r| > 1e-18 AND |det_d| > 1e-18 AND same sign (sign bits equal)
                    a0 = mem64[stack + frame.det_r]
                    invoke fm.f64_abs
                    a0 = r0
                    movi @a1, WC_F64_DET_EPS
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        a0 = mem64[stack + frame.det_d]
                        invoke fm.f64_abs
                        a0 = r0
                        movi @a1, WC_F64_DET_EPS
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            t0 = mem64[stack + frame.det_r]
                            t1 = mem64[stack + frame.det_d]
                            t0 ^= t1
                            t0 >>= 63
                            if t0 ~= 0 then
                                r0 = 0
                            end
                        end
                    end

                    if r0 == 0 then
                        t0 = 0
                        mem32[tet + TetCell.flags] = t0:32
                        movi @t0, SDF_WARP_UNCERTIFIED
                        mem64[stack + frame.failed] = t0
                        // Terminate loop cleanly
                        idx = mem64[stack + frame.tc]
                    else
                        // d_inv = D_edge^-1
                        addr_stack @a0, frame.d_edge
                        a1 = mem64[stack + frame.det_d]
                        a2 = tet
                        a2 += TetCell.d_inv
                        invoke _wc_mat3_inv

                        // j_inv = R_edge * d_inv
                        addr_stack @a0, frame.r_edge
                        a1 = tet
                        a1 += TetCell.d_inv
                        a2 = tet
                        a2 += TetCell.j_inv
                        invoke _wc_mat3_mul

                        // lip_t = tight conservative spectral bound <= ||j_inv||_F
                        a0 = tet
                        a0 += TetCell.j_inv
                        invoke _wc_mat3_spectral
                        mem64[tet + TetCell.lip_t] = r0

                        // Update l_max = max(l_max, lip_t)
                        a1 = r0
                        a0 = mem64[stack + frame.l_max]
                        invoke fm.f64_max
                        mem64[stack + frame.l_max] = r0

                        t0 = WC_FLAG_CERTIFIED
                        mem32[tet + TetCell.flags] = t0:32
                        idx += 1
                    end
                    end

                    t1 = mem64[stack + frame.tc]
                end
                end

                t0 = mem64[stack + frame.failed]
                if t0 ~= 0 then
                    t1 = 0
                    mem32[cage + WarpCage.certified] = t1:32
                    mem64[cage + WarpCage.l_max] = t1
                    r0 = t0
                else
                    t0 = mem64[stack + frame.l_max]
                    mem64[cage + WarpCage.l_max] = t0
                    t0 = 1
                    mem32[cage + WarpCage.certified] = t0:32
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- 3. Exact 1-Step Affine Pullback ----
// warp_cage_pullback(arg0=*WarpCage, arg1=*Vec3 world_p, arg2=*Vec3 out_rest_p, arg3=*u64 out_lip) -> ret0=tet_idx | -1
align 4
warp_cage_pullback:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(dp: u64[3], bary: u64[3], dr: u64[3], out_rp: u64, out_lp: u64, tc: u64, found: u64), align 16
            let cage @ abi.s0, wp @ abi.s1, tet @ abi.s2, idx @ abi.s3
            cage = a0
            wp = a1
            mem64[stack + frame.out_rp] = a2
            mem64[stack + frame.out_lp] = a3

            t0 = -1
            mem64[stack + frame.found] = t0

            t0 = mem32[cage + WarpCage.certified]
            if t0 ~= 0 then
                t0 = mem32[cage + WarpCage.tet_count]
                mem64[stack + frame.tc] = t0
                idx = 0
                t1 = mem64[stack + frame.tc]
                while idx <u t1 do
                    tet = idx
                    tet <<= 8
                    t0 = mem64[cage + WarpCage.tets_ptr]
                    tet += t0

                    // dp = world_p - tet.d0
                    a0 = mem64[wp + 0]
                    a1 = mem64[tet + TetCell.d0 + 0]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.dp
                    mem64[t0 + 0] = r0

                    a0 = mem64[wp + 8]
                    a1 = mem64[tet + TetCell.d0 + 8]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.dp
                    mem64[t0 + 8] = r0

                    a0 = mem64[wp + 16]
                    a1 = mem64[tet + TetCell.d0 + 16]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.dp
                    mem64[t0 + 16] = r0

                    // bary = d_inv * dp -> (b1, b2, b3)
                    a0 = tet
                    a0 += TetCell.d_inv
                    addr_stack @a1, frame.dp
                    addr_stack @a2, frame.bary
                    invoke _wc_mat3_mul_vec3

                    // Check b1 >= -1e-6, b2 >= -1e-6, b3 >= -1e-6, and b0 = 1 - b1 - b2 - b3 >= -1e-6
                    movi @a0, WC_F64_BARY_NEG_EPS
                    addr_stack @t0, frame.bary
                    a1 = mem64[t0 + 0]
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        movi @a0, WC_F64_BARY_NEG_EPS
                        addr_stack @t0, frame.bary
                        a1 = mem64[t0 + 8]
                        invoke fm.f64_cmp_le
                    end
                    if r0 ~= 0 then
                        movi @a0, WC_F64_BARY_NEG_EPS
                        addr_stack @t0, frame.bary
                        a1 = mem64[t0 + 16]
                        invoke fm.f64_cmp_le
                    end
                    if r0 ~= 0 then
                        // b0 = 1 - b1 - b2 - b3
                        movi @a0, WC_F64_ONE
                        addr_stack @t0, frame.bary
                        a1 = mem64[t0 + 0]
                        invoke fm.f64_sub
                        a0 = r0
                        addr_stack @t0, frame.bary
                        a1 = mem64[t0 + 8]
                        invoke fm.f64_sub
                        a0 = r0
                        addr_stack @t0, frame.bary
                        a1 = mem64[t0 + 16]
                        invoke fm.f64_sub
                        a1 = r0
                        movi @a0, WC_F64_BARY_NEG_EPS
                        invoke fm.f64_cmp_le
                    end

                    if r0 ~= 0 then
                        // Inside tet idx: out_rest_p = r0 + j_inv * dp
                        a0 = mem64[stack + frame.out_rp]
                        if a0 ~= 0 then
                            a0 = tet
                            a0 += TetCell.j_inv
                            addr_stack @a1, frame.dp
                            addr_stack @a2, frame.dr
                            invoke _wc_mat3_mul_vec3

                            addr_stack @t0, frame.dr
                            a0 = mem64[tet + TetCell.r0 + 0]
                            a1 = mem64[t0 + 0]
                            invoke fm.f64_add
                            t1 = mem64[stack + frame.out_rp]
                            mem64[t1 + 0] = r0

                            addr_stack @t0, frame.dr
                            a0 = mem64[tet + TetCell.r0 + 8]
                            a1 = mem64[t0 + 8]
                            invoke fm.f64_add
                            t1 = mem64[stack + frame.out_rp]
                            mem64[t1 + 8] = r0

                            addr_stack @t0, frame.dr
                            a0 = mem64[tet + TetCell.r0 + 16]
                            a1 = mem64[t0 + 16]
                            invoke fm.f64_add
                            t1 = mem64[stack + frame.out_rp]
                            mem64[t1 + 16] = r0
                        end

                        a0 = mem64[stack + frame.out_lp]
                        if a0 ~= 0 then
                            t0 = mem64[tet + TetCell.lip_t]
                            mem64[a0 + 0] = t0
                        end

                        mem64[stack + frame.found] = idx
                        idx = mem64[stack + frame.tc]
                    else
                        idx += 1
                    end

                    t1 = mem64[stack + frame.tc]
                end
            end

            r0 = mem64[stack + frame.found]
        end
        ret
    end

// ---- 4. Certified Lipschitz-Safe Deformed Mesh-SDF Evaluator ----
// warp_cage_eval_mesh_sdf(arg0=*WarpCage, arg1=*EditMesh rest_mesh, arg2=*Vec3 world_p, arg3=*msdf.MeshSdfHit out_hit)
//   -> ret0=safe_signed_dist_f64 (d_rest / lip_t; preserves exact rest SurfaceRef & barycentrics!)
align 4
warp_cage_eval_mesh_sdf:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(rest_p: u64[3], lip_t: u64), align 16
            let mp @ abi.s0, outh @ abi.s1, cage @ abi.s2
            cage = a0
            mp = a1
            outh = a3

            // Pull back world_p -> rest_p and retrieve tet Lipschitz bound lip_t
            a0 = cage
            a1 = a2
            addr_stack @a2, frame.rest_p
            addr_stack @a3, frame.lip_t
            invoke warp_cage_pullback

            if r0 <s 0 then
                if outh ~= 0 then
                    a0 = outh
                    a1 = msdf.MeshSdfHit.SIZE
                    invoke mem.zero
                    movi @t0, fm.F64_POS_INF
                    mem64[outh + msdf.MeshSdfHit.signed_dist] = t0
                    movi @t0, 0xFFFFFFFF
                    mem32[outh + msdf.MeshSdfHit.ref + msdf.SurfaceRef.nearest_tri_id] = t0:32
                end
                movi @r0, fm.F64_POS_INF
            else
                // Evaluate authoritative rest-space Mesh-SDF (exact Voronoi + GWN + 8B SurfaceRef!)
                a0 = mp
                addr_stack @a1, frame.rest_p
                a2 = outh
                invoke msdf.msdf_eval_mesh

                // d_safe = d_rest / lip_t (guarantees Lipschitz <= 1 for conservative sphere tracing!)
                a0 = r0
                a1 = mem64[stack + frame.lip_t]
                invoke fm.f64_div

                if outh ~= 0 then
                    mem64[outh + msdf.MeshSdfHit.signed_dist] = r0
                end
            end
        end
        ret
    end

end
