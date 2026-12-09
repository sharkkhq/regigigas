// src/l6_io/io_util.asm — Shared L6 I/O, Jailed File Loader & glTF/GLB Parsing Utilities
// Dual-arch portable Kyogre assembly (sysv_x64 & aapcs64), zero libc, contract-proven.
//
// Regions:
//   - text_f64 : bb_push_f64_short                           (deps: bb.text_fmt)
//   - text_fs  : io_read_file_jailed                         (deps: mem, linux, linux_fs)
//   - text_glb : glb_parse_chunks, glb_resolve_accessor      (deps: js)
//   - rodata   : glTF JSON key strings for glb_resolve_accessor

import "std/mem.asm" as mem
import "std/ds/bytebuf.asm" as bb
import "std/json.asm" as js
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs

// ---- glTF 2.0 Binary (.glb) Constants ----
GLB_MAGIC      = 0x46546C67     // "glTF"
GLB_CHUNK_JSON = 0x4E4F534A     // "JSON"
GLB_CHUNK_BIN  = 0x004E4942     // "BIN\0"

// ---- Shared Structs ----

// 32-byte parsed GLB chunk descriptors
struct GlbChunks, layout=c
    json_ptr: u64               // +0
    json_len: u64               // +8
    bin_ptr:  u64               // +16 (0 if no BIN chunk)
    bin_len:  u64               // +24 (0 if no BIN chunk)
end

// 32-byte resolved glTF accessor descriptor
struct GlbAccInfo, layout=c
    byte_off:  u64              // +0  bv.byteOffset + acc.byteOffset
    stride:    u64              // +8  bv.byteStride (or def_stride)
    count:     u64              // +16 acc.count
    comp_type: u64              // +24 acc.componentType
end

// ---- Contracts ----

// bb_push_f64_short(arg0=*ByteBuf, arg1=f64_bits) -> ret0=1 ok / 0 fail
contract bb_push_f64_short
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

// io_read_file_jailed(arg0=root_fd, arg1=rel_path, arg2=rel_len, arg3=max_bytes,
//                     arg4=*u64 out_len, arg5=*u64 out_map_sz) -> ret0=mapped_ptr (0 on err)
contract io_read_file_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 768
    stack_net 0
end

// glb_parse_chunks(arg0=buf, arg1=blen, arg2=*GlbChunks out) -> ret0=1 ok / 0 fail
contract glb_parse_chunks
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

// glb_resolve_accessor(arg0=*JsonDoc, arg1=accs_tok_or_neg1, arg2=bvs_tok,
//                      arg3=acc_idx_or_tok, arg4=def_stride, arg5=*GlbAccInfo out) -> ret0=1 ok / 0 fail
contract glb_resolve_accessor
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

// ---- Read-Only glTF JSON Keys ----

region rodata
s_k_count:         byte "count", 0
s_k_componentType: byte "componentType", 0
s_k_bufferView:    byte "bufferView", 0
s_k_byteOffset:    byte "byteOffset", 0
s_k_byteStride:    byte "byteStride", 0
end

// ============================================================================
// Region: text_f64 (Canonicalized -0.0 -> +0.0 Shortest-Roundtrip f64 Formatter)
// ============================================================================

region text_f64

align 4
bb_push_f64_short:
    do
        let a1 @ abi.arg1, t0 @ abi.t0
        movi @t0, 0x8000000000000000
        if a1 == t0 then
            a1 = 0
        end
        tail_invoke bb.push_f64_short
    end

end

// ============================================================================
// Region: text_fs (Slice-Safe Jailed File Loader delegating to linux_fs.read_file_jailed)
// ============================================================================

region text_fs

align 4
io_read_file_jailed:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(path_z: u8[264], out_len_p: u64, out_msz_p: u64), align 16
            let rfd @ abi.s0, p_ptr @ abi.s1, p_len @ abi.s2, max_b @ abi.s3, res_p @ abi.s4
            rfd = a0
            p_ptr = a1
            p_len = a2
            max_b = a3
            mem64[stack + frame.out_len_p] = a4
            mem64[stack + frame.out_msz_p] = a5
            res_p = 0

            if p_ptr ~= 0 then
            if p_len >u 0 then
            if p_len <u 255 then
                // Reject embedded NUL bytes in rel_path slice
                t0 = 0
                a0 = 1
                while t0 <u p_len do
                    t1 = mem8[p_ptr + t0]
                    if t1 == 0 then
                        a0 = 0
                        break
                    end
                    t0 += 1
                end

                if a0 ~= 0 then
                    addr_stack @a0, frame.path_z
                    a1 = p_ptr
                    a2 = p_len
                    invoke mem.copy
                    addr_stack @a0, frame.path_z
                    t1 = 0
                    mem8[a0 + p_len] = t1

                    a0 = rfd
                    addr_stack @a1, frame.path_z
                    a2 = max_b
                    invoke linux_fs.read_file_jailed
                    if r0 >=s 0 then
                        if r1 >u 0 then
                            res_p = r0
                            t0 = mem64[stack + frame.out_len_p]
                            if t0 ~= 0 then
                                mem64[t0] = r1
                            end
                            t0 = mem64[stack + frame.out_msz_p]
                            if t0 ~= 0 then
                                a0 = r1
                                a0 += 4095
                                movi @t1, 0xFFFFFFFFFFFFF000
                                a0 &= t1
                                mem64[t0] = a0
                            end
                        else
                            a0 := r0
                            movi @a1, 4096
                            invoke linux.munmap
                        end
                    end
                end
            end
            end
            end

            r0 = res_p
        end
        ret
    end

end

// ============================================================================
// Region: text_glb (glTF 2.0 GLB Chunk Parser & Accessor Resolver)
// ============================================================================

region text_glb

align 4
glb_parse_chunks:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.s0, abi.s1, abi.s2, align 16
            let buf @ abi.s0, outp @ abi.s1, ok @ abi.s2
            buf = a0
            outp = a2
            ok = 0

            if buf ~= 0 then
            if outp ~= 0 then
            if a1 >=u 20 then
                t0 = mem32[buf + 0]
                movi @t1, GLB_MAGIC
                if t0 == t1 then
                    t0 = mem32[buf + 4]
                    if t0 == 2 then
                        // total_len from GLB header: must be >= 20 and <= blen
                        a2 = mem32[buf + 8]
                        if a2 >=u 20 then
                        if a2 <=u a1 then
                            // JSON chunk at offset 12
                            t0 = mem32[buf + 12]        // json_len (u32 -> 20 + json_len cannot overflow u64)
                            t1 = mem32[buf + 16]        // json_type
                            movi @a3, GLB_CHUNK_JSON
                            if t1 == a3 then
                                a3 = 20
                                a3 += t0                // json_end
                                if a3 <=u a2 then
                                    t1 = buf
                                    t1 += 20
                                    mem64[outp + GlbChunks.json_ptr] = t1
                                    mem64[outp + GlbChunks.json_len] = t0
                                    t1 = 0
                                    mem64[outp + GlbChunks.bin_ptr] = t1
                                    mem64[outp + GlbChunks.bin_len] = t1
                                    ok = 1

                                    // Optional BIN chunk at json_end
                                    t1 = a3
                                    t1 += 8
                                    if t1 <=u a2 then
                                        t0 = buf
                                        t0 += a3        // bin_hdr
                                        a1 = mem32[t0 + 4]
                                        movi @a3, GLB_CHUNK_BIN
                                        if a1 == a3 then
                                            a1 = mem32[t0 + 0]  // bin_len (u32 -> t1 + bin_len cannot overflow u64)
                                            t1 += a1
                                            if t1 <=u a2 then
                                                t0 += 8
                                                mem64[outp + GlbChunks.bin_ptr] = t0
                                                mem64[outp + GlbChunks.bin_len] = a1
                                            else
                                                ok = 0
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

            r0 = ok
        end
        ret
    end

align 4
glb_resolve_accessor:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(outp: u64, def_s: u64, cnt: u64, off: u64, strd: u64, cmp_t: u64, ok: u64), align 16
            let docp @ abi.s0, accs_t @ abi.s1, bvs_t @ abi.s2, acc_t @ abi.s3, bv_t @ abi.s4
            docp = a0
            accs_t = a1
            bvs_t = a2
            acc_t = a3
            mem64[stack + frame.def_s] = a4
            mem64[stack + frame.outp] = a5

            t0 = 0
            mem64[stack + frame.cnt] = t0
            mem64[stack + frame.off] = t0
            mem64[stack + frame.cmp_t] = t0
            mem64[stack + frame.ok] = t0
            mem64[stack + frame.strd] = a4

            // If accs_t >= 0, resolve acc_t = accessors[acc_idx]; otherwise acc_t is already a token index
            if accs_t >=s 0 then
                a0 = docp
                a1 = accs_t
                a2 = acc_t
                invoke js.array_get
                acc_t = r0
            end

            if acc_t >=s 0 then
                // count
                a0 = docp
                a1 = acc_t
                addr @a2, s_k_count
                invoke js.object_get
                if r0 >=s 0 then
                    a1 = r0
                    a0 = docp
                    invoke js.as_u32
                    if r0 ~= 0 then
                        mem64[stack + frame.cnt] = r1
                    end
                end

                // componentType
                a0 = docp
                a1 = acc_t
                addr @a2, s_k_componentType
                invoke js.object_get
                if r0 >=s 0 then
                    a1 = r0
                    a0 = docp
                    invoke js.as_u32
                    if r0 ~= 0 then
                        mem64[stack + frame.cmp_t] = r1
                    end
                end

                // bufferView
                a0 = docp
                a1 = acc_t
                addr @a2, s_k_bufferView
                invoke js.object_get
                if r0 >=s 0 then
                    a1 = r0
                    a0 = docp
                    invoke js.as_u32
                    if r0 ~= 0 then
                        a2 := r1
                        a0 = docp
                        a1 = bvs_t
                        invoke js.array_get
                        bv_t = r0

                        if bv_t >=s 0 then
                            // bv.byteOffset
                            a0 = docp
                            a1 = bv_t
                            addr @a2, s_k_byteOffset
                            invoke js.object_get
                            if r0 >=s 0 then
                                a1 = r0
                                a0 = docp
                                invoke js.as_u32
                                if r0 ~= 0 then
                                    mem64[stack + frame.off] = r1
                                end
                            end

                            // bv.byteStride (optional; must be >= def_stride)
                            a0 = docp
                            a1 = bv_t
                            addr @a2, s_k_byteStride
                            invoke js.object_get
                            if r0 >=s 0 then
                                a1 = r0
                                a0 = docp
                                invoke js.as_u32
                                if r0 ~= 0 then
                                    t0 = mem64[stack + frame.def_s]
                                    if r1 >=u t0 then
                                        mem64[stack + frame.strd] = r1
                                    end
                                end
                            end

                            t0 = 1
                            mem64[stack + frame.ok] = t0
                        end
                    end
                end

                // acc.byteOffset (optional; added to bv.byteOffset)
                a0 = docp
                a1 = acc_t
                addr @a2, s_k_byteOffset
                invoke js.object_get
                if r0 >=s 0 then
                    a1 = r0
                    a0 = docp
                    invoke js.as_u32
                    if r0 ~= 0 then
                        t0 = mem64[stack + frame.off]
                        t0 += r1
                        mem64[stack + frame.off] = t0
                    end
                end
            end

            a0 = mem64[stack + frame.outp]
            if a0 ~= 0 then
                t0 = mem64[stack + frame.off]
                mem64[a0 + GlbAccInfo.byte_off] = t0
                t0 = mem64[stack + frame.strd]
                mem64[a0 + GlbAccInfo.stride] = t0
                t0 = mem64[stack + frame.cnt]
                mem64[a0 + GlbAccInfo.count] = t0
                t0 = mem64[stack + frame.cmp_t]
                mem64[a0 + GlbAccInfo.comp_type] = t0
            end
            r0 = mem64[stack + frame.ok]
        end
        ret
    end

end
