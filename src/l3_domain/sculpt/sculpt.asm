// src/l3_domain/sculpt/sculpt.asm — Layer 3: Deterministic Sculpt & Paint Brush Engine over EditMesh
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, std/{abi/linux,mem,os/linux}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Brushes: DRAW, INFLATE, GRAB, PINCH, FLATTEN, CREASE, SMOOTH (snapshot Laplacian), MASK_PAINT.
// Smooth quartic falloff (1 - (r/R)^2)^2 modulated by per-vertex [0..1] protection mask.

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

SCULPT_DRAW       = 0
SCULPT_INFLATE    = 1
SCULPT_GRAB       = 2
SCULPT_PINCH      = 3
SCULPT_FLATTEN    = 4
SCULPT_CREASE     = 5
SCULPT_SMOOTH     = 6
SCULPT_MASK_PAINT = 7

SC_F64_ZERO       = 0x0000000000000000
SC_F64_HALF       = 0x3FE0000000000000
SC_F64_ONE        = 0x3FF0000000000000
SC_F64_EPS        = 0x3E112E0BE826D695

// ---- Sculpt Dab Descriptor (80 B) ----
struct SculptDab, layout=c
    brush:    u32                       // +0   SCULPT_*
    _pad0:    u32                       // +4
    cx:       u64                       // +8   f64 brush center
    cy:       u64                       // +16
    cz:       u64                       // +24
    radius:   u64                       // +32  f64 brush radius (> 0)
    strength: u64                       // +40  f64 signed displacement / blend factor
    dx:       u64                       // +48  f64 grab delta or explicit direction
    dy:       u64                       // +56
    dz:       u64                       // +64
    mask_ptr: u64                       // +72  optional *f64[vert_count] mask in [0..1] (0 = unmasked)
end
assert SculptDab.SIZE == 80

// ---- Contracts ----

// sculpt_apply_dab(arg0=*EditMesh, arg1=*SculptDab) -> ret0=affected_vert_count
contract sculpt_apply_dab
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1280
    stack_net 0
end

// sculpt_paint_weights(arg0=*EditMesh, arg1=*SculptDab, arg2=*u64 weights_f64, arg3=target_val_f64) -> ret0=affected_count
contract sculpt_paint_weights
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

region text

// ---- Helper: Apply Sculpt Brush Dab (DRAW/INFLATE/GRAB/PINCH/FLATTEN/CREASE/SMOOTH/MASK_PAINT) ----
align 4
sculpt_apply_dab:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(avg_n: u8[24], e1: u8[24], e2: u8[24], fn: u8[24], tri_v: u8[24], r2: u64, d2: u64, w: u64, vx: u64, vy: u64, vz: u64, aff: u64, vc: u64, tc: u64, v0: u64, v1: u64, v2: u64, snap_p: u64, snap_sz: u64, proj: u64, hit: u64, vk: u64), align 16
            let mp @ abi.s0, dab @ abi.s1, i @ abi.s2, brush @ abi.s3
            mp = a0
            dab = a1
            brush = mem32[dab + SculptDab.brush]
            t0 = mem32[mp + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc] = t0
            t0 = mem32[mp + abi0.EditMesh.tri_count]
            mem64[stack + frame.tc] = t0
            t0 = 0
            mem64[stack + frame.aff] = t0

            // r2 = radius^2
            a0 = mem64[dab + SculptDab.radius]
            a1 = a0
            invoke fm.f64_mul
            a0 := r0
            movi @a1, SC_F64_EPS
            invoke fm.f64_max
            mem64[stack + frame.r2] = r0

            // Compute area-weighted average normal avg_n ONLY for brushes that use it
            // (DRAW, INFLATE, FLATTEN, CREASE); skip O(T) scan for GRAB, PINCH, SMOOTH, MASK_PAINT!
            t0 = 0
            if brush == SCULPT_DRAW then
                t0 = 1
            elseif brush == SCULPT_INFLATE then
                t0 = 1
            elseif brush == SCULPT_FLATTEN then
                t0 = 1
            elseif brush == SCULPT_CREASE then
                t0 = 1
            end
            if t0 ~= 0 then
                addr_stack @a0, frame.avg_n
                a1 = 24
                invoke mem.zero

                i = 0
                t1 = mem64[stack + frame.tc]
                while i <u t1 do
                    t0 = i
                    t0 <<= 2
                    a0 = mem64[mp + abi0.EditMesh.tris_i0]
                    a1 = mem32[a0 + t0]
                    a1 <<= 3
                    mem64[stack + frame.v0] = a1
                    addr_stack @a2, frame.tri_v
                    mem64[a2 + 0] = a1
                    a0 = mem64[mp + abi0.EditMesh.tris_i1]
                    a1 = mem32[a0 + t0]
                    a1 <<= 3
                    mem64[stack + frame.v1] = a1
                    mem64[a2 + 8] = a1
                    a0 = mem64[mp + abi0.EditMesh.tris_i2]
                    a1 = mem32[a0 + t0]
                    a1 <<= 3
                    mem64[stack + frame.v2] = a1
                    mem64[a2 + 16] = a1

                    // Test whether ANY of v0, v1, v2 is within r^2 of brush center
                    t0 = 0
                    mem64[stack + frame.hit] = t0
                    mem64[stack + frame.vk] = t0
                    while t0 <u 24 do
                        t1 = mem64[stack + frame.hit]
                        if t1 == 0 then
                            addr_stack @a2, frame.tri_v
                            a2 = mem64[a2 + t0]
                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                            a0 = mem64[a0 + a2]
                            a1 = mem64[dab + SculptDab.cx]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = r0
                            invoke fm.f64_mul
                            mem64[stack + frame.d2] = r0

                            t0 = mem64[stack + frame.vk]
                            addr_stack @a2, frame.tri_v
                            a2 = mem64[a2 + t0]
                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                            a0 = mem64[a0 + a2]
                            a1 = mem64[dab + SculptDab.cy]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = r0
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.d2]
                            invoke fm.f64_add
                            mem64[stack + frame.d2] = r0

                            t0 = mem64[stack + frame.vk]
                            addr_stack @a2, frame.tri_v
                            a2 = mem64[a2 + t0]
                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                            a0 = mem64[a0 + a2]
                            a1 = mem64[dab + SculptDab.cz]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = r0
                            invoke fm.f64_mul
                            a0 := r0
                            a1 = mem64[stack + frame.d2]
                            invoke fm.f64_add
                            a0 := r0
                            a1 = mem64[stack + frame.r2]
                            invoke fm.f64_cmp_le
                            if r0 ~= 0 then
                                t1 = 1
                                mem64[stack + frame.hit] = t1
                            end
                        end
                        t0 = mem64[stack + frame.vk]
                        t0 += 8
                        mem64[stack + frame.vk] = t0
                    end

                    t0 = mem64[stack + frame.hit]
                    if t0 ~= 0 then
                        // e1 = v1 - v0, e2 = v2 - v0, fn = cross(e1, e2), avg_n += fn
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        t0 = mem64[stack + frame.v1]
                        t1 = mem64[stack + frame.v0]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e1
                        mem64[t0 + 0] = r0
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        t0 = mem64[stack + frame.v1]
                        t1 = mem64[stack + frame.v0]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e1
                        mem64[t0 + 8] = r0
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        t0 = mem64[stack + frame.v1]
                        t1 = mem64[stack + frame.v0]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e1
                        mem64[t0 + 16] = r0

                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        t0 = mem64[stack + frame.v2]
                        t1 = mem64[stack + frame.v0]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e2
                        mem64[t0 + 0] = r0
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        t0 = mem64[stack + frame.v2]
                        t1 = mem64[stack + frame.v0]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e2
                        mem64[t0 + 8] = r0
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        t0 = mem64[stack + frame.v2]
                        t1 = mem64[stack + frame.v0]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e2
                        mem64[t0 + 16] = r0

                        addr_stack @a0, frame.e1
                        addr_stack @a1, frame.e2
                        addr_stack @a2, frame.fn
                        invoke fm.vec3_cross

                        addr_stack @t0, frame.avg_n
                        addr_stack @t1, frame.fn
                        a0 = mem64[t0 + 0]
                        a1 = mem64[t1 + 0]
                        invoke fm.f64_add
                        addr_stack @t0, frame.avg_n
                        mem64[t0 + 0] = r0
                        addr_stack @t1, frame.fn
                        a0 = mem64[t0 + 8]
                        a1 = mem64[t1 + 8]
                        invoke fm.f64_add
                        addr_stack @t0, frame.avg_n
                        mem64[t0 + 8] = r0
                        addr_stack @t1, frame.fn
                        a0 = mem64[t0 + 16]
                        a1 = mem64[t1 + 16]
                        invoke fm.f64_add
                        addr_stack @t0, frame.avg_n
                        mem64[t0 + 16] = r0
                    end
                    i += 1
                    t1 = mem64[stack + frame.tc]
                end

                addr_stack @a0, frame.avg_n
                addr_stack @a1, frame.avg_n
                invoke fm.vec3_norm
                a0 := r0
                movi @a1, SC_F64_EPS
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    // Fallback normal = (0, 0, 1)
                    addr_stack @t0, frame.avg_n
                    t1 = 0
                    mem64[t0 + 0] = t1
                    mem64[t0 + 8] = t1
                    movi @t1, SC_F64_ONE
                    mem64[t0 + 16] = t1
                end
            end

            // For SCULPT_SMOOTH, allocate temporary snapshot Laplacian accumulator (vc * 32 B: sx,sy,sz,deg)
            t0 = 0
            mem64[stack + frame.snap_p] = t0
            if brush == SCULPT_SMOOTH then
                a0 = mem64[stack + frame.vc]
                a0 <<= 5                        // * 32 B
                a0 += 4095
                movi @t0, 0xFFFFFFFFFFFFF000
                a0 &= t0
                mem64[stack + frame.snap_sz] = a0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 >=s 0 then
                    mem64[stack + frame.snap_p] = r0
                    // Accumulate neighbor positions for every triangle edge
                    i = 0
                    t1 = mem64[stack + frame.tc]
                    while i <u t1 do
                        t0 = i
                        t0 <<= 2
                        a0 = mem64[mp + abi0.EditMesh.tris_i0]
                        a1 = mem32[a0 + t0]
                        mem64[stack + frame.v0] = a1
                        a0 = mem64[mp + abi0.EditMesh.tris_i1]
                        a1 = mem32[a0 + t0]
                        mem64[stack + frame.v1] = a1
                        a0 = mem64[mp + abi0.EditMesh.tris_i2]
                        a1 = mem32[a0 + t0]
                        mem64[stack + frame.v2] = a1

                        // Add v1 & v2 to v0's neighbor sum (and symmetrically v0->v1, v1->v2)
                        // v0 += v1
                        t0 = mem64[stack + frame.v1]
                        t0 <<= 3
                        a2 = mem64[stack + frame.v0]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[a2 + 0]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.v0]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        mem64[a2 + 0] = r0
                        t0 = mem64[stack + frame.v1]
                        t0 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[a2 + 8]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.v0]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        mem64[a2 + 8] = r0
                        t0 = mem64[stack + frame.v1]
                        t0 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[a2 + 16]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.v0]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        mem64[a2 + 16] = r0
                        t0 = mem64[a2 + 24]
                        t0 += 1
                        mem64[a2 + 24] = t0

                        // v1 += v2
                        t0 = mem64[stack + frame.v2]
                        t0 <<= 3
                        a2 = mem64[stack + frame.v1]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[a2 + 0]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.v1]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        mem64[a2 + 0] = r0
                        t0 = mem64[stack + frame.v2]
                        t0 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[a2 + 8]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.v1]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        mem64[a2 + 8] = r0
                        t0 = mem64[stack + frame.v2]
                        t0 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[a2 + 16]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.v1]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        mem64[a2 + 16] = r0
                        t0 = mem64[a2 + 24]
                        t0 += 1
                        mem64[a2 + 24] = t0

                        // v2 += v0
                        t0 = mem64[stack + frame.v0]
                        t0 <<= 3
                        a2 = mem64[stack + frame.v2]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[a2 + 0]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.v2]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        mem64[a2 + 0] = r0
                        t0 = mem64[stack + frame.v0]
                        t0 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[a2 + 8]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.v2]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        mem64[a2 + 8] = r0
                        t0 = mem64[stack + frame.v0]
                        t0 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[a2 + 16]
                        invoke fm.f64_add
                        a2 = mem64[stack + frame.v2]
                        a2 <<= 5
                        t1 = mem64[stack + frame.snap_p]
                        a2 += t1
                        mem64[a2 + 16] = r0
                        t0 = mem64[a2 + 24]
                        t0 += 1
                        mem64[a2 + 24] = t0

                        i += 1
                        t1 = mem64[stack + frame.tc]
                    end
                end
            elseif brush == SCULPT_INFLATE then
                // Allocate per-vertex normal accumulator (vc * 32 B: nx, ny, nz, _pad)
                a0 = mem64[stack + frame.vc]
                a0 <<= 5
                a0 += 4095
                movi @t0, 0xFFFFFFFFFFFFF000
                a0 &= t0
                mem64[stack + frame.snap_sz] = a0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 >=s 0 then
                    mem64[stack + frame.snap_p] = r0
                    i = 0
                    t1 = mem64[stack + frame.tc]
                    while i <u t1 do
                        t0 = i
                        t0 <<= 2
                        a0 = mem64[mp + abi0.EditMesh.tris_i0]
                        a1 = mem32[a0 + t0]
                        mem64[stack + frame.v0] = a1
                        addr_stack @a2, frame.tri_v
                        mem64[a2 + 0] = a1
                        a0 = mem64[mp + abi0.EditMesh.tris_i1]
                        a1 = mem32[a0 + t0]
                        mem64[stack + frame.v1] = a1
                        mem64[a2 + 8] = a1
                        a0 = mem64[mp + abi0.EditMesh.tris_i2]
                        a1 = mem32[a0 + t0]
                        mem64[stack + frame.v2] = a1
                        mem64[a2 + 16] = a1

                        // e1 = v1 - v0, e2 = v2 - v0, fn = cross(e1, e2)
                        t0 = mem64[stack + frame.v1]
                        t0 <<= 3
                        t1 = mem64[stack + frame.v0]
                        t1 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e1
                        mem64[t0 + 0] = r0
                        t0 = mem64[stack + frame.v1]
                        t0 <<= 3
                        t1 = mem64[stack + frame.v0]
                        t1 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e1
                        mem64[t0 + 8] = r0
                        t0 = mem64[stack + frame.v1]
                        t0 <<= 3
                        t1 = mem64[stack + frame.v0]
                        t1 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e1
                        mem64[t0 + 16] = r0

                        t0 = mem64[stack + frame.v2]
                        t0 <<= 3
                        t1 = mem64[stack + frame.v0]
                        t1 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e2
                        mem64[t0 + 0] = r0
                        t0 = mem64[stack + frame.v2]
                        t0 <<= 3
                        t1 = mem64[stack + frame.v0]
                        t1 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e2
                        mem64[t0 + 8] = r0
                        t0 = mem64[stack + frame.v2]
                        t0 <<= 3
                        t1 = mem64[stack + frame.v0]
                        t1 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a1 = mem64[a0 + t1]
                        a0 = mem64[a0 + t0]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e2
                        mem64[t0 + 16] = r0

                        addr_stack @a0, frame.e1
                        addr_stack @a1, frame.e2
                        addr_stack @a2, frame.fn
                        invoke fm.vec3_cross

                        // Accumulate fn into snap_p[v0], snap_p[v1], snap_p[v2]
                        t0 = 0
                        mem64[stack + frame.vk] = t0
                        while t0 <u 24 do
                            addr_stack @a2, frame.tri_v
                            a2 = mem64[a2 + t0]
                            a2 <<= 5
                            t1 = mem64[stack + frame.snap_p]
                            a2 += t1
                            a0 = mem64[a2 + 0]
                            addr_stack @t1, frame.fn
                            a1 = mem64[t1 + 0]
                            invoke fm.f64_add
                            t0 = mem64[stack + frame.vk]
                            addr_stack @a2, frame.tri_v
                            a2 = mem64[a2 + t0]
                            a2 <<= 5
                            t1 = mem64[stack + frame.snap_p]
                            a2 += t1
                            mem64[a2 + 0] = r0

                            a0 = mem64[a2 + 8]
                            addr_stack @t1, frame.fn
                            a1 = mem64[t1 + 8]
                            invoke fm.f64_add
                            t0 = mem64[stack + frame.vk]
                            addr_stack @a2, frame.tri_v
                            a2 = mem64[a2 + t0]
                            a2 <<= 5
                            t1 = mem64[stack + frame.snap_p]
                            a2 += t1
                            mem64[a2 + 8] = r0

                            a0 = mem64[a2 + 16]
                            addr_stack @t1, frame.fn
                            a1 = mem64[t1 + 16]
                            invoke fm.f64_add
                            t0 = mem64[stack + frame.vk]
                            addr_stack @a2, frame.tri_v
                            a2 = mem64[a2 + t0]
                            a2 <<= 5
                            t1 = mem64[stack + frame.snap_p]
                            a2 += t1
                            mem64[a2 + 16] = r0

                            t0 = mem64[stack + frame.vk]
                            t0 += 8
                            mem64[stack + frame.vk] = t0
                        end

                        i += 1
                        t1 = mem64[stack + frame.tc]
                    end
                end
            end

            // ---- Main Vertex Displacement / Mask Paint Pass ----
            i = 0
            t1 = mem64[stack + frame.vc]
            while i <u t1 do
                t0 = i
                t0 <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + t0]
                mem64[stack + frame.vx] = a0
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + t0]
                mem64[stack + frame.vy] = a0
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + t0]
                mem64[stack + frame.vz] = a0

                // d2 = ||v - center||^2
                a0 = mem64[stack + frame.vx]
                a1 = mem64[dab + SculptDab.cx]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                mem64[stack + frame.d2] = r0
                a0 = mem64[stack + frame.vy]
                a1 = mem64[dab + SculptDab.cy]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.d2]
                invoke fm.f64_add
                mem64[stack + frame.d2] = r0
                a0 = mem64[stack + frame.vz]
                a1 = mem64[dab + SculptDab.cz]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.d2]
                invoke fm.f64_add
                mem64[stack + frame.d2] = r0

                a0 := r0
                a1 = mem64[stack + frame.r2]
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    // Smooth quartic falloff: f = (1 - d2/r2)^2 * strength
                    a0 = mem64[stack + frame.d2]
                    a1 = mem64[stack + frame.r2]
                    invoke fm.f64_div
                    a1 = r0
                    movi @a0, SC_F64_ONE
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[dab + SculptDab.strength]
                    invoke fm.f64_mul
                    mem64[stack + frame.w] = r0

                    // If brush == MASK_PAINT, update mask_ptr[i] directly (clamped [0, 1])!
                    if brush == SCULPT_MASK_PAINT then
                        a2 = mem64[dab + SculptDab.mask_ptr]
                        if a2 ~= 0 then
                            t0 = i
                            t0 <<= 3
                            a0 = mem64[a2 + t0]
                            a1 = mem64[stack + frame.w]
                            invoke fm.f64_add
                            a0 := r0
                            a1 = 0
                            invoke fm.f64_max
                            a0 := r0
                            movi @a1, SC_F64_ONE
                            invoke fm.f64_min
                            t0 = i
                            t0 <<= 3
                            t1 = mem64[dab + SculptDab.mask_ptr]
                            mem64[t1 + t0] = r0
                            t0 = mem64[stack + frame.aff]
                            t0 += 1
                            mem64[stack + frame.aff] = t0
                        end
                    else
                        // Modulate weight by (1 - mask[i]) if mask_ptr != 0!
                        a2 = mem64[dab + SculptDab.mask_ptr]
                        if a2 ~= 0 then
                            t0 = i
                            t0 <<= 3
                            a1 = mem64[a2 + t0]
                            movi @a0, SC_F64_ONE
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = 0
                            invoke fm.f64_max
                            a0 := r0
                            a1 = mem64[stack + frame.w]
                            invoke fm.f64_mul
                            mem64[stack + frame.w] = r0
                        end

                        a0 = mem64[stack + frame.w]
                        invoke fm.f64_abs
                        a0 := r0
                        movi @a1, SC_F64_EPS
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            if brush == SCULPT_GRAB then
                                // v += w * (dx, dy, dz)
                                a0 = mem64[dab + SculptDab.dx]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vx]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_x]
                                mem64[t1 + t0] = r0

                                a0 = mem64[dab + SculptDab.dy]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vy]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_y]
                                mem64[t1 + t0] = r0

                                a0 = mem64[dab + SculptDab.dz]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vz]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_z]
                                mem64[t1 + t0] = r0

                            elseif brush == SCULPT_PINCH then
                                // v += w * (center - v)
                                a0 = mem64[dab + SculptDab.cx]
                                a1 = mem64[stack + frame.vx]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vx]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_x]
                                mem64[t1 + t0] = r0

                                a0 = mem64[dab + SculptDab.cy]
                                a1 = mem64[stack + frame.vy]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vy]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_y]
                                mem64[t1 + t0] = r0

                                a0 = mem64[dab + SculptDab.cz]
                                a1 = mem64[stack + frame.vz]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vz]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_z]
                                mem64[t1 + t0] = r0

                            elseif brush == SCULPT_FLATTEN then
                                // Project toward tangent plane (center, avg_n): v -= w * dot(v - center, avg_n) * avg_n
                                a0 = mem64[stack + frame.vx]
                                a1 = mem64[dab + SculptDab.cx]
                                invoke fm.f64_sub
                                addr_stack @t0, frame.avg_n
                                a0 := r0
                                a1 = mem64[t0 + 0]
                                invoke fm.f64_mul
                                mem64[stack + frame.proj] = r0
                                a0 = mem64[stack + frame.vy]
                                a1 = mem64[dab + SculptDab.cy]
                                invoke fm.f64_sub
                                addr_stack @t0, frame.avg_n
                                a0 := r0
                                a1 = mem64[t0 + 8]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.proj]
                                invoke fm.f64_add
                                mem64[stack + frame.proj] = r0
                                a0 = mem64[stack + frame.vz]
                                a1 = mem64[dab + SculptDab.cz]
                                invoke fm.f64_sub
                                addr_stack @t0, frame.avg_n
                                a0 := r0
                                a1 = mem64[t0 + 16]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.proj]
                                invoke fm.f64_add
                                a0 := r0
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                mem64[stack + frame.proj] = r0

                                a1 = r0
                                addr_stack @t0, frame.avg_n
                                a0 = mem64[t0 + 0]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.vx]
                                invoke fm.f64_sub
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_x]
                                mem64[t1 + t0] = r0

                                addr_stack @t0, frame.avg_n
                                a0 = mem64[t0 + 8]
                                a1 = mem64[stack + frame.proj]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.vy]
                                invoke fm.f64_sub
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_y]
                                mem64[t1 + t0] = r0

                                addr_stack @t0, frame.avg_n
                                a0 = mem64[t0 + 16]
                                a1 = mem64[stack + frame.proj]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.vz]
                                invoke fm.f64_sub
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_z]
                                mem64[t1 + t0] = r0

                            elseif brush == SCULPT_SMOOTH then
                                // Snapshot Laplacian: v = lerp(v, sum_neighbors / deg, clamp(w, 0, 1))
                                a0 = mem64[stack + frame.w]
                                a1 = 0
                                invoke fm.f64_max
                                a0 := r0
                                movi @a1, SC_F64_ONE
                                invoke fm.f64_min
                                mem64[stack + frame.w] = r0

                                a2 = mem64[stack + frame.snap_p]
                                if a2 ~= 0 then
                                    t0 = i
                                    t0 <<= 5
                                    a2 += t0
                                    a0 = mem64[a2 + 24]
                                    if a0 >u 0 then
                                        invoke fm.i64_to_f64
                                        mem64[stack + frame.proj] = r0  // deg_f64
                                        a2 = i
                                        a2 <<= 5
                                        t1 = mem64[stack + frame.snap_p]
                                        a2 += t1
                                        a1 = r0
                                        a0 = mem64[a2 + 0]
                                        invoke fm.f64_div
                                        a0 := r0
                                        a1 = mem64[stack + frame.vx]
                                        invoke fm.f64_sub
                                        a0 := r0
                                        a1 = mem64[stack + frame.w]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        a1 = mem64[stack + frame.vx]
                                        invoke fm.f64_add
                                        t0 = i
                                        t0 <<= 3
                                        t1 = mem64[mp + abi0.EditMesh.verts_x]
                                        mem64[t1 + t0] = r0

                                        a2 = i
                                        a2 <<= 5
                                        t1 = mem64[stack + frame.snap_p]
                                        a2 += t1
                                        a0 = mem64[a2 + 8]
                                        a1 = mem64[stack + frame.proj]
                                        invoke fm.f64_div
                                        a0 := r0
                                        a1 = mem64[stack + frame.vy]
                                        invoke fm.f64_sub
                                        a0 := r0
                                        a1 = mem64[stack + frame.w]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        a1 = mem64[stack + frame.vy]
                                        invoke fm.f64_add
                                        t0 = i
                                        t0 <<= 3
                                        t1 = mem64[mp + abi0.EditMesh.verts_y]
                                        mem64[t1 + t0] = r0

                                        a2 = i
                                        a2 <<= 5
                                        t1 = mem64[stack + frame.snap_p]
                                        a2 += t1
                                        a0 = mem64[a2 + 16]
                                        a1 = mem64[stack + frame.proj]
                                        invoke fm.f64_div
                                        a0 := r0
                                        a1 = mem64[stack + frame.vz]
                                        invoke fm.f64_sub
                                        a0 := r0
                                        a1 = mem64[stack + frame.w]
                                        invoke fm.f64_mul
                                        a0 := r0
                                        a1 = mem64[stack + frame.vz]
                                        invoke fm.f64_add
                                        t0 = i
                                        t0 <<= 3
                                        t1 = mem64[mp + abi0.EditMesh.verts_z]
                                        mem64[t1 + t0] = r0
                                    end
                                end
                            elseif brush == SCULPT_INFLATE then
                                // INFLATE: displace each vertex along its own smooth per-vertex normal!
                                a2 = mem64[stack + frame.snap_p]
                                if a2 ~= 0 then
                                    t0 = i
                                    t0 <<= 5
                                    a1 = a2
                                    a1 += t0
                                    addr_stack @a0, frame.fn
                                    a2 = 24
                                    invoke mem.copy
                                    addr_stack @a0, frame.fn
                                    addr_stack @a1, frame.fn
                                    invoke fm.vec3_norm
                                    a0 := r0
                                    movi @a1, SC_F64_EPS
                                    invoke fm.f64_cmp_le
                                    if r0 ~= 0 then
                                        addr_stack @a0, frame.fn
                                        addr_stack @a1, frame.avg_n
                                        a2 = 24
                                        invoke mem.copy
                                    end
                                else
                                    addr_stack @a0, frame.fn
                                    addr_stack @a1, frame.avg_n
                                    a2 = 24
                                    invoke mem.copy
                                end

                                addr_stack @t0, frame.fn
                                a0 = mem64[t0 + 0]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vx]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_x]
                                mem64[t1 + t0] = r0

                                addr_stack @t0, frame.fn
                                a0 = mem64[t0 + 8]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vy]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_y]
                                mem64[t1 + t0] = r0

                                addr_stack @t0, frame.fn
                                a0 = mem64[t0 + 16]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vz]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_z]
                                mem64[t1 + t0] = r0

                            elseif brush == SCULPT_CREASE then
                                // CREASE: pinch toward brush center + indent inward along -avg_n!
                                // v' = v + 0.5*w*(center - v) - w*avg_n
                                a0 = mem64[stack + frame.w]
                                movi @a1, SC_F64_HALF
                                invoke fm.f64_mul
                                mem64[stack + frame.proj] = r0          // 0.5 * w

                                // X: vx + (0.5*w)*(cx - vx) - w*avg_n.x
                                a0 = mem64[dab + SculptDab.cx]
                                a1 = mem64[stack + frame.vx]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.proj]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vx]
                                invoke fm.f64_add
                                mem64[stack + frame.d2] = r0
                                addr_stack @t0, frame.avg_n
                                a0 = mem64[t0 + 0]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.d2]
                                invoke fm.f64_sub
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_x]
                                mem64[t1 + t0] = r0

                                // Y: vy + (0.5*w)*(cy - vy) - w*avg_n.y
                                a0 = mem64[dab + SculptDab.cy]
                                a1 = mem64[stack + frame.vy]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.proj]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vy]
                                invoke fm.f64_add
                                mem64[stack + frame.d2] = r0
                                addr_stack @t0, frame.avg_n
                                a0 = mem64[t0 + 8]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.d2]
                                invoke fm.f64_sub
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_y]
                                mem64[t1 + t0] = r0

                                // Z: vz + (0.5*w)*(cz - vz) - w*avg_n.z
                                a0 = mem64[dab + SculptDab.cz]
                                a1 = mem64[stack + frame.vz]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.proj]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vz]
                                invoke fm.f64_add
                                mem64[stack + frame.d2] = r0
                                addr_stack @t0, frame.avg_n
                                a0 = mem64[t0 + 16]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.d2]
                                invoke fm.f64_sub
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_z]
                                mem64[t1 + t0] = r0

                            else
                                // DRAW: displace along avg_n by w!
                                addr_stack @t0, frame.avg_n
                                a0 = mem64[t0 + 0]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vx]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_x]
                                mem64[t1 + t0] = r0

                                addr_stack @t0, frame.avg_n
                                a0 = mem64[t0 + 8]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vy]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_y]
                                mem64[t1 + t0] = r0

                                addr_stack @t0, frame.avg_n
                                a0 = mem64[t0 + 16]
                                a1 = mem64[stack + frame.w]
                                invoke fm.f64_mul
                                a0 := r0
                                a1 = mem64[stack + frame.vz]
                                invoke fm.f64_add
                                t0 = i
                                t0 <<= 3
                                t1 = mem64[mp + abi0.EditMesh.verts_z]
                                mem64[t1 + t0] = r0
                            end

                            t0 = mem64[stack + frame.aff]
                            t0 += 1
                            mem64[stack + frame.aff] = t0
                        end
                    end
                end
                i += 1
                t1 = mem64[stack + frame.vc]
            end

            // Free smooth snapshot if allocated
            a0 = mem64[stack + frame.snap_p]
            if a0 ~= 0 then
                a1 = mem64[stack + frame.snap_sz]
                invoke linux.munmap
            end

            r0 = mem64[stack + frame.aff]
        end
        ret
    end

// ---- Weight / Vertex Attribute Paint Brush ----
align 4
sculpt_paint_weights:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tval: u64, r2: u64, d2: u64, aff: u64, vc: u64), align 16
            let mp @ abi.s0, dab @ abi.s1, wt @ abi.s2, i @ abi.s3
            mp = a0
            dab = a1
            wt = a2
            mem64[stack + frame.tval] = a3
            t0 = mem32[mp + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc] = t0
            t0 = 0
            mem64[stack + frame.aff] = t0

            a0 = mem64[dab + SculptDab.radius]
            a1 = a0
            invoke fm.f64_mul
            a0 := r0
            movi @a1, SC_F64_EPS
            invoke fm.f64_max
            mem64[stack + frame.r2] = r0

            i = 0
            t1 = mem64[stack + frame.vc]
            while i <u t1 do
                t0 = i
                t0 <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + t0]
                a1 = mem64[dab + SculptDab.cx]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                mem64[stack + frame.d2] = r0
                t0 = i
                t0 <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + t0]
                a1 = mem64[dab + SculptDab.cy]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.d2]
                invoke fm.f64_add
                mem64[stack + frame.d2] = r0
                t0 = i
                t0 <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + t0]
                a1 = mem64[dab + SculptDab.cz]
                invoke fm.f64_sub
                a0 := r0
                a1 = r0
                invoke fm.f64_mul
                a0 := r0
                a1 = mem64[stack + frame.d2]
                invoke fm.f64_add
                mem64[stack + frame.d2] = r0

                a0 := r0
                a1 = mem64[stack + frame.r2]
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    // Blend wt[i] toward tval by falloff * strength
                    a0 = mem64[stack + frame.d2]
                    a1 = mem64[stack + frame.r2]
                    invoke fm.f64_div
                    a1 = r0
                    movi @a0, SC_F64_ONE
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = r0
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[dab + SculptDab.strength]
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, SC_F64_ONE
                    invoke fm.f64_min
                    mem64[stack + frame.d2] = r0        // alpha

                    t0 = i
                    t0 <<= 3
                    a1 = mem64[wt + t0]
                    a0 = mem64[stack + frame.tval]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.d2]
                    invoke fm.f64_mul
                    t0 = i
                    t0 <<= 3
                    a0 := r0
                    a1 = mem64[wt + t0]
                    invoke fm.f64_add
                    a0 := r0
                    a1 = 0
                    invoke fm.f64_max
                    a0 := r0
                    movi @a1, SC_F64_ONE
                    invoke fm.f64_min
                    t0 = i
                    t0 <<= 3
                    mem64[wt + t0] = r0
                    t0 = mem64[stack + frame.aff]
                    t0 += 1
                    mem64[stack + frame.aff] = t0
                end
                i += 1
                t1 = mem64[stack + frame.vc]
            end
            r0 = mem64[stack + frame.aff]
        end
        ret
    end

end
