// src/l3_domain/uv/uv.asm — Layer 3: Smart Box-Projection UV Unwrap, Padded Shelf Packing, UDIM & MikkTSpace Tangents
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

if_arch x86
    bits 64
end

UV_F64_ZERO    = 0x0000000000000000
UV_F64_ONE     = 0x3FF0000000000000
UV_F64_NEG_ONE = 0xBFF0000000000000
UV_F64_THIRD   = 0x3FD5555555555555     // 1/3 (3-col shelf)
UV_F64_HALF    = 0x3FE0000000000000     // 1/2 (2-row shelf)
UV_F64_EPS     = 0x3E112E0BE826D695     // 1e-9

// ---- Per-Corner UV + MikkTSpace Tangent Record (56 B; 3 per triangle) ----
struct UvCorner, layout=c
    u:         u64                      // +0   f64 U in [0, 1] (or UDIM space)
    v:         u64                      // +8   f64 V
    tx:        u64                      // +16  f64 MikkTSpace unit tangent X
    ty:        u64                      // +24  f64 MikkTSpace unit tangent Y
    tz:        u64                      // +32  f64 MikkTSpace unit tangent Z
    sign:      u64                      // +40  f64 handedness (+1.0 or -1.0)
    chart_id:  u16                      // +48  0..5 chart island
    udim_tile: u16                      // +50  1001 + floor(u) + 10*floor(v)
    _pad:      u32                      // +52..55
end
assert UvCorner.SIZE == 56

// ---- Contracts ----

// uv_smart_box_unwrap(arg0=*EditMesh, arg1=*UvCorner out_3x_tris, arg2=pad_f64) -> ret0=chart_count
contract uv_smart_box_unwrap
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// uv_compute_mikktspace(arg0=*EditMesh, arg1=*UvCorner corners_3x_tris) -> ret0=valid_tri_count
contract uv_compute_mikktspace
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

region text

// ---- 1. Smart 6-Chart Box Projection + Padded 3x2 Shelf Atlas Packing + UDIM ----
align 4
uv_smart_box_unwrap:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], e1: u8[24], e2: u8[24], fn: u8[24], pad: u64, span: u64, tc: u64, chart: u64, ci: u64, vi: u64, lu: u64, lv: u64, ox: u64, oy: u64, sw: u64, sh: u64, used: u64), align 16
            let mp @ abi.s0, outc @ abi.s1, i @ abi.s2, cp @ abi.s3
            mp = a0
            outc = a1
            mem64[stack + frame.pad] = a2
            t0 = mem32[mp + abi0.EditMesh.tri_count]
            mem64[stack + frame.tc] = t0
            t0 = 0
            mem64[stack + frame.used] = t0

            a0 = mp
            addr_stack @a1, frame.inv
            invoke em.mesh_compute_invariants

            // span = max(max_x-min_x, max_y-min_y, max_z-min_z, 1e-6)
            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
            invoke fm.f64_sub
            mem64[stack + frame.span] = r0
            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.span]
            invoke fm.f64_max
            mem64[stack + frame.span] = r0
            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
            invoke fm.f64_sub
            a0 = r0
            a1 = mem64[stack + frame.span]
            invoke fm.f64_max
            a0 = r0
            movi @a1, 0x3EB0C6F7A0B5ED8D            // 1e-6
            invoke fm.f64_max
            mem64[stack + frame.span] = r0

            // Cell inner width = 1/3 - 2*pad, inner height = 1/2 - 2*pad;
            // Use uniform scale s = min(sw, sh) so square faces map to square UV charts!
            a0 = mem64[stack + frame.pad]
            movi @a1, 0x4000000000000000            // 2.0
            invoke fm.f64_mul
            mem64[stack + frame.ox] = r0            // 2*pad
            a1 = r0
            movi @a0, UV_F64_THIRD
            invoke fm.f64_sub
            mem64[stack + frame.sw] = r0
            movi @a0, UV_F64_HALF
            a1 = mem64[stack + frame.ox]
            invoke fm.f64_sub
            a1 = r0
            a0 = mem64[stack + frame.sw]
            invoke fm.f64_min
            mem64[stack + frame.sw] = r0
            mem64[stack + frame.sh] = r0

            i = 0
            t1 = mem64[stack + frame.tc]
            while i <u t1 do
                // Compute face normal fn = cross(v1-v0, v2-v0)
                t0 = i
                t0 <<= 2
                a0 = mem64[mp + abi0.EditMesh.tris_i0]
                a1 = mem32[a0 + t0]
                a1 <<= 3
                mem64[stack + frame.vi] = a1            // v0 off
                a0 = mem64[mp + abi0.EditMesh.tris_i1]
                a2 = mem32[a0 + t0]
                a2 <<= 3
                mem64[stack + frame.ci] = a2            // v1 off

                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + 0] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[stack + frame.vi]
                a2 = mem64[stack + frame.ci]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + 8] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[stack + frame.vi]
                a2 = mem64[stack + frame.ci]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + 16] = r0

                t0 = i
                t0 <<= 2
                a0 = mem64[mp + abi0.EditMesh.tris_i2]
                a2 = mem32[a0 + t0]
                a2 <<= 3
                mem64[stack + frame.ci] = a2            // v2 off

                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[stack + frame.vi]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + 0] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[stack + frame.vi]
                a2 = mem64[stack + frame.ci]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + 8] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[stack + frame.vi]
                a2 = mem64[stack + frame.ci]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + 16] = r0

                addr_stack @a0, frame.e1
                addr_stack @a1, frame.e2
                addr_stack @a2, frame.fn
                invoke fm.vec3_cross

                // Pick dominant axis chart 0..5: 0=+X, 1=-X, 2=+Y, 3=-Y, 4=+Z, 5=-Z
                addr_stack @t0, frame.fn
                a0 = mem64[t0 + 0]
                invoke fm.f64_abs
                mem64[stack + frame.lu] = r0            // |nx|
                addr_stack @t0, frame.fn
                a0 = mem64[t0 + 8]
                invoke fm.f64_abs
                mem64[stack + frame.lv] = r0            // |ny|
                addr_stack @t0, frame.fn
                a0 = mem64[t0 + 16]
                invoke fm.f64_abs
                mem64[stack + frame.ox] = r0            // |nz|

                a0 = mem64[stack + frame.lu]
                a1 = mem64[stack + frame.lv]
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = mem64[stack + frame.lu]
                    a1 = mem64[stack + frame.ox]
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        addr_stack @t0, frame.fn
                        a0 = mem64[t0 + 0]
                        a1 = 0
                        invoke fm.f64_cmp_lt
                        t0 = r0                         // 0 (+X) or 1 (-X)
                    else
                        addr_stack @t0, frame.fn
                        a0 = mem64[t0 + 16]
                        a1 = 0
                        invoke fm.f64_cmp_lt
                        t0 = r0
                        t0 += 4                         // 4 (+Z) or 5 (-Z)
                    end
                else
                    a0 = mem64[stack + frame.lv]
                    a1 = mem64[stack + frame.ox]
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        addr_stack @t0, frame.fn
                        a0 = mem64[t0 + 8]
                        a1 = 0
                        invoke fm.f64_cmp_lt
                        t0 = r0
                        t0 += 2                         // 2 (+Y) or 3 (-Y)
                    else
                        addr_stack @t0, frame.fn
                        a0 = mem64[t0 + 16]
                        a1 = 0
                        invoke fm.f64_cmp_lt
                        t0 = r0
                        t0 += 4
                    end
                end
                mem64[stack + frame.chart] = t0

                // Track bitmask of used charts (0..5)
                if t0 == 0 then
                    a0 = 1
                elseif t0 == 1 then
                    a0 = 2
                elseif t0 == 2 then
                    a0 = 4
                elseif t0 == 3 then
                    a0 = 8
                elseif t0 == 4 then
                    a0 = 16
                else
                    a0 = 32
                end
                t1 = mem64[stack + frame.used]
                t1 |= a0
                mem64[stack + frame.used] = t1

                // Shelf origin: col = chart % 3, row = chart / 3; ox = col*(1/3) + pad, oy = row*(1/2) + pad
                if t0 <u 3 then
                    a0 = t0
                    a1 = 0
                else
                    a0 = t0
                    a0 -= 3
                    a1 = 1
                end
                mem64[stack + frame.oy] = a1            // row
                invoke fm.i64_to_f64
                a0 = r0
                movi @a1, UV_F64_THIRD
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.pad]
                invoke fm.f64_add
                mem64[stack + frame.ox] = r0

                a0 = mem64[stack + frame.oy]
                invoke fm.i64_to_f64
                a0 = r0
                movi @a1, UV_F64_HALF
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.pad]
                invoke fm.f64_add
                mem64[stack + frame.oy] = r0

                // Project all 3 corners ci = 0..2 into chart's shelf box!
                t0 = 0
                mem64[stack + frame.ci] = t0
                while t0 <u 3 do
                    a0 = i
                    a0 <<= 2
                    if t0 == 0 then
                        a1 = mem64[mp + abi0.EditMesh.tris_i0]
                    elseif t0 == 1 then
                        a1 = mem64[mp + abi0.EditMesh.tris_i1]
                    else
                        a1 = mem64[mp + abi0.EditMesh.tris_i2]
                    end
                    a1 = mem32[a1 + a0]
                    a1 <<= 3
                    mem64[stack + frame.vi] = a1

                    t0 = mem64[stack + frame.chart]
                    if t0 <u 2 then
                        // X-dominant -> project (y, z)
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a1]
                        addr_stack @t1, frame.inv
                        a1 = mem64[t1 + abi0.MeshInvariants.bbox_min_y]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[stack + frame.span]
                        invoke fm.f64_div
                        mem64[stack + frame.lu] = r0

                        a1 = mem64[stack + frame.vi]
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a1]
                        addr_stack @t1, frame.inv
                        a1 = mem64[t1 + abi0.MeshInvariants.bbox_min_z]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[stack + frame.span]
                        invoke fm.f64_div
                        mem64[stack + frame.lv] = r0
                    elseif t0 <u 4 then
                        // Y-dominant -> project (x, z)
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a1]
                        addr_stack @t1, frame.inv
                        a1 = mem64[t1 + abi0.MeshInvariants.bbox_min_x]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[stack + frame.span]
                        invoke fm.f64_div
                        mem64[stack + frame.lu] = r0

                        a1 = mem64[stack + frame.vi]
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + a1]
                        addr_stack @t1, frame.inv
                        a1 = mem64[t1 + abi0.MeshInvariants.bbox_min_z]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[stack + frame.span]
                        invoke fm.f64_div
                        mem64[stack + frame.lv] = r0
                    else
                        // Z-dominant -> project (x, y)
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + a1]
                        addr_stack @t1, frame.inv
                        a1 = mem64[t1 + abi0.MeshInvariants.bbox_min_x]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[stack + frame.span]
                        invoke fm.f64_div
                        mem64[stack + frame.lu] = r0

                        a1 = mem64[stack + frame.vi]
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + a1]
                        addr_stack @t1, frame.inv
                        a1 = mem64[t1 + abi0.MeshInvariants.bbox_min_y]
                        invoke fm.f64_sub
                        a0 = r0
                        a1 = mem64[stack + frame.span]
                        invoke fm.f64_div
                        mem64[stack + frame.lv] = r0
                    end

                    // Corner output ptr: cp = outc + (i*3 + ci) * 56
                    cp = i
                    a0 = 3
                    cp *= a0
                    a0 = mem64[stack + frame.ci]
                    cp += a0
                    a0 = UvCorner.SIZE
                    cp *= a0
                    cp += outc

                    a0 = mem64[stack + frame.lu]
                    a1 = mem64[stack + frame.sw]
                    invoke fm.f64_mul
                    a0 = r0
                    a1 = mem64[stack + frame.ox]
                    invoke fm.f64_add
                    mem64[cp + UvCorner.u] = r0

                    a0 = mem64[stack + frame.lv]
                    a1 = mem64[stack + frame.sh]
                    invoke fm.f64_mul
                    a0 = r0
                    a1 = mem64[stack + frame.oy]
                    invoke fm.f64_add
                    mem64[cp + UvCorner.v] = r0

                    t0 = mem64[stack + frame.chart]
                    mem16[cp + UvCorner.chart_id] = t0
                    movi @t0, 1001                      // UDIM 1001
                    mem16[cp + UvCorner.udim_tile] = t0

                    t0 = mem64[stack + frame.ci]
                    t0 += 1
                    mem64[stack + frame.ci] = t0
                end

                i += 1
                t1 = mem64[stack + frame.tc]
            end

            // Popcount of used 6-bit chart mask
            r0 = 0
            t0 = mem64[stack + frame.used]
            i = 0
            while i <u 6 do
                t1 = t0
                t1 &= 1
                r0 += t1
                t0 >>= 1
                i += 1
            end
        end
        ret
    end

// ---- 2. Exact MikkTSpace Per-Corner Tangents (Smooth Vertex Normals + Angle-Weighted Handedness-Matched Averaging + Gram-Schmidt) ----
align 4
uv_compute_mikktspace:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(e1: u8[24], e2: u8[24], e3: u8[24], fn: u8[24], vt: u8[24], vb: u8[24], nct: u8[24], tri_v: u8[24], angs: u8[24], tc: u64, vc: u64, vi0: u64, vi1: u64, vi2: u64, du1: u64, dv1: u64, du2: u64, dv2: u64, inv_d: u64, ndt: u64, sgn: u64, vcnt: u64, area2: u64, acc_p: u64, acc_sz: u64, kk: u64, toff: u64, vptr: u64, cptr: u64), align 16
            let mp @ abi.s0, crn @ abi.s1, i @ abi.s2, c0 @ abi.s3
            mp = a0
            crn = a1
            t0 = mem32[mp + abi0.EditMesh.tri_count]
            mem64[stack + frame.tc] = t0
            t0 = mem32[mp + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc] = t0
            t0 = 0
            mem64[stack + frame.vcnt] = t0
            mem64[stack + frame.acc_p] = t0

            // Allocate O(V) vertex accumulation buffer: vc * 72 B (N[3], T_pos[3], T_neg[3])
            a0 = mem64[stack + frame.vc]
            if a0 >u 0 then
                t0 = 72
                a0 *= t0
                a0 += 4095
                movi @t0, 0xFFFFFFFFFFFFF000
                a0 &= t0
                mem64[stack + frame.acc_sz] = a0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 >=s 0 then
                    mem64[stack + frame.acc_p] = r0
                end
            end

            // Pass 1: Per-triangle face normals, corner angles, raw tangents + handedness, accumulate into acc_p
            i = 0
            t1 = mem64[stack + frame.tc]
            while i <u t1 do
                // Base corner pointer c0 = crn + (i * 3) * 56
                c0 = i
                a0 = 168                            // 3 * 56
                c0 *= a0
                c0 += crn

                // Load vertex indices & byte offsets vi0, vi1, vi2
                t0 = i
                t0 <<= 2
                a0 = mem64[mp + abi0.EditMesh.tris_i0]
                a1 = mem32[a0 + t0]
                addr_stack @a2, frame.tri_v
                mem64[a2 + 0] = a1
                a1 <<= 3
                mem64[stack + frame.vi0] = a1
                a0 = mem64[mp + abi0.EditMesh.tris_i1]
                a1 = mem32[a0 + t0]
                mem64[a2 + 8] = a1
                a1 <<= 3
                mem64[stack + frame.vi1] = a1
                a0 = mem64[mp + abi0.EditMesh.tris_i2]
                a1 = mem32[a0 + t0]
                mem64[a2 + 16] = a1
                a1 <<= 3
                mem64[stack + frame.vi2] = a1

                // e1 = v1 - v0, e2 = v2 - v0, e3 = v2 - v1 = e2 - e1
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[stack + frame.vi0]
                a2 = mem64[stack + frame.vi1]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + 0] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[stack + frame.vi0]
                a2 = mem64[stack + frame.vi1]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + 8] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[stack + frame.vi0]
                a2 = mem64[stack + frame.vi1]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + 16] = r0

                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[stack + frame.vi0]
                a2 = mem64[stack + frame.vi2]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + 0] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[stack + frame.vi0]
                a2 = mem64[stack + frame.vi2]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + 8] = r0
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[stack + frame.vi0]
                a2 = mem64[stack + frame.vi2]
                a1 = mem64[a0 + a1]
                a0 = mem64[a0 + a2]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + 16] = r0

                addr_stack @a0, frame.e3
                addr_stack @a1, frame.e2
                addr_stack @a2, frame.e1
                invoke fm.vec3_sub

                // Area-weighted face normal fn = cross(e1, e2); accumulate into per-vertex smooth normal
                addr_stack @a0, frame.e1
                addr_stack @a1, frame.e2
                addr_stack @a2, frame.fn
                invoke fm.vec3_cross

                t0 = mem64[stack + frame.acc_p]
                if t0 ~= 0 then
                    t0 = 0
                    mem64[stack + frame.kk] = t0
                    while t0 <u 24 do
                        addr_stack @a2, frame.tri_v
                        a2 = mem64[a2 + t0]
                        t1 = 72
                        a2 *= t1
                        t1 = mem64[stack + frame.acc_p]
                        a2 += t1
                        mem64[stack + frame.vptr] = a2

                        a0 = mem64[a2 + 0]
                        addr_stack @t1, frame.fn
                        a1 = mem64[t1 + 0]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.vptr]
                        mem64[a2 + 0] = r0

                        a0 = mem64[a2 + 8]
                        addr_stack @t1, frame.fn
                        a1 = mem64[t1 + 8]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.vptr]
                        mem64[a2 + 8] = r0

                        a0 = mem64[a2 + 16]
                        addr_stack @t1, frame.fn
                        a1 = mem64[t1 + 16]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.vptr]
                        mem64[a2 + 16] = r0

                        t0 = mem64[stack + frame.kk]
                        t0 += 8
                        mem64[stack + frame.kk] = t0
                    end
                end

                // Unit geometric normal fn = normalize(fn); area2 = ||cross(e1, e2)||
                addr_stack @a0, frame.fn
                addr_stack @a1, frame.fn
                invoke fm.vec3_norm
                mem64[stack + frame.area2] = r0

                // Corner interior angles: ang0 = atan2(area2, dot(e1,e2)), ang1 = atan2(area2, -dot(e1,e3)), ang2 = atan2(area2, dot(e2,e3))
                addr_stack @a0, frame.e1
                addr_stack @a1, frame.e2
                invoke fm.vec3_dot
                a1 = r0
                a0 = mem64[stack + frame.area2]
                invoke fm.f64_atan2
                addr_stack @t0, frame.angs
                mem64[t0 + 0] = r0

                addr_stack @a0, frame.e1
                addr_stack @a1, frame.e3
                invoke fm.vec3_dot
                a0 = r0
                invoke fm.f64_neg
                a1 = r0
                a0 = mem64[stack + frame.area2]
                invoke fm.f64_atan2
                addr_stack @t0, frame.angs
                mem64[t0 + 8] = r0

                addr_stack @a0, frame.e2
                addr_stack @a1, frame.e3
                invoke fm.vec3_dot
                a1 = r0
                a0 = mem64[stack + frame.area2]
                invoke fm.f64_atan2
                addr_stack @t0, frame.angs
                mem64[t0 + 16] = r0

                // du1 = u1 - u0, dv1 = v1 - v0, du2 = u2 - u0, dv2 = v2 - v0
                a0 = mem64[c0 + 56 + UvCorner.u]
                a1 = mem64[c0 + UvCorner.u]
                invoke fm.f64_sub
                mem64[stack + frame.du1] = r0
                a0 = mem64[c0 + 56 + UvCorner.v]
                a1 = mem64[c0 + UvCorner.v]
                invoke fm.f64_sub
                mem64[stack + frame.dv1] = r0
                a0 = mem64[c0 + 112 + UvCorner.u]
                a1 = mem64[c0 + UvCorner.u]
                invoke fm.f64_sub
                mem64[stack + frame.du2] = r0
                a0 = mem64[c0 + 112 + UvCorner.v]
                a1 = mem64[c0 + UvCorner.v]
                invoke fm.f64_sub
                mem64[stack + frame.dv2] = r0

                // det = du1*dv2 - du2*dv1
                a0 = mem64[stack + frame.du1]
                a1 = mem64[stack + frame.dv2]
                invoke fm.f64_mul
                mem64[stack + frame.inv_d] = r0
                a0 = mem64[stack + frame.du2]
                a1 = mem64[stack + frame.dv1]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.inv_d]
                invoke fm.f64_sub
                mem64[stack + frame.inv_d] = r0

                a0 = r0
                invoke fm.f64_abs
                a0 = r0
                movi @a1, UV_F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    movi @a0, UV_F64_ONE
                    a1 = mem64[stack + frame.inv_d]
                    invoke fm.f64_div
                    mem64[stack + frame.inv_d] = r0

                    // T = (dv2*e1 - dv1*e2) * inv_d; B = (du1*e2 - du2*e1) * inv_d
                    // X
                    addr_stack @t0, frame.e1
                    a0 = mem64[t0 + 0]
                    a1 = mem64[stack + frame.dv2]
                    invoke fm.f64_mul
                    mem64[stack + frame.ndt] = r0
                    addr_stack @t0, frame.e2
                    a0 = mem64[t0 + 0]
                    a1 = mem64[stack + frame.dv1]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.ndt]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.inv_d]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.vt
                    mem64[t0 + 0] = r0

                    addr_stack @t0, frame.e2
                    a0 = mem64[t0 + 0]
                    a1 = mem64[stack + frame.du1]
                    invoke fm.f64_mul
                    mem64[stack + frame.ndt] = r0
                    addr_stack @t0, frame.e1
                    a0 = mem64[t0 + 0]
                    a1 = mem64[stack + frame.du2]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.ndt]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.inv_d]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.vb
                    mem64[t0 + 0] = r0

                    // Y
                    addr_stack @t0, frame.e1
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.dv2]
                    invoke fm.f64_mul
                    mem64[stack + frame.ndt] = r0
                    addr_stack @t0, frame.e2
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.dv1]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.ndt]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.inv_d]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.vt
                    mem64[t0 + 8] = r0

                    addr_stack @t0, frame.e2
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.du1]
                    invoke fm.f64_mul
                    mem64[stack + frame.ndt] = r0
                    addr_stack @t0, frame.e1
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.du2]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.ndt]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.inv_d]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.vb
                    mem64[t0 + 8] = r0

                    // Z
                    addr_stack @t0, frame.e1
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.dv2]
                    invoke fm.f64_mul
                    mem64[stack + frame.ndt] = r0
                    addr_stack @t0, frame.e2
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.dv1]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.ndt]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.inv_d]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.vt
                    mem64[t0 + 16] = r0

                    addr_stack @t0, frame.e2
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.du1]
                    invoke fm.f64_mul
                    mem64[stack + frame.ndt] = r0
                    addr_stack @t0, frame.e1
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.du2]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.ndt]
                    invoke fm.f64_sub
                    a0 = r0
                    a1 = mem64[stack + frame.inv_d]
                    invoke fm.f64_mul
                    addr_stack @t0, frame.vb
                    mem64[t0 + 16] = r0

                    // Gram-Schmidt orthogonalize face tangent T against face normal N
                    addr_stack @a0, frame.fn
                    addr_stack @a1, frame.vt
                    invoke fm.vec3_dot
                    mem64[stack + frame.ndt] = r0

                    addr_stack @t0, frame.fn
                    a0 = mem64[t0 + 0]
                    a1 = mem64[stack + frame.ndt]
                    invoke fm.f64_mul
                    a1 = r0
                    addr_stack @t0, frame.vt
                    a0 = mem64[t0 + 0]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.vt
                    mem64[t0 + 0] = r0

                    addr_stack @t0, frame.fn
                    a0 = mem64[t0 + 8]
                    a1 = mem64[stack + frame.ndt]
                    invoke fm.f64_mul
                    a1 = r0
                    addr_stack @t0, frame.vt
                    a0 = mem64[t0 + 8]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.vt
                    mem64[t0 + 8] = r0

                    addr_stack @t0, frame.fn
                    a0 = mem64[t0 + 16]
                    a1 = mem64[stack + frame.ndt]
                    invoke fm.f64_mul
                    a1 = r0
                    addr_stack @t0, frame.vt
                    a0 = mem64[t0 + 16]
                    invoke fm.f64_sub
                    addr_stack @t0, frame.vt
                    mem64[t0 + 16] = r0

                    addr_stack @a0, frame.vt
                    addr_stack @a1, frame.vt
                    invoke fm.vec3_norm

                    // Exact MikkTSpace handedness sign: dot(cross(N, T), B) < 0 ? -1.0 : +1.0!
                    addr_stack @a0, frame.fn
                    addr_stack @a1, frame.vt
                    addr_stack @a2, frame.nct
                    invoke fm.vec3_cross
                    addr_stack @a0, frame.nct
                    addr_stack @a1, frame.vb
                    invoke fm.vec3_dot
                    a0 = r0
                    a1 = 0
                    invoke fm.f64_cmp_lt
                    if r0 ~= 0 then
                        movi @t0, UV_F64_NEG_ONE
                        t1 = 48
                    else
                        movi @t0, UV_F64_ONE
                        t1 = 24
                    end
                    mem64[stack + frame.sgn] = t0
                    mem64[stack + frame.toff] = t1

                    // Accumulate angle-weighted tangent into vertex slot matching handedness sign
                    t0 = mem64[stack + frame.acc_p]
                    if t0 ~= 0 then
                        t0 = 0
                        mem64[stack + frame.kk] = t0
                        while t0 <u 24 do
                            addr_stack @a2, frame.tri_v
                            a2 = mem64[a2 + t0]
                            t1 = 72
                            a2 *= t1
                            t1 = mem64[stack + frame.acc_p]
                            a2 += t1
                            t1 = mem64[stack + frame.toff]
                            a2 += t1
                            mem64[stack + frame.vptr] = a2

                            addr_stack @a2, frame.angs
                            a1 = mem64[a2 + t0]
                            mem64[stack + frame.ndt] = a1        // corner angle weight

                            addr_stack @t1, frame.vt
                            a0 = mem64[t1 + 0]
                            invoke fm.f64_mul
                            a2 = mem64[stack + frame.vptr]
                            a0 = r0
                            a1 = mem64[a2 + 0]
                            invoke fm.f64_add
                            a2 = mem64[stack + frame.vptr]
                            mem64[a2 + 0] = r0

                            addr_stack @t1, frame.vt
                            a0 = mem64[t1 + 8]
                            a1 = mem64[stack + frame.ndt]
                            invoke fm.f64_mul
                            a2 = mem64[stack + frame.vptr]
                            a0 = r0
                            a1 = mem64[a2 + 8]
                            invoke fm.f64_add
                            a2 = mem64[stack + frame.vptr]
                            mem64[a2 + 8] = r0

                            addr_stack @t1, frame.vt
                            a0 = mem64[t1 + 16]
                            a1 = mem64[stack + frame.ndt]
                            invoke fm.f64_mul
                            a2 = mem64[stack + frame.vptr]
                            a0 = r0
                            a1 = mem64[a2 + 16]
                            invoke fm.f64_add
                            a2 = mem64[stack + frame.vptr]
                            mem64[a2 + 16] = r0

                            t0 = mem64[stack + frame.kk]
                            t0 += 8
                            mem64[stack + frame.kk] = t0
                        end
                    end

                    t0 = mem64[stack + frame.vcnt]
                    t0 += 1
                    mem64[stack + frame.vcnt] = t0
                else
                    // Degenerate UV fallback: T = (1, 0, 0), sign = +1.0
                    addr_stack @t0, frame.vt
                    movi @a0, UV_F64_ONE
                    mem64[t0 + 0] = a0
                    a0 = 0
                    mem64[t0 + 8] = a0
                    mem64[t0 + 16] = a0
                    movi @a0, UV_F64_ONE
                    mem64[stack + frame.sgn] = a0
                end

                // Write per-triangle (tx, ty, tz, sign) to all 3 corners (fallback + handedness sign)
                addr_stack @a0, frame.vt
                t0 = mem64[a0 + 0]
                mem64[c0 + 0 + UvCorner.tx] = t0
                mem64[c0 + 56 + UvCorner.tx] = t0
                mem64[c0 + 112 + UvCorner.tx] = t0
                t0 = mem64[a0 + 8]
                mem64[c0 + 0 + UvCorner.ty] = t0
                mem64[c0 + 56 + UvCorner.ty] = t0
                mem64[c0 + 112 + UvCorner.ty] = t0
                t0 = mem64[a0 + 16]
                mem64[c0 + 0 + UvCorner.tz] = t0
                mem64[c0 + 56 + UvCorner.tz] = t0
                mem64[c0 + 112 + UvCorner.tz] = t0
                t0 = mem64[stack + frame.sgn]
                mem64[c0 + 0 + UvCorner.sign] = t0
                mem64[c0 + 56 + UvCorner.sign] = t0
                mem64[c0 + 112 + UvCorner.sign] = t0

                i += 1
                t1 = mem64[stack + frame.tc]
            end

            // Pass 2 & 3: Normalize smooth per-vertex normals, then Gram-Schmidt orthogonalize
            // each corner's averaged handedness-matched tangent against its smooth vertex normal!
            t0 = mem64[stack + frame.acc_p]
            if t0 ~= 0 then
                i = 0
                t1 = mem64[stack + frame.vc]
                while i <u t1 do
                    a0 = i
                    a1 = 72
                    a0 *= a1
                    a1 = mem64[stack + frame.acc_p]
                    a0 += a1
                    a1 = a0
                    invoke fm.vec3_norm
                    i += 1
                    t1 = mem64[stack + frame.vc]
                end

                i = 0
                t1 = mem64[stack + frame.tc]
                while i <u t1 do
                    c0 = i
                    a0 = 168
                    c0 *= a0
                    c0 += crn

                    t0 = i
                    t0 <<= 2
                    a0 = mem64[mp + abi0.EditMesh.tris_i0]
                    a1 = mem32[a0 + t0]
                    addr_stack @a2, frame.tri_v
                    mem64[a2 + 0] = a1
                    a0 = mem64[mp + abi0.EditMesh.tris_i1]
                    a1 = mem32[a0 + t0]
                    mem64[a2 + 8] = a1
                    a0 = mem64[mp + abi0.EditMesh.tris_i2]
                    a1 = mem32[a0 + t0]
                    mem64[a2 + 16] = a1

                    t0 = 0
                    mem64[stack + frame.kk] = t0
                    mem64[stack + frame.cptr] = c0
                    while t0 <u 24 do
                        addr_stack @a2, frame.tri_v
                        a2 = mem64[a2 + t0]
                        t1 = 72
                        a2 *= t1
                        t1 = mem64[stack + frame.acc_p]
                        a2 += t1
                        mem64[stack + frame.vptr] = a2          // &acc[vid].N

                        a0 = mem64[stack + frame.cptr]
                        a0 = mem64[a0 + UvCorner.sign]
                        a1 = 0
                        invoke fm.f64_cmp_lt
                        if r0 ~= 0 then
                            t1 = 48
                        else
                            t1 = 24
                        end

                        a1 = mem64[stack + frame.vptr]
                        a1 += t1                                // &acc[vid].T_sign
                        addr_stack @a0, frame.vt
                        a2 = 24
                        invoke mem.copy

                        // Check ||N||^2 > eps and ||T||^2 > eps
                        a0 = mem64[stack + frame.vptr]
                        a1 = a0
                        invoke fm.vec3_dot
                        a0 = r0
                        movi @a1, UV_F64_EPS
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            addr_stack @a0, frame.vt
                            addr_stack @a1, frame.vt
                            invoke fm.vec3_dot
                            a0 = r0
                            movi @a1, UV_F64_EPS
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                // T' = normalize(T - N * dot(N, T))
                                a0 = mem64[stack + frame.vptr]
                                addr_stack @a1, frame.vt
                                invoke fm.vec3_dot
                                mem64[stack + frame.ndt] = r0

                                a1 = r0
                                a2 = mem64[stack + frame.vptr]
                                a0 = mem64[a2 + 0]
                                invoke fm.f64_mul
                                a1 = r0
                                addr_stack @t0, frame.vt
                                a0 = mem64[t0 + 0]
                                invoke fm.f64_sub
                                addr_stack @t0, frame.vt
                                mem64[t0 + 0] = r0

                                a2 = mem64[stack + frame.vptr]
                                a0 = mem64[a2 + 8]
                                a1 = mem64[stack + frame.ndt]
                                invoke fm.f64_mul
                                a1 = r0
                                addr_stack @t0, frame.vt
                                a0 = mem64[t0 + 8]
                                invoke fm.f64_sub
                                addr_stack @t0, frame.vt
                                mem64[t0 + 8] = r0

                                a2 = mem64[stack + frame.vptr]
                                a0 = mem64[a2 + 16]
                                a1 = mem64[stack + frame.ndt]
                                invoke fm.f64_mul
                                a1 = r0
                                addr_stack @t0, frame.vt
                                a0 = mem64[t0 + 16]
                                invoke fm.f64_sub
                                addr_stack @t0, frame.vt
                                mem64[t0 + 16] = r0

                                addr_stack @a0, frame.vt
                                addr_stack @a1, frame.vt
                                invoke fm.vec3_norm
                                a0 = r0
                                movi @a1, UV_F64_EPS
                                invoke fm.f64_cmp_gt
                                if r0 ~= 0 then
                                    a2 = mem64[stack + frame.cptr]
                                    addr_stack @a0, frame.vt
                                    t0 = mem64[a0 + 0]
                                    mem64[a2 + UvCorner.tx] = t0
                                    t0 = mem64[a0 + 8]
                                    mem64[a2 + UvCorner.ty] = t0
                                    t0 = mem64[a0 + 16]
                                    mem64[a2 + UvCorner.tz] = t0
                                end
                            end
                        end

                        a2 = mem64[stack + frame.cptr]
                        a2 += 56
                        mem64[stack + frame.cptr] = a2
                        t0 = mem64[stack + frame.kk]
                        t0 += 8
                        mem64[stack + frame.kk] = t0
                    end

                    i += 1
                    t1 = mem64[stack + frame.tc]
                end

                a0 = mem64[stack + frame.acc_p]
                a1 = mem64[stack + frame.acc_sz]
                invoke linux.munmap
            end

            r0 = mem64[stack + frame.vcnt]
        end
        ret
    end

end
