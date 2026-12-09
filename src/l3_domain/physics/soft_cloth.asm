// src/l3_domain/physics/soft_cloth.asm — Layer 3: XPBD Cloth & Soft Body, FTL Hair Strands & Dynamic Paint
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Provides:
//   - particle_init:      Initialize an IEEE-754 f64 Particle (inv_mass == 0.0 => pinned)
//   - xpbd_step_cloth:    Substepped XPBD cloth/soft-body solver with distance constraints,
//                         wind, floor plane collision, and optional sphere collider
//   - hair_step_strand:   Inextensible Follow-The-Leader (FTL) hair strand solver pinned at root
//   - dynpaint_stamp:     Smooth quartic falloff Dynamic Paint wetness stamp [0..1] onto EditMesh
//   - cloth_sync_to_mesh: Copy Particle positions back into EditMesh SoA vertex arrays

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm

// ---- Local IEEE-754 f64 Constants ----
SC_F64_ZERO  = 0x0000000000000000
SC_F64_ONE   = 0x3FF0000000000000
SC_F64_EPS   = 0x3D719799812DEA11       // 1e-12
SC_HAIR_DAMP = 0x3FEFAE147AE147AE       // 0.99

// ---- 1. Simulation Particle (80 bytes; all IEEE-754 f64 bit-patterns) ----
// inv_mass == 0.0 means pinned (infinite mass).
struct Particle, layout=c
    px:       u64                       // +0   current position X
    py:       u64                       // +8   current position Y
    pz:       u64                       // +16  current position Z
    prev_x:   u64                       // +24  previous substep position X
    prev_y:   u64                       // +32  previous substep position Y
    prev_z:   u64                       // +40  previous substep position Z
    vx:       u64                       // +48  velocity X
    vy:       u64                       // +56  velocity Y
    vz:       u64                       // +64  velocity Z
    inv_mass: u64                       // +72  1/m (0.0 => pinned)
end
assert Particle.SIZE == 80

// ---- 2. XPBD Distance Constraint (32 bytes) ----
struct DistConstraint, layout=c
    i0:         u32                     // +0   particle index 0
    i1:         u32                     // +4   particle index 1
    rest_len:   u64                     // +8   f64 rest length
    compliance: u64                     // +16  f64 XPBD compliance alpha_tilde (>= 0.0)
    _pad:       u64                     // +24
end
assert DistConstraint.SIZE == 32

// ---- 3. Cloth Simulation Parameters (96 bytes) ----
struct ClothParams, layout=c
    dt:         u64                     // +0   f64 frame timestep
    gx:         u64                     // +8   f64 gravity X
    gy:         u64                     // +16  f64 gravity Y
    gz:         u64                     // +24  f64 gravity Z
    damping:    u64                     // +32  f64 velocity damping per substep
    floor_z:    u64                     // +40  f64 horizontal floor height
    sph_cx:     u64                     // +48  f64 sphere collider center X
    sph_cy:     u64                     // +56  f64 sphere collider center Y
    sph_cz:     u64                     // +64  f64 sphere collider center Z
    sph_r:      u64                     // +72  f64 sphere collider radius
    wind_x:     u64                     // +80  f64 wind acceleration X
    substeps:   u32                     // +88  XPBD substep count (>= 1)
    use_sphere: u32                     // +92  nonzero => enable sphere collider
end
assert ClothParams.SIZE == 96

// ---- Contracts ----

// particle_init(arg0=*Particle, arg1=x, arg2=y, arg3=z, arg4=inv_mass)
contract particle_init
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.t0, flags
    stack_max 0
    stack_net 0
end

// xpbd_step_cloth(arg0=*Particle parts, arg1=part_count, arg2=*DistConstraint cons, arg3=con_count, arg4=*ClothParams params)
contract xpbd_step_cloth
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// hair_step_strand(arg0=*Particle strand_pts, arg1=pt_count, arg2=seg_len_f64, arg3=dt_f64, arg4=gz_f64)
contract hair_step_strand
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

// dynpaint_stamp(arg0=*EditMesh canvas, arg1=*u64 paint_f64_arr, arg2=*Vec3f64 brush_pos, arg3=brush_r_f64, arg4=strength_f64) -> ret0=painted_vert_count
contract dynpaint_stamp
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

// cloth_sync_to_mesh(arg0=*Particle parts, arg1=*EditMesh mesh)
contract cloth_sync_to_mesh
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 0
    stack_net 0
end

region text

// ---- 1. particle_init(arg0=*Particle, arg1=x, arg2=y, arg3=z, arg4=inv_mass) ----
align 4
particle_init:
    do
        let pt @ abi.arg0, px_v @ abi.arg1, py_v @ abi.arg2, pz_v @ abi.arg3, im_v @ abi.arg4
        let z0 @ abi.t0

        mem64[pt + Particle.px] = px_v
        mem64[pt + Particle.py] = py_v
        mem64[pt + Particle.pz] = pz_v
        mem64[pt + Particle.prev_x] = px_v
        mem64[pt + Particle.prev_y] = py_v
        mem64[pt + Particle.prev_z] = pz_v
        z0 = 0
        mem64[pt + Particle.vx] = z0
        mem64[pt + Particle.vy] = z0
        mem64[pt + Particle.vz] = z0
        mem64[pt + Particle.inv_mass] = im_v
        ret
    end

// ---- 2. xpbd_step_cloth(arg0=*Particle, arg1=part_count, arg2=*DistConstraint, arg3=con_count, arg4=*ClothParams) ----
align 4
xpbd_step_cloth:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cons_p: u64, con_n: u64, n_sub: u64, step_k: u64, sub_dt: u64, sub_dt2: u64, dv_x: u64, dv_y: u64, dv_z: u64, cptr: u64, idx_c: u64, w_0: u64, w_1: u64, w_sum: u64, d_x: u64, d_y: u64, d_z: u64, cur_len: u64, lol: u64, s_val: u64, tmp_v: u64), align 16
            let parts @ abi.s0, p_cnt @ abi.s1, prm @ abi.s2, pptr @ abi.s3, idx_i @ abi.s4
            parts = a0
            p_cnt = a1
            mem64[stack + frame.cons_p] = a2
            mem64[stack + frame.con_n] = a3
            prm = a4

            if p_cnt >u 0 then
                // Substep count (clamp 0 -> 1)
                t0 = mem32[prm + ClothParams.substeps]
                if t0 == 0 then
                    t0 = 1
                end
                mem64[stack + frame.n_sub] = t0

                // sub_dt = dt / substeps
                a0 = t0
                invoke fm.i64_to_f64
                a1 = r0
                a0 = mem64[prm + ClothParams.dt]
                invoke fm.f64_div
                mem64[stack + frame.sub_dt] = r0

                // Guard sub_dt > EPS
                a0 := r0
                movi @a1, SC_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    // sub_dt2 = sub_dt * sub_dt
                    t0 = mem64[stack + frame.sub_dt]
                    a0 = t0
                    a1 = t0
                    invoke fm.f64_mul
                    mem64[stack + frame.sub_dt2] = r0

                    // dv_x = sub_dt * (gx + wind_x), dv_y = sub_dt * gy, dv_z = sub_dt * gz
                    a0 = mem64[prm + ClothParams.gx]
                    a1 = mem64[prm + ClothParams.wind_x]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[stack + frame.sub_dt]
                    invoke fm.f64_mul
                    mem64[stack + frame.dv_x] = r0

                    a0 = mem64[prm + ClothParams.gy]
                    a1 = mem64[stack + frame.sub_dt]
                    invoke fm.f64_mul
                    mem64[stack + frame.dv_y] = r0

                    a0 = mem64[prm + ClothParams.gz]
                    a1 = mem64[stack + frame.sub_dt]
                    invoke fm.f64_mul
                    mem64[stack + frame.dv_z] = r0

                    // Main substep loop
                    t0 = 0
                    mem64[stack + frame.step_k] = t0
                    t1 = mem64[stack + frame.n_sub]
                    while t0 <u t1 do
                        // ---- Pass 1: Predict positions for unpinned particles ----
                        pptr = parts
                        idx_i = 0
                        while idx_i <u p_cnt do
                            a0 = mem64[pptr + Particle.inv_mass]
                            a1 = 0
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                // prev = pos
                                t0 = mem64[pptr + Particle.px]
                                mem64[pptr + Particle.prev_x] = t0
                                t0 = mem64[pptr + Particle.py]
                                mem64[pptr + Particle.prev_y] = t0
                                t0 = mem64[pptr + Particle.pz]
                                mem64[pptr + Particle.prev_z] = t0

                                // vx = (vx + dv_x) * damping; px += sub_dt * vx
                                a0 = mem64[pptr + Particle.vx]
                                a1 = mem64[stack + frame.dv_x]
                                invoke fm.f64_add
                                a0 := r0
                                a1 = mem64[prm + ClothParams.damping]
                                invoke fm.f64_mul
                                mem64[pptr + Particle.vx] = r0
                                a0 := r0
                                a1 = mem64[stack + frame.sub_dt]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[pptr + Particle.px]
                                invoke fm.f64_add
                                mem64[pptr + Particle.px] = r0

                                // vy = (vy + dv_y) * damping; py += sub_dt * vy
                                a0 = mem64[pptr + Particle.vy]
                                a1 = mem64[stack + frame.dv_y]
                                invoke fm.f64_add
                                a0 := r0
                                a1 = mem64[prm + ClothParams.damping]
                                invoke fm.f64_mul
                                mem64[pptr + Particle.vy] = r0
                                a0 := r0
                                a1 = mem64[stack + frame.sub_dt]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[pptr + Particle.py]
                                invoke fm.f64_add
                                mem64[pptr + Particle.py] = r0

                                // vz = (vz + dv_z) * damping; pz += sub_dt * vz
                                a0 = mem64[pptr + Particle.vz]
                                a1 = mem64[stack + frame.dv_z]
                                invoke fm.f64_add
                                a0 := r0
                                a1 = mem64[prm + ClothParams.damping]
                                invoke fm.f64_mul
                                mem64[pptr + Particle.vz] = r0
                                a0 := r0
                                a1 = mem64[stack + frame.sub_dt]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[pptr + Particle.pz]
                                invoke fm.f64_add
                                mem64[pptr + Particle.pz] = r0
                            end
                            pptr += Particle.SIZE
                            idx_i += 1
                        end

                        // ---- Pass 2: Solve XPBD distance constraints ----
                        // Note: inside this loop pptr holds p0 ptr, idx_i holds p1 ptr.
                        t0 = 0
                        mem64[stack + frame.idx_c] = t0
                        t1 = mem64[stack + frame.con_n]
                        while t0 <u t1 do
                            t0 <<= 5                    // idx_c * 32 (DistConstraint.SIZE)
                            a0 = mem64[stack + frame.cons_p]
                            a0 += t0
                            mem64[stack + frame.cptr] = a0

                            t0 = mem32[a0 + DistConstraint.i0]
                            t1 = mem32[a0 + DistConstraint.i1]
                            if t0 <u p_cnt then
                                if t1 <u p_cnt then
                                    // p0 = parts + i0 * 80; p1 = parts + i1 * 80
                                    pptr = t0
                                    pptr <<= 6
                                    t0 <<= 4
                                    pptr += t0
                                    pptr += parts

                                    idx_i = t1
                                    idx_i <<= 6
                                    t1 <<= 4
                                    idx_i += t1
                                    idx_i += parts

                                    t0 = mem64[pptr + Particle.inv_mass]
                                    mem64[stack + frame.w_0] = t0
                                    t1 = mem64[idx_i + Particle.inv_mass]
                                    mem64[stack + frame.w_1] = t1

                                    a0 = t0
                                    a1 = t1
                                    invoke fm.f64_add
                                    mem64[stack + frame.w_sum] = r0

                                    a0 := r0
                                    movi @a1, SC_F64_EPS
                                    invoke fm.f64_cmp_gt
                                    if r0 ~= 0 then
                                        // d = p1 - p0
                                        a0 = mem64[idx_i + Particle.px]
                                        a1 = mem64[pptr + Particle.px]
                                        invoke fm.f64_sub
                                        mem64[stack + frame.d_x] = r0
                                        t0 = r0
                                        a0 = t0
                                        a1 = t0
                                        invoke fm.f64_mul
                                        mem64[stack + frame.tmp_v] = r0

                                        a0 = mem64[idx_i + Particle.py]
                                        a1 = mem64[pptr + Particle.py]
                                        invoke fm.f64_sub
                                        mem64[stack + frame.d_y] = r0
                                        t0 = r0
                                        a0 = t0
                                        a1 = t0
                                        invoke fm.f64_mul
                                        a1 = r0
                                        a0 = mem64[stack + frame.tmp_v]
                                        invoke fm.f64_add
                                        mem64[stack + frame.tmp_v] = r0

                                        a0 = mem64[idx_i + Particle.pz]
                                        a1 = mem64[pptr + Particle.pz]
                                        invoke fm.f64_sub
                                        mem64[stack + frame.d_z] = r0
                                        t0 = r0
                                        a0 = t0
                                        a1 = t0
                                        invoke fm.f64_mul
                                        a1 = r0
                                        a0 = mem64[stack + frame.tmp_v]
                                        invoke fm.f64_add
                                        a0 := r0
                                        invoke fm.f64_sqrt
                                        mem64[stack + frame.cur_len] = r0

                                        a0 := r0
                                        movi @a1, SC_F64_EPS
                                        invoke fm.f64_cmp_gt
                                        if r0 ~= 0 then
                                            // alpha = compliance / sub_dt2
                                            t0 = mem64[stack + frame.cptr]
                                            a0 = mem64[t0 + DistConstraint.compliance]
                                            a1 = mem64[stack + frame.sub_dt2]
                                            invoke fm.f64_div
                                            // denom = w0 + w1 + alpha
                                            a0 := r0
                                            a1 = mem64[stack + frame.w_sum]
                                            invoke fm.f64_add
                                            mem64[stack + frame.tmp_v] = r0

                                            a0 := r0
                                            movi @a1, SC_F64_EPS
                                            invoke fm.f64_cmp_gt
                                            if r0 ~= 0 then
                                                // C = cur_len - rest_len; lambda = -C / denom; lol = lambda / cur_len
                                                t0 = mem64[stack + frame.cptr]
                                                a0 = mem64[stack + frame.cur_len]
                                                a1 = mem64[t0 + DistConstraint.rest_len]
                                                invoke fm.f64_sub
                                                a0 := r0
                                                invoke fm.f64_neg
                                                a0 := r0
                                                a1 = mem64[stack + frame.tmp_v]
                                                invoke fm.f64_div
                                                a0 := r0
                                                a1 = mem64[stack + frame.cur_len]
                                                invoke fm.f64_div
                                                mem64[stack + frame.lol] = r0

                                                // Update p0 if unpinned: p0 -= (w0 * lol) * d
                                                a0 = mem64[stack + frame.w_0]
                                                a1 = 0
                                                invoke fm.f64_cmp_gt
                                                if r0 ~= 0 then
                                                    a0 = mem64[stack + frame.w_0]
                                                    a1 = mem64[stack + frame.lol]
                                                    invoke fm.f64_mul
                                                    mem64[stack + frame.s_val] = r0

                                                    a0 := r0
                                                    a1 = mem64[stack + frame.d_x]
                                                    invoke fm.f64_mul
                                                    a1 = r0
                                                    a0 = mem64[pptr + Particle.px]
                                                    invoke fm.f64_sub
                                                    mem64[pptr + Particle.px] = r0

                                                    a0 = mem64[stack + frame.s_val]
                                                    a1 = mem64[stack + frame.d_y]
                                                    invoke fm.f64_mul
                                                    a1 = r0
                                                    a0 = mem64[pptr + Particle.py]
                                                    invoke fm.f64_sub
                                                    mem64[pptr + Particle.py] = r0

                                                    a0 = mem64[stack + frame.s_val]
                                                    a1 = mem64[stack + frame.d_z]
                                                    invoke fm.f64_mul
                                                    a1 = r0
                                                    a0 = mem64[pptr + Particle.pz]
                                                    invoke fm.f64_sub
                                                    mem64[pptr + Particle.pz] = r0
                                                end

                                                // Update p1 if unpinned: p1 += (w1 * lol) * d
                                                a0 = mem64[stack + frame.w_1]
                                                a1 = 0
                                                invoke fm.f64_cmp_gt
                                                if r0 ~= 0 then
                                                    a0 = mem64[stack + frame.w_1]
                                                    a1 = mem64[stack + frame.lol]
                                                    invoke fm.f64_mul
                                                    mem64[stack + frame.s_val] = r0

                                                    a0 := r0
                                                    a1 = mem64[stack + frame.d_x]
                                                    invoke fm.f64_mul
                                                    a1 = r0
                                                    a0 = mem64[idx_i + Particle.px]
                                                    invoke fm.f64_add
                                                    mem64[idx_i + Particle.px] = r0

                                                    a0 = mem64[stack + frame.s_val]
                                                    a1 = mem64[stack + frame.d_y]
                                                    invoke fm.f64_mul
                                                    a1 = r0
                                                    a0 = mem64[idx_i + Particle.py]
                                                    invoke fm.f64_add
                                                    mem64[idx_i + Particle.py] = r0

                                                    a0 = mem64[stack + frame.s_val]
                                                    a1 = mem64[stack + frame.d_z]
                                                    invoke fm.f64_mul
                                                    a1 = r0
                                                    a0 = mem64[idx_i + Particle.pz]
                                                    invoke fm.f64_add
                                                    mem64[idx_i + Particle.pz] = r0
                                                end
                                            end
                                        end
                                    end
                                end
                            end

                            t0 = mem64[stack + frame.idx_c]
                            t0 += 1
                            mem64[stack + frame.idx_c] = t0
                            t1 = mem64[stack + frame.con_n]
                        end

                        // ---- Pass 3: Floor & optional sphere collision ----
                        pptr = parts
                        idx_i = 0
                        while idx_i <u p_cnt do
                            a0 = mem64[pptr + Particle.inv_mass]
                            a1 = 0
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                // Floor collision: pz < floor_z -> pz = floor_z
                                a0 = mem64[pptr + Particle.pz]
                                a1 = mem64[prm + ClothParams.floor_z]
                                invoke fm.f64_cmp_lt
                                if r0 ~= 0 then
                                    t0 = mem64[prm + ClothParams.floor_z]
                                    mem64[pptr + Particle.pz] = t0
                                end

                                // Optional sphere collider
                                t0 = mem32[prm + ClothParams.use_sphere]
                                if t0 ~= 0 then
                                    a0 = mem64[pptr + Particle.px]
                                    a1 = mem64[prm + ClothParams.sph_cx]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.d_x] = r0
                                    t0 = r0
                                    a0 = t0
                                    a1 = t0
                                    invoke fm.f64_mul
                                    mem64[stack + frame.tmp_v] = r0

                                    a0 = mem64[pptr + Particle.py]
                                    a1 = mem64[prm + ClothParams.sph_cy]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.d_y] = r0
                                    t0 = r0
                                    a0 = t0
                                    a1 = t0
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.tmp_v]
                                    invoke fm.f64_add
                                    mem64[stack + frame.tmp_v] = r0

                                    a0 = mem64[pptr + Particle.pz]
                                    a1 = mem64[prm + ClothParams.sph_cz]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.d_z] = r0
                                    t0 = r0
                                    a0 = t0
                                    a1 = t0
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.tmp_v]
                                    invoke fm.f64_add
                                    a0 := r0
                                    invoke fm.f64_sqrt
                                    mem64[stack + frame.cur_len] = r0

                                    a0 := r0
                                    a1 = mem64[prm + ClothParams.sph_r]
                                    invoke fm.f64_cmp_lt
                                    if r0 ~= 0 then
                                        a0 = mem64[stack + frame.cur_len]
                                        movi @a1, SC_F64_EPS
                                        invoke fm.f64_cmp_gt
                                        if r0 ~= 0 then
                                            // scale = sph_r / dist
                                            a0 = mem64[prm + ClothParams.sph_r]
                                            a1 = mem64[stack + frame.cur_len]
                                            invoke fm.f64_div
                                            mem64[stack + frame.s_val] = r0

                                            a0 := r0
                                            a1 = mem64[stack + frame.d_x]
                                            invoke fm.f64_mul
                                            a1 = r0
                                            a0 = mem64[prm + ClothParams.sph_cx]
                                            invoke fm.f64_add
                                            mem64[pptr + Particle.px] = r0

                                            a0 = mem64[stack + frame.s_val]
                                            a1 = mem64[stack + frame.d_y]
                                            invoke fm.f64_mul
                                            a1 = r0
                                            a0 = mem64[prm + ClothParams.sph_cy]
                                            invoke fm.f64_add
                                            mem64[pptr + Particle.py] = r0

                                            a0 = mem64[stack + frame.s_val]
                                            a1 = mem64[stack + frame.d_z]
                                            invoke fm.f64_mul
                                            a1 = r0
                                            a0 = mem64[prm + ClothParams.sph_cz]
                                            invoke fm.f64_add
                                            mem64[pptr + Particle.pz] = r0
                                        else
                                            // Degenerate center: push to top of sphere
                                            t0 = mem64[prm + ClothParams.sph_cx]
                                            mem64[pptr + Particle.px] = t0
                                            t0 = mem64[prm + ClothParams.sph_cy]
                                            mem64[pptr + Particle.py] = t0
                                            a0 = mem64[prm + ClothParams.sph_cz]
                                            a1 = mem64[prm + ClothParams.sph_r]
                                            invoke fm.f64_add
                                            mem64[pptr + Particle.pz] = r0
                                        end
                                    end
                                end
                            end
                            pptr += Particle.SIZE
                            idx_i += 1
                        end

                        // ---- Pass 4: Velocity update vel = (pos - prev) / sub_dt ----
                        pptr = parts
                        idx_i = 0
                        while idx_i <u p_cnt do
                            a0 = mem64[pptr + Particle.inv_mass]
                            a1 = 0
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                a0 = mem64[pptr + Particle.px]
                                a1 = mem64[pptr + Particle.prev_x]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.sub_dt]
                                invoke fm.f64_div
                                mem64[pptr + Particle.vx] = r0

                                a0 = mem64[pptr + Particle.py]
                                a1 = mem64[pptr + Particle.prev_y]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.sub_dt]
                                invoke fm.f64_div
                                mem64[pptr + Particle.vy] = r0

                                a0 = mem64[pptr + Particle.pz]
                                a1 = mem64[pptr + Particle.prev_z]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.sub_dt]
                                invoke fm.f64_div
                                mem64[pptr + Particle.vz] = r0
                            end
                            pptr += Particle.SIZE
                            idx_i += 1
                        end

                        t0 = mem64[stack + frame.step_k]
                        t0 += 1
                        mem64[stack + frame.step_k] = t0
                        t1 = mem64[stack + frame.n_sub]
                    end
                end
            end
        end
        ret
    end

// ---- 3. hair_step_strand(arg0=*Particle strand_pts, arg1=pt_count, arg2=seg_len_f64, arg3=dt_f64, arg4=gz_f64) ----
// Follow-The-Leader (FTL) inextensible hair strand simulation pinned at root (inv_mass == 0.0).
align 4
hair_step_strand:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(gz_v: u64, dv_z: u64, pptr: u64, p_prev: u64, d_x: u64, d_y: u64, d_z: u64, s_val: u64, tmp_v: u64), align 16
            let pts @ abi.s0, pt_n @ abi.s1, segl @ abi.s2, dt_v @ abi.s3, idx_i @ abi.s4
            pts = a0
            pt_n = a1
            segl = a2
            dt_v = a3
            mem64[stack + frame.gz_v] = a4

            if pt_n >=u 2 then
                a0 = dt_v
                movi @a1, SC_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    // dv_z = dt * gz
                    a0 = dt_v
                    a1 = mem64[stack + frame.gz_v]
                    invoke fm.f64_mul
                    mem64[stack + frame.dv_z] = r0

                    // Pass 1: Integrate unpinned points under gravity + gentle damping
                    mem64[stack + frame.pptr] = pts
                    idx_i = 0
                    while idx_i <u pt_n do
                        t0 = mem64[stack + frame.pptr]
                        a0 = mem64[t0 + Particle.inv_mass]
                        a1 = 0
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            t0 = mem64[stack + frame.pptr]
                            a0 = mem64[t0 + Particle.px]
                            mem64[t0 + Particle.prev_x] = a0
                            a0 = mem64[t0 + Particle.py]
                            mem64[t0 + Particle.prev_y] = a0
                            a0 = mem64[t0 + Particle.pz]
                            mem64[t0 + Particle.prev_z] = a0

                            // vx *= damp; px += dt * vx
                            a0 = mem64[t0 + Particle.vx]
                            movi @a1, SC_HAIR_DAMP
                            invoke fm.f64_mul
                            t0 = mem64[stack + frame.pptr]
                            mem64[t0 + Particle.vx] = r0
                            a0 := r0
                            a1 = dt_v
                            invoke fm.f64_mul
                            a1 = r0
                            t0 = mem64[stack + frame.pptr]
                            a0 = mem64[t0 + Particle.px]
                            invoke fm.f64_add
                            t0 = mem64[stack + frame.pptr]
                            mem64[t0 + Particle.px] = r0

                            // vy *= damp; py += dt * vy
                            a0 = mem64[t0 + Particle.vy]
                            movi @a1, SC_HAIR_DAMP
                            invoke fm.f64_mul
                            t0 = mem64[stack + frame.pptr]
                            mem64[t0 + Particle.vy] = r0
                            a0 := r0
                            a1 = dt_v
                            invoke fm.f64_mul
                            a1 = r0
                            t0 = mem64[stack + frame.pptr]
                            a0 = mem64[t0 + Particle.py]
                            invoke fm.f64_add
                            t0 = mem64[stack + frame.pptr]
                            mem64[t0 + Particle.py] = r0

                            // vz = (vz + dv_z) * damp; pz += dt * vz
                            a0 = mem64[t0 + Particle.vz]
                            a1 = mem64[stack + frame.dv_z]
                            invoke fm.f64_add
                            a0 := r0
                            movi @a1, SC_HAIR_DAMP
                            invoke fm.f64_mul
                            t0 = mem64[stack + frame.pptr]
                            mem64[t0 + Particle.vz] = r0
                            a0 := r0
                            a1 = dt_v
                            invoke fm.f64_mul
                            a1 = r0
                            t0 = mem64[stack + frame.pptr]
                            a0 = mem64[t0 + Particle.pz]
                            invoke fm.f64_add
                            t0 = mem64[stack + frame.pptr]
                            mem64[t0 + Particle.pz] = r0
                        end

                        t0 = mem64[stack + frame.pptr]
                        t0 += Particle.SIZE
                        mem64[stack + frame.pptr] = t0
                        idx_i += 1
                    end

                    // Pass 2: Follow-The-Leader chain projection (i = 1 .. pt_n - 1)
                    mem64[stack + frame.p_prev] = pts
                    t0 = pts
                    t0 += Particle.SIZE
                    mem64[stack + frame.pptr] = t0
                    idx_i = 1
                    while idx_i <u pt_n do
                        t0 = mem64[stack + frame.pptr]
                        a0 = mem64[t0 + Particle.inv_mass]
                        a1 = 0
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            // d = curr - prev_pt
                            a0 = mem64[stack + frame.pptr]
                            a1 = mem64[stack + frame.p_prev]
                            a0 = mem64[a0 + Particle.px]
                            a1 = mem64[a1 + Particle.px]
                            invoke fm.f64_sub
                            mem64[stack + frame.d_x] = r0
                            t0 = r0
                            a0 = t0
                            a1 = t0
                            invoke fm.f64_mul
                            mem64[stack + frame.tmp_v] = r0

                            a0 = mem64[stack + frame.pptr]
                            a1 = mem64[stack + frame.p_prev]
                            a0 = mem64[a0 + Particle.py]
                            a1 = mem64[a1 + Particle.py]
                            invoke fm.f64_sub
                            mem64[stack + frame.d_y] = r0
                            t0 = r0
                            a0 = t0
                            a1 = t0
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[stack + frame.tmp_v]
                            invoke fm.f64_add
                            mem64[stack + frame.tmp_v] = r0

                            a0 = mem64[stack + frame.pptr]
                            a1 = mem64[stack + frame.p_prev]
                            a0 = mem64[a0 + Particle.pz]
                            a1 = mem64[a1 + Particle.pz]
                            invoke fm.f64_sub
                            mem64[stack + frame.d_z] = r0
                            t0 = r0
                            a0 = t0
                            a1 = t0
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[stack + frame.tmp_v]
                            invoke fm.f64_add
                            a0 := r0
                            invoke fm.f64_sqrt
                            mem64[stack + frame.tmp_v] = r0

                            a0 := r0
                            movi @a1, SC_F64_EPS
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                // scale = seg_len / len
                                a0 = segl
                                a1 = mem64[stack + frame.tmp_v]
                                invoke fm.f64_div
                                mem64[stack + frame.s_val] = r0

                                a0 := r0
                                a1 = mem64[stack + frame.d_x]
                                invoke fm.f64_mul
                                a1 = r0
                                t0 = mem64[stack + frame.p_prev]
                                a0 = mem64[t0 + Particle.px]
                                invoke fm.f64_add
                                t0 = mem64[stack + frame.pptr]
                                mem64[t0 + Particle.px] = r0

                                a0 = mem64[stack + frame.s_val]
                                a1 = mem64[stack + frame.d_y]
                                invoke fm.f64_mul
                                a1 = r0
                                t0 = mem64[stack + frame.p_prev]
                                a0 = mem64[t0 + Particle.py]
                                invoke fm.f64_add
                                t0 = mem64[stack + frame.pptr]
                                mem64[t0 + Particle.py] = r0

                                a0 = mem64[stack + frame.s_val]
                                a1 = mem64[stack + frame.d_z]
                                invoke fm.f64_mul
                                a1 = r0
                                t0 = mem64[stack + frame.p_prev]
                                a0 = mem64[t0 + Particle.pz]
                                invoke fm.f64_add
                                t0 = mem64[stack + frame.pptr]
                                mem64[t0 + Particle.pz] = r0
                            else
                                // Coincident fallback: hang straight down by seg_len
                                a0 = mem64[stack + frame.p_prev]
                                a1 = mem64[stack + frame.pptr]
                                t0 = mem64[a0 + Particle.px]
                                mem64[a1 + Particle.px] = t0
                                t0 = mem64[a0 + Particle.py]
                                mem64[a1 + Particle.py] = t0
                                a0 = mem64[a0 + Particle.pz]
                                a1 = segl
                                invoke fm.f64_sub
                                t0 = mem64[stack + frame.pptr]
                                mem64[t0 + Particle.pz] = r0
                            end
                        end

                        t0 = mem64[stack + frame.p_prev]
                        t0 += Particle.SIZE
                        mem64[stack + frame.p_prev] = t0
                        t0 = mem64[stack + frame.pptr]
                        t0 += Particle.SIZE
                        mem64[stack + frame.pptr] = t0
                        idx_i += 1
                    end

                    // Pass 3: Velocity update vel = (pos - prev) / dt
                    mem64[stack + frame.pptr] = pts
                    idx_i = 0
                    while idx_i <u pt_n do
                        t0 = mem64[stack + frame.pptr]
                        a0 = mem64[t0 + Particle.inv_mass]
                        a1 = 0
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            t0 = mem64[stack + frame.pptr]
                            a0 = mem64[t0 + Particle.px]
                            a1 = mem64[t0 + Particle.prev_x]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = dt_v
                            invoke fm.f64_div
                            t0 = mem64[stack + frame.pptr]
                            mem64[t0 + Particle.vx] = r0

                            a0 = mem64[t0 + Particle.py]
                            a1 = mem64[t0 + Particle.prev_y]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = dt_v
                            invoke fm.f64_div
                            t0 = mem64[stack + frame.pptr]
                            mem64[t0 + Particle.vy] = r0

                            a0 = mem64[t0 + Particle.pz]
                            a1 = mem64[t0 + Particle.prev_z]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = dt_v
                            invoke fm.f64_div
                            t0 = mem64[stack + frame.pptr]
                            mem64[t0 + Particle.vz] = r0
                        end

                        t0 = mem64[stack + frame.pptr]
                        t0 += Particle.SIZE
                        mem64[stack + frame.pptr] = t0
                        idx_i += 1
                    end
                end
            end
        end
        ret
    end

// ---- 4. dynpaint_stamp(arg0=*EditMesh, arg1=*u64 paint_f64, arg2=*Vec3f64 brush_pos, arg3=brush_r, arg4=strength) -> ret0=painted_count ----
align 4
dynpaint_stamp:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(br_r2: u64, str_v: u64, v_cnt: u64, d_sq: u64, off_8: u64), align 16
            let msh @ abi.s0, parr @ abi.s1, bpos @ abi.s2, idx_i @ abi.s3, cnt @ abi.s4
            msh = a0
            parr = a1
            bpos = a2
            mem64[stack + frame.str_v] = a4
            cnt = 0

            t0 = mem32[msh + abi0.EditMesh.vert_count]
            mem64[stack + frame.v_cnt] = t0
            if t0 >u 0 then
                // Validate brush_r > EPS and compute br_r2 = brush_r^2
                mem64[stack + frame.br_r2] = a3
                a0 = a3
                movi @a1, SC_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    t0 = mem64[stack + frame.br_r2]
                    a0 = t0
                    a1 = t0
                    invoke fm.f64_mul
                    mem64[stack + frame.br_r2] = r0

                    idx_i = 0
                    t1 = mem64[stack + frame.v_cnt]
                    while idx_i <u t1 do
                        t0 = idx_i
                        t0 <<= 3
                        mem64[stack + frame.off_8] = t0

                        // d_sq = ||v[i] - brush_pos||^2
                        a0 = mem64[msh + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[bpos + fm.Vec3f64.x]
                        invoke fm.f64_sub
                        t0 = r0
                        a0 = t0
                        a1 = t0
                        invoke fm.f64_mul
                        mem64[stack + frame.d_sq] = r0

                        t0 = mem64[stack + frame.off_8]
                        a0 = mem64[msh + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[bpos + fm.Vec3f64.y]
                        invoke fm.f64_sub
                        t0 = r0
                        a0 = t0
                        a1 = t0
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.d_sq]
                        invoke fm.f64_add
                        mem64[stack + frame.d_sq] = r0

                        t0 = mem64[stack + frame.off_8]
                        a0 = mem64[msh + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[bpos + fm.Vec3f64.z]
                        invoke fm.f64_sub
                        t0 = r0
                        a0 = t0
                        a1 = t0
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.d_sq]
                        invoke fm.f64_add
                        mem64[stack + frame.d_sq] = r0

                        // Inside brush sphere? d_sq < br_r2
                        a0 := r0
                        a1 = mem64[stack + frame.br_r2]
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            // Smooth quartic falloff: (1 - d_sq / br_r2)^2
                            a0 = mem64[stack + frame.d_sq]
                            a1 = mem64[stack + frame.br_r2]
                            invoke fm.f64_div
                            a1 = r0
                            movi @a0, SC_F64_ONE
                            invoke fm.f64_sub
                            t0 = r0
                            a0 = t0
                            a1 = t0
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.str_v]
                            invoke fm.f64_mul

                            // Clamp paint[i] + delta into [0.0, 1.0]
                            a1 = r0
                            t0 = mem64[stack + frame.off_8]
                            a0 = mem64[parr + t0]
                            invoke fm.f64_add
                            a0 := r0
                            movi @a1, SC_F64_ONE
                            invoke fm.f64_min
                            a0 := r0
                            a1 = 0
                            invoke fm.f64_max

                            t0 = mem64[stack + frame.off_8]
                            mem64[parr + t0] = r0
                            cnt += 1
                        end

                        idx_i += 1
                        t1 = mem64[stack + frame.v_cnt]
                    end
                end
            end

            r0 = cnt
        end
        ret
    end

// ---- 5. cloth_sync_to_mesh(arg0=*Particle parts, arg1=*EditMesh mesh) ----
align 4
cloth_sync_to_mesh:
    do
        let pptr @ abi.arg0, msh @ abi.arg1
        let vx_p @ abi.arg2, vy_p @ abi.arg3, vz_p @ abi.arg4, end_off @ abi.arg5
        let off @ abi.t0, val @ abi.t1

        end_off = mem32[msh + abi0.EditMesh.vert_count]
        end_off <<= 3
        vx_p = mem64[msh + abi0.EditMesh.verts_x]
        vy_p = mem64[msh + abi0.EditMesh.verts_y]
        vz_p = mem64[msh + abi0.EditMesh.verts_z]
        off = 0
        while off <u end_off do
            val = mem64[pptr + Particle.px]
            mem64[vx_p + off] = val
            val = mem64[pptr + Particle.py]
            mem64[vy_p + off] = val
            val = mem64[pptr + Particle.pz]
            mem64[vz_p + off] = val
            pptr += Particle.SIZE
            off += 8
        end
        ret
    end

end
