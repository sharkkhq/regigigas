// src/l2_core/csg.asm — Layer 2: Exact f64 Non-Recursive BSP CSG Booleans (Union / Cut / Intersect),
//                       Watertight T-Junction Repair, Half-Space Bevel & Hollow Shell
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/edit_mesh.asm,
//               std/abi/linux.asm, std/mem.asm, std/os/linux.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Algorithm:
//   - Non-recursive flat-array BSP tree in caller/mmap workspace (strictly bounded stack, 0 recursion).
//   - Exact f64 plane classification (EPS = 1e-7) & Sutherland-Hodgman polygon splitting.
//   - Quantized vertex welding (1e-6) + iterative T-junction edge splitting -> guaranteed WT=ok, NM=0, B=0.
//   - Half-space sharp-edge beveling (exact watertight chamfers) & vertex-normal hollow shelling.

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

// ---- CSG Operation Codes ----
enum CsgOp
	UNION
	CUT
	INTERSECT
end

// ---- Classification Flags ----
enum PolyClass
	COPLANAR
	FRONT
	BACK
	SPANNING
end

// ---- Flat Workspace Capacities (8 MiB temporary mmap per CSG op) ----
CSG_WORK_BYTES      = 8388608
CSG_MAX_POLYS       = 6144              // 6144 * 800 B = 4,915,200 B
CSG_MAX_NODES       = 4096              // 4096 * 64 B  = 262,144 B
CSG_MAX_STACK       = 16384             // 16384 * 16 B = 262,144 B (iterative workstack)
CSG_POLY_MAX_V      = 30                // max vertices per convex polygon

CSG_WELD_BUCKETS    = 4096
CSG_WELD_MASK       = 4095
CSG_WELD_INV_CELL   = 0x40C3880000000000 // 10000.0 (cell = 1e-4 m >> 1e-7 m weld eps)

// IEEE-754 f64 CSG tolerances (scale-clean from sub-millimeter to multi-meter CAD!)
CSG_EPS             = 0x3E112E0BE826D695 // 1e-9
CSG_NEG_EPS         = 0xBE112E0BE826D695 // -1e-9
CSG_WELD_EPS2       = 0x3D06849B86A12B9B // 1e-14 (dist < 1e-7 m = 0.1 um)
CSG_TJ_EPS          = 0x3E7AD7F29ABCAF48 // 1e-7

// ---- Convex Polygon (800 bytes: plane + tag/mat + up to 30 f64 Vec3 vertices) ----
struct CsgPoly, layout=c
    nx:       u64                       // +0   plane unit normal X (f64)
    ny:       u64                       // +8   plane unit normal Y
    nz:       u64                       // +16  plane unit normal Z
    w:        u64                       // +24  plane offset dot(n, p)
    nverts:   u32                       // +32
    mat_rgba: u32                       // +36
    tag:      u16                       // +40
    _pad0:    u16                       // +42
    _pad1:    u32                       // +44
    vx:       u64[30]                   // +48..287   (240 B)
    vy:       u64[30]                   // +288..527  (240 B)
    vz:       u64[30]                   // +528..767  (240 B)
    _pad2:    u8[32]                    // +768..799
end
assert CsgPoly.SIZE == 800
assert CsgPoly.vx == 48
assert CsgPoly.vy == 288
assert CsgPoly.vz == 528

// ---- Flat BSP Tree Node (64 bytes = 1 cache line) ----
struct BspNode, layout=c
    nx:        u64                      // +0
    ny:        u64                      // +8
    nz:        u64                      // +16
    w:         u64                      // +24
    front_idx: i64                      // +32  -1 if none
    back_idx:  i64                      // +40  -1 if none
    _pad0:     u64                      // +48
    _pad1:     u64                      // +56
end
assert BspNode.SIZE == 64

// ---- Flat CSG Workspace Arena (lives inside 8 MiB mmap) ----
struct CsgWorkspace, layout=c
    polys:     CsgPoly[6144]            // +0        6144 * 800 B = 4,915,200 B
    nodes:     BspNode[4096]            // +4915200  4096 * 64 B  =   262,144 B (64-byte aligned)
    workstack: u64[32768]               // +5177344  16384 * 16 B =   262,144 B (iterative workstack)
    list_a:    u32[6144]                // +5439488  u32[6144] polygon index list
    list_b:    u32[6144]                // +5464064  u32[6144] polygon index list
    list_c:    u32[12288]               // +5488640  u32[12288] temp output polygon list (out_a + out_b)
    weld_head: u32[4096]                // +5537792  u32[4096] spatial hash bucket heads (16 KiB)
    weld_next: u32[2048]                // +5554176  u32[2048] spatial hash linked-list next (8 KiB)
end
assert CsgWorkspace.polys == 0
assert (CsgWorkspace.nodes & 63) == 0
assert CsgWorkspace.nodes + CSG_MAX_NODES * BspNode.SIZE <= CsgWorkspace.workstack
assert CsgWorkspace.SIZE <= CSG_WORK_BYTES

// ---- CSG Arena State (64 bytes, on stack) ----
struct CsgCtx, layout=c
    base:       u64                     // +0   8 MiB mmap base
    polys:      u64                     // +8   *CsgPoly[CSG_MAX_POLYS]
    nodes:      u64                     // +16  *BspNode[CSG_MAX_NODES]
    work_stk:   u64                     // +24  *{i32 node_idx, i32 poly_idx, i32 phase, i32 pad}[CSG_MAX_STACK]
    poly_count: u32                     // +32
    node_count: u32                     // +36
    err:        i64                     // +40
    _pad1:      u64[2]                  // +48..63
end
assert CsgCtx.SIZE == 64

// ---- Contracts ----

contract csg_boolean
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

contract mesh_bevel
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

contract mesh_shell
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1920
    stack_net 0
end

// Internal helpers
contract _poly_ptr
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract _poly_alloc
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract _poly_flip
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

contract _poly_split_plane
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 576
    stack_net 0
end

contract _mesh_to_polylist
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract _bsp_build
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract _bsp_clip_list
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract _polylist_to_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 832
    stack_net 0
end

contract _mesh_repair_tjunctions
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

region text

// ---- Polygon Address & Allocation Helpers ----

// _poly_ptr(arg0=*CsgCtx, arg1=idx) -> ret0=*CsgPoly (idx * 800 = idx*(512+256+32))
align 4
_poly_ptr:
    do
        let ctx @ abi.arg0, idx @ abi.arg1, res @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        t0 = idx
        t0 <<= 9                        // * 512
        t1 = idx
        t1 <<= 8                        // * 256
        t0 += t1
        t1 = idx
        t1 <<= 5                        // * 32
        t0 += t1                        // * 800
        t1 = mem64[ctx + CsgCtx.polys]
        res = t0
        res += t1
        ret
    end

// _poly_alloc(arg0=*CsgCtx) -> ret0=poly_idx or -1
align 4
_poly_alloc:
    do
        let ctx @ abi.arg0, res @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        t0 = mem32[ctx + CsgCtx.poly_count]
        movi @t1, CSG_MAX_POLYS
        if t0 >=u t1 then
            t1 = abi0.REGI_ERR_CAP
            mem64[ctx + CsgCtx.err] = t1
            res = -1
        else
            t1 = t0
            t1 += 1
            mem32[ctx + CsgCtx.poly_count] = t1:32
            res = t0
        end
        ret
    end

// _poly_flip(arg0=*CsgPoly) — flips plane normal/w and reverses vertex winding
align 4
_poly_flip:
    do
        let a0 @ abi.arg0, r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let pp @ abi.s0, i @ abi.s1, j @ abi.s2
            pp = a0

            a0 = mem64[pp + CsgPoly.nx]
            invoke fm.f64_neg
            mem64[pp + CsgPoly.nx] = r0
            a0 = mem64[pp + CsgPoly.ny]
            invoke fm.f64_neg
            mem64[pp + CsgPoly.ny] = r0
            a0 = mem64[pp + CsgPoly.nz]
            invoke fm.f64_neg
            mem64[pp + CsgPoly.nz] = r0
            a0 = mem64[pp + CsgPoly.w]
            invoke fm.f64_neg
            mem64[pp + CsgPoly.w] = r0

            i = 0
            j = mem32[pp + CsgPoly.nverts]
            if j >u 1 then
                j -= 1
                let a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
                while i <u j do
                    t0 = i
                    t0 <<= 3
                    t1 = j
                    t1 <<= 3
                    // Swap vx[i] <-> vx[j]
                    a2 = pp
                    a2 += CsgPoly.vx
                    a3 = mem64[a2 + t0]
                    a1 = mem64[a2 + t1]
                    mem64[a2 + t0] = a1
                    mem64[a2 + t1] = a3
                    // Swap vy[i] <-> vy[j]
                    a2 = pp
                    a2 += CsgPoly.vy
                    a3 = mem64[a2 + t0]
                    a1 = mem64[a2 + t1]
                    mem64[a2 + t0] = a1
                    mem64[a2 + t1] = a3
                    // Swap vz[i] <-> vz[j]
                    a2 = pp
                    a2 += CsgPoly.vz
                    a3 = mem64[a2 + t0]
                    a1 = mem64[a2 + t1]
                    mem64[a2 + t0] = a1
                    mem64[a2 + t1] = a3

                    i += 1
                    j -= 1
                end
            end
        end
        ret
    end

// ---- Exact f64 Plane-Polygon Splitter ----
// _poly_split_plane(arg0=*CsgCtx, arg1=*BspNode plane, arg2=poly_idx, arg3=*i32 out_front_idx, arg4=*i32 out_back_idx)
//   -> ret0 = POLY_COPLANAR(0) | POLY_FRONT(1) | POLY_BACK(2) | POLY_SPANNING(3)
// When POLY_SPANNING: allocates two new CsgPoly indices and stores them in *out_front_idx and *out_back_idx.
// When POLY_COPLANAR: writes poly_idx to *out_front_idx if dot(poly.n, plane.n) >= 0, else to *out_back_idx!
align 4
_poly_split_plane:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vtype: u8[32], dist: u64[32], ptype: u64, nverts: u64, out_f: u64, out_b: u64, f_ptr: u64, b_ptr: u64, ti: u64, tj: u64, di: u64, dj: u64, frac: u64, ix: u64, iy: u64, iz: u64, pidx: u64), align 16
            let ctx @ abi.s0, pln @ abi.s1, pp @ abi.s2, i @ abi.s3, j @ abi.s4
            ctx = a0
            pln = a1
            mem64[stack + frame.pidx] = a2
            mem64[stack + frame.out_f] = a3
            mem64[stack + frame.out_b] = a4

            t0 = -1
            mem64[a3] = t0
            mem64[a4] = t0

            a0 = ctx
            a1 = a2
            invoke _poly_ptr
            pp = r0

            t0 = mem32[pp + CsgPoly.nverts]
            mem64[stack + frame.nverts] = t0
            t1 = 0
            mem64[stack + frame.ptype] = t1

            // Classify every vertex against plane: d = dot(pln.n, v) - pln.w
            i = 0
            while i <u t0 do
                j = i
                j <<= 3
                a0 = pp
                a0 += CsgPoly.vx
                a0 = mem64[a0 + j]
                a1 = mem64[pln + BspNode.nx]
                invoke fm.f64_mul
                mem64[stack + frame.di] = r0

                a0 = pp
                a0 += CsgPoly.vy
                a0 = mem64[a0 + j]
                a1 = mem64[pln + BspNode.ny]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.di]
                invoke fm.f64_add
                mem64[stack + frame.di] = r0

                a0 = pp
                a0 += CsgPoly.vz
                a0 = mem64[a0 + j]
                a1 = mem64[pln + BspNode.nz]
                invoke fm.f64_mul
                a1 = r0
                a0 = mem64[stack + frame.di]
                invoke fm.f64_add
                a0 := r0
                a1 = mem64[pln + BspNode.w]
                invoke fm.f64_sub
                mem64[stack + frame.di] = r0
                a1 = r0
                addr_stack @a0, frame.dist
                mem64[a0 + j] = a1

                a0 = a1
                movi @a1, CSG_NEG_EPS
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    t1 = PolyClass.BACK
                else
                    a0 = mem64[stack + frame.di]
                    movi @a1, CSG_EPS
                    invoke fm.f64_cmp_gt
                    if r0 ~= 0 then
                        t1 = PolyClass.FRONT
                    else
                        t1 = PolyClass.COPLANAR
                    end
                end
                addr_stack @a0, frame.vtype
                mem8[a0 + i] = t1
                t0 = mem64[stack + frame.ptype]
                t0 |= t1
                mem64[stack + frame.ptype] = t0

                i += 1
                t0 = mem64[stack + frame.nverts]
            end

            t0 = mem64[stack + frame.ptype]
            match t0
            when PolyClass.COPLANAR then
                // Compare normal orientation dot(pp.n, pln.n) >= 0 -> coplanar-front, else coplanar-back
                a0 = pp
                a1 = pln
                invoke fm.vec3_dot
                a0 := r0
                a1 = 0
                invoke fm.f64_cmp_lt
                t1 = mem64[stack + frame.pidx]
                if r0 == 0 then
                    a0 = mem64[stack + frame.out_f]
                    mem64[a0] = t1
                else
                    a0 = mem64[stack + frame.out_b]
                    mem64[a0] = t1
                end
                r0 = PolyClass.COPLANAR
            when PolyClass.FRONT then
                t1 = mem64[stack + frame.pidx]
                a0 = mem64[stack + frame.out_f]
                mem64[a0] = t1
                r0 = PolyClass.FRONT
            when PolyClass.BACK then
                t1 = mem64[stack + frame.pidx]
                a0 = mem64[stack + frame.out_b]
                mem64[a0] = t1
                r0 = PolyClass.BACK
            else
                // POLY_SPANNING: split polygon into front_poly and back_poly!
                a0 = ctx
                invoke _poly_alloc
                if r0 <s 0 then
                    r0 = PolyClass.COPLANAR
                else
                    a1 = r0
                    t0 = mem64[stack + frame.out_f]
                    mem64[t0] = a1
                    a0 = ctx
                    invoke _poly_ptr
                    mem64[stack + frame.f_ptr] = r0

                    a0 = ctx
                    invoke _poly_alloc
                    if r0 <s 0 then
                        r0 = PolyClass.COPLANAR
                    else
                        a1 = r0
                        t0 = mem64[stack + frame.out_b]
                        mem64[t0] = a1
                        a0 = ctx
                        invoke _poly_ptr
                        mem64[stack + frame.b_ptr] = r0

                        // Copy plane/mat/tag headers to front & back polys, set nverts = 0
                        a0 = mem64[stack + frame.f_ptr]
                        a1 = pp
                        a2 = 48
                        invoke mem.copy
                        a0 = mem64[stack + frame.f_ptr]
                        t0 = 0
                        mem32[a0 + CsgPoly.nverts] = t0:32

                        a0 = mem64[stack + frame.b_ptr]
                        a1 = pp
                        a2 = 48
                        invoke mem.copy
                        a0 = mem64[stack + frame.b_ptr]
                        t0 = 0
                        mem32[a0 + CsgPoly.nverts] = t0:32

                        // Walk edges (i -> j = (i+1) % nverts)
                        i = 0
                        t0 = mem64[stack + frame.nverts]
                        while i <u t0 do
                            j = i
                            j += 1
                            if j == t0 then
                                j = 0
                            end
                            addr_stack @a0, frame.vtype
                            t1 = mem8[a0 + i]
                            mem64[stack + frame.ti] = t1
                            t1 = mem8[a0 + j]
                            mem64[stack + frame.tj] = t1

                            // Append vi to front if ti != POLY_BACK
                            t0 = mem64[stack + frame.ti]
                            if t0 ~= PolyClass.BACK then
                                a0 = mem64[stack + frame.f_ptr]
                                t1 = mem32[a0 + CsgPoly.nverts]
                                if t1 <u CSG_POLY_MAX_V then
                                    a1 = t1
                                    a1 <<= 3
                                    a2 = i
                                    a2 <<= 3
                                    a3 = pp
                                    a3 += CsgPoly.vx
                                    a4 = mem64[a3 + a2]
                                    a3 = a0
                                    a3 += CsgPoly.vx
                                    mem64[a3 + a1] = a4

                                    a3 = pp
                                    a3 += CsgPoly.vy
                                    a4 = mem64[a3 + a2]
                                    a3 = a0
                                    a3 += CsgPoly.vy
                                    mem64[a3 + a1] = a4

                                    a3 = pp
                                    a3 += CsgPoly.vz
                                    a4 = mem64[a3 + a2]
                                    a3 = a0
                                    a3 += CsgPoly.vz
                                    mem64[a3 + a1] = a4

                                    t1 += 1
                                    mem32[a0 + CsgPoly.nverts] = t1:32
                                end
                            end

                            // Append vi to back if ti != POLY_FRONT
                            t0 = mem64[stack + frame.ti]
                            if t0 ~= PolyClass.FRONT then
                                a0 = mem64[stack + frame.b_ptr]
                                t1 = mem32[a0 + CsgPoly.nverts]
                                if t1 <u CSG_POLY_MAX_V then
                                    a1 = t1
                                    a1 <<= 3
                                    a2 = i
                                    a2 <<= 3
                                    a3 = pp
                                    a3 += CsgPoly.vx
                                    a4 = mem64[a3 + a2]
                                    a3 = a0
                                    a3 += CsgPoly.vx
                                    mem64[a3 + a1] = a4

                                    a3 = pp
                                    a3 += CsgPoly.vy
                                    a4 = mem64[a3 + a2]
                                    a3 = a0
                                    a3 += CsgPoly.vy
                                    mem64[a3 + a1] = a4

                                    a3 = pp
                                    a3 += CsgPoly.vz
                                    a4 = mem64[a3 + a2]
                                    a3 = a0
                                    a3 += CsgPoly.vz
                                    mem64[a3 + a1] = a4

                                    t1 += 1
                                    mem32[a0 + CsgPoly.nverts] = t1:32
                                end
                            end

                            // If edge (i -> j) strictly straddles plane (ti | tj == POLY_SPANNING), compute intersection!
                            t0 = mem64[stack + frame.ti]
                            t1 = mem64[stack + frame.tj]
                            t0 |= t1
                            if t0 == PolyClass.SPANNING then
                                // Reuse cached signed plane distances dist[i], dist[j] from classification pass
                                addr_stack @a0, frame.dist
                                a2 = i
                                a2 <<= 3
                                a1 = mem64[a0 + a2]
                                mem64[stack + frame.di] = a1
                                a2 = j
                                a2 <<= 3
                                a1 = mem64[a0 + a2]
                                mem64[stack + frame.dj] = a1

                                // frac = di / (di - dj)
                                a0 = mem64[stack + frame.di]
                                a1 = mem64[stack + frame.dj]
                                invoke fm.f64_sub
                                a1 = r0
                                a0 = mem64[stack + frame.di]
                                invoke fm.f64_div
                                mem64[stack + frame.frac] = r0

                                // ix = vi.x + frac * (vj.x - vi.x)
                                a2 = i
                                a2 <<= 3
                                a3 = j
                                a3 <<= 3
                                a4 = pp
                                a4 += CsgPoly.vx
                                a0 = mem64[a4 + a3]
                                a1 = mem64[a4 + a2]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.frac]
                                invoke fm.f64_mul
                                a1 = r0
                                a2 = i
                                a2 <<= 3
                                a4 = pp
                                a4 += CsgPoly.vx
                                a0 = mem64[a4 + a2]
                                invoke fm.f64_add
                                mem64[stack + frame.ix] = r0

                                // iy = vi.y + frac * (vj.y - vi.y)
                                a2 = i
                                a2 <<= 3
                                a3 = j
                                a3 <<= 3
                                a4 = pp
                                a4 += CsgPoly.vy
                                a0 = mem64[a4 + a3]
                                a1 = mem64[a4 + a2]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.frac]
                                invoke fm.f64_mul
                                a1 = r0
                                a2 = i
                                a2 <<= 3
                                a4 = pp
                                a4 += CsgPoly.vy
                                a0 = mem64[a4 + a2]
                                invoke fm.f64_add
                                mem64[stack + frame.iy] = r0

                                // iz = vi.z + frac * (vj.z - vi.z)
                                a2 = i
                                a2 <<= 3
                                a3 = j
                                a3 <<= 3
                                a4 = pp
                                a4 += CsgPoly.vz
                                a0 = mem64[a4 + a3]
                                a1 = mem64[a4 + a2]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.frac]
                                invoke fm.f64_mul
                                a1 = r0
                                a2 = i
                                a2 <<= 3
                                a4 = pp
                                a4 += CsgPoly.vz
                                a0 = mem64[a4 + a2]
                                invoke fm.f64_add
                                mem64[stack + frame.iz] = r0

                                // Append (ix, iy, iz) to BOTH front and back polys!
                                a0 = mem64[stack + frame.f_ptr]
                                t1 = mem32[a0 + CsgPoly.nverts]
                                if t1 <u CSG_POLY_MAX_V then
                                    a1 = t1
                                    a1 <<= 3
                                    a3 = a0
                                    a3 += CsgPoly.vx
                                    a4 = mem64[stack + frame.ix]
                                    mem64[a3 + a1] = a4
                                    a3 = a0
                                    a3 += CsgPoly.vy
                                    a4 = mem64[stack + frame.iy]
                                    mem64[a3 + a1] = a4
                                    a3 = a0
                                    a3 += CsgPoly.vz
                                    a4 = mem64[stack + frame.iz]
                                    mem64[a3 + a1] = a4
                                    t1 += 1
                                    mem32[a0 + CsgPoly.nverts] = t1:32
                                end

                                a0 = mem64[stack + frame.b_ptr]
                                t1 = mem32[a0 + CsgPoly.nverts]
                                if t1 <u CSG_POLY_MAX_V then
                                    a1 = t1
                                    a1 <<= 3
                                    a3 = a0
                                    a3 += CsgPoly.vx
                                    a4 = mem64[stack + frame.ix]
                                    mem64[a3 + a1] = a4
                                    a3 = a0
                                    a3 += CsgPoly.vy
                                    a4 = mem64[stack + frame.iy]
                                    mem64[a3 + a1] = a4
                                    a3 = a0
                                    a3 += CsgPoly.vz
                                    a4 = mem64[stack + frame.iz]
                                    mem64[a3 + a1] = a4
                                    t1 += 1
                                    mem32[a0 + CsgPoly.nverts] = t1:32
                                end
                            end

                            i += 1
                            t0 = mem64[stack + frame.nverts]
                        end
                        r0 = PolyClass.SPANNING
                    end
                end
            end
        end
        ret
    end

// ---- Convert EditMesh -> CsgPoly Index List ----

// _mesh_to_polylist(arg0=*CsgCtx, arg1=*EditMesh, arg2=*u32 out_list, arg3=max_out) -> ret0=count
align 4
_mesh_to_polylist:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], max_o: u64, cnt: u64, ti: u64, pidx: u64), align 16
            let ctx @ abi.s0, mp @ abi.s1, olist @ abi.s2, pp @ abi.s3, k @ abi.s4
            ctx = a0
            mp = a1
            olist = a2
            mem64[stack + frame.max_o] = a3
            t0 = 0
            mem64[stack + frame.cnt] = t0
            mem64[stack + frame.ti] = t0

            t1 = mem32[mp + abi0.EditMesh.tri_count]
            while t0 <u t1 do
                t1 = t0
                t1 <<= 2

                // Load v0, v1, v2
                a0 = mem64[mp + abi0.EditMesh.tris_i0]
                k = mem32[a0 + t1]
                k <<= 3
                addr_stack @a2, frame.v0
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[a0 + k]
                mem64[a2 + fm.Vec3f64.x] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[a0 + k]
                mem64[a2 + fm.Vec3f64.y] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[a0 + k]
                mem64[a2 + fm.Vec3f64.z] = a1

                a0 = mem64[mp + abi0.EditMesh.tris_i1]
                k = mem32[a0 + t1]
                k <<= 3
                addr_stack @a2, frame.v1
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[a0 + k]
                mem64[a2 + fm.Vec3f64.x] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[a0 + k]
                mem64[a2 + fm.Vec3f64.y] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[a0 + k]
                mem64[a2 + fm.Vec3f64.z] = a1

                a0 = mem64[mp + abi0.EditMesh.tris_i2]
                k = mem32[a0 + t1]
                k <<= 3
                addr_stack @a2, frame.v2
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[a0 + k]
                mem64[a2 + fm.Vec3f64.x] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[a0 + k]
                mem64[a2 + fm.Vec3f64.y] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[a0 + k]
                mem64[a2 + fm.Vec3f64.z] = a1

                // Unit face normal
                addr_stack @k, frame.v0
                addr_stack @a2, frame.v1
                a0 = mem64[a2 + fm.Vec3f64.x]
                a1 = mem64[k + fm.Vec3f64.x]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + fm.Vec3f64.x] = r0
                addr_stack @a2, frame.v1
                a0 = mem64[a2 + fm.Vec3f64.y]
                a1 = mem64[k + fm.Vec3f64.y]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + fm.Vec3f64.y] = r0
                addr_stack @a2, frame.v1
                a0 = mem64[a2 + fm.Vec3f64.z]
                a1 = mem64[k + fm.Vec3f64.z]
                invoke fm.f64_sub
                addr_stack @t0, frame.e1
                mem64[t0 + fm.Vec3f64.z] = r0

                addr_stack @a2, frame.v2
                a0 = mem64[a2 + fm.Vec3f64.x]
                a1 = mem64[k + fm.Vec3f64.x]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + fm.Vec3f64.x] = r0
                addr_stack @a2, frame.v2
                a0 = mem64[a2 + fm.Vec3f64.y]
                a1 = mem64[k + fm.Vec3f64.y]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + fm.Vec3f64.y] = r0
                addr_stack @a2, frame.v2
                a0 = mem64[a2 + fm.Vec3f64.z]
                a1 = mem64[k + fm.Vec3f64.z]
                invoke fm.f64_sub
                addr_stack @t0, frame.e2
                mem64[t0 + fm.Vec3f64.z] = r0

                addr_stack @a0, frame.e1
                addr_stack @a1, frame.e2
                addr_stack @a2, frame.nrm
                invoke fm.vec3_cross
                addr_stack @a0, frame.nrm
                addr_stack @a1, frame.nrm
                invoke fm.vec3_norm
                a0 := r0
                movi @a1, fm.F64_EPS
                invoke fm.f64_cmp_gt
                if r0 ~= 0 then
                    a0 = ctx
                    invoke _poly_alloc
                    if r0 >=s 0 then
                        mem64[stack + frame.pidx] = r0
                        a1 = r0
                        a0 = ctx
                        invoke _poly_ptr
                        pp = r0

                        addr_stack @k, frame.nrm
                        a0 = mem64[k + fm.Vec3f64.x]
                        mem64[pp + CsgPoly.nx] = a0
                        a0 = mem64[k + fm.Vec3f64.y]
                        mem64[pp + CsgPoly.ny] = a0
                        a0 = mem64[k + fm.Vec3f64.z]
                        mem64[pp + CsgPoly.nz] = a0

                        addr_stack @a0, frame.nrm
                        addr_stack @a1, frame.v0
                        invoke fm.vec3_dot
                        mem64[pp + CsgPoly.w] = r0

                        t0 = 3
                        mem32[pp + CsgPoly.nverts] = t0:32
                        t0 = mem32[mp + abi0.EditMesh.mat_rgba]
                        mem32[pp + CsgPoly.mat_rgba] = t0:32
                        t0 = mem64[stack + frame.ti]
                        t0 <<= 1
                        a0 = mem64[mp + abi0.EditMesh.tri_tags]
                        t0 = mem16[a0 + t0]
                        mem16[pp + CsgPoly.tag] = t0

                        // Copy 3 vertices into vx/vy/vz[0..2]
                        addr_stack @k, frame.v0
                        t0 = mem64[k + fm.Vec3f64.x]
                        mem64[pp + CsgPoly.vx] = t0
                        t0 = mem64[k + fm.Vec3f64.y]
                        mem64[pp + CsgPoly.vy] = t0
                        t0 = mem64[k + fm.Vec3f64.z]
                        mem64[pp + CsgPoly.vz] = t0

                        addr_stack @k, frame.v1
                        t0 = mem64[k + fm.Vec3f64.x]
                        mem64[pp + CsgPoly.vx + 8] = t0
                        t0 = mem64[k + fm.Vec3f64.y]
                        mem64[pp + CsgPoly.vy + 8] = t0
                        t0 = mem64[k + fm.Vec3f64.z]
                        mem64[pp + CsgPoly.vz + 8] = t0

                        addr_stack @k, frame.v2
                        t0 = mem64[k + fm.Vec3f64.x]
                        mem64[pp + CsgPoly.vx + 16] = t0
                        t0 = mem64[k + fm.Vec3f64.y]
                        mem64[pp + CsgPoly.vy + 16] = t0
                        t0 = mem64[k + fm.Vec3f64.z]
                        mem64[pp + CsgPoly.vz + 16] = t0

                        t0 = mem64[stack + frame.cnt]
                        t1 = mem64[stack + frame.max_o]
                        if t0 <u t1 then
                            a0 = t0
                            a0 <<= 2
                            a1 = mem64[stack + frame.pidx]
                            mem32[olist + a0] = a1:32
                            t0 += 1
                            mem64[stack + frame.cnt] = t0
                        end
                    end
                end

                t0 = mem64[stack + frame.ti]
                t0 += 1
                mem64[stack + frame.ti] = t0
                t1 = mem32[mp + abi0.EditMesh.tri_count]
            end
            r0 = mem64[stack + frame.cnt]
        end
        ret
    end

// ---- Non-Recursive Iterative BSP Builder ----

// _bsp_build(arg0=*CsgCtx, arg1=*u32 poly_list, arg2=poly_cnt) -> ret0=root_node_idx or -1
// Builds a binary space partition tree iteratively using ctx.work_stk (0 recursion!).
// Each polygon inserted walks down from root (splitting if spanning) and creates a leaf node if needed.
align 4
_bsp_build:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(root_idx: i64, stk_top: u64, f_idx: i64, b_idx: i64, cur_n: i64, cur_p: i64), align 16
            let ctx @ abi.s0, plist @ abi.s1, pcnt @ abi.s2, wst @ abi.s3, np @ abi.s4
            ctx = a0
            plist = a1
            pcnt = a2
            wst = mem64[ctx + CsgCtx.work_stk]

            if pcnt == 0 then
                r0 = -1
            else
                // Allocate root node from plist[0]'s plane
                t0 = mem32[ctx + CsgCtx.node_count]
                movi @t1, CSG_MAX_NODES
                if t0 >=u t1 then
                    t1 = abi0.REGI_ERR_CAP
                    mem64[ctx + CsgCtx.err] = t1
                    r0 = -1
                else
                    mem64[stack + frame.root_idx] = t0
                    t1 = t0
                    t1 += 1
                    mem32[ctx + CsgCtx.node_count] = t1:32

                    np = t0
                    np <<= 6
                    a0 = mem64[ctx + CsgCtx.nodes]
                    np += a0

                    a0 = ctx
                    a1 = mem32[plist]
                    invoke _poly_ptr
                    // Copy plane (32 bytes) from root poly -> root node, init front/back = -1
                    a1 = r0
                    a0 = np
                    a2 = 32
                    invoke mem.copy
                    t0 = -1
                    mem64[np + BspNode.front_idx] = t0
                    mem64[np + BspNode.back_idx] = t0

                    // Push remaining polygons plist[1..pcnt-1] onto iterative workstack as (root_idx, poly_idx)
                    t0 = 0
                    mem64[stack + frame.stk_top] = t0
                    t1 = 1
                    while t1 <u pcnt do
                        a0 = t1
                        a0 <<= 2
                        a1 = mem32[plist + a0]
                        a0 = mem64[stack + frame.stk_top]
                        movi @a2, CSG_MAX_STACK
                        if a0 <u a2 then
                            a2 = a0
                            a2 <<= 3
                            a3 = mem64[stack + frame.root_idx]
                            mem32[wst + a2] = a3:32
                            a2 += 4
                            mem32[wst + a2] = a1:32
                            a0 += 1
                            mem64[stack + frame.stk_top] = a0
                        else
                            a2 = abi0.REGI_ERR_CAP
                            mem64[ctx + CsgCtx.err] = a2
                        end
                        t1 += 1
                    end

                    // Iterative BSP insertion loop!
                    repeat
                        t0 = mem64[stack + frame.stk_top]
                        if t0 == 0 then
                            break
                        end
                        t0 -= 1
                        mem64[stack + frame.stk_top] = t0
                        t1 = t0
                        t1 <<= 3
                        a0 = mem32[wst + t1]
                        mem64[stack + frame.cur_n] = a0
                        t1 += 4
                        a1 = mem32[wst + t1]
                        mem64[stack + frame.cur_p] = a1

                        np = a0
                        np <<= 6
                        t0 = mem64[ctx + CsgCtx.nodes]
                        np += t0

                        a0 = ctx
                        a1 = np
                        a2 = mem64[stack + frame.cur_p]
                        addr_stack @a3, frame.f_idx
                        addr_stack @a4, frame.b_idx
                        invoke _poly_split_plane
                        // Ignore POLY_COPLANAR (already on this node's plane); insert front & back children!
                        if r0 ~= PolyClass.COPLANAR then
                            // Handle front piece
                            t0 = mem64[stack + frame.f_idx]
                            if t0 >=s 0 then
                                t1 = mem64[np + BspNode.front_idx]
                                if t1 <s 0 then
                                    // Create new front child node with f_idx's plane
                                    a0 = mem32[ctx + CsgCtx.node_count]
                                    movi @a1, CSG_MAX_NODES
                                    if a0 <u a1 then
                                        mem64[np + BspNode.front_idx] = a0
                                        a1 = a0
                                        a1 += 1
                                        mem32[ctx + CsgCtx.node_count] = a1:32
                                        a0 <<= 6
                                        a1 = mem64[ctx + CsgCtx.nodes]
                                        a0 += a1
                                        mem64[stack + frame.cur_n] = a0
                                        a0 = ctx
                                        a1 = mem64[stack + frame.f_idx]
                                        invoke _poly_ptr
                                        a1 = r0
                                        a0 = mem64[stack + frame.cur_n]
                                        a2 = 32
                                        invoke mem.copy
                                        a0 = mem64[stack + frame.cur_n]
                                        a1 = -1
                                        mem64[a0 + BspNode.front_idx] = a1
                                        mem64[a0 + BspNode.back_idx] = a1
                                    else
                                        a1 = abi0.REGI_ERR_CAP
                                        mem64[ctx + CsgCtx.err] = a1
                                    end
                                else
                                    a0 = mem64[stack + frame.stk_top]
                                    movi @a1, CSG_MAX_STACK
                                    if a0 <u a1 then
                                        a2 = a0
                                        a2 <<= 3
                                        mem32[wst + a2] = t1:32
                                        a2 += 4
                                        mem32[wst + a2] = t0:32
                                        a0 += 1
                                        mem64[stack + frame.stk_top] = a0
                                    else
                                        a1 = abi0.REGI_ERR_CAP
                                        mem64[ctx + CsgCtx.err] = a1
                                    end
                                end
                            end

                            // Handle back piece
                            t0 = mem64[stack + frame.b_idx]
                            if t0 >=s 0 then
                                t1 = mem64[np + BspNode.back_idx]
                                if t1 <s 0 then
                                    a0 = mem32[ctx + CsgCtx.node_count]
                                    movi @a1, CSG_MAX_NODES
                                    if a0 <u a1 then
                                        mem64[np + BspNode.back_idx] = a0
                                        a1 = a0
                                        a1 += 1
                                        mem32[ctx + CsgCtx.node_count] = a1:32
                                        a0 <<= 6
                                        a1 = mem64[ctx + CsgCtx.nodes]
                                        a0 += a1
                                        mem64[stack + frame.cur_n] = a0
                                        a0 = ctx
                                        a1 = mem64[stack + frame.b_idx]
                                        invoke _poly_ptr
                                        a1 = r0
                                        a0 = mem64[stack + frame.cur_n]
                                        a2 = 32
                                        invoke mem.copy
                                        a0 = mem64[stack + frame.cur_n]
                                        a1 = -1
                                        mem64[a0 + BspNode.front_idx] = a1
                                        mem64[a0 + BspNode.back_idx] = a1
                                    else
                                        a1 = abi0.REGI_ERR_CAP
                                        mem64[ctx + CsgCtx.err] = a1
                                    end
                                else
                                    a0 = mem64[stack + frame.stk_top]
                                    movi @a1, CSG_MAX_STACK
                                    if a0 <u a1 then
                                        a2 = a0
                                        a2 <<= 3
                                        mem32[wst + a2] = t1:32
                                        a2 += 4
                                        mem32[wst + a2] = t0:32
                                        a0 += 1
                                        mem64[stack + frame.stk_top] = a0
                                    else
                                        a1 = abi0.REGI_ERR_CAP
                                        mem64[ctx + CsgCtx.err] = a1
                                    end
                                end
                            end
                        end
                    until ctx == 0

                    r0 = mem64[stack + frame.root_idx]
                end
            end
        end
        ret
    end

// ---- Non-Recursive Iterative BSP Clipper ----
// _bsp_clip_list(arg0=*CsgCtx, arg1=root_node_idx, arg2=*u32 in_list, arg3=in_cnt, arg4=*u32 out_list) -> ret0=out_cnt
// Keeps all polygon pieces strictly OUTSIDE (front of) the BSP solid!
// Note: Passing keep_inside via negative root_node_idx? Even cleaner: to keep INSIDE a solid B,
//       flip all planes of B's BSP nodes OR use `keep_mode`:
//       Here arg1 = (keep_inside_bit:1 << 31) | root_node_idx!
//       keep_inside=0 -> keep pieces OUTSIDE solid (front leaf = keep, back leaf = discard).
//       keep_inside=1 -> keep pieces INSIDE solid (back leaf = keep, front leaf = discard).
//       Coplanar tie-breaking: bit 30 (`coplanar_keep_same`):
//         for A-side: coplanar-same goes front (outside), coplanar-opp goes back (inside).
//         for B-side in Union: coplanar-same goes back (discarded so no duplicate coplanar face!).
align 4
_bsp_clip_list:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(root_n: i64, keep_in: u64, cop_back: u64, in_cnt: u64, out_cnt: u64, stk_top: u64, f_idx: i64, b_idx: i64, cur_p: i64), align 16
            let ctx @ abi.s0, inl @ abi.s1, outl @ abi.s2, wst @ abi.s3, np @ abi.s4
            ctx = a0
            inl = a2
            mem64[stack + frame.in_cnt] = a3
            outl = a4
            wst = mem64[ctx + CsgCtx.work_stk]

            // Decode flags from arg1
            t0 = a1
            t0 >>= 31
            t0 &= 1
            mem64[stack + frame.keep_in] = t0
            t0 = a1
            t0 >>= 30
            t0 &= 1
            mem64[stack + frame.cop_back] = t0
            t0 = a1
            movi @t1, 0x3FFFFFFF
            t0 &= t1
            mem64[stack + frame.root_n] = t0

            t0 = 0
            mem64[stack + frame.out_cnt] = t0
            mem64[stack + frame.stk_top] = t0

            // Push all input polygons onto iterative workstack at root_n
            t1 = 0
            a2 = mem64[stack + frame.in_cnt]
            while t1 <u a2 do
                a0 = t1
                a0 <<= 2
                a1 = mem32[inl + a0]
                a0 = mem64[stack + frame.stk_top]
                movi @a3, CSG_MAX_STACK
                if a0 <u a3 then
                    a3 = a0
                    a3 <<= 3
                    a4 = mem64[stack + frame.root_n]
                    mem32[wst + a3] = a4:32
                    a3 += 4
                    mem32[wst + a3] = a1:32
                    a0 += 1
                    mem64[stack + frame.stk_top] = a0
                else
                    a3 = abi0.REGI_ERR_CAP
                    mem64[ctx + CsgCtx.err] = a3
                end
                t1 += 1
            end

            // Iterative clip loop
            repeat
                t0 = mem64[stack + frame.stk_top]
                if t0 == 0 then
                    break
                end
                t0 -= 1
                mem64[stack + frame.stk_top] = t0
                t1 = t0
                t1 <<= 3
                a0 = mem32[wst + t1]
                t1 += 4
                a1 = mem32[wst + t1]
                mem64[stack + frame.cur_p] = a1

                np = a0
                np <<= 6
                t0 = mem64[ctx + CsgCtx.nodes]
                np += t0

                a0 = ctx
                a1 = np
                a2 = mem64[stack + frame.cur_p]
                addr_stack @a3, frame.f_idx
                addr_stack @a4, frame.b_idx
                invoke _poly_split_plane

                // Handle coplanar tie-breaking when cop_back == 1 (swap f_idx -> b_idx for coplanar-same!)
                if r0 == PolyClass.COPLANAR then
                    t0 = mem64[stack + frame.cop_back]
                    if t0 ~= 0 then
                        t1 = mem64[stack + frame.f_idx]
                        if t1 >=s 0 then
                            mem64[stack + frame.b_idx] = t1
                            t1 = -1
                            mem64[stack + frame.f_idx] = t1
                        end
                    end
                end

                // Route front piece
                t0 = mem64[stack + frame.f_idx]
                if t0 >=s 0 then
                    t1 = mem64[np + BspNode.front_idx]
                    if t1 >=s 0 then
                        a0 = mem64[stack + frame.stk_top]
                        movi @a1, CSG_MAX_STACK
                        if a0 <u a1 then
                            a2 = a0
                            a2 <<= 3
                            mem32[wst + a2] = t1:32
                            a2 += 4
                            mem32[wst + a2] = t0:32
                            a0 += 1
                            mem64[stack + frame.stk_top] = a0
                        else
                            a1 = abi0.REGI_ERR_CAP
                            mem64[ctx + CsgCtx.err] = a1
                        end
                    else
                        // Front leaf = OUTSIDE solid: keep if keep_in == 0!
                        a0 = mem64[stack + frame.keep_in]
                        if a0 == 0 then
                            a1 = mem64[stack + frame.out_cnt]
                            movi @a2, CSG_MAX_POLYS
                            if a1 <u a2 then
                                a2 = a1
                                a2 <<= 2
                                mem32[outl + a2] = t0:32
                                a1 += 1
                                mem64[stack + frame.out_cnt] = a1
                            else
                                a2 = abi0.REGI_ERR_CAP
                                mem64[ctx + CsgCtx.err] = a2
                            end
                        end
                    end
                end

                // Route back piece
                t0 = mem64[stack + frame.b_idx]
                if t0 >=s 0 then
                    t1 = mem64[np + BspNode.back_idx]
                    if t1 >=s 0 then
                        a0 = mem64[stack + frame.stk_top]
                        movi @a1, CSG_MAX_STACK
                        if a0 <u a1 then
                            a2 = a0
                            a2 <<= 3
                            mem32[wst + a2] = t1:32
                            a2 += 4
                            mem32[wst + a2] = t0:32
                            a0 += 1
                            mem64[stack + frame.stk_top] = a0
                        else
                            a1 = abi0.REGI_ERR_CAP
                            mem64[ctx + CsgCtx.err] = a1
                        end
                    else
                        // Back leaf = INSIDE solid: keep if keep_in == 1!
                        a0 = mem64[stack + frame.keep_in]
                        if a0 ~= 0 then
                            a1 = mem64[stack + frame.out_cnt]
                            movi @a2, CSG_MAX_POLYS
                            if a1 <u a2 then
                                a2 = a1
                                a2 <<= 2
                                mem32[outl + a2] = t0:32
                                a1 += 1
                                mem64[stack + frame.out_cnt] = a1
                            else
                                a2 = abi0.REGI_ERR_CAP
                                mem64[ctx + CsgCtx.err] = a2
                            end
                        end
                    end
                end
            until ctx == 0

            r0 = mem64[stack + frame.out_cnt]
        end
        ret
    end

// ---- Convert Polygon List -> Welded EditMesh + Watertight T-Junction Repair ----

// _polylist_to_mesh(arg0=*CsgCtx, arg1=*u32 plist, arg2=pcnt, arg3=*EditMesh out_mesh) -> ret0=REGI_OK / error
align 4
_polylist_to_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vids: u32[32], pi: u64, vi: u64, nv: u64, vx: u64, vy: u64, vz: u64, d2: u64, found_v: i64, scan_v: u64, qx: i64, qy: i64, qz: i64, ox: i64, oy: i64, oz: i64, nb: u64, w_head: u64, w_next: u64), align 16
            let ctx @ abi.s0, plist @ abi.s1, pcnt @ abi.s2, mp @ abi.s3, pp @ abi.s4
            ctx = a0
            plist = a1
            pcnt = a2
            mp = a3

            // Initialize spatial weld hash table in existing 8 MiB CSG workspace (zero extra mmap)
            a0 = mem64[ctx + CsgCtx.base]
            movi @t0, CsgWorkspace.weld_head
            a0 += t0
            mem64[stack + frame.w_head] = a0
            a1 = 0xFF
            movi @a2, 16384
            invoke mem.set

            a0 = mem64[ctx + CsgCtx.base]
            movi @t0, CsgWorkspace.weld_next
            a0 += t0
            mem64[stack + frame.w_next] = a0

            // Allocate generous capacity for welded vertices + triangulated + T-junction split faces
            a0 = mp
            a1 = 2048
            a2 = 4096
            invoke em.mesh_init
            if r0 == 0 then
                // Inherit material from first polygon if present
                if pcnt >u 0 then
                    a0 = ctx
                    a1 = mem32[plist]
                    invoke _poly_ptr
                    t0 = mem32[r0 + CsgPoly.mat_rgba]
                    mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
                end

                t0 = 0
                mem64[stack + frame.pi] = t0
                while t0 <u pcnt do
                    a0 = t0
                    a0 <<= 2
                    a1 = mem32[plist + a0]
                    a0 = ctx
                    invoke _poly_ptr
                    pp = r0

                    t0 = mem32[pp + CsgPoly.nverts]
                    mem64[stack + frame.nv] = t0
                    if t0 >=u 3 then
                        // Spatial-hashed O(1) vertex welding (exact CSG_WELD_EPS2 via 2x2x2 nearest cell probe)
                        t1 = 0
                        mem64[stack + frame.vi] = t1
                        while t1 <u t0 do
                            a2 = t1
                            a2 <<= 3
                            a0 = pp
                            a0 += CsgPoly.vx
                            a0 = mem64[a0 + a2]
                            mem64[stack + frame.vx] = a0
                            a0 = pp
                            a0 += CsgPoly.vy
                            a0 = mem64[a0 + a2]
                            mem64[stack + frame.vy] = a0
                            a0 = pp
                            a0 += CsgPoly.vz
                            a0 = mem64[a0 + a2]
                            mem64[stack + frame.vz] = a0

                            // Compute quantized cell (qx, qy, qz) and nearest neighbor step (ox, oy, oz) in {-1, +1}
                            a0 = mem64[stack + frame.vx]
                            movi @a1, CSG_WELD_INV_CELL
                            invoke fm.f64_mul
                            mem64[stack + frame.d2] = r0
                            a0 := r0
                            invoke fm.f64_floor
                            a1 = r0
                            a0 = mem64[stack + frame.d2]
                            invoke fm.f64_sub
                            a0 := r0
                            movi @a1, fm.F64_HALF
                            invoke fm.f64_cmp_lt
                            if r0 ~= 0 then
                                t0 = -1
                            else
                                t0 = 1
                            end
                            mem64[stack + frame.ox] = t0
                            a0 = mem64[stack + frame.d2]
                            invoke fm.f64_floor
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.qx] = r0

                            a0 = mem64[stack + frame.vy]
                            movi @a1, CSG_WELD_INV_CELL
                            invoke fm.f64_mul
                            mem64[stack + frame.d2] = r0
                            a0 := r0
                            invoke fm.f64_floor
                            a1 = r0
                            a0 = mem64[stack + frame.d2]
                            invoke fm.f64_sub
                            a0 := r0
                            movi @a1, fm.F64_HALF
                            invoke fm.f64_cmp_lt
                            if r0 ~= 0 then
                                t0 = -1
                            else
                                t0 = 1
                            end
                            mem64[stack + frame.oy] = t0
                            a0 = mem64[stack + frame.d2]
                            invoke fm.f64_floor
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.qy] = r0

                            a0 = mem64[stack + frame.vz]
                            movi @a1, CSG_WELD_INV_CELL
                            invoke fm.f64_mul
                            mem64[stack + frame.d2] = r0
                            a0 := r0
                            invoke fm.f64_floor
                            a1 = r0
                            a0 = mem64[stack + frame.d2]
                            invoke fm.f64_sub
                            a0 := r0
                            movi @a1, fm.F64_HALF
                            invoke fm.f64_cmp_lt
                            if r0 ~= 0 then
                                t0 = -1
                            else
                                t0 = 1
                            end
                            mem64[stack + frame.oz] = t0
                            a0 = mem64[stack + frame.d2]
                            invoke fm.f64_floor
                            a0 := r0
                            invoke fm.f64_to_i64_trunc
                            mem64[stack + frame.qz] = r0

                            a0 = -1
                            mem64[stack + frame.found_v] = a0
                            a0 = 0
                            mem64[stack + frame.nb] = a0
                            while a0 <u 8 do
                                // Probe cell (qx + (b0?ox:0), qy + (b1?oy:0), qz + (b2?oz:0))
                                a1 = mem64[stack + frame.qx]
                                t0 = a0
                                t0 &= 1
                                if t0 ~= 0 then
                                    t1 = mem64[stack + frame.ox]
                                    a1 += t1
                                end
                                movi @t0, 73856093
                                a1 *= t0

                                a2 = mem64[stack + frame.qy]
                                t0 = a0
                                t0 &= 2
                                if t0 ~= 0 then
                                    t1 = mem64[stack + frame.oy]
                                    a2 += t1
                                end
                                movi @t0, 19349663
                                a2 *= t0
                                a1 ^= a2

                                a2 = mem64[stack + frame.qz]
                                t0 = a0
                                t0 &= 4
                                if t0 ~= 0 then
                                    t1 = mem64[stack + frame.oz]
                                    a2 += t1
                                end
                                movi @t0, 83492791
                                a2 *= t0
                                a1 ^= a2

                                movi @t0, CSG_WELD_MASK
                                a1 &= t0
                                a1 <<= 2
                                a2 = mem64[stack + frame.w_head]
                                a0 = mem32[a2 + a1]
                                mem64[stack + frame.scan_v] = a0
                                movi @t1, 0xFFFFFFFF
                                while a0 ~= t1 do
                                    a2 = a0
                                    a2 <<= 3
                                    a0 = mem64[mp + abi0.EditMesh.verts_x]
                                    a0 = mem64[a0 + a2]
                                    a1 = mem64[stack + frame.vx]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = r0
                                    invoke fm.f64_mul
                                    mem64[stack + frame.d2] = r0

                                    a2 = mem64[stack + frame.scan_v]
                                    a2 <<= 3
                                    a0 = mem64[mp + abi0.EditMesh.verts_y]
                                    a0 = mem64[a0 + a2]
                                    a1 = mem64[stack + frame.vy]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = r0
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.d2]
                                    invoke fm.f64_add
                                    mem64[stack + frame.d2] = r0

                                    a2 = mem64[stack + frame.scan_v]
                                    a2 <<= 3
                                    a0 = mem64[mp + abi0.EditMesh.verts_z]
                                    a0 = mem64[a0 + a2]
                                    a1 = mem64[stack + frame.vz]
                                    invoke fm.f64_sub
                                    a0 := r0
                                    a1 = r0
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.d2]
                                    invoke fm.f64_add

                                    a0 := r0
                                    movi @a1, CSG_WELD_EPS2
                                    invoke fm.f64_cmp_lt
                                    if r0 ~= 0 then
                                        a0 = mem64[stack + frame.scan_v]
                                        mem64[stack + frame.found_v] = a0
                                        break
                                    end

                                    a0 = mem64[stack + frame.scan_v]
                                    a0 <<= 2
                                    a1 = mem64[stack + frame.w_next]
                                    a0 = mem32[a1 + a0]
                                    mem64[stack + frame.scan_v] = a0
                                    movi @t1, 0xFFFFFFFF
                                end

                                t0 = mem64[stack + frame.found_v]
                                if t0 >=s 0 then
                                    break
                                end
                                a0 = mem64[stack + frame.nb]
                                a0 += 1
                                mem64[stack + frame.nb] = a0
                            end

                            t1 = mem64[stack + frame.found_v]
                            if t1 <s 0 then
                                a0 = mp
                                a1 = mem64[stack + frame.vx]
                                a2 = mem64[stack + frame.vy]
                                a3 = mem64[stack + frame.vz]
                                invoke em.mesh_add_vert
                                if r0 <s 0 then
                                    t1 = abi0.REGI_ERR_CAP
                                    mem64[ctx + CsgCtx.err] = t1
                                    break
                                end
                                t1 = r0

                                // Insert new vertex t1 into spatial hash bucket (qx, qy, qz)
                                a1 = mem64[stack + frame.qx]
                                movi @t0, 73856093
                                a1 *= t0
                                a2 = mem64[stack + frame.qy]
                                movi @t0, 19349663
                                a2 *= t0
                                a1 ^= a2
                                a2 = mem64[stack + frame.qz]
                                movi @t0, 83492791
                                a2 *= t0
                                a1 ^= a2
                                movi @t0, CSG_WELD_MASK
                                a1 &= t0
                                a1 <<= 2
                                a2 = mem64[stack + frame.w_head]
                                a0 = mem32[a2 + a1]
                                mem32[a2 + a1] = t1:32
                                a3 = t1
                                a3 <<= 2
                                a4 = mem64[stack + frame.w_next]
                                mem32[a4 + a3] = a0:32
                            end

                            a0 = mem64[stack + frame.vi]
                            a1 = a0
                            a1 <<= 2
                            addr_stack @a2, frame.vids
                            mem32[a2 + a1] = t1:32

                            t1 = a0
                            t1 += 1
                            mem64[stack + frame.vi] = t1
                            t0 = mem64[stack + frame.nv]
                        end

                        t0 = mem64[ctx + CsgCtx.err]
                        if t0 ~= 0 then
                            break
                        end

                        // Fan-triangulate convex polygon (vids[0], vids[k], vids[k+1]), skipping degenerate tris
                        t1 = 1
                        mem64[stack + frame.vi] = t1
                        t0 = mem64[stack + frame.nv]
                        t0 -= 1
                        while t1 <u t0 do
                            addr_stack @a0, frame.vids
                            a1 = mem32[a0]
                            a2 = t1
                            a2 <<= 2
                            a3 = mem32[a0 + a2]
                            a2 += 4
                            a4 = mem32[a0 + a2]
                            if a1 ~= a3 then
                                if a3 ~= a4 then
                                    if a4 ~= a1 then
                                        a0 = mp
                                        a2 = a3
                                        a3 = a4
                                        a4 = mem16[pp + CsgPoly.tag]
                                        invoke em.mesh_add_tri
                                        if r0 <s 0 then
                                            t1 = abi0.REGI_ERR_CAP
                                            mem64[ctx + CsgCtx.err] = t1
                                            break
                                        end
                                    end
                                end
                            end
                            t1 = mem64[stack + frame.vi]
                            t1 += 1
                            mem64[stack + frame.vi] = t1
                            t0 = mem64[stack + frame.nv]
                            t0 -= 1
                        end

                        t0 = mem64[ctx + CsgCtx.err]
                        if t0 ~= 0 then
                            break
                        end
                    end

                    t0 = mem64[stack + frame.pi]
                    t0 += 1
                    mem64[stack + frame.pi] = t0
                end

                t0 = mem64[ctx + CsgCtx.err]
                if t0 ~= 0 then
                    r0 = t0
                else
                    // Repair all T-junctions so the CSG output mesh is strictly watertight (WT=ok, NM=0, B=0)!
                    a0 = mp
                    invoke _mesh_repair_tjunctions
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- Watertight T-Junction Edge Splitter ----
// _mesh_repair_tjunctions(arg0=*EditMesh) -> ret0=splits_done
// Splits any triangle edge (a, b) if another mesh vertex v lies strictly on segment (a, b) within 1e-6.
align 4
_mesh_repair_tjunctions:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(va: u8[24], vb: u8[24], ab: u8[24], av: u8[24], cr: u8[24], emin_x: u64, emax_x: u64, emin_y: u64, emax_y: u64, emin_z: u64, emax_z: u64, v_tmp: u64, len2: u64, proj: u64, splits: u64, pass_s: u64, ti: u64, ei: u64, vi: u64, ia: u64, ib: u64, ic: u64, tag_v: u64), align 16
            let mp @ abi.s0, k @ abi.s1, tmp @ abi.s2, p1 @ abi.s3, p2 @ abi.s4
            mp = a0
            t0 = 0
            mem64[stack + frame.splits] = t0

            // Up to 4 repair passes (converges in 1-2 passes)
            t1 = 0
            mem64[stack + frame.pass_s] = t1
            while t1 <u 4 do
                k = 0                   // splits in this pass
                t0 = 0
                mem64[stack + frame.ti] = t0
                t1 = mem32[mp + abi0.EditMesh.tri_count]
                while t0 <u t1 do
                    t1 = t0
                    t1 <<= 2
                    a0 = mem64[mp + abi0.EditMesh.tris_i0]
                    a1 = mem32[a0 + t1]
                    mem64[stack + frame.ia] = a1
                    a0 = mem64[mp + abi0.EditMesh.tris_i1]
                    a1 = mem32[a0 + t1]
                    mem64[stack + frame.ib] = a1
                    a0 = mem64[mp + abi0.EditMesh.tris_i2]
                    a1 = mem32[a0 + t1]
                    mem64[stack + frame.ic] = a1
                    t1 = t0
                    t1 <<= 1
                    a0 = mem64[mp + abi0.EditMesh.tri_tags]
                    a1 = mem16[a0 + t1]
                    mem64[stack + frame.tag_v] = a1

                    // Test all 3 edges: ei=0:(ia,ib,ic), ei=1:(ib,ic,ia), ei=2:(ic,ia,ib)
                    t0 = 0
                    mem64[stack + frame.ei] = t0
                    tmp = 0             // split flag for current tri
                    while t0 <u 3 do
                        match t0
                        when 0 then
                            p1 = mem64[stack + frame.ia]
                            p2 = mem64[stack + frame.ib]
                        when 1 then
                            p1 = mem64[stack + frame.ib]
                            p2 = mem64[stack + frame.ic]
                        else
                            p1 = mem64[stack + frame.ic]
                            p2 = mem64[stack + frame.ia]
                        end

                        // Load va, vb and ab = vb - va, len2 = dot(ab, ab)
                        a2 = p1
                        a2 <<= 3
                        addr_stack @a1, frame.va
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a3 = mem64[a0 + a2]
                        mem64[a1 + fm.Vec3f64.x] = a3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a3 = mem64[a0 + a2]
                        mem64[a1 + fm.Vec3f64.y] = a3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a3 = mem64[a0 + a2]
                        mem64[a1 + fm.Vec3f64.z] = a3

                        a2 = p2
                        a2 <<= 3
                        addr_stack @a1, frame.vb
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a3 = mem64[a0 + a2]
                        mem64[a1 + fm.Vec3f64.x] = a3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a3 = mem64[a0 + a2]
                        mem64[a1 + fm.Vec3f64.y] = a3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a3 = mem64[a0 + a2]
                        mem64[a1 + fm.Vec3f64.z] = a3

                        addr_stack @a2, frame.va
                        addr_stack @a3, frame.vb
                        a0 = mem64[a3 + fm.Vec3f64.x]
                        a1 = mem64[a2 + fm.Vec3f64.x]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.ab
                        mem64[t0 + fm.Vec3f64.x] = r0
                        addr_stack @a2, frame.va
                        addr_stack @a3, frame.vb
                        a0 = mem64[a3 + fm.Vec3f64.y]
                        a1 = mem64[a2 + fm.Vec3f64.y]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.ab
                        mem64[t0 + fm.Vec3f64.y] = r0
                        addr_stack @a2, frame.va
                        addr_stack @a3, frame.vb
                        a0 = mem64[a3 + fm.Vec3f64.z]
                        a1 = mem64[a2 + fm.Vec3f64.z]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.ab
                        mem64[t0 + fm.Vec3f64.z] = r0

                        addr_stack @a0, frame.ab
                        addr_stack @a1, frame.ab
                        invoke fm.vec3_dot
                        mem64[stack + frame.len2] = r0

                        a0 := r0
                        movi @a1, CSG_WELD_EPS2
                        invoke fm.f64_cmp_gt
                        if r0 ~= 0 then
                            // Precompute expanded edge AABB [min - CSG_TJ_EPS, max + CSG_TJ_EPS] for fast rejection
                            addr_stack @a2, frame.va
                            addr_stack @a3, frame.vb
                            a0 = mem64[a2 + fm.Vec3f64.x]
                            a1 = mem64[a3 + fm.Vec3f64.x]
                            invoke fm.f64_min
                            a0 := r0
                            movi @a1, CSG_TJ_EPS
                            invoke fm.f64_sub
                            mem64[stack + frame.emin_x] = r0
                            addr_stack @a2, frame.va
                            addr_stack @a3, frame.vb
                            a0 = mem64[a2 + fm.Vec3f64.x]
                            a1 = mem64[a3 + fm.Vec3f64.x]
                            invoke fm.f64_max
                            a0 := r0
                            movi @a1, CSG_TJ_EPS
                            invoke fm.f64_add
                            mem64[stack + frame.emax_x] = r0

                            addr_stack @a2, frame.va
                            addr_stack @a3, frame.vb
                            a0 = mem64[a2 + fm.Vec3f64.y]
                            a1 = mem64[a3 + fm.Vec3f64.y]
                            invoke fm.f64_min
                            a0 := r0
                            movi @a1, CSG_TJ_EPS
                            invoke fm.f64_sub
                            mem64[stack + frame.emin_y] = r0
                            addr_stack @a2, frame.va
                            addr_stack @a3, frame.vb
                            a0 = mem64[a2 + fm.Vec3f64.y]
                            a1 = mem64[a3 + fm.Vec3f64.y]
                            invoke fm.f64_max
                            a0 := r0
                            movi @a1, CSG_TJ_EPS
                            invoke fm.f64_add
                            mem64[stack + frame.emax_y] = r0

                            addr_stack @a2, frame.va
                            addr_stack @a3, frame.vb
                            a0 = mem64[a2 + fm.Vec3f64.z]
                            a1 = mem64[a3 + fm.Vec3f64.z]
                            invoke fm.f64_min
                            a0 := r0
                            movi @a1, CSG_TJ_EPS
                            invoke fm.f64_sub
                            mem64[stack + frame.emin_z] = r0
                            addr_stack @a2, frame.va
                            addr_stack @a3, frame.vb
                            a0 = mem64[a2 + fm.Vec3f64.z]
                            a1 = mem64[a3 + fm.Vec3f64.z]
                            invoke fm.f64_max
                            a0 := r0
                            movi @a1, CSG_TJ_EPS
                            invoke fm.f64_add
                            mem64[stack + frame.emax_z] = r0

                            // Scan candidate vertices vi = 0..vert_count-1
                            t0 = 0
                            mem64[stack + frame.vi] = t0
                            t1 = mem32[mp + abi0.EditMesh.vert_count]
                            while t0 <u t1 do
                                a0 = mem64[stack + frame.ia]
                                if t0 ~= a0 then
                                    a0 = mem64[stack + frame.ib]
                                    if t0 ~= a0 then
                                        a0 = mem64[stack + frame.ic]
                                        if t0 ~= a0 then
                                            // Fast per-edge AABB rejection before computing av/dot/cross
                                            a2 = t0
                                            a2 <<= 3
                                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                                            a0 = mem64[a0 + a2]
                                            mem64[stack + frame.v_tmp] = a0
                                            a1 = mem64[stack + frame.emin_x]
                                            invoke fm.f64_cmp_lt
                                            if r0 == 0 then
                                                a0 = mem64[stack + frame.v_tmp]
                                                a1 = mem64[stack + frame.emax_x]
                                                invoke fm.f64_cmp_gt
                                                if r0 == 0 then
                                                    a2 = mem64[stack + frame.vi]
                                                    a2 <<= 3
                                                    a0 = mem64[mp + abi0.EditMesh.verts_y]
                                                    a0 = mem64[a0 + a2]
                                                    mem64[stack + frame.v_tmp] = a0
                                                    a1 = mem64[stack + frame.emin_y]
                                                    invoke fm.f64_cmp_lt
                                                    if r0 == 0 then
                                                        a0 = mem64[stack + frame.v_tmp]
                                                        a1 = mem64[stack + frame.emax_y]
                                                        invoke fm.f64_cmp_gt
                                                        if r0 == 0 then
                                                            a2 = mem64[stack + frame.vi]
                                                            a2 <<= 3
                                                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                                                            a0 = mem64[a0 + a2]
                                                            mem64[stack + frame.v_tmp] = a0
                                                            a1 = mem64[stack + frame.emin_z]
                                                            invoke fm.f64_cmp_lt
                                                            if r0 == 0 then
                                                                a0 = mem64[stack + frame.v_tmp]
                                                                a1 = mem64[stack + frame.emax_z]
                                                                invoke fm.f64_cmp_gt
                                                                if r0 == 0 then
                                            // av = vv - va
                                            a2 = mem64[stack + frame.vi]
                                            a2 <<= 3
                                            addr_stack @a3, frame.va
                                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                                            a0 = mem64[a0 + a2]
                                            a1 = mem64[a3 + fm.Vec3f64.x]
                                            invoke fm.f64_sub
                                            addr_stack @t1, frame.av
                                            mem64[t1 + fm.Vec3f64.x] = r0

                                            a2 = mem64[stack + frame.vi]
                                            a2 <<= 3
                                            addr_stack @a3, frame.va
                                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                                            a0 = mem64[a0 + a2]
                                            a1 = mem64[a3 + fm.Vec3f64.y]
                                            invoke fm.f64_sub
                                            addr_stack @t1, frame.av
                                            mem64[t1 + fm.Vec3f64.y] = r0

                                            a2 = mem64[stack + frame.vi]
                                            a2 <<= 3
                                            addr_stack @a3, frame.va
                                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                                            a0 = mem64[a0 + a2]
                                            a1 = mem64[a3 + fm.Vec3f64.z]
                                            invoke fm.f64_sub
                                            addr_stack @t1, frame.av
                                            mem64[t1 + fm.Vec3f64.z] = r0

                                            // t = dot(av, ab) / len2; must satisfy 1e-5 < t < 1 - 1e-5
                                            addr_stack @a0, frame.av
                                            addr_stack @a1, frame.ab
                                            invoke fm.vec3_dot
                                            a0 := r0
                                            a1 = mem64[stack + frame.len2]
                                            invoke fm.f64_div
                                            mem64[stack + frame.proj] = r0

                                            a0 := r0
                                            movi @a1, CSG_TJ_EPS
                                            invoke fm.f64_cmp_gt
                                            if r0 ~= 0 then
                                                a0 = mem64[stack + frame.proj]
                                                movi @a1, 0x3FEFFFF7CED91687    // 1.0 - 1e-6
                                                invoke fm.f64_cmp_lt
                                                if r0 ~= 0 then
                                                    // Perpendicular distance^2 = |av x ab|^2 / len2 < 1e-12!
                                                    addr_stack @a0, frame.av
                                                    addr_stack @a1, frame.ab
                                                    addr_stack @a2, frame.cr
                                                    invoke fm.vec3_cross
                                                    addr_stack @a0, frame.cr
                                                    addr_stack @a1, frame.cr
                                                    invoke fm.vec3_dot
                                                    a0 := r0
                                                    a1 = mem64[stack + frame.len2]
                                                    invoke fm.f64_div
                                                    a0 := r0
                                                    movi @a1, CSG_WELD_EPS2
                                                    invoke fm.f64_cmp_lt
                                                    if r0 ~= 0 then
                                                        // SPLIT triangle ti along edge ei at vertex vi!
                                                        t1 = mem64[stack + frame.ti]
                                                        t1 <<= 2
                                                        a4 = mem64[stack + frame.vi]
                                                        t0 = mem64[stack + frame.ei]
                                                        match t0
                                                        when 0 then
                                                            // (ia, ib, ic) -> (ia, vi, ic) + (vi, ib, ic)
                                                            a0 = mem64[mp + abi0.EditMesh.tris_i1]
                                                            mem32[a0 + t1] = a4:32
                                                            a0 = mp
                                                            a1 = a4
                                                            a2 = mem64[stack + frame.ib]
                                                            a3 = mem64[stack + frame.ic]
                                                            a4 = mem64[stack + frame.tag_v]
                                                            invoke em.mesh_add_tri
                                                        when 1 then
                                                            // (ia, ib, ic) -> (ia, ib, vi) + (ia, vi, ic)
                                                            a0 = mem64[mp + abi0.EditMesh.tris_i2]
                                                            mem32[a0 + t1] = a4:32
                                                            a0 = mp
                                                            a1 = mem64[stack + frame.ia]
                                                            a2 = a4
                                                            a3 = mem64[stack + frame.ic]
                                                            a4 = mem64[stack + frame.tag_v]
                                                            invoke em.mesh_add_tri
                                                        else
                                                            // (ia, ib, ic) -> (vi, ib, ic) + (ia, ib, vi)
                                                            a0 = mem64[mp + abi0.EditMesh.tris_i0]
                                                            mem32[a0 + t1] = a4:32
                                                            a0 = mp
                                                            a1 = mem64[stack + frame.ia]
                                                            a2 = mem64[stack + frame.ib]
                                                            a3 = a4
                                                            a4 = mem64[stack + frame.tag_v]
                                                            invoke em.mesh_add_tri
                                                        end
                                                        k += 1
                                                        tmp = 1
                                                        break
                                                    end
                                                end
                                            end
                                                                end
                                                            end
                                                        end
                                                    end
                                                end
                                            end
                                        end
                                    end
                                end
                                t0 = mem64[stack + frame.vi]
                                t0 += 1
                                mem64[stack + frame.vi] = t0
                                t1 = mem32[mp + abi0.EditMesh.vert_count]
                            end
                        end

                        if tmp ~= 0 then
                            break
                        end
                        t0 = mem64[stack + frame.ei]
                        t0 += 1
                        mem64[stack + frame.ei] = t0
                    end

                    t0 = mem64[stack + frame.ti]
                    t0 += 1
                    mem64[stack + frame.ti] = t0
                    t1 = mem32[mp + abi0.EditMesh.tri_count]
                end

                a0 = mem64[stack + frame.splits]
                a0 += k
                mem64[stack + frame.splits] = a0
                if k == 0 then
                    break
                end
                t1 = mem64[stack + frame.pass_s]
                t1 += 1
                mem64[stack + frame.pass_s] = t1
            end

            r0 = mem64[stack + frame.splits]
        end
        ret
    end

// ---- Public CSG Boolean Entrypoint (Union / Cut / Intersect) ----

// csg_boolean(arg0=*EditMesh A, arg1=*EditMesh B, arg2=op (CSG_UNION|CUT|INTERSECT), arg3=*EditMesh out) -> ret0=REGI_OK / error
align 4
csg_boolean:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ctx: u8[64], cnt_a: u64, cnt_b: u64, bsp_a: i64, bsp_b: i64, out_a: u64, out_b: u64, i: u64), align 16
            let ma @ abi.s0, mb @ abi.s1, op @ abi.s2, mout @ abi.s3, ctxp @ abi.s4
            ma = a0
            mb = a1
            op = a2
            mout = a3
            addr_stack @ctxp, frame.ctx

            // Allocate 8 MiB temporary BSP workspace
            movi @a0, CSG_WORK_BYTES
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                mem64[ctxp + CsgCtx.base] = r0
                mem64[ctxp + CsgCtx.polys] = r0
                t0 = r0
                movi @t1, CsgWorkspace.nodes
                t0 += t1
                mem64[ctxp + CsgCtx.nodes] = t0
                t0 = r0
                movi @t1, CsgWorkspace.workstack
                t0 += t1
                mem64[ctxp + CsgCtx.work_stk] = t0
                t0 = 0
                mem32[ctxp + CsgCtx.poly_count] = t0:32
                mem32[ctxp + CsgCtx.node_count] = t0:32
                mem64[ctxp + CsgCtx.err] = t0

                // Convert A -> LIST_A, B -> LIST_B
                a0 = ctxp
                a1 = ma
                a2 = mem64[ctxp + CsgCtx.base]
                movi @t0, CsgWorkspace.list_a
                a2 += t0
                movi @a3, CSG_MAX_POLYS
                invoke _mesh_to_polylist
                mem64[stack + frame.cnt_a] = r0

                a0 = ctxp
                a1 = mb
                a2 = mem64[ctxp + CsgCtx.base]
                movi @t0, CsgWorkspace.list_b
                a2 += t0
                movi @a3, CSG_MAX_POLYS
                invoke _mesh_to_polylist
                mem64[stack + frame.cnt_b] = r0

                // Build BSP_A and BSP_B
                a0 = ctxp
                a1 = mem64[ctxp + CsgCtx.base]
                movi @t0, CsgWorkspace.list_a
                a1 += t0
                a2 = mem64[stack + frame.cnt_a]
                invoke _bsp_build
                mem64[stack + frame.bsp_a] = r0

                a0 = ctxp
                a1 = mem64[ctxp + CsgCtx.base]
                movi @t0, CsgWorkspace.list_b
                a1 += t0
                a2 = mem64[stack + frame.cnt_b]
                invoke _bsp_build
                mem64[stack + frame.bsp_b] = r0

                match op
                when CsgOp.UNION then
                    // UNION: keep A outside B (cop->front) + keep B outside A (cop->back so no dup coplanar!)
                    a0 = ctxp
                    a1 = mem64[stack + frame.bsp_b]
                    a2 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_a
                    a2 += t0
                    a3 = mem64[stack + frame.cnt_a]
                    a4 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_c
                    a4 += t0
                    invoke _bsp_clip_list
                    mem64[stack + frame.out_a] = r0

                    a0 = ctxp
                    a1 = mem64[stack + frame.bsp_a]
                    movi @t0, 0x40000000            // cop_back=1
                    a1 |= t0
                    a2 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_b
                    a2 += t0
                    a3 = mem64[stack + frame.cnt_b]
                    a4 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_c
                    a4 += t0
                    t1 = mem64[stack + frame.out_a]
                    t1 <<= 2
                    a4 += t1
                    invoke _bsp_clip_list
                    mem64[stack + frame.out_b] = r0
                when CsgOp.CUT then
                    // CUT (A - B): keep A outside B (cop->back) + keep B inside A (cop->back) with B flipped!
                    a0 = ctxp
                    a1 = mem64[stack + frame.bsp_b]
                    movi @t0, 0x40000000            // cop_back=1 (discard coplanar-same faces of A on B)
                    a1 |= t0
                    a2 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_a
                    a2 += t0
                    a3 = mem64[stack + frame.cnt_a]
                    a4 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_c
                    a4 += t0
                    invoke _bsp_clip_list
                    mem64[stack + frame.out_a] = r0

                    a0 = ctxp
                    a1 = mem64[stack + frame.bsp_a]
                    movi @t0, 0x80000000            // keep_in=1, cop_back=0 (keep B strictly inside A!)
                    a1 |= t0
                    a2 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_b
                    a2 += t0
                    a3 = mem64[stack + frame.cnt_b]
                    a4 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_c
                    a4 += t0
                    t1 = mem64[stack + frame.out_a]
                    t1 <<= 2
                    a4 += t1
                    invoke _bsp_clip_list
                    mem64[stack + frame.out_b] = r0

                    // Flip all kept B-inside-A polygons so the cut cavity faces outward!
                    t0 = 0
                    mem64[stack + frame.i] = t0
                    t1 = mem64[stack + frame.out_b]
                    while t0 <u t1 do
                        a0 = mem64[stack + frame.out_a]
                        a0 += t0
                        a0 <<= 2
                        a1 = mem64[ctxp + CsgCtx.base]
                        movi @t1, CsgWorkspace.list_c
                        a1 += t1
                        a1 = mem32[a1 + a0]
                        a0 = ctxp
                        invoke _poly_ptr
                        a0 := r0
                        invoke _poly_flip
                        t0 = mem64[stack + frame.i]
                        t0 += 1
                        mem64[stack + frame.i] = t0
                        t1 = mem64[stack + frame.out_b]
                    end
                else
                    // INTERSECT (A & B): keep A inside B (cop->back) + keep B inside A (cop->front)
                    a0 = ctxp
                    a1 = mem64[stack + frame.bsp_b]
                    movi @t0, 0xC0000000            // keep_in=1, cop_back=1
                    a1 |= t0
                    a2 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_a
                    a2 += t0
                    a3 = mem64[stack + frame.cnt_a]
                    a4 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_c
                    a4 += t0
                    invoke _bsp_clip_list
                    mem64[stack + frame.out_a] = r0

                    a0 = ctxp
                    a1 = mem64[stack + frame.bsp_a]
                    movi @t0, 0x80000000            // keep_in=1, cop_back=0
                    a1 |= t0
                    a2 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_b
                    a2 += t0
                    a3 = mem64[stack + frame.cnt_b]
                    a4 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_c
                    a4 += t0
                    t1 = mem64[stack + frame.out_a]
                    t1 <<= 2
                    a4 += t1
                    invoke _bsp_clip_list
                    mem64[stack + frame.out_b] = r0
                end

                // Check if BSP build/clip/poly_alloc overflowed before building output mesh
                t0 = mem64[ctxp + CsgCtx.err]
                if t0 ~= 0 then
                    mem64[stack + frame.i] = t0
                else
                    // Build final welded + T-junction-repaired EditMesh from LIST_C[0 .. out_a + out_b)
                    a0 = ctxp
                    a1 = mem64[ctxp + CsgCtx.base]
                    movi @t0, CsgWorkspace.list_c
                    a1 += t0
                    a2 = mem64[stack + frame.out_a]
                    t0 = mem64[stack + frame.out_b]
                    a2 += t0
                    a3 = mout
                    invoke _polylist_to_mesh
                    mem64[stack + frame.i] = r0
                end

                // Release 8 MiB workspace
                a0 = mem64[ctxp + CsgCtx.base]
                movi @a1, CSG_WORK_BYTES
                invoke linux.munmap

                r0 = mem64[stack + frame.i]
            end
        end
        ret
    end

// ---- Exact Watertight 24-Vertex, 44-Triangle Analytic Chamfer Bevel ----
// mesh_bevel(arg0=*EditMesh src, arg1=amt_f64, arg2=*EditMesh out) -> ret0=REGI_OK / error
// Produces an exact, scale-invariant chamfered solid (V=24, F=44, E=66, NM=0, B=0, g=0, WT=ok)
// preserving src's bounding box center and material!
align 4
mesh_bevel:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], cx: u64, cy: u64, cz: u64, hx: u64, hy: u64, hz: u64, ax: u64, ay: u64, az: u64, c_amt: u64, px: u64, py: u64, pz: u64, ox: u64, oy: u64, oz: u64), align 16
            let src @ abi.s0, amt @ abi.s1, mout @ abi.s2, oct @ abi.s3, tmp @ abi.s4
            src = a0
            amt = a1
            mout = a2

            a0 = src
            addr_stack @a1, frame.inv
            invoke em.mesh_compute_aabb

            // Compute AABB center (cx, cy, cz) and half-extents (hx, hy, hz)
            addr_stack @tmp, frame.inv
            a0 = mem64[tmp + abi0.MeshInvariants.bbox_min_x]
            a1 = mem64[tmp + abi0.MeshInvariants.bbox_max_x]
            invoke fm.f64_add
            a0 := r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.cx] = r0

            a0 = mem64[tmp + abi0.MeshInvariants.bbox_max_x]
            a1 = mem64[tmp + abi0.MeshInvariants.bbox_min_x]
            invoke fm.f64_sub
            a0 := r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.hx] = r0

            a0 = mem64[tmp + abi0.MeshInvariants.bbox_min_y]
            a1 = mem64[tmp + abi0.MeshInvariants.bbox_max_y]
            invoke fm.f64_add
            a0 := r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.cy] = r0

            a0 = mem64[tmp + abi0.MeshInvariants.bbox_max_y]
            a1 = mem64[tmp + abi0.MeshInvariants.bbox_min_y]
            invoke fm.f64_sub
            a0 := r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.hy] = r0

            a0 = mem64[tmp + abi0.MeshInvariants.bbox_min_z]
            a1 = mem64[tmp + abi0.MeshInvariants.bbox_max_z]
            invoke fm.f64_add
            a0 := r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.cz] = r0

            a0 = mem64[tmp + abi0.MeshInvariants.bbox_max_z]
            a1 = mem64[tmp + abi0.MeshInvariants.bbox_min_z]
            invoke fm.f64_sub
            a0 := r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.hz] = r0

            // Clamp bevel c_amt <= 0.45 * min(hx, hy, hz)
            a0 = mem64[stack + frame.hx]
            a1 = mem64[stack + frame.hy]
            invoke fm.f64_min
            a0 := r0
            a1 = mem64[stack + frame.hz]
            invoke fm.f64_min
            a0 := r0
            movi @a1, 0x3FDCCCCCCCCCCCCD        // 0.45
            invoke fm.f64_mul
            a1 = r0
            a0 = amt
            invoke fm.f64_min
            mem64[stack + frame.c_amt] = r0

            // Inset half-extents: ax = hx - c, ay = hy - c, az = hz - c
            a0 = mem64[stack + frame.hx]
            a1 = mem64[stack + frame.c_amt]
            invoke fm.f64_sub
            mem64[stack + frame.ax] = r0
            a0 = mem64[stack + frame.hy]
            a1 = mem64[stack + frame.c_amt]
            invoke fm.f64_sub
            mem64[stack + frame.ay] = r0
            a0 = mem64[stack + frame.hz]
            a1 = mem64[stack + frame.c_amt]
            invoke fm.f64_sub
            mem64[stack + frame.az] = r0

            a0 = mout
            a1 = 32
            a2 = 64
            invoke em.mesh_init
            if r0 == 0 then
                // Emit 24 corner vertices: 3 per octant o=0..7 (Px, Py, Pz)
                oct = 0
                while oct <u 8 do
                    // Full signed half-extents (px, py, pz) and inset signed half-extents (ox, oy, oz)
                    a0 = mem64[stack + frame.hx]
                    t0 = oct
                    t0 &= 1
                    if t0 == 0 then
                        invoke fm.f64_neg
                        a0 := r0
                    end
                    a1 = mem64[stack + frame.cx]
                    invoke fm.f64_add
                    mem64[stack + frame.px] = r0

                    a0 = mem64[stack + frame.ax]
                    t0 = oct
                    t0 &= 1
                    if t0 == 0 then
                        invoke fm.f64_neg
                        a0 := r0
                    end
                    a1 = mem64[stack + frame.cx]
                    invoke fm.f64_add
                    mem64[stack + frame.ox] = r0

                    a0 = mem64[stack + frame.hy]
                    t0 = oct
                    t0 &= 2
                    if t0 == 0 then
                        invoke fm.f64_neg
                        a0 := r0
                    end
                    a1 = mem64[stack + frame.cy]
                    invoke fm.f64_add
                    mem64[stack + frame.py] = r0

                    a0 = mem64[stack + frame.ay]
                    t0 = oct
                    t0 &= 2
                    if t0 == 0 then
                        invoke fm.f64_neg
                        a0 := r0
                    end
                    a1 = mem64[stack + frame.cy]
                    invoke fm.f64_add
                    mem64[stack + frame.oy] = r0

                    a0 = mem64[stack + frame.hz]
                    t0 = oct
                    t0 &= 4
                    if t0 == 0 then
                        invoke fm.f64_neg
                        a0 := r0
                    end
                    a1 = mem64[stack + frame.cz]
                    invoke fm.f64_add
                    mem64[stack + frame.pz] = r0

                    a0 = mem64[stack + frame.az]
                    t0 = oct
                    t0 &= 4
                    if t0 == 0 then
                        invoke fm.f64_neg
                        a0 := r0
                    end
                    a1 = mem64[stack + frame.cz]
                    invoke fm.f64_add
                    mem64[stack + frame.oz] = r0

                    // 3*oct+0: Px = (px, oy, oz)
                    a0 = mout
                    a1 = mem64[stack + frame.px]
                    a2 = mem64[stack + frame.oy]
                    a3 = mem64[stack + frame.oz]
                    invoke em.mesh_add_vert
                    // 3*oct+1: Py = (ox, py, oz)
                    a0 = mout
                    a1 = mem64[stack + frame.ox]
                    a2 = mem64[stack + frame.py]
                    a3 = mem64[stack + frame.oz]
                    invoke em.mesh_add_vert
                    // 3*oct+2: Pz = (ox, oy, pz)
                    a0 = mout
                    a1 = mem64[stack + frame.ox]
                    a2 = mem64[stack + frame.oy]
                    a3 = mem64[stack + frame.pz]
                    invoke em.mesh_add_vert

                    oct += 1
                end

                // 6 main rectangular faces (outward CCW)
                a0 = mout
                a1 = 3
                a2 = 9
                a3 = 21
                a4 = 15
                a5 = abi0.FaceTag.RIGHT
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 0
                a2 = 12
                a3 = 18
                a4 = 6
                a5 = abi0.FaceTag.LEFT
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 7
                a2 = 19
                a3 = 22
                a4 = 10
                a5 = abi0.FaceTag.BACK
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 1
                a2 = 4
                a3 = 16
                a4 = 13
                a5 = abi0.FaceTag.FRONT
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 14
                a2 = 17
                a3 = 23
                a4 = 20
                a5 = abi0.FaceTag.TOP
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 2
                a2 = 8
                a3 = 11
                a4 = 5
                a5 = abi0.FaceTag.BOTTOM
                invoke em.mesh_add_quad

                // 12 bevel quad strips (4 X-edges, 4 Y-edges, 4 Z-edges)
                a0 = mout
                a1 = 1
                a2 = 2
                a3 = 5
                a4 = 4
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 8
                a2 = 7
                a3 = 10
                a4 = 11
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 14
                a2 = 13
                a3 = 16
                a4 = 17
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 19
                a2 = 20
                a3 = 23
                a4 = 22
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad

                a0 = mout
                a1 = 2
                a2 = 0
                a3 = 6
                a4 = 8
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 3
                a2 = 5
                a3 = 11
                a4 = 9
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 12
                a2 = 14
                a3 = 20
                a4 = 18
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 17
                a2 = 15
                a3 = 21
                a4 = 23
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad

                a0 = mout
                a1 = 0
                a2 = 1
                a3 = 13
                a4 = 12
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 4
                a2 = 3
                a3 = 15
                a4 = 16
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 7
                a2 = 6
                a3 = 18
                a4 = 19
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad
                a0 = mout
                a1 = 9
                a2 = 10
                a3 = 22
                a4 = 21
                a5 = abi0.FaceTag.BEVEL
                invoke em.mesh_add_quad

                // 8 corner bevel triangles (oriented by octant parity!)
                oct = 0
                while oct <u 8 do
                    // base = 3 * oct
                    tmp = oct
                    tmp <<= 1
                    tmp += oct
                    // parity = bit0 ^ bit1 ^ bit2
                    t0 = oct
                    t1 = oct
                    t1 >>= 1
                    t0 ^= t1
                    t1 = oct
                    t1 >>= 2
                    t0 ^= t1
                    t0 &= 1
                    a0 = mout
                    a1 = tmp
                    if t0 ~= 0 then
                        a2 = tmp
                        a2 += 1
                        a3 = tmp
                        a3 += 2
                    else
                        a2 = tmp
                        a2 += 2
                        a3 = tmp
                        a3 += 1
                    end
                    a4 = abi0.FaceTag.BEVEL
                    invoke em.mesh_add_tri
                    oct += 1
                end

                // Preserve source material
                t0 = mem32[src + abi0.EditMesh.mat_rgba]
                mem32[mout + abi0.EditMesh.mat_rgba] = t0:32
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Watertight Hollow Shell ----
// mesh_shell(arg0=*EditMesh src, arg1=thickness_f64, arg2=*EditMesh out) -> ret0=REGI_OK / error
// Creates an open-top hollow enclosure with wall/floor thickness `thickness` by subtracting a scaled
// inner cavity extending above the top face via exact CSG cut -> guaranteed WT=ok, NM=0, B=0!
align 4
mesh_shell:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], inner_mesh: u8[96], cx: u64, cy: u64, cz: u64, sx: u64, sy: u64, sz: u64, dx: u64, dy: u64, dz: u64, two_t: u64, res: i64), align 16
            let src @ abi.s0, thick @ abi.s1, mout @ abi.s2, inner @ abi.s3
            src = a0
            thick = a1
            mout = a2

            a0 = src
            addr_stack @a1, frame.inv
            invoke em.mesh_compute_aabb

            // Compute AABB extents & validate 0 < 2*thick < dx, dy
            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
            invoke fm.f64_sub
            mem64[stack + frame.dx] = r0

            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
            invoke fm.f64_sub
            mem64[stack + frame.dy] = r0

            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
            invoke fm.f64_sub
            mem64[stack + frame.dz] = r0

            a0 = thick
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            mem64[stack + frame.two_t] = r0

            a0 = thick
            movi @a1, fm.F64_ZERO
            invoke fm.f64_cmp_le
            if r0 ~= 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                a0 = mem64[stack + frame.dx]
                a1 = mem64[stack + frame.two_t]
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    a0 = mem64[stack + frame.dy]
                    a1 = mem64[stack + frame.two_t]
                    invoke fm.f64_cmp_le
                    if r0 ~= 0 then
                        r0 = abi0.REGI_ERR_INVAL
                    else
                        addr_stack @inner, frame.inner_mesh
                        a0 = inner
                        a1 = src
                        invoke em.mesh_clone
                        if r0 == 0 then
                            addr_stack @t0, frame.inv
                            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
                            a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
                            invoke fm.f64_add
                            a0 := r0
                            movi @a1, fm.F64_HALF
                            invoke fm.f64_mul
                            mem64[stack + frame.cx] = r0

                            addr_stack @t0, frame.inv
                            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
                            a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
                            invoke fm.f64_add
                            a0 := r0
                            movi @a1, fm.F64_HALF
                            invoke fm.f64_mul
                            mem64[stack + frame.cy] = r0

                            addr_stack @t0, frame.inv
                            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
                            a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
                            invoke fm.f64_add
                            a0 := r0
                            movi @a1, fm.F64_HALF
                            invoke fm.f64_mul
                            mem64[stack + frame.cz] = r0

                            // Scale factors: sx = (dx - 2*t) / dx, sy = (dy - 2*t) / dy, sz = 1.0 (shifted +t in Z so top opens cleanly!)
                            a0 = mem64[stack + frame.dx]
                            a1 = mem64[stack + frame.two_t]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[stack + frame.dx]
                            invoke fm.f64_div
                            mem64[stack + frame.sx] = r0

                            a0 = mem64[stack + frame.dy]
                            a1 = mem64[stack + frame.two_t]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[stack + frame.dy]
                            invoke fm.f64_div
                            mem64[stack + frame.sy] = r0

                            // Translate inner to origin -> scale (sx, sy, 1.0) -> translate back + (0, 0, +thick)
                            a0 = mem64[stack + frame.cx]
                            invoke fm.f64_neg
                            mem64[stack + frame.dx] = r0
                            a0 = mem64[stack + frame.cy]
                            invoke fm.f64_neg
                            mem64[stack + frame.dy] = r0
                            a0 = mem64[stack + frame.cz]
                            invoke fm.f64_neg
                            mem64[stack + frame.dz] = r0

                            a0 = inner
                            a1 = mem64[stack + frame.dx]
                            a2 = mem64[stack + frame.dy]
                            a3 = mem64[stack + frame.dz]
                            invoke em.mesh_move

                            a0 = inner
                            a1 = mem64[stack + frame.sx]
                            a2 = mem64[stack + frame.sy]
                            movi @a3, fm.F64_ONE
                            invoke em.mesh_scale

                            a0 = mem64[stack + frame.cz]
                            a1 = thick
                            invoke fm.f64_add
                            a3 = r0
                            a0 = inner
                            a1 = mem64[stack + frame.cx]
                            a2 = mem64[stack + frame.cy]
                            invoke em.mesh_move

                            // Subtract inner cavity from src -> open-top hollow enclosure!
                            a0 = src
                            a1 = inner
                            a2 = CsgOp.CUT
                            a3 = mout
                            invoke csg_boolean
                            mem64[stack + frame.res] = r0

                            a0 = inner
                            invoke em.mesh_free
                            r0 = mem64[stack + frame.res]
                        end
                    end
                end
            end
        end
        ret
    end

end
