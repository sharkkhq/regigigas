// src/l3_domain/tape_verify.asm — Layer 3: Canonical DistanceField/FieldOp ABI & Shared W^X Tape Verifier
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Zero-JIT W^X Guarantee (docs/spec/06 §3.3, 09 §3):
//   Both FieldOp SDF tapes and Driver VM bytecode tapes pass static verification here BEFORE execution:
//     - Bounded op count (1..4096), bounded eval stack depth (0..16, final depth == 1)
//     - Zero backward jumps, valid opcodes, in-range pool/xform indices, finite float operands
//     - Bottom-up conservative Lipschitz L_max certification (>= 1.0)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm

if_arch x86
    bits 64
end

// ---- Verifier Bounds ----
TAPE_MAX_OPS       = 4096
TAPE_MAX_STACK     = 16

// ---- DistanceField Flags ----
DF_FLAG_ANALYTIC   = 1 << 0
DF_FLAG_BRICK      = 1 << 1
DF_FLAG_HYBRID     = 1 << 2
DF_FLAG_WARPED     = 1 << 3

// ---- FieldOp Opcodes ----
// 3D Primitives (push 1 distance onto eval stack: stack_delta = +1)
FOP_PRIM_SPHERE    = 1                  // p[0]=r
FOP_PRIM_BOX       = 2                  // p[0..2]=hx,hy,hz, p[3]=round_r
FOP_PRIM_CYL       = 3                  // p[0]=r, p[1]=half_h, p[2]=round_r
FOP_PRIM_CONE      = 4                  // p[0]=h, p[1]=r0, p[2]=r1, p[3]=round, p[4]=wall
FOP_PRIM_TORUS     = 5                  // p[0]=R_major, p[1]=r_minor
FOP_PRIM_CAPSULE   = 6                  // p[0..2]=a, p[3..5]=b, p[6]=r
FOP_PRIM_ELLIPSOID = 7                  // p[0..2]=rx,ry,rz (exact shifted Lagrange L=1)
FOP_PRIM_HELIX     = 8                  // p[0]=R, p[1]=pitch, p[2]=turns, p[3]=tube_r, p[4]=hand
FOP_PRIM_PLANE     = 9                  // p[0..2]=normal (unit), p[3]=offset

// 2D Primitives lifted to 3D via extrude/revolve (stack_delta = +1)
// p[4]=lift_kind (0=extrude, 1=revolve), p[5]=half_h / revolve_off, p[6]=bevel_r
FOP_PRIM_CIRCLE2D  = 10                 // p[0]=kind(0=circle,1=annulus,2=vesica,3=moon,4=pie), p[1]=r, p[2]=r2/inner, p[3]=off/angle
FOP_PRIM_POLY2D    = 11                 // param_offset -> vertex count + xy pairs; p[0]=fillet_r, p[1]=closed, p[2]=half_h
FOP_PRIM_BEZIER3D  = 12                 // p[0..2]=p0, p[3..5]=p1, p[6]=r0, p[7]=r1 (or quadratic via param_pool)

// Binary Booleans / Blends (pop 2, push 1: stack_delta = -1)
// flags[7:4] = FBLEND_*
FOP_BOOL_UNION     = 32
FOP_BOOL_CUT       = 33
FOP_BOOL_INTERSECT = 34
// Ternary Blend Limiter / Avoid (pop 3: a, b, protect -> push 1: stack_delta = -2)
// p[0]=blend_k, p[1]=clearance c, p[2]=feather w, p[3]=bool_mode(0=union,1=cut,2=intersect)
FOP_BOOL_LIMIT     = 35

// Blend Modes (stored in FieldOp.flags bits [7:4] or p[7])
FBLEND_HARD        = 0
FBLEND_SMOOTH      = 1
FBLEND_CUBIC       = 2
FBLEND_EXP         = 3
FBLEND_CHAMFER     = 4
FBLEND_STAIRS      = 5
FBLEND_COLUMNS     = 6
FBLEND_GROOVE      = 7                  // p[0]=width, p[1]=depth
FBLEND_ENGRAVE     = 8                  // p[0]=depth, p[1]=slope s
FBLEND_TONGUE      = 9                  // p[0]=width, p[1]=depth

// Unary Domain / Modifier Ops (pop 1, push 1: stack_delta = 0)
FOP_DOM_ONION      = 48                 // p[0]=half_thickness (|d| - t)
FOP_DOM_ROUND      = 49                 // p[0]=round_r (d - r)
FOP_DOM_TRANSLATE  = 50                 // p[0..2]=tx,ty,tz (domain shift; modifies next subtree via XFORM_PUSH/POP)
FOP_DOM_MIRROR     = 51                 // p[0]=axis_mask (b0=X,b1=Y,b2=Z)
FOP_DOM_ARRAY_LIN  = 52                 // p[0..2]=step, p[3..5]=count (nx,ny,nz)
FOP_DOM_TRIM_PLANE = 53                 // p[0..2]=normal, p[3]=offset, p[4]=mode(0=solid,1=surface,2=shell), p[5]=thick

// Domain Context Push/Pop (for hierarchical transforms/mirrors/arrays on subtrees: stack_delta = 0)
FOP_CTX_PUSH_XFORM = 64                 // p[0..2]=tx,ty,tz, p[3]=inv_scale (1/s), p[4]=rot_z_rad, p[5]=axis_mirror_mask
FOP_CTX_PUSH_ARRAY = 65                 // p[0..2]=step, p[3..5]=count (nx,ny,nz)
FOP_CTX_POP        = 66                 // pops domain context frame

// ---- Canonical DistanceField (96 B = exact spec docs/spec/09 §3) ----
struct DistanceField, layout=c
    bbox_min:          u32[3]           // +0   f32[3] conservative object-space AABB min
    lipschitz_global:  u32              // +12  f32 global certified L_max >= 1.0
    bbox_max:          u32[3]           // +16  f32[3] conservative object-space AABB max
    narrow_band_obj:   u32              // +28  f32 object-space narrow-band half-width
    op_tape_ptr:       u64              // +32  *FieldOp[op_count]
    param_pool_ptr:    u64              // +40  *u8 param pool (optional)
    brick_tree_ptr:    u64              // +48  *BrickTree (0 if pure analytic)
    warp_cage_ptr:     u64              // +56  *WarpCage (0 if rigid)
    backing_mesh_id:   u64              // +64  Handle of backing source Mesh (0 if analytic)
    op_count:          u32              // +72
    flags:             u32              // +76  DF_FLAG_*
    default_mat_id:    u32              // +80
    eval_stack_depth:  u16              // +84  max eval stack depth (<= 16)
    limit_reg_count:   u16              // +86  protected limiter slots (<= 4)
    _reserved:         u64              // +88..95
end
assert DistanceField.SIZE == 96

// ---- Canonical FieldOp (64 B = 1 cache line, exact spec docs/spec/09 §3) ----
struct FieldOp, layout=c
    opcode:          u16                // +0   FOP_*
    flags:           u16                // +2   [7:4]=FBLEND_*, [1:0]=GROUP_MODE
    mat_id:          u16                // +4
    param_offset:    u16                // +6   offset (in 16B units) into param_pool
    geo_blend_k:     u32                // +8   f32
    mat_blend_k:     u32                // +12  f32
    xform_idx:       u32                // +16
    lipschitz_node:  u32                // +20  f32 local L_max
    color_rg_f16x2:  u32                // +24
    color_ba_f16x2:  u32                // +28
    p:               u32[8]             // +32..63 f32[8] inline parameters
end
assert FieldOp.SIZE == 64

// ---- Driver VM Instruction (16 B, W^X static-verified stack expression tape) ----
DRV_OP_CONST       = 1                  // imm_f64 -> push 1
DRV_OP_VAR         = 2                  // var_idx -> push 1
DRV_OP_ADD         = 3                  // pop 2, push 1
DRV_OP_SUB         = 4
DRV_OP_MUL         = 5
DRV_OP_DIV         = 6
DRV_OP_MIN         = 7
DRV_OP_MAX         = 8
DRV_OP_SIN         = 9                  // pop 1, push 1
DRV_OP_COS         = 10
DRV_OP_ABS         = 11
DRV_OP_CLAMP       = 12                 // pop 3, push 1

struct DriverInsn, layout=c
    opcode: u32                         // +0   DRV_OP_*
    arg:    u32                         // +4   var_idx / flags
    imm:    u64                         // +8   f64 bit-pattern (for DRV_OP_CONST)
end
assert DriverInsn.SIZE == 16

// ---- Contracts ----

// tape_verify_field(arg0=*FieldOp, arg1=op_count, arg2=param_units, arg3=xform_count)
//   -> (ret0=certified_L_max_f64_bits, ret1=REGI_OK | REGI_ERR_*)
contract tape_verify_field
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// tape_verify_driver(arg0=*DriverInsn, arg1=insn_count, arg2=var_count) -> ret0=REGI_OK | REGI_ERR_INVAL
contract tape_verify_driver
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

region text

// ---- Helper inline check: f32 bits finite? ((bits & 0x7F800000) != 0x7F800000) ----

// tape_verify_field(arg0=*FieldOp, arg1=op_count, arg2=param_units, arg3=xform_count) -> (ret0=L_max_f64, ret1=err)
align 4
tape_verify_field:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(lstack: u64[16], sstack: u64[16], cur_sc: u64, cdepth: u64, sdepth: u64, pcnt: u64, xcnt: u64, err_v: u64, op_p: u64, la: u64, lb: u64), align 16
            let ops @ abi.s0, nops @ abi.s1, i @ abi.s2, j @ abi.s3
            ops = a0
            nops = a1
            mem64[stack + frame.pcnt] = a2
            mem64[stack + frame.xcnt] = a3
            t0 = 0
            mem64[stack + frame.sdepth] = t0
            mem64[stack + frame.cdepth] = t0
            movi @t0, fm.F64_ONE
            mem64[stack + frame.cur_sc] = t0
            t0 = abi0.REGI_OK
            mem64[stack + frame.err_v] = t0

            movi @t1, TAPE_MAX_OPS
            if ops == 0 then
                r0 = 0
                r1 = abi0.REGI_ERR_INVAL
            elseif nops == 0 then
                r0 = 0
                r1 = abi0.REGI_ERR_INVAL
            elseif nops >u t1 then
                r0 = 0
                r1 = abi0.REGI_ERR_CAP
            else
                i = 0
                while i <u nops do
                    a0 = i
                    a0 <<= 6                    // * 64 B (FieldOp.SIZE)
                    a0 += ops
                    mem64[stack + frame.op_p] = a0

                    // 1. Verify all 8 inline f32 params + geo_blend_k + mat_blend_k are FINITE (not NaN/Inf!)
                    movi @t1, 0x7F800000
                    t0 = mem32[a0 + FieldOp.geo_blend_k]
                    t0 &= t1
                    if t0 == t1 then
                        t0 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.err_v] = t0
                        break
                    end
                    t0 = mem32[a0 + FieldOp.mat_blend_k]
                    t0 &= t1
                    if t0 == t1 then
                        t0 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.err_v] = t0
                        break
                    end
                    j = 0
                    while j <u 8 do
                        a1 = j
                        a1 <<= 2
                        a1 += a0
                        t0 = mem32[a1 + FieldOp.p]
                        t0 &= t1
                        if t0 == t1 then
                            t0 = abi0.REGI_ERR_INVAL
                            mem64[stack + frame.err_v] = t0
                            break
                        end
                        j += 1
                    end
                    t0 = mem64[stack + frame.err_v]
                    if t0 ~= abi0.REGI_OK then
                        break
                    end

                    // 1b. Verify param_offset bounds against param_units (pcnt)
                    a0 = mem64[stack + frame.op_p]
                    t0 = mem16[a0 + FieldOp.param_offset]
                    t1 = mem16[a0 + FieldOp.opcode]
                    if t0 ~= 0 then
                        a1 = mem64[stack + frame.pcnt]
                        if t0 >=u a1 then
                            t0 = abi0.REGI_ERR_INVAL
                            mem64[stack + frame.err_v] = t0
                            break
                        end
                    elseif t1 == FOP_PRIM_POLY2D then
                        a1 = mem64[stack + frame.pcnt]
                        if a1 == 0 then
                            t0 = abi0.REGI_ERR_INVAL
                            mem64[stack + frame.err_v] = t0
                            break
                        end
                    end

                    // 2. Verify opcode, stack discipline (0..16), & compute certified bottom-up Lipschitz L_max!
                    t0 = t1
                    if t0 >=u FOP_PRIM_SPHERE then
                        if t0 <=u FOP_PRIM_BEZIER3D then
                            // Primitive pushes L = 1.0 * current accumulated xform inv_scale
                            t1 = mem64[stack + frame.sdepth]
                            if t1 >=u TAPE_MAX_STACK then
                                t0 = abi0.REGI_ERR_CAP
                                mem64[stack + frame.err_v] = t0
                                break
                            end
                            a1 = t1
                            a1 <<= 3
                            addr_stack @a2, frame.lstack
                            t0 = mem64[stack + frame.cur_sc]
                            mem64[a2 + a1] = t0
                            t1 += 1
                            mem64[stack + frame.sdepth] = t1
                        elseif t0 >=u FOP_BOOL_UNION then
                            if t0 <=u FOP_BOOL_INTERSECT then
                                // Binary boolean: requires sdepth >= 2, pops 2, pushes 1
                                t1 = mem64[stack + frame.sdepth]
                                if t1 <u 2 then
                                    t0 = abi0.REGI_ERR_INVAL
                                    mem64[stack + frame.err_v] = t0
                                    break
                                end
                                t1 -= 2
                                mem64[stack + frame.sdepth] = t1
                                a1 = t1
                                a1 <<= 3
                                addr_stack @a2, frame.lstack
                                a2 += a1
                                a3 = mem64[a2]                  // L_a
                                mem64[stack + frame.la] = a3
                                a3 = mem64[a2 + 8]              // L_b
                                mem64[stack + frame.lb] = a3

                                // Blend kind in flags[7:4]
                                a0 = mem64[stack + frame.op_p]
                                t0 = mem16[a0 + FieldOp.flags]
                                t0 >>= 4
                                t0 &= 0xF
                                a1 = 0
                                if t0 >=u FBLEND_CHAMFER then
                                    if t0 <=u FBLEND_COLUMNS then
                                        a1 = 1
                                    end
                                end
                                if a1 ~= 0 then
                                    // FBLEND_CHAMFER / FBLEND_STAIRS / FBLEND_COLUMNS:
                                    // L = max(max(La, Lb), (La + Lb) / sqrt(2))
                                    a0 = mem64[stack + frame.la]
                                    a1 = mem64[stack + frame.lb]
                                    invoke fm.f64_add
                                    a0 = r0
                                    movi @a1, 0x3FE6A09E667F3BCD    // 1 / sqrt(2) rounded up slightly
                                    invoke fm.f64_mul
                                    a0 = r0
                                    a1 = mem64[stack + frame.la]
                                    invoke fm.f64_max
                                    a0 = r0
                                    a1 = mem64[stack + frame.lb]
                                    invoke fm.f64_max
                                elseif t0 == FBLEND_ENGRAVE then
                                    // Conservative L_engrave <= max(L_a, (L_a + |s|*L_b) / sqrt(1 + s^2)) <= max(L_a, L_a + L_b)
                                    // Compute exact sqrt(1+s^2) bound:
                                    a0 = mem64[stack + frame.op_p]
                                    a0 = mem32[a0 + FieldOp.p + 4]      // s (f32)
                                    invoke fm.f32_to_f64_bits
                                    a0 = r0
                                    invoke fm.f64_abs
                                    // If s == 0, default s = 1.0
                                    if r0 == 0 then
                                        movi @r0, fm.F64_ONE
                                    end
                                    mem64[stack + frame.op_p] = r0      // reuse local for |s|
                                    a0 = r0
                                    a1 = mem64[stack + frame.lb]
                                    invoke fm.f64_mul
                                    a0 = r0
                                    a1 = mem64[stack + frame.la]
                                    invoke fm.f64_add
                                    mem64[stack + frame.lb] = r0        // numerator = L_a + |s|*L_b
                                    a0 = mem64[stack + frame.op_p]
                                    a1 = a0
                                    invoke fm.f64_mul
                                    a0 = r0
                                    movi @a1, fm.F64_ONE
                                    invoke fm.f64_add
                                    a0 = r0
                                    invoke fm.f64_sqrt
                                    a1 = r0
                                    a0 = mem64[stack + frame.lb]
                                    invoke fm.f64_div
                                    a0 = r0
                                    a1 = mem64[stack + frame.la]
                                    invoke fm.f64_max
                                else
                                    // hard, smooth, cubic, exp, groove, tongue: exact L <= max(L_a, L_b)!
                                    a0 = mem64[stack + frame.la]
                                    a1 = mem64[stack + frame.lb]
                                    invoke fm.f64_max
                                end

                                t1 = mem64[stack + frame.sdepth]
                                a1 = t1
                                a1 <<= 3
                                addr_stack @a2, frame.lstack
                                mem64[a2 + a1] = r0
                                t1 += 1
                                mem64[stack + frame.sdepth] = t1
                            elseif t0 == FOP_BOOL_LIMIT then
                                // Ternary limit/avoid: pops 3 (a, b, protect), pushes 1
                                t1 = mem64[stack + frame.sdepth]
                                if t1 <u 3 then
                                    t0 = abi0.REGI_ERR_INVAL
                                    mem64[stack + frame.err_v] = t0
                                    break
                                end
                                // Check feather w > 0!
                                a0 = mem64[stack + frame.op_p]
                                a0 = mem32[a0 + FieldOp.p + 8]      // feather w
                                invoke fm.f32_to_f64_bits
                                mem64[stack + frame.lb] = r0        // save w
                                a0 = r0
                                a1 = 0
                                invoke fm.f64_cmp_le
                                if r0 ~= 0 then
                                    t0 = abi0.REGI_ERR_LIPSCHITZ
                                    mem64[stack + frame.err_v] = t0
                                    break
                                end
                                // Conservative L_limit = max(L_a, L_b) + 1.5 * L_p * (k / w)
                                a0 = mem64[stack + frame.op_p]
                                a0 = mem32[a0 + FieldOp.p + 0]      // blend_k
                                invoke fm.f32_to_f64_bits
                                a0 = r0
                                invoke fm.f64_abs
                                a0 = r0
                                movi @a1, 0x3FF8000000000000        // 1.5
                                invoke fm.f64_mul
                                a0 = r0
                                a1 = mem64[stack + frame.lb]
                                invoke fm.f64_div                   // 1.5 * k / w
                                mem64[stack + frame.lb] = r0

                                t1 = mem64[stack + frame.sdepth]
                                t1 -= 3
                                mem64[stack + frame.sdepth] = t1
                                a1 = t1
                                a1 <<= 3
                                addr_stack @a2, frame.lstack
                                a2 += a1
                                a0 = mem64[a2 + 16]                 // L_p
                                a1 = mem64[stack + frame.lb]
                                invoke fm.f64_mul
                                mem64[stack + frame.lb] = r0        // 1.5 * L_p * k / w

                                t1 = mem64[stack + frame.sdepth]
                                a1 = t1
                                a1 <<= 3
                                addr_stack @a2, frame.lstack
                                a2 += a1
                                a0 = mem64[a2]                      // L_a
                                a1 = mem64[a2 + 8]                  // L_b
                                invoke fm.f64_max
                                a0 = r0
                                a1 = mem64[stack + frame.lb]
                                invoke fm.f64_add

                                t1 = mem64[stack + frame.sdepth]
                                a1 = t1
                                a1 <<= 3
                                addr_stack @a2, frame.lstack
                                mem64[a2 + a1] = r0
                                t1 += 1
                                mem64[stack + frame.sdepth] = t1
                            elseif t0 >=u FOP_DOM_ONION then
                                if t0 <=u FOP_DOM_TRIM_PLANE then
                                    // Unary ops: require sdepth >= 1, leave L unchanged (or >= 1)
                                    t1 = mem64[stack + frame.sdepth]
                                    if t1 <u 1 then
                                        t0 = abi0.REGI_ERR_INVAL
                                        mem64[stack + frame.err_v] = t0
                                        break
                                    end
                                elseif t0 == FOP_CTX_PUSH_XFORM then
                                    t1 = mem64[stack + frame.cdepth]
                                    if t1 >=u TAPE_MAX_STACK then
                                        t0 = abi0.REGI_ERR_CAP
                                        mem64[stack + frame.err_v] = t0
                                        break
                                    end
                                    // Validate xform_idx against xcnt (if xcnt > 0 or xform_idx != 0)
                                    a0 = mem64[stack + frame.op_p]
                                    t0 = mem32[a0 + FieldOp.xform_idx]
                                    a1 = mem64[stack + frame.xcnt]
                                    if a1 >u 0 then
                                        if t0 >=u a1 then
                                            t0 = abi0.REGI_ERR_INVAL
                                            mem64[stack + frame.err_v] = t0
                                            break
                                        end
                                    elseif t0 ~= 0 then
                                        t0 = abi0.REGI_ERR_INVAL
                                        mem64[stack + frame.err_v] = t0
                                        break
                                    end
                                    // Validate inv_scale = p[3] is finite (checked above) and > 0.0
                                    a0 = mem32[a0 + FieldOp.p + 12]
                                    invoke fm.f32_to_f64_bits
                                    mem64[stack + frame.la] = r0
                                    a0 = r0
                                    a1 = 0
                                    invoke fm.f64_cmp_le
                                    if r0 ~= 0 then
                                        t0 = abi0.REGI_ERR_INVAL
                                        mem64[stack + frame.err_v] = t0
                                        break
                                    end
                                    // Push current scale onto sstack[cdepth], then cur_sc *= inv_scale
                                    t1 = mem64[stack + frame.cdepth]
                                    a1 = t1
                                    a1 <<= 3
                                    addr_stack @a2, frame.sstack
                                    a0 = mem64[stack + frame.cur_sc]
                                    mem64[a2 + a1] = a0
                                    t1 += 1
                                    mem64[stack + frame.cdepth] = t1
                                    a1 = mem64[stack + frame.la]
                                    invoke fm.f64_mul
                                    mem64[stack + frame.cur_sc] = r0
                                elseif t0 == FOP_CTX_PUSH_ARRAY then
                                    t1 = mem64[stack + frame.cdepth]
                                    if t1 >=u TAPE_MAX_STACK then
                                        t0 = abi0.REGI_ERR_CAP
                                        mem64[stack + frame.err_v] = t0
                                        break
                                    end
                                    a1 = t1
                                    a1 <<= 3
                                    addr_stack @a2, frame.sstack
                                    a0 = mem64[stack + frame.cur_sc]
                                    mem64[a2 + a1] = a0
                                    t1 += 1
                                    mem64[stack + frame.cdepth] = t1
                                elseif t0 == FOP_CTX_POP then
                                    t1 = mem64[stack + frame.cdepth]
                                    if t1 == 0 then
                                        t0 = abi0.REGI_ERR_INVAL
                                        mem64[stack + frame.err_v] = t0
                                        break
                                    end
                                    t1 -= 1
                                    mem64[stack + frame.cdepth] = t1
                                    a1 = t1
                                    a1 <<= 3
                                    addr_stack @a2, frame.sstack
                                    a0 = mem64[a2 + a1]
                                    mem64[stack + frame.cur_sc] = a0
                                else
                                    t0 = abi0.REGI_ERR_INVAL
                                    mem64[stack + frame.err_v] = t0
                                    break
                                end
                            else
                                t0 = abi0.REGI_ERR_INVAL
                                mem64[stack + frame.err_v] = t0
                                break
                            end
                        else
                            t0 = abi0.REGI_ERR_INVAL
                            mem64[stack + frame.err_v] = t0
                            break
                        end
                    else
                        t0 = abi0.REGI_ERR_INVAL
                        mem64[stack + frame.err_v] = t0
                        break
                    end

                    i += 1
                end

                // 3. Final stack invariant: must end with sdepth == 1 and balanced cdepth == 0!
                t0 = mem64[stack + frame.err_v]
                if t0 ~= abi0.REGI_OK then
                    r0 = 0
                    r1 = t0
                else
                    t0 = mem64[stack + frame.sdepth]
                    t1 = mem64[stack + frame.cdepth]
                    if t0 ~= 1 then
                        r0 = 0
                        r1 = abi0.REGI_ERR_INVAL
                    elseif t1 ~= 0 then
                        r0 = 0
                        r1 = abi0.REGI_ERR_INVAL
                    else
                        // Ensure certified L_max >= 1.0
                        addr_stack @a0, frame.lstack
                        a0 = mem64[a0]
                        movi @a1, fm.F64_ONE
                        invoke fm.f64_max
                        r1 = abi0.REGI_OK
                    end
                end
            end
        end
        ret
    end

// tape_verify_driver(arg0=*DriverInsn, arg1=insn_count, arg2=var_count) -> ret0=REGI_OK | REGI_ERR_INVAL | REGI_ERR_CAP
align 4
tape_verify_driver:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let insns @ abi.s0, n @ abi.s1, vcnt @ abi.s2, depth @ abi.s3
            insns = a0
            n = a1
            vcnt = a2
            depth = 0
            r0 = abi0.REGI_OK

            movi @t1, TAPE_MAX_OPS
            if insns == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif n == 0 then
                r0 = abi0.REGI_ERR_INVAL
            elseif n >u t1 then
                r0 = abi0.REGI_ERR_CAP
            else
                a4 = 0
                while a4 <u n do
                    a1 = a4
                    a1 <<= 4                        // * 16 B (DriverInsn.SIZE)
                    a1 += insns
                    t0 = mem32[a1 + DriverInsn.opcode]
                    if t0 == DRV_OP_CONST then
                        // Check finite f64 imm: (imm & 0x7FF0000000000000) != 0x7FF0000000000000
                        t1 = mem64[a1 + DriverInsn.imm]
                        movi @a2, 0x7FF0000000000000
                        t1 &= a2
                        if t1 == a2 then
                            r0 = abi0.REGI_ERR_INVAL
                            break
                        end
                        if depth >=u TAPE_MAX_STACK then
                            r0 = abi0.REGI_ERR_CAP
                            break
                        end
                        depth += 1
                    elseif t0 == DRV_OP_VAR then
                        t1 = mem32[a1 + DriverInsn.arg]
                        if t1 >=u vcnt then
                            r0 = abi0.REGI_ERR_INVAL
                            break
                        end
                        if depth >=u TAPE_MAX_STACK then
                            r0 = abi0.REGI_ERR_CAP
                            break
                        end
                        depth += 1
                    elseif t0 >=u DRV_OP_ADD then
                        if t0 <=u DRV_OP_MAX then
                            if depth <u 2 then
                                r0 = abi0.REGI_ERR_INVAL
                                break
                            end
                            depth -= 1
                        elseif t0 <=u DRV_OP_ABS then
                            if depth <u 1 then
                                r0 = abi0.REGI_ERR_INVAL
                                break
                            end
                        elseif t0 == DRV_OP_CLAMP then
                            if depth <u 3 then
                                r0 = abi0.REGI_ERR_INVAL
                                break
                            end
                            depth -= 2
                        else
                            r0 = abi0.REGI_ERR_INVAL
                            break
                        end
                    else
                        r0 = abi0.REGI_ERR_INVAL
                        break
                    end
                    a4 += 1
                end

                if r0 == abi0.REGI_OK then
                    if depth ~= 1 then
                        r0 = abi0.REGI_ERR_INVAL
                    end
                end
            end
        end
        ret
    end

end
