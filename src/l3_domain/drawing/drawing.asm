// src/l3_domain/drawing/drawing.asm — Layer 3: Grease Pencil v3 / Drawing Engine
//   Layers, Variable-Radius 3D Strokes via Bishop Rotation-Minimizing Frame (RMF) Tube Sweep,
//   Closed Fill Tessellation & 9 Drawing FX
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/edit_mesh.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em

if_arch x86
    bits 64
end

// ---- Canonical 9 Drawing FX IDs ----
DFX_BLUR            = 1
DFX_COLORIZE        = 2
DFX_FLIP            = 3
DFX_GLOW            = 4
DFX_PIXELATE        = 5
DFX_RIM             = 6
DFX_SHADOW          = 7
DFX_SWIRL           = 8
DFX_WAVE            = 9
DFX_COUNT           = 9

// ---- Internal f64 Constants ----
F64_PT_NINE         = 0x3FECCCCCCCCCCCCD    // 0.9
F64_MIN_RAD         = 0x3F847AE147AE147B    // 0.01

// ---- Structs (Exact ABI Layouts) ----

struct DrawPoint, layout=c
    x:        u64                   // +0   f64
    y:        u64                   // +8   f64
    z:        u64                   // +16  f64
    radius:   u64                   // +24  f64
    opacity:  u64                   // +32  f64
    strength: u64                   // +40  f64
end
assert DrawPoint.SIZE == 48
assert DrawPoint.x == fm.Vec3f64.x
assert DrawPoint.y == fm.Vec3f64.y
assert DrawPoint.z == fm.Vec3f64.z

struct DrawStroke, layout=c
    pts_ptr:  u64                   // +0   *DrawPoint
    pt_count: u32                   // +8
    layer_id: u32                   // +12
    mat_rgba: u32                   // +16
    sides:    u32                   // +20  tube radial segments (default 8, clamped 4..16)
    closed:   u32                   // +24  0 = open capped tube, !=0 = closed loop
    flags:    u32                   // +28
    _res:     u64[2]                // +32..47
end
assert DrawStroke.SIZE == 48

struct DrawLayer, layout=c
    opacity:      u64               // +0   f64
    offset_z:     u64               // +8   f64
    blend_mode:   u32               // +16
    flags:        u32               // +20
    stroke_start: u32               // +24
    stroke_count: u32               // +28
    _res:         u64[2]            // +32..47
end
assert DrawLayer.SIZE == 48

// ---- Contracts ----

contract drawing_fx_count
    inputs    none
    outputs   abi.ret0
    clobbers  none
    stack_max 0
    stack_net 0
end

contract drawing_fx_wave
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract drawing_fx_swirl
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

contract _draw_vec3_sub
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 96
    stack_net 0
end

contract _draw_bishop_step
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

contract drawing_stroke_to_mesh
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

contract drawing_fill_to_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

region text

// ---- 1. Drawing FX Count ----

// drawing_fx_count() -> ret0=9
align 4
drawing_fx_count:
    do
        let r0 @ abi.ret0
        r0 = DFX_COUNT
        ret
    end

// ---- 2. Drawing FX: Wave ----

// drawing_fx_wave(arg0=*DrawStroke stroke, arg1=amp_f64, arg2=freq_f64)
// Deforms stroke points smoothly along Z by amp * sin(freq * idx).
align 4
drawing_fx_wave:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(npts: u64, pt_addr: u64), align 16
            let pts @ abi.s0, amp @ abi.s1, freq @ abi.s2, idx @ abi.s3, n_rem @ abi.s4
            if a0 ~= 0 then
                pts = mem64[a0 + DrawStroke.pts_ptr]
                n_rem = mem32[a0 + DrawStroke.pt_count]
                amp = a1
                freq = a2
                mem64[stack + frame.npts] = n_rem

                if pts ~= 0 then
                    idx = 0
                    while idx <u n_rem do
                        t0 = idx
                        t1 = DrawPoint.SIZE
                        t0 *= t1
                        t0 += pts
                        mem64[stack + frame.pt_addr] = t0

                        // dz = amp * sin(freq * idx)
                        a0 = idx
                        invoke fm.i64_to_f64
                        a1 = r0
                        a0 = freq
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_sin
                        a1 = r0
                        a0 = amp
                        invoke fm.f64_mul

                        // z += dz
                        t0 = mem64[stack + frame.pt_addr]
                        a1 = r0
                        a0 = mem64[t0 + DrawPoint.z]
                        invoke fm.f64_add
                        t0 = mem64[stack + frame.pt_addr]
                        mem64[t0 + DrawPoint.z] = r0

                        idx += 1
                        n_rem = mem64[stack + frame.npts]
                    end
                end
            end
        end
        ret
    end

// ---- 3. Drawing FX: Swirl ----

// drawing_fx_swirl(arg0=*DrawStroke stroke, arg1=angle_f64, arg2=radius_f64)
// Swirls stroke points in XY around origin by angle attenuated by max(0, 1 - r/radius).
align 4
drawing_fx_swirl:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(npts: u64, pt_addr: u64, px: u64, py: u64, cos_a: u64, sin_a: u64, tmp_v: u64), align 16
            let pts @ abi.s0, ang @ abi.s1, srad @ abi.s2, idx @ abi.s3, theta @ abi.s4
            if a0 ~= 0 then
                pts = mem64[a0 + DrawStroke.pts_ptr]
                t0 = mem32[a0 + DrawStroke.pt_count]
                mem64[stack + frame.npts] = t0
                ang = a1
                srad = a2

                if pts ~= 0 then
                    // Require radius > 0
                    a0 = srad
                    a1 = fm.F64_ZERO
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        idx = 0
                        t0 = mem64[stack + frame.npts]
                        while idx <u t0 do
                            t0 = idx
                            t1 = DrawPoint.SIZE
                            t0 *= t1
                            t0 += pts
                            mem64[stack + frame.pt_addr] = t0

                            a0 = mem64[t0 + DrawPoint.x]
                            mem64[stack + frame.px] = a0
                            a1 = mem64[t0 + DrawPoint.y]
                            mem64[stack + frame.py] = a1

                            // r = hypot(px, py)
                            invoke fm.f64_hypot
                            // ratio = r / radius
                            a0 = r0
                            a1 = srad
                            invoke fm.f64_div
                            // att = max(0, 1 - ratio)
                            a1 = r0
                            movi @a0, fm.F64_ONE
                            invoke fm.f64_sub
                            a0 = r0
                            a1 = fm.F64_ZERO
                            invoke fm.f64_max
                            // theta = angle * att
                            a1 = r0
                            a0 = ang
                            invoke fm.f64_mul
                            theta = r0

                            a0 = theta
                            invoke fm.f64_cos
                            mem64[stack + frame.cos_a] = r0
                            a0 = theta
                            invoke fm.f64_sin
                            mem64[stack + frame.sin_a] = r0

                            // nx = px * cos_a - py * sin_a
                            a0 = mem64[stack + frame.px]
                            a1 = mem64[stack + frame.cos_a]
                            invoke fm.f64_mul
                            mem64[stack + frame.tmp_v] = r0
                            a0 = mem64[stack + frame.py]
                            a1 = mem64[stack + frame.sin_a]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[stack + frame.tmp_v]
                            invoke fm.f64_sub
                            theta = r0              // hold nx

                            // ny = px * sin_a + py * cos_a
                            a0 = mem64[stack + frame.px]
                            a1 = mem64[stack + frame.sin_a]
                            invoke fm.f64_mul
                            mem64[stack + frame.tmp_v] = r0
                            a0 = mem64[stack + frame.py]
                            a1 = mem64[stack + frame.cos_a]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[stack + frame.tmp_v]
                            invoke fm.f64_add

                            t0 = mem64[stack + frame.pt_addr]
                            mem64[t0 + DrawPoint.x] = theta
                            mem64[t0 + DrawPoint.y] = r0

                            idx += 1
                            t0 = mem64[stack + frame.npts]
                        end
                    end
                end
            end
        end
        ret
    end

// ---- Internal Vec3 / Bishop RMF Helpers ----

// _draw_vec3_sub(arg0=*Vec3f64 a, arg1=*Vec3f64 b, arg2=*Vec3f64 out) -> out = a - b
align 4
_draw_vec3_sub:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let va @ abi.s0, vb @ abi.s1, vo @ abi.s2
            va = a0
            vb = a1
            vo = a2

            a0 = mem64[va + fm.Vec3f64.x]
            a1 = mem64[vb + fm.Vec3f64.x]
            invoke fm.f64_sub
            mem64[vo + fm.Vec3f64.x] = r0

            a0 = mem64[va + fm.Vec3f64.y]
            a1 = mem64[vb + fm.Vec3f64.y]
            invoke fm.f64_sub
            mem64[vo + fm.Vec3f64.y] = r0

            a0 = mem64[va + fm.Vec3f64.z]
            a1 = mem64[vb + fm.Vec3f64.z]
            invoke fm.f64_sub
            mem64[vo + fm.Vec3f64.z] = r0
        end
        ret
    end

// _draw_bishop_step(arg0=*Vec3f64 t_prev, arg1=*Vec3f64 t_curr, arg2=*Vec3f64 n_inout, arg3=*Vec3f64 b_out)
// Parallel-transports orthogonal normal n_inout from unit tangent t_prev to t_curr via exact
// Rodrigues rotation (axis = t_prev x t_curr, cos = t_prev . t_curr), re-orthogonalizes against
// t_curr, and computes right-handed binormal b_out = normalize(t_curr x n_inout).
align 4
_draw_bishop_step:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(axis_v: u8[24], av_v: u8[24], tmp_v: u8[24], cos_v: u64, denom_v: u64, k_v: u64, acc_v: u64), align 16
            let tp @ abi.s0, tc @ abi.s1, np @ abi.s2, b_ptr @ abi.s3, proj @ abi.s4
            tp = a0
            tc = a1
            np = a2
            b_ptr = a3

            // axis = t_prev x t_curr
            a0 = tp
            a1 = tc
            addr_stack @a2, frame.axis_v
            invoke fm.vec3_cross

            // cos_v = dot(t_prev, t_curr)
            a0 = tp
            a1 = tc
            invoke fm.vec3_dot
            mem64[stack + frame.cos_v] = r0

            // denom = 1.0 + cos_v
            a1 = r0
            movi @a0, fm.F64_ONE
            invoke fm.f64_add
            mem64[stack + frame.denom_v] = r0

            a0 = r0
            movi @a1, fm.F64_EPS
            invoke fm.f64_cmp_gt
            if r0 ~= 0 then
                // av = axis x n
                addr_stack @a0, frame.axis_v
                a1 = np
                addr_stack @a2, frame.av_v
                invoke fm.vec3_cross

                // k = dot(axis, n) / (1 + cos)
                addr_stack @a0, frame.axis_v
                a1 = np
                invoke fm.vec3_dot
                a0 = r0
                a1 = mem64[stack + frame.denom_v]
                invoke fm.f64_div
                mem64[stack + frame.k_v] = r0

                // tmp_v.x = n.x * cos_v + av.x + axis.x * k
                a0 = mem64[np + fm.Vec3f64.x]
                a1 = mem64[stack + frame.cos_v]
                invoke fm.f64_mul
                addr_stack @t0, frame.av_v
                a1 = mem64[t0 + fm.Vec3f64.x]
                a0 = r0
                invoke fm.f64_add
                mem64[stack + frame.acc_v] = r0
                addr_stack @t0, frame.axis_v
                a0 = mem64[t0 + fm.Vec3f64.x]
                a1 = mem64[stack + frame.k_v]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.acc_v]
                invoke fm.f64_add
                addr_stack @t0, frame.tmp_v
                mem64[t0 + fm.Vec3f64.x] = r0

                // tmp_v.y = n.y * cos_v + av.y + axis.y * k
                a0 = mem64[np + fm.Vec3f64.y]
                a1 = mem64[stack + frame.cos_v]
                invoke fm.f64_mul
                addr_stack @t0, frame.av_v
                a1 = mem64[t0 + fm.Vec3f64.y]
                a0 = r0
                invoke fm.f64_add
                mem64[stack + frame.acc_v] = r0
                addr_stack @t0, frame.axis_v
                a0 = mem64[t0 + fm.Vec3f64.y]
                a1 = mem64[stack + frame.k_v]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.acc_v]
                invoke fm.f64_add
                addr_stack @t0, frame.tmp_v
                mem64[t0 + fm.Vec3f64.y] = r0

                // tmp_v.z = n.z * cos_v + av.z + axis.z * k
                a0 = mem64[np + fm.Vec3f64.z]
                a1 = mem64[stack + frame.cos_v]
                invoke fm.f64_mul
                addr_stack @t0, frame.av_v
                a1 = mem64[t0 + fm.Vec3f64.z]
                a0 = r0
                invoke fm.f64_add
                mem64[stack + frame.acc_v] = r0
                addr_stack @t0, frame.axis_v
                a0 = mem64[t0 + fm.Vec3f64.z]
                a1 = mem64[stack + frame.k_v]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.acc_v]
                invoke fm.f64_add
                addr_stack @t0, frame.tmp_v
                mem64[t0 + fm.Vec3f64.z] = r0

                // Copy tmp_v -> np
                t0 = mem64[t0 + fm.Vec3f64.x]
                mem64[np + fm.Vec3f64.x] = t0
                addr_stack @t0, frame.tmp_v
                t0 = mem64[t0 + fm.Vec3f64.y]
                mem64[np + fm.Vec3f64.y] = t0
                addr_stack @t0, frame.tmp_v
                t0 = mem64[t0 + fm.Vec3f64.z]
                mem64[np + fm.Vec3f64.z] = t0
            else
                // 180-degree reversal fallback: negate N
                a0 = mem64[np + fm.Vec3f64.x]
                invoke fm.f64_neg
                mem64[np + fm.Vec3f64.x] = r0
                a0 = mem64[np + fm.Vec3f64.y]
                invoke fm.f64_neg
                mem64[np + fm.Vec3f64.y] = r0
                a0 = mem64[np + fm.Vec3f64.z]
                invoke fm.f64_neg
                mem64[np + fm.Vec3f64.z] = r0
            end

            // Gram-Schmidt cleanup: n = normalize(n - tc * dot(n, tc))
            a0 = np
            a1 = tc
            invoke fm.vec3_dot
            proj = r0

            a0 = mem64[tc + fm.Vec3f64.x]
            a1 = proj
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[np + fm.Vec3f64.x]
            invoke fm.f64_sub
            mem64[np + fm.Vec3f64.x] = r0

            a0 = mem64[tc + fm.Vec3f64.y]
            a1 = proj
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[np + fm.Vec3f64.y]
            invoke fm.f64_sub
            mem64[np + fm.Vec3f64.y] = r0

            a0 = mem64[tc + fm.Vec3f64.z]
            a1 = proj
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[np + fm.Vec3f64.z]
            invoke fm.f64_sub
            mem64[np + fm.Vec3f64.z] = r0

            a0 = np
            a1 = np
            invoke fm.vec3_norm
            a0 = r0
            movi @a1, fm.F64_EPS
            invoke fm.f64_cmp_le
            if r0 ~= 0 then
                // Degenerate N fallback: pick non-collinear axis
                a0 = mem64[tc + fm.Vec3f64.z]
                invoke fm.f64_abs
                a0 = r0
                movi @a1, F64_PT_NINE
                invoke fm.f64_cmp_lt
                addr_stack @t0, frame.tmp_v
                if r0 ~= 0 then
                    a0 = fm.F64_ZERO
                    movi @a1, fm.F64_ONE
                    mem64[t0 + fm.Vec3f64.x] = a0
                    mem64[t0 + fm.Vec3f64.y] = a0
                    mem64[t0 + fm.Vec3f64.z] = a1
                else
                    a0 = fm.F64_ZERO
                    movi @a1, fm.F64_ONE
                    mem64[t0 + fm.Vec3f64.x] = a1
                    mem64[t0 + fm.Vec3f64.y] = a0
                    mem64[t0 + fm.Vec3f64.z] = a0
                end
                addr_stack @a0, frame.tmp_v
                a1 = tc
                a2 = np
                invoke fm.vec3_cross
                a0 = np
                a1 = np
                invoke fm.vec3_norm
            end

            // Right-handed binormal: B = normalize(T x N)
            a0 = tc
            a1 = np
            a2 = b_ptr
            invoke fm.vec3_cross
            a0 = b_ptr
            a1 = b_ptr
            invoke fm.vec3_norm
        end
        ret
    end

// ---- 4. Bishop RMF Variable-Radius 3D Tube Sweep ----

// drawing_stroke_to_mesh(arg0=*DrawStroke stroke, arg1=*EditMesh out_mesh) -> ret0=REGI_OK|err
align 4
drawing_stroke_to_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cos_tbl: u8[128], sin_tbl: u8[128], t_prev: u8[24], t_cur: u8[24], n_cur: u8[24], b_cur: u8[24], ref_v: u8[24], pts_p: u64, npts: u64, sides_v: u64, closed_v: u64, mat_v: u64, dtheta: u64, rad_v: u64, rc_v: u64, rs_v: u64, vx_v: u64, vy_v: u64, vz_v: u64, seg_cnt: u64, r0_base: u64, r1_base: u64, start_c: u64, end_c: u64, pt_cur: u64), align 16
            let st @ abi.s0, mp @ abi.s1, i_idx @ abi.s2, j_idx @ abi.s3, tmp @ abi.s4
            st = a0
            mp = a1

            if st == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif mp == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                t0 = mem64[st + DrawStroke.pts_ptr]
                mem64[stack + frame.pts_p] = t0
                t1 = mem32[st + DrawStroke.pt_count]
                mem64[stack + frame.npts] = t1
                tmp = mem32[st + DrawStroke.closed]
                mem64[stack + frame.closed_v] = tmp
                a0 = mem32[st + DrawStroke.mat_rgba]
                mem64[stack + frame.mat_v] = a0

                // Validate point count: >= 2 for open, >= 3 for closed loop
                a1 = 0
                if t0 == 0 then
                    a1 = 1
                elseif t1 <u 2 then
                    a1 = 1
                elseif tmp ~= 0 then
                    if t1 <u 3 then
                        a1 = 1
                    end
                end

                if a1 ~= 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    // Clamp sides to 4..16 (default 8 if 0)
                    t0 = mem32[st + DrawStroke.sides]
                    if t0 == 0 then
                        t0 = 8
                    elseif t0 <u 4 then
                        t0 = 4
                    elseif t0 >u 16 then
                        t0 = 16
                    end
                    mem64[stack + frame.sides_v] = t0

                    // Initialize EditMesh: vcap = npts*sides + 4, tcap = 2*npts*sides + 4
                    t1 = mem64[stack + frame.npts]
                    t1 *= t0
                    a1 = t1
                    a1 += 4
                    a2 = t1
                    a2 <<= 1
                    a2 += 4
                    a0 = mp
                    invoke em.mesh_init
                    if r0 == 0 then
                        // Copy stroke material RGBA onto out_mesh
                        t0 = mem64[stack + frame.mat_v]
                        mem32[mp + abi0.EditMesh.mat_rgba] = t0:32

                        // Precompute cos/sin lookup table for ring angles 0..sides-1
                        a0 = mem64[stack + frame.sides_v]
                        invoke fm.i64_to_f64
                        a1 = r0
                        movi @a0, fm.F64_TAU
                        invoke fm.f64_div
                        mem64[stack + frame.dtheta] = r0

                        j_idx = 0
                        t0 = mem64[stack + frame.sides_v]
                        while j_idx <u t0 do
                            a0 = j_idx
                            invoke fm.i64_to_f64
                            a0 = r0
                            a1 = mem64[stack + frame.dtheta]
                            invoke fm.f64_mul
                            tmp = r0

                            a0 = tmp
                            invoke fm.f64_cos
                            t1 = j_idx
                            t1 <<= 3
                            addr_stack @t0, frame.cos_tbl
                            mem64[t0 + t1] = r0

                            a0 = tmp
                            invoke fm.f64_sin
                            t1 = j_idx
                            t1 <<= 3
                            addr_stack @t0, frame.sin_tbl
                            mem64[t0 + t1] = r0

                            j_idx += 1
                            t0 = mem64[stack + frame.sides_v]
                        end

                        // Stream rings i = 0 .. npts-1 with Bishop RMF parallel transport
                        i_idx = 0
                        t0 = mem64[stack + frame.npts]
                        while i_idx <u t0 do
                            // Compute prev_idx (a0) and next_idx (a1) for tangent T_i
                            t1 = mem64[stack + frame.closed_v]
                            if t1 == 0 then
                                if i_idx == 0 then
                                    a0 = 0
                                    a1 = 1
                                else
                                    tmp = t0
                                    tmp -= 1
                                    if i_idx == tmp then
                                        a0 = tmp
                                        a0 -= 1
                                        a1 = tmp
                                    else
                                        a0 = i_idx
                                        a0 -= 1
                                        a1 = i_idx
                                        a1 += 1
                                    end
                                end
                            else
                                if i_idx == 0 then
                                    a0 = t0
                                    a0 -= 1
                                else
                                    a0 = i_idx
                                    a0 -= 1
                                end
                                a1 = i_idx
                                a1 += 1
                                if a1 == t0 then
                                    a1 = 0
                                end
                            end

                            // t_cur = normalize(P[next] - P[prev])
                            t0 = mem64[stack + frame.pts_p]
                            t1 = DrawPoint.SIZE
                            a1 *= t1
                            a1 += t0
                            a0 *= t1
                            a0 += t0
                            tmp = a1                // save P[next]
                            a1 = a0                 // b = P[prev]
                            a0 = tmp                // a = P[next]
                            addr_stack @a2, frame.t_cur
                            invoke _draw_vec3_sub

                            addr_stack @a0, frame.t_cur
                            addr_stack @a1, frame.t_cur
                            invoke fm.vec3_norm
                            a0 = r0
                            movi @a1, fm.F64_EPS
                            invoke fm.f64_cmp_le
                            if r0 ~= 0 then
                                // Fallback: P[next] - P[i], or previous tangent, or +X
                                t0 = i_idx
                                t1 = DrawPoint.SIZE
                                t0 *= t1
                                t1 = mem64[stack + frame.pts_p]
                                t0 += t1
                                a0 = tmp
                                a1 = t0
                                addr_stack @a2, frame.t_cur
                                invoke _draw_vec3_sub
                                addr_stack @a0, frame.t_cur
                                addr_stack @a1, frame.t_cur
                                invoke fm.vec3_norm
                                a0 = r0
                                movi @a1, fm.F64_EPS
                                invoke fm.f64_cmp_le
                                if r0 ~= 0 then
                                    addr_stack @a0, frame.t_cur
                                    if i_idx >u 0 then
                                        addr_stack @a1, frame.t_prev
                                        t0 = mem64[a1 + fm.Vec3f64.x]
                                        mem64[a0 + fm.Vec3f64.x] = t0
                                        t0 = mem64[a1 + fm.Vec3f64.y]
                                        mem64[a0 + fm.Vec3f64.y] = t0
                                        t0 = mem64[a1 + fm.Vec3f64.z]
                                        mem64[a0 + fm.Vec3f64.z] = t0
                                    else
                                        movi @t0, fm.F64_ONE
                                        t1 = fm.F64_ZERO
                                        mem64[a0 + fm.Vec3f64.x] = t0
                                        mem64[a0 + fm.Vec3f64.y] = t1
                                        mem64[a0 + fm.Vec3f64.z] = t1
                                    end
                                end
                            end

                            // Initialize frame at i == 0, or Bishop parallel-transport for i > 0
                            if i_idx == 0 then
                                addr_stack @t0, frame.t_cur
                                a0 = mem64[t0 + fm.Vec3f64.z]
                                invoke fm.f64_abs
                                a0 = r0
                                movi @a1, F64_PT_NINE
                                invoke fm.f64_cmp_lt
                                addr_stack @t0, frame.ref_v
                                if r0 ~= 0 then
                                    a0 = fm.F64_ZERO
                                    movi @a1, fm.F64_ONE
                                    mem64[t0 + fm.Vec3f64.x] = a0
                                    mem64[t0 + fm.Vec3f64.y] = a0
                                    mem64[t0 + fm.Vec3f64.z] = a1
                                else
                                    a0 = fm.F64_ZERO
                                    movi @a1, fm.F64_ONE
                                    mem64[t0 + fm.Vec3f64.x] = a1
                                    mem64[t0 + fm.Vec3f64.y] = a0
                                    mem64[t0 + fm.Vec3f64.z] = a0
                                end

                                addr_stack @a0, frame.ref_v
                                addr_stack @a1, frame.t_cur
                                addr_stack @a2, frame.n_cur
                                invoke fm.vec3_cross
                                addr_stack @a0, frame.n_cur
                                addr_stack @a1, frame.n_cur
                                invoke fm.vec3_norm

                                addr_stack @a0, frame.t_cur
                                addr_stack @a1, frame.n_cur
                                addr_stack @a2, frame.b_cur
                                invoke fm.vec3_cross
                                addr_stack @a0, frame.b_cur
                                addr_stack @a1, frame.b_cur
                                invoke fm.vec3_norm
                            else
                                addr_stack @a0, frame.t_prev
                                addr_stack @a1, frame.t_cur
                                addr_stack @a2, frame.n_cur
                                addr_stack @a3, frame.b_cur
                                invoke _draw_bishop_step
                            end

                            // Load P[i] pointer & clamp radius > 0
                            t0 = i_idx
                            t1 = DrawPoint.SIZE
                            t0 *= t1
                            t1 = mem64[stack + frame.pts_p]
                            t0 += t1
                            mem64[stack + frame.pt_cur] = t0
                            a0 = mem64[t0 + DrawPoint.radius]
                            mem64[stack + frame.rad_v] = a0
                            movi @a1, fm.F64_EPS
                            invoke fm.f64_cmp_le
                            if r0 ~= 0 then
                                movi @t0, F64_MIN_RAD
                                mem64[stack + frame.rad_v] = t0
                            end

                            // Emit `sides` ring vertices around P[i]
                            j_idx = 0
                            t0 = mem64[stack + frame.sides_v]
                            while j_idx <u t0 do
                                t1 = j_idx
                                t1 <<= 3
                                addr_stack @a0, frame.cos_tbl
                                a0 = mem64[a0 + t1]
                                a1 = mem64[stack + frame.rad_v]
                                invoke fm.f64_mul
                                mem64[stack + frame.rc_v] = r0

                                t1 = j_idx
                                t1 <<= 3
                                addr_stack @a0, frame.sin_tbl
                                a0 = mem64[a0 + t1]
                                a1 = mem64[stack + frame.rad_v]
                                invoke fm.f64_mul
                                mem64[stack + frame.rs_v] = r0

                                // vx = P.x + rc * N.x + rs * B.x
                                addr_stack @t0, frame.n_cur
                                a0 = mem64[t0 + fm.Vec3f64.x]
                                a1 = mem64[stack + frame.rc_v]
                                invoke fm.f64_mul
                                tmp = r0
                                addr_stack @t0, frame.b_cur
                                a0 = mem64[t0 + fm.Vec3f64.x]
                                a1 = mem64[stack + frame.rs_v]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = tmp
                                invoke fm.f64_add
                                a1 = r0
                                t0 = mem64[stack + frame.pt_cur]
                                a0 = mem64[t0 + DrawPoint.x]
                                invoke fm.f64_add
                                mem64[stack + frame.vx_v] = r0

                                // vy = P.y + rc * N.y + rs * B.y
                                addr_stack @t0, frame.n_cur
                                a0 = mem64[t0 + fm.Vec3f64.y]
                                a1 = mem64[stack + frame.rc_v]
                                invoke fm.f64_mul
                                tmp = r0
                                addr_stack @t0, frame.b_cur
                                a0 = mem64[t0 + fm.Vec3f64.y]
                                a1 = mem64[stack + frame.rs_v]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = tmp
                                invoke fm.f64_add
                                a1 = r0
                                t0 = mem64[stack + frame.pt_cur]
                                a0 = mem64[t0 + DrawPoint.y]
                                invoke fm.f64_add
                                mem64[stack + frame.vy_v] = r0

                                // vz = P.z + rc * N.z + rs * B.z
                                addr_stack @t0, frame.n_cur
                                a0 = mem64[t0 + fm.Vec3f64.z]
                                a1 = mem64[stack + frame.rc_v]
                                invoke fm.f64_mul
                                tmp = r0
                                addr_stack @t0, frame.b_cur
                                a0 = mem64[t0 + fm.Vec3f64.z]
                                a1 = mem64[stack + frame.rs_v]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = tmp
                                invoke fm.f64_add
                                a1 = r0
                                t0 = mem64[stack + frame.pt_cur]
                                a0 = mem64[t0 + DrawPoint.z]
                                invoke fm.f64_add
                                mem64[stack + frame.vz_v] = r0

                                a0 = mp
                                a1 = mem64[stack + frame.vx_v]
                                a2 = mem64[stack + frame.vy_v]
                                a3 = mem64[stack + frame.vz_v]
                                invoke em.mesh_add_vert

                                j_idx += 1
                                t0 = mem64[stack + frame.sides_v]
                            end

                            // Save t_cur -> t_prev for next Bishop step
                            addr_stack @a0, frame.t_cur
                            addr_stack @a1, frame.t_prev
                            t0 = mem64[a0 + fm.Vec3f64.x]
                            mem64[a1 + fm.Vec3f64.x] = t0
                            t0 = mem64[a0 + fm.Vec3f64.y]
                            mem64[a1 + fm.Vec3f64.y] = t0
                            t0 = mem64[a0 + fm.Vec3f64.z]
                            mem64[a1 + fm.Vec3f64.z] = t0

                            i_idx += 1
                            t0 = mem64[stack + frame.npts]
                        end

                        // Stitch outward quad strips between consecutive rings using em.mesh_add_tri
                        t0 = mem64[stack + frame.npts]
                        t1 = mem64[stack + frame.closed_v]
                        if t1 == 0 then
                            t0 -= 1
                        end
                        mem64[stack + frame.seg_cnt] = t0

                        i_idx = 0
                        while i_idx <u t0 do
                            t1 = mem64[stack + frame.sides_v]
                            a0 = i_idx
                            a0 *= t1
                            mem64[stack + frame.r0_base] = a0

                            a1 = i_idx
                            a1 += 1
                            tmp = mem64[stack + frame.npts]
                            if a1 == tmp then
                                a1 = 0
                            end
                            a1 *= t1
                            mem64[stack + frame.r1_base] = a1

                            j_idx = 0
                            while j_idx <u t1 do
                                tmp = j_idx
                                tmp += 1
                                if tmp == t1 then
                                    tmp = 0
                                end

                                // Tri 1: (r0+j, r0+jn, r1+jn)
                                a0 = mp
                                a1 = mem64[stack + frame.r0_base]
                                a2 = a1
                                a1 += j_idx
                                a2 += tmp
                                a3 = mem64[stack + frame.r1_base]
                                a3 += tmp
                                a4 = abi0.TAG_SIDE
                                invoke em.mesh_add_tri

                                // Tri 2: (r0+j, r1+jn, r1+j)
                                a0 = mp
                                a1 = mem64[stack + frame.r0_base]
                                a1 += j_idx
                                a2 = mem64[stack + frame.r1_base]
                                a3 = a2
                                a2 += tmp
                                a3 += j_idx
                                a4 = abi0.TAG_SIDE
                                invoke em.mesh_add_tri

                                j_idx += 1
                                t1 = mem64[stack + frame.sides_v]
                            end

                            i_idx += 1
                            t0 = mem64[stack + frame.seg_cnt]
                        end

                        // For open strokes, emit start and end center vertices + watertight cap fans
                        t0 = mem64[stack + frame.closed_v]
                        if t0 == 0 then
                            t1 = mem64[stack + frame.pts_p]
                            a0 = mp
                            a1 = mem64[t1 + DrawPoint.x]
                            a2 = mem64[t1 + DrawPoint.y]
                            a3 = mem64[t1 + DrawPoint.z]
                            invoke em.mesh_add_vert
                            mem64[stack + frame.start_c] = r0

                            t0 = mem64[stack + frame.npts]
                            t0 -= 1
                            t1 = DrawPoint.SIZE
                            t0 *= t1
                            t1 = mem64[stack + frame.pts_p]
                            t1 += t0
                            a0 = mp
                            a1 = mem64[t1 + DrawPoint.x]
                            a2 = mem64[t1 + DrawPoint.y]
                            a3 = mem64[t1 + DrawPoint.z]
                            invoke em.mesh_add_vert
                            mem64[stack + frame.end_c] = r0

                            t0 = mem64[stack + frame.npts]
                            t0 -= 1
                            t1 = mem64[stack + frame.sides_v]
                            t0 *= t1
                            mem64[stack + frame.r1_base] = t0

                            j_idx = 0
                            while j_idx <u t1 do
                                tmp = j_idx
                                tmp += 1
                                if tmp == t1 then
                                    tmp = 0
                                end

                                // Start cap (-T_0): (start_c, jn, j)
                                a0 = mp
                                a1 = mem64[stack + frame.start_c]
                                a2 = tmp
                                a3 = j_idx
                                a4 = abi0.TAG_CAP
                                invoke em.mesh_add_tri

                                // End cap (+T_{n-1}): (end_c, last_base+j, last_base+jn)
                                a0 = mp
                                a1 = mem64[stack + frame.end_c]
                                a2 = mem64[stack + frame.r1_base]
                                a3 = a2
                                a2 += j_idx
                                a3 += tmp
                                a4 = abi0.TAG_CAP
                                invoke em.mesh_add_tri

                                j_idx += 1
                                t1 = mem64[stack + frame.sides_v]
                            end
                        end

                        r0 = abi0.REGI_OK
                    end
                end
            end
        end
        ret
    end

// ---- 5. Closed Fill Solid Slab Tessellation ----

// drawing_fill_to_mesh(arg0=*DrawStroke stroke, arg1=*EditMesh out_mesh, arg2=thickness_f64) -> ret0=REGI_OK|err
// Extrudes a closed convex/star-shaped stroke loop by thickness_f64 along Z into a watertight solid slab.
align 4
drawing_fill_to_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pts_p: u64, npts: u64, mat_v: u64, hz_v: u64, cen_x: u64, cen_y: u64, cen_z: u64, area2: u64, is_cw: u64, bot_c: u64, top_c: u64, tmp_a: u64, tmp_b: u64, pt_a: u64, pt_b: u64), align 16
            let st @ abi.s0, mp @ abi.s1, idx @ abi.s2, nxt @ abi.s3, thick @ abi.s4
            st = a0
            mp = a1
            thick = a2

            if st == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif mp == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                t0 = mem64[st + DrawStroke.pts_ptr]
                mem64[stack + frame.pts_p] = t0
                t1 = mem32[st + DrawStroke.pt_count]
                mem64[stack + frame.npts] = t1
                a0 = mem32[st + DrawStroke.mat_rgba]
                mem64[stack + frame.mat_v] = a0

                a1 = 0
                if t0 == 0 then
                    a1 = 1
                elseif t1 <u 3 then
                    a1 = 1
                end

                if a1 ~= 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    // Validate thickness > eps
                    a0 = thick
                    movi @a1, fm.F64_EPS
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        r0 = abi0.REGI_ERR_INVAL
                    else
                        // hz = thickness * 0.5
                        a0 = thick
                        movi @a1, fm.F64_HALF
                        invoke fm.f64_mul
                        mem64[stack + frame.hz_v] = r0

                        // Init mesh: vcap = 2*n + 4, tcap = 4*n + 4
                        t0 = mem64[stack + frame.npts]
                        a1 = t0
                        a1 <<= 1
                        a1 += 4
                        a2 = t0
                        a2 <<= 2
                        a2 += 4
                        a0 = mp
                        invoke em.mesh_init
                        if r0 == 0 then
                            t0 = mem64[stack + frame.mat_v]
                            mem32[mp + abi0.EditMesh.mat_rgba] = t0:32

                            // 1. Compute centroid (cen_x, cen_y, cen_z)
                            t0 = fm.F64_ZERO
                            mem64[stack + frame.cen_x] = t0
                            mem64[stack + frame.cen_y] = t0
                            mem64[stack + frame.cen_z] = t0

                            idx = 0
                            t0 = mem64[stack + frame.npts]
                            while idx <u t0 do
                                t1 = idx
                                a0 = DrawPoint.SIZE
                                t1 *= a0
                                a0 = mem64[stack + frame.pts_p]
                                t1 += a0
                                mem64[stack + frame.pt_a] = t1

                                a0 = mem64[stack + frame.cen_x]
                                a1 = mem64[t1 + DrawPoint.x]
                                invoke fm.f64_add
                                mem64[stack + frame.cen_x] = r0

                                t1 = mem64[stack + frame.pt_a]
                                a0 = mem64[stack + frame.cen_y]
                                a1 = mem64[t1 + DrawPoint.y]
                                invoke fm.f64_add
                                mem64[stack + frame.cen_y] = r0

                                t1 = mem64[stack + frame.pt_a]
                                a0 = mem64[stack + frame.cen_z]
                                a1 = mem64[t1 + DrawPoint.z]
                                invoke fm.f64_add
                                mem64[stack + frame.cen_z] = r0

                                idx += 1
                                t0 = mem64[stack + frame.npts]
                            end

                            a0 = mem64[stack + frame.npts]
                            invoke fm.i64_to_f64
                            thick = r0                  // reuse thick reg to hold f64(npts)

                            a0 = mem64[stack + frame.cen_x]
                            a1 = thick
                            invoke fm.f64_div
                            mem64[stack + frame.cen_x] = r0

                            a0 = mem64[stack + frame.cen_y]
                            a1 = thick
                            invoke fm.f64_div
                            mem64[stack + frame.cen_y] = r0

                            a0 = mem64[stack + frame.cen_z]
                            a1 = thick
                            invoke fm.f64_div
                            mem64[stack + frame.cen_z] = r0

                            // 2. Compute signed 2D XY shoelace area to detect CCW vs CW input loop
                            t0 = fm.F64_ZERO
                            mem64[stack + frame.area2] = t0
                            idx = 0
                            t0 = mem64[stack + frame.npts]
                            while idx <u t0 do
                                nxt = idx
                                nxt += 1
                                if nxt == t0 then
                                    nxt = 0
                                end

                                t1 = idx
                                a0 = DrawPoint.SIZE
                                t1 *= a0
                                a0 = mem64[stack + frame.pts_p]
                                t1 += a0
                                mem64[stack + frame.pt_a] = t1

                                t1 = nxt
                                a0 = DrawPoint.SIZE
                                t1 *= a0
                                a0 = mem64[stack + frame.pts_p]
                                t1 += a0
                                mem64[stack + frame.pt_b] = t1

                                // (x_i - cen_x) * (y_nxt - cen_y) - (y_i - cen_y) * (x_nxt - cen_x)
                                t1 = mem64[stack + frame.pt_a]
                                a0 = mem64[t1 + DrawPoint.x]
                                a1 = mem64[stack + frame.cen_x]
                                invoke fm.f64_sub
                                mem64[stack + frame.tmp_a] = r0

                                t1 = mem64[stack + frame.pt_b]
                                a0 = mem64[t1 + DrawPoint.y]
                                a1 = mem64[stack + frame.cen_y]
                                invoke fm.f64_sub
                                a1 = r0
                                a0 = mem64[stack + frame.tmp_a]
                                invoke fm.f64_mul
                                mem64[stack + frame.tmp_a] = r0

                                t1 = mem64[stack + frame.pt_a]
                                a0 = mem64[t1 + DrawPoint.y]
                                a1 = mem64[stack + frame.cen_y]
                                invoke fm.f64_sub
                                mem64[stack + frame.tmp_b] = r0

                                t1 = mem64[stack + frame.pt_b]
                                a0 = mem64[t1 + DrawPoint.x]
                                a1 = mem64[stack + frame.cen_x]
                                invoke fm.f64_sub
                                a1 = r0
                                a0 = mem64[stack + frame.tmp_b]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.tmp_a]
                                invoke fm.f64_sub
                                a1 = r0
                                a0 = mem64[stack + frame.area2]
                                invoke fm.f64_add
                                mem64[stack + frame.area2] = r0

                                idx += 1
                                t0 = mem64[stack + frame.npts]
                            end

                            a0 = mem64[stack + frame.area2]
                            a1 = fm.F64_ZERO
                            invoke fm.f64_cmp_lt
                            mem64[stack + frame.is_cw] = r0

                            // 3. Emit bottom perimeter verts 0..n-1 (z - hz)
                            idx = 0
                            t0 = mem64[stack + frame.npts]
                            while idx <u t0 do
                                t1 = idx
                                a0 = DrawPoint.SIZE
                                t1 *= a0
                                a0 = mem64[stack + frame.pts_p]
                                t1 += a0
                                mem64[stack + frame.pt_a] = t1

                                a0 = mem64[t1 + DrawPoint.z]
                                a1 = mem64[stack + frame.hz_v]
                                invoke fm.f64_sub
                                a3 = r0
                                t1 = mem64[stack + frame.pt_a]
                                a0 = mp
                                a1 = mem64[t1 + DrawPoint.x]
                                a2 = mem64[t1 + DrawPoint.y]
                                invoke em.mesh_add_vert

                                idx += 1
                                t0 = mem64[stack + frame.npts]
                            end

                            // 4. Emit top perimeter verts n..2*n-1 (z + hz)
                            idx = 0
                            t0 = mem64[stack + frame.npts]
                            while idx <u t0 do
                                t1 = idx
                                a0 = DrawPoint.SIZE
                                t1 *= a0
                                a0 = mem64[stack + frame.pts_p]
                                t1 += a0
                                mem64[stack + frame.pt_a] = t1

                                a0 = mem64[t1 + DrawPoint.z]
                                a1 = mem64[stack + frame.hz_v]
                                invoke fm.f64_add
                                a3 = r0
                                t1 = mem64[stack + frame.pt_a]
                                a0 = mp
                                a1 = mem64[t1 + DrawPoint.x]
                                a2 = mem64[t1 + DrawPoint.y]
                                invoke em.mesh_add_vert

                                idx += 1
                                t0 = mem64[stack + frame.npts]
                            end

                            // 5. Emit bottom & top centroid vertices
                            a0 = mem64[stack + frame.cen_z]
                            a1 = mem64[stack + frame.hz_v]
                            invoke fm.f64_sub
                            a3 = r0
                            a0 = mp
                            a1 = mem64[stack + frame.cen_x]
                            a2 = mem64[stack + frame.cen_y]
                            invoke em.mesh_add_vert
                            mem64[stack + frame.bot_c] = r0

                            a0 = mem64[stack + frame.cen_z]
                            a1 = mem64[stack + frame.hz_v]
                            invoke fm.f64_add
                            a3 = r0
                            a0 = mp
                            a1 = mem64[stack + frame.cen_x]
                            a2 = mem64[stack + frame.cen_y]
                            invoke em.mesh_add_vert
                            mem64[stack + frame.top_c] = r0

                            // 6. Emit perimeter side quads + bottom & top centroid cap fans
                            idx = 0
                            t0 = mem64[stack + frame.npts]
                            while idx <u t0 do
                                nxt = idx
                                nxt += 1
                                if nxt == t0 then
                                    nxt = 0
                                end

                                t1 = mem64[stack + frame.is_cw]
                                if t1 == 0 then
                                    // CCW loop: outward normals
                                    // Side Tri 1: (idx, nxt, n + nxt)
                                    a0 = mp
                                    a1 = idx
                                    a2 = nxt
                                    a3 = nxt
                                    a3 += t0
                                    a4 = abi0.TAG_SIDE
                                    invoke em.mesh_add_tri

                                    // Side Tri 2: (idx, n + nxt, n + idx)
                                    t0 = mem64[stack + frame.npts]
                                    a0 = mp
                                    a1 = idx
                                    a2 = nxt
                                    a2 += t0
                                    a3 = idx
                                    a3 += t0
                                    a4 = abi0.TAG_SIDE
                                    invoke em.mesh_add_tri

                                    // Bottom cap (-Z): (bot_c, nxt, idx)
                                    a0 = mp
                                    a1 = mem64[stack + frame.bot_c]
                                    a2 = nxt
                                    a3 = idx
                                    a4 = abi0.TAG_BOTTOM
                                    invoke em.mesh_add_tri

                                    // Top cap (+Z): (top_c, n + idx, n + nxt)
                                    t0 = mem64[stack + frame.npts]
                                    a0 = mp
                                    a1 = mem64[stack + frame.top_c]
                                    a2 = idx
                                    a2 += t0
                                    a3 = nxt
                                    a3 += t0
                                    a4 = abi0.TAG_TOP
                                    invoke em.mesh_add_tri
                                else
                                    // CW loop: reversed winding for outward normals
                                    // Side Tri 1: (idx, n + nxt, nxt)
                                    a0 = mp
                                    a1 = idx
                                    a2 = nxt
                                    a2 += t0
                                    a3 = nxt
                                    a4 = abi0.TAG_SIDE
                                    invoke em.mesh_add_tri

                                    // Side Tri 2: (idx, n + idx, n + nxt)
                                    t0 = mem64[stack + frame.npts]
                                    a0 = mp
                                    a1 = idx
                                    a2 = idx
                                    a2 += t0
                                    a3 = nxt
                                    a3 += t0
                                    a4 = abi0.TAG_SIDE
                                    invoke em.mesh_add_tri

                                    // Bottom cap (-Z): (bot_c, idx, nxt)
                                    a0 = mp
                                    a1 = mem64[stack + frame.bot_c]
                                    a2 = idx
                                    a3 = nxt
                                    a4 = abi0.TAG_BOTTOM
                                    invoke em.mesh_add_tri

                                    // Top cap (+Z): (top_c, n + nxt, n + idx)
                                    t0 = mem64[stack + frame.npts]
                                    a0 = mp
                                    a1 = mem64[stack + frame.top_c]
                                    a2 = nxt
                                    a2 += t0
                                    a3 = idx
                                    a3 += t0
                                    a4 = abi0.TAG_TOP
                                    invoke em.mesh_add_tri
                                end

                                idx += 1
                                t0 = mem64[stack + frame.npts]
                            end

                            r0 = abi0.REGI_OK
                        end
                    end
                end
            end
        end
        ret
    end

end
