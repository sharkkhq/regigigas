// tests/test_tracking.asm — Dual-Arch Verification of M8c:
//   4 Lens Distortion Models + Iterative Undistort, Projective Homography,
//   SfM Two-Ray Midpoint Triangulation, 2D 5x5 SSD Patch Tracker, Cubic Bezier Mask Rasterizer

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/math_f64.asm" as math
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l3_domain/tracking/tracking.asm" as trk

T_F64_ZERO      = 0x0000000000000000    //  0.0
T_F64_QTR       = 0x3FD0000000000000    //  0.25
T_F64_HALF      = 0x3FE0000000000000    //  0.5
T_F64_ONE       = 0x3FF0000000000000    //  1.0
T_F64_TWO       = 0x4000000000000000    //  2.0
T_F64_NEG_TWO   = 0xC000000000000000    // -2.0
T_F64_TWO_HALF  = 0x4004000000000000    //  2.5
T_F64_THREE     = 0x4008000000000000    //  3.0
T_F64_FIVE      = 0x4014000000000000    //  5.0
T_F64_EIGHT     = 0x4020000000000000    //  8.0
T_F64_SIXTEEN   = 0x4030000000000000    // 16.0
T_F64_TWENTYFOUR = 0x4038000000000000   // 24.0
T_F64_C_PLUS_K  = 0x40346B144454D289    // 16.0 + 8.0 * 0.5522847498307936
T_F64_C_MINUS_K = 0x402729D777565AEE    // 16.0 - 8.0 * 0.5522847498307936
T_F64_X_TEST    = 0x3FD999999999999A    //  0.4
T_F64_Y_TEST    = 0xBFD3333333333333    // -0.3
T_F64_K1        = 0x3FC3333333333333    //  0.15
T_F64_K2        = 0xBFA999999999999A    // -0.05
T_F64_P1        = 0x3F947AE147AE147B    //  0.02
T_F64_P2        = 0xBF847AE147AE147B    // -0.01
T_F64_TOL5      = 0x3EE4F8B588E368F1    //  1e-5

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract check_near
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract synth_marker
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 128
    stack_net 0
end

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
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

// check_near(arg0=val_f64, arg1=exp_f64, arg2=tol_f64) -> ret0=1 if |val-exp|<tol else 0
align 4
check_near:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, align 16
            let tol_v @ abi.s0
            tol_v = a2
            invoke fm.f64_sub
            a0 = r0
            invoke fm.f64_abs
            a0 = r0
            a1 = tol_v
            invoke fm.f64_cmp_lt
        end
        ret
    end

// synth_marker(arg0=*u8 img_32x32, arg1=center_x, arg2=center_y)
// Writes bright Gaussian-like radially peaked marker centered at (center_x, center_y)
align 4
synth_marker:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let t0 @ abi.t0, t1 @ abi.t1
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(py_i: u64, px_i: u64), align 16
            let buf_p @ abi.s0, mid_x @ abi.s1, mid_y @ abi.s2, row_o @ abi.s3
            buf_p = a0
            mid_x = a1
            mid_y = a2

            t0 = 0
            mem64[stack + frame.py_i] = t0
            while t0 <u 32 do
                row_o = t0
                row_o <<= 5
                t1 = 0
                mem64[stack + frame.px_i] = t1
                while t1 <u 32 do
                    // r2 = (px - mid_x)^2 + (py - mid_y)^2
                    a0 = t1
                    a0 -= mid_x
                    a0 *= a0
                    a1 = t0
                    a1 -= mid_y
                    a1 *= a1
                    a0 += a1

                    if a0 <u 24 then
                        a1 = 10
                        a0 *= a1
                        a1 = 250
                        a1 -= a0
                    else
                        a1 = 10
                    end

                    a2 = row_o
                    a2 += t1
                    mem8[buf_p + a2] = a1

                    t1 = mem64[stack + frame.px_i]
                    t1 += 1
                    mem64[stack + frame.px_i] = t1
                    t0 = mem64[stack + frame.py_i]
                end
                t0 = mem64[stack + frame.py_i]
                t0 += 1
                mem64[stack + frame.py_i] = t0
            end
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(lp: u8[48], xy_d: u8[16], xy_u: u8[16], hmat: u8[72], o1_v: u8[24], d1_v: u8[24], o2_v: u8[24], d2_v: u8[24], p3_v: u8[24], track_xy: u8[16], kind_i: u64), align 16
            let fc @ abi.s0, p_tmp @ abi.s1, p_tmp2 @ abi.s2, p_tmp3 @ abi.s3
            fc = 0

            // ---- 1. Lens model count & invalid-kind rejection + all 4 models round-trip ----
            invoke trk.lens_model_count
            if r0 ~= 4 then
                fc = 1
            end

            // Invalid kind = 0 and kind = 5 must return REGI_ERR_INVAL
            if fc == 0 then
                addr_stack @p_tmp, frame.lp
                t0 = 0
                mem32[p_tmp + trk.LensParams.kind] = t0
                a0 = p_tmp
                movi @a1, T_F64_X_TEST
                movi @a2, T_F64_Y_TEST
                addr_stack @a3, frame.xy_d
                invoke trk.lens_distort
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    fc = 2
                end
            end

            if fc == 0 then
                addr_stack @p_tmp, frame.lp
                t0 = 5
                mem32[p_tmp + trk.LensParams.kind] = t0
                a0 = p_tmp
                movi @a1, T_F64_X_TEST
                movi @a2, T_F64_Y_TEST
                addr_stack @a3, frame.xy_d
                invoke trk.lens_distort
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    fc = 3
                end
            end

            // Populate LensParams coefficients and test kinds 1..4 round-trip on (0.4, -0.3)
            if fc == 0 then
                addr_stack @p_tmp, frame.lp
                movi @t0, T_F64_K1
                mem64[p_tmp + trk.LensParams.k1] = t0
                movi @t0, T_F64_K2
                mem64[p_tmp + trk.LensParams.k2] = t0
                movi @t0, T_F64_P1
                mem64[p_tmp + trk.LensParams.p1] = t0
                movi @t0, T_F64_P2
                mem64[p_tmp + trk.LensParams.p2] = t0
                t0 = 0
                mem32[p_tmp + trk.LensParams._pad] = t0
                mem64[p_tmp + trk.LensParams._res] = t0

                t0 = 1
                mem64[stack + frame.kind_i] = t0
                while t0 <=u 4 do
                    if fc == 0 then
                        addr_stack @p_tmp, frame.lp
                        mem32[p_tmp + trk.LensParams.kind] = t0

                        // Distort (0.4, -0.3) -> xy_d
                        a0 = p_tmp
                        movi @a1, T_F64_X_TEST
                        movi @a2, T_F64_Y_TEST
                        addr_stack @a3, frame.xy_d
                        invoke trk.lens_distort
                        if r0 ~= abi0.REGI_OK then
                            fc = 4
                        else
                            // Ensure distortion actually moved the point
                            addr_stack @p_tmp2, frame.xy_d
                            a0 = mem64[p_tmp2 + 0]
                            movi @a1, T_F64_X_TEST
                            movi @a2, T_F64_TOL5
                            invoke check_near
                            if r0 ~= 0 then
                                fc = 5
                            else
                                // Undistort xy_d -> xy_u
                                addr_stack @p_tmp, frame.lp
                                addr_stack @p_tmp2, frame.xy_d
                                a0 = p_tmp
                                a1 = mem64[p_tmp2 + 0]
                                a2 = mem64[p_tmp2 + 8]
                                addr_stack @a3, frame.xy_u
                                invoke trk.lens_undistort
                                if r0 ~= abi0.REGI_OK then
                                    fc = 6
                                else
                                    // Verify xy_u ~= (0.4, -0.3) within 1e-5
                                    addr_stack @p_tmp3, frame.xy_u
                                    a0 = mem64[p_tmp3 + 0]
                                    movi @a1, T_F64_X_TEST
                                    movi @a2, T_F64_TOL5
                                    invoke check_near
                                    if r0 == 0 then
                                        fc = 7
                                    else
                                        addr_stack @p_tmp3, frame.xy_u
                                        a0 = mem64[p_tmp3 + 8]
                                        movi @a1, T_F64_Y_TEST
                                        movi @a2, T_F64_TOL5
                                        invoke check_near
                                        if r0 == 0 then
                                            fc = 8
                                        end
                                    end
                                end
                            end
                        end
                    end
                    t0 = mem64[stack + frame.kind_i]
                    t0 += 1
                    mem64[stack + frame.kind_i] = t0
                end
            end

            // ---- 2. Projective Homography: H = [[2,0,1],[0,3,1],[0.25,0.5,0]] on (2,3) -> (2.5, 5.0) ----
            if fc == 0 then
                addr_stack @p_tmp, frame.hmat
                movi @t0, T_F64_TWO
                mem64[p_tmp + 0] = t0
                movi @t0, T_F64_ZERO
                mem64[p_tmp + 8] = t0
                movi @t0, T_F64_ONE
                mem64[p_tmp + 16] = t0
                movi @t0, T_F64_ZERO
                mem64[p_tmp + 24] = t0
                movi @t0, T_F64_THREE
                mem64[p_tmp + 32] = t0
                movi @t0, T_F64_ONE
                mem64[p_tmp + 40] = t0
                movi @t0, T_F64_QTR
                mem64[p_tmp + 48] = t0
                movi @t0, T_F64_HALF
                mem64[p_tmp + 56] = t0
                movi @t0, T_F64_ZERO
                mem64[p_tmp + 64] = t0

                a0 = p_tmp
                movi @a1, T_F64_TWO
                movi @a2, T_F64_THREE
                addr_stack @a3, frame.xy_u
                invoke trk.homography_apply
                if r0 ~= abi0.REGI_OK then
                    fc = 9
                else
                    addr_stack @p_tmp2, frame.xy_u
                    a0 = mem64[p_tmp2 + 0]
                    movi @a1, T_F64_TWO_HALF
                    movi @a2, T_F64_TOL5
                    invoke check_near
                    if r0 == 0 then
                        fc = 10
                    else
                        addr_stack @p_tmp2, frame.xy_u
                        a0 = mem64[p_tmp2 + 8]
                        movi @a1, T_F64_FIVE
                        movi @a2, T_F64_TOL5
                        invoke check_near
                        if r0 == 0 then
                            fc = 11
                        end
                    end
                end
            end

            // Degenerate w == 0 homography must fail with REGI_ERR_INVAL
            if fc == 0 then
                addr_stack @p_tmp, frame.hmat
                movi @t0, T_F64_ZERO
                mem64[p_tmp + 48] = t0
                mem64[p_tmp + 56] = t0
                mem64[p_tmp + 64] = t0
                a0 = p_tmp
                movi @a1, T_F64_TWO
                movi @a2, T_F64_THREE
                addr_stack @a3, frame.xy_u
                invoke trk.homography_apply
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    fc = 12
                end
            end

            // ---- 3. SfM Two-Ray Triangulation: (-2,0,0)->(0,0,5) & (+2,0,0)->(0,0,5) -> (0,0,5) ----
            if fc == 0 then
                addr_stack @p_tmp, frame.o1_v
                movi @t0, T_F64_NEG_TWO
                mem64[p_tmp + fm.Vec3f64.x] = t0
                movi @t0, T_F64_ZERO
                mem64[p_tmp + fm.Vec3f64.y] = t0
                mem64[p_tmp + fm.Vec3f64.z] = t0

                addr_stack @p_tmp, frame.d1_v
                movi @t0, T_F64_TWO
                mem64[p_tmp + fm.Vec3f64.x] = t0
                movi @t0, T_F64_ZERO
                mem64[p_tmp + fm.Vec3f64.y] = t0
                movi @t0, T_F64_FIVE
                mem64[p_tmp + fm.Vec3f64.z] = t0
                a0 = p_tmp
                a1 = p_tmp
                invoke fm.vec3_norm

                addr_stack @p_tmp, frame.o2_v
                movi @t0, T_F64_TWO
                mem64[p_tmp + fm.Vec3f64.x] = t0
                movi @t0, T_F64_ZERO
                mem64[p_tmp + fm.Vec3f64.y] = t0
                mem64[p_tmp + fm.Vec3f64.z] = t0

                addr_stack @p_tmp, frame.d2_v
                movi @t0, T_F64_NEG_TWO
                mem64[p_tmp + fm.Vec3f64.x] = t0
                movi @t0, T_F64_ZERO
                mem64[p_tmp + fm.Vec3f64.y] = t0
                movi @t0, T_F64_FIVE
                mem64[p_tmp + fm.Vec3f64.z] = t0
                a0 = p_tmp
                a1 = p_tmp
                invoke fm.vec3_norm

                addr_stack @a0, frame.o1_v
                addr_stack @a1, frame.d1_v
                addr_stack @a2, frame.o2_v
                addr_stack @a3, frame.d2_v
                addr_stack @a4, frame.p3_v
                invoke trk.sfm_triangulate_rays
                if r0 ~= abi0.REGI_OK then
                    fc = 13
                else
                    addr_stack @p_tmp, frame.p3_v
                    a0 = mem64[p_tmp + fm.Vec3f64.x]
                    movi @a1, T_F64_ZERO
                    movi @a2, T_F64_TOL5
                    invoke check_near
                    if r0 == 0 then
                        fc = 14
                    else
                        addr_stack @p_tmp, frame.p3_v
                        a0 = mem64[p_tmp + fm.Vec3f64.y]
                        movi @a1, T_F64_ZERO
                        movi @a2, T_F64_TOL5
                        invoke check_near
                        if r0 == 0 then
                            fc = 15
                        else
                            addr_stack @p_tmp, frame.p3_v
                            a0 = mem64[p_tmp + fm.Vec3f64.z]
                            movi @a1, T_F64_FIVE
                            movi @a2, T_F64_TOL5
                            invoke check_near
                            if r0 == 0 then
                                fc = 16
                            end
                        end
                    end
                end
            end

            // Parallel rays must fail with REGI_ERR_INVAL
            if fc == 0 then
                addr_stack @a0, frame.o1_v
                addr_stack @a1, frame.d1_v
                addr_stack @a2, frame.o2_v
                addr_stack @a3, frame.d1_v
                addr_stack @a4, frame.p3_v
                invoke trk.sfm_triangulate_rays
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    fc = 17
                end
            end

            // ---- 4. 2D Patch Tracker: 32x32 Gaussian-like marker shifted by (+3, -2) -> exact dx=3, dy=-2, ssd=0 ----
            if fc == 0 then
                addr @a0, g_prev_luma
                a1 = 16
                a2 = 16
                invoke synth_marker

                addr @a0, g_curr_luma
                a1 = 19
                a2 = 14
                invoke synth_marker

                addr @a0, g_prev_luma
                addr @a1, g_curr_luma
                movi @a2, 0x0000002000000020        // (32 << 32) | 32
                movi @a3, 0x0000001000000010        // (16 << 32) | 16
                addr_stack @a4, frame.track_xy
                invoke trk.track_2d_patch
                if r0 ~= 0 then
                    fc = 18
                else
                    addr_stack @p_tmp, frame.track_xy
                    t0 = mem64[p_tmp + 0]
                    t1 = mem64[p_tmp + 8]
                    a0 = -2
                    if t0 ~= 3 then
                        fc = 19
                    elseif t1 ~= a0 then
                        fc = 20
                    end
                end
            end

            // ---- 5. Cubic Bezier Mask Rasterizer: 4-seg circle center (16,16) radius 8 on 32x32 ----
            if fc == 0 then
                addr @p_tmp, g_segs

                // Seg 0: (24,16) -> (16,24)
                movi @t0, T_F64_TWENTYFOUR
                mem64[p_tmp + trk.BezierSeg2D.x0] = t0
                movi @t0, T_F64_SIXTEEN
                mem64[p_tmp + trk.BezierSeg2D.y0] = t0
                movi @t0, T_F64_TWENTYFOUR
                mem64[p_tmp + trk.BezierSeg2D.cx0] = t0
                movi @t0, T_F64_C_PLUS_K
                mem64[p_tmp + trk.BezierSeg2D.cy0] = t0
                movi @t0, T_F64_C_PLUS_K
                mem64[p_tmp + trk.BezierSeg2D.cx1] = t0
                movi @t0, T_F64_TWENTYFOUR
                mem64[p_tmp + trk.BezierSeg2D.cy1] = t0
                movi @t0, T_F64_SIXTEEN
                mem64[p_tmp + trk.BezierSeg2D.x1] = t0
                movi @t0, T_F64_TWENTYFOUR
                mem64[p_tmp + trk.BezierSeg2D.y1] = t0

                // Seg 1: (16,24) -> (8,16)
                p_tmp += 64
                movi @t0, T_F64_SIXTEEN
                mem64[p_tmp + trk.BezierSeg2D.x0] = t0
                movi @t0, T_F64_TWENTYFOUR
                mem64[p_tmp + trk.BezierSeg2D.y0] = t0
                movi @t0, T_F64_C_MINUS_K
                mem64[p_tmp + trk.BezierSeg2D.cx0] = t0
                movi @t0, T_F64_TWENTYFOUR
                mem64[p_tmp + trk.BezierSeg2D.cy0] = t0
                movi @t0, T_F64_EIGHT
                mem64[p_tmp + trk.BezierSeg2D.cx1] = t0
                movi @t0, T_F64_C_PLUS_K
                mem64[p_tmp + trk.BezierSeg2D.cy1] = t0
                movi @t0, T_F64_EIGHT
                mem64[p_tmp + trk.BezierSeg2D.x1] = t0
                movi @t0, T_F64_SIXTEEN
                mem64[p_tmp + trk.BezierSeg2D.y1] = t0

                // Seg 2: (8,16) -> (16,8)
                p_tmp += 64
                movi @t0, T_F64_EIGHT
                mem64[p_tmp + trk.BezierSeg2D.x0] = t0
                movi @t0, T_F64_SIXTEEN
                mem64[p_tmp + trk.BezierSeg2D.y0] = t0
                movi @t0, T_F64_EIGHT
                mem64[p_tmp + trk.BezierSeg2D.cx0] = t0
                movi @t0, T_F64_C_MINUS_K
                mem64[p_tmp + trk.BezierSeg2D.cy0] = t0
                movi @t0, T_F64_C_MINUS_K
                mem64[p_tmp + trk.BezierSeg2D.cx1] = t0
                movi @t0, T_F64_EIGHT
                mem64[p_tmp + trk.BezierSeg2D.cy1] = t0
                movi @t0, T_F64_SIXTEEN
                mem64[p_tmp + trk.BezierSeg2D.x1] = t0
                movi @t0, T_F64_EIGHT
                mem64[p_tmp + trk.BezierSeg2D.y1] = t0

                // Seg 3: (16,8) -> (24,16)
                p_tmp += 64
                movi @t0, T_F64_SIXTEEN
                mem64[p_tmp + trk.BezierSeg2D.x0] = t0
                movi @t0, T_F64_EIGHT
                mem64[p_tmp + trk.BezierSeg2D.y0] = t0
                movi @t0, T_F64_C_PLUS_K
                mem64[p_tmp + trk.BezierSeg2D.cx0] = t0
                movi @t0, T_F64_EIGHT
                mem64[p_tmp + trk.BezierSeg2D.cy0] = t0
                movi @t0, T_F64_TWENTYFOUR
                mem64[p_tmp + trk.BezierSeg2D.cx1] = t0
                movi @t0, T_F64_C_MINUS_K
                mem64[p_tmp + trk.BezierSeg2D.cy1] = t0
                movi @t0, T_F64_TWENTYFOUR
                mem64[p_tmp + trk.BezierSeg2D.x1] = t0
                movi @t0, T_F64_SIXTEEN
                mem64[p_tmp + trk.BezierSeg2D.y1] = t0

                addr @a0, g_segs
                a1 = 4
                addr @a2, g_mask
                a3 = 32
                a4 = 32
                invoke trk.mask_rasterize_bezier
                if r0 <=u 150 then
                    fc = 21
                elseif r0 >=u 250 then
                    fc = 22
                else
                    addr @p_tmp, g_mask
                    // Center pixel (16, 16) = 16*32 + 16 = 528 must be 255
                    t0 = mem8[p_tmp + 528]
                    // Corner pixel (1, 1) = 1*32 + 1 = 33 must be 0
                    t1 = mem8[p_tmp + 33]
                    if t0 ~= 255 then
                        fc = 23
                    elseif t1 ~= 0 then
                        fc = 24
                    end
                end
            end

            if fc == 0 then
                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            else
                r0 = fc
            end
        end
        ret
    end

emit math.text
emit linux.text
emit fm.text
emit trk.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_tracking (4 lens models round-trip, projective homography, SfM ray triangulation, 2D 5x5 SSD patch track, cubic Bezier even-odd mask raster)\n"
s_pass_end:

emit math.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_prev_luma: reserve u8[1024], align=16
    g_curr_luma: reserve u8[1024], align=16
    g_mask:      reserve u8[1024], align=16
    g_segs:      reserve u8[256], align=16
mem_end:
end
