// src/l3_domain/remesh.asm — Layer 3: QEM Quadric Vertex-Clustering Mesh Decimation (Sharp-Feature Preserving)
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, src/l3_domain/sdf/to_mesh.asm,
//               std/{abi/linux,mem,os/linux}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Accumulates exact Garland-Heckbert face-plane quadrics (Qef3) per spatial cell and solves the
// Tikhonov-regularized 3x3 QEF per occupied cell so sharp creases & 90-deg corners stay crisp under decimation!

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l3_domain/sdf/to_mesh.asm" as tm
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

if_arch x86
    bits 64
end

REMESH_F64_EPS  = 0x3E112E0BE826D695        // 1e-9
REMESH_MAX_DIM  = 16                        // 16^3 = 4096 cells max (4096 * 128 B = 512 KiB)

// ---- Contracts ----

// remesh_decimate_qem(arg0=*EditMesh src, arg1=*EditMesh dst, arg2=cell_size_f64) -> ret0=REGI_OK|err
contract remesh_decimate_qem
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3072
    stack_net 0
end

region text

align 4
remesh_decimate_qem:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], v0p: u8[24], v1p: u8[24], v2p: u8[24], e1: u8[24], e2: u8[24], fn: u8[24], cmin: u8[24], cmax: u8[24], outv: u8[24], step: u64, nx: u64, ny: u64, nz: u64, vc: u64, tc: u64, buf_p: u64, buf_sz: u64, map_p: u64, vid_p: u64, ci0: u64, ci1: u64, ci2: u64, ix: u64, iy: u64, iz: u64, mat: u64), align 16
            let src @ abi.s0, dst @ abi.s1, i @ abi.s2, cell @ abi.s3
            src = a0
            dst = a1
            mem64[stack + frame.step] = a2

            t0 = mem32[src + abi0.EditMesh.mat_rgba]
            mem32[dst + abi0.EditMesh.mat_rgba] = t0:32
            t0 = mem32[src + abi0.EditMesh.mat_mr]
            mem32[dst + abi0.EditMesh.mat_mr] = t0:32
            t0 = mem32[src + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc] = t0
            t1 = mem32[src + abi0.EditMesh.tri_count]
            mem64[stack + frame.tc] = t1
            if t0 == 0 then
                r0 = abi0.REGI_OK
            else
            a0 = src
            addr_stack @a1, frame.inv
            invoke em.mesh_compute_invariants

            // Compute grid dimensions (clamped 2..16)
            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.step]
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            r0 += 1
            if r0 >u REMESH_MAX_DIM then
                r0 = REMESH_MAX_DIM
            end
            if r0 <u 2 then
                r0 = 2
            end
            mem64[stack + frame.nx] = r0

            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.step]
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            r0 += 1
            if r0 >u REMESH_MAX_DIM then
                r0 = REMESH_MAX_DIM
            end
            if r0 <u 2 then
                r0 = 2
            end
            mem64[stack + frame.ny] = r0

            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.step]
            invoke fm.f64_div
            a0 = r0
            invoke fm.f64_to_i64_trunc
            r0 += 1
            if r0 >u REMESH_MAX_DIM then
                r0 = REMESH_MAX_DIM
            end
            if r0 <u 2 then
                r0 = 2
            end
            mem64[stack + frame.nz] = r0

            // Dynamically allocate working buffer:
            //   +0..524287:          4096 * 128 B Qef3 slots (zero-initialized)
            //   +524288..540671:     4096 * 4 B cell->new_vid table (0xFFFFFFFF sentinel)
            //   +540672..buf_sz-1:   page-aligned src.vert_count * 4 B old_vid->cell_idx table
            a0 = mem64[stack + frame.vc]
            a0 <<= 2
            a0 += 4095
            movi @t0, 0xFFFFFFFFFFFFF000
            a0 &= t0
            movi @t0, 540672
            a0 += t0
            mem64[stack + frame.buf_sz] = a0
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[stack + frame.buf_p] = r0
                movi @t0, 524288
                a0 = r0
                a0 += t0
                mem64[stack + frame.vid_p] = a0
                movi @t0, 16384
                a0 += t0
                mem64[stack + frame.map_p] = a0

                // Sentinel-fill vid_p with 0xFFFFFFFF so unallocated cells never snap to vertex 0
                a0 = mem64[stack + frame.vid_p]
                a1 = 0xFF
                movi @a2, 16384
                invoke mem.set

                // 1. Assign every source vertex to its spatial cell index
                i = 0
                t1 = mem64[stack + frame.vc]
                while i <u t1 do
                    t0 = i
                    t0 <<= 3
                    a0 = mem64[src + abi0.EditMesh.verts_x]
                    a0 = mem64[a0 + t0]
                    addr_stack @a1, frame.inv
                    a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.step]
                    invoke fm.f64_div
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    if r0 <s 0 then
                        r0 = 0
                    end
                    t0 = mem64[stack + frame.nx]
                    t0 -= 1
                    if r0 >u t0 then
                        r0 = t0
                    end
                    mem64[stack + frame.ix] = r0

                    t0 = i
                    t0 <<= 3
                    a0 = mem64[src + abi0.EditMesh.verts_y]
                    a0 = mem64[a0 + t0]
                    addr_stack @a1, frame.inv
                    a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.step]
                    invoke fm.f64_div
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    if r0 <s 0 then
                        r0 = 0
                    end
                    t0 = mem64[stack + frame.ny]
                    t0 -= 1
                    if r0 >u t0 then
                        r0 = t0
                    end
                    mem64[stack + frame.iy] = r0

                    t0 = i
                    t0 <<= 3
                    a0 = mem64[src + abi0.EditMesh.verts_z]
                    a0 = mem64[a0 + t0]
                    addr_stack @a1, frame.inv
                    a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.step]
                    invoke fm.f64_div
                    a0 = r0
                    invoke fm.f64_to_i64_trunc
                    if r0 <s 0 then
                        r0 = 0
                    end
                    t0 = mem64[stack + frame.nz]
                    t0 -= 1
                    if r0 >u t0 then
                        r0 = t0
                    end

                    // cell = (iz * ny + iy) * nx + ix
                    t0 = mem64[stack + frame.ny]
                    r0 *= t0
                    t0 = mem64[stack + frame.iy]
                    r0 += t0
                    t0 = mem64[stack + frame.nx]
                    r0 *= t0
                    t0 = mem64[stack + frame.ix]
                    r0 += t0

                    t0 = i
                    t0 <<= 2
                    t1 = mem64[stack + frame.map_p]
                    mem32[t1 + t0] = r0:32

                    i += 1
                    t1 = mem64[stack + frame.vc]
                end

                // 2. Accumulate face-plane QEM quadrics into all 3 incident cells of every triangle!
                i = 0
                t1 = mem64[stack + frame.tc]
                while i <u t1 do
                    t0 = i
                    t0 <<= 2
                    a0 = mem64[src + abi0.EditMesh.tris_i0]
                    a1 = mem32[a0 + t0]
                    mem64[stack + frame.ci0] = a1
                    a0 = mem64[src + abi0.EditMesh.tris_i1]
                    a1 = mem32[a0 + t0]
                    mem64[stack + frame.ci1] = a1
                    a0 = mem64[src + abi0.EditMesh.tris_i2]
                    a1 = mem32[a0 + t0]
                    mem64[stack + frame.ci2] = a1

                    // Load v0, v1, v2
                    a2 = mem64[stack + frame.ci0]
                    a2 <<= 3
                    addr_stack @t0, frame.v0p
                    a0 = mem64[src + abi0.EditMesh.verts_x]
                    a1 = mem64[a0 + a2]
                    mem64[t0 + 0] = a1
                    a0 = mem64[src + abi0.EditMesh.verts_y]
                    a1 = mem64[a0 + a2]
                    mem64[t0 + 8] = a1
                    a0 = mem64[src + abi0.EditMesh.verts_z]
                    a1 = mem64[a0 + a2]
                    mem64[t0 + 16] = a1

                    a2 = mem64[stack + frame.ci1]
                    a2 <<= 3
                    addr_stack @t0, frame.v1p
                    a0 = mem64[src + abi0.EditMesh.verts_x]
                    a1 = mem64[a0 + a2]
                    mem64[t0 + 0] = a1
                    a0 = mem64[src + abi0.EditMesh.verts_y]
                    a1 = mem64[a0 + a2]
                    mem64[t0 + 8] = a1
                    a0 = mem64[src + abi0.EditMesh.verts_z]
                    a1 = mem64[a0 + a2]
                    mem64[t0 + 16] = a1

                    a2 = mem64[stack + frame.ci2]
                    a2 <<= 3
                    addr_stack @t0, frame.v2p
                    a0 = mem64[src + abi0.EditMesh.verts_x]
                    a1 = mem64[a0 + a2]
                    mem64[t0 + 0] = a1
                    a0 = mem64[src + abi0.EditMesh.verts_y]
                    a1 = mem64[a0 + a2]
                    mem64[t0 + 8] = a1
                    a0 = mem64[src + abi0.EditMesh.verts_z]
                    a1 = mem64[a0 + a2]
                    mem64[t0 + 16] = a1

                    // fn = normalize(cross(v1 - v0, v2 - v0))
                    addr_stack @t0, frame.v1p
                    addr_stack @t1, frame.v0p
                    a0 = mem64[t0 + 0]
                    a1 = mem64[t1 + 0]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e1
                    mem64[t0 + 0] = r0
                    addr_stack @t0, frame.v1p
                    addr_stack @t1, frame.v0p
                    a0 = mem64[t0 + 8]
                    a1 = mem64[t1 + 8]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e1
                    mem64[t0 + 8] = r0
                    addr_stack @t0, frame.v1p
                    addr_stack @t1, frame.v0p
                    a0 = mem64[t0 + 16]
                    a1 = mem64[t1 + 16]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e1
                    mem64[t0 + 16] = r0

                    addr_stack @t0, frame.v2p
                    addr_stack @t1, frame.v0p
                    a0 = mem64[t0 + 0]
                    a1 = mem64[t1 + 0]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e2
                    mem64[t0 + 0] = r0
                    addr_stack @t0, frame.v2p
                    addr_stack @t1, frame.v0p
                    a0 = mem64[t0 + 8]
                    a1 = mem64[t1 + 8]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e2
                    mem64[t0 + 8] = r0
                    addr_stack @t0, frame.v2p
                    addr_stack @t1, frame.v0p
                    a0 = mem64[t0 + 16]
                    a1 = mem64[t1 + 16]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.e2
                    mem64[t0 + 16] = r0
                    addr_stack @a0, frame.e1
                    addr_stack @a1, frame.e2
                    addr_stack @a2, frame.fn
                    invoke fm.vec3_cross
                    addr_stack @a0, frame.fn
                    addr_stack @a1, frame.fn
                    invoke fm.vec3_norm
                    a0 = r0
                    movi @a1, REMESH_F64_EPS
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        // Add plane (v0, fn) to cell(v0), (v1, fn) to cell(v1), (v2, fn) to cell(v2)
                        t0 = mem64[stack + frame.ci0]
                        t0 <<= 2
                        a0 = mem64[stack + frame.map_p]
                        a0 = mem32[a0 + t0]
                        a0 <<= 7
                        t1 = mem64[stack + frame.buf_p]
                        a0 += t1
                        addr_stack @a1, frame.v0p
                        addr_stack @a2, frame.fn
                        invoke tm.qef_add_plane

                        t0 = mem64[stack + frame.ci1]
                        t0 <<= 2
                        a0 = mem64[stack + frame.map_p]
                        a0 = mem32[a0 + t0]
                        a0 <<= 7
                        t1 = mem64[stack + frame.buf_p]
                        a0 += t1
                        addr_stack @a1, frame.v1p
                        addr_stack @a2, frame.fn
                        invoke tm.qef_add_plane

                        t0 = mem64[stack + frame.ci2]
                        t0 <<= 2
                        a0 = mem64[stack + frame.map_p]
                        a0 = mem32[a0 + t0]
                        a0 <<= 7
                        t1 = mem64[stack + frame.buf_p]
                        a0 += t1
                        addr_stack @a1, frame.v2p
                        addr_stack @a2, frame.fn
                        invoke tm.qef_add_plane
                    end

                    i += 1
                    t1 = mem64[stack + frame.tc]
                end

                // 3. Solve QEF for every occupied cell -> emit optimal vertex in dst!
                cell = 0
                t0 = 0
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.nz]
                while t0 <u t1 do
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 = r0
                    a1 = mem64[stack + frame.step]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.inv
                    a0 = r0
                    a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
                    invoke fm.f64_add
                    addr_stack @t0, frame.cmin
                    mem64[t0 + 16] = r0
                    a0 = r0
                    a1 = mem64[stack + frame.step]
                    invoke fm.f64_add
                    addr_stack @t0, frame.cmax
                    mem64[t0 + 16] = r0

                    t0 = 0
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.ny]
                    while t0 <u t1 do
                        a0 = t0
                        invoke fm.i64_to_f64
                        a0 = r0
                        a1 = mem64[stack + frame.step]
                        invoke fm.f64_mul
                        addr_stack @t0, frame.inv
                        a0 = r0
                        a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
                        invoke fm.f64_add
                        addr_stack @t0, frame.cmin
                        mem64[t0 + 8] = r0
                        a0 = r0
                        a1 = mem64[stack + frame.step]
                        invoke fm.f64_add
                        addr_stack @t0, frame.cmax
                        mem64[t0 + 8] = r0

                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.nx]
                        while t0 <u t1 do
                            a0 = cell
                            a0 <<= 7
                            a1 = mem64[stack + frame.buf_p]
                            a0 += a1
                            a1 = mem64[a0 + tm.Qef3.count]
                            if a1 >u 0 then
                                a0 = mem64[stack + frame.ix]
                                invoke fm.i64_to_f64
                                a0 = r0
                                a1 = mem64[stack + frame.step]
                                invoke fm.f64_mul
                                addr_stack @t0, frame.inv
                                a0 = r0
                                a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
                                invoke fm.f64_add
                                addr_stack @t0, frame.cmin
                                mem64[t0 + 0] = r0
                                a0 = r0
                                a1 = mem64[stack + frame.step]
                                invoke fm.f64_add
                                addr_stack @t0, frame.cmax
                                mem64[t0 + 0] = r0

                                a0 = cell
                                a0 <<= 7
                                a1 = mem64[stack + frame.buf_p]
                                a0 += a1
                                addr_stack @a1, frame.cmin
                                addr_stack @a2, frame.cmax
                                addr_stack @a3, frame.outv
                                invoke tm.qef_solve

                                addr_stack @t0, frame.outv
                                a0 = dst
                                a1 = mem64[t0 + 0]
                                a2 = mem64[t0 + 8]
                                a3 = mem64[t0 + 16]
                                invoke em.mesh_add_vert
                                t0 = cell
                                t0 <<= 2
                                t1 = mem64[stack + frame.vid_p]
                                mem32[t1 + t0] = r0:32
                            end
                            cell += 1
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

                // 4. Emit every non-degenerate decimated triangle (3 distinct cells)
                i = 0
                t1 = mem64[stack + frame.tc]
                while i <u t1 do
                    t0 = i
                    t0 <<= 2
                    a0 = mem64[src + abi0.EditMesh.tris_i0]
                    a1 = mem32[a0 + t0]
                    a1 <<= 2
                    a2 = mem64[stack + frame.map_p]
                    a1 = mem32[a2 + a1]
                    mem64[stack + frame.ci0] = a1

                    a0 = mem64[src + abi0.EditMesh.tris_i1]
                    a1 = mem32[a0 + t0]
                    a1 <<= 2
                    a1 = mem32[a2 + a1]
                    mem64[stack + frame.ci1] = a1

                    a0 = mem64[src + abi0.EditMesh.tris_i2]
                    a1 = mem32[a0 + t0]
                    a1 <<= 2
                    a1 = mem32[a2 + a1]
                    mem64[stack + frame.ci2] = a1

                    a0 = mem64[src + abi0.EditMesh.tri_tags]
                    t0 = i
                    t0 <<= 1
                    a1 = mem16[a0 + t0]
                    mem64[stack + frame.mat] = a1

                    a0 = mem64[stack + frame.ci0]
                    a1 = mem64[stack + frame.ci1]
                    a2 = mem64[stack + frame.ci2]
                    if a0 ~= a1 then
                        if a1 ~= a2 then
                            if a0 ~= a2 then
                                t0 = mem64[stack + frame.vid_p]
                                a0 <<= 2
                                a1 <<= 2
                                a2 <<= 2
                                a3 = mem32[t0 + a2]
                                a2 = mem32[t0 + a1]
                                a1 = mem32[t0 + a0]
                                movi @t1, 0xFFFFFFFF
                                if a1 ~= t1 then
                                    if a2 ~= t1 then
                                        if a3 ~= t1 then
                                            a0 = dst
                                            a4 = mem64[stack + frame.mat]
                                            invoke em.mesh_add_tri
                                        end
                                    end
                                end
                            end
                        end
                    end

                    i += 1
                    t1 = mem64[stack + frame.tc]
                end

                a0 = mem64[stack + frame.buf_p]
                a1 = mem64[stack + frame.buf_sz]
                invoke linux.munmap
                r0 = abi0.REGI_OK
            end
            end
        end
        ret
    end

end
