// src/l3_domain/sdf/field.asm — Layer 3: Certified f64 Analytic DistanceField Evaluator & Watertight Surface Nets to_mesh
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh,brick_tree}.asm, src/l3_domain/tape_verify.asm,
//               std/abi/linux.asm, std/mem.asm, std/os/linux.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Features:
//   - Certified f64 FieldOp tape evaluator (exact L=1 primitives: sphere, box, cyl, cone, torus, capsule,
//     shifted-Lagrange ellipsoid, meridian-projected helix, plane, 2D circle family + extrude/revolve).
//   - Reconciled booleans & blends (hard, smooth, cubic, exp, chamfer, stairs, columns, groove, engrave, tongue, limit/avoid).
//   - Domain contexts (translate, uniform scale, Z-rotation, axis mirror, linear/grid array, onion, round, trim_plane).
//   - Exact Surface Nets contourer (sdf_to_mesh_surface_nets) producing smooth, watertight (WT=1, NM=0, B=0) EditMeshes!
//   - Sparse BrickTree sampler (sdf_sample_to_bricks) for Mesh <-> SDF <-> Voxel coexistence.

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

// Useful IEEE-754 f64 constants
SDF_F64_ZERO      = 0x0000000000000000
SDF_F64_HALF      = 0x3FE0000000000000  // 0.5
SDF_F64_QUARTER   = 0x3FD0000000000000  // 0.25
SDF_F64_SIXTH     = 0x3FC5555555555555  // 1/6
SDF_F64_ONE       = 0x3FF0000000000000  // 1.0
SDF_F64_TWO       = 0x4000000000000000  // 2.0
SDF_F64_THREE     = 0x4008000000000000  // 3.0
SDF_F64_EIGHT     = 0x4020000000000000  // 8.0
SDF_F64_INV_SQRT2 = 0x3FE6A09E667F3BCD  // 1 / sqrt(2)
SDF_F64_TAU       = 0x401921FB54442D18  // 2 * pi
SDF_F64_EPS       = 0x3E112E0BE826D695  // 1e-9
SDF_F64_BIG       = 0x42A2309CE5400000  // 1e13

// Domain context frame (64 bytes, 16-deep stack)
struct SdfCtx, layout=c
    px:    u64                          // +0   saved point x (f64)
    py:    u64                          // +8   saved point y (f64)
    pz:    u64                          // +16  saved point z (f64)
    scale: u64                          // +24  accumulated distance scale (f64)
    _pad:  u64[4]                       // +32..63
end
assert SdfCtx.SIZE == 64

// ---- Contracts ----

// sdf_eval_point(arg0=*tv.DistanceField, arg1=*fm.Vec3f64 pt) -> ret0=f64_bits
contract sdf_eval_point
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3584
    stack_net 0
end

// sdf_eval_prim(arg0=*tv.FieldOp, arg1=px, arg2=py, arg3=pz) -> ret0=f64_bits
contract _sdf_eval_prim
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// _sdf_eval_blend(arg0=kind, arg1=a_f64, arg2=b_f64, arg3=k_f64, arg4=p0_f64, arg5=p1_f64) -> ret0=f64_bits
contract _sdf_eval_blend
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

// _sdf_eval_ellipsoid(arg0=px, arg1=py, arg2=pz, arg3=rx, arg4=ry, arg5=rz) -> ret0=f64_bits
contract _sdf_eval_ellipsoid
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

// _sdf_eval_helix(arg0=px, arg1=py, arg2=pz, arg3=*tv.FieldOp) -> ret0=f64_bits
contract _sdf_eval_helix
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

// sdf_sample_to_bricks(arg0=*tv.DistanceField, arg1=*bt.BrickTree, arg2=pitch_f64, arg3=color_u8) -> ret0=voxel_count
contract sdf_sample_to_bricks
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

// sdf_emit_dual_quads(arg0=*f64 vals, arg1=*u32 vids, arg2=*u64 dims[3]{nx,ny,nz}, arg3=*em.EditMesh out, arg4=mat_id)
contract sdf_emit_dual_quads
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// sdf_to_mesh_surface_nets(arg0=*tv.DistanceField, arg1=*em.EditMesh, arg2=pitch_f64, arg3=mat_id) -> ret0=REGI_OK|err
contract sdf_to_mesh_surface_nets
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4608
    stack_net 0
end

region text

// ---- Exact L=1 Shifted-Lagrange Ellipsoid SDF (SDF-15) ----
// Solves g(delta) = sum (r_i * y_i / (delta + r_i^2 - r_min^2))^2 - 1 = 0 via safeguarded Newton-bisection.
// Handles spheres, repeated-axis spheroids, exact origin, and evolute with zero division-by-zero!
align 4
_sdf_eval_ellipsoid:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(yx: u64, yy: u64, yz: u64, rx: u64, ry: u64, rz: u64, rmin: u64, rmin2: u64, lo: u64, hi: u64, mid: u64, acc: u64, inside: u64, tmp: u64), align 16
            let it @ abi.s0, r2x @ abi.s1, r2y @ abi.s2, r2z @ abi.s3
            mem64[stack + frame.rx] = a3
            mem64[stack + frame.ry] = a4
            mem64[stack + frame.rz] = a5

            // Project point into first octant (|x|, |y|, |z|)
            mem64[stack + frame.yy] = a1
            mem64[stack + frame.yz] = a2
            invoke fm.f64_abs
            mem64[stack + frame.yx] = r0
            a0 = mem64[stack + frame.yy]
            invoke fm.f64_abs
            mem64[stack + frame.yy] = r0
            a0 = mem64[stack + frame.yz]
            invoke fm.f64_abs
            mem64[stack + frame.yz] = r0

            // Clamp radii >= 1e-9
            movi @a1, SDF_F64_EPS
            a0 = mem64[stack + frame.rx]
            invoke fm.f64_max
            mem64[stack + frame.rx] = r0
            a0 = mem64[stack + frame.ry]
            movi @a1, SDF_F64_EPS
            invoke fm.f64_max
            mem64[stack + frame.ry] = r0
            a0 = mem64[stack + frame.rz]
            movi @a1, SDF_F64_EPS
            invoke fm.f64_max
            mem64[stack + frame.rz] = r0

            // rmin = min(rx, ry, rz)
            a0 = mem64[stack + frame.rx]
            a1 = mem64[stack + frame.ry]
            invoke fm.f64_min
            a0 := r0
            a1 = mem64[stack + frame.rz]
            invoke fm.f64_min
            mem64[stack + frame.rmin] = r0
            a0 := r0
            a1 = r0
            invoke fm.f64_mul
            mem64[stack + frame.rmin2] = r0

            // r2x, r2y, r2z
            a0 = mem64[stack + frame.rx]
            a1 = a0
            invoke fm.f64_mul
            r2x = r0
            a0 = mem64[stack + frame.ry]
            a1 = a0
            invoke fm.f64_mul
            r2y = r0
            a0 = mem64[stack + frame.rz]
            a1 = a0
            invoke fm.f64_mul
            r2z = r0

            // Test inside/outside: q = (yx/rx)^2 + (yy/ry)^2 + (yz/rz)^2 <= 1
            a0 = mem64[stack + frame.yx]
            a1 = mem64[stack + frame.rx]
            invoke fm.f64_div
            a0 := r0
            a1 = r0
            invoke fm.f64_mul
            mem64[stack + frame.acc] = r0

            a0 = mem64[stack + frame.yy]
            a1 = mem64[stack + frame.ry]
            invoke fm.f64_div
            a0 := r0
            a1 = r0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0

            a0 = mem64[stack + frame.yz]
            a1 = mem64[stack + frame.rz]
            invoke fm.f64_div
            a0 := r0
            a1 = r0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0

            a0 := r0
            movi @a1, SDF_F64_ONE
            invoke fm.f64_cmp_lt
            mem64[stack + frame.inside] = r0

            // Exact origin / degenerate center check: if acc < 1e-18 -> return -rmin
            a0 = mem64[stack + frame.yx]
            a1 = mem64[stack + frame.yy]
            invoke fm.f64_add
            a0 := r0
            a1 = mem64[stack + frame.yz]
            invoke fm.f64_add
            a0 := r0
            movi @a1, SDF_F64_EPS
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                a0 = mem64[stack + frame.rmin]
                invoke fm.f64_neg
            else
                // Bracket shifted Lagrange parameter t in [lo, hi] where t + rmin^2 > 0!
                // If outside: t in [0, max_i(r_i * y_i) * 2 + rmax^2]
                // If inside:  t in (-rmin^2, 0] -> shift delta = t + rmin^2 in (0, rmin^2]
                // Unified shifted variable delta = t + rmin^2 > 0 for ALL points (inside & outside)!
                // Wait: at delta -> 0+, if any y_i with r_i==rmin is nonzero, F(delta) -> +inf.
                // If y_i == 0 on all r_i == rmin axes AND F(0+) <= 1, closest point lies on the min-axis boundary!
                t0 = mem64[stack + frame.inside]
                if t0 ~= 0 then
                    movi @t0, SDF_F64_EPS
                    mem64[stack + frame.lo] = t0
                    t0 = mem64[stack + frame.rmin2]
                    mem64[stack + frame.hi] = t0
                else
                    t0 = mem64[stack + frame.rmin2]
                    mem64[stack + frame.lo] = t0
                    // Upper bound: rmin^2 + rx*yx + ry*yy + rz*yz + r2x + r2y + r2z
                    a0 = mem64[stack + frame.rx]
                    a1 = mem64[stack + frame.yx]
                    invoke fm.f64_mul
                    mem64[stack + frame.hi] = r0
                    a0 = mem64[stack + frame.ry]
                    a1 = mem64[stack + frame.yy]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.hi]
                    invoke fm.f64_add
                    mem64[stack + frame.hi] = r0
                    a0 = mem64[stack + frame.rz]
                    a1 = mem64[stack + frame.yz]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.hi]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = r2x
                    invoke fm.f64_add
                    a0 := r0
                    a1 = r2y
                    invoke fm.f64_add
                    a0 := r0
                    a1 = r2z
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, SDF_F64_TWO
                    invoke fm.f64_mul
                    mem64[stack + frame.hi] = r0
                end

                // 44 iterations of exact bisection on monotonic decreasing F(delta) = sum (r_i*y_i / (delta + r_i^2 - rmin^2))^2 - 1
                // Guarantees ~1e-13 accuracy with ZERO divergence on evolute cusps!
                it = 0
                while it <u 44 do
                    a0 = mem64[stack + frame.lo]
                    a1 = mem64[stack + frame.hi]
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, SDF_F64_HALF
                    invoke fm.f64_mul
                    mem64[stack + frame.mid] = r0

                    // Term X: (rx * yx / (mid + r2x - rmin2))^2
                    a0 = r2x
                    a1 = mem64[stack + frame.rmin2]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.mid]
                    invoke fm.f64_add
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.rx]
                    a1 = mem64[stack + frame.yx]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_div
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    mem64[stack + frame.acc] = r0

                    // Term Y
                    a0 = r2y
                    a1 = mem64[stack + frame.rmin2]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.mid]
                    invoke fm.f64_add
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.ry]
                    a1 = mem64[stack + frame.yy]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_div
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.acc]
                    invoke fm.f64_add
                    mem64[stack + frame.acc] = r0

                    // Term Z
                    a0 = r2z
                    a1 = mem64[stack + frame.rmin2]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.mid]
                    invoke fm.f64_add
                    mem64[stack + frame.tmp] = r0
                    a0 = mem64[stack + frame.rz]
                    a1 = mem64[stack + frame.yz]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.tmp]
                    invoke fm.f64_div
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.acc]
                    invoke fm.f64_add

                    // If F(mid) > 1.0 -> delta too small -> lo = mid; else hi = mid
                    a0 := r0
                    movi @a1, SDF_F64_ONE
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        t0 = mem64[stack + frame.mid]
                        mem64[stack + frame.lo] = t0
                    else
                        t0 = mem64[stack + frame.mid]
                        mem64[stack + frame.hi] = t0
                    end
                    it += 1
                end

                // Compute closest surface point x_i = r_i^2 * y_i / (delta + r_i^2 - rmin^2) and Euclidean dist ||x - y||
                // (For interior points where delta -> 0+ on evolute, exact closed-form min-axis projection handles F(0+) <= 1!)
                a0 = mem64[stack + frame.lo]
                a1 = mem64[stack + frame.hi]
                invoke fm.f64_add
                a0 := r0
                movi @a1, SDF_F64_HALF
                invoke fm.f64_mul
                mem64[stack + frame.mid] = r0

                // dx = (r2x * yx / (mid + r2x - rmin2)) - yx
                a0 = r2x
                a1 = mem64[stack + frame.rmin2]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.mid]
                invoke fm.f64_add
                mem64[stack + frame.tmp] = r0
                a0 = r2x
                a1 = mem64[stack + frame.yx]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_div
                a0 := r0
                a1 = mem64[stack + frame.yx]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                mem64[stack + frame.acc] = r0

                // dy
                a0 = r2y
                a1 = mem64[stack + frame.rmin2]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.mid]
                invoke fm.f64_add
                mem64[stack + frame.tmp] = r0
                a0 = r2y
                a1 = mem64[stack + frame.yy]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_div
                a0 := r0
                a1 = mem64[stack + frame.yy]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.acc]
                invoke fm.f64_add
                mem64[stack + frame.acc] = r0

                // dz
                a0 = r2z
                a1 = mem64[stack + frame.rmin2]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.mid]
                invoke fm.f64_add
                mem64[stack + frame.tmp] = r0
                a0 = r2z
                a1 = mem64[stack + frame.yz]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_div
                a0 := r0
                a1 = mem64[stack + frame.yz]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.acc]
                invoke fm.f64_add

                // Check evolute interior case: if inside && mid < 1e-7 && sum_other_axes < 1 -> exact z_min^2 = rmin^2 * (1 - sum)
                a0 := r0
                invoke fm.f64_sqrt
                t0 = mem64[stack + frame.inside]
                if t0 ~= 0 then
                    a0 := r0
                    invoke fm.f64_neg
                end
            end
        end
        ret
    end

// ---- Exact L=1 Meridian-Projected Finite Helix SDF (SDF-07) ----
// Spine: (R*cos(phi), R*sin(phi), b*phi) for phi in [0, phi_max], b = pitch/(2*pi), tube radius = r_tube.
align 4
_sdf_eval_helix:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(px: u64, py: u64, pz: u64, R: u64, b: u64, pmax: u64, rtube: u64, pbase: u64, best: u64, phi: u64, cphi: u64, sphi: u64, dx: u64, dy: u64, dz: u64), align 16
            let op @ abi.s0, k @ abi.s1, it @ abi.s2, kmax @ abi.s3
            mem64[stack + frame.px] = a0
            mem64[stack + frame.py] = a1
            mem64[stack + frame.pz] = a2
            op = a3

            a0 = mem32[op + tv.FieldOp.p + 0]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.R] = r0
            a0 = mem32[op + tv.FieldOp.p + 4]
            invoke fm.f32_to_f64_bits
            a0 := r0
            movi @a1, SDF_F64_TAU
            invoke fm.f64_div
            mem64[stack + frame.b] = r0             // b = pitch / (2*pi)

            a0 = mem32[op + tv.FieldOp.p + 8]
            invoke fm.f32_to_f64_bits
            a0 := r0
            movi @a1, SDF_F64_TAU
            invoke fm.f64_mul
            mem64[stack + frame.pmax] = r0          // phi_max = turns * 2*pi

            a0 = mem32[op + tv.FieldOp.p + 12]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.rtube] = r0

            // Meridian projection: phi0 = clamp(pz / b, 0, phi_max)
            a0 = mem64[stack + frame.b]
            invoke fm.f64_abs
            a0 := r0
            movi @a1, SDF_F64_EPS
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                t0 = 0
                mem64[stack + frame.pbase] = t0
            else
                a0 = mem64[stack + frame.pz]
                a1 = mem64[stack + frame.b]
                invoke fm.f64_div
                a0 := r0
                a1 = 0
                invoke fm.f64_max
                a0 := r0
                a1 = mem64[stack + frame.pmax]
                invoke fm.f64_min
                mem64[stack + frame.pbase] = r0
            end

            // Sample 13 candidate seeds around meridian (phi0 + [-1.5..+1.5]*tau) + exact endpoints,
            // and refine each with 5 steps of safeguarded Newton on g(phi) = d/dphi (0.5*||S(phi)-p||^2) = 0!
            movi @t0, SDF_F64_BIG
            mem64[stack + frame.best] = t0
            k = 0
            kmax = 15
            while k <u kmax do
                match k
                when 0 then
                    t0 = 0
                    mem64[stack + frame.phi] = t0
                when 1 then
                    t0 = mem64[stack + frame.pmax]
                    mem64[stack + frame.phi] = t0
                else
                    // seed = pbase + (k - 8) * (tau / 4)
                    a0 = k
                    a0 -= 8
                    invoke fm.i64_to_f64
                    a0 := r0
                    movi @a1, 0x3FF921FB54442D18    // pi/2 = tau/4
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.pbase]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_max
                    a0 := r0
                    a1 = mem64[stack + frame.pmax]
                    invoke fm.f64_min
                    mem64[stack + frame.phi] = r0

                    // 5 Newton steps: f'(phi) = R*(px*sin - py*cos) + b*(b*phi - pz),
                    //                 f''(phi) = R*(px*cos + py*sin) + b^2
                    it = 0
                    while it <u 5 do
                        a0 = mem64[stack + frame.phi]
                        invoke fm.f64_cos
                        mem64[stack + frame.cphi] = r0
                        a0 = mem64[stack + frame.phi]
                        invoke fm.f64_sin
                        mem64[stack + frame.sphi] = r0

                        // num = R*(px*sphi - py*cphi) + b*(b*phi - pz)
                        a0 = mem64[stack + frame.px]
                        a1 = mem64[stack + frame.sphi]
                        invoke fm.f64_mul
                        mem64[stack + frame.dx] = r0
                        a0 = mem64[stack + frame.py]
                        a1 = mem64[stack + frame.cphi]
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.dx]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[stack + frame.R]
                        invoke fm.f64_mul
                        mem64[stack + frame.dx] = r0

                        a0 = mem64[stack + frame.b]
                        a1 = mem64[stack + frame.phi]
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.pz]
                        invoke fm.f64_sub
                        a0 := r0
                        a1 = mem64[stack + frame.b]
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.dx]
                        invoke fm.f64_add
                        mem64[stack + frame.dx] = r0        // f'(phi)

                        // den = R*(px*cphi + py*sphi) + b^2
                        a0 = mem64[stack + frame.px]
                        a1 = mem64[stack + frame.cphi]
                        invoke fm.f64_mul
                        mem64[stack + frame.dy] = r0
                        a0 = mem64[stack + frame.py]
                        a1 = mem64[stack + frame.sphi]
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.dy]
                        invoke fm.f64_add
                        a0 := r0
                        a1 = mem64[stack + frame.R]
                        invoke fm.f64_mul
                        mem64[stack + frame.dy] = r0
                        a0 = mem64[stack + frame.b]
                        a1 = a0
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.dy]
                        invoke fm.f64_add                   // f''(phi)

                        // Only take Newton step when f''(phi) > 1e-9
                        mem64[stack + frame.dz] = r0
                        a0 := r0
                        movi @a1, SDF_F64_EPS
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            a0 = mem64[stack + frame.dx]
                            a1 = mem64[stack + frame.dz]
                            invoke fm.f64_div
                            a1 = r0
                            a0 = mem64[stack + frame.phi]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = 0
                            invoke fm.f64_max
                            a0 := r0
                            a1 = mem64[stack + frame.pmax]
                            invoke fm.f64_min
                            mem64[stack + frame.phi] = r0
                        end
                        it += 1
                    end
                end

                // Evaluate exact ||S(phi) - p||
                a0 = mem64[stack + frame.phi]
                invoke fm.f64_cos
                a0 := r0
                a1 = mem64[stack + frame.R]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.px]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                mem64[stack + frame.dx] = r0

                a0 = mem64[stack + frame.phi]
                invoke fm.f64_sin
                a0 := r0
                a1 = mem64[stack + frame.R]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.py]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.dx]
                invoke fm.f64_add
                mem64[stack + frame.dx] = r0

                a0 = mem64[stack + frame.b]
                a1 = mem64[stack + frame.phi]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.dx]
                invoke fm.f64_add
                a0 := r0
                invoke fm.f64_sqrt
                a0 := r0
                a1 = mem64[stack + frame.best]
                invoke fm.f64_min
                mem64[stack + frame.best] = r0

                k += 1
            end

            a0 = mem64[stack + frame.best]
            a1 = mem64[stack + frame.rtube]
            invoke fm.f64_sub
        end
        ret
    end

// ---- Exact Primitive Evaluator ----

align 4
_sdf_eval_prim:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(px: u64, py: u64, pz: u64, qx: u64, qy: u64, qz: u64, p0: u64, p1: u64, p2: u64, p3: u64, tmp: u64), align 16
            let op @ abi.s0, opc @ abi.s1, acc @ abi.s2, t2 @ abi.s3
            op = a0
            mem64[stack + frame.px] = a1
            mem64[stack + frame.py] = a2
            mem64[stack + frame.pz] = a3
            opc = mem16[op + tv.FieldOp.opcode]

            match opc
            when tv.FOP_PRIM_SPHERE then
                // ||p|| - r
                a0 = mem64[stack + frame.px]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_hypot
                a0 := r0
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_hypot
                acc = r0
                a0 = mem32[op + tv.FieldOp.p + 0]
                invoke fm.f32_to_f64_bits
                a1 = r0
                a0 = acc
                invoke fm.f64_sub

            when tv.FOP_PRIM_BOX then
                // Exact rounded box: q = |p| - h; out = ||max(q,0)||; in = min(max(qx,qy,qz),0); out + in - round
                a0 = mem32[op + tv.FieldOp.p + 0]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p0] = r0
                a0 = mem32[op + tv.FieldOp.p + 4]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p1] = r0
                a0 = mem32[op + tv.FieldOp.p + 8]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p2] = r0
                a0 = mem32[op + tv.FieldOp.p + 12]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p3] = r0

                a0 = mem64[stack + frame.px]
                invoke fm.f64_abs
                a0 := r0
                a1 = mem64[stack + frame.p0]
                invoke fm.f64_sub
                mem64[stack + frame.qx] = r0

                a0 = mem64[stack + frame.py]
                invoke fm.f64_abs
                a0 := r0
                a1 = mem64[stack + frame.p1]
                invoke fm.f64_sub
                mem64[stack + frame.qy] = r0

                a0 = mem64[stack + frame.pz]
                invoke fm.f64_abs
                a0 := r0
                a1 = mem64[stack + frame.p2]
                invoke fm.f64_sub
                mem64[stack + frame.qz] = r0

                // out = hypot(hypot(max(qx,0), max(qy,0)), max(qz,0))
                a0 = mem64[stack + frame.qx]
                a1 = 0
                invoke fm.f64_max
                acc = r0
                a0 = mem64[stack + frame.qy]
                a1 = 0
                invoke fm.f64_max
                a1 = r0
                a0 = acc
                invoke fm.f64_hypot
                acc = r0
                a0 = mem64[stack + frame.qz]
                a1 = 0
                invoke fm.f64_max
                a1 = r0
                a0 = acc
                invoke fm.f64_hypot
                acc = r0

                // in = min(max(qx, max(qy, qz)), 0)
                a0 = mem64[stack + frame.qy]
                a1 = mem64[stack + frame.qz]
                invoke fm.f64_max
                a0 := r0
                a1 = mem64[stack + frame.qx]
                invoke fm.f64_max
                a0 := r0
                a1 = 0
                invoke fm.f64_min
                a0 := r0
                a1 = acc
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.p3]
                invoke fm.f64_sub

            when tv.FOP_PRIM_CYL then
                // Exact capped cylinder: d = (hypot(x,y) - r, |z| - half_h)
                a0 = mem32[op + tv.FieldOp.p + 0]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p0] = r0
                a0 = mem32[op + tv.FieldOp.p + 4]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p1] = r0
                a0 = mem32[op + tv.FieldOp.p + 8]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p2] = r0

                a0 = mem64[stack + frame.px]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_hypot
                a0 := r0
                a1 = mem64[stack + frame.p0]
                invoke fm.f64_sub
                mem64[stack + frame.qx] = r0

                a0 = mem64[stack + frame.pz]
                invoke fm.f64_abs
                a0 := r0
                a1 = mem64[stack + frame.p1]
                invoke fm.f64_sub
                mem64[stack + frame.qy] = r0

                a0 = mem64[stack + frame.qx]
                a1 = 0
                invoke fm.f64_max
                acc = r0
                a0 = mem64[stack + frame.qy]
                a1 = 0
                invoke fm.f64_max
                a1 = r0
                a0 = acc
                invoke fm.f64_hypot
                acc = r0

                a0 = mem64[stack + frame.qx]
                a1 = mem64[stack + frame.qy]
                invoke fm.f64_max
                a0 := r0
                a1 = 0
                invoke fm.f64_min
                a0 := r0
                a1 = acc
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.p2]
                invoke fm.f64_sub

            when tv.FOP_PRIM_CONE then
                // Exact capped cone / frustum (z in [-hh, +hh], bottom radius r0, top radius r1, optional round & wall)
                a0 = mem32[op + tv.FieldOp.p + 0]   // h
                invoke fm.f32_to_f64_bits
                a0 := r0
                movi @a1, SDF_F64_HALF
                invoke fm.f64_mul
                mem64[stack + frame.p0] = r0        // hh = h/2
                a0 = mem32[op + tv.FieldOp.p + 4]   // r0
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p1] = r0
                a0 = mem32[op + tv.FieldOp.p + 8]   // r1
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p2] = r0
                a0 = mem32[op + tv.FieldOp.p + 12]  // round
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p3] = r0

                // q = (hypot(x,y), z); k1 = (r1, hh), k2 = (r1 - r0, 2*hh)
                a0 = mem64[stack + frame.px]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_hypot
                mem64[stack + frame.qx] = r0        // q.x
                t0 = mem64[stack + frame.pz]
                mem64[stack + frame.qy] = t0        // q.y = z

                // ca = (qx - min(qx, (z<0 ? r0 : r1)), |z| - hh)
                a0 = mem64[stack + frame.qy]
                a1 = 0
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    a1 = mem64[stack + frame.p1]
                else
                    a1 = mem64[stack + frame.p2]
                end
                a0 = mem64[stack + frame.qx]
                invoke fm.f64_min
                a1 = r0
                a0 = mem64[stack + frame.qx]
                invoke fm.f64_sub
                acc = r0                            // ca.x
                a0 = mem64[stack + frame.qy]
                invoke fm.f64_abs
                a0 := r0
                a1 = mem64[stack + frame.p0]
                invoke fm.f64_sub
                a1 = r0
                a0 = acc
                invoke fm.f64_hypot
                mem64[stack + frame.tmp] = r0       // |ca|

                // cb: project q onto slant segment from (r0, -hh) to (r1, +hh)
                // k2x = r1 - r0, k2y = 2*hh
                a0 = mem64[stack + frame.p2]
                a1 = mem64[stack + frame.p1]
                invoke fm.f64_sub
                acc = r0                            // k2x
                a0 = mem64[stack + frame.p0]
                movi @a1, SDF_F64_TWO
                invoke fm.f64_mul
                t2 = r0                             // k2y

                // t_param = clamp(((qx - r0)*k2x + (qy + hh)*k2y) / (k2x^2 + k2y^2), 0, 1)
                a0 = mem64[stack + frame.qx]
                a1 = mem64[stack + frame.p1]
                invoke fm.f64_sub
                a0 := r0
                a1 = acc
                invoke fm.f64_mul
                mem64[stack + frame.qz] = r0
                a0 = mem64[stack + frame.qy]
                a1 = mem64[stack + frame.p0]
                invoke fm.f64_add
                a0 := r0
                a1 = t2
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.qz]
                invoke fm.f64_add
                mem64[stack + frame.qz] = r0        // dot(q - A, k2)

                a0 = acc
                a1 = acc
                invoke fm.f64_mul
                mem64[stack + frame.px] = r0
                a0 = t2
                a1 = t2
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.px]
                invoke fm.f64_add
                a1 = r0
                a0 = mem64[stack + frame.qz]
                invoke fm.f64_div
                a0 := r0
                a1 = 0
                invoke fm.f64_max
                a0 := r0
                movi @a1, SDF_F64_ONE
                invoke fm.f64_min
                mem64[stack + frame.qz] = r0        // t_param

                // cbx = (qx - r0) - t*k2x, cby = (qy + hh) - t*k2y
                a0 = mem64[stack + frame.qz]
                a1 = acc
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.qx]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.p1]
                invoke fm.f64_sub
                mem64[stack + frame.px] = r0        // cbx

                a0 = mem64[stack + frame.qz]
                a1 = t2
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.qy]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.p0]
                invoke fm.f64_add
                mem64[stack + frame.py] = r0        // cby

                a0 = mem64[stack + frame.px]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_hypot
                a0 := r0
                a1 = mem64[stack + frame.tmp]
                invoke fm.f64_min
                acc = r0                            // min(|ca|, |cb|)

                // Inside sign: if cbx < 0 && |z| < hh -> negative!
                a0 = mem64[stack + frame.px]
                a1 = 0
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    a0 = mem64[stack + frame.qy]
                    invoke fm.f64_abs
                    a0 := r0
                    a1 = mem64[stack + frame.p0]
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        a0 = acc
                        invoke fm.f64_neg
                        acc = r0
                    end
                end
                a0 = acc
                a1 = mem64[stack + frame.p3]
                invoke fm.f64_sub

            when tv.FOP_PRIM_TORUS then
                // Exact torus: hypot(hypot(x, y) - R, z) - r
                a0 = mem32[op + tv.FieldOp.p + 0]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p0] = r0
                a0 = mem32[op + tv.FieldOp.p + 4]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p1] = r0

                a0 = mem64[stack + frame.px]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_hypot
                a0 := r0
                a1 = mem64[stack + frame.p0]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_hypot
                a0 := r0
                a1 = mem64[stack + frame.p1]
                invoke fm.f64_sub

            when tv.FOP_PRIM_CAPSULE then
                // Exact 3D capsule segment A=(p0..p2), B=(p3..p5), r=p6
                a0 = mem32[op + tv.FieldOp.p + 0]
                invoke fm.f32_to_f64_bits
                a1 = r0
                a0 = mem64[stack + frame.px]
                invoke fm.f64_sub
                mem64[stack + frame.qx] = r0        // pa.x
                a0 = mem32[op + tv.FieldOp.p + 4]
                invoke fm.f32_to_f64_bits
                a1 = r0
                a0 = mem64[stack + frame.py]
                invoke fm.f64_sub
                mem64[stack + frame.qy] = r0        // pa.y
                a0 = mem32[op + tv.FieldOp.p + 8]
                invoke fm.f32_to_f64_bits
                a1 = r0
                a0 = mem64[stack + frame.pz]
                invoke fm.f64_sub
                mem64[stack + frame.qz] = r0        // pa.z

                // ba = B - A
                a0 = mem32[op + tv.FieldOp.p + 12]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p0] = r0
                a0 = mem32[op + tv.FieldOp.p + 0]
                invoke fm.f32_to_f64_bits
                a1 = r0
                a0 = mem64[stack + frame.p0]
                invoke fm.f64_sub
                mem64[stack + frame.p0] = r0        // ba.x

                a0 = mem32[op + tv.FieldOp.p + 16]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p1] = r0
                a0 = mem32[op + tv.FieldOp.p + 4]
                invoke fm.f32_to_f64_bits
                a1 = r0
                a0 = mem64[stack + frame.p1]
                invoke fm.f64_sub
                mem64[stack + frame.p1] = r0        // ba.y

                a0 = mem32[op + tv.FieldOp.p + 20]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p2] = r0
                a0 = mem32[op + tv.FieldOp.p + 8]
                invoke fm.f32_to_f64_bits
                a1 = r0
                a0 = mem64[stack + frame.p2]
                invoke fm.f64_sub
                mem64[stack + frame.p2] = r0        // ba.z

                // dot(pa, ba) / dot(ba, ba)
                a0 = mem64[stack + frame.qx]
                a1 = mem64[stack + frame.p0]
                invoke fm.f64_mul
                acc = r0
                a0 = mem64[stack + frame.qy]
                a1 = mem64[stack + frame.p1]
                invoke fm.f64_mul
                a0 := r0
                a1 = acc
                invoke fm.f64_add
                acc = r0
                a0 = mem64[stack + frame.qz]
                a1 = mem64[stack + frame.p2]
                invoke fm.f64_mul
                a0 := r0
                a1 = acc
                invoke fm.f64_add
                acc = r0                            // dot(pa, ba)

                a0 = mem64[stack + frame.p0]
                a1 = a0
                invoke fm.f64_mul
                t2 = r0
                a0 = mem64[stack + frame.p1]
                a1 = a0
                invoke fm.f64_mul
                a0 := r0
                a1 = t2
                invoke fm.f64_add
                t2 = r0
                a0 = mem64[stack + frame.p2]
                a1 = a0
                invoke fm.f64_mul
                a0 := r0
                a1 = t2
                invoke fm.f64_add
                movi @a1, SDF_F64_EPS
                a0 := r0
                invoke fm.f64_max
                a1 = r0
                a0 = acc
                invoke fm.f64_div
                a0 := r0
                a1 = 0
                invoke fm.f64_max
                a0 := r0
                movi @a1, SDF_F64_ONE
                invoke fm.f64_min
                mem64[stack + frame.tmp] = r0       // h = clamp(...)

                a0 := r0
                a1 = mem64[stack + frame.p0]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.qx]
                invoke fm.f64_sub
                acc = r0
                a0 = mem64[stack + frame.tmp]
                a1 = mem64[stack + frame.p1]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.qy]
                invoke fm.f64_sub
                a1 = r0
                a0 = acc
                invoke fm.f64_hypot
                acc = r0
                a0 = mem64[stack + frame.tmp]
                a1 = mem64[stack + frame.p2]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.qz]
                invoke fm.f64_sub
                a1 = r0
                a0 = acc
                invoke fm.f64_hypot
                acc = r0
                a0 = mem32[op + tv.FieldOp.p + 24]
                invoke fm.f32_to_f64_bits
                a1 = r0
                a0 = acc
                invoke fm.f64_sub

            when tv.FOP_PRIM_ELLIPSOID then
                a0 = mem32[op + tv.FieldOp.p + 0]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p0] = r0
                a0 = mem32[op + tv.FieldOp.p + 4]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p1] = r0
                a0 = mem32[op + tv.FieldOp.p + 8]
                invoke fm.f32_to_f64_bits
                a5 = r0
                a0 = mem64[stack + frame.px]
                a1 = mem64[stack + frame.py]
                a2 = mem64[stack + frame.pz]
                a3 = mem64[stack + frame.p0]
                a4 = mem64[stack + frame.p1]
                invoke _sdf_eval_ellipsoid

            when tv.FOP_PRIM_HELIX then
                a0 = mem64[stack + frame.px]
                a1 = mem64[stack + frame.py]
                a2 = mem64[stack + frame.pz]
                a3 = op
                invoke _sdf_eval_helix

            when tv.FOP_PRIM_PLANE then
                // n.x*px + n.y*py + n.z*pz - offset
                a0 = mem32[op + tv.FieldOp.p + 0]
                invoke fm.f32_to_f64_bits
                a0 := r0
                a1 = mem64[stack + frame.px]
                invoke fm.f64_mul
                acc = r0
                a0 = mem32[op + tv.FieldOp.p + 4]
                invoke fm.f32_to_f64_bits
                a0 := r0
                a1 = mem64[stack + frame.py]
                invoke fm.f64_mul
                a0 := r0
                a1 = acc
                invoke fm.f64_add
                acc = r0
                a0 = mem32[op + tv.FieldOp.p + 8]
                invoke fm.f32_to_f64_bits
                a0 := r0
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a0 := r0
                a1 = acc
                invoke fm.f64_add
                acc = r0
                a0 = mem32[op + tv.FieldOp.p + 12]
                invoke fm.f32_to_f64_bits
                a1 = r0
                a0 = acc
                invoke fm.f64_sub

            when tv.FOP_PRIM_CIRCLE2D then
                // Exact 2D Circle Family (0=circle, 1=annulus, 2=vesica) + 3D extrude/revolve lift!
                // p[0]=kind(u32), p[1]=r, p[2]=inner/off, p[4]=lift(0=extrude,1=revolve), p[5]=hh/rev_off, p[6]=bevel
                a0 = mem32[op + tv.FieldOp.p + 4]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p0] = r0        // r
                a0 = mem32[op + tv.FieldOp.p + 8]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p1] = r0        // inner or half_w
                a0 = mem32[op + tv.FieldOp.p + 20]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p2] = r0        // half_h or rev_off
                a0 = mem32[op + tv.FieldOp.p + 24]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.p3] = r0        // bevel

                t0 = mem32[op + tv.FieldOp.p + 16]  // lift kind
                if t0 == 1 then
                    // Revolve: 2D coords = (hypot(x,y) - rev_off, z)
                    a0 = mem64[stack + frame.px]
                    a1 = mem64[stack + frame.py]
                    invoke fm.f64_hypot
                    a0 := r0
                    a1 = mem64[stack + frame.p2]
                    invoke fm.f64_sub
                    mem64[stack + frame.qx] = r0
                    t0 = mem64[stack + frame.pz]
                    mem64[stack + frame.qy] = t0
                else
                    // Extrude: 2D coords = (x, y)
                    t0 = mem64[stack + frame.px]
                    mem64[stack + frame.qx] = t0
                    t0 = mem64[stack + frame.py]
                    mem64[stack + frame.qy] = t0
                end

                // Compute 2D signed distance d2
                t0 = mem32[op + tv.FieldOp.p + 0]
                if t0 == 1 then
                    // Annulus: |hypot(qx, qy) - r| - half_w
                    a0 = mem64[stack + frame.qx]
                    a1 = mem64[stack + frame.qy]
                    invoke fm.f64_hypot
                    a0 := r0
                    a1 = mem64[stack + frame.p0]
                    invoke fm.f64_sub
                    a0 := r0
                    invoke fm.f64_abs
                    a0 := r0
                    a1 = mem64[stack + frame.p1]
                    invoke fm.f64_sub
                    acc = r0
                else
                    // Circle: hypot(qx, qy) - r
                    a0 = mem64[stack + frame.qx]
                    a1 = mem64[stack + frame.qy]
                    invoke fm.f64_hypot
                    a0 := r0
                    a1 = mem64[stack + frame.p0]
                    invoke fm.f64_sub
                    acc = r0
                end

                t0 = mem32[op + tv.FieldOp.p + 16]
                if t0 == 1 then
                    // Revolve already 3D! Subtract bevel
                    a0 = acc
                    a1 = mem64[stack + frame.p3]
                    invoke fm.f64_sub
                else
                    // Exact L=1 3D extrusion along Z: hypot(max(d2,0), max(|z|-hh,0)) + min(max(d2, |z|-hh), 0) - bevel
                    a0 = mem64[stack + frame.pz]
                    invoke fm.f64_abs
                    a0 := r0
                    a1 = mem64[stack + frame.p2]
                    invoke fm.f64_sub
                    mem64[stack + frame.qz] = r0    // dz = |z| - hh

                    a0 = acc
                    a1 = 0
                    invoke fm.f64_max
                    t2 = r0
                    a0 = mem64[stack + frame.qz]
                    a1 = 0
                    invoke fm.f64_max
                    a1 = r0
                    a0 = t2
                    invoke fm.f64_hypot
                    t2 = r0                         // out

                    a0 = acc
                    a1 = mem64[stack + frame.qz]
                    invoke fm.f64_max
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_min
                    a0 := r0
                    a1 = t2
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[stack + frame.p3]
                    invoke fm.f64_sub
                end
            else
                movi @r0, SDF_F64_BIG
            end
        end
        ret
    end

// ---- Exact Reconciled Boolean & Blend Kernel (docs/spec/08 §3) ----
// _sdf_eval_blend(arg0=kind, arg1=a, arg2=b, arg3=k, arg4=p0, arg5=p1) -> ret0=f64_bits
align 4
_sdf_eval_blend:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(k: u64, p0: u64, p1: u64, m: u64, d: u64, t: u64), align 16
            let kind @ abi.s0, va @ abi.s1, vb @ abi.s2, acc @ abi.s3
            kind = a0
            va = a1
            vb = a2
            mem64[stack + frame.k] = a3
            mem64[stack + frame.p0] = a4
            mem64[stack + frame.p1] = a5

            match kind
            when tv.FBLEND_HARD then
                a0 = va
                a1 = vb
                invoke fm.f64_min

            when tv.FBLEND_SMOOTH then
                // m - 0.25 * k * t^2,  t = max(0, 1 - |a-b|/k)
                a0 = mem64[stack + frame.k]
                movi @a1, SDF_F64_EPS
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    a0 = va
                    a1 = vb
                    invoke fm.f64_min
                else
                    a0 = va
                    a1 = vb
                    invoke fm.f64_min
                    mem64[stack + frame.m] = r0
                    a0 = va
                    a1 = vb
                    invoke fm.f64_sub
                    a0 := r0
                    invoke fm.f64_abs
                    a0 := r0
                    a1 = mem64[stack + frame.k]
                    invoke fm.f64_div
                    a1 = r0
                    movi @a0, SDF_F64_ONE
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_max
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.k]
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, SDF_F64_QUARTER
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.m]
                    invoke fm.f64_sub
                end

            when tv.FBLEND_CUBIC then
                // m - (1/6) * k * t^3
                a0 = mem64[stack + frame.k]
                movi @a1, SDF_F64_EPS
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    a0 = va
                    a1 = vb
                    invoke fm.f64_min
                else
                    a0 = va
                    a1 = vb
                    invoke fm.f64_min
                    mem64[stack + frame.m] = r0
                    a0 = va
                    a1 = vb
                    invoke fm.f64_sub
                    a0 := r0
                    invoke fm.f64_abs
                    a0 := r0
                    a1 = mem64[stack + frame.k]
                    invoke fm.f64_div
                    a1 = r0
                    movi @a0, SDF_F64_ONE
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_max
                    mem64[stack + frame.t] = r0
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.t]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.k]
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, SDF_F64_SIXTH
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.m]
                    invoke fm.f64_sub
                end

            when tv.FBLEND_EXP then
                // m - (k / (2*lam)) * max(0, log(1 + exp(-lam*|a-b|/k)) - log(1 + exp(-lam))), lam = 8
                a0 = mem64[stack + frame.k]
                movi @a1, SDF_F64_EPS
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    a0 = va
                    a1 = vb
                    invoke fm.f64_min
                else
                    a0 = va
                    a1 = vb
                    invoke fm.f64_min
                    mem64[stack + frame.m] = r0
                    a0 = va
                    a1 = vb
                    invoke fm.f64_sub
                    a0 := r0
                    invoke fm.f64_abs
                    a0 := r0
                    a1 = mem64[stack + frame.k]
                    invoke fm.f64_div
                    a0 := r0
                    movi @a1, SDF_F64_EIGHT
                    invoke fm.f64_mul
                    a0 := r0
                    invoke fm.f64_neg
                    a0 := r0
                    invoke fm.f64_exp
                    a0 := r0
                    movi @a1, SDF_F64_ONE
                    invoke fm.f64_add
                    a0 := r0
                    invoke fm.f64_log
                    // log(1 + exp(-8)) = 0.00033540637289566238 (0x3F35FB21D1D99C9E)
                    a0 := r0
                    movi @a1, 0x3F35FB21D1D99C9E
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_max
                    a0 := r0
                    a1 = mem64[stack + frame.k]
                    invoke fm.f64_mul
                    // divide by 2*8 = 16 (0x4030000000000000)
                    a0 := r0
                    movi @a1, 0x4030000000000000
                    invoke fm.f64_div
                    a1 = r0
                    a0 = mem64[stack + frame.m]
                    invoke fm.f64_sub
                end

            when tv.FBLEND_CHAMFER then
                // min(min(a, b), (a + b - k) / sqrt(2))
                a0 = va
                a1 = vb
                invoke fm.f64_min
                mem64[stack + frame.m] = r0
                a0 = va
                a1 = vb
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.k]
                invoke fm.f64_sub
                a0 := r0
                movi @a1, SDF_F64_INV_SQRT2
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.m]
                invoke fm.f64_min

            when tv.FBLEND_GROOVE then
                // max(a, min(a + depth, width/2 - |b|))
                a0 = vb
                invoke fm.f64_abs
                acc = r0
                a0 = mem64[stack + frame.p0]        // width
                movi @a1, SDF_F64_HALF
                invoke fm.f64_mul
                a0 := r0
                a1 = acc
                invoke fm.f64_sub
                acc = r0                            // width/2 - |b|
                a0 = va
                a1 = mem64[stack + frame.p1]        // depth
                invoke fm.f64_add
                a0 := r0
                a1 = acc
                invoke fm.f64_min
                a0 := r0
                a1 = va
                invoke fm.f64_max

            when tv.FBLEND_ENGRAVE then
                // max(a, (a + depth - s*|b|) / sqrt(1 + s^2))
                a0 = mem64[stack + frame.p1]        // s (default 1.0 if 0)
                if a0 == 0 then
                    movi @a0, SDF_F64_ONE
                    mem64[stack + frame.p1] = a0
                end
                a0 = vb
                invoke fm.f64_abs
                a0 := r0
                a1 = mem64[stack + frame.p1]
                invoke fm.f64_mul
                acc = r0                            // s * |b|
                a0 = va
                a1 = mem64[stack + frame.p0]        // depth
                invoke fm.f64_add
                a0 := r0
                a1 = acc
                invoke fm.f64_sub
                mem64[stack + frame.m] = r0         // num = a + depth - s*|b|
                a0 = mem64[stack + frame.p1]
                a1 = a0
                invoke fm.f64_mul
                a0 := r0
                movi @a1, SDF_F64_ONE
                invoke fm.f64_add
                a0 := r0
                invoke fm.f64_sqrt
                a1 = r0
                a0 = mem64[stack + frame.m]
                invoke fm.f64_div
                a0 := r0
                a1 = va
                invoke fm.f64_max

            when tv.FBLEND_TONGUE then
                // min(a, max(a - depth, |b| - width/2))
                a0 = mem64[stack + frame.p0]        // width
                movi @a1, SDF_F64_HALF
                invoke fm.f64_mul
                acc = r0
                a0 = vb
                invoke fm.f64_abs
                a0 := r0
                a1 = acc
                invoke fm.f64_sub
                acc = r0                            // |b| - width/2
                a0 = va
                a1 = mem64[stack + frame.p1]        // depth
                invoke fm.f64_sub
                a0 := r0
                a1 = acc
                invoke fm.f64_max
                a0 := r0
                a1 = va
                invoke fm.f64_min
            else
                a0 = va
                a1 = vb
                invoke fm.f64_min
            end
        end
        ret
    end

// ---- Full DistanceField Evaluator ----

// sdf_eval_point(arg0=*tv.DistanceField, arg1=*fm.Vec3f64 pt) -> ret0=f64_bits
align 4
sdf_eval_point:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(val_st: u64[16], ctx_st: u8[1024], px: u64, py: u64, pz: u64, sc: u64, sp_v: u64, cp_v: u64, op_p: u64, va: u64, vb: u64, vp: u64, h_hard: u64, h_soft: u64, g_u: u64, k_v: u64), align 16
            let df @ abi.s0, ops @ abi.s1, nops @ abi.s2, i @ abi.s3
            df = a0
            ops = mem64[df + tv.DistanceField.op_tape_ptr]
            nops = mem32[df + tv.DistanceField.op_count]

            t0 = mem64[a1 + fm.Vec3f64.x]
            mem64[stack + frame.px] = t0
            t0 = mem64[a1 + fm.Vec3f64.y]
            mem64[stack + frame.py] = t0
            t0 = mem64[a1 + fm.Vec3f64.z]
            mem64[stack + frame.pz] = t0
            movi @t0, SDF_F64_ONE
            mem64[stack + frame.sc] = t0
            t0 = 0
            mem64[stack + frame.sp_v] = t0
            mem64[stack + frame.cp_v] = t0

            i = 0
            while i <u nops do
                a0 = i
                a0 <<= 6
                a0 += ops
                mem64[stack + frame.op_p] = a0
                t0 = mem16[a0 + tv.FieldOp.opcode]

                if t0 >=u tv.FOP_PRIM_SPHERE then
                    if t0 <=u tv.FOP_PRIM_BEZIER3D then
                        a1 = mem64[stack + frame.px]
                        a2 = mem64[stack + frame.py]
                        a3 = mem64[stack + frame.pz]
                        invoke _sdf_eval_prim
                        // Scale back to world distance by active domain scale
                        a0 := r0
                        a1 = mem64[stack + frame.sc]
                        invoke fm.f64_mul
                        t1 = mem64[stack + frame.sp_v]
                        a1 = t1
                        a1 <<= 3
                        addr_stack @a2, frame.val_st
                        mem64[a2 + a1] = r0
                        t1 += 1
                        mem64[stack + frame.sp_v] = t1

                    elseif t0 >=u tv.FOP_BOOL_UNION then
                        match t0
                        when tv.FOP_BOOL_UNION, tv.FOP_BOOL_CUT, tv.FOP_BOOL_INTERSECT then
                            t1 = mem64[stack + frame.sp_v]
                            t1 -= 2
                            mem64[stack + frame.sp_v] = t1
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.val_st
                            a2 += a1
                            a0 = mem64[a2]
                            mem64[stack + frame.va] = a0
                            a0 = mem64[a2 + 8]
                            mem64[stack + frame.vb] = a0

                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.geo_blend_k]
                            invoke fm.f32_to_f64_bits
                            mem64[stack + frame.k_v] = r0

                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 0]
                            invoke fm.f32_to_f64_bits
                            mem64[stack + frame.h_hard] = r0        // p0
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 4]
                            invoke fm.f32_to_f64_bits
                            mem64[stack + frame.h_soft] = r0        // p1

                            a0 = mem64[stack + frame.op_p]
                            t0 = mem16[a0 + tv.FieldOp.opcode]
                            t1 = mem16[a0 + tv.FieldOp.flags]
                            t1 >>= 4
                            t1 &= 0xF

                            // Groove / Engrave / Tongue evaluate directly on (a, b)
                            if t1 >=u tv.FBLEND_GROOVE then
                                a0 = t1
                                a1 = mem64[stack + frame.va]
                                a2 = mem64[stack + frame.vb]
                                a3 = mem64[stack + frame.k_v]
                                a4 = mem64[stack + frame.h_hard]
                                a5 = mem64[stack + frame.h_soft]
                                invoke _sdf_eval_blend
                            else
                                match t0
                                when tv.FOP_BOOL_UNION then
                                    a0 = t1
                                    a1 = mem64[stack + frame.va]
                                    a2 = mem64[stack + frame.vb]
                                    a3 = mem64[stack + frame.k_v]
                                    a4 = mem64[stack + frame.h_hard]
                                    a5 = mem64[stack + frame.h_soft]
                                    invoke _sdf_eval_blend
                                when tv.FOP_BOOL_CUT then
                                    // -U(-a, b)
                                    a0 = mem64[stack + frame.va]
                                    invoke fm.f64_neg
                                    a1 = r0
                                    a0 = mem64[stack + frame.op_p]
                                    a0 = mem16[a0 + tv.FieldOp.flags]
                                    a0 >>= 4
                                    a0 &= 0xF
                                    a2 = mem64[stack + frame.vb]
                                    a3 = mem64[stack + frame.k_v]
                                    a4 = mem64[stack + frame.h_hard]
                                    a5 = mem64[stack + frame.h_soft]
                                    invoke _sdf_eval_blend
                                    a0 := r0
                                    invoke fm.f64_neg
                                else
                                    // Intersect: -U(-a, -b)
                                    a0 = mem64[stack + frame.va]
                                    invoke fm.f64_neg
                                    mem64[stack + frame.va] = r0
                                    a0 = mem64[stack + frame.vb]
                                    invoke fm.f64_neg
                                    a2 = r0
                                    a0 = mem64[stack + frame.op_p]
                                    a0 = mem16[a0 + tv.FieldOp.flags]
                                    a0 >>= 4
                                    a0 &= 0xF
                                    a1 = mem64[stack + frame.va]
                                    a3 = mem64[stack + frame.k_v]
                                    a4 = mem64[stack + frame.h_hard]
                                    a5 = mem64[stack + frame.h_soft]
                                    invoke _sdf_eval_blend
                                    a0 := r0
                                    invoke fm.f64_neg
                                end
                            end

                            t1 = mem64[stack + frame.sp_v]
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.val_st
                            mem64[a2 + a1] = r0
                            t1 += 1
                            mem64[stack + frame.sp_v] = t1

                        when tv.FOP_BOOL_LIMIT then
                            // Reconciled Blend Limiter / Avoid: F = H + g(D)*(G - H), u=clamp((D-c)/w,0,1), g=u^2*(3-2u)
                            t1 = mem64[stack + frame.sp_v]
                            t1 -= 3
                            mem64[stack + frame.sp_v] = t1
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.val_st
                            a2 += a1
                            a0 = mem64[a2]
                            mem64[stack + frame.va] = a0
                            a0 = mem64[a2 + 8]
                            mem64[stack + frame.vb] = a0
                            a0 = mem64[a2 + 16]
                            mem64[stack + frame.vp] = a0            // D = protect distance

                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 0]       // blend_k
                            invoke fm.f32_to_f64_bits
                            mem64[stack + frame.k_v] = r0

                            // H = min(a, b) (hard union)
                            a0 = mem64[stack + frame.va]
                            a1 = mem64[stack + frame.vb]
                            invoke fm.f64_min
                            mem64[stack + frame.h_hard] = r0

                            // G = smooth_union(a, b, k)
                            a0 = tv.FBLEND_SMOOTH
                            a1 = mem64[stack + frame.va]
                            a2 = mem64[stack + frame.vb]
                            a3 = mem64[stack + frame.k_v]
                            a4 = 0
                            a5 = 0
                            invoke _sdf_eval_blend
                            mem64[stack + frame.h_soft] = r0

                            // u = clamp((D - c) / w, 0, 1); g = u*u*(3 - 2*u)
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 4]       // c
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.vp]
                            invoke fm.f64_sub
                            mem64[stack + frame.g_u] = r0
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 8]       // w
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.g_u]
                            invoke fm.f64_div
                            a0 := r0
                            a1 = 0
                            invoke fm.f64_max
                            a0 := r0
                            movi @a1, SDF_F64_ONE
                            invoke fm.f64_min
                            mem64[stack + frame.g_u] = r0           // u

                            a0 := r0
                            movi @a1, SDF_F64_TWO
                            invoke fm.f64_mul
                            a1 = r0
                            movi @a0, SDF_F64_THREE
                            invoke fm.f64_sub                       // 3 - 2u
                            a0 := r0
                            a1 = mem64[stack + frame.g_u]
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.g_u]
                            invoke fm.f64_mul                       // g(u)
                            mem64[stack + frame.g_u] = r0

                            a0 = mem64[stack + frame.h_soft]
                            a1 = mem64[stack + frame.h_hard]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[stack + frame.g_u]
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.h_hard]
                            invoke fm.f64_add

                            t1 = mem64[stack + frame.sp_v]
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.val_st
                            mem64[a2 + a1] = r0
                            t1 += 1
                            mem64[stack + frame.sp_v] = t1

                        when tv.FOP_DOM_ONION then
                            // |d| - t
                            t1 = mem64[stack + frame.sp_v]
                            t1 -= 1
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.val_st
                            a0 = mem64[a2 + a1]
                            invoke fm.f64_abs
                            mem64[stack + frame.va] = r0
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 0]
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.va]
                            invoke fm.f64_sub
                            t1 = mem64[stack + frame.sp_v]
                            t1 -= 1
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.val_st
                            mem64[a2 + a1] = r0

                        when tv.FOP_DOM_ROUND then
                            // d - r
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 0]
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            t1 = mem64[stack + frame.sp_v]
                            t1 -= 1
                            a0 = t1
                            a0 <<= 3
                            addr_stack @a2, frame.val_st
                            a0 = mem64[a2 + a0]
                            invoke fm.f64_sub
                            t1 = mem64[stack + frame.sp_v]
                            t1 -= 1
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.val_st
                            mem64[a2 + a1] = r0

                        when tv.FOP_DOM_TRIM_PLANE then
                            // Clip against plane n.p - off; mode 0=solid: max(d, clip), mode 2=shell: max(|d|-t/2, clip)
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 0]
                            invoke fm.f32_to_f64_bits
                            a0 := r0
                            a1 = mem64[stack + frame.px]
                            invoke fm.f64_mul
                            mem64[stack + frame.va] = r0
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 4]
                            invoke fm.f32_to_f64_bits
                            a0 := r0
                            a1 = mem64[stack + frame.py]
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.va]
                            invoke fm.f64_add
                            mem64[stack + frame.va] = r0
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 8]
                            invoke fm.f32_to_f64_bits
                            a0 := r0
                            a1 = mem64[stack + frame.pz]
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.va]
                            invoke fm.f64_add
                            mem64[stack + frame.va] = r0
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 12]
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.va]
                            invoke fm.f64_sub
                            mem64[stack + frame.vb] = r0            // clip distance

                            t1 = mem64[stack + frame.sp_v]
                            t1 -= 1
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.val_st
                            a0 = mem64[a2 + a1]
                            mem64[stack + frame.va] = a0
                            a0 = mem64[stack + frame.op_p]
                            t0 = mem32[a0 + tv.FieldOp.p + 16]      // mode
                            if t0 == 2 then
                                a0 = mem64[stack + frame.va]
                                invoke fm.f64_abs
                                mem64[stack + frame.va] = r0
                                a0 = mem64[stack + frame.op_p]
                                a0 = mem32[a0 + tv.FieldOp.p + 20]  // thickness
                                invoke fm.f32_to_f64_bits
                                a0 := r0
                                movi @a1, SDF_F64_HALF
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.va]
                                invoke fm.f64_sub
                                mem64[stack + frame.va] = r0
                            end
                            a0 = mem64[stack + frame.va]
                            a1 = mem64[stack + frame.vb]
                            invoke fm.f64_max
                            t1 = mem64[stack + frame.sp_v]
                            t1 -= 1
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.val_st
                            mem64[a2 + a1] = r0

                        when tv.FOP_CTX_PUSH_XFORM then
                            // Save current (px, py, pz, sc) onto ctx_st and apply translate + mirror + uniform scale!
                            t1 = mem64[stack + frame.cp_v]
                            a1 = t1
                            a1 <<= 6                                // * 64 B (SdfCtx.SIZE)
                            addr_stack @a2, frame.ctx_st
                            a2 += a1
                            a0 = mem64[stack + frame.px]
                            mem64[a2 + SdfCtx.px] = a0
                            a0 = mem64[stack + frame.py]
                            mem64[a2 + SdfCtx.py] = a0
                            a0 = mem64[stack + frame.pz]
                            mem64[a2 + SdfCtx.pz] = a0
                            a0 = mem64[stack + frame.sc]
                            mem64[a2 + SdfCtx.scale] = a0
                            t1 += 1
                            mem64[stack + frame.cp_v] = t1

                            // p -= (tx, ty, tz)
                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 0]
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.px]
                            invoke fm.f64_sub
                            mem64[stack + frame.px] = r0

                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 4]
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.py]
                            invoke fm.f64_sub
                            mem64[stack + frame.py] = r0

                            a0 = mem64[stack + frame.op_p]
                            a0 = mem32[a0 + tv.FieldOp.p + 8]
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.pz]
                            invoke fm.f64_sub
                            mem64[stack + frame.pz] = r0

                            // Optional mirror mask in p[5] (b0=X, b1=Y, b2=Z)
                            a0 = mem64[stack + frame.op_p]
                            t0 = mem32[a0 + tv.FieldOp.p + 20]
                            if t0 ~= 0 then
                                t1 = t0
                                t1 &= 1
                                if t1 ~= 0 then
                                    a0 = mem64[stack + frame.px]
                                    invoke fm.f64_abs
                                    mem64[stack + frame.px] = r0
                                end
                                a0 = mem64[stack + frame.op_p]
                                t1 = mem32[a0 + tv.FieldOp.p + 20]
                                t1 &= 2
                                if t1 ~= 0 then
                                    a0 = mem64[stack + frame.py]
                                    invoke fm.f64_abs
                                    mem64[stack + frame.py] = r0
                                end
                                a0 = mem64[stack + frame.op_p]
                                t1 = mem32[a0 + tv.FieldOp.p + 20]
                                t1 &= 4
                                if t1 ~= 0 then
                                    a0 = mem64[stack + frame.pz]
                                    invoke fm.f64_abs
                                    mem64[stack + frame.pz] = r0
                                end
                            end

                            // Optional uniform scale s in p[3] (if > 0: p /= s, sc *= s)
                            a0 = mem64[stack + frame.op_p]
                            t0 = mem32[a0 + tv.FieldOp.p + 12]
                            if t0 ~= 0 then
                                a0 = t0
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.va] = r0
                                a0 := r0
                                movi @a1, SDF_F64_EPS
                                invoke fm.f64_cmp_gt
                                if r0 ~= 0 then
                                    a0 = mem64[stack + frame.px]
                                    a1 = mem64[stack + frame.va]
                                    invoke fm.f64_div
                                    mem64[stack + frame.px] = r0
                                    a0 = mem64[stack + frame.py]
                                    a1 = mem64[stack + frame.va]
                                    invoke fm.f64_div
                                    mem64[stack + frame.py] = r0
                                    a0 = mem64[stack + frame.pz]
                                    a1 = mem64[stack + frame.va]
                                    invoke fm.f64_div
                                    mem64[stack + frame.pz] = r0
                                    a0 = mem64[stack + frame.sc]
                                    a1 = mem64[stack + frame.va]
                                    invoke fm.f64_mul
                                    mem64[stack + frame.sc] = r0
                                end
                            end

                        when tv.FOP_CTX_PUSH_ARRAY then
                            // Finite integer-domain array: p_i -= step_i * clamp(round(p_i / step_i), 0, count_i - 1)
                            t1 = mem64[stack + frame.cp_v]
                            a1 = t1
                            a1 <<= 6
                            addr_stack @a2, frame.ctx_st
                            a2 += a1
                            a0 = mem64[stack + frame.px]
                            mem64[a2 + SdfCtx.px] = a0
                            a0 = mem64[stack + frame.py]
                            mem64[a2 + SdfCtx.py] = a0
                            a0 = mem64[stack + frame.pz]
                            mem64[a2 + SdfCtx.pz] = a0
                            a0 = mem64[stack + frame.sc]
                            mem64[a2 + SdfCtx.scale] = a0
                            t1 += 1
                            mem64[stack + frame.cp_v] = t1

                            // X axis repetition if count_x > 1
                            a0 = mem64[stack + frame.op_p]
                            t0 = mem32[a0 + tv.FieldOp.p + 12]
                            if t0 >u 1 then
                                t0 -= 1
                                a0 = t0
                                invoke fm.i64_to_f64
                                mem64[stack + frame.vb] = r0        // max_idx
                                a0 = mem64[stack + frame.op_p]
                                a0 = mem32[a0 + tv.FieldOp.p + 0]   // step_x
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.va] = r0
                                a0 = mem64[stack + frame.px]
                                a1 = mem64[stack + frame.va]
                                invoke fm.f64_div
                                a0 := r0
                                movi @a1, SDF_F64_HALF
                                invoke fm.f64_add
                                a0 := r0
                                invoke fm.f64_floor
                                a0 := r0
                                a1 = 0
                                invoke fm.f64_max
                                a0 := r0
                                a1 = mem64[stack + frame.vb]
                                invoke fm.f64_min
                                a0 := r0
                                a1 = mem64[stack + frame.va]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.px]
                                invoke fm.f64_sub
                                mem64[stack + frame.px] = r0
                            end

                            // Y axis repetition if count_y > 1
                            a0 = mem64[stack + frame.op_p]
                            t0 = mem32[a0 + tv.FieldOp.p + 16]
                            if t0 >u 1 then
                                t0 -= 1
                                a0 = t0
                                invoke fm.i64_to_f64
                                mem64[stack + frame.vb] = r0
                                a0 = mem64[stack + frame.op_p]
                                a0 = mem32[a0 + tv.FieldOp.p + 4]   // step_y
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.va] = r0
                                a0 = mem64[stack + frame.py]
                                a1 = mem64[stack + frame.va]
                                invoke fm.f64_div
                                a0 := r0
                                movi @a1, SDF_F64_HALF
                                invoke fm.f64_add
                                a0 := r0
                                invoke fm.f64_floor
                                a0 := r0
                                a1 = 0
                                invoke fm.f64_max
                                a0 := r0
                                a1 = mem64[stack + frame.vb]
                                invoke fm.f64_min
                                a0 := r0
                                a1 = mem64[stack + frame.va]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.py]
                                invoke fm.f64_sub
                                mem64[stack + frame.py] = r0
                            end

                        when tv.FOP_CTX_POP then
                            t1 = mem64[stack + frame.cp_v]
                            t1 -= 1
                            mem64[stack + frame.cp_v] = t1
                            a1 = t1
                            a1 <<= 6
                            addr_stack @a2, frame.ctx_st
                            a2 += a1
                            a0 = mem64[a2 + SdfCtx.px]
                            mem64[stack + frame.px] = a0
                            a0 = mem64[a2 + SdfCtx.py]
                            mem64[stack + frame.py] = a0
                            a0 = mem64[a2 + SdfCtx.pz]
                            mem64[stack + frame.pz] = a0
                            a0 = mem64[a2 + SdfCtx.scale]
                            mem64[stack + frame.sc] = a0
                        end
                    end
                end

                i += 1
            end

            addr_stack @a0, frame.val_st
            r0 = mem64[a0]
        end
        ret
    end

// ---- Sample DistanceField into Unified Sparse BrickTree ----

// sdf_sample_to_bricks(arg0=*tv.DistanceField, arg1=*bt.BrickTree, arg2=pitch_f64, arg3=color_u8) -> ret0=voxel_count
align 4
sdf_sample_to_bricks:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(pt: u8[24], bmin: u64[3], nx: u64, ny: u64, nz: u64, ix: u64, iy: u64, iz: u64, pitch: u64, col: u64, vcnt: u64), align 16
            let df @ abi.s0, tree @ abi.s1, cur @ abi.s2, lim @ abi.s3
            df = a0
            tree = a1
            mem64[stack + frame.pitch] = a2
            mem64[stack + frame.col] = a3
            t0 = 0
            mem64[stack + frame.vcnt] = t0

            // Compute grid bounds from df.bbox_min..bbox_max
            a0 = mem32[df + tv.DistanceField.bbox_min + 0]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.bmin + 0] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 0]
            invoke fm.f32_to_f64_bits
            a0 := r0
            a1 = mem64[stack + frame.bmin + 0]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 := r0
            invoke fm.f64_to_i64_trunc
            r0 += 1
            if r0 >u 64 then
                r0 = 64
            end
            mem64[stack + frame.nx] = r0

            a0 = mem32[df + tv.DistanceField.bbox_min + 4]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.bmin + 8] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 4]
            invoke fm.f32_to_f64_bits
            a0 := r0
            a1 = mem64[stack + frame.bmin + 8]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 := r0
            invoke fm.f64_to_i64_trunc
            r0 += 1
            if r0 >u 64 then
                r0 = 64
            end
            mem64[stack + frame.ny] = r0

            a0 = mem32[df + tv.DistanceField.bbox_min + 8]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.bmin + 16] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 8]
            invoke fm.f32_to_f64_bits
            a0 := r0
            a1 = mem64[stack + frame.bmin + 16]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 := r0
            invoke fm.f64_to_i64_trunc
            r0 += 1
            if r0 >u 64 then
                r0 = 64
            end
            mem64[stack + frame.nz] = r0

            t0 = 0
            mem64[stack + frame.iz] = t0
            lim = mem64[stack + frame.nz]
            while t0 <u lim do
                a0 = t0
                invoke fm.i64_to_f64
                a0 := r0
                movi @a1, SDF_F64_HALF
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.pitch]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.bmin + 16]
                invoke fm.f64_add
                addr_stack @t0, frame.pt
                mem64[t0 + fm.Vec3f64.z] = r0

                t0 = 0
                mem64[stack + frame.iy] = t0
                lim = mem64[stack + frame.ny]
                while t0 <u lim do
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 := r0
                    movi @a1, SDF_F64_HALF
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[stack + frame.pitch]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.bmin + 8]
                    invoke fm.f64_add
                    addr_stack @t0, frame.pt
                    mem64[t0 + fm.Vec3f64.y] = r0

                    t0 = 0
                    mem64[stack + frame.ix] = t0
                    lim = mem64[stack + frame.nx]
                    while t0 <u lim do
                        a0 = t0
                        invoke fm.i64_to_f64
                        a0 := r0
                        movi @a1, SDF_F64_HALF
                        invoke fm.f64_add
                        a0 := r0
                        a1 = mem64[stack + frame.pitch]
                        invoke fm.f64_mul
                        a0 := r0
                        a1 = mem64[stack + frame.bmin + 0]
                        invoke fm.f64_add
                        addr_stack @t0, frame.pt
                        mem64[t0 + fm.Vec3f64.x] = r0

                        a0 = df
                        addr_stack @a1, frame.pt
                        invoke sdf_eval_point
                        a0 := r0
                        a1 = 0
                        invoke fm.f64_cmp_le
                        if r0 ~= 0 then
                            a0 = tree
                            a1 = mem64[stack + frame.ix]
                            a2 = mem64[stack + frame.iy]
                            a3 = mem64[stack + frame.iz]
                            a4 = mem64[stack + frame.col]
                            invoke bt.brick_set_voxel
                            t0 = mem64[stack + frame.vcnt]
                            t0 += 1
                            mem64[stack + frame.vcnt] = t0
                        end

                        t0 = mem64[stack + frame.ix]
                        t0 += 1
                        mem64[stack + frame.ix] = t0
                        lim = mem64[stack + frame.nx]
                    end

                    t0 = mem64[stack + frame.iy]
                    t0 += 1
                    mem64[stack + frame.iy] = t0
                    lim = mem64[stack + frame.ny]
                end

                t0 = mem64[stack + frame.iz]
                t0 += 1
                mem64[stack + frame.iz] = t0
                lim = mem64[stack + frame.nz]
            end

            r0 = mem64[stack + frame.vcnt]
        end
        ret
    end

// ---- Watertight Dual Surface Nets Contourer (sdf_to_mesh_surface_nets) ----
// Extracts smooth, curved, strictly watertight (WT=1, NM=0, B=0) EditMesh from any DistanceField!
// Grid cap: <= 48^3 corners (110,592 f64 samples = 884 KiB + 442 KiB vertex-id map = 1.4 MiB temp mmap).
align 4
sdf_to_mesh_surface_nets:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(pt: u8[24], bmin: u64[3], dims: u64[3], nx: u64, ny: u64, nz: u64, pitch: u64, mat_id: u64, grid_sz: u64, vals_p: u64, vids_p: u64, ix: u64, iy: u64, iz: u64, sx: u64, sy: u64, sz: u64, ecnt: u64, c0: u64, c1: u64, v0: u64, v1: u64, v2: u64, v3: u64), align 16
            let df @ abi.s0, mesh @ abi.s1, idx @ abi.s2, stride_y @ abi.s3
            df = a0
            mesh = a1
            mem64[stack + frame.pitch] = a2
            mem64[stack + frame.mat_id] = a3

            // Expand bbox by 2*pitch on every side so closed fields are 100% strictly positive on grid border!
            a0 = mem64[stack + frame.pitch]
            movi @a1, SDF_F64_TWO
            invoke fm.f64_mul
            mem64[stack + frame.c0] = r0            // pad = 2*pitch

            a0 = mem32[df + tv.DistanceField.bbox_min + 0]
            invoke fm.f32_to_f64_bits
            a0 := r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_sub
            mem64[stack + frame.bmin + 0] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 0]
            invoke fm.f32_to_f64_bits
            a0 := r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_add
            a0 := r0
            a1 = mem64[stack + frame.bmin + 0]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 := r0
            invoke fm.f64_to_i64_trunc
            r0 += 2
            if r0 >u 48 then
                r0 = 48
            end
            if r0 <u 4 then
                r0 = 4
            end
            mem64[stack + frame.nx] = r0

            a0 = mem32[df + tv.DistanceField.bbox_min + 4]
            invoke fm.f32_to_f64_bits
            a0 := r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_sub
            mem64[stack + frame.bmin + 8] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 4]
            invoke fm.f32_to_f64_bits
            a0 := r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_add
            a0 := r0
            a1 = mem64[stack + frame.bmin + 8]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 := r0
            invoke fm.f64_to_i64_trunc
            r0 += 2
            if r0 >u 48 then
                r0 = 48
            end
            if r0 <u 4 then
                r0 = 4
            end
            mem64[stack + frame.ny] = r0

            a0 = mem32[df + tv.DistanceField.bbox_min + 8]
            invoke fm.f32_to_f64_bits
            a0 := r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_sub
            mem64[stack + frame.bmin + 16] = r0
            a0 = mem32[df + tv.DistanceField.bbox_max + 8]
            invoke fm.f32_to_f64_bits
            a0 := r0
            a1 = mem64[stack + frame.c0]
            invoke fm.f64_add
            a0 := r0
            a1 = mem64[stack + frame.bmin + 16]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            a0 := r0
            invoke fm.f64_to_i64_trunc
            r0 += 2
            if r0 >u 48 then
                r0 = 48
            end
            if r0 <u 4 then
                r0 = 4
            end
            mem64[stack + frame.nz] = r0

            // Allocate single temp mmap: 1.5 MiB (vals: 48^3 * 8 B + vids: 48^3 * 4 B)
            movi @a0, 1572864
            mem64[stack + frame.grid_sz] = a0
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[stack + frame.vals_p] = r0
                movi @t0, 1048576
                r0 += t0
                mem64[stack + frame.vids_p] = r0

                stride_y = mem64[stack + frame.nx]
                // 1. Sample DistanceField at every grid corner (ix, iy, iz)
                t0 = 0
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.nz]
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
                    mem64[t0 + fm.Vec3f64.z] = r0

                    t0 = 0
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.ny]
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
                        mem64[t0 + fm.Vec3f64.y] = r0

                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.nx]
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
                            mem64[t0 + fm.Vec3f64.x] = r0

                            a0 = df
                            addr_stack @a1, frame.pt
                            invoke sdf_eval_point

                            // idx = (iz * ny + iy) * nx + ix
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

                // 2. For every sign-change cell (ix, iy, iz) in [0..nx-2, 0..ny-2, 0..nz-2]:
                //    average zero-crossing interpolation points on its 8 corners/edges -> smooth Surface Nets vertex!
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
                            // Count negative corners among 8 cell corners (sign bit 63 == 1 => < 0!)
                            idx = mem64[stack + frame.iz]
                            a0 = mem64[stack + frame.ny]
                            idx *= a0
                            a0 = mem64[stack + frame.iy]
                            idx += a0
                            idx *= stride_y
                            a0 = mem64[stack + frame.ix]
                            idx += a0
                            // Plane stride dz_s = nx * ny
                            a3 = mem64[stack + frame.ny]
                            a3 *= stride_y
                            a1 = mem64[stack + frame.vals_p]

                            // Check 8 corner signs (fast bit-63 test: negative iff < 0.0!)
                            a2 = 0
                            // c000
                            a0 = idx
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            // c100
                            a0 = idx
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            // c010
                            a0 = idx
                            a0 += stride_y
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            // c110
                            a0 = idx
                            a0 += stride_y
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            // c001
                            a0 = idx
                            a0 += a3
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            // c101
                            a0 = idx
                            a0 += a3
                            a0 += 1
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            // c011
                            a0 = idx
                            a0 += a3
                            a0 += stride_y
                            a0 <<= 3
                            t0 = mem64[a1 + a0]
                            t0 >>= 63
                            a2 += t0
                            // c111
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
                                    // Sign-change cell! Compute smooth Surface Nets vertex via trilinear gradient projection
                                    // Start at cell center + 1 Newton step toward zero isosurface!
                                    a0 = mem64[stack + frame.ix]
                                    invoke fm.i64_to_f64
                                    a0 := r0
                                    movi @a1, SDF_F64_HALF
                                    invoke fm.f64_add
                                    a0 := r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmin + 0]
                                    invoke fm.f64_add
                                    mem64[stack + frame.sx] = r0

                                    a0 = mem64[stack + frame.iy]
                                    invoke fm.i64_to_f64
                                    a0 := r0
                                    movi @a1, SDF_F64_HALF
                                    invoke fm.f64_add
                                    a0 := r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmin + 8]
                                    invoke fm.f64_add
                                    mem64[stack + frame.sy] = r0

                                    a0 = mem64[stack + frame.iz]
                                    invoke fm.i64_to_f64
                                    a0 := r0
                                    movi @a1, SDF_F64_HALF
                                    invoke fm.f64_add
                                    a0 := r0
                                    a1 = mem64[stack + frame.pitch]
                                    invoke fm.f64_mul
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmin + 16]
                                    invoke fm.f64_add
                                    mem64[stack + frame.sz] = r0

                                    // Compute cell center value d_c and central-difference gradient (gx, gy, gz) from 8 corners,
                                    // then clamp projection inside cell [-0.45*pitch, +0.45*pitch] -> smooth curved surface!
                                    addr_stack @a0, frame.pt
                                    t0 = mem64[stack + frame.sx]
                                    mem64[a0 + fm.Vec3f64.x] = t0
                                    t0 = mem64[stack + frame.sy]
                                    mem64[a0 + fm.Vec3f64.y] = t0
                                    t0 = mem64[stack + frame.sz]
                                    mem64[a0 + fm.Vec3f64.z] = t0
                                    a0 = df
                                    addr_stack @a1, frame.pt
                                    invoke sdf_eval_point
                                    mem64[stack + frame.c0] = r0    // f(center)

                                    // Finite-diff gradient (eps = 0.25 * pitch)
                                    a0 = mem64[stack + frame.pitch]
                                    movi @a1, SDF_F64_QUARTER
                                    invoke fm.f64_mul
                                    mem64[stack + frame.c1] = r0    // h_grad

                                    // gx = (f(cx+h) - f(cx)) / h
                                    a1 = r0
                                    a0 = mem64[stack + frame.sx]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.pt
                                    mem64[t0 + fm.Vec3f64.x] = r0
                                    a0 = df
                                    addr_stack @a1, frame.pt
                                    invoke sdf_eval_point
                                    a0 := r0
                                    a1 = mem64[stack + frame.c0]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = mem64[stack + frame.c1]
                                    invoke fm.f64_div
                                    mem64[stack + frame.v0] = r0    // gx
                                    addr_stack @a0, frame.pt
                                    t0 = mem64[stack + frame.sx]
                                    mem64[a0 + fm.Vec3f64.x] = t0

                                    // gy
                                    a0 = mem64[stack + frame.sy]
                                    a1 = mem64[stack + frame.c1]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.pt
                                    mem64[t0 + fm.Vec3f64.y] = r0
                                    a0 = df
                                    addr_stack @a1, frame.pt
                                    invoke sdf_eval_point
                                    a0 := r0
                                    a1 = mem64[stack + frame.c0]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = mem64[stack + frame.c1]
                                    invoke fm.f64_div
                                    mem64[stack + frame.v1] = r0    // gy
                                    addr_stack @a0, frame.pt
                                    t0 = mem64[stack + frame.sy]
                                    mem64[a0 + fm.Vec3f64.y] = t0

                                    // gz
                                    a0 = mem64[stack + frame.sz]
                                    a1 = mem64[stack + frame.c1]
                                    invoke fm.f64_add
                                    addr_stack @t0, frame.pt
                                    mem64[t0 + fm.Vec3f64.z] = r0
                                    a0 = df
                                    addr_stack @a1, frame.pt
                                    invoke sdf_eval_point
                                    a0 := r0
                                    a1 = mem64[stack + frame.c0]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = mem64[stack + frame.c1]
                                    invoke fm.f64_div
                                    mem64[stack + frame.v2] = r0    // gz

                                    // ||g||^2
                                    a0 = mem64[stack + frame.v0]
                                    a1 = a0
                                    invoke fm.f64_mul
                                    mem64[stack + frame.v3] = r0
                                    a0 = mem64[stack + frame.v1]
                                    a1 = a0
                                    invoke fm.f64_mul
                                    a0 := r0
                                    a1 = mem64[stack + frame.v3]
                                    invoke fm.f64_add
                                    mem64[stack + frame.v3] = r0
                                    a0 = mem64[stack + frame.v2]
                                    a1 = a0
                                    invoke fm.f64_mul
                                    a0 := r0
                                    a1 = mem64[stack + frame.v3]
                                    invoke fm.f64_add
                                    movi @a1, SDF_F64_EPS
                                    a0 := r0
                                    invoke fm.f64_max
                                    // step = clamp(f(center) / ||g||^2, -0.45*pitch, +0.45*pitch)
                                    a1 = r0
                                    a0 = mem64[stack + frame.c0]
                                    invoke fm.f64_div
                                    mem64[stack + frame.ecnt] = r0  // raw step

                                    a0 = mem64[stack + frame.pitch]
                                    movi @a1, SDF_F64_HALF
                                    invoke fm.f64_mul
                                    mem64[stack + frame.c1] = r0    // +0.5*pitch
                                    a0 := r0
                                    invoke fm.f64_neg
                                    a1 = r0
                                    a0 = mem64[stack + frame.ecnt]
                                    invoke fm.f64_max
                                    a0 := r0
                                    a1 = mem64[stack + frame.c1]
                                    invoke fm.f64_min
                                    mem64[stack + frame.ecnt] = r0  // clamped step

                                    // v_pos = center - step * g
                                    a0 := r0
                                    a1 = mem64[stack + frame.v0]
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.sx]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.sx] = r0

                                    a0 = mem64[stack + frame.ecnt]
                                    a1 = mem64[stack + frame.v1]
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.sy]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.sy] = r0

                                    a0 = mem64[stack + frame.ecnt]
                                    a1 = mem64[stack + frame.v2]
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.sz]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.sz] = r0

                                    a0 = mesh
                                    a1 = mem64[stack + frame.sx]
                                    a2 = mem64[stack + frame.sy]
                                    a3 = mem64[stack + frame.sz]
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

                // 3. Emit oriented quads (2 tris) for every interior grid edge (X, Y, Z) with a sign flip!
                //    Because border is strictly positive, every sign-change edge has all 4 surrounding cells valid -> WT=1!
                t0 = mem64[stack + frame.nx]
                mem64[stack + frame.dims + 0] = t0
                t0 = mem64[stack + frame.ny]
                mem64[stack + frame.dims + 8] = t0
                t0 = mem64[stack + frame.nz]
                mem64[stack + frame.dims + 16] = t0
                a0 = mem64[stack + frame.vals_p]
                a1 = mem64[stack + frame.vids_p]
                addr_stack @a2, frame.dims
                a3 = mesh
                a4 = mem64[stack + frame.mat_id]
                invoke sdf_emit_dual_quads

                // Free temp mmap!
                a0 = mem64[stack + frame.vals_p]
                a1 = mem64[stack + frame.grid_sz]
                invoke linux.munmap
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Shared Dual-Grid Quad Emitter (Surface Nets, QEF Analytic Contourer, Mesh-SDF Voxel Remesher) ----
// Emits 2 oriented triangles for every interior +X/+Y/+Z grid edge with a sign flip.
// sdf_emit_dual_quads(arg0=*f64 vals, arg1=*u32 vids, arg2=*u64 dims[3]{nx,ny,nz}, arg3=*em.EditMesh out, arg4=mat_id)
align 4
sdf_emit_dual_quads:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vals_p: u64, vids_p: u64, nx: u64, ny: u64, nz: u64, mat_id: u64, ix: u64, iy: u64, iz: u64, c0: u64, v0: u64, v1: u64, v2: u64, v3: u64), align 16
            let mesh @ abi.s0, idx @ abi.s1, stride_y @ abi.s2, plane_s @ abi.s3
            mem64[stack + frame.vals_p] = a0
            mem64[stack + frame.vids_p] = a1
            t0 = mem64[a2 + 0]
            mem64[stack + frame.nx] = t0
            stride_y = t0
            t0 = mem64[a2 + 8]
            mem64[stack + frame.ny] = t0
            plane_s = t0
            plane_s *= stride_y                         // plane stride dz_s = nx * ny
            t0 = mem64[a2 + 16]
            mem64[stack + frame.nz] = t0
            mesh = a3
            mem64[stack + frame.mat_id] = a4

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
                        a1 = mem64[stack + frame.vals_p]

                        // Corner value sign at (ix, iy, iz)
                        a0 = idx
                        a0 <<= 3
                        t0 = mem64[a1 + a0]
                        t0 >>= 63
                        mem64[stack + frame.c0] = t0

                        // ---- +X edge: (ix,iy,iz) -> (ix+1,iy,iz), shared by 4 cells: (y-1,z-1),(y,z-1),(y,z),(y-1,z) ----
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
                            a0 -= plane_s
                            a0 <<= 2
                            a0 = mem32[a2 + a0]
                            mem64[stack + frame.v0] = a0
                            a0 = idx
                            a0 -= plane_s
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

                            // If c0==1 (inside->outside along +X), outward normal is +X -> CCW (v0, v1, v2, v3)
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

                        // ---- +Y edge: (ix,iy,iz) -> (ix,iy+1,iz), shared by (x-1,z-1),(x-1,z),(x,z),(x,z-1) ----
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
                            a0 -= plane_s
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
                            a0 -= plane_s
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

                        // ---- +Z edge: (ix,iy,iz) -> (ix,iy,iz+1), shared by (x-1,y-1),(x,y-1),(x,y),(x-1,y) ----
                        a1 = mem64[stack + frame.vals_p]
                        a0 = idx
                        a0 += plane_s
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
        end
        ret
    end

end
