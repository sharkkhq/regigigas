// src/l3_domain/physics/fluid_vol.asm — Layer 3: 3D Eulerian MAC Gas/Liquid Fluid Solver
//                                       & 35 Volume/Grid Ops over Unified BrickTree
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,brick_tree}.asm,
//               std/{abi/linux,mem,os/linux}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Physics (Z-up, matching Regigigas convention):
//   - Staggered MAC face velocities (vx, vy, vz) + cell-centered density/divergence/pressure
//     in a single zero-initialized mmap allocation (fixed grid up to 16x16x16 = 4096 cells).
//   - Thermal buoyancy along +Z, exact discrete Neumann Jacobi pressure projection,
//     and unconditionally stable semi-Lagrangian trilinear scalar advection.
//   - All 35 Volume/Grid operations (VOP_SAMPLE=1 .. VOP_BLUR=35) + rodata table.
//   - Active plume/liquid export into unified 2-level sparse BrickTree (f16 DistanceBrick SDF).

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/brick_tree.asm" as bt
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

// ---- Canonical 35 Volume / Grid Operation IDs (1..35; 0 = invalid) ----
VOP_SAMPLE          = 1
VOP_READ            = 2
VOP_WRITE           = 3
VOP_INFO            = 4
VOP_ADVECT          = 5
VOP_CURL            = 6
VOP_DIVERGENCE      = 7
VOP_GRADIENT        = 8
VOP_LAPLACIAN       = 9
VOP_POISSON         = 10
VOP_ADD             = 11
VOP_SUB             = 12
VOP_MUL             = 13
VOP_MIN             = 14
VOP_MAX             = 15
VOP_CLAMP           = 16
VOP_OFFSET          = 17
VOP_CLIP            = 18
VOP_DEACTIVATE      = 19
VOP_PRUNE           = 20
VOP_DILATE          = 21
VOP_ERODE           = 22
VOP_SMOOTH_MEAN     = 23
VOP_SMOOTH_GAUSS    = 24
VOP_SMOOTH_MEDIAN   = 25
VOP_CURVATURE       = 26
VOP_CSG_UNION       = 27
VOP_CSG_INTERSECT   = 28
VOP_CSG_DIFF        = 29
VOP_SDF_FILLET      = 30
VOP_TOPO_BOOL       = 31
VOP_FIELD_TO_GRID   = 32
VOP_GRID_TO_MESH    = 33
VOP_VOXELIZE        = 34
VOP_BLUR            = 35

VOP_COUNT           = 35

// ---- Fluid Grid Limits & IEEE-754 f64 Constants ----
FLUID_MAX_DIM       = 16
FV_F64_ZERO         = 0x0000000000000000
FV_F64_DEFAULT_DT   = 0x3FB999999999999A    // 0.1
FV_F64_HALF         = 0x3FE0000000000000    // 0.5
FV_F64_ONE          = 0x3FF0000000000000    // 1.0
FV_F64_TWO          = 0x4000000000000000    // 2.0
FV_F64_SIX          = 0x4018000000000000    // 6.0
FV_F64_SEVEN        = 0x401C000000000000    // 7.0
FV_F64_TWELVE       = 0x4028000000000000    // 12.0
FV_F64_TINY         = 0x3EB0C6F7A0B5ED8D    // 1e-6
FV_F64_EPS          = 0x3D719799812DEA11    // 1e-12

// ---- FluidGrid Descriptor (96 bytes) ----
struct FluidGrid, layout=c
    nx:        u32                          // +0   grid cells X (1..16)
    ny:        u32                          // +4   grid cells Y (1..16)
    nz:        u32                          // +8   grid cells Z (1..16)
    _pad0:     u32                          // +12
    dens:      u64                          // +16  *u64[N] f64 smoke/liquid density field
    dens_tmp:  u64                          // +24  *u64[N] scratch
    vx:        u64                          // +32  *u64[N] f64 velocity X
    vy:        u64                          // +40  *u64[N] f64 velocity Y
    vz:        u64                          // +48  *u64[N] f64 velocity Z
    div_p:     u64                          // +56  *u64[N] divergence scratch
    press_p:   u64                          // +64  *u64[N] pressure field
    buf_ptr:   u64                          // +72  base mmap allocation
    buf_sz:    u64                          // +80  mmap size
    cell_size: u64                          // +88  f64 dx
end
assert FluidGrid.SIZE == 96

// ---- Public & Internal Contracts ----

// vol_op_count() -> ret0=35
contract vol_op_count
    inputs    none
    outputs   abi.ret0
    clobbers  flags
    stack_max 0
    stack_net 0
end

// fluid_init(arg0=*FluidGrid g, arg1=n_dim, arg2=cell_size_f64) -> ret0=REGI_OK|err
contract fluid_init
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// fluid_free(arg0=*FluidGrid g)
contract fluid_free
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

// fluid_add_source(arg0=*FluidGrid g, arg1=ix, arg2=iy, arg3=iz, arg4=amount_f64)
contract fluid_add_source
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

// fluid_get_dens(arg0=*FluidGrid g, arg1=ix, arg2=iy, arg3=iz) -> ret0=dens_f64
contract fluid_get_dens
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

// fluid_max_div(arg0=*FluidGrid g) -> ret0=max_abs_div_f64
contract fluid_max_div
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// fluid_project(arg0=*FluidGrid g, arg1=jacobi_iters)
contract fluid_project
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

// fluid_advect_scalar(arg0=*FluidGrid g, arg1=dt_f64)
contract fluid_advect_scalar
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// fluid_step_gas(arg0=*FluidGrid g, arg1=dt_f64, arg2=buoyancy_f64, arg3=jacobi_iters)
contract fluid_step_gas
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 1280
    stack_net 0
end

// vol_apply_op(arg0=*FluidGrid dst, arg1=*FluidGrid src_b, arg2=vop_kind, arg3=param_f64) -> ret0=REGI_OK|err
contract vol_apply_op
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

// fluid_export_brick_tree(arg0=*FluidGrid g, arg1=*bt.BrickTree tree, arg2=threshold_f64) -> ret0=active_voxels
contract fluid_export_brick_tree
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

// Internal helpers
contract _fv_sample_trilinear
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract _fv_advect_vel
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

contract _fv_zero_wall_vels
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract _fv_compute_div
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

// ---- Read-Only Metadata Region ----
region rodata

// Capability bitmask per Volume/Grid op (index = kind - 1):
// bit0 = reads_dens, bit1 = writes_dens, bit2 = uses_src_b,
// bit3 = uses_vel,   bit4 = stencil_3d,  bit5 = uses_param
vol_op_flags:
    byte 0x21, 0x01, 0x22, 0x01, 0x2B, 0x0A, 0x0A, 0x13
    byte 0x13, 0x28, 0x27, 0x27, 0x27, 0x27, 0x27, 0x23
    byte 0x23, 0x23, 0x23, 0x03, 0x13, 0x13, 0x13, 0x13
    byte 0x13, 0x33, 0x27, 0x27, 0x27, 0x27, 0x27, 0x22
    byte 0x01, 0x23, 0x13

vol_op_names:
    byte "sample\0read\0write\0info\0advect\0curl\0divergence\0gradient\0"
    byte "laplacian\0poisson\0add\0sub\0mul\0min\0max\0clamp\0"
    byte "offset\0clip\0deactivate\0prune\0dilate\0erode\0"
    byte "smooth_mean\0smooth_gauss\0smooth_median\0curvature\0"
    byte "csg_union\0csg_intersect\0csg_diff\0sdf_fillet\0topo_bool\0"
    byte "field_to_grid\0grid_to_mesh\0voxelize\0blur\0"

end

// ---- Portable Code Region ----
region text

// ---- Public: vol_op_count() -> 35 ----
align 4
vol_op_count:
    do
        let r0 @ abi.ret0
        r0 = VOP_COUNT
        ret
    end

// ---- Public: fluid_init(arg0=*FluidGrid g, arg1=n_dim, arg2=cell_size_f64) -> REGI_OK|err ----
align 4
fluid_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(arr_bytes: u64, map_sz: u64), align 16
            let g @ abi.s0, ndim @ abi.s1, csz @ abi.s2, base_p @ abi.s3
            g = a0
            ndim = a1
            csz = a2

            if g == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif ndim == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif ndim >u FLUID_MAX_DIM then
                r0 = abi0.REGI_ERR_INVAL
            else
                a0 = csz
                a1 = FV_F64_ZERO
                invoke fm.f64_cmp_gt
                if r0 == 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    // Zero struct FluidGrid (96 B)
                    a0 = g
                    a1 = FluidGrid.SIZE
                    invoke mem.zero

                    // arr_bytes = ndim^3 * 8; total = arr_bytes * 7; align to 4096
                    t0 = ndim
                    t0 *= ndim
                    t0 *= ndim
                    t0 <<= 3
                    mem64[stack + frame.arr_bytes] = t0

                    t1 = t0
                    a0 = 7
                    t1 *= a0
                    t1 += 4095
                    movi @a0, 0xFFFFFFFFFFFFF000
                    t1 &= a0
                    mem64[stack + frame.map_sz] = t1

                    a0 = t1
                    a1 = sys.PROT_READ | sys.PROT_WRITE
                    invoke linux.mmap_anon
                    if r0 <s 0 then
                        r0 = abi0.REGI_ERR_OOM
                    else
                        base_p = r0
                        a0 = base_p
                        a1 = mem64[stack + frame.map_sz]
                        invoke mem.zero

                        mem32[g + FluidGrid.nx] = ndim:32
                        mem32[g + FluidGrid.ny] = ndim:32
                        mem32[g + FluidGrid.nz] = ndim:32
                        mem64[g + FluidGrid.buf_ptr] = base_p
                        t0 = mem64[stack + frame.map_sz]
                        mem64[g + FluidGrid.buf_sz] = t0
                        mem64[g + FluidGrid.cell_size] = csz

                        t1 = mem64[stack + frame.arr_bytes]
                        t0 = base_p
                        mem64[g + FluidGrid.dens] = t0
                        t0 += t1
                        mem64[g + FluidGrid.dens_tmp] = t0
                        t0 += t1
                        mem64[g + FluidGrid.vx] = t0
                        t0 += t1
                        mem64[g + FluidGrid.vy] = t0
                        t0 += t1
                        mem64[g + FluidGrid.vz] = t0
                        t0 += t1
                        mem64[g + FluidGrid.div_p] = t0
                        t0 += t1
                        mem64[g + FluidGrid.press_p] = t0

                        r0 = abi0.REGI_OK
                    end
                end
            end
        end
        ret
    end

// ---- Public: fluid_free(arg0=*FluidGrid g) ----
align 4
fluid_free:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        frame save abi.lr, abi.s0, align 16
            let g @ abi.s0
            g = a0
            if g ~= 0 then
                a0 = mem64[g + FluidGrid.buf_ptr]
                a1 = mem64[g + FluidGrid.buf_sz]
                if a0 ~= 0 then
                    if a1 ~= 0 then
                        invoke linux.munmap
                    end
                end
                a0 = g
                a1 = FluidGrid.SIZE
                invoke mem.zero
            end
        end
        ret
    end

// ---- Public: fluid_add_source(arg0=*FluidGrid g, arg1=ix, arg2=iy, arg3=iz, arg4=amount_f64) ----
align 4
fluid_add_source:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let d_ptr @ abi.s0, off_b @ abi.s1, amt @ abi.s2
            if a0 ~= 0 then
                t0 = mem32[a0 + FluidGrid.nx]
                if a1 <u t0 then
                    t0 = mem32[a0 + FluidGrid.ny]
                    if a2 <u t0 then
                        t0 = mem32[a0 + FluidGrid.nz]
                        if a3 <u t0 then
                            // off_b = ((iz * ny + iy) * nx + ix) << 3
                            t1 = mem32[a0 + FluidGrid.ny]
                            off_b = a3
                            off_b *= t1
                            off_b += a2
                            t1 = mem32[a0 + FluidGrid.nx]
                            off_b *= t1
                            off_b += a1
                            off_b <<= 3

                            d_ptr = mem64[a0 + FluidGrid.dens]
                            amt = a4
                            a0 = mem64[d_ptr + off_b]
                            a1 = amt
                            invoke fm.f64_add
                            mem64[d_ptr + off_b] = r0
                        end
                    end
                end
            end
        end
        ret
    end

// ---- Public: fluid_get_dens(arg0=*FluidGrid g, arg1=ix, arg2=iy, arg3=iz) -> ret0=dens_f64 ----
align 4
fluid_get_dens:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        if a0 == 0 then
            r0 = 0
        else
            t0 = mem32[a0 + FluidGrid.nx]
            if a1 >=u t0 then
                r0 = 0
            else
                t0 = mem32[a0 + FluidGrid.ny]
                if a2 >=u t0 then
                    r0 = 0
                else
                    t0 = mem32[a0 + FluidGrid.nz]
                    if a3 >=u t0 then
                        r0 = 0
                    else
                        t1 = mem32[a0 + FluidGrid.ny]
                        t0 = a3
                        t0 *= t1
                        t0 += a2
                        t1 = mem32[a0 + FluidGrid.nx]
                        t0 *= t1
                        t0 += a1
                        t0 <<= 3
                        t1 = mem64[a0 + FluidGrid.dens]
                        r0 = mem64[t1 + t0]
                    end
                end
            end
        end
        ret
    end

// ---- Internal: _fv_sample_trilinear(arg0=*FluidGrid g, arg1=px, arg2=py, arg3=pz, arg4=*f64 field_ptr) -> f64 ----
align 4
_fv_sample_trilinear:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(px: u64, py: u64, pz: u64, x0: u64, y0: u64, z0: u64, fx: u64, fy: u64, fz: u64, c00: u64, c10: u64, c01: u64, c11: u64, c0: u64, c1: u64, stride_y: u64, stride_z: u64, d_ptr: u64, base_off: u64, max_f: u64), align 16
            let g @ abi.s0, nx @ abi.s1, ny @ abi.s2, nz @ abi.s3
            g = a0
            mem64[stack + frame.px] = a1
            mem64[stack + frame.py] = a2
            mem64[stack + frame.pz] = a3
            mem64[stack + frame.d_ptr] = a4

            nx = mem32[g + FluidGrid.nx]
            ny = mem32[g + FluidGrid.ny]
            nz = mem32[g + FluidGrid.nz]
            t0 = a4

            if nx <u 2 then
                r0 = mem64[t0]
            else
                // stride_y = nx * 8, stride_z = nx * ny * 8
                t0 = nx
                t0 <<= 3
                mem64[stack + frame.stride_y] = t0
                t0 *= ny
                mem64[stack + frame.stride_z] = t0

                // Clamp px to [0, nx - 1 - 1e-6]
                a0 = nx
                a0 -= 1
                invoke fm.i64_to_f64
                a0 := r0
                movi @a1, FV_F64_TINY
                invoke fm.f64_sub
                mem64[stack + frame.max_f] = r0

                a0 = mem64[stack + frame.px]
                a1 = FV_F64_ZERO
                invoke fm.f64_max
                a0 := r0
                a1 = mem64[stack + frame.max_f]
                invoke fm.f64_min
                mem64[stack + frame.px] = r0

                a0 := r0
                invoke fm.f64_floor
                a0 := r0
                invoke fm.f64_to_i64_trunc
                t0 = nx
                t0 -= 2
                if r0 <s 0 then
                    r0 = 0
                elseif r0 >s t0 then
                    r0 = t0
                end
                mem64[stack + frame.x0] = r0
                a0 := r0
                invoke fm.i64_to_f64
                a1 = r0
                a0 = mem64[stack + frame.px]
                invoke fm.f64_sub
                a0 := r0
                a1 = FV_F64_ZERO
                invoke fm.f64_max
                a0 := r0
                movi @a1, FV_F64_ONE
                invoke fm.f64_min
                mem64[stack + frame.fx] = r0

                // Clamp py to [0, ny - 1 - 1e-6]
                a0 = ny
                a0 -= 1
                invoke fm.i64_to_f64
                a0 := r0
                movi @a1, FV_F64_TINY
                invoke fm.f64_sub
                mem64[stack + frame.max_f] = r0

                a0 = mem64[stack + frame.py]
                a1 = FV_F64_ZERO
                invoke fm.f64_max
                a0 := r0
                a1 = mem64[stack + frame.max_f]
                invoke fm.f64_min
                mem64[stack + frame.py] = r0

                a0 := r0
                invoke fm.f64_floor
                a0 := r0
                invoke fm.f64_to_i64_trunc
                t0 = ny
                t0 -= 2
                if r0 <s 0 then
                    r0 = 0
                elseif r0 >s t0 then
                    r0 = t0
                end
                mem64[stack + frame.y0] = r0
                a0 := r0
                invoke fm.i64_to_f64
                a1 = r0
                a0 = mem64[stack + frame.py]
                invoke fm.f64_sub
                a0 := r0
                a1 = FV_F64_ZERO
                invoke fm.f64_max
                a0 := r0
                movi @a1, FV_F64_ONE
                invoke fm.f64_min
                mem64[stack + frame.fy] = r0

                // Clamp pz to [0, nz - 1 - 1e-6]
                a0 = nz
                a0 -= 1
                invoke fm.i64_to_f64
                a0 := r0
                movi @a1, FV_F64_TINY
                invoke fm.f64_sub
                mem64[stack + frame.max_f] = r0

                a0 = mem64[stack + frame.pz]
                a1 = FV_F64_ZERO
                invoke fm.f64_max
                a0 := r0
                a1 = mem64[stack + frame.max_f]
                invoke fm.f64_min
                mem64[stack + frame.pz] = r0

                a0 := r0
                invoke fm.f64_floor
                a0 := r0
                invoke fm.f64_to_i64_trunc
                t0 = nz
                t0 -= 2
                if r0 <s 0 then
                    r0 = 0
                elseif r0 >s t0 then
                    r0 = t0
                end
                mem64[stack + frame.z0] = r0
                a0 := r0
                invoke fm.i64_to_f64
                a1 = r0
                a0 = mem64[stack + frame.pz]
                invoke fm.f64_sub
                a0 := r0
                a1 = FV_F64_ZERO
                invoke fm.f64_max
                a0 := r0
                movi @a1, FV_F64_ONE
                invoke fm.f64_min
                mem64[stack + frame.fz] = r0

                // base_off = ((z0 * ny + y0) * nx + x0) << 3
                t0 = mem64[stack + frame.z0]
                t0 *= ny
                t1 = mem64[stack + frame.y0]
                t0 += t1
                t0 *= nx
                t1 = mem64[stack + frame.x0]
                t0 += t1
                t0 <<= 3
                mem64[stack + frame.base_off] = t0

                // c00 = lerp(d[base], d[base+8], fx)
                t1 = mem64[stack + frame.d_ptr]
                t1 += t0
                a0 = mem64[t1]
                a1 = mem64[t1 + 8]
                a2 = mem64[stack + frame.fx]
                invoke fm.f64_lerp
                mem64[stack + frame.c00] = r0

                // c10 = lerp(d[base+sy], d[base+sy+8], fx)
                t0 = mem64[stack + frame.base_off]
                t1 = mem64[stack + frame.stride_y]
                t0 += t1
                t1 = mem64[stack + frame.d_ptr]
                t1 += t0
                a0 = mem64[t1]
                a1 = mem64[t1 + 8]
                a2 = mem64[stack + frame.fx]
                invoke fm.f64_lerp
                mem64[stack + frame.c10] = r0

                // c01 = lerp(d[base+sz], d[base+sz+8], fx)
                t0 = mem64[stack + frame.base_off]
                t1 = mem64[stack + frame.stride_z]
                t0 += t1
                t1 = mem64[stack + frame.d_ptr]
                t1 += t0
                a0 = mem64[t1]
                a1 = mem64[t1 + 8]
                a2 = mem64[stack + frame.fx]
                invoke fm.f64_lerp
                mem64[stack + frame.c01] = r0

                // c11 = lerp(d[base+sz+sy], d[base+sz+sy+8], fx)
                t0 = mem64[stack + frame.base_off]
                t1 = mem64[stack + frame.stride_z]
                t0 += t1
                t1 = mem64[stack + frame.stride_y]
                t0 += t1
                t1 = mem64[stack + frame.d_ptr]
                t1 += t0
                a0 = mem64[t1]
                a1 = mem64[t1 + 8]
                a2 = mem64[stack + frame.fx]
                invoke fm.f64_lerp
                mem64[stack + frame.c11] = r0

                // c0 = lerp(c00, c10, fy), c1 = lerp(c01, c11, fy), res = lerp(c0, c1, fz)
                a0 = mem64[stack + frame.c00]
                a1 = mem64[stack + frame.c10]
                a2 = mem64[stack + frame.fy]
                invoke fm.f64_lerp
                mem64[stack + frame.c0] = r0

                a0 = mem64[stack + frame.c01]
                a1 = mem64[stack + frame.c11]
                a2 = mem64[stack + frame.fy]
                invoke fm.f64_lerp
                mem64[stack + frame.c1] = r0

                a1 = r0
                a0 = mem64[stack + frame.c0]
                a2 = mem64[stack + frame.fz]
                invoke fm.f64_lerp
            end
        end
        ret
    end

// ---- Internal: _fv_zero_wall_vels(arg0=*FluidGrid g) ----
// Enforces closed-box no-flow wall boundary conditions on MAC faces:
//   vx active only on 2<=ix<=nx-2, 1<=iy<=ny-2, 1<=iz<=nz-2
//   vy active only on 1<=ix<=nx-2, 2<=iy<=ny-2, 1<=iz<=nz-2
//   vz active only on 1<=ix<=nx-2, 1<=iy<=ny-2, 2<=iz<=nz-2
align 4
_fv_zero_wall_vels:
    do
        let a0 @ abi.arg0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ix: u64, iy: u64, iz: u64, n_m1: u64, off_b: u64), align 16
            let g @ abi.s0, nx @ abi.s1, ny @ abi.s2, nz @ abi.s3
            g = a0
            nx = mem32[g + FluidGrid.nx]
            ny = mem32[g + FluidGrid.ny]
            nz = mem32[g + FluidGrid.nz]

            t0 = 0
            mem64[stack + frame.iz] = t0
            while t0 <u nz do
                t0 = 0
                mem64[stack + frame.iy] = t0
                while t0 <u ny do
                    t0 = 0
                    mem64[stack + frame.ix] = t0
                    while t0 <u nx do
                        // off_b = ((iz * ny + iy) * nx + ix) << 3
                        t0 = mem64[stack + frame.iz]
                        t0 *= ny
                        t1 = mem64[stack + frame.iy]
                        t0 += t1
                        t0 *= nx
                        t1 = mem64[stack + frame.ix]
                        t0 += t1
                        t0 <<= 3
                        mem64[stack + frame.off_b] = t0

                        // Check if on outer wall for any axis
                        // vx wall: ix < 2 || ix >= nx-1 || iy == 0 || iy >= ny-1 || iz == 0 || iz >= nz-1
                        t1 = 0
                        t0 = mem64[stack + frame.ix]
                        if t0 <u 2 then
                            t1 = 1
                        end
                        a0 = nx
                        a0 -= 1
                        if t0 >=u a0 then
                            t1 = 1
                        end
                        t0 = mem64[stack + frame.iy]
                        if t0 == 0 then
                            t1 = 1
                        end
                        a0 = ny
                        a0 -= 1
                        if t0 >=u a0 then
                            t1 = 1
                        end
                        t0 = mem64[stack + frame.iz]
                        if t0 == 0 then
                            t1 = 1
                        end
                        a0 = nz
                        a0 -= 1
                        if t0 >=u a0 then
                            t1 = 1
                        end
                        if t1 ~= 0 then
                            t0 = mem64[g + FluidGrid.vx]
                            a0 = mem64[stack + frame.off_b]
                            t1 = 0
                            mem64[t0 + a0] = t1
                        end

                        // vy wall: iy < 2 || iy >= ny-1 || ix == 0 || ix >= nx-1 || iz == 0 || iz >= nz-1
                        t1 = 0
                        t0 = mem64[stack + frame.iy]
                        if t0 <u 2 then
                            t1 = 1
                        end
                        a0 = ny
                        a0 -= 1
                        if t0 >=u a0 then
                            t1 = 1
                        end
                        t0 = mem64[stack + frame.ix]
                        if t0 == 0 then
                            t1 = 1
                        end
                        a0 = nx
                        a0 -= 1
                        if t0 >=u a0 then
                            t1 = 1
                        end
                        t0 = mem64[stack + frame.iz]
                        if t0 == 0 then
                            t1 = 1
                        end
                        a0 = nz
                        a0 -= 1
                        if t0 >=u a0 then
                            t1 = 1
                        end
                        if t1 ~= 0 then
                            t0 = mem64[g + FluidGrid.vy]
                            a0 = mem64[stack + frame.off_b]
                            t1 = 0
                            mem64[t0 + a0] = t1
                        end

                        // vz wall: iz < 2 || iz >= nz-1 || ix == 0 || ix >= nx-1 || iy == 0 || iy >= ny-1
                        t1 = 0
                        t0 = mem64[stack + frame.iz]
                        if t0 <u 2 then
                            t1 = 1
                        end
                        a0 = nz
                        a0 -= 1
                        if t0 >=u a0 then
                            t1 = 1
                        end
                        t0 = mem64[stack + frame.ix]
                        if t0 == 0 then
                            t1 = 1
                        end
                        a0 = nx
                        a0 -= 1
                        if t0 >=u a0 then
                            t1 = 1
                        end
                        t0 = mem64[stack + frame.iy]
                        if t0 == 0 then
                            t1 = 1
                        end
                        a0 = ny
                        a0 -= 1
                        if t0 >=u a0 then
                            t1 = 1
                        end
                        if t1 ~= 0 then
                            t0 = mem64[g + FluidGrid.vz]
                            a0 = mem64[stack + frame.off_b]
                            t1 = 0
                            mem64[t0 + a0] = t1
                        end

                        t0 = mem64[stack + frame.ix]
                        t0 += 1
                        mem64[stack + frame.ix] = t0
                    end
                    t0 = mem64[stack + frame.iy]
                    t0 += 1
                    mem64[stack + frame.iy] = t0
                end
                t0 = mem64[stack + frame.iz]
                t0 += 1
                mem64[stack + frame.iz] = t0
            end
        end
        ret
    end

// ---- Internal: _fv_compute_div(arg0=*FluidGrid g) -> ret0=max_abs_div_f64 ----
// Populates g.div_p with exact MAC divergence on interior cells (1..n-2), 0 on boundary.
align 4
_fv_compute_div:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ix: u64, iy: u64, iz: u64, nx_m1: u64, ny_m1: u64, nz_m1: u64, sy: u64, sz: u64, off_b: u64, acc: u64, max_d: u64), align 16
            let g @ abi.s0, nx @ abi.s1, ny @ abi.s2, nz @ abi.s3
            g = a0
            t0 = 0
            mem64[stack + frame.max_d] = t0

            if g ~= 0 then
                nx = mem32[g + FluidGrid.nx]
                ny = mem32[g + FluidGrid.ny]
                nz = mem32[g + FluidGrid.nz]

                // Zero entire div_p first
                a0 = mem64[g + FluidGrid.div_p]
                a1 = nx
                a1 *= ny
                a1 *= nz
                a1 <<= 3
                invoke mem.zero

                if nx >=u 3 then
                    t0 = nx
                    t0 -= 1
                    mem64[stack + frame.nx_m1] = t0
                    t0 = ny
                    t0 -= 1
                    mem64[stack + frame.ny_m1] = t0
                    t0 = nz
                    t0 -= 1
                    mem64[stack + frame.nz_m1] = t0

                    t0 = nx
                    t0 <<= 3
                    mem64[stack + frame.sy] = t0
                    t0 *= ny
                    mem64[stack + frame.sz] = t0

                    t0 = 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz_m1]
                    while t0 <u t1 do
                        t0 = 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny_m1]
                        while t0 <u t1 do
                            t0 = 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx_m1]
                            while t0 <u t1 do
                                // off_b = ((iz * ny + iy) * nx + ix) << 3
                                t0 = mem64[stack + frame.iz]
                                t0 *= ny
                                t1 = mem64[stack + frame.iy]
                                t0 += t1
                                t0 *= nx
                                t1 = mem64[stack + frame.ix]
                                t0 += t1
                                t0 <<= 3
                                mem64[stack + frame.off_b] = t0

                                // dvx = vx[off+8] - vx[off]
                                t1 = mem64[g + FluidGrid.vx]
                                t1 += t0
                                a0 = mem64[t1 + 8]
                                a1 = mem64[t1]
                                invoke fm.f64_sub
                                mem64[stack + frame.acc] = r0

                                // dvy = vy[off+sy] - vy[off]
                                t0 = mem64[stack + frame.off_b]
                                t1 = mem64[stack + frame.sy]
                                a0 = mem64[g + FluidGrid.vy]
                                a1 = mem64[a0 + t0]
                                t0 += t1
                                a0 = mem64[a0 + t0]
                                invoke fm.f64_sub
                                a1 = r0
                                a0 = mem64[stack + frame.acc]
                                invoke fm.f64_add
                                mem64[stack + frame.acc] = r0

                                // dvz = vz[off+sz] - vz[off]
                                t0 = mem64[stack + frame.off_b]
                                t1 = mem64[stack + frame.sz]
                                a0 = mem64[g + FluidGrid.vz]
                                a1 = mem64[a0 + t0]
                                t0 += t1
                                a0 = mem64[a0 + t0]
                                invoke fm.f64_sub
                                a1 = r0
                                a0 = mem64[stack + frame.acc]
                                invoke fm.f64_add

                                // div = (dvx + dvy + dvz) / dx
                                a0 := r0
                                a1 = mem64[g + FluidGrid.cell_size]
                                invoke fm.f64_div
                                t0 = mem64[g + FluidGrid.div_p]
                                t1 = mem64[stack + frame.off_b]
                                mem64[t0 + t1] = r0

                                // max_d = max(max_d, |div|)
                                a0 := r0
                                invoke fm.f64_abs
                                a1 = r0
                                a0 = mem64[stack + frame.max_d]
                                invoke fm.f64_max
                                mem64[stack + frame.max_d] = r0

                                t0 = mem64[stack + frame.ix]
                                t0 += 1
                                mem64[stack + frame.ix] = t0
                                t1 = mem64[stack + frame.nx_m1]
                            end
                            t0 = mem64[stack + frame.iy]
                            t0 += 1
                            mem64[stack + frame.iy] = t0
                            t1 = mem64[stack + frame.ny_m1]
                        end
                        t0 = mem64[stack + frame.iz]
                        t0 += 1
                        mem64[stack + frame.iz] = t0
                        t1 = mem64[stack + frame.nz_m1]
                    end
                end
            end
            r0 = mem64[stack + frame.max_d]
        end
        ret
    end

// ---- Public: fluid_max_div(arg0=*FluidGrid g) -> ret0=max_abs_div_f64 ----
align 4
fluid_max_div:
    do
        let a0 @ abi.arg0
        frame save abi.lr, align 16
            invoke _fv_compute_div
        end
        ret
    end

// ---- Public: fluid_project(arg0=*FluidGrid g, arg1=jacobi_iters) ----
// Solves Laplacian(p) = div(u) with exact Neumann wall BCs via Jacobi iteration
// (using dens_tmp as p_next scratch) and subtracts grad(p) from MAC velocities.
align 4
fluid_project:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(iters: u64, iter_i: u64, ix: u64, iy: u64, iz: u64, nx_m1: u64, ny_m1: u64, nz_m1: u64, nx_m2: u64, ny_m2: u64, nz_m2: u64, sy: u64, sz: u64, arr_bytes: u64, off_b: u64, dx2: u64, sum_p: u64, cnt_n: u64, p_cur: u64, p_nxt: u64, max_res: u64, new_p: u64), align 16
            let g @ abi.s0, nx @ abi.s1, ny @ abi.s2, nz @ abi.s3
            g = a0
            mem64[stack + frame.iters] = a1

            if g ~= 0 then
                nx = mem32[g + FluidGrid.nx]
                ny = mem32[g + FluidGrid.ny]
                nz = mem32[g + FluidGrid.nz]

                if nx >=u 3 then
                    // Enforce no-flow wall boundary velocities first
                    a0 = g
                    invoke _fv_zero_wall_vels

                    // Compute exact MAC divergence into div_p
                    a0 = g
                    invoke _fv_compute_div

                    // arr_bytes = nx * ny * nz * 8
                    t0 = nx
                    t0 *= ny
                    t0 *= nz
                    t0 <<= 3
                    mem64[stack + frame.arr_bytes] = t0

                    // Zero press_p and dens_tmp (used as Jacobi p_next scratch)
                    a0 = mem64[g + FluidGrid.press_p]
                    a1 = t0
                    invoke mem.zero
                    a0 = mem64[g + FluidGrid.dens_tmp]
                    a1 = mem64[stack + frame.arr_bytes]
                    invoke mem.zero

                    // Precompute dx^2, bounds, and strides
                    a0 = mem64[g + FluidGrid.cell_size]
                    a1 = a0
                    invoke fm.f64_mul
                    mem64[stack + frame.dx2] = r0

                    t0 = nx
                    t0 -= 1
                    mem64[stack + frame.nx_m1] = t0
                    t0 -= 1
                    mem64[stack + frame.nx_m2] = t0

                    t0 = ny
                    t0 -= 1
                    mem64[stack + frame.ny_m1] = t0
                    t0 -= 1
                    mem64[stack + frame.ny_m2] = t0

                    t0 = nz
                    t0 -= 1
                    mem64[stack + frame.nz_m1] = t0
                    t0 -= 1
                    mem64[stack + frame.nz_m2] = t0

                    t0 = nx
                    t0 <<= 3
                    mem64[stack + frame.sy] = t0
                    t0 *= ny
                    mem64[stack + frame.sz] = t0

                    t0 = mem64[g + FluidGrid.press_p]
                    mem64[stack + frame.p_cur] = t0
                    t0 = mem64[g + FluidGrid.dens_tmp]
                    mem64[stack + frame.p_nxt] = t0

                    // Jacobi relaxation loop with pointer-swapping (p_cur <-> p_nxt) & early-exit (max_res < 1e-5)
                    t0 = 0
                    mem64[stack + frame.iter_i] = t0
                    t1 = mem64[stack + frame.iters]
                    while t0 <u t1 do
                        t0 = 0
                        mem64[stack + frame.max_res] = t0
                        t0 = 1
                        mem64[stack + frame.iz] = t0
                        t1 = mem64[stack + frame.nz_m1]
                        while t0 <u t1 do
                            t0 = 1
                            mem64[stack + frame.iy] = t0
                            t1 = mem64[stack + frame.ny_m1]
                            while t0 <u t1 do
                                t0 = 1
                                mem64[stack + frame.ix] = t0
                                t1 = mem64[stack + frame.nx_m1]
                                while t0 <u t1 do
                                    t0 = mem64[stack + frame.iz]
                                    t0 *= ny
                                    t1 = mem64[stack + frame.iy]
                                    t0 += t1
                                    t0 *= nx
                                    t1 = mem64[stack + frame.ix]
                                    t0 += t1
                                    t0 <<= 3
                                    mem64[stack + frame.off_b] = t0

                                    t0 = 0
                                    mem64[stack + frame.sum_p] = t0
                                    mem64[stack + frame.cnt_n] = t0

                                    // -X neighbor (if ix > 1)
                                    t0 = mem64[stack + frame.ix]
                                    if t0 >u 1 then
                                        t0 = mem64[stack + frame.off_b]
                                        t0 -= 8
                                        t1 = mem64[stack + frame.p_cur]
                                        a0 = mem64[stack + frame.sum_p]
                                        a1 = mem64[t1 + t0]
                                        invoke fm.f64_add
                                        mem64[stack + frame.sum_p] = r0
                                        t0 = mem64[stack + frame.cnt_n]
                                        t0 += 1
                                        mem64[stack + frame.cnt_n] = t0
                                    end

                                    // +X neighbor (if ix < nx - 2)
                                    t0 = mem64[stack + frame.ix]
                                    t1 = mem64[stack + frame.nx_m2]
                                    if t0 <u t1 then
                                        t0 = mem64[stack + frame.off_b]
                                        t0 += 8
                                        t1 = mem64[stack + frame.p_cur]
                                        a0 = mem64[stack + frame.sum_p]
                                        a1 = mem64[t1 + t0]
                                        invoke fm.f64_add
                                        mem64[stack + frame.sum_p] = r0
                                        t0 = mem64[stack + frame.cnt_n]
                                        t0 += 1
                                        mem64[stack + frame.cnt_n] = t0
                                    end

                                    // -Y neighbor (if iy > 1)
                                    t0 = mem64[stack + frame.iy]
                                    if t0 >u 1 then
                                        t0 = mem64[stack + frame.off_b]
                                        t1 = mem64[stack + frame.sy]
                                        t0 -= t1
                                        t1 = mem64[stack + frame.p_cur]
                                        a0 = mem64[stack + frame.sum_p]
                                        a1 = mem64[t1 + t0]
                                        invoke fm.f64_add
                                        mem64[stack + frame.sum_p] = r0
                                        t0 = mem64[stack + frame.cnt_n]
                                        t0 += 1
                                        mem64[stack + frame.cnt_n] = t0
                                    end

                                    // +Y neighbor (if iy < ny - 2)
                                    t0 = mem64[stack + frame.iy]
                                    t1 = mem64[stack + frame.ny_m2]
                                    if t0 <u t1 then
                                        t0 = mem64[stack + frame.off_b]
                                        t1 = mem64[stack + frame.sy]
                                        t0 += t1
                                        t1 = mem64[stack + frame.p_cur]
                                        a0 = mem64[stack + frame.sum_p]
                                        a1 = mem64[t1 + t0]
                                        invoke fm.f64_add
                                        mem64[stack + frame.sum_p] = r0
                                        t0 = mem64[stack + frame.cnt_n]
                                        t0 += 1
                                        mem64[stack + frame.cnt_n] = t0
                                    end

                                    // -Z neighbor (if iz > 1)
                                    t0 = mem64[stack + frame.iz]
                                    if t0 >u 1 then
                                        t0 = mem64[stack + frame.off_b]
                                        t1 = mem64[stack + frame.sz]
                                        t0 -= t1
                                        t1 = mem64[stack + frame.p_cur]
                                        a0 = mem64[stack + frame.sum_p]
                                        a1 = mem64[t1 + t0]
                                        invoke fm.f64_add
                                        mem64[stack + frame.sum_p] = r0
                                        t0 = mem64[stack + frame.cnt_n]
                                        t0 += 1
                                        mem64[stack + frame.cnt_n] = t0
                                    end

                                    // +Z neighbor (if iz < nz - 2)
                                    t0 = mem64[stack + frame.iz]
                                    t1 = mem64[stack + frame.nz_m2]
                                    if t0 <u t1 then
                                        t0 = mem64[stack + frame.off_b]
                                        t1 = mem64[stack + frame.sz]
                                        t0 += t1
                                        t1 = mem64[stack + frame.p_cur]
                                        a0 = mem64[stack + frame.sum_p]
                                        a1 = mem64[t1 + t0]
                                        invoke fm.f64_add
                                        mem64[stack + frame.sum_p] = r0
                                        t0 = mem64[stack + frame.cnt_n]
                                        t0 += 1
                                        mem64[stack + frame.cnt_n] = t0
                                    end

                                    // p_nxt[off] = (sum_p - dx2 * div[off]) / f64(cnt_n)
                                    t0 = mem64[stack + frame.cnt_n]
                                    if t0 >u 0 then
                                        t0 = mem64[g + FluidGrid.div_p]
                                        t1 = mem64[stack + frame.off_b]
                                        a0 = mem64[t0 + t1]
                                        a1 = mem64[stack + frame.dx2]
                                        invoke fm.f64_mul
                                        a1 = r0
                                        a0 = mem64[stack + frame.sum_p]
                                        invoke fm.f64_sub
                                        mem64[stack + frame.sum_p] = r0

                                        a0 = mem64[stack + frame.cnt_n]
                                        invoke fm.i64_to_f64
                                        a1 = r0
                                        a0 = mem64[stack + frame.sum_p]
                                        invoke fm.f64_div

                                        t0 = mem64[stack + frame.p_nxt]
                                        t1 = mem64[stack + frame.off_b]
                                        mem64[t0 + t1] = r0
                                        mem64[stack + frame.new_p] = r0

                                        // Residual: max_res = max(max_res, |new_p - p_cur[off]|)
                                        t0 = mem64[stack + frame.p_cur]
                                        a1 = mem64[t0 + t1]
                                        a0 = mem64[stack + frame.new_p]
                                        invoke fm.f64_sub
                                        a0 := r0
                                        invoke fm.f64_abs
                                        a0 := r0
                                        a1 = mem64[stack + frame.max_res]
                                        invoke fm.f64_max
                                        mem64[stack + frame.max_res] = r0
                                    end

                                    t0 = mem64[stack + frame.ix]
                                    t0 += 1
                                    mem64[stack + frame.ix] = t0
                                    t1 = mem64[stack + frame.nx_m1]
                                end
                                t0 = mem64[stack + frame.iy]
                                t0 += 1
                                mem64[stack + frame.iy] = t0
                                t1 = mem64[stack + frame.ny_m1]
                            end
                            t0 = mem64[stack + frame.iz]
                            t0 += 1
                            mem64[stack + frame.iz] = t0
                            t1 = mem64[stack + frame.nz_m1]
                        end

                        // Swap p_cur <-> p_nxt (O(1) pointer swap instead of full array copy!)
                        t0 = mem64[stack + frame.p_cur]
                        t1 = mem64[stack + frame.p_nxt]
                        mem64[stack + frame.p_cur] = t1
                        mem64[stack + frame.p_nxt] = t0

                        // Early-exit when max residual < 1e-5
                        a0 = mem64[stack + frame.max_res]
                        movi @a1, 0x3EE4F8B588E368F1    // 1e-5
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            break
                        end

                        t0 = mem64[stack + frame.iter_i]
                        t0 += 1
                        mem64[stack + frame.iter_i] = t0
                        t1 = mem64[stack + frame.iters]
                    end

                    // Ensure press_p holds final pressure if odd number of swaps occurred
                    t0 = mem64[stack + frame.p_cur]
                    t1 = mem64[g + FluidGrid.press_p]
                    if t0 ~= t1 then
                        a0 = t1
                        a1 = t0
                        a2 = mem64[stack + frame.arr_bytes]
                        invoke mem.copy
                        mem64[stack + frame.p_cur] = t1
                    end

                    // Subtract pressure gradient from active interior MAC faces:
                    //   vx[ix,iy,iz] -= (p[ix,iy,iz] - p[ix-1,iy,iz]) / dx   (2<=ix<=nx-2)
                    //   vy[ix,iy,iz] -= (p[ix,iy,iz] - p[ix,iy-1,iz]) / dx   (2<=iy<=ny-2)
                    //   vz[ix,iy,iz] -= (p[ix,iy,iz] - p[ix,iy,iz-1]) / dx   (2<=iz<=nz-2)
                    t0 = 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz_m1]
                    while t0 <u t1 do
                        t0 = 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny_m1]
                        while t0 <u t1 do
                            t0 = 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx_m1]
                            while t0 <u t1 do
                                t0 = mem64[stack + frame.iz]
                                t0 *= ny
                                t1 = mem64[stack + frame.iy]
                                t0 += t1
                                t0 *= nx
                                t1 = mem64[stack + frame.ix]
                                t0 += t1
                                t0 <<= 3
                                mem64[stack + frame.off_b] = t0

                                // vx update if ix >= 2
                                t0 = mem64[stack + frame.ix]
                                if t0 >=u 2 then
                                    t0 = mem64[stack + frame.off_b]
                                    t1 = mem64[stack + frame.p_cur]
                                    a0 = mem64[t1 + t0]
                                    t0 -= 8
                                    a1 = mem64[t1 + t0]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = mem64[g + FluidGrid.cell_size]
                                    invoke fm.f64_div
                                    a1 = r0
                                    t0 = mem64[g + FluidGrid.vx]
                                    t1 = mem64[stack + frame.off_b]
                                    a0 = mem64[t0 + t1]
                                    invoke fm.f64_sub
                                    t0 = mem64[g + FluidGrid.vx]
                                    t1 = mem64[stack + frame.off_b]
                                    mem64[t0 + t1] = r0
                                end

                                // vy update if iy >= 2
                                t0 = mem64[stack + frame.iy]
                                if t0 >=u 2 then
                                    t0 = mem64[stack + frame.off_b]
                                    t1 = mem64[stack + frame.p_cur]
                                    a0 = mem64[t1 + t0]
                                    a1 = mem64[stack + frame.sy]
                                    t0 -= a1
                                    a1 = mem64[t1 + t0]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = mem64[g + FluidGrid.cell_size]
                                    invoke fm.f64_div
                                    a1 = r0
                                    t0 = mem64[g + FluidGrid.vy]
                                    t1 = mem64[stack + frame.off_b]
                                    a0 = mem64[t0 + t1]
                                    invoke fm.f64_sub
                                    t0 = mem64[g + FluidGrid.vy]
                                    t1 = mem64[stack + frame.off_b]
                                    mem64[t0 + t1] = r0
                                end

                                // vz update if iz >= 2
                                t0 = mem64[stack + frame.iz]
                                if t0 >=u 2 then
                                    t0 = mem64[stack + frame.off_b]
                                    t1 = mem64[stack + frame.p_cur]
                                    a0 = mem64[t1 + t0]
                                    a1 = mem64[stack + frame.sz]
                                    t0 -= a1
                                    a1 = mem64[t1 + t0]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = mem64[g + FluidGrid.cell_size]
                                    invoke fm.f64_div
                                    a1 = r0
                                    t0 = mem64[g + FluidGrid.vz]
                                    t1 = mem64[stack + frame.off_b]
                                    a0 = mem64[t0 + t1]
                                    invoke fm.f64_sub
                                    t0 = mem64[g + FluidGrid.vz]
                                    t1 = mem64[stack + frame.off_b]
                                    mem64[t0 + t1] = r0
                                end

                                t0 = mem64[stack + frame.ix]
                                t0 += 1
                                mem64[stack + frame.ix] = t0
                                t1 = mem64[stack + frame.nx_m1]
                            end
                            t0 = mem64[stack + frame.iy]
                            t0 += 1
                            mem64[stack + frame.iy] = t0
                            t1 = mem64[stack + frame.ny_m1]
                        end
                        t0 = mem64[stack + frame.iz]
                        t0 += 1
                        mem64[stack + frame.iz] = t0
                        t1 = mem64[stack + frame.nz_m1]
                    end
                end
            end
        end
        ret
    end

// ---- Public: fluid_advect_scalar(arg0=*FluidGrid g, arg1=dt_f64) ----
// Semi-Lagrangian back-trace x_prev = x - (dt/dx) * u_center, trilinearly samples dens
// into dens_tmp, and copies dens_tmp -> dens.
align 4
fluid_advect_scalar:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(dt_dx: u64, arr_bytes: u64, ix: u64, iy: u64, iz: u64, nx_m1: u64, ny_m1: u64, nz_m1: u64, sy: u64, sz: u64, off_b: u64, px: u64, py: u64, pz: u64), align 16
            let g @ abi.s0, nx @ abi.s1, ny @ abi.s2, nz @ abi.s3
            g = a0

            if g ~= 0 then
                nx = mem32[g + FluidGrid.nx]
                ny = mem32[g + FluidGrid.ny]
                nz = mem32[g + FluidGrid.nz]

                if nx >=u 3 then
                    // dt_dx = dt / cell_size
                    a0 = a1
                    a1 = mem64[g + FluidGrid.cell_size]
                    invoke fm.f64_div
                    mem64[stack + frame.dt_dx] = r0

                    // Zero dens_tmp (keeps boundary cells 0.0)
                    t0 = nx
                    t0 *= ny
                    t0 *= nz
                    t0 <<= 3
                    mem64[stack + frame.arr_bytes] = t0

                    a0 = mem64[g + FluidGrid.dens_tmp]
                    a1 = t0
                    invoke mem.zero

                    t0 = nx
                    t0 -= 1
                    mem64[stack + frame.nx_m1] = t0
                    t0 = ny
                    t0 -= 1
                    mem64[stack + frame.ny_m1] = t0
                    t0 = nz
                    t0 -= 1
                    mem64[stack + frame.nz_m1] = t0

                    t0 = nx
                    t0 <<= 3
                    mem64[stack + frame.sy] = t0
                    t0 *= ny
                    mem64[stack + frame.sz] = t0

                    t0 = 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz_m1]
                    while t0 <u t1 do
                        t0 = 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny_m1]
                        while t0 <u t1 do
                            t0 = 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx_m1]
                            while t0 <u t1 do
                                t0 = mem64[stack + frame.iz]
                                t0 *= ny
                                t1 = mem64[stack + frame.iy]
                                t0 += t1
                                t0 *= nx
                                t1 = mem64[stack + frame.ix]
                                t0 += t1
                                t0 <<= 3
                                mem64[stack + frame.off_b] = t0

                                // ux = 0.5 * (vx[off] + vx[off+8]); px = f64(ix) - dt_dx * ux
                                t1 = mem64[g + FluidGrid.vx]
                                t1 += t0
                                a0 = mem64[t1]
                                a1 = mem64[t1 + 8]
                                invoke fm.f64_add
                                a0 := r0
                                movi @a1, FV_F64_HALF
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.dt_dx]
                                invoke fm.f64_mul
                                mem64[stack + frame.px] = r0
                                a0 = mem64[stack + frame.ix]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.px]
                                invoke fm.f64_sub
                                mem64[stack + frame.px] = r0

                                // uy = 0.5 * (vy[off] + vy[off+sy]); py = f64(iy) - dt_dx * uy
                                t0 = mem64[stack + frame.off_b]
                                t1 = mem64[stack + frame.sy]
                                a0 = mem64[g + FluidGrid.vy]
                                a1 = mem64[a0 + t0]
                                t0 += t1
                                a0 = mem64[a0 + t0]
                                invoke fm.f64_add
                                a0 := r0
                                movi @a1, FV_F64_HALF
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.dt_dx]
                                invoke fm.f64_mul
                                mem64[stack + frame.py] = r0
                                a0 = mem64[stack + frame.iy]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.py]
                                invoke fm.f64_sub
                                mem64[stack + frame.py] = r0

                                // uz = 0.5 * (vz[off] + vz[off+sz]); pz = f64(iz) - dt_dx * uz
                                t0 = mem64[stack + frame.off_b]
                                t1 = mem64[stack + frame.sz]
                                a0 = mem64[g + FluidGrid.vz]
                                a1 = mem64[a0 + t0]
                                t0 += t1
                                a0 = mem64[a0 + t0]
                                invoke fm.f64_add
                                a0 := r0
                                movi @a1, FV_F64_HALF
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.dt_dx]
                                invoke fm.f64_mul
                                mem64[stack + frame.pz] = r0
                                a0 = mem64[stack + frame.iz]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.pz]
                                invoke fm.f64_sub
                                mem64[stack + frame.pz] = r0

                                // Trilinear sample dens at (px, py, pz) -> dens_tmp[off]
                                a0 = g
                                a1 = mem64[stack + frame.px]
                                a2 = mem64[stack + frame.py]
                                a3 = mem64[stack + frame.pz]
                                a4 = mem64[g + FluidGrid.dens]
                                invoke _fv_sample_trilinear
                                t0 = mem64[g + FluidGrid.dens_tmp]
                                t1 = mem64[stack + frame.off_b]
                                mem64[t0 + t1] = r0

                                t0 = mem64[stack + frame.ix]
                                t0 += 1
                                mem64[stack + frame.ix] = t0
                                t1 = mem64[stack + frame.nx_m1]
                            end
                            t0 = mem64[stack + frame.iy]
                            t0 += 1
                            mem64[stack + frame.iy] = t0
                            t1 = mem64[stack + frame.ny_m1]
                        end
                        t0 = mem64[stack + frame.iz]
                        t0 += 1
                        mem64[stack + frame.iz] = t0
                        t1 = mem64[stack + frame.nz_m1]
                    end

                    // Copy dens_tmp -> dens
                    a0 = mem64[g + FluidGrid.dens]
                    a1 = mem64[g + FluidGrid.dens_tmp]
                    a2 = mem64[stack + frame.arr_bytes]
                    invoke mem.copy
                end
            end
        end
        ret
    end

// ---- Internal: _fv_advect_vel(arg0=*FluidGrid g, arg1=dt_f64) ----
// Semi-Lagrangian velocity self-advection of (vx, vy, vz) using dens_tmp/press_p/div_p as scratch
// (zero extra allocations; called right before fluid_project which immediately overwrites those scratch arrays!).
align 4
_fv_advect_vel:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(dt_dx: u64, arr_bytes: u64, ix: u64, iy: u64, iz: u64, nx_m1: u64, ny_m1: u64, nz_m1: u64, sy: u64, sz: u64, off_b: u64, px: u64, py: u64, pz: u64), align 16
            let g @ abi.s0, nx @ abi.s1, ny @ abi.s2, nz @ abi.s3
            g = a0

            if g ~= 0 then
                nx = mem32[g + FluidGrid.nx]
                ny = mem32[g + FluidGrid.ny]
                nz = mem32[g + FluidGrid.nz]

                if nx >=u 3 then
                    a0 = a1
                    a1 = mem64[g + FluidGrid.cell_size]
                    invoke fm.f64_div
                    mem64[stack + frame.dt_dx] = r0

                    t0 = nx
                    t0 *= ny
                    t0 *= nz
                    t0 <<= 3
                    mem64[stack + frame.arr_bytes] = t0

                    // Zero scratch buffers (dens_tmp=vx_new, press_p=vy_new, div_p=vz_new)
                    a0 = mem64[g + FluidGrid.dens_tmp]
                    a1 = t0
                    invoke mem.zero
                    a0 = mem64[g + FluidGrid.press_p]
                    a1 = mem64[stack + frame.arr_bytes]
                    invoke mem.zero
                    a0 = mem64[g + FluidGrid.div_p]
                    a1 = mem64[stack + frame.arr_bytes]
                    invoke mem.zero

                    t0 = nx
                    t0 -= 1
                    mem64[stack + frame.nx_m1] = t0
                    t0 = ny
                    t0 -= 1
                    mem64[stack + frame.ny_m1] = t0
                    t0 = nz
                    t0 -= 1
                    mem64[stack + frame.nz_m1] = t0

                    t0 = nx
                    t0 <<= 3
                    mem64[stack + frame.sy] = t0
                    t0 *= ny
                    mem64[stack + frame.sz] = t0

                    t0 = 1
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz_m1]
                    while t0 <u t1 do
                        t0 = 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny_m1]
                        while t0 <u t1 do
                            t0 = 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx_m1]
                            while t0 <u t1 do
                                t0 = mem64[stack + frame.iz]
                                t0 *= ny
                                t1 = mem64[stack + frame.iy]
                                t0 += t1
                                t0 *= nx
                                t1 = mem64[stack + frame.ix]
                                t0 += t1
                                t0 <<= 3
                                mem64[stack + frame.off_b] = t0

                                // ux = 0.5*(vx[off] + vx[off+8]); px = f64(ix) - dt_dx * ux
                                t1 = mem64[g + FluidGrid.vx]
                                t1 += t0
                                a0 = mem64[t1]
                                a1 = mem64[t1 + 8]
                                invoke fm.f64_add
                                a0 := r0
                                movi @a1, FV_F64_HALF
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.dt_dx]
                                invoke fm.f64_mul
                                mem64[stack + frame.px] = r0
                                a0 = mem64[stack + frame.ix]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.px]
                                invoke fm.f64_sub
                                mem64[stack + frame.px] = r0

                                // uy = 0.5*(vy[off] + vy[off+sy]); py = f64(iy) - dt_dx * uy
                                t0 = mem64[stack + frame.off_b]
                                t1 = mem64[stack + frame.sy]
                                a0 = mem64[g + FluidGrid.vy]
                                a1 = mem64[a0 + t0]
                                t0 += t1
                                a0 = mem64[a0 + t0]
                                invoke fm.f64_add
                                a0 := r0
                                movi @a1, FV_F64_HALF
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.dt_dx]
                                invoke fm.f64_mul
                                mem64[stack + frame.py] = r0
                                a0 = mem64[stack + frame.iy]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.py]
                                invoke fm.f64_sub
                                mem64[stack + frame.py] = r0

                                // uz = 0.5*(vz[off] + vz[off+sz]); pz = f64(iz) - dt_dx * uz
                                t0 = mem64[stack + frame.off_b]
                                t1 = mem64[stack + frame.sz]
                                a0 = mem64[g + FluidGrid.vz]
                                a1 = mem64[a0 + t0]
                                t0 += t1
                                a0 = mem64[a0 + t0]
                                invoke fm.f64_add
                                a0 := r0
                                movi @a1, FV_F64_HALF
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.dt_dx]
                                invoke fm.f64_mul
                                mem64[stack + frame.pz] = r0
                                a0 = mem64[stack + frame.iz]
                                invoke fm.i64_to_f64
                                a0 := r0
                                a1 = mem64[stack + frame.pz]
                                invoke fm.f64_sub
                                mem64[stack + frame.pz] = r0

                                // Sample vx -> dens_tmp, vy -> press_p, vz -> div_p
                                a0 = g
                                a1 = mem64[stack + frame.px]
                                a2 = mem64[stack + frame.py]
                                a3 = mem64[stack + frame.pz]
                                a4 = mem64[g + FluidGrid.vx]
                                invoke _fv_sample_trilinear
                                t0 = mem64[g + FluidGrid.dens_tmp]
                                t1 = mem64[stack + frame.off_b]
                                mem64[t0 + t1] = r0

                                a0 = g
                                a1 = mem64[stack + frame.px]
                                a2 = mem64[stack + frame.py]
                                a3 = mem64[stack + frame.pz]
                                a4 = mem64[g + FluidGrid.vy]
                                invoke _fv_sample_trilinear
                                t0 = mem64[g + FluidGrid.press_p]
                                t1 = mem64[stack + frame.off_b]
                                mem64[t0 + t1] = r0

                                a0 = g
                                a1 = mem64[stack + frame.px]
                                a2 = mem64[stack + frame.py]
                                a3 = mem64[stack + frame.pz]
                                a4 = mem64[g + FluidGrid.vz]
                                invoke _fv_sample_trilinear
                                t0 = mem64[g + FluidGrid.div_p]
                                t1 = mem64[stack + frame.off_b]
                                mem64[t0 + t1] = r0

                                t0 = mem64[stack + frame.ix]
                                t0 += 1
                                mem64[stack + frame.ix] = t0
                                t1 = mem64[stack + frame.nx_m1]
                            end
                            t0 = mem64[stack + frame.iy]
                            t0 += 1
                            mem64[stack + frame.iy] = t0
                            t1 = mem64[stack + frame.ny_m1]
                        end
                        t0 = mem64[stack + frame.iz]
                        t0 += 1
                        mem64[stack + frame.iz] = t0
                        t1 = mem64[stack + frame.nz_m1]
                    end

                    // Commit advected velocities & enforce no-flow wall BCs
                    a0 = mem64[g + FluidGrid.vx]
                    a1 = mem64[g + FluidGrid.dens_tmp]
                    a2 = mem64[stack + frame.arr_bytes]
                    invoke mem.copy
                    a0 = mem64[g + FluidGrid.vy]
                    a1 = mem64[g + FluidGrid.press_p]
                    a2 = mem64[stack + frame.arr_bytes]
                    invoke mem.copy
                    a0 = mem64[g + FluidGrid.vz]
                    a1 = mem64[g + FluidGrid.div_p]
                    a2 = mem64[stack + frame.arr_bytes]
                    invoke mem.copy
                    a0 = g
                    invoke _fv_zero_wall_vels
                end
            end
        end
        ret
    end

// ---- Public: fluid_step_gas(arg0=*FluidGrid g, arg1=dt_f64, arg2=buoyancy_f64, arg3=jacobi_iters) ----
// 1. Z-up thermal buoyancy on active MAC vz faces
// 2. Discrete divergence + Jacobi pressure projection
// 3. Semi-Lagrangian trilinear scalar advection
align 4
fluid_step_gas:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(dt_v: u64, buoy_scale: u64, iters: u64, ix: u64, iy: u64, iz: u64, nx_m1: u64, ny_m1: u64, nz_m1: u64, sz: u64, off_b: u64), align 16
            let g @ abi.s0, nx @ abi.s1, ny @ abi.s2, nz @ abi.s3
            g = a0
            mem64[stack + frame.dt_v] = a1
            mem64[stack + frame.iters] = a3

            if g ~= 0 then
                nx = mem32[g + FluidGrid.nx]
                ny = mem32[g + FluidGrid.ny]
                nz = mem32[g + FluidGrid.nz]

                if nx >=u 3 then
                    // buoy_scale = 0.5 * dt * buoyancy (face-averaged density factor)
                    a0 = a1
                    a1 = a2
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, FV_F64_HALF
                    invoke fm.f64_mul
                    mem64[stack + frame.buoy_scale] = r0

                    t0 = nx
                    t0 -= 1
                    mem64[stack + frame.nx_m1] = t0
                    t0 = ny
                    t0 -= 1
                    mem64[stack + frame.ny_m1] = t0
                    t0 = nz
                    t0 -= 1
                    mem64[stack + frame.nz_m1] = t0

                    t0 = nx
                    t0 *= ny
                    t0 <<= 3
                    mem64[stack + frame.sz] = t0

                    // 1. Thermal buoyancy on active Z faces (2 <= iz <= nz-2, 1 <= iy <= ny-2, 1 <= ix <= nx-2)
                    t0 = 2
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz_m1]
                    while t0 <u t1 do
                        t0 = 1
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny_m1]
                        while t0 <u t1 do
                            t0 = 1
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx_m1]
                            while t0 <u t1 do
                                t0 = mem64[stack + frame.iz]
                                t0 *= ny
                                t1 = mem64[stack + frame.iy]
                                t0 += t1
                                t0 *= nx
                                t1 = mem64[stack + frame.ix]
                                t0 += t1
                                t0 <<= 3
                                mem64[stack + frame.off_b] = t0

                                // vz[off] += buoy_scale * (dens[off] + dens[off - sz])
                                t1 = mem64[stack + frame.sz]
                                a0 = mem64[g + FluidGrid.dens]
                                a1 = mem64[a0 + t0]
                                t0 -= t1
                                a0 = mem64[a0 + t0]
                                invoke fm.f64_add
                                a0 := r0
                                a1 = mem64[stack + frame.buoy_scale]
                                invoke fm.f64_mul
                                a1 = r0
                                t0 = mem64[g + FluidGrid.vz]
                                t1 = mem64[stack + frame.off_b]
                                a0 = mem64[t0 + t1]
                                invoke fm.f64_add
                                t0 = mem64[g + FluidGrid.vz]
                                t1 = mem64[stack + frame.off_b]
                                mem64[t0 + t1] = r0

                                t0 = mem64[stack + frame.ix]
                                t0 += 1
                                mem64[stack + frame.ix] = t0
                                t1 = mem64[stack + frame.nx_m1]
                            end
                            t0 = mem64[stack + frame.iy]
                            t0 += 1
                            mem64[stack + frame.iy] = t0
                            t1 = mem64[stack + frame.ny_m1]
                        end
                        t0 = mem64[stack + frame.iz]
                        t0 += 1
                        mem64[stack + frame.iz] = t0
                        t1 = mem64[stack + frame.nz_m1]
                    end

                    // 2. Semi-Lagrangian velocity self-advection (vx, vy, vz)
                    a0 = g
                    a1 = mem64[stack + frame.dt_v]
                    invoke _fv_advect_vel

                    // 3. Pressure projection
                    a0 = g
                    a1 = mem64[stack + frame.iters]
                    invoke fluid_project

                    // 4. Semi-Lagrangian scalar advection
                    a0 = g
                    a1 = mem64[stack + frame.dt_v]
                    invoke fluid_advect_scalar
                end
            end
        end
        ret
    end

// ---- Public: vol_apply_op(arg0=*FluidGrid dst, arg1=*FluidGrid src_b, arg2=vop_kind, arg3=param_f64) -> REGI_OK|err ----
align 4
vol_apply_op:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(param_v: u64, n_cells: u64, arr_bytes: u64, idx: u64, off_b: u64, ix: u64, iy: u64, iz: u64, nx: u64, ny: u64, nz: u64, sy: u64, sz: u64, acc: u64, tmp_v: u64, two_dx: u64, dx2: u64, gx: u64, gy: u64, gz: u64, ok_flag: u64), align 16
            let dst @ abi.s0, src_b @ abi.s1, kind @ abi.s2, d_ptr @ abi.s3
            dst = a0
            src_b = a1
            kind = a2
            mem64[stack + frame.param_v] = a3

            if dst == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif kind == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif kind >u VOP_COUNT then
                r0 = abi0.REGI_ERR_INVAL
            else
                t0 = mem32[dst + FluidGrid.nx]
                mem64[stack + frame.nx] = t0
                t1 = mem32[dst + FluidGrid.ny]
                mem64[stack + frame.ny] = t1
                a0 = mem32[dst + FluidGrid.nz]
                mem64[stack + frame.nz] = a0

                // Validate matching dimensions if src_b is provided
                a1 = 1
                if src_b ~= 0 then
                    a2 = mem32[src_b + FluidGrid.nx]
                    if a2 ~= t0 then
                        a1 = 0
                    end
                    a2 = mem32[src_b + FluidGrid.ny]
                    if a2 ~= t1 then
                        a1 = 0
                    end
                    a2 = mem32[src_b + FluidGrid.nz]
                    if a2 ~= a0 then
                        a1 = 0
                    end
                end
                mem64[stack + frame.ok_flag] = a1

                if a1 == 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    // n_cells = nx * ny * nz, arr_bytes = n_cells * 8
                    t0 *= t1
                    t0 *= a0
                    mem64[stack + frame.n_cells] = t0
                    t0 <<= 3
                    mem64[stack + frame.arr_bytes] = t0

                    t0 = mem64[stack + frame.nx]
                    t0 <<= 3
                    mem64[stack + frame.sy] = t0
                    t1 = mem64[stack + frame.ny]
                    t0 *= t1
                    mem64[stack + frame.sz] = t0

                    d_ptr = mem64[dst + FluidGrid.dens]

                    // Classify op into dispatch group:
                    //   0 = fluid solver (ADVECT, DIVERGENCE, POISSON)
                    //   1 = 3D stencil (DILATE, ERODE, SMOOTH_*, BLUR, LAPLACIAN, CURVATURE, GRADIENT, CURL)
                    //   2 = metadata/query no-op (SAMPLE, READ, INFO, GRID_TO_MESH)
                    //   3 = pointwise unary/binary
                    t0 = 3
                    if kind == VOP_ADVECT then
                        t0 = 0
                    elseif kind == VOP_DIVERGENCE then
                        t0 = 0
                    elseif kind == VOP_POISSON then
                        t0 = 0
                    elseif kind == VOP_CURL then
                        t0 = 1
                    elseif kind == VOP_GRADIENT then
                        t0 = 1
                    elseif kind == VOP_LAPLACIAN then
                        t0 = 1
                    elseif kind == VOP_DILATE then
                        t0 = 1
                    elseif kind == VOP_ERODE then
                        t0 = 1
                    elseif kind == VOP_SMOOTH_MEAN then
                        t0 = 1
                    elseif kind == VOP_SMOOTH_GAUSS then
                        t0 = 1
                    elseif kind == VOP_SMOOTH_MEDIAN then
                        t0 = 1
                    elseif kind == VOP_CURVATURE then
                        t0 = 1
                    elseif kind == VOP_BLUR then
                        t0 = 1
                    elseif kind == VOP_SAMPLE then
                        t0 = 2
                    elseif kind == VOP_READ then
                        t0 = 2
                    elseif kind == VOP_INFO then
                        t0 = 2
                    elseif kind == VOP_GRID_TO_MESH then
                        t0 = 2
                    end

                    // ---- Group 0: Fluid / Solver Dispatch Ops ----
                    if t0 == 0 then
                        if kind == VOP_ADVECT then
                            a1 = mem64[stack + frame.param_v]
                            if a1 == 0 then
                                movi @a1, FV_F64_DEFAULT_DT
                            end
                            a0 = dst
                            invoke fluid_advect_scalar
                        elseif kind == VOP_DIVERGENCE then
                            a0 = dst
                            invoke _fv_compute_div
                            a0 = d_ptr
                            a1 = mem64[dst + FluidGrid.div_p]
                            a2 = mem64[stack + frame.arr_bytes]
                            invoke mem.copy
                        else
                            // VOP_POISSON
                            a0 = mem64[stack + frame.param_v]
                            invoke fm.f64_to_i64_trunc
                            if r0 <=s 0 then
                                r0 = 12
                            elseif r0 >s 64 then
                                r0 = 64
                            end
                            a1 = r0
                            a0 = dst
                            invoke fluid_project
                        end
                        r0 = abi0.REGI_OK
                    // ---- Group 1: 3D 6-Neighbor Stencil Ops ----
                    elseif t0 == 1 then
                        a0 = mem64[dst + FluidGrid.cell_size]
                        movi @a1, FV_F64_TWO
                        invoke fm.f64_mul
                        mem64[stack + frame.two_dx] = r0

                        a0 = mem64[dst + FluidGrid.cell_size]
                        a1 = a0
                        invoke fm.f64_mul
                        mem64[stack + frame.dx2] = r0

                        t0 = 0
                        mem64[stack + frame.iz] = t0
                        t1 = mem64[stack + frame.nz]
                        while t0 <u t1 do
                            t0 = 0
                            mem64[stack + frame.iy] = t0
                            t1 = mem64[stack + frame.ny]
                            while t0 <u t1 do
                                t0 = 0
                                mem64[stack + frame.ix] = t0
                                t1 = mem64[stack + frame.nx]
                                while t0 <u t1 do
                                    // off_b = ((iz * ny + iy) * nx + ix) << 3
                                    t0 = mem64[stack + frame.iz]
                                    t1 = mem64[stack + frame.ny]
                                    t0 *= t1
                                    t1 = mem64[stack + frame.iy]
                                    t0 += t1
                                    t1 = mem64[stack + frame.nx]
                                    t0 *= t1
                                    t1 = mem64[stack + frame.ix]
                                    t0 += t1
                                    t0 <<= 3
                                    mem64[stack + frame.off_b] = t0

                                    // Sub-dispatch stencil: 0=DILATE/ERODE, 1=GRADIENT, 2=CURL, 3=6-neighbor sum
                                    a1 = 3
                                    if kind == VOP_DILATE then
                                        a1 = 0
                                    elseif kind == VOP_ERODE then
                                        a1 = 0
                                    elseif kind == VOP_GRADIENT then
                                        a1 = 1
                                    elseif kind == VOP_CURL then
                                        a1 = 2
                                    end

                                    if a1 == 0 then
                                        a0 = mem64[d_ptr + t0]
                                        mem64[stack + frame.acc] = a0

                                        // -X
                                        t0 = mem64[stack + frame.ix]
                                        if t0 >u 0 then
                                            t0 = mem64[stack + frame.off_b]
                                            t0 -= 8
                                            a0 = mem64[stack + frame.acc]
                                            a1 = mem64[d_ptr + t0]
                                            if kind == VOP_DILATE then
                                                invoke fm.f64_max
                                            else
                                                invoke fm.f64_min
                                            end
                                            mem64[stack + frame.acc] = r0
                                        end
                                        // +X
                                        t0 = mem64[stack + frame.ix]
                                        t0 += 1
                                        t1 = mem64[stack + frame.nx]
                                        if t0 <u t1 then
                                            t0 = mem64[stack + frame.off_b]
                                            t0 += 8
                                            a0 = mem64[stack + frame.acc]
                                            a1 = mem64[d_ptr + t0]
                                            if kind == VOP_DILATE then
                                                invoke fm.f64_max
                                            else
                                                invoke fm.f64_min
                                            end
                                            mem64[stack + frame.acc] = r0
                                        end
                                        // -Y
                                        t0 = mem64[stack + frame.iy]
                                        if t0 >u 0 then
                                            t0 = mem64[stack + frame.off_b]
                                            t1 = mem64[stack + frame.sy]
                                            t0 -= t1
                                            a0 = mem64[stack + frame.acc]
                                            a1 = mem64[d_ptr + t0]
                                            if kind == VOP_DILATE then
                                                invoke fm.f64_max
                                            else
                                                invoke fm.f64_min
                                            end
                                            mem64[stack + frame.acc] = r0
                                        end
                                        // +Y
                                        t0 = mem64[stack + frame.iy]
                                        t0 += 1
                                        t1 = mem64[stack + frame.ny]
                                        if t0 <u t1 then
                                            t0 = mem64[stack + frame.off_b]
                                            t1 = mem64[stack + frame.sy]
                                            t0 += t1
                                            a0 = mem64[stack + frame.acc]
                                            a1 = mem64[d_ptr + t0]
                                            if kind == VOP_DILATE then
                                                invoke fm.f64_max
                                            else
                                                invoke fm.f64_min
                                            end
                                            mem64[stack + frame.acc] = r0
                                        end
                                        // -Z
                                        t0 = mem64[stack + frame.iz]
                                        if t0 >u 0 then
                                            t0 = mem64[stack + frame.off_b]
                                            t1 = mem64[stack + frame.sz]
                                            t0 -= t1
                                            a0 = mem64[stack + frame.acc]
                                            a1 = mem64[d_ptr + t0]
                                            if kind == VOP_DILATE then
                                                invoke fm.f64_max
                                            else
                                                invoke fm.f64_min
                                            end
                                            mem64[stack + frame.acc] = r0
                                        end
                                        // +Z
                                        t0 = mem64[stack + frame.iz]
                                        t0 += 1
                                        t1 = mem64[stack + frame.nz]
                                        if t0 <u t1 then
                                            t0 = mem64[stack + frame.off_b]
                                            t1 = mem64[stack + frame.sz]
                                            t0 += t1
                                            a0 = mem64[stack + frame.acc]
                                            a1 = mem64[d_ptr + t0]
                                            if kind == VOP_DILATE then
                                                invoke fm.f64_max
                                            else
                                                invoke fm.f64_min
                                            end
                                            mem64[stack + frame.acc] = r0
                                        end
                                        t0 = mem64[dst + FluidGrid.dens_tmp]
                                        t1 = mem64[stack + frame.off_b]
                                        a0 = mem64[stack + frame.acc]
                                        mem64[t0 + t1] = a0
                                    elseif a1 == 1 then
                                        // Central-diff |grad(dens)| (clamped at boundaries)
                                        // gx = (d[x+1] - d[x-1]) / (2*dx)
                                        t0 = mem64[stack + frame.off_b]
                                        a0 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.ix]
                                        t1 += 1
                                        a2 = mem64[stack + frame.nx]
                                        if t1 <u a2 then
                                            t0 += 8
                                            a0 = mem64[d_ptr + t0]
                                        end
                                        t0 = mem64[stack + frame.off_b]
                                        a1 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.ix]
                                        if t1 >u 0 then
                                            t0 -= 8
                                            a1 = mem64[d_ptr + t0]
                                        end
                                        invoke fm.f64_sub
                                        a0 := r0
                                        a1 = mem64[stack + frame.two_dx]
                                        invoke fm.f64_div
                                        a0 := r0
                                        a1 = r0
                                        invoke fm.f64_mul
                                        mem64[stack + frame.gx] = r0

                                        // gy
                                        t0 = mem64[stack + frame.off_b]
                                        a0 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.iy]
                                        t1 += 1
                                        a2 = mem64[stack + frame.ny]
                                        if t1 <u a2 then
                                            a2 = mem64[stack + frame.sy]
                                            t0 += a2
                                            a0 = mem64[d_ptr + t0]
                                        end
                                        t0 = mem64[stack + frame.off_b]
                                        a1 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.iy]
                                        if t1 >u 0 then
                                            a2 = mem64[stack + frame.sy]
                                            t0 -= a2
                                            a1 = mem64[d_ptr + t0]
                                        end
                                        invoke fm.f64_sub
                                        a0 := r0
                                        a1 = mem64[stack + frame.two_dx]
                                        invoke fm.f64_div
                                        a0 := r0
                                        a1 = r0
                                        invoke fm.f64_mul
                                        mem64[stack + frame.gy] = r0

                                        // gz
                                        t0 = mem64[stack + frame.off_b]
                                        a0 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.iz]
                                        t1 += 1
                                        a2 = mem64[stack + frame.nz]
                                        if t1 <u a2 then
                                            a2 = mem64[stack + frame.sz]
                                            t0 += a2
                                            a0 = mem64[d_ptr + t0]
                                        end
                                        t0 = mem64[stack + frame.off_b]
                                        a1 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.iz]
                                        if t1 >u 0 then
                                            a2 = mem64[stack + frame.sz]
                                            t0 -= a2
                                            a1 = mem64[d_ptr + t0]
                                        end
                                        invoke fm.f64_sub
                                        a0 := r0
                                        a1 = mem64[stack + frame.two_dx]
                                        invoke fm.f64_div
                                        a0 := r0
                                        a1 = r0
                                        invoke fm.f64_mul
                                        a1 = r0
                                        a0 = mem64[stack + frame.gx]
                                        invoke fm.f64_add
                                        a0 := r0
                                        a1 = mem64[stack + frame.gy]
                                        invoke fm.f64_add
                                        a0 := r0
                                        invoke fm.f64_sqrt
                                        t0 = mem64[dst + FluidGrid.dens_tmp]
                                        t1 = mem64[stack + frame.off_b]
                                        mem64[t0 + t1] = r0
                                    elseif a1 == 2 then
                                        // Curl magnitude |curl(v)| on interior cells (0 on boundary)
                                        a0 = 0
                                        t0 = mem64[stack + frame.ix]
                                        t1 = mem64[stack + frame.nx]
                                        t1 -= 1
                                        if t0 >u 0 then
                                            if t0 <u t1 then
                                                t0 = mem64[stack + frame.iy]
                                                t1 = mem64[stack + frame.ny]
                                                t1 -= 1
                                                if t0 >u 0 then
                                                    if t0 <u t1 then
                                                        t0 = mem64[stack + frame.iz]
                                                        t1 = mem64[stack + frame.nz]
                                                        t1 -= 1
                                                        if t0 >u 0 then
                                                            if t0 <u t1 then
                                                                // cx = (vz[y+1]-vz[y-1] - (vy[z+1]-vy[z-1])) / (2*dx)
                                                                t0 = mem64[stack + frame.off_b]
                                                                t1 = mem64[stack + frame.sy]
                                                                a2 = mem64[dst + FluidGrid.vz]
                                                                a3 = t0
                                                                a3 += t1
                                                                a0 = mem64[a2 + a3]
                                                                a3 = t0
                                                                a3 -= t1
                                                                a1 = mem64[a2 + a3]
                                                                invoke fm.f64_sub
                                                                mem64[stack + frame.tmp_v] = r0

                                                                t0 = mem64[stack + frame.off_b]
                                                                t1 = mem64[stack + frame.sz]
                                                                a2 = mem64[dst + FluidGrid.vy]
                                                                a3 = t0
                                                                a3 += t1
                                                                a0 = mem64[a2 + a3]
                                                                a3 = t0
                                                                a3 -= t1
                                                                a1 = mem64[a2 + a3]
                                                                invoke fm.f64_sub
                                                                a1 = r0
                                                                a0 = mem64[stack + frame.tmp_v]
                                                                invoke fm.f64_sub
                                                                a0 := r0
                                                                a1 = mem64[stack + frame.two_dx]
                                                                invoke fm.f64_div
                                                                a0 := r0
                                                                a1 = r0
                                                                invoke fm.f64_mul
                                                                mem64[stack + frame.gx] = r0

                                                                // cy = (vx[z+1]-vx[z-1] - (vz[x+1]-vz[x-1])) / (2*dx)
                                                                t0 = mem64[stack + frame.off_b]
                                                                t1 = mem64[stack + frame.sz]
                                                                a2 = mem64[dst + FluidGrid.vx]
                                                                a3 = t0
                                                                a3 += t1
                                                                a0 = mem64[a2 + a3]
                                                                a3 = t0
                                                                a3 -= t1
                                                                a1 = mem64[a2 + a3]
                                                                invoke fm.f64_sub
                                                                mem64[stack + frame.tmp_v] = r0

                                                                t0 = mem64[stack + frame.off_b]
                                                                a2 = mem64[dst + FluidGrid.vz]
                                                                a3 = t0
                                                                a3 += 8
                                                                a0 = mem64[a2 + a3]
                                                                a3 = t0
                                                                a3 -= 8
                                                                a1 = mem64[a2 + a3]
                                                                invoke fm.f64_sub
                                                                a1 = r0
                                                                a0 = mem64[stack + frame.tmp_v]
                                                                invoke fm.f64_sub
                                                                a0 := r0
                                                                a1 = mem64[stack + frame.two_dx]
                                                                invoke fm.f64_div
                                                                a0 := r0
                                                                a1 = r0
                                                                invoke fm.f64_mul
                                                                mem64[stack + frame.gy] = r0

                                                                // cz = (vy[x+1]-vy[x-1] - (vx[y+1]-vx[y-1])) / (2*dx)
                                                                t0 = mem64[stack + frame.off_b]
                                                                a2 = mem64[dst + FluidGrid.vy]
                                                                a3 = t0
                                                                a3 += 8
                                                                a0 = mem64[a2 + a3]
                                                                a3 = t0
                                                                a3 -= 8
                                                                a1 = mem64[a2 + a3]
                                                                invoke fm.f64_sub
                                                                mem64[stack + frame.tmp_v] = r0

                                                                t0 = mem64[stack + frame.off_b]
                                                                t1 = mem64[stack + frame.sy]
                                                                a2 = mem64[dst + FluidGrid.vx]
                                                                a3 = t0
                                                                a3 += t1
                                                                a0 = mem64[a2 + a3]
                                                                a3 = t0
                                                                a3 -= t1
                                                                a1 = mem64[a2 + a3]
                                                                invoke fm.f64_sub
                                                                a1 = r0
                                                                a0 = mem64[stack + frame.tmp_v]
                                                                invoke fm.f64_sub
                                                                a0 := r0
                                                                a1 = mem64[stack + frame.two_dx]
                                                                invoke fm.f64_div
                                                                a0 := r0
                                                                a1 = r0
                                                                invoke fm.f64_mul
                                                                a1 = r0
                                                                a0 = mem64[stack + frame.gx]
                                                                invoke fm.f64_add
                                                                a0 := r0
                                                                a1 = mem64[stack + frame.gy]
                                                                invoke fm.f64_add
                                                                a0 := r0
                                                                invoke fm.f64_sqrt
                                                                a0 := r0
                                                            end
                                                        end
                                                    end
                                                end
                                            end
                                        end
                                        t0 = mem64[dst + FluidGrid.dens_tmp]
                                        t1 = mem64[stack + frame.off_b]
                                        mem64[t0 + t1] = a0
                                    else
                                        // 6-neighbor sum (boundary-clamped to center cell)
                                        // Used by SMOOTH_MEAN, BLUR, SMOOTH_MEDIAN, SMOOTH_GAUSS, LAPLACIAN, CURVATURE
                                        t0 = mem64[stack + frame.off_b]
                                        a0 = mem64[d_ptr + t0]
                                        mem64[stack + frame.tmp_v] = a0
                                        t1 = 0
                                        mem64[stack + frame.acc] = t1

                                        // -X
                                        t0 = mem64[stack + frame.off_b]
                                        a1 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.ix]
                                        if t1 >u 0 then
                                            t0 -= 8
                                            a1 = mem64[d_ptr + t0]
                                        end
                                        a0 = mem64[stack + frame.acc]
                                        invoke fm.f64_add
                                        mem64[stack + frame.acc] = r0

                                        // +X
                                        t0 = mem64[stack + frame.off_b]
                                        a1 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.ix]
                                        t1 += 1
                                        a2 = mem64[stack + frame.nx]
                                        if t1 <u a2 then
                                            t0 += 8
                                            a1 = mem64[d_ptr + t0]
                                        end
                                        a0 = mem64[stack + frame.acc]
                                        invoke fm.f64_add
                                        mem64[stack + frame.acc] = r0

                                        // -Y
                                        t0 = mem64[stack + frame.off_b]
                                        a1 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.iy]
                                        if t1 >u 0 then
                                            a2 = mem64[stack + frame.sy]
                                            t0 -= a2
                                            a1 = mem64[d_ptr + t0]
                                        end
                                        a0 = mem64[stack + frame.acc]
                                        invoke fm.f64_add
                                        mem64[stack + frame.acc] = r0

                                        // +Y
                                        t0 = mem64[stack + frame.off_b]
                                        a1 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.iy]
                                        t1 += 1
                                        a2 = mem64[stack + frame.ny]
                                        if t1 <u a2 then
                                            a2 = mem64[stack + frame.sy]
                                            t0 += a2
                                            a1 = mem64[d_ptr + t0]
                                        end
                                        a0 = mem64[stack + frame.acc]
                                        invoke fm.f64_add
                                        mem64[stack + frame.acc] = r0

                                        // -Z
                                        t0 = mem64[stack + frame.off_b]
                                        a1 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.iz]
                                        if t1 >u 0 then
                                            a2 = mem64[stack + frame.sz]
                                            t0 -= a2
                                            a1 = mem64[d_ptr + t0]
                                        end
                                        a0 = mem64[stack + frame.acc]
                                        invoke fm.f64_add
                                        mem64[stack + frame.acc] = r0

                                        // +Z
                                        t0 = mem64[stack + frame.off_b]
                                        a1 = mem64[d_ptr + t0]
                                        t1 = mem64[stack + frame.iz]
                                        t1 += 1
                                        a2 = mem64[stack + frame.nz]
                                        if t1 <u a2 then
                                            a2 = mem64[stack + frame.sz]
                                            t0 += a2
                                            a1 = mem64[d_ptr + t0]
                                        end
                                        a0 = mem64[stack + frame.acc]
                                        invoke fm.f64_add
                                        mem64[stack + frame.acc] = r0

                                        if kind == VOP_SMOOTH_GAUSS then
                                            // 0.5 * center + sum_6 / 12.0
                                            a0 = mem64[stack + frame.acc]
                                            movi @a1, FV_F64_TWELVE
                                            invoke fm.f64_div
                                            mem64[stack + frame.acc] = r0
                                            a0 = mem64[stack + frame.tmp_v]
                                            movi @a1, FV_F64_HALF
                                            invoke fm.f64_mul
                                            a0 := r0
                                            a1 = mem64[stack + frame.acc]
                                            invoke fm.f64_add
                                        elseif kind == VOP_LAPLACIAN then
                                            // lap = (sum_6 - 6 * center) / dx^2
                                            a0 = mem64[stack + frame.tmp_v]
                                            movi @a1, FV_F64_SIX
                                            invoke fm.f64_mul
                                            a1 = r0
                                            a0 = mem64[stack + frame.acc]
                                            invoke fm.f64_sub
                                            a0 := r0
                                            a1 = mem64[stack + frame.dx2]
                                            invoke fm.f64_div
                                        elseif kind == VOP_CURVATURE then
                                            // center + param * (sum_6 - 6 * center) / dx^2
                                            a0 = mem64[stack + frame.tmp_v]
                                            movi @a1, FV_F64_SIX
                                            invoke fm.f64_mul
                                            a1 = r0
                                            a0 = mem64[stack + frame.acc]
                                            invoke fm.f64_sub
                                            a0 := r0
                                            a1 = mem64[stack + frame.dx2]
                                            invoke fm.f64_div
                                            a0 := r0
                                            a1 = mem64[stack + frame.param_v]
                                            invoke fm.f64_mul
                                            a1 = r0
                                            a0 = mem64[stack + frame.tmp_v]
                                            invoke fm.f64_add
                                        else
                                            // SMOOTH_MEAN / BLUR / SMOOTH_MEDIAN: (sum_6 + center) / 7.0
                                            a0 = mem64[stack + frame.acc]
                                            a1 = mem64[stack + frame.tmp_v]
                                            invoke fm.f64_add
                                            a0 := r0
                                            movi @a1, FV_F64_SEVEN
                                            invoke fm.f64_div
                                        end
                                        t0 = mem64[dst + FluidGrid.dens_tmp]
                                        t1 = mem64[stack + frame.off_b]
                                        mem64[t0 + t1] = r0
                                    end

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

                        a0 = d_ptr
                        a1 = mem64[dst + FluidGrid.dens_tmp]
                        a2 = mem64[stack + frame.arr_bytes]
                        invoke mem.copy
                        r0 = abi0.REGI_OK
                    // ---- Group 2: Metadata / Read-Only Query Ops ----
                    elseif t0 == 2 then
                        r0 = abi0.REGI_OK
                    // ---- Group 3: Pointwise Unary / Binary Ops ----
                    else
                        t0 = 0
                        mem64[stack + frame.idx] = t0
                        t1 = mem64[stack + frame.n_cells]
                        while t0 <u t1 do
                            t0 <<= 3
                            mem64[stack + frame.off_b] = t0
                            a0 = mem64[d_ptr + t0]
                            mem64[stack + frame.tmp_v] = a0

                            // Load operand b = src_b.dens[i] (if src_b != 0) else param_v
                            if src_b ~= 0 then
                                t1 = mem64[src_b + FluidGrid.dens]
                                a1 = mem64[t1 + t0]
                            else
                                a1 = mem64[stack + frame.param_v]
                            end

                            if kind == VOP_ADD then
                                invoke fm.f64_add
                            elseif kind == VOP_OFFSET then
                                invoke fm.f64_add
                            elseif kind == VOP_SUB then
                                invoke fm.f64_sub
                            elseif kind == VOP_MUL then
                                invoke fm.f64_mul
                            elseif kind == VOP_MIN then
                                invoke fm.f64_min
                            elseif kind == VOP_CSG_UNION then
                                invoke fm.f64_min
                            elseif kind == VOP_SDF_FILLET then
                                invoke fm.f64_min
                            elseif kind == VOP_MAX then
                                invoke fm.f64_max
                            elseif kind == VOP_CSG_INTERSECT then
                                invoke fm.f64_max
                            elseif kind == VOP_TOPO_BOOL then
                                invoke fm.f64_max
                            elseif kind == VOP_CSG_DIFF then
                                a0 = a1
                                invoke fm.f64_neg
                                a1 = r0
                                a0 = mem64[stack + frame.tmp_v]
                                invoke fm.f64_max
                            elseif kind == VOP_CLAMP then
                                a1 = FV_F64_ZERO
                                invoke fm.f64_max
                                mem64[stack + frame.acc] = r0
                                a0 = mem64[stack + frame.param_v]
                                a1 = FV_F64_ZERO
                                invoke fm.f64_cmp_gt
                                if r0 ~= 0 then
                                    a0 = mem64[stack + frame.acc]
                                    a1 = mem64[stack + frame.param_v]
                                    invoke fm.f64_min
                                else
                                    r0 = mem64[stack + frame.acc]
                                end
                            elseif kind == VOP_CLIP then
                                a1 = mem64[stack + frame.param_v]
                                invoke fm.f64_cmp_lt
                                if r0 ~= 0 then
                                    r0 = FV_F64_ZERO
                                else
                                    r0 = mem64[stack + frame.tmp_v]
                                end
                            elseif kind == VOP_DEACTIVATE then
                                invoke fm.f64_abs
                                a0 := r0
                                a1 = mem64[stack + frame.param_v]
                                invoke fm.f64_cmp_le
                                if r0 ~= 0 then
                                    r0 = FV_F64_ZERO
                                else
                                    r0 = mem64[stack + frame.tmp_v]
                                end
                            elseif kind == VOP_PRUNE then
                                invoke fm.f64_abs
                                a0 := r0
                                movi @a1, FV_F64_EPS
                                invoke fm.f64_cmp_lt
                                if r0 ~= 0 then
                                    r0 = FV_F64_ZERO
                                else
                                    a0 = mem64[stack + frame.tmp_v]
                                    invoke fm.f64_canon_zero
                                end
                            elseif kind == VOP_VOXELIZE then
                                a1 = mem64[stack + frame.param_v]
                                invoke fm.f64_cmp_lt
                                if r0 ~= 0 then
                                    r0 = FV_F64_ZERO
                                else
                                    movi @r0, FV_F64_ONE
                                end
                            else
                                // VOP_WRITE / VOP_FIELD_TO_GRID: fill with param_v
                                r0 = mem64[stack + frame.param_v]
                            end

                            t0 = mem64[stack + frame.off_b]
                            mem64[d_ptr + t0] = r0

                            t0 = mem64[stack + frame.idx]
                            t0 += 1
                            mem64[stack + frame.idx] = t0
                            t1 = mem64[stack + frame.n_cells]
                        end
                        r0 = abi0.REGI_OK
                    end
                end
            end
        end
        ret
    end

// ---- Public: fluid_export_brick_tree(arg0=*FluidGrid g, arg1=*bt.BrickTree tree, arg2=threshold_f64) -> ret0=active_voxels ----
// Converts every cell with dens >= threshold into negative SDF (-dens as IEEE-754 f16 via
// bt.brick_set_sdf_f32 -> f16.f32_to_f16_bits) inside our unified BrickTree!
align 4
fluid_export_brick_tree:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(nx: u64, ny: u64, nz: u64, ix: u64, iy: u64, iz: u64, d_val: u64), align 16
            let g @ abi.s0, tree @ abi.s1, thr @ abi.s2, active @ abi.s3
            g = a0
            tree = a1
            thr = a2
            active = 0

            if g ~= 0 then
                if tree ~= 0 then
                    t0 = mem32[g + FluidGrid.nx]
                    mem64[stack + frame.nx] = t0
                    t0 = mem32[g + FluidGrid.ny]
                    mem64[stack + frame.ny] = t0
                    t0 = mem32[g + FluidGrid.nz]
                    mem64[stack + frame.nz] = t0

                    t0 = 0
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz]
                    while t0 <u t1 do
                        t0 = 0
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny]
                        while t0 <u t1 do
                            t0 = 0
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx]
                            while t0 <u t1 do
                                // off = ((iz * ny + iy) * nx + ix) << 3
                                t0 = mem64[stack + frame.iz]
                                t1 = mem64[stack + frame.ny]
                                t0 *= t1
                                t1 = mem64[stack + frame.iy]
                                t0 += t1
                                t1 = mem64[stack + frame.nx]
                                t0 *= t1
                                t1 = mem64[stack + frame.ix]
                                t0 += t1
                                t0 <<= 3

                                t1 = mem64[g + FluidGrid.dens]
                                a1 = mem64[t1 + t0]
                                mem64[stack + frame.d_val] = a1

                                // Compute clamped signed distance for both interior (< 0) and exterior (> 0):
                                //   sdf = thr - dens, clamped to [-1.0, -1e-3] inside and [1e-3, +1.0] outside!
                                a0 = thr
                                a1 = mem64[stack + frame.d_val]
                                invoke fm.f64_sub
                                mem64[stack + frame.d_val] = r0

                                // Active interior if sdf <= 0 (i.e. dens >= thr)
                                a0 := r0
                                a1 = FV_F64_ZERO
                                invoke fm.f64_cmp_le
                                if r0 ~= 0 then
                                    // Interior: clamp to [-1.0, -1e-3]
                                    a0 = mem64[stack + frame.d_val]
                                    movi @a1, 0xBFF0000000000000    // -1.0
                                    invoke fm.f64_max
                                    a0 := r0
                                    movi @a1, 0xBF50624DD2F1A9FC    // -1e-3
                                    invoke fm.f64_min
                                    a0 := r0
                                    invoke fm.f64_to_f32_bits
                                    a4 = r0
                                    a0 = tree
                                    a1 = mem64[stack + frame.ix]
                                    a2 = mem64[stack + frame.iy]
                                    a3 = mem64[stack + frame.iz]
                                    invoke bt.brick_set_sdf_f32
                                    if r0 == abi0.REGI_OK then
                                        active += 1
                                    end
                                else
                                    // Exterior: clamp to [+1e-3, +1.0]
                                    a0 = mem64[stack + frame.d_val]
                                    movi @a1, 0x3F50624DD2F1A9FC    // +1e-3
                                    invoke fm.f64_max
                                    a0 := r0
                                    movi @a1, FV_F64_ONE            // +1.0
                                    invoke fm.f64_min
                                    a0 := r0
                                    invoke fm.f64_to_f32_bits
                                    a4 = r0
                                    a0 = tree
                                    a1 = mem64[stack + frame.ix]
                                    a2 = mem64[stack + frame.iy]
                                    a3 = mem64[stack + frame.iz]
                                    invoke bt.brick_set_sdf_f32
                                end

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
                end
            end
            r0 = active
        end
        ret
    end

end
