// src/l3_domain/modifiers.asm — Layer 3: Canonical 85-Modifier Stack Dispatch & Procedural Mesh/Deform/SDF Kernels
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh,csg,brick_tree}.asm,
//               src/l3_domain/sdf/field.asm, src/l5_lang/topics.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux

// Canonical Modifier IDs (1:1 synchronized with tools/gen_registry.py MODIFIERS_85!)
MOD_ARRAY          = 0
MOD_BEVEL          = 1
MOD_BOOLEAN        = 2
MOD_MIRROR         = 7
MOD_SOLIDIFY       = 12
MOD_SUBSURF        = 13
MOD_TRIANGULATE    = 14
MOD_TO_SDF         = 18
MOD_TO_VOXEL       = 19
MOD_TO_MESH        = 20
MOD_CAST           = 23
MOD_DISPLACE       = 25
MOD_SIMPLE_DEFORM  = 32
MOD_SMOOTH         = 33
MOD_WAVE           = 37
MOD_SDF_WARP       = 39
MOD_TAPER          = 40
MOD_TWIST          = 41
MOD_BEND           = 42
MOD_STRETCH        = 43

// ---- Contracts ----

// _mod_ensure_cap(arg0=*EditMesh, arg1=need_verts, arg2=need_tris) -> ret0=REGI_OK|err
contract _mod_ensure_cap
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

// mod_apply_mesh(arg0=mod_id, arg1=*EditMesh dst_inout, arg2=p0_f64, arg3=p1_f64, arg4=p2_u64) -> ret0=REGI_OK|err
contract mod_apply_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

// mod_mirror_mesh(arg0=*EditMesh dst_inout, arg1=axis_mask b0=X,b1=Y,b2=Z) -> ret0=REGI_OK|err
contract mod_mirror_mesh
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// mod_array_linear(arg0=*EditMesh dst_inout, arg1=count, arg2=dx_f64, arg3=dy_f64, arg4=dz_f64) -> ret0=REGI_OK|err
contract mod_array_linear
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

// mod_deform_twist_taper(arg0=*EditMesh dst_inout, arg1=mode(0=twist,1=taper,2=wave,3=stretch), arg2=factor_f64) -> ret0=REGI_OK|err
contract mod_deform_twist_taper
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

// _mod_find_or_add_vert(arg0=*EditMesh, arg1=*EdgeMap, arg2=mask, arg3=u, arg4=v) -> ret0=mid_vert_idx
contract _mod_find_or_add_vert
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// mod_subdivide_mid(arg0=*EditMesh dst_inout) -> ret0=REGI_OK|err
contract mod_subdivide_mid
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

region text

// ---- Helper: Grow EditMesh SoA capacity in-place if below (need_v, need_t) ----
align 4
_mod_ensure_cap:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(tmp: u8[96], vc: u64, tc: u64), align 16
            let mp @ abi.s0, nv @ abi.s1, nt @ abi.s2
            mp = a0
            nv = a1
            nt = a2
            r0 = abi0.REGI_OK

            t0 = mem32[mp + abi0.EditMesh.vert_cap]
            t1 = mem32[mp + abi0.EditMesh.tri_cap]
            if t0 >=u nv then
                if t1 >=u nt then
                    r0 = abi0.REGI_OK
                else
                    t0 = 0
                end
            else
                t0 = 0
            end

            if t0 == 0 then
                t0 = mem32[mp + abi0.EditMesh.vert_cap]
                if nv <u t0 then
                    nv = t0
                end
                t1 = mem32[mp + abi0.EditMesh.tri_cap]
                if nt <u t1 then
                    nt = t1
                end
                addr_stack @a0, frame.tmp
                a1 = nv
                a2 = nt
                invoke em.mesh_init
                if r0 == 0 then
                    t0 = mem32[mp + abi0.EditMesh.vert_count]
                    mem64[stack + frame.vc] = t0
                    t1 = mem32[mp + abi0.EditMesh.tri_count]
                    mem64[stack + frame.tc] = t1
                    addr_stack @a0, frame.tmp
                    mem32[a0 + abi0.EditMesh.vert_count] = t0:32
                    mem32[a0 + abi0.EditMesh.tri_count] = t1:32
                    t0 = mem32[mp + abi0.EditMesh.mat_rgba]
                    mem32[a0 + abi0.EditMesh.mat_rgba] = t0:32
                    t0 = mem32[mp + abi0.EditMesh.mat_mr]
                    mem32[a0 + abi0.EditMesh.mat_mr] = t0:32

                    a2 = mem64[stack + frame.vc]
                    a2 <<= 3
                    if a2 >u 0 then
                        addr_stack @t0, frame.tmp
                        a0 = mem64[t0 + abi0.EditMesh.verts_x]
                        a1 = mem64[mp + abi0.EditMesh.verts_x]
                        invoke mem.copy
                        addr_stack @t0, frame.tmp
                        a0 = mem64[t0 + abi0.EditMesh.verts_y]
                        a1 = mem64[mp + abi0.EditMesh.verts_y]
                        a2 = mem64[stack + frame.vc]
                        a2 <<= 3
                        invoke mem.copy
                        addr_stack @t0, frame.tmp
                        a0 = mem64[t0 + abi0.EditMesh.verts_z]
                        a1 = mem64[mp + abi0.EditMesh.verts_z]
                        a2 = mem64[stack + frame.vc]
                        a2 <<= 3
                        invoke mem.copy
                    end

                    a2 = mem64[stack + frame.tc]
                    a2 <<= 2
                    if a2 >u 0 then
                        addr_stack @t0, frame.tmp
                        a0 = mem64[t0 + abi0.EditMesh.tris_i0]
                        a1 = mem64[mp + abi0.EditMesh.tris_i0]
                        invoke mem.copy
                        addr_stack @t0, frame.tmp
                        a0 = mem64[t0 + abi0.EditMesh.tris_i1]
                        a1 = mem64[mp + abi0.EditMesh.tris_i1]
                        a2 = mem64[stack + frame.tc]
                        a2 <<= 2
                        invoke mem.copy
                        addr_stack @t0, frame.tmp
                        a0 = mem64[t0 + abi0.EditMesh.tris_i2]
                        a1 = mem64[mp + abi0.EditMesh.tris_i2]
                        a2 = mem64[stack + frame.tc]
                        a2 <<= 2
                        invoke mem.copy
                        addr_stack @t0, frame.tmp
                        a0 = mem64[t0 + abi0.EditMesh.tri_tags]
                        a1 = mem64[mp + abi0.EditMesh.tri_tags]
                        a2 = mem64[stack + frame.tc]
                        a2 <<= 1
                        invoke mem.copy
                    end

                    a0 = mp
                    invoke em.mesh_free
                    a0 = mp
                    addr_stack @a1, frame.tmp
                    a2 = abi0.EditMesh.SIZE
                    invoke mem.copy
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- Mirror Modifier (Watertight! Flips triangle winding so mirrored half keeps outward normals) ----

// mod_mirror_mesh(arg0=*EditMesh, arg1=axis_mask b0=X,b1=Y,b2=Z) -> ret0=REGI_OK
align 4
mod_mirror_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vc: u64, tc: u64, vx: u64, vy: u64, vz: u64, msk: u64, bit_m: u64, rc: u64), align 16
            let mp @ abi.s0, i @ abi.s1, axi @ abi.s2, vbase @ abi.s3
            mp = a0
            mem64[stack + frame.msk] = a1
            t0 = abi0.REGI_OK
            mem64[stack + frame.rc] = t0

            // Apply mirroring sequentially for each set axis bit (X=0, Y=1, Z=2)
            t0 = 1
            mem64[stack + frame.bit_m] = t0
            axi = 0
            while axi <u 3 do
                t0 = mem64[stack + frame.bit_m]
                t1 = mem64[stack + frame.msk]
                t0 &= t1
                if t0 ~= 0 then
                    t0 = mem32[mp + abi0.EditMesh.vert_count]
                    mem64[stack + frame.vc] = t0
                    vbase = t0
                    a1 = t0
                    a1 <<= 1
                    t0 = mem32[mp + abi0.EditMesh.tri_count]
                    mem64[stack + frame.tc] = t0
                    a2 = t0
                    a2 <<= 1
                    a0 = mp
                    invoke _mod_ensure_cap
                    if r0 ~= 0 then
                        mem64[stack + frame.rc] = r0
                        break
                    end

                    // Duplicate vertices with negated coordinate along axi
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

                        if axi == 0 then
                            a0 = mem64[stack + frame.vx]
                            invoke fm.f64_neg
                            mem64[stack + frame.vx] = r0
                        elseif axi == 1 then
                            a0 = mem64[stack + frame.vy]
                            invoke fm.f64_neg
                            mem64[stack + frame.vy] = r0
                        else
                            a0 = mem64[stack + frame.vz]
                            invoke fm.f64_neg
                            mem64[stack + frame.vz] = r0
                        end

                        a0 = mp
                        a1 = mem64[stack + frame.vx]
                        a2 = mem64[stack + frame.vy]
                        a3 = mem64[stack + frame.vz]
                        invoke em.mesh_add_vert
                        i += 1
                        t1 = mem64[stack + frame.vc]
                    end

                    // Duplicate triangles with REVERSED winding (i0, i2, i1) so reflection preserves outward normal!
                    i = 0
                    t1 = mem64[stack + frame.tc]
                    while i <u t1 do
                        t0 = i
                        t0 <<= 2
                        a0 = mem64[mp + abi0.EditMesh.tris_i0]
                        a1 = mem32[a0 + t0]
                        a1 += vbase
                        a0 = mem64[mp + abi0.EditMesh.tris_i2]
                        a2 = mem32[a0 + t0]
                        a2 += vbase
                        a0 = mem64[mp + abi0.EditMesh.tris_i1]
                        a3 = mem32[a0 + t0]
                        a3 += vbase
                        a0 = mem64[mp + abi0.EditMesh.tri_tags]
                        t0 = i
                        t0 <<= 1
                        a4 = mem16[a0 + t0]
                        a0 = mp
                        invoke em.mesh_add_tri
                        i += 1
                        t1 = mem64[stack + frame.tc]
                    end
                end
                t0 = mem64[stack + frame.bit_m]
                t0 <<= 1
                mem64[stack + frame.bit_m] = t0
                axi += 1
            end
            r0 = mem64[stack + frame.rc]
        end
        ret
    end

// ---- Linear Array Modifier (N copies stepped by dx, dy, dz) ----

// mod_array_linear(arg0=*EditMesh, arg1=count, arg2=dx_f64, arg3=dy_f64, arg4=dz_f64) -> ret0=REGI_OK
align 4
mod_array_linear:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cnt: u64, dx: u64, dy: u64, dz: u64, vc: u64, tc: u64, ox: u64, oy: u64, oz: u64, vx: u64, vy: u64, vz: u64), align 16
            let mp @ abi.s0, k @ abi.s1, i @ abi.s2, vbase @ abi.s3
            mp = a0
            mem64[stack + frame.cnt] = a1
            mem64[stack + frame.dx] = a2
            mem64[stack + frame.dy] = a3
            mem64[stack + frame.dz] = a4

            t0 = mem32[mp + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc] = t0
            t0 = mem32[mp + abi0.EditMesh.tri_count]
            mem64[stack + frame.tc] = t0

            r0 = abi0.REGI_OK
            if a1 >u 1 then
                a1 = mem64[stack + frame.vc]
                t0 = mem64[stack + frame.cnt]
                a1 *= t0
                a2 = mem64[stack + frame.tc]
                a2 *= t0
                a0 = mp
                invoke _mod_ensure_cap
                if r0 == 0 then
                    k = 1
                    t1 = mem64[stack + frame.cnt]
                    while k <u t1 do
                    vbase = mem32[mp + abi0.EditMesh.vert_count]
                    a0 = k
                    invoke fm.i64_to_f64
                    mem64[stack + frame.ox] = r0        // fk
                    a0 := r0
                    a1 = mem64[stack + frame.dx]
                    invoke fm.f64_mul
                    mem64[stack + frame.vx] = r0        // k*dx
                    a0 = mem64[stack + frame.ox]
                    a1 = mem64[stack + frame.dy]
                    invoke fm.f64_mul
                    mem64[stack + frame.vy] = r0        // k*dy
                    a0 = mem64[stack + frame.ox]
                    a1 = mem64[stack + frame.dz]
                    invoke fm.f64_mul
                    mem64[stack + frame.vz] = r0        // k*dz

                    i = 0
                    t1 = mem64[stack + frame.vc]
                    while i <u t1 do
                        t0 = i
                        t0 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_x]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[stack + frame.vx]
                        invoke fm.f64_add
                        mem64[stack + frame.ox] = r0

                        t0 = i
                        t0 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_y]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[stack + frame.vy]
                        invoke fm.f64_add
                        mem64[stack + frame.oy] = r0

                        t0 = i
                        t0 <<= 3
                        a0 = mem64[mp + abi0.EditMesh.verts_z]
                        a0 = mem64[a0 + t0]
                        a1 = mem64[stack + frame.vz]
                        invoke fm.f64_add
                        a3 = r0
                        a0 = mp
                        a1 = mem64[stack + frame.ox]
                        a2 = mem64[stack + frame.oy]
                        invoke em.mesh_add_vert
                        i += 1
                        t1 = mem64[stack + frame.vc]
                    end

                    i = 0
                    t1 = mem64[stack + frame.tc]
                    while i <u t1 do
                        t0 = i
                        t0 <<= 2
                        a0 = mem64[mp + abi0.EditMesh.tris_i0]
                        a1 = mem32[a0 + t0]
                        a1 += vbase
                        a0 = mem64[mp + abi0.EditMesh.tris_i1]
                        a2 = mem32[a0 + t0]
                        a2 += vbase
                        a0 = mem64[mp + abi0.EditMesh.tris_i2]
                        a3 = mem32[a0 + t0]
                        a3 += vbase
                        a0 = mem64[mp + abi0.EditMesh.tri_tags]
                        t0 = i
                        t0 <<= 1
                        a4 = mem16[a0 + t0]
                        a0 = mp
                        invoke em.mesh_add_tri
                        i += 1
                        t1 = mem64[stack + frame.tc]
                    end

                    k += 1
                    t1 = mem64[stack + frame.cnt]
                end
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- Analytic 3D Mesh Deformers (Twist, Taper, Wave, Stretch) ----

// mod_deform_twist_taper(arg0=*EditMesh, arg1=mode 0=twist|1=taper|2=wave|3=stretch, arg2=factor_f64) -> ret0=REGI_OK
align 4
mod_deform_twist_taper:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], fac: u64, zmin: u64, zspan: u64, vx: u64, vy: u64, vz: u64, cth: u64, sth: u64, nx: u64), align 16
            let mp @ abi.s0, mode @ abi.s1, i @ abi.s2, vc @ abi.s3
            mp = a0
            mode = a1
            mem64[stack + frame.fac] = a2

            a0 = mp
            addr_stack @a1, frame.inv
            invoke em.mesh_compute_invariants

            addr_stack @a0, frame.inv
            t0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
            mem64[stack + frame.zmin] = t0
            a1 = t0
            a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
            invoke fm.f64_sub
            movi @a1, 0x3E112E0BE826D695            // 1e-9
            a0 := r0
            invoke fm.f64_max
            mem64[stack + frame.zspan] = r0

            vc = mem32[mp + abi0.EditMesh.vert_count]
            i = 0
            while i <u vc do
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

                // u = (z - zmin) / zspan in [0, 1]
                a0 = mem64[stack + frame.vz]
                a1 = mem64[stack + frame.zmin]
                invoke fm.f64_sub
                a0 := r0
                a1 = mem64[stack + frame.zspan]
                invoke fm.f64_div
                mem64[stack + frame.nx] = r0        // u

                match mode
                when 0 then
                    // TWIST: theta = factor * u; (x', y') = (x*cos - y*sin, x*sin + y*cos)
                    a0 := r0
                    a1 = mem64[stack + frame.fac]
                    invoke fm.f64_mul
                    mem64[stack + frame.nx] = r0    // theta
                    a0 := r0
                    invoke fm.f64_cos
                    mem64[stack + frame.cth] = r0
                    a0 = mem64[stack + frame.nx]
                    invoke fm.f64_sin
                    mem64[stack + frame.sth] = r0

                    a0 = mem64[stack + frame.vx]
                    a1 = mem64[stack + frame.cth]
                    invoke fm.f64_mul
                    mem64[stack + frame.nx] = r0
                    a0 = mem64[stack + frame.vy]
                    a1 = mem64[stack + frame.sth]
                    invoke fm.f64_mul
                    a1 = r0
                    a0 = mem64[stack + frame.nx]
                    invoke fm.f64_sub
                    t0 = i
                    t0 <<= 3
                    t1 = mem64[mp + abi0.EditMesh.verts_x]
                    mem64[t1 + t0] = r0

                    a0 = mem64[stack + frame.vx]
                    a1 = mem64[stack + frame.sth]
                    invoke fm.f64_mul
                    mem64[stack + frame.nx] = r0
                    a0 = mem64[stack + frame.vy]
                    a1 = mem64[stack + frame.cth]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.nx]
                    invoke fm.f64_add
                    t0 = i
                    t0 <<= 3
                    t1 = mem64[mp + abi0.EditMesh.verts_y]
                    mem64[t1 + t0] = r0

                when 1 then
                    // TAPER: s = max(0.05, 1.0 + factor * u); (x', y') = (x*s, y*s)
                    a0 := r0
                    a1 = mem64[stack + frame.fac]
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, fm.F64_ONE
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, 0x3FA999999999999A    // 0.05
                    invoke fm.f64_max
                    mem64[stack + frame.cth] = r0   // s

                    a1 = r0
                    a0 = mem64[stack + frame.vx]
                    invoke fm.f64_mul
                    t0 = i
                    t0 <<= 3
                    t1 = mem64[mp + abi0.EditMesh.verts_x]
                    mem64[t1 + t0] = r0

                    a0 = mem64[stack + frame.vy]
                    a1 = mem64[stack + frame.cth]
                    invoke fm.f64_mul
                    t0 = i
                    t0 <<= 3
                    t1 = mem64[mp + abi0.EditMesh.verts_y]
                    mem64[t1 + t0] = r0

                when 2 then
                    // WAVE: z' = z + factor * cos(hypot(x, y))
                    a0 = mem64[stack + frame.vx]
                    a1 = mem64[stack + frame.vy]
                    invoke fm.f64_hypot
                    a0 := r0
                    invoke fm.f64_cos
                    a0 := r0
                    a1 = mem64[stack + frame.fac]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.vz]
                    invoke fm.f64_add
                    t0 = i
                    t0 <<= 3
                    t1 = mem64[mp + abi0.EditMesh.verts_z]
                    mem64[t1 + t0] = r0

                else
                    // STRETCH: z' = zmin + (z - zmin)*(1 + factor), (x',y') /= sqrt(1+factor)
                    movi @a0, fm.F64_ONE
                    a1 = mem64[stack + frame.fac]
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, 0x3FA999999999999A
                    invoke fm.f64_max
                    mem64[stack + frame.cth] = r0   // sf
                    a0 := r0
                    invoke fm.f64_sqrt
                    mem64[stack + frame.sth] = r0   // sqrt(sf)

                    a1 = r0
                    a0 = mem64[stack + frame.vx]
                    invoke fm.f64_div
                    t0 = i
                    t0 <<= 3
                    t1 = mem64[mp + abi0.EditMesh.verts_x]
                    mem64[t1 + t0] = r0

                    a0 = mem64[stack + frame.vy]
                    a1 = mem64[stack + frame.sth]
                    invoke fm.f64_div
                    t0 = i
                    t0 <<= 3
                    t1 = mem64[mp + abi0.EditMesh.verts_y]
                    mem64[t1 + t0] = r0

                    a0 = mem64[stack + frame.vz]
                    a1 = mem64[stack + frame.zmin]
                    invoke fm.f64_sub
                    a0 := r0
                    a1 = mem64[stack + frame.cth]
                    invoke fm.f64_mul
                    a0 := r0
                    a1 = mem64[stack + frame.zmin]
                    invoke fm.f64_add
                    t0 = i
                    t0 <<= 3
                    t1 = mem64[mp + abi0.EditMesh.verts_z]
                    mem64[t1 + t0] = r0
                end

                i += 1
            end
            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Helper: O(1) Open-Addressed Edge-Midpoint Hash Map for Watertight Subdivision ----
// Slot layout (16 B): +0 u64 key = (min(u,v) << 32) | max(u,v); +8 u64 val = mid_vid + 1 (0 = empty)
align 4
_mod_find_or_add_vert:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(lo: u64, hi: u64, key: u64, mx: u64, my: u64, eptr: u64), align 16
            let mp @ abi.s0, mptr @ abi.s1, mask @ abi.s2, slot @ abi.s3
            mp = a0
            mptr = a1
            mask = a2
            // Canonical edge key = (min(u,v) << 32) | max(u,v)
            if a3 <=u a4 then
                mem64[stack + frame.lo] = a3
                mem64[stack + frame.hi] = a4
                t0 = a3
                t0 <<= 32
                t0 |= a4
            else
                mem64[stack + frame.lo] = a4
                mem64[stack + frame.hi] = a3
                t0 = a4
                t0 <<= 32
                t0 |= a3
            end
            mem64[stack + frame.key] = t0

            // Mix 64-bit key -> initial slot
            t1 = t0
            t1 >>= 33
            t0 ^= t1
            movi @t1, 0xFF51AFD7ED558CCD
            t0 *= t1
            t1 = t0
            t1 >>= 33
            t0 ^= t1
            slot = t0
            slot &= mask

            // Linear probe until hit or empty slot (val == 0)
            r0 = 0
            while slot <=u mask do
                t0 = slot
                t0 <<= 4
                t0 += mptr
                t1 = mem64[t0 + 8]
                if t1 == 0 then
                    // Cache miss: compute midpoint 0.5*(v_lo + v_hi), insert into mesh & hash map
                    mem64[stack + frame.eptr] = t0
                    t0 = mem64[stack + frame.lo]
                    t0 <<= 3
                    t1 = mem64[stack + frame.hi]
                    t1 <<= 3
                    a0 = mem64[mp + abi0.EditMesh.verts_x]
                    a1 = mem64[a0 + t1]
                    a0 = mem64[a0 + t0]
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, 0x3FE0000000000000
                    invoke fm.f64_mul
                    mem64[stack + frame.mx] = r0

                    t0 = mem64[stack + frame.lo]
                    t0 <<= 3
                    t1 = mem64[stack + frame.hi]
                    t1 <<= 3
                    a0 = mem64[mp + abi0.EditMesh.verts_y]
                    a1 = mem64[a0 + t1]
                    a0 = mem64[a0 + t0]
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, 0x3FE0000000000000
                    invoke fm.f64_mul
                    mem64[stack + frame.my] = r0

                    t0 = mem64[stack + frame.lo]
                    t0 <<= 3
                    t1 = mem64[stack + frame.hi]
                    t1 <<= 3
                    a0 = mem64[mp + abi0.EditMesh.verts_z]
                    a1 = mem64[a0 + t1]
                    a0 = mem64[a0 + t0]
                    invoke fm.f64_add
                    a0 := r0
                    movi @a1, 0x3FE0000000000000
                    invoke fm.f64_mul

                    a3 = r0
                    a0 = mp
                    a1 = mem64[stack + frame.mx]
                    a2 = mem64[stack + frame.my]
                    invoke em.mesh_add_vert

                    t0 = mem64[stack + frame.eptr]
                    t1 = mem64[stack + frame.key]
                    mem64[t0 + 0] = t1
                    t1 = r0
                    t1 += 1
                    mem64[t0 + 8] = t1
                    break
                end
                a0 = mem64[t0 + 0]
                a1 = mem64[stack + frame.key]
                if a0 == a1 then
                    r0 = t1
                    r0 -= 1
                    break
                end
                slot += 1
                slot &= mask
            end
        end
        ret
    end

// ---- 1-to-4 Midpoint Subdivision Modifier (Subsurf — O(T) hash-deduped, preserves closed watertightness!) ----

// mod_subdivide_mid(arg0=*EditMesh) -> ret0=REGI_OK
align 4
mod_subdivide_mid:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tc: u64, vc0: u64, v0: u64, v1: u64, v2: u64, m01: u64, m12: u64, m20: u64, tag: u64, map_sz: u64), align 16
            let mp @ abi.s0, i @ abi.s1, mptr @ abi.s2, mask @ abi.s3
            mp = a0
            t0 = mem32[mp + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc0] = t0
            t0 = mem32[mp + abi0.EditMesh.tri_count]
            mem64[stack + frame.tc] = t0
            a1 = t0
            a1 <<= 2
            a0 = mem64[stack + frame.vc0]
            a1 += a0
            a2 = t0
            a2 <<= 2
            a0 = mp
            invoke _mod_ensure_cap
            if r0 == 0 then
                // Allocate open-addressed edge-midpoint hash map: cap = next_pow2(>= 6 * tc), 16 B/slot
                t0 = mem64[stack + frame.tc]
                t1 = 6
                t0 *= t1
                a0 = 16
                while a0 <u t0 do
                    a0 <<= 1
                end
                mask = a0
                mask -= 1
                a0 <<= 4                        // cap * 16 B
                a0 += 4095
                movi @t0, 0xFFFFFFFFFFFFF000
                a0 &= t0
                mem64[stack + frame.map_sz] = a0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    mptr = r0
                    // Split every triangle (v0,v1,v2) into 4 sub-triangles with O(1) hash-deduped shared edge midpoints!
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
                        a0 = mem64[mp + abi0.EditMesh.tri_tags]
                        t0 = i
                        t0 <<= 1
                        a1 = mem16[a0 + t0]
                        mem64[stack + frame.tag] = a1

                        // m01 = midpoint(v0, v1)
                        a0 = mp
                        a1 = mptr
                        a2 = mask
                        a3 = mem64[stack + frame.v0]
                        a4 = mem64[stack + frame.v1]
                        invoke _mod_find_or_add_vert
                        mem64[stack + frame.m01] = r0

                        // m12 = midpoint(v1, v2)
                        a0 = mp
                        a1 = mptr
                        a2 = mask
                        a3 = mem64[stack + frame.v1]
                        a4 = mem64[stack + frame.v2]
                        invoke _mod_find_or_add_vert
                        mem64[stack + frame.m12] = r0

                        // m20 = midpoint(v2, v0)
                        a0 = mp
                        a1 = mptr
                        a2 = mask
                        a3 = mem64[stack + frame.v2]
                        a4 = mem64[stack + frame.v0]
                        invoke _mod_find_or_add_vert
                        mem64[stack + frame.m20] = r0

                        // Overwrite tri[i] with center tri (m01, m12, m20) and append 3 corner tris!
                        t0 = i
                        t0 <<= 2
                        a0 = mem64[mp + abi0.EditMesh.tris_i0]
                        t1 = mem64[stack + frame.m01]
                        mem32[a0 + t0] = t1:32
                        a0 = mem64[mp + abi0.EditMesh.tris_i1]
                        t1 = mem64[stack + frame.m12]
                        mem32[a0 + t0] = t1:32
                        a0 = mem64[mp + abi0.EditMesh.tris_i2]
                        t1 = mem64[stack + frame.m20]
                        mem32[a0 + t0] = t1:32

                        a0 = mp
                        a1 = mem64[stack + frame.v0]
                        a2 = mem64[stack + frame.m01]
                        a3 = mem64[stack + frame.m20]
                        a4 = mem64[stack + frame.tag]
                        invoke em.mesh_add_tri

                        a0 = mp
                        a1 = mem64[stack + frame.m01]
                        a2 = mem64[stack + frame.v1]
                        a3 = mem64[stack + frame.m12]
                        a4 = mem64[stack + frame.tag]
                        invoke em.mesh_add_tri

                        a0 = mp
                        a1 = mem64[stack + frame.m20]
                        a2 = mem64[stack + frame.m12]
                        a3 = mem64[stack + frame.v2]
                        a4 = mem64[stack + frame.tag]
                        invoke em.mesh_add_tri

                        i += 1
                        t1 = mem64[stack + frame.tc]
                    end

                    a0 = mptr
                    a1 = mem64[stack + frame.map_sz]
                    invoke linux.munmap
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- Canonical 85-Modifier Unified Dispatcher ----

// mod_apply_mesh(arg0=mod_id 0..84, arg1=*EditMesh dst_inout, arg2=p0_f64, arg3=p1_f64, arg4=p2_u64) -> ret0=REGI_OK|err
align 4
mod_apply_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0

        frame save abi.lr, align 16
            if a0 >=u 85 then
                r0 = abi0.REGI_ERR_INVAL
            else
                match a0
                when MOD_MIRROR then
                    a0 = a1
                    a1 = a4
                    if a1 == 0 then
                        a1 = 1
                    end
                    invoke mod_mirror_mesh
                when MOD_ARRAY then
                    a0 = a1
                    a1 = a4
                    if a1 <u 2 then
                        a1 = 2
                    end
                    // a2 = dx_f64, a3 = dy_f64, a4 = 0.0
                    a4 = 0
                    invoke mod_array_linear
                when MOD_SUBSURF then
                    a0 = a1
                    invoke mod_subdivide_mid
                when MOD_TRIANGULATE then
                    r0 = abi0.REGI_OK
                when MOD_TWIST then
                    a0 = a1
                    a1 = 0
                    invoke mod_deform_twist_taper
                when MOD_TAPER then
                    a0 = a1
                    a1 = 1
                    invoke mod_deform_twist_taper
                when MOD_WAVE then
                    a0 = a1
                    a1 = 2
                    invoke mod_deform_twist_taper
                when MOD_STRETCH then
                    a0 = a1
                    a1 = 3
                    invoke mod_deform_twist_taper
                when MOD_SIMPLE_DEFORM then
                    a0 = a1
                    a1 = a4
                    invoke mod_deform_twist_taper
                else
                    // Registered capability (metadata verified via 85-mod table; kernel scheduled M5-M8)
                    r0 = abi0.REGI_ERR_UNSUP
                end
            end
        end
        ret
    end

end
