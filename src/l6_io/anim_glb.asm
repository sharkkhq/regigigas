// src/l6_io/anim_glb.asm — Layer 6: Native Pure-Kyogre glTF 2.0 Skeletal Animation Evaluator & 4-Bone LBS Skinner
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm,
//               std/{abi/linux,mem,json,os/linux,os/linux_fs}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Evaluates glTF 2.0 .glb skeletal animation files (nodes TRS hierarchy + animations[0] channels/samplers)
// at an arbitrary IEEE-754 f64 timestamp (wrapped modulo clip duration), computes world & skin matrices
// against MeshExtra.ibms, and applies 4-bone Linear Blend Skinning (LBS) with glTF Y-up -> Regigigas Z-up
// conversion directly into EditMesh.{verts_x, verts_y, verts_z}.

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/json.asm" as js
import "std/os/linux.asm" as linux
import "src/l6_io/io_util.asm" as iou

if_arch x86
    bits 64
end

ANIM_MAX_TOKS       = 40960                 // Up to 40,960 JSON tokens (handles large multi-channel clips)
ANIM_TOKS_BYTES     = 1048576               // 1 MiB mmap token arena (only touched pages resident)
ANIM_MAX_JOINTS     = 256
ANIM_ACTIVE_FLAG    = 1                     // MeshExtra.anim_active bit 0: animation bound & active
ANIM_RETARGET_FLAG  = 2                     // MeshExtra.anim_active bit 1: delta-translation retargeting (rest_t + val(t) - val(0))
ANIM_SCRATCH_BYTES  = 262144                // 256 KiB scratch mmap for hierarchy + matrices
ANIM_NAMES_BYTES    = 8192                  // 8 KiB temporary mmap for 256 * 32 B node names
ANIM_MAX_FILE_BYTES = 16777216              // 16 MiB jailed file cap
ANIM_CACHE_MAGIC    = 0x43414C47            // "GLAC" pre-parsed AnimClipCache magic

// Pre-parsed animation clip cache packed into a single mmap_anon buffer stored in MeshExtra.anim_buf
struct AnimClipCache, layout=c
    magic:           u32                    // +0   0x43414C47 ("GLAC")
    node_count:      u32                    // +4   max(anim_ncnt, joint_count) <= 256
    joint_count:     u32                    // +8   extra.joint_count <= 256
    chan_count:      u32                    // +12  number of valid AnimCacheChan entries
    t_last_f64:      u64                    // +16  max clip duration (f64 bits)
    total_sz:        u64                    // +24  page-aligned total mmap size
    off_parent:      u64                    // +32  i32[node_count]
    off_rest_t:      u64                    // +40  f64[node_count * 3]
    off_rest_r:      u64                    // +48  f64[node_count * 4]
    off_rest_s:      u64                    // +56  f64[node_count * 3]
    off_ibm:         u64                    // +64  f64[joint_count * 16]
    off_joint_nodes: u64                    // +72  u32[joint_count]
    off_chans:       u64                    // +80  AnimCacheChan[chan_count]
    off_bin:         u64                    // +88  raw GLB BIN chunk copy
    bin_len:         u64                    // +96  BIN chunk byte length
    off_scratch:     u64                    // +104 pre-allocated scratch base (wdone at +0)
    scr_local_t:     u64                    // +112 relative offset from scratch base
    scr_local_r:     u64                    // +120 relative offset from scratch base
    scr_local_s:     u64                    // +128 relative offset from scratch base
    scr_local_m:     u64                    // +136 relative offset from scratch base
    scr_world_m:     u64                    // +144 relative offset from scratch base
    scr_skin_m:      u64                    // +152 relative offset from scratch base
end
assert AnimClipCache.SIZE == 160

// Pre-resolved animation channel descriptor (+0..+55 matches _anim_eval_channel ch_desc7)
struct AnimCacheChan, layout=c
    pkind:           u64                    // +0   0=translation, 1=rotation, 2=scale
    k_cnt:           u64                    // +8   input keyframe count
    in_off:          u64                    // +16  input byte offset in BIN
    in_str:          u64                    // +24  input byte stride
    out_cnt:         u64                    // +32  output element count
    out_off:         u64                    // +40  output byte offset in BIN
    out_str:         u64                    // +48  output byte stride
    n_idx:           u64                    // +56  target node index (< node_count)
end
assert AnimCacheChan.SIZE == 64

// Output target bundle for _anim_eval_cache (32 B, caller-owned stack struct)
struct AnimOutBuf, layout=c
    vx:              u64                    // +0   *f64 destination X
    vy:              u64                    // +8   *f64 destination Y
    vz:              u64                    // +16  *f64 destination Z
    wm:              u64                    // +24  *f64 optional destination world_mats (jcnt * 128 B; 0 = skip)
end
assert AnimOutBuf.SIZE == 32

// Scratch mmap layout (all offsets 64B aligned, total used = 120,448 B < 262,144 B)
SCR_PARENT          = 0                     // i32[256]      = 1,024 B  (0xFFFFFFFF = root)
SCR_WDONE           = 1024                  // u8[256]       = 256 B
SCR_LOCAL_T         = 1536                  // f64[256 * 3]  = 6,144 B
SCR_LOCAL_R         = 7680                  // f64[256 * 4]  = 8,192 B  (glTF xyzw)
SCR_LOCAL_S         = 15872                 // f64[256 * 3]  = 6,144 B
SCR_LOCAL_M         = 22016                 // f64[256 * 16] = 32,768 B (column-major 4x4)
SCR_WORLD_M         = 54784                 // f64[256 * 16] = 32,768 B
SCR_SKIN_M          = 87552                 // f64[256 * 16] = 32,768 B
SCR_TMP_IBM         = 120320                // f64[16]       = 128 B

// IEEE-754 f64 Constants
ANIM_F64_EPS_W      = 0x3EB0C6F7A0B5ED8D    // 1e-6 weight skip threshold
ANIM_F64_EPS12      = 0x3D719799812DEA11    // 1e-12 dt / quaternion norm guard
ANIM_F64_TEN        = 0x4024000000000000    // 10.0

// ---- Contracts ----

// Public: glb_apply_anim_buf(arg0=*u8 anim_glb_data, arg1=anim_len, arg2=time_sec_f64, arg3=*EditMesh mesh) -> ret0=REGI_OK|err
contract glb_apply_anim_buf
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3584
    stack_net 0
end

// Public: glb_apply_anim_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=time_sec_f64, arg4=*EditMesh mesh) -> ret0=REGI_OK|err
contract glb_apply_anim_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4608
    stack_net 0
end

// Public: glb_bind_anim_ex_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh, arg4=retarget_flag) -> ret0=REGI_OK|err
contract glb_bind_anim_ex_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4608
    stack_net 0
end

// Public: glb_bind_anim_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh) -> ret0=REGI_OK|err
contract glb_bind_anim_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4672
    stack_net 0
end

// Public: glb_bind_anim_retarget_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh) -> ret0=REGI_OK|err
contract glb_bind_anim_retarget_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4672
    stack_net 0
end

// Public: glb_tick_mesh_anim_into_wm(arg0=*EditMesh mesh, arg1=time_sec_f64, arg2=*f64 out_vx, arg3=*f64 out_vy, arg4=*f64 out_vz, arg5=*f64 out_wm_or_0) -> ret0=REGI_OK|err
contract glb_tick_mesh_anim_into_wm
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3840
    stack_net 0
end

// Public: glb_tick_mesh_anim_into(arg0=*EditMesh mesh, arg1=time_sec_f64, arg2=*f64 out_vx, arg3=*f64 out_vy, arg4=*f64 out_vz) -> ret0=REGI_OK|err
contract glb_tick_mesh_anim_into
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3904
    stack_net 0
end

// Public: glb_tick_mesh_anim(arg0=*EditMesh mesh, arg1=time_sec_f64) -> ret0=REGI_OK|err
contract glb_tick_mesh_anim
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

// Internal: _anim_build_cache(arg0=*u8 raw_glb, arg1=raw_len, arg2=*MeshExtra extra, arg3=*u64 out_sz) -> ret0=*AnimClipCache|0
contract _anim_build_cache
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2560
    stack_net 0
end

// Internal: _anim_eval_cache(arg0=*AnimClipCache cache, arg1=time_sec_f64, arg2=*EditMesh mesh, arg3=*AnimOutBuf out) -> ret0=REGI_OK|err
contract _anim_eval_cache
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// Public: glb_attach_to_bone(arg0=*EditMesh child, arg1=*EditMesh parent, arg2=bone_name_ptr, arg3=bone_name_len) -> ret0=REGI_OK|err
contract glb_attach_to_bone
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

// Public: glb_update_attached_wm(arg0=*EditMesh child, arg1=*f64 parent_wm_override_or_0) -> ret0=REGI_OK
contract glb_update_attached_wm
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

// Public: glb_update_attached(arg0=*EditMesh child) -> ret0=REGI_OK
contract glb_update_attached
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 832
    stack_net 0
end

// Internal: _anim_build_joint_map(arg0=*u8 j_p, arg1=j_len, arg2=*MeshExtra extra) -> ret0=REGI_OK|err
contract _anim_build_joint_map
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

// Internal: _anim_pow10_f64(arg0=u64 exp_nonneg) -> ret0=f64_bits
contract _anim_pow10_f64
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// Internal: _anim_json_tok_f64(arg0=*JsonDoc doc, arg1=tok_idx) -> ret0=1 ok|0 fail, ret1=f64_bits
contract _anim_json_tok_f64
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// Internal: _anim_trs_to_mat4(arg0=*f64 t3, arg1=*f64 q4, arg2=*f64 s3, arg3=*f64 out_m16)
contract _anim_trs_to_mat4
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 512
    stack_net 0
end

// Internal: _anim_mat4_mul(arg0=*f64 A, arg1=*f64 B, arg2=*f64 out_C)
contract _anim_mat4_mul
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 256
    stack_net 0
end

// Internal: _anim_eval_channel(arg0=*u8 bin_p, arg1=bin_len, arg2=time_sec, arg3=*u64 ch_desc7, arg4=*f64 dst_out)
contract _anim_eval_channel
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 640
    stack_net 0
end

// Internal: _anim_skin_mesh(arg0=*EditMesh mesh, arg1=*MeshExtra extra, arg2=*f64 skin_m, arg3=*f64 out_vx, arg4=*f64 out_vy, arg5=*f64 out_vz)
contract _anim_skin_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

region rodata

s_ak_nodes:         byte "nodes", 0
s_ak_name:          byte "name", 0
s_ak_children:      byte "children", 0
s_ak_translation:   byte "translation", 0
s_ak_rotation:      byte "rotation", 0
s_ak_scale:         byte "scale", 0
s_ak_animations:    byte "animations", 0
s_ak_samplers:      byte "samplers", 0
s_ak_channels:      byte "channels", 0
s_ak_sampler:       byte "sampler", 0
s_ak_target:        byte "target", 0
s_ak_node:          byte "node", 0
s_ak_path:          byte "path", 0
s_ak_input:         byte "input", 0
s_ak_output:        byte "output", 0
s_ak_accessors:     byte "accessors", 0
s_ak_bufferViews:   byte "bufferViews", 0

end

region text

// ---- Helper 1: Compute 10^exp (f64 bits) by binary exponentiation (0 <= exp <= 308) ----
align 4
_anim_pow10_f64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let exp_n @ abi.s0, acc @ abi.s1, base @ abi.s2
            exp_n = a0
            movi @acc, fm.F64_ONE
            movi @base, ANIM_F64_TEN

            while exp_n >u 0 do
                t0 = exp_n
                t0 &= 1
                if t0 ~= 0 then
                    a0 = acc
                    a1 = base
                    invoke fm.f64_mul
                    acc = r0
                end
                exp_n >>= 1
                if exp_n >u 0 then
                    a0 = base
                    a1 = base
                    invoke fm.f64_mul
                    base = r0
                end
            end

            r0 = acc
        end
        ret
    end

// ---- Helper 2: Portable GP-Bit JSON Number Token -> IEEE-754 f64 Bits ----
// Supports optional '-', integer, fractional digits, and 'e'/'E' scientific notation.
// Returns ret0 = 1 ok | 0 fail, ret1 = f64_bits.
align 4
_anim_json_tok_f64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(neg: u64, ndig: u64, in_frac: u64, exp10: i64, ok: u64, val: u64), align 16
            let cur @ abi.s0, endp @ abi.s1, mant @ abi.s2, byt @ abi.s3, e_val @ abi.s4
            t0 = 0
            mem64[stack + frame.ok] = t0
            mem64[stack + frame.val] = t0

            if a0 ~= 0 then
                if a1 >=s 0 then
                    t0 = mem32[a0 + js.JsonDoc.count]
                    if a1 <u t0 then
                        // tok_ptr = doc.tokens + tok_idx * 24
                        t1 = a1
                        t0 = js.JsonToken.SIZE
                        t1 *= t0
                        cur = mem64[a0 + js.JsonDoc.tokens]
                        cur += t1
                        t0 = mem8[cur + js.JsonToken.kind]
                        if t0 == js.JSON_NUMBER then
                            t0 = mem32[cur + js.JsonToken.start]
                            t1 = mem32[cur + js.JsonToken.end_off]
                            endp = mem64[a0 + js.JsonDoc.src]
                            cur = endp
                            cur += t0
                            endp += t1

                            t0 = 0
                            mem64[stack + frame.neg] = t0
                            mem64[stack + frame.ndig] = t0
                            mem64[stack + frame.in_frac] = t0
                            mem64[stack + frame.exp10] = t0
                            mant = 0

                            if cur <u endp then
                                // Optional leading '-'
                                byt = mem8[cur]
                                if byt == 45 then
                                    t0 = 1
                                    mem64[stack + frame.neg] = t0
                                    cur += 1
                                end

                                // Parse integer + fractional digits
                                while cur <u endp do
                                    byt = mem8[cur]
                                    if byt == 46 then
                                        t0 = 1
                                        mem64[stack + frame.in_frac] = t0
                                        cur += 1
                                    else
                                        if byt >=u 48 then
                                            if byt <=u 57 then
                                                byt -= 48
                                                t0 = mem64[stack + frame.ndig]
                                                if t0 <u 18 then
                                                    t1 = mant
                                                    a0 = 10
                                                    t1 *= a0
                                                    t1 += byt
                                                    mant = t1
                                                    if mant ~= 0 then
                                                        t0 += 1
                                                        mem64[stack + frame.ndig] = t0
                                                    end
                                                    t1 = mem64[stack + frame.in_frac]
                                                    if t1 ~= 0 then
                                                        t0 = mem64[stack + frame.exp10]
                                                        t0 -= 1
                                                        mem64[stack + frame.exp10] = t0
                                                    end
                                                else
                                                    t1 = mem64[stack + frame.in_frac]
                                                    if t1 == 0 then
                                                        t0 = mem64[stack + frame.exp10]
                                                        t0 += 1
                                                        mem64[stack + frame.exp10] = t0
                                                    end
                                                end
                                                cur += 1
                                            else
                                                break
                                            end
                                        else
                                            break
                                        end
                                    end
                                end

                                // Optional exponent ('e' = 101, 'E' = 69)
                                if cur <u endp then
                                    byt = mem8[cur]
                                    t0 = 0
                                    if byt == 101 then
                                        t0 = 1
                                    end
                                    if byt == 69 then
                                        t0 = 1
                                    end
                                    if t0 ~= 0 then
                                        cur += 1
                                        byt = 0             // exp_neg flag
                                        if cur <u endp then
                                            t0 = mem8[cur]
                                            if t0 == 45 then
                                                byt = 1
                                                cur += 1
                                            else
                                                if t0 == 43 then
                                                    cur += 1
                                                end
                                            end
                                        end
                                        e_val = 0
                                        while cur <u endp do
                                            t0 = mem8[cur]
                                            if t0 >=u 48 then
                                                if t0 <=u 57 then
                                                    movi @t1, 10000
                                                    if e_val <u t1 then
                                                        t1 = 10
                                                        e_val *= t1
                                                        t0 -= 48
                                                        e_val += t0
                                                    end
                                                    cur += 1
                                                else
                                                    break
                                                end
                                            else
                                                break
                                            end
                                        end
                                        t0 = mem64[stack + frame.exp10]
                                        if byt ~= 0 then
                                            t0 -= e_val
                                        else
                                            t0 += e_val
                                        end
                                        mem64[stack + frame.exp10] = t0
                                    end
                                end

                                // Convert mantissa * 10^exp10 -> IEEE-754 f64 bits
                                if mant == 0 then
                                    t0 = fm.F64_ZERO
                                    mem64[stack + frame.val] = t0
                                    t0 = 1
                                    mem64[stack + frame.ok] = t0
                                else
                                    a0 = mant
                                    invoke fm.i64_to_f64
                                    mem64[stack + frame.val] = r0

                                    e_val = mem64[stack + frame.exp10]
                                    t0 = 308
                                    if e_val <=s t0 then
                                        t0 = -340
                                        if e_val <s t0 then
                                            t0 = fm.F64_ZERO
                                            mem64[stack + frame.val] = t0
                                            t0 = 1
                                            mem64[stack + frame.ok] = t0
                                        else
                                            if e_val >s 0 then
                                                a0 = e_val
                                                invoke _anim_pow10_f64
                                                t0 = r0
                                                a0 = mem64[stack + frame.val]
                                                a1 = t0
                                                invoke fm.f64_mul
                                                mem64[stack + frame.val] = r0
                                            else
                                                if e_val <s 0 then
                                                    // e_abs = -e_val
                                                    t0 = 0
                                                    t0 -= e_val
                                                    e_val = t0
                                                    if e_val >u 300 then
                                                        a0 = 300
                                                        invoke _anim_pow10_f64
                                                        t0 = r0
                                                        a0 = mem64[stack + frame.val]
                                                        a1 = t0
                                                        invoke fm.f64_div
                                                        mem64[stack + frame.val] = r0
                                                        e_val -= 300
                                                    end
                                                    if e_val >u 0 then
                                                        a0 = e_val
                                                        invoke _anim_pow10_f64
                                                        t0 = r0
                                                        a0 = mem64[stack + frame.val]
                                                        a1 = t0
                                                        invoke fm.f64_div
                                                        mem64[stack + frame.val] = r0
                                                    end
                                                end
                                            end
                                            t0 = 1
                                            mem64[stack + frame.ok] = t0
                                        end
                                    end
                                end

                                // Apply sign if negative
                                t0 = mem64[stack + frame.ok]
                                if t0 ~= 0 then
                                    t1 = mem64[stack + frame.neg]
                                    if t1 ~= 0 then
                                        a0 = mem64[stack + frame.val]
                                        invoke fm.f64_neg
                                        mem64[stack + frame.val] = r0
                                    end
                                end
                            end
                        end
                    end
                end
            end

            r0 = mem64[stack + frame.ok]
            r1 = mem64[stack + frame.val]
        end
        ret
    end

// ---- Helper 4: Build Column-Major 4x4 Matrix M = T * R(q) * S ----
// q4 is in glTF [qx, qy, qz, qw] order (normalized defensively).
align 4
_anim_trs_to_mat4:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(qx: u64, qy: u64, qz: u64, qw: u64, xx: u64, yy: u64, zz: u64, xy: u64, xz: u64, yz: u64, wx: u64, wy: u64, wz: u64, sx: u64, sy: u64, sz: u64), align 16
            let tp @ abi.s0, qp @ abi.s1, scp @ abi.s2, mp @ abi.s3
            tp = a0
            qp = a1
            scp = a2
            mp = a3

            // Load & normalize quaternion q = [qx, qy, qz, qw]
            t0 = mem64[qp + 0]
            mem64[stack + frame.qx] = t0
            t0 = mem64[qp + 8]
            mem64[stack + frame.qy] = t0
            t0 = mem64[qp + 16]
            mem64[stack + frame.qz] = t0
            t0 = mem64[qp + 24]
            mem64[stack + frame.qw] = t0

            a0 = mem64[stack + frame.qx]
            a1 = a0
            invoke fm.f64_mul
            mem64[stack + frame.xx] = r0

            a0 = mem64[stack + frame.qy]
            a1 = a0
            invoke fm.f64_mul
            mem64[stack + frame.yy] = r0

            a0 = mem64[stack + frame.qz]
            a1 = a0
            invoke fm.f64_mul
            mem64[stack + frame.zz] = r0

            a0 = mem64[stack + frame.qw]
            a1 = a0
            invoke fm.f64_mul
            mem64[stack + frame.wy] = r0

            a0 = mem64[stack + frame.xx]
            a1 = mem64[stack + frame.yy]
            invoke fm.f64_add
            t1 = r0
            a0 = t1
            a1 = mem64[stack + frame.zz]
            invoke fm.f64_add
            t1 = r0
            a0 = t1
            a1 = mem64[stack + frame.wy]
            invoke fm.f64_add
            t0 = r0
            a0 = t0
            invoke fm.f64_sqrt
            t0 = r0
            mem64[stack + frame.wx] = t0            // temp norm

            a0 = t0
            movi @a1, ANIM_F64_EPS12
            invoke fm.f64_cmp_gt
            t0 = r0
            if t0 ~= 0 then
                a0 = mem64[stack + frame.qx]
                a1 = mem64[stack + frame.wx]
                invoke fm.f64_div
                mem64[stack + frame.qx] = r0

                a0 = mem64[stack + frame.qy]
                a1 = mem64[stack + frame.wx]
                invoke fm.f64_div
                mem64[stack + frame.qy] = r0

                a0 = mem64[stack + frame.qz]
                a1 = mem64[stack + frame.wx]
                invoke fm.f64_div
                mem64[stack + frame.qz] = r0

                a0 = mem64[stack + frame.qw]
                a1 = mem64[stack + frame.wx]
                invoke fm.f64_div
                mem64[stack + frame.qw] = r0
            else
                t0 = fm.F64_ZERO
                mem64[stack + frame.qx] = t0
                mem64[stack + frame.qy] = t0
                mem64[stack + frame.qz] = t0
                movi @t0, fm.F64_ONE
                mem64[stack + frame.qw] = t0
            end

            // Products xx, yy, zz, xy, xz, yz, wx, wy, wz
            a0 = mem64[stack + frame.qx]
            a1 = a0
            invoke fm.f64_mul
            mem64[stack + frame.xx] = r0

            a0 = mem64[stack + frame.qy]
            a1 = a0
            invoke fm.f64_mul
            mem64[stack + frame.yy] = r0

            a0 = mem64[stack + frame.qz]
            a1 = a0
            invoke fm.f64_mul
            mem64[stack + frame.zz] = r0

            a0 = mem64[stack + frame.qx]
            a1 = mem64[stack + frame.qy]
            invoke fm.f64_mul
            mem64[stack + frame.xy] = r0

            a0 = mem64[stack + frame.qx]
            a1 = mem64[stack + frame.qz]
            invoke fm.f64_mul
            mem64[stack + frame.xz] = r0

            a0 = mem64[stack + frame.qy]
            a1 = mem64[stack + frame.qz]
            invoke fm.f64_mul
            mem64[stack + frame.yz] = r0

            a0 = mem64[stack + frame.qw]
            a1 = mem64[stack + frame.qx]
            invoke fm.f64_mul
            mem64[stack + frame.wx] = r0

            a0 = mem64[stack + frame.qw]
            a1 = mem64[stack + frame.qy]
            invoke fm.f64_mul
            mem64[stack + frame.wy] = r0

            a0 = mem64[stack + frame.qw]
            a1 = mem64[stack + frame.qz]
            invoke fm.f64_mul
            mem64[stack + frame.wz] = r0

            // Load scale
            t0 = mem64[scp + 0]
            mem64[stack + frame.sx] = t0
            t0 = mem64[scp + 8]
            mem64[stack + frame.sy] = t0
            t0 = mem64[scp + 16]
            mem64[stack + frame.sz] = t0

            // Col 0: [(1 - 2*(yy+zz))*sx, 2*(xy+wz)*sx, 2*(xz-wy)*sx, 0]
            a0 = mem64[stack + frame.yy]
            a1 = mem64[stack + frame.zz]
            invoke fm.f64_add
            t0 = r0
            a0 = t0
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            t0 = r0
            movi @a0, fm.F64_ONE
            a1 = t0
            invoke fm.f64_sub
            t0 = r0
            a0 = t0
            a1 = mem64[stack + frame.sx]
            invoke fm.f64_mul
            mem64[mp + 0] = r0

            a0 = mem64[stack + frame.xy]
            a1 = mem64[stack + frame.wz]
            invoke fm.f64_add
            t0 = r0
            a0 = t0
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            t0 = r0
            a0 = t0
            a1 = mem64[stack + frame.sx]
            invoke fm.f64_mul
            mem64[mp + 8] = r0

            a0 = mem64[stack + frame.xz]
            a1 = mem64[stack + frame.wy]
            invoke fm.f64_sub
            t0 = r0
            a0 = t0
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            t0 = r0
            a0 = t0
            a1 = mem64[stack + frame.sx]
            invoke fm.f64_mul
            mem64[mp + 16] = r0

            t0 = fm.F64_ZERO
            mem64[mp + 24] = t0

            // Col 1: [2*(xy-wz)*sy, (1 - 2*(xx+zz))*sy, 2*(yz+wx)*sy, 0]
            a0 = mem64[stack + frame.xy]
            a1 = mem64[stack + frame.wz]
            invoke fm.f64_sub
            t0 = r0
            a0 = t0
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            t0 = r0
            a0 = t0
            a1 = mem64[stack + frame.sy]
            invoke fm.f64_mul
            mem64[mp + 32] = r0

            a0 = mem64[stack + frame.xx]
            a1 = mem64[stack + frame.zz]
            invoke fm.f64_add
            t0 = r0
            a0 = t0
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            t0 = r0
            movi @a0, fm.F64_ONE
            a1 = t0
            invoke fm.f64_sub
            t0 = r0
            a0 = t0
            a1 = mem64[stack + frame.sy]
            invoke fm.f64_mul
            mem64[mp + 40] = r0

            a0 = mem64[stack + frame.yz]
            a1 = mem64[stack + frame.wx]
            invoke fm.f64_add
            t0 = r0
            a0 = t0
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            t0 = r0
            a0 = t0
            a1 = mem64[stack + frame.sy]
            invoke fm.f64_mul
            mem64[mp + 48] = r0

            t0 = fm.F64_ZERO
            mem64[mp + 56] = t0

            // Col 2: [2*(xz+wy)*sz, 2*(yz-wx)*sz, (1 - 2*(xx+yy))*sz, 0]
            a0 = mem64[stack + frame.xz]
            a1 = mem64[stack + frame.wy]
            invoke fm.f64_add
            t0 = r0
            a0 = t0
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            t0 = r0
            a0 = t0
            a1 = mem64[stack + frame.sz]
            invoke fm.f64_mul
            mem64[mp + 64] = r0

            a0 = mem64[stack + frame.yz]
            a1 = mem64[stack + frame.wx]
            invoke fm.f64_sub
            t0 = r0
            a0 = t0
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            t0 = r0
            a0 = t0
            a1 = mem64[stack + frame.sz]
            invoke fm.f64_mul
            mem64[mp + 72] = r0

            a0 = mem64[stack + frame.xx]
            a1 = mem64[stack + frame.yy]
            invoke fm.f64_add
            t0 = r0
            a0 = t0
            movi @a1, fm.F64_TWO
            invoke fm.f64_mul
            t0 = r0
            movi @a0, fm.F64_ONE
            a1 = t0
            invoke fm.f64_sub
            t0 = r0
            a0 = t0
            a1 = mem64[stack + frame.sz]
            invoke fm.f64_mul
            mem64[mp + 80] = r0

            t0 = fm.F64_ZERO
            mem64[mp + 88] = t0

            // Col 3: [tx, ty, tz, 1.0]
            t0 = mem64[tp + 0]
            mem64[mp + 96] = t0
            t0 = mem64[tp + 8]
            mem64[mp + 104] = t0
            t0 = mem64[tp + 16]
            mem64[mp + 112] = t0
            movi @t0, fm.F64_ONE
            mem64[mp + 120] = t0
        end
        ret
    end

// ---- Helper 5: Column-Major 4x4 f64 Matrix Multiply: out_C = A * B (non-aliasing) ----
align 4
_anim_mat4_mul:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(acc: u64, row: u64), align 16
            let ap @ abi.s0, bptr @ abi.s1, cp @ abi.s2, col @ abi.s3, k @ abi.s4
            ap = a0
            bptr = a1
            cp = a2

            col = 0
            while col <u 4 do
                t0 = 0
                mem64[stack + frame.row] = t0
                while t0 <u 4 do
                    t1 = fm.F64_ZERO
                    mem64[stack + frame.acc] = t1
                    k = 0
                    while k <u 4 do
                        // A[k*4 + row]
                        t0 = k
                        t0 <<= 2
                        t1 = mem64[stack + frame.row]
                        t0 += t1
                        t0 <<= 3
                        a0 = mem64[ap + t0]

                        // B[col*4 + k]
                        t0 = col
                        t0 <<= 2
                        t0 += k
                        t0 <<= 3
                        a1 = mem64[bptr + t0]

                        invoke fm.f64_mul
                        t0 = r0
                        a0 = mem64[stack + frame.acc]
                        a1 = t0
                        invoke fm.f64_add
                        mem64[stack + frame.acc] = r0

                        k += 1
                    end

                    // C[col*4 + row] = acc
                    t0 = col
                    t0 <<= 2
                    t1 = mem64[stack + frame.row]
                    t0 += t1
                    t0 <<= 3
                    t1 = mem64[stack + frame.acc]
                    mem64[cp + t0] = t1

                    t0 = mem64[stack + frame.row]
                    t0 += 1
                    mem64[stack + frame.row] = t0
                end
                col += 1
            end
        end
        ret
    end

// ---- Helper 6: Evaluate One Animation Channel at time_sec (wrapped modulo t_last) ----
// ch_desc7: [0]=path_kind(0=T,1=R,2=S), [1]=in_cnt, [2]=in_off, [3]=in_stride,
//           [4]=out_cnt, [5]=out_off, [6]=out_stride
align 4
_anim_eval_channel:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(bin_len: u64, t_sec: u64, pkind: u64, k_cnt: u64, in_off: u64, in_str: u64, out_off: u64, out_str: u64, eb: u64, t_wrap: u64, t_last: u64, t_k0: u64, t_k1: u64, k0: u64, k1: u64, alpha: u64, oma: u64, v0: u64[4], v1: u64[4], qres: u64[4], dot: u64, qlen: u64), align 16
            let binp @ abi.s0, dstp @ abi.s1, lo @ abi.s2, hi @ abi.s3, mid @ abi.s4
            binp = a0
            mem64[stack + frame.bin_len] = a1
            mem64[stack + frame.t_sec] = a2
            dstp = a4

            t0 = mem64[a3 + 0]
            mem64[stack + frame.pkind] = t0
            t1 = mem64[a3 + 8]
            mem64[stack + frame.k_cnt] = t1
            t0 = mem64[a3 + 16]
            mem64[stack + frame.in_off] = t0
            t0 = mem64[a3 + 24]
            if t0 <u 4 then
                t0 = 4
            end
            mem64[stack + frame.in_str] = t0

            lo = mem64[a3 + 32]                 // out_cnt
            t0 = mem64[a3 + 40]
            mem64[stack + frame.out_off] = t0

            // elem_bytes = 16 for rotation (pkind==1), else 12
            t1 = mem64[stack + frame.pkind]
            if t1 == 1 then
                t1 = 16
            else
                t1 = 12
            end
            mem64[stack + frame.eb] = t1
            t0 = mem64[a3 + 48]
            if t0 <u t1 then
                t0 = t1
            end
            mem64[stack + frame.out_str] = t0

            // Validate counts & BIN bounds up front
            hi = mem64[stack + frame.k_cnt]
            if hi >u 0 then
                if lo >=u hi then
                    // Check last input element: in_off + (K-1)*in_str + 4 <= bin_len
                    t0 = hi
                    t0 -= 1
                    t1 = mem64[stack + frame.in_str]
                    t0 *= t1
                    t1 = mem64[stack + frame.in_off]
                    t0 += t1
                    t0 += 4
                    t1 = mem64[stack + frame.bin_len]
                    if t0 <=u t1 then
                        // Check last output element: out_off + (K-1)*out_str + eb <= bin_len
                        t0 = hi
                        t0 -= 1
                        t1 = mem64[stack + frame.out_str]
                        t0 *= t1
                        t1 = mem64[stack + frame.out_off]
                        t0 += t1
                        t1 = mem64[stack + frame.eb]
                        t0 += t1
                        t1 = mem64[stack + frame.bin_len]
                        if t0 <=u t1 then
                            // Read t_last = times[K - 1]
                            t0 = hi
                            t0 -= 1
                            t1 = mem64[stack + frame.in_str]
                            t0 *= t1
                            t1 = mem64[stack + frame.in_off]
                            t0 += t1
                            a0 = mem32[binp + t0]
                            invoke fm.f32_to_f64_bits
                            mem64[stack + frame.t_last] = r0

                            // Wrap t_wrap = t_sec modulo t_last (if t_last > 0)
                            t0 = mem64[stack + frame.t_sec]
                            mem64[stack + frame.t_wrap] = t0
                            a0 = mem64[stack + frame.t_last]
                            a1 = fm.F64_ZERO
                            invoke fm.f64_cmp_gt
                            t0 = r0
                            if t0 ~= 0 then
                                a0 = mem64[stack + frame.t_sec]
                                a1 = mem64[stack + frame.t_last]
                                invoke fm.f64_div
                                t0 = r0
                                a0 = t0
                                invoke fm.f64_floor
                                t0 = r0
                                a0 = t0
                                a1 = mem64[stack + frame.t_last]
                                invoke fm.f64_mul
                                t0 = r0
                                a0 = mem64[stack + frame.t_sec]
                                a1 = t0
                                invoke fm.f64_sub
                                mem64[stack + frame.t_wrap] = r0
                            end

                            // Read t0 = times[0]
                            t0 = mem64[stack + frame.in_off]
                            a0 = mem32[binp + t0]
                            invoke fm.f32_to_f64_bits
                            mem64[stack + frame.t_k0] = r0

                            // Find bracketing [k0, k1] and linear alpha in [0, 1]
                            t0 = fm.F64_ZERO
                            mem64[stack + frame.alpha] = t0
                            if hi == 1 then
                                t0 = 0
                                mem64[stack + frame.k0] = t0
                                mem64[stack + frame.k1] = t0
                            else
                                a0 = mem64[stack + frame.t_wrap]
                                a1 = mem64[stack + frame.t_k0]
                                invoke fm.f64_cmp_le
                                t0 = r0
                                if t0 ~= 0 then
                                    t0 = 0
                                    mem64[stack + frame.k0] = t0
                                    mem64[stack + frame.k1] = t0
                                else
                                    a0 = mem64[stack + frame.t_wrap]
                                    a1 = mem64[stack + frame.t_last]
                                    invoke fm.f64_cmp_le
                                    t0 = r0
                                    if t0 == 0 then
                                        t0 = hi
                                        t0 -= 1
                                        mem64[stack + frame.k0] = t0
                                        mem64[stack + frame.k1] = t0
                                    else
                                        // Binary search: invariant times[lo] <= t_wrap <= times[hi]
                                        lo = 0
                                        hi -= 1
                                        while lo <u hi do
                                            t0 = lo
                                            t0 += 1
                                            if t0 >=u hi then
                                                break
                                            end
                                            mid = lo
                                            mid += hi
                                            mid >>= 1
                                            t0 = mid
                                            t1 = mem64[stack + frame.in_str]
                                            t0 *= t1
                                            t1 = mem64[stack + frame.in_off]
                                            t0 += t1
                                            a0 = mem32[binp + t0]
                                            invoke fm.f32_to_f64_bits
                                            t0 = r0
                                            a0 = t0
                                            a1 = mem64[stack + frame.t_wrap]
                                            invoke fm.f64_cmp_le
                                            t0 = r0
                                            if t0 ~= 0 then
                                                lo = mid
                                            else
                                                hi = mid
                                            end
                                        end
                                        mem64[stack + frame.k0] = lo
                                        mem64[stack + frame.k1] = hi

                                        // Compute alpha = (t_wrap - times[k0]) / (times[k1] - times[k0])
                                        t0 = lo
                                        t1 = mem64[stack + frame.in_str]
                                        t0 *= t1
                                        t1 = mem64[stack + frame.in_off]
                                        t0 += t1
                                        a0 = mem32[binp + t0]
                                        invoke fm.f32_to_f64_bits
                                        mem64[stack + frame.t_k0] = r0

                                        t0 = hi
                                        t1 = mem64[stack + frame.in_str]
                                        t0 *= t1
                                        t1 = mem64[stack + frame.in_off]
                                        t0 += t1
                                        a0 = mem32[binp + t0]
                                        invoke fm.f32_to_f64_bits
                                        mem64[stack + frame.t_k1] = r0

                                        a0 = mem64[stack + frame.t_k1]
                                        a1 = mem64[stack + frame.t_k0]
                                        invoke fm.f64_sub
                                        t0 = r0
                                        mem64[stack + frame.dot] = t0       // reuse dot slot for dt

                                        a0 = t0
                                        movi @a1, ANIM_F64_EPS12
                                        invoke fm.f64_cmp_gt
                                        t0 = r0
                                        if t0 ~= 0 then
                                            a0 = mem64[stack + frame.t_wrap]
                                            a1 = mem64[stack + frame.t_k0]
                                            invoke fm.f64_sub
                                            t0 = r0
                                            a0 = t0
                                            a1 = mem64[stack + frame.dot]
                                            invoke fm.f64_div
                                            t0 = r0
                                            // Clamp alpha to [0.0, 1.0]
                                            a0 = t0
                                            a1 = fm.F64_ZERO
                                            invoke fm.f64_max
                                            t0 = r0
                                            a0 = t0
                                            movi @a1, fm.F64_ONE
                                            invoke fm.f64_min
                                            mem64[stack + frame.alpha] = r0
                                        end
                                    end
                                end
                            end

                            // oma = 1.0 - alpha
                            movi @a0, fm.F64_ONE
                            a1 = mem64[stack + frame.alpha]
                            invoke fm.f64_sub
                            mem64[stack + frame.oma] = r0

                            // Load v0[0..nc-1] and v1[0..nc-1] (nc = 4 for rotation, 3 for T/S)
                            t0 = mem64[stack + frame.pkind]
                            if t0 == 1 then
                                hi = 4
                            else
                                hi = 3
                            end

                            lo = 0
                            while lo <u hi do
                                // v0[lo]
                                t0 = mem64[stack + frame.k0]
                                t1 = mem64[stack + frame.out_str]
                                t0 *= t1
                                t1 = mem64[stack + frame.out_off]
                                t0 += t1
                                t1 = lo
                                t1 <<= 2
                                t0 += t1
                                a0 = mem32[binp + t0]
                                invoke fm.f32_to_f64_bits
                                t0 = r0
                                addr_stack @mid, frame.v0
                                t1 = lo
                                t1 <<= 3
                                mem64[mid + t1] = t0

                                // v1[lo]
                                t0 = mem64[stack + frame.k1]
                                t1 = mem64[stack + frame.out_str]
                                t0 *= t1
                                t1 = mem64[stack + frame.out_off]
                                t0 += t1
                                t1 = lo
                                t1 <<= 2
                                t0 += t1
                                a0 = mem32[binp + t0]
                                invoke fm.f32_to_f64_bits
                                t0 = r0
                                addr_stack @mid, frame.v1
                                t1 = lo
                                t1 <<= 3
                                mem64[mid + t1] = t0

                                lo += 1
                            end

                            t0 = mem64[stack + frame.pkind]
                            if t0 ~= 1 then
                                // Translation / Scale: linear lerp (1 - alpha)*v0 + alpha*v1
                                lo = 0
                                while lo <u 3 do
                                    t1 = lo
                                    t1 <<= 3
                                    addr_stack @mid, frame.v0
                                    a0 = mem64[mid + t1]
                                    a1 = mem64[stack + frame.oma]
                                    invoke fm.f64_mul
                                    mem64[stack + frame.dot] = r0

                                    t1 = lo
                                    t1 <<= 3
                                    addr_stack @mid, frame.v1
                                    a0 = mem64[mid + t1]
                                    a1 = mem64[stack + frame.alpha]
                                    invoke fm.f64_mul
                                    t0 = r0

                                    a0 = mem64[stack + frame.dot]
                                    a1 = t0
                                    invoke fm.f64_add
                                    t0 = r0
                                    t1 = lo
                                    t1 <<= 3
                                    mem64[dstp + t1] = t0

                                    lo += 1
                                end
                            else
                                // Rotation: shortest-arc normalized nlerp
                                t0 = fm.F64_ZERO
                                mem64[stack + frame.dot] = t0
                                lo = 0
                                while lo <u 4 do
                                    t1 = lo
                                    t1 <<= 3
                                    addr_stack @mid, frame.v0
                                    a0 = mem64[mid + t1]
                                    addr_stack @mid, frame.v1
                                    a1 = mem64[mid + t1]
                                    invoke fm.f64_mul
                                    t0 = r0
                                    a0 = mem64[stack + frame.dot]
                                    a1 = t0
                                    invoke fm.f64_add
                                    mem64[stack + frame.dot] = r0
                                    lo += 1
                                end

                                // If dot < 0.0, negate v1[0..3]
                                a0 = mem64[stack + frame.dot]
                                a1 = fm.F64_ZERO
                                invoke fm.f64_cmp_lt
                                t0 = r0
                                if t0 ~= 0 then
                                    lo = 0
                                    while lo <u 4 do
                                        t1 = lo
                                        t1 <<= 3
                                        addr_stack @mid, frame.v1
                                        a0 = mem64[mid + t1]
                                        invoke fm.f64_neg
                                        t0 = r0
                                        t1 = lo
                                        t1 <<= 3
                                        addr_stack @mid, frame.v1
                                        mem64[mid + t1] = t0
                                        lo += 1
                                    end
                                end

                                // Blend qres[c] = oma*v0[c] + alpha*v1[c] and accumulate norm^2
                                t0 = fm.F64_ZERO
                                mem64[stack + frame.qlen] = t0
                                lo = 0
                                while lo <u 4 do
                                    t1 = lo
                                    t1 <<= 3
                                    addr_stack @mid, frame.v0
                                    a0 = mem64[mid + t1]
                                    a1 = mem64[stack + frame.oma]
                                    invoke fm.f64_mul
                                    mem64[stack + frame.dot] = r0

                                    t1 = lo
                                    t1 <<= 3
                                    addr_stack @mid, frame.v1
                                    a0 = mem64[mid + t1]
                                    a1 = mem64[stack + frame.alpha]
                                    invoke fm.f64_mul
                                    t0 = r0

                                    a0 = mem64[stack + frame.dot]
                                    a1 = t0
                                    invoke fm.f64_add
                                    t0 = r0
                                    t1 = lo
                                    t1 <<= 3
                                    addr_stack @mid, frame.qres
                                    mem64[mid + t1] = t0

                                    a0 = t0
                                    a1 = t0
                                    invoke fm.f64_mul
                                    t0 = r0
                                    a0 = mem64[stack + frame.qlen]
                                    a1 = t0
                                    invoke fm.f64_add
                                    mem64[stack + frame.qlen] = r0

                                    lo += 1
                                end

                                // Normalize qres -> dstp[0..3]
                                a0 = mem64[stack + frame.qlen]
                                invoke fm.f64_sqrt
                                mem64[stack + frame.qlen] = r0

                                a0 = r0
                                movi @a1, ANIM_F64_EPS12
                                invoke fm.f64_cmp_gt
                                t0 = r0
                                if t0 ~= 0 then
                                    lo = 0
                                    while lo <u 4 do
                                        t1 = lo
                                        t1 <<= 3
                                        addr_stack @mid, frame.qres
                                        a0 = mem64[mid + t1]
                                        a1 = mem64[stack + frame.qlen]
                                        invoke fm.f64_div
                                        t0 = r0
                                        t1 = lo
                                        t1 <<= 3
                                        mem64[dstp + t1] = t0
                                        lo += 1
                                    end
                                else
                                    t0 = fm.F64_ZERO
                                    mem64[dstp + 0] = t0
                                    mem64[dstp + 8] = t0
                                    mem64[dstp + 16] = t0
                                    movi @t0, fm.F64_ONE
                                    mem64[dstp + 24] = t0
                                end
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// ---- Helper 7: 4-Bone Linear Blend Skinning + glTF Y-up -> Regigigas Z-up Conversion ----
align 4
_anim_skin_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vcnt: u64, jcnt: u64, rest_p: u64, jnt_p: u64, wgt_p: u64, vx_p: u64, vy_p: u64, vz_p: u64, post_rz: u64, has_rot: u64, cos_rz: u64, sin_rz: u64, ptx: u64, pty: u64, ptz: u64, rx: u64, ry: u64, rz: u64, px: u64, py: u64, pz: u64, zx: u64, zy: u64, zz: u64, w: u64, acc: u64, any_w: u64), align 16
            let skin_p @ abi.s0, vi @ abi.s1, k @ abi.s2, mp @ abi.s3, jp @ abi.s4
            skin_p = a2
            mem64[stack + frame.vx_p] = a3
            mem64[stack + frame.vy_p] = a4
            mem64[stack + frame.vz_p] = a5

            t0 = mem32[a1 + abi0.MeshExtra.joint_count]
            mem64[stack + frame.jcnt] = t0

            // Clamp vertex count to min(extra.vert_count, mesh.vert_count)
            t0 = mem32[a1 + abi0.MeshExtra.vert_count]
            t1 = mem32[a0 + abi0.EditMesh.vert_count]
            if t1 <u t0 then
                t0 = t1
            end
            mem64[stack + frame.vcnt] = t0

            t0 = mem64[a1 + abi0.MeshExtra.rest_xyz]
            mem64[stack + frame.rest_p] = t0
            t0 = mem64[a1 + abi0.MeshExtra.joints]
            mem64[stack + frame.jnt_p] = t0
            t0 = mem64[a1 + abi0.MeshExtra.weights]
            mem64[stack + frame.wgt_p] = t0

            t0 = mem64[a1 + abi0.MeshExtra.post_rot_z]
            mem64[stack + frame.post_rz] = t0
            t0 = mem64[a1 + abi0.MeshExtra.post_tx]
            mem64[stack + frame.ptx] = t0
            t0 = mem64[a1 + abi0.MeshExtra.post_ty]
            mem64[stack + frame.pty] = t0
            t0 = mem64[a1 + abi0.MeshExtra.post_tz]
            mem64[stack + frame.ptz] = t0

            // Precompute cos/sin(post_rot_z) ONCE before vertex loop
            t0 = 0
            mem64[stack + frame.has_rot] = t0
            t0 = mem64[stack + frame.post_rz]
            movi @t1, fm.F64_ABS_MASK
            t0 &= t1
            if t0 ~= 0 then
                t0 = 1
                mem64[stack + frame.has_rot] = t0
                a0 = mem64[stack + frame.post_rz]
                invoke fm.f64_cos
                mem64[stack + frame.cos_rz] = r0
                a0 = mem64[stack + frame.post_rz]
                invoke fm.f64_sin
                mem64[stack + frame.sin_rz] = r0
            end

            vi = 0
            t0 = mem64[stack + frame.vcnt]
            while vi <u t0 do
                // Load rest_xyz[vi] (glTF Y-up f32 -> f64)
                mp = vi
                t1 = 12
                mp *= t1
                t1 = mem64[stack + frame.rest_p]
                mp += t1

                a0 = mem32[mp + 0]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.rx] = r0

                a0 = mem32[mp + 4]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.ry] = r0

                a0 = mem32[mp + 8]
                invoke fm.f32_to_f64_bits
                mem64[stack + frame.rz] = r0

                t0 = fm.F64_ZERO
                mem64[stack + frame.px] = t0
                mem64[stack + frame.py] = t0
                mem64[stack + frame.pz] = t0
                t0 = 0
                mem64[stack + frame.any_w] = t0

                k = 0
                while k <u 4 do
                    // w = weights[vi*4 + k]
                    t0 = vi
                    t0 <<= 4
                    t1 = k
                    t1 <<= 2
                    t0 += t1
                    t1 = mem64[stack + frame.wgt_p]
                    t0 += t1
                    a0 = mem32[t0]
                    invoke fm.f32_to_f64_bits
                    mem64[stack + frame.w] = r0

                    // Skip weight slots with w <= 1e-6
                    a0 = r0
                    movi @a1, ANIM_F64_EPS_W
                    invoke fm.f64_cmp_gt
                    t0 = r0
                    if t0 ~= 0 then
                        // j = joints[vi*4 + k] (u16)
                        t0 = vi
                        t0 <<= 3
                        t1 = k
                        t1 <<= 1
                        t0 += t1
                        t1 = mem64[stack + frame.jnt_p]
                        t0 += t1
                        jp = mem16[t0]

                        t1 = mem64[stack + frame.jcnt]
                        if jp <u t1 then
                            t0 = 1
                            mem64[stack + frame.any_w] = t0

                            // mp = skin_p + jp * 128 (column-major 4x4 f64)
                            mp = jp
                            mp <<= 7
                            mp += skin_p

                            // tx = M[0]*rx + M[4]*ry + M[8]*rz + M[12]
                            a0 = mem64[mp + 0]
                            a1 = mem64[stack + frame.rx]
                            invoke fm.f64_mul
                            mem64[stack + frame.acc] = r0

                            a0 = mem64[mp + 32]
                            a1 = mem64[stack + frame.ry]
                            invoke fm.f64_mul
                            t0 = r0
                            a0 = mem64[stack + frame.acc]
                            a1 = t0
                            invoke fm.f64_add
                            mem64[stack + frame.acc] = r0

                            a0 = mem64[mp + 64]
                            a1 = mem64[stack + frame.rz]
                            invoke fm.f64_mul
                            t0 = r0
                            a0 = mem64[stack + frame.acc]
                            a1 = t0
                            invoke fm.f64_add
                            t0 = r0
                            a0 = t0
                            a1 = mem64[mp + 96]
                            invoke fm.f64_add
                            t0 = r0
                            a0 = t0
                            a1 = mem64[stack + frame.w]
                            invoke fm.f64_mul
                            t0 = r0
                            a0 = mem64[stack + frame.px]
                            a1 = t0
                            invoke fm.f64_add
                            mem64[stack + frame.px] = r0

                            // ty = M[1]*rx + M[5]*ry + M[9]*rz + M[13]
                            a0 = mem64[mp + 8]
                            a1 = mem64[stack + frame.rx]
                            invoke fm.f64_mul
                            mem64[stack + frame.acc] = r0

                            a0 = mem64[mp + 40]
                            a1 = mem64[stack + frame.ry]
                            invoke fm.f64_mul
                            t0 = r0
                            a0 = mem64[stack + frame.acc]
                            a1 = t0
                            invoke fm.f64_add
                            mem64[stack + frame.acc] = r0

                            a0 = mem64[mp + 72]
                            a1 = mem64[stack + frame.rz]
                            invoke fm.f64_mul
                            t0 = r0
                            a0 = mem64[stack + frame.acc]
                            a1 = t0
                            invoke fm.f64_add
                            t0 = r0
                            a0 = t0
                            a1 = mem64[mp + 104]
                            invoke fm.f64_add
                            t0 = r0
                            a0 = t0
                            a1 = mem64[stack + frame.w]
                            invoke fm.f64_mul
                            t0 = r0
                            a0 = mem64[stack + frame.py]
                            a1 = t0
                            invoke fm.f64_add
                            mem64[stack + frame.py] = r0

                            // tz = M[2]*rx + M[6]*ry + M[10]*rz + M[14]
                            a0 = mem64[mp + 16]
                            a1 = mem64[stack + frame.rx]
                            invoke fm.f64_mul
                            mem64[stack + frame.acc] = r0

                            a0 = mem64[mp + 48]
                            a1 = mem64[stack + frame.ry]
                            invoke fm.f64_mul
                            t0 = r0
                            a0 = mem64[stack + frame.acc]
                            a1 = t0
                            invoke fm.f64_add
                            mem64[stack + frame.acc] = r0

                            a0 = mem64[mp + 80]
                            a1 = mem64[stack + frame.rz]
                            invoke fm.f64_mul
                            t0 = r0
                            a0 = mem64[stack + frame.acc]
                            a1 = t0
                            invoke fm.f64_add
                            t0 = r0
                            a0 = t0
                            a1 = mem64[mp + 112]
                            invoke fm.f64_add
                            t0 = r0
                            a0 = t0
                            a1 = mem64[stack + frame.w]
                            invoke fm.f64_mul
                            t0 = r0
                            a0 = mem64[stack + frame.pz]
                            a1 = t0
                            invoke fm.f64_add
                            mem64[stack + frame.pz] = r0
                        end
                    end

                    k += 1
                end

                // Fallback to rest position if vertex had zero active weights
                t0 = mem64[stack + frame.any_w]
                if t0 == 0 then
                    t0 = mem64[stack + frame.rx]
                    mem64[stack + frame.px] = t0
                    t0 = mem64[stack + frame.ry]
                    mem64[stack + frame.py] = t0
                    t0 = mem64[stack + frame.rz]
                    mem64[stack + frame.pz] = t0
                end

                // glTF Y-up (px, py, pz) -> Regigigas Z-up (zx=px, zy=-pz, zz=py)
                t0 = mem64[stack + frame.px]
                mem64[stack + frame.zx] = t0
                a0 = mem64[stack + frame.pz]
                invoke fm.f64_neg
                mem64[stack + frame.zy] = r0
                t0 = mem64[stack + frame.py]
                mem64[stack + frame.zz] = t0

                // Optional post-skin Z rotation: x' = zx*cos - zy*sin, y' = zx*sin + zy*cos
                t0 = mem64[stack + frame.has_rot]
                if t0 ~= 0 then
                    a0 = mem64[stack + frame.zx]
                    a1 = mem64[stack + frame.cos_rz]
                    invoke fm.f64_mul
                    mem64[stack + frame.acc] = r0
                    a0 = mem64[stack + frame.zy]
                    a1 = mem64[stack + frame.sin_rz]
                    invoke fm.f64_mul
                    t0 = r0
                    a0 = mem64[stack + frame.acc]
                    a1 = t0
                    invoke fm.f64_sub
                    mem64[stack + frame.px] = r0

                    a0 = mem64[stack + frame.zx]
                    a1 = mem64[stack + frame.sin_rz]
                    invoke fm.f64_mul
                    mem64[stack + frame.acc] = r0
                    a0 = mem64[stack + frame.zy]
                    a1 = mem64[stack + frame.cos_rz]
                    invoke fm.f64_mul
                    t0 = r0
                    a0 = mem64[stack + frame.acc]
                    a1 = t0
                    invoke fm.f64_add
                    mem64[stack + frame.zy] = r0

                    t0 = mem64[stack + frame.px]
                    mem64[stack + frame.zx] = t0
                end

                // Optional post-skin translation (post_tx, post_ty, post_tz)
                t0 = mem64[stack + frame.ptx]
                movi @t1, fm.F64_ABS_MASK
                t0 &= t1
                if t0 ~= 0 then
                    a0 = mem64[stack + frame.zx]
                    a1 = mem64[stack + frame.ptx]
                    invoke fm.f64_add
                    mem64[stack + frame.zx] = r0
                end

                t0 = mem64[stack + frame.pty]
                movi @t1, fm.F64_ABS_MASK
                t0 &= t1
                if t0 ~= 0 then
                    a0 = mem64[stack + frame.zy]
                    a1 = mem64[stack + frame.pty]
                    invoke fm.f64_add
                    mem64[stack + frame.zy] = r0
                end

                t0 = mem64[stack + frame.ptz]
                movi @t1, fm.F64_ABS_MASK
                t0 &= t1
                if t0 ~= 0 then
                    a0 = mem64[stack + frame.zz]
                    a1 = mem64[stack + frame.ptz]
                    invoke fm.f64_add
                    mem64[stack + frame.zz] = r0
                end

                t1 = vi
                t1 <<= 3
                t0 = mem64[stack + frame.zx]
                mp = mem64[stack + frame.vx_p]
                mem64[mp + t1] = t0

                t0 = mem64[stack + frame.zy]
                mp = mem64[stack + frame.vy_p]
                mem64[mp + t1] = t0

                t0 = mem64[stack + frame.zz]
                mp = mem64[stack + frame.vz_p]
                mem64[mp + t1] = t0

                vi += 1
                t0 = mem64[stack + frame.vcnt]
            end
        end
        ret
    end

// ---- Public 1: glb_apply_anim_buf(arg0=*u8 anim_glb_data, arg1=anim_len, arg2=time_sec_f64, arg3=*EditMesh mesh) -> ret0=REGI_OK|err ----
align 4
glb_apply_anim_buf:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(doc: u8[32], chunks: u8[32], d_p: u64, d_len: u64, t_sec: u64, j_p: u64, j_len: u64, bin_p: u64, bin_len: u64, tok_p: u64, extra_p: u64, jcnt: u64, anim_ncnt: u64, num_nodes: u64, anim_node: u64, nodes_t: i64, anims_t: i64, accs_t: i64, bvs_t: i64, samps_t: i64, cur_t: i64, sub_t: i64, targ_t: i64, samp_t: i64, n_idx: u64, pkind: u64, info3: u64[4], ch_desc: u64[7], pass: u64, all_done: u64, res: i64), align 16
            let mp @ abi.s0, docp @ abi.s1, scr @ abi.s2, idx @ abi.s3, cur @ abi.s4
            mem64[stack + frame.d_p] = a0
            mem64[stack + frame.d_len] = a1
            mem64[stack + frame.t_sec] = a2
            mp = a3
            addr_stack @docp, frame.doc
            t0 = abi0.REGI_ERR_INVAL
            mem64[stack + frame.res] = t0

            // 1. Validate inputs, EditMesh flags & MeshExtra skinning buffers
            if a0 ~= 0 then
            if mp ~= 0 then
            if a1 >=u 28 then
                t0 = mem32[mp + abi0.EditMesh.flags]
                t0 &= abi0.MESH_FLAG_HAS_EXTRA
                if t0 ~= 0 then
                    cur = mem64[mp + abi0.EditMesh.name_off]
                    if cur ~= 0 then
                        mem64[stack + frame.extra_p] = cur
                        t0 = mem64[cur + abi0.MeshExtra.rest_xyz]
                        if t0 ~= 0 then
                        t0 = mem64[cur + abi0.MeshExtra.joints]
                        if t0 ~= 0 then
                        t0 = mem64[cur + abi0.MeshExtra.weights]
                        if t0 ~= 0 then
                        t0 = mem64[cur + abi0.MeshExtra.ibms]
                        if t0 ~= 0 then
                            t0 = mem32[cur + abi0.MeshExtra.joint_count]
                            if t0 >u 0 then
                            if t0 <=u ANIM_MAX_JOINTS then
                                mem64[stack + frame.jcnt] = t0
                                t1 = mem32[cur + abi0.MeshExtra.vert_count]
                                if t1 >u 0 then
                                    // 2. Validate GLB 12B header + JSON chunk + BIN chunk
                                    a0 = mem64[stack + frame.d_p]
                                    a1 = mem64[stack + frame.d_len]
                                    addr_stack @a2, frame.chunks
                                    invoke iou.glb_parse_chunks
                                    if r0 ~= 0 then
                                        addr_stack @t1, frame.chunks
                                        t0 = mem64[t1 + iou.GlbChunks.bin_ptr]
                                        if t0 ~= 0 then
                                            mem64[stack + frame.bin_p] = t0
                                            t0 = mem64[t1 + iou.GlbChunks.bin_len]
                                            mem64[stack + frame.bin_len] = t0
                                            t0 = mem64[t1 + iou.GlbChunks.json_ptr]
                                            mem64[stack + frame.j_p] = t0
                                            t0 = mem64[t1 + iou.GlbChunks.json_len]
                                            mem64[stack + frame.j_len] = t0

                                            // 2b. Build bone-name -> anim-node joint_map if mesh has bone_names & joint_map
                                            t1 = mem64[stack + frame.extra_p]
                                            t0 = mem64[t1 + abi0.MeshExtra.bone_names]
                                            if t0 ~= 0 then
                                                t0 = mem64[t1 + abi0.MeshExtra.joint_map]
                                                if t0 ~= 0 then
                                                    a0 = mem64[stack + frame.j_p]
                                                    a1 = mem64[stack + frame.j_len]
                                                    a2 = t1
                                                    invoke _anim_build_joint_map
                                                end
                                            end

                                            // 3. Allocate JSON token arena & parse JSON chunk
                                            movi @a0, ANIM_TOKS_BYTES
                                            a1 = sys.PROT_READ | sys.PROT_WRITE
                                            invoke linux.mmap_anon
                                            t0 = r0
                                            if t0 >=s 0 then
                                                                    mem64[stack + frame.tok_p] = t0

                                                                    a0 = mem64[stack + frame.j_p]
                                                                    a1 = mem64[stack + frame.j_len]
                                                                    a2 = t0
                                                                    movi @a3, ANIM_MAX_TOKS
                                                                    a4 = docp
                                                                    invoke js.parse
                                                                    t0 = r0
                                                                    if t0 ~= 0 then
                                                                        // 4. Allocate 256 KiB scratch mmap
                                                                        movi @a0, ANIM_SCRATCH_BYTES
                                                                        a1 = sys.PROT_READ | sys.PROT_WRITE
                                                                        invoke linux.mmap_anon
                                                                        scr = r0
                                                                        if scr >=s 0 then
                                                                            // Lookup root "nodes", "animations", "accessors", "bufferViews"
                                                                            a0 = docp
                                                                            a1 = 0
                                                                            addr @a2, s_ak_nodes
                                                                            invoke js.object_get
                                                                            mem64[stack + frame.nodes_t] = r0

                                                                            a0 = docp
                                                                            a1 = 0
                                                                            addr @a2, s_ak_animations
                                                                            invoke js.object_get
                                                                            mem64[stack + frame.anims_t] = r0

                                                                            a0 = docp
                                                                            a1 = 0
                                                                            addr @a2, s_ak_accessors
                                                                            invoke js.object_get
                                                                            mem64[stack + frame.accs_t] = r0

                                                                            a0 = docp
                                                                            a1 = 0
                                                                            addr @a2, s_ak_bufferViews
                                                                            invoke js.object_get
                                                                            mem64[stack + frame.bvs_t] = r0

                                                                            t0 = mem64[stack + frame.nodes_t]
                                                                            if t0 >=s 0 then
                                                                            t0 = mem64[stack + frame.anims_t]
                                                                            if t0 >=s 0 then
                                                                            t0 = mem64[stack + frame.accs_t]
                                                                            if t0 >=s 0 then
                                                                            t0 = mem64[stack + frame.bvs_t]
                                                                            if t0 >=s 0 then
                                                                                // 5. Init parent[0..255]=-1, world_done=0, local_t=(0,0,0), local_r=(0,0,0,1), local_s=(1,1,1)
                                                                                idx = 0
                                                                                while idx <u ANIM_MAX_JOINTS do
                                                                                    t0 = idx
                                                                                    t0 <<= 2
                                                                                    movi @t1, 0xFFFFFFFF
                                                                                    mem32[scr + t0] = t1:32

                                                                                    t0 = idx
                                                                                    t0 += SCR_WDONE
                                                                                    t1 = 0
                                                                                    mem8[scr + t0] = t1

                                                                                    // local_t[idx*3] = (0,0,0)
                                                                                    t0 = idx
                                                                                    t1 = 24
                                                                                    t0 *= t1
                                                                                    movi @t1, SCR_LOCAL_T
                                                                                    t0 += t1
                                                                                    t1 = fm.F64_ZERO
                                                                                    mem64[scr + t0] = t1
                                                                                    t0 += 8
                                                                                    mem64[scr + t0] = t1
                                                                                    t0 += 8
                                                                                    mem64[scr + t0] = t1

                                                                                    // local_r[idx*4] = (0,0,0,1)
                                                                                    t0 = idx
                                                                                    t0 <<= 5
                                                                                    movi @t1, SCR_LOCAL_R
                                                                                    t0 += t1
                                                                                    t1 = fm.F64_ZERO
                                                                                    mem64[scr + t0] = t1
                                                                                    t0 += 8
                                                                                    mem64[scr + t0] = t1
                                                                                    t0 += 8
                                                                                    mem64[scr + t0] = t1
                                                                                    t0 += 8
                                                                                    movi @t1, fm.F64_ONE
                                                                                    mem64[scr + t0] = t1

                                                                                    // local_s[idx*3] = (1,1,1)
                                                                                    t0 = idx
                                                                                    t1 = 24
                                                                                    t0 *= t1
                                                                                    movi @t1, SCR_LOCAL_S
                                                                                    t0 += t1
                                                                                    movi @t1, fm.F64_ONE
                                                                                    mem64[scr + t0] = t1
                                                                                    t0 += 8
                                                                                    mem64[scr + t0] = t1
                                                                                    t0 += 8
                                                                                    mem64[scr + t0] = t1

                                                                                    idx += 1
                                                                                end

                                                                                // 6. Walk nodes[0..N-1]: children, translation, rotation, scale
                                                                                a0 = docp
                                                                                a1 = mem64[stack + frame.nodes_t]
                                                                                invoke js.first_child
                                                                                mem64[stack + frame.cur_t] = r0
                                                                                idx = 0
                                                                                t0 = mem64[stack + frame.cur_t]
                                                                                while t0 >=s 0 do
                                                                                    if idx >=u ANIM_MAX_JOINTS then
                                                                                        break
                                                                                    end

                                                                                    // children
                                                                                    a0 = docp
                                                                                    a1 = t0
                                                                                    addr @a2, s_ak_children
                                                                                    invoke js.object_get
                                                                                    t0 = r0
                                                                                    if t0 >=s 0 then
                                                                                        a0 = docp
                                                                                        a1 = t0
                                                                                        invoke js.first_child
                                                                                        mem64[stack + frame.sub_t] = r0
                                                                                        t0 = r0
                                                                                        while t0 >=s 0 do
                                                                                            a0 = docp
                                                                                            a1 = t0
                                                                                            invoke js.as_u32
                                                                                            t0 = r0
                                                                                            t1 = r1
                                                                                            if t0 ~= 0 then
                                                                                                if t1 <u ANIM_MAX_JOINTS then
                                                                                                    t1 <<= 2
                                                                                                    mem32[scr + t1] = idx:32
                                                                                                end
                                                                                            end
                                                                                            a0 = docp
                                                                                            a1 = mem64[stack + frame.sub_t]
                                                                                            invoke js.next
                                                                                            mem64[stack + frame.sub_t] = r0
                                                                                            t0 = r0
                                                                                        end
                                                                                    end

                                                                                    // translation [tx, ty, tz]
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.cur_t]
                                                                                    addr @a2, s_ak_translation
                                                                                    invoke js.object_get
                                                                                    t0 = r0
                                                                                    if t0 >=s 0 then
                                                                                        a0 = docp
                                                                                        a1 = t0
                                                                                        invoke js.first_child
                                                                                        mem64[stack + frame.sub_t] = r0
                                                                                        cur = 0
                                                                                        t0 = r0
                                                                                        while t0 >=s 0 do
                                                                                            if cur >=u 3 then
                                                                                                break
                                                                                            end
                                                                                            a0 = docp
                                                                                            a1 = t0
                                                                                            invoke _anim_json_tok_f64
                                                                                            t0 = r0
                                                                                            t1 = r1
                                                                                            if t0 ~= 0 then
                                                                                                t0 = idx
                                                                                                a0 = 24
                                                                                                t0 *= a0
                                                                                                movi @a0, SCR_LOCAL_T
                                                                                                t0 += a0
                                                                                                a1 = cur
                                                                                                a1 <<= 3
                                                                                                t0 += a1
                                                                                                mem64[scr + t0] = t1
                                                                                            end
                                                                                            a0 = docp
                                                                                            a1 = mem64[stack + frame.sub_t]
                                                                                            invoke js.next
                                                                                            mem64[stack + frame.sub_t] = r0
                                                                                            t0 = r0
                                                                                            cur += 1
                                                                                        end
                                                                                    end

                                                                                    // rotation [qx, qy, qz, qw]
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.cur_t]
                                                                                    addr @a2, s_ak_rotation
                                                                                    invoke js.object_get
                                                                                    t0 = r0
                                                                                    if t0 >=s 0 then
                                                                                        a0 = docp
                                                                                        a1 = t0
                                                                                        invoke js.first_child
                                                                                        mem64[stack + frame.sub_t] = r0
                                                                                        cur = 0
                                                                                        t0 = r0
                                                                                        while t0 >=s 0 do
                                                                                            if cur >=u 4 then
                                                                                                break
                                                                                            end
                                                                                            a0 = docp
                                                                                            a1 = t0
                                                                                            invoke _anim_json_tok_f64
                                                                                            t0 = r0
                                                                                            t1 = r1
                                                                                            if t0 ~= 0 then
                                                                                                t0 = idx
                                                                                                t0 <<= 5
                                                                                                movi @a0, SCR_LOCAL_R
                                                                                                t0 += a0
                                                                                                a1 = cur
                                                                                                a1 <<= 3
                                                                                                t0 += a1
                                                                                                mem64[scr + t0] = t1
                                                                                            end
                                                                                            a0 = docp
                                                                                            a1 = mem64[stack + frame.sub_t]
                                                                                            invoke js.next
                                                                                            mem64[stack + frame.sub_t] = r0
                                                                                            t0 = r0
                                                                                            cur += 1
                                                                                        end
                                                                                    end

                                                                                    // scale [sx, sy, sz]
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.cur_t]
                                                                                    addr @a2, s_ak_scale
                                                                                    invoke js.object_get
                                                                                    t0 = r0
                                                                                    if t0 >=s 0 then
                                                                                        a0 = docp
                                                                                        a1 = t0
                                                                                        invoke js.first_child
                                                                                        mem64[stack + frame.sub_t] = r0
                                                                                        cur = 0
                                                                                        t0 = r0
                                                                                        while t0 >=s 0 do
                                                                                            if cur >=u 3 then
                                                                                                break
                                                                                            end
                                                                                            a0 = docp
                                                                                            a1 = t0
                                                                                            invoke _anim_json_tok_f64
                                                                                            t0 = r0
                                                                                            t1 = r1
                                                                                            if t0 ~= 0 then
                                                                                                t0 = idx
                                                                                                a0 = 24
                                                                                                t0 *= a0
                                                                                                movi @a0, SCR_LOCAL_S
                                                                                                t0 += a0
                                                                                                a1 = cur
                                                                                                a1 <<= 3
                                                                                                t0 += a1
                                                                                                mem64[scr + t0] = t1
                                                                                            end
                                                                                            a0 = docp
                                                                                            a1 = mem64[stack + frame.sub_t]
                                                                                            invoke js.next
                                                                                            mem64[stack + frame.sub_t] = r0
                                                                                            t0 = r0
                                                                                            cur += 1
                                                                                        end
                                                                                    end

                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.cur_t]
                                                                                    invoke js.next
                                                                                    mem64[stack + frame.cur_t] = r0
                                                                                    t0 = r0
                                                                                    idx += 1
                                                                                end

                                                                                // anim_ncnt = parsed animation node count; num_nodes = max(idx, jcnt)
                                                                                mem64[stack + frame.anim_ncnt] = idx
                                                                                t0 = mem64[stack + frame.jcnt]
                                                                                if idx <u t0 then
                                                                                    idx = t0
                                                                                end
                                                                                mem64[stack + frame.num_nodes] = idx

                                                                                // 7. Evaluate animations[0].channels
                                                                                a0 = docp
                                                                                a1 = mem64[stack + frame.anims_t]
                                                                                invoke js.first_child
                                                                                cur = r0
                                                                                if cur >=s 0 then
                                                                                    a0 = docp
                                                                                    a1 = cur
                                                                                    addr @a2, s_ak_samplers
                                                                                    invoke js.object_get
                                                                                    mem64[stack + frame.samps_t] = r0

                                                                                    a0 = docp
                                                                                    a1 = cur
                                                                                    addr @a2, s_ak_channels
                                                                                    invoke js.object_get
                                                                                    t0 = r0
                                                                                    t1 = mem64[stack + frame.samps_t]
                                                                                    if t0 >=s 0 then
                                                                                    if t1 >=s 0 then
                                                                                        a0 = docp
                                                                                        a1 = t0
                                                                                        invoke js.first_child
                                                                                        mem64[stack + frame.cur_t] = r0
                                                                                        t0 = r0
                                                                                        while t0 >=s 0 do
                                                                                            // target.{node, path}
                                                                                            a0 = docp
                                                                                            a1 = t0
                                                                                            addr @a2, s_ak_target
                                                                                            invoke js.object_get
                                                                                            mem64[stack + frame.targ_t] = r0
                                                                                            t0 = r0
                                                                                            if t0 >=s 0 then
                                                                                                a0 = docp
                                                                                                a1 = t0
                                                                                                addr @a2, s_ak_node
                                                                                                invoke js.object_get
                                                                                                t0 = r0
                                                                                                if t0 >=s 0 then
                                                                                                    a0 = docp
                                                                                                    a1 = t0
                                                                                                    invoke js.as_u32
                                                                                                    t0 = r0
                                                                                                    t1 = r1
                                                                                                    if t0 ~= 0 then
                                                                                                        a0 = mem64[stack + frame.num_nodes]
                                                                                                        if t1 <u a0 then
                                                                                                            mem64[stack + frame.n_idx] = t1

                                                                                                            // path: 0=translation, 1=rotation, 2=scale
                                                                                                            t0 = 3
                                                                                                            mem64[stack + frame.pkind] = t0
                                                                                                            a0 = docp
                                                                                                            a1 = mem64[stack + frame.targ_t]
                                                                                                            addr @a2, s_ak_path
                                                                                                            invoke js.object_get
                                                                                                            mem64[stack + frame.sub_t] = r0
                                                                                                            t0 = r0
                                                                                                            if t0 >=s 0 then
                                                                                                                a0 = docp
                                                                                                                a1 = t0
                                                                                                                addr @a2, s_ak_translation
                                                                                                                invoke js.token_equals
                                                                                                                t0 = r0
                                                                                                                if t0 ~= 0 then
                                                                                                                    t0 = 0
                                                                                                                    mem64[stack + frame.pkind] = t0
                                                                                                                else
                                                                                                                    a0 = docp
                                                                                                                    a1 = mem64[stack + frame.sub_t]
                                                                                                                    addr @a2, s_ak_rotation
                                                                                                                    invoke js.token_equals
                                                                                                                    t0 = r0
                                                                                                                    if t0 ~= 0 then
                                                                                                                        t0 = 1
                                                                                                                        mem64[stack + frame.pkind] = t0
                                                                                                                    else
                                                                                                                        a0 = docp
                                                                                                                        a1 = mem64[stack + frame.sub_t]
                                                                                                                        addr @a2, s_ak_scale
                                                                                                                        invoke js.token_equals
                                                                                                                        t0 = r0
                                                                                                                        if t0 ~= 0 then
                                                                                                                            t0 = 2
                                                                                                                            mem64[stack + frame.pkind] = t0
                                                                                                                        end
                                                                                                                    end
                                                                                                                end
                                                                                                            end

                                                                                                            t0 = mem64[stack + frame.pkind]
                                                                                                            if t0 <u 3 then
                                                                                                                // sampler index -> samplers[s_idx]
                                                                                                                a0 = docp
                                                                                                                a1 = mem64[stack + frame.cur_t]
                                                                                                                addr @a2, s_ak_sampler
                                                                                                                invoke js.object_get
                                                                                                                t0 = r0
                                                                                                                if t0 >=s 0 then
                                                                                                                    a0 = docp
                                                                                                                    a1 = t0
                                                                                                                    invoke js.as_u32
                                                                                                                    t0 = r0
                                                                                                                    t1 = r1
                                                                                                                    if t0 ~= 0 then
                                                                                                                        a0 = docp
                                                                                                                        a1 = mem64[stack + frame.samps_t]
                                                                                                                        a2 = t1
                                                                                                                        invoke js.array_get
                                                                                                                        mem64[stack + frame.samp_t] = r0
                                                                                                                        t0 = r0
                                                                                                                        if t0 >=s 0 then
                                                                                                                            // Resolve sampler.input accessor
                                                                                                                            a0 = docp
                                                                                                                            a1 = t0
                                                                                                                            addr @a2, s_ak_input
                                                                                                                            invoke js.object_get
                                                                                                                            t0 = r0
                                                                                                                            if t0 >=s 0 then
                                                                                                                                a0 = docp
                                                                                                                                a1 = t0
                                                                                                                                invoke js.as_u32
                                                                                                                                t0 = r0
                                                                                                                                t1 = r1
                                                                                                                                if t0 ~= 0 then
                                                                                                                                    a0 = docp
                                                                                                                                    a1 = mem64[stack + frame.accs_t]
                                                                                                                                    a2 = mem64[stack + frame.bvs_t]
                                                                                                                                    a3 = t1
                                                                                                                                    a4 = 0
                                                                                                                                    addr_stack @a5, frame.info3
                                                                                                                                    invoke iou.glb_resolve_accessor
                                                                                                                                    t0 = r0
                                                                                                                                    if t0 ~= 0 then
                                                                                                                                    addr_stack @t1, frame.info3
                                                                                                                                    a0 = mem64[t1 + iou.GlbAccInfo.comp_type]
                                                                                                                                    movi @t0, 5126
                                                                                                                                    if a0 == t0 then
                                                                                                                                        addr_stack @t0, frame.ch_desc
                                                                                                                                        a0 = mem64[stack + frame.pkind]
                                                                                                                                        mem64[t0 + 0] = a0
                                                                                                                                        a0 = mem64[t1 + iou.GlbAccInfo.count]
                                                                                                                                        mem64[t0 + 8] = a0
                                                                                                                                        a0 = mem64[t1 + iou.GlbAccInfo.byte_off]
                                                                                                                                        mem64[t0 + 16] = a0
                                                                                                                                        a0 = mem64[t1 + iou.GlbAccInfo.stride]
                                                                                                                                        mem64[t0 + 24] = a0

                                                                                                                                        // Resolve sampler.output accessor
                                                                                                                                        a0 = docp
                                                                                                                                        a1 = mem64[stack + frame.samp_t]
                                                                                                                                        addr @a2, s_ak_output
                                                                                                                                        invoke js.object_get
                                                                                                                                        t0 = r0
                                                                                                                                        if t0 >=s 0 then
                                                                                                                                            a0 = docp
                                                                                                                                            a1 = t0
                                                                                                                                            invoke js.as_u32
                                                                                                                                            t0 = r0
                                                                                                                                            t1 = r1
                                                                                                                                            if t0 ~= 0 then
                                                                                                                                                a0 = docp
                                                                                                                                                a1 = mem64[stack + frame.accs_t]
                                                                                                                                                a2 = mem64[stack + frame.bvs_t]
                                                                                                                                                a3 = t1
                                                                                                                                                a4 = 0
                                                                                                                                                addr_stack @a5, frame.info3
                                                                                                                                                invoke iou.glb_resolve_accessor
                                                                                                                                                t0 = r0
                                                                                                                                                if t0 ~= 0 then
                                                                                                                                                addr_stack @t1, frame.info3
                                                                                                                                                a0 = mem64[t1 + iou.GlbAccInfo.comp_type]
                                                                                                                                                movi @t0, 5126
                                                                                                                                                if a0 == t0 then
                                                                                                                                                    addr_stack @t0, frame.ch_desc
                                                                                                                                                    a0 = mem64[t1 + iou.GlbAccInfo.count]
                                                                                                                                                    mem64[t0 + 32] = a0
                                                                                                                                                    a0 = mem64[t1 + iou.GlbAccInfo.byte_off]
                                                                                                                                                    mem64[t0 + 40] = a0
                                                                                                                                                    a0 = mem64[t1 + iou.GlbAccInfo.stride]
                                                                                                                                                    mem64[t0 + 48] = a0

                                                                                                                                                    // Compute dst pointer into local_t / local_r / local_s
                                                                                                                                                    t1 = mem64[stack + frame.pkind]
                                                                                                                                                    t0 = mem64[stack + frame.n_idx]
                                                                                                                                                    if t1 == 0 then
                                                                                                                                                        a4 = 24
                                                                                                                                                        t0 *= a4
                                                                                                                                                        movi @a4, SCR_LOCAL_T
                                                                                                                                                        a4 += t0
                                                                                                                                                        a4 += scr
                                                                                                                                                    else
                                                                                                                                                        if t1 == 1 then
                                                                                                                                                            t0 <<= 5
                                                                                                                                                            movi @a4, SCR_LOCAL_R
                                                                                                                                                            a4 += t0
                                                                                                                                                            a4 += scr
                                                                                                                                                        else
                                                                                                                                                            a4 = 24
                                                                                                                                                            t0 *= a4
                                                                                                                                                            movi @a4, SCR_LOCAL_S
                                                                                                                                                            a4 += t0
                                                                                                                                                            a4 += scr
                                                                                                                                                        end
                                                                                                                                                    end

                                                                                                                                                    a0 = mem64[stack + frame.bin_p]
                                                                                                                                                    a1 = mem64[stack + frame.bin_len]
                                                                                                                                                    a2 = mem64[stack + frame.t_sec]
                                                                                                                                                    addr_stack @a3, frame.ch_desc
                                                                                                                                                    invoke _anim_eval_channel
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

                                                                                            a0 = docp
                                                                                            a1 = mem64[stack + frame.cur_t]
                                                                                            invoke js.next
                                                                                            mem64[stack + frame.cur_t] = r0
                                                                                            t0 = r0
                                                                                        end
                                                                                    end
                                                                                    end
                                                                                end

                                                                                // 8. Build column-major local_m[j] = T * R(q) * S for j = 0..num_nodes-1
                                                                                idx = 0
                                                                                t0 = mem64[stack + frame.num_nodes]
                                                                                while idx <u t0 do
                                                                                    t1 = idx
                                                                                    a0 = 24
                                                                                    t1 *= a0
                                                                                    movi @a0, SCR_LOCAL_T
                                                                                    a0 += t1
                                                                                    a0 += scr

                                                                                    t1 = idx
                                                                                    t1 <<= 5
                                                                                    movi @a1, SCR_LOCAL_R
                                                                                    a1 += t1
                                                                                    a1 += scr

                                                                                    t1 = idx
                                                                                    a2 = 24
                                                                                    t1 *= a2
                                                                                    movi @a2, SCR_LOCAL_S
                                                                                    a2 += t1
                                                                                    a2 += scr

                                                                                    t1 = idx
                                                                                    t1 <<= 7
                                                                                    movi @a3, SCR_LOCAL_M
                                                                                    a3 += t1
                                                                                    a3 += scr

                                                                                    invoke _anim_trs_to_mat4
                                                                                    idx += 1
                                                                                    t0 = mem64[stack + frame.num_nodes]
                                                                                end

                                                                                // 9. Resolve world_m[j] iteratively (max 32 passes, handles arbitrary non-topological order!)
                                                                                t0 = 0
                                                                                mem64[stack + frame.pass] = t0
                                                                                while t0 <u 32 do
                                                                                    t1 = 1
                                                                                    mem64[stack + frame.all_done] = t1
                                                                                    idx = 0
                                                                                    cur = mem64[stack + frame.num_nodes]
                                                                                    while idx <u cur do
                                                                                        t0 = idx
                                                                                        t0 += SCR_WDONE
                                                                                        t1 = mem8[scr + t0]
                                                                                        if t1 == 0 then
                                                                                            t0 = idx
                                                                                            t0 <<= 2
                                                                                            t1 = mem32[scr + t0]        // parent[idx]
                                                                                            if t1 >=u cur then
                                                                                                // Root node: world_m[idx] = local_m[idx]
                                                                                                t0 = idx
                                                                                                t0 <<= 7
                                                                                                movi @a0, SCR_WORLD_M
                                                                                                a0 += t0
                                                                                                a0 += scr
                                                                                                movi @a1, SCR_LOCAL_M
                                                                                                a1 += t0
                                                                                                a1 += scr
                                                                                                a2 = 128
                                                                                                invoke mem.copy

                                                                                                t0 = idx
                                                                                                t0 += SCR_WDONE
                                                                                                t1 = 1
                                                                                                mem8[scr + t0] = t1
                                                                                            else
                                                                                                t0 = t1
                                                                                                t0 += SCR_WDONE
                                                                                                a0 = mem8[scr + t0]
                                                                                                if a0 ~= 0 then
                                                                                                    // world_m[idx] = world_m[parent] * local_m[idx]
                                                                                                    t0 = t1
                                                                                                    t0 <<= 7
                                                                                                    movi @a0, SCR_WORLD_M
                                                                                                    a0 += t0
                                                                                                    a0 += scr

                                                                                                    t0 = idx
                                                                                                    t0 <<= 7
                                                                                                    movi @a1, SCR_LOCAL_M
                                                                                                    a1 += t0
                                                                                                    a1 += scr

                                                                                                    movi @a2, SCR_WORLD_M
                                                                                                    a2 += t0
                                                                                                    a2 += scr

                                                                                                    invoke _anim_mat4_mul

                                                                                                    t0 = idx
                                                                                                    t0 += SCR_WDONE
                                                                                                    t1 = 1
                                                                                                    mem8[scr + t0] = t1
                                                                                                else
                                                                                                    t0 = 0
                                                                                                    mem64[stack + frame.all_done] = t0
                                                                                                end
                                                                                            end
                                                                                        end
                                                                                        idx += 1
                                                                                    end

                                                                                    t0 = mem64[stack + frame.all_done]
                                                                                    if t0 ~= 0 then
                                                                                        break
                                                                                    end
                                                                                    t0 = mem64[stack + frame.pass]
                                                                                    t0 += 1
                                                                                    mem64[stack + frame.pass] = t0
                                                                                end

                                                                                // Safety fallback for any unresolved node (e.g. malformed cycle): world_m = local_m
                                                                                idx = 0
                                                                                cur = mem64[stack + frame.num_nodes]
                                                                                while idx <u cur do
                                                                                    t0 = idx
                                                                                    t0 += SCR_WDONE
                                                                                    t1 = mem8[scr + t0]
                                                                                    if t1 == 0 then
                                                                                        t0 = idx
                                                                                        t0 <<= 7
                                                                                        movi @a0, SCR_WORLD_M
                                                                                        a0 += t0
                                                                                        a0 += scr
                                                                                        movi @a1, SCR_LOCAL_M
                                                                                        a1 += t0
                                                                                        a1 += scr
                                                                                        a2 = 128
                                                                                        invoke mem.copy
                                                                                    end
                                                                                    idx += 1
                                                                                end

                                                                                // 10. Resolve bone-name joint_map, export extra.world_mats, and compute skin_m[j] = world_m[anim_node] * IBM[j]
                                                                                idx = 0
                                                                                t0 = mem64[stack + frame.jcnt]
                                                                                while idx <u t0 do
                                                                                    // Convert IBM[idx] (16 f32 -> 16 f64 in SCR_TMP_IBM)
                                                                                    cur = 0
                                                                                    while cur <u 16 do
                                                                                        t0 = idx
                                                                                        t0 <<= 6
                                                                                        t1 = cur
                                                                                        t1 <<= 2
                                                                                        t0 += t1
                                                                                        t1 = mem64[stack + frame.extra_p]
                                                                                        t1 = mem64[t1 + abi0.MeshExtra.ibms]
                                                                                        t0 += t1
                                                                                        a0 = mem32[t0]
                                                                                        invoke fm.f32_to_f64_bits
                                                                                        t0 = r0

                                                                                        t1 = cur
                                                                                        t1 <<= 3
                                                                                        movi @a0, SCR_TMP_IBM
                                                                                        t1 += a0
                                                                                        mem64[scr + t1] = t0
                                                                                        cur += 1
                                                                                    end

                                                                                    // Lookup anim_node via extra.joint_map when bone_names & joint_map present
                                                                                    mem64[stack + frame.anim_node] = idx
                                                                                    t1 = mem64[stack + frame.extra_p]
                                                                                    t0 = mem64[t1 + abi0.MeshExtra.bone_names]
                                                                                    if t0 ~= 0 then
                                                                                        t0 = mem64[t1 + abi0.MeshExtra.joint_map]
                                                                                        if t0 ~= 0 then
                                                                                            a0 = idx
                                                                                            a0 <<= 2
                                                                                            a1 = mem32[t0 + a0]
                                                                                            t0 = mem64[stack + frame.anim_ncnt]
                                                                                            if a1 <u t0 then
                                                                                                mem64[stack + frame.anim_node] = a1
                                                                                            end
                                                                                        end
                                                                                    end

                                                                                    // Copy evaluated world_m[anim_node] (128 B) into extra.world_mats[idx] if present
                                                                                    t1 = mem64[stack + frame.extra_p]
                                                                                    a0 = mem64[t1 + abi0.MeshExtra.world_mats]
                                                                                    if a0 ~= 0 then
                                                                                        t0 = idx
                                                                                        t0 <<= 7
                                                                                        a0 += t0
                                                                                        t0 = mem64[stack + frame.anim_node]
                                                                                        t0 <<= 7
                                                                                        movi @a1, SCR_WORLD_M
                                                                                        a1 += t0
                                                                                        a1 += scr
                                                                                        a2 = 128
                                                                                        invoke mem.copy
                                                                                    end

                                                                                    // skin_m[idx] = world_m[anim_node] * IBM[idx]
                                                                                    t0 = mem64[stack + frame.anim_node]
                                                                                    t0 <<= 7
                                                                                    movi @a0, SCR_WORLD_M
                                                                                    a0 += t0
                                                                                    a0 += scr

                                                                                    movi @a1, SCR_TMP_IBM
                                                                                    a1 += scr

                                                                                    t0 = idx
                                                                                    t0 <<= 7
                                                                                    movi @a2, SCR_SKIN_M
                                                                                    a2 += t0
                                                                                    a2 += scr

                                                                                    invoke _anim_mat4_mul

                                                                                    idx += 1
                                                                                    t0 = mem64[stack + frame.jcnt]
                                                                                end

                                                                                // 11. Apply 4-bone LBS skinning to EditMesh vertices (glTF Y-up -> Z-up)
                                                                                a0 = mp
                                                                                a1 = mem64[stack + frame.extra_p]
                                                                                movi @a2, SCR_SKIN_M
                                                                                a2 += scr
                                                                                a3 = mem64[mp + abi0.EditMesh.verts_x]
                                                                                a4 = mem64[mp + abi0.EditMesh.verts_y]
                                                                                a5 = mem64[mp + abi0.EditMesh.verts_z]
                                                                                invoke _anim_skin_mesh

                                                                                t0 = abi0.REGI_OK
                                                                                mem64[stack + frame.res] = t0
                                                                            end
                                                                            end
                                                                            end
                                                                            end

                                                                            a0 = scr
                                                                            movi @a1, ANIM_SCRATCH_BYTES
                                                                            invoke linux.munmap
                                                                        end
                                                                    end

                                                                    a0 = mem64[stack + frame.tok_p]
                                                                    movi @a1, ANIM_TOKS_BYTES
                                                                    invoke linux.munmap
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

            r0 = mem64[stack + frame.res]
        end
        ret
    end

// ---- Public 2: Jailed Read-Only Animation Loader & Evaluator ----
// glb_apply_anim_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=time_sec_f64, arg4=*EditMesh mesh) -> ret0=REGI_OK|err
align 4
glb_apply_anim_jailed:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(m_p: u64, m_sz: u64, nread: u64), align 16
            let t_sec @ abi.s0, mp @ abi.s1, res @ abi.s2
            t_sec = a3
            mp = a4
            res = abi0.REGI_ERR_IO

            movi @a3, ANIM_MAX_FILE_BYTES
            addr_stack @a4, frame.nread
            addr_stack @a5, frame.m_sz
            invoke iou.io_read_file_jailed
            if r0 ~= 0 then
                mem64[stack + frame.m_p] = r0
                a0 = r0
                a1 = mem64[stack + frame.nread]
                if a1 >=u 28 then
                    a2 = t_sec
                    a3 = mp
                    invoke glb_apply_anim_buf
                    res = r0
                end
                a0 = mem64[stack + frame.m_p]
                a1 = mem64[stack + frame.m_sz]
                invoke linux.munmap
            end

            r0 = res
        end
        ret
    end

// ---- Internal Helper 9: Parse anim.nodes[0..ncnt-1].name & Populate extra.joint_map ----
align 4
_anim_build_joint_map:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(doc: u8[32], j_p: u64, j_len: u64, tok_p: u64, cur_t: i64, ncnt: u64, jcnt: u64, j_idx: u64, res: i64), align 16
            let ex @ abi.s0, docp @ abi.s1, names @ abi.s2, k_idx @ abi.s3, found_k @ abi.s4
            mem64[stack + frame.j_p] = a0
            mem64[stack + frame.j_len] = a1
            ex = a2
            addr_stack @docp, frame.doc
            t0 = abi0.REGI_ERR_INVAL
            mem64[stack + frame.res] = t0

            movi @a0, ANIM_TOKS_BYTES
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            t0 = r0
            if t0 >=s 0 then
                mem64[stack + frame.tok_p] = t0

                a0 = mem64[stack + frame.j_p]
                a1 = mem64[stack + frame.j_len]
                a2 = t0
                movi @a3, ANIM_MAX_TOKS
                a4 = docp
                invoke js.parse
                t0 = r0
                if t0 ~= 0 then
                    a0 = docp
                    a1 = 0
                    addr @a2, s_ak_nodes
                    invoke js.object_get
                    t0 = r0
                    if t0 >=s 0 then
                        mem64[stack + frame.cur_t] = t0

                        movi @a0, ANIM_NAMES_BYTES
                        a1 = sys.PROT_READ | sys.PROT_WRITE
                        invoke linux.mmap_anon
                        names = r0
                        if names >=s 0 then
                            // Extract anim.nodes[0..ncnt-1].name into names[k * 32]
                            a0 = docp
                            a1 = mem64[stack + frame.cur_t]
                            invoke js.first_child
                            t0 = r0
                            mem64[stack + frame.cur_t] = t0
                            k_idx = 0
                            while t0 >=s 0 do
                                if k_idx >=u ANIM_MAX_JOINTS then
                                    break
                                end

                                a0 = docp
                                a1 = t0
                                addr @a2, s_ak_name
                                invoke js.object_get
                                t0 = r0
                                if t0 >=s 0 then
                                    a0 = docp
                                    a1 = t0
                                    a2 = k_idx
                                    a2 <<= 5
                                    a2 += names
                                    a3 = 31
                                    invoke js.unescape
                                    t0 = r0
                                    if t0 >=s 0 then
                                        t1 = k_idx
                                        t1 <<= 5
                                        a2 = names
                                        a2 += t1
                                        t1 = 0
                                        mem8[a2 + t0] = t1
                                    end
                                end

                                a0 = docp
                                a1 = mem64[stack + frame.cur_t]
                                invoke js.next
                                t0 = r0
                                mem64[stack + frame.cur_t] = t0
                                k_idx += 1
                            end
                            mem64[stack + frame.ncnt] = k_idx

                            // Map each mesh skin joint j -> matching anim node k (or -1 if not found)
                            t0 = mem64[ex + abi0.MeshExtra.bone_names]
                            if t0 ~= 0 then
                                t1 = mem64[ex + abi0.MeshExtra.joint_map]
                                if t1 ~= 0 then
                                    t0 = mem32[ex + abi0.MeshExtra.joint_count]
                                    if t0 >u ANIM_MAX_JOINTS then
                                        t0 = ANIM_MAX_JOINTS
                                    end
                                    mem64[stack + frame.jcnt] = t0
                                    t1 = 0
                                    mem64[stack + frame.j_idx] = t1

                                    while t1 <u t0 do
                                        movi @found_k, 0xFFFFFFFF
                                        t0 = t1
                                        t0 <<= 5
                                        a0 = mem64[ex + abi0.MeshExtra.bone_names]
                                        a0 += t0
                                        t0 = mem8[a0]
                                        if t0 ~= 0 then
                                            k_idx = 0
                                            t0 = mem64[stack + frame.ncnt]
                                            while k_idx <u t0 do
                                                t1 = k_idx
                                                t1 <<= 5
                                                a1 = names
                                                a1 += t1
                                                t1 = mem8[a1]
                                                if t1 ~= 0 then
                                                    t0 = mem64[stack + frame.j_idx]
                                                    t0 <<= 5
                                                    a0 = mem64[ex + abi0.MeshExtra.bone_names]
                                                    a0 += t0
                                                    invoke str.eq
                                                    t0 = r0
                                                    if t0 ~= 0 then
                                                        found_k = k_idx
                                                        break
                                                    end
                                                end
                                                k_idx += 1
                                                t0 = mem64[stack + frame.ncnt]
                                            end
                                        end

                                        t1 = mem64[stack + frame.j_idx]
                                        t0 = t1
                                        t0 <<= 2
                                        a0 = mem64[ex + abi0.MeshExtra.joint_map]
                                        mem32[a0 + t0] = found_k:32

                                        t1 += 1
                                        mem64[stack + frame.j_idx] = t1
                                        t0 = mem64[stack + frame.jcnt]
                                    end
                                end
                            end

                            t0 = abi0.REGI_OK
                            mem64[stack + frame.res] = t0

                            a0 = names
                            movi @a1, ANIM_NAMES_BYTES
                            invoke linux.munmap
                        end
                    end
                end

                a0 = mem64[stack + frame.tok_p]
                movi @a1, ANIM_TOKS_BYTES
                invoke linux.munmap
            end

            r0 = mem64[stack + frame.res]
        end
        ret
    end

// ---- Internal: Pre-Parse GLB into Packed Single-Allocation AnimClipCache ----
// _anim_build_cache(arg0=*u8 raw_glb, arg1=raw_len, arg2=*MeshExtra extra, arg3=*u64 out_sz) -> ret0=*AnimClipCache|0
align 4
_anim_build_cache:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(doc: u8[32], chunks: u8[32], info3: u64[4], raw_p: u64, raw_len: u64, extra_p: u64, out_sz_p: u64, j_p: u64, j_len: u64, bin_p: u64, bin_len: u64, tok_p: u64, jcnt: u64, anim_ncnt: u64, num_nodes: u64, max_chans: u64, act_chans: u64, nodes_t: i64, anims_t: i64, accs_t: i64, bvs_t: i64, samps_t: i64, chans_t: i64, cur_t: i64, sub_t: i64, targ_t: i64, samp_t: i64, n_idx: u64, pkind: u64, off_parent: u64, off_rest_t: u64, off_rest_r: u64, off_rest_s: u64, off_ibm: u64, off_jnodes: u64, off_chans: u64, off_bin: u64, off_scratch: u64, scr_lt: u64, scr_lr: u64, scr_ls: u64, scr_lm: u64, scr_wm: u64, scr_sm: u64, total_sz: u64, t_last_max: u64, ret_cache: u64), align 16
            let docp @ abi.s0, cache @ abi.s1, idx @ abi.s2, cur @ abi.s3, base @ abi.s4
            mem64[stack + frame.raw_p] = a0
            mem64[stack + frame.raw_len] = a1
            mem64[stack + frame.extra_p] = a2
            mem64[stack + frame.out_sz_p] = a3
            addr_stack @docp, frame.doc
            t0 = 0
            mem64[stack + frame.ret_cache] = t0
            mem64[stack + frame.t_last_max] = t0

            if a0 ~= 0 then
            if a1 >=u 28 then
            if a2 ~= 0 then
            if a3 ~= 0 then
                t0 = mem64[a2 + abi0.MeshExtra.rest_xyz]
                if t0 ~= 0 then
                t0 = mem64[a2 + abi0.MeshExtra.joints]
                if t0 ~= 0 then
                t0 = mem64[a2 + abi0.MeshExtra.weights]
                if t0 ~= 0 then
                t0 = mem64[a2 + abi0.MeshExtra.ibms]
                if t0 ~= 0 then
                    t0 = mem32[a2 + abi0.MeshExtra.joint_count]
                    if t0 >u 0 then
                    if t0 <=u ANIM_MAX_JOINTS then
                        mem64[stack + frame.jcnt] = t0
                        t1 = mem32[a2 + abi0.MeshExtra.vert_count]
                        if t1 >u 0 then
                            // 1. Parse GLB chunks
                            a0 = mem64[stack + frame.raw_p]
                            a1 = mem64[stack + frame.raw_len]
                            addr_stack @a2, frame.chunks
                            invoke iou.glb_parse_chunks
                            if r0 ~= 0 then
                                addr_stack @t1, frame.chunks
                                t0 = mem64[t1 + iou.GlbChunks.bin_ptr]
                                if t0 ~= 0 then
                                    mem64[stack + frame.bin_p] = t0
                                    t0 = mem64[t1 + iou.GlbChunks.bin_len]
                                    mem64[stack + frame.bin_len] = t0
                                    t0 = mem64[t1 + iou.GlbChunks.json_ptr]
                                    mem64[stack + frame.j_p] = t0
                                    t0 = mem64[t1 + iou.GlbChunks.json_len]
                                    mem64[stack + frame.j_len] = t0

                                    // 2. Allocate temporary JSON token arena & parse JSON once
                                    movi @a0, ANIM_TOKS_BYTES
                                    a1 = sys.PROT_READ | sys.PROT_WRITE
                                    invoke linux.mmap_anon
                                    t0 = r0
                                    if t0 >=s 0 then
                                        mem64[stack + frame.tok_p] = t0

                                        a0 = mem64[stack + frame.j_p]
                                        a1 = mem64[stack + frame.j_len]
                                        a2 = t0
                                        movi @a3, ANIM_MAX_TOKS
                                        a4 = docp
                                        invoke js.parse
                                        t0 = r0
                                        if t0 ~= 0 then
                                            a0 = docp
                                            a1 = 0
                                            addr @a2, s_ak_nodes
                                            invoke js.object_get
                                            mem64[stack + frame.nodes_t] = r0

                                            a0 = docp
                                            a1 = 0
                                            addr @a2, s_ak_animations
                                            invoke js.object_get
                                            mem64[stack + frame.anims_t] = r0

                                            a0 = docp
                                            a1 = 0
                                            addr @a2, s_ak_accessors
                                            invoke js.object_get
                                            mem64[stack + frame.accs_t] = r0

                                            a0 = docp
                                            a1 = 0
                                            addr @a2, s_ak_bufferViews
                                            invoke js.object_get
                                            mem64[stack + frame.bvs_t] = r0

                                            t0 = mem64[stack + frame.nodes_t]
                                            if t0 >=s 0 then
                                            t0 = mem64[stack + frame.anims_t]
                                            if t0 >=s 0 then
                                            t0 = mem64[stack + frame.accs_t]
                                            if t0 >=s 0 then
                                            t0 = mem64[stack + frame.bvs_t]
                                            if t0 >=s 0 then
                                                // 3. Count nodes (capped at ANIM_MAX_JOINTS)
                                                a0 = docp
                                                a1 = mem64[stack + frame.nodes_t]
                                                invoke js.first_child
                                                idx = 0
                                                cur = r0
                                                while cur >=s 0 do
                                                    if idx >=u ANIM_MAX_JOINTS then
                                                        break
                                                    end
                                                    idx += 1
                                                    a0 = docp
                                                    a1 = cur
                                                    invoke js.next
                                                    cur = r0
                                                end
                                                mem64[stack + frame.anim_ncnt] = idx
                                                t0 = mem64[stack + frame.jcnt]
                                                if idx <u t0 then
                                                    idx = t0
                                                end
                                                mem64[stack + frame.num_nodes] = idx

                                                // 4. Locate animations[0].{samplers, channels} & count channels
                                                movi @t0, -1
                                                mem64[stack + frame.samps_t] = t0
                                                mem64[stack + frame.chans_t] = t0
                                                t0 = 0
                                                mem64[stack + frame.max_chans] = t0
                                                a0 = docp
                                                a1 = mem64[stack + frame.anims_t]
                                                invoke js.first_child
                                                cur = r0
                                                if cur >=s 0 then
                                                    a0 = docp
                                                    a1 = cur
                                                    addr @a2, s_ak_samplers
                                                    invoke js.object_get
                                                    mem64[stack + frame.samps_t] = r0

                                                    a0 = docp
                                                    a1 = cur
                                                    addr @a2, s_ak_channels
                                                    invoke js.object_get
                                                    mem64[stack + frame.chans_t] = r0
                                                    t0 = r0
                                                    t1 = mem64[stack + frame.samps_t]
                                                    if t0 >=s 0 then
                                                    if t1 >=s 0 then
                                                        a0 = docp
                                                        a1 = t0
                                                        invoke js.first_child
                                                        idx = 0
                                                        cur = r0
                                                        while cur >=s 0 do
                                                            idx += 1
                                                            a0 = docp
                                                            a1 = cur
                                                            invoke js.next
                                                            cur = r0
                                                        end
                                                        mem64[stack + frame.max_chans] = idx
                                                    end
                                                    end
                                                end

                                                // 5. Compute packed single-mmap layout (all 8-byte aligned)
                                                cur = AnimClipCache.SIZE
                                                mem64[stack + frame.off_parent] = cur
                                                t0 = mem64[stack + frame.num_nodes]
                                                t0 <<= 2
                                                t0 += 7
                                                movi @t1, 0xFFFFFFFFFFFFFFF8
                                                t0 &= t1
                                                cur += t0

                                                mem64[stack + frame.off_rest_t] = cur
                                                t0 = mem64[stack + frame.num_nodes]
                                                t1 = 24
                                                t0 *= t1
                                                cur += t0

                                                mem64[stack + frame.off_rest_r] = cur
                                                t0 = mem64[stack + frame.num_nodes]
                                                t0 <<= 5
                                                cur += t0

                                                mem64[stack + frame.off_rest_s] = cur
                                                t0 = mem64[stack + frame.num_nodes]
                                                t1 = 24
                                                t0 *= t1
                                                cur += t0

                                                mem64[stack + frame.off_ibm] = cur
                                                t0 = mem64[stack + frame.jcnt]
                                                t0 <<= 7
                                                cur += t0

                                                mem64[stack + frame.off_jnodes] = cur
                                                t0 = mem64[stack + frame.jcnt]
                                                t0 <<= 2
                                                t0 += 7
                                                movi @t1, 0xFFFFFFFFFFFFFFF8
                                                t0 &= t1
                                                cur += t0

                                                mem64[stack + frame.off_chans] = cur
                                                t0 = mem64[stack + frame.max_chans]
                                                t0 <<= 6
                                                cur += t0

                                                mem64[stack + frame.off_bin] = cur
                                                t0 = mem64[stack + frame.bin_len]
                                                t0 += 7
                                                movi @t1, 0xFFFFFFFFFFFFFFF8
                                                t0 &= t1
                                                cur += t0

                                                mem64[stack + frame.off_scratch] = cur
                                                // Relative offsets within scratch (wdone at +0)
                                                idx = mem64[stack + frame.num_nodes]
                                                idx += 7
                                                movi @t1, 0xFFFFFFFFFFFFFFF8
                                                idx &= t1

                                                mem64[stack + frame.scr_lt] = idx
                                                t0 = mem64[stack + frame.num_nodes]
                                                t1 = 24
                                                t0 *= t1
                                                idx += t0

                                                mem64[stack + frame.scr_lr] = idx
                                                t0 = mem64[stack + frame.num_nodes]
                                                t0 <<= 5
                                                idx += t0

                                                mem64[stack + frame.scr_ls] = idx
                                                t0 = mem64[stack + frame.num_nodes]
                                                t1 = 24
                                                t0 *= t1
                                                idx += t0

                                                mem64[stack + frame.scr_lm] = idx
                                                t0 = mem64[stack + frame.num_nodes]
                                                t0 <<= 7
                                                idx += t0

                                                mem64[stack + frame.scr_wm] = idx
                                                t0 = mem64[stack + frame.num_nodes]
                                                t0 <<= 7
                                                idx += t0

                                                mem64[stack + frame.scr_sm] = idx
                                                t0 = mem64[stack + frame.jcnt]
                                                t0 <<= 7
                                                idx += t0

                                                cur += idx
                                                cur += 4095
                                                movi @t1, 0xFFFFFFFFFFFFF000
                                                cur &= t1
                                                mem64[stack + frame.total_sz] = cur

                                                // 6. Allocate single AnimClipCache buffer
                                                a0 = cur
                                                a1 = sys.PROT_READ | sys.PROT_WRITE
                                                invoke linux.mmap_anon
                                                cache = r0
                                                if cache >=s 0 then
                                                    // Write header
                                                    movi @t0, ANIM_CACHE_MAGIC
                                                    mem32[cache + AnimClipCache.magic] = t0:32
                                                    t0 = mem64[stack + frame.num_nodes]
                                                    mem32[cache + AnimClipCache.node_count] = t0:32
                                                    t0 = mem64[stack + frame.jcnt]
                                                    mem32[cache + AnimClipCache.joint_count] = t0:32
                                                    t0 = 0
                                                    mem32[cache + AnimClipCache.chan_count] = t0:32
                                                    mem64[cache + AnimClipCache.t_last_f64] = t0
                                                    t0 = mem64[stack + frame.total_sz]
                                                    mem64[cache + AnimClipCache.total_sz] = t0
                                                    t0 = mem64[stack + frame.off_parent]
                                                    mem64[cache + AnimClipCache.off_parent] = t0
                                                    t0 = mem64[stack + frame.off_rest_t]
                                                    mem64[cache + AnimClipCache.off_rest_t] = t0
                                                    t0 = mem64[stack + frame.off_rest_r]
                                                    mem64[cache + AnimClipCache.off_rest_r] = t0
                                                    t0 = mem64[stack + frame.off_rest_s]
                                                    mem64[cache + AnimClipCache.off_rest_s] = t0
                                                    t0 = mem64[stack + frame.off_ibm]
                                                    mem64[cache + AnimClipCache.off_ibm] = t0
                                                    t0 = mem64[stack + frame.off_jnodes]
                                                    mem64[cache + AnimClipCache.off_joint_nodes] = t0
                                                    t0 = mem64[stack + frame.off_chans]
                                                    mem64[cache + AnimClipCache.off_chans] = t0
                                                    t0 = mem64[stack + frame.off_bin]
                                                    mem64[cache + AnimClipCache.off_bin] = t0
                                                    t0 = mem64[stack + frame.bin_len]
                                                    mem64[cache + AnimClipCache.bin_len] = t0
                                                    t0 = mem64[stack + frame.off_scratch]
                                                    mem64[cache + AnimClipCache.off_scratch] = t0
                                                    t0 = mem64[stack + frame.scr_lt]
                                                    mem64[cache + AnimClipCache.scr_local_t] = t0
                                                    t0 = mem64[stack + frame.scr_lr]
                                                    mem64[cache + AnimClipCache.scr_local_r] = t0
                                                    t0 = mem64[stack + frame.scr_ls]
                                                    mem64[cache + AnimClipCache.scr_local_s] = t0
                                                    t0 = mem64[stack + frame.scr_lm]
                                                    mem64[cache + AnimClipCache.scr_local_m] = t0
                                                    t0 = mem64[stack + frame.scr_wm]
                                                    mem64[cache + AnimClipCache.scr_world_m] = t0
                                                    t0 = mem64[stack + frame.scr_sm]
                                                    mem64[cache + AnimClipCache.scr_skin_m] = t0

                                                    // 7. Init parent[0..num_nodes-1]=-1, rest_t=(0,0,0), rest_r=(0,0,0,1), rest_s=(1,1,1)
                                                    idx = 0
                                                    cur = mem64[stack + frame.num_nodes]
                                                    while idx <u cur do
                                                        base = cache
                                                        t0 = mem64[stack + frame.off_parent]
                                                        base += t0
                                                        t0 = idx
                                                        t0 <<= 2
                                                        movi @t1, 0xFFFFFFFF
                                                        mem32[base + t0] = t1:32

                                                        base = cache
                                                        t0 = mem64[stack + frame.off_rest_t]
                                                        base += t0
                                                        t0 = idx
                                                        t1 = 24
                                                        t0 *= t1
                                                        t1 = fm.F64_ZERO
                                                        mem64[base + t0] = t1
                                                        t0 += 8
                                                        mem64[base + t0] = t1
                                                        t0 += 8
                                                        mem64[base + t0] = t1

                                                        base = cache
                                                        t0 = mem64[stack + frame.off_rest_r]
                                                        base += t0
                                                        t0 = idx
                                                        t0 <<= 5
                                                        t1 = fm.F64_ZERO
                                                        mem64[base + t0] = t1
                                                        t0 += 8
                                                        mem64[base + t0] = t1
                                                        t0 += 8
                                                        mem64[base + t0] = t1
                                                        t0 += 8
                                                        movi @t1, fm.F64_ONE
                                                        mem64[base + t0] = t1

                                                        base = cache
                                                        t0 = mem64[stack + frame.off_rest_s]
                                                        base += t0
                                                        t0 = idx
                                                        t1 = 24
                                                        t0 *= t1
                                                        movi @t1, fm.F64_ONE
                                                        mem64[base + t0] = t1
                                                        t0 += 8
                                                        mem64[base + t0] = t1
                                                        t0 += 8
                                                        mem64[base + t0] = t1

                                                        idx += 1
                                                    end

                                                    // 8. Parse nodes[0..anim_ncnt-1] once: children -> parent[], rest TRS
                                                    a0 = docp
                                                    a1 = mem64[stack + frame.nodes_t]
                                                    invoke js.first_child
                                                    mem64[stack + frame.cur_t] = r0
                                                    idx = 0
                                                    t0 = r0
                                                    while t0 >=s 0 do
                                                        t1 = mem64[stack + frame.anim_ncnt]
                                                        if idx >=u t1 then
                                                            break
                                                        end

                                                        // children
                                                        a0 = docp
                                                        a1 = t0
                                                        addr @a2, s_ak_children
                                                        invoke js.object_get
                                                        t0 = r0
                                                        if t0 >=s 0 then
                                                            a0 = docp
                                                            a1 = t0
                                                            invoke js.first_child
                                                            mem64[stack + frame.sub_t] = r0
                                                            t0 = r0
                                                            while t0 >=s 0 do
                                                                a0 = docp
                                                                a1 = t0
                                                                invoke js.as_u32
                                                                t0 = r0
                                                                t1 = r1
                                                                if t0 ~= 0 then
                                                                    a0 = mem64[stack + frame.num_nodes]
                                                                    if t1 <u a0 then
                                                                        base = cache
                                                                        a0 = mem64[stack + frame.off_parent]
                                                                        base += a0
                                                                        t1 <<= 2
                                                                        mem32[base + t1] = idx:32
                                                                    end
                                                                end
                                                                a0 = docp
                                                                a1 = mem64[stack + frame.sub_t]
                                                                invoke js.next
                                                                mem64[stack + frame.sub_t] = r0
                                                                t0 = r0
                                                            end
                                                        end

                                                        // translation [tx, ty, tz]
                                                        a0 = docp
                                                        a1 = mem64[stack + frame.cur_t]
                                                        addr @a2, s_ak_translation
                                                        invoke js.object_get
                                                        t0 = r0
                                                        if t0 >=s 0 then
                                                            a0 = docp
                                                            a1 = t0
                                                            invoke js.first_child
                                                            mem64[stack + frame.sub_t] = r0
                                                            cur = 0
                                                            t0 = r0
                                                            while t0 >=s 0 do
                                                                if cur >=u 3 then
                                                                    break
                                                                end
                                                                a0 = docp
                                                                a1 = t0
                                                                invoke _anim_json_tok_f64
                                                                t0 = r0
                                                                t1 = r1
                                                                if t0 ~= 0 then
                                                                    base = cache
                                                                    a0 = mem64[stack + frame.off_rest_t]
                                                                    base += a0
                                                                    t0 = idx
                                                                    a0 = 24
                                                                    t0 *= a0
                                                                    a1 = cur
                                                                    a1 <<= 3
                                                                    t0 += a1
                                                                    mem64[base + t0] = t1
                                                                end
                                                                a0 = docp
                                                                a1 = mem64[stack + frame.sub_t]
                                                                invoke js.next
                                                                mem64[stack + frame.sub_t] = r0
                                                                t0 = r0
                                                                cur += 1
                                                            end
                                                        end

                                                        // rotation [qx, qy, qz, qw]
                                                        a0 = docp
                                                        a1 = mem64[stack + frame.cur_t]
                                                        addr @a2, s_ak_rotation
                                                        invoke js.object_get
                                                        t0 = r0
                                                        if t0 >=s 0 then
                                                            a0 = docp
                                                            a1 = t0
                                                            invoke js.first_child
                                                            mem64[stack + frame.sub_t] = r0
                                                            cur = 0
                                                            t0 = r0
                                                            while t0 >=s 0 do
                                                                if cur >=u 4 then
                                                                    break
                                                                end
                                                                a0 = docp
                                                                a1 = t0
                                                                invoke _anim_json_tok_f64
                                                                t0 = r0
                                                                t1 = r1
                                                                if t0 ~= 0 then
                                                                    base = cache
                                                                    a0 = mem64[stack + frame.off_rest_r]
                                                                    base += a0
                                                                    t0 = idx
                                                                    t0 <<= 5
                                                                    a1 = cur
                                                                    a1 <<= 3
                                                                    t0 += a1
                                                                    mem64[base + t0] = t1
                                                                end
                                                                a0 = docp
                                                                a1 = mem64[stack + frame.sub_t]
                                                                invoke js.next
                                                                mem64[stack + frame.sub_t] = r0
                                                                t0 = r0
                                                                cur += 1
                                                            end
                                                        end

                                                        // scale [sx, sy, sz]
                                                        a0 = docp
                                                        a1 = mem64[stack + frame.cur_t]
                                                        addr @a2, s_ak_scale
                                                        invoke js.object_get
                                                        t0 = r0
                                                        if t0 >=s 0 then
                                                            a0 = docp
                                                            a1 = t0
                                                            invoke js.first_child
                                                            mem64[stack + frame.sub_t] = r0
                                                            cur = 0
                                                            t0 = r0
                                                            while t0 >=s 0 do
                                                                if cur >=u 3 then
                                                                    break
                                                                end
                                                                a0 = docp
                                                                a1 = t0
                                                                invoke _anim_json_tok_f64
                                                                t0 = r0
                                                                t1 = r1
                                                                if t0 ~= 0 then
                                                                    base = cache
                                                                    a0 = mem64[stack + frame.off_rest_s]
                                                                    base += a0
                                                                    t0 = idx
                                                                    a0 = 24
                                                                    t0 *= a0
                                                                    a1 = cur
                                                                    a1 <<= 3
                                                                    t0 += a1
                                                                    mem64[base + t0] = t1
                                                                end
                                                                a0 = docp
                                                                a1 = mem64[stack + frame.sub_t]
                                                                invoke js.next
                                                                mem64[stack + frame.sub_t] = r0
                                                                t0 = r0
                                                                cur += 1
                                                            end
                                                        end

                                                        a0 = docp
                                                        a1 = mem64[stack + frame.cur_t]
                                                        invoke js.next
                                                        mem64[stack + frame.cur_t] = r0
                                                        t0 = r0
                                                        idx += 1
                                                    end

                                                    // 9. Resolve animations[0].channels into AnimCacheChan[] once
                                                    t0 = 0
                                                    mem64[stack + frame.act_chans] = t0
                                                    t0 = mem64[stack + frame.chans_t]
                                                    t1 = mem64[stack + frame.samps_t]
                                                    if t0 >=s 0 then
                                                    if t1 >=s 0 then
                                                        a0 = docp
                                                        a1 = t0
                                                        invoke js.first_child
                                                        mem64[stack + frame.cur_t] = r0
                                                        t0 = r0
                                                        while t0 >=s 0 do
                                                            a0 = mem64[stack + frame.act_chans]
                                                            a1 = mem64[stack + frame.max_chans]
                                                            if a0 >=u a1 then
                                                                break
                                                            end

                                                            a0 = docp
                                                            a1 = t0
                                                            addr @a2, s_ak_target
                                                            invoke js.object_get
                                                            mem64[stack + frame.targ_t] = r0
                                                            t0 = r0
                                                            if t0 >=s 0 then
                                                                a0 = docp
                                                                a1 = t0
                                                                addr @a2, s_ak_node
                                                                invoke js.object_get
                                                                t0 = r0
                                                                if t0 >=s 0 then
                                                                    a0 = docp
                                                                    a1 = t0
                                                                    invoke js.as_u32
                                                                    t0 = r0
                                                                    t1 = r1
                                                                    if t0 ~= 0 then
                                                                        a0 = mem64[stack + frame.num_nodes]
                                                                        if t1 <u a0 then
                                                                            mem64[stack + frame.n_idx] = t1

                                                                            t0 = 3
                                                                            mem64[stack + frame.pkind] = t0
                                                                            a0 = docp
                                                                            a1 = mem64[stack + frame.targ_t]
                                                                            addr @a2, s_ak_path
                                                                            invoke js.object_get
                                                                            mem64[stack + frame.sub_t] = r0
                                                                            t0 = r0
                                                                            if t0 >=s 0 then
                                                                                a0 = docp
                                                                                a1 = t0
                                                                                addr @a2, s_ak_translation
                                                                                invoke js.token_equals
                                                                                if r0 ~= 0 then
                                                                                    t0 = 0
                                                                                    mem64[stack + frame.pkind] = t0
                                                                                else
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.sub_t]
                                                                                    addr @a2, s_ak_rotation
                                                                                    invoke js.token_equals
                                                                                    if r0 ~= 0 then
                                                                                        t0 = 1
                                                                                        mem64[stack + frame.pkind] = t0
                                                                                    else
                                                                                        a0 = docp
                                                                                        a1 = mem64[stack + frame.sub_t]
                                                                                        addr @a2, s_ak_scale
                                                                                        invoke js.token_equals
                                                                                        if r0 ~= 0 then
                                                                                            t0 = 2
                                                                                            mem64[stack + frame.pkind] = t0
                                                                                        end
                                                                                    end
                                                                                end
                                                                            end

                                                                            t0 = mem64[stack + frame.pkind]
                                                                            if t0 <u 3 then
                                                                                a0 = docp
                                                                                a1 = mem64[stack + frame.cur_t]
                                                                                addr @a2, s_ak_sampler
                                                                                invoke js.object_get
                                                                                t0 = r0
                                                                                if t0 >=s 0 then
                                                                                    a0 = docp
                                                                                    a1 = t0
                                                                                    invoke js.as_u32
                                                                                    t0 = r0
                                                                                    t1 = r1
                                                                                    if t0 ~= 0 then
                                                                                        a0 = docp
                                                                                        a1 = mem64[stack + frame.samps_t]
                                                                                        a2 = t1
                                                                                        invoke js.array_get
                                                                                        mem64[stack + frame.samp_t] = r0
                                                                                        t0 = r0
                                                                                        if t0 >=s 0 then
                                                                                            a0 = docp
                                                                                            a1 = t0
                                                                                            addr @a2, s_ak_input
                                                                                            invoke js.object_get
                                                                                            t0 = r0
                                                                                            if t0 >=s 0 then
                                                                                                a0 = docp
                                                                                                a1 = t0
                                                                                                invoke js.as_u32
                                                                                                t0 = r0
                                                                                                t1 = r1
                                                                                                if t0 ~= 0 then
                                                                                                    a0 = docp
                                                                                                    a1 = mem64[stack + frame.accs_t]
                                                                                                    a2 = mem64[stack + frame.bvs_t]
                                                                                                    a3 = t1
                                                                                                    a4 = 0
                                                                                                    addr_stack @a5, frame.info3
                                                                                                    invoke iou.glb_resolve_accessor
                                                                                                    if r0 ~= 0 then
                                                                                                    addr_stack @t1, frame.info3
                                                                                                    a0 = mem64[t1 + iou.GlbAccInfo.comp_type]
                                                                                                    movi @t0, 5126
                                                                                                    if a0 == t0 then
                                                                                                        // Write input fields into candidate AnimCacheChan slot
                                                                                                        base = mem64[stack + frame.act_chans]
                                                                                                        base <<= 6
                                                                                                        t0 = mem64[stack + frame.off_chans]
                                                                                                        base += t0
                                                                                                        base += cache

                                                                                                        a0 = mem64[stack + frame.pkind]
                                                                                                        mem64[base + AnimCacheChan.pkind] = a0
                                                                                                        a0 = mem64[t1 + iou.GlbAccInfo.count]
                                                                                                        mem64[base + AnimCacheChan.k_cnt] = a0
                                                                                                        a0 = mem64[t1 + iou.GlbAccInfo.byte_off]
                                                                                                        mem64[base + AnimCacheChan.in_off] = a0
                                                                                                        a0 = mem64[t1 + iou.GlbAccInfo.stride]
                                                                                                        mem64[base + AnimCacheChan.in_str] = a0

                                                                                                        // Resolve sampler.output accessor
                                                                                                        a0 = docp
                                                                                                        a1 = mem64[stack + frame.samp_t]
                                                                                                        addr @a2, s_ak_output
                                                                                                        invoke js.object_get
                                                                                                        t0 = r0
                                                                                                        if t0 >=s 0 then
                                                                                                            a0 = docp
                                                                                                            a1 = t0
                                                                                                            invoke js.as_u32
                                                                                                            t0 = r0
                                                                                                            t1 = r1
                                                                                                            if t0 ~= 0 then
                                                                                                                a0 = docp
                                                                                                                a1 = mem64[stack + frame.accs_t]
                                                                                                                a2 = mem64[stack + frame.bvs_t]
                                                                                                                a3 = t1
                                                                                                                a4 = 0
                                                                                                                addr_stack @a5, frame.info3
                                                                                                                invoke iou.glb_resolve_accessor
                                                                                                                if r0 ~= 0 then
                                                                                                                addr_stack @t1, frame.info3
                                                                                                                a0 = mem64[t1 + iou.GlbAccInfo.comp_type]
                                                                                                                movi @t0, 5126
                                                                                                                if a0 == t0 then
                                                                                                                    a0 = mem64[t1 + iou.GlbAccInfo.count]
                                                                                                                    mem64[base + AnimCacheChan.out_cnt] = a0
                                                                                                                    a0 = mem64[t1 + iou.GlbAccInfo.byte_off]
                                                                                                                    mem64[base + AnimCacheChan.out_off] = a0
                                                                                                                    a0 = mem64[t1 + iou.GlbAccInfo.stride]
                                                                                                                    mem64[base + AnimCacheChan.out_str] = a0
                                                                                                                    a0 = mem64[stack + frame.n_idx]
                                                                                                                    mem64[base + AnimCacheChan.n_idx] = a0

                                                                                                                    // Track max t_last across channels for header metadata
                                                                                                                    t0 = mem64[base + AnimCacheChan.k_cnt]
                                                                                                                    if t0 >u 0 then
                                                                                                                        t0 -= 1
                                                                                                                        t1 = mem64[base + AnimCacheChan.in_str]
                                                                                                                        if t1 <u 4 then
                                                                                                                            t1 = 4
                                                                                                                        end
                                                                                                                        t0 *= t1
                                                                                                                        t1 = mem64[base + AnimCacheChan.in_off]
                                                                                                                        t0 += t1
                                                                                                                        t1 = t0
                                                                                                                        t1 += 4
                                                                                                                        a0 = mem64[stack + frame.bin_len]
                                                                                                                        if t1 <=u a0 then
                                                                                                                            a1 = mem64[stack + frame.bin_p]
                                                                                                                            a0 = mem32[a1 + t0]
                                                                                                                            invoke fm.f32_to_f64_bits
                                                                                                                            cur = r0
                                                                                                                            a0 = cur
                                                                                                                            a1 = mem64[stack + frame.t_last_max]
                                                                                                                            invoke fm.f64_cmp_gt
                                                                                                                            if r0 ~= 0 then
                                                                                                                                mem64[stack + frame.t_last_max] = cur
                                                                                                                            end
                                                                                                                        end
                                                                                                                    end

                                                                                                                    t0 = mem64[stack + frame.act_chans]
                                                                                                                    t0 += 1
                                                                                                                    mem64[stack + frame.act_chans] = t0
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

                                                            a0 = docp
                                                            a1 = mem64[stack + frame.cur_t]
                                                            invoke js.next
                                                            mem64[stack + frame.cur_t] = r0
                                                            t0 = r0
                                                        end
                                                    end
                                                    end

                                                    t0 = mem64[stack + frame.act_chans]
                                                    mem32[cache + AnimClipCache.chan_count] = t0:32
                                                    t0 = mem64[stack + frame.t_last_max]
                                                    mem64[cache + AnimClipCache.t_last_f64] = t0

                                                    // 10. Pre-convert extra.ibms (f32 -> f64) & resolve joint_nodes[] once
                                                    idx = 0
                                                    t0 = mem64[stack + frame.jcnt]
                                                    while idx <u t0 do
                                                        cur = 0
                                                        while cur <u 16 do
                                                            t0 = idx
                                                            t0 <<= 6
                                                            t1 = cur
                                                            t1 <<= 2
                                                            t0 += t1
                                                            t1 = mem64[stack + frame.extra_p]
                                                            t1 = mem64[t1 + abi0.MeshExtra.ibms]
                                                            t0 += t1
                                                            a0 = mem32[t0]
                                                            invoke fm.f32_to_f64_bits
                                                            t0 = r0

                                                            base = cache
                                                            t1 = mem64[stack + frame.off_ibm]
                                                            base += t1
                                                            t1 = idx
                                                            t1 <<= 7
                                                            base += t1
                                                            t1 = cur
                                                            t1 <<= 3
                                                            mem64[base + t1] = t0
                                                            cur += 1
                                                        end

                                                        // Resolve anim_node via extra.joint_map if present
                                                        cur = idx
                                                        t1 = mem64[stack + frame.extra_p]
                                                        t0 = mem64[t1 + abi0.MeshExtra.bone_names]
                                                        if t0 ~= 0 then
                                                            t0 = mem64[t1 + abi0.MeshExtra.joint_map]
                                                            if t0 ~= 0 then
                                                                a0 = idx
                                                                a0 <<= 2
                                                                a1 = mem32[t0 + a0]
                                                                t0 = mem64[stack + frame.anim_ncnt]
                                                                if a1 <u t0 then
                                                                    cur = a1
                                                                end
                                                            end
                                                        end
                                                        base = cache
                                                        t0 = mem64[stack + frame.off_jnodes]
                                                        base += t0
                                                        t0 = idx
                                                        t0 <<= 2
                                                        mem32[base + t0] = cur:32

                                                        idx += 1
                                                        t0 = mem64[stack + frame.jcnt]
                                                    end

                                                    // 11. Copy GLB BIN chunk once into cache + off_bin
                                                    t0 = mem64[stack + frame.bin_len]
                                                    if t0 >u 0 then
                                                        a0 = cache
                                                        t1 = mem64[stack + frame.off_bin]
                                                        a0 += t1
                                                        a1 = mem64[stack + frame.bin_p]
                                                        a2 = t0
                                                        invoke mem.copy
                                                    end

                                                    a0 = mem64[stack + frame.out_sz_p]
                                                    t0 = mem64[stack + frame.total_sz]
                                                    mem64[a0] = t0
                                                    mem64[stack + frame.ret_cache] = cache
                                                end
                                            end
                                            end
                                            end
                                            end
                                        end

                                        // Always unmap temporary 1 MiB JSON token arena
                                        a0 = mem64[stack + frame.tok_p]
                                        movi @a1, ANIM_TOKS_BYTES
                                        invoke linux.munmap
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

            r0 = mem64[stack + frame.ret_cache]
        end
        ret
    end

// ---- Internal: Zero-Allocation Frame Evaluation from Pre-Parsed AnimClipCache ----
// _anim_eval_cache(arg0=*AnimClipCache cache, arg1=time_sec_f64, arg2=*EditMesh mesh, arg3=*AnimOutBuf out) -> ret0=REGI_OK|err
align 4
_anim_eval_cache:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(t_sec: u64, mp: u64, extra_p: u64, out_vx: u64, out_vy: u64, out_vz: u64, out_wm: u64, num_nodes: u64, jcnt: u64, ccnt: u64, bin_p: u64, bin_len: u64, pass: u64, all_done: u64, rt_flag: u64, rt_dst: u64, tmp_t: u64[3]), align 16
            let cache @ abi.s0, scr @ abi.s1, idx @ abi.s2, cur @ abi.s3, base @ abi.s4
            cache = a0
            mem64[stack + frame.t_sec] = a1
            mem64[stack + frame.mp] = a2
            t0 = mem64[a3 + AnimOutBuf.vx]
            mem64[stack + frame.out_vx] = t0
            t0 = mem64[a3 + AnimOutBuf.vy]
            mem64[stack + frame.out_vy] = t0
            t0 = mem64[a3 + AnimOutBuf.vz]
            mem64[stack + frame.out_vz] = t0
            t0 = mem64[a3 + AnimOutBuf.wm]
            mem64[stack + frame.out_wm] = t0

            t0 = mem64[a2 + abi0.EditMesh.name_off]
            mem64[stack + frame.extra_p] = t0
            t1 = mem32[t0 + abi0.MeshExtra.anim_active]
            t1 &= ANIM_RETARGET_FLAG
            mem64[stack + frame.rt_flag] = t1

            scr = cache
            t0 = mem64[cache + AnimClipCache.off_scratch]
            scr += t0

            t0 = mem32[cache + AnimClipCache.node_count]
            mem64[stack + frame.num_nodes] = t0
            t0 = mem32[cache + AnimClipCache.joint_count]
            mem64[stack + frame.jcnt] = t0
            t0 = mem32[cache + AnimClipCache.chan_count]
            mem64[stack + frame.ccnt] = t0

            t0 = cache
            t1 = mem64[cache + AnimClipCache.off_bin]
            t0 += t1
            mem64[stack + frame.bin_p] = t0
            t0 = mem64[cache + AnimClipCache.bin_len]
            mem64[stack + frame.bin_len] = t0

            // 1. Copy rest TRS -> scratch local TRS (3 flat mem.copy calls, zero JSON!)
            a0 = scr
            t0 = mem64[cache + AnimClipCache.scr_local_t]
            a0 += t0
            a1 = cache
            t0 = mem64[cache + AnimClipCache.off_rest_t]
            a1 += t0
            a2 = mem64[stack + frame.num_nodes]
            t0 = 24
            a2 *= t0
            invoke mem.copy

            a0 = scr
            t0 = mem64[cache + AnimClipCache.scr_local_r]
            a0 += t0
            a1 = cache
            t0 = mem64[cache + AnimClipCache.off_rest_r]
            a1 += t0
            a2 = mem64[stack + frame.num_nodes]
            a2 <<= 5
            invoke mem.copy

            a0 = scr
            t0 = mem64[cache + AnimClipCache.scr_local_s]
            a0 += t0
            a1 = cache
            t0 = mem64[cache + AnimClipCache.off_rest_s]
            a1 += t0
            a2 = mem64[stack + frame.num_nodes]
            t0 = 24
            a2 *= t0
            invoke mem.copy

            // 2. Evaluate all pre-resolved animation channels directly from cache
            idx = 0
            cur = mem64[stack + frame.ccnt]
            while idx <u cur do
                base = idx
                base <<= 6
                t0 = mem64[cache + AnimClipCache.off_chans]
                base += t0
                base += cache

                t1 = mem64[base + AnimCacheChan.pkind]
                t0 = mem64[base + AnimCacheChan.n_idx]
                if t1 == 0 then
                    a4 = 24
                    t0 *= a4
                    a4 = mem64[cache + AnimClipCache.scr_local_t]
                    a4 += t0
                    a4 += scr
                    t1 = mem64[stack + frame.rt_flag]
                    if t1 ~= 0 then
                        // Delta-translation retargeting: local_t = rest_t + (val(t) - val(0))
                        // Preserves target skeleton bone lengths while keeping all animated root/bone motion!
                        mem64[stack + frame.rt_dst] = a4
                        a0 = mem64[stack + frame.bin_p]
                        a1 = mem64[stack + frame.bin_len]
                        a2 = mem64[stack + frame.t_sec]
                        a3 = base
                        addr_stack @a4, frame.tmp_t
                        invoke _anim_eval_channel

                        t0 = mem64[base + AnimCacheChan.out_off]
                        a1 = t0
                        a1 += 12
                        a2 = mem64[stack + frame.bin_len]
                        if a1 <=u a2 then
                            a3 = mem64[stack + frame.bin_p]
                            a3 += t0
                            // X: dst[0] += tmp_t[0] - k0[0]
                            a0 = mem32[a3 + 0]
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.tmp_t + 0]
                            invoke fm.f64_sub
                            a1 = r0
                            a2 = mem64[stack + frame.rt_dst]
                            a0 = mem64[a2 + 0]
                            invoke fm.f64_add
                            a2 = mem64[stack + frame.rt_dst]
                            mem64[a2 + 0] = r0

                            // Y: dst[1] += tmp_t[1] - k0[1]
                            t0 = mem64[base + AnimCacheChan.out_off]
                            a3 = mem64[stack + frame.bin_p]
                            a3 += t0
                            a0 = mem32[a3 + 4]
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.tmp_t + 8]
                            invoke fm.f64_sub
                            a1 = r0
                            a2 = mem64[stack + frame.rt_dst]
                            a0 = mem64[a2 + 8]
                            invoke fm.f64_add
                            a2 = mem64[stack + frame.rt_dst]
                            mem64[a2 + 8] = r0

                            // Z: dst[2] += tmp_t[2] - k0[2]
                            t0 = mem64[base + AnimCacheChan.out_off]
                            a3 = mem64[stack + frame.bin_p]
                            a3 += t0
                            a0 = mem32[a3 + 8]
                            invoke fm.f32_to_f64_bits
                            a1 = r0
                            a0 = mem64[stack + frame.tmp_t + 16]
                            invoke fm.f64_sub
                            a1 = r0
                            a2 = mem64[stack + frame.rt_dst]
                            a0 = mem64[a2 + 16]
                            invoke fm.f64_add
                            a2 = mem64[stack + frame.rt_dst]
                            mem64[a2 + 16] = r0
                        end
                    else
                        a0 = mem64[stack + frame.bin_p]
                        a1 = mem64[stack + frame.bin_len]
                        a2 = mem64[stack + frame.t_sec]
                        a3 = base
                        invoke _anim_eval_channel
                    end
                else
                    if t1 == 1 then
                        t0 <<= 5
                        a4 = mem64[cache + AnimClipCache.scr_local_r]
                        a4 += t0
                        a4 += scr
                    else
                        a4 = 24
                        t0 *= a4
                        a4 = mem64[cache + AnimClipCache.scr_local_s]
                        a4 += t0
                        a4 += scr
                    end
                    a0 = mem64[stack + frame.bin_p]
                    a1 = mem64[stack + frame.bin_len]
                    a2 = mem64[stack + frame.t_sec]
                    a3 = base
                    invoke _anim_eval_channel
                end

                idx += 1
            end

            // 3. Build column-major local_m[j] = T * R(q) * S for j = 0..num_nodes-1
            idx = 0
            cur = mem64[stack + frame.num_nodes]
            while idx <u cur do
                t1 = idx
                a0 = 24
                t1 *= a0
                a0 = mem64[cache + AnimClipCache.scr_local_t]
                a0 += t1
                a0 += scr

                t1 = idx
                t1 <<= 5
                a1 = mem64[cache + AnimClipCache.scr_local_r]
                a1 += t1
                a1 += scr

                t1 = idx
                a2 = 24
                t1 *= a2
                a2 = mem64[cache + AnimClipCache.scr_local_s]
                a2 += t1
                a2 += scr

                t1 = idx
                t1 <<= 7
                a3 = mem64[cache + AnimClipCache.scr_local_m]
                a3 += t1
                a3 += scr

                invoke _anim_trs_to_mat4
                idx += 1
            end

            // 4. Zero wdone[0..num_nodes-1] and resolve world_m[0..num_nodes-1] iteratively
            a0 = scr
            a1 = mem64[stack + frame.num_nodes]
            invoke mem.zero

            base = cache
            t0 = mem64[cache + AnimClipCache.off_parent]
            base += t0

            t0 = 0
            mem64[stack + frame.pass] = t0
            while t0 <u 32 do
                t1 = 1
                mem64[stack + frame.all_done] = t1
                idx = 0
                cur = mem64[stack + frame.num_nodes]
                while idx <u cur do
                    t1 = mem8[scr + idx]
                    if t1 == 0 then
                        t0 = idx
                        t0 <<= 2
                        t1 = mem32[base + t0]
                        if t1 >=u cur then
                            // Root node: world_m[idx] = local_m[idx]
                            t0 = idx
                            t0 <<= 7
                            a0 = mem64[cache + AnimClipCache.scr_world_m]
                            a0 += t0
                            a0 += scr
                            a1 = mem64[cache + AnimClipCache.scr_local_m]
                            a1 += t0
                            a1 += scr
                            a2 = 128
                            invoke mem.copy

                            t1 = 1
                            mem8[scr + idx] = t1
                        else
                            a0 = mem8[scr + t1]
                            if a0 ~= 0 then
                                // world_m[idx] = world_m[parent] * local_m[idx]
                                t0 = t1
                                t0 <<= 7
                                a0 = mem64[cache + AnimClipCache.scr_world_m]
                                a0 += t0
                                a0 += scr

                                t0 = idx
                                t0 <<= 7
                                a1 = mem64[cache + AnimClipCache.scr_local_m]
                                a1 += t0
                                a1 += scr

                                a2 = mem64[cache + AnimClipCache.scr_world_m]
                                a2 += t0
                                a2 += scr

                                invoke _anim_mat4_mul

                                t1 = 1
                                mem8[scr + idx] = t1
                            else
                                t0 = 0
                                mem64[stack + frame.all_done] = t0
                            end
                        end
                    end
                    idx += 1
                end

                t0 = mem64[stack + frame.all_done]
                if t0 ~= 0 then
                    break
                end
                t0 = mem64[stack + frame.pass]
                t0 += 1
                mem64[stack + frame.pass] = t0
            end

            // Safety fallback for unresolved nodes
            idx = 0
            cur = mem64[stack + frame.num_nodes]
            while idx <u cur do
                t1 = mem8[scr + idx]
                if t1 == 0 then
                    t0 = idx
                    t0 <<= 7
                    a0 = mem64[cache + AnimClipCache.scr_world_m]
                    a0 += t0
                    a0 += scr
                    a1 = mem64[cache + AnimClipCache.scr_local_m]
                    a1 += t0
                    a1 += scr
                    a2 = 128
                    invoke mem.copy
                end
                idx += 1
            end

            // 5. Compute skin_m[j] = world_m[joint_nodes[j]] * preconverted_ibm[j]
            //    (and export extra.world_mats only when mutating mesh in-place)
            base = cache
            t0 = mem64[cache + AnimClipCache.off_joint_nodes]
            base += t0

            idx = 0
            cur = mem64[stack + frame.jcnt]
            while idx <u cur do
                t0 = idx
                t0 <<= 2
                t1 = mem32[base + t0]               // anim_node

                // Export evaluated world_m[anim_node] (128 B) into caller-supplied out_wm (race-free!)
                a0 = mem64[stack + frame.out_wm]
                if a0 ~= 0 then
                    t0 = idx
                    t0 <<= 7
                    a0 += t0
                    a1 = t1
                    a1 <<= 7
                    t0 = mem64[cache + AnimClipCache.scr_world_m]
                    a1 += t0
                    a1 += scr
                    a2 = 128
                    invoke mem.copy
                end

                // Reload anim_node after possible mem.copy
                t0 = idx
                t0 <<= 2
                t1 = mem32[base + t0]

                a0 = t1
                a0 <<= 7
                t0 = mem64[cache + AnimClipCache.scr_world_m]
                a0 += t0
                a0 += scr

                a1 = idx
                a1 <<= 7
                t0 = mem64[cache + AnimClipCache.off_ibm]
                a1 += t0
                a1 += cache

                a2 = idx
                a2 <<= 7
                t0 = mem64[cache + AnimClipCache.scr_skin_m]
                a2 += t0
                a2 += scr

                invoke _anim_mat4_mul
                idx += 1
            end

            // 6. Apply 4-bone LBS skinning into caller-supplied (out_vx, out_vy, out_vz)
            a0 = mem64[stack + frame.mp]
            a1 = mem64[stack + frame.extra_p]
            a2 = mem64[cache + AnimClipCache.scr_skin_m]
            a2 += scr
            a3 = mem64[stack + frame.out_vx]
            a4 = mem64[stack + frame.out_vy]
            a5 = mem64[stack + frame.out_vz]
            invoke _anim_skin_mesh

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Public 3a: Bind Animation GLB (+ Optional Delta-Translation Retargeting) ----
// glb_bind_anim_ex_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh, arg4=retarget_flag) -> ret0=REGI_OK|err
align 4
glb_bind_anim_ex_jailed:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(chunks: u8[32], p_ptr: u64, m_p: u64, m_sz: u64, nread: u64, cache_p: u64, cache_sz: u64, rt_flg: u64), align 16
            let rfd @ abi.s0, mp @ abi.s1, ex @ abi.s2, res @ abi.s3, plen @ abi.s4
            rfd = a0
            mem64[stack + frame.p_ptr] = a1
            plen = a2
            mp = a3
            mem64[stack + frame.rt_flg] = a4
            res = abi0.REGI_ERR_INVAL

            if mp ~= 0 then
                t0 = mem32[mp + abi0.EditMesh.flags]
                t0 &= abi0.MESH_FLAG_HAS_EXTRA
                if t0 ~= 0 then
                    ex = mem64[mp + abi0.EditMesh.name_off]
                    if ex ~= 0 then
                        res = abi0.REGI_ERR_IO
                        a0 = rfd
                        a1 = mem64[stack + frame.p_ptr]
                        a2 = plen
                        movi @a3, ANIM_MAX_FILE_BYTES
                        addr_stack @a4, frame.nread
                        addr_stack @a5, frame.m_sz
                        invoke iou.io_read_file_jailed
                        if r0 ~= 0 then
                            mem64[stack + frame.m_p] = r0

                            // Validate GLB header + JSON chunk
                            res = abi0.REGI_ERR_INVAL
                            a0 = r0
                            a1 = mem64[stack + frame.nread]
                            addr_stack @a2, frame.chunks
                            invoke iou.glb_parse_chunks
                            if r0 ~= 0 then
                                // Build bone-name -> anim-node joint_map if mesh has bone_names & joint_map
                                res = abi0.REGI_OK
                                t0 = mem64[ex + abi0.MeshExtra.bone_names]
                                if t0 ~= 0 then
                                    t1 = mem64[ex + abi0.MeshExtra.joint_map]
                                    if t1 ~= 0 then
                                        t0 = mem32[ex + abi0.MeshExtra.joint_count]
                                        if t0 >u 0 then
                                            addr_stack @t1, frame.chunks
                                            a0 = mem64[t1 + iou.GlbChunks.json_ptr]
                                            a1 = mem64[t1 + iou.GlbChunks.json_len]
                                            a2 = ex
                                            invoke _anim_build_joint_map
                                            res = r0
                                        end
                                    end
                                end

                                if res == 0 then
                                    // Pre-parse GLB ONCE into compact packed AnimClipCache
                                    a0 = mem64[stack + frame.m_p]
                                    a1 = mem64[stack + frame.nread]
                                    a2 = ex
                                    addr_stack @a3, frame.cache_sz
                                    invoke _anim_build_cache
                                    if r0 == 0 then
                                        res = abi0.REGI_ERR_INVAL
                                    else
                                        mem64[stack + frame.cache_p] = r0

                                        // Free previous cached anim_buf if non-zero
                                        a0 = mem64[ex + abi0.MeshExtra.anim_buf]
                                        a1 = mem64[ex + abi0.MeshExtra.anim_map_sz]
                                        if a0 ~= 0 then
                                            if a1 >u 0 then
                                                invoke linux.munmap
                                            end
                                        end

                                        // Store persistent AnimClipCache mmap and activate live animation (+ retarget bit if requested)
                                        t0 = mem64[stack + frame.cache_p]
                                        mem64[ex + abi0.MeshExtra.anim_buf] = t0
                                        t0 = mem64[stack + frame.cache_sz]
                                        mem64[ex + abi0.MeshExtra.anim_len] = t0
                                        mem64[ex + abi0.MeshExtra.anim_map_sz] = t0
                                        t0 = ANIM_ACTIVE_FLAG
                                        t1 = mem64[stack + frame.rt_flg]
                                        if t1 ~= 0 then
                                            t0 |= ANIM_RETARGET_FLAG
                                        end
                                        mem32[ex + abi0.MeshExtra.anim_active] = t0:32

                                        // Evaluate initial frame at t = 0.0 via zero-alloc cache path
                                        a0 = mp
                                        a1 = fm.F64_ZERO
                                        invoke glb_tick_mesh_anim
                                        res = r0

                                        if res ~= 0 then
                                            t0 = 0
                                            mem32[ex + abi0.MeshExtra.anim_active] = t0:32
                                            mem64[ex + abi0.MeshExtra.anim_buf] = t0
                                            mem64[ex + abi0.MeshExtra.anim_len] = t0
                                            mem64[ex + abi0.MeshExtra.anim_map_sz] = t0
                                            a0 = mem64[stack + frame.cache_p]
                                            a1 = mem64[stack + frame.cache_sz]
                                            invoke linux.munmap
                                        end
                                    end
                                end
                            end

                            // Always unmap temporary raw GLB buffer (only compact AnimClipCache stays mapped!)
                            a0 = mem64[stack + frame.m_p]
                            a1 = mem64[stack + frame.m_sz]
                            invoke linux.munmap
                        end
                    end
                end
            end

            r0 = res
        end
        ret
    end

// ---- Public 3b: Bind Animation GLB (Raw glTF 2.0 Spec) ----
// glb_bind_anim_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh) -> ret0=REGI_OK|err
align 4
glb_bind_anim_jailed:
    do
        let a4 @ abi.arg4
        frame save abi.lr, align 16
            a4 = 0
            invoke glb_bind_anim_ex_jailed
        end
        ret
    end

// ---- Public 3c: Bind Animation GLB (Delta-Translation Skeleton Retargeting) ----
// glb_bind_anim_retarget_jailed(arg0=root_fd, arg1=path_ptr, arg2=path_len, arg3=*EditMesh mesh) -> ret0=REGI_OK|err
align 4
glb_bind_anim_retarget_jailed:
    do
        let a4 @ abi.arg4
        frame save abi.lr, align 16
            a4 = 1
            invoke glb_bind_anim_ex_jailed
        end
        ret
    end

// ---- Public 4a: Race-Free Non-Mutating Cached Animation Tick (+ Optional Shadow world_mats) ----
// glb_tick_mesh_anim_into_wm(arg0=*EditMesh mesh, arg1=time_sec_f64, arg2=*f64 out_vx, arg3=*f64 out_vy, arg4=*f64 out_vz, arg5=*f64 out_wm_or_0) -> ret0=REGI_OK|err
align 4
glb_tick_mesh_anim_into_wm:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(outb: u8[32], res: i64), align 16
            let mp @ abi.s0, t_sec @ abi.s1, ovx @ abi.s2, ovy @ abi.s3, ovz @ abi.s4
            mp = a0
            t_sec = a1
            ovx = a2
            ovy = a3
            ovz = a4
            addr_stack @t0, frame.outb
            mem64[t0 + AnimOutBuf.vx] = a2
            mem64[t0 + AnimOutBuf.vy] = a3
            mem64[t0 + AnimOutBuf.vz] = a4
            mem64[t0 + AnimOutBuf.wm] = a5
            t0 = abi0.REGI_ERR_INVAL
            mem64[stack + frame.res] = t0

            if mp ~= 0 then
            if ovx ~= 0 then
            if ovy ~= 0 then
            if ovz ~= 0 then
                t0 = mem32[mp + abi0.EditMesh.flags]
                t0 &= abi0.MESH_FLAG_HAS_EXTRA
                if t0 ~= 0 then
                    t1 = mem64[mp + abi0.EditMesh.name_off]
                    if t1 ~= 0 then
                        t0 = mem32[t1 + abi0.MeshExtra.anim_active]
                        if t0 ~= 0 then
                            a0 = mem64[t1 + abi0.MeshExtra.anim_buf]
                            a1 = mem64[t1 + abi0.MeshExtra.anim_len]
                            if a0 ~= 0 then
                                if a1 >=u 4 then
                                    t0 = mem32[a0 + 0]
                                    movi @t1, ANIM_CACHE_MAGIC
                                    if t0 == t1 then
                                        // Fast zero-alloc pre-parsed AnimClipCache path
                                        a1 = t_sec
                                        a2 = mp
                                        addr_stack @a3, frame.outb
                                        invoke _anim_eval_cache
                                        mem64[stack + frame.res] = r0
                                    else
                                        // Legacy raw GLB buffer fallback
                                        a2 = t_sec
                                        a3 = mp
                                        invoke glb_apply_anim_buf
                                        mem64[stack + frame.res] = r0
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

            r0 = mem64[stack + frame.res]
        end
        ret
    end

// ---- Public 4b: Race-Free Non-Mutating Cached Animation Tick (Vertices Only) ----
// glb_tick_mesh_anim_into(arg0=*EditMesh mesh, arg1=time_sec_f64, arg2=*f64 out_vx, arg3=*f64 out_vy, arg4=*f64 out_vz) -> ret0=REGI_OK|err
align 4
glb_tick_mesh_anim_into:
    do
        let a5 @ abi.arg5
        frame save abi.lr, align 16
            a5 = 0
            invoke glb_tick_mesh_anim_into_wm
        end
        ret
    end

// ---- Public 4c: Zero-I/O Zero-Alloc Cached Animation Tick (In-Place) ----
// glb_tick_mesh_anim(arg0=*EditMesh mesh, arg1=time_sec_f64) -> ret0=REGI_OK|err
align 4
glb_tick_mesh_anim:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, align 16
            if a0 == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                a2 = mem64[a0 + abi0.EditMesh.verts_x]
                a3 = mem64[a0 + abi0.EditMesh.verts_y]
                a4 = mem64[a0 + abi0.EditMesh.verts_z]
                a5 = 0
                t0 = mem32[a0 + abi0.EditMesh.flags]
                t0 &= abi0.MESH_FLAG_HAS_EXTRA
                if t0 ~= 0 then
                    t0 = mem64[a0 + abi0.EditMesh.name_off]
                    if t0 ~= 0 then
                        a5 = mem64[t0 + abi0.MeshExtra.world_mats]
                    end
                end
                invoke glb_tick_mesh_anim_into_wm
            end
        end
        ret
    end

// ---- Public 5: Attach Child Mesh to Named Parent Bone Socket ----
// glb_attach_to_bone(arg0=*EditMesh child, arg1=*EditMesh parent, arg2=bone_name_ptr, arg3=bone_name_len) -> ret0=REGI_OK|err
align 4
glb_attach_to_bone:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(child_ex: u64, bnames: u64, jcnt: u64, bptr: u64, blen: u64, res: i64), align 16
            let child @ abi.s0, parent @ abi.s1, j @ abi.s2, k @ abi.s3, slot @ abi.s4
            child = a0
            parent = a1
            mem64[stack + frame.bptr] = a2
            mem64[stack + frame.blen] = a3
            t0 = abi0.REGI_ERR_INVAL
            mem64[stack + frame.res] = t0

            if child ~= 0 then
            if parent ~= 0 then
            t0 = mem64[stack + frame.bptr]
            if t0 ~= 0 then
            t0 = mem64[stack + frame.blen]
            if t0 >u 0 then
            if t0 <=u 31 then
                t0 = mem32[child + abi0.EditMesh.flags]
                t0 &= abi0.MESH_FLAG_HAS_EXTRA
                if t0 ~= 0 then
                    t0 = mem64[child + abi0.EditMesh.name_off]
                    if t0 ~= 0 then
                        mem64[stack + frame.child_ex] = t0
                        t0 = mem32[parent + abi0.EditMesh.flags]
                        t0 &= abi0.MESH_FLAG_HAS_EXTRA
                        if t0 ~= 0 then
                            t0 = mem64[parent + abi0.EditMesh.name_off]
                            if t0 ~= 0 then
                                t1 = mem64[t0 + abi0.MeshExtra.bone_names]
                                if t1 ~= 0 then
                                    mem64[stack + frame.bnames] = t1
                                    t1 = mem32[t0 + abi0.MeshExtra.joint_count]
                                    if t1 >u 0 then
                                    if t1 <=u ANIM_MAX_JOINTS then
                                        mem64[stack + frame.jcnt] = t1
                                        j = 0
                                        while j <u t1 do
                                            slot = j
                                            slot <<= 5
                                            t0 = mem64[stack + frame.bnames]
                                            slot += t0

                                            t0 = mem64[stack + frame.blen]
                                            t1 = mem8[slot + t0]
                                            if t1 == 0 then
                                                a0 = 1
                                                a1 = mem64[stack + frame.bptr]
                                                k = 0
                                                while k <u t0 do
                                                    a2 = mem8[slot + k]
                                                    a3 = mem8[a1 + k]
                                                    if a2 ~= a3 then
                                                        a0 = 0
                                                        break
                                                    end
                                                    k += 1
                                                end
                                                if a0 ~= 0 then
                                                    t1 = mem64[stack + frame.child_ex]
                                                    mem64[t1 + abi0.MeshExtra.attach_parent] = parent
                                                    mem32[t1 + abi0.MeshExtra.attach_bone_idx] = j:32
                                                    a0 = child
                                                    invoke glb_update_attached
                                                    mem64[stack + frame.res] = r0
                                                    break
                                                end
                                            end

                                            j += 1
                                            t1 = mem64[stack + frame.jcnt]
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

            r0 = mem64[stack + frame.res]
        end
        ret
    end

// ---- Public 6a: Transform Bone-Attached Child Mesh Vertices from Parent World Bone Matrix (+ Optional Shadow Override) ----
// glb_update_attached_wm(arg0=*EditMesh child, arg1=*f64 parent_wm_override_or_0) -> ret0=REGI_OK
align 4
glb_update_attached_wm:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(wm_ovr: u64, vcnt: u64, rest_p: u64, vx_p: u64, vy_p: u64, vz_p: u64, has_rot: u64, cos_rz: u64, sin_rz: u64, tot_tx: u64, tot_ty: u64, tot_tz: u64, rx: u64, ry: u64, rz: u64, px: u64, py: u64, pz: u64, zx: u64, zy: u64, zz: u64, acc: u64), align 16
            let child @ abi.s0, cex @ abi.s1, pex @ abi.s2, mat @ abi.s3, vi @ abi.s4
            child = a0
            mem64[stack + frame.wm_ovr] = a1

            if child ~= 0 then
                t0 = mem32[child + abi0.EditMesh.flags]
                t0 &= abi0.MESH_FLAG_HAS_EXTRA
                if t0 ~= 0 then
                    cex = mem64[child + abi0.EditMesh.name_off]
                    if cex ~= 0 then
                        t0 = mem64[cex + abi0.MeshExtra.attach_parent]
                        if t0 ~= 0 then
                            t1 = mem32[t0 + abi0.EditMesh.flags]
                            t1 &= abi0.MESH_FLAG_HAS_EXTRA
                            if t1 ~= 0 then
                                pex = mem64[t0 + abi0.EditMesh.name_off]
                                if pex ~= 0 then
                                    t0 = mem32[cex + abi0.MeshExtra.attach_bone_idx]
                                    t1 = mem32[pex + abi0.MeshExtra.joint_count]
                                    if t1 <=u ANIM_MAX_JOINTS then
                                    if t0 <u t1 then
                                        mat = mem64[stack + frame.wm_ovr]
                                        if mat == 0 then
                                            mat = mem64[pex + abi0.MeshExtra.world_mats]
                                        end
                                        if mat ~= 0 then
                                            t1 = mem64[cex + abi0.MeshExtra.rest_xyz]
                                            if t1 ~= 0 then
                                                mem64[stack + frame.rest_p] = t1
                                                t0 <<= 7
                                                mat += t0

                                                // Clamp vertex count to min(child.extra.vert_count, child.vert_count)
                                                t0 = mem32[cex + abi0.MeshExtra.vert_count]
                                                t1 = mem32[child + abi0.EditMesh.vert_count]
                                                if t1 <u t0 then
                                                    t0 = t1
                                                end
                                                mem64[stack + frame.vcnt] = t0

                                                t0 = mem64[child + abi0.EditMesh.verts_x]
                                                mem64[stack + frame.vx_p] = t0
                                                t0 = mem64[child + abi0.EditMesh.verts_y]
                                                mem64[stack + frame.vy_p] = t0
                                                t0 = mem64[child + abi0.EditMesh.verts_z]
                                                mem64[stack + frame.vz_p] = t0

                                                // Precompute cos/sin(parent.extra.post_rot_z) once
                                                t0 = 0
                                                mem64[stack + frame.has_rot] = t0
                                                t0 = mem64[pex + abi0.MeshExtra.post_rot_z]
                                                movi @t1, fm.F64_ABS_MASK
                                                t0 &= t1
                                                if t0 ~= 0 then
                                                    t0 = 1
                                                    mem64[stack + frame.has_rot] = t0
                                                    a0 = mem64[pex + abi0.MeshExtra.post_rot_z]
                                                    invoke fm.f64_cos
                                                    mem64[stack + frame.cos_rz] = r0
                                                    a0 = mem64[pex + abi0.MeshExtra.post_rot_z]
                                                    invoke fm.f64_sin
                                                    mem64[stack + frame.sin_rz] = r0
                                                end

                                                // Precompute combined post translation (parent.post_t* + child.post_t*)
                                                a0 = mem64[pex + abi0.MeshExtra.post_tx]
                                                a1 = mem64[cex + abi0.MeshExtra.post_tx]
                                                t0 = a0
                                                movi @t1, fm.F64_ABS_MASK
                                                t0 &= t1
                                                if t0 == 0 then
                                                    mem64[stack + frame.tot_tx] = a1
                                                else
                                                    t0 = a1
                                                    t0 &= t1
                                                    if t0 == 0 then
                                                        mem64[stack + frame.tot_tx] = a0
                                                    else
                                                        invoke fm.f64_add
                                                        mem64[stack + frame.tot_tx] = r0
                                                    end
                                                end

                                                a0 = mem64[pex + abi0.MeshExtra.post_ty]
                                                a1 = mem64[cex + abi0.MeshExtra.post_ty]
                                                t0 = a0
                                                movi @t1, fm.F64_ABS_MASK
                                                t0 &= t1
                                                if t0 == 0 then
                                                    mem64[stack + frame.tot_ty] = a1
                                                else
                                                    t0 = a1
                                                    t0 &= t1
                                                    if t0 == 0 then
                                                        mem64[stack + frame.tot_ty] = a0
                                                    else
                                                        invoke fm.f64_add
                                                        mem64[stack + frame.tot_ty] = r0
                                                    end
                                                end

                                                a0 = mem64[pex + abi0.MeshExtra.post_tz]
                                                a1 = mem64[cex + abi0.MeshExtra.post_tz]
                                                t0 = a0
                                                movi @t1, fm.F64_ABS_MASK
                                                t0 &= t1
                                                if t0 == 0 then
                                                    mem64[stack + frame.tot_tz] = a1
                                                else
                                                    t0 = a1
                                                    t0 &= t1
                                                    if t0 == 0 then
                                                        mem64[stack + frame.tot_tz] = a0
                                                    else
                                                        invoke fm.f64_add
                                                        mem64[stack + frame.tot_tz] = r0
                                                    end
                                                end

                                                // Transform every vertex v = 0..vcnt-1 by M = parent.world_mats[bidx]
                                                vi = 0
                                                t0 = mem64[stack + frame.vcnt]
                                                while vi <u t0 do
                                                    t0 = vi
                                                    t1 = 12
                                                    t0 *= t1
                                                    t1 = mem64[stack + frame.rest_p]
                                                    t0 += t1

                                                    a0 = mem32[t0 + 0]
                                                    invoke fm.f32_to_f64_bits
                                                    mem64[stack + frame.rx] = r0

                                                    t0 = vi
                                                    t1 = 12
                                                    t0 *= t1
                                                    t1 = mem64[stack + frame.rest_p]
                                                    t0 += t1
                                                    a0 = mem32[t0 + 4]
                                                    invoke fm.f32_to_f64_bits
                                                    mem64[stack + frame.ry] = r0

                                                    t0 = vi
                                                    t1 = 12
                                                    t0 *= t1
                                                    t1 = mem64[stack + frame.rest_p]
                                                    t0 += t1
                                                    a0 = mem32[t0 + 8]
                                                    invoke fm.f32_to_f64_bits
                                                    mem64[stack + frame.rz] = r0

                                                    // px = M[0]*rx + M[4]*ry + M[8]*rz + M[12]
                                                    a0 = mem64[mat + 0]
                                                    a1 = mem64[stack + frame.rx]
                                                    invoke fm.f64_mul
                                                    mem64[stack + frame.acc] = r0

                                                    a0 = mem64[mat + 32]
                                                    a1 = mem64[stack + frame.ry]
                                                    invoke fm.f64_mul
                                                    t0 = r0
                                                    a0 = mem64[stack + frame.acc]
                                                    a1 = t0
                                                    invoke fm.f64_add
                                                    mem64[stack + frame.acc] = r0

                                                    a0 = mem64[mat + 64]
                                                    a1 = mem64[stack + frame.rz]
                                                    invoke fm.f64_mul
                                                    t0 = r0
                                                    a0 = mem64[stack + frame.acc]
                                                    a1 = t0
                                                    invoke fm.f64_add
                                                    t0 = r0
                                                    a0 = t0
                                                    a1 = mem64[mat + 96]
                                                    invoke fm.f64_add
                                                    mem64[stack + frame.px] = r0

                                                    // py = M[1]*rx + M[5]*ry + M[9]*rz + M[13]
                                                    a0 = mem64[mat + 8]
                                                    a1 = mem64[stack + frame.rx]
                                                    invoke fm.f64_mul
                                                    mem64[stack + frame.acc] = r0

                                                    a0 = mem64[mat + 40]
                                                    a1 = mem64[stack + frame.ry]
                                                    invoke fm.f64_mul
                                                    t0 = r0
                                                    a0 = mem64[stack + frame.acc]
                                                    a1 = t0
                                                    invoke fm.f64_add
                                                    mem64[stack + frame.acc] = r0

                                                    a0 = mem64[mat + 72]
                                                    a1 = mem64[stack + frame.rz]
                                                    invoke fm.f64_mul
                                                    t0 = r0
                                                    a0 = mem64[stack + frame.acc]
                                                    a1 = t0
                                                    invoke fm.f64_add
                                                    t0 = r0
                                                    a0 = t0
                                                    a1 = mem64[mat + 104]
                                                    invoke fm.f64_add
                                                    mem64[stack + frame.py] = r0

                                                    // pz = M[2]*rx + M[6]*ry + M[10]*rz + M[14]
                                                    a0 = mem64[mat + 16]
                                                    a1 = mem64[stack + frame.rx]
                                                    invoke fm.f64_mul
                                                    mem64[stack + frame.acc] = r0

                                                    a0 = mem64[mat + 48]
                                                    a1 = mem64[stack + frame.ry]
                                                    invoke fm.f64_mul
                                                    t0 = r0
                                                    a0 = mem64[stack + frame.acc]
                                                    a1 = t0
                                                    invoke fm.f64_add
                                                    mem64[stack + frame.acc] = r0

                                                    a0 = mem64[mat + 80]
                                                    a1 = mem64[stack + frame.rz]
                                                    invoke fm.f64_mul
                                                    t0 = r0
                                                    a0 = mem64[stack + frame.acc]
                                                    a1 = t0
                                                    invoke fm.f64_add
                                                    t0 = r0
                                                    a0 = t0
                                                    a1 = mem64[mat + 112]
                                                    invoke fm.f64_add
                                                    mem64[stack + frame.pz] = r0

                                                    // glTF Y-up (px, py, pz) -> Regigigas Z-up (zx=px, zy=-pz, zz=py)
                                                    t0 = mem64[stack + frame.px]
                                                    mem64[stack + frame.zx] = t0
                                                    a0 = mem64[stack + frame.pz]
                                                    invoke fm.f64_neg
                                                    mem64[stack + frame.zy] = r0
                                                    t0 = mem64[stack + frame.py]
                                                    mem64[stack + frame.zz] = t0

                                                    // Optional parent post_rot_z
                                                    t0 = mem64[stack + frame.has_rot]
                                                    if t0 ~= 0 then
                                                        a0 = mem64[stack + frame.zx]
                                                        a1 = mem64[stack + frame.cos_rz]
                                                        invoke fm.f64_mul
                                                        mem64[stack + frame.acc] = r0
                                                        a0 = mem64[stack + frame.zy]
                                                        a1 = mem64[stack + frame.sin_rz]
                                                        invoke fm.f64_mul
                                                        t0 = r0
                                                        a0 = mem64[stack + frame.acc]
                                                        a1 = t0
                                                        invoke fm.f64_sub
                                                        mem64[stack + frame.px] = r0

                                                        a0 = mem64[stack + frame.zx]
                                                        a1 = mem64[stack + frame.sin_rz]
                                                        invoke fm.f64_mul
                                                        mem64[stack + frame.acc] = r0
                                                        a0 = mem64[stack + frame.zy]
                                                        a1 = mem64[stack + frame.cos_rz]
                                                        invoke fm.f64_mul
                                                        t0 = r0
                                                        a0 = mem64[stack + frame.acc]
                                                        a1 = t0
                                                        invoke fm.f64_add
                                                        mem64[stack + frame.zy] = r0

                                                        t0 = mem64[stack + frame.px]
                                                        mem64[stack + frame.zx] = t0
                                                    end

                                                    // Optional combined post translation
                                                    t0 = mem64[stack + frame.tot_tx]
                                                    movi @t1, fm.F64_ABS_MASK
                                                    t0 &= t1
                                                    if t0 ~= 0 then
                                                        a0 = mem64[stack + frame.zx]
                                                        a1 = mem64[stack + frame.tot_tx]
                                                        invoke fm.f64_add
                                                        mem64[stack + frame.zx] = r0
                                                    end

                                                    t0 = mem64[stack + frame.tot_ty]
                                                    movi @t1, fm.F64_ABS_MASK
                                                    t0 &= t1
                                                    if t0 ~= 0 then
                                                        a0 = mem64[stack + frame.zy]
                                                        a1 = mem64[stack + frame.tot_ty]
                                                        invoke fm.f64_add
                                                        mem64[stack + frame.zy] = r0
                                                    end

                                                    t0 = mem64[stack + frame.tot_tz]
                                                    movi @t1, fm.F64_ABS_MASK
                                                    t0 &= t1
                                                    if t0 ~= 0 then
                                                        a0 = mem64[stack + frame.zz]
                                                        a1 = mem64[stack + frame.tot_tz]
                                                        invoke fm.f64_add
                                                        mem64[stack + frame.zz] = r0
                                                    end

                                                    t1 = vi
                                                    t1 <<= 3
                                                    t0 = mem64[stack + frame.zx]
                                                    a0 = mem64[stack + frame.vx_p]
                                                    mem64[a0 + t1] = t0

                                                    t0 = mem64[stack + frame.zy]
                                                    a0 = mem64[stack + frame.vy_p]
                                                    mem64[a0 + t1] = t0

                                                    t0 = mem64[stack + frame.zz]
                                                    a0 = mem64[stack + frame.vz_p]
                                                    mem64[a0 + t1] = t0

                                                    vi += 1
                                                    t0 = mem64[stack + frame.vcnt]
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

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Public 6b: Transform Bone-Attached Child Mesh Vertices from Parent MeshExtra.world_mats ----
// glb_update_attached(arg0=*EditMesh child) -> ret0=REGI_OK
align 4
glb_update_attached:
    do
        let a1 @ abi.arg1
        frame save abi.lr, align 16
            a1 = 0
            invoke glb_update_attached_wm
        end
        ret
    end

end
