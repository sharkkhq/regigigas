// src/l4_render/path_trace/scene_bvh.asm — Layer 4: Unified Mixed-Scene TLAS & Native Ray Intersectors
//                                          (Tri-Mesh Moller-Trumbore + Lipschitz-Certified SDF + Voxel 3D DDA)
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh,brick_tree}.asm,
//               src/l3_domain/{tape_verify,sdf/field}.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64, zero recursion!)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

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
PT_F64_HALF        = 0x3FE0000000000000  // 0.5
PT_F64_INV_EPS     = 0x39B4484CFEB26000  // 1e-30
PT_F64_INV_HUGE    = 0x46293E5939A08CEA  // +1e30
PT_F64_NEG_INV_HUGE = 0xC6293E5939A08CEA // -1e30

// ---- Precomputed Ray Inverse Direction (48 B, stack-local) ----
struct RayInv, layout=c
    ox:     u64                         // +0
    oy:     u64                         // +8
    oz:     u64                         // +16
    inv_dx: u64                         // +24
    inv_dy: u64                         // +32
    inv_dz: u64                         // +40
end
assert RayInv.SIZE == 48

// ---- Compact 32-byte Flat BVH2 Node (used for both TLAS & BLAS) ----
struct Bvh2Node, layout=c
    min_x:         u32                  // +0   f32
    min_y:         u32                  // +4   f32
    min_z:         u32                  // +8   f32
    left_or_first: u32                  // +12  count==0: left child idx (right=left+1); count>0: first prim idx
    max_x:         u32                  // +16  f32
    max_y:         u32                  // +20  f32
    max_z:         u32                  // +24  f32
    count:         u32                  // +28  0=interior, >0=leaf prim count
end
assert Bvh2Node.SIZE == 32

// ---- Per-Instance BLAS Descriptor (24 B) ----
struct BlasEntry, layout=c
    nodes_ptr:  u64                     // +0   *Bvh2Node
    order_ptr:  u64                     // +8   *u32 reordered tri indices
    node_count: u32                     // +16
    tri_count:  u32                     // +20
end
assert BlasEntry.SIZE == 24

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

// ---- Unified Mixed-Scene TLAS + BLAS Pool (4,160 B caller-owned) ----
struct PtScene, layout=c
    inst_count:  u32                    // +0
    tlas_count:  u32                    // +4   0 = unbuilt
    tlas_nodes:  u64                    // +8   *Bvh2Node
    tlas_order:  u64                    // +16  *u32
    blas_table:  u64                    // +24  *BlasEntry[PT_MAX_INSTANCES]
    bvh_pool:    u64                    // +32  single mmap_anon base
    bvh_pool_sz: u64                    // +40  mmap size for pt_scene_destroy
    _pad1:       u64[2]                 // +48..63
    insts:       u8[4096]               // +64  64 * 64 B RayInstance array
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

contract pt_scene_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract pt_scene_build_bvh
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

contract _pt_bvh2_build
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

contract _pt_ray_precompute_inv
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// _pt_aabb_intersect_inv(arg0=*RayInv, arg1=*f32 bmin3, arg2=*f32 bmax3, arg3=tmin, arg4=tmax) -> (ret0=t_enter, ret1=t_exit_or_neg1)
contract _pt_aabb_intersect_inv
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

// _pt_hit_tri_one(arg0=*PtRay, arg1=*EditMesh, arg2=tri_idx, arg3=inst_idx, arg4=mat_id, arg5=*PtHit best) -> ret0=1 updated / 0 no
contract _pt_hit_tri_one
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 896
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

// _pt_hit_tri_mesh(arg0=*PtRay, arg1=*RayInv, arg2=*RayInstance, arg3=inst_idx, arg4=*BlasEntry_or_0, arg5=*PtHit best) -> ret0=1 updated / 0 no
contract _pt_hit_tri_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2560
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
    stack_max 5632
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

// pt_scene_destroy(arg0=*PtScene) — frees BVH pool cleanly
align 4
pt_scene_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, align 16
            let sc @ abi.s0
            sc = a0
            a0 = mem64[sc + PtScene.bvh_pool]
            a1 = mem64[sc + PtScene.bvh_pool_sz]
            if a0 ~= 0 then
                if a1 ~= 0 then
                    invoke linux.munmap
                end
            end
            t0 = 0
            mem32[sc + PtScene.tlas_count] = t0:32
            mem64[sc + PtScene.tlas_nodes] = t0
            mem64[sc + PtScene.tlas_order] = t0
            mem64[sc + PtScene.blas_table] = t0
            mem64[sc + PtScene.bvh_pool] = t0
            mem64[sc + PtScene.bvh_pool_sz] = t0
        end
        ret
    end

// ---- Iterative Flat Midpoint/Centroid-Split BVH2 Builder (shared by TLAS & BLAS!) ----
// _pt_bvh2_build(arg0=*f32 prim_aabbs[prim_count*6], arg1=prim_count, arg2=leaf_max, arg3=*Bvh2Node out_nodes, arg4=*u32 out_order) -> ret0=node_count
align 4
_pt_bvh2_build:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(stk: u32[64], pcnt: u64, lmax: u64, ncnt: u64, sp: u64, nid: u64, first: u64, cnt: u64, bmin: u64[3], bmax: u64[3], cmin: u64[3], cmax: u64[3], ax: u64, best_ext: u64, mid: u64, lo: i64, hi: i64, lcnt: u64, rcnt: u64, lidx: u64, ridx: u64, ci: u64, k: u64), align 16
            let aabbs @ abi.s0, nodes @ abi.s1, order @ abi.s2, idx @ abi.s3
            aabbs = a0
            mem64[stack + frame.pcnt] = a1
            mem64[stack + frame.lmax] = a2
            nodes = a3
            order = a4

            if a1 == 0 then
                r0 = 0
            else
                // Initialize order[i] = i
                idx = 0
                t1 = mem64[stack + frame.pcnt]
                while idx <u t1 do
                    t0 = idx
                    t0 <<= 2
                    mem32[order + t0] = idx:32
                    idx += 1
                end

                // Compute root AABB over order[0..pcnt-1] and initialize root node 0
                movi @t0, PT_F64_INF
                mem64[stack + frame.bmin + 0] = t0
                mem64[stack + frame.bmin + 8] = t0
                mem64[stack + frame.bmin + 16] = t0
                a0 = t0
                invoke fm.f64_neg
                mem64[stack + frame.bmax + 0] = r0
                mem64[stack + frame.bmax + 8] = r0
                mem64[stack + frame.bmax + 16] = r0

                idx = 0
                t1 = mem64[stack + frame.pcnt]
                while idx <u t1 do
                    // prim box ptr = aabbs + idx * 24
                    t0 = idx
                    a1 = 24
                    t0 *= a1
                    t0 += aabbs
                    mem64[stack + frame.ci] = t0
                    a0 = mem32[t0 + 0]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmin + 0]
                    invoke fm.f64_min
                    mem64[stack + frame.bmin + 0] = r0
                    t0 = mem64[stack + frame.ci]
                    a0 = mem32[t0 + 4]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmin + 8]
                    invoke fm.f64_min
                    mem64[stack + frame.bmin + 8] = r0
                    t0 = mem64[stack + frame.ci]
                    a0 = mem32[t0 + 8]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmin + 16]
                    invoke fm.f64_min
                    mem64[stack + frame.bmin + 16] = r0

                    t0 = mem64[stack + frame.ci]
                    a0 = mem32[t0 + 12]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmax + 0]
                    invoke fm.f64_max
                    mem64[stack + frame.bmax + 0] = r0
                    t0 = mem64[stack + frame.ci]
                    a0 = mem32[t0 + 16]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmax + 8]
                    invoke fm.f64_max
                    mem64[stack + frame.bmax + 8] = r0
                    t0 = mem64[stack + frame.ci]
                    a0 = mem32[t0 + 20]
                    invoke fm.f32_to_f64_bits
                    a0 := r0
                    a1 = mem64[stack + frame.bmax + 16]
                    invoke fm.f64_max
                    mem64[stack + frame.bmax + 16] = r0

                    idx += 1
                    t1 = mem64[stack + frame.pcnt]
                end

                a0 = mem64[stack + frame.bmin + 0]
                invoke fm.f64_to_f32_bits
                mem32[nodes + Bvh2Node.min_x] = r0:32
                a0 = mem64[stack + frame.bmin + 8]
                invoke fm.f64_to_f32_bits
                mem32[nodes + Bvh2Node.min_y] = r0:32
                a0 = mem64[stack + frame.bmin + 16]
                invoke fm.f64_to_f32_bits
                mem32[nodes + Bvh2Node.min_z] = r0:32
                a0 = mem64[stack + frame.bmax + 0]
                invoke fm.f64_to_f32_bits
                mem32[nodes + Bvh2Node.max_x] = r0:32
                a0 = mem64[stack + frame.bmax + 8]
                invoke fm.f64_to_f32_bits
                mem32[nodes + Bvh2Node.max_y] = r0:32
                a0 = mem64[stack + frame.bmax + 16]
                invoke fm.f64_to_f32_bits
                mem32[nodes + Bvh2Node.max_z] = r0:32
                t0 = 0
                mem32[nodes + Bvh2Node.left_or_first] = t0:32
                t0 = mem64[stack + frame.pcnt]
                mem32[nodes + Bvh2Node.count] = t0:32

                t0 = 1
                mem64[stack + frame.ncnt] = t0
                mem64[stack + frame.sp] = t0
                addr_stack @t0, frame.stk
                t1 = 0
                mem32[t0 + 0] = t1:32

                // Iterative split loop
                t0 = mem64[stack + frame.sp]
                while t0 >u 0 do
                    t0 -= 1
                    mem64[stack + frame.sp] = t0
                    t0 <<= 2
                    addr_stack @t1, frame.stk
                    a0 = mem32[t1 + t0]
                    mem64[stack + frame.nid] = a0

                    // Load node[nid]
                    a0 <<= 5                        // * 32
                    a0 += nodes
                    t0 = mem32[a0 + Bvh2Node.left_or_first]
                    mem64[stack + frame.first] = t0
                    t1 = mem32[a0 + Bvh2Node.count]
                    mem64[stack + frame.cnt] = t1

                    a1 = mem64[stack + frame.lmax]
                    a2 = mem64[stack + frame.sp]
                    if t1 >u a1 then
                        if a2 <u 62 then
                            // Compute centroid*2 bounds [cmin, cmax] over order[first .. first+cnt-1]
                            movi @t0, PT_F64_INF
                            mem64[stack + frame.cmin + 0] = t0
                            mem64[stack + frame.cmin + 8] = t0
                            mem64[stack + frame.cmin + 16] = t0
                            a0 = t0
                            invoke fm.f64_neg
                            mem64[stack + frame.cmax + 0] = r0
                            mem64[stack + frame.cmax + 8] = r0
                            mem64[stack + frame.cmax + 16] = r0

                            idx = 0
                            t1 = mem64[stack + frame.cnt]
                            while idx <u t1 do
                                t0 = mem64[stack + frame.first]
                                t0 += idx
                                t0 <<= 2
                                t0 = mem32[order + t0]
                                a1 = 24
                                t0 *= a1
                                t0 += aabbs
                                mem64[stack + frame.ci] = t0

                                // X: c2 = bmin_x + bmax_x
                                a0 = mem32[t0 + 0]
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.mid] = r0
                                t0 = mem64[stack + frame.ci]
                                a0 = mem32[t0 + 12]
                                invoke fm.f32_to_f64_bits
                                a0 := r0
                                a1 = mem64[stack + frame.mid]
                                invoke fm.f64_add
                                mem64[stack + frame.mid] = r0
                                a0 := r0
                                a1 = mem64[stack + frame.cmin + 0]
                                invoke fm.f64_min
                                mem64[stack + frame.cmin + 0] = r0
                                a0 = mem64[stack + frame.mid]
                                a1 = mem64[stack + frame.cmax + 0]
                                invoke fm.f64_max
                                mem64[stack + frame.cmax + 0] = r0

                                // Y
                                t0 = mem64[stack + frame.ci]
                                a0 = mem32[t0 + 4]
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.mid] = r0
                                t0 = mem64[stack + frame.ci]
                                a0 = mem32[t0 + 16]
                                invoke fm.f32_to_f64_bits
                                a0 := r0
                                a1 = mem64[stack + frame.mid]
                                invoke fm.f64_add
                                mem64[stack + frame.mid] = r0
                                a0 := r0
                                a1 = mem64[stack + frame.cmin + 8]
                                invoke fm.f64_min
                                mem64[stack + frame.cmin + 8] = r0
                                a0 = mem64[stack + frame.mid]
                                a1 = mem64[stack + frame.cmax + 8]
                                invoke fm.f64_max
                                mem64[stack + frame.cmax + 8] = r0

                                // Z
                                t0 = mem64[stack + frame.ci]
                                a0 = mem32[t0 + 8]
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.mid] = r0
                                t0 = mem64[stack + frame.ci]
                                a0 = mem32[t0 + 20]
                                invoke fm.f32_to_f64_bits
                                a0 := r0
                                a1 = mem64[stack + frame.mid]
                                invoke fm.f64_add
                                mem64[stack + frame.mid] = r0
                                a0 := r0
                                a1 = mem64[stack + frame.cmin + 16]
                                invoke fm.f64_min
                                mem64[stack + frame.cmin + 16] = r0
                                a0 = mem64[stack + frame.mid]
                                a1 = mem64[stack + frame.cmax + 16]
                                invoke fm.f64_max
                                mem64[stack + frame.cmax + 16] = r0

                                idx += 1
                                t1 = mem64[stack + frame.cnt]
                            end

                            // Pick longest centroid axis
                            a0 = mem64[stack + frame.cmax + 0]
                            a1 = mem64[stack + frame.cmin + 0]
                            invoke fm.f64_sub
                            mem64[stack + frame.best_ext] = r0
                            t0 = 0
                            mem64[stack + frame.ax] = t0

                            a0 = mem64[stack + frame.cmax + 8]
                            a1 = mem64[stack + frame.cmin + 8]
                            invoke fm.f64_sub
                            mem64[stack + frame.mid] = r0
                            a0 := r0
                            a1 = mem64[stack + frame.best_ext]
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                t0 = mem64[stack + frame.mid]
                                mem64[stack + frame.best_ext] = t0
                                t0 = 1
                                mem64[stack + frame.ax] = t0
                            end

                            a0 = mem64[stack + frame.cmax + 16]
                            a1 = mem64[stack + frame.cmin + 16]
                            invoke fm.f64_sub
                            mem64[stack + frame.mid] = r0
                            a0 := r0
                            a1 = mem64[stack + frame.best_ext]
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                t0 = mem64[stack + frame.mid]
                                mem64[stack + frame.best_ext] = t0
                                t0 = 2
                                mem64[stack + frame.ax] = t0
                            end

                            // If best_ext > 1e-8, partition around centroid midpoint; else median split
                            a0 = mem64[stack + frame.best_ext]
                            movi @a1, PT_F64_EPS
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                t0 = mem64[stack + frame.ax]
                                t0 <<= 3
                                addr_stack @a2, frame.cmin
                                a0 = mem64[a2 + t0]
                                addr_stack @a2, frame.cmax
                                a1 = mem64[a2 + t0]
                                invoke fm.f64_add
                                a0 := r0
                                movi @a1, PT_F64_HALF
                                invoke fm.f64_mul
                                mem64[stack + frame.mid] = r0

                                // In-place partition order[first .. first+cnt-1]
                                t0 = mem64[stack + frame.first]
                                mem64[stack + frame.lo] = t0
                                t1 = t0
                                a0 = mem64[stack + frame.cnt]
                                t1 += a0
                                t1 -= 1
                                mem64[stack + frame.hi] = t1

                                while t0 <=s t1 do
                                    a0 = t0
                                    a0 <<= 2
                                    a0 = mem32[order + a0]
                                    a1 = 24
                                    a0 *= a1
                                    a0 += aabbs
                                    t1 = mem64[stack + frame.ax]
                                    t1 <<= 2
                                    a0 += t1
                                    mem64[stack + frame.ci] = a0
                                    a0 = mem32[a0 + 0]
                                    invoke fm.f32_to_f64_bits
                                    mem64[stack + frame.best_ext] = r0
                                    t1 = mem64[stack + frame.ci]
                                    a0 = mem32[t1 + 12]
                                    invoke fm.f32_to_f64_bits
                                    a0 := r0
                                    a1 = mem64[stack + frame.best_ext]
                                    invoke fm.f64_add
                                    a0 := r0
                                    a1 = mem64[stack + frame.mid]
                                    invoke fm.f64_cmp_lt
                                    if r0 ~= 0 then
                                        t0 = mem64[stack + frame.lo]
                                        t0 += 1
                                        mem64[stack + frame.lo] = t0
                                    else
                                        // Swap order[lo] and order[hi], hi -= 1
                                        t0 = mem64[stack + frame.lo]
                                        t0 <<= 2
                                        t1 = mem64[stack + frame.hi]
                                        t1 <<= 2
                                        a0 = mem32[order + t0]
                                        a1 = mem32[order + t1]
                                        mem32[order + t0] = a1:32
                                        mem32[order + t1] = a0:32
                                        t1 = mem64[stack + frame.hi]
                                        t1 -= 1
                                        mem64[stack + frame.hi] = t1
                                    end
                                    t0 = mem64[stack + frame.lo]
                                    t1 = mem64[stack + frame.hi]
                                end

                                t0 = mem64[stack + frame.lo]
                                t1 = mem64[stack + frame.first]
                                t0 -= t1
                                mem64[stack + frame.lcnt] = t0
                            else
                                t0 = 0
                                mem64[stack + frame.lcnt] = t0
                            end

                            // Fallback to median split if degenerate
                            t0 = mem64[stack + frame.lcnt]
                            t1 = mem64[stack + frame.cnt]
                            if t0 == 0 then
                                t0 = t1
                                t0 >>= 1
                                mem64[stack + frame.lcnt] = t0
                            elseif t0 == t1 then
                                t0 = t1
                                t0 >>= 1
                                mem64[stack + frame.lcnt] = t0
                            end
                            t1 -= t0
                            mem64[stack + frame.rcnt] = t1

                            // Allocate left = ncnt, right = ncnt + 1
                            t0 = mem64[stack + frame.ncnt]
                            mem64[stack + frame.lidx] = t0
                            t1 = t0
                            t1 += 1
                            mem64[stack + frame.ridx] = t1
                            t0 += 2
                            mem64[stack + frame.ncnt] = t0

                            // Mark parent nid as interior: left_or_first = lidx, count = 0
                            a0 = mem64[stack + frame.nid]
                            a0 <<= 5
                            a0 += nodes
                            t0 = mem64[stack + frame.lidx]
                            mem32[a0 + Bvh2Node.left_or_first] = t0:32
                            t0 = 0
                            mem32[a0 + Bvh2Node.count] = t0:32

                            // Initialize both children (k = 0 -> left, k = 1 -> right)
                            t0 = 0
                            mem64[stack + frame.k] = t0
                            while t0 <u 2 do
                                if t0 == 0 then
                                    a0 = mem64[stack + frame.lidx]
                                    a1 = mem64[stack + frame.first]
                                    a2 = mem64[stack + frame.lcnt]
                                else
                                    a0 = mem64[stack + frame.ridx]
                                    a1 = mem64[stack + frame.first]
                                    a2 = mem64[stack + frame.lcnt]
                                    a1 += a2
                                    a2 = mem64[stack + frame.rcnt]
                                end
                                mem64[stack + frame.lo] = a1        // child first
                                mem64[stack + frame.hi] = a2        // child cnt
                                a0 <<= 5
                                a0 += nodes
                                mem64[stack + frame.mid] = a0       // child node ptr
                                mem32[a0 + Bvh2Node.left_or_first] = a1:32
                                mem32[a0 + Bvh2Node.count] = a2:32

                                movi @t0, PT_F64_INF
                                mem64[stack + frame.bmin + 0] = t0
                                mem64[stack + frame.bmin + 8] = t0
                                mem64[stack + frame.bmin + 16] = t0
                                a0 = t0
                                invoke fm.f64_neg
                                mem64[stack + frame.bmax + 0] = r0
                                mem64[stack + frame.bmax + 8] = r0
                                mem64[stack + frame.bmax + 16] = r0

                                idx = 0
                                t1 = mem64[stack + frame.hi]
                                while idx <u t1 do
                                    t0 = mem64[stack + frame.lo]
                                    t0 += idx
                                    t0 <<= 2
                                    t0 = mem32[order + t0]
                                    a1 = 24
                                    t0 *= a1
                                    t0 += aabbs
                                    mem64[stack + frame.ci] = t0

                                    a0 = mem32[t0 + 0]
                                    invoke fm.f32_to_f64_bits
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmin + 0]
                                    invoke fm.f64_min
                                    mem64[stack + frame.bmin + 0] = r0
                                    t0 = mem64[stack + frame.ci]
                                    a0 = mem32[t0 + 4]
                                    invoke fm.f32_to_f64_bits
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmin + 8]
                                    invoke fm.f64_min
                                    mem64[stack + frame.bmin + 8] = r0
                                    t0 = mem64[stack + frame.ci]
                                    a0 = mem32[t0 + 8]
                                    invoke fm.f32_to_f64_bits
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmin + 16]
                                    invoke fm.f64_min
                                    mem64[stack + frame.bmin + 16] = r0

                                    t0 = mem64[stack + frame.ci]
                                    a0 = mem32[t0 + 12]
                                    invoke fm.f32_to_f64_bits
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmax + 0]
                                    invoke fm.f64_max
                                    mem64[stack + frame.bmax + 0] = r0
                                    t0 = mem64[stack + frame.ci]
                                    a0 = mem32[t0 + 16]
                                    invoke fm.f32_to_f64_bits
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmax + 8]
                                    invoke fm.f64_max
                                    mem64[stack + frame.bmax + 8] = r0
                                    t0 = mem64[stack + frame.ci]
                                    a0 = mem32[t0 + 20]
                                    invoke fm.f32_to_f64_bits
                                    a0 := r0
                                    a1 = mem64[stack + frame.bmax + 16]
                                    invoke fm.f64_max
                                    mem64[stack + frame.bmax + 16] = r0

                                    idx += 1
                                    t1 = mem64[stack + frame.hi]
                                end

                                a0 = mem64[stack + frame.bmin + 0]
                                invoke fm.f64_to_f32_bits
                                t1 = mem64[stack + frame.mid]
                                mem32[t1 + Bvh2Node.min_x] = r0:32
                                a0 = mem64[stack + frame.bmin + 8]
                                invoke fm.f64_to_f32_bits
                                t1 = mem64[stack + frame.mid]
                                mem32[t1 + Bvh2Node.min_y] = r0:32
                                a0 = mem64[stack + frame.bmin + 16]
                                invoke fm.f64_to_f32_bits
                                t1 = mem64[stack + frame.mid]
                                mem32[t1 + Bvh2Node.min_z] = r0:32
                                a0 = mem64[stack + frame.bmax + 0]
                                invoke fm.f64_to_f32_bits
                                t1 = mem64[stack + frame.mid]
                                mem32[t1 + Bvh2Node.max_x] = r0:32
                                a0 = mem64[stack + frame.bmax + 8]
                                invoke fm.f64_to_f32_bits
                                t1 = mem64[stack + frame.mid]
                                mem32[t1 + Bvh2Node.max_y] = r0:32
                                a0 = mem64[stack + frame.bmax + 16]
                                invoke fm.f64_to_f32_bits
                                t1 = mem64[stack + frame.mid]
                                mem32[t1 + Bvh2Node.max_z] = r0:32

                                t0 = mem64[stack + frame.k]
                                t0 += 1
                                mem64[stack + frame.k] = t0
                            end

                            // Push right then left onto workstack
                            t0 = mem64[stack + frame.sp]
                            t1 = t0
                            t1 <<= 2
                            addr_stack @a0, frame.stk
                            a1 = mem64[stack + frame.ridx]
                            mem32[a0 + t1] = a1:32
                            t0 += 1
                            t1 = t0
                            t1 <<= 2
                            a1 = mem64[stack + frame.lidx]
                            mem32[a0 + t1] = a1:32
                            t0 += 1
                            mem64[stack + frame.sp] = t0
                        end
                    end

                    t0 = mem64[stack + frame.sp]
                end

                r0 = mem64[stack + frame.ncnt]
            end
        end
        ret
    end

// pt_scene_build_bvh(arg0=*PtScene) -> ret0=REGI_OK|err
// Builds flat BVH2 TLAS (<=2 insts/leaf) + per-mesh BVH2 BLAS (<=4 tris/leaf) in a single mmap pool!
align 4
pt_scene_build_bvh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ninst: u64, total_tris: u64, max_tris: u64, pool_sz: u64, scr_p: u64, scr_sz: u64, cursor: u64, mp: u64, tc: u64, ti: u64, voff: u64, v0: u64, v1: u64, v2: u64, dst_aabb: u64), align 16
            let sc @ abi.s0, i @ abi.s1, ip @ abi.s2, pool @ abi.s3
            sc = a0

            // Free any previous BVH pool
            a0 = sc
            invoke pt_scene_destroy

            t0 = mem32[sc + PtScene.inst_count]
            mem64[stack + frame.ninst] = t0
            if t0 == 0 then
                r0 = abi0.REGI_OK
            else
                // 1. Measure total triangles across all TRI_MESH instances & max_tris for temp scratch
                t0 = 0
                mem64[stack + frame.total_tris] = t0
                t0 = mem64[stack + frame.ninst]
                mem64[stack + frame.max_tris] = t0      // at least ninst for TLAS aabbs
                i = 0
                t1 = mem64[stack + frame.ninst]
                while i <u t1 do
                    ip = i
                    ip <<= 6
                    ip += sc
                    ip += PtScene.insts
                    t0 = mem32[ip + RayInstance.kind]
                    if t0 == RAY_INST_TRI_MESH then
                        a0 = mem64[ip + RayInstance.body_ptr]
                        a1 = mem32[a0 + abi0.EditMesh.tri_count]
                        t0 = mem64[stack + frame.total_tris]
                        t0 += a1
                        mem64[stack + frame.total_tris] = t0
                        t0 = mem64[stack + frame.max_tris]
                        if a1 >u t0 then
                            mem64[stack + frame.max_tris] = a1
                        end
                    end
                    i += 1
                    t1 = mem64[stack + frame.ninst]
                end

                // 2. Allocate single persistent BVH pool:
                //    TLAS nodes (2*64*32=4096) + TLAS order (256) + BlasTable (64*24=1536) + total_tris * 68 B
                a0 = mem64[stack + frame.total_tris]
                a1 = 68
                a0 *= a1
                movi @a1, 6144
                a0 += a1
                a0 += 4095
                movi @t0, 0xFFFFFFFFFFFFF000
                a0 &= t0
                mem64[stack + frame.pool_sz] = a0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    pool = r0
                    mem64[sc + PtScene.bvh_pool] = pool
                    t0 = mem64[stack + frame.pool_sz]
                    mem64[sc + PtScene.bvh_pool_sz] = t0

                    // Partition fixed TLAS & BLAS-table header inside pool
                    mem64[sc + PtScene.tlas_nodes] = pool
                    t0 = pool
                    movi @t1, 4096
                    t0 += t1
                    mem64[sc + PtScene.tlas_order] = t0
                    t0 += 256
                    mem64[sc + PtScene.blas_table] = t0
                    movi @t1, 1536
                    t0 += t1
                    mem64[stack + frame.cursor] = t0

                    // Allocate temporary prim_aabbs scratch (max_tris * 24 B)
                    a0 = mem64[stack + frame.max_tris]
                    a1 = 24
                    a0 *= a1
                    a0 += 4095
                    movi @t0, 0xFFFFFFFFFFFFF000
                    a0 &= t0
                    if a0 == 0 then
                        a0 = 4096
                    end
                    mem64[stack + frame.scr_sz] = a0
                    a1 = sys.PROT_READ | sys.PROT_WRITE
                    invoke linux.mmap_anon
                    if r0 <s 0 then
                        a0 = sc
                        invoke pt_scene_destroy
                        r0 = abi0.REGI_ERR_OOM
                    else
                        mem64[stack + frame.scr_p] = r0

                        // 3. Build TLAS over active instances (leaf_max = 2)
                        i = 0
                        t1 = mem64[stack + frame.ninst]
                        while i <u t1 do
                            ip = i
                            ip <<= 6
                            ip += sc
                            ip += PtScene.insts
                            a0 = i
                            a1 = 24
                            a0 *= a1
                            a1 = mem64[stack + frame.scr_p]
                            a0 += a1
                            a1 = ip
                            a2 = 24
                            invoke mem.copy
                            i += 1
                            t1 = mem64[stack + frame.ninst]
                        end
                        a0 = mem64[stack + frame.scr_p]
                        a1 = mem64[stack + frame.ninst]
                        a2 = 2
                        a3 = mem64[sc + PtScene.tlas_nodes]
                        a4 = mem64[sc + PtScene.tlas_order]
                        invoke _pt_bvh2_build
                        mem32[sc + PtScene.tlas_count] = r0:32

                        // 4. Build BLAS for each RAY_INST_TRI_MESH instance (leaf_max = 4)
                        i = 0
                        t1 = mem64[stack + frame.ninst]
                        while i <u t1 do
                            ip = i
                            ip <<= 6
                            ip += sc
                            ip += PtScene.insts
                            t0 = mem32[ip + RayInstance.kind]
                            if t0 == RAY_INST_TRI_MESH then
                                a0 = mem64[ip + RayInstance.body_ptr]
                                mem64[stack + frame.mp] = a0
                                a1 = mem32[a0 + abi0.EditMesh.tri_count]
                                mem64[stack + frame.tc] = a1
                                if a1 >u 0 then
                                    // Compute f32 AABB for each triangle into scr_p
                                    t0 = 0
                                    mem64[stack + frame.ti] = t0
                                    while t0 <u a1 do
                                        a2 = t0
                                        a3 = 24
                                        a2 *= a3
                                        a3 = mem64[stack + frame.scr_p]
                                        a2 += a3
                                        mem64[stack + frame.dst_aabb] = a2

                                        t1 = t0
                                        t1 <<= 2
                                        a4 = mem64[stack + frame.mp]
                                        a0 = mem64[a4 + abi0.EditMesh.tris_i0]
                                        a0 = mem32[a0 + t1]
                                        a0 <<= 3
                                        mem64[stack + frame.v0] = a0
                                        a0 = mem64[a4 + abi0.EditMesh.tris_i1]
                                        a0 = mem32[a0 + t1]
                                        a0 <<= 3
                                        mem64[stack + frame.v1] = a0
                                        a0 = mem64[a4 + abi0.EditMesh.tris_i2]
                                        a0 = mem32[a0 + t1]
                                        a0 <<= 3
                                        mem64[stack + frame.v2] = a0

                                        // X min/max
                                        a4 = mem64[stack + frame.mp]
                                        a4 = mem64[a4 + abi0.EditMesh.verts_x]
                                        mem64[stack + frame.voff] = a4
                                        t0 = mem64[stack + frame.v0]
                                        a0 = mem64[a4 + t0]
                                        t0 = mem64[stack + frame.v1]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_min
                                        a0 := r0
                                        a4 = mem64[stack + frame.voff]
                                        t0 = mem64[stack + frame.v2]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_min
                                        a0 := r0
                                        invoke fm.f64_to_f32_bits
                                        t1 = mem64[stack + frame.dst_aabb]
                                        mem32[t1 + 0] = r0:32

                                        a4 = mem64[stack + frame.voff]
                                        t0 = mem64[stack + frame.v0]
                                        a0 = mem64[a4 + t0]
                                        t0 = mem64[stack + frame.v1]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_max
                                        a0 := r0
                                        a4 = mem64[stack + frame.voff]
                                        t0 = mem64[stack + frame.v2]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_max
                                        a0 := r0
                                        invoke fm.f64_to_f32_bits
                                        t1 = mem64[stack + frame.dst_aabb]
                                        mem32[t1 + 12] = r0:32

                                        // Y min/max
                                        a4 = mem64[stack + frame.mp]
                                        a4 = mem64[a4 + abi0.EditMesh.verts_y]
                                        mem64[stack + frame.voff] = a4
                                        t0 = mem64[stack + frame.v0]
                                        a0 = mem64[a4 + t0]
                                        t0 = mem64[stack + frame.v1]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_min
                                        a0 := r0
                                        a4 = mem64[stack + frame.voff]
                                        t0 = mem64[stack + frame.v2]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_min
                                        a0 := r0
                                        invoke fm.f64_to_f32_bits
                                        t1 = mem64[stack + frame.dst_aabb]
                                        mem32[t1 + 4] = r0:32

                                        a4 = mem64[stack + frame.voff]
                                        t0 = mem64[stack + frame.v0]
                                        a0 = mem64[a4 + t0]
                                        t0 = mem64[stack + frame.v1]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_max
                                        a0 := r0
                                        a4 = mem64[stack + frame.voff]
                                        t0 = mem64[stack + frame.v2]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_max
                                        a0 := r0
                                        invoke fm.f64_to_f32_bits
                                        t1 = mem64[stack + frame.dst_aabb]
                                        mem32[t1 + 16] = r0:32

                                        // Z min/max
                                        a4 = mem64[stack + frame.mp]
                                        a4 = mem64[a4 + abi0.EditMesh.verts_z]
                                        mem64[stack + frame.voff] = a4
                                        t0 = mem64[stack + frame.v0]
                                        a0 = mem64[a4 + t0]
                                        t0 = mem64[stack + frame.v1]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_min
                                        a0 := r0
                                        a4 = mem64[stack + frame.voff]
                                        t0 = mem64[stack + frame.v2]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_min
                                        a0 := r0
                                        invoke fm.f64_to_f32_bits
                                        t1 = mem64[stack + frame.dst_aabb]
                                        mem32[t1 + 8] = r0:32

                                        a4 = mem64[stack + frame.voff]
                                        t0 = mem64[stack + frame.v0]
                                        a0 = mem64[a4 + t0]
                                        t0 = mem64[stack + frame.v1]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_max
                                        a0 := r0
                                        a4 = mem64[stack + frame.voff]
                                        t0 = mem64[stack + frame.v2]
                                        a1 = mem64[a4 + t0]
                                        invoke fm.f64_max
                                        a0 := r0
                                        invoke fm.f64_to_f32_bits
                                        t1 = mem64[stack + frame.dst_aabb]
                                        mem32[t1 + 20] = r0:32

                                        t0 = mem64[stack + frame.ti]
                                        t0 += 1
                                        mem64[stack + frame.ti] = t0
                                        a1 = mem64[stack + frame.tc]
                                    end

                                    // Carve BLAS nodes (2*tc*32 = 64*tc) + order (4*tc) from cursor
                                    a3 = mem64[stack + frame.cursor]        // blas_nodes
                                    t0 = mem64[stack + frame.tc]
                                    t1 = t0
                                    t1 <<= 6                                // 64 * tc
                                    a4 = a3
                                    a4 += t1                                // blas_order
                                    t0 <<= 2                                // 4 * tc
                                    t1 = a4
                                    t1 += t0
                                    mem64[stack + frame.cursor] = t1

                                    // Store BlasEntry[i]
                                    t0 = i
                                    a0 = 24
                                    t0 *= a0
                                    t1 = mem64[sc + PtScene.blas_table]
                                    t0 += t1
                                    mem64[t0 + BlasEntry.nodes_ptr] = a3
                                    mem64[t0 + BlasEntry.order_ptr] = a4
                                    t1 = mem64[stack + frame.tc]
                                    mem32[t0 + BlasEntry.tri_count] = t1:32
                                    mem64[stack + frame.dst_aabb] = t0      // stash BlasEntry ptr

                                    a0 = mem64[stack + frame.scr_p]
                                    a1 = t1
                                    a2 = 4                                  // <= 4 tris/leaf
                                    invoke _pt_bvh2_build
                                    t0 = mem64[stack + frame.dst_aabb]
                                    mem32[t0 + BlasEntry.node_count] = r0:32
                                end
                            end
                            i += 1
                            t1 = mem64[stack + frame.ninst]
                        end

                        // Free temporary prim_aabbs scratch!
                        a0 = mem64[stack + frame.scr_p]
                        a1 = mem64[stack + frame.scr_sz]
                        invoke linux.munmap
                        r0 = abi0.REGI_OK
                    end
                end
            end
        end
        ret
    end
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
                a0 := r0
                a1 = mem64[stack + frame.ox]
                invoke fm.f64_add
                a0 := r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmin_x] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_min + 4]
                invoke fm.f32_to_f64_bits
                a0 := r0
                a1 = mem64[stack + frame.oy]
                invoke fm.f64_add
                a0 := r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmin_y] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_min + 8]
                invoke fm.f32_to_f64_bits
                a0 := r0
                a1 = mem64[stack + frame.oz]
                invoke fm.f64_add
                a0 := r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmin_z] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_max + 0]
                invoke fm.f32_to_f64_bits
                a0 := r0
                a1 = mem64[stack + frame.ox]
                invoke fm.f64_add
                a0 := r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_x] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_max + 4]
                invoke fm.f32_to_f64_bits
                a0 := r0
                a1 = mem64[stack + frame.oy]
                invoke fm.f64_add
                a0 := r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_y] = r0:32

                a0 = mem32[df + tv.DistanceField.bbox_max + 8]
                invoke fm.f32_to_f64_bits
                a0 := r0
                a1 = mem64[stack + frame.oz]
                invoke fm.f64_add
                a0 := r0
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
                a0 := r0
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
                a0 := r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_x] = r0:32
                a0 = mem64[stack + frame.oy]
                a1 = mem64[stack + frame.ext]
                invoke fm.f64_add
                a0 := r0
                invoke fm.f64_to_f32_bits
                mem32[ip + RayInstance.bmax_y] = r0:32
                a0 = mem64[stack + frame.oz]
                a1 = mem64[stack + frame.ext]
                invoke fm.f64_add
                a0 := r0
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

// ---- 2. Precomputed-Inverse-Direction Fast Slab AABB Intersector ----

// _pt_ray_precompute_inv(arg0=*PtRay, arg1=*RayInv)
// Computes inv_d[i] = 1/d[i] ONCE per ray, guarding |d| < 1e-30 with +-1e30!
align 4
_pt_ray_precompute_inv:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(dval: u64), align 16
            let ray @ abi.s0, rinv @ abi.s1, axi @ abi.s2
            ray = a0
            rinv = a1

            t0 = mem64[ray + PtRay.ox]
            mem64[rinv + RayInv.ox] = t0
            t0 = mem64[ray + PtRay.oy]
            mem64[rinv + RayInv.oy] = t0
            t0 = mem64[ray + PtRay.oz]
            mem64[rinv + RayInv.oz] = t0

            axi = 0
            while axi <u 3 do
                t0 = axi
                t0 <<= 3
                t0 += 24
                a0 = mem64[ray + t0]
                mem64[stack + frame.dval] = a0
                invoke fm.f64_abs
                a0 := r0
                movi @a1, PT_F64_INV_EPS
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    t0 = mem64[stack + frame.dval]
                    if t0 <s 0 then
                        movi @r0, PT_F64_NEG_INV_HUGE
                    else
                        movi @r0, PT_F64_INV_HUGE
                    end
                else
                    movi @a0, PT_F64_ONE
                    a1 = mem64[stack + frame.dval]
                    invoke fm.f64_div
                end
                t0 = axi
                t0 <<= 3
                t0 += 24
                mem64[rinv + t0] = r0
                axi += 1
            end
        end
        ret
    end

// _pt_aabb_intersect_inv(arg0=*RayInv, arg1=*f32 bmin3, arg2=*f32 bmax3, arg3=tmin, arg4=tmax) -> (ret0=t_enter, ret1=t_exit_or_neg1)
// Zero f64_div calls! Uses precomputed inv_d multiplies for both RayInstance and Bvh2Node AABBs!
align 4
_pt_aabb_intersect_inv:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tmin: u64, tmax: u64, ta: u64, tb: u64, bmaxp: u64), align 16
            let rinv @ abi.s0, bminp @ abi.s1, axi @ abi.s2, ok @ abi.s3
            rinv = a0
            bminp = a1
            mem64[stack + frame.bmaxp] = a2
            mem64[stack + frame.tmin] = a3
            mem64[stack + frame.tmax] = a4
            ok = 1

            axi = 0
            while axi <u 3 do
                t0 = axi
                t0 <<= 2
                a0 = mem32[bminp + t0]
                invoke fm.f32_to_f64_bits
                t0 = axi
                t0 <<= 3
                a0 := r0
                a1 = mem64[rinv + t0]
                invoke fm.f64_sub
                t0 = axi
                t0 <<= 3
                t0 += 24
                a0 := r0
                a1 = mem64[rinv + t0]
                invoke fm.f64_mul
                mem64[stack + frame.ta] = r0

                t0 = axi
                t0 <<= 2
                a1 = mem64[stack + frame.bmaxp]
                a0 = mem32[a1 + t0]
                invoke fm.f32_to_f64_bits
                t0 = axi
                t0 <<= 3
                a0 := r0
                a1 = mem64[rinv + t0]
                invoke fm.f64_sub
                t0 = axi
                t0 <<= 3
                t0 += 24
                a0 := r0
                a1 = mem64[rinv + t0]
                invoke fm.f64_mul
                mem64[stack + frame.tb] = r0

                a0 = mem64[stack + frame.ta]
                a1 = mem64[stack + frame.tb]
                invoke fm.f64_min
                a0 := r0
                a1 = mem64[stack + frame.tmin]
                invoke fm.f64_max
                mem64[stack + frame.tmin] = r0

                a0 = mem64[stack + frame.ta]
                a1 = mem64[stack + frame.tb]
                invoke fm.f64_max
                a0 := r0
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

// ---- 3. Exact f64 Moller-Trumbore Triangle Intersector + BVH2 BLAS Traversal ----

// _pt_hit_tri_one(arg0=*PtRay, arg1=*EditMesh, arg2=tri_idx, arg3=inst_idx, arg4=mat_id, arg5=*PtHit best) -> ret0=1 updated / 0 no
align 4
_pt_hit_tri_one:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(iidx: u64, mat_id: u64, v0: u8[24], e1: u8[24], e2: u8[24], pvec: u8[24], tvec: u8[24], qvec: u8[24], det: u64, inv_det: u64, u_b: u64, v_b: u64, th: u64, upd: u64), align 16
            let ray @ abi.s0, mp @ abi.s1, best @ abi.s2, i @ abi.s3
            ray = a0
            mp = a1
            i = a2
            mem64[stack + frame.iidx] = a3
            mem64[stack + frame.mat_id] = a4
            best = a5
            t0 = 0
            mem64[stack + frame.upd] = t0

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
            mem64[stack + frame.th] = a1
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
            a0 := r0
            invoke fm.f64_abs
            a0 := r0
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
                a0 := r0
                a1 = mem64[stack + frame.inv_det]
                invoke fm.f64_mul
                mem64[stack + frame.u_b] = r0
                a0 := r0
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
                        a0 := r0
                        a1 = mem64[stack + frame.inv_det]
                        invoke fm.f64_mul
                        mem64[stack + frame.v_b] = r0
                        a0 := r0
                        a1 = 0
                        invoke fm.f64_cmp_lt
                        if r0 == 0 then
                            a0 = mem64[stack + frame.u_b]
                            a1 = mem64[stack + frame.v_b]
                            invoke fm.f64_add
                            a0 := r0
                            movi @a1, PT_F64_ONE
                            invoke fm.f64_cmp_gt
                            if r0 == 0 then
                                // t = dot(e2, qvec) * inv_det; check 1e-5 < t < best.t
                                addr_stack @a0, frame.e2
                                addr_stack @a1, frame.qvec
                                invoke fm.vec3_dot
                                a0 := r0
                                a1 = mem64[stack + frame.inv_det]
                                invoke fm.f64_mul
                                mem64[stack + frame.th] = r0
                                a0 := r0
                                movi @a1, PT_F64_SDF_TOL
                                invoke fm.f64_cmp_gt
                                if r0 ~= 0 then
                                    a0 = mem64[stack + frame.th]
                                    a1 = mem64[best + PtHit.t]
                                    invoke fm.f64_cmp_lt
                                    if r0 ~= 0 then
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
                                        a0 := r0
                                        a1 = mem64[ray + PtRay.ox]
                                        invoke fm.f64_add
                                        mem64[best + PtHit.px] = r0
                                        a0 = mem64[ray + PtRay.dy]
                                        a1 = mem64[stack + frame.th]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        a1 = mem64[ray + PtRay.oy]
                                        invoke fm.f64_add
                                        mem64[best + PtHit.py] = r0
                                        a0 = mem64[ray + PtRay.dz]
                                        a1 = mem64[stack + frame.th]
                                        invoke fm.f64_mul
                                        a0 := r0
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

            r0 = mem64[stack + frame.upd]
        end
        ret
    end

// _pt_hit_tri_mesh(arg0=*PtRay, arg1=*RayInv, arg2=*RayInstance, arg3=inst_idx, arg4=*BlasEntry_or_0, arg5=*PtHit best) -> ret0=1 updated / 0 no
align 4
_pt_hit_tri_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(stk_id: u32[64], stk_t: u64[64], rinv: u64, iidx: u64, mat_id: u64, bnodes: u64, border: u64, sp: u64, upd: u64, lof: u64, cnt: u64, k: u64, tl_e: u64, tr_e: u64, hit_l: u64, hit_r: u64), align 16
            let ray @ abi.s0, mp @ abi.s1, best @ abi.s2, i @ abi.s3
            ray = a0
            mem64[stack + frame.rinv] = a1
            mp = mem64[a2 + RayInstance.body_ptr]
            t0 = mem32[a2 + RayInstance.mat_id]
            mem64[stack + frame.mat_id] = t0
            mem64[stack + frame.iidx] = a3
            best = a5
            t0 = 0
            mem64[stack + frame.upd] = t0

            // Check if BLAS is built for this mesh
            t0 = 0
            if a4 ~= 0 then
                t0 = mem32[a4 + BlasEntry.node_count]
            end
            if t0 == 0 then
                // Fallback linear triangle loop
                i = 0
                t1 = mem32[mp + abi0.EditMesh.tri_count]
                while i <u t1 do
                    a0 = ray
                    a1 = mp
                    a2 = i
                    a3 = mem64[stack + frame.iidx]
                    a4 = mem64[stack + frame.mat_id]
                    a5 = best
                    invoke _pt_hit_tri_one
                    if r0 ~= 0 then
                        t0 = 1
                        mem64[stack + frame.upd] = t0
                    end
                    i += 1
                    t1 = mem32[mp + abi0.EditMesh.tri_count]
                end
            else
                // Iterative 64-entry BVH2 BLAS traversal (near-child-first + t_near >= best.t pruning!)
                t0 = mem64[a4 + BlasEntry.nodes_ptr]
                mem64[stack + frame.bnodes] = t0
                t1 = mem64[a4 + BlasEntry.order_ptr]
                mem64[stack + frame.border] = t1

                // Test root node 0 AABB
                a0 = mem64[stack + frame.rinv]
                a1 = t0
                a2 = t0
                a2 += Bvh2Node.max_x
                movi @a3, PT_F64_SDF_TOL
                a4 = mem64[best + PtHit.t]
                invoke _pt_aabb_intersect_inv
                mem64[stack + frame.tl_e] = r0
                a0 := r0
                a1 := r1
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    addr_stack @t0, frame.stk_id
                    t1 = 0
                    mem32[t0 + 0] = t1:32
                    addr_stack @t0, frame.stk_t
                    t1 = mem64[stack + frame.tl_e]
                    mem64[t0 + 0] = t1
                    t0 = 1
                    mem64[stack + frame.sp] = t0

                    while t0 >u 0 do
                        t0 -= 1
                        mem64[stack + frame.sp] = t0
                        t1 = t0
                        t1 <<= 2
                        addr_stack @a0, frame.stk_id
                        i = mem32[a0 + t1]                  // node_idx
                        t1 = t0
                        t1 <<= 3
                        addr_stack @a0, frame.stk_t
                        a0 = mem64[a0 + t1]                 // node_t_near

                        // Prune if node_t_near >= best.t
                        a1 = mem64[best + PtHit.t]
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            a0 = i
                            a0 <<= 5                        // * 32 B
                            t0 = mem64[stack + frame.bnodes]
                            a0 += t0
                            t0 = mem32[a0 + Bvh2Node.left_or_first]
                            mem64[stack + frame.lof] = t0
                            t1 = mem32[a0 + Bvh2Node.count]
                            mem64[stack + frame.cnt] = t1

                            if t1 >u 0 then
                                // Leaf: test triangles order[lof .. lof+cnt-1]
                                t0 = 0
                                mem64[stack + frame.k] = t0
                                while t0 <u t1 do
                                    a2 = mem64[stack + frame.lof]
                                    a2 += t0
                                    a2 <<= 2
                                    a3 = mem64[stack + frame.border]
                                    a2 = mem32[a3 + a2]
                                    a0 = ray
                                    a1 = mp
                                    a3 = mem64[stack + frame.iidx]
                                    a4 = mem64[stack + frame.mat_id]
                                    a5 = best
                                    invoke _pt_hit_tri_one
                                    if r0 ~= 0 then
                                        t0 = 1
                                        mem64[stack + frame.upd] = t0
                                    end
                                    t0 = mem64[stack + frame.k]
                                    t0 += 1
                                    mem64[stack + frame.k] = t0
                                    t1 = mem64[stack + frame.cnt]
                                end
                            else
                                // Interior: test left (lof) & right (lof+1), push farther first so nearer pops first!
                                a1 = mem64[stack + frame.lof]
                                a1 <<= 5
                                t0 = mem64[stack + frame.bnodes]
                                a1 += t0
                                a2 = a1
                                a2 += Bvh2Node.max_x
                                a0 = mem64[stack + frame.rinv]
                                movi @a3, PT_F64_SDF_TOL
                                a4 = mem64[best + PtHit.t]
                                invoke _pt_aabb_intersect_inv
                                mem64[stack + frame.tl_e] = r0
                                a0 := r0
                                a1 := r1
                                invoke fm.f64_cmp_le
                                mem64[stack + frame.hit_l] = r0

                                a1 = mem64[stack + frame.lof]
                                a1 += 1
                                a1 <<= 5
                                t0 = mem64[stack + frame.bnodes]
                                a1 += t0
                                a2 = a1
                                a2 += Bvh2Node.max_x
                                a0 = mem64[stack + frame.rinv]
                                movi @a3, PT_F64_SDF_TOL
                                a4 = mem64[best + PtHit.t]
                                invoke _pt_aabb_intersect_inv
                                mem64[stack + frame.tr_e] = r0
                                a0 := r0
                                a1 := r1
                                invoke fm.f64_cmp_le
                                mem64[stack + frame.hit_r] = r0

                                t0 = mem64[stack + frame.hit_l]
                                t1 = mem64[stack + frame.hit_r]
                                if t0 ~= 0 then
                                    if t1 ~= 0 then
                                        // Both hit: visit nearer child first!
                                        a0 = mem64[stack + frame.tl_e]
                                        a1 = mem64[stack + frame.tr_e]
                                        invoke fm.f64_cmp_le
                                        t0 = mem64[stack + frame.sp]
                                        if r0 ~= 0 then
                                            // Push right, then left
                                            a2 = mem64[stack + frame.lof]
                                            a3 = a2
                                            a3 += 1
                                            t1 = t0
                                            t1 <<= 2
                                            addr_stack @a0, frame.stk_id
                                            mem32[a0 + t1] = a3:32
                                            t1 = t0
                                            t1 <<= 3
                                            addr_stack @a0, frame.stk_t
                                            a1 = mem64[stack + frame.tr_e]
                                            mem64[a0 + t1] = a1
                                            t0 += 1
                                            t1 = t0
                                            t1 <<= 2
                                            addr_stack @a0, frame.stk_id
                                            mem32[a0 + t1] = a2:32
                                            t1 = t0
                                            t1 <<= 3
                                            addr_stack @a0, frame.stk_t
                                            a1 = mem64[stack + frame.tl_e]
                                            mem64[a0 + t1] = a1
                                            t0 += 1
                                            mem64[stack + frame.sp] = t0
                                        else
                                            // Push left, then right
                                            a2 = mem64[stack + frame.lof]
                                            a3 = a2
                                            a3 += 1
                                            t1 = t0
                                            t1 <<= 2
                                            addr_stack @a0, frame.stk_id
                                            mem32[a0 + t1] = a2:32
                                            t1 = t0
                                            t1 <<= 3
                                            addr_stack @a0, frame.stk_t
                                            a1 = mem64[stack + frame.tl_e]
                                            mem64[a0 + t1] = a1
                                            t0 += 1
                                            t1 = t0
                                            t1 <<= 2
                                            addr_stack @a0, frame.stk_id
                                            mem32[a0 + t1] = a3:32
                                            t1 = t0
                                            t1 <<= 3
                                            addr_stack @a0, frame.stk_t
                                            a1 = mem64[stack + frame.tr_e]
                                            mem64[a0 + t1] = a1
                                            t0 += 1
                                            mem64[stack + frame.sp] = t0
                                        end
                                    else
                                        // Only left hit
                                        t0 = mem64[stack + frame.sp]
                                        t1 = t0
                                        t1 <<= 2
                                        addr_stack @a0, frame.stk_id
                                        a2 = mem64[stack + frame.lof]
                                        mem32[a0 + t1] = a2:32
                                        t1 = t0
                                        t1 <<= 3
                                        addr_stack @a0, frame.stk_t
                                        a1 = mem64[stack + frame.tl_e]
                                        mem64[a0 + t1] = a1
                                        t0 += 1
                                        mem64[stack + frame.sp] = t0
                                    end
                                elseif t1 ~= 0 then
                                    // Only right hit
                                    t0 = mem64[stack + frame.sp]
                                    t1 = t0
                                    t1 <<= 2
                                    addr_stack @a0, frame.stk_id
                                    a2 = mem64[stack + frame.lof]
                                    a2 += 1
                                    mem32[a0 + t1] = a2:32
                                    t1 = t0
                                    t1 <<= 3
                                    addr_stack @a0, frame.stk_t
                                    a1 = mem64[stack + frame.tr_e]
                                    mem64[a0 + t1] = a1
                                    t0 += 1
                                    mem64[stack + frame.sp] = t0
                                end
                            end
                        end

                        t0 = mem64[stack + frame.sp]
                    end
                end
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
            a0 := r0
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
                a0 := r0
                a1 = mem64[ray + PtRay.ox]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.ox]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 0] = r0

                a0 = mem64[ray + PtRay.dy]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[ray + PtRay.oy]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.oy]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 8] = r0

                a0 = mem64[ray + PtRay.dz]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[ray + PtRay.oz]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.oz]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 16] = r0

                a0 = df
                addr_stack @a1, frame.pt
                invoke sdf.sdf_eval_point
                mem64[stack + frame.d0] = r0

                // Hit when d <= SDF_TOL (1e-5)
                a0 := r0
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
                    a0 := r0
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
                    a0 := r0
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
                    a0 := r0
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
                a0 := r0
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

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(pt: u8[24], tcur: u64, tmax: u64, inv_l: u64, ox: u64, oy: u64, oz: u64, inst_p: u64, d_inv: u64), align 16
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
            a0 := r0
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
                a0 := r0
                a1 = mem64[ray + PtRay.ox]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.ox]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 0] = r0

                a0 = mem64[ray + PtRay.dy]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[ray + PtRay.oy]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.oy]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 8] = r0

                a0 = mem64[ray + PtRay.dz]
                a1 = mem64[stack + frame.tcur]
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[ray + PtRay.oz]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[stack + frame.oz]
                invoke fm.f64_sub
                addr_stack @t0, frame.pt
                mem64[t0 + 16] = r0

                // Inverted distance d_inv = -d(p): while inside, d_inv > 0; at boundary exit, d_inv <= SDF_TOL!
                a0 = df
                addr_stack @a1, frame.pt
                invoke sdf.sdf_eval_point
                a0 := r0
                invoke fm.f64_neg
                mem64[stack + frame.d_inv] = r0
                a0 := r0
                movi @a1, PT_F64_SDF_TOL
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    break
                end

                // Reuse stashed d_inv / L_max step (zero redundant sdf_eval_point!)
                a0 = mem64[stack + frame.d_inv]
                a1 = mem64[stack + frame.inv_l]
                invoke fm.f64_mul
                a0 := r0
                movi @a1, PT_F64_SDF_TOL
                invoke fm.f64_max
                a0 := r0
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

            // Determine which AABB entry slab (0=X, 1=Y, 2=Z) produced t_enter (tcur) for exact step-0 normal!
            // For each axis a: if |d[a]| < EPS -> err=INF; else face = (d[a] > 0 ? bmin[a] : bmax[a]), err = |O[a] + tcur*d[a] - face|
            movi @t0, PT_F64_INF
            mem64[stack + frame.tmx] = t0       // best_err
            t0 = 2
            mem64[stack + frame.last_ax] = t0
            stp = 0
            while stp <u 3 do
                t0 = stp
                t0 <<= 3
                t0 += 24
                a0 = mem64[ray + t0]
                invoke fm.f64_abs
                a0 := r0
                movi @a1, PT_F64_EPS
                invoke fm.f64_cmp_lt
                if r0 == 0 then
                    t0 = stp
                    t0 <<= 3
                    t0 += 24
                    a0 = mem64[ray + t0]
                    a1 = 0
                    invoke fm.f64_cmp_gt
                    a1 = mem64[stack + frame.inst_p]
                    t0 = stp
                    t0 <<= 2
                    if r0 == 0 then
                        t0 += 12                // bmax[stp]
                    end
                    a0 = mem32[a1 + t0]
                    invoke fm.f32_to_f64_bits
                    mem64[stack + frame.tmy] = r0   // face

                    t0 = stp
                    t0 <<= 3
                    t0 += 24
                    a0 = mem64[ray + t0]
                    a1 = mem64[stack + frame.tcur]
                    invoke fm.f64_mul
                    t0 = stp
                    t0 <<= 3
                    a0 := r0
                    a1 = mem64[ray + t0]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = mem64[stack + frame.tmy]
                    invoke fm.f64_sub
                    a0 := r0
                    invoke fm.f64_abs
                    mem64[stack + frame.tmz] = r0
                    a0 := r0
                    a1 = mem64[stack + frame.tmx]
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        t0 = mem64[stack + frame.tmz]
                        mem64[stack + frame.tmx] = t0
                        mem64[stack + frame.last_ax] = stp
                    end
                end
                stp += 1
            end

            // Start point slightly inside entry slab: p0 = (O + (tcur + 1e-5)*D - off) / pitch
            a0 = mem64[stack + frame.tcur]
            movi @a1, PT_F64_SDF_TOL
            invoke fm.f64_add
            mem64[stack + frame.tcur] = r0

            // Initialize X DDA
            a0 = mem64[ray + PtRay.dx]
            a1 = mem64[stack + frame.tcur]
            invoke fm.f64_mul
            a0 := r0
            a1 = mem64[ray + PtRay.ox]
            invoke fm.f64_add
            a0 := r0
            a1 = mem64[stack + frame.ox]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            mem64[stack + frame.tmx] = r0           // local_fx
            a0 := r0
            invoke fm.f64_floor
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.ix] = r0

            a0 = mem64[ray + PtRay.dx]
            invoke fm.f64_abs
            a0 := r0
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
                    a0 := r0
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
                a0 := r0
                a1 = mem64[stack + frame.pitch]
                invoke fm.f64_mul
                mem64[stack + frame.tmx] = r0
                a0 = mem64[ray + PtRay.dx]
                invoke fm.f64_abs
                a1 = r0
                a0 = mem64[stack + frame.tmx]
                invoke fm.f64_div
                a0 := r0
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
            a0 := r0
            a1 = mem64[ray + PtRay.oy]
            invoke fm.f64_add
            a0 := r0
            a1 = mem64[stack + frame.oy]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            mem64[stack + frame.tmy] = r0
            a0 := r0
            invoke fm.f64_floor
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.iy] = r0

            a0 = mem64[ray + PtRay.dy]
            invoke fm.f64_abs
            a0 := r0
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
                    a0 := r0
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
                a0 := r0
                a1 = mem64[stack + frame.pitch]
                invoke fm.f64_mul
                mem64[stack + frame.tmy] = r0
                a0 = mem64[ray + PtRay.dy]
                invoke fm.f64_abs
                a1 = r0
                a0 = mem64[stack + frame.tmy]
                invoke fm.f64_div
                a0 := r0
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
            a0 := r0
            a1 = mem64[ray + PtRay.oz]
            invoke fm.f64_add
            a0 := r0
            a1 = mem64[stack + frame.oz]
            invoke fm.f64_sub
            a0 := r0
            a1 = mem64[stack + frame.pitch]
            invoke fm.f64_div
            mem64[stack + frame.tmz] = r0
            a0 := r0
            invoke fm.f64_floor
            a0 := r0
            invoke fm.f64_to_i64_trunc
            mem64[stack + frame.iz] = r0

            a0 = mem64[ray + PtRay.dz]
            invoke fm.f64_abs
            a0 := r0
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
                    a0 := r0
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
                a0 := r0
                a1 = mem64[stack + frame.pitch]
                invoke fm.f64_mul
                mem64[stack + frame.tmz] = r0
                a0 = mem64[ray + PtRay.dz]
                invoke fm.f64_abs
                a1 = r0
                a0 = mem64[stack + frame.tmz]
                invoke fm.f64_div
                a0 := r0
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

            // Step through 3D voxel lattice (up to 512 DDA steps)
            stp = 0
            while stp <u 512 do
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
                                            a0 := r0
                                            a1 = mem64[ray + PtRay.ox]
                                            invoke fm.f64_add
                                            mem64[best + PtHit.px] = r0
                                            a0 = mem64[ray + PtRay.dy]
                                            a1 = mem64[stack + frame.tcur]
                                            invoke fm.f64_mul
                                            a0 := r0
                                            a1 = mem64[ray + PtRay.oy]
                                            invoke fm.f64_add
                                            mem64[best + PtHit.py] = r0
                                            a0 = mem64[ray + PtRay.dz]
                                            a1 = mem64[stack + frame.tcur]
                                            invoke fm.f64_mul
                                            a0 := r0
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

// ---- 6. Unified Mixed-Scene Closest-Hit Tracer (2-Level BVH2 TLAS+BLAS + SDF + Voxel) ----

// pt_trace_closest(arg0=*PtScene, arg1=*PtRay, arg2=t_min, arg3=t_max, arg4=*PtHit out) -> ret0=1 hit / 0 miss
align 4
pt_trace_closest:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rinv: u8[48], stk_id: u32[32], stk_t: u64[32], tmin: u64, ninst: u64, ip: u64, te: u64, tx: u64, sp: u64, lof: u64, cnt: u64, k: u64, tl_e: u64, tr_e: u64, hit_l: u64, hit_r: u64, tnodes: u64, torder: u64), align 16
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

            // Precompute ray inverse direction ONCE per ray!
            a0 = ray
            addr_stack @a1, frame.rinv
            invoke _pt_ray_precompute_inv

            t0 = mem32[sc + PtScene.tlas_count]
            if t0 == 0 then
                // Clean fallback linear instance loop (still uses precomputed inv_d AABB test!)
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

                    addr_stack @a0, frame.rinv
                    a2 = a1
                    a2 += RayInstance.bmax_x
                    a3 = mem64[stack + frame.tmin]
                    a4 = mem64[outh + PtHit.t]
                    invoke _pt_aabb_intersect_inv
                    mem64[stack + frame.te] = r0
                    mem64[stack + frame.tx] = r1
                    a0 := r0
                    a1 := r1
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        a2 = mem64[stack + frame.ip]
                        t0 = mem32[a2 + RayInstance.kind]
                        match t0
                        when RAY_INST_TRI_MESH then
                            a0 = ray
                            addr_stack @a1, frame.rinv
                            a3 = i
                            a4 = 0
                            a5 = outh
                            invoke _pt_hit_tri_mesh
                        when RAY_INST_SDF then
                            a0 = ray
                            a1 = a2
                            a2 = i
                            a3 = outh
                            a4 = mem64[stack + frame.te]
                            a5 = mem64[stack + frame.tx]
                            invoke _pt_hit_sdf
                        when RAY_INST_VOXEL then
                            a0 = ray
                            a1 = a2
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
            else
                // Iterative 32-entry BVH2 TLAS traversal (near-child-first + t_near >= best.t pruning!)
                t0 = mem64[sc + PtScene.tlas_nodes]
                mem64[stack + frame.tnodes] = t0
                t1 = mem64[sc + PtScene.tlas_order]
                mem64[stack + frame.torder] = t1

                addr_stack @a0, frame.rinv
                a1 = t0
                a2 = t0
                a2 += Bvh2Node.max_x
                a3 = mem64[stack + frame.tmin]
                a4 = mem64[outh + PtHit.t]
                invoke _pt_aabb_intersect_inv
                mem64[stack + frame.tl_e] = r0
                a0 := r0
                a1 := r1
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    addr_stack @t0, frame.stk_id
                    t1 = 0
                    mem32[t0 + 0] = t1:32
                    addr_stack @t0, frame.stk_t
                    t1 = mem64[stack + frame.tl_e]
                    mem64[t0 + 0] = t1
                    t0 = 1
                    mem64[stack + frame.sp] = t0

                    while t0 >u 0 do
                        t0 -= 1
                        mem64[stack + frame.sp] = t0
                        t1 = t0
                        t1 <<= 2
                        addr_stack @a0, frame.stk_id
                        i = mem32[a0 + t1]                  // tlas node idx
                        t1 = t0
                        t1 <<= 3
                        addr_stack @a0, frame.stk_t
                        a0 = mem64[a0 + t1]                 // node t_near

                        // Prune if node_t_near >= best.t
                        a1 = mem64[outh + PtHit.t]
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            a0 = i
                            a0 <<= 5
                            t0 = mem64[stack + frame.tnodes]
                            a0 += t0
                            t0 = mem32[a0 + Bvh2Node.left_or_first]
                            mem64[stack + frame.lof] = t0
                            t1 = mem32[a0 + Bvh2Node.count]
                            mem64[stack + frame.cnt] = t1

                            if t1 >u 0 then
                                // Leaf: test active instances torder[lof .. lof+cnt-1]
                                t0 = 0
                                mem64[stack + frame.k] = t0
                                while t0 <u t1 do
                                    a1 = mem64[stack + frame.lof]
                                    a1 += t0
                                    a1 <<= 2
                                    a2 = mem64[stack + frame.torder]
                                    i = mem32[a2 + a1]      // inst_idx
                                    a1 = i
                                    a1 <<= 6
                                    a1 += sc
                                    a1 += PtScene.insts
                                    mem64[stack + frame.ip] = a1

                                    addr_stack @a0, frame.rinv
                                    a2 = a1
                                    a2 += RayInstance.bmax_x
                                    a3 = mem64[stack + frame.tmin]
                                    a4 = mem64[outh + PtHit.t]
                                    invoke _pt_aabb_intersect_inv
                                    mem64[stack + frame.te] = r0
                                    mem64[stack + frame.tx] = r1
                                    a0 := r0
                                    a1 := r1
                                    invoke fm.f64_cmp_le
                                    if r0 ~= 0 then
                                        a2 = mem64[stack + frame.ip]
                                        t0 = mem32[a2 + RayInstance.kind]
                                        match t0
                                        when RAY_INST_TRI_MESH then
                                            a0 = ray
                                            addr_stack @a1, frame.rinv
                                            a3 = i
                                            // Pass &blas_table[i]
                                            a4 = i
                                            t0 = 24
                                            a4 *= t0
                                            t0 = mem64[sc + PtScene.blas_table]
                                            a4 += t0
                                            a5 = outh
                                            invoke _pt_hit_tri_mesh
                                        when RAY_INST_SDF then
                                            a0 = ray
                                            a1 = a2
                                            a2 = i
                                            a3 = outh
                                            a4 = mem64[stack + frame.te]
                                            a5 = mem64[stack + frame.tx]
                                            invoke _pt_hit_sdf
                                        when RAY_INST_VOXEL then
                                            a0 = ray
                                            a1 = a2
                                            a2 = i
                                            a3 = outh
                                            a4 = mem64[stack + frame.te]
                                            a5 = mem64[stack + frame.tx]
                                            invoke _pt_hit_voxel
                                        end
                                    end
                                    t0 = mem64[stack + frame.k]
                                    t0 += 1
                                    mem64[stack + frame.k] = t0
                                    t1 = mem64[stack + frame.cnt]
                                end
                            else
                                // Interior: test left (lof) & right (lof+1), visit nearer child first!
                                a1 = mem64[stack + frame.lof]
                                a1 <<= 5
                                t0 = mem64[stack + frame.tnodes]
                                a1 += t0
                                a2 = a1
                                a2 += Bvh2Node.max_x
                                addr_stack @a0, frame.rinv
                                a3 = mem64[stack + frame.tmin]
                                a4 = mem64[outh + PtHit.t]
                                invoke _pt_aabb_intersect_inv
                                mem64[stack + frame.tl_e] = r0
                                a0 := r0
                                a1 := r1
                                invoke fm.f64_cmp_le
                                mem64[stack + frame.hit_l] = r0

                                a1 = mem64[stack + frame.lof]
                                a1 += 1
                                a1 <<= 5
                                t0 = mem64[stack + frame.tnodes]
                                a1 += t0
                                a2 = a1
                                a2 += Bvh2Node.max_x
                                addr_stack @a0, frame.rinv
                                a3 = mem64[stack + frame.tmin]
                                a4 = mem64[outh + PtHit.t]
                                invoke _pt_aabb_intersect_inv
                                mem64[stack + frame.tr_e] = r0
                                a0 := r0
                                a1 := r1
                                invoke fm.f64_cmp_le
                                mem64[stack + frame.hit_r] = r0

                                t0 = mem64[stack + frame.hit_l]
                                t1 = mem64[stack + frame.hit_r]
                                if t0 ~= 0 then
                                    if t1 ~= 0 then
                                        a0 = mem64[stack + frame.tl_e]
                                        a1 = mem64[stack + frame.tr_e]
                                        invoke fm.f64_cmp_le
                                        t0 = mem64[stack + frame.sp]
                                        if r0 ~= 0 then
                                            a2 = mem64[stack + frame.lof]
                                            a3 = a2
                                            a3 += 1
                                            t1 = t0
                                            t1 <<= 2
                                            addr_stack @a0, frame.stk_id
                                            mem32[a0 + t1] = a3:32
                                            t1 = t0
                                            t1 <<= 3
                                            addr_stack @a0, frame.stk_t
                                            a1 = mem64[stack + frame.tr_e]
                                            mem64[a0 + t1] = a1
                                            t0 += 1
                                            t1 = t0
                                            t1 <<= 2
                                            addr_stack @a0, frame.stk_id
                                            mem32[a0 + t1] = a2:32
                                            t1 = t0
                                            t1 <<= 3
                                            addr_stack @a0, frame.stk_t
                                            a1 = mem64[stack + frame.tl_e]
                                            mem64[a0 + t1] = a1
                                            t0 += 1
                                            mem64[stack + frame.sp] = t0
                                        else
                                            a2 = mem64[stack + frame.lof]
                                            a3 = a2
                                            a3 += 1
                                            t1 = t0
                                            t1 <<= 2
                                            addr_stack @a0, frame.stk_id
                                            mem32[a0 + t1] = a2:32
                                            t1 = t0
                                            t1 <<= 3
                                            addr_stack @a0, frame.stk_t
                                            a1 = mem64[stack + frame.tl_e]
                                            mem64[a0 + t1] = a1
                                            t0 += 1
                                            t1 = t0
                                            t1 <<= 2
                                            addr_stack @a0, frame.stk_id
                                            mem32[a0 + t1] = a3:32
                                            t1 = t0
                                            t1 <<= 3
                                            addr_stack @a0, frame.stk_t
                                            a1 = mem64[stack + frame.tr_e]
                                            mem64[a0 + t1] = a1
                                            t0 += 1
                                            mem64[stack + frame.sp] = t0
                                        end
                                    else
                                        t0 = mem64[stack + frame.sp]
                                        t1 = t0
                                        t1 <<= 2
                                        addr_stack @a0, frame.stk_id
                                        a2 = mem64[stack + frame.lof]
                                        mem32[a0 + t1] = a2:32
                                        t1 = t0
                                        t1 <<= 3
                                        addr_stack @a0, frame.stk_t
                                        a1 = mem64[stack + frame.tl_e]
                                        mem64[a0 + t1] = a1
                                        t0 += 1
                                        mem64[stack + frame.sp] = t0
                                    end
                                elseif t1 ~= 0 then
                                    t0 = mem64[stack + frame.sp]
                                    t1 = t0
                                    t1 <<= 2
                                    addr_stack @a0, frame.stk_id
                                    a2 = mem64[stack + frame.lof]
                                    a2 += 1
                                    mem32[a0 + t1] = a2:32
                                    t1 = t0
                                    t1 <<= 3
                                    addr_stack @a0, frame.stk_t
                                    a1 = mem64[stack + frame.tr_e]
                                    mem64[a0 + t1] = a1
                                    t0 += 1
                                    mem64[stack + frame.sp] = t0
                                end
                            end
                        end

                        t0 = mem64[stack + frame.sp]
                    end
                end
            end

            r0 = mem32[outh + PtHit.hit]
        end
        ret
    end

end
