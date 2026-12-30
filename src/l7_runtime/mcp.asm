// src/l7_runtime/mcp.asm — Layer 7: Real JSON-RPC 2.0 MCP Server, Workspace-Jailed Artifact Publisher & CLI Eval
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,store,edit_mesh}.asm, src/l4_render/studio.asm,
//               src/l5_lang/eval.asm, src/l6_io/export.asm, std/{mem,str,io,fmt,parse,json}.asm,
//               std/ds/bytebuf.asm, std/enc/codec.asm, std/os/{linux,vm,fs}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/store.asm" as store
import "l2_core/edit_mesh.asm" as em
import "l4_render/studio.asm" as studio
import "l4_render/bifrost_studio.asm" as bstudio
import "l4_render/core/render_core.asm" as rc
import "l4_render/path_trace/scene_bvh.asm" as bvh
import "l4_render/path_trace/integrator.asm" as pt
import "l3_domain/rig/armature.asm" as rig
import "l3_domain/sequencer/sequencer.asm" as seq
import "l5_lang/eval.asm" as ev
import "l5_lang/topics.asm" as topics
import "l6_io/io_util.asm" as iou
import "l6_io/export.asm" as exp
import "l6_io/codec_vox.asm" as vox
import "l6_io/codec_extra.asm" as extio
import "l6_io/codec_step.asm" as step
import "l6_io/codec/blend.asm" as blnd
import "l6_io/codec/usd_scene.asm" as usdc
import "l6_io/codec/image_io.asm" as imgio
import "l6_io/png_downscale.hydro" as pngds
import "l6_io/anim_export.hydro" as animx
import "l6_io/glb_scene.hydro" as glbs
import "std/image/tex.hydro" as tex_core
import "std/image/tex_mip.hydro" as tex_mip
import "l6_io/codec_mex.hydro" as cmex
import "l6_io/codec_tex.hydro" as ctex
import "l6_io/codec_spk.hydro" as cspk
import "l7_runtime/wal_intent.asm" as wiw
import "l7_runtime/preview/events.asm" as pev
import "l7_runtime/project.hydro" as proj
import "std/abi/linux.asm" as sys
import "std/mem.hydro" as mem
import "std/str.hydro" as strings
import "std/io.asm" as io
import "std/json.hydro" as js
import "std/ds/bytebuf.asm" as bb
import "std/enc/codec.hydro" as codec
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm

// ---- Workspace Buffer Layout inside demand-paged 29,491,200 B mmap (28.125 MiB virtual, 0 untouched RSS) ----
MAX_TOKS        = 4096
TOKS_CAP        = 131072            // 128 KiB (4096 * 24 = 98,304 B)
SRC_CAP         = 1048576           // 1 MiB unescaped script / spec scratch
TEXT_CAP        = 262144            // 256 KiB eval / inspect text output
EXP_CAP         = 8388608           // 8 MiB OBJ / STL / GLB / EXR / HDR binary output
B64_CAP         = 786432            // 768 KiB single-PNG base64 scratch (512 KiB PNG -> ~700 KiB b64)
IMGS_CAP        = 8388608           // 8 MiB concatenated inline PNG JSON fragments
RESP_CAP        = 10485760          // 10 MiB JSON-RPC response buffer
TX_SESS_CAP     = 4096              // 4 KiB isolated staged-tx EvalSession page
WORK_TOTAL      = 29495296          // exact sum (7201 * 4096)
STDIO_READ_CAP  = 65536             // 64 KiB BufReader backing buffer
STDIO_LINE_CAP  = 1048576           // 1 MiB max incoming NDJSON frame
STDIO_BUF_TOTAL = 1114112           // STDIO_READ_CAP + STDIO_LINE_CAP

struct McpScratch, layout=c
	toks:    u8[131072]                 // +0        4096 * 24 = 98,304 B (128 KiB)
	src:     u8[1048576]                // +131072   1 MiB unescaped script / spec
	text:    u8[262144]                 // +1179648  256 KiB eval / inspect text output
	exp:     u8[8388608]                // +1441792  8 MiB binary artifact export buffer
	b64:     u8[786432]                 // +9830400  768 KiB single-PNG base64 scratch
	imgs:    u8[8388608]                // +10616832 8 MiB multi-PNG inline image array fragments
	resp:    u8[10485760]               // +19005440 10 MiB JSON-RPC response buffer
	tx_sess: u8[4096]                   // +29491200 4 KiB isolated staged-tx EvalSession
end
assert McpScratch.toks == 0
assert McpScratch.src == 131072
assert McpScratch.text == 1179648
assert McpScratch.exp == 1441792
assert McpScratch.b64 == 9830400
assert McpScratch.imgs == 10616832
assert McpScratch.resp == 19005440
assert McpScratch.tx_sess == 29491200
assert McpScratch.SIZE == WORK_TOTAL

INLINE_PNG_MAX  = 524288            // 512 KiB per-image inline cap (spec §03)
SPZ_MAX         = 32768             // max Gaussian splats per SPZ export
F64_ONE         = 0x3FF0000000000000
F64_TWO         = 0x4000000000000000
F64_255         = 0x406FE00000000000
F64_NEG4        = 0xC010000000000000
F64_FT24        = 0x3FA5555555555555
F64_PI          = 0x400921FB54442D18
F64_NEG_HALF_PI = 0xBFF921FB54442D18
F64_NEG_ONE     = 0xBFF0000000000000

// ---- Optional PNG View Selection ----
enum ReqView
	AUTO = 0
	QUAD
	ISO
	FRONT
	BACK
	RIGHT
	LEFT
	TOP
	BIFROST
end

// ---- MCP Server State (1408 bytes) ----
struct McpServer, layout=c
	st:              u8[384]            // +0   store.Store
	sess:            u8[144]            // +384 ev.EvalSession
	open_tx:         u8[64]             // +528 store.StoreTx
	fb:              u8[96]             // +592 studio.StudioFb (512x512)
	work_base:       u64                // +688 demand-paged scratch mmap (WORK_TOTAL)
	root_fd:         i32                // +696 workspace dirfd for openat2 jail
	tx_open:         u32                // +700 1 if open_tx active
	iw:              u8[80]             // +704 wiw.IntentWal (.regigigas/intent.wal)
	last_render_rev: u64                // +784 last PNG render revision ID (0 = never rendered)
	last_export_rev: u64                // +792 last non-PNG export revision ID (0 = never exported)
	log_fd:          i32                // +800 opt-in JSONL telemetry log fd (-1 = disabled)
	req_view:        u32                // +804 per-call ReqView override (0 = AUTO)
	req_size:        u32                // +808 per-call PNG size override (0 = 512)
	_pad_srv:        u32                // +812
	_reserved:       u8[16]             // +816..831
	bus:             u8[576]            // +832 pev.PreviewBus (lock-free SPSC + eventfd2)
end
assert McpServer.SIZE == 1408
assert McpServer.sess == 384
assert McpServer.open_tx == 528
assert McpServer.fb == 592
assert McpServer.iw == 704
assert McpServer.last_render_rev == 784
assert McpServer.last_export_rev == 792
assert McpServer.log_fd == 800
assert McpServer.req_view == 804
assert McpServer.req_size == 808
assert McpServer.bus == 832

// ---- Contracts ----

contract init
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 1280
	stack_net 0
end

contract destroy
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 1024
	stack_net 0
end

contract set_log_path
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 4608
	stack_net 0
end

contract write_jailed
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 5632
	stack_net 0
end

contract export_artifact
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 13312
	stack_net 0
end

contract _mcp_export_m9
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 9728
	stack_net 0
end

contract _mcp_export_sharkk
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3584
	stack_net 0
end

contract _mcp_export_pt_hdr
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 9216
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
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1792
	stack_net 0
end

contract handle_line
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 14848
	stack_net 0
end

contract run_stdio
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 15872
	stack_net 0
end

contract cli_eval
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 14336
	stack_net 0
end

contract cli_eval_multi
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 14336
	stack_net 0
end

contract cli_lint
	inputs    abi.arg0, abi.arg1, abi.arg2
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

contract _mcp_tx_sess_begin
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 512
	stack_net 0
end

contract _mcp_tx_sess_abort
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 512
	stack_net 0
end

contract _mcp_tx_sess_commit
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 512
	stack_net 0
end

contract _mcp_check_lint_emit
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 384
	stack_net 0
end

contract _mcp_inspect_project
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

contract _mcp_ensure_fb
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _mcp_parse_view_size
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract _mcp_render_angle_png
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

contract _mcp_diff_revisions
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 512
	stack_net 0
end

contract _mcp_auto_lint
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 5120
	stack_net 0
end

contract _mcp_append_sync
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _mcp_export_glb_scene
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3584
	stack_net 0
end

contract _mcp_export_anim
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3584
	stack_net 0
end

contract _mcp_emit_inline_png
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

contract _mcp_log_call
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 512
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
s_k_view:         byte "view", 0
s_k_size:         byte "size", 0

s_m_init:         byte "initialize", 0
s_m_discover:     byte "server/discover", 0
s_m_ping:         byte "ping", 0
s_m_tools_list:   byte "tools/list", 0
s_m_tools_call:   byte "tools/call", 0
s_m_res_list:     byte "resources/list", 0
s_m_prm_list:     byte "prompts/list", 0
s_k_proto_ver:    byte "protocolVersion", 0
s_v_2026_07:      byte "2026-07-28", 0
s_v_2025_11:      byte "2025-11-25", 0
s_v_2025_06:      byte "2025-06-18", 0
s_v_2025_03:      byte "2025-03-26", 0

s_t_eval:         byte "eval", 0
s_t_inspect:      byte "inspect", 0
s_t_tx:           byte "tx", 0
s_t_export:       byte "export", 0
s_tx1:            byte "tx1", 0

s_v_quad:         byte "quad", 0
s_v_iso:          byte "iso", 0
s_v_front:        byte "front", 0
s_v_back:         byte "back", 0
s_v_right:        byte "right", 0
s_v_left:         byte "left", 0
s_v_top:          byte "top", 0
s_v_bifrost:      byte "bifrost", 0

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
s_ext_gif:        byte ".gif"
s_ext_y4m:        byte ".y4m"
s_ext_spz:        byte ".spz"
s_ext_bvh:        byte ".bvh"
s_ext_step:       byte ".step"
s_ext_stp:        byte ".stp"
s_ext_mexb:       byte ".mexb"
s_ext_mex:        byte ".mex"
s_ext_tex:        byte ".tex"
s_tex_bc1:        byte "_bc1.tex"
s_tex_bc3:        byte "_bc3.tex"
s_tex_bc4:        byte "_bc4.tex"
s_tex_bc5:        byte "_bc5.tex"
s_tex_bc7:        byte "_bc7.tex"
s_tex_astc:       byte "_astc.tex"
s_tex_mask:       byte "_mask.tex"
s_tex_rgba8:      byte "_rgba8.tex"
s_tex_normal:     byte "_normal.tex"
s_tex_foliage:    byte "_foliage.tex"
s_ext_spk:        byte ".spk"
s_iso_sub:        byte "iso"
s_pt_sub:         byte "pathtrace"
s_pt_sub2:        byte "path_trace"
s_hdr_sub:        byte "hdr"
s_fgi_sub:        byte "fast_gi"
s_comp_sub:       byte "comp"
s_bifrost_sub:    byte "bifrost"
s_clip_render:    byte "Render3D", 0
s_clip_grade:     byte "CompGrade", 0
s_topic_root:     byte "root", 0
s_q_lint:         byte "lint"
s_q_project:      byte "project "
s_q_proj_scr:     byte "project_script "

s_rpc_pre:        byte "{\"jsonrpc\":\"2.0\",\"id\":"
s_rpc_pre_end:

s_res_init_tail:
	byte ",\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"regigigas\",\"version\":\"1.0.0\"}}}\n"
s_res_init_tail_end:

s_res_init_pre:
	byte ",\"result\":{\"protocolVersion\":\""
s_res_init_pre_end:

s_res_init_post:
	byte "\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"regigigas\",\"version\":\"1.0.0\"}}}\n"
s_res_init_post_end:

s_res_discover_tail:
	byte ",\"result\":{\"supportedVersions\":[\"2026-07-28\",\"2025-11-25\",\"2025-06-18\",\"2025-03-26\",\"2024-11-05\"],\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"regigigas\",\"version\":\"1.0.0\"}}}\n"
s_res_discover_tail_end:

s_res_empty_res:
	byte ",\"result\":{\"resources\":[]}}\n"
s_res_empty_res_end:

s_res_empty_prm:
	byte ",\"result\":{\"prompts\":[]}}\n"
s_res_empty_prm_end:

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
s_res_img_item:    byte ",{\"type\":\"image\",\"mimeType\":\"image/png\",\"data\":\""
s_res_img_item_end:
s_res_img_quote:   byte "\"}"
s_res_arr_close:   byte "]}}\n"
s_res_arr_close_end:

s_rpc_err_parse:   byte "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"parse error\"}}\n"
s_rpc_err_parse_end:
s_rpc_err_toolarge: byte "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"request frame exceeds 1 MiB limit\"}}\n"
s_rpc_err_toolarge_end:
s_rpc_err_method:  byte ",\"error\":{\"code\":-32601,\"message\":\"method not found\"}}\n"
s_rpc_err_method_end:

s_err_conflict:    byte "{\"error\":\"conflict\",\"message\":\"stale base revision; re-read head or omit base\"}"
s_err_conflict_end:
s_err_io:          byte "{\"error\":\"io_error\",\"message\":\"path rejected by workspace openat2 jail or unsupported format\"}"
s_err_io_end:
s_err_exp_inval:   byte "{\"error\":\"invalid_export\",\"message\":\"empty scene or invalid export\"}"
s_err_exp_inval_end:
s_err_oom:         byte "{\"error\":\"oom\",\"message\":\"out of memory\"}"
s_err_oom_end:
s_err_cancel:      byte "{\"error\":\"unavailable\",\"message\":\"background jobs/cancel unavailable in M1\"}"
s_err_cancel_end:
s_err_bad_action:  byte "{\"error\":\"invalid_action\",\"message\":\"unknown tx action\"}"
s_err_bad_action_end:
s_err_no_tx:       byte "{\"error\":\"invalid_tx\",\"message\":\"no open transaction\"}"
s_err_no_tx_end:
s_err_bad_tx:      byte "{\"error\":\"invalid_tx\",\"message\":\"unknown transaction id; expected tx1\"}"
s_err_bad_tx_end:
s_err_tx_open:     byte "{\"error\":\"tx_already_open\",\"message\":\"transaction already open; commit or abort first\"}"
s_err_tx_open_end:
s_err_bad_rev:     byte "{\"error\":\"invalid_rev\",\"message\":\"revision not found\"}"
s_err_bad_rev_end:
s_err_bad_rec:     byte "{\"error\":\"not_found\",\"message\":\"record not found\"}"
s_err_bad_rec_end:
s_err_bad_topic:   byte "{\"error\":\"not_found\",\"message\":\"unknown topic or page; inspect topic:'root' for the 18 domain topics\"}"
s_err_bad_topic_end:
s_err_bad_tool:    byte "{\"error\":\"unknown_tool\",\"message\":\"unknown tool\"}"
s_err_bad_tool_end:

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
s_rec_nm:          byte " NM="
s_rec_b:           byte " B="
s_rec_g:           byte " g="
s_rec_vol:         byte " vol="
s_rec_size:        byte " size=("
s_sync_pre:        byte "sync: rev=r"
s_sync_ren:        byte " render=r"
s_sync_exp:        byte " export=r"
s_sync_stale:      byte "(stale)"
s_lint_pre:        byte "lint: "
s_log_pre:         byte "{\"tool\":"
s_log_rev:         byte ",\"rev\":"
s_log_ok:          byte ",\"ok\":"
s_log_end:         byte "}\n"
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
s_lint_near_needle: byte "warning: near-miss"
s_lint_pfx_needle:  byte "lint:"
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
				// Reject u64 overflow AND UINT64_MAX (18446744073709551615 == store.ANY_BASE)
				movi @r0, 1844674407370955161
				if t0 >u r0 then
					r1 = 0
					break
				elseif t0 == r0 then
					if t1 >u 4 then
						r1 = 0
						break
					end
				end
				r0 = t0
				t0 <<= 3
				r0 <<= 1
				t0 += r0
				t0 += t1
				i += 1
			end
			if r1 == 0 then
				r0 = 0
			else
				r0 = t0
			end
		end
		ret
	end

// ---- Isolated Staged-Tx EvalSession Lifecycle (Zero Cross-Tx Aliasing / UAF / State Leak) ----

// _mcp_tx_sess_begin(arg0=*McpServer) -> ret0=REGI_OK | REGI_ERR_OOM
// Initializes work_base + McpScratch.tx_sess and clones committed unit_scale, EvalVars, and EvalMacros from srv.sess.
align 4
_mcp_tx_sess_begin:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vc: u64, ncap: u64, nsz: u64, np: u64, rc: i64), align 16
			let srv @ abi.s0, txs @ abi.s1, base_s @ abi.s2, smt @ abi.s3, dmt @ abi.s4
			srv = a0
			txs = mem64[srv + McpServer.work_base]
			movi @t0, McpScratch.tx_sess
			txs += t0
			base_s = srv
			base_s += McpServer.sess

			a0 = txs
			a1 = srv
			movi @a2, 4096
			invoke ev.session_init
			if r0 ~= 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				t0 = abi0.REGI_OK
				mem64[stack + frame.rc] = t0

				// 1. Copy active unit_scale
				t0 = mem64[base_s + ev.EvalSession.unit_scale]
				mem64[txs + ev.EvalSession.unit_scale] = t0

				// 2. Clone committed scalar EvalVars into txs
				t0 = mem32[base_s + ev.EvalSession.var_count]
				mem64[stack + frame.vc] = t0
				if t0 >u 0 then
					t1 = mem64[txs + ev.EvalSession.var_cap]
					if t0 >u t1 then
						if t1 == 0 then
							t1 = ev.EVAL_INIT_VARS
						end
						while t1 <u t0 do
							t1 <<= 1
						end
						mem64[stack + frame.ncap] = t1
						// nsz = align4096(ncap * 48)
						a0 = t1
						a0 <<= 5
						t1 <<= 4
						a0 += t1
						movi @t1, 4095
						a0 += t1
						movi @t1, 0xFFFFFFFFFFFFF000
						a0 &= t1
						mem64[stack + frame.nsz] = a0
						invoke vm.alloc_rw
						if r0 == 0 then
							t0 = abi0.REGI_ERR_OOM
							mem64[stack + frame.rc] = t0
						else
							mem64[stack + frame.np] = r0
							a0 = mem64[txs + ev.EvalSession.vars_ptr]
							a1 = mem64[txs + ev.EvalSession.vars_map_sz]
							if a0 ~= 0 then
								if a1 ~= 0 then
									invoke vm.free
								end
							end
							t0 = mem64[stack + frame.np]
							mem64[txs + ev.EvalSession.vars_ptr] = t0
							t0 = mem64[stack + frame.ncap]
							mem64[txs + ev.EvalSession.var_cap] = t0
							t0 = mem64[stack + frame.nsz]
							mem64[txs + ev.EvalSession.vars_map_sz] = t0
						end
					end

					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						t0 = mem64[stack + frame.vc]
						a2 = t0
						a2 <<= 5
						t1 = t0
						t1 <<= 4
						a2 += t1
						a0 = mem64[txs + ev.EvalSession.vars_ptr]
						a1 = mem64[base_s + ev.EvalSession.vars_ptr]
						invoke mem.copy
						t0 = mem64[stack + frame.vc]
						mem32[txs + ev.EvalSession.var_count] = t0:32
					end
				end

				// 3. Deep-clone committed EvalMacroTable if any def macros exist
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					smt = mem64[base_s + ev.EvalSession.macros_ptr]
					if smt ~= 0 then
						t0 = mem64[smt + ev.EvalMacroTable.count]
						if t0 >u 0 then
							movi @a0, 4096
							invoke vm.alloc_rw
							if r0 == 0 then
								t0 = abi0.REGI_ERR_OOM
								mem64[stack + frame.rc] = t0
							else
								dmt = r0
								mem64[txs + ev.EvalSession.macros_ptr] = dmt
								a0 = mem64[smt + ev.EvalMacroTable.entries_msz]
								invoke vm.alloc_rw
								if r0 == 0 then
									t0 = abi0.REGI_ERR_OOM
									mem64[stack + frame.rc] = t0
								else
									mem64[dmt + ev.EvalMacroTable.entries_ptr] = r0
									t0 = mem64[smt + ev.EvalMacroTable.entries_cap]
									mem64[dmt + ev.EvalMacroTable.entries_cap] = t0
									t0 = mem64[smt + ev.EvalMacroTable.entries_msz]
									mem64[dmt + ev.EvalMacroTable.entries_msz] = t0
									t0 = mem64[smt + ev.EvalMacroTable.count]
									mem64[dmt + ev.EvalMacroTable.count] = t0
									a0 := r0
									a1 = mem64[smt + ev.EvalMacroTable.entries_ptr]
									a2 = t0
									movi @t1, ev.EvalMacro.SIZE
									a2 *= t1
									invoke mem.copy

									a0 = mem64[smt + ev.EvalMacroTable.arena_cap]
									invoke vm.alloc_rw
									if r0 == 0 then
										t0 = abi0.REGI_ERR_OOM
										mem64[stack + frame.rc] = t0
									else
										mem64[dmt + ev.EvalMacroTable.arena_ptr] = r0
										t0 = mem64[smt + ev.EvalMacroTable.arena_cap]
										mem64[dmt + ev.EvalMacroTable.arena_cap] = t0
										t0 = mem64[smt + ev.EvalMacroTable.arena_used]
										mem64[dmt + ev.EvalMacroTable.arena_used] = t0
										if t0 >u 0 then
											a0 := r0
											a1 = mem64[smt + ev.EvalMacroTable.arena_ptr]
											a2 = t0
											invoke mem.copy
										end
									end
								end
							end
						end
					end
				end

				// 4. Deep-clone committed EvalSceneMeta if present on base_s
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = base_s
					invoke ev.get_scene_meta
					if r0 ~= 0 then
						mem64[stack + frame.np] = r0
						dmt = mem64[txs + ev.EvalSession.macros_ptr]
						if dmt == 0 then
							movi @a0, 4096
							invoke vm.alloc_rw
							if r0 == 0 then
								t0 = abi0.REGI_ERR_OOM
								mem64[stack + frame.rc] = t0
							else
								dmt = r0
								mem64[txs + ev.EvalSession.macros_ptr] = dmt
							end
						end
						t0 = mem64[stack + frame.rc]
						if t0 == 0 then
							movi @a0, ev.EVAL_SCENE_META_SZ
							invoke vm.alloc_rw
							if r0 == 0 then
								t0 = abi0.REGI_ERR_OOM
								mem64[stack + frame.rc] = t0
							else
								mem64[dmt + ev.MACRO_SCENE_META_OFF] = r0
								a0 := r0
								a1 = mem64[stack + frame.np]
								movi @a2, ev.EvalSceneMeta.SIZE
								invoke mem.copy
							end
						end
					end
				end

				t0 = mem64[stack + frame.rc]
				if t0 ~= 0 then
					a0 = txs
					invoke ev.session_destroy
					a0 = txs
					a1 = ev.EvalSession.SIZE
					invoke mem.zero
				end
				r0 = mem64[stack + frame.rc]
			end
		end
		ret
	end

// _mcp_tx_sess_abort(arg0=*McpServer)
// Safely destroys isolated tx_sess without touching srv.sess or any MeshExtra shared with srv.sess.
align 4
_mcp_tx_sess_abort:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let srv @ abi.s0, txs @ abi.s1, base_s @ abi.s2, i @ abi.s3, j @ abi.s4
			srv = a0
			txs = mem64[srv + McpServer.work_base]
			movi @t0, McpScratch.tx_sess
			txs += t0
			base_s = srv
			base_s += McpServer.sess

			// Clear name_off on any tx_sess EditMesh sharing a MeshExtra* with a live srv.sess EditMesh
			a0 = mem64[txs + ev.EvalSession.alloc_ptr]
			a1 = mem64[base_s + ev.EvalSession.alloc_ptr]
			if a0 ~= 0 then
				if a1 ~= 0 then
					i = 0
					t1 = mem32[txs + ev.EvalSession.alloc_count]
					while i <u t1 do
						t0 = i
						t0 <<= 3
						a0 = mem64[txs + ev.EvalSession.alloc_ptr]
						a0 = mem64[a0 + t0]
						if a0 ~= 0 then
							t0 = mem32[a0 + abi0.EditMesh.flags]
							t0 &= abi0.MESH_FLAG_HAS_EXTRA
							if t0 ~= 0 then
								a1 = mem64[a0 + abi0.EditMesh.name_off]
								if a1 ~= 0 then
									j = 0
									t1 = mem32[base_s + ev.EvalSession.alloc_count]
									while j <u t1 do
										t0 = j
										t0 <<= 3
										t1 = mem64[base_s + ev.EvalSession.alloc_ptr]
										t0 = mem64[t1 + t0]
										if t0 ~= 0 then
											t0 = mem64[t0 + abi0.EditMesh.name_off]
											if t0 == a1 then
												t0 = 0
												mem64[a0 + abi0.EditMesh.name_off] = t0
												break
											end
										end
										j += 1
										t1 = mem32[base_s + ev.EvalSession.alloc_count]
									end
								end
							end
						end
						i += 1
						t1 = mem32[txs + ev.EvalSession.alloc_count]
					end
				end
			end

			a0 = txs
			invoke ev.session_destroy
			a0 = txs
			a1 = ev.EvalSession.SIZE
			invoke mem.zero
		end
		ret
	end

// _mcp_tx_sess_commit(arg0=*McpServer)
// Transfers committed tx_sess unit_scale, vars, macros, MeshChunks, and live EditMesh* entries into srv.sess.
align 4
_mcp_tx_sess_commit:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(need: u64, ncap: u64, np: u64), align 16
			let srv @ abi.s0, txs @ abi.s1, base_s @ abi.s2, p @ abi.s3, tc @ abi.s4
			srv = a0
			txs = mem64[srv + McpServer.work_base]
			movi @t0, McpScratch.tx_sess
			txs += t0
			base_s = srv
			base_s += McpServer.sess

			// 1. Transfer unit_scale
			t0 = mem64[txs + ev.EvalSession.unit_scale]
			mem64[base_s + ev.EvalSession.unit_scale] = t0

			// 2. Transfer authoritative EvalVars table from txs -> base_s
			a0 = mem64[base_s + ev.EvalSession.vars_ptr]
			a1 = mem64[base_s + ev.EvalSession.vars_map_sz]
			if a0 ~= 0 then
				if a1 ~= 0 then
					invoke vm.free
				end
			end
			t0 = mem64[txs + ev.EvalSession.vars_ptr]
			mem64[base_s + ev.EvalSession.vars_ptr] = t0
			t0 = mem64[txs + ev.EvalSession.var_cap]
			mem64[base_s + ev.EvalSession.var_cap] = t0
			t0 = mem64[txs + ev.EvalSession.vars_map_sz]
			mem64[base_s + ev.EvalSession.vars_map_sz] = t0
			t0 = mem32[txs + ev.EvalSession.var_count]
			mem32[base_s + ev.EvalSession.var_count] = t0:32
			t0 = 0
			mem64[txs + ev.EvalSession.vars_ptr] = t0
			mem64[txs + ev.EvalSession.var_cap] = t0
			mem64[txs + ev.EvalSession.vars_map_sz] = t0
			mem32[txs + ev.EvalSession.var_count] = t0:32

			// 3. Transfer EvalMacroTable if txs owns one
			t0 = mem64[txs + ev.EvalSession.macros_ptr]
			if t0 ~= 0 then
				p = mem64[base_s + ev.EvalSession.macros_ptr]
				if p ~= 0 then
					a0 = mem64[p + ev.EvalMacroTable.entries_ptr]
					a1 = mem64[p + ev.EvalMacroTable.entries_msz]
					if a0 ~= 0 then
						if a1 ~= 0 then
							invoke vm.free
						end
					end
					a0 = mem64[p + ev.EvalMacroTable.arena_ptr]
					a1 = mem64[p + ev.EvalMacroTable.arena_cap]
					if a0 ~= 0 then
						if a1 ~= 0 then
							invoke vm.free
						end
					end
					a0 = mem64[p + ev.MACRO_SNAP_PTR_OFF]
					a1 = mem64[p + ev.MACRO_SNAP_SZ_OFF]
					if a0 ~= 0 then
						if a1 ~= 0 then
							invoke vm.free
						end
					end
					a0 = mem64[p + ev.MACRO_SCENE_META_OFF]
					if a0 ~= 0 then
						movi @a1, ev.EVAL_SCENE_META_SZ
						invoke vm.free
					end
					a0 = mem64[p + ev.MACRO_SCENE_SNAP_OFF]
					if a0 ~= 0 then
						movi @a1, ev.EVAL_SCENE_META_SZ
						invoke vm.free
					end
					a0 = p
					movi @a1, 4096
					invoke vm.free
				end
				t0 = mem64[txs + ev.EvalSession.macros_ptr]
				mem64[base_s + ev.EvalSession.macros_ptr] = t0
				t0 = 0
				mem64[txs + ev.EvalSession.macros_ptr] = t0
			end

			// 4. Splice txs.mesh_head chunk list onto base_s.mesh_head
			p = mem64[txs + ev.EvalSession.mesh_head]
			if p ~= 0 then
				t0 = mem64[p]
				while t0 ~= 0 do
					p = t0
					t0 = mem64[p]
				end
				t0 = mem64[base_s + ev.EvalSession.mesh_head]
				mem64[p] = t0
				t0 = mem64[txs + ev.EvalSession.mesh_head]
				mem64[base_s + ev.EvalSession.mesh_head] = t0
				t0 = 0
				mem64[txs + ev.EvalSession.mesh_head] = t0
			end

			// 5. Splice txs.mesh_free_head intrusive free-list onto base_s.mesh_free_head
			p = mem64[txs + ev.EvalSession.mesh_free_head]
			if p ~= 0 then
				t0 = mem64[p]
				while t0 ~= 0 do
					p = t0
					t0 = mem64[p]
				end
				t0 = mem64[base_s + ev.EvalSession.mesh_free_head]
				mem64[p] = t0
				t0 = mem64[txs + ev.EvalSession.mesh_free_head]
				mem64[base_s + ev.EvalSession.mesh_free_head] = t0
				t0 = 0
				mem64[txs + ev.EvalSession.mesh_free_head] = t0
			end

			// 6. Append txs.alloc_ptr[0..tc] into base_s.alloc_ptr (grow 2x if needed)
			tc = mem32[txs + ev.EvalSession.alloc_count]
			if tc >u 0 then
				p = mem32[base_s + ev.EvalSession.alloc_count]
				t0 = p
				t0 += tc
				mem64[stack + frame.need] = t0
				t1 = mem64[base_s + ev.EvalSession.alloc_cap]
				if t0 >u t1 then
					if t1 == 0 then
						t1 = ev.EVAL_ALLOC_INIT_CAP
					end
					while t1 <u t0 do
						t1 <<= 1
					end
					mem64[stack + frame.ncap] = t1
					a0 = t1
					a0 <<= 3
					invoke vm.alloc_rw
					if r0 ~= 0 then
						mem64[stack + frame.np] = r0
						if p >u 0 then
							a0 := r0
							a1 = mem64[base_s + ev.EvalSession.alloc_ptr]
							a2 = p
							a2 <<= 3
							invoke mem.copy
						end
						a0 = mem64[base_s + ev.EvalSession.alloc_ptr]
						a1 = mem64[base_s + ev.EvalSession.alloc_cap]
						a1 <<= 3
						if a0 ~= 0 then
							if a1 ~= 0 then
								invoke vm.free
							end
						end
						t0 = mem64[stack + frame.np]
						mem64[base_s + ev.EvalSession.alloc_ptr] = t0
						t0 = mem64[stack + frame.ncap]
						mem64[base_s + ev.EvalSession.alloc_cap] = t0
					end
				end

				t0 = mem64[stack + frame.need]
				t1 = mem64[base_s + ev.EvalSession.alloc_cap]
				if t0 <=u t1 then
					a0 = p
					a0 <<= 3
					t0 = mem64[base_s + ev.EvalSession.alloc_ptr]
					a0 += t0
					a1 = mem64[txs + ev.EvalSession.alloc_ptr]
					a2 = tc
					a2 <<= 3
					invoke mem.copy
					t0 = mem64[stack + frame.need]
					mem32[base_s + ev.EvalSession.alloc_count] = t0:32
				end
				t0 = 0
				mem32[txs + ev.EvalSession.alloc_count] = t0:32
			end

			// 7. Destroy remaining empty tx_sess shell (locals_ptr, alloc_ptr, snap_ptr)
			a0 = txs
			invoke ev.session_destroy
			a0 = txs
			a1 = ev.EvalSession.SIZE
			invoke mem.zero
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

// ---- Lazy 512x512 StudioFb Initializer (avoids 5 MiB alloc on non-render CLI/MCP calls) ----
// _mcp_ensure_fb(arg0=*McpServer) -> ret0=*StudioFb | 0 (OOM)
align 4
_mcp_ensure_fb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, align 16
			let fbp @ abi.s0
			fbp = a0
			fbp += McpServer.fb
			a0 = mem64[fbp + studio.Framebuffer.map_base]
			if a0 ~= 0 then
				r0 = fbp
			else
				a0 = fbp
				movi @a1, 512
				movi @a2, 512
				invoke studio.fb_init
				if r0 == 0 then
					r0 = fbp
				else
					r0 = 0
				end
			end
		end
		ret
	end

// ---- Helper: Handle inspect(query: "project <Part>" | "project_script <Part>") ----
// _mcp_inspect_project(arg0=rev_ptr, arg1=q_ptr, arg2=q_len, arg3=*ByteBuf tbb) -> ret0=0(unhandled), 1(ok), 2(err)
align 4
_mcp_inspect_project:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(od: u8[48], h64: u8[64], fmt_v: u64, off_v: u64), align 16
			let revp @ abi.s0, qp @ abi.s1, ql @ abi.s2, tbb @ abi.s3
			revp = a0
			qp = a1
			ql = a2
			tbb = a3

			t0 = 0
			mem64[stack + frame.off_v] = t0
			mem64[stack + frame.fmt_v] = t0

			if ql >u 15 then
				a0 = qp
				addr @a1, s_q_proj_scr
				a2 = 15
				invoke mem.eq
				if r0 ~= 0 then
					t0 = 15
					mem64[stack + frame.off_v] = t0
					t0 = 1
					mem64[stack + frame.fmt_v] = t0
				end
			end

			t0 = mem64[stack + frame.off_v]
			if t0 == 0 then
				if ql >u 8 then
					a0 = qp
					addr @a1, s_q_project
					a2 = 8
					invoke mem.eq
					if r0 ~= 0 then
						t0 = 8
						mem64[stack + frame.off_v] = t0
					end
				end
			end

			t0 = mem64[stack + frame.off_v]
			if t0 == 0 then
				r0 = 0
			else
				// Advance past prefix and trim leading ASCII spaces
				qp += t0
				ql -= t0
				while ql >u 0 do
					t1 = mem8[qp]
					if t1 ~= 32 then
						break
					end
					qp += 1
					ql -= 1
				end

				addr_stack @t0, frame.od
				mem64[t0 + proj.ProjectOpenDesc.rev] = revp
				mem64[t0 + proj.ProjectOpenDesc.target_ptr] = qp
				mem64[t0 + proj.ProjectOpenDesc.target_len] = ql
				t1 = mem64[stack + frame.fmt_v]
				mem32[t0 + proj.ProjectOpenDesc.format] = t1:32
				t1 = 0
				mem32[t0 + proj.ProjectOpenDesc._pad] = t1:32
				mem64[t0 + proj.ProjectOpenDesc.out_bb] = tbb
				addr_stack @t1, frame.h64
				mem64[t0 + proj.ProjectOpenDesc.out_hash64] = t1

				a0 = t0
				invoke proj.project_open
				if r0 == abi0.REGI_OK then
					r0 = 1
				else
					r0 = 2
				end
			end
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
				if r1 == 0 then
					a0 = tptr
					a1 = tlen
					addr @a2, s_lint_near_needle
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
					invoke pev.bus_emit
				end
			end
		end
		ret
	end

// ---- Helper: Parse optional "view" & "size" arguments into McpServer ----
// _mcp_parse_view_size(arg0=*McpServer, arg1=*JsonDoc, arg2=args_tok)
align 4
_mcp_parse_view_size:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let srv @ abi.s0, docp @ abi.s1, args_tok @ abi.s2, vtok @ abi.s3
			srv = a0
			docp = a1
			args_tok = a2

			t0 = ReqView.AUTO
			mem32[srv + McpServer.req_view] = t0:32
			t0 = 0
			mem32[srv + McpServer.req_size] = t0:32

			if args_tok >=s 0 then
				a0 = docp
				a1 = args_tok
				addr @a2, s_k_view
				invoke js.object_get
				if r0 >=s 0 then
					vtok = r0
					a0 = docp
					a1 = vtok
					addr @a2, s_v_quad
					invoke js.token_equals
					if r0 ~= 0 then
						t0 = ReqView.QUAD
						mem32[srv + McpServer.req_view] = t0:32
					else
						a0 = docp
						a1 = vtok
						addr @a2, s_v_iso
						invoke js.token_equals
						if r0 ~= 0 then
							t0 = ReqView.ISO
							mem32[srv + McpServer.req_view] = t0:32
						else
							a0 = docp
							a1 = vtok
							addr @a2, s_v_front
							invoke js.token_equals
							if r0 ~= 0 then
								t0 = ReqView.FRONT
								mem32[srv + McpServer.req_view] = t0:32
							else
								a0 = docp
								a1 = vtok
								addr @a2, s_v_back
								invoke js.token_equals
								if r0 ~= 0 then
									t0 = ReqView.BACK
									mem32[srv + McpServer.req_view] = t0:32
								else
									a0 = docp
									a1 = vtok
									addr @a2, s_v_right
									invoke js.token_equals
									if r0 ~= 0 then
										t0 = ReqView.RIGHT
										mem32[srv + McpServer.req_view] = t0:32
									else
										a0 = docp
										a1 = vtok
										addr @a2, s_v_left
										invoke js.token_equals
										if r0 ~= 0 then
											t0 = ReqView.LEFT
											mem32[srv + McpServer.req_view] = t0:32
										else
											a0 = docp
											a1 = vtok
											addr @a2, s_v_top
											invoke js.token_equals
											if r0 ~= 0 then
												t0 = ReqView.TOP
												mem32[srv + McpServer.req_view] = t0:32
											else
												a0 = docp
												a1 = vtok
												addr @a2, s_v_bifrost
												invoke js.token_equals
												if r0 ~= 0 then
													t0 = ReqView.BIFROST
													mem32[srv + McpServer.req_view] = t0:32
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
				a1 = args_tok
				addr @a2, s_k_size
				invoke js.object_get
				if r0 >=s 0 then
					a1 = r0
					a0 = docp
					invoke js.as_u32
					if r0 ~= 0 then
						if r1 <u 64 then
							r1 = 64
						elseif r1 >u 2048 then
							r1 = 2048
						end
						mem32[srv + McpServer.req_size] = r1:32
					end
				end
			end
		end
		ret
	end

// ---- Helper: Render single orthographic camera at arbitrary yaw (for back / left views) ----
// _mcp_render_angle_png(arg0=*studio.Framebuffer, arg1=**EditMesh, arg2=mcnt, arg3=yaw_f64) -> (ret0=png_len, ret1=status)
align 4
_mcp_render_angle_png:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(scene_inv: u8[96], tmp_inv: u8[96], cam: u8[112], qcam: u8[64], vp: u8[16], yaw_v: u64, has_any: u64), align 16
			let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, i @ abi.s3, sinv @ abi.s4
			fb = a0
			arr = a1
			cnt = a2
			mem64[stack + frame.yaw_v] = a3
			addr_stack @sinv, frame.scene_inv

			a0 = fb
			invoke studio.clear

			a0 = sinv
			a1 = abi0.MeshInvariants.SIZE
			invoke mem.zero

			t0 = 0
			mem64[stack + frame.has_any] = t0
			i = 0
			while i <u cnt do
				t0 = i
				t0 <<= 3
				a0 = mem64[arr + t0]
				if a0 ~= 0 then
					t1 = mem32[a0 + abi0.EditMesh.vert_count]
					if t1 >u 0 then
						addr_stack @a1, frame.tmp_inv
						invoke em.compute_invariants
						t0 = mem64[stack + frame.has_any]
						if t0 == 0 then
							a0 = sinv
							addr_stack @a1, frame.tmp_inv
							a2 = 48
							invoke mem.copy
							t0 = 1
							mem64[stack + frame.has_any] = t0
						else
							a0 = mem64[sinv + abi0.MeshInvariants.bbox_min_x]
							a1 = mem64[stack + frame.tmp_inv + abi0.MeshInvariants.bbox_min_x]
							invoke fm.min
							mem64[sinv + abi0.MeshInvariants.bbox_min_x] = r0

							a0 = mem64[sinv + abi0.MeshInvariants.bbox_min_y]
							a1 = mem64[stack + frame.tmp_inv + abi0.MeshInvariants.bbox_min_y]
							invoke fm.min
							mem64[sinv + abi0.MeshInvariants.bbox_min_y] = r0

							a0 = mem64[sinv + abi0.MeshInvariants.bbox_min_z]
							a1 = mem64[stack + frame.tmp_inv + abi0.MeshInvariants.bbox_min_z]
							invoke fm.min
							mem64[sinv + abi0.MeshInvariants.bbox_min_z] = r0

							a0 = mem64[sinv + abi0.MeshInvariants.bbox_max_x]
							a1 = mem64[stack + frame.tmp_inv + abi0.MeshInvariants.bbox_max_x]
							invoke fm.max
							mem64[sinv + abi0.MeshInvariants.bbox_max_x] = r0

							a0 = mem64[sinv + abi0.MeshInvariants.bbox_max_y]
							a1 = mem64[stack + frame.tmp_inv + abi0.MeshInvariants.bbox_max_y]
							invoke fm.max
							mem64[sinv + abi0.MeshInvariants.bbox_max_y] = r0

							a0 = mem64[sinv + abi0.MeshInvariants.bbox_max_z]
							a1 = mem64[stack + frame.tmp_inv + abi0.MeshInvariants.bbox_max_z]
							invoke fm.max
							mem64[sinv + abi0.MeshInvariants.bbox_max_z] = r0
						end
					end
				end
				i += 1
			end

			t0 = mem64[stack + frame.has_any]
			if t0 == 0 then
				movi @t0, F64_NEG_ONE
				movi @t1, F64_ONE
				mem64[sinv + abi0.MeshInvariants.bbox_min_x] = t0
				mem64[sinv + abi0.MeshInvariants.bbox_min_y] = t0
				mem64[sinv + abi0.MeshInvariants.bbox_min_z] = t0
				mem64[sinv + abi0.MeshInvariants.bbox_max_x] = t1
				mem64[sinv + abi0.MeshInvariants.bbox_max_y] = t1
				mem64[sinv + abi0.MeshInvariants.bbox_max_z] = t1
			end

			addr_stack @a0, frame.qcam
			a1 = studio.QuadCam.SIZE
			invoke mem.zero
			addr_stack @t0, frame.qcam
			t1 = mem64[stack + frame.yaw_v]
			mem64[t0 + studio.QuadCam.yaw] = t1
			movi @t1, F64_ONE
			mem64[t0 + studio.QuadCam.zoom] = t1

			addr_stack @a0, frame.cam
			a1 = sinv
			a2 = mem32[fb + studio.Framebuffer.width]
			t0 = mem32[fb + studio.Framebuffer.height]
			if t0 <u a2 then
				a2 = t0
			end
			addr_stack @a3, frame.qcam
			invoke studio.cam_from_quad

			addr_stack @t0, frame.vp
			t1 = 0
			mem32[t0 + 0] = t1:32
			mem32[t0 + 4] = t1:32
			t1 = mem32[fb + studio.Framebuffer.width]
			mem32[t0 + 8] = t1:32
			t1 = mem32[fb + studio.Framebuffer.height]
			mem32[t0 + 12] = t1:32

			i = 0
			while i <u cnt do
				t0 = i
				t0 <<= 3
				a0 = fb
				a1 = mem64[arr + t0]
				addr_stack @a2, frame.cam
				addr_stack @a3, frame.vp
				invoke studio.draw_mesh_viewport
				i += 1
			end

			a0 = fb
			invoke studio.edge_pass

			a4 = mem64[fb + studio.Framebuffer.png_cap]
			if a4 == 0 then
				r0 = 0
				r1 = abi0.REGI_OK
			else
				a0 = mem64[fb + studio.Framebuffer.rgba]
				a1 = mem32[fb + studio.Framebuffer.width]
				a2 = mem32[fb + studio.Framebuffer.height]
				a3 = mem64[fb + studio.Framebuffer.png_out]
				a5 = fb
				a5 += studio.Framebuffer.png_scratch
				invoke studio.encode_png_rgba8
				if r1 == 0 then
					r0 = 0
					r1 = abi0.REGI_ERR_IO
				else
					r1 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ---- Helper: Diff two Revisions -> emit +Name / ~Name / -Name lines ----
// _mcp_diff_revisions(arg0=*Revision old_rev, arg1=*Revision new_rev, arg2=*ByteBuf tbb)
align 4
_mcp_diff_revisions:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(i0: u64, i1: u64), align 16
			let old_rev @ abi.s0, new_rev @ abi.s1, tbb @ abi.s2, leaf @ abi.s3, rec @ abi.s4
			old_rev = a0
			new_rev = a1
			tbb = a2

			// Pass 1: Walk new_rev for added (+Name) and modified (~Name) records
			if new_rev ~= 0 then
				t0 = mem64[new_rev + abi0.Revision.root_trie_ptr]
				if t0 ~= 0 then
					t0 = 0
					mem64[stack + frame.i0] = t0
					while t0 <u 64 do
						t1 = t0
						t1 <<= 3
						a0 = mem64[new_rev + abi0.Revision.root_trie_ptr]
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
									if old_rev ~= 0 then
										a0 = old_rev
										a1 = rec
										a1 += store.RecordChunk.name
										a2 = mem32[rec + store.RecordChunk.name_len]
										invoke store.find_by_name
									else
										r0 = 0
									end
									if r0 == 0 then
										a0 = tbb
										a1 = 10
										invoke bb.push_u8
										a0 = tbb
										a1 = '+'
										invoke bb.push_u8
										a0 = tbb
										a1 = rec
										a1 += store.RecordChunk.name
										a2 = mem32[rec + store.RecordChunk.name_len]
										invoke bb.push_bytes
									else
										// Compare geo_hash (16B) + mat_hash (16B) contiguously (32 bytes)
										a0 := r0
										a0 += store.RecordChunk.rec + abi0.Record.geo_hash
										a1 = rec
										a1 += store.RecordChunk.rec + abi0.Record.geo_hash
										a2 = 32
										invoke mem.eq
										if r0 == 0 then
											a0 = tbb
											a1 = 10
											invoke bb.push_u8
											a0 = tbb
											a1 = '~'
											invoke bb.push_u8
											a0 = tbb
											a1 = rec
											a1 += store.RecordChunk.name
											a2 = mem32[rec + store.RecordChunk.name_len]
											invoke bb.push_bytes
										end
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
			end

			// Pass 2: Walk old_rev for removed (-Name) records
			if old_rev ~= 0 then
				t0 = mem64[old_rev + abi0.Revision.root_trie_ptr]
				if t0 ~= 0 then
					t0 = 0
					mem64[stack + frame.i0] = t0
					while t0 <u 64 do
						t1 = t0
						t1 <<= 3
						a0 = mem64[old_rev + abi0.Revision.root_trie_ptr]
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
									if new_rev ~= 0 then
										a0 = new_rev
										a1 = rec
										a1 += store.RecordChunk.name
										a2 = mem32[rec + store.RecordChunk.name_len]
										invoke store.find_by_name
									else
										r0 = 0
									end
									if r0 == 0 then
										a0 = tbb
										a1 = 10
										invoke bb.push_u8
										a0 = tbb
										a1 = '-'
										invoke bb.push_u8
										a0 = tbb
										a1 = rec
										a1 += store.RecordChunk.name
										a2 = mem32[rec + store.RecordChunk.name_len]
										invoke bb.push_bytes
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
			end
		end
		ret
	end

// ---- Helper: Auto-lint critique after mutating eval (0 bytes emitted when clean!) ----
// _mcp_auto_lint(arg0=*McpServer, arg1=*Revision, arg2=*ByteBuf tbb)
align 4
_mcp_auto_lint:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(lbb: u8[32], lptr: u64, llen: u64, pos: u64, line_s: u64, line_l: u64), align 16
			let srv @ abi.s0, rev @ abi.s1, tbb @ abi.s2, lbbp @ abi.s3, cur @ abi.s4
			srv = a0
			rev = a1
			tbb = a2
			addr_stack @lbbp, frame.lbb

			// Fast pre-check: skip redundant observe_revision if script already emitted lint: or warning: near-miss
			a0 = tbb
			invoke bb.len
			cur = r0
			r1 = 0
			if cur >u 0 then
				a0 = tbb
				invoke bb.data
				a0 := r0
				a1 = cur
				addr @a2, s_lint_pfx_needle
				a3 = 5
				invoke strings.find_substr
				if r1 == 0 then
					a0 = tbb
					invoke bb.data
					a0 := r0
					a1 = cur
					addr @a2, s_lint_near_needle
					a3 = 18
					invoke strings.find_substr
				end
			end
			if r1 ~= 0 then
				t0 = 0
				mem64[stack + frame.llen] = t0
			else
				// Run full topology + contact lint into McpScratch.exp (free before out[])
				a0 = lbbp
				a1 = mem64[srv + McpServer.work_base]
				movi @t0, McpScratch.exp
				a1 += t0
				movi @a2, EXP_CAP
				invoke bb.init

				a0 = rev
				a1 = lbbp
				a2 = 1
				invoke ev.observe_revision

				a0 = lbbp
				invoke bb.len
				mem64[stack + frame.llen] = r0
			end
			r0 = mem64[stack + frame.llen]
			if r0 >u 0 then
				a0 = lbbp
				invoke bb.data
				mem64[stack + frame.lptr] = r0

				// Fast check: any lint FAIL, overlapping contact, or near-miss warning?
				a0 := r0
				a1 = mem64[stack + frame.llen]
				addr @a2, s_lint_fail_needle
				a3 = 10
				invoke strings.find_substr
				if r1 == 0 then
					a0 = mem64[stack + frame.lptr]
					a1 = mem64[stack + frame.llen]
					addr @a2, s_lint_over_needle
					a3 = 18
					invoke strings.find_substr
				end
				if r1 == 0 then
					a0 = mem64[stack + frame.lptr]
					a1 = mem64[stack + frame.llen]
					addr @a2, s_lint_near_needle
					a3 = 18
					invoke strings.find_substr
				end
				if r1 ~= 0 then
					// Do not duplicate if user's script already emitted a lint: or warning: near-miss section
					a0 = tbb
					invoke bb.len
					cur = r0
					r1 = 0
					if cur >u 0 then
						a0 = tbb
						invoke bb.data
						a0 := r0
						a1 = cur
						addr @a2, s_lint_pfx_needle
						a3 = 5
						invoke strings.find_substr
						if r1 == 0 then
							a0 = tbb
							invoke bb.data
							a0 := r0
							a1 = cur
							addr @a2, s_lint_near_needle
							a3 = 18
							invoke strings.find_substr
						end
					end
					if r1 == 0 then
						// Scan lint_bb line by line and append concise lint: warnings
						t0 = 0
						mem64[stack + frame.pos] = t0
						t1 = mem64[stack + frame.llen]
						while t0 <u t1 do
							mem64[stack + frame.line_s] = t0
							cur = mem64[stack + frame.lptr]
							while t0 <u t1 do
								a0 = mem8[cur + t0]
								if a0 == 10 then
									break
								end
								t0 += 1
							end
							a1 = mem64[stack + frame.line_s]
							a2 = t0
							a2 -= a1
							mem64[stack + frame.line_l] = a2
							if t0 <u t1 then
								t0 += 1
							end
							mem64[stack + frame.pos] = t0

							if a2 >u 0 then
								a0 = cur
								a0 += a1
								a1 = a2
								addr @a2, s_lint_fail_needle
								a3 = 10
								invoke strings.find_substr
								if r1 == 0 then
									a0 = mem64[stack + frame.lptr]
									t0 = mem64[stack + frame.line_s]
									a0 += t0
									a1 = mem64[stack + frame.line_l]
									addr @a2, s_lint_over_needle
									a3 = 18
									invoke strings.find_substr
								end
								if r1 == 0 then
									a0 = mem64[stack + frame.lptr]
									t0 = mem64[stack + frame.line_s]
									a0 += t0
									a1 = mem64[stack + frame.line_l]
									addr @a2, s_lint_near_needle
									a3 = 18
									invoke strings.find_substr
								end
								if r1 ~= 0 then
									// Ensure trailing newline in tbb before appending warning
									a0 = tbb
									invoke bb.len
									if r0 >u 0 then
										t0 = r0
										a0 = tbb
										invoke bb.data
										t0 -= 1
										a1 = mem8[r0 + t0]
										if a1 ~= 10 then
											a0 = tbb
											a1 = 10
											invoke bb.push_u8
										end
									end
									// Prefix "lint: " unless line already starts with "lint:"
									a0 = mem64[stack + frame.lptr]
									t0 = mem64[stack + frame.line_s]
									a0 += t0
									a1 = mem64[stack + frame.line_l]
									if a1 >=u 5 then
										addr @a1, s_lint_pfx_needle
										a2 = 5
										invoke mem.eq
									else
										r0 = 0
									end
									if r0 == 0 then
										a0 = tbb
										addr @a1, s_lint_pre
										a2 = 6
										invoke bb.push_bytes
									end
									a0 = tbb
									a1 = mem64[stack + frame.lptr]
									t0 = mem64[stack + frame.line_s]
									a1 += t0
									a2 = mem64[stack + frame.line_l]
									invoke bb.push_bytes
									a0 = tbb
									a1 = 10
									invoke bb.push_u8
								end
							end
							t0 = mem64[stack + frame.pos]
							t1 = mem64[stack + frame.llen]
						end
					end
				end
			end
		end
		ret
	end

// ---- Helper: Append sync: staleness footer if prior render/export is stale (0 bytes when fresh!) ----
// _mcp_append_sync(arg0=*McpServer, arg1=rev_id, arg2=*ByteBuf tbb)
align 4
_mcp_append_sync:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let srv @ abi.s0, rid @ abi.s1, tbb @ abi.s2, r_stale @ abi.s3, e_stale @ abi.s4
			srv = a0
			rid = a1
			tbb = a2
			r_stale = 0
			e_stale = 0

			t0 = mem64[srv + McpServer.last_render_rev]
			if t0 >u 0 then
				if t0 <u rid then
					r_stale = 1
				end
			end
			t0 = mem64[srv + McpServer.last_export_rev]
			if t0 >u 0 then
				if t0 <u rid then
					e_stale = 1
				end
			end

			t0 = r_stale
			t0 |= e_stale
			if t0 ~= 0 then
				a0 = tbb
				invoke bb.len
				if r0 >u 0 then
					t0 = r0
					a0 = tbb
					invoke bb.data
					t0 -= 1
					t1 = mem8[r0 + t0]
					if t1 ~= 10 then
						a0 = tbb
						a1 = 10
						invoke bb.push_u8
					end
				end

				a0 = tbb
				addr @a1, s_sync_pre
				a2 = 11
				invoke bb.push_bytes
				a0 = tbb
				a1 = rid
				invoke bb.push_u64_dec

				if r_stale ~= 0 then
					a0 = tbb
					addr @a1, s_sync_ren
					a2 = 9
					invoke bb.push_bytes
					a0 = tbb
					a1 = mem64[srv + McpServer.last_render_rev]
					invoke bb.push_u64_dec
					a0 = tbb
					addr @a1, s_sync_stale
					a2 = 7
					invoke bb.push_bytes
				end

				if e_stale ~= 0 then
					a0 = tbb
					addr @a1, s_sync_exp
					a2 = 9
					invoke bb.push_bytes
					a0 = tbb
					a1 = mem64[srv + McpServer.last_export_rev]
					invoke bb.push_u64_dec
					a0 = tbb
					addr @a1, s_sync_stale
					a2 = 7
					invoke bb.push_bytes
				end

				a0 = tbb
				a1 = 10
				invoke bb.push_u8
			end
		end
		ret
	end

// ---- Helper: Append compact JSONL telemetry entry when --log is enabled ----
// _mcp_log_call(arg0=*McpServer, arg1=tool_ptr, arg2=tool_len, arg3=rev_id, arg4=ok_flag)
align 4
_mcp_log_call:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(jw: u8[32], buf: u8[256], ok_v: u64), align 16
			let srv @ abi.s0, tp @ abi.s1, tl @ abi.s2, rid @ abi.s3, jwp @ abi.s4
			srv = a0
			tp = a1
			tl = a2
			rid = a3
			mem64[stack + frame.ok_v] = a4

			t0 = mem32[srv + McpServer.log_fd]
			movi @t1, 0x80000000
			if t0 <u t1 then
				addr_stack @jwp, frame.jw
				a0 = jwp
				addr_stack @a1, frame.buf
				a2 = 256
				invoke js.writer_init

				a0 = jwp
				addr @a1, s_log_pre
				a2 = 8
				invoke js.writer_raw

				a0 = jwp
				a1 = tp
				a2 = tl
				if a1 == 0 then
					a2 = 0
				elseif a2 >u 64 then
					a2 = 64
				end
				invoke js.writer_string

				a0 = jwp
				addr @a1, s_log_rev
				a2 = 7
				invoke js.writer_raw

				a0 = jwp
				a1 = rid
				invoke js.writer_u64

				a0 = jwp
				addr @a1, s_log_ok
				a2 = 6
				invoke js.writer_raw

				a0 = jwp
				a1 = mem64[stack + frame.ok_v]
				invoke js.writer_bool

				a0 = jwp
				addr @a1, s_log_end
				a2 = 2
				invoke js.writer_raw

				a0 = mem32[srv + McpServer.log_fd]
				addr_stack @a1, frame.buf
				a2 = mem64[jwp + js.JsonWriter.len]
				invoke linux.write_all
			end
		end
		ret
	end

// ---- Lifecycle ----

// mcp_init(arg0=*McpServer, arg1=page_size) -> ret0=REGI_OK / error
align 4
init:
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
			mem32[srv + McpServer.log_fd] = a0:32

			// 1. Init Store
			a0 = srv
			a1 = pgsz
			invoke store.init
			if r0 ~= 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				// 2. Init EvalSession
				a0 = srv
				a0 += McpServer.sess
				a1 = srv
				a2 = pgsz
				invoke ev.session_init
				if r0 ~= 0 then
					a0 = srv
					invoke store.destroy
					r0 = abi0.REGI_ERR_OOM
				else
					// 3. StudioFb is lazily initialized on first PNG/QOI/EXR/HDR render via _mcp_ensure_fb!
					// 4. Allocate demand-paged scratch mmap (WORK_TOTAL)
					movi @a0, WORK_TOTAL
					invoke vm.alloc_rw
					if r0 == 0 then
						a0 = srv
						a0 += McpServer.sess
						invoke ev.session_destroy
						a0 = srv
						invoke store.destroy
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
							movi @a1, WORK_TOTAL
							invoke vm.free
							a0 = 0
							mem64[srv + McpServer.work_base] = a0
							a0 = srv
							a0 += McpServer.sess
							invoke ev.session_destroy
							a0 = srv
							invoke store.destroy
							r0 = abi0.REGI_ERR_IO
						else
							mem32[srv + McpServer.root_fd] = r0:32
							// 6. Intent WAL (.regigigas/intent.wal) is lazily opened on first write_jailed publish
							// 7. Init lock-free out-of-band PreviewBus (channels disabled until --preview/--preview-http)
							a0 = srv
							a0 += McpServer.bus
							invoke pev.bus_init
							r0 = abi0.REGI_OK
						end
					end
				end
			end
		end
		ret
	end

// mcp_set_log_path(arg0=*McpServer, arg1=path_ptr, arg2=path_len) -> ret0=REGI_OK / REGI_ERR_IO
align 4
set_log_path:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(pbuf: u8[3072]), align 16
			let srv @ abi.s0, pptr @ abi.s1, plen @ abi.s2
			srv = a0
			pptr = a1
			plen = a2

			t0 = 1
			if pptr == 0 then
				t0 = 0
			elseif plen == 0 then
				t0 = 0
			elseif plen >=u 3072 then
				t0 = 0
			else
				addr_stack @a0, frame.pbuf
				a1 = 0
				while a1 <u plen do
					t1 = mem8[pptr + a1]
					if t1 == 0 then
						t0 = 0
						break
					end
					mem8[a0 + a1] = t1
					a1 += 1
				end
				t1 = 0
				mem8[a0 + plen] = t1
			end

			if t0 == 0 then
				r0 = abi0.REGI_ERR_IO
			else
				a0 = sys.AT_FDCWD
				addr_stack @a1, frame.pbuf
				movi @a2, sys.O_WRONLY | sys.O_CREAT | sys.O_APPEND | sys.O_CLOEXEC
				a3 = 420                    // 0644
				invoke linux.openat
				if r0 <s 0 then
					r0 = abi0.REGI_ERR_IO
				else
					pptr = r0
					a0 = mem32[srv + McpServer.log_fd]
					movi @t0, 0xFFFFFFFF
					if a0 ~= t0 then
						if a0 >u 2 then
							movi @t1, 0x80000000
							if a0 <u t1 then
								invoke linux.close
							end
						end
					end
					mem32[srv + McpServer.log_fd] = pptr:32
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// mcp_destroy(arg0=*McpServer)
align 4
destroy:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, align 16
			let srv @ abi.s0
			srv = a0

			a0 = srv
			a0 += McpServer.bus
			invoke pev.bus_signal_stop
			a0 = srv
			a0 += McpServer.bus
			invoke pev.bus_destroy
			a0 = srv
			a0 += McpServer.iw
			invoke wiw.close
			a0 = mem32[srv + McpServer.log_fd]
			movi @t0, 0xFFFFFFFF
			if a0 ~= t0 then
				if a0 >u 2 then
					movi @t1, 0x80000000
					if a0 <u t1 then
						invoke linux.close
					end
				end
			end
			a0 = -1
			mem32[srv + McpServer.log_fd] = a0:32
			a0 = mem32[srv + McpServer.root_fd]
			movi @t0, 0xFFFFFFFF
			if a0 ~= t0 then
				if a0 >u 2 then
					movi @t1, 0x80000000
					if a0 <u t1 then
						invoke linux.close
					end
				end
			end
			t0 = mem32[srv + McpServer.tx_open]
			if t0 ~= 0 then
				a0 = srv
				a1 = srv
				a1 += McpServer.open_tx
				invoke store.tx_abort
				a0 = srv
				invoke _mcp_tx_sess_abort
				t0 = 0
				mem32[srv + McpServer.tx_open] = t0:32
			end
			a0 = mem64[srv + McpServer.work_base]
			if a0 ~= 0 then
				movi @a1, WORK_TOTAL
				invoke vm.free
			end
			a0 = srv
			a0 += McpServer.fb
			invoke studio.fb_destroy
			a0 = srv
			a0 += McpServer.sess
			invoke ev.session_destroy
			a0 = srv
			invoke store.destroy
		end
		ret
	end

// ---- Helper: Export full glTF 2.0 Scene GLB (meshes + PBR extensions + camera + KHR_lights_punctual) ----
// _mcp_export_glb_scene(arg0=*McpServer, arg1=**EditMesh, arg2=mcnt, arg3=*ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
_mcp_export_glb_scene:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(desc: u8[48], cam: u8[80], lgt: u8[104], ov: u64), align 16
			let srv @ abi.s0, mlist @ abi.s1, mcnt @ abi.s2, outb @ abi.s3
			srv = a0
			mlist = a1
			mcnt = a2
			outb = a3

			addr_stack @a0, frame.desc
			a1 = glbs.GlbSceneDesc.SIZE
			invoke mem.zero
			addr_stack @a0, frame.cam
			a1 = glbs.GlbCameraDesc.SIZE
			invoke mem.zero
			addr_stack @a0, frame.lgt
			a1 = glbs.GlbLightDesc.SIZE
			invoke mem.zero

			mem64[stack + frame.desc + glbs.GlbSceneDesc.meshes] = mlist
			mem64[stack + frame.desc + glbs.GlbSceneDesc.mesh_count] = mcnt

			a0 = srv
			a0 += McpServer.sess
			invoke ev.get_scene_meta
			mem64[stack + frame.ov] = r0
			if r0 ~= 0 then
				t0 = mem32[r0 + pt.PtSceneOverrides.has_cam]
				if t0 ~= 0 then
					t1 = 1
					mem32[stack + frame.cam + glbs.GlbCameraDesc.enabled] = t1:32
					t1 = mem64[r0 + pt.PtSceneOverrides.cam_pos + 0]
					mem64[stack + frame.cam + glbs.GlbCameraDesc.pos + 0] = t1
					t1 = mem64[r0 + pt.PtSceneOverrides.cam_pos + 8]
					mem64[stack + frame.cam + glbs.GlbCameraDesc.pos + 8] = t1
					t1 = mem64[r0 + pt.PtSceneOverrides.cam_pos + 16]
					mem64[stack + frame.cam + glbs.GlbCameraDesc.pos + 16] = t1
					t1 = mem64[r0 + pt.PtSceneOverrides.cam_target + 0]
					mem64[stack + frame.cam + glbs.GlbCameraDesc.target + 0] = t1
					t1 = mem64[r0 + pt.PtSceneOverrides.cam_target + 8]
					mem64[stack + frame.cam + glbs.GlbCameraDesc.target + 8] = t1
					t1 = mem64[r0 + pt.PtSceneOverrides.cam_target + 16]
					mem64[stack + frame.cam + glbs.GlbCameraDesc.target + 16] = t1
					t1 = mem64[r0 + pt.PtSceneOverrides.cam_fov_deg]
					mem64[stack + frame.cam + glbs.GlbCameraDesc.yfov_deg] = t1
					addr_stack @t1, frame.cam
					mem64[stack + frame.desc + glbs.GlbSceneDesc.camera] = t1
				end

				a0 = mem64[stack + frame.ov]
				t0 = mem32[a0 + pt.PtSceneOverrides.has_light]
				if t0 ~= 0 then
					// Export scene key light as point light (kind=0) with linear RGB & power
					t1 = 0
					mem32[stack + frame.lgt + glbs.GlbLightDesc.kind] = t1:32
					t1 = mem64[a0 + pt.PtSceneOverrides.light_pos + 0]
					mem64[stack + frame.lgt + glbs.GlbLightDesc.pos + 0] = t1
					t1 = mem64[a0 + pt.PtSceneOverrides.light_pos + 8]
					mem64[stack + frame.lgt + glbs.GlbLightDesc.pos + 8] = t1
					t1 = mem64[a0 + pt.PtSceneOverrides.light_pos + 16]
					mem64[stack + frame.lgt + glbs.GlbLightDesc.pos + 16] = t1
					movi @t1, F64_NEG_ONE
					mem64[stack + frame.lgt + glbs.GlbLightDesc.dir + 16] = t1
					t1 = mem64[a0 + pt.PtSceneOverrides.light_rgb + 0]
					mem64[stack + frame.lgt + glbs.GlbLightDesc.color + 0] = t1
					t1 = mem64[a0 + pt.PtSceneOverrides.light_rgb + 8]
					mem64[stack + frame.lgt + glbs.GlbLightDesc.color + 8] = t1
					t1 = mem64[a0 + pt.PtSceneOverrides.light_rgb + 16]
					mem64[stack + frame.lgt + glbs.GlbLightDesc.color + 16] = t1
					movi @t1, 0x4059000000000000 // 100.0 W default point/area intensity
					mem64[stack + frame.lgt + glbs.GlbLightDesc.power] = t1
					addr_stack @t1, frame.lgt
					mem64[stack + frame.desc + glbs.GlbSceneDesc.lights] = t1
					t1 = 1
					mem64[stack + frame.desc + glbs.GlbSceneDesc.light_count] = t1
				end
			end

			addr_stack @a0, frame.desc
			a1 = outb
			invoke glbs.export_glb_scene
		end
		ret
	end

// ---- Helper: Export 16-frame 360-degree Turntable Animation (.gif or .y4m, zero FFmpeg!) ----
// _mcp_export_anim(arg0=*McpServer, arg1=**EditMesh, arg2=mcnt, arg3=anim_kind(0=GIF,1=Y4M), arg4=*ByteBuf out_bb) -> ret0=REGI_OK|err
align 4
_mcp_export_anim:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(fb: u8[96], enc: u8[56], k_v: u64, sz_v: u64, rc_v: u64, out_bb: u64), align 16
			let srv @ abi.s0, mlist @ abi.s1, mcnt @ abi.s2, kind @ abi.s3
			srv = a0
			mlist = a1
			mcnt = a2
			kind = a3
			mem64[stack + frame.out_bb] = a4

			t0 = mem32[srv + McpServer.req_size]
			if t0 == 0 then
				t0 = 256
			end
			mem64[stack + frame.sz_v] = t0

			addr_stack @a0, frame.fb
			a1 = t0
			a2 = t0
			invoke studio.fb_init
			if r0 ~= 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				// Skip per-frame PNG encoding inside _mcp_render_angle_png (we read fb.rgba directly!)
				t0 = 0
				mem64[stack + frame.fb + studio.Framebuffer.png_cap] = t0

				addr_stack @a0, frame.enc
				a1 = kind
				a2 = mem64[stack + frame.sz_v]
				a3 = a2
				a4 = 12
				a5 = mem64[stack + frame.out_bb]
				invoke animx.anim_begin
				mem64[stack + frame.rc_v] = r0
				if r0 == 0 then
					t0 = 0
					mem64[stack + frame.k_v] = t0
					while t0 <u 16 do
						// yaw = 2*pi * k / 16 = (pi/8) * k
						r0 = i64_to_f64(t0)
						a0 := r0
						movi @a1, 0x3FD921FB54442D18 // pi / 8 = 0.39269908169872414
						r0 = f64_mul(a0, a1)
						a3 := r0
						addr_stack @a0, frame.fb
						a1 = mlist
						a2 = mcnt
						invoke _mcp_render_angle_png

						addr_stack @a0, frame.enc
						a1 = mem64[stack + frame.fb + studio.Framebuffer.rgba]
						invoke animx.anim_push_rgba8
						if r0 <s 0 then
							mem64[stack + frame.rc_v] = r0
							break
						end

						t0 = mem64[stack + frame.k_v]
						t0 += 1
						mem64[stack + frame.k_v] = t0
					end

					addr_stack @a0, frame.enc
					invoke animx.anim_finish
					t0 = mem64[stack + frame.rc_v]
					if t0 == 0 then
						mem64[stack + frame.rc_v] = r0
					end
				end

				addr_stack @a0, frame.fb
				invoke studio.fb_destroy
				r0 = mem64[stack + frame.rc_v]
			end
		end
		ret
	end

// ---- Helper: Emit inline MCP PNG image block (auto-downscales oversized PNGs via pngds.fit_inline_png!) ----
// _mcp_emit_inline_png(arg0=*McpServer, arg1=*ByteBuf imgs_bb, arg2=png_ptr, arg3=png_len)
align 4
_mcp_emit_inline_png:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(fit: u8[32], b64_len: u64), align 16
			let srv @ abi.s0, ibb @ abi.s1, pptr @ abi.s2, plen @ abi.s3
			srv = a0
			ibb = a1
			pptr = a2
			plen = a3

			// Fast path: if already <= INLINE_PNG_MAX and <= 1568px, pass through directly;
			// otherwise box-downscale into McpScratch.exp (full-res stays untouched on disk!).
			a0 = pptr
			a1 = plen
			movi @a2, 1568
			movi @a3, INLINE_PNG_MAX
			a4 = mem64[srv + McpServer.work_base]
			movi @t0, McpScratch.exp
			a4 += t0
			addr_stack @a5, frame.fit
			invoke pngds.fit_inline_png
			if r0 == 0 then
				t0 = mem32[stack + frame.fit + pngds.PngFitResult.shrunk]
				if t0 ~= 0 then
					pptr = mem64[srv + McpServer.work_base]
					movi @t0, McpScratch.exp
					pptr += t0
					plen = mem64[stack + frame.fit + pngds.PngFitResult.out_bytes]
				end
			end

			// Emit inline image if downscaled succeeded OR original already fits <= INLINE_PNG_MAX
			movi @t1, INLINE_PNG_MAX
			if plen <=u t1 then
				a0 = pptr
				a1 = plen
				a2 = mem64[srv + McpServer.work_base]
				movi @t1, McpScratch.b64
				a2 += t1
				movi @a3, 760000
				invoke codec.base64_encode
				if r1 ~= 0 then
					mem64[stack + frame.b64_len] = r0
					a0 = ibb
					addr @a1, s_res_img_item
					addr @a2, s_res_img_item_end
					a2 -= a1
					invoke bb.push_bytes

					a0 = ibb
					a1 = mem64[srv + McpServer.work_base]
					movi @t1, McpScratch.b64
					a1 += t1
					a2 = mem64[stack + frame.b64_len]
					invoke bb.push_bytes

					a0 = ibb
					addr @a1, s_res_img_quote
					a2 = 2
					invoke bb.push_bytes
				end
			end
		end
		ret
	end

// ---- Atomic Crash-Safe Jailed Artifact Publisher (via wiw.publish_jailed_atomic) ----

// mcp_write_jailed(arg0=*McpServer, arg1=rel_path_ptr, arg2=rel_path_len, arg3=data_ptr, arg4=data_len, arg5=rev_id)
//   -> ret0=REGI_OK / REGI_ERR_IO
align 4
write_jailed:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(path_z: u8[3072], dlen: u64, rid: u64), align 16
			let srv @ abi.s0, pptr @ abi.s1, plen @ abi.s2, dptr @ abi.s3
			srv = a0
			pptr = a1
			plen = a2
			dptr = a3
			mem64[stack + frame.dlen] = a4
			mem64[stack + frame.rid] = a5

			t0 = 1
			if pptr == 0 then
				t0 = 0
			elseif plen == 0 then
				t0 = 0
			elseif plen >=u 3072 then
				t0 = 0
			else
				addr_stack @a0, frame.path_z
				a1 = 0
				while a1 <u plen do
					t1 = mem8[pptr + a1]
					if t1 == 0 then
						t0 = 0
						break
					end
					mem8[a0 + a1] = t1
					a1 += 1
				end
				t1 = 0
				mem8[a0 + plen] = t1
			end

			if t0 == 0 then
				r0 = abi0.REGI_ERR_IO
			else
				// Lazy-open crash-safe .regigigas/intent.wal on first artifact publish
				t0 = mem32[srv + McpServer.iw + wiw.IntentWal.open_ok]
				if t0 == 0 then
					a0 = srv
					a0 += McpServer.iw
					a1 = mem32[srv + McpServer.root_fd]
					invoke wiw.open
				end
				a0 = srv
				a0 += McpServer.iw
				a1 = mem32[srv + McpServer.root_fd]
				addr_stack @a2, frame.path_z
				a3 = dptr
				a4 = mem64[stack + frame.dlen]
				a5 = mem64[stack + frame.rid]
				invoke wiw.publish_jailed_atomic
			end
		end
		ret
	end

// ---- Shared Artifact Exporter (.png / .obj / .stl / .glb / .vox / .ply / .3mf / .svg / .otio / M9) ----

// mcp_export_artifact(arg0=*McpServer, arg1=*Revision, arg2=spec_ptr, arg3=spec_len, arg4=inline_flag, arg5=*ByteBuf imgs_bb_or_0)
//   -> ret0=REGI_OK / error
align 4
export_artifact:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(exp_bb: u8[32], stl: u8[48], strips: u8[192], tmp_fb: u8[96], bcfg: bstudio.BifrostStudioCfg, bout: bstudio.BifrostStudioOut, meshes_p: u64, mcnt: u64, inl: u64, imgs_bb: u64, png_len: u64, fbp: u64, use_tmp_fb: u64, is_bifrost: u64, rev_id: u64, meta_ptr: u64), align 16
			let srv @ abi.s0, rev @ abi.s1, sp_ptr @ abi.s2, sp_len @ abi.s3, ext_ptr @ abi.s4
			srv = a0
			rev = a1
			sp_ptr = a2
			sp_len = a3
			mem64[stack + frame.inl] = a4
			mem64[stack + frame.imgs_bb] = a5
			t0 = mem64[rev + abi0.Revision.revision_id]
			mem64[stack + frame.rev_id] = t0
			t0 = 0
			mem64[stack + frame.use_tmp_fb] = t0
			mem64[stack + frame.meshes_p] = t0
			mem64[stack + frame.mcnt] = t0

			// Query optional EvalSceneMeta (camera, light, comp, tonemap, rig, sequencer)
			a0 = srv
			a0 += McpServer.sess
			invoke ev.get_scene_meta
			mem64[stack + frame.meta_ptr] = r0

			// Allocate dynamic mesh-pointer array (4096 * 8 = 32 KiB: full 64x64 Revision radix-trie capacity!)
			movi @a0, 32768
			invoke vm.alloc_rw
			mem64[stack + frame.meshes_p] = r0
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				// Collect meshes from pinned revision (uncapped up to 4096)
				a0 = rev
				a1 = mem64[stack + frame.meshes_p]
				movi @a2, 4096
				invoke ev.collect_meshes
				mem64[stack + frame.mcnt] = r0

				if sp_len <u 4 then
					r0 = abi0.REGI_ERR_IO
				else
					ext_ptr = sp_ptr
					ext_ptr += sp_len
					ext_ptr -= 4

					// 1. Check .png
					a0 = ext_ptr
					addr @a1, s_ext_png
					a2 = 4
					invoke mem.eq
					if r0 ~= 0 then
						// Check Bifrost 3D CAD Studio Renderer (view:"bifrost" or AUTO with "bifrost" in filename)
						t0 = 0
						mem64[stack + frame.is_bifrost] = t0
						t0 = mem32[srv + McpServer.req_view]
						if t0 == ReqView.BIFROST then
							t1 = 1
							mem64[stack + frame.is_bifrost] = t1
						elseif t0 == ReqView.AUTO then
							a0 = sp_ptr
							a1 = sp_len
							addr @a2, s_bifrost_sub
							a3 = 7
							invoke strings.find_substr
							if r1 ~= 0 then
								t1 = 1
								mem64[stack + frame.is_bifrost] = t1
							end
						end

						t0 = mem64[stack + frame.is_bifrost]
						if t0 ~= 0 then
							addr_stack @a0, frame.bcfg
							a1 = bstudio.BifrostStudioCfg.SIZE
							invoke mem.zero
							t0 = mem32[srv + McpServer.req_size]
							if t0 == 0 then
								t0 = 512
							end
							mem32[stack + frame.bcfg + bstudio.BifrostStudioCfg.width] = t0:32
							mem32[stack + frame.bcfg + bstudio.BifrostStudioCfg.height] = t0:32
							t0:32 = bstudio.STUDIO_FLAG_DETERMINISTIC | bstudio.STUDIO_FLAG_DRAW_EDGES
							mem32[stack + frame.bcfg + bstudio.BifrostStudioCfg.flags] = t0:32
							t0:32 = 1
							mem32[stack + frame.bcfg + bstudio.BifrostStudioCfg.max_workers] = t0:32

							a0 = mem64[stack + frame.meshes_p]
							a1 = mem64[stack + frame.mcnt]
							addr_stack @a2, frame.bcfg
							addr_stack @a3, frame.bout
							invoke bstudio.render_meshes
							if r0 == abi0.REGI_OK then
								a0 = srv
								a1 = sp_ptr
								a2 = sp_len
								a3 = mem64[stack + frame.bout + bstudio.BifrostStudioOut.png_ptr]
								a4 = mem64[stack + frame.bout + bstudio.BifrostStudioOut.png_len]
								a5 = mem64[stack + frame.rev_id]
								invoke write_jailed
								if r0 == 0 then
									// Update last_render_rev monotonically for sync: staleness tracking
									t0 = mem64[stack + frame.rev_id]
									t1 = mem64[srv + McpServer.last_render_rev]
									if t0 >u t1 then
										mem64[srv + McpServer.last_render_rev] = t0
									end

									// Base64-encode PNG and append inline MCP image block (auto-downscales if oversized)
									t0 = mem64[stack + frame.inl]
									if t0 ~= 0 then
										a1 = mem64[stack + frame.imgs_bb]
										if a1 ~= 0 then
											a0 = srv
											a2 = mem64[stack + frame.bout + bstudio.BifrostStudioOut.png_ptr]
											a3 = mem64[stack + frame.bout + bstudio.BifrostStudioOut.png_len]
											invoke _mcp_emit_inline_png
										end
									end
									r0 = abi0.REGI_OK
								end
								mem64[stack + frame.png_len] = r0
								addr_stack @a0, frame.bout
								invoke bstudio.out_free
								r0 = mem64[stack + frame.png_len]
							end
						else
							// Select srv.fb (512x512) or allocate temporary resized StudioFb when req_size != 0 && != 512
							t0 = mem32[srv + McpServer.req_size]
							if t0 ~= 0 then
								if t0 ~= 512 then
									addr_stack @a0, frame.tmp_fb
									a1 = t0
									a2 = t0
									invoke studio.fb_init
									if r0 == 0 then
										addr_stack @t1, frame.tmp_fb
										mem64[stack + frame.fbp] = t1
										t1 = 1
										mem64[stack + frame.use_tmp_fb] = t1
									else
										t1 = 0
										mem64[stack + frame.fbp] = t1
									end
								else
									a0 = srv
									invoke _mcp_ensure_fb
									mem64[stack + frame.fbp] = r0
								end
							else
								a0 = srv
								invoke _mcp_ensure_fb
								mem64[stack + frame.fbp] = r0
							end

							t0 = mem64[stack + frame.fbp]
							if t0 == 0 then
								r0 = abi0.REGI_ERR_OOM
							else
								// Check if "pathtrace" / "path_trace" / "fast_gi" / "comp" appears in spec
								a0 = sp_ptr
								a1 = sp_len
								addr @a2, s_pt_sub
								a3 = 9
								invoke strings.find_substr
								if r1 == 0 then
									a0 = sp_ptr
									a1 = sp_len
									addr @a2, s_pt_sub2
									a3 = 10
									invoke strings.find_substr
								end
								if r1 ~= 0 then
									t0 = mem64[stack + frame.fbp]
									a0 = mem64[stack + frame.meshes_p]
									a1 = mem64[stack + frame.mcnt]
									a2 = 0                  // full path trace (8 spp, 3 bounces, 5-pass A-Trous, AgX)
									a3 = mem64[stack + frame.meta_ptr]
									a4 = mem64[t0 + studio.Framebuffer.png_out]
									a5 = mem64[t0 + studio.Framebuffer.png_cap]
									invoke pt.render_meshes_png_ex
								else
									a0 = sp_ptr
									a1 = sp_len
									addr @a2, s_fgi_sub
									a3 = 7
									invoke strings.find_substr
									if r1 ~= 0 then
										t0 = mem64[stack + frame.fbp]
										a0 = mem64[stack + frame.meshes_p]
										a1 = mem64[stack + frame.mcnt]
										a2 = 1              // Fast GI preset (4 spp, 2 bounces, 5-pass A-Trous, AgX)
										a3 = mem64[stack + frame.meta_ptr]
										a4 = mem64[t0 + studio.Framebuffer.png_out]
										a5 = mem64[t0 + studio.Framebuffer.png_cap]
										invoke pt.render_meshes_png_ex
									else
										a0 = sp_ptr
										a1 = sp_len
										addr @a2, s_comp_sub
										a3 = 4
										invoke strings.find_substr
										if r1 ~= 0 then
											t0 = mem64[stack + frame.fbp]
											a0 = mem64[stack + frame.meshes_p]
											a1 = mem64[stack + frame.mcnt]
											a2 = 2          // M8 End-to-End Job Recipe: Path Trace -> Compositor -> Sequencer!
											a3 = mem64[stack + frame.meta_ptr]
											a4 = mem64[t0 + studio.Framebuffer.png_out]
											a5 = mem64[t0 + studio.Framebuffer.png_cap]
											invoke pt.render_meshes_png_ex
										else
											// Dispatch requested view ("quad"|"iso"|"front"|"back"|"right"|"left"|"top") or auto from filename
											t0 = mem32[srv + McpServer.req_view]
											if t0 == ReqView.AUTO then
												a0 = sp_ptr
												a1 = sp_len
												addr @a2, s_iso_sub
												a3 = 3
												invoke strings.find_substr
												if r1 ~= 0 then
													t0 = ReqView.ISO
												else
													t0 = ReqView.QUAD
												end
											end

											match t0
												when ReqView.ISO then
													a0 = mem64[stack + frame.fbp]
													a1 = mem64[stack + frame.meshes_p]
													a2 = mem64[stack + frame.mcnt]
													a3 = studio.ViewPreset.ISO
													invoke studio.render_single_png
												when ReqView.FRONT then
													a0 = mem64[stack + frame.fbp]
													a1 = mem64[stack + frame.meshes_p]
													a2 = mem64[stack + frame.mcnt]
													a3 = studio.ViewPreset.FRONT
													invoke studio.render_single_png
												when ReqView.BACK then
													a0 = mem64[stack + frame.fbp]
													a1 = mem64[stack + frame.meshes_p]
													a2 = mem64[stack + frame.mcnt]
													movi @a3, F64_PI
													invoke _mcp_render_angle_png
												when ReqView.RIGHT then
													a0 = mem64[stack + frame.fbp]
													a1 = mem64[stack + frame.meshes_p]
													a2 = mem64[stack + frame.mcnt]
													a3 = studio.ViewPreset.RIGHT
													invoke studio.render_single_png
												when ReqView.LEFT then
													a0 = mem64[stack + frame.fbp]
													a1 = mem64[stack + frame.meshes_p]
													a2 = mem64[stack + frame.mcnt]
													movi @a3, F64_NEG_HALF_PI
													invoke _mcp_render_angle_png
												when ReqView.TOP then
													a0 = mem64[stack + frame.fbp]
													a1 = mem64[stack + frame.meshes_p]
													a2 = mem64[stack + frame.mcnt]
													a3 = studio.ViewPreset.TOP
													invoke studio.render_single_png
												else
													a0 = mem64[stack + frame.fbp]
													a1 = mem64[stack + frame.meshes_p]
													a2 = mem64[stack + frame.mcnt]
													invoke studio.render_quad_png
											end
										end
									end
								end
								if r1 ~= 0 then
									r0 = abi0.REGI_ERR_IO
								else
									mem64[stack + frame.png_len] = r0
									a4 = r0
									a0 = srv
									a1 = sp_ptr
									a2 = sp_len
									t0 = mem64[stack + frame.fbp]
									a3 = mem64[t0 + studio.Framebuffer.png_out]
									a5 = mem64[stack + frame.rev_id]
									invoke write_jailed
									if r0 == 0 then
										// Update last_render_rev monotonically for sync: staleness tracking
										t0 = mem64[stack + frame.rev_id]
										t1 = mem64[srv + McpServer.last_render_rev]
										if t0 >u t1 then
											mem64[srv + McpServer.last_render_rev] = t0
										end

										// Base64-encode PNG and append inline MCP image block (auto-downscales if oversized)
										t0 = mem64[stack + frame.inl]
										if t0 ~= 0 then
											a1 = mem64[stack + frame.imgs_bb]
											if a1 ~= 0 then
												a0 = srv
												t1 = mem64[stack + frame.fbp]
												a2 = mem64[t1 + studio.Framebuffer.png_out]
												a3 = mem64[stack + frame.png_len]
												invoke _mcp_emit_inline_png
											end
										end
										r0 = abi0.REGI_OK
									end
								end
							end

							t0 = mem64[stack + frame.use_tmp_fb]
							if t0 ~= 0 then
								mem64[stack + frame.png_len] = r0
								addr_stack @a0, frame.tmp_fb
								invoke studio.fb_destroy
								r0 = mem64[stack + frame.png_len]
							end
						end
					else
						// Init export ByteBuf inside work_base + McpScratch.exp (8 MiB fast path + opt-in mmap growth -> zero cap!)
						addr_stack @a0, frame.exp_bb
						a1 = mem64[srv + McpServer.work_base]
						movi @t0, McpScratch.exp
						a1 += t0
						movi @a2, EXP_CAP
						invoke bb.init
						t0 = 2
						mem32[stack + frame.exp_bb + bb.ByteBuf.flags] = t0:32

						// 2. Check .obj
						a0 = ext_ptr
						addr @a1, s_ext_obj
						a2 = 4
						invoke mem.eq
						if r0 ~= 0 then
							a0 = mem64[stack + frame.meshes_p]
							a1 = mem64[stack + frame.mcnt]
							addr_stack @a2, frame.exp_bb
							invoke exp.obj
						else
							// 3. Check .stl
							a0 = ext_ptr
							addr @a1, s_ext_stl
							a2 = 4
							invoke mem.eq
							if r0 ~= 0 then
								a0 = mem64[stack + frame.meshes_p]
								a1 = mem64[stack + frame.mcnt]
								addr_stack @a2, frame.exp_bb
								invoke exp.stl
							else
								// 4. Check .glb (full glTF 2.0 Scene GLB: meshes + PBR extensions + camera + lights)
								a0 = ext_ptr
								addr @a1, s_ext_glb
								a2 = 4
								invoke mem.eq
								if r0 ~= 0 then
									a0 = srv
									a1 = mem64[stack + frame.meshes_p]
									a2 = mem64[stack + frame.mcnt]
									addr_stack @a3, frame.exp_bb
									invoke _mcp_export_glb_scene
								else
									// 5. Check .vox (MagicaVoxel 150)
									a0 = ext_ptr
									addr @a1, s_ext_vox
									a2 = 4
									invoke mem.eq
									if r0 ~= 0 then
										a0 = mem64[stack + frame.meshes_p]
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
											a0 = mem64[stack + frame.meshes_p]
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
												a0 = mem64[stack + frame.meshes_p]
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
													a0 = mem64[stack + frame.meshes_p]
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
														addr_stack @a0, frame.stl
														a1 = seq.SeqTimeline.SIZE
														invoke mem.zero

														t0 = mem64[stack + frame.meta_ptr]
														t1 = 0
														if t0 ~= 0 then
															t1 = mem32[t0 + ev.EvalSceneMeta.strip_count]
														end

														if t1 >u 0 then
															// User-scripted sequencer timeline from EvalSceneMeta
															a0 = t0
															movi @a1, ev.EvalSceneMeta.strips
															a1 += a0
															a2 = t1
															a3 = 1
															a4 = 0
															while a4 <u a2 do
																t0 = a4
																t0 <<= 6
																t1 = a4
																t1 <<= 5
																t0 += t1
																t0 += a1
																t1 = smem32[t0 + seq.SeqStrip.end_frame]
																if t1 >s a3 then
																	a3 = t1
																end
																a4 += 1
															end
															t1 = mem32[a0 + ev.EvalSceneMeta.seq_fps]
															if t1 == 0 then
																t1 = 24
															end
															addr_stack @a0, frame.stl
															mem64[a0 + seq.SeqTimeline.strips_ptr] = a1
															mem32[a0 + seq.SeqTimeline.strip_count] = a2:32
															mem32[a0 + seq.SeqTimeline.fps] = t1:32
															t0 = 256
															mem32[a0 + seq.SeqTimeline.width] = t0:32
															mem32[a0 + seq.SeqTimeline.height] = t0:32
															mem32[a0 + seq.SeqTimeline.total_frames] = a3:32
														else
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
														end

														addr_stack @a0, frame.stl
														addr_stack @a1, frame.exp_bb
														invoke seq.export_otio
													else
														a0 = srv
														a1 = mem64[stack + frame.meshes_p]
														a2 = mem64[stack + frame.mcnt]
														a3 = sp_ptr
														a4 = sp_len
														addr_stack @a5, frame.exp_bb
														invoke _mcp_export_m9
														if r0 == 1 then
															r0 = abi0.REGI_ERR_IO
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
								a0 = srv
								a1 = sp_ptr
								a2 = sp_len
								a3 = mem64[stack + frame.exp_bb + bb.ByteBuf.data]
								a5 = mem64[stack + frame.rev_id]
								invoke write_jailed
								if r0 == 0 then
									// Update last_export_rev monotonically for sync: staleness tracking
									t0 = mem64[stack + frame.rev_id]
									t1 = mem64[srv + McpServer.last_export_rev]
									if t0 >u t1 then
										mem64[srv + McpServer.last_export_rev] = t0
									end
									r0 = abi0.REGI_OK
								end
							end
						end
						t0 = mem32[stack + frame.exp_bb + bb.ByteBuf.flags]
						t0 &= bb.FLAG_MMAP
						if t0 ~= 0 then
							mem64[stack + frame.png_len] = r0
							a0 = mem64[stack + frame.exp_bb + bb.ByteBuf.data]
							a1 = mem64[stack + frame.exp_bb + bb.ByteBuf.cap]
							invoke vm.free
							r0 = mem64[stack + frame.png_len]
						end
					end
				end
			end
			t0 = mem64[stack + frame.meshes_p]
			if t0 ~= 0 then
				mem64[stack + frame.png_len] = r0
				a0 = t0
				movi @a1, 32768
				invoke vm.free
				r0 = mem64[stack + frame.png_len]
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
			movi @cap, SPZ_MAX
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
				invoke vm.alloc_rw
				if r0 == 0 then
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
								invoke fm.from_i64
								a0 := r0
								movi @a1, F64_255
								invoke fm.div
								mem64[stack + frame.col_r] = r0

								a0 = mem32[mp + abi0.EditMesh.mat_rgba]
								a0 >>= 8
								a0 &= 0xFF
								invoke fm.from_i64
								a0 := r0
								movi @a1, F64_255
								invoke fm.div
								mem64[stack + frame.col_g] = r0

								a0 = mem32[mp + abi0.EditMesh.mat_rgba]
								a0 >>= 16
								a0 &= 0xFF
								invoke fm.from_i64
								a0 := r0
								movi @a1, F64_255
								invoke fm.div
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

									movi @a2, F64_ONE
									mem64[sptr + usdc.SpzSplat.alpha] = a2
									movi @a2, F64_NEG4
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
					invoke vm.free
					r0 = mem64[stack + frame.res]
				end
			end
		end
		ret
	end

// _mcp_export_bvh(arg0=**EditMesh mlist, arg1=mcnt, arg2=*ByteBuf exp_bb, arg3=*EvalSceneMeta|0) -> ret0=REGI_OK|err
align 4
_mcp_export_bvh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, locals(bones: u8[528]), align 16
			let exp_bb @ abi.s0
			exp_bb = a2
			t0 = a3
			t1 = 0
			if t0 ~= 0 then
				t1 = mem32[t0 + ev.EvalSceneMeta.bone_count]
			end

			if t1 >u 0 then
				// Export real user-scripted posed/multi-bone rig from EvalSceneMeta
				a0 = t0
				a0 += ev.EvalSceneMeta.bones
				a1 = t1
				a2 = 1
				movi @a3, F64_FT24
				a4 = exp_bb
				invoke usdc.export_bvh
			else
				addr_stack @a0, frame.bones
				movi @a1, 528
				invoke mem.zero

				// Bone 0 (root): parent=-1, rest_head=(0,0,0), rest_tail=(0,0,1), identity pose_rot
				addr_stack @a0, frame.bones
				t0 = -1
				mem32[a0 + rig.Bone.parent_idx] = t0:32
				movi @t0, F64_ONE
				mem64[a0 + rig.Bone.rest_tail + 16] = t0
				mem64[a0 + rig.Bone.pose_rot + rig.Quat.w] = t0

				// Bone 1 (child): parent=0, rest_head=(0,0,1), rest_tail=(0,0,2), identity pose_rot
				a0 += rig.Bone.SIZE
				mem64[a0 + rig.Bone.rest_head + 16] = t0
				mem64[a0 + rig.Bone.pose_rot + rig.Quat.w] = t0
				movi @t0, F64_TWO
				mem64[a0 + rig.Bone.rest_tail + 16] = t0

				addr_stack @a0, frame.bones
				a1 = 2
				a2 = 1
				movi @a3, F64_FT24
				a4 = exp_bb
				invoke usdc.export_bvh
			end
		end
		ret
	end

// _mcp_export_pt_hdr(arg0=**EditMesh mlist, arg1=mcnt, arg2=fmt_1exr_2hdr, arg3=*ByteBuf exp_bb, arg4=*EvalSceneMeta|0) -> ret0=REGI_OK|err
// Auto-framed 128x128 4-spp 3-bounce linear HDR f32 path trace -> direct OpenEXR 2.0 or Radiance RGBE encoding!
align 4
_mcp_export_pt_hdr:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cfg: u8[160], acc: u8[80], bmin: u64[3], bmax: u64[3], cx: u64, cy: u64, cz: u64, rad: u64, mcnt: u64, fmt: u64, exp_bb: u64, mbase: u64, sbase: u64, samp: u64, res: i64, meta_ptr: u64), align 16
			let marr @ abi.s0, i @ abi.s1, mp @ abi.s2, mat @ abi.s3
			marr = a0
			if a1 >u 32 then
				a1 = 32
			end
			mem64[stack + frame.mcnt] = a1
			mem64[stack + frame.fmt] = a2
			mem64[stack + frame.exp_bb] = a3
			mem64[stack + frame.meta_ptr] = a4

			movi @a0, 8192
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				mem64[stack + frame.sbase] = r0
				a0 := r0
				movi @t0, 4160
				a0 += t0
				mem64[stack + frame.mbase] = a0

				a0 = mem64[stack + frame.sbase]
				invoke bvh.init

				movi @t0, bvh.PT_F64_INF
				mem64[stack + frame.bmin + 0] = t0
				mem64[stack + frame.bmin + 8] = t0
				mem64[stack + frame.bmin + 16] = t0
				a0 = t0
				invoke fm.neg
				mem64[stack + frame.bmax + 0] = r0
				mem64[stack + frame.bmax + 8] = r0
				mem64[stack + frame.bmax + 16] = r0

				i = 0
				t1 = mem64[stack + frame.mcnt]
				while i <u t1 do
					t0 = i
					t0 <<= 3
					mp = mem64[marr + t0]
					a0 = mem64[stack + frame.sbase]
					a1 = mp
					a2 = i
					invoke bvh.add_mesh

					a0 = i
					a0 <<= 6
					t0 = mem64[stack + frame.sbase]
					a0 += t0
					a0 += bvh.PtScene.insts
					mem64[stack + frame.cx] = a0
					a0 = mem32[a0 + bvh.RayInstance.bmin_x]
					invoke fm.from_f32
					a0 := r0
					a1 = mem64[stack + frame.bmin + 0]
					invoke fm.min
					mem64[stack + frame.bmin + 0] = r0
					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmin_y]
					invoke fm.from_f32
					a0 := r0
					a1 = mem64[stack + frame.bmin + 8]
					invoke fm.min
					mem64[stack + frame.bmin + 8] = r0
					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmin_z]
					invoke fm.from_f32
					a0 := r0
					a1 = mem64[stack + frame.bmin + 16]
					invoke fm.min
					mem64[stack + frame.bmin + 16] = r0

					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmax_x]
					invoke fm.from_f32
					a0 := r0
					a1 = mem64[stack + frame.bmax + 0]
					invoke fm.max
					mem64[stack + frame.bmax + 0] = r0
					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmax_y]
					invoke fm.from_f32
					a0 := r0
					a1 = mem64[stack + frame.bmax + 8]
					invoke fm.max
					mem64[stack + frame.bmax + 8] = r0
					a0 = mem64[stack + frame.cx]
					a0 = mem32[a0 + bvh.RayInstance.bmax_z]
					invoke fm.from_f32
					a0 := r0
					a1 = mem64[stack + frame.bmax + 16]
					invoke fm.max
					mem64[stack + frame.bmax + 16] = r0

					mat = i
					mat <<= 6
					t0 = mem64[stack + frame.mbase]
					mat += t0
					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 &= 0xFF
					invoke fm.from_i64
					a0 := r0
					movi @a1, rc.F64_255
					invoke fm.div
					a0 := r0
					a1 = r0
					invoke fm.mul
					mem64[mat + rc.Material.albedo_r] = r0

					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 >>= 8
					a0 &= 0xFF
					invoke fm.from_i64
					a0 := r0
					movi @a1, rc.F64_255
					invoke fm.div
					a0 := r0
					a1 = r0
					invoke fm.mul
					mem64[mat + rc.Material.albedo_g] = r0

					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 >>= 16
					a0 &= 0xFF
					invoke fm.from_i64
					a0 := r0
					movi @a1, rc.F64_255
					invoke fm.div
					a0 := r0
					a1 = r0
					invoke fm.mul
					mem64[mat + rc.Material.albedo_b] = r0

					a0 = mem32[mp + abi0.EditMesh.mat_mr]
					a0 &= 0xFFFF
					invoke fm.from_i64
					a0 := r0
					movi @a1, 0x40EFFFE000000000
					invoke fm.div
					mem64[mat + rc.Material.metallic] = r0

					a0 = mem32[mp + abi0.EditMesh.mat_mr]
					a0 >>= 16
					a0 &= 0xFFFF
					invoke fm.from_i64
					a0 := r0
					movi @a1, 0x40EFFFE000000000
					invoke fm.div
					a0 := r0
					movi @a1, 0x3FA47AE147AE147B
					invoke fm.max
					mem64[mat + rc.Material.roughness] = r0

					i += 1
					t1 = mem64[stack + frame.mcnt]
				end

				t0 = mem64[stack + frame.mcnt]
				if t0 == 0 then
					t0 = 0
					mem64[stack + frame.cx] = t0
					mem64[stack + frame.cy] = t0
					mem64[stack + frame.cz] = t0
					movi @t0, rc.F64_ONE
					mem64[stack + frame.rad] = t0
				else
					a0 = mem64[stack + frame.bmin + 0]
					a1 = mem64[stack + frame.bmax + 0]
					invoke fm.add
					a0 := r0
					movi @a1, rc.F64_HALF
					invoke fm.mul
					mem64[stack + frame.cx] = r0

					a0 = mem64[stack + frame.bmin + 8]
					a1 = mem64[stack + frame.bmax + 8]
					invoke fm.add
					a0 := r0
					movi @a1, rc.F64_HALF
					invoke fm.mul
					mem64[stack + frame.cy] = r0

					a0 = mem64[stack + frame.bmin + 16]
					a1 = mem64[stack + frame.bmax + 16]
					invoke fm.add
					a0 := r0
					movi @a1, rc.F64_HALF
					invoke fm.mul
					mem64[stack + frame.cz] = r0

					a0 = mem64[stack + frame.bmax + 0]
					a1 = mem64[stack + frame.bmin + 0]
					invoke fm.sub
					mem64[stack + frame.rad] = r0
					a0 = mem64[stack + frame.bmax + 8]
					a1 = mem64[stack + frame.bmin + 8]
					invoke fm.sub
					a0 := r0
					a1 = mem64[stack + frame.rad]
					invoke fm.max
					mem64[stack + frame.rad] = r0
					a0 = mem64[stack + frame.bmax + 16]
					a1 = mem64[stack + frame.bmin + 16]
					invoke fm.sub
					a0 := r0
					a1 = mem64[stack + frame.rad]
					invoke fm.max
					a0 := r0
					movi @a1, 0x3F50624DD2F1A9FC
					invoke fm.max
					mem64[stack + frame.rad] = r0
				end

				addr_stack @a0, frame.cfg
				a1 = pt.PtConfig.SIZE
				invoke mem.zero
				addr_stack @a0, frame.cfg
				t0 = 128
				mem32[a0 + pt.PtConfig.width] = t0:32
				mem32[a0 + pt.PtConfig.height] = t0:32
				t0 = 4
				mem32[a0 + pt.PtConfig.spp] = t0:32
				t0 = 3
				mem32[a0 + pt.PtConfig.max_bounces] = t0:32
				t0 = mem64[stack + frame.mcnt]
				if t0 == 0 then
					t0 = 1
				end
				mem32[a0 + pt.PtConfig.mat_count] = t0:32
				t0 = mem64[stack + frame.mbase]
				mem64[a0 + pt.PtConfig.mats_ptr] = t0
				t0 = 42
				mem64[a0 + pt.PtConfig.seed] = t0

				t0 = mem64[stack + frame.cx]
				mem64[a0 + pt.PtConfig.cam_target + 0] = t0
				t0 = mem64[stack + frame.cy]
				mem64[a0 + pt.PtConfig.cam_target + 8] = t0
				t0 = mem64[stack + frame.cz]
				mem64[a0 + pt.PtConfig.cam_target + 16] = t0
				movi @t0, 0x3FDC000000000000
				mem64[a0 + pt.PtConfig.cam_tan_half] = t0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0x3FF7333333333333
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.cx]
				invoke fm.add
				addr_stack @t0, frame.cfg
				mem64[t0 + pt.PtConfig.cam_pos + 0] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0xBFFA666666666666
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.cy]
				invoke fm.add
				addr_stack @t0, frame.cfg
				mem64[t0 + pt.PtConfig.cam_pos + 8] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0x3FF2666666666666
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.cz]
				invoke fm.add
				addr_stack @t0, frame.cfg
				mem64[t0 + pt.PtConfig.cam_pos + 16] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, rc.F64_TWO
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.cx]
				invoke fm.add
				addr_stack @t0, frame.cfg
				mem64[t0 + pt.PtConfig.light_pos + 0] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0xBFFCCCCCCCCCCCCD
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.cy]
				invoke fm.add
				addr_stack @t0, frame.cfg
				mem64[t0 + pt.PtConfig.light_pos + 8] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0x4006666666666666
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.cz]
				invoke fm.add
				addr_stack @t0, frame.cfg
				mem64[t0 + pt.PtConfig.light_pos + 16] = r0

				a0 = mem64[stack + frame.rad]
				movi @a1, 0x3FD999999999999A
				invoke fm.mul
				addr_stack @t0, frame.cfg
				mem64[t0 + pt.PtConfig.light_radius] = r0
				// True HDR warm-white area light (5.0, 4.7, 4.3) -> produces genuine > 1.0 linear radiance!
				movi @a0, 0x4014000000000000
				mem64[t0 + pt.PtConfig.light_rgb + 0] = a0
				movi @a0, 0x4012CCCCCCCCCCCD
				mem64[t0 + pt.PtConfig.light_rgb + 8] = a0
				movi @a0, 0x4011333333333333
				mem64[t0 + pt.PtConfig.light_rgb + 16] = a0

				// Apply optional user-scripted camera/light overrides from EvalSceneMeta
				a1 = mem64[stack + frame.meta_ptr]
				if a1 ~= 0 then
					addr_stack @a0, frame.cfg
					invoke pt._pt_apply_overrides
				end

				a0 = mem64[stack + frame.sbase]
				invoke bvh.build_bvh

				addr_stack @a0, frame.acc
				a1 = 128
				a2 = 128
				invoke pt.accum_init
				if r0 ~= 0 then
					t0 = abi0.REGI_ERR_OOM
					mem64[stack + frame.res] = t0
				else
					t0 = 0
					mem64[stack + frame.samp] = t0
					while t0 <u 4 do
						a0 = mem64[stack + frame.sbase]
						addr_stack @a1, frame.cfg
						addr_stack @a2, frame.acc
						a3 = t0
						a4 = 0
						movi @a5, 0x0000008000000080
						invoke pt.trace_tile_pass
						t0 = mem64[stack + frame.samp]
						t0 += 1
						mem64[stack + frame.samp] = t0
					end

					addr_stack @t0, frame.acc
					a0 = mem64[t0 + pt.PtAccum.beauty_ptr]
					a1 = 128
					a2 = 128
					a3 = mem64[stack + frame.exp_bb]
					t0 = mem64[stack + frame.fmt]
					if t0 == 1 then
						invoke imgio.exr_encode_rgb_f32
					else
						invoke imgio.hdr_encode_rgb_f32
					end
					mem64[stack + frame.res] = r0

					addr_stack @a0, frame.acc
					invoke pt.accum_destroy
				end

				a0 = mem64[stack + frame.sbase]
				invoke bvh.destroy
				a0 = mem64[stack + frame.sbase]
				movi @a1, 8192
				invoke vm.free
				r0 = mem64[stack + frame.res]
			end
		end
		ret
	end

// ---- Sharkk Format Export Dispatcher (.mexb, .mex, .tex, .spk) ----
// _mcp_export_sharkk(arg0=*McpServer, arg1=*EditMesh[], arg2=mcnt, arg3=spec_p, arg4=spec_l, arg5=*ByteBuf exp_bb)
// -> ret0 = 0 (wrote into exp_bb) | 1 (not Sharkk ext) | <0 err
align 4
_mcp_export_sharkk:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(mcnt: u64, sp_l: u64, exp_bb: u64, tmp_bb: u8[32], tmp_buf: u64, tmp_cap: u64, rc_v: i64, tex_fmt: u64, tex_mm: u64, tex_cfg: u8[16]), align 16
			let srv @ abi.s0, mlist @ abi.s1, sp_p @ abi.s2, rc_s @ abi.s3
			srv = a0
			mlist = a1
			mem64[stack + frame.mcnt] = a2
			sp_p = a3
			mem64[stack + frame.sp_l] = a4
			mem64[stack + frame.exp_bb] = a5

			// Allow Sharkk codecs to promote exp_bb to a dynamic vm.alloc_rw mapping if output exceeds 8 MiB
			a0 := a5
			t0 = 2
			mem32[a0 + bb.ByteBuf.flags] = t0:32

			// 1. Check .mexb (5 bytes)
			t0 = mem64[stack + frame.sp_l]
			if t0 >=u 5 then
				a0 = sp_p
				a0 += t0
				a0 -= 5
				addr @a1, s_ext_mexb
				a2 = 5
				invoke mem.eq
			else
				r0 = 0
			end
			if r0 ~= 0 then
				a0 = mlist
				a1 = mem64[stack + frame.mcnt]
				a2 = mem64[stack + frame.exp_bb]
				invoke cmex.export_mexb
			else
				// 2. Check .mex (4 bytes)
				t0 = mem64[stack + frame.sp_l]
				if t0 >=u 4 then
					a0 = sp_p
					a0 += t0
					a0 -= 4
					addr @a1, s_ext_mex
					a2 = 4
					invoke mem.eq
				else
					r0 = 0
				end
				if r0 ~= 0 then
					a0 = mlist
					a1 = mem64[stack + frame.mcnt]
					a2 = mem64[stack + frame.exp_bb]
					invoke cmex.export_mex_text
				else
					// 3. Check .tex (4 bytes — exports MeshExtra texture if present, else Studio 512x512 RGBA8 render!)
					t0 = mem64[stack + frame.sp_l]
					if t0 >=u 4 then
						a0 = sp_p
						a0 += t0
						a0 -= 4
						addr @a1, s_ext_tex
						a2 = 4
						invoke mem.eq
					else
						r0 = 0
					end
					if r0 ~= 0 then
						// Parse optional filename suffix hint for GPU texture format & semantic mip mode
						t0 = 0
						mem64[stack + frame.tex_fmt] = t0
						t0 = 0xFF
						mem64[stack + frame.tex_mm] = t0

						t0 = mem64[stack + frame.sp_l]
						if t0 >=u 8 then
							a0 = sp_p
							a0 += t0
							a0 -= 8
							addr @a1, s_tex_bc1
							a2 = 8
							invoke mem.eq
							if r0 ~= 0 then
								t0 = tex_core.TEX_FMT_BC1
								mem64[stack + frame.tex_fmt] = t0
							else
								t0 = mem64[stack + frame.sp_l]
								a0 = sp_p
								a0 += t0
								a0 -= 8
								addr @a1, s_tex_bc3
								a2 = 8
								invoke mem.eq
								if r0 ~= 0 then
									t0 = tex_core.TEX_FMT_BC3
									mem64[stack + frame.tex_fmt] = t0
								else
									t0 = mem64[stack + frame.sp_l]
									a0 = sp_p
									a0 += t0
									a0 -= 8
									addr @a1, s_tex_bc4
									a2 = 8
									invoke mem.eq
									if r0 ~= 0 then
										t0 = tex_core.TEX_FMT_BC4
										mem64[stack + frame.tex_fmt] = t0
										t0 = tex_mip.TEX_MIP_LINEAR
										mem64[stack + frame.tex_mm] = t0
									else
										t0 = mem64[stack + frame.sp_l]
										a0 = sp_p
										a0 += t0
										a0 -= 8
										addr @a1, s_tex_bc5
										a2 = 8
										invoke mem.eq
										if r0 ~= 0 then
											t0 = tex_core.TEX_FMT_BC5
											mem64[stack + frame.tex_fmt] = t0
											t0 = tex_mip.TEX_MIP_NORMAL
											mem64[stack + frame.tex_mm] = t0
										else
											t0 = mem64[stack + frame.sp_l]
											a0 = sp_p
											a0 += t0
											a0 -= 8
											addr @a1, s_tex_bc7
											a2 = 8
											invoke mem.eq
											if r0 ~= 0 then
												t0 = tex_core.TEX_FMT_BC7
												mem64[stack + frame.tex_fmt] = t0
											end
										end
									end
								end
							end
						end

						t0 = mem64[stack + frame.tex_fmt]
						if t0 == 0 then
							t0 = mem64[stack + frame.sp_l]
							if t0 >=u 9 then
								a0 = sp_p
								a0 += t0
								a0 -= 9
								addr @a1, s_tex_astc
								a2 = 9
								invoke mem.eq
								if r0 ~= 0 then
									t0 = tex_core.TEX_FMT_ASTC_4X4
									mem64[stack + frame.tex_fmt] = t0
								else
									t0 = mem64[stack + frame.sp_l]
									a0 = sp_p
									a0 += t0
									a0 -= 9
									addr @a1, s_tex_mask
									a2 = 9
									invoke mem.eq
									if r0 ~= 0 then
										t0 = tex_core.TEX_FMT_BC4
										mem64[stack + frame.tex_fmt] = t0
										t0 = tex_mip.TEX_MIP_LINEAR
										mem64[stack + frame.tex_mm] = t0
									end
								end
							end
						end

						t0 = mem64[stack + frame.tex_fmt]
						if t0 == 0 then
							t0 = mem64[stack + frame.sp_l]
							if t0 >=u 10 then
								a0 = sp_p
								a0 += t0
								a0 -= 10
								addr @a1, s_tex_rgba8
								a2 = 10
								invoke mem.eq
								if r0 ~= 0 then
									t0 = tex_core.TEX_FMT_RGBA8
									mem64[stack + frame.tex_fmt] = t0
								end
							end
						end

						t0 = mem64[stack + frame.tex_fmt]
						if t0 == 0 then
							t0 = mem64[stack + frame.sp_l]
							if t0 >=u 11 then
								a0 = sp_p
								a0 += t0
								a0 -= 11
								addr @a1, s_tex_normal
								a2 = 11
								invoke mem.eq
								if r0 ~= 0 then
									t0 = tex_core.TEX_FMT_BC5
									mem64[stack + frame.tex_fmt] = t0
									t0 = tex_mip.TEX_MIP_NORMAL
									mem64[stack + frame.tex_mm] = t0
								end
							end
						end

						t0 = mem64[stack + frame.tex_fmt]
						if t0 == 0 then
							t0 = mem64[stack + frame.sp_l]
							if t0 >=u 12 then
								a0 = sp_p
								a0 += t0
								a0 -= 12
								addr @a1, s_tex_foliage
								a2 = 12
								invoke mem.eq
								if r0 ~= 0 then
									t0 = tex_core.TEX_FMT_BC3
									mem64[stack + frame.tex_fmt] = t0
									t0 = tex_mip.TEX_MIP_ALPHA_COVERAGE
									mem64[stack + frame.tex_mm] = t0
								end
							end
						end

						a0 = mlist
						a1 = mem64[stack + frame.mcnt]
						a2 = mem64[stack + frame.tex_fmt]
						a3 = mem64[stack + frame.tex_mm]
						a4 = mem64[stack + frame.exp_bb]
						invoke ctex.export_tex_from_meshes_fmt
						if r0 == 1 then
							a0 = srv
							invoke _mcp_ensure_fb
							if r0 == 0 then
								r0 = abi0.REGI_ERR_OOM
							else
								a0 := r0
								a1 = mlist
								a2 = mem64[stack + frame.mcnt]
								invoke studio.render_quad_png
								addr_stack @a0, frame.tex_cfg
								a1 = ctex.TexExportCfg.SIZE
								invoke mem.zero
								movi @t0, 512
								mem32[stack + frame.tex_cfg + ctex.TexExportCfg.w] = t0:32
								mem32[stack + frame.tex_cfg + ctex.TexExportCfg.h] = t0:32
								t0 = mem64[stack + frame.tex_fmt]
								if t0 == 0 then
									t0 = tex_core.TEX_FMT_BC7
								end
								mem16[stack + frame.tex_cfg + ctex.TexExportCfg.fmt] = t0
								t0 = mem64[stack + frame.tex_mm]
								if t0 == 0xFF then
									t0 = tex_mip.TEX_MIP_SRGB_ALBEDO
								end
								mem8[stack + frame.tex_cfg + ctex.TexExportCfg.mip_mode] = t0
								if t0 == tex_mip.TEX_MIP_ALPHA_COVERAGE then
									t0 = 128
									mem8[stack + frame.tex_cfg + ctex.TexExportCfg.alpha_ref_u8] = t0
								end
								t0 = tex_core.TEX_CS_SRGB
								mem8[stack + frame.tex_cfg + ctex.TexExportCfg.color_space] = t0
								a0 = mem64[srv + McpServer.fb + studio.Framebuffer.rgba]
								addr_stack @a1, frame.tex_cfg
								a2 = mem64[stack + frame.exp_bb]
								invoke ctex.export_tex_gpu
							end
						end
					else
						// 4. Check .spk (4 bytes — Sharkk Pak bundle containing assets/model.mexb + assets/albedo_*.tex!)
						t0 = mem64[stack + frame.sp_l]
						if t0 >=u 4 then
							a0 = sp_p
							a0 += t0
							a0 -= 4
							addr @a1, s_ext_spk
							a2 = 4
							invoke mem.eq
						else
							r0 = 0
						end
						if r0 ~= 0 then
							movi @t0, EXP_CAP
							mem64[stack + frame.tmp_cap] = t0
							a0 = t0
							invoke vm.alloc_rw
							if r0 == 0 then
								r0 = abi0.REGI_ERR_OOM
							else
								mem64[stack + frame.tmp_buf] = r0
								addr_stack @a0, frame.tmp_bb
								a1 = mem64[stack + frame.tmp_buf]
								a2 = mem64[stack + frame.tmp_cap]
								invoke bb.init
								t0 = 2
								mem32[stack + frame.tmp_bb + bb.ByteBuf.flags] = t0:32

								a0 = mlist
								a1 = mem64[stack + frame.mcnt]
								addr_stack @a2, frame.tmp_bb
								invoke cmex.export_mexb
								rc_s = r0
								if rc_s == 0 then
									a0 = mem64[stack + frame.tmp_bb + bb.ByteBuf.data]
									a1 = mem64[stack + frame.tmp_bb + bb.ByteBuf.len]
									a2 = mlist
									a3 = mem64[stack + frame.mcnt]
									a4 = mem64[stack + frame.exp_bb]
									invoke cspk.export_spk_bundle
									rc_s = r0
								end

								t0 = mem32[stack + frame.tmp_bb + bb.ByteBuf.flags]
								t0 &= bb.FLAG_MMAP
								if t0 ~= 0 then
									a0 = mem64[stack + frame.tmp_bb + bb.ByteBuf.data]
									a1 = mem64[stack + frame.tmp_bb + bb.ByteBuf.cap]
									invoke vm.free
								end
								a0 = mem64[stack + frame.tmp_buf]
								a1 = mem64[stack + frame.tmp_cap]
								invoke vm.free
								r0 = rc_s
							end
						else
							r0 = 1
						end
					end
				end
			end
		end
		ret
	end

// ---- M9 Interchange Export Dispatcher (.step, .stp, .blend 504.13, .usda, .spz, .bvh, .qoi, .exr, .hdr) ----
// _mcp_export_m9(arg0=*McpServer, arg1=**EditMesh, arg2=mcnt, arg3=sp_ptr, arg4=sp_len, arg5=*ByteBuf exp_bb)
// -> ret0 = 0 (wrote into exp_bb) | 1 (not M9 ext) | <0 err
align 4
_mcp_export_m9:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(mcnt: u64, sp_l: u64, exp_bb: u64), align 16
			let srv @ abi.s0, mlist @ abi.s1, sp_p @ abi.s2, is_exr @ abi.s3
			srv = a0
			mlist = a1
			mem64[stack + frame.mcnt] = a2
			sp_p = a3
			mem64[stack + frame.sp_l] = a4
			mem64[stack + frame.exp_bb] = a5

			// 0. Check .step (5 bytes) or .stp (4 bytes) — ISO 10303-21 AP214 Manifold Solid B-Rep!
			t0 = mem64[stack + frame.sp_l]
			if t0 >=u 5 then
				a0 = sp_p
				a0 += t0
				a0 -= 5
				addr @a1, s_ext_step
				a2 = 5
				invoke mem.eq
			else
				r0 = 0
			end
			if r0 == 0 then
				t0 = mem64[stack + frame.sp_l]
				if t0 >=u 4 then
					a0 = sp_p
					a0 += t0
					a0 -= 4
					addr @a1, s_ext_stp
					a2 = 4
					invoke mem.eq
				end
			end
			if r0 ~= 0 then
				a0 = mlist
				a1 = mem64[stack + frame.mcnt]
				a2 = mem64[stack + frame.exp_bb]
				invoke step.export_step
			else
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
					invoke blnd.write_meshes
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
								a0 = srv
								a0 += McpServer.sess
								invoke ev.get_scene_meta
								a3 = r0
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
									invoke _mcp_ensure_fb
									if r0 == 0 then
										r0 = abi0.REGI_ERR_OOM
									else
										a0 := r0
										a1 = mlist
										a2 = mem64[stack + frame.mcnt]
										invoke studio.render_quad_png
										a0 = mem64[srv + McpServer.fb + studio.Framebuffer.rgba]
										movi @a1, 512
										movi @a2, 512
										a3 = mem64[stack + frame.exp_bb]
										invoke imgio.qoi_encode_rgba8
									end
								else
									// 4. Check .exr or .hdr (4 bytes; encodes directly into 8 MiB exp_bb -> atomic publish!)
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
										a0 = srv
										a1 = mlist
										a2 = mem64[stack + frame.mcnt]
										a3 = sp_p
										a4 = mem64[stack + frame.sp_l]
										a5 = mem64[stack + frame.exp_bb]
										invoke _mcp_export_sharkk
										if r0 == 1 then
											// Check .gif or .y4m turntable animation export (guard sp_l >= 4!)
											t0 = mem64[stack + frame.sp_l]
											if t0 >=u 4 then
												a0 = sp_p
												a0 += t0
												a0 -= 4
												addr @a1, s_ext_gif
												a2 = 4
												invoke mem.eq
											else
												r0 = 0
											end
											if r0 ~= 0 then
												a0 = srv
												a1 = mlist
												a2 = mem64[stack + frame.mcnt]
												a3 = animx.ANIM_KIND_GIF
												a4 = mem64[stack + frame.exp_bb]
												invoke _mcp_export_anim
											else
												t0 = mem64[stack + frame.sp_l]
												if t0 >=u 4 then
													a0 = sp_p
													a0 += t0
													a0 -= 4
													addr @a1, s_ext_y4m
													a2 = 4
													invoke mem.eq
												else
													r0 = 0
												end
												if r0 ~= 0 then
													a0 = srv
													a1 = mlist
													a2 = mem64[stack + frame.mcnt]
													a3 = animx.ANIM_KIND_Y4M
													a4 = mem64[stack + frame.exp_bb]
													invoke _mcp_export_anim
												else
													r0 = 1
												end
											end
										end
									else
										// If stem contains "pathtrace" / "path_trace" / "hdr", render true linear HDR f32 beauty buffer!
										t0 = mem64[stack + frame.sp_l]
										t0 -= 4
										a0 = sp_p
										a1 = t0
										addr @a2, s_pt_sub
										a3 = 9
										invoke strings.find_substr
										if r1 == 0 then
											t0 = mem64[stack + frame.sp_l]
											t0 -= 4
											a0 = sp_p
											a1 = t0
											addr @a2, s_pt_sub2
											a3 = 10
											invoke strings.find_substr
										end
										if r1 == 0 then
											t0 = mem64[stack + frame.sp_l]
											t0 -= 4
											a0 = sp_p
											a1 = t0
											addr @a2, s_hdr_sub
											a3 = 3
											invoke strings.find_substr
										end
										if r1 ~= 0 then
											a0 = srv
											a0 += McpServer.sess
											invoke ev.get_scene_meta
											a4 = r0
											a0 = mlist
											a1 = mem64[stack + frame.mcnt]
											a2 = is_exr
											a3 = mem64[stack + frame.exp_bb]
											invoke _mcp_export_pt_hdr
										else
											a0 = srv
											invoke _mcp_ensure_fb
											if r0 == 0 then
												r0 = abi0.REGI_ERR_OOM
											else
												a0 := r0
												a1 = mlist
												a2 = mem64[stack + frame.mcnt]
												invoke studio.render_quad_png

												a0 = mem64[srv + McpServer.fb + studio.Framebuffer.rgba]
												movi @a1, 512
												movi @a2, 512
												a3 = mem64[stack + frame.exp_bb]
												if is_exr == 1 then
													invoke imgio.exr_encode_rgba8
												else
													invoke imgio.hdr_encode_rgba8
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
		ret
	end

// ---- JSON-RPC 2.0 Request Dispatcher ----

// mcp_handle_line(arg0=*McpServer, arg1=line_ptr, arg2=line_len, arg3=*u64 out_ptr_out) -> ret0=resp_len (0=silent)
align 4
handle_line:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(doc: u8[32], jw: u8[32], text_bb: u8[32], imgs_bb: u8[32], auto_tx: u8[64], inv_l: u8[96], line_p: u64, line_l: u64, id_tok: i64, m_tok: i64, p_tok: i64, name_tok: i64, args_tok: i64, inl_flag: u64, is_err: u64, out_arr_tok: i64, out_idx: u64, out_cnt: u64, rev_ptr: u64, acq_rev: u64, old_rev: u64, use_open_tx: u64, was_dirty: u64, src_len: u64, base_id: u64, tmp_len: u64), align 16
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
			movi @a2, RESP_CAP
			invoke js.writer_init

			// Parse JSON-RPC request line (up to 4096 tokens!)
			a0 = mem64[stack + frame.line_p]
			a1 = mem64[stack + frame.line_l]
			a2 = mem64[srv + McpServer.work_base]
			movi @a3, MAX_TOKS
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
							// Negotiate MCP protocol version (2024-11-05 .. 2026-07-28; default 2024-11-05)
							t0 = 0
							mem64[stack + frame.args_tok] = t0
							a0 = docp
							a1 = 0
							addr @a2, s_k_params
							invoke js.object_get
							if r0 >=s 0 then
								a1 = r0
								a0 = docp
								addr @a2, s_k_proto_ver
								invoke js.object_get
								if r0 >=s 0 then
									mem64[stack + frame.p_tok] = r0
									a1 = r0
									a0 = docp
									addr @a2, s_v_2026_07
									invoke js.token_equals
									if r0 ~= 0 then
										addr @t0, s_v_2026_07
										mem64[stack + frame.args_tok] = t0
									else
										a0 = docp
										a1 = mem64[stack + frame.p_tok]
										addr @a2, s_v_2025_11
										invoke js.token_equals
										if r0 ~= 0 then
											addr @t0, s_v_2025_11
											mem64[stack + frame.args_tok] = t0
										else
											a0 = docp
											a1 = mem64[stack + frame.p_tok]
											addr @a2, s_v_2025_06
											invoke js.token_equals
											if r0 ~= 0 then
												addr @t0, s_v_2025_06
												mem64[stack + frame.args_tok] = t0
											else
												a0 = docp
												a1 = mem64[stack + frame.p_tok]
												addr @a2, s_v_2025_03
												invoke js.token_equals
												if r0 ~= 0 then
													addr @t0, s_v_2025_03
													mem64[stack + frame.args_tok] = t0
												end
											end
										end
									end
								end
							end
							t0 = mem64[stack + frame.args_tok]
							if t0 == 0 then
								a0 = jwp
								addr @a1, s_res_init_tail
								addr @a2, s_res_init_tail_end
								a2 -= a1
								invoke js.writer_raw
							else
								a0 = jwp
								addr @a1, s_res_init_pre
								addr @a2, s_res_init_pre_end
								a2 -= a1
								invoke js.writer_raw
								a0 = jwp
								a1 = mem64[stack + frame.args_tok]
								a2 = 10
								invoke js.writer_raw
								a0 = jwp
								addr @a1, s_res_init_post
								addr @a2, s_res_init_post_end
								a2 -= a1
								invoke js.writer_raw
							end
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
										a0 = docp
										a1 = mem64[stack + frame.m_tok]
										addr @a2, s_m_discover
										invoke js.token_equals
										if r0 ~= 0 then
											a0 = jwp
											addr @a1, s_res_discover_tail
											addr @a2, s_res_discover_tail_end
											a2 -= a1
											invoke js.writer_raw
										else
											a0 = docp
											a1 = mem64[stack + frame.m_tok]
											addr @a2, s_m_res_list
											invoke js.token_equals
											if r0 ~= 0 then
												a0 = jwp
												addr @a1, s_res_empty_res
												addr @a2, s_res_empty_res_end
												a2 -= a1
												invoke js.writer_raw
											else
												a0 = docp
												a1 = mem64[stack + frame.m_tok]
												addr @a2, s_m_prm_list
												invoke js.token_equals
												if r0 ~= 0 then
													a0 = jwp
													addr @a1, s_res_empty_prm
													addr @a2, s_res_empty_prm_end
													a2 -= a1
													invoke js.writer_raw
												else
													a0 = jwp
													addr @a1, s_rpc_err_method
													addr @a2, s_rpc_err_method_end
													a2 -= a1
													invoke js.writer_raw
												end
											end
										end
									else
										// ==== tools/call ====
										a0 = tbb
										a1 = mem64[srv + McpServer.work_base]
										movi @t0, McpScratch.text
										a1 += t0
										movi @a2, TEXT_CAP
										invoke bb.init

										addr_stack @a0, frame.imgs_bb
										a1 = mem64[srv + McpServer.work_base]
										movi @t0, McpScratch.imgs
										a1 += t0
										movi @a2, IMGS_CAP
										invoke bb.init

										t0 = 0
										mem64[stack + frame.is_err] = t0
										mem32[srv + McpServer.req_view] = t0:32
										mem32[srv + McpServer.req_size] = t0:32
										t0 = -1
										mem64[stack + frame.name_tok] = t0
										mem64[stack + frame.args_tok] = t0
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

											// ---- Dispatch Tool Verb: eval | inspect | tx | export (reject unknown!) ----
											t0 = mem64[stack + frame.name_tok]
											if t0 <s 0 then
												t0 = 1
												mem64[stack + frame.is_err] = t0
												a0 = tbb
												addr @a1, s_err_bad_tool
												addr @a2, s_err_bad_tool_end
												a2 -= a1
												invoke bb.push_bytes
											else
												a0 = docp
												a1 = t0
												addr @a2, s_t_eval
												invoke js.token_equals
												if r0 ~= 0 then
													// ==== VERB 1: eval ====
													a0 = srv
													a1 = docp
													a2 = mem64[stack + frame.args_tok]
													invoke _mcp_parse_view_size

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
														movi @a3, SRC_CAP - 1
														invoke js.unescape
														if r0 <s 0 then
															t0 = 1
															mem64[stack + frame.is_err] = t0
														else
															mem64[stack + frame.src_len] = r0

															// Check optional "tx" arg: require tx_open != 0 AND exact match "tx1"
															t0 = 0
															mem64[stack + frame.use_open_tx] = t0
															a0 = docp
															a1 = mem64[stack + frame.args_tok]
															addr @a2, s_k_tx
															invoke js.object_get
															if r0 >=s 0 then
																mem64[stack + frame.out_arr_tok] = r0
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
																	a0 = docp
																	a1 = mem64[stack + frame.out_arr_tok]
																	addr @a2, s_tx1
																	invoke js.token_equals
																	if r0 ~= 0 then
																		t0 = 1
																		mem64[stack + frame.use_open_tx] = t0
																	else
																		t0 = 1
																		mem64[stack + frame.is_err] = t0
																		a0 = tbb
																		addr @a1, s_err_bad_tx
																		addr @a2, s_err_bad_tx_end
																		a2 -= a1
																		invoke bb.push_bytes
																	end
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
																	invoke pev.bus_emit

																	a0 = mem64[srv + McpServer.work_base]
																	movi @t1, McpScratch.tx_sess
																	a0 += t1
																	a1 = srv
																	a1 += McpServer.open_tx
																	a2 = mem64[srv + McpServer.work_base]
																	movi @t1, McpScratch.src
																	a2 += t1
																	a3 = mem64[stack + frame.src_len]
																	a4 = tbb
																	invoke ev.run_script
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
																	invoke pev.bus_emit
																else
																	// Check optional "base" CAS pin (strictly reject malformed rev — NEVER fall through to ANY_BASE!)
																	movi @t0, store.ANY_BASE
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
																		if r0 <=s 0 then
																			r1 = 0
																		else
																			a1 = r0
																			a0 = mem64[srv + McpServer.work_base]
																			movi @t1, McpScratch.exp
																			a0 += t1
																			invoke _parse_rev_str
																		end
																		if r1 == 0 then
																			t0 = 1
																			mem64[stack + frame.is_err] = t0
																			a0 = tbb
																			addr @a1, s_err_bad_rev
																			addr @a2, s_err_bad_rev_end
																			a2 -= a1
																			invoke bb.push_bytes
																		else
																			mem64[stack + frame.base_id] = r0
																		end
																	end

																	// Begin auto_tx (only when base was absent or parsed validly)
																	t0 = mem64[stack + frame.is_err]
																	if t0 == 0 then
																		a0 = srv
																		addr_stack @a1, frame.auto_tx
																		a2 = mem64[stack + frame.base_id]
																		invoke store.tx_begin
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
																			invoke pev.bus_emit

																			a0 = srv
																			a0 += McpServer.sess
																			addr_stack @a1, frame.auto_tx
																			a2 = mem64[srv + McpServer.work_base]
																			movi @t1, McpScratch.src
																			a2 += t1
																			a3 = mem64[stack + frame.src_len]
																			a4 = tbb
																			invoke ev.run_script
																			if r0 ~= 0 then
																				t0 = 1
																				mem64[stack + frame.is_err] = t0
																				a0 = srv
																				addr_stack @a1, frame.auto_tx
																				invoke store.tx_abort
																				a0 = srv
																				a0 += McpServer.bus
																				a1 = abi0.EventKind.AGENT_OP_END
																				a2 = 0
																				addr @a3, s_ev_eval
																				a4 = 4
																				invoke pev.bus_emit
																			else
																				t0 = mem32[stack + frame.auto_tx + store.StoreTx.dirty]
																				mem64[stack + frame.was_dirty] = t0

																				a0 = srv
																				addr_stack @a1, frame.auto_tx
																				invoke store.tx_commit
																				if r1 ~= 0 then
																					t0 = 1
																					mem64[stack + frame.is_err] = t0
																					a0 = srv
																					a0 += McpServer.bus
																					a1 = abi0.EventKind.AGENT_OP_END
																					a2 = 0
																					addr @a3, s_ev_eval
																					a4 = 4
																					invoke pev.bus_emit
																				else
																					mem64[stack + frame.rev_ptr] = r0
																					a0 := r0
																					invoke ev.session_mark_committed
																					// Auto-lint critique on mutating eval (0 bytes emitted when clean!)
																					t0 = mem64[stack + frame.was_dirty]
																					if t0 ~= 0 then
																						a0 = srv
																						a1 = mem64[stack + frame.rev_ptr]
																						a2 = tbb
																						invoke _mcp_auto_lint
																					end

																					a0 = mem64[stack + frame.rev_ptr]
																					a2 = mem64[a0 + abi0.Revision.revision_id]
																					a0 = srv
																					a0 += McpServer.bus
																					a1 = abi0.EventKind.REVISION_COMMITTED
																					addr @a3, s_ev_eval
																					a4 = 4
																					invoke pev.bus_emit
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
																					invoke pev.bus_emit
																					// Drain deferred EBR objects from prior epochs
																					t0 = mem64[srv + store.Store.reclaim_epoch]
																					if t0 >=u 1 then
																						a0 = srv
																						a1 = t0
																						a1 -= 1
																						invoke store.reclaim_drain
																					end
																					// Process optional fused out[] array (supports multiple inline PNGs!)
																					a0 = docp
																					a1 = mem64[stack + frame.args_tok]
																					addr @a2, s_k_out
																					invoke js.object_get
																					if r0 >=s 0 then
																						mem64[stack + frame.out_arr_tok] = r0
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
																								movi @a3, 4095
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
																									addr_stack @a5, frame.imgs_bb
																									invoke export_artifact
																									if r0 ~= 0 then
																										t0 = 1
																										mem64[stack + frame.is_err] = t0
																										t0 = abi0.REGI_ERR_INVAL
																										if r0 == t0 then
																											addr @a1, s_err_exp_inval
																											addr @a2, s_err_exp_inval_end
																										else
																											addr @a1, s_err_io
																											addr @a2, s_err_io_end
																										end
																										a0 = tbb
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

																					// Emit sync: staleness footer if prior render/export is now stale (0 bytes when fresh!)
																					t0 = mem64[stack + frame.is_err]
																					if t0 == 0 then
																						a0 = mem64[stack + frame.rev_ptr]
																						a1 = mem64[a0 + abi0.Revision.revision_id]
																						a0 = srv
																						a2 = tbb
																						invoke _mcp_append_sync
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
														invoke pev.bus_emit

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
															invoke topics.lookup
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
															// Resolve pinned "rev" strictly (reject if supplied & missing!) or head when omitted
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
																		invoke store.revision_acquire_by_id
																		if r0 ~= 0 then
																			mem64[stack + frame.rev_ptr] = r0
																			mem64[stack + frame.acq_rev] = r0
																		end
																	end
																end
																t0 = mem64[stack + frame.acq_rev]
																if t0 == 0 then
																	t0 = 1
																	mem64[stack + frame.is_err] = t0
																	a0 = tbb
																	addr @a1, s_err_bad_rev
																	addr @a2, s_err_bad_rev_end
																	a2 -= a1
																	invoke bb.push_bytes
																end
															else
																a0 = srv
																invoke store.head_acquire
																mem64[stack + frame.rev_ptr] = r0
																mem64[stack + frame.acq_rev] = r0
															end

															t0 = mem64[stack + frame.is_err]
															if t0 == 0 then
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
																	a2 = r0
																	a0 = mem64[stack + frame.rev_ptr]
																	a1 = mem64[srv + McpServer.work_base]
																	movi @t0, McpScratch.src
																	a1 += t0
																	a3 = tbb
																	mem64[stack + frame.tmp_len] = a2
																	invoke _mcp_inspect_project
																	if r0 == 2 then
																		t0 = 1
																		mem64[stack + frame.is_err] = t0
																	elseif r0 == 0 then
																		a1 = mem64[stack + frame.tmp_len]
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
																		invoke ev.observe_revision
																		a0 = mem64[stack + frame.rev_ptr]
																		a2 = mem64[a0 + abi0.Revision.revision_id]
																		a0 = srv
																		a1 = tbb
																		invoke _mcp_check_lint_emit
																	end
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
																		if r0 <=s 0 then
																			t0 = 1
																			mem64[stack + frame.is_err] = t0
																			a0 = tbb
																			addr @a1, s_err_bad_rev
																			addr @a2, s_err_bad_rev_end
																			a2 -= a1
																			invoke bb.push_bytes
																		else
																			a1 = r0
																			a0 = mem64[srv + McpServer.work_base]
																			movi @t0, McpScratch.src
																			a0 += t0
																			invoke _parse_rev_str
																			if r1 == 0 then
																				t0 = 1
																				mem64[stack + frame.is_err] = t0
																				a0 = tbb
																				addr @a1, s_err_bad_rev
																				addr @a2, s_err_bad_rev_end
																				a2 -= a1
																				invoke bb.push_bytes
																			else
																				mem64[stack + frame.base_id] = r0
																				a1 = r0
																				a0 = srv
																				invoke store.revision_acquire_by_id
																				if r0 == 0 then
																					t0 = 1
																					mem64[stack + frame.is_err] = t0
																					a0 = tbb
																					addr @a1, s_err_bad_rev
																					addr @a2, s_err_bad_rev_end
																					a2 -= a1
																					invoke bb.push_bytes
																				else
																					mem64[stack + frame.old_rev] = r0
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

																					// Emit real +Name / ~Name / -Name diff!
																					a0 = mem64[stack + frame.old_rev]
																					a1 = mem64[stack + frame.rev_ptr]
																					a2 = tbb
																					invoke _mcp_diff_revisions

																					a0 = srv
																					a1 = mem64[stack + frame.old_rev]
																					invoke store.revision_release
																				end
																			end
																		end
																	else
																		// inspect(id: "<Name>") — rich V/F/WT/NM/B/g/vol/size=(dx,dy,dz)!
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
																			invoke store.find_by_name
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
																				invoke em.compute_invariants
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

																				a0 = tbb
																				addr @a1, s_rec_nm
																				a2 = 4
																				invoke bb.push_bytes
																				addr_stack @t0, frame.inv_l
																				a1 = mem32[t0 + abi0.MeshInvariants.nm_edges]
																				a0 = tbb
																				invoke bb.push_u64_dec

																				a0 = tbb
																				addr @a1, s_rec_b
																				a2 = 3
																				invoke bb.push_bytes
																				addr_stack @t0, frame.inv_l
																				a1 = mem32[t0 + abi0.MeshInvariants.b_edges]
																				a0 = tbb
																				invoke bb.push_u64_dec

																				a0 = tbb
																				addr @a1, s_rec_g
																				a2 = 3
																				invoke bb.push_bytes
																				addr_stack @t0, frame.inv_l
																				a1 = mem32[t0 + abi0.MeshInvariants.genus]
																				movi @t1, 0x80000000
																				if a1 >=u t1 then
																					movi @t1, 0xFFFFFFFF00000000
																					a1 |= t1
																				end
																				a0 = tbb
																				invoke bb.push_i64_dec

																				a0 = tbb
																				addr @a1, s_rec_vol
																				a2 = 5
																				invoke bb.push_bytes
																				addr_stack @t0, frame.inv_l
																				a1 = mem64[t0 + abi0.MeshInvariants.volume]
																				a0 = tbb
																				invoke iou.push_f64_short

																				a0 = tbb
																				addr @a1, s_rec_size
																				a2 = 7
																				invoke bb.push_bytes
																				addr_stack @t0, frame.inv_l
																				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
																				a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
																				invoke fm.sub
																				a0 := r0
																				invoke fm.canon_zero
																				a1 := r0
																				a0 = tbb
																				invoke iou.push_f64_short
																				a0 = tbb
																				a1 = ','
																				invoke bb.push_u8
																				addr_stack @t0, frame.inv_l
																				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
																				a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
																				invoke fm.sub
																				a0 := r0
																				invoke fm.canon_zero
																				a1 := r0
																				a0 = tbb
																				invoke iou.push_f64_short
																				a0 = tbb
																				a1 = ','
																				invoke bb.push_u8
																				addr_stack @t0, frame.inv_l
																				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
																				a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
																				invoke fm.sub
																				a0 := r0
																				invoke fm.canon_zero
																				a1 := r0
																				a0 = tbb
																				invoke iou.push_f64_short
																				a0 = tbb
																				a1 = ')'
																				invoke bb.push_u8
																			end
																		else
																			a0 = mem64[stack + frame.rev_ptr]
																			a1 = tbb
																			a2 = 0
																			invoke ev.observe_revision
																		end
																	end
																end
															end
															a1 = mem64[stack + frame.acq_rev]
															if a1 ~= 0 then
																a0 = srv
																invoke store.revision_release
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
														invoke pev.bus_emit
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
																a0 = tbb
																addr @a1, s_err_bad_action
																addr @a2, s_err_bad_action_end
																a2 -= a1
																invoke bb.push_bytes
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
																	invoke pev.bus_emit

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
																		movi @a2, store.ANY_BASE
																		invoke store.tx_begin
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
																			invoke _mcp_tx_sess_begin
																			if r0 ~= 0 then
																				a0 = srv
																				a1 = srv
																				a1 += McpServer.open_tx
																				invoke store.tx_abort
																				t0 = 1
																				mem64[stack + frame.is_err] = t0
																				a0 = tbb
																				addr @a1, s_err_oom
																				addr @a2, s_err_oom_end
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
																	end

																	a0 = srv
																	a0 += McpServer.bus
																	a1 = abi0.EventKind.AGENT_OP_END
																	a2 = 0
																	addr @a3, s_ev_tx_begin
																	a4 = 8
																	invoke pev.bus_emit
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
																		invoke pev.bus_emit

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
																			a0 = docp
																			a1 = mem64[stack + frame.args_tok]
																			addr @a2, s_k_tx
																			invoke js.object_get
																			if r0 >=s 0 then
																				a1 = r0
																				a0 = docp
																				addr @a2, s_tx1
																				invoke js.token_equals
																				if r0 == 0 then
																					t0 = 1
																					mem64[stack + frame.is_err] = t0
																					a0 = tbb
																					addr @a1, s_err_bad_tx
																					addr @a2, s_err_bad_tx_end
																					a2 -= a1
																					invoke bb.push_bytes
																				end
																			end
																		end

																		t0 = mem64[stack + frame.is_err]
																		if t0 ~= 0 then
																			a0 = srv
																			a0 += McpServer.bus
																			a1 = abi0.EventKind.AGENT_OP_END
																			a2 = 0
																			addr @a3, s_ev_commit
																			a4 = 9
																			invoke pev.bus_emit
																		else
																			a0 = srv
																			a1 = srv
																			a1 += McpServer.open_tx
																			invoke store.tx_commit
																			t0 = 0
																			mem32[srv + McpServer.tx_open] = t0:32
																			if r1 ~= 0 then
																				a0 = srv
																				a1 = srv
																				a1 += McpServer.open_tx
																				invoke store.tx_abort
																				a0 = srv
																				invoke _mcp_tx_sess_abort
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
																				invoke pev.bus_emit
																			else
																				mem64[stack + frame.rev_ptr] = r0
																				a0 := r0
																				invoke ev.session_mark_committed
																				a0 = srv
																				invoke _mcp_tx_sess_commit
																				a0 = mem64[stack + frame.rev_ptr]
																				a2 = mem64[a0 + abi0.Revision.revision_id]
																				a0 = srv
																				a0 += McpServer.bus
																				a1 = abi0.EventKind.REVISION_COMMITTED
																				addr @a3, s_ev_commit
																				a4 = 9
																				invoke pev.bus_emit
																				a0 = mem64[stack + frame.rev_ptr]
																				a2 = mem64[a0 + abi0.Revision.revision_id]
																				a0 = srv
																				a0 += McpServer.bus
																				a1 = abi0.EventKind.AGENT_OP_END
																				addr @a3, s_ev_commit
																				a4 = 9
																				invoke pev.bus_emit
																				t0 = mem64[srv + store.Store.reclaim_epoch]
																				if t0 >=u 1 then
																					a0 = srv
																					a1 = t0
																					a1 -= 1
																					invoke store.reclaim_drain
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
																			invoke pev.bus_emit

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
																				a0 = docp
																				a1 = mem64[stack + frame.args_tok]
																				addr @a2, s_k_tx
																				invoke js.object_get
																				if r0 >=s 0 then
																					a1 = r0
																					a0 = docp
																					addr @a2, s_tx1
																					invoke js.token_equals
																					if r0 == 0 then
																						t0 = 1
																						mem64[stack + frame.is_err] = t0
																						a0 = tbb
																						addr @a1, s_err_bad_tx
																						addr @a2, s_err_bad_tx_end
																						a2 -= a1
																						invoke bb.push_bytes
																					end
																				end
																				t0 = mem64[stack + frame.is_err]
																				if t0 == 0 then
																					a0 = srv
																					a1 = srv
																					a1 += McpServer.open_tx
																					invoke store.tx_abort
																					a0 = srv
																					invoke _mcp_tx_sess_abort
																					t0 = 0
																					mem32[srv + McpServer.tx_open] = t0:32
																					a0 = tbb
																					addr @a1, s_tx_aborted
																					addr @a2, s_tx_aborted_end
																					a2 -= a1
																					invoke bb.push_bytes
																				end
																			end

																			a0 = srv
																			a0 += McpServer.bus
																			a1 = abi0.EventKind.AGENT_OP_END
																			a2 = 0
																			addr @a3, s_ev_tx_abort
																			a4 = 8
																			invoke pev.bus_emit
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
																				invoke pev.bus_emit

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
																					invoke pev.bus_emit
																				else
																					a1 = r0
																					a0 = docp
																					a2 = mem64[srv + McpServer.work_base]
																					movi @t0, McpScratch.src
																					a2 += t0
																					a3 = 64
																					invoke js.unescape
																					if r0 <=s 0 then
																						r1 = 0
																					else
																						a1 = r0
																						a0 = mem64[srv + McpServer.work_base]
																						movi @t0, McpScratch.src
																						a0 += t0
																						invoke _parse_rev_str
																					end
																					if r1 == 0 then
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
																						invoke pev.bus_emit
																					else
																						mem64[stack + frame.base_id] = r0
																						a1 = r0
																						a0 = srv
																						invoke store.restore_revision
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
																							invoke pev.bus_emit
																						else
																							mem64[stack + frame.rev_ptr] = r0
																							a2 = mem64[r0 + abi0.Revision.revision_id]
																							a0 = srv
																							a0 += McpServer.bus
																							a1 = abi0.EventKind.REVISION_COMMITTED
																							addr @a3, s_ev_restore
																							a4 = 10
																							invoke pev.bus_emit
																							a0 = mem64[stack + frame.rev_ptr]
																							a2 = mem64[a0 + abi0.Revision.revision_id]
																							a0 = srv
																							a0 += McpServer.bus
																							a1 = abi0.EventKind.AGENT_OP_END
																							addr @a3, s_ev_restore
																							a4 = 10
																							invoke pev.bus_emit
																							t0 = mem64[srv + store.Store.reclaim_epoch]
																							if t0 >=u 1 then
																								a0 = srv
																								a1 = t0
																								a1 -= 1
																								invoke store.reclaim_drain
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
																				end
																			else
																				a0 = docp
																				a1 = mem64[stack + frame.out_arr_tok]
																				addr @a2, s_act_cancel
																				invoke js.token_equals
																				if r0 ~= 0 then
																					t0 = 1
																					mem64[stack + frame.is_err] = t0
																					a0 = tbb
																					addr @a1, s_err_cancel
																					addr @a2, s_err_cancel_end
																					a2 -= a1
																					invoke bb.push_bytes
																				else
																					t0 = 1
																					mem64[stack + frame.is_err] = t0
																					a0 = tbb
																					addr @a1, s_err_bad_action
																					addr @a2, s_err_bad_action_end
																					a2 -= a1
																					invoke bb.push_bytes
																				end
																			end
																		end
																	end
																end
															end
														else
															// Explicitly check s_t_export — reject unknown tool names!
															a0 = docp
															a1 = mem64[stack + frame.name_tok]
															addr @a2, s_t_export
															invoke js.token_equals
															if r0 == 0 then
																t0 = 1
																mem64[stack + frame.is_err] = t0
																a0 = tbb
																addr @a1, s_err_bad_tool
																addr @a2, s_err_bad_tool_end
																a2 -= a1
																invoke bb.push_bytes
															else
																// ==== VERB 4: export ====
																a0 = srv
																a0 += McpServer.bus
																a1 = abi0.EventKind.AGENT_OP_BEGIN
																a2 = 0
																addr @a3, s_ev_export
																a4 = 6
																invoke pev.bus_emit

																a0 = srv
																a1 = docp
																a2 = mem64[stack + frame.args_tok]
																invoke _mcp_parse_view_size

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
																	movi @a3, 4095
																	invoke js.unescape
																	if r0 <=s 0 then
																		t0 = 1
																		mem64[stack + frame.is_err] = t0
																		a0 = tbb
																		addr @a1, s_err_io
																		addr @a2, s_err_io_end
																		a2 -= a1
																		invoke bb.push_bytes
																	else
																		mem64[stack + frame.tmp_len] = r0

																		// Resolve pinned "rev" strictly (reject if supplied & missing!) or head when omitted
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
																					invoke store.revision_acquire_by_id
																					if r0 ~= 0 then
																						mem64[stack + frame.rev_ptr] = r0
																						mem64[stack + frame.acq_rev] = r0
																					end
																				end
																			end
																			t0 = mem64[stack + frame.acq_rev]
																			if t0 == 0 then
																				t0 = 1
																				mem64[stack + frame.is_err] = t0
																				a0 = tbb
																				addr @a1, s_err_bad_rev
																				addr @a2, s_err_bad_rev_end
																				a2 -= a1
																				invoke bb.push_bytes
																			end
																		else
																			a0 = srv
																			invoke store.head_acquire
																			mem64[stack + frame.rev_ptr] = r0
																			mem64[stack + frame.acq_rev] = r0
																		end

																		t0 = mem64[stack + frame.is_err]
																		if t0 == 0 then
																			a0 = srv
																			a1 = mem64[stack + frame.rev_ptr]
																			a2 = mem64[srv + McpServer.work_base]
																			movi @t0, McpScratch.src
																			a2 += t0
																			a3 = mem64[stack + frame.tmp_len]
																			a4 = mem64[stack + frame.inl_flag]
																			addr_stack @a5, frame.imgs_bb
																			invoke export_artifact
																			if r0 ~= 0 then
																				t0 = 1
																				mem64[stack + frame.is_err] = t0
																				t0 = abi0.REGI_ERR_INVAL
																				if r0 == t0 then
																					addr @a1, s_err_exp_inval
																					addr @a2, s_err_exp_inval_end
																				else
																					addr @a1, s_err_io
																					addr @a2, s_err_io_end
																				end
																				a0 = tbb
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
																		end
																		a1 = mem64[stack + frame.acq_rev]
																		if a1 ~= 0 then
																			a0 = srv
																			invoke store.revision_release
																			t0 = 0
																			mem64[stack + frame.acq_rev] = t0
																		end
																	end
																end
																a0 = srv
																a0 += McpServer.bus
																a1 = abi0.EventKind.AGENT_OP_END
																a2 = 0
																addr @a3, s_ev_export
																a4 = 6
																invoke pev.bus_emit
															end
														end
													end
												end
											end
										end

										// ---- Wrap MCP tool result envelope (text + 0..N inline base64 PNGs!) ----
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

										// Close text content object "}"
										a0 = jwp
										addr @a1, s_brace_close
										a2 = 1
										invoke js.writer_raw

										// Emit all accumulated inline PNG image blocks (only on success)
										t0 = mem64[stack + frame.is_err]
										if t0 == 0 then
											addr_stack @a0, frame.imgs_bb
											invoke bb.len
											if r0 >u 0 then
												a2 = r0
												a0 = jwp
												a1 = mem64[srv + McpServer.work_base]
												movi @t0, McpScratch.imgs
												a1 += t0
												invoke js.writer_raw
											end
										end

										a0 = jwp
										addr @a1, s_res_arr_close
										addr @a2, s_res_arr_close_end
										a2 -= a1
										invoke js.writer_raw

										// Optional JSONL telemetry log (--log <path>)
										t0 = mem32[srv + McpServer.log_fd]
										movi @t1, 0x80000000
										if t0 <u t1 then
											a1 = 0
											a2 = 0
											t0 = mem64[stack + frame.name_tok]
											if t0 >=s 0 then
												t1 = t0
												t0 <<= 4
												t1 <<= 3
												t0 += t1
												a0 = mem64[docp + js.JsonDoc.tokens]
												t0 += a0
												a1 = mem32[t0 + js.JsonToken.start]
												a2 = mem32[t0 + js.JsonToken.end_off]
												a2 -= a1
												t1 = mem64[docp + js.JsonDoc.src]
												a1 += t1
											end
											a0 = mem64[srv + store.Store.head_rev]
											if a0 ~= 0 then
												a3 = mem64[a0 + abi0.Revision.revision_id]
											else
												a3 = 0
											end
											t0 = mem64[stack + frame.is_err]
											if t0 == 0 then
												a4 = 1
											else
												a4 = 0
											end
											a0 = srv
											invoke _mcp_log_call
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
run_stdio:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(br: u8[48], resp_p: u64, lbuf_p: u64, drain_rc: i64), align 16
			let srv @ abi.s0, brp @ abi.s1, rbufp @ abi.s2
			srv = a0
			addr_stack @brp, frame.br

			// Allocate 64 KiB read + 1 MiB NDJSON line buffer via vm.alloc_rw (1,114,112 B)
			movi @a0, STDIO_BUF_TOTAL
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				rbufp = r0
				t0 = r0
				movi @a0, STDIO_READ_CAP
				t0 += a0
				mem64[stack + frame.lbuf_p] = t0

				a0 = brp
				a1 = 0
				a2 = rbufp
				movi @a3, STDIO_READ_CAP
				invoke io.reader_init

				repeat
					a0 = brp
					a1 = mem64[stack + frame.lbuf_p]
					movi @a2, STDIO_LINE_CAP
					invoke io.reader_read_line
					t0 = -sys.ENOSPC
					if r0 == t0 then
						// Drain oversized frame cleanly until newline or EOF, then emit JSON-RPC -32600!
						while r0 == t0 do
							a0 = brp
							a1 = mem64[stack + frame.lbuf_p]
							movi @a2, STDIO_LINE_CAP
							invoke io.reader_read_line
							t0 = -sys.ENOSPC
						end
						mem64[stack + frame.drain_rc] = r0
						a0 = 1
						addr @a1, s_rpc_err_toolarge
						addr @a2, s_rpc_err_toolarge_end
						a2 -= a1
						invoke linux.write_all
						t0 = mem64[stack + frame.drain_rc]
						if t0 <=s 0 then
							break
						end
					elseif r0 <=s 0 then
						break
					else
						a2 = r0
						a0 = srv
						a1 = mem64[stack + frame.lbuf_p]
						addr_stack @a3, frame.resp_p
						invoke handle_line
						if r0 >u 0 then
							a2 = r0
							a0 = 1
							a1 = mem64[stack + frame.resp_p]
							invoke linux.write_all
						end
					end
				until srv == 0

				a0 = rbufp
				movi @a1, STDIO_BUF_TOTAL
				invoke vm.free
				r0 = 0
			end
		end
		ret
	end

// ---- Direct CLI Eval + Optional Repeatable Exports & Lint ----

// mcp_cli_eval(arg0=*McpServer, arg1=src_ptr, arg2=src_len, arg3=out_path_ptr_or_0, arg4=out_path_len) -> ret0=0 ok / 1 err
align 4
cli_eval:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tx: u8[64], tbb: u8[32], revp: u64), align 16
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
			movi @a2, TEXT_CAP
			invoke bb.init

			a0 = srv
			addr_stack @a1, frame.tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin

			a0 = srv
			a0 += McpServer.sess
			addr_stack @a1, frame.tx
			a2 = srcp
			a3 = srcl
			addr_stack @a4, frame.tbb
			invoke ev.run_script
			if r0 ~= 0 then
				// Print error to stderr (fd=2) & abort tx
				addr_stack @a0, frame.tbb
				invoke bb.len
				a2 = r0
				a0 = 2
				a1 = mem64[srv + McpServer.work_base]
				movi @t0, McpScratch.text
				a1 += t0
				invoke linux.write_all
				a0 = srv
				addr_stack @a1, frame.tx
				invoke store.tx_abort
				r0 = 1
			else
				a0 = srv
				addr_stack @a1, frame.tx
				invoke store.tx_commit
				mem64[stack + frame.revp] = r0
				a2 = mem64[r0 + abi0.Revision.revision_id]
				a0 = srv
				a0 += McpServer.bus
				a1 = abi0.EventKind.REVISION_COMMITTED
				addr @a3, s_ev_eval
				a4 = 4
				invoke pev.bus_emit
				a0 = mem64[stack + frame.revp]
				a2 = mem64[a0 + abi0.Revision.revision_id]
				a0 = srv
				addr_stack @a1, frame.tbb
				invoke _mcp_check_lint_emit

				// Print eval output to stdout (fd=1)
				addr_stack @a0, frame.tbb
				invoke bb.len
				if r0 >u 0 then
					a2 = r0
					a0 = 1
					a1 = mem64[srv + McpServer.work_base]
					movi @t0, McpScratch.text
					a1 += t0
					invoke linux.write_all
				end

				// Optional CLI --out artifact export
				if outp ~= 0 then
					a0 = srv
					a1 = mem64[stack + frame.revp]
					a2 = outp
					a3 = outl
					a4 = 0
					a5 = 0
					invoke export_artifact
					if r0 ~= 0 then
						t0 = abi0.REGI_ERR_INVAL
						if r0 == t0 then
							addr @a1, s_err_exp_inval
							addr @a2, s_err_exp_inval_end
						else
							addr @a1, s_err_io
							addr @a2, s_err_io_end
						end
						a0 = 2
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

// mcp_cli_eval_multi(arg0=*McpServer, arg1=src_ptr, arg2=src_len, arg3=**u8 out_cstrs, arg4=out_count) -> ret0=0 ok / 1 err
align 4
cli_eval_multi:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tx: u8[64], tbb: u8[32], revp: u64, out_idx: u64, cur_p: u64, err_v: u64), align 16
			let srv @ abi.s0, srcp @ abi.s1, srcl @ abi.s2, out_arr @ abi.s3, out_cnt @ abi.s4
			srv = a0
			srcp = a1
			srcl = a2
			out_arr = a3
			out_cnt = a4

			addr_stack @a0, frame.tbb
			a1 = mem64[srv + McpServer.work_base]
			movi @t0, McpScratch.text
			a1 += t0
			movi @a2, TEXT_CAP
			invoke bb.init

			a0 = srv
			addr_stack @a1, frame.tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin

			a0 = srv
			a0 += McpServer.sess
			addr_stack @a1, frame.tx
			a2 = srcp
			a3 = srcl
			addr_stack @a4, frame.tbb
			invoke ev.run_script
			if r0 ~= 0 then
				// Print error to stderr (fd=2) & abort tx
				addr_stack @a0, frame.tbb
				invoke bb.len
				if r0 >u 0 then
					a2 = r0
					a0 = 2
					a1 = mem64[srv + McpServer.work_base]
					movi @t0, McpScratch.text
					a1 += t0
					invoke linux.write_all
				end
				a0 = srv
				addr_stack @a1, frame.tx
				invoke store.tx_abort
				r0 = 1
			else
				a0 = srv
				addr_stack @a1, frame.tx
				invoke store.tx_commit
				mem64[stack + frame.revp] = r0
				a2 = mem64[r0 + abi0.Revision.revision_id]
				a0 = srv
				a0 += McpServer.bus
				a1 = abi0.EventKind.REVISION_COMMITTED
				addr @a3, s_ev_eval
				a4 = 4
				invoke pev.bus_emit
				a0 = mem64[stack + frame.revp]
				a2 = mem64[a0 + abi0.Revision.revision_id]
				a0 = srv
				addr_stack @a1, frame.tbb
				invoke _mcp_check_lint_emit

				// Print eval output to stdout (fd=1)
				addr_stack @a0, frame.tbb
				invoke bb.len
				if r0 >u 0 then
					a2 = r0
					a0 = 1
					a1 = mem64[srv + McpServer.work_base]
					movi @t0, McpScratch.text
					a1 += t0
					invoke linux.write_all
				end

				// Export all repeatable --out artifacts
				t0 = 0
				mem64[stack + frame.err_v] = t0
				mem64[stack + frame.out_idx] = t0
				while t0 <u out_cnt do
					a0 = t0
					a0 <<= 3
					a0 = mem64[out_arr + a0]
					mem64[stack + frame.cur_p] = a0
					invoke strings.len
					a3 = r0
					a0 = srv
					a1 = mem64[stack + frame.revp]
					a2 = mem64[stack + frame.cur_p]
					a4 = 0
					a5 = 0
					invoke export_artifact
					if r0 ~= 0 then
						t0 = abi0.REGI_ERR_INVAL
						if r0 == t0 then
							addr @a1, s_err_exp_inval
							addr @a2, s_err_exp_inval_end
						else
							addr @a1, s_err_io
							addr @a2, s_err_io_end
						end
						a0 = 2
						a2 -= a1
						invoke linux.write_all
						t0 = 1
						mem64[stack + frame.err_v] = t0
						break
					end
					t0 = mem64[stack + frame.out_idx]
					t0 += 1
					mem64[stack + frame.out_idx] = t0
				end
				r0 = mem64[stack + frame.err_v]
			end
		end
		ret
	end

// mcp_cli_lint(arg0=*McpServer, arg1=src_ptr, arg2=src_len) -> ret0=0 clean / 1 issues or error
align 4
cli_lint:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(tx: u8[64], tbb: u8[32], revp: u64, tlen: u64), align 16
			let srv @ abi.s0, srcp @ abi.s1, srcl @ abi.s2
			srv = a0
			srcp = a1
			srcl = a2

			addr_stack @a0, frame.tbb
			a1 = mem64[srv + McpServer.work_base]
			movi @t0, McpScratch.text
			a1 += t0
			movi @a2, TEXT_CAP
			invoke bb.init

			a0 = srv
			addr_stack @a1, frame.tx
			movi @a2, store.ANY_BASE
			invoke store.tx_begin

			a0 = srv
			a0 += McpServer.sess
			addr_stack @a1, frame.tx
			a2 = srcp
			a3 = srcl
			addr_stack @a4, frame.tbb
			invoke ev.run_script
			if r0 ~= 0 then
				addr_stack @a0, frame.tbb
				invoke bb.len
				if r0 >u 0 then
					a2 = r0
					a0 = 2
					a1 = mem64[srv + McpServer.work_base]
					movi @t0, McpScratch.text
					a1 += t0
					invoke linux.write_all
				end
				a0 = srv
				addr_stack @a1, frame.tx
				invoke store.tx_abort
				r0 = 1
			else
				a0 = srv
				addr_stack @a1, frame.tx
				invoke store.tx_commit
				mem64[stack + frame.revp] = r0

				// Reset tbb and run full ?lint() check on committed revision
				addr_stack @a0, frame.tbb
				invoke bb.reset

				a0 = mem64[stack + frame.revp]
				addr_stack @a1, frame.tbb
				a2 = 1
				invoke ev.observe_revision

				addr_stack @a0, frame.tbb
				invoke bb.len
				mem64[stack + frame.tlen] = r0
				if r0 >u 0 then
					a2 = r0
					a0 = 1
					a1 = mem64[srv + McpServer.work_base]
					movi @t0, McpScratch.text
					a1 += t0
					invoke linux.write_all
				end

				// Return 1 if lint reported any FAIL or overlap, else 0
				a0 = mem64[srv + McpServer.work_base]
				movi @t0, McpScratch.text
				a0 += t0
				a1 = mem64[stack + frame.tlen]
				addr @a2, s_lint_fail_needle
				a3 = 10
				invoke strings.find_substr
				if r1 == 0 then
					a0 = mem64[srv + McpServer.work_base]
					movi @t0, McpScratch.text
					a0 += t0
					a1 = mem64[stack + frame.tlen]
					addr @a2, s_lint_over_needle
					a3 = 18
					invoke strings.find_substr
				end
				if r1 ~= 0 then
					r0 = 1
				else
					r0 = 0
				end
			end
		end
		ret
	end

end
