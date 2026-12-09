// src/l3_domain/sdf/mesh_sdf.asm — Layer 3: Authoritative Mesh-SDF (Exact Voronoi Closest-Triangle +
//                                  Generalized Winding Number Solid-Angle Sign + 8B SurfaceRef Provenance)
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/mem.asm" as mem

MSDF_F64_ZERO    = 0x0000000000000000
MSDF_F64_ONE     = 0x3FF0000000000000
MSDF_F64_TWO     = 0x4000000000000000
MSDF_F64_TWO_PI  = 0x401921FB54442D18   // 2 * pi (GWN interior threshold!)
MSDF_F64_EPS     = 0x3E112E0BE826D695   // 1e-9
MSDF_F64_SURF    = 0x3EB0C6F7A0B5ED8D   // 1e-6 on-surface guard
MSDF_F64_INF     = 0x43E0000000000000

// ---- Canonical 8-Byte SurfaceRef (docs/spec/08 §4.1, 09 §3) ----
// 512 SurfaceRefs = 4,096 B SurfaceBrick; 15 bricks pack into one 64 KiB Chunk (zero UV seam blur!)
SREF_FLAG_SEAM   = 1 << 0
SREF_FLAG_FLIP   = 1 << 1
SREF_FLAG_AMBIG  = 1 << 2

struct SurfaceRef, layout=c
    nearest_tri_id: u32                 // +0   backing triangle index (0xFFFFFFFF = analytic)
    chart_id:       u16                 // +4   UV chart / island ID
    flags:          u16                 // +6   SREF_FLAG_*
end
assert SurfaceRef.SIZE == 8
assert SurfaceRef.SIZE * 512 == 4096
assert 4096 * 15 <= 65536 - 64

// ---- Mesh-SDF Query Result (64 B) ----
struct MeshSdfHit, layout=c
    signed_dist: u64                    // +0   f64 exact signed distance (<0 inside, 0 on surface, >0 outside)
    bary_u:      u64                    // +8   f64 corner weight for v0
    bary_v:      u64                    // +16  f64 corner weight for v1
    bary_w:      u64                    // +24  f64 corner weight for v2
    winding_sum: u64                    // +32  f64 total signed solid angle sum (4*pi inside, 0 outside)
    ref:         u8[8]                  // +40  SurfaceRef (nearest_tri_id, chart_id, flags)
    cp_x:        u64                    // +48  closest point x (f64)
    cp_y:        u64                    // +56  closest point y (f64)
end
assert MeshSdfHit.SIZE == 64

// ---- Contracts ----

// msdf_closest_point_tri(arg0=*Vec3 P, arg1=*Vec3 A, arg2=*Vec3 B, arg3=*Vec3 C, arg4=*Vec3 out_bary) -> ret0=dist2_f64
contract msdf_closest_point_tri
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

// msdf_solid_angle_tri(arg0=*Vec3 P, arg1=*Vec3 A, arg2=*Vec3 B, arg3=*Vec3 C) -> ret0=omega_f64
// Exact Van Oosterom-Strackee oriented solid angle of triangle (A,B,C) seen from P!
contract msdf_solid_angle_tri
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

// msdf_eval_mesh(arg0=*EditMesh, arg1=*Vec3 P, arg2=*MeshSdfHit out_hit) -> ret0=signed_dist_f64
contract msdf_eval_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

// msdf_transfer_corner_uv(arg0=*MeshSdfHit, arg1=*u64 tri_uvs_f64x6, arg2=*u64 out_uv_f64x2)
// Exact zero-seam-blur corner barycentric UV interpolation from SurfaceRef's backing triangle!
contract msdf_transfer_corner_uv
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

region text

// ---- 1. Exact Ericson Voronoi Closest-Point-On-Triangle (All 7 Feature Regions -> Barycentrics + Dist^2) ----
align 4
msdf_closest_point_tri:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ab: u8[24], ac: u8[24], ap: u8[24], bp: u8[24], cp: u8[24], d1: u64, d2: u64, d3: u64, d4: u64, d5: u64, d6: u64, vc: u64, vb: u64, va: u64, u: u64, v: u64, w: u64, outb: u64, px: u64), align 16
            let pp @ abi.s0, pa @ abi.s1, pb @ abi.s2, pc @ abi.s3
            pp = a0
            pa = a1
            pb = a2
            pc = a3
            mem64[stack + frame.outb] = a4

            // ab = B - A, ac = C - A, ap = P - A
            a0 = mem64[pb + 0]
            a1 = mem64[pa + 0]
            invoke fm.f64_sub
            addr_stack @t0, frame.ab
            mem64[t0 + 0] = r0
            a0 = mem64[pb + 8]
            a1 = mem64[pa + 8]
            invoke fm.f64_sub
            addr_stack @t0, frame.ab
            mem64[t0 + 8] = r0
            a0 = mem64[pb + 16]
            a1 = mem64[pa + 16]
            invoke fm.f64_sub
            addr_stack @t0, frame.ab
            mem64[t0 + 16] = r0

            a0 = mem64[pc + 0]
            a1 = mem64[pa + 0]
            invoke fm.f64_sub
            addr_stack @t0, frame.ac
            mem64[t0 + 0] = r0
            a0 = mem64[pc + 8]
            a1 = mem64[pa + 8]
            invoke fm.f64_sub
            addr_stack @t0, frame.ac
            mem64[t0 + 8] = r0
            a0 = mem64[pc + 16]
            a1 = mem64[pa + 16]
            invoke fm.f64_sub
            addr_stack @t0, frame.ac
            mem64[t0 + 16] = r0

            a0 = mem64[pp + 0]
            a1 = mem64[pa + 0]
            invoke fm.f64_sub
            addr_stack @t0, frame.ap
            mem64[t0 + 0] = r0
            a0 = mem64[pp + 8]
            a1 = mem64[pa + 8]
            invoke fm.f64_sub
            addr_stack @t0, frame.ap
            mem64[t0 + 8] = r0
            a0 = mem64[pp + 16]
            a1 = mem64[pa + 16]
            invoke fm.f64_sub
            addr_stack @t0, frame.ap
            mem64[t0 + 16] = r0

            // d1 = dot(ab, ap), d2 = dot(ac, ap)
            addr_stack @a0, frame.ab
            addr_stack @a1, frame.ap
            invoke fm.vec3_dot
            mem64[stack + frame.d1] = r0
            addr_stack @a0, frame.ac
            addr_stack @a1, frame.ap
            invoke fm.vec3_dot
            mem64[stack + frame.d2] = r0

            // Region A: d1 <= 0 && d2 <= 0 -> bary = (1, 0, 0)
            a0 = mem64[stack + frame.d1]
            a1 = 0
            invoke fm.f64_cmp_le
            mem64[stack + frame.px] = r0
            a0 = mem64[stack + frame.d2]
            a1 = 0
            invoke fm.f64_cmp_le
            t0 = mem64[stack + frame.px]
            t0 &= r0
            if t0 ~= 0 then
                movi @t0, MSDF_F64_ONE
                mem64[stack + frame.u] = t0
                t0 = 0
                mem64[stack + frame.v] = t0
                mem64[stack + frame.w] = t0
            else
                // bp = P - B; d3 = dot(ab, bp), d4 = dot(ac, bp)
                a0 = mem64[pp + 0]
                a1 = mem64[pb + 0]
                invoke fm.f64_sub
                addr_stack @t0, frame.bp
                mem64[t0 + 0] = r0
                a0 = mem64[pp + 8]
                a1 = mem64[pb + 8]
                invoke fm.f64_sub
                addr_stack @t0, frame.bp
                mem64[t0 + 8] = r0
                a0 = mem64[pp + 16]
                a1 = mem64[pb + 16]
                invoke fm.f64_sub
                addr_stack @t0, frame.bp
                mem64[t0 + 16] = r0

                addr_stack @a0, frame.ab
                addr_stack @a1, frame.bp
                invoke fm.vec3_dot
                mem64[stack + frame.d3] = r0
                addr_stack @a0, frame.ac
                addr_stack @a1, frame.bp
                invoke fm.vec3_dot
                mem64[stack + frame.d4] = r0

                // Region B: d3 >= 0 && d4 <= d3 -> bary = (0, 1, 0)
                a0 = mem64[stack + frame.d3]
                a1 = 0
                invoke fm.f64_cmp_lt
                if r0 == 0 then
                    a0 = mem64[stack + frame.d4]
                    a1 = mem64[stack + frame.d3]
                    invoke fm.f64_cmp_le
                else
                    r0 = 0
                end
                if r0 ~= 0 then
                    t0 = 0
                    mem64[stack + frame.u] = t0
                    movi @t0, MSDF_F64_ONE
                    mem64[stack + frame.v] = t0
                    t0 = 0
                    mem64[stack + frame.w] = t0
                else
                    // Edge AB: vc = d1*d4 - d3*d2 <= 0 && d1 >= 0 && d3 <= 0
                    a0 = mem64[stack + frame.d1]
                    a1 = mem64[stack + frame.d4]
                    invoke fm.f64_mul
                    mem64[stack + frame.vc] = r0
                    a0 = mem64[stack + frame.d3]
                    a1 = mem64[stack + frame.d2]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.vc]
                    invoke fm.f64_sub
                    mem64[stack + frame.vc] = r0

                    a0 := r0
                    a1 = 0
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        a0 = mem64[stack + frame.d1]
                        a1 = 0
                        invoke fm.f64_cmp_lt
                        if r0 == 0 then
                            a0 = mem64[stack + frame.d3]
                            a1 = 0
                            invoke fm.f64_cmp_le
                        else
                            r0 = 0
                        end
                    end
                    if r0 ~= 0 then
                        // v = d1 / (d1 - d3); bary = (1-v, v, 0)
                        a0 = mem64[stack + frame.d1]
                        a1 = mem64[stack + frame.d3]
                        invoke fm.f64_sub
                        movi @a1, MSDF_F64_EPS
                        a0 := r0
                        invoke fm.f64_max
                        a1 = r0
                        a0 = mem64[stack + frame.d1]
                        invoke fm.f64_div
                        mem64[stack + frame.v] = r0
                        a1 = r0
                        movi @a0, MSDF_F64_ONE
                        invoke fm.f64_sub
                        mem64[stack + frame.u] = r0
                        t0 = 0
                        mem64[stack + frame.w] = t0
                    else
                        // cp = P - C; d5 = dot(ab, cp), d6 = dot(ac, cp)
                        a0 = mem64[pp + 0]
                        a1 = mem64[pc + 0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.cp
                        mem64[t0 + 0] = r0
                        a0 = mem64[pp + 8]
                        a1 = mem64[pc + 8]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.cp
                        mem64[t0 + 8] = r0
                        a0 = mem64[pp + 16]
                        a1 = mem64[pc + 16]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.cp
                        mem64[t0 + 16] = r0

                        addr_stack @a0, frame.ab
                        addr_stack @a1, frame.cp
                        invoke fm.vec3_dot
                        mem64[stack + frame.d5] = r0
                        addr_stack @a0, frame.ac
                        addr_stack @a1, frame.cp
                        invoke fm.vec3_dot
                        mem64[stack + frame.d6] = r0

                        // Region C: d6 >= 0 && d5 <= d6 -> bary = (0, 0, 1)
                        a0 = mem64[stack + frame.d6]
                        a1 = 0
                        invoke fm.f64_cmp_lt
                        if r0 == 0 then
                            a0 = mem64[stack + frame.d5]
                            a1 = mem64[stack + frame.d6]
                            invoke fm.f64_cmp_le
                        else
                            r0 = 0
                        end
                        if r0 ~= 0 then
                            t0 = 0
                            mem64[stack + frame.u] = t0
                            mem64[stack + frame.v] = t0
                            movi @t0, MSDF_F64_ONE
                            mem64[stack + frame.w] = t0
                        else
                            // Edge AC: vb = d5*d2 - d1*d6 <= 0 && d2 >= 0 && d6 <= 0
                            a0 = mem64[stack + frame.d5]
                            a1 = mem64[stack + frame.d2]
                            invoke fm.f64_mul
                            mem64[stack + frame.vb] = r0
                            a0 = mem64[stack + frame.d1]
                            a1 = mem64[stack + frame.d6]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[stack + frame.vb]
                            invoke fm.f64_sub
                            mem64[stack + frame.vb] = r0

                            a0 := r0
                            a1 = 0
                            invoke fm.f64_cmp_le
                            if r0 ~= 0 then
                                a0 = mem64[stack + frame.d2]
                                a1 = 0
                                invoke fm.f64_cmp_lt
                                if r0 == 0 then
                                    a0 = mem64[stack + frame.d6]
                                    a1 = 0
                                    invoke fm.f64_cmp_le
                                else
                                    r0 = 0
                                end
                            end
                            if r0 ~= 0 then
                                a0 = mem64[stack + frame.d2]
                                a1 = mem64[stack + frame.d6]
                                invoke fm.f64_sub
                                movi @a1, MSDF_F64_EPS
                                a0 := r0
                                invoke fm.f64_max
                                a1 = r0
                                a0 = mem64[stack + frame.d2]
                                invoke fm.f64_div
                                mem64[stack + frame.w] = r0
                                a1 = r0
                                movi @a0, MSDF_F64_ONE
                                invoke fm.f64_sub
                                mem64[stack + frame.u] = r0
                                t0 = 0
                                mem64[stack + frame.v] = t0
                            else
                                // Edge BC: va = d3*d6 - d5*d4 <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0
                                a0 = mem64[stack + frame.d3]
                                a1 = mem64[stack + frame.d6]
                                invoke fm.f64_mul
                                mem64[stack + frame.va] = r0
                                a0 = mem64[stack + frame.d5]
                                a1 = mem64[stack + frame.d4]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.va]
                                invoke fm.f64_sub
                                mem64[stack + frame.va] = r0

                                a0 := r0
                                a1 = 0
                                invoke fm.f64_cmp_le
                                if r0 ~= 0 then
                                    a0 = mem64[stack + frame.d4]
                                    a1 = mem64[stack + frame.d3]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = 0
                                    invoke fm.f64_cmp_lt
                                    if r0 == 0 then
                                        a0 = mem64[stack + frame.d5]
                                        a1 = mem64[stack + frame.d6]
                                        invoke fm.f64_sub
                                        a0 := r0
                                        a1 = 0
                                        invoke fm.f64_cmp_lt
                                        if r0 == 0 then
                                            r0 = 1
                                        else
                                            r0 = 0
                                        end
                                    else
                                        r0 = 0
                                    end
                                end
                                if r0 ~= 0 then
                                    // w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
                                    a0 = mem64[stack + frame.d4]
                                    a1 = mem64[stack + frame.d3]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.px] = r0
                                    a0 = mem64[stack + frame.d5]
                                    a1 = mem64[stack + frame.d6]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = mem64[stack + frame.px]
                                    invoke fm.f64_add
                                    movi @a1, MSDF_F64_EPS
                                    a0 := r0
                                    invoke fm.f64_max
                                    a1 = r0
                                    a0 = mem64[stack + frame.px]
                                    invoke fm.f64_div
                                    mem64[stack + frame.w] = r0
                                    a1 = r0
                                    movi @a0, MSDF_F64_ONE
                                    invoke fm.f64_sub
                                    mem64[stack + frame.v] = r0
                                    t0 = 0
                                    mem64[stack + frame.u] = t0
                                else
                                    // Interior Face Region: denom = 1 / (va + vb + vc), v = vb*denom, w = vc*denom, u = 1 - v - w
                                    a0 = mem64[stack + frame.va]
                                    a1 = mem64[stack + frame.vb]
                                    invoke fm.f64_add
                                    a0 := r0
                                    a1 = mem64[stack + frame.vc]
                                    invoke fm.f64_add
                                    movi @a1, MSDF_F64_EPS
                                    a0 := r0
                                    invoke fm.f64_max
                                    a1 = r0
                                    movi @a0, MSDF_F64_ONE
                                    invoke fm.f64_div
                                    mem64[stack + frame.px] = r0

                                    a1 = r0
                                    a0 = mem64[stack + frame.vb]
                                    invoke fm.f64_mul
                                    mem64[stack + frame.v] = r0

                                    a0 = mem64[stack + frame.vc]
                                    a1 = mem64[stack + frame.px]
                                    invoke fm.f64_mul
                                    mem64[stack + frame.w] = r0

                                    movi @a0, MSDF_F64_ONE
                                    a1 = mem64[stack + frame.v]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = mem64[stack + frame.w]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.u] = r0
                                end
                            end
                        end
                    end
                end
            end

            // Store barycentrics (u, v, w) to out_bary if non-null
            a0 = mem64[stack + frame.outb]
            if a0 ~= 0 then
                t0 = mem64[stack + frame.u]
                mem64[a0 + 0] = t0
                t0 = mem64[stack + frame.v]
                mem64[a0 + 8] = t0
                t0 = mem64[stack + frame.w]
                mem64[a0 + 16] = t0
            end

            // Compute exact dist^2 = ||P - (u*A + v*B + w*C)||^2
            // X
            a0 = mem64[pa + 0]
            a1 = mem64[stack + frame.u]
            invoke fm.f64_mul
            mem64[stack + frame.px] = r0
            a0 = mem64[pb + 0]
            a1 = mem64[stack + frame.v]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.px]
            invoke fm.f64_add
            mem64[stack + frame.px] = r0
            a0 = mem64[pc + 0]
            a1 = mem64[stack + frame.w]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.px]
            invoke fm.f64_add
            a1 = r0
            a0 = mem64[pp + 0]
            invoke fm.f64_sub
            a0 := r0
            a1 = r0
            invoke fm.f64_mul
            mem64[stack + frame.d1] = r0

            // Y
            a0 = mem64[pa + 8]
            a1 = mem64[stack + frame.u]
            invoke fm.f64_mul
            mem64[stack + frame.px] = r0
            a0 = mem64[pb + 8]
            a1 = mem64[stack + frame.v]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.px]
            invoke fm.f64_add
            mem64[stack + frame.px] = r0
            a0 = mem64[pc + 8]
            a1 = mem64[stack + frame.w]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.px]
            invoke fm.f64_add
            a1 = r0
            a0 = mem64[pp + 8]
            invoke fm.f64_sub
            a0 := r0
            a1 = r0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.d1]
            invoke fm.f64_add
            mem64[stack + frame.d1] = r0

            // Z
            a0 = mem64[pa + 16]
            a1 = mem64[stack + frame.u]
            invoke fm.f64_mul
            mem64[stack + frame.px] = r0
            a0 = mem64[pb + 16]
            a1 = mem64[stack + frame.v]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.px]
            invoke fm.f64_add
            mem64[stack + frame.px] = r0
            a0 = mem64[pc + 16]
            a1 = mem64[stack + frame.w]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.px]
            invoke fm.f64_add
            a1 = r0
            a0 = mem64[pp + 16]
            invoke fm.f64_sub
            a0 := r0
            a1 = r0
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.d1]
            invoke fm.f64_add
        end
        ret
    end

// ---- 2. Exact Van Oosterom-Strackee Solid Angle for Generalized Winding Number ----
// omega = 2 * atan2(dot(a, cross(b, c)), la*lb*lc + dot(a,b)*lc + dot(b,c)*la + dot(c,a)*lb)
align 4
msdf_solid_angle_tri:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(va: u8[24], vb: u8[24], vc: u8[24], bxc: u8[24], la: u64, lb: u64, lc: u64, num: u64, den: u64), align 16
            let pp @ abi.s0, pa @ abi.s1, pb @ abi.s2, pc @ abi.s3
            pp = a0
            pa = a1
            pb = a2
            pc = a3

            // va = A - P, vb = B - P, vc = C - P
            a0 = mem64[pa + 0]
            a1 = mem64[pp + 0]
            invoke fm.f64_sub
            addr_stack @t0, frame.va
            mem64[t0 + 0] = r0
            a0 = mem64[pa + 8]
            a1 = mem64[pp + 8]
            invoke fm.f64_sub
            addr_stack @t0, frame.va
            mem64[t0 + 8] = r0
            a0 = mem64[pa + 16]
            a1 = mem64[pp + 16]
            invoke fm.f64_sub
            addr_stack @t0, frame.va
            mem64[t0 + 16] = r0

            a0 = mem64[pb + 0]
            a1 = mem64[pp + 0]
            invoke fm.f64_sub
            addr_stack @t0, frame.vb
            mem64[t0 + 0] = r0
            a0 = mem64[pb + 8]
            a1 = mem64[pp + 8]
            invoke fm.f64_sub
            addr_stack @t0, frame.vb
            mem64[t0 + 8] = r0
            a0 = mem64[pb + 16]
            a1 = mem64[pp + 16]
            invoke fm.f64_sub
            addr_stack @t0, frame.vb
            mem64[t0 + 16] = r0

            a0 = mem64[pc + 0]
            a1 = mem64[pp + 0]
            invoke fm.f64_sub
            addr_stack @t0, frame.vc
            mem64[t0 + 0] = r0
            a0 = mem64[pc + 8]
            a1 = mem64[pp + 8]
            invoke fm.f64_sub
            addr_stack @t0, frame.vc
            mem64[t0 + 8] = r0
            a0 = mem64[pc + 16]
            a1 = mem64[pp + 16]
            invoke fm.f64_sub
            addr_stack @t0, frame.vc
            mem64[t0 + 16] = r0

            // Lengths la, lb, lc
            addr_stack @a0, frame.va
            a1 = a0
            invoke fm.vec3_dot
            a0 := r0
            invoke fm.f64_sqrt
            mem64[stack + frame.la] = r0
            addr_stack @a0, frame.vb
            a1 = a0
            invoke fm.vec3_dot
            a0 := r0
            invoke fm.f64_sqrt
            mem64[stack + frame.lb] = r0
            addr_stack @a0, frame.vc
            a1 = a0
            invoke fm.vec3_dot
            a0 := r0
            invoke fm.f64_sqrt
            mem64[stack + frame.lc] = r0

            // num = dot(va, cross(vb, vc))
            addr_stack @a0, frame.vb
            addr_stack @a1, frame.vc
            addr_stack @a2, frame.bxc
            invoke fm.vec3_cross
            addr_stack @a0, frame.va
            addr_stack @a1, frame.bxc
            invoke fm.vec3_dot
            mem64[stack + frame.num] = r0

            // den = la*lb*lc + dot(va,vb)*lc + dot(vb,vc)*la + dot(vc,va)*lb
            a0 = mem64[stack + frame.la]
            a1 = mem64[stack + frame.lb]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.lc]
            invoke fm.f64_mul
            mem64[stack + frame.den] = r0

            addr_stack @a0, frame.va
            addr_stack @a1, frame.vb
            invoke fm.vec3_dot
            a0 := r0
            a1 = mem64[stack + frame.lc]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.den]
            invoke fm.f64_add
            mem64[stack + frame.den] = r0

            addr_stack @a0, frame.vb
            addr_stack @a1, frame.vc
            invoke fm.vec3_dot
            a0 := r0
            a1 = mem64[stack + frame.la]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.den]
            invoke fm.f64_add
            mem64[stack + frame.den] = r0

            addr_stack @a0, frame.vc
            addr_stack @a1, frame.va
            invoke fm.vec3_dot
            a0 := r0
            a1 = mem64[stack + frame.lb]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.den]
            invoke fm.f64_add

            // omega = 2 * atan2(num, den)
            a1 = r0
            a0 = mem64[stack + frame.num]
            invoke fm.f64_atan2
            a0 := r0
            movi @a1, MSDF_F64_TWO
            invoke fm.f64_mul
        end
        ret
    end

// ---- 3. Full Authoritative Mesh-SDF Evaluator (Voronoi Closest-Tri + GWN Sign + SurfaceRef!) ----
align 4
msdf_eval_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(va: u8[24], vb: u8[24], vc: u8[24], tbary: u8[24], best_b: u8[24], best_d2: u64, d2_tmp: u64, best_tri: u64, wsum: u64, tc: u64, box_d2: u64, ax_mn: u64, ax_mx: u64, ax_k: u64), align 16
            let mp @ abi.s0, pp @ abi.s1, outh @ abi.s2, i @ abi.s3
            mp = a0
            pp = a1
            outh = a2

            movi @t0, MSDF_F64_INF
            mem64[stack + frame.best_d2] = t0
            movi @t0, 0xFFFFFFFF
            mem64[stack + frame.best_tri] = t0
            t0 = 0
            mem64[stack + frame.wsum] = t0
            t0 = mem32[mp + abi0.EditMesh.tri_count]
            mem64[stack + frame.tc] = t0

            i = 0
            t1 = mem64[stack + frame.tc]
            while i <u t1 do
                // Load triangle vertices va, vb, vc
                t0 = i
                t0 <<= 2
                a0 = mem64[mp + abi0.EditMesh.tris_i0]
                a1 = mem32[a0 + t0]
                a1 <<= 3
                addr_stack @a2, frame.va
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a3 = mem64[a0 + a1]
                mem64[a2 + 0] = a3
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a3 = mem64[a0 + a1]
                mem64[a2 + 8] = a3
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a3 = mem64[a0 + a1]
                mem64[a2 + 16] = a3

                a0 = mem64[mp + abi0.EditMesh.tris_i1]
                a1 = mem32[a0 + t0]
                a1 <<= 3
                addr_stack @a2, frame.vb
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a3 = mem64[a0 + a1]
                mem64[a2 + 0] = a3
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a3 = mem64[a0 + a1]
                mem64[a2 + 8] = a3
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a3 = mem64[a0 + a1]
                mem64[a2 + 16] = a3

                a0 = mem64[mp + abi0.EditMesh.tris_i2]
                a1 = mem32[a0 + t0]
                a1 <<= 3
                addr_stack @a2, frame.vc
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a3 = mem64[a0 + a1]
                mem64[a2 + 0] = a3
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a3 = mem64[a0 + a1]
                mem64[a2 + 8] = a3
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a3 = mem64[a0 + a1]
                mem64[a2 + 16] = a3

                // AABB lower-bound cull: skip expensive Voronoi closest-point if box_d2 >= best_d2
                t0 = 0
                mem64[stack + frame.box_d2] = t0
                mem64[stack + frame.ax_k] = t0
                while t0 <u 24 do
                    t1 = mem64[stack + frame.ax_k]
                    addr_stack @a2, frame.va
                    a0 = mem64[a2 + t1]
                    addr_stack @a2, frame.vb
                    a1 = mem64[a2 + t1]
                    invoke fm.f64_min
                    a0 := r0
                    t1 = mem64[stack + frame.ax_k]
                    addr_stack @a2, frame.vc
                    a1 = mem64[a2 + t1]
                    invoke fm.f64_min
                    mem64[stack + frame.ax_mn] = r0

                    t1 = mem64[stack + frame.ax_k]
                    addr_stack @a2, frame.va
                    a0 = mem64[a2 + t1]
                    addr_stack @a2, frame.vb
                    a1 = mem64[a2 + t1]
                    invoke fm.f64_max
                    a0 := r0
                    t1 = mem64[stack + frame.ax_k]
                    addr_stack @a2, frame.vc
                    a1 = mem64[a2 + t1]
                    invoke fm.f64_max
                    mem64[stack + frame.ax_mx] = r0

                    a0 = mem64[stack + frame.ax_mn]
                    t1 = mem64[stack + frame.ax_k]
                    a1 = mem64[pp + t1]
                    invoke fm.f64_sub
                    mem64[stack + frame.ax_mn] = r0

                    t1 = mem64[stack + frame.ax_k]
                    a0 = mem64[pp + t1]
                    a1 = mem64[stack + frame.ax_mx]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.ax_mn]
                    invoke fm.f64_max
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_max
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.box_d2]
                    invoke fm.f64_add
                    mem64[stack + frame.box_d2] = r0

                    t0 = mem64[stack + frame.ax_k]
                    t0 += 8
                    mem64[stack + frame.ax_k] = t0
                end

                a0 = mem64[stack + frame.box_d2]
                a1 = mem64[stack + frame.best_d2]
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    // Closest point distance^2 + barycentrics
                    a0 = pp
                    addr_stack @a1, frame.va
                    addr_stack @a2, frame.vb
                    addr_stack @a3, frame.vc
                    addr_stack @a4, frame.tbary
                    invoke msdf_closest_point_tri
                    mem64[stack + frame.d2_tmp] = r0
                    a0 := r0
                    a1 = mem64[stack + frame.best_d2]
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        t0 = mem64[stack + frame.d2_tmp]
                        mem64[stack + frame.best_d2] = t0
                        mem64[stack + frame.best_tri] = i
                        addr_stack @a0, frame.best_b
                        addr_stack @a1, frame.tbary
                        a2 = 24
                        invoke mem.copy
                    end
                end

                // Accumulate oriented solid angle for Generalized Winding Number!
                a0 = pp
                addr_stack @a1, frame.va
                addr_stack @a2, frame.vb
                addr_stack @a3, frame.vc
                invoke msdf_solid_angle_tri
                a0 := r0
                a1 = mem64[stack + frame.wsum]
                invoke fm.f64_add
                mem64[stack + frame.wsum] = r0

                i += 1
                t1 = mem64[stack + frame.tc]
            end

            // Compute exact unsigned distance = sqrt(best_d2); apply GWN sign: inside iff |wsum| > 2*pi!
            a0 = mem64[stack + frame.best_d2]
            invoke fm.f64_sqrt
            mem64[stack + frame.best_d2] = r0           // unsigned distance

            a0 := r0
            movi @a1, MSDF_F64_SURF
            invoke fm.f64_cmp_gt
            if r0 ~= 0 then
                a0 = mem64[stack + frame.wsum]
                invoke fm.f64_abs
                a0 := r0
                movi @a1, MSDF_F64_TWO_PI
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = mem64[stack + frame.best_d2]
                    invoke fm.f64_neg
                    mem64[stack + frame.best_d2] = r0
                end
            else
                t0 = 0
                mem64[stack + frame.best_d2] = t0
            end

            // Populate MeshSdfHit + 8B SurfaceRef if outh != 0
            if outh ~= 0 then
                a0 = outh
                a1 = MeshSdfHit.SIZE
                invoke mem.zero
                t0 = mem64[stack + frame.best_d2]
                mem64[outh + MeshSdfHit.signed_dist] = t0
                addr_stack @a0, frame.best_b
                t0 = mem64[a0 + 0]
                mem64[outh + MeshSdfHit.bary_u] = t0
                t0 = mem64[a0 + 8]
                mem64[outh + MeshSdfHit.bary_v] = t0
                t0 = mem64[a0 + 16]
                mem64[outh + MeshSdfHit.bary_w] = t0
                t0 = mem64[stack + frame.wsum]
                mem64[outh + MeshSdfHit.winding_sum] = t0
                t0 = mem64[stack + frame.best_tri]
                mem32[outh + MeshSdfHit.ref + SurfaceRef.nearest_tri_id] = t0:32
            end

            r0 = mem64[stack + frame.best_d2]
        end
        ret
    end

// ---- 4. Zero-Seam-Blur Corner Barycentric UV Transfer (docs/spec/08 §4.1) ----
// msdf_transfer_corner_uv(arg0=*MeshSdfHit, arg1=*u64 tri_uvs[6]=(u0,v0,u1,v1,u2,v2), arg2=*u64 out_uv[2])
align 4
msdf_transfer_corner_uv:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(acc: u64), align 16
            let hit @ abi.s0, uvs @ abi.s1, outp @ abi.s2
            hit = a0
            uvs = a1
            outp = a2

            // U = u*u0 + v*u1 + w*u2
            a0 = mem64[hit + MeshSdfHit.bary_u]
            a1 = mem64[uvs + 0]
            invoke fm.f64_mul
            mem64[stack + frame.acc] = r0
            a0 = mem64[hit + MeshSdfHit.bary_v]
            a1 = mem64[uvs + 16]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0
            a0 = mem64[hit + MeshSdfHit.bary_w]
            a1 = mem64[uvs + 32]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[outp + 0] = r0

            // V = u*v0 + v*v1 + w*v2
            a0 = mem64[hit + MeshSdfHit.bary_u]
            a1 = mem64[uvs + 8]
            invoke fm.f64_mul
            mem64[stack + frame.acc] = r0
            a0 = mem64[hit + MeshSdfHit.bary_v]
            a1 = mem64[uvs + 24]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[stack + frame.acc] = r0
            a0 = mem64[hit + MeshSdfHit.bary_w]
            a1 = mem64[uvs + 40]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[stack + frame.acc]
            invoke fm.f64_add
            mem64[outp + 8] = r0
        end
        ret
    end

end
