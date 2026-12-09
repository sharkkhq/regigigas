// src/l5_lang/eval.asm — Layer 5: Regigigas Script Lexer, Parser & Transactional Evaluator
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/store.asm,
//               src/l2_core/edit_mesh.asm, std/abi/linux.asm, std/mem.asm, std/slab.asm,
//               std/os/linux.asm, std/fmt.asm, std/fmt_float.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Supported M1 Regigigas Script Grammar:
//   stmt      := 'units' ('mm'|'cm'|'m'|'in')
//              | 'let' ident '=' expr
//              | '?' ('observe'|'lint') '(' ')'
//              | '?' 'clearance' '(' ident ',' ident ')'
//              | ident '=' mesh_pipe
//   mesh_pipe := mesh_src ('|' mesh_op)*
//   mesh_src  := ('box'|'cyl'|'cone'|'sphere'|'plane') '(' arg_list ')' | ident
//   mesh_op   := 'move'|'rot'|'scale'|'on'|'align'|'mat'|'mesh_intent' '(' arg_list ')'
//   expr      := term (('+'|'-') term)* ; term := primary (('*'|'/') primary)*
//   number    := ['-'] digits ['.' digits] ['mm'|'cm'|'m'|'in'|'deg']

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/store.asm" as store
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/csg.asm" as csg
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "src/l3_domain/sdf/mesh_sdf.asm" as msdf
import "src/l3_domain/sdf/to_mesh.asm" as tm
import "src/l3_domain/remesh.asm" as rm
import "src/l3_domain/sculpt/sculpt.asm" as sc
import "src/l3_domain/uv/uv.asm" as uv
import "src/l3_domain/rig/armature.asm" as rig
import "src/l3_domain/physics/soft_cloth.asm" as cloth
import "src/l3_domain/drawing/drawing.asm" as drw
import "src/l6_io/io_util.asm" as iou
import "src/l6_io/import_glb.asm" as iglb
import "src/l6_io/anim_glb.asm" as aglb
import "src/l3_domain/modifiers.asm" as mods
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/slab.asm" as slab
import "std/os/linux.asm" as linux
import "std/ds/bytebuf.asm" as bb

if_arch x86
    bits 64
end

// ---- Unit Scale Constants (to meters, IEEE-754 f64 bits) ----
UNIT_MM_F64         = 0x3F50624DD2F1A9FC    // 0.001
UNIT_CM_F64         = 0x3F847AE147AE147B    // 0.01
UNIT_M_F64          = 0x3FF0000000000000    // 1.0
UNIT_IN_F64         = 0x3F9A027525460AA6    // 0.0254
F64_TEN             = 0x4024000000000000    // 10.0

EVAL_MAX_VARS       = 64
EVAL_MAX_LOCALS     = 16
EVAL_MAX_MESH_SLOTS = 256

// ---- Persistent Scalar Variable (48 bytes) ----
struct EvalVar, layout=c
    name:     u8[32]                        // +0
    name_len: u32                           // +32
    _pad0:    u32                           // +36
    val_f64:  u64                           // +40
end
assert EvalVar.SIZE == 48

// ---- Transaction-Local Mesh Variable (_tmp, 48 bytes) ----
struct EvalLocal, layout=c
    name:     u8[32]                        // +0
    name_len: u32                           // +32
    intent:   u16                           // +36
    _pad0:    u16                           // +38
    mesh_ptr: u64                           // +40
end
assert EvalLocal.SIZE == 48

// ---- Eval Session State (144 bytes) ----
struct EvalSession, layout=c
    store_ptr:   u64                        // +0   *store.Store
    mesh_pool:   u8[80]                     // +8   slab.SlabPool (EditMesh 96 B x 256)
    vars_ptr:    u64                        // +88  *EvalVar[64]
    locals_ptr:  u64                        // +96  *EvalLocal[16]
    unit_scale:  u64                        // +104 f64 active unit scale (default 1.0 m)
    var_count:   u32                        // +112
    local_count: u32                        // +116
    alloc_ptr:   u64                        // +120 *u64[EVAL_MAX_MESH_SLOTS] live EditMesh* table
    alloc_count: u32                        // +128 count of tracked EditMesh*
    _reserved:   u8[12]                     // +132..143
end
assert EvalSession.SIZE == 144

// ---- Parser Cursor (32 bytes) ----
struct EvalCur, layout=c
    src:  u64                               // +0   *u8
    len:  u64                               // +8
    pos:  u64                               // +16
    line: u32                               // +24
    err:  i32                               // +28
end
assert EvalCur.SIZE == 32

// ---- Contracts ----

contract eval_session_init
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract eval_session_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract eval_collect_meshes
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract eval_observe_rev
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4608
    stack_net 0
end

contract eval_script
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 7680
    stack_net 0
end

// _eval_make_sdf_prim(arg0=*EditMesh, arg1=kind 0=torus|1=ellipsoid|2=helix|3=sdf_blend|4=qef_box, arg2=v0_f64, arg3=v1_f64, arg4=v2_f64) -> ret0=REGI_OK|err
contract _eval_make_sdf_prim
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 5632
    stack_net 0
end

// _eval_try_m5_op(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp, arg3=kw_p, arg4=kw_l) -> ret0=0 OK | 1 unknown | err (<0)
contract _eval_try_m5_op
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 5632
    stack_net 0
end

// _eval_m6_rig_op(arg0=*EditMesh mp, arg1=kind 0=bend_ik|1=skin_twist, arg2=v0, arg3=v1, arg4=v2) -> ret0=REGI_OK|err
contract _eval_m6_rig_op
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3584
    stack_net 0
end

// _eval_make_m7_prim(arg0=*EditMesh mp, arg1=kind 0=stroke_ribbon|1=stroke_loop|2=cloth_drape|3=stroke_fill, arg2=v0, arg3=v1, arg4=v2) -> ret0=REGI_OK|err
contract _eval_make_m7_prim
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 6144
    stack_net 0
end

// _eval_swirl_op(arg0=*EditMesh mp, arg1=amp_f64, arg2=rad_f64_or_0) -> ret0=REGI_OK
contract _eval_swirl_op
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1792
    stack_net 0
end

// Internal helpers
contract _cur_skip_ws
    inputs    abi.arg0
    outputs   none
    clobbers  abi.t0, abi.t1, abi.arg1, abi.arg2, flags
    stack_max 0
    stack_net 0
end

contract _cur_scan_ident
    inputs    abi.arg0
    outputs   abi.ret0, abi.ret1
    clobbers  abi.arg3, abi.arg4, abi.arg5, abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract _span_eq_lit
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _eval_expr
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

contract _eval_atom
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 320
    stack_net 0
end

contract _eval_find_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 320
    stack_net 0
end

contract _bb_push_str
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

region rodata
s_kw_units:      byte "units"
s_kw_let:        byte "let"
s_kw_mm:         byte "mm"
s_kw_cm:         byte "cm"
s_kw_m:          byte "m"
s_kw_in:         byte "in"
s_kw_deg:        byte "deg"
s_kw_observe:    byte "observe"
s_kw_lint:       byte "lint"
s_kw_clearance:  byte "clearance"
s_kw_box:        byte "box"
s_kw_cyl:        byte "cyl"
s_kw_cone:       byte "cone"
s_kw_sphere:     byte "sphere"
s_kw_plane:      byte "plane"
s_kw_torus:      byte "torus"
s_kw_ellipsoid:  byte "ellipsoid"
s_kw_helix:      byte "helix"
s_kw_sdf_blend:  byte "sdf_blend"
s_kw_qef_box:    byte "qef_box"
s_kw_remesh:     byte "remesh"
s_kw_decimate:   byte "decimate"
s_kw_sculpt:     byte "sculpt"
s_kw_smooth:     byte "smooth"
s_kw_flatten:    byte "flatten"
s_kw_pinch:      byte "pinch"
s_kw_uv_unwrap:  byte "uv_unwrap"
s_kw_bend_ik:       byte "bend_ik"
s_kw_skin_twist:    byte "skin_twist"
s_kw_stroke_ribbon: byte "stroke_ribbon"
s_kw_stroke_loop:   byte "stroke_loop"
s_kw_stroke_fill:   byte "stroke_fill"
s_kw_cloth_drape:   byte "cloth_drape"
s_kw_swirl:         byte "swirl"
s_kw_sdf_torus:     byte "sdf.torus"
s_kw_sdf_ellipsoid: byte "sdf.ellipsoid"
s_kw_sdf_helix:     byte "sdf.helix"
s_kw_sdf_blend_dot: byte "sdf.blend"
s_kw_drawing_ribbon: byte "drawing.ribbon"
s_kw_drawing_loop:  byte "drawing.loop"
s_kw_drawing_fill:  byte "drawing.fill"
s_kw_seg:           byte "seg"
s_kw_axis:          byte "axis"
s_kw_load:          byte "load"
s_kw_tex:           byte "tex"
s_kw_anim:          byte "anim"
s_kw_play:          byte "play"
s_kw_attach:        byte "attach"
s_kw_mirror:     byte "mirror"
s_kw_array:      byte "array"
s_kw_subsurf:    byte "subsurf"
s_kw_twist:      byte "twist"
s_kw_taper:      byte "taper"
s_kw_wave:       byte "wave"
s_kw_stretch:    byte "stretch"
s_kw_move:       byte "move"
s_kw_rot:        byte "rot"
s_kw_scale:      byte "scale"
s_kw_on:         byte "on"
s_kw_align:      byte "align"
s_kw_cut:        byte "cut"
s_kw_union:      byte "union"
s_kw_intersect:  byte "intersect"
s_kw_bevel:      byte "bevel"
s_kw_shell:      byte "shell"
s_kw_mat:        byte "mat"
s_kw_intent:     byte "mesh_intent"
s_kw_solid:      byte "solid"
s_kw_surface:    byte "surface"
s_kw_general:    byte "general"

// Named studio colors
s_col_clay:       byte "clay"
s_col_terracotta: byte "terracotta"
s_col_steel:      byte "steel"
s_col_brass:      byte "brass"
s_col_copper:     byte "copper"
s_col_gold:       byte "gold"
s_col_slate:      byte "slate"
s_col_oak:        byte "oak"
s_col_red:        byte "red"
s_col_green:      byte "green"
s_col_blue:       byte "blue"
s_col_white:      byte "white"
s_col_black:      byte "black"
s_col_gray:       byte "gray"
s_col_aluminum:   byte "aluminum"

// Observe / Lint formatting fragments
s_obs_rev:       byte "rev=r"
s_obs_parts:     byte " parts="
s_obs_colon:     byte ": V="
s_obs_f:         byte " F="
s_obs_wt_ok:     byte " WT=ok"
s_obs_wt_bad:    byte " WT=bad"
s_obs_nm:        byte " NM="
s_obs_b:         byte " B="
s_obs_g:         byte " g="
s_obs_vol:       byte " vol="
s_obs_size:      byte " size=("
s_obs_contact:   byte "contact "
s_obs_arrow:     byte " <-> "
s_obs_touch:     byte ": touching gap="
s_obs_sep:       byte ": separated gap="
s_obs_over:      byte ": overlapping gap="
s_lint_ok:       byte "lint: OK (0 issues)\n"
s_lint_ok_end:
s_lint_bad:      byte "lint: FAIL "
s_err_parse:     byte "error: syntax error near line "
s_err_strict:    byte "error: mesh_intent strict topology check failed (non-watertight or non-manifold)\n"
s_err_strict_end:
s_err_undef:     byte "error: undefined identifier or mesh\n"
s_err_undef_end:
s_eval_ok:       byte "ok\n"
end

region text

// ---- Small Formatting Helpers ----

align 4
_bb_push_str:
    do
        frame save abi.lr, align 16
            invoke bb.push_bytes
        end
        ret
    end

align 4
_span_eq_lit:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        frame save abi.lr, align 16
            if a1 ~= a3 then
                r0 = 0
            else
                a1 = a2
                a2 = a3
                invoke mem.eq
            end
        end
        ret
    end

// ---- Session Lifecycle ----

// eval_session_init(arg0=*EvalSession, arg1=*Store, arg2=page_size) -> ret0=REGI_OK / error
align 4
eval_session_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let sess @ abi.s0, st @ abi.s1, pgsz @ abi.s2
            sess = a0
            st = a1
            pgsz = a2
            if pgsz == 0 then
                pgsz = 4096
            end

            a0 = sess
            a1 = EvalSession.SIZE
            invoke mem.zero

            mem64[sess + EvalSession.store_ptr] = st
            movi @t0, UNIT_M_F64
            mem64[sess + EvalSession.unit_scale] = t0

            // Guard-paged slab for EditMesh structs (96 B x 256)
            a0 = sess
            a0 += EvalSession.mesh_pool
            a1 = abi0.EditMesh.SIZE
            a2 = EVAL_MAX_MESH_SLOTS
            a3 = slab.FLAG_GUARD_PAGES | slab.FLAG_ZERO_ALLOC
            a4 = pgsz
            invoke slab.init_mmap
            if r0 ~= 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                // 2 pages (8192 B): EvalVar[64] (3072 B) + EvalLocal[16] (768 B) + alloc_ptr[256] (2048 B)
                a0 = 8192
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    mem64[sess + EvalSession.vars_ptr] = r0
                    t0 = r0
                    t0 += 3072
                    mem64[sess + EvalSession.locals_ptr] = t0
                    t0 += 1024
                    mem64[sess + EvalSession.alloc_ptr] = t0
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// eval_session_destroy(arg0=*EvalSession)
align 4
eval_session_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let t0 @ abi.t0, t1 @ abi.t1
        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let sess @ abi.s0, i0 @ abi.s1, mp @ abi.s2, ex @ abi.s3
            sess = a0

            // Free all tracked EditMesh vertex/tri/extra mmaps (deduping shared MeshExtra across clones)
            a0 = mem64[sess + EvalSession.alloc_ptr]
            if a0 ~= 0 then
                i0 = 0
                t1 = mem32[sess + EvalSession.alloc_count]
                while i0 <u t1 do
                    t0 = i0
                    t0 <<= 3
                    a0 = mem64[sess + EvalSession.alloc_ptr]
                    mp = mem64[a0 + t0]
                    if mp ~= 0 then
                        t0 = mem32[mp + abi0.EditMesh.flags]
                        t0 &= abi0.MESH_FLAG_HAS_EXTRA
                        if t0 ~= 0 then
                            ex = mem64[mp + abi0.EditMesh.name_off]
                            if ex ~= 0 then
                                // Clear duplicate name_off pointers in later entries to avoid double-munmap
                                t0 = i0
                                t0 += 1
                                t1 = mem32[sess + EvalSession.alloc_count]
                                while t0 <u t1 do
                                    a1 = t0
                                    a1 <<= 3
                                    a0 = mem64[sess + EvalSession.alloc_ptr]
                                    a0 = mem64[a0 + a1]
                                    if a0 ~= 0 then
                                        a1 = mem64[a0 + abi0.EditMesh.name_off]
                                        if a1 == ex then
                                            a1 = 0
                                            mem64[a0 + abi0.EditMesh.name_off] = a1
                                        end
                                    end
                                    t0 += 1
                                end
                                // Unmap textures, anim buffer, and finally skin_map_p (which holds MeshExtra)
                                a0 = mem64[ex + abi0.MeshExtra.tex_rgba]
                                a1 = mem64[ex + abi0.MeshExtra.tex_map_sz]
                                if a0 ~= 0 then
                                    if a1 ~= 0 then
                                        invoke linux.munmap
                                    end
                                end
                                // Extra texture slots 1..3 (24 B each at MeshExtra.tex_extra)
                                a0 = mem64[ex + abi0.MeshExtra.tex_extra]
                                a1 = mem64[ex + abi0.MeshExtra.tex_extra + 16]
                                if a0 ~= 0 then
                                    if a1 ~= 0 then
                                        invoke linux.munmap
                                    end
                                end
                                a0 = mem64[ex + abi0.MeshExtra.tex_extra + 24]
                                a1 = mem64[ex + abi0.MeshExtra.tex_extra + 40]
                                if a0 ~= 0 then
                                    if a1 ~= 0 then
                                        invoke linux.munmap
                                    end
                                end
                                a0 = mem64[ex + abi0.MeshExtra.tex_extra + 48]
                                a1 = mem64[ex + abi0.MeshExtra.tex_extra + 64]
                                if a0 ~= 0 then
                                    if a1 ~= 0 then
                                        invoke linux.munmap
                                    end
                                end
                                a0 = mem64[ex + abi0.MeshExtra.anim_buf]
                                a1 = mem64[ex + abi0.MeshExtra.anim_map_sz]
                                if a0 ~= 0 then
                                    if a1 ~= 0 then
                                        invoke linux.munmap
                                    end
                                end
                                a0 = mem64[ex + abi0.MeshExtra.skin_map_p]
                                a1 = mem64[ex + abi0.MeshExtra.skin_map_sz]
                                if a0 ~= 0 then
                                    if a1 ~= 0 then
                                        invoke linux.munmap
                                    end
                                end
                            end
                        end
                        a0 = mp
                        invoke em.mesh_free
                    end
                    i0 += 1
                    t1 = mem32[sess + EvalSession.alloc_count]
                end
            end

            a0 = mem64[sess + EvalSession.vars_ptr]
            if a0 ~= 0 then
                a1 = 8192
                invoke linux.munmap
            end
            a0 = sess
            a0 += EvalSession.mesh_pool
            invoke slab.destroy_mmap
        end
        ret
    end

// ---- Revision Mesh Collector ----

// eval_collect_meshes(arg0=*Revision, arg1=**EditMesh out_arr, arg2=max_cnt) -> ret0=count
align 4
eval_collect_meshes:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let root @ abi.s0, out_arr @ abi.s1, max_cnt @ abi.s2, i0 @ abi.s3, cnt @ abi.s4
            root = mem64[a0 + abi0.Revision.root_trie_ptr]
            out_arr = a1
            max_cnt = a2
            cnt = 0

            if root ~= 0 then
                i0 = 0
                while i0 <u 64 do
                    t1 = i0
                    t1 <<= 3
                    t1 += root
                    a1 = mem64[t1 + store.TrieNode.entries]
                    if a1 ~= 0 then
                        a2 = 0
                        while a2 <u 64 do
                            t0 = a2
                            t0 <<= 3
                            t0 += a1
                            t0 = mem64[t0 + store.TrieNode.entries]
                            if t0 ~= 0 then
                                if cnt <u max_cnt then
                                    t0 = mem64[t0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                                    if t0 ~= 0 then
                                        t1 = cnt
                                        t1 <<= 3
                                        mem64[out_arr + t1] = t0
                                        cnt += 1
                                    end
                                end
                            end
                            a2 += 1
                        end
                    end
                    i0 += 1
                end
            end
            r0 = cnt
        end
        ret
    end

// ---- ?observe() & ?lint() on Any Revision ----

// eval_observe_rev(arg0=*Revision, arg1=*ByteBuf out_bb, arg2=is_lint_u64) -> ret0=REGI_OK
align 4
eval_observe_rev:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(recs: u64[32], invs: u8[3072], nrecs: u64, issues: u64, i0: u64, i1: u64, p_idx: u64, q_idx: u64), align 16
            let rev @ abi.s0, outb @ abi.s1, is_lint @ abi.s2, rec @ abi.s3, leaf @ abi.s4
            rev = a0
            outb = a1
            is_lint = a2
            t0 = 0
            mem64[stack + frame.nrecs] = t0
            mem64[stack + frame.issues] = t0

            // Collect up to 32 active *RecordChunk pointers from rev
            t0 = mem64[rev + abi0.Revision.root_trie_ptr]
            if t0 ~= 0 then
                t0 = 0
                mem64[stack + frame.i0] = t0
                while t0 <u 64 do
                    t1 = t0
                    t1 <<= 3
                    a0 = mem64[rev + abi0.Revision.root_trie_ptr]
                    t1 += a0
                    leaf = mem64[t1 + store.TrieNode.entries]
                    if leaf ~= 0 then
                        t1 = 0
                        mem64[stack + frame.i1] = t1
                        while t1 <u 64 do
                            a0 = t1
                            a0 <<= 3
                            a0 += leaf
                            rec = mem64[a0 + store.TrieNode.entries]
                            if rec ~= 0 then
                                a1 = mem64[stack + frame.nrecs]
                                if a1 <u 32 then
                                    a2 = a1
                                    a2 <<= 3
                                    addr_stack @a0, frame.recs
                                    mem64[a0 + a2] = rec
                                    a1 += 1
                                    mem64[stack + frame.nrecs] = a1
                                end
                            end
                            t1 = mem64[stack + frame.i1]
                            t1 += 1
                            mem64[stack + frame.i1] = t1
                        end
                    end
                    t0 = mem64[stack + frame.i0]
                    t0 += 1
                    mem64[stack + frame.i0] = t0
                end
            end

            if is_lint == 0 then
                // Header: "rev=r<id> parts=<n>\n"
                a0 = outb
                addr @a1, s_obs_rev
                a2 = 5
                invoke _bb_push_str
                a0 = outb
                a1 = mem64[rev + abi0.Revision.revision_id]
                invoke iou.bb_push_u64_dec
                a0 = outb
                addr @a1, s_obs_parts
                a2 = 7
                invoke _bb_push_str
                a0 = outb
                a1 = mem64[stack + frame.nrecs]
                invoke iou.bb_push_u64_dec
                a0 = outb
                a1 = 10
                invoke bb.push_u8
            end

            // Per-record invariants summary (or lint check) — computed ONCE per part (O(N))
            t0 = 0
            mem64[stack + frame.p_idx] = t0
            t1 = mem64[stack + frame.nrecs]
            while t0 <u t1 do
                t1 = t0
                t1 <<= 3
                addr_stack @a0, frame.recs
                rec = mem64[a0 + t1]
                // leaf = &invs[p_idx * 96]  (96 == 64 + 32)
                t1 = t0
                t1 <<= 6
                a0 = t0
                a0 <<= 5
                t1 += a0
                addr_stack @leaf, frame.invs
                leaf += t1
                a0 = mem64[rec + store.RecordChunk.rec + abi0.Record.payload_ptr]
                a1 = leaf
                invoke em.mesh_compute_invariants

                if is_lint ~= 0 then
                    a0 = leaf
                    a1 = mem16[rec + store.RecordChunk.rec + abi0.Record.mesh_intent]
                    invoke em.mesh_check_intent
                    if r0 ~= 0 then
                        t0 = mem64[stack + frame.issues]
                        t0 += 1
                        mem64[stack + frame.issues] = t0
                        a0 = outb
                        addr @a1, s_lint_bad
                        a2 = 11
                        invoke _bb_push_str
                        a0 = outb
                        a1 = rec
                        a1 += store.RecordChunk.name
                        a2 = mem32[rec + store.RecordChunk.name_len]
                        invoke _bb_push_str
                        a0 = outb
                        a1 = 10
                        invoke bb.push_u8
                    end
                else
                    // "<Name>: V=.. F=.. WT=ok|bad NM=.. B=.. g=.. vol=..\n"
                    a0 = outb
                    a1 = rec
                    a1 += store.RecordChunk.name
                    a2 = mem32[rec + store.RecordChunk.name_len]
                    invoke _bb_push_str

                    a0 = outb
                    addr @a1, s_obs_colon
                    a2 = 4
                    invoke _bb_push_str
                    a1 = mem32[leaf + abi0.MeshInvariants.v_count]
                    a0 = outb
                    invoke iou.bb_push_u64_dec

                    a0 = outb
                    addr @a1, s_obs_f
                    a2 = 3
                    invoke _bb_push_str
                    a1 = mem32[leaf + abi0.MeshInvariants.f_count]
                    a0 = outb
                    invoke iou.bb_push_u64_dec

                    t1 = mem32[leaf + abi0.MeshInvariants.watertight]
                    a0 = outb
                    if t1 ~= 0 then
                        addr @a1, s_obs_wt_ok
                        a2 = 6
                    else
                        addr @a1, s_obs_wt_bad
                        a2 = 7
                    end
                    invoke _bb_push_str

                    a0 = outb
                    addr @a1, s_obs_nm
                    a2 = 4
                    invoke _bb_push_str
                    a1 = mem32[leaf + abi0.MeshInvariants.nm_edges]
                    a0 = outb
                    invoke iou.bb_push_u64_dec

                    a0 = outb
                    addr @a1, s_obs_b
                    a2 = 3
                    invoke _bb_push_str
                    a1 = mem32[leaf + abi0.MeshInvariants.b_edges]
                    a0 = outb
                    invoke iou.bb_push_u64_dec

                    a0 = outb
                    addr @a1, s_obs_vol
                    a2 = 5
                    invoke _bb_push_str
                    a1 = mem64[leaf + abi0.MeshInvariants.volume]
                    a0 = outb
                    invoke iou.bb_push_f64_short

                    a0 = outb
                    a1 = 10
                    invoke bb.push_u8
                end

                t0 = mem64[stack + frame.p_idx]
                t0 += 1
                mem64[stack + frame.p_idx] = t0
                t1 = mem64[stack + frame.nrecs]
            end

            // Pairwise Contacts check across active records (reuses precomputed invs[i], invs[j])
            t0 = 0
            mem64[stack + frame.p_idx] = t0
            t1 = mem64[stack + frame.nrecs]
            while t0 <u t1 do
                t1 = t0
                t1 <<= 3
                addr_stack @a0, frame.recs
                rec = mem64[a0 + t1]

                t0 = mem64[stack + frame.p_idx]
                t0 += 1
                mem64[stack + frame.q_idx] = t0
                t1 = mem64[stack + frame.nrecs]
                while t0 <u t1 do
                    t1 = t0
                    t1 <<= 3
                    addr_stack @a0, frame.recs
                    leaf = mem64[a0 + t1]

                    // a0 = &invs[p_idx * 96], a1 = &invs[q_idx * 96]
                    t0 = mem64[stack + frame.p_idx]
                    t1 = t0
                    t0 <<= 6
                    t1 <<= 5
                    t0 += t1
                    addr_stack @a0, frame.invs
                    a0 += t0

                    t0 = mem64[stack + frame.q_idx]
                    t1 = t0
                    t0 <<= 6
                    t1 <<= 5
                    t0 += t1
                    addr_stack @a1, frame.invs
                    a1 += t0

                    movi @a2, 0x3EB0C6F7A0B5ED8D    // 1e-6 m tolerance
                    invoke em.mesh_check_contact
                    if r0 ~= em.CONTACT_SEPARATED then
                        t0 = r0
                        t1 = r1
                        if is_lint ~= 0 then
                            if t0 == em.CONTACT_OVERLAPPING then
                                a0 = mem64[stack + frame.issues]
                                a0 += 1
                                mem64[stack + frame.issues] = a0
                            end
                        end
                        // Save gap in i0 (reused) and contact kind in i1
                        mem64[stack + frame.i0] = t1
                        mem64[stack + frame.i1] = t0

                        a0 = outb
                        addr @a1, s_obs_contact
                        a2 = 8
                        invoke _bb_push_str
                        a0 = outb
                        a1 = rec
                        a1 += store.RecordChunk.name
                        a2 = mem32[rec + store.RecordChunk.name_len]
                        invoke _bb_push_str
                        a0 = outb
                        addr @a1, s_obs_arrow
                        a2 = 5
                        invoke _bb_push_str
                        a0 = outb
                        a1 = leaf
                        a1 += store.RecordChunk.name
                        a2 = mem32[leaf + store.RecordChunk.name_len]
                        invoke _bb_push_str

                        t0 = mem64[stack + frame.i1]
                        a0 = outb
                        if t0 == em.CONTACT_TOUCHING then
                            addr @a1, s_obs_touch
                            a2 = 15
                        else
                            addr @a1, s_obs_over
                            a2 = 18
                        end
                        invoke _bb_push_str
                        a0 = outb
                        a1 = mem64[stack + frame.i0]
                        invoke iou.bb_push_f64_short
                        a0 = outb
                        a1 = 10
                        invoke bb.push_u8
                    end

                    t0 = mem64[stack + frame.q_idx]
                    t0 += 1
                    mem64[stack + frame.q_idx] = t0
                    t1 = mem64[stack + frame.nrecs]
                end

                t0 = mem64[stack + frame.p_idx]
                t0 += 1
                mem64[stack + frame.p_idx] = t0
                t1 = mem64[stack + frame.nrecs]
            end

            if is_lint ~= 0 then
                t0 = mem64[stack + frame.issues]
                if t0 == 0 then
                    a0 = outb
                    addr @a1, s_lint_ok
                    addr @a2, s_lint_ok_end
                    a2 -= a1
                    invoke _bb_push_str
                end
            end

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Lexer Helpers ----

// _cur_skip_ws(arg0=*EvalCur) — skips spaces, tabs, CR, LF, '#' and '//' comments
align 4
_cur_skip_ws:
    do
        let cur @ abi.arg0, src @ abi.arg1, len @ abi.arg2
        let t0 @ abi.t0, t1 @ abi.t1
        src = mem64[cur + EvalCur.src]
        len = mem64[cur + EvalCur.len]
        t0 = mem64[cur + EvalCur.pos]
        while t0 <u len do
            t1 = mem8[src + t0]
            if t1 == ' ' then
                t0 += 1
            elseif t1 == 9 then
                t0 += 1
            elseif t1 == 13 then
                t0 += 1
            elseif t1 == 10 then
                t0 += 1
                t1 = mem32[cur + EvalCur.line]
                t1 += 1
                mem32[cur + EvalCur.line] = t1:32
            elseif t1 == '#' then
                while t0 <u len do
                    t1 = mem8[src + t0]
                    t0 += 1
                    if t1 == 10 then
                        t1 = mem32[cur + EvalCur.line]
                        t1 += 1
                        mem32[cur + EvalCur.line] = t1:32
                        break
                    end
                end
            elseif t1 == '/' then
                t1 = t0
                t1 += 1
                if t1 <u len then
                    t1 = mem8[src + t1]
                    if t1 == '/' then
                        t0 += 2
                        while t0 <u len do
                            t1 = mem8[src + t0]
                            t0 += 1
                            if t1 == 10 then
                                t1 = mem32[cur + EvalCur.line]
                                t1 += 1
                                mem32[cur + EvalCur.line] = t1:32
                                break
                            end
                        end
                    else
                        break
                    end
                else
                    break
                end
            else
                break
            end
        end
        mem64[cur + EvalCur.pos] = t0
        ret
    end

// _cur_scan_ident(arg0=*EvalCur) -> (ret0=ptr, ret1=len)
// Scans [A-Za-z_][A-Za-z0-9_]* starting at cur.pos. Zero cross-arch aliasing with r0/r1!
align 4
_cur_scan_ident:
    do
        let cur @ abi.arg0, src @ abi.arg3, len @ abi.arg4, curp @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        curp = cur
        src = mem64[curp + EvalCur.src]
        len = mem64[curp + EvalCur.len]
        t0 = mem64[curp + EvalCur.pos]
        r1 = 0
        if t0 <u len then
            t1 = mem8[src + t0]
            if t1 == '_' then
                r1 = 1
            elseif t1 >=u 'A' then
                if t1 <=u 'Z' then
                    r1 = 1
                elseif t1 >=u 'a' then
                    if t1 <=u 'z' then
                        r1 = 1
                    end
                end
            end
        end
        if r1 == 0 then
            r0 = 0
        else
            r0 = src
            r0 += t0
            t0 += 1
            while t0 <u len do
                t1 = mem8[src + t0]
                if t1 == '_' then
                    t0 += 1
                elseif t1 == '.' then
                    // Allow '.' inside identifier only when followed by [A-Za-z0-9_]
                    r1 = t0
                    r1 += 1
                    if r1 <u len then
                        t1 = mem8[src + r1]
                        if t1 == '_' then
                            t0 += 1
                        elseif t1 >=u '0' then
                            if t1 <=u '9' then
                                t0 += 1
                            elseif t1 >=u 'A' then
                                if t1 <=u 'Z' then
                                    t0 += 1
                                elseif t1 >=u 'a' then
                                    if t1 <=u 'z' then
                                        t0 += 1
                                    else
                                        break
                                    end
                                else
                                    break
                                end
                            else
                                break
                            end
                        else
                            break
                        end
                    else
                        break
                    end
                elseif t1 >=u '0' then
                    if t1 <=u '9' then
                        t0 += 1
                    elseif t1 >=u 'A' then
                        if t1 <=u 'Z' then
                            t0 += 1
                        elseif t1 >=u 'a' then
                            if t1 <=u 'z' then
                                t0 += 1
                            else
                                break
                            end
                        else
                            break
                        end
                    else
                        break
                    end
                else
                    break
                end
            end
            r1 = src
            r1 += t0
            r1 -= r0
            mem64[curp + EvalCur.pos] = t0
        end
        ret
    end

// ---- Numeric / Variable Expression Evaluator ----

// _eval_atom(arg0=*EvalSession, arg1=*EvalCur) -> (ret0=f64_bits, ret1=REGI_OK / error)
// Parses number with optional unit suffix (mm/cm/m/in/deg), negative sign, parenthesized expr, or `let` var.
align 4
_eval_atom:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(neg: u64, intp: u64, frac: u64, fdiv: u64, val: u64, idp: u64, idl: u64, exp_neg: u64, exp_val: u64, pscale: u64, pbase: u64), align 16
            let sess @ abi.s0, cur @ abi.s1, src @ abi.s2, pos @ abi.s3, len @ abi.s4
            sess = a0
            cur = a1

            a0 = cur
            invoke _cur_skip_ws

            src = mem64[cur + EvalCur.src]
            pos = mem64[cur + EvalCur.pos]
            len = mem64[cur + EvalCur.len]

            if pos >=u len then
                r0 = 0
                r1 = abi0.REGI_ERR_PARSE
            else
                t0 = 0
                mem64[stack + frame.neg] = t0
                t1 = mem8[src + pos]
                if t1 == '-' then
                    t0 = 1
                    mem64[stack + frame.neg] = t0
                    pos += 1
                    mem64[cur + EvalCur.pos] = pos
                elseif t1 == '+' then
                    pos += 1
                    mem64[cur + EvalCur.pos] = pos
                end

                a0 = cur
                invoke _cur_skip_ws
                pos = mem64[cur + EvalCur.pos]
                if pos >=u len then
                    r0 = 0
                    r1 = abi0.REGI_ERR_PARSE
                else
                    t1 = mem8[src + pos]
                    if t1 >=u '0' then
                        if t1 <=u '9' then
                            // Scan integer part
                            t0 = 0
                            while pos <u len do
                                t1 = mem8[src + pos]
                                if t1 <u '0' then
                                    break
                                elseif t1 >u '9' then
                                    break
                                end
                                a0 = t0
                                t0 <<= 3
                                a0 <<= 1
                                t0 += a0
                                t1 -= '0'
                                t0 += t1
                                pos += 1
                            end
                            a0 = t0
                            invoke fm.i64_to_f64
                            mem64[stack + frame.val] = r0

                            // Optional fractional part '.digits'
                            if pos <u len then
                                t1 = mem8[src + pos]
                                if t1 == '.' then
                                    pos += 1
                                    t0 = 0
                                    movi @a0, fm.F64_ONE
                                    mem64[stack + frame.fdiv] = a0
                                    while pos <u len do
                                        t1 = mem8[src + pos]
                                        if t1 <u '0' then
                                            break
                                        elseif t1 >u '9' then
                                            break
                                        end
                                        a0 = t0
                                        t0 <<= 3
                                        a0 <<= 1
                                        t0 += a0
                                        t1 -= '0'
                                        t0 += t1
                                        mem64[stack + frame.frac] = t0
                                        a0 = mem64[stack + frame.fdiv]
                                        movi @a1, F64_TEN
                                        invoke fm.f64_mul
                                        mem64[stack + frame.fdiv] = r0
                                        t0 = mem64[stack + frame.frac]
                                        pos += 1
                                    end
                                    a0 = t0
                                    invoke fm.i64_to_f64
                                    a0 = r0
                                    a1 = mem64[stack + frame.fdiv]
                                    invoke fm.f64_div
                                    a1 = r0
                                    a0 = mem64[stack + frame.val]
                                    invoke fm.f64_add
                                    mem64[stack + frame.val] = r0
                                end
                            end

                            // Optional scientific notation exponent [eE][+-]?[0-9]+ BEFORE unit suffix!
                            if pos <u len then
                                t1 = mem8[src + pos]
                                a0 = 0
                                if t1 == 'e' then
                                    a0 = 1
                                elseif t1 == 'E' then
                                    a0 = 1
                                end
                                if a0 ~= 0 then
                                    a0 = pos
                                    a0 += 1
                                    t0 = 0
                                    mem64[stack + frame.exp_neg] = t0
                                    if a0 <u len then
                                        t1 = mem8[src + a0]
                                        if t1 == '-' then
                                            t0 = 1
                                            mem64[stack + frame.exp_neg] = t0
                                            a0 += 1
                                        elseif t1 == '+' then
                                            a0 += 1
                                        end
                                    end
                                    if a0 <u len then
                                        t1 = mem8[src + a0]
                                        if t1 >=u '0' then
                                            if t1 <=u '9' then
                                                pos = a0
                                                t0 = 0
                                                while pos <u len do
                                                    t1 = mem8[src + pos]
                                                    if t1 <u '0' then
                                                        break
                                                    elseif t1 >u '9' then
                                                        break
                                                    end
                                                    if t0 <u 308 then
                                                        a0 = t0
                                                        t0 <<= 3
                                                        a0 <<= 1
                                                        t0 += a0
                                                        t1 -= '0'
                                                        t0 += t1
                                                        if t0 >u 308 then
                                                            t0 = 308
                                                        end
                                                    end
                                                    pos += 1
                                                end
                                                mem64[stack + frame.exp_val] = t0
                                                movi @t0, fm.F64_ONE
                                                mem64[stack + frame.pscale] = t0
                                                movi @t0, F64_TEN
                                                mem64[stack + frame.pbase] = t0
                                                t0 = mem64[stack + frame.exp_val]
                                                while t0 >u 0 do
                                                    t1 = t0
                                                    t1 &= 1
                                                    if t1 ~= 0 then
                                                        a0 = mem64[stack + frame.pscale]
                                                        a1 = mem64[stack + frame.pbase]
                                                        invoke fm.f64_mul
                                                        mem64[stack + frame.pscale] = r0
                                                    end
                                                    a0 = mem64[stack + frame.pbase]
                                                    a1 = a0
                                                    invoke fm.f64_mul
                                                    mem64[stack + frame.pbase] = r0
                                                    t0 = mem64[stack + frame.exp_val]
                                                    t0 >>= 1
                                                    mem64[stack + frame.exp_val] = t0
                                                end
                                                a0 = mem64[stack + frame.val]
                                                a1 = mem64[stack + frame.pscale]
                                                t0 = mem64[stack + frame.exp_neg]
                                                if t0 ~= 0 then
                                                    invoke fm.f64_div
                                                else
                                                    invoke fm.f64_mul
                                                end
                                                mem64[stack + frame.val] = r0
                                            end
                                        end
                                    end
                                end
                            end
                            mem64[cur + EvalCur.pos] = pos

                            // Check optional immediate unit suffix (mm|cm|m|in|deg)
                            a0 = cur
                            invoke _cur_scan_ident
                            if r1 >u 0 then
                                mem64[stack + frame.idp] = r0
                                mem64[stack + frame.idl] = r1
                                a0 = r0
                                a1 = r1
                                addr @a2, s_kw_mm
                                a3 = 2
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = mem64[stack + frame.val]
                                    movi @a1, UNIT_MM_F64
                                    invoke fm.f64_mul
                                    mem64[stack + frame.val] = r0
                                else
                                    a0 = mem64[stack + frame.idp]
                                    a1 = mem64[stack + frame.idl]
                                    addr @a2, s_kw_cm
                                    a3 = 2
                                    invoke _span_eq_lit
                                    if r0 ~= 0 then
                                        a0 = mem64[stack + frame.val]
                                        movi @a1, UNIT_CM_F64
                                        invoke fm.f64_mul
                                        mem64[stack + frame.val] = r0
                                    else
                                        a0 = mem64[stack + frame.idp]
                                        a1 = mem64[stack + frame.idl]
                                        addr @a2, s_kw_in
                                        a3 = 2
                                        invoke _span_eq_lit
                                        if r0 ~= 0 then
                                            a0 = mem64[stack + frame.val]
                                            movi @a1, UNIT_IN_F64
                                            invoke fm.f64_mul
                                            mem64[stack + frame.val] = r0
                                        end
                                        // 'm' and 'deg' have scale 1.0 (no-op)
                                    end
                                end
                            else
                                // No explicit suffix -> apply active session unit_scale!
                                a0 = mem64[stack + frame.val]
                                a1 = mem64[sess + EvalSession.unit_scale]
                                invoke fm.f64_mul
                                mem64[stack + frame.val] = r0
                            end

                            a0 = mem64[stack + frame.val]
                            t0 = mem64[stack + frame.neg]
                            if t0 ~= 0 then
                                invoke fm.f64_neg
                                a0 = r0
                            end
                            r0 = a0
                            r1 = abi0.REGI_OK
                        else
                            // Identifier lookup in sess.vars_ptr
                            a0 = cur
                            invoke _cur_scan_ident
                            if r1 == 0 then
                                r0 = 0
                                r1 = abi0.REGI_ERR_PARSE
                            else
                                mem64[stack + frame.idp] = r0
                                mem64[stack + frame.idl] = r1
                                pos = 0
                                len = mem32[sess + EvalSession.var_count]
                                t0 = 0
                                while pos <u len do
                                    // var offset = pos * 48 (32 + 16)
                                    a0 = pos
                                    a0 <<= 5
                                    a1 = pos
                                    a1 <<= 4
                                    a0 += a1
                                    a1 = mem64[sess + EvalSession.vars_ptr]
                                    a0 += a1
                                    a1 = mem32[a0 + EvalVar.name_len]
                                    a2 = mem64[stack + frame.idl]
                                    if a1 == a2 then
                                        a1 = mem64[stack + frame.idp]
                                        invoke mem.eq
                                        if r0 ~= 0 then
                                            a0 = pos
                                            a0 <<= 5
                                            a1 = pos
                                            a1 <<= 4
                                            a0 += a1
                                            a1 = mem64[sess + EvalSession.vars_ptr]
                                            a0 += a1
                                            a0 = mem64[a0 + EvalVar.val_f64]
                                            mem64[stack + frame.val] = a0
                                            t0 = 1
                                            break
                                        end
                                    end
                                    pos += 1
                                end
                                if t0 == 0 then
                                    r0 = 0
                                    r1 = abi0.REGI_ERR_INVAL
                                else
                                    a0 = mem64[stack + frame.val]
                                    t0 = mem64[stack + frame.neg]
                                    if t0 ~= 0 then
                                        invoke fm.f64_neg
                                        a0 = r0
                                    end
                                    r0 = a0
                                    r1 = abi0.REGI_OK
                                end
                            end
                        end
                    else
                        r0 = 0
                        r1 = abi0.REGI_ERR_PARSE
                    end
                end
            end
        end
        ret
    end

// _eval_expr(arg0=*EvalSession, arg1=*EvalCur) -> (ret0=f64_bits, ret1=REGI_OK / error)
// Evaluates arithmetic expression supporting +, -, *, /, unary -/+, and (...) grouping up to depth 16 (zero recursion!).
align 4
_eval_expr:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(val_stk: u64[32], op_stk: u8[32], err_s: i64, cur_op: u64, saved_pos: u64), align 16
            let sess @ abi.s0, cur @ abi.s1, vtop @ abi.s2, otop @ abi.s3, pdepth @ abi.s4
            sess = a0
            cur = a1
            vtop = 0
            otop = 0
            pdepth = 0
            t0 = 0
            mem64[stack + frame.err_s] = t0

            repeat
                // Phase 1: consume leading '(' or '-(' / '+(' up to depth 16, then scan one atom
                repeat
                    a0 = cur
                    invoke _cur_skip_ws
                    t0 = mem64[cur + EvalCur.pos]
                    t1 = mem64[cur + EvalCur.len]
                    if t0 >=u t1 then
                        t0 = abi0.REGI_ERR_PARSE
                        mem64[stack + frame.err_s] = t0
                        break
                    end
                    a0 = mem64[cur + EvalCur.src]
                    t1 = mem8[a0 + t0]
                    if t1 == '(' then
                        if pdepth >=u 16 then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.err_s] = t0
                            break
                        elseif otop >=u 32 then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.err_s] = t0
                            break
                        end
                        t0 += 1
                        mem64[cur + EvalCur.pos] = t0
                        addr_stack @a0, frame.op_stk
                        a1 = '('
                        mem8[a0 + otop] = a1
                        otop += 1
                        pdepth += 1
                    elseif t1 == '-' then
                        mem64[stack + frame.saved_pos] = t0
                        t0 += 1
                        mem64[cur + EvalCur.pos] = t0
                        a0 = cur
                        invoke _cur_skip_ws
                        t0 = mem64[cur + EvalCur.pos]
                        t1 = mem64[cur + EvalCur.len]
                        a1 = 0
                        if t0 <u t1 then
                            a0 = mem64[cur + EvalCur.src]
                            a1 = mem8[a0 + t0]
                        end
                        if a1 == '(' then
                            if pdepth >=u 16 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.err_s] = t0
                                break
                            elseif otop >=u 32 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.err_s] = t0
                                break
                            end
                            t0 += 1
                            mem64[cur + EvalCur.pos] = t0
                            addr_stack @a0, frame.op_stk
                            a1 = 'n'
                            mem8[a0 + otop] = a1
                            otop += 1
                            pdepth += 1
                        else
                            t0 = mem64[stack + frame.saved_pos]
                            mem64[cur + EvalCur.pos] = t0
                            break
                        end
                    elseif t1 == '+' then
                        mem64[stack + frame.saved_pos] = t0
                        t0 += 1
                        mem64[cur + EvalCur.pos] = t0
                        a0 = cur
                        invoke _cur_skip_ws
                        t0 = mem64[cur + EvalCur.pos]
                        t1 = mem64[cur + EvalCur.len]
                        a1 = 0
                        if t0 <u t1 then
                            a0 = mem64[cur + EvalCur.src]
                            a1 = mem8[a0 + t0]
                        end
                        if a1 == '(' then
                            if pdepth >=u 16 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.err_s] = t0
                                break
                            elseif otop >=u 32 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.err_s] = t0
                                break
                            end
                            t0 += 1
                            mem64[cur + EvalCur.pos] = t0
                            addr_stack @a0, frame.op_stk
                            a1 = '('
                            mem8[a0 + otop] = a1
                            otop += 1
                            pdepth += 1
                        else
                            t0 = mem64[stack + frame.saved_pos]
                            mem64[cur + EvalCur.pos] = t0
                            break
                        end
                    else
                        break
                    end
                until cur == 0

                t0 = mem64[stack + frame.err_s]
                if t0 ~= 0 then
                    break
                end

                a0 = sess
                a1 = cur
                invoke _eval_atom
                if r1 ~= 0 then
                    mem64[stack + frame.err_s] = r1
                    break
                end
                if vtop >=u 32 then
                    t0 = abi0.REGI_ERR_PARSE
                    mem64[stack + frame.err_s] = t0
                    break
                end
                addr_stack @a1, frame.val_stk
                t0 = vtop
                t0 <<= 3
                mem64[a1 + t0] = r0
                vtop += 1

                // Phase 2: consume closing ')' for open parens, then check for binary op + - * /
                t0 = 0
                mem64[stack + frame.cur_op] = t0
                repeat
                    a0 = cur
                    invoke _cur_skip_ws
                    t0 = mem64[cur + EvalCur.pos]
                    t1 = mem64[cur + EvalCur.len]
                    if t0 >=u t1 then
                        break
                    end
                    a0 = mem64[cur + EvalCur.src]
                    t1 = mem8[a0 + t0]
                    if t1 == ')' then
                        if pdepth == 0 then
                            // Belongs to outer call like box((1+2), 3, 4) — stop without consuming!
                            break
                        end
                        t0 += 1
                        mem64[cur + EvalCur.pos] = t0
                        pdepth -= 1
                        while otop >u 0 do
                            addr_stack @a0, frame.op_stk
                            t0 = otop
                            t0 -= 1
                            t1 = mem8[a0 + t0]
                            otop -= 1
                            if t1 == '(' then
                                break
                            elseif t1 == 'n' then
                                if vtop <u 1 then
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.err_s] = t0
                                    break
                                end
                                addr_stack @a1, frame.val_stk
                                t0 = vtop
                                t0 -= 1
                                t0 <<= 3
                                a0 = mem64[a1 + t0]
                                invoke fm.f64_neg
                                addr_stack @a1, frame.val_stk
                                t0 = vtop
                                t0 -= 1
                                t0 <<= 3
                                mem64[a1 + t0] = r0
                                break
                            else
                                if vtop <u 2 then
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.err_s] = t0
                                    break
                                end
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 2
                                t0 <<= 3
                                a2 += t0
                                a0 = mem64[a2]
                                a1 = mem64[a2 + 8]
                                if t1 == '+' then
                                    invoke fm.f64_add
                                elseif t1 == '-' then
                                    invoke fm.f64_sub
                                elseif t1 == '*' then
                                    invoke fm.f64_mul
                                else
                                    invoke fm.f64_div
                                end
                                vtop -= 1
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 1
                                t0 <<= 3
                                mem64[a2 + t0] = r0
                            end
                        end
                        t0 = mem64[stack + frame.err_s]
                        if t0 ~= 0 then
                            break
                        end
                    elseif t1 == '+' then
                        t0 += 1
                        mem64[cur + EvalCur.pos] = t0
                        mem64[stack + frame.cur_op] = t1
                        while otop >u 0 do
                            addr_stack @a0, frame.op_stk
                            t0 = otop
                            t0 -= 1
                            t1 = mem8[a0 + t0]
                            if t1 == '(' then
                                break
                            elseif t1 == 'n' then
                                break
                            end
                            otop -= 1
                            if vtop <u 2 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.err_s] = t0
                                break
                            end
                            addr_stack @a2, frame.val_stk
                            t0 = vtop
                            t0 -= 2
                            t0 <<= 3
                            a2 += t0
                            a0 = mem64[a2]
                            a1 = mem64[a2 + 8]
                            if t1 == '+' then
                                invoke fm.f64_add
                            elseif t1 == '-' then
                                invoke fm.f64_sub
                            elseif t1 == '*' then
                                invoke fm.f64_mul
                            else
                                invoke fm.f64_div
                            end
                            vtop -= 1
                            addr_stack @a2, frame.val_stk
                            t0 = vtop
                            t0 -= 1
                            t0 <<= 3
                            mem64[a2 + t0] = r0
                        end
                        t0 = mem64[stack + frame.err_s]
                        if t0 ~= 0 then
                            break
                        end
                        if otop >=u 32 then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.err_s] = t0
                            break
                        end
                        addr_stack @a0, frame.op_stk
                        t1 = mem64[stack + frame.cur_op]
                        mem8[a0 + otop] = t1
                        otop += 1
                        break
                    elseif t1 == '-' then
                        t0 += 1
                        mem64[cur + EvalCur.pos] = t0
                        mem64[stack + frame.cur_op] = t1
                        while otop >u 0 do
                            addr_stack @a0, frame.op_stk
                            t0 = otop
                            t0 -= 1
                            t1 = mem8[a0 + t0]
                            if t1 == '(' then
                                break
                            elseif t1 == 'n' then
                                break
                            end
                            otop -= 1
                            if vtop <u 2 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.err_s] = t0
                                break
                            end
                            addr_stack @a2, frame.val_stk
                            t0 = vtop
                            t0 -= 2
                            t0 <<= 3
                            a2 += t0
                            a0 = mem64[a2]
                            a1 = mem64[a2 + 8]
                            if t1 == '+' then
                                invoke fm.f64_add
                            elseif t1 == '-' then
                                invoke fm.f64_sub
                            elseif t1 == '*' then
                                invoke fm.f64_mul
                            else
                                invoke fm.f64_div
                            end
                            vtop -= 1
                            addr_stack @a2, frame.val_stk
                            t0 = vtop
                            t0 -= 1
                            t0 <<= 3
                            mem64[a2 + t0] = r0
                        end
                        t0 = mem64[stack + frame.err_s]
                        if t0 ~= 0 then
                            break
                        end
                        if otop >=u 32 then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.err_s] = t0
                            break
                        end
                        addr_stack @a0, frame.op_stk
                        t1 = mem64[stack + frame.cur_op]
                        mem8[a0 + otop] = t1
                        otop += 1
                        break
                    elseif t1 == '*' then
                        t0 += 1
                        mem64[cur + EvalCur.pos] = t0
                        mem64[stack + frame.cur_op] = t1
                        while otop >u 0 do
                            addr_stack @a0, frame.op_stk
                            t0 = otop
                            t0 -= 1
                            t1 = mem8[a0 + t0]
                            if t1 == '*' then
                                otop -= 1
                                if vtop <u 2 then
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.err_s] = t0
                                    break
                                end
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 2
                                t0 <<= 3
                                a2 += t0
                                a0 = mem64[a2]
                                a1 = mem64[a2 + 8]
                                invoke fm.f64_mul
                                vtop -= 1
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 1
                                t0 <<= 3
                                mem64[a2 + t0] = r0
                            elseif t1 == '/' then
                                otop -= 1
                                if vtop <u 2 then
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.err_s] = t0
                                    break
                                end
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 2
                                t0 <<= 3
                                a2 += t0
                                a0 = mem64[a2]
                                a1 = mem64[a2 + 8]
                                invoke fm.f64_div
                                vtop -= 1
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 1
                                t0 <<= 3
                                mem64[a2 + t0] = r0
                            else
                                break
                            end
                        end
                        t0 = mem64[stack + frame.err_s]
                        if t0 ~= 0 then
                            break
                        end
                        if otop >=u 32 then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.err_s] = t0
                            break
                        end
                        addr_stack @a0, frame.op_stk
                        t1 = mem64[stack + frame.cur_op]
                        mem8[a0 + otop] = t1
                        otop += 1
                        break
                    elseif t1 == '/' then
                        t0 += 1
                        mem64[cur + EvalCur.pos] = t0
                        mem64[stack + frame.cur_op] = t1
                        while otop >u 0 do
                            addr_stack @a0, frame.op_stk
                            t0 = otop
                            t0 -= 1
                            t1 = mem8[a0 + t0]
                            if t1 == '*' then
                                otop -= 1
                                if vtop <u 2 then
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.err_s] = t0
                                    break
                                end
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 2
                                t0 <<= 3
                                a2 += t0
                                a0 = mem64[a2]
                                a1 = mem64[a2 + 8]
                                invoke fm.f64_mul
                                vtop -= 1
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 1
                                t0 <<= 3
                                mem64[a2 + t0] = r0
                            elseif t1 == '/' then
                                otop -= 1
                                if vtop <u 2 then
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.err_s] = t0
                                    break
                                end
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 2
                                t0 <<= 3
                                a2 += t0
                                a0 = mem64[a2]
                                a1 = mem64[a2 + 8]
                                invoke fm.f64_div
                                vtop -= 1
                                addr_stack @a2, frame.val_stk
                                t0 = vtop
                                t0 -= 1
                                t0 <<= 3
                                mem64[a2 + t0] = r0
                            else
                                break
                            end
                        end
                        t0 = mem64[stack + frame.err_s]
                        if t0 ~= 0 then
                            break
                        end
                        if otop >=u 32 then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.err_s] = t0
                            break
                        end
                        addr_stack @a0, frame.op_stk
                        t1 = mem64[stack + frame.cur_op]
                        mem8[a0 + otop] = t1
                        otop += 1
                        break
                    else
                        break
                    end
                until cur == 0

                t0 = mem64[stack + frame.err_s]
                if t0 ~= 0 then
                    break
                end
                t0 = mem64[stack + frame.cur_op]
                if t0 == 0 then
                    break
                end
            until cur == 0

            // Drain remaining operators & verify balanced parens
            t0 = mem64[stack + frame.err_s]
            if t0 == 0 then
                if pdepth ~= 0 then
                    t0 = abi0.REGI_ERR_PARSE
                    mem64[stack + frame.err_s] = t0
                else
                    while otop >u 0 do
                        otop -= 1
                        addr_stack @a0, frame.op_stk
                        t1 = mem8[a0 + otop]
                        if t1 == '(' then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.err_s] = t0
                            break
                        elseif t1 == 'n' then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.err_s] = t0
                            break
                        elseif vtop <u 2 then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.err_s] = t0
                            break
                        end
                        addr_stack @a2, frame.val_stk
                        t0 = vtop
                        t0 -= 2
                        t0 <<= 3
                        a2 += t0
                        a0 = mem64[a2]
                        a1 = mem64[a2 + 8]
                        if t1 == '+' then
                            invoke fm.f64_add
                        elseif t1 == '-' then
                            invoke fm.f64_sub
                        elseif t1 == '*' then
                            invoke fm.f64_mul
                        else
                            invoke fm.f64_div
                        end
                        vtop -= 1
                        addr_stack @a2, frame.val_stk
                        t0 = vtop
                        t0 -= 1
                        t0 <<= 3
                        mem64[a2 + t0] = r0
                    end
                end
            end

            t0 = mem64[stack + frame.err_s]
            if t0 == 0 then
                if vtop == 1 then
                    addr_stack @a0, frame.val_stk
                    r0 = mem64[a0]
                    r1 = 0
                else
                    r0 = 0
                    r1 = abi0.REGI_ERR_PARSE
                end
            else
                r0 = 0
                r1 = t0
            end
        end
        ret
    end

// ---- Mesh Lookup Helper (checks transaction locals _tmp first, then open StoreTx working trie) ----

// _eval_find_mesh(arg0=*EvalSession, arg1=*StoreTx, arg2=name_ptr, arg3=name_len) -> ret0=*EditMesh or 0
align 4
_eval_find_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tmp_rev: u8[128]), align 16
            let sess @ abi.s0, tx @ abi.s1, nptr @ abi.s2, nlen @ abi.s3, found @ abi.s4
            sess = a0
            tx = a1
            nptr = a2
            nlen = a3
            found = 0

            // 1. Check transaction-local meshes (_tmp, etc.)
            t0 = 0
            t1 = mem32[sess + EvalSession.local_count]
            while t0 <u t1 do
                a0 = t0
                a0 <<= 5
                a1 = t0
                a1 <<= 4
                a0 += a1
                a1 = mem64[sess + EvalSession.locals_ptr]
                a0 += a1
                a1 = mem32[a0 + EvalLocal.name_len]
                if a1 == nlen then
                    a1 = nptr
                    a2 = nlen
                    invoke mem.eq
                    if r0 ~= 0 then
                        a0 = t0
                        a0 <<= 5
                        a1 = t0
                        a1 <<= 4
                        a0 += a1
                        a1 = mem64[sess + EvalSession.locals_ptr]
                        a0 += a1
                        found = mem64[a0 + EvalLocal.mesh_ptr]
                        break
                    end
                end
                t0 += 1
                t1 = mem32[sess + EvalSession.local_count]
            end

            // 2. Check open StoreTx working trie
            if found == 0 then
                addr_stack @a0, frame.tmp_rev
                t0 = mem64[tx + store.StoreTx.work_root_trie]
                mem64[a0 + abi0.Revision.root_trie_ptr] = t0
                a1 = nptr
                a2 = nlen
                invoke store.store_find_by_name
                if r0 ~= 0 then
                    found = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                end
            end

            r0 = found
        end
        ret
    end

// ---- Helper: Build Analytic DistanceField + W^X Verify + Smooth Watertight Surface Nets to_mesh ----
// _eval_make_sdf_prim(arg0=*EditMesh, arg1=kind 0=torus|1=ellipsoid|2=helix|3=sdf_blend, arg2=v0, arg3=v1, arg4=v2) -> ret0=REGI_OK|err
align 4
_eval_make_sdf_prim:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(df: u8[96], ops: u8[192], v0: u64, v1: u64, v2: u64, ext: u64, pitch: u64), align 16
            let mp @ abi.s0, kind @ abi.s1, dfp @ abi.s2, opp @ abi.s3
            mp = a0
            kind = a1
            mem64[stack + frame.v0] = a2
            mem64[stack + frame.v1] = a3
            mem64[stack + frame.v2] = a4
            addr_stack @dfp, frame.df
            addr_stack @opp, frame.ops

            a0 = dfp
            a1 = 96
            invoke mem.zero
            a0 = opp
            a1 = 192
            invoke mem.zero
            mem64[dfp + tv.DistanceField.op_tape_ptr] = opp

            if kind == 0 then
                // torus(R=v0, r=v1)
                t0 = tv.FOP_PRIM_TORUS
                mem16[opp + tv.FieldOp.opcode] = t0
                a0 = mem64[stack + frame.v0]
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 0] = r0:32
                a0 = mem64[stack + frame.v1]
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 4] = r0:32
                t0 = 1
                mem32[dfp + tv.DistanceField.op_count] = t0:32
                a0 = mem64[stack + frame.v0]
                a1 = mem64[stack + frame.v1]
                invoke fm.f64_add
                mem64[stack + frame.ext] = r0
            elseif kind == 1 then
                // ellipsoid(rx=v0, ry=v1, rz=v2)
                t0 = tv.FOP_PRIM_ELLIPSOID
                mem16[opp + tv.FieldOp.opcode] = t0
                a0 = mem64[stack + frame.v0]
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 0] = r0:32
                a0 = mem64[stack + frame.v1]
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 4] = r0:32
                a0 = mem64[stack + frame.v2]
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 8] = r0:32
                t0 = 1
                mem32[dfp + tv.DistanceField.op_count] = t0:32
                a0 = mem64[stack + frame.v0]
                a1 = mem64[stack + frame.v1]
                invoke fm.f64_max
                a0 = r0
                a1 = mem64[stack + frame.v2]
                invoke fm.f64_max
                mem64[stack + frame.ext] = r0
            elseif kind == 2 then
                // helix(R=v0, pitch=v1, turns=v2, tube=0.22*R)
                t0 = tv.FOP_PRIM_HELIX
                mem16[opp + tv.FieldOp.opcode] = t0
                a0 = mem64[stack + frame.v0]
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 0] = r0:32
                a0 = mem64[stack + frame.v1]
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 4] = r0:32
                a0 = mem64[stack + frame.v2]
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 8] = r0:32
                a0 = mem64[stack + frame.v0]
                movi @a1, 0x3FCC28F5C28F5C29    // 0.22
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 12] = r0:32
                t0 = 1
                mem32[dfp + tv.DistanceField.op_count] = t0:32
                a0 = mem64[stack + frame.v1]
                a1 = mem64[stack + frame.v2]
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.v0]
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.v0]
                invoke fm.f64_max
                mem64[stack + frame.ext] = r0
            elseif kind == 3 then
                // sdf_blend(R=v0, r=v1, k=v2): Torus(R, r) smooth-unioned with Sphere(0.75*R)
                t0 = tv.FOP_PRIM_TORUS
                mem16[opp + 0 + tv.FieldOp.opcode] = t0
                a0 = mem64[stack + frame.v0]
                invoke fm.f64_to_f32_bits
                mem32[opp + 0 + tv.FieldOp.p + 0] = r0:32
                a0 = mem64[stack + frame.v1]
                invoke fm.f64_to_f32_bits
                mem32[opp + 0 + tv.FieldOp.p + 4] = r0:32

                t0 = tv.FOP_PRIM_SPHERE
                mem16[opp + 64 + tv.FieldOp.opcode] = t0
                a0 = mem64[stack + frame.v0]
                movi @a1, 0x3FE999999999999A    // 0.80
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[opp + 64 + tv.FieldOp.p + 0] = r0:32

                t0 = tv.FOP_BOOL_UNION
                mem16[opp + 128 + tv.FieldOp.opcode] = t0
                t0 = tv.FBLEND_SMOOTH << 4
                mem16[opp + 128 + tv.FieldOp.flags] = t0
                a0 = mem64[stack + frame.v2]
                invoke fm.f64_to_f32_bits
                mem32[opp + 128 + tv.FieldOp.geo_blend_k] = r0:32

                t0 = 3
                mem32[dfp + tv.DistanceField.op_count] = t0:32
                a0 = mem64[stack + frame.v0]
                a1 = mem64[stack + frame.v1]
                invoke fm.f64_add
                mem64[stack + frame.ext] = r0
            else
                // kind == 4: qef_box(w, d, h) — exact sharp-feature QEF Dual Contouring box!
                t0 = tv.FOP_PRIM_BOX
                mem16[opp + tv.FieldOp.opcode] = t0
                a0 = mem64[stack + frame.v0]
                movi @a1, 0x3FE0000000000000    // 0.5
                invoke fm.f64_mul
                mem64[stack + frame.ext] = r0
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 0] = r0:32
                a0 = mem64[stack + frame.v1]
                movi @a1, 0x3FE0000000000000
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.ext]
                invoke fm.f64_max
                mem64[stack + frame.ext] = r0
                a0 = mem64[stack + frame.v1]
                movi @a1, 0x3FE0000000000000
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 4] = r0:32
                a0 = mem64[stack + frame.v2]
                movi @a1, 0x3FE0000000000000
                invoke fm.f64_mul
                a0 = r0
                a1 = mem64[stack + frame.ext]
                invoke fm.f64_max
                mem64[stack + frame.ext] = r0
                a0 = mem64[stack + frame.v2]
                movi @a1, 0x3FE0000000000000
                invoke fm.f64_mul
                a0 = r0
                invoke fm.f64_to_f32_bits
                mem32[opp + tv.FieldOp.p + 8] = r0:32
                t0 = 1
                mem32[dfp + tv.DistanceField.op_count] = t0:32
            end

            // Populate conservative bbox [-ext, +ext]^3 and adaptive pitch = ext / 9.0
            a0 = mem64[stack + frame.ext]
            invoke fm.f64_to_f32_bits
            mem32[dfp + tv.DistanceField.bbox_max + 0] = r0:32
            mem32[dfp + tv.DistanceField.bbox_max + 4] = r0:32
            mem32[dfp + tv.DistanceField.bbox_max + 8] = r0:32
            a0 = mem64[stack + frame.ext]
            invoke fm.f64_neg
            a0 = r0
            invoke fm.f64_to_f32_bits
            mem32[dfp + tv.DistanceField.bbox_min + 0] = r0:32
            mem32[dfp + tv.DistanceField.bbox_min + 4] = r0:32
            mem32[dfp + tv.DistanceField.bbox_min + 8] = r0:32

            a0 = mem64[stack + frame.ext]
            movi @a1, 0x4022000000000000        // 9.0
            invoke fm.f64_div
            mem64[stack + frame.pitch] = r0

            // W^X tape verification gate!
            a0 = opp
            a1 = mem32[dfp + tv.DistanceField.op_count]
            a2 = 0
            a3 = 0
            invoke tv.tape_verify_field
            if r1 ~= abi0.REGI_OK then
                r0 = r1
            else
                a0 = mp
                movi @a1, 8192
                movi @a2, 16384
                invoke em.mesh_init
                if r0 == 0 then
                    a0 = dfp
                    a1 = mp
                    a2 = mem64[stack + frame.pitch]
                    a3 = 1
                    if kind == 4 then
                        invoke tm.to_mesh_qef
                    else
                        invoke sdf.sdf_to_mesh_surface_nets
                    end
                end
            end
        end
        ret
    end

// ---- M5 Pipe Operation Dispatcher: remesh, decimate, sculpt, smooth, flatten, pinch, uv_unwrap ----
align 4
_eval_try_m5_op:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tmp_m: u8[96], dab: u8[80], kw_p: u64, kw_l: u64, v0: u64, v1: u64, v2: u64, v3: u64, v4: u64, brush: u64, m_rgba: u64, m_mr: u64, buf_p: u64, buf_sz: u64, ex_p: u64, ex_sz: u64, uv_i: u64), align 16
            let sess @ abi.s0, curp @ abi.s1, mp @ abi.s2, matched @ abi.s3
            sess = a0
            curp = a1
            mp = a2
            mem64[stack + frame.kw_p] = a3
            mem64[stack + frame.kw_l] = a4
            matched = 1                         // default: 1 = unknown

            // 1. remesh(pitch) -> Mesh-SDF -> QEF Voxel Remesh!
            a0 = mem64[stack + frame.kw_p]
            a1 = mem64[stack + frame.kw_l]
            addr @a2, s_kw_remesh
            a3 = 6
            invoke _span_eq_lit
            if r0 ~= 0 then
                a0 = sess
                a1 = curp
                invoke _eval_expr
                if r1 ~= 0 then
                    matched = r1
                else
                    mem64[stack + frame.v0] = r0
                    t0 = mem32[mp + abi0.EditMesh.mat_rgba]
                    mem64[stack + frame.m_rgba] = t0
                    t0 = mem32[mp + abi0.EditMesh.mat_mr]
                    mem64[stack + frame.m_mr] = t0
                    addr_stack @a0, frame.tmp_m
                    movi @a1, 8192
                    movi @a2, 16384
                    invoke em.mesh_init
                    if r0 ~= 0 then
                        matched = r0
                    else
                        a0 = mp
                        addr_stack @a1, frame.tmp_m
                        a2 = mem64[stack + frame.v0]
                        a3 = 1
                        invoke tm.remesh_voxel_qef
                        if r0 ~= 0 then
                            matched = r0
                            addr_stack @a0, frame.tmp_m
                            invoke em.mesh_free
                        else
                            a0 = mp
                            invoke em.mesh_free
                            a0 = mp
                            addr_stack @a1, frame.tmp_m
                            a2 = abi0.EditMesh.SIZE
                            invoke mem.copy
                            t0 = mem64[stack + frame.m_rgba]
                            mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
                            t0 = mem64[stack + frame.m_mr]
                            mem32[mp + abi0.EditMesh.mat_mr] = t0:32
                            matched = 0
                        end
                    end
                end
            else
                // 2. decimate(cell) -> QEM Quadric Decimation!
                a0 = mem64[stack + frame.kw_p]
                a1 = mem64[stack + frame.kw_l]
                addr @a2, s_kw_decimate
                a3 = 8
                invoke _span_eq_lit
                if r0 ~= 0 then
                    a0 = sess
                    a1 = curp
                    invoke _eval_expr
                    if r1 ~= 0 then
                        matched = r1
                    else
                        mem64[stack + frame.v0] = r0
                        addr_stack @a0, frame.tmp_m
                        movi @a1, 4096
                        movi @a2, 8192
                        invoke em.mesh_init
                        if r0 ~= 0 then
                            matched = r0
                        else
                            a0 = mp
                            addr_stack @a1, frame.tmp_m
                            a2 = mem64[stack + frame.v0]
                            invoke rm.remesh_decimate_qem
                            if r0 ~= 0 then
                                matched = r0
                                addr_stack @a0, frame.tmp_m
                                invoke em.mesh_free
                            else
                                a0 = mp
                                invoke em.mesh_free
                                a0 = mp
                                addr_stack @a1, frame.tmp_m
                                a2 = abi0.EditMesh.SIZE
                                invoke mem.copy
                                matched = 0
                            end
                        end
                    end
                else
                    // 3. uv_unwrap() -> Smart 6-Chart Box Unwrap + MikkTSpace Tangents!
                    a0 = mem64[stack + frame.kw_p]
                    a1 = mem64[stack + frame.kw_l]
                    addr @a2, s_kw_uv_unwrap
                    a3 = 9
                    invoke _span_eq_lit
                    if r0 ~= 0 then
                        t0 = mem32[mp + abi0.EditMesh.tri_count]
                        a0 = 168
                        t0 *= a0
                        t0 += 4095
                        movi @t1, 0xFFFFFFFFFFFFF000
                        t0 &= t1
                        if t0 == 0 then
                            t0 = 4096
                        end
                        mem64[stack + frame.buf_sz] = t0
                        a0 = t0
                        a1 = sys.PROT_READ | sys.PROT_WRITE
                        invoke linux.mmap_anon
                        if r0 <s 0 then
                            matched = abi0.REGI_ERR_OOM
                        else
                            mem64[stack + frame.buf_p] = r0
                            a1 = r0
                            a0 = mp
                            movi @a2, 0x3F947AE147AE147B    // pad = 0.02
                            invoke uv.uv_smart_box_unwrap
                            a0 = mp
                            a1 = mem64[stack + frame.buf_p]
                            invoke uv.uv_compute_mikktspace

                            // Attach per-vertex f32 UVs into MeshExtra (freed by eval_session_destroy) if not already attached
                            t0 = mem32[mp + abi0.EditMesh.vert_count]
                            t1 = mem32[mp + abi0.EditMesh.flags]
                            t1 &= abi0.MESH_FLAG_HAS_EXTRA
                            if t0 >u 0 then
                                if t1 == 0 then
                                    // Single mmap: 288 B MeshExtra + vc*4 uv_u + vc*4 uv_v
                                    a0 = t0
                                    a0 <<= 3
                                    a0 += 288
                                    a0 += 4095
                                    movi @t1, 0xFFFFFFFFFFFFF000
                                    a0 &= t1
                                    mem64[stack + frame.ex_sz] = a0
                                    a1 = sys.PROT_READ | sys.PROT_WRITE
                                    invoke linux.mmap_anon
                                    if r0 >=s 0 then
                                        mem64[stack + frame.ex_p] = r0
                                        t0 = r0
                                        t0 += 288
                                        mem64[r0 + abi0.MeshExtra.uv_u] = t0
                                        t1 = mem32[mp + abi0.EditMesh.vert_count]
                                        mem32[r0 + abi0.MeshExtra.vert_count] = t1:32
                                        t1 <<= 2
                                        t0 += t1
                                        mem64[r0 + abi0.MeshExtra.uv_v] = t0
                                        mem64[r0 + abi0.MeshExtra.skin_map_p] = r0
                                        t0 = mem64[stack + frame.ex_sz]
                                        mem64[r0 + abi0.MeshExtra.skin_map_sz] = t0
                                        t0 = -1
                                        mem32[r0 + abi0.MeshExtra.attach_bone_idx] = t0:32

                                        // Scatter per-corner UVs to per-vertex uv_u/uv_v
                                        t0 = 0
                                        mem64[stack + frame.uv_i] = t0
                                        t1 = mem32[mp + abi0.EditMesh.tri_count]
                                        while t0 <u t1 do
                                            // Corner 0 (tris_i0[t0], corner idx = t0*3 + 0)
                                            a0 = mem64[mp + abi0.EditMesh.tris_i0]
                                            a1 = t0
                                            a1 <<= 2
                                            a1 = mem32[a0 + a1]
                                            a2 = mem32[mp + abi0.EditMesh.vert_count]
                                            if a1 <u a2 then
                                                mem64[stack + frame.v0] = a1
                                                a0 = t0
                                                a1 = 168
                                                a0 *= a1
                                                a1 = mem64[stack + frame.buf_p]
                                                a0 += a1
                                                mem64[stack + frame.v1] = a0
                                                a0 = mem64[a0 + uv.UvCorner.u]
                                                invoke fm.f64_to_f32_bits
                                                a2 = mem64[stack + frame.ex_p]
                                                a2 = mem64[a2 + abi0.MeshExtra.uv_u]
                                                a1 = mem64[stack + frame.v0]
                                                a1 <<= 2
                                                mem32[a2 + a1] = r0:32
                                                a0 = mem64[stack + frame.v1]
                                                a0 = mem64[a0 + uv.UvCorner.v]
                                                invoke fm.f64_to_f32_bits
                                                a2 = mem64[stack + frame.ex_p]
                                                a2 = mem64[a2 + abi0.MeshExtra.uv_v]
                                                a1 = mem64[stack + frame.v0]
                                                a1 <<= 2
                                                mem32[a2 + a1] = r0:32
                                            end

                                            // Corner 1 (tris_i1[t0], corner idx = t0*3 + 1)
                                            t0 = mem64[stack + frame.uv_i]
                                            a0 = mem64[mp + abi0.EditMesh.tris_i1]
                                            a1 = t0
                                            a1 <<= 2
                                            a1 = mem32[a0 + a1]
                                            a2 = mem32[mp + abi0.EditMesh.vert_count]
                                            if a1 <u a2 then
                                                mem64[stack + frame.v0] = a1
                                                a0 = t0
                                                a1 = 168
                                                a0 *= a1
                                                a0 += 56
                                                a1 = mem64[stack + frame.buf_p]
                                                a0 += a1
                                                mem64[stack + frame.v1] = a0
                                                a0 = mem64[a0 + uv.UvCorner.u]
                                                invoke fm.f64_to_f32_bits
                                                a2 = mem64[stack + frame.ex_p]
                                                a2 = mem64[a2 + abi0.MeshExtra.uv_u]
                                                a1 = mem64[stack + frame.v0]
                                                a1 <<= 2
                                                mem32[a2 + a1] = r0:32
                                                a0 = mem64[stack + frame.v1]
                                                a0 = mem64[a0 + uv.UvCorner.v]
                                                invoke fm.f64_to_f32_bits
                                                a2 = mem64[stack + frame.ex_p]
                                                a2 = mem64[a2 + abi0.MeshExtra.uv_v]
                                                a1 = mem64[stack + frame.v0]
                                                a1 <<= 2
                                                mem32[a2 + a1] = r0:32
                                            end

                                            // Corner 2 (tris_i2[t0], corner idx = t0*3 + 2)
                                            t0 = mem64[stack + frame.uv_i]
                                            a0 = mem64[mp + abi0.EditMesh.tris_i2]
                                            a1 = t0
                                            a1 <<= 2
                                            a1 = mem32[a0 + a1]
                                            a2 = mem32[mp + abi0.EditMesh.vert_count]
                                            if a1 <u a2 then
                                                mem64[stack + frame.v0] = a1
                                                a0 = t0
                                                a1 = 168
                                                a0 *= a1
                                                a0 += 112
                                                a1 = mem64[stack + frame.buf_p]
                                                a0 += a1
                                                mem64[stack + frame.v1] = a0
                                                a0 = mem64[a0 + uv.UvCorner.u]
                                                invoke fm.f64_to_f32_bits
                                                a2 = mem64[stack + frame.ex_p]
                                                a2 = mem64[a2 + abi0.MeshExtra.uv_u]
                                                a1 = mem64[stack + frame.v0]
                                                a1 <<= 2
                                                mem32[a2 + a1] = r0:32
                                                a0 = mem64[stack + frame.v1]
                                                a0 = mem64[a0 + uv.UvCorner.v]
                                                invoke fm.f64_to_f32_bits
                                                a2 = mem64[stack + frame.ex_p]
                                                a2 = mem64[a2 + abi0.MeshExtra.uv_v]
                                                a1 = mem64[stack + frame.v0]
                                                a1 <<= 2
                                                mem32[a2 + a1] = r0:32
                                            end

                                            t0 = mem64[stack + frame.uv_i]
                                            t0 += 1
                                            mem64[stack + frame.uv_i] = t0
                                            t1 = mem32[mp + abi0.EditMesh.tri_count]
                                        end

                                        t0 = mem64[stack + frame.ex_p]
                                        mem64[mp + abi0.EditMesh.name_off] = t0
                                        t0 = mem32[mp + abi0.EditMesh.flags]
                                        t0 |= abi0.MESH_FLAG_HAS_EXTRA
                                        mem32[mp + abi0.EditMesh.flags] = t0:32
                                    end
                                end
                            end

                            a0 = mem64[stack + frame.buf_p]
                            a1 = mem64[stack + frame.buf_sz]
                            invoke linux.munmap
                            matched = 0
                        end
                    else
                        // 4. Sculpt brushes: sculpt / smooth / flatten / pinch (cx, cy, cz, radius, strength)
                        t0 = 99
                        mem64[stack + frame.brush] = t0
                        a0 = mem64[stack + frame.kw_p]
                        a1 = mem64[stack + frame.kw_l]
                        addr @a2, s_kw_sculpt
                        a3 = 6
                        invoke _span_eq_lit
                        if r0 ~= 0 then
                            t0 = sc.SCULPT_DRAW
                            mem64[stack + frame.brush] = t0
                        else
                            a0 = mem64[stack + frame.kw_p]
                            a1 = mem64[stack + frame.kw_l]
                            addr @a2, s_kw_smooth
                            a3 = 6
                            invoke _span_eq_lit
                            if r0 ~= 0 then
                                t0 = sc.SCULPT_SMOOTH
                                mem64[stack + frame.brush] = t0
                            else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_flatten
                                a3 = 7
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    t0 = sc.SCULPT_FLATTEN
                                    mem64[stack + frame.brush] = t0
                                else
                                    a0 = mem64[stack + frame.kw_p]
                                    a1 = mem64[stack + frame.kw_l]
                                    addr @a2, s_kw_pinch
                                    a3 = 5
                                    invoke _span_eq_lit
                                    if r0 ~= 0 then
                                        t0 = sc.SCULPT_PINCH
                                        mem64[stack + frame.brush] = t0
                                    end
                                end
                            end
                        end

                        t0 = mem64[stack + frame.brush]
                        if t0 ~= 99 then
                            // Parse 5 comma-separated expressions: cx, cy, cz, r, strength
                            a0 = sess
                            a1 = curp
                            invoke _eval_expr
                            if r1 ~= 0 then
                                matched = r1
                            else
                                mem64[stack + frame.v0] = r0
                                a0 = curp
                                invoke _cur_skip_ws
                                t0 = mem64[curp + EvalCur.pos]
                                t1 = mem64[curp + EvalCur.len]
                                if t0 <u t1 then
                                    a0 = mem64[curp + EvalCur.src]
                                    t1 = mem8[a0 + t0]
                                    if t1 == ',' then
                                        t0 += 1
                                        mem64[curp + EvalCur.pos] = t0
                                    end
                                end
                                a0 = sess
                                a1 = curp
                                invoke _eval_expr
                                if r1 ~= 0 then
                                    matched = r1
                                else
                                    mem64[stack + frame.v1] = r0
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    t0 = mem64[curp + EvalCur.pos]
                                    t1 = mem64[curp + EvalCur.len]
                                    if t0 <u t1 then
                                        a0 = mem64[curp + EvalCur.src]
                                        t1 = mem8[a0 + t0]
                                        if t1 == ',' then
                                            t0 += 1
                                            mem64[curp + EvalCur.pos] = t0
                                        end
                                    end
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        matched = r1
                                    else
                                        mem64[stack + frame.v2] = r0
                                        a0 = curp
                                        invoke _cur_skip_ws
                                        t0 = mem64[curp + EvalCur.pos]
                                        t1 = mem64[curp + EvalCur.len]
                                        if t0 <u t1 then
                                            a0 = mem64[curp + EvalCur.src]
                                            t1 = mem8[a0 + t0]
                                            if t1 == ',' then
                                                t0 += 1
                                                mem64[curp + EvalCur.pos] = t0
                                            end
                                        end
                                        a0 = sess
                                        a1 = curp
                                        invoke _eval_expr
                                        if r1 ~= 0 then
                                            matched = r1
                                        else
                                            mem64[stack + frame.v3] = r0
                                            a0 = curp
                                            invoke _cur_skip_ws
                                            t0 = mem64[curp + EvalCur.pos]
                                            t1 = mem64[curp + EvalCur.len]
                                            if t0 <u t1 then
                                                a0 = mem64[curp + EvalCur.src]
                                                t1 = mem8[a0 + t0]
                                                if t1 == ',' then
                                                    t0 += 1
                                                    mem64[curp + EvalCur.pos] = t0
                                                end
                                            end
                                            a0 = sess
                                            a1 = curp
                                            invoke _eval_expr
                                            if r1 ~= 0 then
                                                matched = r1
                                            else
                                                mem64[stack + frame.v4] = r0
                                                addr_stack @a0, frame.dab
                                                a1 = 80
                                                invoke mem.zero
                                                addr_stack @a0, frame.dab
                                                t0 = mem64[stack + frame.brush]
                                                mem32[a0 + sc.SculptDab.brush] = t0:32
                                                t0 = mem64[stack + frame.v0]
                                                mem64[a0 + sc.SculptDab.cx] = t0
                                                t0 = mem64[stack + frame.v1]
                                                mem64[a0 + sc.SculptDab.cy] = t0
                                                t0 = mem64[stack + frame.v2]
                                                mem64[a0 + sc.SculptDab.cz] = t0
                                                t0 = mem64[stack + frame.v3]
                                                mem64[a0 + sc.SculptDab.radius] = t0
                                                t0 = mem64[stack + frame.v4]
                                                mem64[a0 + sc.SculptDab.strength] = t0
                                                a0 = mp
                                                addr_stack @a1, frame.dab
                                                invoke sc.sculpt_apply_dab
                                                matched = 0
                                            end
                                        end
                                    end
                                end
                            end
                        else
                            // 5. M6 rigging ops: bend_ik(tx, ty, tz) & skin_twist(deg)
                            a0 = mem64[stack + frame.kw_p]
                            a1 = mem64[stack + frame.kw_l]
                            addr @a2, s_kw_bend_ik
                            a3 = 7
                            invoke _span_eq_lit
                            if r0 ~= 0 then
                                a0 = sess
                                a1 = curp
                                invoke _eval_expr
                                if r1 ~= 0 then
                                    matched = r1
                                else
                                    mem64[stack + frame.v0] = r0
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    t0 = mem64[curp + EvalCur.pos]
                                    t1 = mem64[curp + EvalCur.len]
                                    if t0 <u t1 then
                                        a0 = mem64[curp + EvalCur.src]
                                        t1 = mem8[a0 + t0]
                                        if t1 == ',' then
                                            t0 += 1
                                            mem64[curp + EvalCur.pos] = t0
                                        end
                                    end
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        matched = r1
                                    else
                                        mem64[stack + frame.v1] = r0
                                        a0 = curp
                                        invoke _cur_skip_ws
                                        t0 = mem64[curp + EvalCur.pos]
                                        t1 = mem64[curp + EvalCur.len]
                                        if t0 <u t1 then
                                            a0 = mem64[curp + EvalCur.src]
                                            t1 = mem8[a0 + t0]
                                            if t1 == ',' then
                                                t0 += 1
                                                mem64[curp + EvalCur.pos] = t0
                                            end
                                        end
                                        a0 = sess
                                        a1 = curp
                                        invoke _eval_expr
                                        if r1 ~= 0 then
                                            matched = r1
                                        else
                                            mem64[stack + frame.v2] = r0
                                            a4 = r0
                                            a0 = mp
                                            a1 = 0
                                            a2 = mem64[stack + frame.v0]
                                            a3 = mem64[stack + frame.v1]
                                            invoke _eval_m6_rig_op
                                            matched = r0
                                        end
                                    end
                                end
                            else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_skin_twist
                                a3 = 10
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        matched = r1
                                    else
                                        a2 = r0
                                        a0 = mp
                                        a1 = 1
                                        a3 = 0
                                        a4 = 0
                                        invoke _eval_m6_rig_op
                                        matched = r0
                                    end
                                else
                                    // 6. Real PNG Texture binding: | tex("file.png")
                                    a0 = mem64[stack + frame.kw_p]
                                    a1 = mem64[stack + frame.kw_l]
                                    addr @a2, s_kw_tex
                                    a3 = 3
                                    invoke _span_eq_lit
                                    if r0 ~= 0 then
                                        a0 = curp
                                        invoke _cur_skip_ws
                                        t0 = mem64[curp + EvalCur.pos]
                                        t1 = mem64[curp + EvalCur.len]
                                        if t0 >=u t1 then
                                            matched = abi0.REGI_ERR_PARSE
                                        else
                                            a0 = mem64[curp + EvalCur.src]
                                            a1 = mem8[a0 + t0]
                                            if a1 == '"' then
                                                t0 += 1
                                                mem64[stack + frame.v0] = t0
                                                while t0 <u t1 do
                                                    a2 = mem8[a0 + t0]
                                                    if a2 == '"' then
                                                        break
                                                    end
                                                    t0 += 1
                                                end
                                                if t0 >=u t1 then
                                                    matched = abi0.REGI_ERR_PARSE
                                                else
                                                    a2 = t0
                                                    a1 = mem64[stack + frame.v0]
                                                    a2 -= a1
                                                    mem64[stack + frame.v1] = a2        // path_len
                                                    t0 += 1
                                                    mem64[curp + EvalCur.pos] = t0
                                                    // Optional 2nd argument: material slot index (0..3), e.g. | tex("eyemouth.png", 1)
                                                    t0 = 0
                                                    mem64[stack + frame.v2] = t0
                                                    a0 = curp
                                                    invoke _cur_skip_ws
                                                    t0 = mem64[curp + EvalCur.pos]
                                                    t1 = mem64[curp + EvalCur.len]
                                                    if t0 <u t1 then
                                                        a0 = mem64[curp + EvalCur.src]
                                                        a1 = mem8[a0 + t0]
                                                        if a1 == ',' then
                                                            t0 += 1
                                                            mem64[curp + EvalCur.pos] = t0
                                                            a0 = sess
                                                            a1 = curp
                                                            invoke _eval_expr
                                                            if r1 == 0 then
                                                                a0 = r0
                                                                invoke fm.f64_to_i64_trunc
                                                                mem64[stack + frame.v2] = r0
                                                            end
                                                        end
                                                    end
                                                    movi @a0, sys.AT_FDCWD
                                                    a1 = mem64[curp + EvalCur.src]
                                                    t0 = mem64[stack + frame.v0]
                                                    a1 += t0
                                                    a2 = mem64[stack + frame.v1]
                                                    a3 = mp
                                                    a4 = mem64[stack + frame.v2]
                                                    invoke iglb.glb_load_png_tex_slot_jailed
                                                    matched = r0
                                                end
                                            else
                                                matched = abi0.REGI_ERR_PARSE
                                            end
                                        end
                                    else
                                        // 7. Real 151-bone glTF Skeletal Animation: | anim("clip.glb", time_sec)
                                        a0 = mem64[stack + frame.kw_p]
                                        a1 = mem64[stack + frame.kw_l]
                                        addr @a2, s_kw_anim
                                        a3 = 4
                                        invoke _span_eq_lit
                                        if r0 ~= 0 then
                                            a0 = curp
                                            invoke _cur_skip_ws
                                            t0 = mem64[curp + EvalCur.pos]
                                            t1 = mem64[curp + EvalCur.len]
                                            if t0 >=u t1 then
                                                matched = abi0.REGI_ERR_PARSE
                                            else
                                                a0 = mem64[curp + EvalCur.src]
                                                a1 = mem8[a0 + t0]
                                                if a1 == '"' then
                                                    t0 += 1
                                                    mem64[stack + frame.v0] = t0        // path start
                                                    while t0 <u t1 do
                                                        a2 = mem8[a0 + t0]
                                                        if a2 == '"' then
                                                            break
                                                        end
                                                        t0 += 1
                                                    end
                                                    if t0 >=u t1 then
                                                        matched = abi0.REGI_ERR_PARSE
                                                    else
                                                        a2 = t0
                                                        a1 = mem64[stack + frame.v0]
                                                        a2 -= a1
                                                        mem64[stack + frame.v1] = a2        // path len
                                                        t0 += 1
                                                        mem64[curp + EvalCur.pos] = t0

                                                        // Skip optional comma + parse time_sec expression
                                                        a0 = curp
                                                        invoke _cur_skip_ws
                                                        t0 = mem64[curp + EvalCur.pos]
                                                        t1 = mem64[curp + EvalCur.len]
                                                        if t0 <u t1 then
                                                            a0 = mem64[curp + EvalCur.src]
                                                            t1 = mem8[a0 + t0]
                                                            if t1 == ',' then
                                                                t0 += 1
                                                                mem64[curp + EvalCur.pos] = t0
                                                            end
                                                        end
                                                        a0 = sess
                                                        a1 = curp
                                                        invoke _eval_expr
                                                        if r1 ~= 0 then
                                                            matched = r1
                                                        else
                                                            a3 = r0                         // time_sec_f64
                                                            movi @a0, sys.AT_FDCWD
                                                            a1 = mem64[curp + EvalCur.src]
                                                            t0 = mem64[stack + frame.v0]
                                                            a1 += t0
                                                            a2 = mem64[stack + frame.v1]
                                                            a4 = mp
                                                            invoke aglb.glb_apply_anim_jailed
                                                            matched = r0
                                                        end
                                                    end
                                                else
                                                    matched = abi0.REGI_ERR_PARSE
                                                end
                                            end
                                        else
                                            // 8. Continuous uncapped live glTF animation binding: | play("clip.glb")
                                            a0 = mem64[stack + frame.kw_p]
                                            a1 = mem64[stack + frame.kw_l]
                                            addr @a2, s_kw_play
                                            a3 = 4
                                            invoke _span_eq_lit
                                            if r0 ~= 0 then
                                                a0 = curp
                                                invoke _cur_skip_ws
                                                t0 = mem64[curp + EvalCur.pos]
                                                t1 = mem64[curp + EvalCur.len]
                                                if t0 >=u t1 then
                                                    matched = abi0.REGI_ERR_PARSE
                                                else
                                                    a0 = mem64[curp + EvalCur.src]
                                                    a1 = mem8[a0 + t0]
                                                    if a1 == '"' then
                                                        t0 += 1
                                                        mem64[stack + frame.v0] = t0
                                                        while t0 <u t1 do
                                                            a2 = mem8[a0 + t0]
                                                            if a2 == '"' then
                                                                break
                                                            end
                                                            t0 += 1
                                                        end
                                                        if t0 >=u t1 then
                                                            matched = abi0.REGI_ERR_PARSE
                                                        else
                                                            a2 = t0
                                                            a1 = mem64[stack + frame.v0]
                                                            a2 -= a1
                                                            t0 += 1
                                                            mem64[curp + EvalCur.pos] = t0
                                                            movi @a0, sys.AT_FDCWD
                                                            a1 = mem64[curp + EvalCur.src]
                                                            t0 = mem64[stack + frame.v0]
                                                            a1 += t0
                                                            a3 = mp
                                                            invoke aglb.glb_bind_anim_retarget_jailed
                                                            matched = r0
                                                        end
                                                    else
                                                        matched = abi0.REGI_ERR_PARSE
                                                    end
                                                end
                                            else
                                                // 9. Drawing FX Swirl: | swirl(amp) or | swirl(amp, radius)
                                                a0 = mem64[stack + frame.kw_p]
                                                a1 = mem64[stack + frame.kw_l]
                                                addr @a2, s_kw_swirl
                                                a3 = 5
                                                invoke _span_eq_lit
                                                if r0 ~= 0 then
                                                    a0 = sess
                                                    a1 = curp
                                                    invoke _eval_expr
                                                    if r1 ~= 0 then
                                                        matched = r1
                                                    else
                                                        mem64[stack + frame.v0] = r0
                                                        t0 = 0
                                                        mem64[stack + frame.v1] = t0
                                                        a0 = curp
                                                        invoke _cur_skip_ws
                                                        t0 = mem64[curp + EvalCur.pos]
                                                        t1 = mem64[curp + EvalCur.len]
                                                        if t0 <u t1 then
                                                            a0 = mem64[curp + EvalCur.src]
                                                            a1 = mem8[a0 + t0]
                                                            if a1 == ',' then
                                                                t0 += 1
                                                                mem64[curp + EvalCur.pos] = t0
                                                                a0 = sess
                                                                a1 = curp
                                                                invoke _eval_expr
                                                                if r1 == 0 then
                                                                    mem64[stack + frame.v1] = r0
                                                                end
                                                            end
                                                        end
                                                        a0 = mp
                                                        a1 = mem64[stack + frame.v0]
                                                        a2 = mem64[stack + frame.v1]
                                                        invoke _eval_swirl_op
                                                        matched = r0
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

            r0 = matched
        end
        ret
    end

// _eval_swirl_op(arg0=*EditMesh mp, arg1=amp_f64, arg2=rad_f64_or_0) -> ret0=REGI_OK
// Deforms mesh vertices in XY via drw.drawing_fx_swirl in 16-point stack batches (0 heap allocs!).
align 4
_eval_swirl_op:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pts: u8[768], stk: u8[48], inv: u8[96], vc: u64, batch_n: u64), align 16
            let mp @ abi.s0, amp @ abi.s1, rad @ abi.s2, base_i @ abi.s3, j @ abi.s4
            mp = a0
            amp = a1
            rad = a2

            // Default radius when 0: 1.5 * max(|min_x|, |max_x|, |min_y|, |max_y|, 1.0)
            a0 = rad
            a1 = fm.F64_ZERO
            invoke fm.f64_cmp_le
            if r0 ~= 0 then
                a0 = mp
                addr_stack @a1, frame.inv
                invoke em.mesh_compute_invariants
                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_abs
                rad = r0
                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_abs
                a0 = r0
                a1 = rad
                invoke fm.f64_max
                rad = r0
                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_abs
                a0 = r0
                a1 = rad
                invoke fm.f64_max
                rad = r0
                addr_stack @t0, frame.inv
                a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_abs
                a0 = r0
                a1 = rad
                invoke fm.f64_max
                a0 = r0
                movi @a1, 0x3FF8000000000000    // 1.5
                invoke fm.f64_mul
                a0 = r0
                movi @a1, fm.F64_ONE
                invoke fm.f64_max
                rad = r0
            end

            t0 = mem32[mp + abi0.EditMesh.vert_count]
            mem64[stack + frame.vc] = t0
            base_i = 0
            while base_i <u t0 do
                t1 = t0
                t1 -= base_i
                if t1 >u 16 then
                    t1 = 16
                end
                mem64[stack + frame.batch_n] = t1

                j = 0
                while j <u t1 do
                    a0 = j
                    a1 = drw.DrawPoint.SIZE
                    a0 *= a1
                    addr_stack @a2, frame.pts
                    a0 += a2
                    a1 = base_i
                    a1 += j
                    a1 <<= 3
                    a2 = mem64[mp + abi0.EditMesh.verts_x]
                    t0 = mem64[a2 + a1]
                    mem64[a0 + drw.DrawPoint.x] = t0
                    a2 = mem64[mp + abi0.EditMesh.verts_y]
                    t0 = mem64[a2 + a1]
                    mem64[a0 + drw.DrawPoint.y] = t0
                    a2 = mem64[mp + abi0.EditMesh.verts_z]
                    t0 = mem64[a2 + a1]
                    mem64[a0 + drw.DrawPoint.z] = t0
                    j += 1
                    t1 = mem64[stack + frame.batch_n]
                end

                addr_stack @a0, frame.stk
                addr_stack @t0, frame.pts
                mem64[a0 + drw.DrawStroke.pts_ptr] = t0
                t0 = mem64[stack + frame.batch_n]
                mem32[a0 + drw.DrawStroke.pt_count] = t0:32
                a1 = amp
                a2 = rad
                invoke drw.drawing_fx_swirl

                j = 0
                t1 = mem64[stack + frame.batch_n]
                while j <u t1 do
                    a0 = j
                    a1 = drw.DrawPoint.SIZE
                    a0 *= a1
                    addr_stack @a2, frame.pts
                    a0 += a2
                    a1 = base_i
                    a1 += j
                    a1 <<= 3
                    t0 = mem64[a0 + drw.DrawPoint.x]
                    a2 = mem64[mp + abi0.EditMesh.verts_x]
                    mem64[a2 + a1] = t0
                    t0 = mem64[a0 + drw.DrawPoint.y]
                    a2 = mem64[mp + abi0.EditMesh.verts_y]
                    mem64[a2 + a1] = t0
                    j += 1
                    t1 = mem64[stack + frame.batch_n]
                end

                t1 = mem64[stack + frame.batch_n]
                base_i += t1
                t0 = mem64[stack + frame.vc]
            end

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- M6 Auto-Rig + DLS IK + Dual-Quaternion Skinning Helper ----
align 4
_eval_m6_rig_op:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv: u8[96], rest_m: u8[96], bones: u8[528], h0: u8[24], h1: u8[24], h2: u8[24], tv: u8[24], axv: u8[24], v0: u64, v1: u64, v2: u64, sv_p: u64, sv_sz: u64), align 16
            let mp @ abi.s0, kind @ abi.s1, bnp @ abi.s2
            mp = a0
            kind = a1
            mem64[stack + frame.v0] = a2
            mem64[stack + frame.v1] = a3
            mem64[stack + frame.v2] = a4

            a0 = mp
            addr_stack @a1, frame.inv
            invoke em.mesh_compute_invariants

            // cx = (min_x + max_x)/2, cy = (min_y + max_y)/2, z0 = min_z, z1 = (min_z+max_z)/2, z2 = max_z
            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
            invoke fm.f64_add
            a0 = r0
            movi @a1, 0x3FE0000000000000
            invoke fm.f64_mul
            addr_stack @t0, frame.h0
            mem64[t0 + 0] = r0
            addr_stack @t0, frame.h1
            mem64[t0 + 0] = r0
            addr_stack @t0, frame.h2
            mem64[t0 + 0] = r0

            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
            invoke fm.f64_add
            a0 = r0
            movi @a1, 0x3FE0000000000000
            invoke fm.f64_mul
            addr_stack @t0, frame.h0
            mem64[t0 + 8] = r0
            addr_stack @t0, frame.h1
            mem64[t0 + 8] = r0
            addr_stack @t0, frame.h2
            mem64[t0 + 8] = r0

            addr_stack @t0, frame.inv
            a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
            a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
            addr_stack @t1, frame.h0
            mem64[t1 + 16] = a0
            addr_stack @t1, frame.h2
            mem64[t1 + 16] = a1
            invoke fm.f64_add
            a0 = r0
            movi @a1, 0x3FE0000000000000
            invoke fm.f64_mul
            addr_stack @t0, frame.h1
            mem64[t0 + 16] = r0

            addr_stack @bnp, frame.bones
            a0 = bnp
            a1 = -1
            addr_stack @a2, frame.h0
            addr_stack @a3, frame.h1
            invoke rig.bone_init

            a0 = bnp
            a0 += rig.Bone.SIZE
            a1 = 0
            addr_stack @a2, frame.h1
            addr_stack @a3, frame.h2
            invoke rig.bone_init

            // Clone rest mesh & allocate SkinVertex array
            addr_stack @a0, frame.rest_m
            a1 = mp
            invoke em.mesh_clone
            if r0 ~= 0 then
                // propagate error
            else
                t0 = mem32[mp + abi0.EditMesh.vert_count]
                a0 = rig.SkinVertex.SIZE
                t0 *= a0
                t0 += 4095
                movi @t1, 0xFFFFFFFFFFFFF000
                t0 &= t1
                if t0 == 0 then
                    t0 = 4096
                end
                mem64[stack + frame.sv_sz] = t0
                a0 = t0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    addr_stack @a0, frame.rest_m
                    invoke em.mesh_free
                    r0 = abi0.REGI_ERR_OOM
                else
                    mem64[stack + frame.sv_p] = r0
                    a3 = r0
                    addr_stack @a0, frame.rest_m
                    a1 = bnp
                    a2 = 2
                    invoke rig.skin_auto_weights

                    if kind == 0 then
                        // bend_ik(tx, ty, tz)
                        addr_stack @t0, frame.tv
                        a0 = mem64[stack + frame.v0]
                        mem64[t0 + 0] = a0
                        a0 = mem64[stack + frame.v1]
                        mem64[t0 + 8] = a0
                        a0 = mem64[stack + frame.v2]
                        mem64[t0 + 16] = a0
                        a0 = bnp
                        a1 = 2
                        a2 = 1
                        addr_stack @a3, frame.tv
                        a4 = 60
                        invoke rig.armature_eval_ik_dls
                    else
                        // skin_twist(deg) around Z
                        a0 = mem64[stack + frame.v0]
                        movi @a1, 0x3F91DF46A2529D39    // pi/180
                        invoke fm.f64_mul
                        a1 = r0
                        addr_stack @a0, frame.axv
                        t0 = 0
                        mem64[a0 + 0] = t0
                        mem64[a0 + 8] = t0
                        movi @t0, rig.RIG_F64_ONE
                        mem64[a0 + 16] = t0
                        a2 = bnp
                        a2 += rig.Bone.SIZE
                        a2 += rig.Bone.pose_rot
                        invoke rig.quat_from_axis_angle
                        a0 = bnp
                        a1 = 2
                        invoke rig.armature_eval_fk
                    end

                    // Dual-Quaternion Skinning -> zero candy-wrapper collapse!
                    addr_stack @a0, frame.rest_m
                    a1 = mp
                    a2 = bnp
                    a3 = mem64[stack + frame.sv_p]
                    a4 = rig.SKIN_MODE_DQ
                    invoke rig.skin_deform_mesh

                    a0 = mem64[stack + frame.sv_p]
                    a1 = mem64[stack + frame.sv_sz]
                    invoke linux.munmap
                    addr_stack @a0, frame.rest_m
                    invoke em.mesh_free
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- M7 Physics & Drawing Primitives: stroke_ribbon, stroke_loop, cloth_drape ----
align 4
_eval_make_m7_prim:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(pts: u8[576], stk: u8[48], cpar: u8[96], v0: u64, v1: u64, v2: u64, buf_p: u64, step: u64, half: u64, ang: u64, c_idx: u64, ix: u64, iy: u64, nsteps: u64, p0: u64, p1: u64, p2: u64, p3: u64), align 16
            let mp @ abi.s0, kind @ abi.s1, i @ abi.s2, ptr @ abi.s3
            mp = a0
            kind = a1
            mem64[stack + frame.v0] = a2
            mem64[stack + frame.v1] = a3
            mem64[stack + frame.v2] = a4

            if kind == 0 then
                // stroke_ribbon(len=v0, amp=v1, rad=v2): 9-pt variable-pressure 3D wave Drawing stroke!
                a0 = mp
                movi @a1, 512
                movi @a2, 1024
                invoke em.mesh_init
                if r0 == 0 then
                    addr_stack @a0, frame.pts
                    movi @a1, 576
                    invoke mem.zero
                    addr_stack @a0, frame.stk
                    a1 = 48
                    invoke mem.zero

                    a0 = mem64[stack + frame.v0]
                    movi @a1, 0x3FE0000000000000        // 0.5
                    invoke fm.f64_mul
                    mem64[stack + frame.half] = r0
                    a0 = mem64[stack + frame.v0]
                    movi @a1, 0x4020000000000000        // 8.0
                    invoke fm.f64_div
                    mem64[stack + frame.step] = r0

                    i = 0
                    while i <u 9 do
                        ptr = i
                        a0 = drw.DrawPoint.SIZE
                        ptr *= a0
                        addr_stack @t0, frame.pts
                        ptr += t0

                        // x = -half + i * step
                        a0 = i
                        invoke fm.i64_to_f64
                        a0 = r0
                        a1 = mem64[stack + frame.step]
                        invoke fm.f64_mul
                        a0 = r0
                        a1 = mem64[stack + frame.half]
                        invoke fm.f64_sub
                        mem64[ptr + drw.DrawPoint.x] = r0

                        // y = 0.25 * len * sin(i * 0.785398)
                        a0 = i
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, 0x3FE921FB54442D18    // pi/4
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_sin
                        a0 = r0
                        a1 = mem64[stack + frame.v1]
                        invoke fm.f64_mul
                        mem64[ptr + drw.DrawPoint.y] = r0

                        // pressure radius = (0.45 + 0.55 * sin(i * pi / 8)) * rad
                        a0 = i
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, 0x3FD921FB54442D18    // pi/8
                        invoke fm.f64_mul
                        a0 = r0
                        invoke fm.f64_sin
                        a0 = r0
                        movi @a1, 0x3FE199999999999A    // 0.55
                        invoke fm.f64_mul
                        a0 = r0
                        movi @a1, 0x3FDCCCCCCCCCCCCD    // 0.45
                        invoke fm.f64_add
                        a0 = r0
                        a1 = mem64[stack + frame.v2]
                        invoke fm.f64_mul
                        mem64[ptr + drw.DrawPoint.radius] = r0

                        movi @t0, 0x3FF0000000000000
                        mem64[ptr + drw.DrawPoint.opacity] = t0
                        mem64[ptr + drw.DrawPoint.strength] = t0
                        i += 1
                    end

                    addr_stack @a0, frame.stk
                    addr_stack @t0, frame.pts
                    mem64[a0 + drw.DrawStroke.pts_ptr] = t0
                    t0 = 9
                    mem32[a0 + drw.DrawStroke.pt_count] = t0:32
                    t0 = 8
                    mem32[a0 + drw.DrawStroke.sides] = t0:32
                    movi @t0, 0xFFB8C0C8
                    mem32[a0 + drw.DrawStroke.mat_rgba] = t0:32

                    addr_stack @a0, frame.stk
                    a1 = mem64[stack + frame.v1]
                    movi @a2, 0x3FE921FB54442D18        // freq = pi/4
                    invoke drw.drawing_fx_wave

                    addr_stack @a0, frame.stk
                    a1 = mp
                    invoke drw.drawing_stroke_to_mesh
                end
            elseif kind == 1 then
                // stroke_loop(R=v0, rad=v1, wave=v2): 12-pt closed genus-1 Drawing loop!
                a0 = mp
                movi @a1, 512
                movi @a2, 1024
                invoke em.mesh_init
                if r0 == 0 then
                    addr_stack @a0, frame.pts
                    movi @a1, 576
                    invoke mem.zero
                    addr_stack @a0, frame.stk
                    a1 = 48
                    invoke mem.zero

                    i = 0
                    while i <u 12 do
                        ptr = i
                        a0 = drw.DrawPoint.SIZE
                        ptr *= a0
                        addr_stack @t0, frame.pts
                        ptr += t0

                        a0 = i
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, 0x3FE0C152382D7365    // 2*pi/12 = pi/6
                        invoke fm.f64_mul
                        mem64[stack + frame.ang] = r0
                        a0 = r0
                        invoke fm.f64_cos
                        a0 = r0
                        a1 = mem64[stack + frame.v0]
                        invoke fm.f64_mul
                        mem64[ptr + drw.DrawPoint.x] = r0

                        a0 = mem64[stack + frame.ang]
                        invoke fm.f64_sin
                        a0 = r0
                        a1 = mem64[stack + frame.v0]
                        invoke fm.f64_mul
                        mem64[ptr + drw.DrawPoint.y] = r0

                        t0 = mem64[stack + frame.v1]
                        mem64[ptr + drw.DrawPoint.radius] = t0
                        movi @t0, 0x3FF0000000000000
                        mem64[ptr + drw.DrawPoint.opacity] = t0
                        mem64[ptr + drw.DrawPoint.strength] = t0
                        i += 1
                    end

                    addr_stack @a0, frame.stk
                    addr_stack @t0, frame.pts
                    mem64[a0 + drw.DrawStroke.pts_ptr] = t0
                    t0 = 12
                    mem32[a0 + drw.DrawStroke.pt_count] = t0:32
                    t0 = 8
                    mem32[a0 + drw.DrawStroke.sides] = t0:32
                    t0 = 1
                    mem32[a0 + drw.DrawStroke.closed] = t0:32
                    movi @t0, 0xFFB8C0C8
                    mem32[a0 + drw.DrawStroke.mat_rgba] = t0:32

                    addr_stack @a0, frame.stk
                    a1 = mem64[stack + frame.v2]
                    movi @a2, 0x3FF0C152382D7365        // freq = pi/3 (2 full waves around loop!)
                    invoke drw.drawing_fx_wave

                    addr_stack @a0, frame.stk
                    a1 = mp
                    invoke drw.drawing_stroke_to_mesh
                end
            elseif kind == 3 then
                // stroke_fill(radius=v0, thick=v1): 12-pt closed filled Drawing slab via drw.drawing_fill_to_mesh!
                a0 = mem64[stack + frame.v0]
                movi @a1, fm.F64_EPS
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    movi @t0, 0x3FE0000000000000        // default radius = 0.5
                    mem64[stack + frame.v0] = t0
                end
                a0 = mem64[stack + frame.v1]
                movi @a1, fm.F64_EPS
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    movi @t0, 0x3FB999999999999A        // default thick = 0.1
                    mem64[stack + frame.v1] = t0
                end

                addr_stack @a0, frame.pts
                movi @a1, 576
                invoke mem.zero
                addr_stack @a0, frame.stk
                a1 = 48
                invoke mem.zero

                i = 0
                while i <u 12 do
                    ptr = i
                    a0 = drw.DrawPoint.SIZE
                    ptr *= a0
                    addr_stack @t0, frame.pts
                    ptr += t0

                    a0 = i
                    invoke fm.i64_to_f64
                    a0 = r0
                    movi @a1, 0x3FE0C152382D7365        // pi/6
                    invoke fm.f64_mul
                    mem64[stack + frame.ang] = r0
                    a0 = r0
                    invoke fm.f64_cos
                    a0 = r0
                    a1 = mem64[stack + frame.v0]
                    invoke fm.f64_mul
                    mem64[ptr + drw.DrawPoint.x] = r0

                    a0 = mem64[stack + frame.ang]
                    invoke fm.f64_sin
                    a0 = r0
                    a1 = mem64[stack + frame.v0]
                    invoke fm.f64_mul
                    mem64[ptr + drw.DrawPoint.y] = r0

                    movi @t0, 0x3FB999999999999A        // radius = 0.1
                    mem64[ptr + drw.DrawPoint.radius] = t0
                    movi @t0, 0x3FF0000000000000
                    mem64[ptr + drw.DrawPoint.opacity] = t0
                    mem64[ptr + drw.DrawPoint.strength] = t0
                    i += 1
                end

                addr_stack @a0, frame.stk
                addr_stack @t0, frame.pts
                mem64[a0 + drw.DrawStroke.pts_ptr] = t0
                t0 = 12
                mem32[a0 + drw.DrawStroke.pt_count] = t0:32
                t0 = 8
                mem32[a0 + drw.DrawStroke.sides] = t0:32
                t0 = 1
                mem32[a0 + drw.DrawStroke.closed] = t0:32
                movi @t0, 0xFFB8C0C8
                mem32[a0 + drw.DrawStroke.mat_rgba] = t0:32

                addr_stack @a0, frame.stk
                a1 = mp
                a2 = mem64[stack + frame.v1]
                invoke drw.drawing_fill_to_mesh
            else
                // kind == 2: cloth_drape(size=v0, sph_r=v1, steps=v2): 6x6 XPBD cloth dropped over sphere -> watertight slab!
                movi @a0, 8192                          // 36*80=2880 B particles + 60*32=1920 B constraints
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    mem64[stack + frame.buf_p] = r0

                    // Initialize 6x6 grid of particles at z = sph_r + 0.18
                    a0 = mem64[stack + frame.v0]
                    movi @a1, 0x3FE0000000000000        // 0.5
                    invoke fm.f64_mul
                    mem64[stack + frame.half] = r0
                    a0 = mem64[stack + frame.v0]
                    movi @a1, 0x4014000000000000        // 5.0 intervals
                    invoke fm.f64_div
                    mem64[stack + frame.step] = r0

                    a0 = mem64[stack + frame.v1]
                    movi @a1, 0x3FC70A3D70A3D70A        // +0.18 above sphere top
                    invoke fm.f64_add
                    mem64[stack + frame.ang] = r0       // init_z

                    t0 = 0
                    mem64[stack + frame.iy] = t0
                    while t0 <u 6 do
                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        while t0 <u 6 do
                            // idx = iy*6 + ix
                            ptr = mem64[stack + frame.iy]
                            a0 = 6
                            ptr *= a0
                            ptr += t0
                            a0 = cloth.Particle.SIZE
                            ptr *= a0
                            a0 = mem64[stack + frame.buf_p]
                            ptr += a0

                            a0 = t0
                            invoke fm.i64_to_f64
                            a0 = r0
                            a1 = mem64[stack + frame.step]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.half]
                            invoke fm.f64_sub
                            mem64[stack + frame.p0] = r0

                            a0 = mem64[stack + frame.iy]
                            invoke fm.i64_to_f64
                            a0 = r0
                            a1 = mem64[stack + frame.step]
                            invoke fm.f64_mul
                            a0 = r0
                            a1 = mem64[stack + frame.half]
                            invoke fm.f64_sub

                            a2 = r0
                            a0 = ptr
                            a1 = mem64[stack + frame.p0]
                            a3 = mem64[stack + frame.ang]
                            movi @a4, 0x3FF0000000000000    // inv_mass = 1.0
                            invoke cloth.particle_init

                            t0 = mem64[stack + frame.ix]
                            t0 += 1
                            mem64[stack + frame.ix] = t0
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                    end

                    // Build 60 structural constraints at buf_p + 4096
                    t0 = 0
                    mem64[stack + frame.c_idx] = t0
                    mem64[stack + frame.iy] = t0
                    while t0 <u 6 do
                        t0 = 0
                        mem64[stack + frame.ix] = t0
                        while t0 <u 6 do
                            i = mem64[stack + frame.iy]
                            a0 = 6
                            i *= a0
                            i += t0
                            // Right neighbor (ix < 5)
                            if t0 <u 5 then
                                ptr = mem64[stack + frame.c_idx]
                                ptr <<= 5               // * 32 B
                                a0 = mem64[stack + frame.buf_p]
                                movi @a1, 4096
                                a0 += a1
                                ptr += a0
                                mem32[ptr + cloth.DistConstraint.i0] = i:32
                                a1 = i
                                a1 += 1
                                mem32[ptr + cloth.DistConstraint.i1] = a1:32
                                a1 = mem64[stack + frame.step]
                                mem64[ptr + cloth.DistConstraint.rest_len] = a1
                                a1 = 0
                                mem64[ptr + cloth.DistConstraint.compliance] = a1
                                a1 = mem64[stack + frame.c_idx]
                                a1 += 1
                                mem64[stack + frame.c_idx] = a1
                            end
                            // Down neighbor (iy < 5)
                            t1 = mem64[stack + frame.iy]
                            if t1 <u 5 then
                                ptr = mem64[stack + frame.c_idx]
                                ptr <<= 5
                                a0 = mem64[stack + frame.buf_p]
                                movi @a1, 4096
                                a0 += a1
                                ptr += a0
                                mem32[ptr + cloth.DistConstraint.i0] = i:32
                                a1 = i
                                a1 += 6
                                mem32[ptr + cloth.DistConstraint.i1] = a1:32
                                a1 = mem64[stack + frame.step]
                                mem64[ptr + cloth.DistConstraint.rest_len] = a1
                                a1 = 0
                                mem64[ptr + cloth.DistConstraint.compliance] = a1
                                a1 = mem64[stack + frame.c_idx]
                                a1 += 1
                                mem64[stack + frame.c_idx] = a1
                            end
                            t0 = mem64[stack + frame.ix]
                            t0 += 1
                            mem64[stack + frame.ix] = t0
                        end
                        t0 = mem64[stack + frame.iy]
                        t0 += 1
                        mem64[stack + frame.iy] = t0
                    end

                    // Configure ClothParams & simulate XPBD drape over sphere!
                    addr_stack @a0, frame.cpar
                    a1 = 96
                    invoke mem.zero
                    addr_stack @a0, frame.cpar
                    movi @t0, 0x3F9EB851EB851EB8        // dt = 0.03
                    mem64[a0 + cloth.ClothParams.dt] = t0
                    movi @t0, 0xC0239EB851EB851F        // gz = -9.81
                    mem64[a0 + cloth.ClothParams.gz] = t0
                    movi @t0, 0x3FEEB851EB851EB8        // damping = 0.96
                    mem64[a0 + cloth.ClothParams.damping] = t0
                    a0 = mem64[stack + frame.v1]
                    invoke fm.f64_neg
                    addr_stack @a1, frame.cpar
                    mem64[a1 + cloth.ClothParams.floor_z] = r0
                    t0 = mem64[stack + frame.v1]
                    mem64[a1 + cloth.ClothParams.sph_r] = t0
                    t0 = 6
                    mem32[a1 + cloth.ClothParams.substeps] = t0:32
                    t0 = 1
                    mem32[a1 + cloth.ClothParams.use_sphere] = t0:32

                    a0 = mem64[stack + frame.v2]
                    invoke fm.f64_to_i64_trunc
                    if r0 <s 1 then
                        r0 = 20
                    end
                    if r0 >s 40 then
                        r0 = 40
                    end
                    mem64[stack + frame.nsteps] = r0

                    i = 0
                    t1 = mem64[stack + frame.nsteps]
                    while i <u t1 do
                        a0 = mem64[stack + frame.buf_p]
                        a1 = 36
                        a2 = a0
                        movi @t0, 4096
                        a2 += t0
                        a3 = 60
                        addr_stack @a4, frame.cpar
                        invoke cloth.xpbd_step_cloth
                        i += 1
                        t1 = mem64[stack + frame.nsteps]
                    end

                    // Build watertight thickened cloth slab (36 top verts + 36 bottom verts + top/bot/perimeter tris -> WT=1!)
                    a0 = mp
                    movi @a1, 128
                    movi @a2, 256
                    invoke em.mesh_init
                    if r0 == 0 then
                        // Top 36 verts (+0.03 Z)
                        i = 0
                        while i <u 36 do
                            ptr = i
                            a0 = cloth.Particle.SIZE
                            ptr *= a0
                            a0 = mem64[stack + frame.buf_p]
                            ptr += a0
                            a0 = mem64[ptr + cloth.Particle.pz]
                            movi @a1, 0x3F9EB851EB851EB8    // +0.03
                            invoke fm.f64_add
                            a3 = r0
                            a0 = mp
                            a1 = mem64[ptr + cloth.Particle.px]
                            a2 = mem64[ptr + cloth.Particle.py]
                            invoke em.mesh_add_vert
                            i += 1
                        end
                        // Bottom 36 verts (-0.03 Z)
                        i = 0
                        while i <u 36 do
                            ptr = i
                            a0 = cloth.Particle.SIZE
                            ptr *= a0
                            a0 = mem64[stack + frame.buf_p]
                            ptr += a0
                            a0 = mem64[ptr + cloth.Particle.pz]
                            movi @a1, 0x3F9EB851EB851EB8    // -0.03
                            invoke fm.f64_sub
                            a3 = r0
                            a0 = mp
                            a1 = mem64[ptr + cloth.Particle.px]
                            a2 = mem64[ptr + cloth.Particle.py]
                            invoke em.mesh_add_vert
                            i += 1
                        end

                        // Top (+Z) & Bottom (-Z) 5x5 quad grids
                        t0 = 0
                        mem64[stack + frame.iy] = t0
                        while t0 <u 5 do
                            t0 = 0
                            mem64[stack + frame.ix] = t0
                            while t0 <u 5 do
                                i = mem64[stack + frame.iy]
                                a0 = 6
                                i *= a0
                                i += t0
                                mem64[stack + frame.p0] = i
                                a0 = i
                                a0 += 1
                                mem64[stack + frame.p1] = a0
                                a0 = i
                                a0 += 7
                                mem64[stack + frame.p2] = a0
                                a0 = i
                                a0 += 6
                                mem64[stack + frame.p3] = a0

                                // Top (+Z CCW: p0, p1, p2 and p0, p2, p3)
                                a0 = mp
                                a1 = mem64[stack + frame.p0]
                                a2 = mem64[stack + frame.p1]
                                a3 = mem64[stack + frame.p2]
                                a4 = 1
                                invoke em.mesh_add_tri
                                a0 = mp
                                a1 = mem64[stack + frame.p0]
                                a2 = mem64[stack + frame.p2]
                                a3 = mem64[stack + frame.p3]
                                a4 = 1
                                invoke em.mesh_add_tri

                                // Bottom (-Z CW: p0+36, p2+36, p1+36 and p0+36, p3+36, p2+36)
                                a0 = mp
                                a1 = mem64[stack + frame.p0]
                                a1 += 36
                                a2 = mem64[stack + frame.p2]
                                a2 += 36
                                a3 = mem64[stack + frame.p1]
                                a3 += 36
                                a4 = 1
                                invoke em.mesh_add_tri
                                a0 = mp
                                a1 = mem64[stack + frame.p0]
                                a1 += 36
                                a2 = mem64[stack + frame.p3]
                                a2 += 36
                                a3 = mem64[stack + frame.p2]
                                a3 += 36
                                a4 = 1
                                invoke em.mesh_add_tri

                                t0 = mem64[stack + frame.ix]
                                t0 += 1
                                mem64[stack + frame.ix] = t0
                            end
                            t0 = mem64[stack + frame.iy]
                            t0 += 1
                            mem64[stack + frame.iy] = t0
                        end

                        // Perimeter skirt quads (all 4 borders, 5 edges each -> closed WT=1!)
                        i = 0
                        while i <u 5 do
                            // South edge (iy=0, x: i -> i+1; outward -Y: top_i, bot_i, bot_i1, top_i1)
                            a0 = mp
                            a1 = i
                            a2 = i
                            a2 += 36
                            a3 = i
                            a3 += 37
                            a4 = 1
                            invoke em.mesh_add_tri
                            a0 = mp
                            a1 = i
                            a2 = i
                            a2 += 37
                            a3 = i
                            a3 += 1
                            a4 = 1
                            invoke em.mesh_add_tri

                            // North edge (iy=5 -> base 30+i; outward +Y: top_i1, bot_i1, bot_i, top_i)
                            a0 = mp
                            a1 = i
                            a1 += 31
                            a2 = i
                            a2 += 67
                            a3 = i
                            a3 += 66
                            a4 = 1
                            invoke em.mesh_add_tri
                            a0 = mp
                            a1 = i
                            a1 += 31
                            a2 = i
                            a2 += 66
                            a3 = i
                            a3 += 30
                            a4 = 1
                            invoke em.mesh_add_tri

                            // West edge (ix=0, y: 6*i -> 6*(i+1); outward -X: top_n, bot_n, bot_c, top_c)
                            ptr = i
                            a0 = 6
                            ptr *= a0
                            a0 = mp
                            a1 = ptr
                            a1 += 6
                            a2 = ptr
                            a2 += 42
                            a3 = ptr
                            a3 += 36
                            a4 = 1
                            invoke em.mesh_add_tri
                            a0 = mp
                            a1 = ptr
                            a1 += 6
                            a2 = ptr
                            a2 += 36
                            a3 = ptr
                            a4 = 1
                            invoke em.mesh_add_tri

                            // East edge (ix=5, y: 6*i+5 -> 6*(i+1)+5; outward +X: top_c, bot_c, bot_n, top_n)
                            ptr += 5
                            a0 = mp
                            a1 = ptr
                            a2 = ptr
                            a2 += 36
                            a3 = ptr
                            a3 += 42
                            a4 = 1
                            invoke em.mesh_add_tri
                            a0 = mp
                            a1 = ptr
                            a2 = ptr
                            a2 += 42
                            a3 = ptr
                            a3 += 6
                            a4 = 1
                            invoke em.mesh_add_tri

                            i += 1
                        end
                        r0 = abi0.REGI_OK
                    end

                    mem64[stack + frame.p0] = r0
                    a0 = mem64[stack + frame.buf_p]
                    movi @a1, 8192
                    invoke linux.munmap
                    r0 = mem64[stack + frame.p0]
                end
            end
        end
        ret
    end

// ---- Main Transactional Regigigas Script Evaluator ----

// eval_script(arg0=*EvalSession, arg1=*StoreTx, arg2=src_ptr, arg3=src_len, arg4=*ByteBuf out_bb) -> ret0=REGI_OK / error
align 4
eval_script:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cur: u8[32], spv: u8[24], ua: u8[80], inv_a: u8[96], inv_b: u8[96], tmp_rev: u8[128], tmp_mesh: u8[96], h_geo: u8[16], h_mat: u8[16], lhs_p: u64, lhs_l: u64, kw_p: u64, kw_l: u64, arg_v0: u64, arg_v1: u64, arg_v2: u64, arg_cnt: u64, arg_seg: u64, key_p: u64, key_l: u64, cur_mesh: u64, cur_intent: u64, status: i64, tmp_a: u64, tmp_b: u64), align 16
            let sess @ abi.s0, tx @ abi.s1, outb @ abi.s2, curp @ abi.s3, mp @ abi.s4
            sess = a0
            tx = a1
            outb = a4
            addr_stack @curp, frame.cur

            // Initialize cursor & clear transaction locals
            mem64[curp + EvalCur.src] = a2
            mem64[curp + EvalCur.len] = a3
            t0 = 0
            mem64[curp + EvalCur.pos] = t0
            t0 = 1
            mem32[curp + EvalCur.line] = t0:32
            t0 = 0
            mem32[curp + EvalCur.err] = t0:32
            mem32[sess + EvalSession.local_count] = t0:32
            mem64[stack + frame.status] = t0
            mem64[stack + frame.cur_mesh] = t0

            // Take O(1) StoreSavepoint so any failing statement leaves tx completely clean!
            a0 = tx
            addr_stack @a1, frame.spv
            invoke store.store_tx_savepoint

            // Main statement loop
            repeat
                a0 = curp
                invoke _cur_skip_ws
                t0 = mem64[curp + EvalCur.pos]
                t1 = mem64[curp + EvalCur.len]
                if t0 >=u t1 then
                    break
                end

                a0 = mem64[curp + EvalCur.src]
                t1 = mem8[a0 + t0]
                if t1 == ';' then
                    t0 += 1
                    mem64[curp + EvalCur.pos] = t0
                elseif t1 == '?' then
                    // ==== Query Statement: ?observe() | ?lint() | ?clearance(A, B) ====
                    t0 += 1
                    mem64[curp + EvalCur.pos] = t0
                    a0 = curp
                    invoke _cur_scan_ident
                    mem64[stack + frame.kw_p] = r0
                    mem64[stack + frame.kw_l] = r1

                    // Expect '('
                    a0 = curp
                    invoke _cur_skip_ws
                    t0 = mem64[curp + EvalCur.pos]
                    t1 = mem64[curp + EvalCur.len]
                    if t0 >=u t1 then
                        t0 = abi0.REGI_ERR_PARSE
                        mem64[stack + frame.status] = t0
                        break
                    end
                    a0 = mem64[curp + EvalCur.src]
                    t1 = mem8[a0 + t0]
                    if t1 ~= '(' then
                        t0 = abi0.REGI_ERR_PARSE
                        mem64[stack + frame.status] = t0
                        break
                    end
                    t0 += 1
                    mem64[curp + EvalCur.pos] = t0

                    // Dispatch ?observe / ?lint / ?clearance
                    a0 = mem64[stack + frame.kw_p]
                    a1 = mem64[stack + frame.kw_l]
                    addr @a2, s_kw_observe
                    a3 = 7
                    invoke _span_eq_lit
                    if r0 ~= 0 then
                        addr_stack @a0, frame.tmp_rev
                        a1 = abi0.Revision.SIZE
                        invoke mem.zero
                        addr_stack @a0, frame.tmp_rev
                        t0 = mem64[tx + store.StoreTx.base_rev_id]
                        t0 += 1
                        mem64[a0 + abi0.Revision.revision_id] = t0
                        t0 = mem64[tx + store.StoreTx.work_root_trie]
                        mem64[a0 + abi0.Revision.root_trie_ptr] = t0
                        a1 = outb
                        a2 = 0
                        invoke eval_observe_rev
                    else
                        a0 = mem64[stack + frame.kw_p]
                        a1 = mem64[stack + frame.kw_l]
                        addr @a2, s_kw_lint
                        a3 = 4
                        invoke _span_eq_lit
                        if r0 ~= 0 then
                            addr_stack @a0, frame.tmp_rev
                            a1 = abi0.Revision.SIZE
                            invoke mem.zero
                            addr_stack @a0, frame.tmp_rev
                            t0 = mem64[tx + store.StoreTx.work_root_trie]
                            mem64[a0 + abi0.Revision.root_trie_ptr] = t0
                            a1 = outb
                            a2 = 1
                            invoke eval_observe_rev
                        else
                            a0 = mem64[stack + frame.kw_p]
                            a1 = mem64[stack + frame.kw_l]
                            addr @a2, s_kw_clearance
                            a3 = 9
                            invoke _span_eq_lit
                            if r0 == 0 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.status] = t0
                                break
                            end
                            // Scan two mesh names A, B
                            a0 = curp
                            invoke _cur_skip_ws
                            a0 = curp
                            invoke _cur_scan_ident
                            mem64[stack + frame.lhs_p] = r0
                            mem64[stack + frame.lhs_l] = r1
                            a3 = r1
                            a2 = r0
                            a0 = sess
                            a1 = tx
                            invoke _eval_find_mesh
                            if r0 == 0 then
                                t0 = abi0.REGI_ERR_INVAL
                                mem64[stack + frame.status] = t0
                                break
                            end
                            mem64[stack + frame.tmp_a] = r0

                            a0 = curp
                            invoke _cur_skip_ws
                            t0 = mem64[curp + EvalCur.pos]
                            t1 = mem64[curp + EvalCur.len]
                            if t0 <u t1 then
                                a0 = mem64[curp + EvalCur.src]
                                t1 = mem8[a0 + t0]
                                if t1 == ',' then
                                    t0 += 1
                                    mem64[curp + EvalCur.pos] = t0
                                end
                            end
                            a0 = curp
                            invoke _cur_skip_ws
                            a0 = curp
                            invoke _cur_scan_ident
                            mem64[stack + frame.kw_p] = r0
                            mem64[stack + frame.kw_l] = r1
                            a3 = r1
                            a2 = r0
                            a0 = sess
                            a1 = tx
                            invoke _eval_find_mesh
                            if r0 == 0 then
                                t0 = abi0.REGI_ERR_INVAL
                                mem64[stack + frame.status] = t0
                                break
                            end
                            mem64[stack + frame.tmp_b] = r0

                            a0 = mem64[stack + frame.tmp_a]
                            addr_stack @a1, frame.inv_a
                            invoke em.mesh_compute_invariants
                            a0 = mem64[stack + frame.tmp_b]
                            addr_stack @a1, frame.inv_b
                            invoke em.mesh_compute_invariants
                            addr_stack @a0, frame.inv_a
                            addr_stack @a1, frame.inv_b
                            movi @a2, 0x3EB0C6F7A0B5ED8D
                            invoke em.mesh_check_contact
                            mem64[stack + frame.arg_v0] = r0
                            mem64[stack + frame.arg_v1] = r1

                            a0 = outb
                            a1 = mem64[stack + frame.lhs_p]
                            a2 = mem64[stack + frame.lhs_l]
                            invoke _bb_push_str
                            a0 = outb
                            addr @a1, s_obs_arrow
                            a2 = 5
                            invoke _bb_push_str
                            a0 = outb
                            a1 = mem64[stack + frame.kw_p]
                            a2 = mem64[stack + frame.kw_l]
                            invoke _bb_push_str
                            t0 = mem64[stack + frame.arg_v0]
                            a0 = outb
                            if t0 == em.CONTACT_TOUCHING then
                                addr @a1, s_obs_touch
                                a2 = 15
                            elseif t0 == em.CONTACT_OVERLAPPING then
                                addr @a1, s_obs_over
                                a2 = 18
                            else
                                addr @a1, s_obs_sep
                                a2 = 16
                            end
                            invoke _bb_push_str
                            a0 = outb
                            a1 = mem64[stack + frame.arg_v1]
                            invoke iou.bb_push_f64_short
                            a0 = outb
                            a1 = 10
                            invoke bb.push_u8
                        end
                    end

                    // Consume closing ')'
                    a0 = curp
                    invoke _cur_skip_ws
                    t0 = mem64[curp + EvalCur.pos]
                    t1 = mem64[curp + EvalCur.len]
                    if t0 <u t1 then
                        a0 = mem64[curp + EvalCur.src]
                        t1 = mem8[a0 + t0]
                        if t1 == ')' then
                            t0 += 1
                            mem64[curp + EvalCur.pos] = t0
                        else
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.status] = t0
                            break
                        end
                    else
                        t0 = abi0.REGI_ERR_PARSE
                        mem64[stack + frame.status] = t0
                        break
                    end
                else
                    // Scan leading identifier: 'units' | 'let' | <Name>
                    a0 = curp
                    invoke _cur_scan_ident
                    if r1 == 0 then
                        t0 = abi0.REGI_ERR_PARSE
                        mem64[stack + frame.status] = t0
                        break
                    end
                    mem64[stack + frame.lhs_p] = r0
                    mem64[stack + frame.lhs_l] = r1

                    // Check 'units'
                    a0 = r0
                    a1 = r1
                    addr @a2, s_kw_units
                    a3 = 5
                    invoke _span_eq_lit
                    if r0 ~= 0 then
                        a0 = curp
                        invoke _cur_skip_ws
                        a0 = curp
                        invoke _cur_scan_ident
                        mem64[stack + frame.kw_p] = r0
                        mem64[stack + frame.kw_l] = r1
                        a0 = r0
                        a1 = r1
                        addr @a2, s_kw_mm
                        a3 = 2
                        invoke _span_eq_lit
                        if r0 ~= 0 then
                            movi @t0, UNIT_MM_F64
                            mem64[sess + EvalSession.unit_scale] = t0
                        else
                            a0 = mem64[stack + frame.kw_p]
                            a1 = mem64[stack + frame.kw_l]
                            addr @a2, s_kw_cm
                            a3 = 2
                            invoke _span_eq_lit
                            if r0 ~= 0 then
                                movi @t0, UNIT_CM_F64
                                mem64[sess + EvalSession.unit_scale] = t0
                            else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_m
                                a3 = 1
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    movi @t0, UNIT_M_F64
                                    mem64[sess + EvalSession.unit_scale] = t0
                                else
                                    a0 = mem64[stack + frame.kw_p]
                                    a1 = mem64[stack + frame.kw_l]
                                    addr @a2, s_kw_in
                                    a3 = 2
                                    invoke _span_eq_lit
                                    if r0 ~= 0 then
                                        movi @t0, UNIT_IN_F64
                                        mem64[sess + EvalSession.unit_scale] = t0
                                    else
                                        t0 = abi0.REGI_ERR_PARSE
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                end
                            end
                        end
                    else
                        // Check 'let'
                        a0 = mem64[stack + frame.lhs_p]
                        a1 = mem64[stack + frame.lhs_l]
                        addr @a2, s_kw_let
                        a3 = 3
                        invoke _span_eq_lit
                        if r0 ~= 0 then
                            a0 = curp
                            invoke _cur_skip_ws
                            a0 = curp
                            invoke _cur_scan_ident
                            if r1 == 0 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.status] = t0
                                break
                            end
                            if r1 >u 31 then
                                r1 = 31
                            end
                            mem64[stack + frame.kw_p] = r0
                            mem64[stack + frame.kw_l] = r1

                            a0 = curp
                            invoke _cur_skip_ws
                            t0 = mem64[curp + EvalCur.pos]
                            t1 = mem64[curp + EvalCur.len]
                            if t0 >=u t1 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.status] = t0
                                break
                            end
                            a0 = mem64[curp + EvalCur.src]
                            t1 = mem8[a0 + t0]
                            if t1 ~= '=' then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.status] = t0
                                break
                            end
                            t0 += 1
                            mem64[curp + EvalCur.pos] = t0

                            a0 = sess
                            a1 = curp
                            invoke _eval_expr
                            if r1 ~= 0 then
                                mem64[stack + frame.status] = r1
                                break
                            end
                            mem64[stack + frame.arg_v0] = r0

                            // Store or overwrite variable in sess.vars_ptr
                            t0 = 0
                            mem64[stack + frame.tmp_a] = t0     // found ptr (0 = not found)
                            mem64[stack + frame.tmp_b] = t0     // loop index i
                            t1 = mem32[sess + EvalSession.var_count]
                            while t0 <u t1 do
                                a0 = t0
                                a0 <<= 5
                                a1 = t0
                                a1 <<= 4
                                a0 += a1
                                a1 = mem64[sess + EvalSession.vars_ptr]
                                a0 += a1
                                a1 = mem32[a0 + EvalVar.name_len]
                                a2 = mem64[stack + frame.kw_l]
                                if a1 == a2 then
                                    mem64[stack + frame.lhs_p] = a0
                                    a1 = mem64[stack + frame.kw_p]
                                    invoke mem.eq
                                    if r0 ~= 0 then
                                        a0 = mem64[stack + frame.lhs_p]
                                        mem64[stack + frame.tmp_a] = a0
                                        break
                                    end
                                end
                                t0 = mem64[stack + frame.tmp_b]
                                t0 += 1
                                mem64[stack + frame.tmp_b] = t0
                                t1 = mem32[sess + EvalSession.var_count]
                            end
                            a0 = mem64[stack + frame.tmp_a]
                            if a0 ~= 0 then
                                a1 = mem64[stack + frame.arg_v0]
                                mem64[a0 + EvalVar.val_f64] = a1
                            else
                                t0 = mem32[sess + EvalSession.var_count]
                                if t0 <u EVAL_MAX_VARS then
                                    a0 = t0
                                    a0 <<= 5
                                    a1 = t0
                                    a1 <<= 4
                                    a0 += a1
                                    a1 = mem64[sess + EvalSession.vars_ptr]
                                    a0 += a1
                                    mem64[stack + frame.tmp_a] = a0
                                    a1 = mem64[stack + frame.kw_p]
                                    a2 = mem64[stack + frame.kw_l]
                                    mem32[a0 + EvalVar.name_len] = a2:32
                                    invoke mem.copy
                                    a0 = mem64[stack + frame.tmp_a]
                                    a1 = mem64[stack + frame.arg_v0]
                                    mem64[a0 + EvalVar.val_f64] = a1
                                    t0 = mem32[sess + EvalSession.var_count]
                                    t0 += 1
                                    mem32[sess + EvalSession.var_count] = t0:32
                                end
                            end
                        else
                            // ==== Named or _local Mesh Assignment: Name = mesh_src ('|' mesh_op)* ====
                            a0 = curp
                            invoke _cur_skip_ws
                            t0 = mem64[curp + EvalCur.pos]
                            t1 = mem64[curp + EvalCur.len]
                            if t0 >=u t1 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.status] = t0
                                break
                            end
                            a0 = mem64[curp + EvalCur.src]
                            t1 = mem8[a0 + t0]
                            if t1 ~= '=' then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.status] = t0
                                break
                            end
                            t0 += 1
                            mem64[curp + EvalCur.pos] = t0

                            // Allocate fresh EditMesh struct from sess.mesh_pool
                            a0 = sess
                            a0 += EvalSession.mesh_pool
                            invoke slab.alloc
                            if r1 ~= 0 then
                                t0 = abi0.REGI_ERR_OOM
                                mem64[stack + frame.status] = t0
                                break
                            end
                            mp = r0
                            mem64[stack + frame.cur_mesh] = mp
                            // Record allocated EditMesh* for leak-free cleanup
                            t0 = mem32[sess + EvalSession.alloc_count]
                            if t0 <u EVAL_MAX_MESH_SLOTS then
                                a0 = t0
                                a0 <<= 3
                                a1 = mem64[sess + EvalSession.alloc_ptr]
                                mem64[a1 + a0] = mp
                                t0 += 1
                                mem32[sess + EvalSession.alloc_count] = t0:32
                            end
                            t0 = abi0.MESH_INTENT_SOLID
                            mem64[stack + frame.cur_intent] = t0

                            // Parse mesh_src: primitive(...) OR existing mesh ident
                            a0 = curp
                            invoke _cur_skip_ws
                            a0 = curp
                            invoke _cur_scan_ident
                            if r1 == 0 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.status] = t0
                                break
                            end
                            mem64[stack + frame.kw_p] = r0
                            mem64[stack + frame.kw_l] = r1

                            a0 = curp
                            invoke _cur_skip_ws
                            t0 = mem64[curp + EvalCur.pos]
                            t1 = mem64[curp + EvalCur.len]
                            a1 = 0
                            if t0 <u t1 then
                                a0 = mem64[curp + EvalCur.src]
                                a1 = mem8[a0 + t0]
                            end

                            if a1 == '(' then
                                // Primitive constructor call! First check string-taking load("file.glb")!
                                t0 += 1
                                mem64[curp + EvalCur.pos] = t0

                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_load
                                a3 = 4
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    t0 = mem64[curp + EvalCur.pos]
                                    t1 = mem64[curp + EvalCur.len]
                                    if t0 >=u t1 then
                                        t0 = abi0.REGI_ERR_PARSE
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    a0 = mem64[curp + EvalCur.src]
                                    a1 = mem8[a0 + t0]
                                    if a1 == '"' then
                                        t0 += 1
                                        mem64[stack + frame.tmp_a] = t0
                                        while t0 <u t1 do
                                            a2 = mem8[a0 + t0]
                                            if a2 == '"' then
                                                break
                                            end
                                            t0 += 1
                                        end
                                        if t0 >=u t1 then
                                            t0 = abi0.REGI_ERR_PARSE
                                            mem64[stack + frame.status] = t0
                                            break
                                        end
                                        a2 = t0
                                        a1 = mem64[stack + frame.tmp_a]
                                        a2 -= a1
                                        t0 += 1
                                        mem64[curp + EvalCur.pos] = t0
                                        // Consume closing ')'
                                        mem64[stack + frame.tmp_b] = a2
                                        a0 = curp
                                        invoke _cur_skip_ws
                                        t0 = mem64[curp + EvalCur.pos]
                                        t1 = mem64[curp + EvalCur.len]
                                        if t0 <u t1 then
                                            a0 = mem64[curp + EvalCur.src]
                                            a1 = mem8[a0 + t0]
                                            if a1 == ')' then
                                                t0 += 1
                                                mem64[curp + EvalCur.pos] = t0
                                            end
                                        end
                                        // Load jailed .glb strictly read-only from cwd!
                                        movi @a0, sys.AT_FDCWD
                                        a1 = mem64[curp + EvalCur.src]
                                        t0 = mem64[stack + frame.tmp_a]
                                        a1 += t0
                                        a2 = mem64[stack + frame.tmp_b]
                                        a3 = mp
                                        invoke iglb.glb_load_file_jailed
                                        if r0 ~= 0 then
                                            mem64[stack + frame.status] = r0
                                            break
                                        end
                                        // Imported real-world game meshes default to INTENT_GENERAL
                                        t0 = abi0.MESH_INTENT_GENERAL
                                        mem64[stack + frame.cur_intent] = t0
                                    else
                                        t0 = abi0.REGI_ERR_PARSE
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                else
                                t0 = 0
                                mem64[stack + frame.arg_cnt] = t0
                                mem64[stack + frame.arg_v0] = t0
                                mem64[stack + frame.arg_v1] = t0
                                mem64[stack + frame.arg_v2] = t0
                                mem64[stack + frame.arg_seg] = t0

                                repeat
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    t0 = mem64[curp + EvalCur.pos]
                                    t1 = mem64[curp + EvalCur.len]
                                    if t0 >=u t1 then
                                        t0 = abi0.REGI_ERR_PARSE
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    a0 = mem64[curp + EvalCur.src]
                                    t1 = mem8[a0 + t0]
                                    if t1 == ')' then
                                        t0 += 1
                                        mem64[curp + EvalCur.pos] = t0
                                        break
                                    end
                                    if t1 == ',' then
                                        t0 += 1
                                        mem64[curp + EvalCur.pos] = t0
                                    end

                                    // Check optional named argument prefix 'key:' (honor seg:N!)
                                    t0 = 0
                                    mem64[stack + frame.key_p] = t0
                                    mem64[stack + frame.key_l] = t0
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    t0 = mem64[curp + EvalCur.pos]
                                    mem64[stack + frame.tmp_a] = t0
                                    a0 = curp
                                    invoke _cur_scan_ident
                                    if r1 >u 0 then
                                        mem64[stack + frame.key_p] = r0
                                        mem64[stack + frame.key_l] = r1
                                        a0 = curp
                                        invoke _cur_skip_ws
                                        t0 = mem64[curp + EvalCur.pos]
                                        t1 = mem64[curp + EvalCur.len]
                                        a2 = 0
                                        if t0 <u t1 then
                                            a0 = mem64[curp + EvalCur.src]
                                            a2 = mem8[a0 + t0]
                                        end
                                        if a2 == ':' then
                                            t0 += 1
                                            mem64[curp + EvalCur.pos] = t0
                                        else
                                            // Not 'key:', rewind so _eval_expr sees the identifier!
                                            t0 = mem64[stack + frame.tmp_a]
                                            mem64[curp + EvalCur.pos] = t0
                                            t0 = 0
                                            mem64[stack + frame.key_p] = t0
                                            mem64[stack + frame.key_l] = t0
                                        end
                                    end

                                    // Check if named argument is 'seg:' (dimensionless integer clamped 6..64)
                                    a0 = mem64[stack + frame.key_p]
                                    a1 = mem64[stack + frame.key_l]
                                    addr @a2, s_kw_seg
                                    a3 = 3
                                    invoke _span_eq_lit
                                    if r0 ~= 0 then
                                        t0 = mem64[sess + EvalSession.unit_scale]
                                        mem64[stack + frame.tmp_b] = t0
                                        movi @t0, UNIT_M_F64
                                        mem64[sess + EvalSession.unit_scale] = t0
                                        a0 = sess
                                        a1 = curp
                                        invoke _eval_expr
                                        t0 = mem64[stack + frame.tmp_b]
                                        mem64[sess + EvalSession.unit_scale] = t0
                                        if r1 ~= 0 then
                                            mem64[stack + frame.status] = r1
                                            break
                                        end
                                        a0 = r0
                                        invoke fm.f64_to_i64_trunc
                                        if r0 <s 6 then
                                            r0 = 6
                                        elseif r0 >s 64 then
                                            r0 = 64
                                        end
                                        mem64[stack + frame.arg_seg] = r0
                                        t0 = mem64[stack + frame.arg_cnt]
                                    else
                                        a0 = sess
                                        a1 = curp
                                        invoke _eval_expr
                                        if r1 ~= 0 then
                                            mem64[stack + frame.status] = r1
                                            break
                                        end
                                        t0 = mem64[stack + frame.arg_cnt]
                                        if t0 == 0 then
                                            mem64[stack + frame.arg_v0] = r0
                                        elseif t0 == 1 then
                                            mem64[stack + frame.arg_v1] = r0
                                        elseif t0 == 2 then
                                            mem64[stack + frame.arg_v2] = r0
                                        end
                                        t0 += 1
                                        mem64[stack + frame.arg_cnt] = t0
                                    end
                                until t0 >u 8

                                t0 = mem64[stack + frame.status]
                                if t0 ~= 0 then
                                    break
                                end

                                // Normalize dotted primitive aliases (sdf.*, drawing.*)
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_sdf_torus
                                a3 = 9
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    addr @t0, s_kw_torus
                                    mem64[stack + frame.kw_p] = t0
                                    t0 = 5
                                    mem64[stack + frame.kw_l] = t0
                                else
                                    a0 = mem64[stack + frame.kw_p]
                                    a1 = mem64[stack + frame.kw_l]
                                    addr @a2, s_kw_sdf_ellipsoid
                                    a3 = 13
                                    invoke _span_eq_lit
                                    if r0 ~= 0 then
                                        addr @t0, s_kw_ellipsoid
                                        mem64[stack + frame.kw_p] = t0
                                        t0 = 9
                                        mem64[stack + frame.kw_l] = t0
                                    else
                                        a0 = mem64[stack + frame.kw_p]
                                        a1 = mem64[stack + frame.kw_l]
                                        addr @a2, s_kw_sdf_helix
                                        a3 = 9
                                        invoke _span_eq_lit
                                        if r0 ~= 0 then
                                            addr @t0, s_kw_helix
                                            mem64[stack + frame.kw_p] = t0
                                            t0 = 5
                                            mem64[stack + frame.kw_l] = t0
                                        else
                                            a0 = mem64[stack + frame.kw_p]
                                            a1 = mem64[stack + frame.kw_l]
                                            addr @a2, s_kw_sdf_blend_dot
                                            a3 = 9
                                            invoke _span_eq_lit
                                            if r0 ~= 0 then
                                                addr @t0, s_kw_sdf_blend
                                                mem64[stack + frame.kw_p] = t0
                                                t0 = 9
                                                mem64[stack + frame.kw_l] = t0
                                            else
                                                a0 = mem64[stack + frame.kw_p]
                                                a1 = mem64[stack + frame.kw_l]
                                                addr @a2, s_kw_drawing_ribbon
                                                a3 = 14
                                                invoke _span_eq_lit
                                                if r0 ~= 0 then
                                                    addr @t0, s_kw_stroke_ribbon
                                                    mem64[stack + frame.kw_p] = t0
                                                    t0 = 13
                                                    mem64[stack + frame.kw_l] = t0
                                                else
                                                    a0 = mem64[stack + frame.kw_p]
                                                    a1 = mem64[stack + frame.kw_l]
                                                    addr @a2, s_kw_drawing_loop
                                                    a3 = 12
                                                    invoke _span_eq_lit
                                                    if r0 ~= 0 then
                                                        addr @t0, s_kw_stroke_loop
                                                        mem64[stack + frame.kw_p] = t0
                                                        t0 = 11
                                                        mem64[stack + frame.kw_l] = t0
                                                    else
                                                        a0 = mem64[stack + frame.kw_p]
                                                        a1 = mem64[stack + frame.kw_l]
                                                        addr @a2, s_kw_drawing_fill
                                                        a3 = 12
                                                        invoke _span_eq_lit
                                                        if r0 ~= 0 then
                                                            addr @t0, s_kw_stroke_fill
                                                            mem64[stack + frame.kw_p] = t0
                                                            t0 = 11
                                                            mem64[stack + frame.kw_l] = t0
                                                        end
                                                    end
                                                end
                                            end
                                        end
                                    end
                                end

                                // Dispatch primitive constructor: box | cyl | cone | sphere | plane | sdf.* | drawing.*
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_box
                                a3 = 3
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = mp
                                    a1 = mem64[stack + frame.arg_v0]
                                    a2 = mem64[stack + frame.arg_v1]
                                    a3 = mem64[stack + frame.arg_v2]
                                    invoke em.mesh_make_box
                                else
                                    a0 = mem64[stack + frame.kw_p]
                                    a1 = mem64[stack + frame.kw_l]
                                    addr @a2, s_kw_cyl
                                    a3 = 3
                                    invoke _span_eq_lit
                                    if r0 ~= 0 then
                                        a0 = mp
                                        a1 = mem64[stack + frame.arg_v0]
                                        a2 = mem64[stack + frame.arg_v1]
                                        a3 = mem64[stack + frame.arg_seg]
                                        if a3 == 0 then
                                            a3 = 24
                                        end
                                        invoke em.mesh_make_cyl
                                    else
                                        a0 = mem64[stack + frame.kw_p]
                                        a1 = mem64[stack + frame.kw_l]
                                        addr @a2, s_kw_cone
                                        a3 = 4
                                        invoke _span_eq_lit
                                        if r0 ~= 0 then
                                            a0 = mp
                                            a1 = mem64[stack + frame.arg_v0]
                                            a2 = mem64[stack + frame.arg_v1]
                                            a3 = mem64[stack + frame.arg_seg]
                                            if a3 == 0 then
                                                a3 = 24
                                            end
                                            invoke em.mesh_make_cone
                                        else
                                            a0 = mem64[stack + frame.kw_p]
                                            a1 = mem64[stack + frame.kw_l]
                                            addr @a2, s_kw_sphere
                                            a3 = 6
                                            invoke _span_eq_lit
                                            if r0 ~= 0 then
                                                a0 = mp
                                                a1 = mem64[stack + frame.arg_v0]
                                                a2 = mem64[stack + frame.arg_seg]
                                                if a2 == 0 then
                                                    a2 = 16
                                                    a3 = 10
                                                else
                                                    a3 = a2
                                                    a3 >>= 1
                                                    if a3 <u 4 then
                                                        a3 = 4
                                                    end
                                                end
                                                invoke em.mesh_make_sphere
                                            else
                                                a0 = mem64[stack + frame.kw_p]
                                                a1 = mem64[stack + frame.kw_l]
                                                addr @a2, s_kw_plane
                                                a3 = 5
                                                invoke _span_eq_lit
                                                if r0 ~= 0 then
                                                    a0 = mp
                                                    a1 = mem64[stack + frame.arg_v0]
                                                    a2 = mem64[stack + frame.arg_v1]
                                                    invoke em.mesh_make_plane
                                                else
                                                    a0 = mem64[stack + frame.kw_p]
                                                    a1 = mem64[stack + frame.kw_l]
                                                    addr @a2, s_kw_torus
                                                    a3 = 5
                                                    invoke _span_eq_lit
                                                    if r0 ~= 0 then
                                                        a0 = mp
                                                        a1 = 0
                                                        a2 = mem64[stack + frame.arg_v0]
                                                        a3 = mem64[stack + frame.arg_v1]
                                                        a4 = 0
                                                        invoke _eval_make_sdf_prim
                                                    else
                                                        a0 = mem64[stack + frame.kw_p]
                                                        a1 = mem64[stack + frame.kw_l]
                                                        addr @a2, s_kw_ellipsoid
                                                        a3 = 9
                                                        invoke _span_eq_lit
                                                        if r0 ~= 0 then
                                                            a0 = mp
                                                            a1 = 1
                                                            a2 = mem64[stack + frame.arg_v0]
                                                            a3 = mem64[stack + frame.arg_v1]
                                                            a4 = mem64[stack + frame.arg_v2]
                                                            invoke _eval_make_sdf_prim
                                                        else
                                                            a0 = mem64[stack + frame.kw_p]
                                                            a1 = mem64[stack + frame.kw_l]
                                                            addr @a2, s_kw_helix
                                                            a3 = 5
                                                            invoke _span_eq_lit
                                                            if r0 ~= 0 then
                                                                a0 = mp
                                                                a1 = 2
                                                                a2 = mem64[stack + frame.arg_v0]
                                                                a3 = mem64[stack + frame.arg_v1]
                                                                a4 = mem64[stack + frame.arg_v2]
                                                                invoke _eval_make_sdf_prim
                                                            else
                                                                a0 = mem64[stack + frame.kw_p]
                                                                a1 = mem64[stack + frame.kw_l]
                                                                addr @a2, s_kw_sdf_blend
                                                                a3 = 9
                                                                invoke _span_eq_lit
                                                                if r0 ~= 0 then
                                                                    a0 = mp
                                                                    a1 = 3
                                                                    a2 = mem64[stack + frame.arg_v0]
                                                                    a3 = mem64[stack + frame.arg_v1]
                                                                    a4 = mem64[stack + frame.arg_v2]
                                                                    invoke _eval_make_sdf_prim
                                                                else
                                                                    a0 = mem64[stack + frame.kw_p]
                                                                    a1 = mem64[stack + frame.kw_l]
                                                                    addr @a2, s_kw_qef_box
                                                                    a3 = 7
                                                                    invoke _span_eq_lit
                                                                    if r0 ~= 0 then
                                                                        a0 = mp
                                                                        a1 = 4
                                                                        a2 = mem64[stack + frame.arg_v0]
                                                                        a3 = mem64[stack + frame.arg_v1]
                                                                        a4 = mem64[stack + frame.arg_v2]
                                                                        invoke _eval_make_sdf_prim
                                                                    else
                                                                        a0 = mem64[stack + frame.kw_p]
                                                                        a1 = mem64[stack + frame.kw_l]
                                                                        addr @a2, s_kw_stroke_ribbon
                                                                        a3 = 13
                                                                        invoke _span_eq_lit
                                                                        if r0 ~= 0 then
                                                                            a0 = mp
                                                                            a1 = 0
                                                                            a2 = mem64[stack + frame.arg_v0]
                                                                            a3 = mem64[stack + frame.arg_v1]
                                                                            a4 = mem64[stack + frame.arg_v2]
                                                                            invoke _eval_make_m7_prim
                                                                        else
                                                                            a0 = mem64[stack + frame.kw_p]
                                                                            a1 = mem64[stack + frame.kw_l]
                                                                            addr @a2, s_kw_stroke_loop
                                                                            a3 = 11
                                                                            invoke _span_eq_lit
                                                                            if r0 ~= 0 then
                                                                                a0 = mp
                                                                                a1 = 1
                                                                                a2 = mem64[stack + frame.arg_v0]
                                                                                a3 = mem64[stack + frame.arg_v1]
                                                                                a4 = mem64[stack + frame.arg_v2]
                                                                                invoke _eval_make_m7_prim
                                                                            else
                                                                                a0 = mem64[stack + frame.kw_p]
                                                                                a1 = mem64[stack + frame.kw_l]
                                                                                addr @a2, s_kw_cloth_drape
                                                                                a3 = 11
                                                                                invoke _span_eq_lit
                                                                                if r0 ~= 0 then
                                                                                    a0 = mp
                                                                                    a1 = 2
                                                                                    a2 = mem64[stack + frame.arg_v0]
                                                                                    a3 = mem64[stack + frame.arg_v1]
                                                                                    a4 = mem64[stack + frame.arg_v2]
                                                                                    invoke _eval_make_m7_prim
                                                                                else
                                                                                    a0 = mem64[stack + frame.kw_p]
                                                                                    a1 = mem64[stack + frame.kw_l]
                                                                                    addr @a2, s_kw_stroke_fill
                                                                                    a3 = 11
                                                                                    invoke _span_eq_lit
                                                                                    if r0 ~= 0 then
                                                                                        a0 = mp
                                                                                        a1 = 3
                                                                                        a2 = mem64[stack + frame.arg_v0]
                                                                                        a3 = mem64[stack + frame.arg_v1]
                                                                                        a4 = 0
                                                                                        invoke _eval_make_m7_prim
                                                                                    else
                                                                                        t0 = abi0.REGI_ERR_PARSE
                                                                                        mem64[stack + frame.status] = t0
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
                                    end
                                end
                                end
                            else
                                // Clone an existing named or _local mesh!
                                a0 = sess
                                a1 = tx
                                a2 = mem64[stack + frame.kw_p]
                                a3 = mem64[stack + frame.kw_l]
                                invoke _eval_find_mesh
                                if r0 == 0 then
                                    t0 = abi0.REGI_ERR_INVAL
                                    mem64[stack + frame.status] = t0
                                    break
                                end
                                a1 = r0
                                a0 = mp
                                invoke em.mesh_clone
                            end

                            // ==== Pipeline Operator Loop: ('|' op(...))* ====
                            repeat
                                a0 = curp
                                invoke _cur_skip_ws
                                t0 = mem64[curp + EvalCur.pos]
                                t1 = mem64[curp + EvalCur.len]
                                if t0 >=u t1 then
                                    break
                                end
                                a0 = mem64[curp + EvalCur.src]
                                t1 = mem8[a0 + t0]
                                if t1 ~= '|' then
                                    break
                                end
                                t0 += 1
                                mem64[curp + EvalCur.pos] = t0

                                a0 = curp
                                invoke _cur_skip_ws
                                a0 = curp
                                invoke _cur_scan_ident
                                if r1 == 0 then
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.status] = t0
                                    break
                                end
                                mem64[stack + frame.kw_p] = r0
                                mem64[stack + frame.kw_l] = r1

                                // Strip optional "mod." prefix so mod.mirror/mod.subsurf/mod.twist/... dispatch seamlessly!
                                if r1 >u 4 then
                                    t0 = mem8[r0 + 0]
                                    if t0 == 'm' then
                                        t0 = mem8[r0 + 1]
                                        if t0 == 'o' then
                                            t0 = mem8[r0 + 2]
                                            if t0 == 'd' then
                                                t0 = mem8[r0 + 3]
                                                if t0 == '.' then
                                                    r0 += 4
                                                    r1 -= 4
                                                    mem64[stack + frame.kw_p] = r0
                                                    mem64[stack + frame.kw_l] = r1
                                                end
                                            end
                                        end
                                    end
                                end

                                // Expect '('
                                a0 = curp
                                invoke _cur_skip_ws
                                t0 = mem64[curp + EvalCur.pos]
                                t1 = mem64[curp + EvalCur.len]
                                if t0 >=u t1 then
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.status] = t0
                                    break
                                end
                                a0 = mem64[curp + EvalCur.src]
                                t1 = mem8[a0 + t0]
                                if t1 ~= '(' then
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.status] = t0
                                    break
                                end
                                t0 += 1
                                mem64[curp + EvalCur.pos] = t0

                                // Check CSG / modeling ops: cut | union | intersect | bevel | shell
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_cut
                                a3 = 3
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    t0 = csg.CSG_CUT
                                    mem64[stack + frame.tmp_b] = t0
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    a0 = curp
                                    invoke _cur_scan_ident
                                    a3 = r1
                                    a2 = r0
                                    a0 = sess
                                    a1 = tx
                                    invoke _eval_find_mesh
                                    if r0 == 0 then
                                        t0 = abi0.REGI_ERR_INVAL
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    a1 = r0
                                    a0 = mp
                                    a2 = mem64[stack + frame.tmp_b]
                                    addr_stack @a3, frame.tmp_mesh
                                    invoke csg.csg_boolean
                                    a0 = mp
                                    invoke em.mesh_free
                                    a0 = mp
                                    addr_stack @a1, frame.tmp_mesh
                                    a2 = abi0.EditMesh.SIZE
                                    invoke mem.copy
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_union
                                a3 = 5
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    a0 = curp
                                    invoke _cur_scan_ident
                                    a3 = r1
                                    a2 = r0
                                    a0 = sess
                                    a1 = tx
                                    invoke _eval_find_mesh
                                    if r0 == 0 then
                                        t0 = abi0.REGI_ERR_INVAL
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    a1 = r0
                                    a0 = mp
                                    a2 = csg.CSG_UNION
                                    addr_stack @a3, frame.tmp_mesh
                                    invoke csg.csg_boolean
                                    a0 = mp
                                    invoke em.mesh_free
                                    a0 = mp
                                    addr_stack @a1, frame.tmp_mesh
                                    a2 = abi0.EditMesh.SIZE
                                    invoke mem.copy
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_intersect
                                a3 = 9
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    a0 = curp
                                    invoke _cur_scan_ident
                                    a3 = r1
                                    a2 = r0
                                    a0 = sess
                                    a1 = tx
                                    invoke _eval_find_mesh
                                    if r0 == 0 then
                                        t0 = abi0.REGI_ERR_INVAL
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    a1 = r0
                                    a0 = mp
                                    a2 = csg.CSG_INTERSECT
                                    addr_stack @a3, frame.tmp_mesh
                                    invoke csg.csg_boolean
                                    a0 = mp
                                    invoke em.mesh_free
                                    a0 = mp
                                    addr_stack @a1, frame.tmp_mesh
                                    a2 = abi0.EditMesh.SIZE
                                    invoke mem.copy
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_bevel
                                a3 = 5
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        mem64[stack + frame.status] = r1
                                        break
                                    end
                                    a1 = r0
                                    a0 = mp
                                    addr_stack @a2, frame.tmp_mesh
                                    invoke csg.mesh_bevel
                                    a0 = mp
                                    invoke em.mesh_free
                                    a0 = mp
                                    addr_stack @a1, frame.tmp_mesh
                                    a2 = abi0.EditMesh.SIZE
                                    invoke mem.copy
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_shell
                                a3 = 5
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        mem64[stack + frame.status] = r1
                                        break
                                    end
                                    a1 = r0
                                    a0 = mp
                                    addr_stack @a2, frame.tmp_mesh
                                    invoke csg.mesh_shell
                                    a0 = mp
                                    invoke em.mesh_free
                                    a0 = mp
                                    addr_stack @a1, frame.tmp_mesh
                                    a2 = abi0.EditMesh.SIZE
                                    invoke mem.copy
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_mirror
                                a3 = 6
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = mods.MOD_MIRROR
                                    a1 = mp
                                    a2 = 0
                                    a3 = 0
                                    a4 = 1
                                    invoke mods.mod_apply_mesh
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_subsurf
                                a3 = 7
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = mods.MOD_SUBSURF
                                    a1 = mp
                                    a2 = 0
                                    a3 = 0
                                    a4 = 0
                                    invoke mods.mod_apply_mesh
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_twist
                                a3 = 5
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        mem64[stack + frame.status] = r1
                                        break
                                    end
                                    a2 = r0
                                    a0 = mods.MOD_TWIST
                                    a1 = mp
                                    a3 = 0
                                    a4 = 0
                                    invoke mods.mod_apply_mesh
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_taper
                                a3 = 5
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        mem64[stack + frame.status] = r1
                                        break
                                    end
                                    a2 = r0
                                    a0 = mods.MOD_TAPER
                                    a1 = mp
                                    a3 = 0
                                    a4 = 0
                                    invoke mods.mod_apply_mesh
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_wave
                                a3 = 4
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        mem64[stack + frame.status] = r1
                                        break
                                    end
                                    a2 = r0
                                    a0 = mods.MOD_WAVE
                                    a1 = mp
                                    a3 = 0
                                    a4 = 0
                                    invoke mods.mod_apply_mesh
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_stretch
                                a3 = 7
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        mem64[stack + frame.status] = r1
                                        break
                                    end
                                    a2 = r0
                                    a0 = mods.MOD_STRETCH
                                    a1 = mp
                                    a3 = 0
                                    a4 = 0
                                    invoke mods.mod_apply_mesh
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_array
                                a3 = 5
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        mem64[stack + frame.status] = r1
                                        break
                                    end
                                    a0 = r0
                                    invoke fm.f64_to_i64_trunc
                                    mem64[stack + frame.tmp_a] = r0
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    t0 = mem64[curp + EvalCur.pos]
                                    t1 = mem64[curp + EvalCur.len]
                                    if t0 <u t1 then
                                        a0 = mem64[curp + EvalCur.src]
                                        t1 = mem8[a0 + t0]
                                        if t1 == ',' then
                                            t0 += 1
                                            mem64[curp + EvalCur.pos] = t0
                                        end
                                    end
                                    a0 = sess
                                    a1 = curp
                                    invoke _eval_expr
                                    if r1 ~= 0 then
                                        mem64[stack + frame.status] = r1
                                        break
                                    end
                                    a2 = r0
                                    a0 = mods.MOD_ARRAY
                                    a1 = mp
                                    a3 = 0
                                    a4 = mem64[stack + frame.tmp_a]
                                    invoke mods.mod_apply_mesh
                                else
                                a0 = sess
                                a1 = curp
                                a2 = mp
                                a3 = mem64[stack + frame.kw_p]
                                a4 = mem64[stack + frame.kw_l]
                                invoke _eval_try_m5_op
                                if r0 == 0 then
                                    // M5 op succeeded!
                                elseif r0 <s 0 then
                                    mem64[stack + frame.status] = r0
                                    break
                                else
                                // Check ident-taking ops: attach / on / align / mat / mesh_intent
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_attach
                                a3 = 6
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    a0 = curp
                                    invoke _cur_scan_ident
                                    a3 = r1
                                    a2 = r0
                                    a0 = sess
                                    a1 = tx
                                    invoke _eval_find_mesh
                                    if r0 == 0 then
                                        t0 = abi0.REGI_ERR_INVAL
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    mem64[stack + frame.tmp_a] = r0         // parent *EditMesh
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    t0 = mem64[curp + EvalCur.pos]
                                    t1 = mem64[curp + EvalCur.len]
                                    if t0 <u t1 then
                                        a0 = mem64[curp + EvalCur.src]
                                        a1 = mem8[a0 + t0]
                                        if a1 == ',' then
                                            t0 += 1
                                            mem64[curp + EvalCur.pos] = t0
                                        end
                                    end
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    t0 = mem64[curp + EvalCur.pos]
                                    t1 = mem64[curp + EvalCur.len]
                                    if t0 >=u t1 then
                                        t0 = abi0.REGI_ERR_PARSE
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    a0 = mem64[curp + EvalCur.src]
                                    a1 = mem8[a0 + t0]
                                    if a1 ~= '"' then
                                        t0 = abi0.REGI_ERR_PARSE
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    t0 += 1
                                    mem64[stack + frame.tmp_b] = t0         // bone_name start
                                    while t0 <u t1 do
                                        a2 = mem8[a0 + t0]
                                        if a2 == '"' then
                                            break
                                        end
                                        t0 += 1
                                    end
                                    if t0 >=u t1 then
                                        t0 = abi0.REGI_ERR_PARSE
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    a3 = t0
                                    a2 = mem64[stack + frame.tmp_b]
                                    a3 -= a2                                // bone_name len
                                    t0 += 1
                                    mem64[curp + EvalCur.pos] = t0
                                    a2 = mem64[curp + EvalCur.src]
                                    t0 = mem64[stack + frame.tmp_b]
                                    a2 += t0
                                    a0 = mp
                                    a1 = mem64[stack + frame.tmp_a]
                                    invoke aglb.glb_attach_to_bone
                                    if r0 ~= 0 then
                                        mem64[stack + frame.status] = r0
                                        break
                                    end
                                else
                                a0 = mem64[stack + frame.kw_p]
                                a1 = mem64[stack + frame.kw_l]
                                addr @a2, s_kw_on
                                a3 = 2
                                invoke _span_eq_lit
                                if r0 ~= 0 then
                                    a0 = curp
                                    invoke _cur_skip_ws
                                    a0 = curp
                                    invoke _cur_scan_ident
                                    a3 = r1
                                    a2 = r0
                                    a0 = sess
                                    a1 = tx
                                    invoke _eval_find_mesh
                                    if r0 == 0 then
                                        t0 = abi0.REGI_ERR_INVAL
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                    a1 = r0
                                    a0 = mp
                                    invoke em.mesh_on
                                else
                                    a0 = mem64[stack + frame.kw_p]
                                    a1 = mem64[stack + frame.kw_l]
                                    addr @a2, s_kw_align
                                    a3 = 5
                                    invoke _span_eq_lit
                                    if r0 ~= 0 then
                                        a0 = curp
                                        invoke _cur_skip_ws
                                        a0 = curp
                                        invoke _cur_scan_ident
                                        a3 = r1
                                        a2 = r0
                                        a0 = sess
                                        a1 = tx
                                        invoke _eval_find_mesh
                                        if r0 == 0 then
                                            t0 = abi0.REGI_ERR_INVAL
                                            mem64[stack + frame.status] = t0
                                            break
                                        end
                                        mem64[stack + frame.tmp_a] = r0
                                        t0 = em.ALIGN_X | em.ALIGN_Y
                                        mem64[stack + frame.arg_v0] = t0

                                        // Optional 2nd arg: , axis:x|y|z|xy|xyz (or bare x|y|z|xy|xyz)
                                        a0 = curp
                                        invoke _cur_skip_ws
                                        t0 = mem64[curp + EvalCur.pos]
                                        t1 = mem64[curp + EvalCur.len]
                                        if t0 <u t1 then
                                            a0 = mem64[curp + EvalCur.src]
                                            a1 = mem8[a0 + t0]
                                            if a1 == ',' then
                                                t0 += 1
                                                mem64[curp + EvalCur.pos] = t0
                                                a0 = curp
                                                invoke _cur_skip_ws
                                                a0 = curp
                                                invoke _cur_scan_ident
                                                if r1 >u 0 then
                                                    mem64[stack + frame.key_p] = r0
                                                    mem64[stack + frame.key_l] = r1
                                                    a0 = curp
                                                    invoke _cur_skip_ws
                                                    t0 = mem64[curp + EvalCur.pos]
                                                    t1 = mem64[curp + EvalCur.len]
                                                    a2 = 0
                                                    if t0 <u t1 then
                                                        a0 = mem64[curp + EvalCur.src]
                                                        a2 = mem8[a0 + t0]
                                                    end
                                                    if a2 == ':' then
                                                        t0 += 1
                                                        mem64[curp + EvalCur.pos] = t0
                                                        a0 = curp
                                                        invoke _cur_skip_ws
                                                        a0 = curp
                                                        invoke _cur_scan_ident
                                                        mem64[stack + frame.key_p] = r0
                                                        mem64[stack + frame.key_l] = r1
                                                    end
                                                    a0 = mem64[stack + frame.key_p]
                                                    a1 = mem64[stack + frame.key_l]
                                                    t0 = 0
                                                    t1 = 0
                                                    while t0 <u a1 do
                                                        a2 = mem8[a0 + t0]
                                                        if a2 == 'x' then
                                                            t1 |= em.ALIGN_X
                                                        elseif a2 == 'X' then
                                                            t1 |= em.ALIGN_X
                                                        elseif a2 == 'y' then
                                                            t1 |= em.ALIGN_Y
                                                        elseif a2 == 'Y' then
                                                            t1 |= em.ALIGN_Y
                                                        elseif a2 == 'z' then
                                                            t1 |= em.ALIGN_Z
                                                        elseif a2 == 'Z' then
                                                            t1 |= em.ALIGN_Z
                                                        end
                                                        t0 += 1
                                                    end
                                                    if t1 ~= 0 then
                                                        mem64[stack + frame.arg_v0] = t1
                                                    end
                                                end
                                            end
                                        end

                                        a0 = mp
                                        a1 = mem64[stack + frame.tmp_a]
                                        a2 = mem64[stack + frame.arg_v0]
                                        invoke em.mesh_align
                                    else
                                        a0 = mem64[stack + frame.kw_p]
                                        a1 = mem64[stack + frame.kw_l]
                                        addr @a2, s_kw_intent
                                        a3 = 11
                                        invoke _span_eq_lit
                                        if r0 ~= 0 then
                                            a0 = curp
                                            invoke _cur_skip_ws
                                            a0 = curp
                                            invoke _cur_scan_ident
                                            mem64[stack + frame.tmp_a] = r0
                                            mem64[stack + frame.tmp_b] = r1
                                            a0 = r0
                                            a1 = r1
                                            addr @a2, s_kw_solid
                                            a3 = 5
                                            invoke _span_eq_lit
                                            if r0 ~= 0 then
                                                t0 = abi0.MESH_INTENT_SOLID
                                                mem64[stack + frame.cur_intent] = t0
                                            else
                                                a0 = mem64[stack + frame.tmp_a]
                                                a1 = mem64[stack + frame.tmp_b]
                                                addr @a2, s_kw_surface
                                                a3 = 7
                                                invoke _span_eq_lit
                                                if r0 ~= 0 then
                                                    t0 = abi0.MESH_INTENT_SURFACE
                                                    mem64[stack + frame.cur_intent] = t0
                                                else
                                                    t0 = abi0.MESH_INTENT_GENERAL
                                                    mem64[stack + frame.cur_intent] = t0
                                                end
                                            end
                                        else
                                            a0 = mem64[stack + frame.kw_p]
                                            a1 = mem64[stack + frame.kw_l]
                                            addr @a2, s_kw_mat
                                            a3 = 3
                                            invoke _span_eq_lit
                                            if r0 ~= 0 then
                                                // mat(terracotta|clay|steel|brass|copper|gold|slate|oak|red|green|blue|white|black|gray|aluminum) or mat("#RRGGBB")
                                                a0 = curp
                                                invoke _cur_skip_ws
                                                t0 = mem64[curp + EvalCur.pos]
                                                t1 = mem64[curp + EvalCur.len]
                                                if t0 <u t1 then
                                                    a0 = mem64[curp + EvalCur.src]
                                                    t1 = mem8[a0 + t0]
                                                    if t1 == '"' then
                                                        t0 += 1
                                                        mem64[curp + EvalCur.pos] = t0
                                                    end
                                                end
                                                // Default fallback color (LE ABGR)
                                                movi @t0, em.DEFAULT_MAT_RGBA
                                                mem64[stack + frame.arg_v0] = t0

                                                // Check for "#RRGGBB" hex color literal
                                                t0 = mem64[curp + EvalCur.pos]
                                                t1 = mem64[curp + EvalCur.len]
                                                a1 = 0
                                                if t0 <u t1 then
                                                    a0 = mem64[curp + EvalCur.src]
                                                    a1 = mem8[a0 + t0]
                                                end
                                                if a1 == '#' then
                                                    a2 = t0
                                                    a2 += 7
                                                    if a2 >u t1 then
                                                        t0 = abi0.REGI_ERR_PARSE
                                                        mem64[stack + frame.status] = t0
                                                        break
                                                    end
                                                    // Parse 6 hex nibbles into R, G, B -> LE ABGR (0xFF000000 | (B<<16) | (G<<8) | R)
                                                    a0 = mem64[curp + EvalCur.src]
                                                    a0 += t0
                                                    a0 += 1
                                                    a1 = 0          // idx 0..5
                                                    a2 = 0          // packed 24-bit 0x00RRGGBB
                                                    a3 = 0          // bad flag
                                                    while a1 <u 6 do
                                                        t1 = mem8[a0 + a1]
                                                        if t1 >=u '0' then
                                                            if t1 <=u '9' then
                                                                t1 -= '0'
                                                            elseif t1 >=u 'A' then
                                                                if t1 <=u 'F' then
                                                                    t1 -= 55
                                                                elseif t1 >=u 'a' then
                                                                    if t1 <=u 'f' then
                                                                        t1 -= 87
                                                                    else
                                                                        a3 = 1
                                                                        break
                                                                    end
                                                                else
                                                                    a3 = 1
                                                                    break
                                                                end
                                                            else
                                                                a3 = 1
                                                                break
                                                            end
                                                        else
                                                            a3 = 1
                                                            break
                                                        end
                                                        a2 <<= 4
                                                        a2 |= t1
                                                        a1 += 1
                                                    end
                                                    if a3 ~= 0 then
                                                        t0 = abi0.REGI_ERR_PARSE
                                                        mem64[stack + frame.status] = t0
                                                        break
                                                    end
                                                    t0 += 7
                                                    mem64[curp + EvalCur.pos] = t0
                                                    // Convert 0x00RRGGBB in a2 -> 0xFFBBGGRR
                                                    t0 = a2
                                                    t0 >>= 16
                                                    t0 &= 0xFF              // R
                                                    t1 = a2
                                                    t1 &= 0xFF00            // G << 8
                                                    t0 |= t1
                                                    t1 = a2
                                                    t1 &= 0xFF
                                                    t1 <<= 16               // B << 16
                                                    t0 |= t1
                                                    movi @t1, 0xFF000000
                                                    t0 |= t1
                                                    mem64[stack + frame.arg_v0] = t0
                                                else
                                                a0 = curp
                                                invoke _cur_scan_ident
                                                mem64[stack + frame.tmp_a] = r0
                                                mem64[stack + frame.tmp_b] = r1

                                                a0 = r0
                                                a1 = r1
                                                addr @a2, s_col_terracotta
                                                a3 = 10
                                                invoke _span_eq_lit
                                                if r0 ~= 0 then
                                                    movi @t0, 0xFF5A78DC
                                                    mem64[stack + frame.arg_v0] = t0
                                                else
                                                    a0 = mem64[stack + frame.tmp_a]
                                                    a1 = mem64[stack + frame.tmp_b]
                                                    addr @a2, s_col_steel
                                                    a3 = 5
                                                    invoke _span_eq_lit
                                                    if r0 ~= 0 then
                                                        movi @t0, 0xFFAAA098
                                                        mem64[stack + frame.arg_v0] = t0
                                                    else
                                                        a0 = mem64[stack + frame.tmp_a]
                                                        a1 = mem64[stack + frame.tmp_b]
                                                        addr @a2, s_col_brass
                                                        a3 = 5
                                                        invoke _span_eq_lit
                                                        if r0 ~= 0 then
                                                            movi @t0, 0xFF50B8D8
                                                            mem64[stack + frame.arg_v0] = t0
                                                        else
                                                            a0 = mem64[stack + frame.tmp_a]
                                                            a1 = mem64[stack + frame.tmp_b]
                                                            addr @a2, s_col_red
                                                            a3 = 3
                                                            invoke _span_eq_lit
                                                            if r0 ~= 0 then
                                                                movi @t0, 0xFF4040D8
                                                                mem64[stack + frame.arg_v0] = t0
                                                            else
                                                                a0 = mem64[stack + frame.tmp_a]
                                                                a1 = mem64[stack + frame.tmp_b]
                                                                addr @a2, s_col_green
                                                                a3 = 5
                                                                invoke _span_eq_lit
                                                                if r0 ~= 0 then
                                                                    movi @t0, 0xFF58B058
                                                                    mem64[stack + frame.arg_v0] = t0
                                                                else
                                                                    a0 = mem64[stack + frame.tmp_a]
                                                                    a1 = mem64[stack + frame.tmp_b]
                                                                    addr @a2, s_col_blue
                                                                    a3 = 4
                                                                    invoke _span_eq_lit
                                                                    if r0 ~= 0 then
                                                                        movi @t0, 0xFFD88848
                                                                        mem64[stack + frame.arg_v0] = t0
                                                                    else
                                                                        a0 = mem64[stack + frame.tmp_a]
                                                                        a1 = mem64[stack + frame.tmp_b]
                                                                        addr @a2, s_col_copper
                                                                        a3 = 6
                                                                        invoke _span_eq_lit
                                                                        if r0 ~= 0 then
                                                                            movi @t0, 0xFF4478D8
                                                                            mem64[stack + frame.arg_v0] = t0
                                                                        else
                                                                            a0 = mem64[stack + frame.tmp_a]
                                                                            a1 = mem64[stack + frame.tmp_b]
                                                                            addr @a2, s_col_gold
                                                                            a3 = 4
                                                                            invoke _span_eq_lit
                                                                            if r0 ~= 0 then
                                                                                movi @t0, 0xFF38C4EC
                                                                                mem64[stack + frame.arg_v0] = t0
                                                                            else
                                                                                a0 = mem64[stack + frame.tmp_a]
                                                                                a1 = mem64[stack + frame.tmp_b]
                                                                                addr @a2, s_col_clay
                                                                                a3 = 4
                                                                                invoke _span_eq_lit
                                                                                if r0 ~= 0 then
                                                                                    movi @t0, 0xFFA8B8C8
                                                                                    mem64[stack + frame.arg_v0] = t0
                                                                                else
                                                                                    a0 = mem64[stack + frame.tmp_a]
                                                                                    a1 = mem64[stack + frame.tmp_b]
                                                                                    addr @a2, s_col_slate
                                                                                    a3 = 5
                                                                                    invoke _span_eq_lit
                                                                                    if r0 ~= 0 then
                                                                                        movi @t0, 0xFF726458
                                                                                        mem64[stack + frame.arg_v0] = t0
                                                                                    else
                                                                                        a0 = mem64[stack + frame.tmp_a]
                                                                                        a1 = mem64[stack + frame.tmp_b]
                                                                                        addr @a2, s_col_oak
                                                                                        a3 = 3
                                                                                        invoke _span_eq_lit
                                                                                        if r0 ~= 0 then
                                                                                            movi @t0, 0xFF4878A8
                                                                                            mem64[stack + frame.arg_v0] = t0
                                                                                        else
                                                                                            a0 = mem64[stack + frame.tmp_a]
                                                                                            a1 = mem64[stack + frame.tmp_b]
                                                                                            addr @a2, s_col_white
                                                                                            a3 = 5
                                                                                            invoke _span_eq_lit
                                                                                            if r0 ~= 0 then
                                                                                                movi @t0, 0xFFFFFFFF
                                                                                                mem64[stack + frame.arg_v0] = t0
                                                                                            else
                                                                                                a0 = mem64[stack + frame.tmp_a]
                                                                                                a1 = mem64[stack + frame.tmp_b]
                                                                                                addr @a2, s_col_black
                                                                                                a3 = 5
                                                                                                invoke _span_eq_lit
                                                                                                if r0 ~= 0 then
                                                                                                    movi @t0, 0xFF181818
                                                                                                    mem64[stack + frame.arg_v0] = t0
                                                                                                else
                                                                                                    a0 = mem64[stack + frame.tmp_a]
                                                                                                    a1 = mem64[stack + frame.tmp_b]
                                                                                                    addr @a2, s_col_gray
                                                                                                    a3 = 4
                                                                                                    invoke _span_eq_lit
                                                                                                    if r0 ~= 0 then
                                                                                                        movi @t0, 0xFF808080
                                                                                                        mem64[stack + frame.arg_v0] = t0
                                                                                                    else
                                                                                                        a0 = mem64[stack + frame.tmp_a]
                                                                                                        a1 = mem64[stack + frame.tmp_b]
                                                                                                        addr @a2, s_col_aluminum
                                                                                                        a3 = 8
                                                                                                        invoke _span_eq_lit
                                                                                                        if r0 ~= 0 then
                                                                                                            movi @t0, 0xFFD8D4D0
                                                                                                            mem64[stack + frame.arg_v0] = t0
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
                                                        end
                                                    end
                                                end
                                                end
                                                t0 = mem64[stack + frame.arg_v0]
                                                mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
                                                // Consume optional closing quote
                                                t0 = mem64[curp + EvalCur.pos]
                                                t1 = mem64[curp + EvalCur.len]
                                                if t0 <u t1 then
                                                    a0 = mem64[curp + EvalCur.src]
                                                    t1 = mem8[a0 + t0]
                                                    if t1 == '"' then
                                                        t0 += 1
                                                        mem64[curp + EvalCur.pos] = t0
                                                    end
                                                end
                                            else
                                                // Numeric 3-tuple op: move((x,y,z)) | rot((x,y,z)) | scale((x,y,z)) or scale(s)
                                                a0 = curp
                                                invoke _cur_skip_ws
                                                t0 = mem64[curp + EvalCur.pos]
                                                t1 = mem64[curp + EvalCur.len]
                                                if t0 >=u t1 then
                                                    t0 = abi0.REGI_ERR_PARSE
                                                    mem64[stack + frame.status] = t0
                                                    break
                                                end
                                                a0 = mem64[curp + EvalCur.src]
                                                t1 = mem8[a0 + t0]
                                                t0 = 0
                                                mem64[stack + frame.tmp_a] = t0     // nested tuple flag
                                                if t1 == '(' then
                                                    t0 = mem64[curp + EvalCur.pos]
                                                    t0 += 1
                                                    mem64[curp + EvalCur.pos] = t0
                                                    t0 = 1
                                                    mem64[stack + frame.tmp_a] = t0
                                                end

                                                // Save and temporarily force unit_scale=1.0 for rot/scale if needed
                                                t0 = mem64[sess + EvalSession.unit_scale]
                                                mem64[stack + frame.tmp_b] = t0
                                                a0 = mem64[stack + frame.kw_p]
                                                a1 = mem64[stack + frame.kw_l]
                                                addr @a2, s_kw_move
                                                a3 = 4
                                                invoke _span_eq_lit
                                                if r0 == 0 then
                                                    movi @t0, UNIT_M_F64
                                                    mem64[sess + EvalSession.unit_scale] = t0
                                                end

                                                t0 = 0
                                                mem64[stack + frame.arg_cnt] = t0
                                                mem64[stack + frame.arg_v0] = t0
                                                mem64[stack + frame.arg_v1] = t0
                                                mem64[stack + frame.arg_v2] = t0
                                                repeat
                                                    a0 = curp
                                                    invoke _cur_skip_ws
                                                    t0 = mem64[curp + EvalCur.pos]
                                                    t1 = mem64[curp + EvalCur.len]
                                                    if t0 >=u t1 then
                                                        t0 = abi0.REGI_ERR_PARSE
                                                        mem64[stack + frame.status] = t0
                                                        break
                                                    end
                                                    a0 = mem64[curp + EvalCur.src]
                                                    t1 = mem8[a0 + t0]
                                                    if t1 == ')' then
                                                        break
                                                    end
                                                    if t1 == ',' then
                                                        t0 += 1
                                                        mem64[curp + EvalCur.pos] = t0
                                                    end
                                                    a0 = sess
                                                    a1 = curp
                                                    invoke _eval_expr
                                                    if r1 ~= 0 then
                                                        mem64[stack + frame.status] = r1
                                                        break
                                                    end
                                                    t0 = mem64[stack + frame.arg_cnt]
                                                    if t0 == 0 then
                                                        mem64[stack + frame.arg_v0] = r0
                                                    elseif t0 == 1 then
                                                        mem64[stack + frame.arg_v1] = r0
                                                    elseif t0 == 2 then
                                                        mem64[stack + frame.arg_v2] = r0
                                                    end
                                                    t0 += 1
                                                    mem64[stack + frame.arg_cnt] = t0
                                                until t0 >=u 3

                                                // Restore session unit_scale
                                                t0 = mem64[stack + frame.tmp_b]
                                                mem64[sess + EvalSession.unit_scale] = t0

                                                // Consume inner tuple ')' if opened
                                                t0 = mem64[stack + frame.tmp_a]
                                                if t0 ~= 0 then
                                                    a0 = curp
                                                    invoke _cur_skip_ws
                                                    t0 = mem64[curp + EvalCur.pos]
                                                    t1 = mem64[curp + EvalCur.len]
                                                    if t0 <u t1 then
                                                        a0 = mem64[curp + EvalCur.src]
                                                        t1 = mem8[a0 + t0]
                                                        if t1 == ')' then
                                                            t0 += 1
                                                            mem64[curp + EvalCur.pos] = t0
                                                        end
                                                    end
                                                end

                                                t0 = mem64[stack + frame.status]
                                                if t0 ~= 0 then
                                                    break
                                                end

                                                a0 = mem64[stack + frame.kw_p]
                                                a1 = mem64[stack + frame.kw_l]
                                                addr @a2, s_kw_move
                                                a3 = 4
                                                invoke _span_eq_lit
                                                if r0 ~= 0 then
                                                    a0 = mp
                                                    a1 = mem64[stack + frame.arg_v0]
                                                    a2 = mem64[stack + frame.arg_v1]
                                                    a3 = mem64[stack + frame.arg_v2]
                                                    invoke em.mesh_move
                                                    t0 = mem32[mp + abi0.EditMesh.flags]
                                                    t0 &= abi0.MESH_FLAG_HAS_EXTRA
                                                    if t0 ~= 0 then
                                                        t1 = mem64[mp + abi0.EditMesh.name_off]
                                                        if t1 ~= 0 then
                                                            a0 = mem64[t1 + abi0.MeshExtra.post_tx]
                                                            a1 = mem64[stack + frame.arg_v0]
                                                            invoke fm.f64_add
                                                            t1 = mem64[mp + abi0.EditMesh.name_off]
                                                            mem64[t1 + abi0.MeshExtra.post_tx] = r0
                                                            a0 = mem64[t1 + abi0.MeshExtra.post_ty]
                                                            a1 = mem64[stack + frame.arg_v1]
                                                            invoke fm.f64_add
                                                            t1 = mem64[mp + abi0.EditMesh.name_off]
                                                            mem64[t1 + abi0.MeshExtra.post_ty] = r0
                                                            a0 = mem64[t1 + abi0.MeshExtra.post_tz]
                                                            a1 = mem64[stack + frame.arg_v2]
                                                            invoke fm.f64_add
                                                            t1 = mem64[mp + abi0.EditMesh.name_off]
                                                            mem64[t1 + abi0.MeshExtra.post_tz] = r0
                                                        end
                                                    end
                                                else
                                                    a0 = mem64[stack + frame.kw_p]
                                                    a1 = mem64[stack + frame.kw_l]
                                                    addr @a2, s_kw_rot
                                                    a3 = 3
                                                    invoke _span_eq_lit
                                                    if r0 ~= 0 then
                                                        a0 = mp
                                                        a1 = mem64[stack + frame.arg_v0]
                                                        a2 = mem64[stack + frame.arg_v1]
                                                        a3 = mem64[stack + frame.arg_v2]
                                                        invoke em.mesh_rot_xyz
                                                        t0 = mem32[mp + abi0.EditMesh.flags]
                                                        t0 &= abi0.MESH_FLAG_HAS_EXTRA
                                                        if t0 ~= 0 then
                                                            t1 = mem64[mp + abi0.EditMesh.name_off]
                                                            if t1 ~= 0 then
                                                                a0 = mem64[stack + frame.arg_v2]
                                                                movi @a1, 0x3F91DF46A2529D39    // deg -> rad
                                                                invoke fm.f64_mul
                                                                t1 = mem64[mp + abi0.EditMesh.name_off]
                                                                a0 = r0
                                                                a1 = mem64[t1 + abi0.MeshExtra.post_rot_z]
                                                                invoke fm.f64_add
                                                                t1 = mem64[mp + abi0.EditMesh.name_off]
                                                                mem64[t1 + abi0.MeshExtra.post_rot_z] = r0
                                                            end
                                                        end
                                                    else
                                                        a0 = mem64[stack + frame.kw_p]
                                                        a1 = mem64[stack + frame.kw_l]
                                                        addr @a2, s_kw_scale
                                                        a3 = 5
                                                        invoke _span_eq_lit
                                                        if r0 ~= 0 then
                                                            t0 = mem64[stack + frame.arg_cnt]
                                                            if t0 == 1 then
                                                                a1 = mem64[stack + frame.arg_v0]
                                                                a2 = a1
                                                                a3 = a1
                                                            else
                                                                a1 = mem64[stack + frame.arg_v0]
                                                                a2 = mem64[stack + frame.arg_v1]
                                                                a3 = mem64[stack + frame.arg_v2]
                                                            end
                                                            a0 = mp
                                                            invoke em.mesh_scale
                                                        else
                                                            t0 = abi0.REGI_ERR_PARSE
                                                            mem64[stack + frame.status] = t0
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
                                end
                                end
                                end
                                end
                                end
                                end
                                end
                                end
                                end

                                // Consume op closing ')'
                                a0 = curp
                                invoke _cur_skip_ws
                                t0 = mem64[curp + EvalCur.pos]
                                t1 = mem64[curp + EvalCur.len]
                                if t0 <u t1 then
                                    a0 = mem64[curp + EvalCur.src]
                                    t1 = mem8[a0 + t0]
                                    if t1 == ')' then
                                        t0 += 1
                                        mem64[curp + EvalCur.pos] = t0
                                    else
                                        t0 = abi0.REGI_ERR_PARSE
                                        mem64[stack + frame.status] = t0
                                        break
                                    end
                                else
                                    t0 = abi0.REGI_ERR_PARSE
                                    mem64[stack + frame.status] = t0
                                    break
                                end
                            until curp == 0

                            t0 = mem64[stack + frame.status]
                            if t0 ~= 0 then
                                break
                            end

                            // ==== Bind Result: '_' prefix -> transaction local; otherwise -> StoreTx Record! ====
                            a0 = mem64[stack + frame.lhs_p]
                            t1 = mem8[a0]
                            if t1 == '_' then
                                a2 = mem64[stack + frame.lhs_l]
                                if a2 >u 31 then
                                    a2 = 31
                                end
                                mem64[stack + frame.kw_l] = a2          // clamped lhs_l
                                t0 = 0
                                mem64[stack + frame.tmp_a] = t0         // found slot ptr
                                mem64[stack + frame.tmp_b] = t0         // loop index i
                                t1 = mem32[sess + EvalSession.local_count]
                                while t0 <u t1 do
                                    a0 = t0
                                    a0 <<= 5
                                    a1 = t0
                                    a1 <<= 4
                                    a0 += a1
                                    a1 = mem64[sess + EvalSession.locals_ptr]
                                    a0 += a1
                                    a1 = mem32[a0 + EvalLocal.name_len]
                                    a2 = mem64[stack + frame.kw_l]
                                    if a1 == a2 then
                                        mem64[stack + frame.kw_p] = a0
                                        a1 = mem64[stack + frame.lhs_p]
                                        invoke mem.eq
                                        if r0 ~= 0 then
                                            a0 = mem64[stack + frame.kw_p]
                                            mem64[stack + frame.tmp_a] = a0
                                            break
                                        end
                                    end
                                    t0 = mem64[stack + frame.tmp_b]
                                    t0 += 1
                                    mem64[stack + frame.tmp_b] = t0
                                    t1 = mem32[sess + EvalSession.local_count]
                                end
                                a0 = mem64[stack + frame.tmp_a]
                                if a0 ~= 0 then
                                    mem64[a0 + EvalLocal.mesh_ptr] = mp
                                    t1 = mem64[stack + frame.cur_intent]
                                    mem16[a0 + EvalLocal.intent] = t1
                                else
                                    t0 = mem32[sess + EvalSession.local_count]
                                    if t0 <u EVAL_MAX_LOCALS then
                                        a0 = t0
                                        a0 <<= 5
                                        a1 = t0
                                        a1 <<= 4
                                        a0 += a1
                                        a1 = mem64[sess + EvalSession.locals_ptr]
                                        a0 += a1
                                        mem64[stack + frame.tmp_a] = a0
                                        a1 = mem64[stack + frame.lhs_p]
                                        a2 = mem64[stack + frame.kw_l]
                                        mem32[a0 + EvalLocal.name_len] = a2:32
                                        invoke mem.copy
                                        a0 = mem64[stack + frame.tmp_a]
                                        mem64[a0 + EvalLocal.mesh_ptr] = mp
                                        t1 = mem64[stack + frame.cur_intent]
                                        mem16[a0 + EvalLocal.intent] = t1
                                        t0 = mem32[sess + EvalSession.local_count]
                                        t0 += 1
                                        mem32[sess + EvalSession.local_count] = t0:32
                                    end
                                end
                                t0 = 0
                                mem64[stack + frame.cur_mesh] = t0
                            else
                                // Automatic Domain Invariant Gate on persistent record!
                                a0 = mp
                                addr_stack @a1, frame.inv_a
                                invoke em.mesh_compute_invariants
                                addr_stack @a0, frame.inv_a
                                a1 = mem64[stack + frame.cur_intent]
                                invoke em.mesh_check_intent
                                if r0 ~= 0 then
                                    mem64[stack + frame.status] = r0
                                    break
                                end

                                // Compute BLAKE3-128 geo_hash & mat_hash
                                a0 = mp
                                addr_stack @a1, frame.h_geo
                                invoke em.mesh_hash_geo

                                a0 = mp
                                a0 += abi0.EditMesh.mat_rgba
                                a1 = 8
                                addr_stack @a2, frame.h_mat
                                invoke store.store_hash_128

                                // Upsert into StoreTx!
                                addr_stack @a0, frame.ua
                                a1 = store.UpsertArgs.SIZE
                                invoke mem.zero
                                addr_stack @t0, frame.ua
                                t1 = mem64[stack + frame.lhs_p]
                                mem64[t0 + store.UpsertArgs.name_ptr] = t1
                                t1 = mem64[stack + frame.lhs_l]
                                mem64[t0 + store.UpsertArgs.name_len] = t1
                                mem64[t0 + store.UpsertArgs.payload_ptr] = mp
                                addr_stack @t1, frame.h_geo
                                mem64[t0 + store.UpsertArgs.geo_hash] = t1
                                addr_stack @t1, frame.h_mat
                                mem64[t0 + store.UpsertArgs.mat_hash] = t1
                                t1 = abi0.KIND_MESH
                                mem32[t0 + store.UpsertArgs.kind] = t1:32
                                t1 = mem64[stack + frame.cur_intent]
                                mem16[t0 + store.UpsertArgs.mesh_intent] = t1
                                t1 = abi0.DIRTY_GEO | abi0.DIRTY_MAT | abi0.DIRTY_XFORM
                                mem16[t0 + store.UpsertArgs.dirty_mask] = t1

                                a0 = mem64[sess + EvalSession.store_ptr]
                                a1 = tx
                                addr_stack @a2, frame.ua
                                invoke store.store_tx_upsert
                                if r1 ~= 0 then
                                    mem64[stack + frame.status] = r1
                                    break
                                end
                                t0 = 0
                                mem64[stack + frame.cur_mesh] = t0
                            end
                        end
                    end
                end
            until curp == 0

            // Check final status -> rollback savepoint atomically on ANY error!
            t0 = mem64[stack + frame.status]
            if t0 ~= 0 then
                // Free any uncommitted EditMesh from the failing statement
                mp = mem64[stack + frame.cur_mesh]
                if mp ~= 0 then
                    // Remove mp from sess.alloc_ptr table so eval_session_destroy won't double-free
                    t0 = mem32[sess + EvalSession.alloc_count]
                    a0 = mem64[sess + EvalSession.alloc_ptr]
                    if a0 ~= 0 then
                        while t0 >u 0 do
                            t0 -= 1
                            a1 = t0
                            a1 <<= 3
                            t1 = mem64[a0 + a1]
                            if t1 == mp then
                                t1 = mem32[sess + EvalSession.alloc_count]
                                t1 -= 1
                                mem32[sess + EvalSession.alloc_count] = t1:32
                                t1 <<= 3
                                t1 = mem64[a0 + t1]
                                mem64[a0 + a1] = t1
                                break
                            end
                        end
                    end
                    a0 = mp
                    invoke em.mesh_free
                    a0 = sess
                    a0 += EvalSession.mesh_pool
                    a1 = mp
                    invoke slab.free
                    t0 = 0
                    mem64[stack + frame.cur_mesh] = t0
                end

                a0 = mem64[sess + EvalSession.store_ptr]
                a1 = tx
                addr_stack @a2, frame.spv
                invoke store.store_tx_rollback

                a0 = outb
                invoke bb.reset
                t0 = mem64[stack + frame.status]
                t1 = abi0.REGI_ERR_STRICT
                if t0 == t1 then
                    a0 = outb
                    addr @a1, s_err_strict
                    addr @a2, s_err_strict_end
                    a2 -= a1
                    invoke _bb_push_str
                else
                    t1 = abi0.REGI_ERR_INVAL
                    if t0 == t1 then
                        a0 = outb
                        addr @a1, s_err_undef
                        addr @a2, s_err_undef_end
                        a2 -= a1
                        invoke _bb_push_str
                    else
                        a0 = outb
                        addr @a1, s_err_parse
                        a2 = 30
                        invoke _bb_push_str
                        a0 = outb
                        a1 = mem32[curp + EvalCur.line]
                        invoke iou.bb_push_u64_dec
                        a0 = outb
                        a1 = 10
                        invoke bb.push_u8
                    end
                end
                r0 = mem64[stack + frame.status]
            else
                a0 = outb
                invoke bb.len
                if r0 == 0 then
                    a0 = outb
                    addr @a1, s_eval_ok
                    a2 = 3
                    invoke _bb_push_str
                end
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

end
