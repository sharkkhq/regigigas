// src/l2_core/edit_mesh.asm — Layer 2: Double-Precision (f64) SoA EditMesh, Primitives, Transforms,
//                             Automatic MeshInvariants (WT/NM/B/Genus/Vol/AABB) & Contacts
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, std/abi/linux.asm,
//               std/mem.asm, std/os/linux.asm, std/crypto/blake3.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/crypto/blake3.asm" as blake3

// ---- Contact Classification Constants ----
enum ContactKind
	SEPARATED
	TOUCHING
	OVERLAPPING
end

// ---- Align Axis Bitmask ----
ALIGN_X             = (1 << 0)
ALIGN_Y             = (1 << 1)
ALIGN_Z             = (1 << 2)

// Default Studio warm-clay RGBA8 (R=200, G=192, B=184, A=255 -> 0xFFB8C0C8 LE) & roughness=0.5, metallic=0.0
DEFAULT_MAT_RGBA    = 0xFFB8C0C8
DEFAULT_MAT_MR      = 0x80000000

// ---- Contracts ----

contract mesh_init
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract mesh_free
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract mesh_clone
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract mesh_add_vert
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.arg4, abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract mesh_add_tri
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.arg5, abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract mesh_add_quad
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract mesh_make_plane
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract mesh_make_box
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 320
    stack_net 0
end

contract mesh_make_cyl
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

contract mesh_make_cone
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

contract mesh_make_sphere
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 448
    stack_net 0
end

contract mesh_move
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

contract mesh_scale
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract mesh_rot_xyz
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 384
    stack_net 0
end

contract mesh_compute_aabb
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 192
    stack_net 0
end

contract mesh_compute_invariants
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

contract mesh_check_intent
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract mesh_on
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract mesh_align
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract mesh_check_contact
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

contract mesh_hash_geo
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 2560
    stack_net 0
end

region text

// ---- Internal Buffer Size Calculation Helper (inlined in mesh_init/free) ----
// Total slab bytes = (vert_cap * 24) + (tri_cap * 14), rounded up to 4096.

// mesh_init(arg0=*EditMesh, arg1=vert_cap, arg2=tri_cap) -> ret0=REGI_OK / REGI_ERR_OOM
align 4
mesh_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let mp @ abi.s0, vcap @ abi.s1, tcap @ abi.s2, base @ abi.s3
            mp = a0
            vcap = a1
            tcap = a2
            if vcap <u 16 then
                vcap = 16
            end
            if tcap <u 16 then
                tcap = 16
            end

            a0 = mp
            a1 = abi0.EditMesh.SIZE
            invoke mem.zero

            // Compute total bytes = vcap*24 + tcap*16 (aligned 8) rounded up to 4096
            t0 = vcap
            t0 <<= 4
            t1 = vcap
            t1 <<= 3
            t0 += t1                    // vcap * 24
            t1 = tcap
            t1 <<= 4                    // tcap * 16 (>= 14, keeps 8-byte alignment)
            t0 += t1
            t0 += 4095
            movi @t1, 0xFFFFFFFFFFFFF000
            t0 &= t1

            a0 = t0
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                base = r0
                mem64[mp + abi0.EditMesh.verts_x] = base
                t0 = vcap
                t0 <<= 3
                base += t0
                mem64[mp + abi0.EditMesh.verts_y] = base
                base += t0
                mem64[mp + abi0.EditMesh.verts_z] = base
                base += t0
                mem64[mp + abi0.EditMesh.tris_i0] = base
                t1 = tcap
                t1 <<= 2
                base += t1
                mem64[mp + abi0.EditMesh.tris_i1] = base
                base += t1
                mem64[mp + abi0.EditMesh.tris_i2] = base
                base += t1
                mem64[mp + abi0.EditMesh.tri_tags] = base

                mem32[mp + abi0.EditMesh.vert_cap] = vcap:32
                mem32[mp + abi0.EditMesh.tri_cap] = tcap:32
                movi @t0, DEFAULT_MAT_RGBA
                mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
                movi @t0, DEFAULT_MAT_MR
                mem32[mp + abi0.EditMesh.mat_mr] = t0:32
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// mesh_free(arg0=*EditMesh)
align 4
mesh_free:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, align 16
            let mp @ abi.s0
            mp = a0
            a0 = mem64[mp + abi0.EditMesh.verts_x]
            if a0 ~= 0 then
                t0 = mem32[mp + abi0.EditMesh.vert_cap]
                t1 = t0
                t0 <<= 4
                t1 <<= 3
                t0 += t1
                t1 = mem32[mp + abi0.EditMesh.tri_cap]
                t1 <<= 4
                t0 += t1
                t0 += 4095
                movi @t1, 0xFFFFFFFFFFFFF000
                t0 &= t1
                a1 = t0
                invoke linux.munmap
            end
            a0 = mp
            a1 = abi0.EditMesh.SIZE
            invoke mem.zero
        end
        ret
    end

// mesh_clone(arg0=*EditMesh dst, arg1=*EditMesh src) -> ret0=REGI_OK / REGI_ERR_OOM
align 4
mesh_clone:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, align 16
            let dst @ abi.s0, src @ abi.s1
            dst = a0
            src = a1

            a0 = dst
            a1 = mem32[src + abi0.EditMesh.vert_cap]
            a2 = mem32[src + abi0.EditMesh.tri_cap]
            invoke mesh_init
            if r0 == 0 then
                t0 = mem32[src + abi0.EditMesh.vert_count]
                mem32[dst + abi0.EditMesh.vert_count] = t0:32
                t0 <<= 3
                if t0 >u 0 then
                    a0 = mem64[dst + abi0.EditMesh.verts_x]
                    a1 = mem64[src + abi0.EditMesh.verts_x]
                    a2 = t0
                    invoke mem.copy

                    t0 = mem32[src + abi0.EditMesh.vert_count]
                    t0 <<= 3
                    a0 = mem64[dst + abi0.EditMesh.verts_y]
                    a1 = mem64[src + abi0.EditMesh.verts_y]
                    a2 = t0
                    invoke mem.copy

                    t0 = mem32[src + abi0.EditMesh.vert_count]
                    t0 <<= 3
                    a0 = mem64[dst + abi0.EditMesh.verts_z]
                    a1 = mem64[src + abi0.EditMesh.verts_z]
                    a2 = t0
                    invoke mem.copy
                end

                t0 = mem32[src + abi0.EditMesh.tri_count]
                mem32[dst + abi0.EditMesh.tri_count] = t0:32
                t0 <<= 2
                if t0 >u 0 then
                    a0 = mem64[dst + abi0.EditMesh.tris_i0]
                    a1 = mem64[src + abi0.EditMesh.tris_i0]
                    a2 = t0
                    invoke mem.copy

                    t0 = mem32[src + abi0.EditMesh.tri_count]
                    t0 <<= 2
                    a0 = mem64[dst + abi0.EditMesh.tris_i1]
                    a1 = mem64[src + abi0.EditMesh.tris_i1]
                    a2 = t0
                    invoke mem.copy

                    t0 = mem32[src + abi0.EditMesh.tri_count]
                    t0 <<= 2
                    a0 = mem64[dst + abi0.EditMesh.tris_i2]
                    a1 = mem64[src + abi0.EditMesh.tris_i2]
                    a2 = t0
                    invoke mem.copy

                    t0 = mem32[src + abi0.EditMesh.tri_count]
                    t0 <<= 1
                    a0 = mem64[dst + abi0.EditMesh.tri_tags]
                    a1 = mem64[src + abi0.EditMesh.tri_tags]
                    a2 = t0
                    invoke mem.copy
                end

                t0 = mem32[src + abi0.EditMesh.mat_rgba]
                mem32[dst + abi0.EditMesh.mat_rgba] = t0:32
                t0 = mem32[src + abi0.EditMesh.mat_mr]
                mem32[dst + abi0.EditMesh.mat_mr] = t0:32
                t0 = mem32[src + abi0.EditMesh.flags]
                mem32[dst + abi0.EditMesh.flags] = t0:32
                t0 = mem64[src + abi0.EditMesh.name_off]
                mem64[dst + abi0.EditMesh.name_off] = t0
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// mesh_add_vert(arg0=*EditMesh, arg1=x_f64, arg2=y_f64, arg3=z_f64) -> ret0=idx or REGI_ERR_CAP
align 4
mesh_add_vert:
    do
        let mp @ abi.arg0, vx @ abi.arg1, vy @ abi.arg2, vz @ abi.arg3
        let p @ abi.arg4, res @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = mem32[mp + abi0.EditMesh.vert_count]
        t1 = mem32[mp + abi0.EditMesh.vert_cap]
        if t0 >=u t1 then
            res = abi0.REGI_ERR_CAP
        else
            t1 = t0
            t1 <<= 3
            p = mem64[mp + abi0.EditMesh.verts_x]
            mem64[p + t1] = vx
            p = mem64[mp + abi0.EditMesh.verts_y]
            mem64[p + t1] = vy
            p = mem64[mp + abi0.EditMesh.verts_z]
            mem64[p + t1] = vz
            t1 = t0
            t1 += 1
            mem32[mp + abi0.EditMesh.vert_count] = t1:32
            res = t0
        end
        ret
    end

// mesh_add_tri(arg0=*EditMesh, arg1=i0, arg2=i1, arg3=i2, arg4=tag) -> ret0=idx or REGI_ERR_CAP
align 4
mesh_add_tri:
    do
        let mp @ abi.arg0, i0 @ abi.arg1, i1 @ abi.arg2, i2 @ abi.arg3, tag @ abi.arg4
        let p @ abi.arg5, res @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        t0 = mem32[mp + abi0.EditMesh.tri_count]
        t1 = mem32[mp + abi0.EditMesh.tri_cap]
        if t0 >=u t1 then
            res = abi0.REGI_ERR_CAP
        else
            t1 = t0
            t1 <<= 2
            p = mem64[mp + abi0.EditMesh.tris_i0]
            mem32[p + t1] = i0:32
            p = mem64[mp + abi0.EditMesh.tris_i1]
            mem32[p + t1] = i1:32
            p = mem64[mp + abi0.EditMesh.tris_i2]
            mem32[p + t1] = i2:32

            t1 = t0
            t1 <<= 1
            p = mem64[mp + abi0.EditMesh.tri_tags]
            mem16[p + t1] = tag

            t1 = t0
            t1 += 1
            mem32[mp + abi0.EditMesh.tri_count] = t1:32
            res = t0
        end
        ret
    end

// mesh_add_quad(arg0=*EditMesh, arg1=i0, arg2=i1, arg3=i2, arg4=i3, arg5=tag) -> ret0=REGI_OK / REGI_ERR_CAP
align 4
mesh_add_quad:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tag_l: u64), align 16
            let mp @ abi.s0, vi0 @ abi.s1, vi1 @ abi.s2, vi2 @ abi.s3, vi3 @ abi.s4
            mp = a0
            vi0 = a1
            vi1 = a2
            vi2 = a3
            vi3 = a4
            mem64[stack + frame.tag_l] = a5

            a0 = mp
            a1 = vi0
            a2 = vi1
            a3 = vi2
            a4 = mem64[stack + frame.tag_l]
            invoke mesh_add_tri
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_CAP
            else
                a0 = mp
                a1 = vi0
                a2 = vi2
                a3 = vi3
                a4 = mem64[stack + frame.tag_l]
                invoke mesh_add_tri
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_CAP
                else
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- Core Primitives ----

// mesh_make_plane(arg0=*EditMesh, arg1=w_f64, arg2=d_f64) -> ret0=REGI_OK / error
// Open 4-vertex, 2-triangle quad on z=0 facing +Z (WT=0, B=4, NM=0; passes MESH_INTENT_SURFACE).
align 4
mesh_make_plane:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let mp @ abi.s0, hx @ abi.s1, hy @ abi.s2, nhx @ abi.s3, nhy @ abi.s4
            mp = a0
            hx = a1
            hy = a2

            a0 = mp
            a1 = 16
            a2 = 16
            invoke mesh_init
            if r0 == 0 then
                a0 = hx
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                hx = r0
                a0 = hx
                invoke fm.f64_neg
                nhx = r0

                a0 = hy
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                hy = r0
                a0 = hy
                invoke fm.f64_neg
                nhy = r0

                a0 = mp
                a1 = nhx
                a2 = nhy
                a3 = 0
                invoke mesh_add_vert
                a0 = mp
                a1 = hx
                a2 = nhy
                a3 = 0
                invoke mesh_add_vert
                a0 = mp
                a1 = hx
                a2 = hy
                a3 = 0
                invoke mesh_add_vert
                a0 = mp
                a1 = nhx
                a2 = hy
                a3 = 0
                invoke mesh_add_vert

                a0 = mp
                a1 = 0
                a2 = 1
                a3 = 2
                a4 = 3
                a5 = abi0.FaceTag.TOP
                invoke mesh_add_quad
            end
        end
        ret
    end

// mesh_make_box(arg0=*EditMesh, arg1=w_f64, arg2=d_f64, arg3=h_f64) -> ret0=REGI_OK / error
// Watertight 8-vertex, 12-triangle box centered at origin with outward CCW winding & 6 face tags.
align 4
mesh_make_box:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(hx: u64, hy: u64, hz: u64, nhx: u64, nhy: u64, nhz: u64), align 16
            let mp @ abi.s0, wx @ abi.s1, wy @ abi.s2, wz @ abi.s3
            mp = a0
            wx = a1
            wy = a2
            wz = a3

            a0 = mp
            a1 = 16
            a2 = 16
            invoke mesh_init
            if r0 == 0 then
                a0 = wx
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                mem64[stack + frame.hx] = r0
                a0 := r0
                invoke fm.f64_neg
                mem64[stack + frame.nhx] = r0

                a0 = wy
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                mem64[stack + frame.hy] = r0
                a0 := r0
                invoke fm.f64_neg
                mem64[stack + frame.nhy] = r0

                a0 = wz
                movi @a1, fm.F64_HALF
                invoke fm.f64_mul
                mem64[stack + frame.hz] = r0
                a0 := r0
                invoke fm.f64_neg
                mem64[stack + frame.nhz] = r0

                // Bottom ring (z = -hz): 0(-,-,-), 1(+,-,-), 2(+,+,-), 3(-,+,-)
                a0 = mp
                a1 = mem64[stack + frame.nhx]
                a2 = mem64[stack + frame.nhy]
                a3 = mem64[stack + frame.nhz]
                invoke mesh_add_vert
                a0 = mp
                a1 = mem64[stack + frame.hx]
                a2 = mem64[stack + frame.nhy]
                a3 = mem64[stack + frame.nhz]
                invoke mesh_add_vert
                a0 = mp
                a1 = mem64[stack + frame.hx]
                a2 = mem64[stack + frame.hy]
                a3 = mem64[stack + frame.nhz]
                invoke mesh_add_vert
                a0 = mp
                a1 = mem64[stack + frame.nhx]
                a2 = mem64[stack + frame.hy]
                a3 = mem64[stack + frame.nhz]
                invoke mesh_add_vert

                // Top ring (z = +hz): 4(-,-,+), 5(+,-,+), 6(+,+,+), 7(-,+,+)
                a0 = mp
                a1 = mem64[stack + frame.nhx]
                a2 = mem64[stack + frame.nhy]
                a3 = mem64[stack + frame.hz]
                invoke mesh_add_vert
                a0 = mp
                a1 = mem64[stack + frame.hx]
                a2 = mem64[stack + frame.nhy]
                a3 = mem64[stack + frame.hz]
                invoke mesh_add_vert
                a0 = mp
                a1 = mem64[stack + frame.hx]
                a2 = mem64[stack + frame.hy]
                a3 = mem64[stack + frame.hz]
                invoke mesh_add_vert
                a0 = mp
                a1 = mem64[stack + frame.nhx]
                a2 = mem64[stack + frame.hy]
                a3 = mem64[stack + frame.hz]
                invoke mesh_add_vert

                // 6 outward CCW quads
                // Bottom (-Z): 0, 3, 2, 1
                a0 = mp
                a1 = 0
                a2 = 3
                a3 = 2
                a4 = 1
                a5 = abi0.FaceTag.BOTTOM
                invoke mesh_add_quad
                // Top (+Z): 4, 5, 6, 7
                a0 = mp
                a1 = 4
                a2 = 5
                a3 = 6
                a4 = 7
                a5 = abi0.FaceTag.TOP
                invoke mesh_add_quad
                // Front (-Y): 0, 1, 5, 4
                a0 = mp
                a1 = 0
                a2 = 1
                a3 = 5
                a4 = 4
                a5 = abi0.FaceTag.FRONT
                invoke mesh_add_quad
                // Right (+X): 1, 2, 6, 5
                a0 = mp
                a1 = 1
                a2 = 2
                a3 = 6
                a4 = 5
                a5 = abi0.FaceTag.RIGHT
                invoke mesh_add_quad
                // Back (+Y): 2, 3, 7, 6
                a0 = mp
                a1 = 2
                a2 = 3
                a3 = 7
                a4 = 6
                a5 = abi0.FaceTag.BACK
                invoke mesh_add_quad
                // Left (-X): 3, 0, 4, 7
                a0 = mp
                a1 = 3
                a2 = 0
                a3 = 4
                a4 = 7
                a5 = abi0.FaceTag.LEFT
                invoke mesh_add_quad
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// mesh_make_cyl(arg0=*EditMesh, arg1=r_f64, arg2=h_f64, arg3=segs_u64) -> ret0=REGI_OK / error
// Watertight capped cylinder centered at origin (2*segs + 2 verts, 4*segs tris, WT=ok, g=0).
align 4
mesh_make_cyl:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(hz: u64, nhz: u64, dtheta: u64, vx: u64, vy: u64, i: u64), align 16
            let mp @ abi.s0, rad @ abi.s1, segs @ abi.s2, bot_c @ abi.s3, top_c @ abi.s4
            mp = a0
            rad = a1
            segs = a3
            if segs <u 3 then
                segs = 24
            end

            // Compute hz = h/2, nhz = -hz
            a0 = a2
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.hz] = r0
            a0 := r0
            invoke fm.f64_neg
            mem64[stack + frame.nhz] = r0

            // Init mesh: 2*segs + 2 verts, 4*segs tris
            a0 = mp
            a1 = segs
            a1 <<= 1
            a1 += 4
            a2 = segs
            a2 <<= 2
            a2 += 4
            invoke mesh_init
            if r0 == 0 then
                // dtheta = 2*pi / segs
                a0 = segs
                invoke fm.i64_to_f64
                a1 = r0
                movi @a0, fm.F64_TAU
                invoke fm.f64_div
                mem64[stack + frame.dtheta] = r0

                // Bottom ring verts 0..segs-1 and Top ring verts segs..2*segs-1 in a single trig pass
                t0 = 0
                mem64[stack + frame.i] = t0
                while t0 <u segs do
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 := r0
                    a1 = mem64[stack + frame.dtheta]
                    invoke fm.f64_mul
                    bot_c = r0          // angle temp
                    a0 = bot_c
                    invoke fm.f64_cos
                    a0 := r0
                    a1 = rad
                    invoke fm.f64_mul
                    mem64[stack + frame.vx] = r0
                    a0 = bot_c
                    invoke fm.f64_sin
                    a0 := r0
                    a1 = rad
                    invoke fm.f64_mul
                    mem64[stack + frame.vy] = r0

                    t0 = mem64[stack + frame.i]
                    t1 = t0
                    t1 <<= 3
                    a4 = t0
                    a4 += segs
                    a4 <<= 3

                    a0 = mem64[mp + abi0.EditMesh.verts_x]
                    a1 = mem64[stack + frame.vx]
                    mem64[a0 + t1] = a1
                    mem64[a0 + a4] = a1

                    a0 = mem64[mp + abi0.EditMesh.verts_y]
                    a1 = mem64[stack + frame.vy]
                    mem64[a0 + t1] = a1
                    mem64[a0 + a4] = a1

                    a0 = mem64[mp + abi0.EditMesh.verts_z]
                    a1 = mem64[stack + frame.nhz]
                    a2 = mem64[stack + frame.hz]
                    mem64[a0 + t1] = a1
                    mem64[a0 + a4] = a2

                    t0 += 1
                    mem64[stack + frame.i] = t0
                end
                t0 = segs
                t0 <<= 1
                mem32[mp + abi0.EditMesh.vert_count] = t0:32

                // Center bottom & center top vertices
                a0 = mp
                a1 = 0
                a2 = 0
                a3 = mem64[stack + frame.nhz]
                invoke mesh_add_vert
                bot_c = r0

                a0 = mp
                a1 = 0
                a2 = 0
                a3 = mem64[stack + frame.hz]
                invoke mesh_add_vert
                top_c = r0

                // Emit side quads + top & bottom cap triangles
                t0 = 0
                mem64[stack + frame.i] = t0
                while t0 <u segs do
                    t1 = t0
                    t1 += 1
                    if t1 == segs then
                        t1 = 0
                    end
                    // Side quad: (b0=t0, b1=t1, t1+segs, t0+segs)
                    a0 = mp
                    a1 = t0
                    a2 = t1
                    a3 = t1
                    a3 += segs
                    a4 = t0
                    a4 += segs
                    a5 = abi0.FaceTag.SIDE
                    invoke mesh_add_quad

                    t0 = mem64[stack + frame.i]
                    t1 = t0
                    t1 += 1
                    if t1 == segs then
                        t1 = 0
                    end
                    // Bottom cap (-Z): (bot_c, t1, t0)
                    a0 = mp
                    a1 = bot_c
                    a2 = t1
                    a3 = t0
                    a4 = abi0.FaceTag.BOTTOM
                    invoke mesh_add_tri

                    t0 = mem64[stack + frame.i]
                    t1 = t0
                    t1 += 1
                    if t1 == segs then
                        t1 = 0
                    end
                    // Top cap (+Z): (top_c, t0+segs, t1+segs)
                    a0 = mp
                    a1 = top_c
                    a2 = t0
                    a2 += segs
                    a3 = t1
                    a3 += segs
                    a4 = abi0.FaceTag.TOP
                    invoke mesh_add_tri

                    t0 = mem64[stack + frame.i]
                    t0 += 1
                    mem64[stack + frame.i] = t0
                end
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// mesh_make_cone(arg0=*EditMesh, arg1=r_f64, arg2=h_f64, arg3=segs_u64) -> ret0=REGI_OK / error
// Watertight cone centered at origin (segs + 2 verts, 2*segs tris, WT=ok, g=0).
align 4
mesh_make_cone:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(hz: u64, nhz: u64, dtheta: u64, vx: u64, vy: u64, i: u64), align 16
            let mp @ abi.s0, rad @ abi.s1, segs @ abi.s2, bot_c @ abi.s3, apex @ abi.s4
            mp = a0
            rad = a1
            segs = a3
            if segs <u 3 then
                segs = 24
            end

            a0 = a2
            movi @a1, fm.F64_HALF
            invoke fm.f64_mul
            mem64[stack + frame.hz] = r0
            a0 := r0
            invoke fm.f64_neg
            mem64[stack + frame.nhz] = r0

            a0 = mp
            a1 = segs
            a1 += 4
            a2 = segs
            a2 <<= 1
            a2 += 4
            invoke mesh_init
            if r0 == 0 then
                a0 = segs
                invoke fm.i64_to_f64
                a1 = r0
                movi @a0, fm.F64_TAU
                invoke fm.f64_div
                mem64[stack + frame.dtheta] = r0

                t0 = 0
                mem64[stack + frame.i] = t0
                while t0 <u segs do
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 := r0
                    a1 = mem64[stack + frame.dtheta]
                    invoke fm.f64_mul
                    bot_c = r0
                    a0 = bot_c
                    invoke fm.f64_cos
                    a0 := r0
                    a1 = rad
                    invoke fm.f64_mul
                    mem64[stack + frame.vx] = r0
                    a0 = bot_c
                    invoke fm.f64_sin
                    a0 := r0
                    a1 = rad
                    invoke fm.f64_mul
                    mem64[stack + frame.vy] = r0

                    a0 = mp
                    a1 = mem64[stack + frame.vx]
                    a2 = mem64[stack + frame.vy]
                    a3 = mem64[stack + frame.nhz]
                    invoke mesh_add_vert

                    t0 = mem64[stack + frame.i]
                    t0 += 1
                    mem64[stack + frame.i] = t0
                end

                a0 = mp
                a1 = 0
                a2 = 0
                a3 = mem64[stack + frame.nhz]
                invoke mesh_add_vert
                bot_c = r0

                a0 = mp
                a1 = 0
                a2 = 0
                a3 = mem64[stack + frame.hz]
                invoke mesh_add_vert
                apex = r0

                t0 = 0
                mem64[stack + frame.i] = t0
                while t0 <u segs do
                    t1 = t0
                    t1 += 1
                    if t1 == segs then
                        t1 = 0
                    end
                    // Side triangle: (t0, t1, apex)
                    a0 = mp
                    a1 = t0
                    a2 = t1
                    a3 = apex
                    a4 = abi0.FaceTag.SIDE
                    invoke mesh_add_tri

                    t0 = mem64[stack + frame.i]
                    t1 = t0
                    t1 += 1
                    if t1 == segs then
                        t1 = 0
                    end
                    // Bottom cap: (bot_c, t1, t0)
                    a0 = mp
                    a1 = bot_c
                    a2 = t1
                    a3 = t0
                    a4 = abi0.FaceTag.BOTTOM
                    invoke mesh_add_tri

                    t0 = mem64[stack + frame.i]
                    t0 += 1
                    mem64[stack + frame.i] = t0
                end
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// mesh_make_sphere(arg0=*EditMesh, arg1=r_f64, arg2=segs_u64, arg3=rings_u64) -> ret0=REGI_OK / error
// Watertight UV sphere centered at origin (poles + (rings-1)*segs verts, WT=ok, g=0).
align 4
mesh_make_sphere:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(dtheta: u64, dphi: u64, r_idx: u64, s_idx: u64, ring_r: u64, ring_z: u64, vx: u64, vy: u64, south: u64, north: u64), align 16
            let mp @ abi.s0, rad @ abi.s1, segs @ abi.s2, rings @ abi.s3, tmp @ abi.s4
            mp = a0
            rad = a1
            segs = a2
            rings = a3
            if segs <u 4 then
                segs = 16
            end
            if rings <u 3 then
                rings = 12
            end

            // Capacity: rings * segs + 4 verts, 2 * rings * segs + 4 tris
            t0 = rings
            t0 *= segs
            a1 = t0
            a1 += 4
            a2 = t0
            a2 <<= 1
            a2 += 4
            a0 = mp
            invoke mesh_init
            if r0 == 0 then
                // dtheta = 2*pi / segs, dphi = pi / rings
                a0 = segs
                invoke fm.i64_to_f64
                a1 = r0
                movi @a0, fm.F64_TAU
                invoke fm.f64_div
                mem64[stack + frame.dtheta] = r0

                a0 = rings
                invoke fm.i64_to_f64
                a1 = r0
                movi @a0, fm.F64_PI
                invoke fm.f64_div
                mem64[stack + frame.dphi] = r0

                // South pole (0, 0, -rad) -> idx 0
                a0 = rad
                invoke fm.f64_neg
                a3 = r0
                a0 = mp
                a1 = 0
                a2 = 0
                invoke mesh_add_vert
                mem64[stack + frame.south] = r0

                // Intermediate latitude rings r = 1 .. rings-1 (from south toward north: phi = pi - r*dphi)
                t0 = 1
                mem64[stack + frame.r_idx] = t0
                while t0 <u rings do
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 := r0
                    a1 = mem64[stack + frame.dphi]
                    invoke fm.f64_mul
                    a1 = r0
                    movi @a0, fm.F64_PI
                    invoke fm.f64_sub
                    tmp = r0                // phi in (0, pi)

                    a0 = tmp
                    invoke fm.f64_sin
                    a0 := r0
                    a1 = rad
                    invoke fm.f64_mul
                    mem64[stack + frame.ring_r] = r0

                    a0 = tmp
                    invoke fm.f64_cos
                    a0 := r0
                    a1 = rad
                    invoke fm.f64_mul
                    mem64[stack + frame.ring_z] = r0

                    t1 = 0
                    mem64[stack + frame.s_idx] = t1
                    while t1 <u segs do
                        a0 = t1
                        invoke fm.i64_to_f64
                        a0 := r0
                        a1 = mem64[stack + frame.dtheta]
                        invoke fm.f64_mul
                        tmp = r0
                        a0 = tmp
                        invoke fm.f64_cos
                        a0 := r0
                        a1 = mem64[stack + frame.ring_r]
                        invoke fm.f64_mul
                        mem64[stack + frame.vx] = r0
                        a0 = tmp
                        invoke fm.f64_sin
                        a0 := r0
                        a1 = mem64[stack + frame.ring_r]
                        invoke fm.f64_mul
                        mem64[stack + frame.vy] = r0

                        a0 = mp
                        a1 = mem64[stack + frame.vx]
                        a2 = mem64[stack + frame.vy]
                        a3 = mem64[stack + frame.ring_z]
                        invoke mesh_add_vert

                        t1 = mem64[stack + frame.s_idx]
                        t1 += 1
                        mem64[stack + frame.s_idx] = t1
                    end

                    t0 = mem64[stack + frame.r_idx]
                    t0 += 1
                    mem64[stack + frame.r_idx] = t0
                end

                // North pole (0, 0, +rad)
                a0 = mp
                a1 = 0
                a2 = 0
                a3 = rad
                invoke mesh_add_vert
                mem64[stack + frame.north] = r0

                // South cap triangles: (south, 1+next, 1+s)
                t1 = 0
                mem64[stack + frame.s_idx] = t1
                while t1 <u segs do
                    t0 = t1
                    t0 += 1
                    if t0 == segs then
                        t0 = 0
                    end
                    a0 = mp
                    a1 = mem64[stack + frame.south]
                    a2 = t0
                    a2 += 1
                    a3 = t1
                    a3 += 1
                    a4 = abi0.FaceTag.SIDE
                    invoke mesh_add_tri

                    t1 = mem64[stack + frame.s_idx]
                    t1 += 1
                    mem64[stack + frame.s_idx] = t1
                end

                // Middle latitude quads between ring r and r+1 (r = 0 .. rings-3)
                t0 = 0
                mem64[stack + frame.r_idx] = t0
                tmp = rings
                tmp -= 2
                while t0 <u tmp do
                    t1 = 0
                    mem64[stack + frame.s_idx] = t1
                    while t1 <u segs do
                        // base0 = 1 + r*segs, base1 = base0 + segs
                        a1 = mem64[stack + frame.r_idx]
                        a1 *= segs
                        a1 += 1
                        a2 = t1
                        a2 += 1
                        if a2 == segs then
                            a2 = 0
                        end
                        // Quad: (base0+s, base0+s_next, base1+s_next, base1+s)
                        a0 = mp
                        a3 = a1
                        a3 += segs
                        a4 = a3
                        a4 += t1            // base1 + s
                        a3 += a2            // base1 + s_next
                        a2 += a1            // base0 + s_next
                        a1 += t1            // base0 + s
                        a5 = abi0.FaceTag.SIDE
                        invoke mesh_add_quad

                        t1 = mem64[stack + frame.s_idx]
                        t1 += 1
                        mem64[stack + frame.s_idx] = t1
                    end
                    t0 = mem64[stack + frame.r_idx]
                    t0 += 1
                    mem64[stack + frame.r_idx] = t0
                end

                // North cap triangles: (north, last_base+s, last_base+s_next)
                tmp = rings
                tmp -= 2
                tmp *= segs
                tmp += 1
                t1 = 0
                mem64[stack + frame.s_idx] = t1
                while t1 <u segs do
                    t0 = t1
                    t0 += 1
                    if t0 == segs then
                        t0 = 0
                    end
                    a0 = mp
                    a1 = mem64[stack + frame.north]
                    a2 = tmp
                    a2 += t1
                    a3 = tmp
                    a3 += t0
                    a4 = abi0.FaceTag.SIDE
                    invoke mesh_add_tri

                    t1 = mem64[stack + frame.s_idx]
                    t1 += 1
                    mem64[stack + frame.s_idx] = t1
                end
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// ---- Transforms ----

// mesh_move(arg0=*EditMesh, arg1=dx_f64, arg2=dy_f64, arg3=dz_f64)
align 4
mesh_move:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let mp @ abi.s0, tx @ abi.s1, ty @ abi.s2, tz @ abi.s3, i @ abi.s4
            mp = a0
            tx = a1
            ty = a2
            tz = a3
            i = 0

            t0 = mem32[mp + abi0.EditMesh.vert_count]
            while i <u t0 do
                t1 = i
                t1 <<= 3

                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + t1]
                a1 = tx
                invoke fm.f64_add
                t1 = i
                t1 <<= 3
                t0 = mem64[mp + abi0.EditMesh.verts_x]
                mem64[t0 + t1] = r0

                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + t1]
                a1 = ty
                invoke fm.f64_add
                t1 = i
                t1 <<= 3
                t0 = mem64[mp + abi0.EditMesh.verts_y]
                mem64[t0 + t1] = r0

                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + t1]
                a1 = tz
                invoke fm.f64_add
                t1 = i
                t1 <<= 3
                t0 = mem64[mp + abi0.EditMesh.verts_z]
                mem64[t0 + t1] = r0

                i += 1
                t0 = mem32[mp + abi0.EditMesh.vert_count]
            end
        end
        ret
    end

// mesh_scale(arg0=*EditMesh, arg1=sx_f64, arg2=sy_f64, arg3=sz_f64)
// Scales vertices; flips triangle winding if sx*sy*sz < 0 to preserve outward orientation.
align 4
mesh_scale:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let mp @ abi.s0, sx @ abi.s1, sy @ abi.s2, sz @ abi.s3, i @ abi.s4
            mp = a0
            sx = a1
            sy = a2
            sz = a3
            i = 0

            t0 = mem32[mp + abi0.EditMesh.vert_count]
            while i <u t0 do
                t1 = i
                t1 <<= 3

                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + t1]
                a1 = sx
                invoke fm.f64_mul
                t1 = i
                t1 <<= 3
                t0 = mem64[mp + abi0.EditMesh.verts_x]
                mem64[t0 + t1] = r0

                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + t1]
                a1 = sy
                invoke fm.f64_mul
                t1 = i
                t1 <<= 3
                t0 = mem64[mp + abi0.EditMesh.verts_y]
                mem64[t0 + t1] = r0

                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + t1]
                a1 = sz
                invoke fm.f64_mul
                t1 = i
                t1 <<= 3
                t0 = mem64[mp + abi0.EditMesh.verts_z]
                mem64[t0 + t1] = r0

                i += 1
                t0 = mem32[mp + abi0.EditMesh.vert_count]
            end

            // Check orientation parity: sx*sy*sz < 0 => swap tris_i1 <-> tris_i2
            a0 = sx
            a1 = sy
            invoke fm.f64_mul
            a0 := r0
            a1 = sz
            invoke fm.f64_mul
            a0 := r0
            a1 = 0
            invoke fm.f64_cmp_lt
            if r0 ~= 0 then
                i = 0
                t0 = mem32[mp + abi0.EditMesh.tri_count]
                while i <u t0 do
                    t1 = i
                    t1 <<= 2
                    a0 = mem64[mp + abi0.EditMesh.tris_i1]
                    a1 = mem64[mp + abi0.EditMesh.tris_i2]
                    a2 = mem32[a0 + t1]
                    a3 = mem32[a1 + t1]
                    mem32[a0 + t1] = a3:32
                    mem32[a1 + t1] = a2:32
                    i += 1
                end
            end
        end
        ret
    end

// mesh_rot_xyz(arg0=*EditMesh, arg1=rx_deg_f64, arg2=ry_deg_f64, arg3=rz_deg_f64)
// Applies intrinsic/extrinsic X -> Y -> Z rotation in degrees to all vertices.
align 4
mesh_rot_xyz:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(sx: u64, cx: u64, sy: u64, cy: u64, sz: u64, cz: u64, r00: u64, r01: u64, r02: u64, r10: u64, r11: u64, r12: u64, r20: u64, r21: u64, r22: u64, px: u64, py: u64, pz: u64, tmp: u64), align 16
            let mp @ abi.s0, i @ abi.s1, rx @ abi.s2, ry @ abi.s3, rz @ abi.s4
            mp = a0
            rx = a1
            ry = a2
            rz = a3

            // Precompute sin/cos for X, Y, Z
            a0 = rx
            movi @a1, fm.F64_DEG_TO_RAD
            invoke fm.f64_mul
            rx = r0
            a0 = rx
            invoke fm.f64_sin
            mem64[stack + frame.sx] = r0
            a0 = rx
            invoke fm.f64_cos
            mem64[stack + frame.cx] = r0

            a0 = ry
            movi @a1, fm.F64_DEG_TO_RAD
            invoke fm.f64_mul
            ry = r0
            a0 = ry
            invoke fm.f64_sin
            mem64[stack + frame.sy] = r0
            a0 = ry
            invoke fm.f64_cos
            mem64[stack + frame.cy] = r0

            a0 = rz
            movi @a1, fm.F64_DEG_TO_RAD
            invoke fm.f64_mul
            rz = r0
            a0 = rz
            invoke fm.f64_sin
            mem64[stack + frame.sz] = r0
            a0 = rz
            invoke fm.f64_cos
            mem64[stack + frame.cz] = r0

            // Precompute 3x3 rotation matrix R = Rz * Ry * Rx once
            // r00 = cz*cy
            a0 = mem64[stack + frame.cz]
            a1 = mem64[stack + frame.cy]
            invoke fm.f64_mul
            mem64[stack + frame.r00] = r0

            // rx = cz*sy, ry = sz*sy (reused for r01, r02, r11, r12)
            a0 = mem64[stack + frame.cz]
            a1 = mem64[stack + frame.sy]
            invoke fm.f64_mul
            rx = r0
            a0 = mem64[stack + frame.sz]
            a1 = mem64[stack + frame.sy]
            invoke fm.f64_mul
            ry = r0

            // r01 = cz*sy*sx - sz*cx
            a0 = rx
            a1 = mem64[stack + frame.sx]
            invoke fm.f64_mul
            mem64[stack + frame.tmp] = r0
            a0 = mem64[stack + frame.sz]
            a1 = mem64[stack + frame.cx]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.tmp]
            invoke fm.f64_sub
            mem64[stack + frame.r01] = r0

            // r02 = cz*sy*cx + sz*sx
            a0 = rx
            a1 = mem64[stack + frame.cx]
            invoke fm.f64_mul
            mem64[stack + frame.tmp] = r0
            a0 = mem64[stack + frame.sz]
            a1 = mem64[stack + frame.sx]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.tmp]
            invoke fm.f64_add
            mem64[stack + frame.r02] = r0

            // r10 = sz*cy
            a0 = mem64[stack + frame.sz]
            a1 = mem64[stack + frame.cy]
            invoke fm.f64_mul
            mem64[stack + frame.r10] = r0

            // r11 = sz*sy*sx + cz*cx
            a0 = ry
            a1 = mem64[stack + frame.sx]
            invoke fm.f64_mul
            mem64[stack + frame.tmp] = r0
            a0 = mem64[stack + frame.cz]
            a1 = mem64[stack + frame.cx]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.tmp]
            invoke fm.f64_add
            mem64[stack + frame.r11] = r0

            // r12 = sz*sy*cx - cz*sx
            a0 = ry
            a1 = mem64[stack + frame.cx]
            invoke fm.f64_mul
            mem64[stack + frame.tmp] = r0
            a0 = mem64[stack + frame.cz]
            a1 = mem64[stack + frame.sx]
            invoke fm.f64_mul
            a1 = r0
            a0 = mem64[stack + frame.tmp]
            invoke fm.f64_sub
            mem64[stack + frame.r12] = r0

            // r20 = -sy, r21 = cy*sx, r22 = cy*cx
            a0 = mem64[stack + frame.sy]
            invoke fm.f64_neg
            mem64[stack + frame.r20] = r0
            a0 = mem64[stack + frame.cy]
            a1 = mem64[stack + frame.sx]
            invoke fm.f64_mul
            mem64[stack + frame.r21] = r0
            a0 = mem64[stack + frame.cy]
            a1 = mem64[stack + frame.cx]
            invoke fm.f64_mul
            mem64[stack + frame.r22] = r0

            i = 0
            t0 = mem32[mp + abi0.EditMesh.vert_count]
            while i <u t0 do
                t1 = i
                t1 <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a1 = mem64[a0 + t1]
                mem64[stack + frame.px] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a1 = mem64[a0 + t1]
                mem64[stack + frame.py] = a1
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a1 = mem64[a0 + t1]
                mem64[stack + frame.pz] = a1

                // x' = r00*px + r01*py + r02*pz
                a0 = mem64[stack + frame.r00]
                a1 = mem64[stack + frame.px]
                invoke fm.f64_mul
                rx = r0
                a0 = mem64[stack + frame.r01]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_mul
                a1 = r0
                a0 = rx
                invoke fm.f64_add
                rx = r0
                a0 = mem64[stack + frame.r02]
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a1 = r0
                a0 = rx
                invoke fm.f64_add
                rx = r0

                // y' = r10*px + r11*py + r12*pz
                a0 = mem64[stack + frame.r10]
                a1 = mem64[stack + frame.px]
                invoke fm.f64_mul
                ry = r0
                a0 = mem64[stack + frame.r11]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_mul
                a1 = r0
                a0 = ry
                invoke fm.f64_add
                ry = r0
                a0 = mem64[stack + frame.r12]
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a1 = r0
                a0 = ry
                invoke fm.f64_add
                ry = r0

                // z' = r20*px + r21*py + r22*pz
                a0 = mem64[stack + frame.r20]
                a1 = mem64[stack + frame.px]
                invoke fm.f64_mul
                rz = r0
                a0 = mem64[stack + frame.r21]
                a1 = mem64[stack + frame.py]
                invoke fm.f64_mul
                a1 = r0
                a0 = rz
                invoke fm.f64_add
                rz = r0
                a0 = mem64[stack + frame.r22]
                a1 = mem64[stack + frame.pz]
                invoke fm.f64_mul
                a1 = r0
                a0 = rz
                invoke fm.f64_add

                t1 = i
                t1 <<= 3
                t0 = mem64[mp + abi0.EditMesh.verts_x]
                mem64[t0 + t1] = rx
                t0 = mem64[mp + abi0.EditMesh.verts_y]
                mem64[t0 + t1] = ry
                t0 = mem64[mp + abi0.EditMesh.verts_z]
                mem64[t0 + t1] = r0

                i += 1
                t0 = mem32[mp + abi0.EditMesh.vert_count]
            end
        end
        ret
    end

// ---- Fast O(V) Zero-Allocation AABB Helper ----

// mesh_compute_aabb(arg0=*EditMesh, arg1=*MeshInvariants) -> ret0=REGI_OK
// Populates v_count, f_count, and bbox_min/max in O(V) with zero heap/mmap allocations.
align 4
mesh_compute_aabb:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let mp @ abi.s0, inv @ abi.s1, i @ abi.s2, tmp @ abi.s3
            mp = a0
            inv = a1

            a0 = inv
            a1 = abi0.MeshInvariants.SIZE
            invoke mem.zero

            t0 = mem32[mp + abi0.EditMesh.vert_count]
            mem32[inv + abi0.MeshInvariants.v_count] = t0:32
            t1 = mem32[mp + abi0.EditMesh.tri_count]
            mem32[inv + abi0.MeshInvariants.f_count] = t1:32

            if t0 >u 0 then
                movi @t0, fm.F64_POS_INF
                mem64[inv + abi0.MeshInvariants.bbox_min_x] = t0
                mem64[inv + abi0.MeshInvariants.bbox_min_y] = t0
                mem64[inv + abi0.MeshInvariants.bbox_min_z] = t0
                movi @t0, fm.F64_NEG_INF
                mem64[inv + abi0.MeshInvariants.bbox_max_x] = t0
                mem64[inv + abi0.MeshInvariants.bbox_max_y] = t0
                mem64[inv + abi0.MeshInvariants.bbox_max_z] = t0

                i = 0
                t0 = mem32[mp + abi0.EditMesh.vert_count]
                while i <u t0 do
                    t1 = i
                    t1 <<= 3

                    a0 = mem64[mp + abi0.EditMesh.verts_x]
                    tmp = mem64[a0 + t1]
                    a0 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
                    a1 = tmp
                    invoke fm.f64_min
                    mem64[inv + abi0.MeshInvariants.bbox_min_x] = r0
                    a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
                    a1 = tmp
                    invoke fm.f64_max
                    mem64[inv + abi0.MeshInvariants.bbox_max_x] = r0

                    t1 = i
                    t1 <<= 3
                    a0 = mem64[mp + abi0.EditMesh.verts_y]
                    tmp = mem64[a0 + t1]
                    a0 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
                    a1 = tmp
                    invoke fm.f64_min
                    mem64[inv + abi0.MeshInvariants.bbox_min_y] = r0
                    a0 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
                    a1 = tmp
                    invoke fm.f64_max
                    mem64[inv + abi0.MeshInvariants.bbox_max_y] = r0

                    t1 = i
                    t1 <<= 3
                    a0 = mem64[mp + abi0.EditMesh.verts_z]
                    tmp = mem64[a0 + t1]
                    a0 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
                    a1 = tmp
                    invoke fm.f64_min
                    mem64[inv + abi0.MeshInvariants.bbox_min_z] = r0
                    a0 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
                    a1 = tmp
                    invoke fm.f64_max
                    mem64[inv + abi0.MeshInvariants.bbox_max_z] = r0

                    i += 1
                    t0 = mem32[mp + abi0.EditMesh.vert_count]
                end
            end
            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Automatic Domain Invariants (V, F, E, NM, B, Comps, Genus, Volume, Area, AABB, WT) ----

// mesh_compute_invariants(arg0=*EditMesh, arg1=*MeshInvariants) -> ret0=REGI_OK / REGI_ERR_OOM
align 4
mesh_compute_invariants:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], cr: u8[24], vol6: u64, area2: u64, edge_buf: u64, edge_cap: u64, edge_n: u64, uf_buf: u64, comps: u64, h_end: u64), align 16
            let mp @ abi.s0, inv @ abi.s1, i @ abi.s2, k @ abi.s3, tmp @ abi.s4
            mp = a0
            inv = a1

            // 1. O(V) AABB + v_count/f_count pass
            invoke mesh_compute_aabb

            t0 = mem32[mp + abi0.EditMesh.vert_count]
            if t0 == 0 then
                r0 = abi0.REGI_OK
            else
                // 2. Signed volume, surface area, and edge multiset pass
                t0 = 0
                mem64[stack + frame.vol6] = t0
                mem64[stack + frame.area2] = t0
                mem64[stack + frame.edge_n] = t0

                // Allocate temporary buffer: [tri_count * 24 B edges | vert_count * 4 B union-find parent]
                t0 = mem32[mp + abi0.EditMesh.tri_count]
                t1 = t0
                t0 <<= 4
                t1 <<= 3
                t0 += t1                    // tri_count * 24 bytes (8-byte aligned)
                k = t0                      // save byte offset of uf_buf
                t1 = mem32[mp + abi0.EditMesh.vert_count]
                t1 <<= 2                    // vert_count * 4 bytes
                t0 += t1
                t0 += 4095
                movi @t1, 0xFFFFFFFFFFFFF000
                t0 &= t1
                if t0 == 0 then
                    t0 = 4096
                end
                mem64[stack + frame.edge_cap] = t0
                a0 = t0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    mem64[stack + frame.edge_buf] = r0
                    a0 := r0
                    a0 += k
                    mem64[stack + frame.uf_buf] = a0

                    // Initialize union-find parent[v] = v for 0..vert_count-1
                    t0 = mem32[mp + abi0.EditMesh.vert_count]
                    mem64[stack + frame.comps] = t0
                    i = 0
                    while i <u t0 do
                        t1 = i
                        t1 <<= 2
                        mem32[a0 + t1] = i:32
                        i += 1
                    end

                    i = 0
                    t0 = mem32[mp + abi0.EditMesh.tri_count]
                    while i <u t0 do
                        t1 = i
                        t1 <<= 2

                        // Load triangle vertex indices & coordinates into v0, v1, v2
                        a0 = mem64[mp + abi0.EditMesh.tris_i0]
                        k = mem32[a0 + t1]
                        k <<= 3
                        addr_stack @tmp, frame.v0
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a1 = mem64[a0 + k]
                        mem64[tmp + fm.Vec3f64.x] = a1
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a1 = mem64[a0 + k]
                        mem64[tmp + fm.Vec3f64.y] = a1
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a1 = mem64[a0 + k]
                        mem64[tmp + fm.Vec3f64.z] = a1

                        a0 = mem64[mp + abi0.EditMesh.tris_i1]
                        k = mem32[a0 + t1]
                        k <<= 3
                        addr_stack @tmp, frame.v1
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a1 = mem64[a0 + k]
                        mem64[tmp + fm.Vec3f64.x] = a1
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a1 = mem64[a0 + k]
                        mem64[tmp + fm.Vec3f64.y] = a1
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a1 = mem64[a0 + k]
                        mem64[tmp + fm.Vec3f64.z] = a1

                        a0 = mem64[mp + abi0.EditMesh.tris_i2]
                        k = mem32[a0 + t1]
                        k <<= 3
                        addr_stack @tmp, frame.v2
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a1 = mem64[a0 + k]
                        mem64[tmp + fm.Vec3f64.x] = a1
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a1 = mem64[a0 + k]
                        mem64[tmp + fm.Vec3f64.y] = a1
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a1 = mem64[a0 + k]
                        mem64[tmp + fm.Vec3f64.z] = a1

                        // Signed 6*volume += dot(v0, cross(v1, v2))
                        addr_stack @a0, frame.v1
                        addr_stack @a1, frame.v2
                        addr_stack @a2, frame.cr
                        invoke fm.vec3_cross
                        addr_stack @a0, frame.v0
                        addr_stack @a1, frame.cr
                        invoke fm.vec3_dot
                        a1 = r0
                        a0 = mem64[stack + frame.vol6]
                        invoke fm.f64_add
                        mem64[stack + frame.vol6] = r0

                        // 2*area += |cross(v1-v0, v2-v0)|
                        addr_stack @k, frame.v0
                        addr_stack @tmp, frame.v1
                        a0 = mem64[tmp + fm.Vec3f64.x]
                        a1 = mem64[k + fm.Vec3f64.x]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e1
                        mem64[t0 + fm.Vec3f64.x] = r0
                        a0 = mem64[tmp + fm.Vec3f64.y]
                        a1 = mem64[k + fm.Vec3f64.y]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e1
                        mem64[t0 + fm.Vec3f64.y] = r0
                        a0 = mem64[tmp + fm.Vec3f64.z]
                        a1 = mem64[k + fm.Vec3f64.z]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e1
                        mem64[t0 + fm.Vec3f64.z] = r0

                        addr_stack @tmp, frame.v2
                        a0 = mem64[tmp + fm.Vec3f64.x]
                        a1 = mem64[k + fm.Vec3f64.x]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e2
                        mem64[t0 + fm.Vec3f64.x] = r0
                        a0 = mem64[tmp + fm.Vec3f64.y]
                        a1 = mem64[k + fm.Vec3f64.y]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e2
                        mem64[t0 + fm.Vec3f64.y] = r0
                        a0 = mem64[tmp + fm.Vec3f64.z]
                        a1 = mem64[k + fm.Vec3f64.z]
                        invoke fm.f64_sub
                        addr_stack @t0, frame.e2
                        mem64[t0 + fm.Vec3f64.z] = r0

                        addr_stack @a0, frame.e1
                        addr_stack @a1, frame.e2
                        addr_stack @a2, frame.cr
                        invoke fm.vec3_cross
                        addr_stack @a0, frame.cr
                        addr_stack @a1, frame.cr
                        invoke fm.vec3_dot
                        a0 := r0
                        invoke fm.f64_sqrt
                        a1 = r0
                        a0 = mem64[stack + frame.area2]
                        invoke fm.f64_add
                        mem64[stack + frame.area2] = r0

                        // Append 3 undirected edges: (i0,i1), (i1,i2), (i2,i0)
                        t1 = i
                        t1 <<= 2
                        a0 = mem64[mp + abi0.EditMesh.tris_i0]
                        k = mem32[a0 + t1]
                        a0 = mem64[mp + abi0.EditMesh.tris_i1]
                        tmp = mem32[a0 + t1]
                        // Edge 0: (k, tmp)
                        a0 = k
                        a1 = tmp
                        if a0 >u a1 then
                            a2 = a0
                            a0 = a1
                            a1 = a2
                        end
                        a0 <<= 32
                        a0 |= a1
                        t0 = mem64[stack + frame.edge_n]
                        a2 = t0
                        a2 <<= 3
                        a1 = mem64[stack + frame.edge_buf]
                        mem64[a1 + a2] = a0
                        t0 += 1
                        mem64[stack + frame.edge_n] = t0

                        // Edge 1: (i1=tmp, i2)
                        a0 = mem64[mp + abi0.EditMesh.tris_i2]
                        a2 = mem32[a0 + t1]
                        a0 = tmp
                        a1 = a2
                        if a0 >u a1 then
                            t0 = a0
                            a0 = a1
                            a1 = t0
                        end
                        a0 <<= 32
                        a0 |= a1
                        t0 = mem64[stack + frame.edge_n]
                        tmp = t0
                        tmp <<= 3
                        a1 = mem64[stack + frame.edge_buf]
                        mem64[a1 + tmp] = a0
                        t0 += 1
                        mem64[stack + frame.edge_n] = t0

                        // Edge 2: (i2=a2, i0=k)
                        a0 = a2
                        a1 = k
                        if a0 >u a1 then
                            t0 = a0
                            a0 = a1
                            a1 = t0
                        end
                        a0 <<= 32
                        a0 |= a1
                        t0 = mem64[stack + frame.edge_n]
                        tmp = t0
                        tmp <<= 3
                        a1 = mem64[stack + frame.edge_buf]
                        mem64[a1 + tmp] = a0
                        t0 += 1
                        mem64[stack + frame.edge_n] = t0

                        i += 1
                        t0 = mem32[mp + abi0.EditMesh.tri_count]
                    end

                    // Finalize volume = vol6 / 6.0 and area = area2 * 0.5
                    a0 = mem64[stack + frame.vol6]
                    movi @a1, fm.F64_SIX
                    invoke fm.f64_div
                    mem64[inv + abi0.MeshInvariants.volume] = r0

                    a0 = mem64[stack + frame.area2]
                    movi @a1, fm.F64_HALF
                    invoke fm.f64_mul
                    mem64[inv + abi0.MeshInvariants.area] = r0

                    // 3. Iterative O(F log F) Heapsort of undirected edges (zero recursion, zero extra memory)
                    //    and count unique edges E, boundary B (cnt==1), non-manifold NM (cnt>2), plus union-find comps.
                    k = mem64[stack + frame.edge_buf]
                    t0 = mem64[stack + frame.edge_n]
                    if t0 >u 1 then
                        // Phase A: Floyd bottom-up max-heapify
                        mem64[stack + frame.h_end] = t0
                        i = t0
                        i >>= 1
                        while i >u 0 do
                            i -= 1
                            tmp = i
                            a0 = tmp
                            a0 <<= 1
                            a0 += 1
                            a3 = mem64[stack + frame.h_end]
                            while a0 <u a3 do
                                a1 = tmp
                                t0 = a1
                                t0 <<= 3
                                a2 = mem64[k + t0]
                                t1 = a0
                                t1 <<= 3
                                a4 = mem64[k + t1]
                                if a2 <u a4 then
                                    a1 = a0
                                    a2 = a4
                                end
                                a0 += 1
                                if a0 <u a3 then
                                    t1 = a0
                                    t1 <<= 3
                                    a4 = mem64[k + t1]
                                    if a2 <u a4 then
                                        a1 = a0
                                        a2 = a4
                                    end
                                end
                                if a1 == tmp then
                                    break
                                end
                                t0 = tmp
                                t0 <<= 3
                                a4 = mem64[k + t0]
                                t1 = a1
                                t1 <<= 3
                                mem64[k + t0] = a2
                                mem64[k + t1] = a4
                                tmp = a1
                                a0 = tmp
                                a0 <<= 1
                                a0 += 1
                                a3 = mem64[stack + frame.h_end]
                            end
                        end

                        // Phase B: Extract max repeatedly
                        i = mem64[stack + frame.edge_n]
                        while i >u 1 do
                            i -= 1
                            t0 = i
                            t0 <<= 3
                            a0 = mem64[k]
                            a1 = mem64[k + t0]
                            mem64[k] = a1
                            mem64[k + t0] = a0
                            mem64[stack + frame.h_end] = i

                            tmp = 0
                            a0 = 1
                            a3 = i
                            while a0 <u a3 do
                                a1 = tmp
                                t0 = a1
                                t0 <<= 3
                                a2 = mem64[k + t0]
                                t1 = a0
                                t1 <<= 3
                                a4 = mem64[k + t1]
                                if a2 <u a4 then
                                    a1 = a0
                                    a2 = a4
                                end
                                a0 += 1
                                if a0 <u a3 then
                                    t1 = a0
                                    t1 <<= 3
                                    a4 = mem64[k + t1]
                                    if a2 <u a4 then
                                        a1 = a0
                                        a2 = a4
                                    end
                                end
                                if a1 == tmp then
                                    break
                                end
                                t0 = tmp
                                t0 <<= 3
                                a4 = mem64[k + t0]
                                t1 = a1
                                t1 <<= 3
                                mem64[k + t0] = a2
                                mem64[k + t1] = a4
                                tmp = a1
                                a0 = tmp
                                a0 <<= 1
                                a0 += 1
                                a3 = mem64[stack + frame.h_end]
                            end
                        end
                    end

                    // Linear run-length count over sorted edges + iterative union-find for connected components
                    t0 = mem64[stack + frame.edge_n]
                    i = 0
                    while i <u t0 do
                        a0 = i
                        a0 <<= 3
                        tmp = mem64[k + a0]     // current edge key (lo<<32)|hi
                        a1 = 1                  // run count
                        a2 = i
                        a2 += 1
                        while a2 <u t0 do
                            t1 = a2
                            t1 <<= 3
                            t1 = mem64[k + t1]
                            if t1 ~= tmp then
                                break
                            end
                            a1 += 1
                            a2 += 1
                        end

                        t1 = mem32[inv + abi0.MeshInvariants.e_count]
                        t1 += 1
                        mem32[inv + abi0.MeshInvariants.e_count] = t1:32

                        if a1 == 1 then
                            t1 = mem32[inv + abi0.MeshInvariants.b_edges]
                            t1 += 1
                            mem32[inv + abi0.MeshInvariants.b_edges] = t1:32
                        elseif a1 >u 2 then
                            t1 = mem32[inv + abi0.MeshInvariants.nm_edges]
                            t1 += 1
                            mem32[inv + abi0.MeshInvariants.nm_edges] = t1:32
                        end

                        i = a2

                        // Union-find merge of edge endpoints (u, v)
                        a0 = tmp
                        a0 >>= 32
                        a1 = tmp
                        movi @t1, 0xFFFFFFFF
                        a1 &= t1
                        a3 = mem64[stack + frame.uf_buf]
                        a4 = mem32[mp + abi0.EditMesh.vert_count]
                        if a0 <u a4 then
                            if a1 <u a4 then
                                t0 = a0
                                t0 <<= 2
                                t1 = mem32[a3 + t0]
                                while t1 ~= a0 do
                                    t0 = t1
                                    t0 <<= 2
                                    t0 = mem32[a3 + t0]
                                    t1 = a0
                                    t1 <<= 2
                                    mem32[a3 + t1] = t0:32
                                    a0 = t0
                                    t0 <<= 2
                                    t1 = mem32[a3 + t0]
                                end
                                t0 = a1
                                t0 <<= 2
                                t1 = mem32[a3 + t0]
                                while t1 ~= a1 do
                                    t0 = t1
                                    t0 <<= 2
                                    t0 = mem32[a3 + t0]
                                    t1 = a1
                                    t1 <<= 2
                                    mem32[a3 + t1] = t0:32
                                    a1 = t0
                                    t0 <<= 2
                                    t1 = mem32[a3 + t0]
                                end
                                if a0 ~= a1 then
                                    t0 = a1
                                    t0 <<= 2
                                    mem32[a3 + t0] = a0:32
                                    t0 = mem64[stack + frame.comps]
                                    t0 -= 1
                                    mem64[stack + frame.comps] = t0
                                end
                            end
                        end

                        t0 = mem64[stack + frame.edge_n]
                    end

                    // Free temp edge + union-find buffer
                    a0 = mem64[stack + frame.edge_buf]
                    a1 = mem64[stack + frame.edge_cap]
                    invoke linux.munmap

                    // Store connected components and compute Euler genus g = (2*comps - (V - E + F)) / 2
                    t0 = mem64[stack + frame.comps]
                    mem32[inv + abi0.MeshInvariants.comps] = t0:32
                    t1 = t0
                    t1 <<= 1                    // 2 * comps
                    t0 = mem32[inv + abi0.MeshInvariants.v_count]
                    a0 = mem32[inv + abi0.MeshInvariants.e_count]
                    t0 -= a0
                    a0 = mem32[inv + abi0.MeshInvariants.f_count]
                    t0 += a0                    // chi = V - E + F
                    t1 -= t0                    // 2*comps - chi
                    if t1 <s 0 then
                        t0 = 0
                        t0 -= t1
                        t0 >>= 1
                        t1 = 0
                        t1 -= t0
                    else
                        t1 >>= 1
                    end
                    mem32[inv + abi0.MeshInvariants.genus] = t1:32

                    // watertight = (f_count > 0 && nm_edges == 0 && b_edges == 0 && volume > 0.0)
                    t0 = mem32[inv + abi0.MeshInvariants.f_count]
                    t1 = mem32[inv + abi0.MeshInvariants.nm_edges]
                    a0 = mem32[inv + abi0.MeshInvariants.b_edges]
                    if t0 >u 0 then
                        if t1 == 0 then
                            if a0 == 0 then
                                a0 = mem64[inv + abi0.MeshInvariants.volume]
                                a1 = 0
                                invoke fm.f64_cmp_gt
                                if r0 ~= 0 then
                                    t0 = 1
                                    mem32[inv + abi0.MeshInvariants.watertight] = t0:32
                                end
                            end
                        end
                    end

                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// mesh_check_intent(arg0=*MeshInvariants, arg1=mesh_intent) -> ret0=REGI_OK / REGI_ERR_STRICT
align 4
mesh_check_intent:
    do
        let inv @ abi.arg0, intent @ abi.arg1, res @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        if intent == abi0.MeshIntent.SOLID then
            t0 = mem32[inv + abi0.MeshInvariants.watertight]
            if t0 ~= 0 then
                res = abi0.REGI_OK
            else
                res = abi0.REGI_ERR_STRICT
            end
        elseif intent == abi0.MeshIntent.SURFACE then
            t0 = mem32[inv + abi0.MeshInvariants.f_count]
            t1 = mem32[inv + abi0.MeshInvariants.nm_edges]
            if t0 >u 0 then
                if t1 == 0 then
                    res = abi0.REGI_OK
                else
                    res = abi0.REGI_ERR_STRICT
                end
            else
                res = abi0.REGI_ERR_STRICT
            end
        else
            res = abi0.REGI_OK
        end
        ret
    end

// ---- Semantic Placement (on / align) ----

// mesh_on(arg0=*EditMesh subject, arg1=*EditMesh target) -> ret0=REGI_OK / error
// Places subject cleanly on top of target (dz = target.max_z - subject.min_z).
align 4
mesh_on:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, locals(inv_s: u8[96], inv_t: u8[96]), align 16
            let sub @ abi.s0, tgt @ abi.s1
            sub = a0
            tgt = a1

            a0 = sub
            addr_stack @a1, frame.inv_s
            invoke mesh_compute_aabb
            if r0 == 0 then
                a0 = tgt
                addr_stack @a1, frame.inv_t
                invoke mesh_compute_aabb
                if r0 == 0 then
                    addr_stack @a0, frame.inv_t
                    a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
                    addr_stack @a1, frame.inv_s
                    a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
                    invoke fm.f64_sub
                    a3 = r0
                    a0 = sub
                    a1 = 0
                    a2 = 0
                    invoke mesh_move
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// mesh_align(arg0=*EditMesh subject, arg1=*EditMesh target, arg2=axis_mask) -> ret0=REGI_OK / error
// Centers subject on target along axes specified in axis_mask (ALIGN_X | ALIGN_Y | ALIGN_Z).
align 4
mesh_align:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv_s: u8[96], inv_t: u8[96], dx: u64, dy: u64, dz: u64), align 16
            let sub @ abi.s0, tgt @ abi.s1, mask @ abi.s2
            sub = a0
            tgt = a1
            mask = a2
            t0 = 0
            mem64[stack + frame.dx] = t0
            mem64[stack + frame.dy] = t0
            mem64[stack + frame.dz] = t0

            a0 = sub
            addr_stack @a1, frame.inv_s
            invoke mesh_compute_aabb
            if r0 == 0 then
                a0 = tgt
                addr_stack @a1, frame.inv_t
                invoke mesh_compute_aabb
                if r0 == 0 then
                    t0 = mask
                    t0 &= ALIGN_X
                    if t0 ~= 0 then
                        addr_stack @a0, frame.inv_t
                        a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
                        invoke fm.f64_add
                        a0 := r0
                        movi @a1, fm.F64_HALF
                        invoke fm.f64_mul
                        mem64[stack + frame.dx] = r0

                        addr_stack @a0, frame.inv_s
                        a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
                        invoke fm.f64_add
                        a0 := r0
                        movi @a1, fm.F64_HALF
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.dx]
                        invoke fm.f64_sub
                        mem64[stack + frame.dx] = r0
                    end

                    t0 = mask
                    t0 &= ALIGN_Y
                    if t0 ~= 0 then
                        addr_stack @a0, frame.inv_t
                        a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
                        invoke fm.f64_add
                        a0 := r0
                        movi @a1, fm.F64_HALF
                        invoke fm.f64_mul
                        mem64[stack + frame.dy] = r0

                        addr_stack @a0, frame.inv_s
                        a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
                        invoke fm.f64_add
                        a0 := r0
                        movi @a1, fm.F64_HALF
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.dy]
                        invoke fm.f64_sub
                        mem64[stack + frame.dy] = r0
                    end

                    t0 = mask
                    t0 &= ALIGN_Z
                    if t0 ~= 0 then
                        addr_stack @a0, frame.inv_t
                        a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
                        invoke fm.f64_add
                        a0 := r0
                        movi @a1, fm.F64_HALF
                        invoke fm.f64_mul
                        mem64[stack + frame.dz] = r0

                        addr_stack @a0, frame.inv_s
                        a1 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
                        invoke fm.f64_add
                        a0 := r0
                        movi @a1, fm.F64_HALF
                        invoke fm.f64_mul
                        a1 = r0
                        a0 = mem64[stack + frame.dz]
                        invoke fm.f64_sub
                        mem64[stack + frame.dz] = r0
                    end

                    a0 = sub
                    a1 = mem64[stack + frame.dx]
                    a2 = mem64[stack + frame.dy]
                    a3 = mem64[stack + frame.dz]
                    invoke mesh_move
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- Pairwise Contacts Classification (Separated / Touching / Overlapping) ----

// mesh_check_contact(arg0=*MeshInvariants a, arg1=*MeshInvariants b, arg2=eps_f64)
//   -> (ret0=CONTACT_SEPARATED|TOUCHING|OVERLAPPING, ret1=signed_gap_f64)
align 4
mesh_check_contact:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(gx: u64, gy: u64, gz: u64), align 16
            let ia @ abi.s0, ib @ abi.s1, eps @ abi.s2, gap @ abi.s3
            ia = a0
            ib = a1
            eps = a2

            // gap_x = max(a.min_x - b.max_x, b.min_x - a.max_x)
            a0 = mem64[ia + abi0.MeshInvariants.bbox_min_x]
            a1 = mem64[ib + abi0.MeshInvariants.bbox_max_x]
            invoke fm.f64_sub
            mem64[stack + frame.gx] = r0
            a0 = mem64[ib + abi0.MeshInvariants.bbox_min_x]
            a1 = mem64[ia + abi0.MeshInvariants.bbox_max_x]
            invoke fm.f64_sub
            a1 = r0
            a0 = mem64[stack + frame.gx]
            invoke fm.f64_max
            mem64[stack + frame.gx] = r0

            // gap_y
            a0 = mem64[ia + abi0.MeshInvariants.bbox_min_y]
            a1 = mem64[ib + abi0.MeshInvariants.bbox_max_y]
            invoke fm.f64_sub
            mem64[stack + frame.gy] = r0
            a0 = mem64[ib + abi0.MeshInvariants.bbox_min_y]
            a1 = mem64[ia + abi0.MeshInvariants.bbox_max_y]
            invoke fm.f64_sub
            a1 = r0
            a0 = mem64[stack + frame.gy]
            invoke fm.f64_max
            mem64[stack + frame.gy] = r0

            // gap_z
            a0 = mem64[ia + abi0.MeshInvariants.bbox_min_z]
            a1 = mem64[ib + abi0.MeshInvariants.bbox_max_z]
            invoke fm.f64_sub
            mem64[stack + frame.gz] = r0
            a0 = mem64[ib + abi0.MeshInvariants.bbox_min_z]
            a1 = mem64[ia + abi0.MeshInvariants.bbox_max_z]
            invoke fm.f64_sub
            a1 = r0
            a0 = mem64[stack + frame.gz]
            invoke fm.f64_max
            mem64[stack + frame.gz] = r0

            // signed_gap = max(gx, gy, gz)
            a0 = mem64[stack + frame.gx]
            a1 = mem64[stack + frame.gy]
            invoke fm.f64_max
            a0 := r0
            a1 = mem64[stack + frame.gz]
            invoke fm.f64_max
            gap = r0

            a0 = gap
            a1 = eps
            invoke fm.f64_cmp_gt
            if r0 ~= 0 then
                r0 = ContactKind.SEPARATED
                r1 = gap
            else
                a0 = eps
                invoke fm.f64_neg
                a1 = r0
                a0 = gap
                invoke fm.f64_cmp_lt
                if r0 ~= 0 then
                    r0 = ContactKind.OVERLAPPING
                    r1 = gap
                else
                    r0 = ContactKind.TOUCHING
                    r1 = gap
                end
            end
        end
        ret
    end

// ---- Deterministic BLAKE3-128 Geometry Hash (with -0.0 Canonicalization) ----

// mesh_hash_geo(arg0=*EditMesh, arg1=out16_ptr)
align 4
mesh_hash_geo:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(b3ctx: u8[1920], cval: u64), align 16
            let mp @ abi.s0, outp @ abi.s1, i @ abi.s2
            mp = a0
            outp = a1

            addr_stack @a0, frame.b3ctx
            invoke blake3.init

            // Hash canonicalized f64 coordinates (-0.0 -> +0.0)
            i = 0
            t0 = mem32[mp + abi0.EditMesh.vert_count]
            while i <u t0 do
                t1 = i
                t1 <<= 3

                a0 = mem64[mp + abi0.EditMesh.verts_x]
                a0 = mem64[a0 + t1]
                invoke fm.f64_canon_zero
                mem64[stack + frame.cval] = r0
                addr_stack @a0, frame.b3ctx
                addr_stack @a1, frame.cval
                a2 = 8
                invoke blake3.update

                t1 = i
                t1 <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_y]
                a0 = mem64[a0 + t1]
                invoke fm.f64_canon_zero
                mem64[stack + frame.cval] = r0
                addr_stack @a0, frame.b3ctx
                addr_stack @a1, frame.cval
                a2 = 8
                invoke blake3.update

                t1 = i
                t1 <<= 3
                a0 = mem64[mp + abi0.EditMesh.verts_z]
                a0 = mem64[a0 + t1]
                invoke fm.f64_canon_zero
                mem64[stack + frame.cval] = r0
                addr_stack @a0, frame.b3ctx
                addr_stack @a1, frame.cval
                a2 = 8
                invoke blake3.update

                i += 1
                t0 = mem32[mp + abi0.EditMesh.vert_count]
            end

            // Hash triangle index buffers
            t0 = mem32[mp + abi0.EditMesh.tri_count]
            if t0 >u 0 then
                t0 <<= 2
                addr_stack @a0, frame.b3ctx
                a1 = mem64[mp + abi0.EditMesh.tris_i0]
                a2 = t0
                invoke blake3.update

                t0 = mem32[mp + abi0.EditMesh.tri_count]
                t0 <<= 2
                addr_stack @a0, frame.b3ctx
                a1 = mem64[mp + abi0.EditMesh.tris_i1]
                a2 = t0
                invoke blake3.update

                t0 = mem32[mp + abi0.EditMesh.tri_count]
                t0 <<= 2
                addr_stack @a0, frame.b3ctx
                a1 = mem64[mp + abi0.EditMesh.tris_i2]
                a2 = t0
                invoke blake3.update
            end

            addr_stack @a0, frame.b3ctx
            a1 = outp
            a2 = 16
            invoke blake3.finish
        end
        ret
    end

end
