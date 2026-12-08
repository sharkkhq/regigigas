// src/l3_domain/tracking/tracking.asm — Layer 3: 2D/Planar/SfM Motion Tracking,
//   4 Camera Lens Distortion Models & Cubic Bezier Even-Odd Mask Rasterizer
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm

if_arch x86
    bits 64
end

// ---- Canonical 4 Lens Distortion Models ----
LENS_POLYNOMIAL = 1
LENS_DIVISION   = 2
LENS_NUKE       = 3
LENS_BROWN      = 4
LENS_COUNT      = 4

// ---- Internal IEEE-754 f64 Constants ----
TRK_F64_ZERO    = 0x0000000000000000    // 0.0
TRK_F64_EIGHTH  = 0x3FC0000000000000    // 0.125 (1/8)
TRK_F64_HALF    = 0x3FE0000000000000    // 0.5
TRK_F64_ONE     = 0x3FF0000000000000    // 1.0
TRK_F64_TWO     = 0x4000000000000000    // 2.0
TRK_F64_THREE   = 0x4008000000000000    // 3.0
TRK_F64_EPS9    = 0x3E112E0BE826D695    // 1e-9
TRK_F64_TOL11   = 0x3DA5FD7FE1796495    // 1e-11

// ---- Structs (Exact C-ABI Layouts) ----

struct LensParams, layout=c
    kind: u32                           // +0   LENS_* (1..4)
    _pad: u32                           // +4
    k1:   u64                           // +8   f64 radial k1
    k2:   u64                           // +16  f64 radial k2
    p1:   u64                           // +24  f64 tangential p1 (Brown-Conrady)
    p2:   u64                           // +32  f64 tangential p2 (Brown-Conrady)
    _res: u64                           // +40
end
assert LensParams.SIZE == 48

struct BezierSeg2D, layout=c
    x0:  u64                            // +0   f64 start X
    y0:  u64                            // +8   f64 start Y
    cx0: u64                            // +16  f64 control 0 X
    cy0: u64                            // +24  f64 control 0 Y
    cx1: u64                            // +32  f64 control 1 X
    cy1: u64                            // +40  f64 control 1 Y
    x1:  u64                            // +48  f64 end X
    y1:  u64                            // +56  f64 end Y
end
assert BezierSeg2D.SIZE == 64

// ---- Contracts ----

contract lens_model_count
    inputs    none
    outputs   abi.ret0
    clobbers  none
    stack_max 0
    stack_net 0
end

contract lens_distort
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract lens_undistort
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract homography_apply
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract sfm_triangulate_rays
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract track_2d_patch
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _bezier_eval_1d
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract _mask_raster_edge
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

contract mask_rasterize_bezier
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

region text

// ---- 1. Lens Model Count ----

// lens_model_count() -> ret0=4
align 4
lens_model_count:
    do
        let r0 @ abi.ret0
        r0 = LENS_COUNT
        ret
    end

// ---- 2. Forward Lens Distortion (All 4 Models) ----

// lens_distort(arg0=*LensParams lp, arg1=x_f64, arg2=y_f64, arg3=*u64 out_xy_2) -> ret0=REGI_OK|err
align 4
lens_distort:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(kind_v: u64, x2_v: u64, y2_v: u64, r2_v: u64, rad_v: u64, two_xy: u64, out_x: u64, out_y: u64), align 16
            let lp_p @ abi.s0, in_x @ abi.s1, in_y @ abi.s2, out_p @ abi.s3
            lp_p = a0
            in_x = a1
            in_y = a2
            out_p = a3

            if lp_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif out_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                t0 = mem32[lp_p + LensParams.kind]
                if t0 == 0 then
                    r0 = abi0.REGI_ERR_INVAL
                elseif t0 >u LENS_COUNT then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    mem64[stack + frame.kind_v] = t0

                    // x2 = x*x, y2 = y*y, r2 = x2 + y2
                    a0 = in_x
                    a1 = in_x
                    invoke fm.f64_mul
                    mem64[stack + frame.x2_v] = r0

                    a0 = in_y
                    a1 = in_y
                    invoke fm.f64_mul
                    mem64[stack + frame.y2_v] = r0

                    a1 = r0
                    a0 = mem64[stack + frame.x2_v]
                    invoke fm.f64_add
                    mem64[stack + frame.r2_v] = r0

                    // rad = 1.0 + k1*r2 + k2*(r2*r2)
                    a0 = r0
                    a1 = mem64[lp_p + LensParams.k1]
                    invoke fm.f64_mul
                    a1 = r0
                    movi @a0, TRK_F64_ONE
                    invoke fm.f64_add
                    mem64[stack + frame.rad_v] = r0

                    a0 = mem64[stack + frame.r2_v]
                    a1 = a0
                    invoke fm.f64_mul
                    a0 = r0
                    a1 = mem64[lp_p + LensParams.k2]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.rad_v]
                    invoke fm.f64_add
                    mem64[stack + frame.rad_v] = r0

                    t0 = mem64[stack + frame.kind_v]
                    if t0 == LENS_POLYNOMIAL then
                        // dx = x * rad, dy = y * rad
                        a0 = in_x
                        a1 = mem64[stack + frame.rad_v]
                        invoke fm.f64_mul
                        mem64[out_p + 0] = r0

                        a0 = in_y
                        a1 = mem64[stack + frame.rad_v]
                        invoke fm.f64_mul
                        mem64[out_p + 8] = r0
                        r0 = abi0.REGI_OK
                    elseif t0 == LENS_BROWN then
                        // Brown-Conrady: radial + tangential (p1, p2)
                        // two_xy = 2.0 * x * y
                        a0 = in_x
                        a1 = in_y
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, TRK_F64_TWO
                        invoke fm.f64_mul
                        mem64[stack + frame.two_xy] = r0

                        // out_x = x*rad + p1*two_xy + p2*(r2 + 2*x2)
                        a0 = in_x
                        a1 = mem64[stack + frame.rad_v]
                        invoke fm.f64_mul
                        mem64[stack + frame.out_x] = r0

                        a0 = mem64[lp_p + LensParams.p1]
                        a1 = mem64[stack + frame.two_xy]
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.out_x]
                        invoke fm.f64_add
                        mem64[stack + frame.out_x] = r0

                        a0 = mem64[stack + frame.x2_v]
                        movi @a1, TRK_F64_TWO
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.r2_v]
                        invoke fm.f64_add
                        a0 = r0
                        a1 = mem64[lp_p + LensParams.p2]
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.out_x]
                        invoke fm.f64_add
                        mem64[stack + frame.out_x] = r0

                        // out_y = y*rad + p1*(r2 + 2*y2) + p2*two_xy
                        a0 = in_y
                        a1 = mem64[stack + frame.rad_v]
                        invoke fm.f64_mul
                        mem64[stack + frame.out_y] = r0

                        a0 = mem64[stack + frame.y2_v]
                        movi @a1, TRK_F64_TWO
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.r2_v]
                        invoke fm.f64_add
                        a0 = r0
                        a1 = mem64[lp_p + LensParams.p1]
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.out_y]
                        invoke fm.f64_add
                        mem64[stack + frame.out_y] = r0

                        a0 = mem64[lp_p + LensParams.p2]
                        a1 = mem64[stack + frame.two_xy]
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.out_y]
                        invoke fm.f64_add
                        mem64[stack + frame.out_y] = r0

                        t1 = mem64[stack + frame.out_x]
                        mem64[out_p + 0] = t1
                        t1 = mem64[stack + frame.out_y]
                        mem64[out_p + 8] = t1
                        r0 = abi0.REGI_OK
                    else
                        // LENS_DIVISION (2) or LENS_NUKE (3): scale = 1 / rad
                        a0 = mem64[stack + frame.rad_v]
                        invoke fm.f64_abs
                        a0 = r0
                        movi @a1, TRK_F64_EPS9
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            r0 = abi0.REGI_ERR_INVAL
                        else
                            movi @a0, TRK_F64_ONE
                            a1 = mem64[stack + frame.rad_v]
                            invoke fm.f64_div
                            mem64[stack + frame.rad_v] = r0

                            a0 = in_x
                            a1 = mem64[stack + frame.rad_v]
                            invoke fm.f64_mul
                            mem64[out_p + 0] = r0

                            a0 = in_y
                            a1 = mem64[stack + frame.rad_v]
                            invoke fm.f64_mul
                            mem64[out_p + 8] = r0
                            r0 = abi0.REGI_OK
                        end
                    end
                end
            end
        end
        ret
    end

// ---- 3. Iterative Damped Lens Undistortion ----

// lens_undistort(arg0=*LensParams lp, arg1=xd_f64, arg2=yd_f64, arg3=*u64 out_xy_2) -> ret0=REGI_OK|err
align 4
lens_undistort:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(fxy: u8[16], tgt_x: u64, tgt_y: u64, cur_x: u64, cur_y: u64, err_x: u64, err_y: u64, status: u64), align 16
            let lp_p @ abi.s0, out_p @ abi.s1, iter_i @ abi.s2, done_f @ abi.s3
            lp_p = a0
            mem64[stack + frame.tgt_x] = a1
            mem64[stack + frame.tgt_y] = a2
            mem64[stack + frame.cur_x] = a1
            mem64[stack + frame.cur_y] = a2
            out_p = a3

            if lp_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif out_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                t0 = mem32[lp_p + LensParams.kind]
                if t0 == 0 then
                    r0 = abi0.REGI_ERR_INVAL
                elseif t0 >u LENS_COUNT then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    t0 = abi0.REGI_OK
                    mem64[stack + frame.status] = t0
                    iter_i = 0
                    done_f = 0
                    while iter_i <u 64 do
                        if done_f == 0 then
                            a0 = lp_p
                            a1 = mem64[stack + frame.cur_x]
                            a2 = mem64[stack + frame.cur_y]
                            addr_stack @a3, frame.fxy
                            invoke lens_distort
                            if r0 ~= abi0.REGI_OK then
                                mem64[stack + frame.status] = r0
                                done_f = 1
                            else
                                // err_x = fxy[0] - tgt_x
                                addr_stack @t0, frame.fxy
                                a0 = mem64[t0 + 0]
                                a1 = mem64[stack + frame.tgt_x]
                                invoke fm.f64_sub
                                mem64[stack + frame.err_x] = r0

                                // err_y = fxy[1] - tgt_y
                                addr_stack @t0, frame.fxy
                                a0 = mem64[t0 + 8]
                                a1 = mem64[stack + frame.tgt_y]
                                invoke fm.f64_sub
                                mem64[stack + frame.err_y] = r0

                                // Check convergence: |err_x| < 1e-11 && |err_y| < 1e-11
                                a0 = mem64[stack + frame.err_x]
                                invoke fm.f64_abs
                                a0 = r0
                                movi @a1, TRK_F64_TOL11
                                invoke fm.f64_cmp_lt
                                if r0 ~= 0 then
                                    a0 = mem64[stack + frame.err_y]
                                    invoke fm.f64_abs
                                    a0 = r0
                                    movi @a1, TRK_F64_TOL11
                                    invoke fm.f64_cmp_lt
                                    if r0 ~= 0 then
                                        done_f = 1
                                    end
                                end

                                if done_f == 0 then
                                    // Damped fixed-point step: cur -= 0.5 * err
                                    a0 = mem64[stack + frame.err_x]
                                    movi @a1, TRK_F64_HALF
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.cur_x]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.cur_x] = r0

                                    a0 = mem64[stack + frame.err_y]
                                    movi @a1, TRK_F64_HALF
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.cur_y]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.cur_y] = r0
                                end
                            end
                        end
                        iter_i += 1
                    end

                    t0 = mem64[stack + frame.status]
                    if t0 == abi0.REGI_OK then
                        t0 = mem64[stack + frame.cur_x]
                        mem64[out_p + 0] = t0
                        t0 = mem64[stack + frame.cur_y]
                        mem64[out_p + 8] = t0
                        r0 = abi0.REGI_OK
                    else
                        r0 = t0
                    end
                end
            end
        end
        ret
    end

// ---- 4. Projective 3x3 Homography Application ----

// homography_apply(arg0=*u64 h3x3_f64, arg1=x_f64, arg2=y_f64, arg3=*u64 out_xy_2) -> ret0=REGI_OK|err
align 4
homography_apply:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(num_x: u64, num_y: u64, den_w: u64), align 16
            let hp_p @ abi.s0, in_x @ abi.s1, in_y @ abi.s2, out_p @ abi.s3
            hp_p = a0
            in_x = a1
            in_y = a2
            out_p = a3

            if hp_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif out_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                // w = h[6]*x + h[7]*y + h[8]
                a0 = mem64[hp_p + 48]
                a1 = in_x
                invoke fm.f64_mul
                mem64[stack + frame.den_w] = r0

                a0 = mem64[hp_p + 56]
                a1 = in_y
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.den_w]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[hp_p + 64]
                invoke fm.f64_add
                mem64[stack + frame.den_w] = r0

                // Reject degenerate |w| < 1e-9
                a0 = r0
                invoke fm.f64_abs
                a0 = r0
                movi @a1, TRK_F64_EPS9
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    // num_x = h[0]*x + h[1]*y + h[2]
                    a0 = mem64[hp_p + 0]
                    a1 = in_x
                    invoke fm.f64_mul
                    mem64[stack + frame.num_x] = r0

                    a0 = mem64[hp_p + 8]
                    a1 = in_y
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.num_x]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[hp_p + 16]
                    invoke fm.f64_add
                    mem64[stack + frame.num_x] = r0

                    // num_y = h[3]*x + h[4]*y + h[5]
                    a0 = mem64[hp_p + 24]
                    a1 = in_x
                    invoke fm.f64_mul
                    mem64[stack + frame.num_y] = r0

                    a0 = mem64[hp_p + 32]
                    a1 = in_y
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.num_y]
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[hp_p + 40]
                    invoke fm.f64_add
                    mem64[stack + frame.num_y] = r0

                    // out[0] = num_x / w, out[1] = num_y / w
                    a0 = mem64[stack + frame.num_x]
                    a1 = mem64[stack + frame.den_w]
                    invoke fm.f64_div
                    mem64[out_p + 0] = r0

                    a0 = mem64[stack + frame.num_y]
                    a1 = mem64[stack + frame.den_w]
                    invoke fm.f64_div
                    mem64[out_p + 8] = r0

                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- 5. Closed-Form Midpoint SfM Two-Ray Triangulation ----

// sfm_triangulate_rays(arg0=*Vec3 o1, arg1=*Vec3 d1, arg2=*Vec3 o2, arg3=*Vec3 d2, arg4=*Vec3 out_xyz) -> ret0=REGI_OK|err
align 4
sfm_triangulate_rays:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(w0_v: u8[24], out_p: u64, daa: u64, dab: u64, dcc: u64, dd_v: u64, de_v: u64, det_v: u64, s_par: u64, t_par: u64, p1_c: u64), align 16
            let o1_p @ abi.s0, d1_p @ abi.s1, o2_p @ abi.s2, d2_p @ abi.s3
            o1_p = a0
            d1_p = a1
            o2_p = a2
            d2_p = a3
            mem64[stack + frame.out_p] = a4

            if o1_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif d1_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif o2_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif d2_p == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif a4 == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                // w0 = o1 - o2
                a0 = mem64[o1_p + fm.Vec3f64.x]
                a1 = mem64[o2_p + fm.Vec3f64.x]
                invoke fm.f64_sub
                addr_stack @t0, frame.w0_v
                mem64[t0 + fm.Vec3f64.x] = r0

                a0 = mem64[o1_p + fm.Vec3f64.y]
                a1 = mem64[o2_p + fm.Vec3f64.y]
                invoke fm.f64_sub
                addr_stack @t0, frame.w0_v
                mem64[t0 + fm.Vec3f64.y] = r0

                a0 = mem64[o1_p + fm.Vec3f64.z]
                a1 = mem64[o2_p + fm.Vec3f64.z]
                invoke fm.f64_sub
                addr_stack @t0, frame.w0_v
                mem64[t0 + fm.Vec3f64.z] = r0

                // a = dot(d1, d1), b = dot(d1, d2), c = dot(d2, d2)
                a0 = d1_p
                a1 = d1_p
                invoke fm.vec3_dot
                mem64[stack + frame.daa] = r0

                a0 = d1_p
                a1 = d2_p
                invoke fm.vec3_dot
                mem64[stack + frame.dab] = r0

                a0 = d2_p
                a1 = d2_p
                invoke fm.vec3_dot
                mem64[stack + frame.dcc] = r0

                // d = dot(d1, w0), e = dot(d2, w0)
                a0 = d1_p
                addr_stack @a1, frame.w0_v
                invoke fm.vec3_dot
                mem64[stack + frame.dd_v] = r0

                a0 = d2_p
                addr_stack @a1, frame.w0_v
                invoke fm.vec3_dot
                mem64[stack + frame.de_v] = r0

                // det = a*c - b*b
                a0 = mem64[stack + frame.daa]
                a1 = mem64[stack + frame.dcc]
                invoke fm.f64_mul
                mem64[stack + frame.det_v] = r0

                a0 = mem64[stack + frame.dab]
                a1 = a0
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.det_v]
                invoke fm.f64_sub
                mem64[stack + frame.det_v] = r0

                // Reject parallel or degenerate rays (|det| < 1e-9)
                a0 = r0
                invoke fm.f64_abs
                a0 = r0
                movi @a1, TRK_F64_EPS9
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    // s = (b*e - c*d) / det
                    a0 = mem64[stack + frame.dab]
                    a1 = mem64[stack + frame.de_v]
                    invoke fm.f64_mul
                    mem64[stack + frame.s_par] = r0

                    a0 = mem64[stack + frame.dcc]
                    a1 = mem64[stack + frame.dd_v]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.s_par]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.det_v]
                    invoke fm.f64_div
                    mem64[stack + frame.s_par] = r0

                    // t = (a*e - b*d) / det
                    a0 = mem64[stack + frame.daa]
                    a1 = mem64[stack + frame.de_v]
                    invoke fm.f64_mul
                    mem64[stack + frame.t_par] = r0

                    a0 = mem64[stack + frame.dab]
                    a1 = mem64[stack + frame.dd_v]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.t_par]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.det_v]
                    invoke fm.f64_div
                    mem64[stack + frame.t_par] = r0

                    // out.x = 0.5 * ((o1.x + s*d1.x) + (o2.x + t*d2.x))
                    a0 = mem64[stack + frame.s_par]
                    a1 = mem64[d1_p + fm.Vec3f64.x]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[o1_p + fm.Vec3f64.x]
                    invoke fm.f64_add
                    mem64[stack + frame.p1_c] = r0

                    a0 = mem64[stack + frame.t_par]
                    a1 = mem64[d2_p + fm.Vec3f64.x]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[o2_p + fm.Vec3f64.x]
                    invoke fm.f64_add
                    a1 = r0
                    a0 = mem64[stack + frame.p1_c]
                    invoke fm.f64_add
                    a0 = r0
                    movi @a1, TRK_F64_HALF
                    invoke fm.f64_mul
                    t0 = mem64[stack + frame.out_p]
                    mem64[t0 + fm.Vec3f64.x] = r0

                    // out.y = 0.5 * ((o1.y + s*d1.y) + (o2.y + t*d2.y))
                    a0 = mem64[stack + frame.s_par]
                    a1 = mem64[d1_p + fm.Vec3f64.y]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[o1_p + fm.Vec3f64.y]
                    invoke fm.f64_add
                    mem64[stack + frame.p1_c] = r0

                    a0 = mem64[stack + frame.t_par]
                    a1 = mem64[d2_p + fm.Vec3f64.y]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[o2_p + fm.Vec3f64.y]
                    invoke fm.f64_add
                    a1 = r0
                    a0 = mem64[stack + frame.p1_c]
                    invoke fm.f64_add
                    a0 = r0
                    movi @a1, TRK_F64_HALF
                    invoke fm.f64_mul
                    t0 = mem64[stack + frame.out_p]
                    mem64[t0 + fm.Vec3f64.y] = r0

                    // out.z = 0.5 * ((o1.z + s*d1.z) + (o2.z + t*d2.z))
                    a0 = mem64[stack + frame.s_par]
                    a1 = mem64[d1_p + fm.Vec3f64.z]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[o1_p + fm.Vec3f64.z]
                    invoke fm.f64_add
                    mem64[stack + frame.p1_c] = r0

                    a0 = mem64[stack + frame.t_par]
                    a1 = mem64[d2_p + fm.Vec3f64.z]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[o2_p + fm.Vec3f64.z]
                    invoke fm.f64_add
                    a1 = r0
                    a0 = mem64[stack + frame.p1_c]
                    invoke fm.f64_add
                    a0 = r0
                    movi @a1, TRK_F64_HALF
                    invoke fm.f64_mul
                    t0 = mem64[stack + frame.out_p]
                    mem64[t0 + fm.Vec3f64.z] = r0

                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- 6. 2D Patch Tracker (5x5 Patch, [-6..+6]^2 SSD Search) ----

// track_2d_patch(arg0=*u8 prev_luma, arg1=*u8 curr_luma, arg2=w_h_packed, arg3=x0_y0_packed, arg4=*i64 out_dx_dy_2) -> ret0=min_ssd
align 4
track_2d_patch:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(img_w: u64, img_h: u64, base_x: u64, base_y: u64, out_p: u64, w_lim: u64, h_lim: u64, best_ssd: u64, best_ox: u64, best_oy: u64, off_y: u64, off_x: u64, cand_y: u64, cand_x: u64, py_i: u64, px_i: u64, p_idx: u64, c_idx: u64), align 16
            let prev_p @ abi.s0, curr_p @ abi.s1, ssd_acc @ abi.s2, diff_v @ abi.s3
            prev_p = a0
            curr_p = a1
            mem64[stack + frame.out_p] = a4

            // Unpack w_h_packed = (h << 32) | w and x0_y0_packed = (y0 << 32) | x0
            movi @t1, 0xFFFFFFFF
            t0 = a2
            t0 &= t1
            mem64[stack + frame.img_w] = t0
            t0 = a2
            t0 >>= 32
            mem64[stack + frame.img_h] = t0

            t0 = a3
            t0 &= t1
            mem64[stack + frame.base_x] = t0
            t0 = a3
            t0 >>= 32
            mem64[stack + frame.base_y] = t0

            movi @t0, 0x7FFFFFFFFFFFFFFF
            mem64[stack + frame.best_ssd] = t0
            t0 = 0
            mem64[stack + frame.best_ox] = t0
            mem64[stack + frame.best_oy] = t0

            if prev_p ~= 0 then
                if curr_p ~= 0 then
                    t0 = mem64[stack + frame.img_w]
                    t1 = mem64[stack + frame.img_h]
                    if t0 >=u 5 then
                        if t1 >=u 5 then
                            t0 -= 3
                            mem64[stack + frame.w_lim] = t0
                            t1 -= 3
                            mem64[stack + frame.h_lim] = t1

                            // Verify base (x0, y0) has full 5x5 patch inside [0, w) x [0, h)
                            t0 = mem64[stack + frame.base_x]
                            t1 = mem64[stack + frame.w_lim]
                            if t0 >=s 2 then
                                if t0 <=s t1 then
                                    t0 = mem64[stack + frame.base_y]
                                    t1 = mem64[stack + frame.h_lim]
                                    if t0 >=s 2 then
                                        if t0 <=s t1 then
                                            // Search off_y in [-6 .. +6]
                                            t0 = -6
                                            mem64[stack + frame.off_y] = t0
                                            while t0 <=s 6 do
                                                t1 = mem64[stack + frame.base_y]
                                                t1 += t0
                                                mem64[stack + frame.cand_y] = t1
                                                a0 = mem64[stack + frame.h_lim]
                                                if t1 >=s 2 then
                                                    if t1 <=s a0 then
                                                        // Search off_x in [-6 .. +6]
                                                        t0 = -6
                                                        mem64[stack + frame.off_x] = t0
                                                        while t0 <=s 6 do
                                                            t1 = mem64[stack + frame.base_x]
                                                            t1 += t0
                                                            mem64[stack + frame.cand_x] = t1
                                                            a0 = mem64[stack + frame.w_lim]
                                                            if t1 >=s 2 then
                                                                if t1 <=s a0 then
                                                                    // Compute 5x5 SSD
                                                                    ssd_acc = 0
                                                                    t0 = -2
                                                                    mem64[stack + frame.py_i] = t0
                                                                    while t0 <=s 2 do
                                                                        // p_idx = (base_y + py_i) * img_w + (base_x - 2)
                                                                        a0 = mem64[stack + frame.base_y]
                                                                        a0 += t0
                                                                        a1 = mem64[stack + frame.img_w]
                                                                        a0 *= a1
                                                                        a1 = mem64[stack + frame.base_x]
                                                                        a1 -= 2
                                                                        a0 += a1
                                                                        mem64[stack + frame.p_idx] = a0

                                                                        // c_idx = (cand_y + py_i) * img_w + (cand_x - 2)
                                                                        a0 = mem64[stack + frame.cand_y]
                                                                        a0 += t0
                                                                        a1 = mem64[stack + frame.img_w]
                                                                        a0 *= a1
                                                                        a1 = mem64[stack + frame.cand_x]
                                                                        a1 -= 2
                                                                        a0 += a1
                                                                        mem64[stack + frame.c_idx] = a0

                                                                        t1 = 0
                                                                        mem64[stack + frame.px_i] = t1
                                                                        while t1 <u 5 do
                                                                            a0 = mem64[stack + frame.p_idx]
                                                                            a1 = mem64[stack + frame.c_idx]
                                                                            diff_v = mem8[prev_p + a0]
                                                                            a2 = mem8[curr_p + a1]
                                                                            diff_v -= a2
                                                                            diff_v *= diff_v
                                                                            ssd_acc += diff_v

                                                                            a0 += 1
                                                                            mem64[stack + frame.p_idx] = a0
                                                                            a1 += 1
                                                                            mem64[stack + frame.c_idx] = a1
                                                                            t1 = mem64[stack + frame.px_i]
                                                                            t1 += 1
                                                                            mem64[stack + frame.px_i] = t1
                                                                        end

                                                                        t0 = mem64[stack + frame.py_i]
                                                                        t0 += 1
                                                                        mem64[stack + frame.py_i] = t0
                                                                    end

                                                                    t0 = mem64[stack + frame.best_ssd]
                                                                    if ssd_acc <u t0 then
                                                                        mem64[stack + frame.best_ssd] = ssd_acc
                                                                        t1 = mem64[stack + frame.off_x]
                                                                        mem64[stack + frame.best_ox] = t1
                                                                        t1 = mem64[stack + frame.off_y]
                                                                        mem64[stack + frame.best_oy] = t1
                                                                    end
                                                                end
                                                            end
                                                            t0 = mem64[stack + frame.off_x]
                                                            t0 += 1
                                                            mem64[stack + frame.off_x] = t0
                                                        end
                                                    end
                                                end
                                                t0 = mem64[stack + frame.off_y]
                                                t0 += 1
                                                mem64[stack + frame.off_y] = t0
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.out_p]
            if t0 ~= 0 then
                t1 = mem64[stack + frame.best_ox]
                mem64[t0 + 0] = t1
                t1 = mem64[stack + frame.best_oy]
                mem64[t0 + 8] = t1
            end
            r0 = mem64[stack + frame.best_ssd]
        end
        ret
    end

// ---- 7. Cubic Bezier Mask Rasterizer (8 Edges/Segment, Exact Even-Odd Fill) ----

// _bezier_eval_1d(arg0=p0, arg1=c0, arg2=c1, arg3=p1, arg4=t_f64) -> ret0=f64
align 4
_bezier_eval_1d:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(t_v: u64, u_v: u64, u2_v: u64, t2_v: u64, acc_v: u64), align 16
            let vp0 @ abi.s0, vc0 @ abi.s1, vc1 @ abi.s2, vp1 @ abi.s3
            vp0 = a0
            vc0 = a1
            vc1 = a2
            vp1 = a3
            mem64[stack + frame.t_v] = a4

            // u = 1.0 - t
            movi @a0, TRK_F64_ONE
            a1 = mem64[stack + frame.t_v]
            invoke fm.f64_sub
            mem64[stack + frame.u_v] = r0

            // u2 = u*u, t2 = t*t
            a0 = r0
            a1 = r0
            invoke fm.f64_mul
            mem64[stack + frame.u2_v] = r0

            a0 = mem64[stack + frame.t_v]
            a1 = a0
            invoke fm.f64_mul
            mem64[stack + frame.t2_v] = r0

            // acc = u^3 * p0
            a0 = mem64[stack + frame.u2_v]
            a1 = mem64[stack + frame.u_v]
            invoke fm.f64_mul
            a0 = r0
            a1 = vp0
            invoke fm.f64_mul
            mem64[stack + frame.acc_v] = r0

            // acc += 3 * u^2 * t * c0
            movi @a0, TRK_F64_THREE
            a1 = mem64[stack + frame.u2_v]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.t_v]
            invoke fm.f64_mul
            a0 = r0
            a1 = vc0
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.acc_v]
            invoke fm.f64_add
            mem64[stack + frame.acc_v] = r0

            // acc += 3 * u * t^2 * c1
            movi @a0, TRK_F64_THREE
            a1 = mem64[stack + frame.u_v]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[stack + frame.t2_v]
            invoke fm.f64_mul
            a0 = r0
            a1 = vc1
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.acc_v]
            invoke fm.f64_add
            mem64[stack + frame.acc_v] = r0

            // acc += t^3 * p1
            a0 = mem64[stack + frame.t2_v]
            a1 = mem64[stack + frame.t_v]
            invoke fm.f64_mul
            a0 = r0
            a1 = vp1
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.acc_v]
            invoke fm.f64_add
        end
        ret
    end

// _mask_raster_edge(arg0=*u64 edge_xy_4 [xa,ya,xb,yb], arg1=*u8 out_mask, arg2=width, arg3=height)
align 4
_mask_raster_edge:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(xa_v: u64, ya_v: u64, xb_v: u64, yb_v: u64, dy_v: u64, dx_v: u64, wf_v: u64, hf_v: u64, iy_end: u64, iy_cur: u64, py_v: u64, x_int: u64, c1_v: u64, lim_i: u64, row_o: u64), align 16
            let mask_p @ abi.s0, w_val @ abi.s1, h_val @ abi.s2, ix_cur @ abi.s3
            t0 = mem64[a0 + 0]
            mem64[stack + frame.xa_v] = t0
            t0 = mem64[a0 + 8]
            mem64[stack + frame.ya_v] = t0
            t0 = mem64[a0 + 16]
            mem64[stack + frame.xb_v] = t0
            t0 = mem64[a0 + 24]
            mem64[stack + frame.yb_v] = t0
            mask_p = a1
            w_val = a2
            h_val = a3

            // Skip horizontal edges (ya == yb)
            a0 = mem64[stack + frame.ya_v]
            a1 = mem64[stack + frame.yb_v]
            invoke fm.f64_cmp_eq
            if r0 == 0 then
                // wf_v = (f64)width, hf_v = (f64)height
                a0 = w_val
                invoke fm.i64_to_f64
                mem64[stack + frame.wf_v] = r0

                a0 = h_val
                invoke fm.i64_to_f64
                mem64[stack + frame.hf_v] = r0

                // dy_v = yb - ya, dx_v = xb - xa
                a0 = mem64[stack + frame.yb_v]
                a1 = mem64[stack + frame.ya_v]
                invoke fm.f64_sub
                mem64[stack + frame.dy_v] = r0

                a0 = mem64[stack + frame.xb_v]
                a1 = mem64[stack + frame.xa_v]
                invoke fm.f64_sub
                mem64[stack + frame.dx_v] = r0

                // Compute clamped scanline range [iy_cur .. iy_end]
                a0 = mem64[stack + frame.ya_v]
                a1 = mem64[stack + frame.yb_v]
                invoke fm.f64_min
                a0 = r0
                movi @a1, TRK_F64_ZERO
                invoke fm.f64_max
                a0 = r0
                a1 = mem64[stack + frame.hf_v]
                invoke fm.f64_min
                a0 = r0
                invoke fm.f64_to_i64_trunc
                mem64[stack + frame.iy_cur] = r0

                a0 = mem64[stack + frame.ya_v]
                a1 = mem64[stack + frame.yb_v]
                invoke fm.f64_max
                a0 = r0
                movi @a1, TRK_F64_ZERO
                invoke fm.f64_max
                a0 = r0
                a1 = mem64[stack + frame.hf_v]
                invoke fm.f64_min
                a0 = r0
                invoke fm.f64_to_i64_trunc
                t0 = h_val
                t0 -= 1
                if r0 >s t0 then
                    r0 = t0
                end
                mem64[stack + frame.iy_end] = r0

                t0 = mem64[stack + frame.iy_cur]
                t1 = mem64[stack + frame.iy_end]
                while t0 <=s t1 do
                    // py = iy_cur + 0.5
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 = r0
                    movi @a1, TRK_F64_HALF
                    invoke fm.f64_add
                    mem64[stack + frame.py_v] = r0

                    // Crosses iff (ya > py) != (yb > py)
                    a0 = mem64[stack + frame.ya_v]
                    a1 = mem64[stack + frame.py_v]
                    invoke fm.f64_cmp_gt
                    mem64[stack + frame.c1_v] = r0

                    a0 = mem64[stack + frame.yb_v]
                    a1 = mem64[stack + frame.py_v]
                    invoke fm.f64_cmp_gt
                    t0 = mem64[stack + frame.c1_v]
                    if r0 ~= t0 then
                        // x_int = xa + (py - ya) * (xb - xa) / (yb - ya)
                        a0 = mem64[stack + frame.py_v]
                        a1 = mem64[stack + frame.ya_v]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[stack + frame.dx_v]
                        invoke fm.f64_mul
                        a0 = r0
                        a1 = mem64[stack + frame.dy_v]
                        invoke fm.f64_div
                        a1 = r0
                        a0 = mem64[stack + frame.xa_v]
                        invoke fm.f64_add
                        mem64[stack + frame.x_int] = r0

                        // Toggle pixels ix in [0..width-1] where ix + 0.5 < x_int
                        a0 = r0
                        movi @a1, TRK_F64_HALF
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            // Check if x_int >= width + 0.5
                            a0 = mem64[stack + frame.wf_v]
                            movi @a1, TRK_F64_HALF
                            invoke fm.f64_add
                            a1 = r0
                            a0 = mem64[stack + frame.x_int]
                            invoke fm.f64_cmp_lt
                            if r0 == 0 then
                                mem64[stack + frame.lim_i] = w_val
                            else
                                a0 = mem64[stack + frame.x_int]
                                movi @a1, TRK_F64_HALF
                                invoke fm.f64_add
                                a0 = r0
                                invoke fm.f64_to_i64_trunc
                                if r0 >s w_val then
                                    r0 = w_val
                                end
                                mem64[stack + frame.lim_i] = r0

                                // Exact half-integer boundary adjustment: ensure (lim_i - 1) + 0.5 < x_int
                                t0 = mem64[stack + frame.lim_i]
                                if t0 >s 0 then
                                    a0 = t0
                                    a0 -= 1
                                    invoke fm.i64_to_f64
                                    a0 = r0
                                    movi @a1, TRK_F64_HALF
                                    invoke fm.f64_add
                                    a0 = r0
                                    a1 = mem64[stack + frame.x_int]
                                    invoke fm.f64_cmp_lt
                                    if r0 == 0 then
                                        t0 = mem64[stack + frame.lim_i]
                                        t0 -= 1
                                        mem64[stack + frame.lim_i] = t0
                                    end
                                end
                            end

                            // row_o = iy_cur * width
                            t0 = mem64[stack + frame.iy_cur]
                            t0 *= w_val
                            mem64[stack + frame.row_o] = t0

                            ix_cur = 0
                            t1 = mem64[stack + frame.lim_i]
                            while ix_cur <s t1 do
                                t0 = mem64[stack + frame.row_o]
                                t0 += ix_cur
                                a0 = mem8[mask_p + t0]
                                a0 ^= 255
                                mem8[mask_p + t0] = a0
                                ix_cur += 1
                            end
                        end
                    end

                    t0 = mem64[stack + frame.iy_cur]
                    t0 += 1
                    mem64[stack + frame.iy_cur] = t0
                    t1 = mem64[stack + frame.iy_end]
                end
            end
        end
        ret
    end

// mask_rasterize_bezier(arg0=*BezierSeg2D segs, arg1=seg_count, arg2=*u8 out_mask, arg3=width, arg4=height) -> ret0=filled_pixel_count
align 4
mask_rasterize_bezier:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(edge_xy: u8[32], segs_p: u64, seg_cnt: u64, cur_seg: u64, seg_idx: u64, step_k: u64, t_val: u64, total_px: u64), align 16
            let mask_p @ abi.s0, w_val @ abi.s1, h_val @ abi.s2, px_cnt @ abi.s3
            mem64[stack + frame.segs_p] = a0
            mem64[stack + frame.seg_cnt] = a1
            mask_p = a2
            w_val = a3
            h_val = a4
            px_cnt = 0

            if mask_p ~= 0 then
                if w_val >u 0 then
                    if h_val >u 0 then
                        // Zero out_mask[0 .. width * height - 1]
                        t0 = w_val
                        t0 *= h_val
                        mem64[stack + frame.total_px] = t0
                        t1 = 0
                        a0 = 0
                        while t1 <u t0 do
                            mem8[mask_p + t1] = a0
                            t1 += 1
                        end

                        t0 = mem64[stack + frame.segs_p]
                        t1 = mem64[stack + frame.seg_cnt]
                        if t0 ~= 0 then
                            if t1 >u 0 then
                                t0 = 0
                                mem64[stack + frame.seg_idx] = t0
                                while t0 <u t1 do
                                    // cur_seg = segs_p + seg_idx * 64
                                    a0 = t0
                                    a0 <<= 6
                                    a1 = mem64[stack + frame.segs_p]
                                    a1 += a0
                                    mem64[stack + frame.cur_seg] = a1

                                    // Initialize edge start = (seg.x0, seg.y0)
                                    addr_stack @t0, frame.edge_xy
                                    a0 = mem64[a1 + BezierSeg2D.x0]
                                    mem64[t0 + 0] = a0
                                    a0 = mem64[a1 + BezierSeg2D.y0]
                                    mem64[t0 + 8] = a0

                                    // Sample 8 linear edges per cubic Bezier segment (k = 1..8)
                                    t0 = 1
                                    mem64[stack + frame.step_k] = t0
                                    while t0 <=u 8 do
                                        if t0 == 8 then
                                            a1 = mem64[stack + frame.cur_seg]
                                            addr_stack @t1, frame.edge_xy
                                            a0 = mem64[a1 + BezierSeg2D.x1]
                                            mem64[t1 + 16] = a0
                                            a0 = mem64[a1 + BezierSeg2D.y1]
                                            mem64[t1 + 24] = a0
                                        else
                                            // t_val = step_k * 0.125
                                            a0 = t0
                                            invoke fm.i64_to_f64
                                            a0 = r0
                                            movi @a1, TRK_F64_EIGHTH
                                            invoke fm.f64_mul
                                            mem64[stack + frame.t_val] = r0

                                            t1 = mem64[stack + frame.cur_seg]
                                            a0 = mem64[t1 + BezierSeg2D.x0]
                                            a1 = mem64[t1 + BezierSeg2D.cx0]
                                            a2 = mem64[t1 + BezierSeg2D.cx1]
                                            a3 = mem64[t1 + BezierSeg2D.x1]
                                            a4 = mem64[stack + frame.t_val]
                                            invoke _bezier_eval_1d
                                            addr_stack @t1, frame.edge_xy
                                            mem64[t1 + 16] = r0

                                            t1 = mem64[stack + frame.cur_seg]
                                            a0 = mem64[t1 + BezierSeg2D.y0]
                                            a1 = mem64[t1 + BezierSeg2D.cy0]
                                            a2 = mem64[t1 + BezierSeg2D.cy1]
                                            a3 = mem64[t1 + BezierSeg2D.y1]
                                            a4 = mem64[stack + frame.t_val]
                                            invoke _bezier_eval_1d
                                            addr_stack @t1, frame.edge_xy
                                            mem64[t1 + 24] = r0
                                        end

                                        // Rasterize edge (edge_xy[0..1] -> edge_xy[2..3])
                                        addr_stack @a0, frame.edge_xy
                                        a1 = mask_p
                                        a2 = w_val
                                        a3 = h_val
                                        invoke _mask_raster_edge

                                        // Advance start point = end point
                                        addr_stack @t1, frame.edge_xy
                                        a0 = mem64[t1 + 16]
                                        mem64[t1 + 0] = a0
                                        a0 = mem64[t1 + 24]
                                        mem64[t1 + 8] = a0

                                        t0 = mem64[stack + frame.step_k]
                                        t0 += 1
                                        mem64[stack + frame.step_k] = t0
                                    end

                                    t0 = mem64[stack + frame.seg_idx]
                                    t0 += 1
                                    mem64[stack + frame.seg_idx] = t0
                                    t1 = mem64[stack + frame.seg_cnt]
                                end

                                // Count filled pixels
                                t0 = mem64[stack + frame.total_px]
                                t1 = 0
                                while t1 <u t0 do
                                    a0 = mem8[mask_p + t1]
                                    if a0 ~= 0 then
                                        px_cnt += 1
                                    end
                                    t1 += 1
                                end
                            end
                        end
                    end
                end
            end
            r0 = px_cnt
        end
        ret
    end

end
