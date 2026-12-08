// src/l4_render/path_trace/scene_bvh.asm — Layer 4: Unified Mixed-Scene TLAS & Native Ray Intersectors
//                                          (Tri-Mesh Moller-Trumbore + Lipschitz-Certified SDF + Voxel 3D DDA)
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh,brick_tree}.asm,
//               src/l3_domain/{tape_verify,sdf/field}.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64, zero recursion!)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/brick_tree.asm" as bt
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "std/mem.asm" as mem

if_arch x86
    bits 64
end

// ---- Constants ----
PT_MAX_INSTANCES   = 64
RAY_INST_TRI_MESH  = 0
RAY_INST_SDF       = 1
RAY_INST_VOXEL     = 4

PT_F64_ZERO        = 0x0000000000000000
PT_F64_ONE         = 0x3FF0000000000000
PT_F64_NEG_ONE     = 0xBFF0000000000000
PT_F64_EPS         = 0x3E45798EE2308C3A  // 1e-8
PT_F64_SDF_TOL     = 0x3EE4F8B588E368F1  // 1e-5
PT_F64_GRAD_H      = 0x3F1A36E2EB1C432D  // 1e-4
PT_F64_INF         = 0x43E0000000000000  // ~9e18

// ---- Ray (48 B) ----
struct PtRay, layout=c
    ox: u64                             // +0   f64
    oy: u64                             // +8
    oz: u64                             // +16
    dx: u64                             // +24  unit direction f64
    dy: u64                             // +32
    dz: u64                             // +40
end
assert PtRay.SIZE == 48

// ---- Hit Record (96 B) ----
struct PtHit, layout=c
    t:        u64                       // +0   hit distance f64
    px:       u64                       // +8   hit point f64
    py:       u64                       // +16
    pz:       u64                       // +24
    nx:       u64                       // +32  unit outward shading normal f64
    ny:       u64                       // +40
    nz:       u64                       // +48
    inst_idx: u32                       // +56
    prim_id:  u32                       // +60  tri idx or voxel palette color
    mat_id:   u32                       // +64
    hit:      u32                       // +68  1 = hit, 0 = miss
    kind:     u32                       // +72  RAY_INST_*
    _pad0:    u32                       // +76
    _pad1:    u64[2]                    // +80..95
end
assert PtHit.SIZE == 96

// ---- Unified Mixed-Scene RayInstance (64 B = 1 cache line) ----
struct RayInstance, layout=c
    bmin_x:   u32                       // +0   f32 conservative world AABB min
    bmin_y:   u32                       // +4
    bmin_z:   u32                       // +8
    bmax_x:   u32                       // +12  f32 conservative world AABB max
    bmax_y:   u32                       // +16
    bmax_z:   u32                       // +20
    off_x:    u32                       // +24  f32 world translation offset
    off_y:    u32                       // +28
    off_z:    u32                       // +32
    pitch_l:  u32                       // +36  f32 voxel pitch (VOXEL) or Lipschitz L_max (SDF)
    body_ptr: u64                       // +40  *EditMesh | *DistanceField | *BrickTree
    kind:     u32                       // +48  RAY_INST_*
    mat_id:   u32                       // +52  material table index
    flags:    u32                       // +56  b0=SCATTERING_MEDIUM
    sigma_t:  u32                       // +60  f32 extinction majorant (if scattering)
end
assert RayInstance.SIZE == 64

// ---- Unified Mixed-Scene TLAS (4,160 B caller-owned) ----
struct PtScene, layout=c
    inst_count: u32                     // +0
    _pad0:      u32                     // +4
    _pad1:      u64[7]                  // +8..63
    insts:      u8[4096]                // +64  64 * 64 B RayInstance array
end
assert PtScene.SIZE == 4160

// ---- Contracts ----

contract pt_scene_init
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract pt_scene_add_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract pt_scene_add_sdf
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract pt_scene_add_voxel
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// pt_aabb_intersect(arg0=*PtRay, arg1=*RayInstance, arg2=t_min, arg3=t_max) -> (ret0=t_enter, ret1=t_exit_or_neg1_miss)
contract _pt_aabb_intersect
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

// _pt_hit_tri_mesh(arg0=*PtRay, arg1=*RayInstance, arg2=inst_idx, arg3=*PtHit best) -> ret0=1 updated / 0 no
contract _pt_hit_tri_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 896
    stack_net 0
end

// _pt_hit_sdf(arg0=*PtRay, arg1=*RayInstance, arg2=inst_idx, arg3=*PtHit best, arg4=t_enter, arg5=t_exit) -> ret0=1 updated
contract _pt_hit_sdf
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

// pt_sdf_trace_exit(arg0=*PtRay, arg1=*RayInstance, arg2=t_max) -> ret0=t_exit_f64
// Certified first boundary exit distance along a ray starting INSIDE a negative-SDF scattering medium!
contract pt_sdf_trace_exit
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

// _pt_hit_voxel(arg0=*PtRay, arg1=*RayInstance, arg2=inst_idx, arg3=*PtHit best, arg4=t_enter, arg5=t_exit) -> ret0=1 updated
contract _pt_hit_voxel
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// pt_trace_closest(arg0=*PtScene, arg1=*PtRay, arg2=t_min, arg3=t_max, arg4=*PtHit out_hit) -> ret0=1 hit / 0 miss
contract pt_trace_closest
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4608
    stack_net 0
end

region text

// ---- 1. Scene Construction ----

align 4
pt_scene_init:
    do
        let a1 @ abi.arg1
        frame save abi.lr, align 16
            movi @a1, PtScene.SIZE
            invoke mem.zero
        end
        ret
    end

// pt_scene_add_mesh(arg0=*PtScene, arg1=*EditMesh, arg2=mat_id) -> ret0=inst_idx or -1
align 4
pt_scene_add_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv: u8[96], mat: u64, idx: u64), align 16
            let sc @ abi.s0, mp @ abi.s1, ip @ abi.s2
            sc = a0
            mp = a1
            mem64[stack + frame.mat] = a2

            t0 = mem32[sc + PtScene.inst_count]
            if t0 >=u PT_MAX_INSTANCES then
                r0 = -1
            else
                mem64[stack + frame.idx] = t0
                ip = t0
                ip <<= 6
                ip += sc
                ip += PtScene.insts

                a0 = ip
                a1 = 64
                invoke mem.zero

                a0 = mp
                addr_stack @a1, frame.inv
                invoke em.mesh_compute_invariants

                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmin_x] = r0:32
                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmin_y] = r0:32
                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmin_z] = r0:32
                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_x] = r0:32
                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_y] = r0:32
                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_z] = r0:32

                mem64[ip + RayInstance.body_ptr] = mp
                t0 = RAY_INST_TRI_MESH
                mem32[ip + RayInstance.kind] = t0:32
                t0 = mem64[stack + frame.mat]
                mem32[ip + RayInstance.mat_id] = t0:32

                t0 = mem64[stack + frame.idx]
                r0 = t0
                t0 += 1
                mem32[sc + PtScene.inst_count] = t0:32
            end
        end
        ret
    end

// pt_scene_add_sdf(arg0=*PtScene, arg1=*tv.DistanceField, arg2=mat_id, arg3=*Vec3 offset_or_0, arg4=sigma_t_f32_bits_or_0) -> ret0=inst_idx or -1
align 4
pt_scene_add_sdf:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(mat: u64, offp: u64, sig: u64, idx: u64, ox: u64, oy: u64, oz: u64), align 16
            let sc @ abi.s0, df @ abi.s1, ip @ abi.s2
            sc = a0
            df = a1
            mem64[stack + frame.mat] = a2
            mem64[stack + frame.offp] = a3
            mem64[stack + frame.sig] = a4

            t0 = mem32[sc + PtScene.inst_count]
            if t0 >=u PT_MAX_INSTANCES then
                r0 = -1
            else
                mem64[stack + frame.idx] = t0
                ip = t0
                ip <<= 6
                ip += sc
                ip += PtScene.insts

                a0 = ip
                a1 = 64
                invoke mem.zero

                t0 = 0
                mem64[stack + frame.ox] = t0
                mem64[stack + frame.oy] = t0
                mem64[stack + frame.oz] = t0
                a0 = mem64[stack + frame.offp]
                if a0 ~= 0 then
                    t0 = mem64[a0 + 0]
                    mem64[stack + frame.ox] = t0
                    t0 = mem64[a0 + 8]
                    mem64[stack + frame.oy] = t0
                    t0 = mem64[a0 + 16]
                    mem64[stack + frame.oz] = t0
                end

                // World AABB = df.bbox + offset
                a0 = mem32[df + tv.DistanceField.bbox_min + 0]
                invoke fm.f32_to_f64_bits
                a0 = r0
                a1 = mem64[stack + frame.ox]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmin_x] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_min + 4]
                invoke fm.f32_to_f64_bits
                a0 = r0
                a1 = mem64[stack + frame.oy]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmin_y] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_min + 8]
                invoke fm.f32_to_f64_bits
                a0 = r0
                a1 = mem64[stack + frame.oz]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmin_z] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_max + 0]
                invoke fm.f32_to_f64_bits
                a0 = r0
                a1 = mem64[stack + frame.ox]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_x] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_max + 4]
                invoke fm.f32_to_f64_bits
                a0 = r0
                a1 = mem64[stack + frame.oy]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_y] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_max + 8]
                invoke fm.f32_to_f64_bits
                a0 = r0
                a1 = mem64[stack + frame.oz]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_z] = r0:32

                a0 = mem64[stack + frame.ox]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.off_x] = r0:32
                a0 = mem64[stack + frame.oy]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.off_y] = r0:32
                a0 = mem64[stack + frame.oz]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.off_z] = r0:32

                t0 = mem32[df + tv.DistanceField.lipschitz_global]
                if t0 == 0 then
                    movi @t0, 0x3F800000        // 1.0f
                end
                mem32[ip + RayInstance.pitch_l] = t0:32
                mem64[ip + RayInstance.body_ptr] = df
                t0 = RAY_INST_SDF
                mem32[ip + RayInstance.kind] = t0:32
                t0 = mem64[stack + frame.mat]
                mem32[ip + RayInstance.mat_id] = t0:32
                t0 = mem64[stack + frame.sig]
                if t0 ~= 0 then
                    mem32[ip + RayInstance.sigma_t] = t0:32
                    t0 = 1
                    mem32[ip + RayInstance.flags] = t0:32
                end

                t0 = mem64[stack + frame.idx]
                r0 = t0
                t0 += 1
                mem32[sc + PtScene.inst_count] = t0:32
            end
        end
        ret
    end

// pt_scene_add_voxel(arg0=*PtScene, arg1=*bt.BrickTree, arg2=mat_id, arg3=*Vec3 origin_or_0, arg4=grid_dim_u32) -> ret0=inst_idx or -1
align 4
pt_scene_add_voxel:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(mat: u64, offp: u64, dim: u64, idx: u64, ox: u64, oy: u64, oz: u64, ext: u64), align 16
            let sc @ abi.s0, tree @ abi.s1, ip @ abi.s2
            sc = a0
            tree = a1
            mem64[stack + frame.mat] = a2
            mem64[stack + frame.offp] = a3
            if a4 == 0 then
                a4 = 16
            end
            mem64[stack + frame.dim] = a4

            t0 = mem32[sc + PtScene.inst_count]
            if t0 >=u PT_MAX_INSTANCES then
                r0 = -1
            else
                mem64[stack + frame.idx] = t0
                ip = t0
                ip <<= 6
                ip += sc
                ip += PtScene.insts

                a0 = ip
                a1 = 64
                invoke mem.zero

                t0 = 0
                mem64[stack + frame.ox] = t0
                mem64[stack + frame.oy] = t0
                mem64[stack + frame.oz] = t0
                a0 = mem64[stack + frame.offp]
                if a0 ~= 0 then
                    t0 = mem64[a0 + 0]
                    mem64[stack + frame.ox] = t0
                    t0 = mem64[a0 + 8]
                    mem64[stack + frame.oy] = t0
                    t0 = mem64[a0 + 16]
                    mem64[stack + frame.oz] = t0
                end

                // ext = dim * voxel_size (BrickTree.voxel_size is f64!)
                a0 = mem64[tree + bt.BrickTree.voxel_size]
                if a0 == 0 then
                    movi @a0, PT_F64_ONE
                end
                mem64[stack + frame.ext] = a0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.pitch_l] = r0:32
                a0 = mem64[stack + frame.dim]
                invoke fm.i64_to_f64
                a0 = r0
                a1 = mem64[stack + frame.ext]
                invoke fm.f64_mul
                mem64[stack + frame.ext] = r0

                a0 = mem64[stack + frame.ox]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.off_x] = r0:32
                mem32[ip + RayInstance.bmin_x] = r0:32
                a0 = mem64[stack + frame.oy]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.off_y] = r0:32
                mem32[ip + RayInstance.bmin_y] = r0:32
                a0 = mem64[stack + frame.oz]
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.off_z] = r0:32
                mem32[ip + RayInstance.bmin_z] = r0:32

                a0 = mem64[stack + frame.ox]
                a1 = mem64[stack + frame.ext]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_x] = r0:32
                a0 = mem64[stack + frame.oy]
                a1 = mem64[stack + frame.ext]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_y] = r0:32
                a0 = mem64[stack + frame.oz]
                a1 = mem64[stack + frame.ext]
                invoke fm.f64_add
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_z] = r0:32

                mem64[ip + RayInstance.body_ptr] = tree
                t0 = RAY_INST_VOXEL
                mem32[ip + RayInstance.kind] = t0:32
                t0 = mem64[stack + frame.mat]
                mem32[ip + RayInstance.mat_id] = t0:32
                t0 = mem64[stack + frame.dim]
                mem32[ip + RayInstance.sigma_t] = t0:32

                t0 = mem64[stack + frame.idx]
                r0 = t0
                t0 += 1
                mem32[sc + PtScene.inst_count] = t0:32
            end
        end
        ret
    end

// ---- 2. Slab AABB Intersector ----

// _pt_aabb_intersect(arg0=*PtRay, arg1=*RayInstance, arg2=tmin, arg3=tmax) -> (ret0=t_enter, ret1=1 hit / 0 miss; t_exit returned via...)
// Wait: returns (ret0=t_enter, ret1=t_exit); caller checks t_enter <= t_exit (miss returns ret0=INF, ret1=-1.0)!
align 4
_pt_aabb_intersect:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tmin: u64, tmax: u64, bmin: u64, bmax: u64, ta: u64, tb: u64), align 16
            let ray @ abi.s0, ip @ abi.s1, axi @ abi.s2, ok @ abi.s3
            ray = a0
            ip = a1
            mem64[stack + frame.tmin] = a2
            mem64[stack + frame.tmax] = a3
            ok = 1

            axi = 0
            while axi <u 3 do
                t0 = axi
                t0 <<= 2
                a0 = mem32[ip + t0]             // bmin[axi]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.bmin] = r0
                t0 = axi
                t0 <<= 2
                a0 = t0
                a0 += 12
                a0 = mem32[ip + a0]             // bmax[axi]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.bmax] = r0

                t0 = axi
                t0 <<= 3
                a0 = t0
                a0 += 24
                a0 = mem64[ray + a0]            // dir[axi]
                invoke fm.f64_abs
                a0 = r0
                movi @a1, PT_F64_EPS
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    // Parallel to slab: origin must be within [bmin, bmax]
                    t0 = axi
                    t0 <<= 3
                    a0 = mem64[ray + t0]
                    a1 = mem64[stack + frame.bmin]
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        ok = 0
                        break
                    end
                    t0 = axi
                    t0 <<= 3
                    a0 = mem64[ray + t0]
                    a1 = mem64[stack + frame.bmax]
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        ok = 0
                        break
                    end
                else
                    t0 = axi
                    t0 <<= 3
                    a0 = mem64[stack + frame.bmin]
                    a1 = mem64[ray + t0]
                    invoke fm.f64_sub
                    t0 = axi
                    t0 <<= 3
                    t0 += 24
                    a1 = mem64[ray + t0]
                    a0 = r0
                    invoke fm.f64_div
                    mem64[stack + frame.ta] = r0

                    t0 = axi
                    t0 <<= 3
                    a0 = mem64[stack + frame.bmax]
                    a1 = mem64[ray + t0]
                    invoke fm.f64_sub
                    t0 = axi
                    t0 <<= 3
                    t0 += 24
                    a1 = mem64[ray + t0]
                    a0 = r0
                    invoke fm.f64_div
                    mem64[stack + frame.tb] = r0

                    // t_lo = min(ta, tb), t_hi = max(ta, tb)
                    a0 = mem64[stack + frame.ta]
                    a1 = mem64[stack + frame.tb]
                    invoke fm.f64_min
                    a0 = r0
                    a1 = mem64[stack + frame.tmin]
                    invoke fm.f64_max
                    mem64[stack + frame.tmin] = r0

                    a0 = mem64[stack + frame.ta]
                    a1 = mem64[stack + frame.tb]
                    invoke fm.f64_max
                    a0 = r0
                    a1 = mem64[stack + frame.tmax]
                    invoke fm.f64_min
                    mem64[stack + frame.tmax] = r0

                    a0 = mem64[stack + frame.tmin]
                    a1 = mem64[stack + frame.tmax]
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        ok = 0
                        break
                    end
                end
                axi += 1
            end

            if ok == 0 then
                movi @r0, PT_F64_INF
                movi @r1, PT_F64_NEG_ONE
            else
                r0 = mem64[stack + frame.tmin]
                r1 = mem64[stack + frame.tmax]
            end
        end
        ret
    end

// ---- 3. Exact f64 Moller-Trumbore Triangle Mesh Intersector ----

align 4
_pt_hit_tri_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(iidx: u64, tc: u64, v0: u8[24], e1: u8[24], e2: u8[24], pvec: u8[24], tvec: u8[24], qvec: u8[24], det: u64, inv_det: u64, u_b: u64, v_b: u64, th: u64, upd: u64, mat_id: u64), align 16
            let ray @ abi.s0, mp @ abi.s1, best @ abi.s2, i @ abi.s3
            ray = a0
            mp = mem64[a1 + RayInstance.body_ptr]
            t0 = mem32[a1 + RayInstance.mat_id]
            mem64[stack + frame.mat_id] = t0
            mem64[stack + frame.iidx] = a2
            best = a3
            t0 = 0
            mem64[stack + frame.upd] = t0
            t0 = mem32[mp + abi0.EditMesh.tri_count]
            mem64[stack + frame.tc] = t0

            i = 0
            t1 = mem64[stack + frame.tc]
            while i <u t1 do
                // Load v0, v1, v2 -> compute e1 = v1 - v0, e2 = v2 - v0
                t0 = i
                t0 <<= 2
                a0 = mem64[mp + abi0.EditMesh.tris_i0]
                a1 = mem32[a0 + t0]
                a1 <<= 3
                addr_stack @a2, frame.v0
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a3 = mem64[a0 + a1]
                mem64[a2 + 0] = a3
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a3 = mem64[a0 + a1]
                mem64[a2 + 8] = a3
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a3 = mem64[a0 + a1]
                mem64[a2 + 16] = a3

                // e1 = v1 - v0
                t0 = i
                t0 <<= 2
                a0 = mem64[mp + abi0.EditMesh.tris_i1]
                a1 = mem32[a0 + t0]
                a1 <<= 3
                mem64[stack + frame.th] = a1            // stash v1 byte off
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + a1]
                addr_stack @t0, frame.v0
                a1 = mem64[t0 + 0]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + 0] = r0
                a1 = mem64[stack + frame.th]
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + a1]
                addr_stack @t0, frame.v0
                a1 = mem64[t0 + 8]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + 8] = r0
                a1 = mem64[stack + frame.th]
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + a1]
                addr_stack @t0, frame.v0
                a1 = mem64[t0 + 16]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + 16] = r0

                // e2 = v2 - v0
                t0 = i
                t0 <<= 2
                a0 = mem64[mp + abi0.EditMesh.tris_i2]
                a1 = mem32[a0 + t0]
                a1 <<= 3
                mem64[stack + frame.th] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + a1]
                addr_stack @t0, frame.v0
                a1 = mem64[t0 + 0]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + 0] = r0
                a1 = mem64[stack + frame.th]
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + a1]
                addr_stack @t0, frame.v0
                a1 = mem64[t0 + 8]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + 8] = r0
                a1 = mem64[stack + frame.th]
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + a1]
                addr_stack @t0, frame.v0
                a1 = mem64[t0 + 16]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + 16] = r0

                // pvec = cross(D, e2); det = dot(e1, pvec)
                a0 = ray
                a0 += PtRay.dx
                addr_stack @a1, frame.e2
                addr_stack @a2, frame.pvec
                invoke fm.vec3_cross
                addr_stack @a0, frame.e1
                addr_stack @a1, frame.pvec
                invoke fm.vec3_dot
                mem64[stack + frame.det] = r0
                a0 = r0
                invoke fm.f64_abs
                a0 = r0
                movi @a1, PT_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    movi @a0, PT_F64_ONE
                    a1 = mem64[stack + frame.det]
                    invoke fm.f64_div
                    mem64[stack + frame.inv_det] = r0

                    // tvec = O - v0
                    a0 = mem64[ray + PtRay.ox]
                    addr_stack @t0, frame.v0
                    a1 = mem64[t0 + 0]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.tvec
                    mem64[t0 + 0] = r0
                    a0 = mem64[ray + PtRay.oy]
                    addr_stack @t0, frame.v0
                    a1 = mem64[t0 + 8]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.tvec
                    mem64[t0 + 8] = r0
                    a0 = mem64[ray + PtRay.oz]
                    addr_stack @t0, frame.v0
                    a1 = mem64[t0 + 16]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.tvec
                    mem64[t0 + 16] = r0

                    // u = dot(tvec, pvec) * inv_det in [0, 1]
                    addr_stack @a0, frame.tvec
                    addr_stack @a1, frame.pvec
                    invoke fm.vec3_dot
                    a0 = r0
                    a1 = mem64[stack + frame.inv_det]
                    invoke fm.f64_mul
                    mem64[stack + frame.u_b] = r0
                    a0 = r0
                    a1 = 0
                    invoke fm.f64_cmp_lt
                    if r0 == 0 then
                        a0 = mem64[stack + frame.u_b]
                        movi @a1, PT_F64_ONE
                        invoke fm.f64_cmp_gt
                        if r0 == 0 then
                            // qvec = cross(tvec, e1); v = dot(D, qvec) * inv_det
                            addr_stack @a0, frame.tvec
                            addr_stack @a1, frame.e1
                            addr_stack @a2, frame.qvec
                            invoke fm.vec3_cross
                            a0 = ray
                            a0 += PtRay.dx
                            addr_stack @a1, frame.qvec
                            invoke fm.vec3_dot
                            a0 = r0
                            a1 = mem64[stack + frame.inv_det]
                            invoke fm.f64_mul
                            mem64[stack + frame.v_b] = r0
                            a0 = r0
                            a1 = 0
                            invoke fm.f64_cmp_lt
                            if r0 == 0 then
                                a0 = mem64[stack + frame.u_b]
                                a1 = mem64[stack + frame.v_b]
                                invoke fm.f64_add
                                a0 = r0
                                movi @a1, PT_F64_ONE
                                invoke fm.f64_cmp_gt
                                if r0 == 0 then
                                    // t = dot(e2, qvec) * inv_det; check 1e-5 < t < best.t
                                    addr_stack @a0, frame.e2
                                    addr_stack @a1, frame.qvec
                                    invoke fm.vec3_dot
                                    a0 = r0
                                    a1 = mem64[stack + frame.inv_det]
                                    invoke fm.f64_mul
                                    mem64[stack + frame.th] = r0
                                    a0 = r0
                                    movi @a1, PT_F64_SDF_TOL
                                    invoke fm.f64_cmp_gt
                                    if r0 ~= 0 then
                                        a0 = mem64[stack + frame.th]
                                        a1 = mem64[best + PtHit.t]
                                        invoke fm.f64_cmp_lt
                                        if r0 ~= 0 then
                                            // Record closest triangle hit + outward normal = normalize(cross(e1, e2))!
                                            t0 = mem64[stack + frame.th]
                                            mem64[best + PtHit.t] = t0
                                            t0 = mem64[stack + frame.iidx]
                                            mem32[best + PtHit.inst_idx] = t0:32
                                            mem32[best + PtHit.prim_id] = i:32
                                            t0 = mem64[stack + frame.mat_id]
                                            mem32[best + PtHit.mat_id] = t0:32
                                            t0 = 1
                                            mem32[best + PtHit.hit] = t0:32
                                            mem64[stack + frame.upd] = t0
                                            t0 = RAY_INST_TRI_MESH
                                            mem32[best + PtHit.kind] = t0:32

                                            // Hit point P = O + t*D
                                            a0 = mem64[ray + PtRay.dx]
                                            a1 = mem64[stack + frame.th]
                                            invoke fm.f64_mul
                                            a0 = r0
                                            a1 = mem64[ray + PtRay.ox]
                                            invoke fm.f64_add
                                            mem64[best + PtHit.px] = r0
                                            a0 = mem64[ray + PtRay.dy]
                                            a1 = mem64[stack + frame.th]
                                            invoke fm.f64_mul
                                            a0 = r0
                                            a1 = mem64[ray + PtRay.oy]
                                            invoke fm.f64_add
                                            mem64[best + PtHit.py] = r0
                                            a0 = mem64[ray + PtRay.dz]
                                            a1 = mem64[stack + frame.th]
                                            invoke fm.f64_mul
                                            a0 = r0
                                            a1 = mem64[ray + PtRay.oz]
                                            invoke fm.f64_add
                                            mem64[best + PtHit.pz] = r0

                                            addr_stack @a0, frame.e1
                                            addr_stack @a1, frame.e2
                                            a2 = best
                                            a2 += PtHit.nx
                                            invoke fm.vec3_cross
                                            a0 = best
                                            a0 += PtHit.nx
                                            a1 = a0
                                            invoke fm.vec3_norm
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
                i += 1
                t1 = mem64[stack + frame.tc]
            end

            r0 = mem64[stack + frame.upd]
        end
        ret
    end

// ---- 4. Lipschitz-Certified SDF Sphere Tracer + Exact Interior Exit Tracer ----

align 4
_pt_hit_sdf:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(pt: u8[24], iidx: u64, tcur: u64, tend: u64, inv_l: u64, ox: u64, oy: u64, oz: u64, d0: u64, upd: u64, mat_id: u64, inst_p: u64), align 16
            let ray @ abi.s0, df @ abi.s1, best @ abi.s2, stp @ abi.s3
            ray = a0
            mem64[stack + frame.inst_p] = a1
            df = mem64[a1 + RayInstance.body_ptr]
            mem64[stack + frame.iidx] = a2
            best = a3
            mem64[stack + frame.tcur] = a4
            mem64[stack + frame.tend] = a5
            t0 = mem32[a1 + RayInstance.mat_id]
            mem64[stack + frame.mat_id] = t0
            t0 = 0
            mem64[stack + frame.upd] = t0

            // World->local translation offset & 1/L_max conservative step multiplier
            a0 = mem32[a1 + RayInstance.off_x]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.ox] = r0
            a1 = mem64[stack + frame.inst_p]
            a0 = mem32[a1 + RayInstance.off_y]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.oy] = r0
            a1 = mem64[stack + frame.inst_p]
            a0 = mem32[a1 + RayInstance.off_z]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.oz] = r0
            a1 = mem64[stack + frame.inst_p]
            a0 = mem32[a1 + RayInstance.pitch_l]
            invoke fm.f32_to_f64_bits
            a0 = r0
            movi @a1, PT_F64_ONE
            invoke fm.f64_max
            a1 = r0
            movi @a0, PT_F64_ONE
            invoke fm.f64_div
            mem64[stack + frame.inv_l] = r0

            // Clamp t_end <= best.t
            a0 = mem64[stack + frame.tend]
            a1 = mem64[best + PtHit.t]
            invoke fm.f64_min
            mem64[stack + frame.tend] = r0

            stp = 0
            while stp <u 96 do
                a0 = mem64[stack + frame.tcur]
                a1 = mem64[stack + frame.tend]
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    break
                end

                // local_p = (ray.O + tcur*ray.D) - off
                a0 = mem64[ray + PtRay.dx]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[ray + PtRay.ox]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.ox]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 0] = r0

                a0 = mem64[ray + PtRay.dy]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[ray + PtRay.oy]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.oy]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 8] = r0

                a0 = mem64[ray + PtRay.dz]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[ray + PtRay.oz]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.oz]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 16] = r0

                a0 = df
                addr_stack @a1, frame.pt
                invoke sdf.sdf_eval_point
                mem64[stack + frame.d0] = r0

                // Hit when d <= SDF_TOL (1e-5)
                a0 = r0
                movi @a1, PT_F64_SDF_TOL
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    // Record closest SDF hit + central-difference normal!
                    t0 = mem64[stack + frame.tcur]
                    mem64[best + PtHit.t] = t0
                    t0 = mem64[stack + frame.iidx]
                    mem32[best + PtHit.inst_idx] = t0:32
                    t0 = 0
                    mem32[best + PtHit.prim_id] = t0:32
                    t0 = mem64[stack + frame.mat_id]
                    mem32[best + PtHit.mat_id] = t0:32
                    t0 = 1
                    mem32[best + PtHit.hit] = t0:32
                    mem64[stack + frame.upd] = t0
                    t0 = RAY_INST_SDF
                    mem32[best + PtHit.kind] = t0:32

                    // World hit point = local_p + off
                    addr_stack @t0, frame.pt
                    a0 = mem64[t0 + 0]
                    a1 = mem64[stack + frame.ox]
                    invoke fm.f64_add
                    mem64[best + PtHit.px] = r0
                    addr_stack @t0, frame.pt
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.oy]
                    invoke fm.f64_add
                    mem64[best + PtHit.py] = r0
                    addr_stack @t0, frame.pt
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.oz]
                    invoke fm.f64_add
                    mem64[best + PtHit.pz] = r0

                    // Forward-difference shading normal (d(p+h*ei) - d0) -> normalize
                    addr_stack @t0, frame.pt
                    a0 = mem64[t0 + 0]
                    mem64[stack + frame.ox] = a0        // save local x
                    movi @a1, PT_F64_GRAD_H
                    invoke fm.f64_add
                    addr_stack @t0, frame.pt
                    mem64[t0 + 0] = r0
                    a0 = df
                    addr_stack @a1, frame.pt
                    invoke sdf.sdf_eval_point
                    a0 = r0
                    a1 = mem64[stack + frame.d0]
                    invoke fm.f64_sub
                    mem64[best + PtHit.nx] = r0
                    addr_stack @t0, frame.pt
                    a0 = mem64[stack + frame.ox]
                    mem64[t0 + 0] = a0

                    addr_stack @t0, frame.pt
                    a0 = mem64[t0 + 8]
                    mem64[stack + frame.oy] = a0
                    movi @a1, PT_F64_GRAD_H
                    invoke fm.f64_add
                    addr_stack @t0, frame.pt
                    mem64[t0 + 8] = r0
                    a0 = df
                    addr_stack @a1, frame.pt
                    invoke sdf.sdf_eval_point
                    a0 = r0
                    a1 = mem64[stack + frame.d0]
                    invoke fm.f64_sub
                    mem64[best + PtHit.ny] = r0
                    addr_stack @t0, frame.pt
                    a0 = mem64[stack + frame.oy]
                    mem64[t0 + 8] = a0

                    addr_stack @t0, frame.pt
                    a0 = mem64[t0 + 16]
                    mem64[stack + frame.oz] = a0
                    movi @a1, PT_F64_GRAD_H
                    invoke fm.f64_add
                    addr_stack @t0, frame.pt
                    mem64[t0 + 16] = r0
                    a0 = df
                    addr_stack @a1, frame.pt
                    invoke sdf.sdf_eval_point
                    a0 = r0
                    a1 = mem64[stack + frame.d0]
                    invoke fm.f64_sub
                    mem64[best + PtHit.nz] = r0

                    a0 = best
                    a0 += PtHit.nx
                    a1 = a0
                    invoke fm.vec3_norm
                    break
                end

                // Advance by certified safe step d0 / L_max
                a0 = mem64[stack + frame.d0]
                a1 = mem64[stack + frame.inv_l]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_add
                mem64[stack + frame.tcur] = r0

                stp += 1
            end

            r0 = mem64[stack + frame.upd]
        end
        ret
    end

// pt_sdf_trace_exit(arg0=*PtRay, arg1=*RayInstance, arg2=t_max) -> ret0=t_exit_f64
// Certified exact first boundary exit distance along a ray starting INSIDE a negative-SDF medium (traces -d(p))!
align 4
pt_sdf_trace_exit:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(pt: u8[24], tcur: u64, tmax: u64, inv_l: u64, ox: u64, oy: u64, oz: u64, inst_p: u64), align 16
            let ray @ abi.s0, df @ abi.s1, stp @ abi.s2
            ray = a0
            mem64[stack + frame.inst_p] = a1
            df = mem64[a1 + RayInstance.body_ptr]
            mem64[stack + frame.tmax] = a2
            movi @t0, PT_F64_GRAD_H
            mem64[stack + frame.tcur] = t0

            a0 = mem32[a1 + RayInstance.off_x]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.ox] = r0
            a1 = mem64[stack + frame.inst_p]
            a0 = mem32[a1 + RayInstance.off_y]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.oy] = r0
            a1 = mem64[stack + frame.inst_p]
            a0 = mem32[a1 + RayInstance.off_z]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.oz] = r0
            a1 = mem64[stack + frame.inst_p]
            a0 = mem32[a1 + RayInstance.pitch_l]
            invoke fm.f32_to_f64_bits
            a0 = r0
            movi @a1, PT_F64_ONE
            invoke fm.f64_max
            a1 = r0
            movi @a0, PT_F64_ONE
            invoke fm.f64_div
            mem64[stack + frame.inv_l] = r0

            stp = 0
            while stp <u 96 do
                a0 = mem64[stack + frame.tcur]
                a1 = mem64[stack + frame.tmax]
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    break
                end

                a0 = mem64[ray + PtRay.dx]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[ray + PtRay.ox]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.ox]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 0] = r0

                a0 = mem64[ray + PtRay.dy]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[ray + PtRay.oy]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.oy]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 8] = r0

                a0 = mem64[ray + PtRay.dz]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[ray + PtRay.oz]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.oz]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 16] = r0

                // Inverted distance d_inv = -d(p): while inside, d_inv > 0; at boundary exit, d_inv <= SDF_TOL!
                a0 = df
                addr_stack @a1, frame.pt
                invoke sdf.sdf_eval_point
                a0 = r0
                invoke fm.f64_neg
                a0 = r0
                movi @a1, PT_F64_SDF_TOL
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    break
                end

                // Recompute -d(p) / L_max step (reuse sdf_eval_point? Better: stash d_inv!)
                a0 = df
                addr_stack @a1, frame.pt
                invoke sdf.sdf_eval_point
                a0 = r0
                invoke fm.f64_neg
                a0 = r0
                a1 = mem64[stack + frame.inv_l]
                invoke fm.f64_mul
                a0 = r0
                movi @a1, PT_F64_SDF_TOL
                invoke fm.f64_max
                a0 = r0
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_add
                mem64[stack + frame.tcur] = r0
                stp += 1
            end

            r0 = mem64[stack + frame.tcur]
        end
        ret
    end

// ---- 5. Exact 3D Amanatides-Woo DDA Voxel BrickTree Intersector ----

align 4
_pt_hit_voxel:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(iidx: u64, mat_id: u64, dim: u64, pitch: u64, ox: u64, oy: u64, oz: u64, tcur: u64, tend: u64, ix: i64, iy: i64, iz: i64, sx: i64, sy: i64, sz: i64, tmx: u64, tmy: u64, tmz: u64, tdx: u64, tdy: u64, tdz: u64, last_ax: u64, upd: u64, inst_p: u64), align 16
            let ray @ abi.s0, tree @ abi.s1, best @ abi.s2, stp @ abi.s3
            ray = a0
            mem64[stack + frame.inst_p] = a1
            tree = mem64[a1 + RayInstance.body_ptr]
            mem64[stack + frame.iidx] = a2
            best = a3
            mem64[stack + frame.tcur] = a4
            mem64[stack + frame.tend] = a5
            t0 = mem32[a1 + RayInstance.mat_id]
            mem64[stack + frame.mat_id] = t0
            t0 = mem32[a1 + RayInstance.sigma_t]
            mem64[stack + frame.dim] = t0
            t0 = 0
            mem64[stack + frame.upd] = t0
            t0 = 2
            mem64[stack + frame.last_ax] = t0

            a0 = mem32[a1 + RayInstance.pitch_l]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.pitch] = r0
            a1 = mem64[stack + frame.inst_p]
            a0 = mem32[a1 + RayInstance.off_x]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.ox] = r0
            a1 = mem64[stack + frame.inst_p]
            a0 = mem32[a1 + RayInstance.off_y]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.oy] = r0
            a1 = mem64[stack + frame.inst_p]
            a0 = mem32[a1 + RayInstance.off_z]
            invoke fm.f32_to_f64_bits
            mem64[stack + frame.oz] = r0

            // Clamp t_end <= best.t
            a0 = mem64[stack + frame.tend]
            a1 = mem64[best + PtHit.t]
            invoke fm.f64_min
            mem64[stack + frame.tend] = r0

            // Start point slightly inside entry slab: p0 = (O + (tcur + 1e-5)*D - off) / pitch
            a0 = mem64[stack + frame.tcur]
            movi @a1, PT_F64_SDF_TOL
            invoke fm.f64_add
            mem64[stack + frame.tcur] = r0

            // Initialize X DDA
            a0 = mem64[ray + PtRay.dx]
            a1 = mem64[stack + frame.tcur]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[ray + PtRay.ox]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.ox]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            mem64[stack + frame.tmx] = r0           // local_fx
            a0 = r0
            invoke fm.f64_floor
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.ix] = r0

            a0 = mem64[ray + PtRay.dx]
            invoke fm.f64_abs
            a0 = r0
            movi @a1, PT_F64_EPS
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                t0 = 1
                mem64[stack + frame.sx] = t0
                movi @t0, PT_F64_INF
                mem64[stack + frame.tdx] = t0
                mem64[stack + frame.tmx] = t0
            else
                a0 = mem64[ray + PtRay.dx]
                a1 = 0
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    t0 = 1
                    mem64[stack + frame.sx] = t0
                    a0 = mem64[stack + frame.ix]
                    a0 += 1
                    invoke fm.i64_to_f64
                    a0 = r0
                    a1 = mem64[stack + frame.tmx]
                    invoke fm.f64_sub
                else
                    t0 = -1
                    mem64[stack + frame.sx] = t0
                    a0 = mem64[stack + frame.ix]
                    invoke fm.i64_to_f64
                    a1 = r0
                    a0 = mem64[stack + frame.tmx]
                    invoke fm.f64_sub
                end
                a0 = r0
                a1 = mem64[stack + frame.pitch]
                invoke fm.f64_mul
                mem64[stack + frame.tmx] = r0
                a0 = mem64[ray + PtRay.dx]
                invoke fm.f64_abs
                a1 = r0
                a0 = mem64[stack + frame.tmx]
                invoke fm.f64_div
                a0 = r0
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_add
                mem64[stack + frame.tmx] = r0

                a0 = mem64[ray + PtRay.dx]
                invoke fm.f64_abs
                a1 = r0
                a0 = mem64[stack + frame.pitch]
                invoke fm.f64_div
                mem64[stack + frame.tdx] = r0
            end

            // Initialize Y DDA
            a0 = mem64[ray + PtRay.dy]
            a1 = mem64[stack + frame.tcur]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[ray + PtRay.oy]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.oy]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            mem64[stack + frame.tmy] = r0
            a0 = r0
            invoke fm.f64_floor
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.iy] = r0

            a0 = mem64[ray + PtRay.dy]
            invoke fm.f64_abs
            a0 = r0
            movi @a1, PT_F64_EPS
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                t0 = 1
                mem64[stack + frame.sy] = t0
                movi @t0, PT_F64_INF
                mem64[stack + frame.tdy] = t0
                mem64[stack + frame.tmy] = t0
            else
                a0 = mem64[ray + PtRay.dy]
                a1 = 0
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    t0 = 1
                    mem64[stack + frame.sy] = t0
                    a0 = mem64[stack + frame.iy]
                    a0 += 1
                    invoke fm.i64_to_f64
                    a0 = r0
                    a1 = mem64[stack + frame.tmy]
                    invoke fm.f64_sub
                else
                    t0 = -1
                    mem64[stack + frame.sy] = t0
                    a0 = mem64[stack + frame.iy]
                    invoke fm.i64_to_f64
                    a1 = r0
                    a0 = mem64[stack + frame.tmy]
                    invoke fm.f64_sub
                end
                a0 = r0
                a1 = mem64[stack + frame.pitch]
                invoke fm.f64_mul
                mem64[stack + frame.tmy] = r0
                a0 = mem64[ray + PtRay.dy]
                invoke fm.f64_abs
                a1 = r0
                a0 = mem64[stack + frame.tmy]
                invoke fm.f64_div
                a0 = r0
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_add
                mem64[stack + frame.tmy] = r0

                a0 = mem64[ray + PtRay.dy]
                invoke fm.f64_abs
                a1 = r0
                a0 = mem64[stack + frame.pitch]
                invoke fm.f64_div
                mem64[stack + frame.tdy] = r0
            end

            // Initialize Z DDA
            a0 = mem64[ray + PtRay.dz]
            a1 = mem64[stack + frame.tcur]
            invoke fm.f64_mul
            a0 = r0
            a1 = mem64[ray + PtRay.oz]
            invoke fm.f64_add
            a0 = r0
            a1 = mem64[stack + frame.oz]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            mem64[stack + frame.tmz] = r0
            a0 = r0
            invoke fm.f64_floor
            a0 = r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.iz] = r0

            a0 = mem64[ray + PtRay.dz]
            invoke fm.f64_abs
            a0 = r0
            movi @a1, PT_F64_EPS
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                t0 = 1
                mem64[stack + frame.sz] = t0
                movi @t0, PT_F64_INF
                mem64[stack + frame.tdz] = t0
                mem64[stack + frame.tmz] = t0
            else
                a0 = mem64[ray + PtRay.dz]
                a1 = 0
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    t0 = 1
                    mem64[stack + frame.sz] = t0
                    a0 = mem64[stack + frame.iz]
                    a0 += 1
                    invoke fm.i64_to_f64
                    a0 = r0
                    a1 = mem64[stack + frame.tmz]
                    invoke fm.f64_sub
                else
                    t0 = -1
                    mem64[stack + frame.sz] = t0
                    a0 = mem64[stack + frame.iz]
                    invoke fm.i64_to_f64
                    a1 = r0
                    a0 = mem64[stack + frame.tmz]
                    invoke fm.f64_sub
                end
                a0 = r0
                a1 = mem64[stack + frame.pitch]
                invoke fm.f64_mul
                mem64[stack + frame.tmz] = r0
                a0 = mem64[ray + PtRay.dz]
                invoke fm.f64_abs
                a1 = r0
                a0 = mem64[stack + frame.tmz]
                invoke fm.f64_div
                a0 = r0
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_add
                mem64[stack + frame.tmz] = r0

                a0 = mem64[ray + PtRay.dz]
                invoke fm.f64_abs
                a1 = r0
                a0 = mem64[stack + frame.pitch]
                invoke fm.f64_div
                mem64[stack + frame.tdz] = r0
            end

            // Step through 3D voxel lattice (up to 128 DDA steps)
            stp = 0
            while stp <u 128 do
                a0 = mem64[stack + frame.tcur]
                a1 = mem64[stack + frame.tend]
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    break
                end

                // Check bounds [0..dim)
                a1 = mem64[stack + frame.ix]
                a2 = mem64[stack + frame.iy]
                a3 = mem64[stack + frame.iz]
                t0 = mem64[stack + frame.dim]
                if a1 >=s 0 then
                    if a1 <u t0 then
                        if a2 >=s 0 then
                            if a2 <u t0 then
                                if a3 >=s 0 then
                                    if a3 <u t0 then
                                        a0 = tree
                                        invoke bt.brick_get_voxel
                                        if r0 ~= 0 then
                                            // HIT non-empty voxel!
                                            mem32[best + PtHit.prim_id] = r0:32
                                            t0 = mem64[stack + frame.tcur]
                                            mem64[best + PtHit.t] = t0
                                            t0 = mem64[stack + frame.iidx]
                                            mem32[best + PtHit.inst_idx] = t0:32
                                            t0 = mem64[stack + frame.mat_id]
                                            mem32[best + PtHit.mat_id] = t0:32
                                            t0 = 1
                                            mem32[best + PtHit.hit] = t0:32
                                            mem64[stack + frame.upd] = t0
                                            t0 = RAY_INST_VOXEL
                                            mem32[best + PtHit.kind] = t0:32

                                            // World hit point
                                            a0 = mem64[ray + PtRay.dx]
                                            a1 = mem64[stack + frame.tcur]
                                            invoke fm.f64_mul
                                            a0 = r0
                                            a1 = mem64[ray + PtRay.ox]
                                            invoke fm.f64_add
                                            mem64[best + PtHit.px] = r0
                                            a0 = mem64[ray + PtRay.dy]
                                            a1 = mem64[stack + frame.tcur]
                                            invoke fm.f64_mul
                                            a0 = r0
                                            a1 = mem64[ray + PtRay.oy]
                                            invoke fm.f64_add
                                            mem64[best + PtHit.py] = r0
                                            a0 = mem64[ray + PtRay.dz]
                                            a1 = mem64[stack + frame.tcur]
                                            invoke fm.f64_mul
                                            a0 = r0
                                            a1 = mem64[ray + PtRay.oz]
                                            invoke fm.f64_add
                                            mem64[best + PtHit.pz] = r0

                                            // Stepped outward face normal along last_ax (-step_sign)
                                            t0 = 0
                                            mem64[best + PtHit.nx] = t0
                                            mem64[best + PtHit.ny] = t0
                                            mem64[best + PtHit.nz] = t0
                                            t0 = mem64[stack + frame.last_ax]
                                            if t0 == 0 then
                                                a0 = mem64[stack + frame.sx]
                                                if a0 >s 0 then
                                                    movi @a0, PT_F64_NEG_ONE
                                                else
                                                    movi @a0, PT_F64_ONE
                                                end
                                                mem64[best + PtHit.nx] = a0
                                            elseif t0 == 1 then
                                                a0 = mem64[stack + frame.sy]
                                                if a0 >s 0 then
                                                    movi @a0, PT_F64_NEG_ONE
                                                else
                                                    movi @a0, PT_F64_ONE
                                                end
                                                mem64[best + PtHit.ny] = a0
                                            else
                                                a0 = mem64[stack + frame.sz]
                                                if a0 >s 0 then
                                                    movi @a0, PT_F64_NEG_ONE
                                                else
                                                    movi @a0, PT_F64_ONE
                                                end
                                                mem64[best + PtHit.nz] = a0
                                            end
                                            break
                                        end
                                    end
                                end
                            end
                        end
                    end
                end

                // Advance along smallest (tmx, tmy, tmz)
                a0 = mem64[stack + frame.tmx]
                a1 = mem64[stack + frame.tmy]
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    a0 = mem64[stack + frame.tmx]
                    a1 = mem64[stack + frame.tmz]
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        t0 = mem64[stack + frame.tmx]
                        mem64[stack + frame.tcur] = t0
                        a0 = t0
                        a1 = mem64[stack + frame.tdx]
                        invoke fm.f64_add
                        mem64[stack + frame.tmx] = r0
                        t0 = mem64[stack + frame.ix]
                        a0 = mem64[stack + frame.sx]
                        t0 += a0
                        mem64[stack + frame.ix] = t0
                        t0 = 0
                        mem64[stack + frame.last_ax] = t0
                    else
                        t0 = mem64[stack + frame.tmz]
                        mem64[stack + frame.tcur] = t0
                        a0 = t0
                        a1 = mem64[stack + frame.tdz]
                        invoke fm.f64_add
                        mem64[stack + frame.tmz] = r0
                        t0 = mem64[stack + frame.iz]
                        a0 = mem64[stack + frame.sz]
                        t0 += a0
                        mem64[stack + frame.iz] = t0
                        t0 = 2
                        mem64[stack + frame.last_ax] = t0
                    end
                else
                    a0 = mem64[stack + frame.tmy]
                    a1 = mem64[stack + frame.tmz]
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        t0 = mem64[stack + frame.tmy]
                        mem64[stack + frame.tcur] = t0
                        a0 = t0
                        a1 = mem64[stack + frame.tdy]
                        invoke fm.f64_add
                        mem64[stack + frame.tmy] = r0
                        t0 = mem64[stack + frame.iy]
                        a0 = mem64[stack + frame.sy]
                        t0 += a0
                        mem64[stack + frame.iy] = t0
                        t0 = 1
                        mem64[stack + frame.last_ax] = t0
                    else
                        t0 = mem64[stack + frame.tmz]
                        mem64[stack + frame.tcur] = t0
                        a0 = t0
                        a1 = mem64[stack + frame.tdz]
                        invoke fm.f64_add
                        mem64[stack + frame.tmz] = r0
                        t0 = mem64[stack + frame.iz]
                        a0 = mem64[stack + frame.sz]
                        t0 += a0
                        mem64[stack + frame.iz] = t0
                        t0 = 2
                        mem64[stack + frame.last_ax] = t0
                    end
                end
                stp += 1
            end

            r0 = mem64[stack + frame.upd]
        end
        ret
    end

// ---- 6. Unified Mixed-Scene Closest-Hit Tracer (Tri + SDF + Voxel) ----

// pt_trace_closest(arg0=*PtScene, arg1=*PtRay, arg2=t_min, arg3=t_max, arg4=*PtHit out) -> ret0=1 hit / 0 miss
align 4
pt_trace_closest:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tmin: u64, ninst: u64, ip: u64, te: u64, tx: u64), align 16
            let sc @ abi.s0, ray @ abi.s1, outh @ abi.s2, i @ abi.s3
            sc = a0
            ray = a1
            mem64[stack + frame.tmin] = a2
            outh = a4
            mem64[stack + frame.te] = a3            // stash t_max

            a0 = outh
            a1 = PtHit.SIZE
            invoke mem.zero
            t0 = mem64[stack + frame.te]
            mem64[outh + PtHit.t] = t0

            t0 = mem32[sc + PtScene.inst_count]
            mem64[stack + frame.ninst] = t0
            i = 0
            t1 = mem64[stack + frame.ninst]
            while i <u t1 do
                a1 = i
                a1 <<= 6
                a1 += sc
                a1 += PtScene.insts
                mem64[stack + frame.ip] = a1

                a0 = ray
                a2 = mem64[stack + frame.tmin]
                a3 = mem64[outh + PtHit.t]
                invoke _pt_aabb_intersect
                mem64[stack + frame.te] = r0
                mem64[stack + frame.tx] = r1
                a0 = r0
                a1 = r1
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    a1 = mem64[stack + frame.ip]
                    t0 = mem32[a1 + RayInstance.kind]
                    if t0 == RAY_INST_TRI_MESH then
                        a0 = ray
                        a2 = i
                        a3 = outh
                        invoke _pt_hit_tri_mesh
                    elseif t0 == RAY_INST_SDF then
                        a0 = ray
                        a2 = i
                        a3 = outh
                        a4 = mem64[stack + frame.te]
                        a5 = mem64[stack + frame.tx]
                        invoke _pt_hit_sdf
                    elseif t0 == RAY_INST_VOXEL then
                        a0 = ray
                        a2 = i
                        a3 = outh
                        a4 = mem64[stack + frame.te]
                        a5 = mem64[stack + frame.tx]
                        invoke _pt_hit_voxel
                    end
                end
                i += 1
                t1 = mem64[stack + frame.ninst]
            end

            r0 = mem32[outh + PtHit.hit]
        end
        ret
    end

end
