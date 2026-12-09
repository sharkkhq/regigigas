// src/l7_runtime/mcp.asm — Layer 7: Real JSON-RPC 2.0 MCP Server, Workspace-Jailed Artifact Publisher & CLI Eval
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,store,edit_mesh}.asm, src/l4_render/studio.asm,
//               src/l5_lang/eval.asm, src/l6_io/export.asm, std/{mem,str,io,fmt,parse,json}.asm,
//               std/ds/bytebuf.asm, std/enc/codec.asm, std/os/{linux,linux_fs}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/store.asm" as store
import "l2_core/edit_mesh.asm" as em
import "l4_render/studio.asm" as studio
import "l4_render/path_trace/integrator.asm" as pt
import "l3_domain/rig/armature.asm" as rig
import "l3_domain/sequencer/sequencer.asm" as seq
import "l5_lang/eval.asm" as ev
import "l5_lang/topics.asm" as topics
import "l6_io/export.asm" as exp
import "l6_io/codec_vox.asm" as vox
import "l6_io/codec_extra.asm" as extio
import "l6_io/codec/blend.asm" as blnd
import "l6_io/codec/usd_scene.asm" as usdc
import "l6_io/codec/image_io.asm" as imgio
import "l7_runtime/wal_intent.asm" as wiw
import "l7_runtime/preview/events.asm" as pev
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as strings
import "std/io.asm" as io
import "std/fmt.asm" as fmt
import "std/parse.asm" as prs
import "std/json.asm" as js
import "std/ds/bytebuf.asm" as bb
import "std/enc/codec.asm" as codec
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs

// ---- Workspace Buffer Layout inside 3 MiB mmap (3,145,728 bytes) ----
MCP_WORK_TOTAL      = 3145728
MCP_RESP_CAP        = 1572864
struct McpScratch, layout=c
    toks: u8[8192]                      // +0       256 * 24 = 6,144 B (8 KiB reserved)
    src:  u8[65536]                     // +8192    64 KiB unescaped script / spec
    text: u8[65536]                     // +73728   64 KiB eval / inspect text output
    exp:  u8[524288]                    // +139264  512 KiB OBJ / STL / GLB binary output
    b64:  u8[786432]                    // +663552  768 KiB base64 PNG buffer (512 KiB cap -> ~700 KiB b64)
    resp: u8[1572864]                   // +1449984 1.5 MiB JSON-RPC response buffer (MCP_RESP_CAP)
end
assert McpScratch.toks == 0
assert McpScratch.src == 8192
assert McpScratch.text == 73728
assert McpScratch.exp == 139264
assert McpScratch.b64 == 663552
assert McpScratch.resp == 1449984
assert McpScratch.SIZE <= MCP_WORK_TOTAL
MCP_INLINE_PNG_MAX  = 524288            // 512 KiB per-image inline cap (spec §03)
MCP_MAX_TOKS        = 256
MCP_SPZ_MAX         = 32768             // max Gaussian splats per SPZ export (<= 460 KiB in exp_bb)
MCP_F64_ONE         = 0x3FF0000000000000
MCP_F64_TWO         = 0x4000000000000000
MCP_F64_255         = 0x406FE00000000000
MCP_F64_NEG4        = 0xC010000000000000
MCP_F64_FT24        = 0x3FA5555555555555

// ---- MCP Server State (1408 bytes) ----
struct McpServer, layout=c
    st:        u8[384]                  // +0   store.Store
    sess:      u8[144]                  // +384 ev.EvalSession
    open_tx:   u8[64]                   // +528 store.StoreTx
    fb:        u8[96]                   // +592 studio.StudioFb (512x512)
    work_base: u64                      // +688 3 MiB scratch mmap
    root_fd:   i32                      // +696 workspace dirfd for openat2 jail
    tx_open:   u32                      // +700 1 if open_tx active
    iw:        u8[80]                   // +704 wiw.IntentWal (.regigigas/intent.wal)
    _reserved: u8[48]                   // +784..831
    bus:       u8[576]                  // +832 pev.PreviewBus (lock-free SPSC + eventfd2)
end
assert McpServer.SIZE == 1408
assert McpServer.sess == 384
assert McpServer.open_tx == 528
assert McpServer.fb == 592
assert McpServer.iw == 704
assert McpServer.bus == 832

// ---- Contracts ----

contract mcp_init
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 1280
    stack_net 0
end

contract mcp_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract mcp_write_jailed
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract mcp_export_artifact
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 12288
    stack_net 0
end

contract _mcp_export_m9
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

contract _mcp_export_spz
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract _mcp_export_bvh
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1792
    stack_net 0
end

contract mcp_handle_line
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 13312
    stack_net 0
end

contract mcp_run_stdio
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 14336
    stack_net 0
end

contract mcp_cli_eval
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 13312
    stack_net 0
end

// Internal helpers
contract _jw_write_id
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract _parse_rev_str
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0, abi.ret1
    clobbers  abi.arg3, abi.arg4, abi.arg5, abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract _mcp_check_lint_emit
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

region rodata
s_dot:            byte ".", 0
s_k_id:           byte "id", 0
s_k_method:       byte "method", 0
s_k_params:       byte "params", 0
s_k_name:         byte "name", 0
s_k_arguments:    byte "arguments", 0
s_k_src:          byte "src", 0
s_k_tx:           byte "tx", 0
s_k_base:         byte "base", 0
s_k_out:          byte "out", 0
s_k_inline:       byte "inline", 0
s_k_topic:        byte "topic", 0
s_k_page:         byte "page", 0
s_k_query:        byte "query", 0
s_k_since:        byte "since", 0
s_k_rev:          byte "rev", 0
s_k_action:       byte "action", 0
s_k_spec:         byte "spec", 0

s_m_init:         byte "initialize", 0
s_m_ping:         byte "ping", 0
s_m_tools_list:   byte "tools/list", 0
s_m_tools_call:   byte "tools/call", 0

s_t_eval:         byte "eval", 0
s_t_inspect:      byte "inspect", 0
s_t_tx:           byte "tx", 0
s_t_export:       byte "export", 0

s_act_begin:      byte "begin", 0
s_act_commit:     byte "commit", 0
s_act_abort:      byte "abort", 0
s_act_restore:    byte "restore", 0
s_act_cancel:     byte "cancel", 0

s_ext_png:        byte ".png"
s_ext_obj:        byte ".obj"
s_ext_stl:        byte ".stl"
s_ext_glb:        byte ".glb"
s_ext_vox:        byte ".vox"
s_ext_ply:        byte ".ply"
s_ext_3mf:        byte ".3mf"
s_ext_svg:        byte ".svg"
s_ext_otio:       byte ".otio"
s_ext_blend:      byte ".blend"
s_ext_usda:       byte ".usda"
s_ext_exr:        byte ".exr"
s_ext_qoi:        byte ".qoi"
s_ext_hdr:        byte ".hdr"
s_ext_spz:        byte ".spz"
s_ext_bvh:        byte ".bvh"
s_iso_sub:        byte "iso"
s_pt_sub:         byte "pathtrace"
s_pt_sub2:        byte "path_trace"
s_fgi_sub:        byte "fast_gi"
s_comp_sub:       byte "comp"
s_clip_render:    byte "Render3D", 0
s_clip_grade:     byte "CompGrade", 0
s_topic_root:     byte "root", 0
s_q_lint:         byte "lint"

s_rpc_pre:        byte "{\"jsonrpc\":\"2.0\",\"id\":"
s_rpc_pre_end:

s_res_init_tail:
    byte ",\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"regigigas\",\"version\":\"0.1.0-m1\"}}}\n"
s_res_init_tail_end:

s_res_ping_tail:
    byte ",\"result\":{}}\n"
s_res_ping_tail_end:

// Frozen CI-gated cold tools/list payload tail (with id:0 prefix = exact 1,952 bytes / 501 o200k_base tokens!)
s_res_tools_tail:
    byte ",\"result\":{\"tools\":[{\"name\":\"eval\",\"description\":\"Regigigas script: units mm; let w=20mm; _tmp=box(w,10mm,5mm); Pad=_tmp|move((0mm,0mm,2mm)); ?observe(); Named args use key:value. let persists; _ names are local. Primitives: box,cyl,cone,sphere,plane; place: move,rot,scale,on,align; finish: mat,mesh_intent. Queries: ?observe(),?lint(),?clearance(a,b). Inspect topic root for syntax and capabilities. out[] accepts save() recipes or workspace-relative keys; PNG previews are inline unless inline:false.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"src\":{\"type\":\"string\"},\"tx\":{\"type\":\"string\"},\"base\":{\"type\":\"string\"},\"out\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"inline\":{\"type\":\"boolean\"}},\"required\":[\"src\"],\"additionalProperties\":false}},{\"name\":\"inspect\",\"description\":\"Read a topic, ID, job, delta since rev, or pure query. Use topic root for index.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"topic\":{\"type\":\"string\"},\"id\":{\"type\":\"string\"},\"job\":{\"type\":\"string\"},\"since\":{\"type\":\"string\"},\"query\":{\"type\":\"string\"},\"page\":{\"type\":\"string\"},\"rev\":{\"type\":\"string\"},\"tx\":{\"type\":\"string\"}},\"oneOf\":[{\"required\":[\"topic\"]},{\"required\":[\"id\"]},{\"required\":[\"job\"]},{\"required\":[\"since\"]},{\"required\":[\"query\"]}],\"additionalProperties\":false}},{\"name\":\"tx\",\"description\":\"Begin, commit, abort, restore revision, or cancel job.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"begin\",\"commit\",\"abort\",\"restore\",\"cancel\"]},\"tx\":{\"type\":\"string\"},\"rev\":{\"type\":\"string\"},\"job\":{\"type\":\"string\"},\"out\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"inline\":{\"type\":\"boolean\"}},\"required\":[\"action\"],\"additionalProperties\":false}},{\"name\":\"export\",\"description\":\"Save an artifact from head or a pinned revision.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"spec\":{\"type\":\"string\"},\"rev\":{\"type\":\"string\"},\"inline\":{\"type\":\"boolean\"}},\"required\":[\"spec\"],\"additionalProperties\":false}}]}}\n"
s_res_tools_tail_end:

s_res_tool_open:   byte ",\"result\":{\"content\":[{\"type\":\"text\",\"text\":"
s_res_tool_open_end:
s_res_tool_err:    byte ",\"result\":{\"isError\":true,\"content\":[{\"type\":\"text\",\"text\":"
s_res_tool_err_end:
s_res_img_mid:     byte "},{\"type\":\"image\",\"mimeType\":\"image/png\",\"data\":\""
s_res_img_mid_end:
s_res_img_end:     byte "\"}]}}\n"
s_res_img_end_end:
s_res_tool_close:  byte "}]}}\n"
s_res_tool_close_end:

s_rpc_err_parse:   byte "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"parse error\"}}\n"
s_rpc_err_parse_end:
s_rpc_err_method:  byte ",\"error\":{\"code\":-32601,\"message\":\"method not found\"}}\n"
s_rpc_err_method_end:

s_err_conflict:    byte "{\"error\":\"conflict\",\"message\":\"stale base revision; re-read head or omit base\"}"
s_err_conflict_end:
s_err_io:          byte "{\"error\":\"io_error\",\"message\":\"path rejected by workspace openat2 jail or unsupported format\"}"
s_err_io_end:
s_err_cancel:      byte "{\"error\":\"unavailable\",\"message\":\"background jobs/cancel unavailable in M1\"}"
s_err_cancel_end:
s_err_no_tx:       byte "{\"error\":\"invalid_tx\",\"message\":\"no open transaction\"}"
s_err_no_tx_end:
s_err_tx_open:     byte "{\"error\":\"tx_already_open\",\"message\":\"transaction already open; commit or abort first\"}"
s_err_tx_open_end:
s_err_bad_rev:     byte "{\"error\":\"invalid_rev\",\"message\":\"revision not found\"}"
s_err_bad_rev_end:
s_err_bad_rec:     byte "{\"error\":\"not_found\",\"message\":\"record not found\"}"
s_err_bad_rec_end:
s_err_bad_topic:   byte "{\"error\":\"not_found\",\"message\":\"unknown topic or page; inspect topic:'root' for the 18 domain topics\"}"
s_err_bad_topic_end:

s_tx_opened:       byte "{\"tx\":\"tx1\",\"base\":\"r"
s_tx_opened_end:
s_tx_committed:    byte "{\"rev\":\"r"
s_tx_committed_end:
s_tx_recs:         byte "\",\"records\":"
s_tx_recs_end:
s_tx_aborted:      byte "{\"aborted\":true}"
s_tx_aborted_end:
s_tx_restored:     byte "{\"restored_to\":\"r"
s_tx_restored_end:
s_tx_head:         byte "\",\"rev\":\"r"
s_tx_head_end:
s_exp_saved:       byte "exported: "
s_exp_saved_end:
s_since_pre:       byte "delta since r"
s_since_pre_end:
s_since_mid:       byte " -> head r"
s_since_mid_end:
s_since_recs:      byte " records="
s_since_recs_end:
s_rec_found:       byte "record: "
s_rec_found_end:
s_rec_v:           byte " V="
s_rec_f:           byte " F="
s_rec_wt:          byte " WT="
s_quote_close:     byte "\"}"
s_brace_close:     byte "}"
s_ev_eval:         byte "eval"
s_ev_eval_tx:      byte "eval_tx"
s_ev_tx_begin:     byte "tx_begin"
s_ev_commit:       byte "tx_commit"
s_ev_tx_abort:     byte "tx_abort"
s_ev_restore:      byte "tx_restore"
s_ev_inspect:      byte "inspect"
s_ev_export:       byte "export"
s_ev_lint:         byte "lint"
s_lint_fail_needle: byte "lint: FAIL"
s_lint_over_needle: byte ": overlapping gap="
end

region text

// ---- Helper: Parse "r12" or "12" -> (rev_id, ok=1|0) ----
align 4
_parse_rev_str:
    do
        let ptr_in @ abi.arg0, len_in @ abi.arg1
        let ptr @ abi.arg3, len @ abi.arg4, i @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        ptr = ptr_in
        len = len_in
        i = 0
        if len >u 0 then
            t0 = mem8[ptr]
            if t0 == 'r' then
                i = 1
            elseif t0 == 'R' then
                i = 1
            end
        end
        if i >=u len then
            r0 = 0
            r1 = 0
        else
            t0 = 0
            r1 = 1
            while i <u len do
                t1 = mem8[ptr + i]
                if t1 <u '0' then
                    r1 = 0
                    break
                elseif t1 >u '9' then
                    r1 = 0
                    break
                end
                t1 -= '0'
                r0 = t0
                t0 <<= 3
                r0 <<= 1
                t0 += r0
                t0 += t1
                i += 1
            end
            r0 = t0
        end
        ret
    end

// ---- Helper: Write exact raw JSON-RPC id token to JsonWriter ----
// _jw_write_id(arg0=*JsonWriter, arg1=*JsonDoc, arg2=id_tok_idx)
align 4
_jw_write_id:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let jw @ abi.s0, doc @ abi.s1, tok @ abi.s2
            jw = a0
            doc = a1

            // tok_ptr = doc.tokens + id_tok_idx * 24 (16 + 8)
            t0 = a2
            t0 <<= 4
            t1 = a2
            t1 <<= 3
            t0 += t1
            t1 = mem64[doc + js.JsonDoc.tokens]
            tok = t0
            tok += t1

            t0 = mem8[tok + js.JsonToken.kind]
            t1 = mem32[tok + js.JsonToken.start]
            a2 = mem32[tok + js.JsonToken.end_off]
            a1 = mem64[doc + js.JsonDoc.src]
            if t0 == js.JSON_STRING then
                // Include surrounding quotes: [start-1 .. end_off+1)
                a1 += t1
                a1 -= 1
                a2 -= t1
                a2 += 2
            else
                a1 += t1
                a2 -= t1
            end
            a0 = jw
            invoke js.writer_raw
        end
        ret
    end

// ---- Helper: Scan observation text for ?lint() findings & emit EV_LINT_WARNING ----
// _mcp_check_lint_emit(arg0=*McpServer, arg1=*ByteBuf tbb, arg2=rev_id)
align 4
_mcp_check_lint_emit:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let srv @ abi.s0, tptr @ abi.s1, tlen @ abi.s2, rid @ abi.s3
            srv = a0
            rid = a2
            tptr = a1

            a0 = tptr
            invoke bb.len
            tlen = r0
            if tlen >u 0 then
                a0 = tptr
                invoke bb.data
                tptr = r0

                a0 = tptr
                a1 = tlen
                addr @a2, s_lint_fail_needle
                a3 = 10
                invoke strings.find_substr
                if r1 == 0 then
                    a0 = tptr
                    a1 = tlen
                    addr @a2, s_lint_over_needle
                    a3 = 18
                    invoke strings.find_substr
                end
                if r1 ~= 0 then
                    a0 = srv
                    a0 += McpServer.bus
                    a1 = abi0.EventKind.LINT_WARNING
                    a2 = rid
                    addr @a3, s_ev_lint
                    a4 = 4
                    invoke pev.preview_bus_emit
                end
            end
        end
        ret
    end

// ---- Lifecycle ----

// mcp_init(arg0=*McpServer, arg1=page_size) -> ret0=REGI_OK / error
align 4
mcp_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0

        frame save abi.lr, abi.s0, abi.s1, align 16
            let srv @ abi.s0, pgsz @ abi.s1
            srv = a0
            pgsz = a1
            if pgsz == 0 then
                pgsz = 4096
            end

            a0 = srv
            a1 = McpServer.SIZE
            invoke mem.zero
            a0 = -1
            mem32[srv + McpServer.root_fd] = a0:32

            // 1. Init Store
            a0 = srv
            a1 = pgsz
            invoke store.store_init
            if r0 ~= 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                // 2. Init EvalSession
                a0 = srv
                a0 += McpServer.sess
                a1 = srv
                a2 = pgsz
                invoke ev.eval_session_init
                if r0 ~= 0 then
                    a0 = srv
                    invoke store.store_destroy
                    r0 = abi0.REGI_ERR_OOM
                else
                    // 3. Init 512x512 StudioFb
                    a0 = srv
                    a0 += McpServer.fb
                    a1 = 512
                    a2 = 512
                    invoke studio.studio_fb_init
                    if r0 ~= 0 then
                        a0 = srv
                        a0 += McpServer.sess
                        invoke ev.eval_session_destroy
                        a0 = srv
                        invoke store.store_destroy
                        r0 = abi0.REGI_ERR_OOM
                    else
                        // 4. Allocate 3 MiB scratch mmap
                        movi @a0, MCP_WORK_TOTAL
                        a1 = sys.PROT_READ | sys.PROT_WRITE
                        invoke linux.mmap_anon
                        if r0 <s 0 then
                            a0 = srv
                            a0 += McpServer.fb
                            invoke studio.studio_fb_destroy
                            a0 = srv
                            a0 += McpServer.sess
                            invoke ev.eval_session_destroy
                            a0 = srv
                            invoke store.store_destroy
                            r0 = abi0.REGI_ERR_OOM
                        else
                            mem64[srv + McpServer.work_base] = r0

                            // 5. Open current working directory as workspace jail root_fd
                            a0 = sys.AT_FDCWD
                            addr @a1, s_dot
                            movi @a2, sys.O_RDONLY | sys.O_DIRECTORY | sys.O_CLOEXEC
                            a3 = 0
                            invoke linux.openat
                            if r0 <s 0 then
                                a0 = mem64[srv + McpServer.work_base]
                                movi @a1, MCP_WORK_TOTAL
                                invoke linux.munmap
                                a0 = 0
                                mem64[srv + McpServer.work_base] = a0
                                a0 = srv
                                a0 += McpServer.fb
                                invoke studio.studio_fb_destroy
                                a0 = srv
                                a0 += McpServer.sess
                                invoke ev.eval_session_destroy
                                a0 = srv
                                invoke store.store_destroy
                                r0 = abi0.REGI_ERR_IO
                            else
                                mem32[srv + McpServer.root_fd] = r0:32
                                // 6. Open & recover crash-safe .regigigas/intent.wal (non-fatal if read-only workspace)
                                a1 = r0
                                a0 = srv
                                a0 += McpServer.iw
                                invoke wiw.wal_intent_open
                                // 7. Init lock-free out-of-band PreviewBus (channels disabled until --preview/--preview-http)
                                a0 = srv
                                a0 += McpServer.bus
                                invoke pev.preview_bus_init
                                r0 = abi0.REGI_OK
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// mcp_destroy(arg0=*McpServer)
align 4
mcp_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        frame save abi.lr, abi.s0, align 16
            let srv @ abi.s0
            srv = a0

            a0 = srv
            a0 += McpServer.bus
            invoke pev.preview_bus_signal_stop
            a0 = srv
            a0 += McpServer.bus
            invoke pev.preview_bus_destroy
            a0 = srv
            a0 += McpServer.iw
            invoke wiw.wal_intent_close
            a0 = mem32[srv + McpServer.root_fd]
            if a0 >s 2 then
                invoke linux.close
            end
            a0 = mem64[srv + McpServer.work_base]
            if a0 ~= 0 then
                movi @a1, MCP_WORK_TOTAL
                invoke linux.munmap
            end
            a0 = srv
            a0 += McpServer.fb
            invoke studio.studio_fb_destroy
            a0 = srv
            a0 += McpServer.sess
            invoke ev.eval_session_destroy
            a0 = srv
            invoke store.store_destroy
        end
        ret
    end

// ---- Kernel-Enforced openat2(RESOLVE_BENEATH | RESOLVE_NO_MAGICLINKS) Workspace Jail ----

// mcp_write_jailed(arg0=root_fd, arg1=rel_path_ptr, arg2=rel_path_len, arg3=data_ptr, arg4=data_len) -> ret0=REGI_OK / REGI_ERR_IO
align 4
mcp_write_jailed:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(pbuf: u8[256], how: u8[24], fd_l: i64), align 16
            let rfd @ abi.s0, dptr @ abi.s1, dlen @ abi.s2, plen @ abi.s3
            rfd = a0
            plen = a2
            dptr = a3
            dlen = a4

            // Reject empty, >= 255, embedded NUL bytes, or leading '/'
            if plen == 0 then
                r0 = abi0.REGI_ERR_IO
            elseif plen >=u 255 then
                r0 = abi0.REGI_ERR_IO
            else
                t0 = 0
                t1 = 0
                while t0 <u plen do
                    a0 = mem8[a1 + t0]
                    if a0 == 0 then
                        t1 = 1
                        break
                    end
                    t0 += 1
                end
                if t1 ~= 0 then
                    r0 = abi0.REGI_ERR_IO
                else
                    t0 = mem8[a1]
                    if t0 == '/' then
                        r0 = abi0.REGI_ERR_IO
                    else
                        // Copy NUL-terminated path into stack pbuf
                        addr_stack @a0, frame.pbuf
                        a2 = plen
                        invoke mem.copy
                        addr_stack @t0, frame.pbuf
                        t1 = 0
                        mem8[t0 + plen] = t1

                        // Open strictly beneath root_fd via Linux openat2(RESOLVE_BENEATH | RESOLVE_NO_MAGICLINKS | RESOLVE_NO_SYMLINKS)
                        addr_stack @t0, frame.how
                        movi @t1, sys.O_WRONLY | sys.O_CREAT | sys.O_TRUNC | sys.O_CLOEXEC
                        mem64[t0 + sys.OpenHow.flags] = t1
                        t1 = 420                        // 0644
                        mem64[t0 + sys.OpenHow.mode] = t1
                        t1 = sys.RESOLVE_BENEATH | sys.RESOLVE_NO_MAGICLINKS | sys.RESOLVE_NO_SYMLINKS
                        mem64[t0 + sys.OpenHow.resolve] = t1

                        a0 = rfd
                        addr_stack @a1, frame.pbuf
                        addr_stack @a2, frame.how
                        a3 = sys.OpenHow.SIZE
                        invoke linux_fs.openat2
                        if r0 <s 0 then
                            r0 = abi0.REGI_ERR_IO
                        else
                            mem64[stack + frame.fd_l] = r0
                            a0 := r0
                            a1 = dptr
                            a2 = dlen
                            invoke linux.write_all
                            a0 = mem64[stack + frame.fd_l]
                            invoke linux_fs.fsync
                            a0 = mem64[stack + frame.fd_l]
                            invoke linux.close
                            r0 = abi0.REGI_OK
                        end
                    end
                end
            end
        end
        ret
    end

// ---- Shared Artifact Exporter (.png / .obj / .stl / .glb) ----

// mcp_export_artifact(arg0=*McpServer, arg1=*Revision, arg2=spec_ptr, arg3=spec_len, arg4=inline_flag, arg5=*u64 b64_len_out)
//   -> ret0=REGI_OK / error
align 4
mcp_export_artifact:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(meshes: u64[64], exp_bb: u8[32], stl: u8[48], strips: u8[192], mcnt: u64, inl: u64, b64_out: u64, png_len: u64), align 16
            let srv @ abi.s0, rev @ abi.s1, sp_ptr @ abi.s2, sp_len @ abi.s3, ext_ptr @ abi.s4
            srv = a0
            rev = a1
            sp_ptr = a2
            sp_len = a3
            mem64[stack + frame.inl] = a4
            mem64[stack + frame.b64_out] = a5

            // Collect meshes from pinned revision
            a0 = rev
            addr_stack @a1, frame.meshes
            a2 = 64
            invoke ev.eval_collect_meshes
            mem64[stack + frame.mcnt] = r0

            if sp_len <u 4 then
                r0 = abi0.REGI_ERR_IO
            else
                // Log WAL_PHASE_PREPARED before publishing artifact
                a0 = srv
                a0 += McpServer.iw
                a1 = wiw.WalPhase.PREPARED
                a2 = mem64[rev + abi0.Revision.revision_id]
                a3 = sp_ptr
                a4 = sp_len
                invoke wiw.wal_intent_log

                ext_ptr = sp_ptr
                ext_ptr += sp_len
                ext_ptr -= 4

                // 1. Check .png
                a0 = ext_ptr
                addr @a1, s_ext_png
                a2 = 4
                invoke mem.eq
                if r0 ~= 0 then
                    // Check if "pathtrace" / "path_trace" / "fast_gi" appears in spec -> Path Trace / Fast GI!
                    a0 = sp_ptr
                    a1 = sp_len
                    addr @a2, s_pt_sub
                    a3 = 9
                    invoke strings.find_substr
                    if r1 ~= 0 then
                        addr_stack @a0, frame.meshes
                        a1 = mem64[stack + frame.mcnt]
                        a2 = 0                  // full path trace (8 spp, 3 bounces, 5-pass A-Trous, AgX)
                        a3 = mem64[srv + McpServer.fb + studio.StudioFb.png_out]
                        movi @a4, 524288
                        invoke pt.pt_render_meshes_png
                    else
                        a0 = sp_ptr
                        a1 = sp_len
                        addr @a2, s_fgi_sub
                        a3 = 7
                        invoke strings.find_substr
                        if r1 ~= 0 then
                            addr_stack @a0, frame.meshes
                            a1 = mem64[stack + frame.mcnt]
                            a2 = 1              // Fast GI preset (4 spp, 2 bounces, 5-pass A-Trous, AgX)
                            a3 = mem64[srv + McpServer.fb + studio.StudioFb.png_out]
                            movi @a4, 524288
                            invoke pt.pt_render_meshes_png
                        else
                            a0 = sp_ptr
                            a1 = sp_len
                            addr @a2, s_comp_sub
                            a3 = 4
                            invoke strings.find_substr
                            if r1 ~= 0 then
                                addr_stack @a0, frame.meshes
                                a1 = mem64[stack + frame.mcnt]
                                a2 = 2          // M8 End-to-End Job Recipe: Path Trace -> Compositor -> Sequencer!
                                a3 = mem64[srv + McpServer.fb + studio.StudioFb.png_out]
                                movi @a4, 524288
                                invoke pt.pt_render_meshes_png
                            else
                                // Check if "iso" appears in spec -> single iso view, else 4-view quad!
                                a0 = sp_ptr
                                a1 = sp_len
                                addr @a2, s_iso_sub
                                a3 = 3
                                invoke strings.find_substr
                                if r1 ~= 0 then
                                    a0 = srv
                                    a0 += McpServer.fb
                                    addr_stack @a1, frame.meshes
                                    a2 = mem64[stack + frame.mcnt]
                                    a3 = studio.STUDIO_VIEW_ISO
                                    invoke studio.studio_render_single_png
                                else
                                    a0 = srv
                                    a0 += McpServer.fb
                                    addr_stack @a1, frame.meshes
                                    a2 = mem64[stack + frame.mcnt]
                                    invoke studio.studio_render_quad_png
                                end
                            end
                        end
                    end
                    if r1 ~= 0 then
                        r0 = abi0.REGI_ERR_IO
                    else
                        mem64[stack + frame.png_len] = r0
                        a4 = r0
                        a0 = mem32[srv + McpServer.root_fd]
                        a1 = sp_ptr
                        a2 = sp_len
                        a3 = mem64[srv + McpServer.fb + studio.StudioFb.png_out]
                        invoke mcp_write_jailed
                        if r0 == 0 then
                            // Base64-encode PNG for inline MCP image if inline != 0 and png_len <= 512 KiB
                            t0 = mem64[stack + frame.inl]
                            if t0 ~= 0 then
                                t0 = mem64[stack + frame.png_len]
                                movi @t1, MCP_INLINE_PNG_MAX
                                if t0 <=u t1 then
                                    a0 = mem64[srv + McpServer.fb + studio.StudioFb.png_out]
                                    a1 = t0
                                    a2 = mem64[srv + McpServer.work_base]
                                    movi @t1, McpScratch.b64
                                    a2 += t1
                                    movi @a3, 760000
                                    invoke codec.base64_encode
                                    if r1 ~= 0 then
                                        t0 = mem64[stack + frame.b64_out]
                                        if t0 ~= 0 then
                                            mem64[t0] = r0
                                        end
                                    end
                                end
                            end
                            r0 = abi0.REGI_OK
                        end
                    end
                else
                    // Init export ByteBuf inside work_base + McpScratch.exp (512 KiB)
                    addr_stack @a0, frame.exp_bb
                    a1 = mem64[srv + McpServer.work_base]
                    movi @t0, McpScratch.exp
                    a1 += t0
                    movi @a2, 524288
                    invoke bb.init

                    // 2. Check .obj
                    a0 = ext_ptr
                    addr @a1, s_ext_obj
                    a2 = 4
                    invoke mem.eq
                    if r0 ~= 0 then
                        addr_stack @a0, frame.meshes
                        a1 = mem64[stack + frame.mcnt]
                        addr_stack @a2, frame.exp_bb
                        invoke exp.export_obj
                    else
                        // 3. Check .stl
                        a0 = ext_ptr
                        addr @a1, s_ext_stl
                        a2 = 4
                        invoke mem.eq
                        if r0 ~= 0 then
                            addr_stack @a0, frame.meshes
                            a1 = mem64[stack + frame.mcnt]
                            addr_stack @a2, frame.exp_bb
                            invoke exp.export_stl
                        else
                            // 4. Check .glb
                            a0 = ext_ptr
                            addr @a1, s_ext_glb
                            a2 = 4
                            invoke mem.eq
                            if r0 ~= 0 then
                                addr_stack @a0, frame.meshes
                                a1 = mem64[stack + frame.mcnt]
                                addr_stack @a2, frame.exp_bb
                                invoke exp.export_glb
                            else
                                // 5. Check .vox (MagicaVoxel 150)
                                a0 = ext_ptr
                                addr @a1, s_ext_vox
                                a2 = 4
                                invoke mem.eq
                                if r0 ~= 0 then
                                    addr_stack @a0, frame.meshes
                                    a1 = mem64[stack + frame.mcnt]
                                    addr_stack @a2, frame.exp_bb
                                    invoke vox.export_vox
                                else
                                    // 6. Check .ply (Stanford PLY)
                                    a0 = ext_ptr
                                    addr @a1, s_ext_ply
                                    a2 = 4
                                    invoke mem.eq
                                    if r0 ~= 0 then
                                        addr_stack @a0, frame.meshes
                                        a1 = mem64[stack + frame.mcnt]
                                        addr_stack @a2, frame.exp_bb
                                        invoke extio.export_ply
                                    else
                                        // 7. Check .3mf (3D Manufacturing Format ZIP)
                                        a0 = ext_ptr
                                        addr @a1, s_ext_3mf
                                        a2 = 4
                                        invoke mem.eq
                                        if r0 ~= 0 then
                                            addr_stack @a0, frame.meshes
                                            a1 = mem64[stack + frame.mcnt]
                                            addr_stack @a2, frame.exp_bb
                                            invoke extio.export_3mf
                                        else
                                            // 8. Check .svg (4-view vector drafting sheet)
                                            a0 = ext_ptr
                                            addr @a1, s_ext_svg
                                            a2 = 4
                                            invoke mem.eq
                                            if r0 ~= 0 then
                                                addr_stack @a0, frame.meshes
                                                a1 = mem64[stack + frame.mcnt]
                                                addr_stack @a2, frame.exp_bb
                                                invoke extio.export_svg
                                            else
                                                // 9. Check .otio (OpenTimelineIO Timeline.1 JSON!)
                                                if sp_len >=u 5 then
                                                    a0 = sp_ptr
                                                    a0 += sp_len
                                                    a0 -= 5
                                                    addr @a1, s_ext_otio
                                                    a2 = 5
                                                    invoke mem.eq
                                                else
                                                    r0 = 0
                                                end
                                                if r0 ~= 0 then
                                                    addr_stack @a0, frame.strips
                                                    a1 = 192
                                                    invoke mem.zero
                                                    addr_stack @a0, frame.strips
                                                    t0 = 1
                                                    mem32[a0 + seq.SeqStrip.channel] = t0:32
                                                    t0 = seq.StripKind.IMAGE
                                                    mem32[a0 + seq.SeqStrip.kind] = t0:32
                                                    t0 = 0
                                                    mem32[a0 + seq.SeqStrip.start_frame] = t0:32
                                                    t0 = 48
                                                    mem32[a0 + seq.SeqStrip.end_frame] = t0:32
                                                    a0 += seq.SeqStrip.name
                                                    addr @a1, s_clip_render
                                                    a2 = 9
                                                    invoke mem.copy

                                                    addr_stack @a0, frame.strips
                                                    a0 += seq.SeqStrip.SIZE
                                                    t0 = 2
                                                    mem32[a0 + seq.SeqStrip.channel] = t0:32
                                                    t0 = seq.StripKind.COMPOSITOR
                                                    mem32[a0 + seq.SeqStrip.kind] = t0:32
                                                    t0 = 48
                                                    mem32[a0 + seq.SeqStrip.start_frame] = t0:32
                                                    t0 = 96
                                                    mem32[a0 + seq.SeqStrip.end_frame] = t0:32
                                                    a0 += seq.SeqStrip.name
                                                    addr @a1, s_clip_grade
                                                    a2 = 10
                                                    invoke mem.copy

                                                    addr_stack @a0, frame.stl
                                                    a1 = seq.SeqTimeline.SIZE
                                                    invoke mem.zero
                                                    addr_stack @a0, frame.stl
                                                    addr_stack @t0, frame.strips
                                                    mem64[a0 + seq.SeqTimeline.strips_ptr] = t0
                                                    t0 = 2
                                                    mem32[a0 + seq.SeqTimeline.strip_count] = t0:32
                                                    t0 = 24
                                                    mem32[a0 + seq.SeqTimeline.fps] = t0:32
                                                    t0 = 256
                                                    mem32[a0 + seq.SeqTimeline.width] = t0:32
                                                    mem32[a0 + seq.SeqTimeline.height] = t0:32
                                                    t0 = 96
                                                    mem32[a0 + seq.SeqTimeline.total_frames] = t0:32

                                                    addr_stack @a0, frame.stl
                                                    addr_stack @a1, frame.exp_bb
                                                    invoke seq.seq_export_otio
                                                else
                                                    a0 = srv
                                                    addr_stack @a1, frame.meshes
                                                    a2 = mem64[stack + frame.mcnt]
                                                    a3 = sp_ptr
                                                    a4 = sp_len
                                                    addr_stack @a5, frame.exp_bb
                                                    invoke _mcp_export_m9
                                                    if r0 == 1 then
                                                        r0 = abi0.REGI_ERR_IO
                                                    elseif r0 == 2 then
                                                        // Already written via jailed mmap (.exr / .hdr)
                                                        r0 = abi0.REGI_OK
                                                        mem64[stack + frame.png_len] = r0
                                                    end
                                                end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end

                    if r0 == 0 then
                        addr_stack @a0, frame.exp_bb
                        invoke bb.len
                        if r0 >u 0 then
                            a4 = r0
                            a0 = mem32[srv + McpServer.root_fd]
                            a1 = sp_ptr
                            a2 = sp_len
                            a3 = mem64[srv + McpServer.work_base]
                            movi @t0, McpScratch.exp
                            a3 += t0
                            invoke mcp_write_jailed
                        end
                    end
                end

                if r0 == 0 then
                    a0 = srv
                    a0 += McpServer.iw
                    a1 = wiw.WalPhase.APPLIED
                    a2 = mem64[rev + abi0.Revision.revision_id]
                    a3 = sp_ptr
                    a4 = sp_len
                    invoke wiw.wal_intent_log
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// ---- M9 Interchange Export Helpers (.spz Gaussian Splat v2 & .bvh Mocap) ----

// _mcp_export_spz(arg0=**EditMesh mlist, arg1=mcnt, arg2=*ByteBuf exp_bb) -> ret0=REGI_OK|err
align 4
_mcp_export_spz:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(mcnt: u64, exp_bb: u64, total: u64, map_sz: u64, mi: u64, vi: u64, vcnt: u64, col_r: u64, col_g: u64, col_b: u64, res: i64), align 16
            let mlist @ abi.s0, splats @ abi.s1, sidx @ abi.s2, mp @ abi.s3, sptr @ abi.s4, cap @ abi.s5
            mlist = a0
            mem64[stack + frame.mcnt] = a1
            mem64[stack + frame.exp_bb] = a2

            // Pass 1: count vertices across all scene meshes (clamped to MCP_SPZ_MAX)
            t0 = 0
            mem64[stack + frame.total] = t0
            mem64[stack + frame.mi] = t0
            movi @cap, MCP_SPZ_MAX
            t1 = mem64[stack + frame.mcnt]
            while t0 <u t1 do
                a0 = t0
                a0 <<= 3
                mp = mem64[mlist + a0]
                if mp ~= 0 then
                    a0 = mem32[mp + abi0.EditMesh.vert_count]
                    a1 = mem64[stack + frame.total]
                    a1 += a0
                    if a1 >u cap then
                        a1 = cap
                    end
                    mem64[stack + frame.total] = a1
                end
                t0 = mem64[stack + frame.mi]
                t0 += 1
                mem64[stack + frame.mi] = t0
                t1 = mem64[stack + frame.mcnt]
            end

            t0 = mem64[stack + frame.total]
            if t0 == 0 then
                a0 = 0
                a1 = 0
                a2 = mem64[stack + frame.exp_bb]
                invoke usdc.spz_encode
            else
                a0 = t0
                a0 <<= 6
                mem64[stack + frame.map_sz] = a0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    splats = r0
                    sidx = 0
                    t0 = 0
                    mem64[stack + frame.mi] = t0
                    t1 = mem64[stack + frame.mcnt]
                    while t0 <u t1 do
                        a0 = t0
                        a0 <<= 3
                        mp = mem64[mlist + a0]
                        a1 = mem64[stack + frame.total]
                        if mp ~= 0 then
                            if sidx <u a1 then
                                // Compute mesh RGB in [0, 1] once per mesh
                                a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                                a0 &= 0xFF
                                invoke fm.i64_to_f64
                                a0 := r0
                                movi @a1, MCP_F64_255
                                invoke fm.f64_div
                                mem64[stack + frame.col_r] = r0

                                a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                                a0 >>= 8
                                a0 &= 0xFF
                                invoke fm.i64_to_f64
                                a0 := r0
                                movi @a1, MCP_F64_255
                                invoke fm.f64_div
                                mem64[stack + frame.col_g] = r0

                                a0 = mem32[mp + abi0.EditMesh.mat_rgba]
                                a0 >>= 16
                                a0 &= 0xFF
                                invoke fm.i64_to_f64
                                a0 := r0
                                movi @a1, MCP_F64_255
                                invoke fm.f64_div
                                mem64[stack + frame.col_b] = r0

                                t0 = mem32[mp + abi0.EditMesh.vert_count]
                                mem64[stack + frame.vcnt] = t0
                                t0 = 0
                                mem64[stack + frame.vi] = t0
                                t1 = mem64[stack + frame.vcnt]
                                while t0 <u t1 do
                                    a1 = mem64[stack + frame.total]
                                    if sidx >=u a1 then
                                        break
                                    end
                                    sptr = sidx
                                    sptr <<= 6
                                    sptr += splats

                                    a0 = t0
                                    a0 <<= 3
                                    a1 = mem64[mp + abi0.EditMesh.verts_x]
                                    a2 = mem64[a1 + a0]
                                    mem64[sptr + usdc.SpzSplat.x] = a2
                                    a1 = mem64[mp + abi0.EditMesh.verts_y]
                                    a2 = mem64[a1 + a0]
                                    mem64[sptr + usdc.SpzSplat.y] = a2
                                    a1 = mem64[mp + abi0.EditMesh.verts_z]
                                    a2 = mem64[a1 + a0]
                                    mem64[sptr + usdc.SpzSplat.z] = a2

                                    a2 = mem64[stack + frame.col_r]
                                    mem64[sptr + usdc.SpzSplat.r] = a2
                                    a2 = mem64[stack + frame.col_g]
                                    mem64[sptr + usdc.SpzSplat.g] = a2
                                    a2 = mem64[stack + frame.col_b]
                                    mem64[sptr + usdc.SpzSplat.b] = a2

                                    movi @a2, MCP_F64_ONE
                                    mem64[sptr + usdc.SpzSplat.alpha] = a2
                                    movi @a2, MCP_F64_NEG4
                                    mem64[sptr + usdc.SpzSplat.scale] = a2

                                    sidx += 1
                                    t0 = mem64[stack + frame.vi]
                                    t0 += 1
                                    mem64[stack + frame.vi] = t0
                                    t1 = mem64[stack + frame.vcnt]
                                end
                            end
                        end
                        t0 = mem64[stack + frame.mi]
                        t0 += 1
                        mem64[stack + frame.mi] = t0
                        t1 = mem64[stack + frame.mcnt]
                    end

                    a0 = splats
                    a1 = sidx
                    a2 = mem64[stack + frame.exp_bb]
                    invoke usdc.spz_encode
                    mem64[stack + frame.res] = r0

                    a0 = splats
                    a1 = mem64[stack + frame.map_sz]
                    invoke linux.munmap
                    r0 = mem64[stack + frame.res]
                end
            end
        end
        ret
    end

// _mcp_export_bvh(arg0=**EditMesh mlist, arg1=mcnt, arg2=*ByteBuf exp_bb) -> ret0=REGI_OK|err
align 4
_mcp_export_bvh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, locals(bones: u8[528]), align 16
            let exp_bb @ abi.s0
            exp_bb = a2

            addr_stack @a0, frame.bones
            movi @a1, 528
            invoke mem.zero

            // Bone 0 (root): parent=-1, rest_head=(0,0,0), rest_tail=(0,0,1), identity pose_rot
            addr_stack @a0, frame.bones
            t0 = -1
            mem32[a0 + rig.Bone.parent_idx] = t0:32
            movi @t0, MCP_F64_ONE
            mem64[a0 + rig.Bone.rest_tail + 16] = t0
            mem64[a0 + rig.Bone.pose_rot + rig.Quat.w] = t0

            // Bone 1 (child): parent=0, rest_head=(0,0,1), rest_tail=(0,0,2), identity pose_rot
            a0 += rig.Bone.SIZE
            mem64[a0 + rig.Bone.rest_head + 16] = t0
            mem64[a0 + rig.Bone.pose_rot + rig.Quat.w] = t0
            movi @t0, MCP_F64_TWO
            mem64[a0 + rig.Bone.rest_tail + 16] = t0

            addr_stack @a0, frame.bones
            a1 = 2
            a2 = 1
            movi @a3, MCP_F64_FT24
            a4 = exp_bb
            invoke usdc.export_bvh
        end
        ret
    end

// ---- M9 Interchange Export Dispatcher (.blend 504.13, .usda, .spz, .bvh, .qoi, .exr, .hdr) ----
// _mcp_export_m9(arg0=*McpServer, arg1=**EditMesh, arg2=mcnt, arg3=sp_ptr, arg4=sp_len, arg5=*ByteBuf exp_bb)
// -> ret0 = 0 (wrote into exp_bb) | 2 (wrote jailed mmap directly) | 1 (not M9 ext) | <0 err
align 4
_mcp_export_m9:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tmp_bb: u8[32], mcnt: u64, sp_l: u64, exp_bb: u64, m_ptr: u64, m_sz: u64, res: i64), align 16
            let srv @ abi.s0, mlist @ abi.s1, sp_p @ abi.s2, is_exr @ abi.s3
            srv = a0
            mlist = a1
            mem64[stack + frame.mcnt] = a2
            sp_p = a3
            mem64[stack + frame.sp_l] = a4
            mem64[stack + frame.exp_bb] = a5

            // 1. Check .blend (6 bytes)
            t0 = mem64[stack + frame.sp_l]
            if t0 >=u 6 then
                a0 = sp_p
                a0 += t0
                a0 -= 6
                addr @a1, s_ext_blend
                a2 = 6
                invoke mem.eq
            else
                r0 = 0
            end
            if r0 ~= 0 then
                a0 = mlist
                a1 = mem64[stack + frame.mcnt]
                a2 = mem64[stack + frame.exp_bb]
                invoke blnd.blend_write_meshes
            else
                // 2. Check .usda (5 bytes)
                t0 = mem64[stack + frame.sp_l]
                if t0 >=u 5 then
                    a0 = sp_p
                    a0 += t0
                    a0 -= 5
                    addr @a1, s_ext_usda
                    a2 = 5
                    invoke mem.eq
                else
                    r0 = 0
                end
                if r0 ~= 0 then
                    a0 = mlist
                    a1 = mem64[stack + frame.mcnt]
                    a2 = mem64[stack + frame.exp_bb]
                    invoke usdc.export_usda
                else
                    // 2b. Check .spz (4 bytes; Niantic Gaussian Splat v2)
                    t0 = mem64[stack + frame.sp_l]
                    if t0 >=u 4 then
                        a0 = sp_p
                        a0 += t0
                        a0 -= 4
                        addr @a1, s_ext_spz
                        a2 = 4
                        invoke mem.eq
                    else
                        r0 = 0
                    end
                    if r0 ~= 0 then
                        a0 = mlist
                        a1 = mem64[stack + frame.mcnt]
                        a2 = mem64[stack + frame.exp_bb]
                        invoke _mcp_export_spz
                    else
                        // 2c. Check .bvh (4 bytes; Biovision mocap skeleton)
                        t0 = mem64[stack + frame.sp_l]
                        if t0 >=u 4 then
                            a0 = sp_p
                            a0 += t0
                            a0 -= 4
                            addr @a1, s_ext_bvh
                            a2 = 4
                            invoke mem.eq
                        else
                            r0 = 0
                        end
                        if r0 ~= 0 then
                            a0 = mlist
                            a1 = mem64[stack + frame.mcnt]
                            a2 = mem64[stack + frame.exp_bb]
                            invoke _mcp_export_bvh
                        else
                    // 3. Check .qoi (4 bytes)
                    t0 = mem64[stack + frame.sp_l]
                    if t0 >=u 4 then
                        a0 = sp_p
                        a0 += t0
                        a0 -= 4
                        addr @a1, s_ext_qoi
                        a2 = 4
                        invoke mem.eq
                    else
                        r0 = 0
                    end
                    if r0 ~= 0 then
                        a0 = srv
                        a0 += McpServer.fb
                        a1 = mlist
                        a2 = mem64[stack + frame.mcnt]
                        invoke studio.studio_render_quad_png
                        a0 = mem64[srv + McpServer.fb + studio.StudioFb.rgba]
                        movi @a1, 512
                        movi @a2, 512
                        a3 = mem64[stack + frame.exp_bb]
                        invoke imgio.qoi_encode_rgba8
                    else
                        // 4. Check .exr or .hdr (4 bytes; uses temp 3 MiB mmap so full 512x512 EXR/HDR fits!)
                        is_exr = 0
                        t0 = mem64[stack + frame.sp_l]
                        if t0 >=u 4 then
                            a0 = sp_p
                            a0 += t0
                            a0 -= 4
                            addr @a1, s_ext_exr
                            a2 = 4
                            invoke mem.eq
                            if r0 ~= 0 then
                                is_exr = 1
                            else
                                t0 = mem64[stack + frame.sp_l]
                                a0 = sp_p
                                a0 += t0
                                a0 -= 4
                                addr @a1, s_ext_hdr
                                a2 = 4
                                invoke mem.eq
                                if r0 ~= 0 then
                                    is_exr = 2
                                end
                            end
                        end

                        if is_exr == 0 then
                            r0 = 1
                        else
                            a0 = srv
                            a0 += McpServer.fb
                            a1 = mlist
                            a2 = mem64[stack + frame.mcnt]
                            invoke studio.studio_render_quad_png

                            movi @a0, 3145728               // 3 MiB
                            mem64[stack + frame.m_sz] = a0
                            a1 = sys.PROT_READ | sys.PROT_WRITE
                            invoke linux.mmap_anon
                            if r0 <s 0 then
                                r0 = abi0.REGI_ERR_OOM
                            else
                                mem64[stack + frame.m_ptr] = r0
                                a1 = r0
                                addr_stack @a0, frame.tmp_bb
                                a2 = mem64[stack + frame.m_sz]
                                invoke bb.init

                                a0 = mem64[srv + McpServer.fb + studio.StudioFb.rgba]
                                movi @a1, 512
                                movi @a2, 512
                                addr_stack @a3, frame.tmp_bb
                                if is_exr == 1 then
                                    invoke imgio.exr_encode_rgba8
                                else
                                    invoke imgio.hdr_encode_rgba8
                                end
                                mem64[stack + frame.res] = r0
                                if r0 == 0 then
                                    addr_stack @a0, frame.tmp_bb
                                    invoke bb.len
                                    a4 = r0
                                    a0 = mem32[srv + McpServer.root_fd]
                                    a1 = sp_p
                                    a2 = mem64[stack + frame.sp_l]
                                    a3 = mem64[stack + frame.m_ptr]
                                    invoke mcp_write_jailed
                                    if r0 == 0 then
                                        t0 = 2
                                        mem64[stack + frame.res] = t0
                                    else
                                        mem64[stack + frame.res] = r0
                                    end
                                end
                                a0 = mem64[stack + frame.m_ptr]
                                a1 = mem64[stack + frame.m_sz]
                                invoke linux.munmap
                                r0 = mem64[stack + frame.res]
                            end
                        end
                    end
                        end
                    end
                end
            end
        end
        ret
    end

// ---- JSON-RPC 2.0 Request Dispatcher ----

// mcp_handle_line(arg0=*McpServer, arg1=line_ptr, arg2=line_len, arg3=*u64 out_ptr_out) -> ret0=resp_len (0=silent)
align 4
mcp_handle_line:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(doc: u8[32], jw: u8[32], text_bb: u8[32], auto_tx: u8[64], inv_l: u8[96], line_p: u64, line_l: u64, id_tok: i64, m_tok: i64, p_tok: i64, name_tok: i64, args_tok: i64, b64_len: u64, inl_flag: u64, is_err: u64, out_arr_tok: i64, out_idx: u64, out_cnt: u64, rev_ptr: u64, acq_rev: u64, use_open_tx: u64, src_len: u64, base_id: u64, tmp_len: u64), align 16
            let srv @ abi.s0, resp_buf @ abi.s1, docp @ abi.s2, jwp @ abi.s3, tbb @ abi.s4
            srv = a0
            mem64[stack + frame.line_p] = a1
            mem64[stack + frame.line_l] = a2

            resp_buf = mem64[srv + McpServer.work_base]
            movi @t0, McpScratch.resp
            resp_buf += t0
            mem64[a3] = resp_buf

            addr_stack @docp, frame.doc
            addr_stack @jwp, frame.jw
            addr_stack @tbb, frame.text_bb

            a0 = jwp
            a1 = resp_buf
            movi @a2, MCP_RESP_CAP
            invoke js.writer_init

            // Parse JSON-RPC request line
            a0 = mem64[stack + frame.line_p]
            a1 = mem64[stack + frame.line_l]
            a2 = mem64[srv + McpServer.work_base]
            a3 = MCP_MAX_TOKS
            a4 = docp
            invoke js.parse
            if r0 == 0 then
                a0 = jwp
                addr @a1, s_rpc_err_parse
                addr @a2, s_rpc_err_parse_end
                a2 -= a1
                invoke js.writer_raw
                r0 = mem64[jwp + js.JsonWriter.len]
            else
                // Lookup "id" — if absent, this is a silent JSON-RPC notification!
                a0 = docp
                a1 = 0
                addr @a2, s_k_id
                invoke js.object_get
                if r0 <s 0 then
                    r0 = 0
                else
                    mem64[stack + frame.id_tok] = r0

                    // Lookup "method"
                    a0 = docp
                    a1 = 0
                    addr @a2, s_k_method
                    invoke js.object_get
                    mem64[stack + frame.m_tok] = r0

                    // Emit JSON-RPC prefix + exact caller ID echo
                    a0 = jwp
                    addr @a1, s_rpc_pre
                    addr @a2, s_rpc_pre_end
                    a2 -= a1
                    invoke js.writer_raw

                    a0 = jwp
                    a1 = docp
                    a2 = mem64[stack + frame.id_tok]
                    invoke _jw_write_id

                    // Route method
                    t0 = mem64[stack + frame.m_tok]
                    if t0 <s 0 then
                        a0 = jwp
                        addr @a1, s_rpc_err_method
                        addr @a2, s_rpc_err_method_end
                        a2 -= a1
                        invoke js.writer_raw
                    else
                        a0 = docp
                        a1 = t0
                        addr @a2, s_m_init
                        invoke js.token_equals
                        if r0 ~= 0 then
                            a0 = jwp
                            addr @a1, s_res_init_tail
                            addr @a2, s_res_init_tail_end
                            a2 -= a1
                            invoke js.writer_raw
                        else
                            a0 = docp
                            a1 = mem64[stack + frame.m_tok]
                            addr @a2, s_m_ping
                            invoke js.token_equals
                            if r0 ~= 0 then
                                a0 = jwp
                                addr @a1, s_res_ping_tail
                                addr @a2, s_res_ping_tail_end
                                a2 -= a1
                                invoke js.writer_raw
                            else
                                a0 = docp
                                a1 = mem64[stack + frame.m_tok]
                                addr @a2, s_m_tools_list
                                invoke js.token_equals
                                if r0 ~= 0 then
                                    a0 = jwp
                                    addr @a1, s_res_tools_tail
                                    addr @a2, s_res_tools_tail_end
                                    a2 -= a1
                                    invoke js.writer_raw
                                else
                                    a0 = docp
                                    a1 = mem64[stack + frame.m_tok]
                                    addr @a2, s_m_tools_call
                                    invoke js.token_equals
                                    if r0 == 0 then
                                        a0 = jwp
                                        addr @a1, s_rpc_err_method
                                        addr @a2, s_rpc_err_method_end
                                        a2 -= a1
                                        invoke js.writer_raw
                                    else
                                        // ==== tools/call ====
                                        a0 = tbb
                                        a1 = mem64[srv + McpServer.work_base]
                                        movi @t0, McpScratch.text
                                        a1 += t0
                                        movi @a2, 65536
                                        invoke bb.init

                                        t0 = 0
                                        mem64[stack + frame.b64_len] = t0
                                        mem64[stack + frame.is_err] = t0
                                        t0 = 1
                                        mem64[stack + frame.inl_flag] = t0

                                        a0 = docp
                                        a1 = 0
                                        addr @a2, s_k_params
                                        invoke js.object_get
                                        mem64[stack + frame.p_tok] = r0
                                        if r0 <s 0 then
                                            t0 = 1
                                            mem64[stack + frame.is_err] = t0
                                        else
                                            a1 = r0
                                            a0 = docp
                                            addr @a2, s_k_name
                                            invoke js.object_get
                                            mem64[stack + frame.name_tok] = r0

                                            a0 = docp
                                            a1 = mem64[stack + frame.p_tok]
                                            addr @a2, s_k_arguments
                                            invoke js.object_get
                                            mem64[stack + frame.args_tok] = r0

                                            // Optional inline:boolean (defaults to true)
                                            if r0 >=s 0 then
                                                a1 = r0
                                                a0 = docp
                                                addr @a2, s_k_inline
                                                invoke js.object_get
                                                if r0 >=s 0 then
                                                    a1 = r0
                                                    a0 = docp
                                                    invoke js.as_bool
                                                    if r0 ~= 0 then
                                                        mem64[stack + frame.inl_flag] = r1
                                                    end
                                                end
                                            end

                                            // ---- Dispatch Tool Verb: eval | inspect | tx | export ----
                                            a0 = docp
                                            a1 = mem64[stack + frame.name_tok]
                                            addr @a2, s_t_eval
                                            invoke js.token_equals
                                            if r0 ~= 0 then
                                                // ==== VERB 1: eval ====
                                                a0 = docp
                                                a1 = mem64[stack + frame.args_tok]
                                                addr @a2, s_k_src
                                                invoke js.object_get
                                                if r0 <s 0 then
                                                    t0 = 1
                                                    mem64[stack + frame.is_err] = t0
                                                else
                                                    a1 = r0
                                                    a0 = docp
                                                    a2 = mem64[srv + McpServer.work_base]
                                                    movi @t0, McpScratch.src
                                                    a2 += t0
                                                    movi @a3, 65535
                                                    invoke js.unescape
                                                    if r0 <s 0 then
                                                        t0 = 1
                                                        mem64[stack + frame.is_err] = t0
                                                    else
                                                        mem64[stack + frame.src_len] = r0

                                                        // Check optional "tx" arg
                                                        t0 = 0
                                                        mem64[stack + frame.use_open_tx] = t0
                                                        a0 = docp
                                                        a1 = mem64[stack + frame.args_tok]
                                                        addr @a2, s_k_tx
                                                        invoke js.object_get
                                                        if r0 >=s 0 then
                                                            t0 = mem32[srv + McpServer.tx_open]
                                                            if t0 ~= 0 then
                                                                t0 = 1
                                                                mem64[stack + frame.use_open_tx] = t0
                                                            else
                                                                t0 = 1
                                                                mem64[stack + frame.is_err] = t0
                                                                a0 = tbb
                                                                addr @a1, s_err_no_tx
                                                                addr @a2, s_err_no_tx_end
                                                                a2 -= a1
                                                                invoke bb.push_bytes
                                                            end
                                                        end

                                                        t0 = mem64[stack + frame.is_err]
                                                        if t0 == 0 then
                                                            t0 = mem64[stack + frame.use_open_tx]
                                                            if t0 ~= 0 then
                                                                // Run inside caller's open_tx (staged, not committed!)
                                                                a0 = srv
                                                                a0 += McpServer.bus
                                                                a1 = abi0.EventKind.AGENT_OP_BEGIN
                                                                a2 = 0
                                                                addr @a3, s_ev_eval_tx
                                                                a4 = 7
                                                                invoke pev.preview_bus_emit

                                                                a0 = srv
                                                                a0 += McpServer.sess
                                                                a1 = srv
                                                                a1 += McpServer.open_tx
                                                                a2 = mem64[srv + McpServer.work_base]
                                                                movi @t1, McpScratch.src
                                                                a2 += t1
                                                                a3 = mem64[stack + frame.src_len]
                                                                a4 = tbb
                                                                invoke ev.eval_script
                                                                if r0 ~= 0 then
                                                                    t0 = 1
                                                                    mem64[stack + frame.is_err] = t0
                                                                else
                                                                    a0 = srv
                                                                    a1 = tbb
                                                                    a2 = mem64[srv + McpServer.open_tx + store.StoreTx.base_rev_id]
                                                                    invoke _mcp_check_lint_emit
                                                                end

                                                                a0 = srv
                                                                a0 += McpServer.bus
                                                                a1 = abi0.EventKind.AGENT_OP_END
                                                                a2 = 0
                                                                addr @a3, s_ev_eval_tx
                                                                a4 = 7
                                                                invoke pev.preview_bus_emit
                                                            else
                                                                // Check optional "base" CAS pin
                                                                movi @t0, store.STORE_ANY_BASE
                                                                mem64[stack + frame.base_id] = t0
                                                                a0 = docp
                                                                a1 = mem64[stack + frame.args_tok]
                                                                addr @a2, s_k_base
                                                                invoke js.object_get
                                                                if r0 >=s 0 then
                                                                    a1 = r0
                                                                    a0 = docp
                                                                    a2 = mem64[srv + McpServer.work_base]
                                                                    movi @t1, McpScratch.exp
                                                                    a2 += t1
                                                                    a3 = 64
                                                                    invoke js.unescape
                                                                    if r0 >s 0 then
                                                                        a1 = r0
                                                                        a0 = mem64[srv + McpServer.work_base]
                                                                        movi @t1, McpScratch.exp
                                                                        a0 += t1
                                                                        invoke _parse_rev_str
                                                                        if r1 ~= 0 then
                                                                            mem64[stack + frame.base_id] = r0
                                                                        end
                                                                    end
                                                                end

                                                                // Begin auto_tx
                                                                a0 = srv
                                                                addr_stack @a1, frame.auto_tx
                                                                a2 = mem64[stack + frame.base_id]
                                                                invoke store.store_tx_begin
                                                                if r0 ~= 0 then
                                                                    t0 = 1
                                                                    mem64[stack + frame.is_err] = t0
                                                                    a0 = tbb
                                                                    addr @a1, s_err_conflict
                                                                    addr @a2, s_err_conflict_end
                                                                    a2 -= a1
                                                                    invoke bb.push_bytes
                                                                else
                                                                    a0 = srv
                                                                    a0 += McpServer.bus
                                                                    a1 = abi0.EventKind.AGENT_OP_BEGIN
                                                                    a2 = 0
                                                                    addr @a3, s_ev_eval
                                                                    a4 = 4
                                                                    invoke pev.preview_bus_emit

                                                                    a0 = srv
                                                                    a0 += McpServer.sess
                                                                    addr_stack @a1, frame.auto_tx
                                                                    a2 = mem64[srv + McpServer.work_base]
                                                                    movi @t1, McpScratch.src
                                                                    a2 += t1
                                                                    a3 = mem64[stack + frame.src_len]
                                                                    a4 = tbb
                                                                    invoke ev.eval_script
                                                                    if r0 ~= 0 then
                                                                        t0 = 1
                                                                        mem64[stack + frame.is_err] = t0
                                                                        a0 = srv
                                                                        addr_stack @a1, frame.auto_tx
                                                                        invoke store.store_tx_abort
                                                                        a0 = srv
                                                                        a0 += McpServer.bus
                                                                        a1 = abi0.EventKind.AGENT_OP_END
                                                                        a2 = 0
                                                                        addr @a3, s_ev_eval
                                                                        a4 = 4
                                                                        invoke pev.preview_bus_emit
                                                                    else
                                                                        a0 = srv
                                                                        addr_stack @a1, frame.auto_tx
                                                                        invoke store.store_tx_commit
                                                                        if r1 ~= 0 then
                                                                            t0 = 1
                                                                            mem64[stack + frame.is_err] = t0
                                                                            a0 = srv
                                                                            a0 += McpServer.bus
                                                                            a1 = abi0.EventKind.AGENT_OP_END
                                                                            a2 = 0
                                                                            addr @a3, s_ev_eval
                                                                            a4 = 4
                                                                            invoke pev.preview_bus_emit
                                                                        else
                                                                            mem64[stack + frame.rev_ptr] = r0
                                                                            a2 = mem64[r0 + abi0.Revision.revision_id]
                                                                            a0 = srv
                                                                            a0 += McpServer.bus
                                                                            a1 = abi0.EventKind.REVISION_COMMITTED
                                                                            addr @a3, s_ev_eval
                                                                            a4 = 4
                                                                            invoke pev.preview_bus_emit
                                                                            a0 = mem64[stack + frame.rev_ptr]
                                                                            a2 = mem64[a0 + abi0.Revision.revision_id]
                                                                            a0 = srv
                                                                            a1 = tbb
                                                                            invoke _mcp_check_lint_emit
                                                                            a0 = mem64[stack + frame.rev_ptr]
                                                                            a2 = mem64[a0 + abi0.Revision.revision_id]
                                                                            a0 = srv
                                                                            a0 += McpServer.bus
                                                                            a1 = abi0.EventKind.AGENT_OP_END
                                                                            addr @a3, s_ev_eval
                                                                            a4 = 4
                                                                            invoke pev.preview_bus_emit
                                                                            // Drain deferred EBR objects from prior epochs
                                                                            t0 = mem64[srv + store.Store.reclaim_epoch]
                                                                            if t0 >=u 1 then
                                                                                a0 = srv
                                                                                a1 = t0
                                                                                a1 -= 1
                                                                                invoke store.store_reclaim_drain
                                                                            end
                                                                            // Process optional fused out[] array!
                                                                            a0 = docp
                                                                            a1 = mem64[stack + frame.args_tok]
                                                                            addr @a2, s_k_out
                                                                            invoke js.object_get
                                                                            if r0 >=s 0 then
                                                                                mem64[stack + frame.out_arr_tok] = r0
                                                                                // Read array element count from JsonToken.size
                                                                                t0 = r0
                                                                                t0 <<= 4
                                                                                t1 = r0
                                                                                t1 <<= 3
                                                                                t0 += t1
                                                                                a0 = mem64[docp + js.JsonDoc.tokens]
                                                                                t0 += a0
                                                                                t1 = mem32[t0 + js.JsonToken.size]
                                                                                mem64[stack + frame.out_cnt] = t1
                                                                                t0 = 0
                                                                                mem64[stack + frame.out_idx] = t0
                                                                                while t0 <u t1 do
                                                                                    a0 = docp
                                                                                    a1 = mem64[stack + frame.out_arr_tok]
                                                                                    a2 = t0
                                                                                    invoke js.array_get
                                                                                    if r0 >=s 0 then
                                                                                        a1 = r0
                                                                                        a0 = docp
                                                                                        a2 = mem64[srv + McpServer.work_base]
                                                                                        movi @t1, McpScratch.src
                                                                                        a2 += t1
                                                                                        a3 = 250
                                                                                        invoke js.unescape
                                                                                        if r0 >s 0 then
                                                                                            mem64[stack + frame.tmp_len] = r0
                                                                                            a3 = r0
                                                                                            a0 = srv
                                                                                            a1 = mem64[stack + frame.rev_ptr]
                                                                                            a2 = mem64[srv + McpServer.work_base]
                                                                                            movi @t1, McpScratch.src
                                                                                            a2 += t1
                                                                                            a4 = mem64[stack + frame.inl_flag]
                                                                                            addr_stack @a5, frame.b64_len
                                                                                            invoke mcp_export_artifact
                                                                                            if r0 ~= 0 then
                                                                                                t0 = 1
                                                                                                mem64[stack + frame.is_err] = t0
                                                                                                a0 = tbb
                                                                                                addr @a1, s_err_io
                                                                                                addr @a2, s_err_io_end
                                                                                                a2 -= a1
                                                                                                invoke bb.push_bytes
                                                                                                break
                                                                                            end
                                                                                        end
                                                                                    end
                                                                                    t0 = mem64[stack + frame.out_idx]
                                                                                    t0 += 1
                                                                                    mem64[stack + frame.out_idx] = t0
                                                                                    t1 = mem64[stack + frame.out_cnt]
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
                                                a0 = docp
                                                a1 = mem64[stack + frame.name_tok]
                                                addr @a2, s_t_inspect
                                                invoke js.token_equals
                                                if r0 ~= 0 then
                                                    // ==== VERB 2: inspect ====
                                                    a0 = srv
                                                    a0 += McpServer.bus
                                                    a1 = abi0.EventKind.AGENT_OP_BEGIN
                                                    a2 = 0
                                                    addr @a3, s_ev_inspect
                                                    a4 = 7
                                                    invoke pev.preview_bus_emit

                                                    a0 = docp
                                                    a1 = mem64[stack + frame.args_tok]
                                                    addr @a2, s_k_topic
                                                    invoke js.object_get
                                                    if r0 >=s 0 then
                                                        // 1-Hop LZ4 Progressive Disclosure: inspect(topic, page?)
                                                        a1 = r0
                                                        a0 = docp
                                                        a2 = mem64[srv + McpServer.work_base]
                                                        movi @t0, McpScratch.src
                                                        a2 += t0
                                                        a3 = 64
                                                        invoke js.unescape
                                                        mem64[stack + frame.src_len] = r0

                                                        t0 = 0
                                                        mem64[stack + frame.tmp_len] = t0
                                                        a0 = docp
                                                        a1 = mem64[stack + frame.args_tok]
                                                        addr @a2, s_k_page
                                                        invoke js.object_get
                                                        if r0 >=s 0 then
                                                            a1 = r0
                                                            a0 = docp
                                                            a2 = mem64[srv + McpServer.work_base]
                                                            movi @t0, McpScratch.src + 128
                                                            a2 += t0
                                                            a3 = 56
                                                            invoke js.unescape
                                                            if r0 >s 0 then
                                                                mem64[stack + frame.tmp_len] = r0
                                                            end
                                                        end

                                                        a0 = mem64[srv + McpServer.work_base]
                                                        movi @t0, McpScratch.src
                                                        a0 += t0
                                                        a1 = mem64[stack + frame.src_len]
                                                        a2 = a0
                                                        a2 += 128
                                                        a3 = mem64[stack + frame.tmp_len]
                                                        a4 = mem64[srv + McpServer.work_base]
                                                        movi @t0, McpScratch.exp
                                                        a4 += t0
                                                        movi @a5, 4096
                                                        invoke topics.topics_lookup
                                                        if r0 ~= 0 then
                                                            a2 := r1
                                                            a1 = r0
                                                            a0 = tbb
                                                            invoke bb.push_bytes
                                                        else
                                                            t0 = 1
                                                            mem64[stack + frame.is_err] = t0
                                                            a0 = tbb
                                                            addr @a1, s_err_bad_topic
                                                            addr @a2, s_err_bad_topic_end
                                                            a2 -= a1
                                                            invoke bb.push_bytes
                                                        end
                                                    else
                                                        // Resolve pinned "rev" (with refcount++) or fallback to head (with refcount++)
                                                        t0 = 0
                                                        mem64[stack + frame.acq_rev] = t0
                                                        mem64[stack + frame.rev_ptr] = t0

                                                        a0 = docp
                                                        a1 = mem64[stack + frame.args_tok]
                                                        addr @a2, s_k_rev
                                                        invoke js.object_get
                                                        if r0 >=s 0 then
                                                            a1 = r0
                                                            a0 = docp
                                                            a2 = mem64[srv + McpServer.work_base]
                                                            movi @t0, McpScratch.src
                                                            a2 += t0
                                                            a3 = 64
                                                            invoke js.unescape
                                                            if r0 >s 0 then
                                                                a1 = r0
                                                                a0 = mem64[srv + McpServer.work_base]
                                                                movi @t0, McpScratch.src
                                                                a0 += t0
                                                                invoke _parse_rev_str
                                                                if r1 ~= 0 then
                                                                    a1 = r0
                                                                    a0 = srv
                                                                    invoke store.store_rev_acquire_by_id
                                                                    if r0 ~= 0 then
                                                                        mem64[stack + frame.rev_ptr] = r0
                                                                        mem64[stack + frame.acq_rev] = r0
                                                                    end
                                                                end
                                                            end
                                                        end

                                                        t0 = mem64[stack + frame.acq_rev]
                                                        if t0 == 0 then
                                                            a0 = srv
                                                            invoke store.store_head_acquire
                                                            mem64[stack + frame.rev_ptr] = r0
                                                            mem64[stack + frame.acq_rev] = r0
                                                        end

                                                        a0 = docp
                                                        a1 = mem64[stack + frame.args_tok]
                                                        addr @a2, s_k_query
                                                        invoke js.object_get
                                                        if r0 >=s 0 then
                                                            a1 = r0
                                                            a0 = docp
                                                            a2 = mem64[srv + McpServer.work_base]
                                                            movi @t0, McpScratch.src
                                                            a2 += t0
                                                            a3 = 250
                                                            invoke js.unescape
                                                            a1 = r0
                                                            a0 = mem64[srv + McpServer.work_base]
                                                            movi @t0, McpScratch.src
                                                            a0 += t0
                                                            addr @a2, s_q_lint
                                                            a3 = 4
                                                            invoke strings.find_substr
                                                            if r1 ~= 0 then
                                                                a2 = 1
                                                            else
                                                                a2 = 0
                                                            end
                                                            a0 = mem64[stack + frame.rev_ptr]
                                                            a1 = tbb
                                                            invoke ev.eval_observe_rev
                                                            a0 = mem64[stack + frame.rev_ptr]
                                                            a2 = mem64[a0 + abi0.Revision.revision_id]
                                                            a0 = srv
                                                            a1 = tbb
                                                            invoke _mcp_check_lint_emit
                                                        else
                                                            a0 = docp
                                                            a1 = mem64[stack + frame.args_tok]
                                                            addr @a2, s_k_since
                                                            invoke js.object_get
                                                            if r0 >=s 0 then
                                                                a1 = r0
                                                                a0 = docp
                                                                a2 = mem64[srv + McpServer.work_base]
                                                                movi @t0, McpScratch.src
                                                                a2 += t0
                                                                a3 = 64
                                                                invoke js.unescape
                                                                a1 = r0
                                                                a0 = mem64[srv + McpServer.work_base]
                                                                movi @t0, McpScratch.src
                                                                a0 += t0
                                                                invoke _parse_rev_str
                                                                mem64[stack + frame.base_id] = r0
                                                                a0 = tbb
                                                                addr @a1, s_since_pre
                                                                addr @a2, s_since_pre_end
                                                                a2 -= a1
                                                                invoke bb.push_bytes
                                                                a0 = tbb
                                                                a1 = mem64[stack + frame.base_id]
                                                                invoke bb.push_u64_dec
                                                                a0 = tbb
                                                                addr @a1, s_since_mid
                                                                addr @a2, s_since_mid_end
                                                                a2 -= a1
                                                                invoke bb.push_bytes
                                                                a0 = mem64[stack + frame.rev_ptr]
                                                                a1 = mem64[a0 + abi0.Revision.revision_id]
                                                                a0 = tbb
                                                                invoke bb.push_u64_dec
                                                                a0 = tbb
                                                                addr @a1, s_since_recs
                                                                addr @a2, s_since_recs_end
                                                                a2 -= a1
                                                                invoke bb.push_bytes
                                                                a0 = mem64[stack + frame.rev_ptr]
                                                                a1 = mem32[a0 + abi0.Revision.record_count]
                                                                a0 = tbb
                                                                invoke bb.push_u64_dec
                                                            else
                                                                // inspect(id: "<Name>")
                                                                a0 = docp
                                                                a1 = mem64[stack + frame.args_tok]
                                                                addr @a2, s_k_id
                                                                invoke js.object_get
                                                                if r0 >=s 0 then
                                                                    a1 = r0
                                                                    a0 = docp
                                                                    a2 = mem64[srv + McpServer.work_base]
                                                                    movi @t0, McpScratch.src
                                                                    a2 += t0
                                                                    a3 = 64
                                                                    invoke js.unescape
                                                                    mem64[stack + frame.tmp_len] = r0
                                                                    a2 = r0
                                                                    a0 = mem64[stack + frame.rev_ptr]
                                                                    a1 = mem64[srv + McpServer.work_base]
                                                                    movi @t0, McpScratch.src
                                                                    a1 += t0
                                                                    invoke store.store_find_by_name
                                                                    if r0 == 0 then
                                                                        t0 = 1
                                                                        mem64[stack + frame.is_err] = t0
                                                                        a0 = tbb
                                                                        addr @a1, s_err_bad_rec
                                                                        addr @a2, s_err_bad_rec_end
                                                                        a2 -= a1
                                                                        invoke bb.push_bytes
                                                                    else
                                                                        a0 = mem64[r0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
                                                                        addr_stack @a1, frame.inv_l
                                                                        invoke em.mesh_compute_invariants
                                                                        a0 = tbb
                                                                        addr @a1, s_rec_found
                                                                        addr @a2, s_rec_found_end
                                                                        a2 -= a1
                                                                        invoke bb.push_bytes
                                                                        a0 = tbb
                                                                        a1 = mem64[srv + McpServer.work_base]
                                                                        movi @t0, McpScratch.src
                                                                        a1 += t0
                                                                        a2 = mem64[stack + frame.tmp_len]
                                                                        invoke bb.push_bytes
                                                                        a0 = tbb
                                                                        addr @a1, s_rec_v
                                                                        a2 = 3
                                                                        invoke bb.push_bytes
                                                                        addr_stack @t0, frame.inv_l
                                                                        a1 = mem32[t0 + abi0.MeshInvariants.v_count]
                                                                        a0 = tbb
                                                                        invoke bb.push_u64_dec
                                                                        a0 = tbb
                                                                        addr @a1, s_rec_f
                                                                        a2 = 3
                                                                        invoke bb.push_bytes
                                                                        addr_stack @t0, frame.inv_l
                                                                        a1 = mem32[t0 + abi0.MeshInvariants.f_count]
                                                                        a0 = tbb
                                                                        invoke bb.push_u64_dec
                                                                        a0 = tbb
                                                                        addr @a1, s_rec_wt
                                                                        a2 = 4
                                                                        invoke bb.push_bytes
                                                                        addr_stack @t0, frame.inv_l
                                                                        a1 = mem32[t0 + abi0.MeshInvariants.watertight]
                                                                        a0 = tbb
                                                                        invoke bb.push_u64_dec
                                                                    end
                                                                else
                                                                    a0 = mem64[stack + frame.rev_ptr]
                                                                    a1 = tbb
                                                                    a2 = 0
                                                                    invoke ev.eval_observe_rev
                                                                end
                                                            end
                                                        end
                                                        a1 = mem64[stack + frame.acq_rev]
                                                        if a1 ~= 0 then
                                                            a0 = srv
                                                            invoke store.store_rev_release
                                                            t0 = 0
                                                            mem64[stack + frame.acq_rev] = t0
                                                        end
                                                    end
                                                    a0 = srv
                                                    a0 += McpServer.bus
                                                    a1 = abi0.EventKind.AGENT_OP_END
                                                    a2 = 0
                                                    addr @a3, s_ev_inspect
                                                    a4 = 7
                                                    invoke pev.preview_bus_emit
                                                else
                                                    a0 = docp
                                                    a1 = mem64[stack + frame.name_tok]
                                                    addr @a2, s_t_tx
                                                    invoke js.token_equals
                                                    if r0 ~= 0 then
                                                        // ==== VERB 3: tx (begin | commit | abort | restore | cancel) ====
                                                        a0 = docp
                                                        a1 = mem64[stack + frame.args_tok]
                                                        addr @a2, s_k_action
                                                        invoke js.object_get
                                                        mem64[stack + frame.out_arr_tok] = r0
                                                        if r0 <s 0 then
                                                            t0 = 1
                                                            mem64[stack + frame.is_err] = t0
                                                        else
                                                            a1 = r0
                                                            a0 = docp
                                                            addr @a2, s_act_begin
                                                            invoke js.token_equals
                                                            if r0 ~= 0 then
                                                                a0 = srv
                                                                a0 += McpServer.bus
                                                                a1 = abi0.EventKind.AGENT_OP_BEGIN
                                                                a2 = 0
                                                                addr @a3, s_ev_tx_begin
                                                                a4 = 8
                                                                invoke pev.preview_bus_emit

                                                                t0 = mem32[srv + McpServer.tx_open]
                                                                if t0 ~= 0 then
                                                                    t0 = 1
                                                                    mem64[stack + frame.is_err] = t0
                                                                    a0 = tbb
                                                                    addr @a1, s_err_tx_open
                                                                    addr @a2, s_err_tx_open_end
                                                                    a2 -= a1
                                                                    invoke bb.push_bytes
                                                                else
                                                                    a0 = srv
                                                                    a1 = srv
                                                                    a1 += McpServer.open_tx
                                                                    movi @a2, store.STORE_ANY_BASE
                                                                    invoke store.store_tx_begin
                                                                    if r0 ~= 0 then
                                                                        t0 = 1
                                                                        mem64[stack + frame.is_err] = t0
                                                                        a0 = tbb
                                                                        addr @a1, s_err_conflict
                                                                        addr @a2, s_err_conflict_end
                                                                        a2 -= a1
                                                                        invoke bb.push_bytes
                                                                    else
                                                                        t0 = 1
                                                                        mem32[srv + McpServer.tx_open] = t0:32
                                                                        a0 = tbb
                                                                        addr @a1, s_tx_opened
                                                                        addr @a2, s_tx_opened_end
                                                                        a2 -= a1
                                                                        invoke bb.push_bytes
                                                                        a0 = tbb
                                                                        a1 = mem64[srv + McpServer.open_tx + store.StoreTx.base_rev_id]
                                                                        invoke bb.push_u64_dec
                                                                        a0 = tbb
                                                                        addr @a1, s_quote_close
                                                                        a2 = 2
                                                                        invoke bb.push_bytes
                                                                    end
                                                                end

                                                                a0 = srv
                                                                a0 += McpServer.bus
                                                                a1 = abi0.EventKind.AGENT_OP_END
                                                                a2 = 0
                                                                addr @a3, s_ev_tx_begin
                                                                a4 = 8
                                                                invoke pev.preview_bus_emit
                                                            else
                                                                a0 = docp
                                                                a1 = mem64[stack + frame.out_arr_tok]
                                                                addr @a2, s_act_commit
                                                                invoke js.token_equals
                                                                if r0 ~= 0 then
                                                                    a0 = srv
                                                                    a0 += McpServer.bus
                                                                    a1 = abi0.EventKind.AGENT_OP_BEGIN
                                                                    a2 = 0
                                                                    addr @a3, s_ev_commit
                                                                    a4 = 9
                                                                    invoke pev.preview_bus_emit

                                                                    t0 = mem32[srv + McpServer.tx_open]
                                                                    if t0 == 0 then
                                                                        t0 = 1
                                                                        mem64[stack + frame.is_err] = t0
                                                                        a0 = tbb
                                                                        addr @a1, s_err_no_tx
                                                                        addr @a2, s_err_no_tx_end
                                                                        a2 -= a1
                                                                        invoke bb.push_bytes
                                                                        a0 = srv
                                                                        a0 += McpServer.bus
                                                                        a1 = abi0.EventKind.AGENT_OP_END
                                                                        a2 = 0
                                                                        addr @a3, s_ev_commit
                                                                        a4 = 9
                                                                        invoke pev.preview_bus_emit
                                                                    else
                                                                        a0 = srv
                                                                        a1 = srv
                                                                        a1 += McpServer.open_tx
                                                                        invoke store.store_tx_commit
                                                                        t0 = 0
                                                                        mem32[srv + McpServer.tx_open] = t0:32
                                                                        if r1 ~= 0 then
                                                                            t0 = 1
                                                                            mem64[stack + frame.is_err] = t0
                                                                            a0 = tbb
                                                                            addr @a1, s_err_conflict
                                                                            addr @a2, s_err_conflict_end
                                                                            a2 -= a1
                                                                            invoke bb.push_bytes
                                                                            a0 = srv
                                                                            a0 += McpServer.bus
                                                                            a1 = abi0.EventKind.AGENT_OP_END
                                                                            a2 = 0
                                                                            addr @a3, s_ev_commit
                                                                            a4 = 9
                                                                            invoke pev.preview_bus_emit
                                                                        else
                                                                            mem64[stack + frame.rev_ptr] = r0
                                                                            a2 = mem64[r0 + abi0.Revision.revision_id]
                                                                            a0 = srv
                                                                            a0 += McpServer.bus
                                                                            a1 = abi0.EventKind.REVISION_COMMITTED
                                                                            addr @a3, s_ev_commit
                                                                            a4 = 9
                                                                            invoke pev.preview_bus_emit
                                                                            a0 = mem64[stack + frame.rev_ptr]
                                                                            a2 = mem64[a0 + abi0.Revision.revision_id]
                                                                            a0 = srv
                                                                            a0 += McpServer.bus
                                                                            a1 = abi0.EventKind.AGENT_OP_END
                                                                            addr @a3, s_ev_commit
                                                                            a4 = 9
                                                                            invoke pev.preview_bus_emit
                                                                            t0 = mem64[srv + store.Store.reclaim_epoch]
                                                                            if t0 >=u 1 then
                                                                                a0 = srv
                                                                                a1 = t0
                                                                                a1 -= 1
                                                                                invoke store.store_reclaim_drain
                                                                            end
                                                                            a0 = tbb
                                                                            addr @a1, s_tx_committed
                                                                            addr @a2, s_tx_committed_end
                                                                            a2 -= a1
                                                                            invoke bb.push_bytes
                                                                            a0 = mem64[stack + frame.rev_ptr]
                                                                            a1 = mem64[a0 + abi0.Revision.revision_id]
                                                                            a0 = tbb
                                                                            invoke bb.push_u64_dec
                                                                            a0 = tbb
                                                                            addr @a1, s_tx_recs
                                                                            addr @a2, s_tx_recs_end
                                                                            a2 -= a1
                                                                            invoke bb.push_bytes
                                                                            a0 = mem64[stack + frame.rev_ptr]
                                                                            a1 = mem32[a0 + abi0.Revision.record_count]
                                                                            a0 = tbb
                                                                            invoke bb.push_u64_dec
                                                                            a0 = tbb
                                                                            addr @a1, s_brace_close
                                                                            a2 = 1
                                                                            invoke bb.push_bytes
                                                                        end
                                                                    end
                                                                else
                                                                    a0 = docp
                                                                    a1 = mem64[stack + frame.out_arr_tok]
                                                                    addr @a2, s_act_abort
                                                                    invoke js.token_equals
                                                                    if r0 ~= 0 then
                                                                        a0 = srv
                                                                        a0 += McpServer.bus
                                                                        a1 = abi0.EventKind.AGENT_OP_BEGIN
                                                                        a2 = 0
                                                                        addr @a3, s_ev_tx_abort
                                                                        a4 = 8
                                                                        invoke pev.preview_bus_emit

                                                                        t0 = mem32[srv + McpServer.tx_open]
                                                                        if t0 == 0 then
                                                                            t0 = 1
                                                                            mem64[stack + frame.is_err] = t0
                                                                            a0 = tbb
                                                                            addr @a1, s_err_no_tx
                                                                            addr @a2, s_err_no_tx_end
                                                                            a2 -= a1
                                                                            invoke bb.push_bytes
                                                                        else
                                                                            a0 = srv
                                                                            a1 = srv
                                                                            a1 += McpServer.open_tx
                                                                            invoke store.store_tx_abort
                                                                            t0 = 0
                                                                            mem32[srv + McpServer.tx_open] = t0:32
                                                                            a0 = tbb
                                                                            addr @a1, s_tx_aborted
                                                                            addr @a2, s_tx_aborted_end
                                                                            a2 -= a1
                                                                            invoke bb.push_bytes
                                                                        end

                                                                        a0 = srv
                                                                        a0 += McpServer.bus
                                                                        a1 = abi0.EventKind.AGENT_OP_END
                                                                        a2 = 0
                                                                        addr @a3, s_ev_tx_abort
                                                                        a4 = 8
                                                                        invoke pev.preview_bus_emit
                                                                    else
                                                                        a0 = docp
                                                                        a1 = mem64[stack + frame.out_arr_tok]
                                                                        addr @a2, s_act_restore
                                                                        invoke js.token_equals
                                                                        if r0 ~= 0 then
                                                                            a0 = srv
                                                                            a0 += McpServer.bus
                                                                            a1 = abi0.EventKind.AGENT_OP_BEGIN
                                                                            a2 = 0
                                                                            addr @a3, s_ev_restore
                                                                            a4 = 10
                                                                            invoke pev.preview_bus_emit

                                                                            a0 = docp
                                                                            a1 = mem64[stack + frame.args_tok]
                                                                            addr @a2, s_k_rev
                                                                            invoke js.object_get
                                                                            if r0 <s 0 then
                                                                                t0 = 1
                                                                                mem64[stack + frame.is_err] = t0
                                                                                a0 = tbb
                                                                                addr @a1, s_err_bad_rev
                                                                                addr @a2, s_err_bad_rev_end
                                                                                a2 -= a1
                                                                                invoke bb.push_bytes
                                                                                a0 = srv
                                                                                a0 += McpServer.bus
                                                                                a1 = abi0.EventKind.AGENT_OP_END
                                                                                a2 = 0
                                                                                addr @a3, s_ev_restore
                                                                                a4 = 10
                                                                                invoke pev.preview_bus_emit
                                                                            else
                                                                                a1 = r0
                                                                                a0 = docp
                                                                                a2 = mem64[srv + McpServer.work_base]
                                                                                movi @t0, McpScratch.src
                                                                                a2 += t0
                                                                                a3 = 64
                                                                                invoke js.unescape
                                                                                a1 = r0
                                                                                a0 = mem64[srv + McpServer.work_base]
                                                                                movi @t0, McpScratch.src
                                                                                a0 += t0
                                                                                invoke _parse_rev_str
                                                                                mem64[stack + frame.base_id] = r0
                                                                                a1 = r0
                                                                                a0 = srv
                                                                                invoke store.store_restore_rev
                                                                                if r1 ~= 0 then
                                                                                    t0 = 1
                                                                                    mem64[stack + frame.is_err] = t0
                                                                                    a0 = tbb
                                                                                    addr @a1, s_err_bad_rev
                                                                                    addr @a2, s_err_bad_rev_end
                                                                                    a2 -= a1
                                                                                    invoke bb.push_bytes
                                                                                    a0 = srv
                                                                                    a0 += McpServer.bus
                                                                                    a1 = abi0.EventKind.AGENT_OP_END
                                                                                    a2 = 0
                                                                                    addr @a3, s_ev_restore
                                                                                    a4 = 10
                                                                                    invoke pev.preview_bus_emit
                                                                                else
                                                                                    mem64[stack + frame.rev_ptr] = r0
                                                                                    a2 = mem64[r0 + abi0.Revision.revision_id]
                                                                                    a0 = srv
                                                                                    a0 += McpServer.bus
                                                                                    a1 = abi0.EventKind.REVISION_COMMITTED
                                                                                    addr @a3, s_ev_restore
                                                                                    a4 = 10
                                                                                    invoke pev.preview_bus_emit
                                                                                    a0 = mem64[stack + frame.rev_ptr]
                                                                                    a2 = mem64[a0 + abi0.Revision.revision_id]
                                                                                    a0 = srv
                                                                                    a0 += McpServer.bus
                                                                                    a1 = abi0.EventKind.AGENT_OP_END
                                                                                    addr @a3, s_ev_restore
                                                                                    a4 = 10
                                                                                    invoke pev.preview_bus_emit
                                                                                    t0 = mem64[srv + store.Store.reclaim_epoch]
                                                                                    if t0 >=u 1 then
                                                                                        a0 = srv
                                                                                        a1 = t0
                                                                                        a1 -= 1
                                                                                        invoke store.store_reclaim_drain
                                                                                    end
                                                                                    a0 = tbb
                                                                                    addr @a1, s_tx_restored
                                                                                    addr @a2, s_tx_restored_end
                                                                                    a2 -= a1
                                                                                    invoke bb.push_bytes
                                                                                    a0 = tbb
                                                                                    a1 = mem64[stack + frame.base_id]
                                                                                    invoke bb.push_u64_dec
                                                                                    a0 = tbb
                                                                                    addr @a1, s_tx_head
                                                                                    addr @a2, s_tx_head_end
                                                                                    a2 -= a1
                                                                                    invoke bb.push_bytes
                                                                                    a0 = mem64[stack + frame.rev_ptr]
                                                                                    a1 = mem64[a0 + abi0.Revision.revision_id]
                                                                                    a0 = tbb
                                                                                    invoke bb.push_u64_dec
                                                                                    a0 = tbb
                                                                                    addr @a1, s_quote_close
                                                                                    a2 = 2
                                                                                    invoke bb.push_bytes
                                                                                end
                                                                            end
                                                                        else
                                                                            // cancel or unsupported action -> structured unavailable error
                                                                            t0 = 1
                                                                            mem64[stack + frame.is_err] = t0
                                                                            a0 = tbb
                                                                            addr @a1, s_err_cancel
                                                                            addr @a2, s_err_cancel_end
                                                                            a2 -= a1
                                                                            invoke bb.push_bytes
                                                                        end
                                                                    end
                                                                end
                                                            end
                                                        end
                                                    else
                                                        // ==== VERB 4: export ====
                                                        a0 = srv
                                                        a0 += McpServer.bus
                                                        a1 = abi0.EventKind.AGENT_OP_BEGIN
                                                        a2 = 0
                                                        addr @a3, s_ev_export
                                                        a4 = 6
                                                        invoke pev.preview_bus_emit

                                                        a0 = docp
                                                        a1 = mem64[stack + frame.args_tok]
                                                        addr @a2, s_k_spec
                                                        invoke js.object_get
                                                        if r0 <s 0 then
                                                            t0 = 1
                                                            mem64[stack + frame.is_err] = t0
                                                        else
                                                            a1 = r0
                                                            a0 = docp
                                                            a2 = mem64[srv + McpServer.work_base]
                                                            movi @t0, McpScratch.src
                                                            a2 += t0
                                                            a3 = 250
                                                            invoke js.unescape
                                                            mem64[stack + frame.tmp_len] = r0

                                                            // Resolve pinned "rev" (with refcount++) or fallback to head (with refcount++)
                                                            t0 = 0
                                                            mem64[stack + frame.acq_rev] = t0
                                                            mem64[stack + frame.rev_ptr] = t0

                                                            a0 = docp
                                                            a1 = mem64[stack + frame.args_tok]
                                                            addr @a2, s_k_rev
                                                            invoke js.object_get
                                                            if r0 >=s 0 then
                                                                a1 = r0
                                                                a0 = docp
                                                                a2 = mem64[srv + McpServer.work_base]
                                                                movi @t0, McpScratch.exp
                                                                a2 += t0
                                                                a3 = 64
                                                                invoke js.unescape
                                                                if r0 >s 0 then
                                                                    a1 = r0
                                                                    a0 = mem64[srv + McpServer.work_base]
                                                                    movi @t0, McpScratch.exp
                                                                    a0 += t0
                                                                    invoke _parse_rev_str
                                                                    if r1 ~= 0 then
                                                                        a1 = r0
                                                                        a0 = srv
                                                                        invoke store.store_rev_acquire_by_id
                                                                        if r0 ~= 0 then
                                                                            mem64[stack + frame.rev_ptr] = r0
                                                                            mem64[stack + frame.acq_rev] = r0
                                                                        end
                                                                    end
                                                                end
                                                            end

                                                            t0 = mem64[stack + frame.acq_rev]
                                                            if t0 == 0 then
                                                                a0 = srv
                                                                invoke store.store_head_acquire
                                                                mem64[stack + frame.rev_ptr] = r0
                                                                mem64[stack + frame.acq_rev] = r0
                                                            end

                                                            a0 = srv
                                                            a1 = mem64[stack + frame.rev_ptr]
                                                            a2 = mem64[srv + McpServer.work_base]
                                                            movi @t0, McpScratch.src
                                                            a2 += t0
                                                            a3 = mem64[stack + frame.tmp_len]
                                                            a4 = mem64[stack + frame.inl_flag]
                                                            addr_stack @a5, frame.b64_len
                                                            invoke mcp_export_artifact
                                                            if r0 ~= 0 then
                                                                t0 = 1
                                                                mem64[stack + frame.is_err] = t0
                                                                a0 = tbb
                                                                addr @a1, s_err_io
                                                                addr @a2, s_err_io_end
                                                                a2 -= a1
                                                                invoke bb.push_bytes
                                                            else
                                                                a0 = tbb
                                                                addr @a1, s_exp_saved
                                                                addr @a2, s_exp_saved_end
                                                                a2 -= a1
                                                                invoke bb.push_bytes
                                                                a0 = tbb
                                                                a1 = mem64[srv + McpServer.work_base]
                                                                movi @t0, McpScratch.src
                                                                a1 += t0
                                                                a2 = mem64[stack + frame.tmp_len]
                                                                invoke bb.push_bytes
                                                            end
                                                            a1 = mem64[stack + frame.acq_rev]
                                                            if a1 ~= 0 then
                                                                a0 = srv
                                                                invoke store.store_rev_release
                                                                t0 = 0
                                                                mem64[stack + frame.acq_rev] = t0
                                                            end
                                                        end
                                                        a0 = srv
                                                        a0 += McpServer.bus
                                                        a1 = abi0.EventKind.AGENT_OP_END
                                                        a2 = 0
                                                        addr @a3, s_ev_export
                                                        a4 = 6
                                                        invoke pev.preview_bus_emit
                                                    end
                                                end
                                            end
                                        end

                                        // ---- Wrap MCP tool result envelope (text + optional inline base64 PNG!) ----
                                        t0 = mem64[stack + frame.is_err]
                                        a0 = jwp
                                        if t0 ~= 0 then
                                            addr @a1, s_res_tool_err
                                            addr @a2, s_res_tool_err_end
                                        else
                                            addr @a1, s_res_tool_open
                                            addr @a2, s_res_tool_open_end
                                        end
                                        a2 -= a1
                                        invoke js.writer_raw

                                        a0 = tbb
                                        invoke bb.len
                                        a2 = r0
                                        a0 = jwp
                                        a1 = mem64[srv + McpServer.work_base]
                                        movi @t0, McpScratch.text
                                        a1 += t0
                                        invoke js.writer_string

                                        t0 = mem64[stack + frame.b64_len]
                                        if t0 >u 0 then
                                            a0 = jwp
                                            addr @a1, s_res_img_mid
                                            addr @a2, s_res_img_mid_end
                                            a2 -= a1
                                            invoke js.writer_raw

                                            a0 = jwp
                                            a1 = mem64[srv + McpServer.work_base]
                                            movi @t0, McpScratch.b64
                                            a1 += t0
                                            a2 = mem64[stack + frame.b64_len]
                                            invoke js.writer_raw

                                            a0 = jwp
                                            addr @a1, s_res_img_end
                                            addr @a2, s_res_img_end_end
                                            a2 -= a1
                                            invoke js.writer_raw
                                        else
                                            a0 = jwp
                                            addr @a1, s_res_tool_close
                                            addr @a2, s_res_tool_close_end
                                            a2 -= a1
                                            invoke js.writer_raw
                                        end
                                    end
                                end
                            end
                        end
                    end

                    r0 = mem64[jwp + js.JsonWriter.len]
                end
            end
        end
        ret
    end

// ---- Full Stdio NDJSON MCP Server Loop ----

// mcp_run_stdio(arg0=*McpServer) -> ret0=0
align 4
mcp_run_stdio:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(br: u8[48], resp_p: u64, lbuf_p: u64), align 16
            let srv @ abi.s0, brp @ abi.s1, rbufp @ abi.s2
            srv = a0
            addr_stack @brp, frame.br

            // Allocate 256 KiB read (64 KiB) + NDJSON line (192 KiB) buffer via mmap
            movi @a0, 262144
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            if r0 <s 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                rbufp = r0
                t0 = r0
                movi @a0, 65536
                t0 += a0
                mem64[stack + frame.lbuf_p] = t0

                a0 = brp
                a1 = 0
                a2 = rbufp
                movi @a3, 65536
                invoke io.reader_init

                repeat
                    a0 = brp
                    a1 = mem64[stack + frame.lbuf_p]
                    movi @a2, 196608
                    invoke io.reader_read_line
                    if r0 <=s 0 then
                        break
                    end
                    a2 = r0
                    a0 = srv
                    a1 = mem64[stack + frame.lbuf_p]
                    addr_stack @a3, frame.resp_p
                    invoke mcp_handle_line
                    if r0 >u 0 then
                        a2 = r0
                        a0 = 1
                        a1 = mem64[stack + frame.resp_p]
                        invoke linux.write_all
                    end
                until srv == 0

                a0 = rbufp
                movi @a1, 262144
                invoke linux.munmap
                r0 = 0
            end
        end
        ret
    end

// ---- Direct CLI Eval + Optional Export (reuses exact same Store/Eval/Studio/Export/openat2 path!) ----

// mcp_cli_eval(arg0=*McpServer, arg1=src_ptr, arg2=src_len, arg3=out_path_ptr_or_0, arg4=out_path_len) -> ret0=0 ok / 1 err
align 4
mcp_cli_eval:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tx: u8[64], tbb: u8[32], b64_l: u64, revp: u64), align 16
            let srv @ abi.s0, srcp @ abi.s1, srcl @ abi.s2, outp @ abi.s3, outl @ abi.s4
            srv = a0
            srcp = a1
            srcl = a2
            outp = a3
            outl = a4

            addr_stack @a0, frame.tbb
            a1 = mem64[srv + McpServer.work_base]
            movi @t0, McpScratch.text
            a1 += t0
            movi @a2, 65536
            invoke bb.init

            a0 = srv
            addr_stack @a1, frame.tx
            movi @a2, store.STORE_ANY_BASE
            invoke store.store_tx_begin

            a0 = srv
            a0 += McpServer.sess
            addr_stack @a1, frame.tx
            a2 = srcp
            a3 = srcl
            addr_stack @a4, frame.tbb
            invoke ev.eval_script
            if r0 ~= 0 then
                // Print error to stdout & abort tx
                addr_stack @a0, frame.tbb
                invoke bb.len
                a2 = r0
                a0 = 1
                a1 = mem64[srv + McpServer.work_base]
                movi @t0, McpScratch.text
                a1 += t0
                invoke linux.write_all
                a0 = srv
                addr_stack @a1, frame.tx
                invoke store.store_tx_abort
                r0 = 1
            else
                a0 = srv
                addr_stack @a1, frame.tx
                invoke store.store_tx_commit
                mem64[stack + frame.revp] = r0
                a2 = mem64[r0 + abi0.Revision.revision_id]
                a0 = srv
                a0 += McpServer.bus
                a1 = abi0.EventKind.REVISION_COMMITTED
                addr @a3, s_ev_eval
                a4 = 4
                invoke pev.preview_bus_emit
                a0 = mem64[stack + frame.revp]
                a2 = mem64[a0 + abi0.Revision.revision_id]
                a0 = srv
                addr_stack @a1, frame.tbb
                invoke _mcp_check_lint_emit

                // Print eval output
                addr_stack @a0, frame.tbb
                invoke bb.len
                a2 = r0
                a0 = 1
                a1 = mem64[srv + McpServer.work_base]
                movi @t0, McpScratch.text
                a1 += t0
                invoke linux.write_all

                // Optional CLI --out artifact export
                if outp ~= 0 then
                    a0 = srv
                    a1 = mem64[stack + frame.revp]
                    a2 = outp
                    a3 = outl
                    a4 = 0
                    addr_stack @a5, frame.b64_l
                    invoke mcp_export_artifact
                    if r0 ~= 0 then
                        a0 = 1
                        addr @a1, s_err_io
                        addr @a2, s_err_io_end
                        a2 -= a1
                        invoke linux.write_all
                        r0 = 1
                    else
                        r0 = 0
                    end
                else
                    r0 = 0
                end
            end
        end
        ret
    end

end
